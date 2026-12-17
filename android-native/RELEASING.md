# Android Trial releases

Source lives in `android-native/` on `android/trial`; the Swift and Mac branches and update feeds are independent. This is a preview and not a production playback build. Neither a provider key nor an invite belongs in the source, APK, workflow configuration, or release notes.

## Build
Use JDK 17, Android SDK 35, FFmpeg and DejaVu Sans. In `android-native/`:
```sh
bash fixture-tools/generate-clip.sh
./gradlew :app:testDebugUnitTest :app:assembleRelease
```
The MP4 is synthetic and built locally/CI; it is not checked in.

## One-time release signing
The dedicated `nextup-android-trial-releases` environment is restricted to the `android/trial` branch. It stores the base64-encoded PKCS#8 private signing key as `ANDROID_TRIAL_SIGNING_KEY_B64` and the SHA-256 certificate fingerprint as `ANDROID_TRIAL_CERT_SHA256`. Only the public certificate is checked in. Keep a secure backup outside GitHub; never commit the private key or silently rotate it. Anyone who installed an earlier debug-signed APK cannot install a release over it due to the certificate change. Uninstalling a preview also clears its local app data.

## Publish and update
Increase `versionCode` and set `versionName` in `release.properties`, then push to `android/trial`. The branch workflow builds and runs tests with no secrets, then signs in a separate job. Without signing configuration it uploads an unsigned CI artifact and publishes nothing. A verified signed build becomes a GitHub **prerelease** at `android-trial-v<versionName>` with an APK and its SHA-256; it is never marked as the repo's latest release. After verifying the public asset exists, CI advances only the Android Trial feed. A failed signing/publish step does not advertise an APK.

On phone and TV, **Settings → Check for updates** reads this feed, checks package/channel/version/SDK, and offers the official release page. Install is user-initiated with Android's normal APK signature enforcement; nothing is auto-installed. On a TV without a browser, use the displayed release address.

## Trial origin
Set Actions variable `ANDROID_TRIAL_GATEWAY_ORIGIN` to an approved HTTPS deployment of the **receipt-only** Trial API, without a path, query or secrets. While unset, the build never sends invites. The known legacy Swift token-seed endpoint does not supply the receipt/status contract and must not be used. Provider accounts can be connected individually. See [Provider-Checkpoint.md](Provider-Checkpoint.md).
