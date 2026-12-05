//
//  GDPSGeodePatcher.mm
//  Ported from the Geode iOS launcher's Patcher.mm
//  (https://github.com/geode-sdk/ios-launcher, Boost Software License 1.0 — see
//  GDPSTools/geode/GEODE-IOS-LAUNCHER-LICENSE.txt). The Mach-O and TulipHook logic is kept
//  as close to the original as possible; what changed is where files come from (the caller
//  passes the binaries to scan) and that the common-handler offset is computed from the
//  patched binary instead of being hard-coded.
//
//  How JIT-less Geode works:
//   1. A new RX segment (__CUSTOM, the "code cave") and a small RW segment (__STORAGE) are
//      inserted before __LINKEDIT.
//   2. TulipHook generates a common handler into the cave.
//   3. Every GD function that Geode or a mod hooks (found via [GEODE_MODIFY_ADDRESS] markers
//      inside their binaries) gets its first instructions relocated into the cave and replaced
//      by a jump ("intervener") to the common handler.
//   4. Geode is started with --geode:use-common-handler-offset=<__STORAGE offset> and fills in
//      the handler at runtime, so no code has to be written at runtime (no JIT).
//

#import "GDPSGeodePatcher.h"
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#include <sys/stat.h>
#include <cstdint>
#include <cstddef>
#include <functional>
#include <memory>
#include <string>
#include <string_view>
#include <system_error>
#include <vector>

#include "TulipHook/TulipHook.hpp"
using namespace tulip;

#define GLog(fmt, ...) NSLog(@"[GDPS Geode] " fmt, ##__VA_ARGS__)

// Size of the code cave (same as the official launcher).
#define CAVE_MAX 0x10000

@implementation GDPSGeodePatchResult
@end

static getRelocatedBytesDef getRelocatedBytes = nullptr;
static getCommonHandlerBytesDef getCommonHandlerBytes = nullptr;
static getCommonIntervenerBytesDef getCommonIntervenerBytes = nullptr;

static size_t codeCaveOffset = 0x0;
static NSMutableDictionary<NSString*, NSData*>* originalBytes = nil;

// MARK: - TulipHook loading

static uint32_t findImageIndex(const char* dylibName) {
	uint32_t count = _dyld_image_count();
	for (uint32_t i = 0; i < count; ++i) {
		const char* name = _dyld_get_image_name(i);
		if (name && strstr(name, dylibName))
			return i;
	}
	return UINT32_MAX;
}

// dlsym doesn't find these C++ symbols reliably, so walk the symbol table (as upstream does).
static void* findSymbolAddr(const char* targetMangledName) {
	uint32_t idx = findImageIndex("libTulipHook.dylib");
	if (idx == UINT32_MAX) return nullptr;

	const struct mach_header_64* header = (struct mach_header_64*)_dyld_get_image_header(idx);
	intptr_t slide = _dyld_get_image_vmaddr_slide(idx);

	struct symtab_command* symtabCmd = nullptr;
	struct segment_command_64* linkedit = nullptr;
	struct segment_command_64* text = nullptr;
	struct load_command* cmd = (struct load_command*)(header + 1);
	for (uint32_t i = 0; i < header->ncmds; ++i) {
		if (cmd->cmd == LC_SYMTAB) {
			symtabCmd = (struct symtab_command*)cmd;
		} else if (cmd->cmd == LC_SEGMENT_64) {
			struct segment_command_64* seg = (struct segment_command_64*)cmd;
			if (strcmp(seg->segname, "__LINKEDIT") == 0) linkedit = seg;
			if (strcmp(seg->segname, "__TEXT") == 0) text = seg;
		}
		cmd = (struct load_command*)((uint8_t*)cmd + cmd->cmdsize);
	}
	if (!symtabCmd) return nullptr;

	// Resolve the symbol/string tables through __LINKEDIT's loaded address (works for files
	// loaded from disk as well as from the shared cache).
	uint8_t* base = (uint8_t*)header;
	if (linkedit && text) {
		base = (uint8_t*)(linkedit->vmaddr + slide - linkedit->fileoff);
	}
	auto symTable = (struct nlist_64*)(base + symtabCmd->symoff);
	auto strTable = (char*)(base + symtabCmd->stroff);

	for (uint32_t i = 0; i < symtabCmd->nsyms; ++i) {
		uint32_t strx = symTable[i].n_un.n_strx;
		if (strx == 0) continue;
		const char* name = strTable + strx;
		if ((symTable[i].n_type & N_STAB) == 0 && (symTable[i].n_type & N_TYPE) == N_SECT) {
			if (strcmp(name, targetMangledName) == 0) {
				return (void*)(symTable[i].n_value + slide);
			}
		}
	}
	return nullptr;
}

