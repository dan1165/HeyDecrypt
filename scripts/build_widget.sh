#!/usr/bin/env bash
# Builds the HeyDecrypt Live Activity widget extension for arm64 iOS.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WIDGET="$ROOT/Widget"
CONFIG="${1:-release}"
cd "$WIDGET"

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
  OUT="$BIN_PATH/HeyDecryptWidget"
else
  SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
  SWIFTC="$(xcrun --sdk iphoneos -f swiftc)"
  OUT_DIR="$ROOT/build/extensions"
  mkdir -p "$OUT_DIR"
  OUT="$OUT_DIR/HeyDecryptWidget"
  "$SWIFTC" -target arm64-apple-ios16.0 -sdk "$SDK" -parse-as-library -O \
    -module-name HeyDecryptWidget -emit-executable -o "$OUT" \
    "$WIDGET"/Sources/HeyDecryptWidget/*.swift \
    -framework WidgetKit -framework SwiftUI -framework ActivityKit \
    -Xlinker -rpath -Xlinker /usr/lib/swift
fi

if [ ! -f "$OUT" ]; then
  echo "Widget binary not produced at $OUT" >&2
  exit 1
fi
printf '%s\n' "$OUT"
