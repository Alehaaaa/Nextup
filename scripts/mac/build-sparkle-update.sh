#!/usr/bin/env bash
# Produce a single signed Sparkle update for a Mac edition. Does not publish it.
set -euo pipefail

app="${1:?usage: build-sparkle-update.sh APP OUTPUT_DIRECTORY RELEASE_URL_PREFIX}"
out="${2:?missing output directory}"
prefix="${3:?missing HTTPS release URL prefix}"
: "${SPARKLE_TOOLS:?path to the official Sparkle bin directory}"
: "${SPARKLE_ED_SEED:?base64 private EdDSA seed; never pass it as an argument}"
[[ "$prefix" == https://* ]] || { echo "HTTPS release URLs required." >&2; exit 1; }
[[ ! -e "$out/appcast.xml" && ! -e "$out/Nextup.zip" ]] || {
  echo "Use a fresh output directory." >&2; exit 1;
}
plist="$app/Contents/Info.plist"
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
feed="$(pb SUFeedURL)"
pub="$(pb SUPublicEDKey)"
[[ "$feed" == https://* && "$(pb SURequireSignedFeed)" == true && "$(pb SUVerifyUpdateBeforeExtraction)" == true ]] || {
  echo "The app requires an HTTPS feed and signed appcasts." >&2; exit 1;
}
test "$(pb CFBundleName)" = Nextup
codesign --verify --deep --strict "$app"
archs="$(lipo -archs "$app/Contents/MacOS/Nextup")"
[[ " $archs " == *' arm64 '* && " $archs " == *' x86_64 '* ]]
mkdir -p "$out"
# Sparkle scans every sibling archive, including the drag-to-install DMG.
scratch="$(mktemp -d "$out/.sparkle-XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
ditto -c -k --sequesterRsrc --keepParent "$app" "$scratch/Nextup.zip"

# Verify the signing seed matches the key pinned by the app without writing the seed to disk.
derived="$(printf '%s' "$SPARKLE_ED_SEED" | swift -e '
import CryptoKit
import Foundation
let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
guard let bytes = Data(base64Encoded: input), bytes.count == 32 else { exit(2) }
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: bytes)
print(key.publicKey.rawRepresentation.base64EncodedString())
')"
[[ "$derived" == "$pub" ]] || { echo "Signing seed does not match app public key." >&2; exit 1; }
printf '%s\n' "$SPARKLE_ED_SEED" | "$SPARKLE_TOOLS/generate_appcast" --ed-key-file - \
  --download-url-prefix "${prefix%/}/" --maximum-deltas 0 --embed-release-notes "$scratch"
test -s "$scratch/appcast.xml"
printf '%s\n' "$SPARKLE_ED_SEED" | "$SPARKLE_TOOLS/sign_update" --ed-key-file - --verify "$scratch/appcast.xml"
signature="$(python3 - "$scratch/appcast.xml" "${prefix%/}/Nextup.zip" "$(pb CFBundleVersion)" <<'PY'
import sys
import xml.etree.ElementTree as ET
path, url, version = sys.argv[1:]
namespace = {"s": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
item = ET.parse(path).find("./channel/item")
if item is None:
    raise SystemExit("missing appcast item")
enclosure = item.find("enclosure")
if enclosure is None or enclosure.get("url") != url or item.findtext("s:version", namespaces=namespace) != version:
    raise SystemExit("unexpected URL or build in appcast")
signature = enclosure.get("{" + namespace["s"] + "}edSignature")
if not signature:
    raise SystemExit("unsigned update enclosure")
print(signature)
PY
)"
printf '%s\n' "$SPARKLE_ED_SEED" | "$SPARKLE_TOOLS/sign_update" --ed-key-file - --verify "$scratch/Nextup.zip" "$signature"
mv "$scratch/Nextup.zip" "$scratch/appcast.xml" "$out/"
