# Nextup Panot pilot

This private pilot uses a regular Workers Free endpoint. It does not use Zero Trust, a custom domain, D1, or a proxy to playback or ratings providers.

Use the `nextup-trial` GitHub Actions environment on the `mac/panot-pilot` branch:
- Environment variable: `CLOUDFLARE_ACCOUNT_ID`.
- Encrypted environment secrets: `CLOUDFLARE_API_TOKEN`, `ALLDEBRID_TRIAL_KEY`, `OMDB_TRIAL_KEY`. The Cloudflare token needs Workers Scripts Edit for the intended account; don't use a Global API Key.
- Optional encrypted environment secret: `NEXTUP_OWNER_APPROVAL`. Leave it unset until approving this pilot's Mac. The owner provides the app's pairing value, not its verifier. Set the secret to that 64-character lowercase hex value, a colon, and a UTC Unix expiry in seconds, no more than one hour ahead. Re-run the deployment job on a current trusted commit. Without that binding, even an exact Panot request can't retrieve the keys.

The native trial build gets only the Worker URL. Keys provisioned by Actions are encrypted Worker bindings and are never build inputs or artifacts. The activation window permits retry by the same installation. A successful app activation stores the keys in the local trial Keychain and removes them at day 30 (on the next launch if closed). This isn't provider-side revocation. A downloaded app cannot be trusted to enforce expiry outside itself. Use only disposable, private test keys and rotate them before a wider rollout.
