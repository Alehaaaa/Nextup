# Nextup Android Trial

Native Kotlin and Jetpack Compose single app for phone, tablet and Android TV (`com.alehaaaa.nextup.android.trial`).

- Home, Discover and Search browse real movies and series from the preinstalled Cinemeta add-on, without accounts or API keys. Details opens real seasons and episodes. The app caches top catalogs and title metadata; search requests are not retained.
- First launch shows a full-screen Android Welcome with optional invite entry and a fixed Start Watching action. No sample titles or video are shipped. Android uses the shared private trial code but receives only a server receipt from the Nextup Trial Worker. An active receipt supplies TMDB metadata and eligible OMDb ratings, including cast, crew, People, and More Like This; debrid playback still uses a personal connection.
- Settings follows the iOS section order. The gear sits in the top-right toolbar. Pin or unpin Clips from Home → Quick Access. Clips is a full-screen reel feed with YouTube embeds where allowed and a YouTube fallback. Browse Swift's live provider catalog and save validated definitions; playback is not connected to those definitions yet. Home row visibility, Hide Spoilers, ratings visibility, provider accounts, cache clearing and version checks work. The screens identify features not yet on Android instead of showing switches that do nothing.
- Personal TMDB and OMDb connections, plus AllDebrid, Real-Debrid and TorBox ready files. The platform player accepts selected local videos and plays compatible ready files the user explicitly selects. Cinemeta itself only provides metadata. Automatic matching, libmpv, download queues, trackers and WebDAV sync are not in this build.

See [RELEASING.md](RELEASING.md) for the isolated GitHub update channel and signing and gateway requirements, and [the parity roadmap](Nextup-Android-Port-Plan.md) for outstanding work.

## Build and test

Use JDK 17, Android SDK 35 and Build Tools 35.0.0. Set `ANDROID_HOME` or set `sdk.dir` in `local.properties`. No provider keys are needed for tests. The mocked catalog/player used for automated tests is not part of the production APK.

```sh
./gradlew :app:assembleDebug :app:testDebugUnitTest
adb install -r app/build/outputs/apk/debug/app-debug.apk
```
