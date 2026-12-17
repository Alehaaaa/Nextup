import { activationGate, androidConfigured, androidReceiptRoute } from "./android-receipts.mjs";
export { AndroidTrialReceipts } from "./android-receipts.mjs";

const MAX_BODY = 1024;
const INVITE = /^[A-Z]{5,64}(?![\s\S])/;
const PROVIDER = /^[A-Za-z0-9_-]+(?![\s\S])/;
const encoder = new TextEncoder();

class Invalid extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

function output(status, value, more = {}) {
  return new Response(JSON.stringify(value), {
    status, headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "private, no-store, max-age=0",
      "Pragma": "no-cache",
      "X-Content-Type-Options": "nosniff",
      ...more,
    },
  });
}

async function readRequest(request) {
  if (request.headers.get("Content-Type")?.split(";")[0].trim().toLowerCase() !== "application/json" ||
      !request.body || (request.headers.get("Content-Encoding") ?? "identity") !== "identity") {
    throw new Invalid(400, "invalid");
  }
  const length = request.headers.get("Content-Length");
  if (length !== null && (!/^\d{1,6}$/.test(length) || Number(length) > MAX_BODY)) {
    throw new Invalid(413, "too_large");
  }
  const reader = request.body.getReader();
  const buffer = new Uint8Array(MAX_BODY);
  let size = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      if (size + value.length > MAX_BODY) {
        await reader.cancel();
        throw new Invalid(413, "too_large");
      }
      buffer.set(value, size);
      size += value.length;
    }
  } finally {
    reader.releaseLock();
  }
  let body;
  try {
    body = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(buffer.subarray(0, size)));
  } catch {
    throw new Invalid(400, "invalid");
  }
  if (typeof body?.code !== "string" || !INVITE.test(body.code)) {
    throw new Invalid(401, "unknown");
  }
  return {code: body.code, wantsTMDB: body.wantsTMDB === true};
}

async function matches(a, b) {
  const hash = async value => new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(value)));
  const [lhs, rhs] = await Promise.all([hash(a), hash(b)]);
  let diff = 0;
  for (let i = 0; i < lhs.length; i++) diff |= lhs[i] ^ rhs[i];
  return diff === 0;
}

function provider(value, max) {
  return typeof value === "string" && value.length > 0 && value.length <= max && PROVIDER.test(value);
}

export default {
  async fetch(request, env) {
    try {
      const url = new URL(request.url);
      if (url.protocol !== "https:") return output(400, {code: "https_required"});
      if (url.pathname === "/healthz" && request.method === "GET" && !url.search) return output(200, androidConfigured(env) ? {version: 3, androidReceipts: 1, sharedTrialCode: true} : {version: 3});
      const android = await androidReceiptRoute(request, env, url);
      if (android) return android;
      if (url.pathname !== "/v2/activate" || url.search) return output(404, {code: "unknown_route"});
      if (request.method !== "POST") return output(405, {code: "invalid"}, {"Allow": "POST"});
      const allDebrid = env.ALLDEBRID_TRIAL_KEY;
      const omdb = env.OMDB_TRIAL_KEY;
      if (!provider(allDebrid, 160) || !provider(omdb, 64)) return output(503, {code: "unavailable"});
      const code = env.NEXTUP_TRIAL_INVITE_CODE;
      if (typeof code !== "string" || !INVITE.test(code)) return output(503, {code: "unavailable"});
      const limited = await activationGate(request, env);
      if (limited) return limited;
      const submitted = await readRequest(request);
      if (!await matches(submitted.code, code)) return output(401, {code: "unknown"});
      if (submitted.wantsTMDB) {
        const tmdb = env.TMDB_READ_ACCESS_TOKEN;
        if (typeof tmdb !== "string" || tmdb.length > 2048 ||
            !/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+(?![\s\S])/.test(tmdb)) {
          return output(503, {code: "unavailable"});
        }
        return output(200, {version: 1, allDebrid, omdb, tmdb});
      }
      return output(200, {version: 1, allDebrid, omdb});
    } catch (error) {
      if (error instanceof Invalid) return output(error.status, {code: error.code});
      return output(503, {code: "unavailable"});
    }
  },
};
