#!/usr/bin/env bash
# Install only the pinned Google SDK packages needed by the Android release jobs.
set -euo pipefail
dst="${1:?SDK output directory required}"
mode="${2:-build}"
www=https://dl.google.com/android/repository
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
pkg() {
  local name="$1" digest="$2" where="$3"
  curl -fSL --retry 3 --max-time 180 "$www/$name" -o "$tmp/$name"
  printf '%s  %s\n' "$digest" "$tmp/$name" | sha256sum -c
  mkdir -p "$where"
  unzip -qo "$tmp/$name" -d "$where"
}
mkdir -p "$dst"
pkg build-tools_r35_linux.zip bd3a4966912eb8b30ed0d00b0cda6b6543b949d5ffe00bea54c04c81e1561d88 "$dst/build-tools"
mv "$dst/build-tools/android-15" "$dst/build-tools/35.0.0"
if [[ "$mode" == build ]]; then
  pkg platform-35_r02.zip 0988cacad01b38a18a47bac14a0695f246bc76c1b06c0eeb8eb0dc825ab0c8e0 "$dst/platforms"
  pkg platform-tools_r37.0.3-linux.zip 214548146cadb2ca3508143d8a1d4be4c59de5bb837253e3ede89ed74cf450d1 "$dst"
fi
