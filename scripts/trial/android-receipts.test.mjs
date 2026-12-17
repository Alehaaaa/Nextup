import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import worker, { AndroidTrialReceipts } from "../../workers/nextup-owner-invite/src/worker.mjs";

const macInvite = "SYNTHETICMACFIXTUREINVITE";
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
const activate = (env, code = invite) => request(env, "/v1/activate", {body: {code}});
const status = (env, token) => request(env, "/v1/status", {token});

test("Mac response and verification stay unchanged; Android codes cannot access Mac provisioning", async ({mock}) => {
  const {env} = fixture(mock);
  const mac = await request(env, "/v2/activate", {body: {code: macInvite, wantsTMDB: true}});
  assert.equal(mac.code, 200);
  assert.deepEqual(mac.json, {version: 1, allDebrid: "synthetic_alldebrid", omdb: "synthetic_omdb", tmdb: "synthetic.fixture.jwt"});
  assert.equal((await request(env, "/v2/activate", {body: {code: invite}})).code, 401);
  assert.equal((await activate(env, macInvite)).code, 401);
  assert.deepEqual((await request(env, "/healthz")).json, {version: 3, androidReceipts: 1});
});

test("Android fails closed when absent or misconfigured, even if configured equal to Mac", async ({mock}) => {
  const {env} = fixture(mock);
  for (const patch of [
    {NEXTUP_ANDROID_TRIAL_INVITE_CODE: undefined},
    {NEXTUP_ANDROID_TRIAL_INVITE_CODE: macInvite},
    {NEXTUP_ANDROID_TRIAL_INVITE_CODE: "TOOSHORT"},
    {ANDROID_TRIAL_RATE: undefined},
    {ANDROID_TRIAL_RECEIPTS: undefined},
  ]) {
    const broken = {...env, ...patch};
    assert.equal((await activate(broken)).code, 503);
    assert.deepEqual((await request(broken, "/healthz")).json, {version: 3});
    assert.equal((await request(broken, "/v2/activate", {body: {code: macInvite}})).code, 200);
  }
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
  const newEnv = {...env, NEXTUP_ANDROID_TRIAL_INVITE_CODE: rotated};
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
  for (let i = 0; i < 16; i++) assert.equal((await activate(env)).code, 200);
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
