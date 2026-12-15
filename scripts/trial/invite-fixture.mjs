import http from "node:http";
import { writeFileSync } from "node:fs";
import worker from "../../workers/nextup-owner-invite/src/worker.mjs";

const env = { NEXTUP_TRIAL_INVITE_CODE: "PANOT", ALLDEBRID_TRIAL_KEY: "synthetic_alldebrid", OMDB_TRIAL_KEY: "synthetic_omdb" };

// Harness only: localhost HTTP transport is presented to the Worker as the
// HTTPS edge request it would receive from Cloudflare. No internet is used.
const server = http.createServer(async (req, res) => {
  // Fixture-only control plane standing in for dashboard/CI approval.
  if (req.method === "PUT" && req.url === "/fixture-approve") {
    const chunks = [];
    for await (const part of req) chunks.push(part);
    env.NEXTUP_OWNER_APPROVAL = Buffer.concat(chunks).toString();
    res.writeHead(204).end();
    return;
  }
  const request = new Request("https://fixture.invalid" + req.url, {
    method: req.method, headers: req.headers,
    ...(req.method === "GET" ? {} : {body: req, duplex: "half"}),
  });
  const reply = await worker.fetch(request, env);
  res.writeHead(reply.status, Object.fromEntries(reply.headers));
  res.end(Buffer.from(await reply.arrayBuffer()));
});
server.listen(0, "127.0.0.1", () => writeFileSync(process.argv[2], String(server.address().port)));
