# Nextup Mac trial
This private owner pilot uses a regular free Cloudflare Worker. No Zero Trust, card, custom domain, or provider traffic proxy.

GitHub Actions environment: `nextup-trial`; branch: `mac/panot-pilot`.
- Environment variable: `CLOUDFLARE_ACCOUNT_ID`.
- Encrypted environment secrets: `CLOUDFLARE_API_TOKEN` (Workers Scripts Edit), `ALLDEBRID_TRIAL_KEY`, `OMDB_TRIAL_KEY`, and `NEXTUP_TRIAL_INVITE_CODE` (uppercase exact match; never commit its value).
- Optional encrypted environment secret: `NEXTUP_OWNER_APPROVAL`. After the owner opens the trial and shares the pairing digest from the app, set this to its 64 lowercase hex characters followed by a colon and UTC Unix expiry in seconds, no more than one hour ahead. Rerun the deployment job on a trusted current commit. Absent approval, the Worker returns no credentials.

The native build receives only the Worker URL. During the approved window, the same installation can retry. After 30 days, the app removes the local trial Keychain copies; this does not revoke the keys at either provider. Rotate the private test credentials before any wider rollout.
