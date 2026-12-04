//
//  GDPSConfig.swift
//  Unnamed GDPS launcher (built on LiveContainer)
//
//  Everything you need to brand the launcher lives in this file.
//

import SwiftUI

enum GDPSConfig {
    /// Shown at the top of the launcher.
    static let name = "Unnamed GDPS"

    /// Version of THIS launcher app, read from Info.plist (CFBundleShortVersionString in
    /// LiveContainer/Info.plist). Raise it there for every release, and put the same number in
    /// manifest.json → "iosLauncher" → "version" to tell players to update.
    static let launcherVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"

    /// The same manifest.json the Windows launcher uses. iOS builds go in each game's "ios" list.
    static let manifestURL = URL(string: "https://unnamedgdps.cc.cd/launcher/manifest.json")!

    /// Optional links (nil hides the button).
    static let discordURL: URL? = nil
    static let websiteURL: URL? = URL(string: "https://unnamedgdps.cc.cd")
}

/// Colours copied from the Windows launcher so both look the same.
enum GDPSTheme {
    static let bg = Color(hex: 0x0F1117)
    static let panel = Color(hex: 0x171A23)
    static let card = Color(hex: 0x1F2330)
    static let border = Color(hex: 0x2B3040)
    static let text = Color(hex: 0xECEEF4)
    static let muted = Color(hex: 0x8A90A3)
    static let soft = Color(hex: 0xC9CDD8)
    static let accent = Color(hex: 0x4CD964)
    static let accentText = Color(hex: 0x0B1A0F)
    static let warn = Color(hex: 0xFFC83D)
    static let danger = Color(hex: 0xFF5C6C)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    /// Parses "#RRGGBB" from the manifest; nil if it isn't a valid colour.
    init?(manifestHex: String?) {
        guard var s = manifestHex?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }
}
