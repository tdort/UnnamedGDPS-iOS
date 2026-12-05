//
//  GDPSLauncherView.swift
//  The main screen, styled like the Windows launcher.
//

import SwiftUI

struct GDPSLauncherView: View {
    @StateObject private var model = GDPSLauncherModel()
    @ObservedObject private var router = GDPSRouter.shared
    @EnvironmentObject private var sharedModel: SharedModel
    @Environment(\.openURL) private var openURL
    @State private var confirmUninstall = false

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    banners
                    ForEach(model.announcements) { announcementCard($0) }
                    versionPicker
                    hero
                    buildRow
                    notes
                    footerLinks
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 16)
            }
            .refreshable { await model.load() }
            bottomBar
        }
        .background(GDPSTheme.bg.ignoresSafeArea())
        .foregroundColor(GDPSTheme.text)
        .preferredColorScheme(.dark)
        .task { await model.load() }
        .sheet(isPresented: $router.showSettings) {
            LCSettingsView()
                .environmentObject(DataManager.shared.model)
                .environmentObject(LCAppSortManager.shared)
                .onAppear { sharedModel.selectedTab = .settings }
                .onDisappear { sharedModel.selectedTab = .apps }
        }
        .alert(GDPSConfig.name, isPresented: Binding(get: { model.alertMessage != nil },
                                                   set: { if !$0 { model.alertMessage = nil } })) {
            if model.alertMessage?.contains("One-time setup") == true {
                Button("Open Settings") { router.showSettings = true }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alertMessage ?? "")
        }
        .confirmationDialog("Delete \(model.selectedGame?.name ?? "this version")?",
                            isPresented: $confirmUninstall, titleVisibility: .visible) {
            Button("Delete version and its save data", role: .destructive) { model.uninstallSelected() }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Image("GDPSLogo")
                .resizable()
                .interpolation(.high)
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(GDPSConfig.name).font(.system(size: 16, weight: .bold))
                Text("v\(GDPSConfig.launcherVersion)" + (GDPSInstaller.runMode.map { " · \($0)" } ?? ""))
                    .font(.system(size: 11)).foregroundColor(GDPSTheme.muted).lineLimit(1)
            }
            Spacer()
            if UserDefaults.sideStoreExist() {
                // Built-in SideStore (UnnamedGDPS+SideStore build): refresh apps, account, certificate.
                Button { LCUtils.openSideStore(delegate: GDPSAppModelDelegate.shared) } label: {
                    IconImageView(icon: BuiltInSideStoreAppInfo.shared.iconIsDarkIcon(false))
                        .frame(width: 26, height: 26)
                        .frame(width: 38, height: 38)
                        .background(GDPSTheme.card)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(GDPSTheme.border))
                }
                .buttonStyle(.plain)
                .disabled(model.busy)
            }
            iconButton("arrow.clockwise") { Task { await model.load() } }
                .disabled(model.busy || model.isLoading)
            iconButton("gearshape.fill") { router.showSettings = true }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(GDPSTheme.panel.ignoresSafeArea(edges: .top))
        .overlay(Rectangle().fill(GDPSTheme.border).frame(height: 1), alignment: .bottom)
    }

    private func iconButton(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(GDPSTheme.muted)
                .frame(width: 38, height: 38)
                .background(GDPSTheme.card)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(GDPSTheme.border))
        }
        .buttonStyle(.plain)
    }

    // MARK: Banners

    @ViewBuilder private var banners: some View {
        if let update = model.launcherUpdate {
            banner(icon: "arrow.down.circle.fill", color: GDPSTheme.warn, bg: Color(hex: 0x2A2410),
                   text: "Launcher \(update.version) is available" + (update.notes.map { " · \($0)" } ?? ""),
                   button: GDPSUpdater.buttonTitle(for: update)) {
                GDPSUpdater.start(update)
            }
        }
        if !GDPSInstaller.canLaunch {
            banner(icon: "key.fill", color: GDPSTheme.warn, bg: Color(hex: 0x2A2410),
                   text: GDPSInstaller.jitAllowedOnThisIOS
                       ? "One-time setup: import the signing certificate, or pick StikDebug as the JIT method."
                       : "One-time setup: import the signing certificate so games can run.",
                   button: "Set up") { router.showSettings = true }
        }
        if model.isOffline {
            banner(icon: "wifi.exclamationmark", color: GDPSTheme.danger, bg: Color(hex: 0x2A1216),
                   text: "Can't reach the server. Installed versions still work.",
                   button: "Retry") { Task { await model.load() } }
        }
    }

    private func banner(icon: String, color: Color, bg: Color, text: String, button: String?, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundColor(color)
            Text(text).font(.system(size: 12, weight: .medium)).foregroundColor(color).lineLimit(2)
            Spacer(minLength: 4)
            if let button {
                Button(button, action: action)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(color)
                    .foregroundColor(Color(hex: 0x1D1600))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(bg)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(color.opacity(0.8)))
    }

    // MARK: Announcements

    private func announcementCard(_ a: GDPSAnnouncement) -> some View {
        let (icon, color): (String, Color) = {
            switch a.style?.lowercased() {
            case "warning": return ("exclamationmark.triangle.fill", GDPSTheme.warn)
            case "event": return ("sparkles", Color(hex: 0xB78CFF))
            default: return ("megaphone.fill", GDPSTheme.accent)
            }
        }()
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(color)
                .frame(width: 22)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                if let title = a.title, !title.isEmpty {
                    Text(title).font(.system(size: 14, weight: .bold))
                }
                Text(a.message)
                    .font(.system(size: 13))
                    .foregroundColor(GDPSTheme.soft)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = a.linkURL {
                    Button { openURL(url) } label: {
                        HStack(spacing: 5) {
                            Text(a.linkText?.isEmpty == false ? a.linkText! : "Open")
                            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold))
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(GDPSTheme.accentText)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(color)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            if a.dismissible != false {
                Button { withAnimation { model.dismiss(a) } } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(GDPSTheme.muted)
                        .frame(width: 26, height: 26)
                        .background(GDPSTheme.card)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(GDPSTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color.opacity(0.45)))
    }

    // MARK: Version picker (the sidebar on Windows)

    private var versionPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("VERSIONS").font(.system(size: 10, weight: .bold)).foregroundColor(GDPSTheme.muted)
            if model.games.isEmpty {
                Text(model.isLoading ? "Loading…" : "No iOS versions published yet.")
                    .font(.system(size: 13)).foregroundColor(GDPSTheme.muted)
                    .padding(.vertical, 6)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.games) { game in versionChip(game) }
                    }
                }
            }
        }
    }

    private func versionChip(_ game: GDPSGame) -> some View {
        let selected = model.selectedGame?.id == game.id
        let status = model.status(for: game)
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { model.select(gameId: game.id) }
        } label: {
            HStack(spacing: 10) {
                Text(game.badge)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(GDPSTheme.accentText)
                    .frame(width: 34, height: 34)
                    .background(Color(manifestHex: game.color) ?? GDPSTheme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(game.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(status.color).frame(width: 6, height: 6)
                        Text(status.text).font(.system(size: 10)).foregroundColor(GDPSTheme.muted)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(selected ? GDPSTheme.card : GDPSTheme.panel)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(selected ? GDPSTheme.accent : GDPSTheme.border, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .disabled(model.busy)
    }

    // MARK: Hero

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Color(hex: 0x1E3A2A), Color(hex: 0x1A1D2B)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let s = model.selectedGame?.image, let url = URL(string: s) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { Color.clear }
                }
            }
            LinearGradient(colors: [GDPSTheme.bg.opacity(0), GDPSTheme.bg.opacity(0.9)], startPoint: .init(x: 0.5, y: 0.2), endPoint: .bottom)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.selectedGame?.name ?? (model.isOffline ? "Offline" : "No versions yet"))
                    .font(.system(size: 24, weight: .bold)).lineLimit(1)
                if let d = model.selectedGame?.description, !d.isEmpty {
                    Text(d).font(.system(size: 12)).foregroundColor(GDPSTheme.soft).lineLimit(2)
                }
                HStack(spacing: 6) {
                    if model.selectedGame != nil { pill(installedText.text, color: installedText.color) }
                    if let news = model.manifest?.news, !news.isEmpty { pill(news, color: GDPSTheme.soft) }
                }
                .padding(.top, 6)
            }
            .padding(16)
        }
        .frame(height: 170)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var installedText: (text: String, color: Color) {
        guard let game = model.selectedGame, let inst = model.installedForSelected else { return ("Not installed", GDPSTheme.muted) }
        if !inst.pinned, let latest = game.latest, latest.version != inst.version, !model.isOffline {
            return ("Installed \(inst.version) → update \(latest.version)", GDPSTheme.warn)
        }
        return ("Installed: \(inst.version)" + (inst.pinned ? " (kept)" : ""), GDPSTheme.accent)
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(color)
            .lineLimit(1)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Color.black.opacity(0.3))
            .clipShape(Capsule())
    }

    // MARK: Build picker

    private var buildRow: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(Array((model.selectedGame?.builds ?? []).enumerated()), id: \.element.id) { index, build in
                    Button {
                        model.selectedBuildVersion = build.version
                    } label: {
                        let tags = [index == 0 ? "latest" : nil,
                                    model.installedForSelected?.version == build.version ? "installed" : nil].compactMap { $0 }
                        if model.selectedBuild == build {
                            Label(build.label + (tags.isEmpty ? "" : "  (\(tags.joined(separator: ", ")))"), systemImage: "checkmark")
                        } else {
                            Text(build.label + (tags.isEmpty ? "" : "  (\(tags.joined(separator: ", ")))"))
                        }
                    }
                }
            } label: {
                HStack {
                    Text("Build").font(.system(size: 12)).foregroundColor(GDPSTheme.muted)
                    Text(model.selectedBuild?.label ?? "—").font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if model.selectedBuild == model.selectedGame?.latest, model.selectedBuild != nil {
                        Text("latest").font(.system(size: 10, weight: .semibold)).foregroundColor(GDPSTheme.accent)
                    }
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundColor(GDPSTheme.muted)
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(GDPSTheme.card)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(GDPSTheme.border))
            }
            .disabled(model.busy || (model.selectedGame?.builds.count ?? 0) < 2)

            if model.installedForSelected != nil {
                iconButton("trash") { confirmUninstall = true }
                    .disabled(model.busy)
            }
        }
    }

    // MARK: Notes

    private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("WHAT'S NEW").font(.system(size: 10, weight: .bold)).foregroundColor(GDPSTheme.muted)
            Text((model.selectedBuild?.notes).flatMap { $0.isEmpty ? nil : $0 } ?? "No notes for this build.")
                .font(.system(size: 13))
                .foregroundColor(GDPSTheme.soft)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(GDPSTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder private var footerLinks: some View {
        if GDPSConfig.discordURL != nil || GDPSConfig.websiteURL != nil {
            HStack(spacing: 16) {
                if let url = GDPSConfig.discordURL { Button("Discord") { openURL(url) } }
                if let url = GDPSConfig.websiteURL { Button("Website") { openURL(url) } }
                Spacer()
                Text("Powered by LiveContainer").foregroundColor(GDPSTheme.muted.opacity(0.6))
            }
            .font(.system(size: 12))
            .foregroundColor(GDPSTheme.muted)
        }
    }

    // MARK: Geode checkbox

    private var geodeToggle: some View {
        let unavailable = model.geodeUnavailableReason != nil
        let on = model.geodeOn && !unavailable
        return Button {
            model.setGeode(!model.geodeOn)
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(on ? GDPSTheme.accent : GDPSTheme.card)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(on ? GDPSTheme.accent : GDPSTheme.border, lineWidth: 1)
                    if on {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundColor(GDPSTheme.accentText)
                    }
                }
                .frame(width: 20, height: 20)
                Text("Geode").font(.system(size: 14, weight: .semibold))
                Text(model.geodeStatusText)
                    .font(.system(size: 11))
                    .foregroundColor(unavailable ? GDPSTheme.warn : GDPSTheme.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.busy || unavailable)
        .opacity(unavailable ? 0.7 : 1)
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if model.geodeRelease != nil {
                geodeToggle
            }
            if model.busy {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(model.progressTitle).lineLimit(1)
                        Spacer()
                        Text(model.progressDetail).lineLimit(1)
                    }
                    .font(.system(size: 11))
                    .foregroundColor(GDPSTheme.muted)
                    if let f = model.progressFraction {
                        ProgressView(value: f).tint(GDPSTheme.accent)
                    } else {
                        ProgressView(value: 0.3).tint(GDPSTheme.accent).opacity(0.5)
                    }
                }
            }
            HStack(spacing: 8) {
                if model.busy {
                    Button { model.cancel() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(GDPSTheme.muted)
                            .frame(width: 52, height: 52)
                            .background(GDPSTheme.card)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                Button { model.performAction() } label: {
                    Text(model.busy ? "WORKING…" : model.actionTitle)
                        .font(.system(size: 17, weight: .heavy))
                        .foregroundColor(GDPSTheme.accentText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(GDPSTheme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .opacity(model.actionEnabled ? 1 : 0.4)
                }
                .buttonStyle(.plain)
                .disabled(!model.actionEnabled)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(GDPSTheme.panel.ignoresSafeArea(edges: .bottom))
        .overlay(Rectangle().fill(GDPSTheme.border).frame(height: 1), alignment: .top)
    }
}
