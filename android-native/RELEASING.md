# Android Trial releases

Source lives in `android-native/` on `android/trial`; the Swift and Mac branches and update feeds are independent. This is a preview and not a production playback build. Neither a provider key nor an invite belongs in the source, APK, workflow configuration, or release notes.

## Build
Use JDK 17, Android SDK 35 and Build Tools 35.0.0. In `android-native/`:
```sh
./gradlew :app:testDebugUnitTest :app:assembleRelease
```
No sample clip or real credential is needed to build or test.

## One-time release signing
The dedicated `nextup-android-trial-releases` environment is restricted to the `android/trial` branch. It stores the base64-encoded PKCS#8 private signing key as `ANDROID_TRIAL_SIGNING_KEY_B64` and the SHA-256 certificate fingerprint as `ANDROID_TRIAL_CERT_SHA256`. Only the public certificate is checked in. Keep a secure backup outside GitHub; never commit the private key or silently rotate it. Anyone who installed an earlier debug-signed APK cannot install a release over it due to the certificate change. Uninstalling a preview also clears its local app data.

## Publish and update
Increase `versionCode` and set `versionName` in `release.properties`, then push to `android/trial`. The branch workflow builds and runs tests with no secrets, then signs in a separate job. Without signing configuration it uploads an unsigned CI artifact and publishes nothing. A verified signed build becomes a GitHub **prerelease** at `android-trial-v<versionName>` with an APK and its SHA-256; it is never marked as the repo's latest release. After verifying the public asset exists, CI advances only the Android Trial feed. A failed signing/publish step does not advertise an APK.

On phone and TV, **Settings → Check for updates** reads the Android Trial feed. A newer release can be downloaded and handed to the native installer inside Nextup (see below).

## Trial origin
Set Actions variable `ANDROID_TRIAL_GATEWAY_ORIGIN` to an approved HTTPS deployment of the **receipt-only** Trial API, without a path, query or secrets. While unset, the build never sends invites. The known legacy Swift token-seed endpoint does not supply the receipt/status contract and must not be used. Provider accounts can be connected individually. See [Provider-Checkpoint.md](Provider-Checkpoint.md).


## Install future updates inside Nextup

On phone or Android TV, open **Settings → Check for updates → Update now**.
Android may ask for permission once to let Nextup install updates, then asks
to confirm each installation. The app streams the APK from the pinned release
location and checks its SHA-256, Nextup package ID, version, minimum SDK and
unchanged release signer before passing it to Android’s package installer.
There is no silent install. Upgrading from before alpha06 uses that older
build’s GitHub link once; subsequent signed builds update in the app.
