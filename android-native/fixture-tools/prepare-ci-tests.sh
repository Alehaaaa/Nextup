#!/usr/bin/env bash
set -euo pipefail
home="${1:?Robolectric home required}"
repo="$home/.m2/repository/org/robolectric/android-all-instrumented"
seed() {
  local version="$1" digest="$2" jar="android-all-instrumented-$1.jar"
  local dest="$repo/$version"
  mkdir -p "$dest"
  curl -fsSL --retry 3 --max-time 180 "https://repo.maven.apache.org/maven2/org/robolectric/android-all-instrumented/$version/$jar" -o "$dest/$jar.part"
  printf '%s  %s\n' "$digest" "$dest/$jar.part" | sha256sum -c
  mv "$dest/$jar.part" "$dest/$jar"
}
seed 14-robolectric-10818077-i7 3fdac2d463f431c6b8d83b9d0ca739e795de75fffedee648c6761bd4bd864701 &
a=$!
seed 15-robolectric-12650502-i7 33c2d7cc4186d4605269d5d411fa1818972c5b30a9f70bfbbd3d430b076af52f &
b=$!
wait "$a"; wait "$b"
