//
//  GDPSGeodeJITLess.swift
//  Runs right before PLAY. Decides how GD's executable must look for this launch:
//
//  • Geode on + JIT-less (certificate): patch GD so Geode can hook without JIT
//    (GDPSGeodePatcher), sign Geode's mod binaries, and start GD with
//    --geode:use-common-handler-offset=<offset>.
//  • Anything else (Geode off, or JIT available): make sure GD's executable is the
//    original one again and no Geode launch arguments are set.
//
//  Same flow as the official Geode iOS launcher, adapted to this launcher's folders.
//

import Foundation
import CryptoKit

enum GDPSGeodeJITLess {
    /// Bump when the patching logic changes, so existing patched binaries are redone.
    private static let patchVersion = "1"
    /// Read by the engine at launch (LCBootstrap) and passed to the game as LAUNCHARGS.
    static let launchArgsKey = "GDPSLaunchArgs"
    /// Marker inside the app bundle: present while the executable is our patched one.
    private static let markerName = "GDPSGeodePatch.plist"

    /// Certificate signing works and there's no JIT → Geode must use pre-patching.
    static var isNeeded: Bool { GDPSInstaller.isSigningSetUp && !GDPSGeode.hasJIT }

    // MARK: - Entry point

    @MainActor
    static func prepare(game: GDPSGame, installed: GDPSInstalled, geodeOn: Bool,
                        status: @escaping @MainActor (String) -> Void) async throws {
        let bundle = LCPath.bundlePath.appendingPathComponent(installed.folder)
        guard let exec = executableURL(bundle) else { throw GDPSError("Couldn't find the game's executable.") }
        let marker = bundle.appendingPathComponent(markerName)
        let original = originalStoreURL(installed.folder, execName: exec.lastPathComponent)
        let fm = FileManager.default

        // No marker = the executable is pristine (fresh install/update). Keep a copy of it.
        if !fm.fileExists(atPath: marker.path) {
            try? fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: original)
            try fm.copyItem(at: exec, to: original)
        }

        guard geodeOn, isNeeded else {
            // Geode off, or JIT does the hooking: run the original executable.
            UserDefaults.standard.removeObject(forKey: launchArgsKey)
            if fm.fileExists(atPath: marker.path), fm.fileExists(atPath: original.path) {
                try? fm.removeItem(at: exec)
                try fm.copyItem(at: original, to: exec)
                try? fm.removeItem(at: marker)
            }
            return
        }

        // Which binaries hook GD: Geode itself + every enabled, compatible mod.
        let geodeDylib = GDPSGeode.dylibURL(for: game)
        guard fm.fileExists(atPath: geodeDylib.path) else { throw GDPSError("Geode isn't downloaded yet.") }
        let docs = containerDocuments(installed)
        let mods = docs.map { enabledModBinaries(documents: $0, loaderVersion: game.iosGeode?.version) } ?? []
        let binaries = [geodeDylib] + mods

        // Geode and mod binaries must be signed with the certificate to load without JIT.
        // Sign first: signing rewrites the files, and the change check below looks at them.
        status("Signing Geode and mods…")
        for folder in Set(binaries.map { $0.deletingLastPathComponent() }) {
            try await LCUtils.signTweaks(tweakFolderUrl: folder, force: false)
        }

        // Skip the patch if nothing changed since last time.
        let fingerprint = try makeFingerprint(original: original, binaries: binaries)
        let previous = NSDictionary(contentsOf: marker) as? [String: String]
        if previous?["fingerprint"] != fingerprint || previous?["offset"] == nil {
            status("Preparing Geode (\(binaries.count - 1) mod\(binaries.count == 2 ? "" : "s"))…")
            let paths = binaries.map(\.path)
            let execPath = exec.path, originalPath = original.path
            let (err, offset): (String?, String?) = await Task.detached {
                var result: GDPSGeodePatchResult?
                let err = GDPSGeodePatcher.patchExecutable(originalPath, toPath: execPath, hookBinaries: paths, result: &result)
                return (err, result?.handlerOffset)
            }.value
            if let err {
                // Leave the game runnable without Geode rather than half-patched.
                try? fm.removeItem(at: exec)
                try? fm.copyItem(at: original, to: exec)
                try? fm.removeItem(at: marker)
                throw GDPSError("Geode setup failed: \(err)")
            }
            guard let offset else { throw GDPSError("Geode setup failed: no handler offset.") }
            (["fingerprint": fingerprint, "offset": offset] as NSDictionary).write(to: marker, atomically: true)
        }

