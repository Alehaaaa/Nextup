# Nextup Mac trial
This private owner pilot uses a regular free Cloudflare Worker. No Zero Trust, card, custom domain, or provider traffic proxy.

GitHub Actions environment: `nextup-trial`; branch: `mac/panot-pilot`.
- Environment variable: `CLOUDFLARE_ACCOUNT_ID`.
- Encrypted environment secrets: `CLOUDFLARE_API_TOKEN` (Workers Scripts Edit), `ALLDEBRID_TRIAL_KEY`, `OMDB_TRIAL_KEY`.
- Set encrypted `NEXTUP_TRIAL_INVITE_CODE` directly on the Worker (24–64 uppercase letters; use a cryptographically random invite and never commit it). Deployments preserve this binding.

The native build receives only the Worker URL. There is a single visible code entry and no manual pairing. The code is a private bearer invite, not single-use; rotate it after the pilot. After 30 days, the app removes the local trial Keychain copies; this does not revoke the keys at either provider. Rotate the private test credentials before any wider rollout.
