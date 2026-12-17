import { androidTmdb, isAndroidTmdbPath, tmdbConfigured } from "./android-tmdb.mjs";

const SHARED_CODE = /^[A-Z]{5,64}(?![\s\S])/;
const OLD_ANDROID_CODE = /^[A-Z]{24,64}(?![\s\S])/;
const TOKEN = /^[0-9a-f]{64}(?![\s\S])/;
const ID = /^tt[0-9]{6,12}(?![\s\S])/;
const MONTH = 30 * 24 * 60 * 60;
const MAX_RECEIPTS = 16;
const GLOBAL_ACTIVATIONS_PER_MINUTE = 20;
const IP_ACTIVATIONS_PER_MINUTE = 5;
const RATING_SOURCES = new Set(["Internet Movie Database", "Rotten Tomatoes", "Metacritic"]);
const encoder = new TextEncoder();
const paths = new Set(["/v1/activate", "/v1/status", "/v1/ratings"]);

const json = (status, data, headers = {}) => new Response(JSON.stringify(data), {
  status,
  headers: {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "private, no-store, max-age=0",
    "Pragma": "no-cache",
    "X-Content-Type-Options": "nosniff",
    ...headers,
  },
});

function hex(bytes) {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}
async function hash(value) {
  return hex(new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(value))));
}
function equal(left, right) {
  if (left.length !== right.length) return false;
  let diff = 0;
  for (let i = 0; i < left.length; i++) diff |= left.charCodeAt(i) ^ right.charCodeAt(i);
  return diff === 0;
}
async function readJson(message, max) {
  const size = message.headers.get("Content-Length");
  if (size !== null && (!/^\d{1,8}$/.test(size) || Number(size) > max)) throw new Error("size");
  const buffer = new Uint8Array(max);
  const reader = message.body?.getReader();
  if (!reader) throw new Error("body");
  let offset = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      if (offset + value.length > max) {
        await reader.cancel();
        throw new Error("size");
      }
      buffer.set(value, offset);
      offset += value.length;
    }
  } finally {
    reader.releaseLock();
  }
  return JSON.parse(new TextDecoder("utf-8", {fatal: true}).decode(buffer.subarray(0, offset)));
}
async function postedJson(request) {
  const encoding = request.headers.get("Content-Encoding");
  if (request.headers.get("Content-Type")?.split(";")[0].trim().toLowerCase() !== "application/json" ||
      (encoding !== null && encoding !== "identity")) throw new Error("type");
  return readJson(request, 1024);
}

// The same low-entropy pilot PIN is used for both clients, never compiled into either app.
export function androidConfigured(env) {
  const code = env.NEXTUP_TRIAL_INVITE_CODE;
  return typeof code === "string" && SHARED_CODE.test(code) &&
    !!env.ANDROID_TRIAL_RECEIPTS && !!env.ANDROID_TRIAL_RATE;
}

function receiptStore(env) {
  return env.ANDROID_TRIAL_RECEIPTS.get(env.ANDROID_TRIAL_RECEIPTS.idFromName("android-trial-v1"));
}

export async function activationGate(request, env) {
  if (!androidConfigured(env)) return json(503, {code: "unavailable"});
  const ip = request.headers.get("CF-Connecting-IP");
  if (!ip || ip.length > 64 || !/^[0-9a-f:.]+$/i.test(ip)) return json(503, {code: "unavailable"});
  const ipHash = await hash(ip);
  if (!(await env.ANDROID_TRIAL_RATE.limit({key: "activate:" + ipHash})).success)
    return json(429, {code: "rate_limited"}, {"Retry-After": "60"});
  const decision = await receiptStore(env).fetch(new Request("https://android-receipts.internal/throttle", {
    method: "POST", body: JSON.stringify({ipHash}),
  }));
  return decision.status === 200 ? null : decision;
}

function omdbConfigured(env) {
  const key = env.OMDB_TRIAL_KEY;
  return typeof key === "string" && /^[A-Za-z0-9_-]{1,64}(?![\s\S])/.test(key);
}

function metadataServices(env) {
  return {tmdb: tmdbConfigured(env), omdb: omdbConfigured(env)};
}

