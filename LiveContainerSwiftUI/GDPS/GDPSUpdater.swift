//
//  GDPSUpdater.swift
//  Updating the launcher itself. A sideloaded iOS app can't replace its own bundle, so the
//  new .ipa is handed to the installer that can: TrollStore or SideStore (which signs it with
//  the player's Apple ID). Players who use a computer tool (iloader, Sideloadly…) get the
//  download page instead.
//

import UIKit

enum GDPSUpdater {
    enum Method { case trollStore, sideStore, downloadPage }

    /// This build has SideStore built in (UnnamedGDPS+SideStore.ipa).
    static var hasBuiltInSideStore: Bool {
        FileManager.default.fileExists(atPath: Bundle.main.bundlePath + "/Frameworks/SideStoreApp.framework")
    }

    @MainActor
    static func method(for release: GDPSLauncherRelease) -> Method {
        if GDPSInstaller.isTrollStore, (release.tipa ?? release.ipa) != nil { return .trollStore }
        if (release.sideStoreIpa ?? release.ipa) != nil,
           hasBuiltInSideStore || UIApplication.shared.canOpenURL(URL(string: "sidestore://")!) {
            return .sideStore
        }
        return .downloadPage
    }

    @MainActor
    static func buttonTitle(for release: GDPSLauncherRelease) -> String? {
        switch method(for: release) {
        case .trollStore, .sideStore: return "Update"
        case .downloadPage: return release.url == nil ? nil : "Get it"
        }
    }

    /// Returns false if there was nothing to open.
    @MainActor @discardableResult
    static func start(_ release: GDPSLauncherRelease) -> Bool {
        let target: String?
        switch method(for: release) {
        case .trollStore:
            target = (release.tipa ?? release.ipa).map { "apple-magnifier://install?url=\(encode($0))" }
        case .sideStore:
            // The +SideStore build needs its own variant so SideStore stays inside the update.
            let ipa = hasBuiltInSideStore ? (release.sideStoreIpa ?? release.ipa) : (release.ipa ?? release.sideStoreIpa)
            target = ipa.map { "sidestore://install?url=\(encode($0))" }
        case .downloadPage:
            target = release.url
        }
        guard let target, let url = URL(string: target) else { return false }
        UIApplication.shared.open(url)
        return true
    }

    private static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }
}
