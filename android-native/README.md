# Nextup Android Trial

Native Kotlin and Jetpack Compose prototype for phones, tablets and Android TV. The single application ID is `com.alehaaaa.nextup.android.trial`. Both handset and Leanback launchers are declared in the manifest.

## First milestone: layout and behaviour preview

- Home, Discover, Search, Downloads and Trial destinations.
- Reusable detail header, sample Continue Watching, title search and temporary bookmark actions.
- Touch and TV Material controls; semantic headings, labels and watch state; remote routes that do not depend on gestures.
- Pure Kotlin rules for exact next-episode selection, remaining time and receipt time bounds; fixture-tested parsing for the existing v2 trial protocol.
- Fictional, local-only content. The demo does **not** perform live invite activation, connect provider accounts, stream over the network, download or edit synced watch history. It is not intended as the full trial.

## Offline playback checkpoint (alpha02)

Open Details and press Play, pick an episode, or use Sources → Play offline clip. Playback uses a bundled timecoded clip and Android's platform decoder through a replaceable engine interface. Positions are stored locally by title and episode. This is separate from libmpv, live trial activation, and provider sync.

See [the checkpoint and device test](Playback-Checkpoint.md).

## Provider connections (alpha03)

Settings → Connections verifies and saves your own provider keys. TMDB drives Discover, Search and title metadata when connected; the offline sample remains available otherwise. AllDebrid, Real-Debrid and TorBox can show existing ready items and their files. See [the provider checkpoint](Provider-Checkpoint.md) for the tested API surface, live trial gateway setup, and playback limits.

See [the port plan](Nextup-Android-Port-Plan.md) and the [Android reference-app and accessibility tests](Android-Design-Benchmarks.md).

## Builds and updates

See [RELEASING.md](RELEASING.md) for the isolated GitHub release channel, update checker, and the required signing and trial gateway settings.

## Build and test

Use a full JDK 17, Android SDK 35 and Build Tools 35.0.0. Set `ANDROID_HOME` or create `local.properties` with `sdk.dir`. No API keys are needed.

```shell
bash fixture-tools/generate-clip.sh
./gradlew :app:assembleDebug :app:testDebugUnitTest
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Use an Android phone and a Google TV / Android TV target for UI tests. The preview is debuggable and the signing key is only for that build environment; it is not a production APK or an upgrade for a future signed build. Keep any internal fork isolated from the Swift and Mac branches.
