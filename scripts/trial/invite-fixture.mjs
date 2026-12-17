import http from "node:http";
import { writeFileSync } from "node:fs";
import worker from "../../workers/nextup-owner-invite/src/worker.mjs";

const env = { NEXTUP_TRIAL_INVITE_CODE: "PILOT", ALLDEBRID_TRIAL_KEY: "synthetic_alldebrid", OMDB_TRIAL_KEY: "synthetic_omdb", TMDB_READ_ACCESS_TOKEN: "synthetic.fixture.jwt",
  ANDROID_TRIAL_RATE: {limit: async () => ({success: true})},
  ANDROID_TRIAL_RECEIPTS: {
    idFromName: (name) => name,
    get: () => ({fetch: async () => Response.json({})}),
  },
};

// Harness only: localhost HTTP transport is presented to the Worker as the
// HTTPS edge request it would receive from Cloudflare. No internet is used.
const server = http.createServer(async (req, res) => {
  const request = new Request("https://fixture.invalid" + req.url, {
    method: req.method, headers: {...req.headers, "CF-Connecting-IP": "192.0.2.6"},
    ...(req.method === "GET" ? {} : {body: req, duplex: "half"}),
  });
  const reply = await worker.fetch(request, env);
  res.writeHead(reply.status, Object.fromEntries(reply.headers));
  res.end(Buffer.from(await reply.arrayBuffer()));
});
server.listen(0, "127.0.0.1", () => writeFileSync(process.argv[2], String(server.address().port)));
