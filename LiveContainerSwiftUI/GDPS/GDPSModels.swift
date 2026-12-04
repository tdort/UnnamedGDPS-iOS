//
//  GDPSModels.swift
//  The manifest.json format (shared with the Windows launcher) and what is installed locally.
//

import Foundation

struct GDPSManifest: Decodable {
    var news: String?
    var iosLauncher: GDPSLauncherRelease?
    var games: [GDPSGame] = []

    enum CodingKeys: String, CodingKey { case news, iosLauncher, games }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        news = try c.decodeIfPresent(String.self, forKey: .news)
        iosLauncher = try c.decodeIfPresent(GDPSLauncherRelease.self, forKey: .iosLauncher)
        games = try c.decodeIfPresent([GDPSGame].self, forKey: .games) ?? []
    }

    /// Only GD versions that have at least one iOS build are shown on iOS.
    var iosGames: [GDPSGame] { games.filter { !($0.ios ?? []).isEmpty } }
}

/// "iosLauncher": tells players a newer version of this app exists.
/// The app can't replace itself on iOS, so "url" should be where they get it
/// (a sideloading source, or your download page).
struct GDPSLauncherRelease: Decodable {
    var version: String
    var url: String?
    var notes: String?
}

struct GDPSGame: Decodable, Identifiable, Hashable {
    var id: String
    var name: String
    var description: String?
    var image: String?
    var color: String?
    /// iOS builds of your client for this GD version, newest first. Each "url" points to an .ipa.
    var ios: [GDPSBuild]?

    var builds: [GDPSBuild] { ios ?? [] }
    var latest: GDPSBuild? { builds.first }
    var badge: String { String(id.prefix(4)) }
}

struct GDPSBuild: Decodable, Hashable, Identifiable {
    var version: String
    var date: String?
    var url: String
    var sha256: String?
    var size: Int64?
    var notes: String?

    var id: String { version }
    var label: String { date.map { "\(version)  ·  \($0)" } ?? version }
}

/// One installed GD version. Saved in UserDefaults.
struct GDPSInstalled: Codable, Hashable {
    var version: String
    /// Folder name of the .app inside LiveContainer's Applications folder.
    var folder: String
    /// True if the player picked an older build on purpose; then we don't nag them to update.
    var pinned: Bool
}

enum GDPSStore {
    private static let installedKey = "GDPSInstalled"
    private static let lastGameKey = "GDPSLastGame"

    static func loadInstalled() -> [String: GDPSInstalled] {
        guard let data = UserDefaults.standard.data(forKey: installedKey),
              let dict = try? JSONDecoder().decode([String: GDPSInstalled].self, from: data) else { return [:] }
        // Forget versions whose app folder no longer exists.
        return dict.filter { FileManager.default.fileExists(atPath: LCPath.bundlePath.appendingPathComponent($0.value.folder).path) }
    }

    static func saveInstalled(_ dict: [String: GDPSInstalled]) {
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: installedKey)
        }
    }

    static var lastGame: String? {
        get { UserDefaults.standard.string(forKey: lastGameKey) }
        set { UserDefaults.standard.set(newValue, forKey: lastGameKey) }
    }

    /// Cached copy of the last manifest, so the launcher works offline.
    static var cachedManifestURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("gdps-manifest.json")
    }
}

/// Compares "1.2.10" > "1.2.9" properly.
func gdpsVersionIsNewer(_ a: String, than b: String) -> Bool {
    let pa = a.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
    let pb = b.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
    for i in 0..<max(pa.count, pb.count) {
        let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
        if x != y { return x > y }
    }
    return false
}
