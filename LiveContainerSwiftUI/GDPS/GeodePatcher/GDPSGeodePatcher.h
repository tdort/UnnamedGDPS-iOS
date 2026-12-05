//
//  GDPSGeodePatcher.h
//  JIT-less Geode support: pre-patches the GD executable so Geode can hook functions
//  without JIT. Ported from the Geode iOS launcher's Patcher
//  (https://github.com/geode-sdk/ios-launcher, Boost Software License 1.0,
//  see GDPSTools/geode/GEODE-IOS-LAUNCHER-LICENSE.txt).
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface GDPSGeodePatchResult : NSObject
/// Hex offset (no "0x") to pass as --geode:use-common-handler-offset=...
@property(nonatomic, copy) NSString* handlerOffset;
/// How many GD functions were redirected.
@property(nonatomic) NSInteger patchedFunctions;
@end

@interface GDPSGeodePatcher : NSObject

/// Loads libTulipHook.dylib from the app's Frameworks folder. Returns nil on success.
+ (nullable NSString*)loadTulipHook;

/// Reads `originalPath` (the unpatched GD executable), adds a code cave + storage segment,
/// redirects every function hooked by `binaries` (Geode.ios.dylib and enabled mod dylibs)
/// to Geode's common handler, and writes the result to `outputPath`.
/// Returns nil and fills `result` on success, or an error message.
+ (nullable NSString*)patchExecutable:(NSString*)originalPath
							 toPath:(NSString*)outputPath
					   hookBinaries:(NSArray<NSString*>*)binaries
							 result:(GDPSGeodePatchResult* _Nullable* _Nullable)result;

@end

NS_ASSUME_NONNULL_END
