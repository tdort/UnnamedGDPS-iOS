# Unnamed GDPS — iOS launcher

The iOS version of the Unnamed GDPS launcher. It looks and works like the Windows launcher, with a list of GD versions, a build picker, and INSTALL / UPDATE / SWITCH / PLAY. The difference is that it runs the game **inside itself**, using [LiveContainer](https://github.com/LiveContainer/LiveContainer)'s engine. Players sideload one app and never have to sideload the game.

How it works:
1. The launcher reads the same `manifest.json` as the Windows launcher.
2. When a player taps INSTALL, it downloads that build's `.ipa`, checks its SHA-256, unpacks it into its own storage, and signs it.
3. PLAY restarts the launcher straight into the game.

> Built on LiveContainer (AGPL-3.0). This app is AGPL-3.0 too, so **this repository must stay public**, and LiveContainer's license and credits must stay in it.

---

## Building

Builds run on GitHub Actions (`.github/workflows/build.yml`) using GitHub's Xcode 27 Mac runner.

- **Every push to `main`:** open the run in the **Actions** tab and download `UnnamedGDPS.ipa` / `UnnamedGDPS+SideStore.ipa` from **Artifacts**.
- **A release:** raise `CFBundleShortVersionString` in `LiveContainer/Info.plist` and push to `main`. When the build finishes, it publishes a GitHub Release `v<version>` with all three files (pushing a tag like `v1.2.0` works too). Then put the same version in `manifest.json` → `iosLauncher` so players get the update.

Two files are built:

| File | For |
|---|---|
| `UnnamedGDPS+SideStore.ipa` | **Most players.** Has SideStore built in, so the 7-day refresh and certificate setup happen inside the app. |
| `UnnamedGDPS.ipa` | Players who already use SideStore or AltStore separately. |
| `UnnamedGDPS.tipa` | Jailbroken phones or TrollStore (installs with TrollStore; games run with JIT, no certificate or 7-day refresh). |

## Branding

- **Name, manifest URL, links:** `LiveContainerSwiftUI/GDPS/GDPSConfig.swift`
- **Version:** `CFBundleShortVersionString` in `LiveContainer/Info.plist` (currently 1.0.0). The launcher reads it from there.
- **Bundle ID:** `com.unnamedgdps.ioslauncher`, set by `LIVECONTAINER_BUNDLE_IDENTIFIER` in `xcconfigs/Global.xcconfig`. The keychain groups in `entitlements.xml` and a few engine files are derived from it, so change them all together if you ever change it.
- **Colours:** `GDPSTheme` in the same file (matches the Windows launcher)
- **Icon + in-app logo:** `python3 GDPSTools/make_icons.py path/to/logo.png` (a square PNG, 1024×1024 is best)
- **Home-screen name:** `CFBundleDisplayName` in `LiveContainer/Info.plist`

## manifest.json: iOS fields

Add an `"ios"` list to each GD version that has an iOS build (newest first). The Windows launcher ignores these fields, and the iOS launcher ignores `"builds"`.

```json
{
  "iosLauncher": {
    "version": "1.1.0",
    "url": "https://github.com/tdort/UnnamedGDPS-iOS/releases/latest",
    "ipa": "https://github.com/tdort/UnnamedGDPS-iOS/releases/latest/download/UnnamedGDPS.ipa",
    "sideStoreIpa": "https://github.com/tdort/UnnamedGDPS-iOS/releases/latest/download/UnnamedGDPS+SideStore.ipa",
    "tipa": "https://github.com/tdort/UnnamedGDPS-iOS/releases/latest/download/UnnamedGDPS.tipa",
    "notes": "StikDebug JIT, JIT-less Geode",
    "mandatory": false
  },
  "games": [
    {
      "id": "2.2",
      "name": "Geometry Dash 2.2",
      "image": "https://unnamedgdps.cc.cd/launcher/images/2.2.png",
      "color": "#4CD964",
      "builds": [ "... Windows builds ..." ],
      "ios": [
        {
          "version": "1.1",
          "date": "2026-12-04",
          "url": "https://unnamedgdps.cc.cd/launcher/files/gdps-2.2-1.1.ipa",
          "sha256": "HASH OF THE .ipa",
          "notes": "- Fixed song downloads"
        }
      ]
    }
  ]
}
```

- `announcements` (optional) shows cards at the top of the launcher. Only `message` is required:
  ```json
  "announcements": [
    {
      "id": "xmas-2026",
      "title": "Christmas event",
      "message": "Double stars on all daily levels until the 31st!",
      "style": "event",
      "link": "https://discord.gg/yourserver",
      "linkText": "Join Discord",
      "dismissible": true,
      "until": "2026-12-31"
    },
    { "message": "Server maintenance tonight 22:00–23:00.", "style": "warning" }
  ]
  ```
  - `style`: `info` (green, default), `event` (purple) or `warning` (yellow).
  - `link` / `linkText`: an optional button. Leave `link` out and there's no button.
  - `dismissible`: players can close it with ×, and it stays closed. Set `false` for announcements that must stay.
  - `until`: optional last day it's shown (`YYYY-MM-DD`).
  - `id`: optional. A closed announcement stays closed until you change its `id`, or its text if it has no `id`.
- `iosGeode` (optional, per GD version) adds a **Geode** checkbox above the PLAY button. It's served from your own server:
  ```json
  "iosGeode": {
    "version": "v4.10.0",
    "gd": "2.2091",
    "url": "https://unnamedgdps.cc.cd/launcher/files/geode-ios.zip",
    "sha256": "HASH OF THAT FILE"
  }
  ```
  `url` can be `Geode.ios.dylib` itself, or a zip containing it (like Geode's own `geode-vX-ios.zip`). `gd` is the GD version the loader was built for; if the installed game doesn't match, the checkbox is disabled. Raise `version` to push an update: players with Geode ticked get it automatically the next time they open the launcher or press PLAY.
- `iosLauncher` shows an "update available" banner when its `version` is higher than the app's version. The **Update** button installs it through whatever the player uses: **TrollStore** (`tipa`) and **SideStore** (`sideStoreIpa` for the +SideStore build, `ipa` otherwise) install it directly. Everyone else (iloader, Sideloadly…) gets `url`, the download page. With `"mandatory": true` the TrollStore/SideStore update starts as soon as the launcher opens. The `releases/latest/download/...` links always point at the newest GitHub release, so you only need to change `version` and `notes` for each release.
- Each `ios[].url` must be an **.ipa** of your GD client that's already pointed at your server.
- Get the hash with `tools\hash.ps1` from the Windows launcher project, same as for the zips.

## Installing (for players)

1. Install **`UnnamedGDPS+SideStore.ipa`** with SideStore, AltStore or Sideloadly (iOS 15 or newer).
2. Open it. The first time, tap **Set up** on the yellow banner (or the gear icon), then import the certificate (*Import certificate from SideStore/AltStore*). This lets the launcher sign the game.
3. Pick a version and tap **INSTALL**, then **PLAY**.

With a free Apple ID the app must be refreshed every 7 days. The +SideStore build can do this itself.

**App IDs:** each build uses **1 App ID** (free Apple IDs get 10 per week). LiveContainer's app extensions (multitasking windows, home-screen shortcuts, share-to-install) and SideStore's widget are removed at build time because the launcher doesn't use them.

**StikDebug:** in Settings (gear icon), pick **StikDebug** as the JIT method. PLAY then hands over to StikDebug, which restarts the launcher with JIT and starts the game. Start games from the launcher's PLAY button, not by enabling JIT in StikDebug yourself.
- **iOS 15–18:** no certificate needed, and Geode runs in full JIT mode.
- **iOS 26+:** LiveContainer always needs the certificate too; with it imported, PLAY uses StikDebug for JIT. Geode keeps using JIT-less pre-patching there.

**Built-in SideStore (`UnnamedGDPS+SideStore.ipa`):** the SideStore icon in the launcher's header opens it. To get the certificate without signing in to SideStore, install this `.ipa` with **iloader → Import IPA**. iloader recognizes the SideStore inside, injects your certificate and sets up the SideStore app group. Then use gear icon → **Import Certificate from SideStore**.

**Jailbroken / TrollStore (iOS 15–18):** install `UnnamedGDPS.tipa` with TrollStore and skip the certificate step. The launcher detects the jailbreak (or TrollStore) and starts games with JIT. The header shows the mode in use, for example "Jailbreak JIT". From iOS 26 on, LiveContainer only supports JIT-less mode, so do the certificate setup there.

## Known limitations

- It has its own bundle ID (`com.unnamedgdps.ioslauncher`), so it installs **next to** the real LiveContainer instead of replacing it. It still uses LiveContainer's `livecontainer://` link scheme, which the engine needs internally. If a player has both apps installed, `livecontainer://` links from other apps may open either one.
- Supported launch modes: JIT-less (certificate), Jailbreak JIT and TrollStore JIT, all detected automatically. External JIT enablers (StikDebug, SideJITServer…) aren't wired into this screen.
- Game `.ipa` files must be **decrypted**. LiveContainer can't run encrypted App Store builds.
- **Geode** works in both modes, like Geode's official iOS launcher:
  - **JIT** (jailbreak/TrollStore, below iOS 26): `Geode.ios.dylib` is loaded into the game and hooks it at runtime.
  - **JIT-less** (certificate): before each PLAY the launcher pre-patches GD's executable so every function Geode and the enabled mods hook jumps to Geode's handler. It signs Geode and the mods, and starts GD with `--geode:use-common-handler-offset=…`. It only re-patches when Geode or the mods change. Mods marked `requires-patching` can't work without JIT and are skipped. **After installing or enabling mods in-game, close GD and press PLAY in the launcher again** so they get patched in.
  - Turning Geode off restores GD's original executable.

## Updating the LiveContainer engine

The GDPS code is kept separate so upstream fixes (for example after an iOS update) merge cleanly:

```
git remote add upstream https://github.com/LiveContainer/LiveContainer.git
git fetch upstream && git merge upstream/main
```

Files changed from LiveContainer:
- `LiveContainerSwiftUI/GDPS/`: all launcher code (new)
- `LiveContainerSwiftUI/Views/LCTabView.swift`: the home screen is `GDPSLauncherView` instead of LiveContainer's tabs
- `LiveContainer/Info.plist`, `project.pbxproj`: the display name
- `Resources/Assets.xcassets`: the icon and logo
- `.github/workflows/build.yml`: the build

## Credits & license

- **[Geode iOS launcher](https://github.com/geode-sdk/ios-launcher)**: the JIT-less patcher (`LiveContainerSwiftUI/GDPS/GeodePatcher`, ported) and `libTulipHook.dylib` (`GDPSTools/geode`). Boost Software License 1.0, see `GDPSTools/geode/GEODE-IOS-LAUNCHER-LICENSE.txt`.

- **[LiveContainer](https://github.com/LiveContainer/LiveContainer)** by Duy Tran (khanhduytran0), hugeBlack and contributors: the engine that runs apps without installing them. AGPL-3.0.
- Launcher UI and GDPS integration: Unnamed GDPS.

This project is licensed under the **GNU AGPL-3.0** (see `LICENSE`), the same as LiveContainer.
