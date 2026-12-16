<p align="center">
  <img src="apple/App/Resources/Assets.xcassets/AppIcon.appiconset/icon-mac-128@2x.png" width="104" height="104" alt="Purple Nextup app icon">
</p>

# Nextup

Nextup is a native SwiftUI media app for iPhone, iPad, and Mac. Browse your library and catalogs, keep track of what you watch, and download for offline playback. Connect your own media services in Settings.

## Install

| Edition | Where to get it |
| --- | --- |
| **iPhone and iPad** · iOS/iPadOS 26+ | Add the [Nextup Native source](https://raw.githubusercontent.com/Alehaaaa/nextup/sidestore-native/apps.json) to SideStore or AltStore. |
| **Mac** · macOS 26+ | Download [Nextup.dmg](https://github.com/Alehaaaa/nextup/releases/download/nextup-mac-normal-1011/Nextup.dmg) and drag Nextup to Applications. One installer supports Apple silicon and Intel. Use **Nextup → Check for Updates** for newer builds and release notes. The DMG is not notarized. |

The Mac trial is a separate test edition with its own updater. The regular Mac app won’t switch to it through updates. Browse [GitHub Releases](https://github.com/Alehaaaa/nextup/releases) for build history.

Regular Mac and native iOS share the same public version on coordinated releases. Internal build numbers are tracked separately for each platform.

## Source and release channels

| Branch | Purpose |
| --- | --- |
| `swift` | Native iOS source and the default development branch |
| [`mac/normal`](https://github.com/Alehaaaa/nextup/tree/mac/normal) | Regular Mac app and its signed update feed |
| [`mac/trial`](https://github.com/Alehaaaa/nextup/tree/mac/trial) | Mac trial and its separate signed update feed |
| [`sidestore-native`](https://github.com/Alehaaaa/nextup/tree/sidestore-native) | Native iOS install feed |
| [`xray-data`](https://github.com/Alehaaaa/nextup/tree/xray-data) | X-Ray data read by Nextup |

Native source lives in [`apple/`](apple/). With Xcode and XcodeGen installed, run `cd apple && xcodegen generate`, then open `Nextup.xcodeproj`. Use the branch for the edition you’re building.

## Original Flutter app

The original Nextup is preserved on [`archive/flutter-original`](https://github.com/Alehaaaa/nextup/tree/archive/flutter-original), along with its Git history. Its existing [SideStore source](https://raw.githubusercontent.com/Alehaaaa/nextup/sidestore/apps.json) remains available for legacy installs; use the **Nextup Native** source for the native iOS app.

Nextup began as an independent fork of [Debrify](https://github.com/varunsalian/debrify). It is not affiliated with or endorsed by Debrify. Please report Nextup issues here. See [LICENSE](LICENSE) for AGPL-3.0 terms.
