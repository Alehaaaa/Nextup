import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { createHash } from "node:crypto";
import worker, { AndroidTrialReceipts } from "../../workers/nextup-owner-invite/src/worker.mjs";

const macInvite = "PILOT";
const invite = "SYNTHETICANDROIDFIXTUREINVITE";
const rotated = "SYNTHETICROTATEDFIXTUREINVITE";
const origin = "https://fixture.invalid";
const start = 1_800_000_000;
const month = 30 * 24 * 60 * 60;

function fixture(mock) {
  mock.timers.enable({apis: ["Date"], now: start * 1000});
  const db = new DatabaseSync(":memory:");
  const sql = {
    exec(sqlText, ...params) {
      const statement = db.prepare(sqlText);
      const rows = /^(SELECT|PRAGMA)/i.test(sqlText) ? statement.all(...params) : (statement.run(...params), []);
      return {one: () => { assert.equal(rows.length, 1); return rows[0]; }, toArray: () => rows};
    },
  };
  const ctx = {storage: {sql, transactionSync(fn) {
    db.exec("BEGIN");
    try {const result = fn(); db.exec("COMMIT"); return result;}
    catch (error) { db.exec("ROLLBACK"); throw error; }
  }}};
  const store = new AndroidTrialReceipts(ctx);
  return {
    db,
    env: {
      NEXTUP_TRIAL_INVITE_CODE: macInvite,
      NEXTUP_ANDROID_TRIAL_INVITE_CODE: invite,
      ALLDEBRID_TRIAL_KEY: "synthetic_alldebrid",
      OMDB_TRIAL_KEY: "synthetic_omdb",
      TMDB_READ_ACCESS_TOKEN: "synthetic.fixture.jwt",
      ANDROID_TRIAL_RECEIPTS: {idFromName: (name) => name, get: () => store},
      ANDROID_TRIAL_RATE: {limit: async () => ({success: true})},
    },
  };
}
async function request(env, path, {body, method, token, headers = {}} = {}) {
  const request = new Request(origin + path, {
    method: method ?? (body !== undefined ? "POST" : "GET"),
    headers: {
      "CF-Connecting-IP": "192.0.2.6",
      ...(token === undefined ? {} : {Authorization: "Bearer " + token}),
      ...(body === undefined ? {} : {"Content-Type": "application/json"}),
      ...headers,
    },
    ...(body === undefined ? {} : {body: JSON.stringify(body)}),
  });
  const reply = await worker.fetch(request, env);
  return {code: reply.status, json: await reply.json(), headers: reply.headers};
}
const activate = (env, code = macInvite, headers) => request(env, "/v1/activate", {body: {code}, headers});
const status = (env, token) => request(env, "/v1/status", {token});

test("Shared short code keeps Mac response unchanged; Android gives only receipt", async ({mock}) => {
  const {env} = fixture(mock);
  const mac = await request(env, "/v2/activate", {body: {code: macInvite, wantsTMDB: true}});
  assert.equal(mac.code, 200);
  assert.deepEqual(mac.json, {version: 1, allDebrid: "synthetic_alldebrid", omdb: "synthetic_omdb", tmdb: "synthetic.fixture.jwt"});
  assert.equal((await request(env, "/v2/activate", {body: {code: invite}})).code, 401);
  assert.equal((await activate(env, invite)).code, 401);
  const android = await activate(env, macInvite);
  assert.equal(android.code, 200);
  assert.deepEqual(Object.keys(android.json).sort(), ["expiresAt", "token"]);
  assert.deepEqual((await request(env, "/healthz")).json, {version: 3, androidReceipts: 1, sharedTrialCode: true});
});

