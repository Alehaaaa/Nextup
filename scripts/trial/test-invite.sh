#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d="$(mktemp -d)"
pid=
cleanup() {
  if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
  rm -rf "$d"
}
trap cleanup EXIT
"${SWIFTC:-swiftc}" -swift-version 6 -module-cache-path "$d/modules" \
  apple/Packages/NextupKit/Sources/NextupKit/Core/{TrialInviteClient,TrialAccess,SecretStore}.swift \
  scripts/trial/invite-smoke.swift -o "$d/probe"
node scripts/trial/invite-fixture.mjs "$d/port" &
pid=$!
for i in {1..100}; do
  test ! -s "$d/port" || break
  kill -0 "$pid"
  sleep .05
done
"$d/probe" "http://127.0.0.1:$(cat "$d/port")"
