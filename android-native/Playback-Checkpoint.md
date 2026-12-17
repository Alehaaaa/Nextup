# Nextup Android: offline playback checkpoint

On phone or TV, open Signal Coast Details and select Play, or choose Sources → Play offline clip. You can also pick a fixture episode. The clip is generated, 45 seconds long, and contains a burned-in timecode and quiet synthetic audio. No network permission, invite, account, live data, or download is required. The fixture labels are not real listings.

The preview uses Android MediaPlayer with a SurfaceView behind a playback-engine interface. Its async seek is requested in integer milliseconds. Playback waits for seek completion when reopening; confirmed positions persist by movie or by title, season, and episode. Continue Watching uses the fixture's local positions once available. Home and Details are still the approved layout preview, not production feature parity.

## Local verification and device gate

- Run `./gradlew :app:assembleDebug :app:testDebugUnitTest` with JDK 17 and Android SDK 35. Compose/Robolectric tests run both navigation entry points and remote commands with a deterministic fake decoder, not Android media hardware.
- On both a real phone and TV: open the clip, verify picture and tone, seek forward, note the burned-in time and close. Force-stop and reopen without clearing data; verify the same episode resumes near the last position, no audio from the old player survives, and Back restores focus. Repeat after backgrounding on phone and disconnecting/reconnecting a display on TV. Repeat with a neighboring episode and verify the positions remain separate.
- A render/seek position requested in milliseconds is not a guarantee of decoder/frame precision on an untested device.

## Next production gates

1. Build pinned Android libmpv for arm64-v8a and an emulator ABI with source, checksums, and component notices. The inspected Maven runtimes `dev.jdtech.mpv:libmpv:1.1.0` and `dev.edde746:mpv-android:0.1.0` advertise GPL-3.0 variants. Neither is included. Upstream documents its alternate LGPL configuration in [mpv Copyright](https://github.com/mpv-player/mpv/blob/master/Copyright); review the entire linked dependency set before distributing a replacement.
2. Connect an owned libmpv JNI implementation and serialize native commands/events. Pass this exact fixture, then measure hardware decode, A/V sync, subtitle tracks, D-pad focus, and median/slow first-frame timing on a real phone and TV.
3. Put the existing mock-tested trial protocol behind a secure, fixture-tested transport, a server-authoritative expiry receipt, and secure local storage before using live invites or providers. Connect read-only catalog data and then authorized sources.