test("Both paths fail closed without the shared PIN or rate limiting, and do not require the prior Android binding", async ({mock}) => {
  const {env} = fixture(mock);
  for (const patch of [
    {NEXTUP_TRIAL_INVITE_CODE: undefined},
    {NEXTUP_TRIAL_INVITE_CODE: "TINY"},
    {ANDROID_TRIAL_RATE: undefined},
    {ANDROID_TRIAL_RECEIPTS: undefined},
  ]) {
    const broken = {...env, ...patch};
    assert.equal((await activate(broken)).code, 503);
    assert.deepEqual((await request(broken, "/healthz")).json, {version: 3});
    assert.equal((await request(broken, "/v2/activate", {body: {code: macInvite}})).code, 503);
  }
  assert.equal((await activate({...env, NEXTUP_ANDROID_TRIAL_INVITE_CODE: undefined})).code, 200);
});

test("Migration retains old valid receipts and the original server deadline without accepting the old code", async ({mock}) => {
  const {env, db} = fixture(mock);
  const legacyToken = "f".repeat(64);
  const hash = (value) => createHash("sha256").update(value).digest("hex");
  const oldGen = hash("nextup/android/invite/" + invite);
  const oldExpiry = start + 300;
  db.prepare("INSERT INTO entitlements VALUES (?, ?)").run(oldGen, oldExpiry);
  db.prepare("INSERT INTO receipts VALUES (?, ?)").run(hash(legacyToken), oldGen);
  assert.equal((await activate(env, invite)).code, 401);
  assert.deepEqual((await status(env, legacyToken)).json, {expiresAt: oldExpiry});
  const fresh = await activate(env);
  assert.equal(fresh.json.expiresAt, oldExpiry);
  mock.timers.setTime((oldExpiry + 1) * 1000);
  assert.equal((await activate(env)).code, 410);
  assert.equal((await status(env, legacyToken)).code, 410);
  assert.equal((await status(env, fresh.json.token)).code, 410);
});

test("An expired older entitlement cannot get a new window merely by moving to the shared PIN", async ({mock}) => {
  const {env, db} = fixture(mock);
  const prior = createHash("sha256").update("nextup/android/invite/" + invite).digest("hex");
  db.prepare("INSERT INTO entitlements VALUES (?, ?)").run(prior, start - 60);
  assert.equal((await activate(env)).code, 410);
});

test("Receipt is opaque, hashed in storage, shared expiry across restarts/devices, and expires server-side", async ({mock}) => {
  const {env, db} = fixture(mock);
  const a = await activate(env);
  assert.equal(a.code, 200);
  assert.match(a.json.token, /^[0-9a-f]{64}$/);
  assert.deepEqual(Object.keys(a.json).sort(), ["expiresAt", "token"]);
  assert.equal(a.json.expiresAt, start + month);
  assert.match(a.headers.get("Cache-Control"), /no-store/);
  const [{token_hash, generation}] = db.prepare("SELECT * FROM receipts").all();
  assert.notEqual(a.json.token, token_hash);
  assert.notEqual(generation, invite);
  assert.equal((await status(env, "0".repeat(64))).code, 401);
  assert.equal((await status(env)).code, 401);
  mock.timers.setTime((start + 20000) * 1000);
  const b = await activate(env);
  assert.notEqual(a.json.token, b.json.token);
  assert.equal(b.json.expiresAt, a.json.expiresAt);
  assert.deepEqual((await status(env, b.json.token)).json, {expiresAt: start + month});
  mock.timers.setTime((start + month) * 1000);
  assert.equal((await status(env, a.json.token)).code, 410);
  assert.equal((await activate(env)).code, 410);
});

test("Concurrent enrollments have one start, invite rotation revokes old tokens, restoring expired invite does not reset expiry", async ({mock}) => {
  const {env} = fixture(mock);
  const [a, b] = await Promise.all([activate(env), activate(env)]);
  assert.ok(a.json.token && b.json.token && a.json.token !== b.json.token);
  assert.equal(a.json.expiresAt, b.json.expiresAt);
  const newEnv = {...env, NEXTUP_TRIAL_INVITE_CODE: rotated};
  assert.equal((await status(newEnv, a.json.token)).code, 401);
  assert.equal((await activate(newEnv)).code, 401);
  mock.timers.setTime((start + month + 1) * 1000);
  assert.equal((await activate(newEnv, rotated)).code, 200);
  assert.equal((await activate(env)).code, 410);
});