// MARK: - Mach-O segment insertion (verbatim logic from upstream)

static uint64_t alignUp(uint64_t size, uint64_t align) {
	uint64_t rem = size % align;
	return rem ? (size + (align - rem)) : size;
}

// Inserts a new segment with one section right before __LINKEDIT, shifting __LINKEDIT and
// every load command that points into it.
static BOOL insertSegmentBeforeLinkedit(NSMutableData* data, const char* segNameC, const char* sectNameC,
										uint64_t sectSize, vm_prot_t prot, uint32_t sectFlags, uint32_t sectAlign) {
	NSUInteger origSize = data.length;
	uint8_t* buf = (uint8_t*)data.mutableBytes;
	struct mach_header_64* header = (struct mach_header_64*)buf;

	uint8_t* lcPtr = buf + sizeof(*header);
	uint32_t ncmds = header->ncmds;

	struct segment_command_64* linkSeg = NULL;
	uint32_t linkIndex = 0;
	uint64_t linkFileOff = 0;
	uint8_t* searchPtr = lcPtr;
	for (uint32_t i = 0; i < ncmds; i++) {
		struct load_command* lc = (struct load_command*)searchPtr;
		if (lc->cmd == LC_SEGMENT_64) {
			struct segment_command_64* sc = (struct segment_command_64*)searchPtr;
			if (strncmp(sc->segname, "__LINKEDIT", 16) == 0) {
				linkSeg = sc;
				linkIndex = i;
				linkFileOff = sc->fileoff;
				break;
			}
		}
		searchPtr += lc->cmdsize;
	}
	if (!linkSeg) {
		GLog(@"Couldn't find __LINKEDIT segment.");
		return NO;
	}

	uint64_t alignedSize = alignUp(MAX(sectSize, 0x4000), 0x1000);
	struct segment_command_64 newSeg;
	struct section_64 newSect;
	memset(&newSeg, 0, sizeof(newSeg));
	memset(&newSect, 0, sizeof(newSect));
	newSeg.cmd = LC_SEGMENT_64;
	newSeg.cmdsize = sizeof(newSeg) + sizeof(newSect);
	strncpy(newSeg.segname, segNameC, 16);
	newSeg.vmaddr = linkSeg->vmaddr;
	newSeg.vmsize = alignedSize;
	newSeg.fileoff = linkFileOff;
	newSeg.filesize = alignedSize;
	newSeg.maxprot = prot;
	newSeg.initprot = prot;
	newSeg.nsects = 1;

	strncpy(newSect.sectname, sectNameC, 16);
	strncpy(newSect.segname, segNameC, 16);
	newSect.addr = newSeg.vmaddr;
	newSect.size = sectSize;
	newSect.offset = (uint32_t)newSeg.fileoff;
	newSect.align = sectAlign;
	newSect.flags = sectFlags;

	linkSeg->vmaddr += alignedSize;
	linkSeg->fileoff += alignedSize;

	searchPtr = lcPtr;
	for (uint32_t i = 0; i < ncmds; i++) {
		struct load_command* lc = (struct load_command*)searchPtr;
		if (lc->cmd == LC_DYLD_INFO_ONLY || lc->cmd == LC_DYLD_INFO) {
			struct dyld_info_command* dc = (struct dyld_info_command*)searchPtr;
#define SHIFT(field) if (dc->field >= linkFileOff) dc->field += alignedSize
			SHIFT(rebase_off);
			SHIFT(bind_off);
			SHIFT(weak_bind_off);
			SHIFT(lazy_bind_off);
			SHIFT(export_off);
#undef SHIFT
		} else if (lc->cmd == LC_SYMTAB) {
			struct symtab_command* sc = (struct symtab_command*)searchPtr;
			if (sc->symoff >= linkFileOff) sc->symoff += alignedSize;
			if (sc->stroff >= linkFileOff) sc->stroff += alignedSize;
		} else if (lc->cmd == LC_DYSYMTAB) {
			struct dysymtab_command* dc = (struct dysymtab_command*)searchPtr;
#define DS(field) if (dc->field >= linkFileOff) dc->field += alignedSize
			DS(tocoff);
			DS(modtaboff);
			DS(extrefsymoff);
			DS(indirectsymoff);
			DS(extreloff);
			DS(locreloff);
#undef DS
		} else if (lc->cmd == LC_CODE_SIGNATURE || lc->cmd == LC_SEGMENT_SPLIT_INFO || lc->cmd == LC_FUNCTION_STARTS ||
				   lc->cmd == LC_DATA_IN_CODE || lc->cmd == LC_DYLIB_CODE_SIGN_DRS ||
				   lc->cmd == LC_DYLD_EXPORTS_TRIE || lc->cmd == LC_DYLD_CHAINED_FIXUPS) {
			struct linkedit_data_command* ld = (struct linkedit_data_command*)searchPtr;
			if (ld->dataoff >= linkFileOff) ld->dataoff += alignedSize;
		}
		searchPtr += lc->cmdsize;
	}
	header->ncmds += 1;
	header->sizeofcmds += newSeg.cmdsize;

	NSMutableData* out = [NSMutableData data];
	[out appendBytes:buf length:sizeof(*header)];
	lcPtr = buf + sizeof(*header);
	for (uint32_t i = 0; i < ncmds; i++) {
		struct load_command* lc = (struct load_command*)lcPtr;
		if (i == linkIndex) {
			[out appendBytes:&newSeg length:sizeof(newSeg)];
			[out appendBytes:&newSect length:sizeof(newSect)];
		}
		[out appendBytes:lcPtr length:lc->cmdsize];
		lcPtr += lc->cmdsize;
	}
	NSUInteger headerLen = out.length;
	if (headerLen < linkFileOff) {
		[out appendBytes:buf + headerLen length:linkFileOff - headerLen];
	}
	uint8_t* dead = (uint8_t*)calloc(1, alignedSize);
	[out appendBytes:dead length:alignedSize];
	free(dead);
	[out appendBytes:buf + linkFileOff length:origSize - linkFileOff];
	[data setData:out];
	return YES;
}

