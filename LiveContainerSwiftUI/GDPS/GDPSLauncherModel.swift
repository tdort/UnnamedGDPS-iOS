//
//  GDPSLauncherModel.swift
//  State and actions for the launcher screen. Same rules as the Windows launcher:
//  INSTALL / PLAY / UPDATE / SWITCH TO <build>.
//

import Foundation
import SwiftUI

/// Opens LiveContainer's settings sheet from anywhere (also used by deep links).
final class GDPSRouter: ObservableObject {
    static let shared = GDPSRouter()
    @Published var showSettings = false
}

@MainActor
final class GDPSLauncherModel: ObservableObject {
    enum Action { case none, play, install, update, switchTo }

    @Published var manifest: GDPSManifest?
    @Published var isOffline = false
    @Published var loadError: String?
    @Published var isLoading = false

    @Published var selectedGameId: String?
    @Published var selectedBuildVersion: String?
    @Published var installed: [String: GDPSInstalled] = GDPSStore.loadInstalled()
    @Published var geodeEnabled: [String: Bool] = GDPSStore.geodeEnabled
    @Published var dismissedAnnouncements: Set<String> = GDPSStore.dismissedAnnouncements

    var announcements: [GDPSAnnouncement] {
        (manifest?.announcements ?? []).filter { !$0.isExpired && !dismissedAnnouncements.contains($0.id) }
    }

    func dismiss(_ announcement: GDPSAnnouncement) {
        dismissedAnnouncements.insert(announcement.id)
        GDPSStore.dismissedAnnouncements = dismissedAnnouncements
    }

    // Progress
    @Published var busy = false
    @Published var progressTitle = ""
    @Published var progressDetail = ""
    @Published var progressFraction: Double?
    private var task: Task<Void, Never>?

    @Published var alertMessage: String?

    // MARK: Derived

    var games: [GDPSGame] {
        if let manifest { return manifest.iosGames }
        // Offline with no cache: show whatever is installed so it can still be played.
        return installed.map { id, inst in
            GDPSGame(id: id, name: "GD \(id)", ios: [GDPSBuild(version: inst.version, url: "")])
        }.sorted { $0.id > $1.id }
    }

    var selectedGame: GDPSGame? { games.first { $0.id == selectedGameId } ?? games.first }
    var selectedBuild: GDPSBuild? {
        guard let game = selectedGame else { return nil }
        return game.builds.first { $0.version == selectedBuildVersion } ?? game.latest
    }
    var installedForSelected: GDPSInstalled? { selectedGame.flatMap { installed[$0.id] } }

    var action: Action {
        guard let game = selectedGame, let build = selectedBuild else { return .none }
        guard let inst = installed[game.id] else { return .install }
        if inst.version == build.version { return .play }
        return build == game.latest ? .update : .switchTo
    }

    var actionTitle: String {
        switch action {
        case .play: return "PLAY"
        case .install: return "INSTALL"
        case .update: return "UPDATE"
        case .switchTo: return "SWITCH TO \(selectedBuild?.version ?? "")"
        case .none: return isOffline ? "OFFLINE" : "PLAY"
        }
    }

    var actionEnabled: Bool {
        guard !busy, action != .none else { return false }
        return action == .play || !isOffline
    }

    func status(for game: GDPSGame) -> (text: String, color: Color) {
        guard let inst = installed[game.id] else { return ("Not installed", GDPSTheme.muted) }
        if !inst.pinned, let latest = game.latest, latest.version != inst.version, !isOffline {
            return ("Update available", GDPSTheme.warn)
        }
        return ("Installed · \(inst.version)", GDPSTheme.accent)
    }

    var launcherUpdate: GDPSLauncherRelease? {
        guard let r = manifest?.iosLauncher, gdpsVersionIsNewer(r.version, than: GDPSConfig.launcherVersion) else { return nil }
        return r
    }

