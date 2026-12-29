#!/bin/sh
# libvpx's VP9 decoder for video stickers, as Libvpx.xcframework beside
# Package.swift: the iPhone, the simulator and the Mac (for `swift test`), arm64 each. Built from the pinned release
# commit and checked against it; nothing of it is committed. xcodegen runs this before generating the project (as libzeyt);
# a framework built from the same commit is kept, and one for all working copies stays in ~/Library/Caches/zeyt-libvpx
# (ZEYT_LIBVPX_CACHE names another folder): a new copy gets it in a second. libvpx is BSD-licensed.
set -eu
VERSION=v1.17.0
COMMIT=6df3ec34557879fff673706f4a1d9fbd0f3a6f0e
IOS_MIN=16.4
MAC_MIN=13.0

here=$(cd "$(dirname "$0")/.." && pwd)
out="$here/Libvpx.xcframework"
# The stamp names the commit and this script: another layout or other options are another build.
STAMP="$COMMIT $(shasum -a 256 "$0" | cut -c1-12)"
if [ -f "$out/.commit" ] && [ "$(cat "$out/.commit")" = "$STAMP" ]; then
  exit 0
fi

cache="${ZEYT_LIBVPX_CACHE:-$HOME/Library/Caches/zeyt-libvpx}"
ready="$cache/$(printf '%s' "$STAMP" | tr ' ' -)"
take() { # the cached framework, if it is whole
  [ "$(cat "$ready/.commit" 2>/dev/null)" = "$STAMP" ] || return 1
  for lib in ios-arm64 ios-arm64-simulator macos-arm64; do [ -s "$ready/$lib/libvpx.a" ] || return 1; done
  rm -rf "$out"
  # Clones on APFS: no time and no disk.
  cp -Rc "$ready" "$out" 2>/dev/null || { rm -rf "$out"; cp -R "$ready" "$out"; }
  echo "Libvpx.xcframework: from $cache"
}
# One at a time on a machine: whoever waited finds the framework ready.
mkdir -p "$cache"
if [ -z "${ZEYT_LIBVPX_LOCKED:-}" ]; then
  ZEYT_LIBVPX_LOCKED=1 exec lockf -k "$cache/.lock" sh "$0"
fi
if take; then exit 0; fi

# A folder of its own, not a shared one: macOS clears old files out of $TMPDIR one by one, and that left half of the sources
# there.
work=$(mktemp -d "${TMPDIR:-/tmp}/zeyt-libvpx.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' INT TERM
git clone -q --depth 1 --branch "$VERSION" https://chromium.googlesource.com/webm/libvpx "$work/src"
actual=$(git -C "$work/src" rev-parse HEAD)
if [ "$actual" != "$COMMIT" ]; then
  echo "libvpx $VERSION is $actual, expected $COMMIT: refusing to build" >&2
  exit 1
fi

# Only the VP9 decoder; no tools, tests, encoders or WebM reader (the app reads WebM itself, WebMClip.swift).
options="--disable-examples --disable-tools --disable-docs --disable-unit-tests --disable-install-docs --disable-vp8
  --disable-vp9-encoder --enable-vp9-decoder --disable-webm-io --disable-libyuv --enable-pic --disable-debug
  --disable-vp9-highbitdepth --disable-postproc --disable-vp9-postproc"

slice() { # name target extra-cflags (also given to the linker of configure's checks)
  name=$1; target=$2; extra=$3
  dir="$work/build/$name"
  mkdir -p "$dir"
  # shellcheck disable=SC2086
  (cd "$dir" && LDFLAGS="$extra" "$work/src/configure" --target="$target" $options --extra-cflags="$extra" >/dev/null && make -j2 libvpx.a >/dev/null)
}

ios_sdk=$(xcrun --sdk iphoneos --show-sdk-path)
sim_sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
slice ios arm64-darwin-gcc "-miphoneos-version-min=$IOS_MIN -isysroot $ios_sdk"
slice sim arm64-darwin22-gcc "-target arm64-apple-ios$IOS_MIN-simulator -isysroot $sim_sdk"
slice mac arm64-darwin22-gcc "-mmacosx-version-min=$MAC_MIN"

# The public headers, a helper for the macros Swift does not import, and the module — in a directory of their own,
# so the app's other frameworks' module maps (ZeytCrypto) do not land on the same path.
headers="$work/build/headers"
inner="$headers/Libvpx"
mkdir -p "$inner/vpx"
cp "$work/src/vpx/vpx_codec.h" "$work/src/vpx/vpx_decoder.h" "$work/src/vpx/vpx_frame_buffer.h" "$work/src/vpx/vpx_image.h" \
  "$work/src/vpx/vpx_integer.h" "$work/src/vpx/vp8.h" "$work/src/vpx/vp8dx.h" "$inner/vpx/"
cat > "$inner/pairx_vpx.h" <<'EOF'
// Pairx: vpx_codec_dec_init is a macro over the ABI version; Swift calls this instead.
#include "vpx/vpx_decoder.h"
#include "vpx/vp8dx.h"

static inline vpx_codec_err_t pairx_vp9_init(vpx_codec_ctx_t *ctx, unsigned int threads) {
  vpx_codec_dec_cfg_t cfg = { threads, 0, 0 };
  return vpx_codec_dec_init(ctx, vpx_codec_vp9_dx(), &cfg, 0);
}
EOF
cat > "$inner/module.modulemap" <<'EOF'
module Libvpx {
  header "pairx_vpx.h"
  link "vpx"
  export *
}
EOF

xcodebuild -create-xcframework \
  -library "$work/build/ios/libvpx.a" -headers "$headers" \
  -library "$work/build/sim/libvpx.a" -headers "$headers" \
  -library "$work/build/mac/libvpx.a" -headers "$headers" \
  -output "$work/Libvpx.xcframework" >/dev/null
# .commit goes last, so a copy cut off half-way is not taken for a whole one.
rm -rf "$ready"
mkdir -p "$ready"
cp -R "$work/Libvpx.xcframework/" "$ready/"
printf '%s' "$STAMP" > "$ready/.commit"
echo "Libvpx.xcframework: libvpx $VERSION ($COMMIT)"
take