// Public handler delegates only validated invite/token hashes to private, non-routable storage.
export async function androidReceiptRoute(request, env, url) {
  const tmdb = isAndroidTmdbPath(url.pathname);
  if (!tmdb && !paths.has(url.pathname)) return null;
  if (!tmdb && url.search) return json(404, {code: "unknown_route"});
  const method = tmdb || url.pathname === "/v1/status" ? "GET" : "POST";
  if (request.method !== method) return json(405, {code: "invalid"}, {"Allow": method});
  if (!androidConfigured(env)) return json(503, {code: "unavailable"});
  const code = env.NEXTUP_TRIAL_INVITE_CODE;
  const previous = env.NEXTUP_ANDROID_TRIAL_INVITE_CODE;
  const generation = await hash("nextup/android/invite/" + code);
  const previousGeneration = typeof previous === "string" && previous !== code && OLD_ANDROID_CODE.test(previous)
    ? await hash("nextup/android/invite/" + previous) : null;
  const store = receiptStore(env);
  const invoke = (path, tokenHash) => store.fetch(new Request("https://android-receipts.internal/" + path, {
    method: "POST",
    body: JSON.stringify({generation, previousGeneration, tokenHash}),
  }));
  if (url.pathname === "/v1/activate") {
    const limited = await activationGate(request, env);
    if (limited) return limited;
    let body;
    try { body = await postedJson(request); } catch { return json(400, {code: "invalid"}); }
    if (typeof body?.code !== "string" || !SHARED_CODE.test(body.code) ||
        !equal(await hash("nextup/android/invite/" + body.code), generation)) {
      return json(401, {code: "unknown"});
    }
    const token = hex(crypto.getRandomValues(new Uint8Array(32)));
    const issued = await invoke("issue", await hash(token));
    if (issued.status !== 200) return issued;
    const {expiresAt} = await issued.json();
    return json(200, {token, expiresAt, services: metadataServices(env)});
  }
  const supplied = request.headers.get("Authorization");
  const token = supplied?.startsWith("Bearer ") ? supplied.slice(7) : "";
  if (!TOKEN.test(token)) return json(401, {code: "invalid_receipt"});
  const tokenHash = await hash(token);
  const checked = await invoke("verify", tokenHash);
  if (checked.status !== 200) return checked;
  if (tmdb) return androidTmdb(env, url, tokenHash, json, readJson);
  if (url.pathname === "/v1/status") {
    const {expiresAt} = await checked.json();
    return json(200, {expiresAt, services: metadataServices(env)});
  }
  if (!(await env.ANDROID_TRIAL_RATE.limit({key: "ratings:" + tokenHash})).success) {
    return json(429, {code: "rate_limited"}, {"Retry-After": "60"});
  }
  let body;
  try { body = await postedJson(request); } catch { return json(400, {code: "invalid"}); }
  if (typeof body?.imdbID !== "string" || !ID.test(body.imdbID)) return json(400, {code: "invalid"});
  return omdbRatings(env, body.imdbID);
}

async function omdbRatings(env, id) {
  const key = env.OMDB_TRIAL_KEY;
  if (!omdbConfigured(env))
    return json(503, {code: "unavailable"});
  const url = new URL("https://www.omdbapi.com/");
  url.searchParams.set("i", id);
  url.searchParams.set("apikey", key);
  try {
    const response = await fetch(url.toString(), {redirect: "error", signal: AbortSignal.timeout(6000),
      headers: {"Accept": "application/json", "Cache-Control": "no-store"}});
    if (response.status === 429) return json(429, {code: "rate_limited"}, {"Retry-After": "60"});
    if (!response.ok) return json(503, {code: "upstream_unavailable"});
    const body = await readJson(response, 32768);
    if (body?.Response === "False") return json(404, {code: "title_not_found"});
    if (body?.Response !== "True" || body.imdbID !== id) return json(503, {code: "upstream_unavailable"});
    const Ratings = Array.isArray(body.Ratings) ? body.Ratings.slice(0, 8)
      .filter((row) => RATING_SOURCES.has(row?.Source) && typeof row.Value === "string" && /^[0-9./%]{1,14}$/.test(row.Value))
      .map(({Source, Value}) => ({Source, Value})) : [];
    return json(200, {Response: "True", imdbID: id, Ratings});
  } catch {
    return json(503, {code: "upstream_unavailable"});
  }
}

