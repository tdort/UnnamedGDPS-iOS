//
//  GDPSInstaller.swift
//  Downloads a GD .ipa, checks it, and "sideloads" it into LiveContainer's app list —
//  the same steps LiveContainer's own installer does, but without its pop-ups.
//

import Foundation
import CryptoKit

struct GDPSError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum GDPSInstallStage {
    case downloading(received: Int64, total: Int64?, bytesPerSecond: Double)
    case extracting(fraction: Double)
    case signing(fraction: Double)
}

/// Lets an LCAppModel launch without LiveContainer's app list screen.
final class GDPSAppModelDelegate: LCAppModelDelegate {
    static let shared = GDPSAppModelDelegate()
    func closeNavigationView() {}
    func changeAppVisibility(app: LCAppModel) {}
    // JIT through an external enabler (StikDebug etc., picked in Settings). LiveContainer has
    // already stored which game to start; askForJIT opens the enabler, which relaunches the
    // launcher with JIT attached, and the launcher then boots straight into the game.
    // (Jailbreak/TrollStore JIT doesn't come through here.)
    func jitLaunch(appName: String, classicMode: UInt) async {
        await jitLaunch(withScript: "", appName: appName, classicMode: classicMode)
    }
    func jitLaunch(withScript script: String, appName: String, classicMode: UInt) async {
        _ = await LCUtils.askForJIT(withScript: script, appName: appName, classicMode: classicMode) { message in
            NSLog("[GDPS JIT] %@", message)
        }
    }
    func jitLaunch(withPID pid: Int, withScript script: String?, appName: String) async {}
    func showRunWhenMultitaskAlert() async -> Bool? { true }
}

enum GDPSInstaller {

    /// The LiveContainer app folder used for a GD version, e.g. "GDPS-2.2.app".
    static func folderName(for game: GDPSGame) -> String {
        let safe = game.id.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" }
        return "GDPS-\(String(safe)).app"
    }

    /// Finds the LiveContainer model for an installed GD version.
    @MainActor
    static func appModel(folder: String) -> LCAppModel? {
        let model = DataManager.shared.model
        return (model.apps + model.hiddenApps).first { $0.appInfo.relativeBundlePath == folder }
    }

    /// True once LiveContainer has a signing certificate (needed to run apps without JIT).
    static var isSigningSetUp: Bool { LCSharedUtils.certificatePassword() != nil }

    /// Jailbroken phone: the jailbreak gives every process JIT. Same check LiveContainer's
    /// bootstrap uses (LCBootstrap.m → checkJITEnabled), so if this is true the game starts with JIT.
    static var hasJailbreakJIT: Bool { access("/usr/lib/systemhook.dylib", R_OK) == 0 }

    /// Installed through TrollStore: LiveContainer asks TrollStore to enable JIT on launch.
    static var isTrollStore: Bool {
        FileManager.default.fileExists(atPath: (Bundle.main.bundlePath as NSString)
            .deletingLastPathComponent + "/_TrollStore")
    }

    /// LiveContainer refuses JIT-only launches from iOS 26 on, so JIT only counts below that.
    static var jitAllowedOnThisIOS: Bool {
        if #available(iOS 26.0, *) { return false }
        return true
    }

    /// The JIT method picked in Settings (gear icon → JIT enabler), if any.
    static var selectedJITEnabler: JITEnablerType? {
        let d = LCUtils.appGroupUserDefault
        guard d.object(forKey: "LCJITEnablerType") != nil else { return nil }
        return JITEnablerType(rawValue: d.integer(forKey: "LCJITEnablerType"))
    }

    static var stikDebugSelected: Bool { selectedJITEnabler == .StikJIT }

    /// PLAY hands over to StikDebug, which restarts the launcher with JIT attached.
    /// Below iOS 26 that works without a certificate. From iOS 26 on LiveContainer always needs
    /// the certificate too, so there StikDebug is used only once the certificate is imported.
    static var usesStikDebug: Bool {
        stikDebugSelected && !hasJailbreakJIT && !isTrollStore && (jitAllowedOnThisIOS || isSigningSetUp)
    }

    /// Which way games will be started.
    static var runMode: String? {
        if jitAllowedOnThisIOS {
            if hasJailbreakJIT { return isSigningSetUp ? "JIT-less + Jailbreak JIT" : "Jailbreak JIT" }
            if isTrollStore && !isSigningSetUp { return "TrollStore JIT" }
        }
        if usesStikDebug { return isSigningSetUp ? "JIT-less + StikDebug JIT" : "StikDebug JIT" }
        return isSigningSetUp ? "JIT-less" : nil
    }

    /// Games can start: either signing is set up, or a jailbreak/TrollStore provides JIT.
    static var canLaunch: Bool { runMode != nil }

    // MARK: - Install

