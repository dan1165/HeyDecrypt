#!/usr/bin/env bash
# Build an unsigned HeyDecrypt IPA for arm64 iOS devices.
#
# Outputs:
#   dist/HeyDecrypt-<version>-unsigned.ipa
#   dist/HeyDecrypt-<version>-unsigned.ipa.sha256
#   dist/HeyDecrypt-unsigned.ipa
#   build/HeyDecrypt-unsigned.ipa (compatibility copy)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v xtool >/dev/null 2>&1; then
  echo "xtool is required (https://github.com/xtool-org/xtool)." >&2
  exit 1
fi

echo "==> Building HeyDecrypt with xtool (release, arm64-apple-ios)"
xtool dev build -c release --ipa

RAW_IPA="$ROOT/xtool/HeyDecrypt.ipa"
if [[ ! -f "$RAW_IPA" ]]; then
  echo "xtool did not produce $RAW_IPA" >&2
  exit 1
fi

VERSION="$(python3 - <<'PY'
import plistlib
with open('Info.plist', 'rb') as f:
    print(plistlib.load(f).get('CFBundleShortVersionString', '1.0.0'))
PY
)"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/heydecrypt-ipa.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

echo "==> Assembling unsigned IPA $VERSION"
unzip -q "$RAW_IPA" -d "$WORK"
APP="$WORK/Payload/HeyDecrypt.app"
if [[ ! -d "$APP" ]]; then
  echo "Unexpected IPA layout: missing Payload/HeyDecrypt.app" >&2
  exit 1
fi

fail() { echo "IPA verification failed: $1" >&2; exit 1; }
[[ -f "$APP/HeyDecrypt" ]] || fail "missing main executable"
[[ -f "$APP/Info.plist" ]] || fail "missing Info.plist"
[[ -f "$APP/AppIcon.png" ]] || fail "missing AppIcon.png"
[[ ! -e "$APP/SC_Info" ]] || fail "SC_Info must not be shipped"
[[ ! -e "$APP/iTunesMetadata.plist" ]] || fail "iTunesMetadata.plist must not be shipped"

find "$APP" -name '.DS_Store' -delete 2>/dev/null || true

mkdir -p "$ROOT/dist" "$ROOT/build"
OUT="$ROOT/dist/HeyDecrypt-${VERSION}-unsigned.ipa"
rm -f "$OUT"
( cd "$WORK" && zip -qry "$OUT" Payload )
cp "$OUT" "$ROOT/dist/HeyDecrypt-unsigned.ipa"
cp "$OUT" "$ROOT/build/HeyDecrypt-unsigned.ipa"

if command -v sha256sum >/dev/null 2>&1; then
  ( cd "$ROOT/dist" && sha256sum "HeyDecrypt-${VERSION}-unsigned.ipa" > "HeyDecrypt-${VERSION}-unsigned.ipa.sha256" )
else
  ( cd "$ROOT/dist" && shasum -a 256 "HeyDecrypt-${VERSION}-unsigned.ipa" > "HeyDecrypt-${VERSION}-unsigned.ipa.sha256" )
fi

SIZE="$(du -h "$OUT" | awk '{print $1}')"
echo "==> Wrote $OUT ($SIZE)"
echo "    Copy: $ROOT/dist/HeyDecrypt-unsigned.ipa"
echo "    Unsigned: sign it with your own certificate or Apple ID before installing."
