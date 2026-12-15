const MAX_BODY = 1024;
const INVITE = /^[A-Z]{1,64}(?![\s\S])/;
const VERIFIER = /^[a-f0-9]{64}(?![\s\S])/;
const WINDOW = 3600;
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

async function readRequest(request, configuredCode) {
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
  if (body?.code !== configuredCode || typeof body?.verifier !== "string" || !VERIFIER.test(body.verifier)) {
    throw new Invalid(401, "unknown");
  }
  return [...new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(body.verifier)))]
    .map(byte => byte.toString(16).padStart(2, "0")).join("");
}

function provider(value, max) {
  return typeof value === "string" && value.length > 0 && value.length <= max && PROVIDER.test(value);
}

export default {
  async fetch(request, env) {
    try {
      const url = new URL(request.url);
      if (url.protocol !== "https:") return output(400, {code: "https_required"});
      if (url.pathname === "/healthz" && request.method === "GET" && !url.search) return output(200, {version: 1});
      if (url.pathname !== "/v1/activate" || url.search) return output(404, {code: "unknown_route"});
      if (request.method !== "POST") return output(405, {code: "invalid"}, {"Allow": "POST"});
      const allDebrid = env.ALLDEBRID_TRIAL_KEY;
      const omdb = env.OMDB_TRIAL_KEY;
      if (!provider(allDebrid, 160) || !provider(omdb, 64)) return output(503, {code: "unavailable"});
      const code = env.NEXTUP_TRIAL_INVITE_CODE;
      if (typeof code !== "string" || !INVITE.test(code)) return output(503, {code: "unavailable"});
      const challenge = await readRequest(request, code);
      // Only an operator can authorize the installation, by setting the
      // SHA-256 of its ephemeral verifier and an expiry via a Worker secret.
      // Nothing exposed by this Worker can set or extend an approval.
      const approval = /^(?<digest>[a-f0-9]{64}):(?<expires>[0-9]{10})(?![\s\S])/.exec(env.NEXTUP_OWNER_APPROVAL ?? "")?.groups;
      const now = Math.floor(Date.now() / 1000);
      if (!approval || challenge !== approval.digest ||
          Number(approval.expires) <= now || Number(approval.expires) > now + WINDOW) {
        return output(403, {code: "not_approved"});
      }
      return output(200, {version: 1, allDebrid, omdb});
    } catch (error) {
      if (error instanceof Invalid) return output(error.status, {code: error.code});
      return output(503, {code: "unavailable"});
    }
  },
};
