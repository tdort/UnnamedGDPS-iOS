//
//  GDPSGeode.swift
//  Optional Geode loader, injected the same way the official Geode iOS launcher does it:
//  Geode.ios.dylib sits in a tweaks folder that LiveContainer's TweakLoader dlopen()s into
//  the game at startup. Here each GD version gets its own folder ("GDPS-Geode-<id>"), and the
//  checkbox simply attaches or detaches that folder from the game.
//
//  Mods live in the game's data container (Documents/game/geode/mods) and are managed by
//  Geode itself in-game, exactly like the official launcher.
//

import Foundation

enum GDPSGeode {

    static let dylibName = "Geode.ios.dylib"

    static func folderName(for game: GDPSGame) -> String {
        let safe = game.id.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" }
        return "GDPS-Geode-\(String(safe))"
    }

    static func folderURL(for game: GDPSGame) -> URL {
        LCPath.tweakPath.appendingPathComponent(folderName(for: game))
    }

    static func dylibURL(for game: GDPSGame) -> URL {
        folderURL(for: game).appendingPathComponent(dylibName)
    }

    static func isDownloaded(_ game: GDPSGame) -> Bool {
        FileManager.default.fileExists(atPath: dylibURL(for: game).path)
    }

    static func installedVersion(_ game: GDPSGame) -> String? {
        isDownloaded(game) ? GDPSStore.geodeVersions[game.id] : nil
    }

    /// True when the server has a different Geode than the one downloaded (or none is downloaded).
    static func needsDownload(_ game: GDPSGame) -> Bool {
        guard let release = game.iosGeode else { return false }
        return installedVersion(game) != release.version
    }

    // MARK: - Can Geode run here?

    /// With JIT (jailbreak/TrollStore), Geode hooks GD at runtime.
    static var hasJIT: Bool {
        // iOS 26+ JIT (TXM) needs extra debugger scripts for Geode's hooks; there Geode keeps
        // using the JIT-less pre-patching even when StikDebug is used.
        GDPSInstaller.jitAllowedOnThisIOS &&
            (GDPSInstaller.hasJailbreakJIT || GDPSInstaller.isTrollStore || GDPSInstaller.usesStikDebug)
    }

    /// Without JIT, GD is pre-patched before launch (GDPSGeodeJITLess), which needs the certificate.
    static var modeLabel: String { hasJIT ? "JIT" : "JIT-less" }

    /// nil = Geode can be used; otherwise the reason it can't.
    @MainActor
    static func unavailableReason(_ game: GDPSGame, installed: GDPSInstalled?) -> String? {
        guard let release = game.iosGeode else { return "No Geode for this version" }
        if !hasJIT && !GDPSInstaller.isSigningSetUp { return "Set up signing first (gear icon)" }
        if let wantedGD = release.gd, let inst = installed,
           let gdVersion = GDPSInstaller.appModel(folder: inst.folder)?.appInfo.version(),
           gdVersion != wantedGD {
            return "This Geode is for GD \(wantedGD) (installed: \(gdVersion))"
        }
        return nil
    }

    // MARK: - Download / update

    static func download(_ release: GDPSGeodeRelease, for game: GDPSGame,
                         progress: @escaping (GDPSInstallStage) -> Void) async throws {
        guard let url = URL(string: release.url) else { throw GDPSError("The Geode download link is invalid.") }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("geode-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let downloaded = work.appendingPathComponent("download")
        try await GDPSDownloader.download(from: url, to: downloaded) { received, total, speed in
            progress(.downloading(received: received, total: total, bytesPerSecond: speed))
        }

        if let expected = release.sha256?.trimmingCharacters(in: .whitespaces), !expected.isEmpty {
            let actual = try GDPSInstaller.sha256Hex(of: downloaded)
            guard actual.caseInsensitiveCompare(expected) == .orderedSame else {
                throw GDPSError("The Geode download is damaged or was changed (SHA-256 mismatch).")
            }
        }

        // Plain dylib, or a zip containing it (Mach-O starts with CF FA ED FE, zip with "PK").
        let head = try FileHandle(forReadingFrom: downloaded).read(upToCount: 4) ?? Data()
        var dylib = downloaded
        if head.starts(with: [0x50, 0x4B]) {
            let unzipped = work.appendingPathComponent("unzipped")
            try fm.createDirectory(at: unzipped, withIntermediateDirectories: true)
            let p = Progress.discreteProgress(totalUnitCount: 100)
            let status = await Task.detached { extract(downloaded.path, unzipped.path, p) }.value
            guard status == 0 else { throw GDPSError("Couldn't unpack the Geode zip.") }
            guard let found = fm.enumerator(at: unzipped, includingPropertiesForKeys: nil)?
                .compactMap({ $0 as? URL })
                .first(where: { $0.lastPathComponent == dylibName }) else {
                throw GDPSError("The Geode zip doesn't contain \(dylibName).")
            }
            dylib = found
        } else if !(head.starts(with: [0xCF, 0xFA, 0xED, 0xFE]) || head.starts(with: [0xCA, 0xFE, 0xBA, 0xBE])) {
            throw GDPSError("The Geode download isn't a .dylib or a .zip.")
        }

        let folder = folderURL(for: game)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = dylibURL(for: game)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: dylib, to: target)

        var versions = GDPSStore.geodeVersions
        versions[game.id] = release.version
        GDPSStore.geodeVersions = versions
    }

    // MARK: - Attach / detach

    /// Points the game's tweaks folder at Geode (on) or at nothing (off).
    @MainActor
    static func apply(enabled: Bool, game: GDPSGame, installed: GDPSInstalled) {
        guard let model = GDPSInstaller.appModel(folder: installed.folder) else { return }
        let wanted: String? = enabled && isDownloaded(game) ? folderName(for: game) : nil
        if model.uiTweakFolder != wanted {
            model.uiTweakFolder = wanted
        }
    }

    static func remove(_ game: GDPSGame) {
        try? FileManager.default.removeItem(at: folderURL(for: game))
        var versions = GDPSStore.geodeVersions
        versions[game.id] = nil
        GDPSStore.geodeVersions = versions
    }
}
