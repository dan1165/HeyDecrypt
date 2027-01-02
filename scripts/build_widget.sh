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
else
  BIN_PATH="$(swift build --show-bin-path --swift-sdk arm64-apple-ios -c "$CONFIG")"
  swift build --swift-sdk arm64-apple-ios -c "$CONFIG" >/dev/null
fi

OUT="$BIN_PATH/HeyDecryptWidget"
if [ ! -f "$OUT" ]; then
  echo "Widget binary not produced at $OUT" >&2
  exit 1
fi
printf '%s\n' "$OUT"