        // GD's patched executable now has an invalid signature; LiveContainer re-signs the
        // app automatically when PLAY runs.
        let offset = (NSDictionary(contentsOf: marker) as? [String: String])?["offset"] ?? ""
        UserDefaults.standard.set("--geode:use-common-handler-offset=\(offset)", forKey: launchArgsKey)
    }

    // MARK: - Mods (same rules as the official launcher)

    /// Geode keeps mods in Documents/game/geode/mods (*.geode) and unpacks them into
    /// Documents/game/geode/unzipped. Enabled state is in Documents/save/geode/mods/geode.loader/saved.json.
    static func enabledModBinaries(documents: URL, loaderVersion: String?) -> [URL] {
        let fm = FileManager.default
        let geodeDir = documents.appendingPathComponent("game/geode")
        let zipped = geodeDir.appendingPathComponent("mods")
        let unzipped = geodeDir.appendingPathComponent("unzipped")
        let savedURL = documents.appendingPathComponent("save/geode/mods/geode.loader/saved.json")

        // Geode hasn't run yet → no mods to patch for.
        guard let savedData = try? Data(contentsOf: savedURL),
              let saved = (try? JSONSerialization.jsonObject(with: savedData)) as? [String: Any] else { return [] }

        func installed(_ id: String) -> Bool { fm.fileExists(atPath: zipped.appendingPathComponent("\(id).geode").path) }
        func enabled(_ id: String) -> Bool {
            if let v = saved["should-load-\(id)"] as? Bool { return v && installed(id) }
            return installed(id) // never toggled = enabled by default
        }
        let loaderMajor = majorVersion(loaderVersion)

        var result: [URL] = []
        let modDirs = (try? fm.contentsOfDirectory(at: unzipped, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for dir in modDirs where (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let id = dir.lastPathComponent
            guard id != "binaries", enabled(id) else { continue }
            guard let jsonData = try? Data(contentsOf: dir.appendingPathComponent("mod.json")),
                  let json = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any] else { continue }
            // Mods that patch arbitrary code at runtime can't work without JIT.
            if (json["requires-patching"] as? Bool) == true { continue }
            // Built for another major Geode version → Geode won't load it anyway.
            if let loaderMajor, let sdk = json["geode"] as? String, majorVersion(sdk) != loaderMajor { continue }

            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            result += files.filter { $0.lastPathComponent.hasSuffix(".ios.dylib") }
            // Newer Geode keeps native binaries in <id>/binaries/ios
            let bin = dir.appendingPathComponent("binaries/ios")
            result += ((try? fm.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "dylib" }
        }
        // Older layout: unzipped/binaries/<id>.ios.dylib
        let shared = unzipped.appendingPathComponent("binaries")
        for file in (try? fm.contentsOfDirectory(at: shared, includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent.hasSuffix(".ios.dylib") {
            let id = String(file.lastPathComponent.dropLast(".ios.dylib".count))
            if enabled(id), !result.contains(where: { $0.lastPathComponent == file.lastPathComponent }) {
                result.append(file)
            }
        }
        return result
    }

    // MARK: - Helpers

    private static func executableURL(_ bundle: URL) -> URL? {
        guard let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")),
              let name = info["CFBundleExecutable"] as? String else { return nil }
        return bundle.appendingPathComponent(name)
    }

    /// Kept outside the app bundle so signing never touches it.
    private static func originalStoreURL(_ folder: String, execName: String) -> URL {
        LCPath.docPath.appendingPathComponent("GDPS/originals/\(folder)/\(execName)")
    }

    @MainActor
    private static func containerDocuments(_ installed: GDPSInstalled) -> URL? {
        guard let model = GDPSInstaller.appModel(folder: installed.folder),
              let container = model.uiSelectedContainer ?? model.uiContainers.first else { return nil }
        return container.containerURL.appendingPathComponent("Documents")
    }

    private static func majorVersion(_ v: String?) -> Int? {
        guard let v else { return nil }
        let digits = v.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })
        return Int(digits)
    }

    private static func makeFingerprint(original: URL, binaries: [URL]) throws -> String {
        var parts = ["v\(patchVersion)"]
        for url in [original] + binaries.sorted(by: { $0.path < $1.path }) {
            let a = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = (a[.size] as? NSNumber)?.int64Value ?? 0
            let date = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            parts.append("\(url.path)|\(size)|\(Int64(date))")
        }
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