// MARK: - Hook discovery (markers Geode and mods embed in their binaries)

static NSArray<NSString*>* matchesOf(NSString* pattern, NSString* data, NSUInteger group) {
	NSMutableArray<NSString*>* out = [NSMutableArray array];
	NSRegularExpression* regex = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
	if (!regex) return out;
	for (NSTextCheckingResult* m in [regex matchesInString:data options:0 range:NSMakeRange(0, data.length)]) {
		[out addObject:[data substringWithRange:[m rangeAtIndex:group]]];
	}
	return out;
}

static NSArray<NSString*>* hookOffsets(NSString* data) {
	return matchesOf(@"\\[GEODE_MODIFY_ADDRESS\\]\\s*base::get\\(\\) \\+ (0x[0-9a-fA-F]+) \\[GEODE_MODIFY_END\\]", data, 1);
}

static NSArray<NSString*>* staticHookOffsets(NSString* data) {
	return matchesOf(@"\\[GEODE_MODIFY_NAME\\](.+?)\\[GEODE_MODIFY_OFFSET\\]([0-9a-fA-F]+)\\[GEODE_MODIFY_END\\]", data, 2);
}

static NSArray<NSTextCheckingResult*>* staticPatches(NSString* data) {
	NSRegularExpression* regex = [NSRegularExpression
		regularExpressionWithPattern:@"\\[GEODE_PATCH_SIZE\\]([0-9]+)\\[GEODE_PATCH_BYTES\\](.+?)\\[GEODE_PATCH_OFFSET\\]([0-9a-fA-F]+)\\[GEODE_PATCH_END\\]"
							 options:0
							   error:nil];
	return regex ? [regex matchesInString:data options:0 range:NSMakeRange(0, data.length)] : @[];
}

// MARK: - Patching one function