export class AndroidTrialReceipts {
  constructor(ctx) {
    this.storage = ctx.storage;
    this.sql = ctx.storage.sql;
    this.sql.exec("CREATE TABLE IF NOT EXISTS entitlements (generation TEXT PRIMARY KEY, expires_at INTEGER NOT NULL)");
    this.sql.exec("CREATE TABLE IF NOT EXISTS receipts (token_hash TEXT PRIMARY KEY, generation TEXT NOT NULL)");
    this.sql.exec("CREATE INDEX IF NOT EXISTS receipt_generation ON receipts(generation)");
    this.sql.exec("CREATE TABLE IF NOT EXISTS activation_quota (id INTEGER PRIMARY KEY, bucket INTEGER NOT NULL, used INTEGER NOT NULL)");
    this.sql.exec("CREATE TABLE IF NOT EXISTS activation_ip_quota (ip_hash TEXT PRIMARY KEY, used INTEGER NOT NULL)");
  }

  async fetch(request) {
    // This stub is private to the Worker binding. Inputs are hashed before crossing it.
    if (request.method !== "POST") return json(405, {code: "invalid"});
    const path = new URL(request.url).pathname;
    let body;
    try { body = await readJson(request, 1024); } catch { return json(400, {code: "invalid"}); }
    if (path === "/throttle") {
      const {ipHash} = body ?? {};
      if (typeof ipHash !== "string" || !TOKEN.test(ipHash)) return json(400, {code: "invalid"});
      return this.storage.transactionSync(() => {
        const bucket = Math.floor(Date.now() / 60_000);
        const [quota] = this.sql.exec("SELECT bucket, used FROM activation_quota WHERE id = 1").toArray();
        if (!quota || quota.bucket !== bucket) {
          this.sql.exec("DELETE FROM activation_ip_quota");
          this.sql.exec("INSERT OR REPLACE INTO activation_quota VALUES (1, ?, 0)", bucket);
        }
        const used = quota?.bucket === bucket ? quota.used : 0;
        const [ip] = this.sql.exec("SELECT used FROM activation_ip_quota WHERE ip_hash = ?", ipHash).toArray();
        if (used >= GLOBAL_ACTIVATIONS_PER_MINUTE || (ip?.used ?? 0) >= IP_ACTIVATIONS_PER_MINUTE)
          return json(429, {code: "rate_limited"}, {"Retry-After": "60"});
        this.sql.exec("INSERT OR REPLACE INTO activation_ip_quota VALUES (?, ?)", ipHash, (ip?.used ?? 0) + 1);
        this.sql.exec("UPDATE activation_quota SET used = ? WHERE id = 1", used + 1);
        return json(200, {});
      });
    }
    const {generation, previousGeneration, tokenHash} = body ?? {};
    if (previousGeneration != null && (typeof previousGeneration !== "string" || !TOKEN.test(previousGeneration)))
      return json(400, {code: "invalid"});
    if (typeof generation !== "string" || !TOKEN.test(generation) ||
        typeof tokenHash !== "string" || !TOKEN.test(tokenHash)) return json(400, {code: "invalid"});
    return this.storage.transactionSync(() => {
      const now = Math.floor(Date.now() / 1000);
      if (path === "/issue") {
        const previous = previousGeneration
          ? this.sql.exec("SELECT expires_at FROM entitlements WHERE generation = ?", previousGeneration).toArray()[0]
          : null;
        const deadline = Math.min(now + MONTH, previous?.expires_at ?? Infinity);
        this.sql.exec("INSERT OR IGNORE INTO entitlements VALUES (?, ?)", generation, deadline);
        const {expires_at} = this.sql.exec("SELECT expires_at FROM entitlements WHERE generation = ?", generation).one();
        if (expires_at <= now) return json(410, {code: "trial_ended"});
        const {count} = this.sql.exec("SELECT COUNT(*) AS count FROM receipts WHERE generation = ?", generation).one();
        if (count >= MAX_RECEIPTS) return json(409, {code: "device_limit"});
        this.sql.exec("INSERT INTO receipts VALUES (?, ?)", tokenHash, generation);
        return json(200, {expiresAt: expires_at});
      }
      if (path === "/verify") {
        const [row] = this.sql.exec(
          "SELECT e.expires_at FROM receipts r JOIN entitlements e ON r.generation = e.generation WHERE r.token_hash = ? AND r.generation IN (?, ?)",
          tokenHash, generation, previousGeneration ?? "").toArray();
        if (!row) return json(401, {code: "invalid_receipt"});
        if (row.expires_at <= now) return json(410, {code: "trial_ended"});
        return json(200, {expiresAt: row.expires_at});
      }
      return json(404, {code: "unknown_route"});
    });
  }
}
