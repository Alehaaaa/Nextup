# Nextup for Mac update channels

- Regular Mac: source branch `mac/normal`, bundle ID `com.alehaaaa.nextup.native`.
- Trial Mac: source branch `mac/trial`, bundle ID `com.alehaaaa.nextup.native.trial.preview`. This preserves existing trial pilot installs.
- iOS: `swift` continues publishing to the existing SideStore/AltStore source.

Each Mac build pins its own Sparkle public key and signed appcast URL at build time. Builds without both settings do not check for updates. Release automation builds Universal 2, signs the archive and feed, publishes a version-specific GitHub prerelease, and then updates the appcast stored on that exact source branch. This does not change the repository-wide latest release. Sparkle performs automatic checks; installation is user-approved. The first upgrade from a build without Sparkle is a normal DMG install.

The branch-restricted Actions environments `nextup-mac-normal-updates` and `nextup-mac-trial-updates` each use `NEXTUP_MAC_ED_SEED` (secret), `NEXTUP_MAC_UPDATE_PUBLIC_KEY` (variable), and `NEXTUP_MAC_RELEASE_ENABLED` (variable, set to `true` only after a channel is ready to publish). Never copy a private signing seed or provider credentials into a branch, app, or disk image.

These test builds use ad-hoc Apple code signing. Sparkle's signatures protect the update feed and archive but do not grant Apple Developer ID or notarization. Test a real A→B update and a clean install on a separate machine before a broader rollout; the DMG is the fallback where Gatekeeper or App Management intervenes.

The separate candidate workflow is not part of Mac release publication. The signed release workflow runs on relevant changes to the final source branch and ignores appcast-only commits.
