# Nextup Mac trial
This private owner pilot uses a regular free Cloudflare Worker. No Zero Trust, card, custom domain, or provider traffic proxy.

GitHub Actions environment: `nextup-trial`; branch: `mac/panot-pilot`.
- Environment variable: `CLOUDFLARE_ACCOUNT_ID`.
- Encrypted environment secrets: `CLOUDFLARE_API_TOKEN` (Workers Scripts Edit), `ALLDEBRID_TRIAL_KEY`, `OMDB_TRIAL_KEY`.
- Set encrypted `NEXTUP_TRIAL_INVITE_CODE` directly on the Worker (24–64 uppercase letters; use a cryptographically random invite and never commit it). Deployments preserve this binding.

The native build receives only the Worker URL. There is a single visible code entry and no manual pairing. The code is a private bearer invite, not single-use; rotate it after the pilot. After 30 days, the app removes the local trial Keychain copies; this does not revoke the keys at either provider. Rotate the private test credentials before any wider rollout.

## Android on the same Worker

Deploy this Worker from the protected `mac/trial` branch and existing
`nextup-trial` GitHub environment. Worker-only pushes run the synthetic
regression tests and deploy the Worker, but don't build or distribute a Mac
binary. Manual workflow dispatch offers `worker_only`; leave it checked to skip
the Mac artifact build. The separate signed Mac update workflow does not watch
these Worker/workflow files and its appcast isn't changed.

1. Provision the dedicated encrypted Worker secret
   `NEXTUP_ANDROID_TRIAL_INVITE_CODE` in the same deployed Worker. Generate
   24–64 cryptographically random uppercase letters, without reusing the Mac
   invite. Do not record either invite in GitHub variables, app code, release
   artifacts, logs, or plaintext configuration. If needed, use the Cloudflare
   dashboard's **Secret** type or interactive `wrangler secret put`. The
   Worker fails closed when the Android value is absent, malformed, or equal
   to the Mac invite. The existing secrets-file deployment continues to manage
   provider secrets and does not upload the Android invite from GitHub.
2. The deploy token must be allowed to edit the existing Worker script and add
   its SQLite Durable Object class/migration and Workers Rate Limiting
   binding. The SQLite DO is supported on Workers Free. Check that the
   Android rate-limiter namespace identifier in `wrangler.toml` is unused in
   this Cloudflare account. No other Worker, provider signing key, or Android
   copy of the account secrets is needed.
3. Verify that `GET /healthz` still reports `"version": 3` and now reports
   `"androidReceipts": 1`. Verify synthetic invalid requests return 401 on
   both activation endpoints, without redeeming any real invite. Only then set
   `ANDROID_TRIAL_GATEWAY_ORIGIN` to this same HTTPS Worker origin for Android
   release builds (no path, secret, or query). Never implement Android against
   the legacy Mac /v2/activate route.
4. Existing Mac requests remain unchanged. Android /v1/activate returns only an
   opaque receipt and a UTC expiration, /v1/status checks it, and /v1/ratings
   proxies only validated IMDb IDs to OMDb and returns whitelisted ratings.
   The Android worker has no stream resolver or account-library proxy.

The first successful Android redemption starts a single server-held 30-day
period for that invitation. Up to 16 receipts (random, independently issued,
and stored only as hashes) can share that original deadline; retries and
reinstalls never extend it. Rotating the Android invite invalidates existing
receipts while the new invite is configured; do not restore old invite codes.
A newly generated invite has its own 30-day window starting at its first
redemption. Keep the Durable Object binding and storage across deploys. Deleting
its storage resets eligibility and invalidates receipts.

Run the isolated tests (Node 24; in-memory SQLite and synthetic upstreams only):
`node --test scripts/trial/android-receipts.test.mjs`.
