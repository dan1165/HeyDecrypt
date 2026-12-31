#!/bin/sh
# Rebuild the two checked-in iPhoneOS static libraries:
#   Vendor/libunicorn.a            no-JIT Unicorn x86 interpreter (TCI), GPL-2.0
#   Vendor/libheydecrypt_engine.a  Go c-archive: ipatool + our bridge, MIT
#
# Tested on Linux with xtool's Darwin Swift SDK. macOS with Xcode also works
# (it needs xcrun, clang, cmake, go and the command line tools).
#
# Requirements: git, go >= 1.25, clang, cmake, llvm-ar/llvm-ranlib, and either
# Xcode's iPhoneOS SDK or xtool's Darwin Swift SDK. On Linux the SDK is taken
# from $IPHONEOS_SDK, or discovered under ~/.swiftpm/swift-sdks/darwin.artifactbundle.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
WORK=${HEY_ENGINE_WORK:-"$ROOT/build/engine-src"}
OUT="$ROOT/Vendor"

IPATOOL_REPO="https://github.com/majd/ipatool.git"
IPATOOL_COMMIT="4484b55d366e177ae6c89758c61588712c572fad"
UNICORN_REPO="https://github.com/Naville/unicorn.git"
UNICORN_COMMIT="53471ef9cf480fab094bf13db3e5d2f9e2c30dc5"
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
for tool in git go clang cmake llvm-ar llvm-ranlib llvm-nm; do
  command -v "$tool" >/dev/null 2>&1 || { echo "$tool is required." >&2; exit 1; }
done

mkdir -p "$WORK" "$OUT"
if [ "$(uname -s)" = "Linux" ]; then
  # ld64.lld from xtool's Darwin toolset is the Mach-O linker available on Linux.
  LLD_DIR=$(find "$HOME/.swiftpm/swift-sdks" -path '*/toolset/bin/ld64.lld' 2>/dev/null | head -1)
  if [ -z "$LLD_DIR" ]; then
    echo "ld64.lld not found under ~/.swiftpm/swift-sdks; run 'xtool sdk install' first." >&2
    exit 1
  fi
  export PATH="$(dirname "$LLD_DIR"):$PATH"
fi

cat > "$WORK/clang-ios" <<EOF
#!/bin/sh
exec clang -target arm64-apple-ios$DEPLOYMENT_TARGET -isysroot "$SDKROOT" -fuse-ld=lld -Wno-unused-command-line-argument "\$@"
EOF
chmod +x "$WORK/clang-ios"

# ---------------------------------------------------------------------------
# 1. Unicorn TCI (pure interpreter, no executable memory)
# ---------------------------------------------------------------------------
if [ ! -d "$WORK/unicorn/.git" ]; then
  git clone "$UNICORN_REPO" "$WORK/unicorn"
fi
git -C "$WORK/unicorn" fetch --all --tags >/dev/null 2>&1 || true
git -C "$WORK/unicorn" checkout --detach "$UNICORN_COMMIT"
test "$(git -C "$WORK/unicorn" rev-parse HEAD)" = "$UNICORN_COMMIT"

rm -rf "$WORK/unicorn-build"
cmake -S "$WORK/unicorn" -B "$WORK/unicorn-build" -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT="$SDKROOT" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
  -DCMAKE_C_COMPILER="$WORK/clang-ios" \
  -DCMAKE_AR="$(command -v llvm-ar)" \
  -DCMAKE_RANLIB="$(command -v llvm-ranlib)" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF \
  -DUNICORN_ARCH=x86 \
  -DUNICORN_INTERPRETER=ON \
  -DUNICORN_BUILD_TESTS=OFF \
  -DUNICORN_INSTALL=OFF
# The final "bundle" step invokes Apple libtool; the three archives below are
# already produced, so tolerate that step failing on Linux and combine them
# with llvm-libtool-darwin ourselves.
cmake --build "$WORK/unicorn-build" --parallel "$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)" || true
for lib in libunicorn-static.a libunicorn-common.a libx86_64-softmmu.a; do
  test -f "$WORK/unicorn-build/$lib" || { echo "Unicorn build did not produce $lib" >&2; exit 1; }
done
if command -v llvm-libtool-darwin >/dev/null 2>&1; then
  (cd "$WORK/unicorn-build" && llvm-libtool-darwin -static -o libunicorn.a libunicorn-static.a libunicorn-common.a libx86_64-softmmu.a)
else
  (cd "$WORK/unicorn-build" && libtool -static -o libunicorn.a libunicorn-static.a libunicorn-common.a libx86_64-softmmu.a)
fi
cp "$WORK/unicorn-build/libunicorn.a" "$OUT/libunicorn.a"
llvm-nm -g "$OUT/libunicorn.a" | grep ' T _uc_emu_start$' >/dev/null

# ---------------------------------------------------------------------------
# 2. ipatool + HeyDecrypt bridge as an iPhoneOS c-archive
# ---------------------------------------------------------------------------
if [ ! -d "$WORK/ipatool/.git" ]; then
  git clone "$IPATOOL_REPO" "$WORK/ipatool"
fi
git -C "$WORK/ipatool" fetch --all --tags >/dev/null 2>&1 || true
git -C "$WORK/ipatool" reset --hard HEAD >/dev/null
git -C "$WORK/ipatool" clean -fd >/dev/null
git -C "$WORK/ipatool" checkout --detach "$IPATOOL_COMMIT"
test "$(git -C "$WORK/ipatool" rev-parse HEAD)" = "$IPATOOL_COMMIT"
git -C "$WORK/ipatool" reset --hard "$IPATOOL_COMMIT" >/dev/null
git -C "$WORK/ipatool" clean -fd >/dev/null
git -C "$WORK/ipatool" apply "$ROOT/scripts/patches/ipatool-heydecrypt.patch"

(
  cd "$WORK/ipatool"
  export GOOS=ios GOARCH=arm64 CGO_ENABLED=1
  export CC="$WORK/clang-ios"
  export CGO_LDFLAGS="-Wl,-force_load,$OUT/libunicorn.a -Wl,-export_dynamic"
  go build -trimpath -ldflags="-s -w" -buildmode=c-archive -o "$OUT/libheydecrypt_engine.a" ./tools/heydecryptbridge
)
# Go's c-archive writer produces a GNU archive whose member alignment
# (4 bytes for go.o) is rejected by Apple's ld: "64-bit mach-o member ...
# not 8-byte aligned". Repack every member in Darwin/BSD archive format so
# each Mach-O starts on an 8-byte boundary on macOS runners as well as Linux.
(
  cd "$WORK"
  rm -rf engine-ar
  mkdir engine-ar
  mv "$OUT/libheydecrypt_engine.a" engine-ar/original.a
  cd engine-ar
  llvm-ar x original.a
  llvm-ar --format=darwin rcs "$OUT/libheydecrypt_engine.a" $(llvm-ar t original.a)
)
cp "$OUT/libheydecrypt_engine.h" "$ROOT/Sources/CEngine/include/heydecrypt_engine.h"
rm -f "$OUT/libheydecrypt_engine.h"
llvm-nm -g "$OUT/libheydecrypt_engine.a" | grep ' T _HeyDecryptRun$' >/dev/null

ls -lh "$OUT/libunicorn.a" "$OUT/libheydecrypt_engine.a"
echo "iOS engine libraries rebuilt. Run 'xtool dev build --ipa' next."