test("Bounded enrollment, request rate and payloads; unsupported resolve fails closed", async ({mock}) => {
  const {env} = fixture(mock);
  const limited = {...env, ANDROID_TRIAL_RATE: {limit: async () => ({success: false})}};
  assert.equal((await activate(limited)).code, 429);
  assert.equal((await request(env, "/v1/activate", {body: {code: "A".repeat(1100)}})).code, 400);
  assert.equal((await request(env, "/v1/activate")).code, 405);
  assert.equal((await request(env, "/v1/activate?code=secret", {body: {code: invite}})).code, 404);
  assert.equal((await request(env, "/v1/resolve", {body: {}})).code, 404);
  for (let i = 0; i < 16; i++) {
    mock.timers.setTime((start + 60 * (i + 1)) * 1000);
    assert.equal((await activate(env)).code, 200);
  }
  assert.equal((await activate(env)).code, 409);
});

test("Ratings validate receipt and IMDb ID; contact OMDb only at its fixed origin and sanitize its response", async ({mock}) => {
  const {env} = fixture(mock);
  const fetch = mock.method(globalThis, "fetch", async (href, options) => {
    const url = new URL(href);
    assert.equal(url.origin, "https://www.omdbapi.com");
    assert.equal(url.searchParams.get("apikey"), "synthetic_omdb");
    assert.equal(url.searchParams.get("i"), "tt2543164");
    assert.equal(options.redirect, "error");
    return Response.json({Response: "True", imdbID: "tt2543164", allDebrid: "should-not-be-forwarded", title: "not needed",
      Ratings: [{Source: "Internet Movie Database", Value: "7.9/10"}, {Source: "Unknown", Value: "99"}, {Source: "Metacritic", Value: "secret"}]});
  });
  const body = {imdbID: "tt2543164", endpoint: "https://not-called.invalid"};
  assert.equal((await request(env, "/v1/ratings", {body})).code, 401);
  const {json: {token}} = await activate(env);
  assert.equal((await request(env, "/v1/ratings", {body: {imdbID: "https://not-called.invalid"}, token})).code, 400);
  assert.equal(fetch.mock.callCount(), 0);
  const ratings = await request(env, "/v1/ratings", {body, token});
  assert.equal(ratings.code, 200);
  assert.deepEqual(ratings.json, {Response: "True", imdbID: "tt2543164", Ratings: [{Source: "Internet Movie Database", Value: "7.9/10"}]});
  assert.equal(fetch.mock.callCount(), 1);
});

test("Mac and Android share strict activation limits across IPs and release after a minute", async ({mock}) => {
  const {env} = fixture(mock);
  const wrong = "INVALIDFIXTURE";
  for (let i = 0; i < 3; i++)
    assert.equal((await request(env, "/v2/activate", {body: {code: wrong}})).code, 401);
  for (let i = 0; i < 2; i++) assert.equal((await activate(env, wrong)).code, 401);
  assert.equal((await activate(env)).code, 429);
  assert.equal((await request(env, "/v2/activate", {body: {code: macInvite}})).code, 429);

  for (let i = 1; i <= 15; i++)
    assert.equal((await activate(env, wrong, {"CF-Connecting-IP": "198.51.100." + i})).code, 401);
  assert.equal((await activate(env, macInvite, {"CF-Connecting-IP": "198.51.100.55"})).code, 429);
  mock.timers.setTime((start + 60) * 1000);
  assert.equal((await activate(env, macInvite, {"CF-Connecting-IP": "198.51.100.55"})).code, 200);
});
