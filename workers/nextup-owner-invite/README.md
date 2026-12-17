# Nextup Mac and Android trial
This private owner pilot uses a regular free Cloudflare Worker. No Zero Trust, card, custom domain, or media streaming proxy.

GitHub Actions environment: `nextup-trial`; branch: `mac/trial`.
- Environment variable: `CLOUDFLARE_ACCOUNT_ID`.
- Encrypted environment secrets: `CLOUDFLARE_API_TOKEN` (Workers Scripts Edit), `ALLDEBRID_TRIAL_KEY`, `OMDB_TRIAL_KEY`, `TMDB_READ_ACCESS_TOKEN`.
- Set encrypted `NEXTUP_TRIAL_INVITE_CODE` directly on the Worker (5–64 uppercase letters). The shared private pilot PIN is server configuration, never an app constant. Deployments preserve this binding.

The native build receives only the Worker URL. There is a single visible code entry and no manual pairing. The code is a private bearer invite, not single-use; rotate it after the pilot. After 30 days, the app removes the local trial Keychain copies; this does not revoke the keys at either provider. Rotate the private test credentials before any wider rollout.

## Android on the same Worker

Deploy this Worker from the protected `mac/trial` branch and existing
`nextup-trial` GitHub environment. Worker-only pushes run the synthetic
regression tests and deploy the Worker, but don't build or distribute a Mac
binary. Manual workflow dispatch offers `worker_only`; leave it checked to skip
the Mac artifact build. The separate signed Mac update workflow does not watch
these Worker/workflow files and its appcast isn't changed.

1. Use the existing encrypted `NEXTUP_TRIAL_INVITE_CODE` on this Worker for
   both clients. Do not copy it into Android or disclose it beyond the existing
   pilot. The only accepted input is this shared value. A separately configured
   legacy Android invite is no longer accepted for activation: leave its
   existing protected binding in place only to recognize previous receipts and
   their earlier expiry. Never restore an old PIN to extend or restore access.
   Anyone who knows the shared PIN can still use the legacy Mac route to
   obtain provider credentials. Keep this strictly private; moving Mac to
   server-side receipts (or separating codes again) is required before
   distributing it more broadly. Rate limits can't protect against a person
   who already knows the PIN.
2. The deploy token must be allowed to edit the existing Worker script and add
   its SQLite Durable Object class/migration and Workers Rate Limiting
   binding. The SQLite DO is supported on Workers Free. Check that the
   Android rate-limiter namespace identifier in `wrangler.toml` is unused in
   this Cloudflare account. No other Worker, provider signing key, or Android
   copy of the account secrets is needed.
3. Verify that `GET /healthz` still reports `"version": 3` and now reports
   `"androidReceipts": 1` and `"sharedTrialCode": true`. Verify synthetic invalid requests return 401 on
   both activation endpoints, without redeeming any real invite. Only then set
   `ANDROID_TRIAL_GATEWAY_ORIGIN` to this same HTTPS Worker origin for Android
   release builds (no path, secret, or query). Never implement Android against
   the legacy Mac /v2/activate route.
4. Existing Mac requests remain unchanged. Android /v1/activate returns
   an opaque receipt, a UTC expiration, and metadata capability booleans.
   /v1/status verifies the receipt and refreshes the same capability booleans,
   so an existing Android installation does not need to activate again when
   metadata support is deployed. /v1/ratings whitelists OMDb ratings.
   /v1/tmdb/3/... allows only known read-only metadata routes (trending,
   search, title details, seasons, external IDs, credits, person details,
   recommendations, similar titles, and clip/video lists), only with an
   unexpired Android receipt. Both metadata services reuse the existing
   Worker-only encrypted provider bindings. No upstream token, account
   endpoint, or stream resolver is exposed. The Worker limits TMDB by receipt
   hash and does not forward upstream cookies, errors, or headers.

Both Android and legacy Mac activations share rate limits: at most five
attempts per network IP and twenty across the Worker per fixed UTC minute,
enforced atomically with the private Durable Object in addition to the edge
limiter. The activation counters are bounded and reset every minute. Heavy
invalid traffic can temporarily block new activations but not existing
receipts, ratings, or already-provisioned Mac clients. Missing protection
fails closed rather than exposing the lower-entropy PIN to unlimited guesses.

The first successful Android redemption starts a single server-held 30-day
period unless an earlier receipt-based Android entitlement already exists.
When migrating the previous separate binding, both old and newly minted
receipts use the earlier deadline if that binding was actually redeemed; an
unused legacy binding does not start the clock early. Existing receipts
remain valid until their original deadline while that legacy binding is
retained. Do not remove it before the last receipt expires. Up to 16 new
receipts can share the new generation's deadline; retries and reinstalls do
not extend it. A previous expired entitlement also cannot extend by migrating.
Keep the Durable Object binding and storage across deploys. Deleting its
storage resets eligibility and invalidates receipts.

Run the isolated tests (Node 24; in-memory SQLite and synthetic upstreams only):
`node --test scripts/trial/android-receipts.test.mjs`.