static BOOL patchFunc(NSMutableData* data, NSString* strAddr, struct section_64* textSect, struct section_64* customSect) {
	uint64_t addr = strtoull([strAddr UTF8String], NULL, 0);
	if (originalBytes[strAddr] != nil) return NO; // already redirected
	if (codeCaveOffset >= CAVE_MAX) {
		GLog(@"Code cave full, can't patch %@ (offset %#zx)", strAddr, codeCaveOffset);
		return NO;
	}
	if (addr + 16 > data.length) {
		GLog(@"Hook offset %@ is outside the binary (wrong GD version?)", strAddr);
		return NO;
	}
	int funcIndex = (int)[originalBytes count] + 1;
	NSData* original = [data subdataWithRange:NSMakeRange((NSUInteger)addr, 4 * sizeof(uint32_t))];
	originalBytes[strAddr] = original;

	const uint8_t* bytes = static_cast<const uint8_t*>(original.bytes);
	std::vector<uint8_t> bytesVec(bytes, bytes + original.length);
	RelocaledBytesReturn gen = getRelocatedBytes((textSect->addr + addr), ((customSect->addr + codeCaveOffset) + textSect->offset), bytesVec);
	if (!gen.error.empty()) {
		GLog(@"getRelocatedBytes failed for %@: %s", strAddr, gen.error.c_str());
		return NO;
	}
	if (gen.bytes.empty()) {
		GLog(@"getRelocatedBytes returned nothing for %@", strAddr);
		return NO;
	}
	[data replaceBytesInRange:NSMakeRange(customSect->offset + codeCaveOffset, gen.bytes.size()) withBytes:gen.bytes.data()];
	std::vector<uint8_t> intervener = getCommonIntervenerBytes((textSect->addr + addr), (customSect->addr + textSect->offset), funcIndex, codeCaveOffset);
	if (!intervener.empty()) {
		[data replaceBytesInRange:NSMakeRange((NSUInteger)addr, intervener.size()) withBytes:intervener.data()];
	}
	codeCaveOffset += gen.bytes.size();
	return YES;
}

@implementation GDPSGeodePatcher

+ (nullable NSString*)loadTulipHook {
	if (getRelocatedBytes && getCommonHandlerBytes && getCommonIntervenerBytes) return nil;
	NSString* path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"libTulipHook.dylib"];
	void* handle = dlopen(path.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL);
	if (!handle) {
		const char* err = dlerror();
		return [NSString stringWithFormat:@"Couldn't load TulipHook (%s). Make sure your sideloading tool signs every file in the app.", err ? err : "unknown error"];
	}
	getRelocatedBytes = reinterpret_cast<getRelocatedBytesDef>(
		findSymbolAddr("__ZN5tulip4hook17getRelocatedBytesExxRKNSt3__16vectorIhNS1_9allocatorIhEEEE"));
	getCommonHandlerBytes = reinterpret_cast<getCommonHandlerBytesDef>(findSymbolAddr("__ZN5tulip4hook21getCommonHandlerBytesExl"));
	getCommonIntervenerBytes = reinterpret_cast<getCommonIntervenerBytesDef>(findSymbolAddr("__ZN5tulip4hook24getCommonIntervenerBytesExxml"));
	if (!getRelocatedBytes || !getCommonHandlerBytes || !getCommonIntervenerBytes) {
		return @"TulipHook loaded, but its functions weren't found (incompatible libTulipHook.dylib).";
	}
	return nil;
}

