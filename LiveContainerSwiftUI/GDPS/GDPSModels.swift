//
//  GDPSModels.swift
//  The manifest.json format (shared with the Windows launcher) and what is installed locally.
//

import Foundation
import CryptoKit

struct GDPSManifest: Decodable {
    var news: String?
    var iosLauncher: GDPSLauncherRelease?
    var announcements: [GDPSAnnouncement] = []
    var games: [GDPSGame] = []

    enum CodingKeys: String, CodingKey { case news, iosLauncher, announcements, games }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        news = try c.decodeIfPresent(String.self, forKey: .news)
        iosLauncher = try c.decodeIfPresent(GDPSLauncherRelease.self, forKey: .iosLauncher)
        // A broken announcement shouldn't break the whole manifest.
        announcements = ((try? c.decodeIfPresent([Failable<GDPSAnnouncement>].self, forKey: .announcements)) ?? [])
            .compactMap(\.value)
        games = try c.decodeIfPresent([GDPSGame].self, forKey: .games) ?? []
    }

    /// Only GD versions that have at least one iOS build are shown on iOS.
    var iosGames: [GDPSGame] { games.filter { !($0.ios ?? []).isEmpty } }
}

/// One entry of "announcements". Only "message" is required:
///   {
///     "id": "event-dec",                  // optional; used to remember dismissals
///     "title": "Christmas event",         // optional
///     "message": "Double stars all week!",
///     "style": "event",                   // optional: "info" (default), "event", "warning"
///     "link": "https://discord.gg/...",   // optional: shows a button
///     "linkText": "Join Discord",         // optional, default "Open"
///     "dismissible": true,                // optional, default true
///     "until": "2026-12-31"               // optional: hidden after this date
///   }
struct GDPSAnnouncement: Decodable, Identifiable, Hashable {
    var rawId: String?
    var title: String?
    var message: String
    var style: String?
    var link: String?
    var linkText: String?
    var dismissible: Bool?
    var until: String?

    enum CodingKeys: String, CodingKey {
        case rawId = "id", title, message, style, link, linkText, dismissible, until
    }

    /// Stable id: the given one, or one derived from the text (so editing the text shows it again).
    var id: String {
        if let rawId, !rawId.isEmpty { return rawId }
        // Stable across launches (Swift's hashValue isn't).
        let digest = SHA256.hash(data: Data("\(title ?? "")|\(message)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    var linkURL: URL? { link.flatMap { $0.isEmpty ? nil : URL(string: $0) } }

    var isExpired: Bool {
        guard let until, !until.isEmpty else { return false }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard let end = f.date(from: String(until.prefix(10))) else { return false }
        // Visible through the whole "until" day.
        return Date() >= end.addingTimeInterval(24 * 60 * 60)
    }
}

/// Decodes an element, or nil if it's malformed.
struct Failable<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// "iosLauncher": tells players a newer version of this app exists, and how to get it.
/// iOS apps can't overwrite themselves, so the update is handed to whatever installed the app:
///   - TrollStore  → "tipa" (or "ipa"), installed in place via apple-magnifier://install
///   - SideStore   → "sideStoreIpa" (or "ipa"), installed via sidestore://install
///   - otherwise   → "url" (a download page) is opened
struct GDPSLauncherRelease: Decodable {
    var version: String
    var url: String?
    var ipa: String?
    var sideStoreIpa: String?
    var tipa: String?
    var notes: String?
    /// Start the update as soon as the launcher opens (TrollStore/SideStore only).
    var mandatory: Bool?
}

struct GDPSGame: Decodable, Identifiable, Hashable {
    var id: String
    var name: String
    var description: String?
    var image: String?
    var color: String?
    /// iOS builds of your client for this GD version, newest first. Each "url" points to an .ipa.
    var ios: [GDPSBuild]?
    /// Optional Geode loader for this GD version, served from your own server.
    var iosGeode: GDPSGeodeRelease?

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

/// "iosGeode": the Geode loader for one GD version.
/// "url" may point to Geode.ios.dylib itself, or to a .zip that contains it
/// (e.g. Geode's own geode-vX.Y.Z-ios.zip).
struct GDPSGeodeRelease: Decodable, Hashable {
    var version: String
    var url: String
    var sha256: String?
    /// GD version this loader is built for, e.g. "2.2091". If set and the installed
    /// game is a different version, the Geode checkbox is disabled.
    var gd: String?
    /// Our own Geode mod (the server's additions): always installed and turned on with Geode.
    var mod: GDPSGeodeMod?
}

struct GDPSGeodeMod: Decodable, Hashable {
    var version: String
    var url: String
    var sha256: String?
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
    private static let geodeEnabledKey = "GDPSGeodeEnabled"
    private static let geodeVersionKey = "GDPSGeodeVersion"

    /// Per GD version: did the player tick "Geode"?
    static var geodeEnabled: [String: Bool] {
        get { UserDefaults.standard.dictionary(forKey: geodeEnabledKey) as? [String: Bool] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: geodeEnabledKey) }
    }

    /// Per GD version: which Geode loader version is installed.
    static var geodeVersions: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: geodeVersionKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: geodeVersionKey) }
    }

    /// Which version of our Geode mod is downloaded, per game.
    static var geodeModVersions: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "GDPSGeodeModVersions") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "GDPSGeodeModVersions") }
    }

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
    private static let dismissedKey = "GDPSDismissedAnnouncements"

    static var dismissedAnnouncements: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: dismissedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: dismissedKey) }
    }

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
