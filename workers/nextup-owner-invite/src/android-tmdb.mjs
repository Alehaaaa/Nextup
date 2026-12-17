const ORIGIN = "https://api.themoviedb.org";
const PREFIX = "/v1/tmdb";
const MAX = 1024 * 1024;
const NUM = "[1-9]\\d{0,9}";
const TITLE = new RegExp(`^/3/(movie|tv)/${NUM}$`);
const TITLE_SUB = new RegExp(`^/3/(movie|tv)/${NUM}/(external_ids|credits|aggregate_credits|recommendations|similar|videos)$`);
const SEASON = new RegExp(`^/3/tv/${NUM}/season/(?:0|[1-9]\\d{0,2})$`);
const PERSON = new RegExp(`^/3/person/${NUM}$`);
const PERSON_CREDITS = new RegExp(`^/3/person/${NUM}/combined_credits$`);
const FIND = /^\/3\/find\/tt\d{6,12}$/;
const SEARCH = /^\/3\/search\/(?:multi|movie|tv|person)$/;
const TRENDING = /^\/3\/trending\/(?:all|movie|tv|person)\/(?:week|day)$/;

export function isAndroidTmdbPath(path) {
  return path.startsWith(PREFIX + "/");
}

export function tmdbConfigured(env) {
  const token = env.TMDB_READ_ACCESS_TOKEN;
  return typeof token === "string" && token.length <= 2048 &&
    /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+(?![\s\S])/.test(token);
}

function safeTmdbUrl(base) {
  const path = base.pathname.slice(PREFIX.length);
  if (base.search.length > 2000) return null;
  const target = new URL(ORIGIN);
  const allow = new Map([
    ["language", (v) => /^[a-z]{2}(?:-[A-Z]{2})?$/.test(v)],
  ]);
  const page = (v) => /^[1-9]\d?$/.test(v) && Number(v) <= 20;
  const appended = (choices) => (v) => {
    const values = v.split(",");
    return values.length <= 6 && new Set(values).size === values.length && values.every((k) => choices.includes(k));
  };
  if (SEARCH.test(path)) {
    allow.set("query", (v) => v.trim().length > 0 && v.length <= 120 && !/[\u0000-\u001f\u007f]/.test(v));
    allow.set("include_adult", (v) => v === "false");
    allow.set("page", page);
    if (!base.searchParams.has("query")) return null;
    target.searchParams.set("include_adult", "false");
  } else if (TRENDING.test(path)) {
    allow.set("page", page);
  } else if (FIND.test(path)) {
    allow.set("external_source", (v) => v === "imdb_id");
    if (!base.searchParams.has("external_source")) return null;
  } else if (TITLE.test(path)) {
    const suffixes = ["external_ids", "credits", "recommendations", "similar", "videos"];
    suffixes.push(path.startsWith("/3/tv/") ? "aggregate_credits" : "release_dates");
    if (path.startsWith("/3/tv/")) suffixes.push("content_ratings");
    allow.set("append_to_response", appended(suffixes));
  } else if (TITLE_SUB.test(path)) {
    if (path.startsWith("/3/movie/") && path.endsWith("/aggregate_credits")) return null;
    if (path.endsWith("/recommendations") || path.endsWith("/similar")) allow.set("page", page);
  } else if (PERSON.test(path)) {
    allow.set("append_to_response", appended(["combined_credits"]));
  } else if (!SEASON.test(path) && !PERSON_CREDITS.test(path)) return null;

  const seen = new Set();
  for (const [field, value] of base.searchParams) {
    if (seen.has(field) || !allow.get(field)?.(value)) return null;
    seen.add(field);
    target.searchParams.set(field, value);
  }
  target.pathname = path;
  return target;
}

// This path is called only after the Durable Object verifies an unexpired receipt.
export async function androidTmdb(env, input, tokenHash, reply, readJson) {
  const url = safeTmdbUrl(input);
  if (!url) return reply(400, {code: "invalid_tmdb_request"});
  if (!tmdbConfigured(env)) return reply(503, {code: "unavailable"});
  if (!(await env.ANDROID_TRIAL_RATE.limit({key: "tmdb:" + tokenHash})).success)
    return reply(429, {code: "rate_limited"}, {"Retry-After": "60"});

  const token = env.TMDB_READ_ACCESS_TOKEN;
  try {
    const upstream = await fetch(url.toString(), {redirect: "error", signal: AbortSignal.timeout(7000),
      headers: {"Accept": "application/json", "Authorization": "Bearer " + token, "Cache-Control": "no-store"}});
    if (upstream.status === 404) return reply(404, {code: "not_found"});
    if (upstream.status === 429) return reply(429, {code: "rate_limited"}, {"Retry-After": "60"});
    if (!upstream.ok) return reply(503, {code: "upstream_unavailable"});
    const doc = await readJson(upstream, MAX);
    if (!doc || typeof doc !== "object" || Array.isArray(doc))
      return reply(503, {code: "upstream_unavailable"});
    const result = JSON.stringify(doc);
    if (result.includes(token) || new TextEncoder().encode(result).length > MAX)
      return reply(503, {code: "upstream_unavailable"});
    // Response object is freshly serialized. No upstream headers, cookies, or errors are copied.
    return reply(200, doc);
  } catch {
    return reply(503, {code: "upstream_unavailable"});
  }
}