+ (nullable NSString*)patchExecutable:(NSString*)originalPath
							 toPath:(NSString*)outputPath
					   hookBinaries:(NSArray<NSString*>*)binaries
							 result:(GDPSGeodePatchResult* _Nullable* _Nullable)result {
	NSString* loadError = [self loadTulipHook];
	if (loadError) return loadError;

	NSError* error;
	NSMutableData* data = [NSMutableData dataWithContentsOfFile:originalPath options:0 error:&error];
	if (!data) return [NSString stringWithFormat:@"Couldn't read the game executable: %@", error.localizedDescription];

	struct mach_header_64* header = (struct mach_header_64*)data.mutableBytes;
	if (data.length < sizeof(struct mach_header_64) || header->magic != MH_MAGIC_64) {
		return @"The game executable isn't a thin 64-bit Mach-O.";
	}

	// 1. code cave (RX) + storage (RW)
	if (!insertSegmentBeforeLinkedit(data, "__CUSTOM", "__custom", CAVE_MAX, VM_PROT_READ | VM_PROT_EXECUTE,
									 0x80000400 /* S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS */, 4)) {
		return @"Couldn't add the code region to the game executable.";
	}
	if (!insertSegmentBeforeLinkedit(data, "__STORAGE", "__storage", sizeof(uintptr_t) * 4, VM_PROT_READ | VM_PROT_WRITE, 0, 4)) {
		return @"Couldn't add the storage region to the game executable.";
	}

	// 2. locate __TEXT/__text, __CUSTOM/__custom, __STORAGE
	header = (struct mach_header_64*)data.mutableBytes;
	struct segment_command_64* textSeg = NULL;
	struct segment_command_64* storageSeg = NULL;
	struct section_64* textSect = NULL;
	struct section_64* customSect = NULL;
	struct load_command* command = (struct load_command*)((uint8_t*)header + sizeof(struct mach_header_64));
	for (uint32_t i = 0; i < header->ncmds; i++) {
		if (command->cmd == LC_SEGMENT_64) {
			struct segment_command_64* seg = (struct segment_command_64*)command;
			struct section_64* sect = (struct section_64*)(seg + 1);
			if (strcmp(seg->segname, "__TEXT") == 0) {
				textSeg = seg;
				for (uint32_t x = 0; x < seg->nsects; x++) {
					if (strcmp(sect[x].sectname, "__text") == 0) textSect = &sect[x];
				}
			} else if (strcmp(seg->segname, "__CUSTOM") == 0) {
				for (uint32_t x = 0; x < seg->nsects; x++) {
					if (strcmp(sect[x].sectname, "__custom") == 0) customSect = &sect[x];
				}
			} else if (strcmp(seg->segname, "__STORAGE") == 0) {
				storageSeg = seg;
			}
		}
		command = (struct load_command*)((char*)command + command->cmdsize);
	}
	if (!textSeg || !textSect) return @"Couldn't find the game's code (binary corrupted?).";
	if (!customSect || !storageSeg) return @"Couldn't find the added regions.";

	// The official launcher hard-codes this (0xa4c000 for GD 2.2091); computing it keeps
	// working if GD's layout changes.
	uint64_t handlerAddress = storageSeg->vmaddr - textSeg->vmaddr;

	// 3. common handler at the start of the cave
	codeCaveOffset = 0;
	originalBytes = [NSMutableDictionary dictionary];
	std::vector<uint8_t> handlerBytes = getCommonHandlerBytes(customSect->addr, (ptrdiff_t)(handlerAddress - (customSect->addr - textSeg->vmaddr)));
	if (handlerBytes.empty()) return @"TulipHook couldn't generate the common handler.";
	[data replaceBytesInRange:NSMakeRange(customSect->offset, handlerBytes.size()) withBytes:handlerBytes.data()];
	codeCaveOffset = handlerBytes.size();

	// 4. redirect every hooked function
	NSInteger patched = 0;
	for (NSString* binaryPath in [binaries sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) {
		NSData* mdata = [NSData dataWithContentsOfFile:binaryPath options:NSDataReadingMappedIfSafe error:nil];
		if (!mdata) continue;
		NSString* str = [[NSString alloc] initWithData:mdata encoding:NSASCIIStringEncoding];
		if (!str) continue;
		NSInteger before = patched;
		for (NSString* offset in hookOffsets(str)) {
			if (patchFunc(data, offset, textSect, customSect)) patched++;
		}
		for (NSString* offset in staticHookOffsets(str)) {
			NSString* o = [offset hasPrefix:@"0x"] ? offset : [@"0x" stringByAppendingString:offset];
			if (patchFunc(data, o, textSect, customSect)) patched++;
		}
		for (NSTextCheckingResult* match in staticPatches(str)) {
			NSUInteger size = strtoul([[str substringWithRange:[match rangeAtIndex:1]] UTF8String], NULL, 16);
			NSData* bytes = [[str substringWithRange:[match rangeAtIndex:2]] dataUsingEncoding:NSISOLatin1StringEncoding];
			uint64_t addr = strtoull([[str substringWithRange:[match rangeAtIndex:3]] UTF8String], NULL, 16);
			if (bytes.length >= size && addr + size <= data.length) {
				[data replaceBytesInRange:NSMakeRange((NSUInteger)addr, size) withBytes:bytes.bytes];
			}
		}
		GLog(@"%@: %ld hooks", binaryPath.lastPathComponent, (long)(patched - before));
	}

	if (![data writeToFile:outputPath options:NSDataWritingAtomic error:&error]) {
		return [NSString stringWithFormat:@"Couldn't write the patched executable: %@", error.localizedDescription];
	}
	chmod(outputPath.fileSystemRepresentation, 0755);

	if (result) {
		GDPSGeodePatchResult* r = [GDPSGeodePatchResult new];
		r.handlerOffset = [NSString stringWithFormat:@"%llx", handlerAddress];
		r.patchedFunctions = patched;
		*result = r;
	}
	GLog(@"Patched %ld functions, handler offset %llx", (long)patched, handlerAddress);
	return nil;
}

@end
