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
            Task {
                do { try await GDPSInstaller.launch(folder: inst.folder) }
                catch { alertMessage = error.localizedDescription }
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
