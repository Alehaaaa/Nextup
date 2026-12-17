# Nextup Android: provider connections (alpha03)

In **Settings → Connections**, enter your own key, then choose **Check and save**. The app verifies the request before replacing any existing key. It uses Android Keystore AES-GCM for local persistence; UI messages and request objects do not report secrets. Disconnect removes that provider's local key, not anything on its service. The offline playback fixture still works without any configuration.

| Connection | Implemented | Not yet exposed to playback |
|---|---|---|
| TMDB | Read Access Token, trending in Discover, Search, movie/series Details, external IMDb IDs, seasons and episodes | Production artwork and source selection |
| OMDb | Exact IMDb ID lookup, IMDb/Rotten Tomatoes/Metacritic ratings | Other sources and preference sync |
| AllDebrid | Account, ready magnets and nested files; v4.1 status | Explicit existing-file unlock adapter, not connected to the player |
| Real-Debrid | Account and downloaded items; selected-file-to-link mapping | Explicit unrestrict adapter, not connected to the player |
| TorBox | Account, ready items, exact torrent/file IDs | Explicit JSON download URL adapter, not connected to the player |
| Nextup trial | Receipt-only gateway activation, status, ratings and resolver contracts | Requires a deployed, owner-approved compatible origin; no provider credentials are included |

The build owner can set `-PnextupTrialReceiptOrigin=https://<approved-gateway-host>` for a deployment that actually implements Swift's receipt-only `/v1/activate`, `/v1/status`, `/v1/ratings`, and `/v1/resolve` protocol. The default preview deliberately has no origin. A legacy `/v2/activate` token-seed response is not a server-enforced trial receipt; it is not used to provision Android. The server must enforce expiration and entitlements. Real-Debrid and TorBox use personal accounts, not the bundled trial.

No live invites or keys were used for this checkpoint. The provider tests inject controlled HTTP responses. The next live smoke test requires the authorized user's keys and a phone or TV; it should use read-only calls first. Do not copy secrets into Gradle properties or APK assets. No add/delete operations are performed by the provider UI.

Reference contracts: [TMDB authentication](https://developer.themoviedb.org/docs/authentication-application), [TMDB search and IDs](https://developer.themoviedb.org/docs/finding-data), [OMDb](https://www.omdbapi.com/), [AllDebrid](https://docs.alldebrid.com/), [Real-Debrid](https://api.real-debrid.com/), and [TorBox authentication](https://api-docs.torbox.app/docs/authentication).
