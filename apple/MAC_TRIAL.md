# Nextup for Mac: private pilot

Build the **Nextup-macOS-Trial** scheme with `ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO`. Both architectures are built into **Nextup.app**. The app requires macOS 26 or newer, and uses its own bundle identifier and sandbox. The ordinary Mac edition and the iOS release are separate.

A clean install can browse with Cinemeta. **Setup** supports personal provider keys; **Trial** accepts the private invite and fetches its trial credentials over HTTPS. Do not pass keys as build settings or include a private invite in the app or disk image. Personal credentials take precedence. Trial credentials stay in their own local Keychain record, never in WebDAV sync or logs.

Reset revokes the installation’s local access and keeps the original trial clock. A valid invite restores access only until that original deadline. Expiry deletes the local trial credentials, not provider accounts or downloads. This is a private device-local trial, not a tamper-proof licensing system.

## Disk image

Use a verified universal Nextup.app signed for the intended build. With dmgbuild 1.6.7 and the matching dependencies in a temporary environment, run:

```sh
dmgbuild -s apple/Design/NextupDMGSettings.py -D app=/absolute/path/to/Nextup.app Nextup Nextup.dmg
```

Mount and verify the image, the signed app, the Applications link, and both executable architectures. Ad-hoc builds are private test artifacts and may require the recipient’s explicit Gatekeeper approval. For a public release, use a Developer ID signing certificate and Apple notarization. Never include a real invite or live credentials in the installer.

## If this ever becomes a public trial

Do not ship this private provisioning workflow as a shared-account promotion. First obtain explicit provider authorization for a delegated entitlement or use per-user provider authorization. If the providers authorize a server integration, keep upstream credentials only in the server's secret manager; issue per-user, narrowly scoped entitlements that expire after 30 days according to server time, with rate/usage limits, revocation, and abuse controls. Use fixed audited operations, no arbitrary upstream requests and no shared cloud library. Bearer access and playback URLs should be short-lived and not appear in telemetry. If the providers do not authorize delegated access, the public edition must be bring-your-own-account. No public endpoint is included here.
