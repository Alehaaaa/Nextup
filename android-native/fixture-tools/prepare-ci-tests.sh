#!/usr/bin/env bash
set -euo pipefail
home="${1:?Robolectric home required}"
repo="$home/.m2/repository/org/robolectric/android-all-instrumented"
seed() {
  local version="$1" digest="$2" jar="android-all-instrumented-$1.jar"
  local dest="$repo/$version"
  mkdir -p "$dest"
  # Cache entries are only useful if they still match the pinned upstream hash.
  if [[ -s "$dest/$jar" ]] && printf '%s  %s\n' "$digest" "$dest/$jar" | sha256sum -c --status; then
    echo "$jar: validated from cache"
    return 0
  fi
  local path="org/robolectric/android-all-instrumented/$version/$jar"
  local mirror
  for mirror in https://maven-central.storage-download.googleapis.com/maven2 https://repo.maven.apache.org/maven2; do
    if curl -fsSL --connect-timeout 10 --max-time 100 "$mirror/$path" -o "$dest/$jar.part" &&
      printf '%s  %s\n' "$digest" "$dest/$jar.part" | sha256sum -c; then
      mv "$dest/$jar.part" "$dest/$jar"
      return 0
    fi
    rm -f "$dest/$jar.part"
  done
  echo "Unable to obtain verified $jar" >&2
  return 1
}
seed 14-robolectric-10818077-i7 3fdac2d463f431c6b8d83b9d0ca739e795de75fffedee648c6761bd4bd864701 &
a=$!
seed 15-robolectric-12650502-i7 33c2d7cc4186d4605269d5d411fa1818972c5b30a9f70bfbbd3d430b076af52f &
b=$!
wait "$a"; wait "$b"