    static func install(game: GDPSGame, build: GDPSBuild,
                        progress: @escaping (GDPSInstallStage) -> Void) async throws {
        guard let url = URL(string: build.url) else { throw GDPSError("The build's download link is invalid.") }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("gdps-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // 1. Download
        let ipa = work.appendingPathComponent("game.ipa")
        try await GDPSDownloader.download(from: url, to: ipa) { received, total, speed in
            progress(.downloading(received: received, total: total, bytesPerSecond: speed))
        }

        // 2. Verify
        if let expected = build.sha256?.trimmingCharacters(in: .whitespaces), !expected.isEmpty {
            let actual = try sha256Hex(of: ipa)
            guard actual.caseInsensitiveCompare(expected) == .orderedSame else {
                throw GDPSError("The download is damaged or was changed (SHA-256 mismatch). Try again; if it keeps happening, tell the server owner.")
            }
        }

        // 3. Extract (LiveContainer's own unzip, which handles big IPAs well)
        let extractProgress = Progress.discreteProgress(totalUnitCount: 100)
        let observer = extractProgress.observe(\.fractionCompleted) { p, _ in progress(.extracting(fraction: p.fractionCompleted)) }
        let status = await Task.detached { extract(ipa.path, work.path, extractProgress) }.value
        observer.invalidate()
        guard status == 0 else { throw GDPSError("This file isn't a valid .ipa.") }
        try? fm.removeItem(at: ipa)

        let payload = work.appendingPathComponent("Payload")
        guard let appName = try fm.contentsOfDirectory(atPath: payload.path).first(where: { $0.hasSuffix(".app") }) else {
            throw GDPSError("No app was found inside the .ipa.")
        }
        let extractedApp = payload.appendingPathComponent(appName)
        guard LCAppInfo(bundlePath: extractedApp.path) != nil else {
            throw GDPSError("The app inside the .ipa has no readable Info.plist.")
        }

        // 4. Put it in LiveContainer's Applications folder, replacing this GD version's old build
        let folder = folderName(for: game)
        let destination = LCPath.bundlePath.appendingPathComponent(folder)
        try fm.createDirectory(at: LCPath.bundlePath, withIntermediateDirectories: true)

        let oldModel = await appModel(folder: folder)
        if let oldModel, oldModel.isAppRunning {
            throw GDPSError("Close the game before updating it.")
        }
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: extractedApp, to: destination)

        guard let appInfo = LCAppInfo(bundlePath: destination.path) else {
            throw GDPSError("Couldn't read the installed app.")
        }
        appInfo.relativeBundlePath = folder
        appInfo.isShared = false

        // 5. Patch + sign it with LiveContainer's certificate (JIT-less mode)
        var signError: String?
        var signOK = false
        var signObserver: NSKeyValueObservation?
        defer { signObserver?.invalidate() }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            appInfo.patchExecAndSignIfNeed(completionHandler: { success, error in
                signOK = success
                signError = error
                c.resume()
            }, progressHandler: { p in
                guard let p else { return }
                signObserver = p.observe(\.fractionCompleted) { p, _ in progress(.signing(fraction: p.fractionCompleted)) }
            }, forceSign: false)
        }
        if !signOK {
            throw GDPSError(signError.map { "Signing failed: \($0.loc)" } ?? "Signing failed.")
        }

        // 6. Keep the player's save data and settings when updating; otherwise use defaults
        if let oldModel {
            await MainActor.run { LCAppModel.copy(fromApp: oldModel, toAppInfo: appInfo) }
        } else {
            appInfo.spoofSDKVersion = true
        }
        appInfo.installationDate = Date()

        // 7. Show it to LiveContainer
        await MainActor.run {
            let shared = DataManager.shared.model
            let newModel = LCAppModel(appInfo: appInfo, delegate: GDPSAppModelDelegate.shared)
            if let oldModel {
                shared.apps.removeAll { $0 == oldModel }
                shared.hiddenApps.removeAll { $0 == oldModel }
            }
            shared.apps.append(newModel)
        }
    }

    // MARK: - Launch

    @MainActor
    static func launch(folder: String) async throws {
        guard let model = appModel(folder: folder) else {
            throw GDPSError("This version isn't installed.")
        }
        guard canLaunch else {
            if stikDebugSelected && !jitAllowedOnThisIOS {
                throw GDPSError("On iOS 26 and newer, LiveContainer needs the signing certificate even with StikDebug. Import the certificate (gear icon); PLAY will then use StikDebug for JIT.")
            }
            throw GDPSError("One-time setup needed: open Settings (gear icon) and import the signing certificate. Below iOS 26 you can instead pick StikDebug as the JIT method there.")
        }
        model.delegate = GDPSAppModelDelegate.shared
        if usesStikDebug {
            // Hand over to StikDebug: it relaunches the launcher with JIT attached and the
            // launcher boots straight into the game.
            try await model.runApp(multitask: false, forceJIT: true)
        } else {
            // LiveContainer restarts itself into the game.
            try await model.runApp(multitask: false)
        }
    }

    // MARK: - Uninstall

    /// Removes a GD version and its save data.
    @MainActor
    static func uninstall(folder: String) throws {
        let fm = FileManager.default
        if let model = appModel(folder: folder) {
            if model.isAppRunning { throw GDPSError("Close the game first.") }
            for container in model.uiContainers {
                try? fm.removeItem(at: container.containerURL)
            }
            DataManager.shared.model.apps.removeAll { $0 == model }
            DataManager.shared.model.hiddenApps.removeAll { $0 == model }
        }
        let path = LCPath.bundlePath.appendingPathComponent(folder)
        if fm.fileExists(atPath: path.path) { try fm.removeItem(at: path) }
    }

    // MARK: - Helpers

    static func sha256Hex(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02X", $0) }.joined()
    }
}

/// URLSession download with progress reporting.
final class GDPSDownloader: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let onProgress: (Int64, Int64?, Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private let started = Date()
    private var lastReport = Date.distantPast

    private init(destination: URL, onProgress: @escaping (Int64, Int64?, Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    static func download(from url: URL, to destination: URL,
                         onProgress: @escaping (Int64, Int64?, Double) -> Void) async throws {
        let delegate = GDPSDownloader(destination: destination, onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                delegate.continuation = c
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = Date()
        guard now.timeIntervalSince(lastReport) > 0.1 else { return }
        lastReport = now
        let speed = Double(totalBytesWritten) / max(now.timeIntervalSince(started), 0.001)
        onProgress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil, speed)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(GDPSError("The server answered \(http.statusCode) for this download."))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            finish(nil)
        } catch {
            finish(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(error) }
    }

    private func finish(_ error: Error?) {
        guard let c = continuation else { return }
        continuation = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }
}
