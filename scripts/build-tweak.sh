#!/bin/sh
# Build Tweaks/NoCloudKit/NoCloudKit.dylib for arm64 iOS.
#
# Requires clang, an iPhoneOS SDK, and ld64.lld. On Linux the SDK and linker
# come from xtool's Darwin Swift SDK under ~/.swiftpm/swift-sdks.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TWEAK_DIR="$ROOT/Tweaks/NoCloudKit"
OUT="$TWEAK_DIR/NoCloudKit.dylib"
DEPLOYMENT_TARGET="16.0"

if command -v xcrun >/dev/null 2>&1; then
  SDKROOT=$(xcrun --sdk iphoneos --show-sdk-path)
else
  SDKROOT=${IPHONEOS_SDK:-}
  if [ -z "$SDKROOT" ]; then
    SDKROOT=$(find "$HOME/.swiftpm/swift-sdks" -path '*/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk' -type d 2>/dev/null | head -1)
  fi
fi
[ -n "$SDKROOT" ] && [ -d "$SDKROOT" ] || {
  echo "iPhoneOS SDK not found. Set IPHONEOS_SDK to the iPhoneOS.sdk directory." >&2
  exit 1
}

if [ "$(uname -s)" = "Linux" ]; then
  LLD_DIR=$(find "$HOME/.swiftpm/swift-sdks" -path '*/toolset/bin/ld64.lld' 2>/dev/null | head -1)
  if [ -z "$LLD_DIR" ]; then
    echo "ld64.lld not found under ~/.swiftpm/swift-sdks; run 'xtool sdk install' first." >&2
    exit 1
  fi
  export PATH="$(dirname "$LLD_DIR"):$PATH"
fi

clang \
  -target "arm64-apple-ios$DEPLOYMENT_TARGET" \
  -isysroot "$SDKROOT" \
  -fobjc-arc \
  -dynamiclib \
  -fuse-ld=lld \
  -install_name @executable_path/Frameworks/NoCloudKit.dylib \
  -framework Foundation \
  -o "$OUT" \
  "$TWEAK_DIR/NoCloudKit.m"

echo "Wrote $OUT"