    // MARK: Loading

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            var request = URLRequest(url: GDPSConfig.manifestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("UnnamedGDPS-iOS/\(GDPSConfig.launcherVersion)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw GDPSError("The server answered \(http.statusCode).")
            }
            manifest = try JSONDecoder().decode(GDPSManifest.self, from: data)
            try? data.write(to: GDPSStore.cachedManifestURL)
            isOffline = false
            loadError = nil
        } catch {
            isOffline = true
            loadError = error.localizedDescription
            if manifest == nil, let cached = try? Data(contentsOf: GDPSStore.cachedManifestURL) {
                manifest = try? JSONDecoder().decode(GDPSManifest.self, from: cached)
            }
        }
        installed = GDPSStore.loadInstalled()
        select(gameId: selectedGameId ?? GDPSStore.lastGame)
        autoUpdateLauncher()
        autoUpdateGeode()
    }

    /// "mandatory" launcher updates start by themselves (once per version per app start),
    /// when TrollStore or SideStore can install them.
    private var startedLauncherUpdate: String?
    private func autoUpdateLauncher() {
        guard let update = launcherUpdate, update.mandatory == true,
              startedLauncherUpdate != update.version,
              GDPSUpdater.method(for: update) != .downloadPage else { return }
        startedLauncherUpdate = update.version
        GDPSUpdater.start(update)
    }

    // MARK: Geode

    var geodeRelease: GDPSGeodeRelease? { selectedGame?.iosGeode }

    var geodeOn: Bool { selectedGame.map { geodeEnabled[$0.id] ?? false } ?? false }

    /// nil = the checkbox can be used.
    var geodeUnavailableReason: String? {
        guard let game = selectedGame else { return "" }
        return GDPSGeode.unavailableReason(game, installed: installed[game.id])
    }

    var geodeStatusText: String {
        guard let game = selectedGame, let release = game.iosGeode else { return "" }
        if let reason = geodeUnavailableReason { return reason }
        if !geodeOn { return "Off · \(release.version) available" }
        if let v = GDPSGeode.installedVersion(game) {
            return v == release.version ? "On · \(v) · \(GDPSGeode.modeLabel)" : "On · updating to \(release.version)"
        }
        return "On · downloads \(release.version) before playing"
    }

    func setGeode(_ on: Bool) {
        guard let game = selectedGame else { return }
        geodeEnabled[game.id] = on
        GDPSStore.geodeEnabled = geodeEnabled
        if on, geodeUnavailableReason == nil, let release = game.iosGeode, GDPSGeode.needsDownload(game) {
            runGeodeDownload(release, for: game, then: nil)
        } else if let inst = installed[game.id] {
            GDPSGeode.apply(enabled: on && geodeUnavailableReason == nil, game: game, installed: inst)
        }
    }

    /// On startup: any GD version with Geode ticked gets the server's newest loader.
    private func autoUpdateGeode() {
        guard !busy, !isOffline else { return }
        for game in games where geodeEnabled[game.id] == true {
            guard let release = game.iosGeode, GDPSGeode.needsDownload(game),
                  GDPSGeode.unavailableReason(game, installed: installed[game.id]) == nil else { continue }
            runGeodeDownload(release, for: game, then: nil)
            return // one at a time; the next one is picked up on the next start
        }
    }

    private func runGeodeDownload(_ release: GDPSGeodeRelease, for game: GDPSGame, then: (@MainActor () -> Void)?) {
        guard !busy else { return }
        busy = true
        progressTitle = "Downloading Geode \(release.version)…"
        progressDetail = ""
        progressFraction = nil
        task = Task {
            do {
                try await GDPSGeode.download(release, for: game) { [weak self] stage in
                    Task { @MainActor in self?.show(stage) }
                }
                if let inst = installed[game.id] {
                    GDPSGeode.apply(enabled: geodeEnabled[game.id] == true, game: game, installed: inst)
                }
                busy = false
                task = nil
                then?()
                return
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                alertMessage = "Geode: " + error.localizedDescription
            }
            busy = false
            task = nil
        }
    }

    func select(gameId: String?) {
        let game = games.first { $0.id == gameId } ?? games.first
        selectedGameId = game?.id
        GDPSStore.lastGame = game?.id
        // Pinned players stay on their build; everyone else is offered the latest.
        if let game, let inst = installed[game.id], inst.pinned, game.builds.contains(where: { $0.version == inst.version }) {
            selectedBuildVersion = inst.version
        } else {
            selectedBuildVersion = game?.latest?.version
        }
    }

    // MARK: Actions

    func performAction() {
        guard let game = selectedGame, let build = selectedBuild else { return }
        switch action {
        case .play:
            guard let inst = installed[game.id] else { return }
            let wantGeode = geodeOn && geodeUnavailableReason == nil
            let start: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                self.busy = true
                self.progressTitle = "Starting…"
                self.progressDetail = ""
                self.progressFraction = nil
                Task {
                    do {
                        // Our Geode mod goes in (and on) before Geode's mods are looked at.
                        if wantGeode { await GDPSGeode.installMod(game: game, installed: inst) }
                        // Patch GD for JIT-less Geode, or put the original executable back.
                        try await GDPSGeodeJITLess.prepare(game: game, installed: inst, geodeOn: wantGeode) { [weak self] text in
                            self?.progressTitle = text
                        }
                        GDPSGeode.apply(enabled: wantGeode, game: game, installed: inst)
                        self.busy = false
                        try await GDPSInstaller.launch(folder: inst.folder)
                    } catch {
                        self.busy = false
                        self.alertMessage = error.localizedDescription
                    }
                }
            }
            if wantGeode, let release = game.iosGeode, GDPSGeode.needsDownload(game), !isOffline {
                runGeodeDownload(release, for: game, then: start)
            } else {
                start()
            }
        case .install, .update, .switchTo:
            startInstall(game: game, build: build)
        case .none:
            break
        }
    }

    private func startInstall(game: GDPSGame, build: GDPSBuild) {
        guard !busy else { return }
        busy = true
        progressTitle = "Downloading \(game.name) \(build.version)…"
        progressDetail = ""
        progressFraction = nil
        let pinned = build != game.latest

        task = Task {
            do {
                try await GDPSInstaller.install(game: game, build: build) { [weak self] stage in
                    Task { @MainActor in self?.show(stage) }
                }
                installed[game.id] = GDPSInstalled(version: build.version,
                                                   folder: GDPSInstaller.folderName(for: game),
                                                   pinned: pinned)
                GDPSStore.saveInstalled(installed)
                if let inst = installed[game.id] {
                    GDPSGeode.apply(enabled: geodeEnabled[game.id] == true && GDPSGeode.unavailableReason(game, installed: inst) == nil,
                                    game: game, installed: inst)
                }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                alertMessage = error.localizedDescription
            }
            busy = false
            task = nil
        }
    }

    private func show(_ stage: GDPSInstallStage) {
        guard busy else { return }
        switch stage {
        case let .downloading(received, total, speed):
            if let total {
                progressFraction = Double(received) / Double(total)
                progressDetail = "\(Self.bytes(received)) / \(Self.bytes(total)) · \(Self.bytes(Int64(speed)))/s"
            } else {
                progressFraction = nil
                progressDetail = "\(Self.bytes(received)) · \(Self.bytes(Int64(speed)))/s"
            }
        case let .extracting(fraction):
            progressTitle = "Unpacking…"
            progressDetail = ""
            progressFraction = fraction
        case let .signing(fraction):
            progressTitle = "Preparing the game…"
            progressDetail = ""
            progressFraction = fraction
        }
    }

    func cancel() {
        task?.cancel()
    }

    func uninstallSelected() {
        guard let game = selectedGame, let inst = installed[game.id] else { return }
        do {
            try GDPSInstaller.uninstall(folder: inst.folder)
            GDPSGeode.remove(game)
            installed[game.id] = nil
            GDPSStore.saveInstalled(installed)
            select(gameId: game.id)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}
