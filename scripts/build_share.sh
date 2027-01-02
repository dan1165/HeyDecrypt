#!/usr/bin/env bash
# Builds the HeyDecrypt Share Extension for arm64 iOS.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$ROOT/ShareExtension"
CONFIG="${1:-release}"
cd "$SOURCE"

if [ "$(uname -s)" = "Linux" ]; then
  SDK_BUNDLE="${DARWIN_SDK_BUNDLE:-}"
  if [ -z "$SDK_BUNDLE" ]; then
    for candidate in "$HOME/.swiftpm/swift-sdks"/*; do
      case "$(basename "$candidate")" in
        darwin.artifactbundle|darwin.xtoolsdk) SDK_BUNDLE="$candidate"; break ;;
      esac
    done
  fi
  if [ -z "$SDK_BUNDLE" ] || [ ! -d "$SDK_BUNDLE" ]; then
    echo "Darwin Swift SDK not found. Run 'xtool sdk install' first." >&2
    exit 1
  fi
  export XCODE_EXTRA_PLATFORM_FOLDERS="$SDK_BUNDLE/Developer/Platforms"
  export PATH="$SDK_BUNDLE/toolset/bin:$PATH"
  BIN_PATH="$(swift build --show-bin-path --triple arm64-apple-ios --toolset "$SDK_BUNDLE/toolset-swb.json" -c "$CONFIG")"
  swift build --triple arm64-apple-ios --toolset "$SDK_BUNDLE/toolset-swb.json" -c "$CONFIG" >/dev/null
  OUT="$BIN_PATH/HeyDecryptShare"
else
  SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
  SWIFTC="$(xcrun --sdk iphoneos -f swiftc)"
  OUT_DIR="$ROOT/build/extensions"
  mkdir -p "$OUT_DIR"
  OUT="$OUT_DIR/HeyDecryptShare"
  "$SWIFTC" -target arm64-apple-ios16.0 -sdk "$SDK" -parse-as-library -O \
    -module-name HeyDecryptShare -emit-executable -o "$OUT" \
    "$SOURCE"/Sources/HeyDecryptShare/*.swift \
    -framework UIKit -framework UniformTypeIdentifiers \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -Xlinker -rpath -Xlinker /usr/lib/swift
fi

if [ ! -f "$OUT" ]; then
  echo "Share extension binary not produced at $OUT" >&2
  exit 1
fi
printf '%s\n' "$OUT"
