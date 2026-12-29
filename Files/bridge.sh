#!/bin/sh
# The Rust part of «Файлы» (isomorph/crates/bridge) for the iPhone's File Provider extension: a static library for the
# iPhone and one for the Simulator on Apple silicon (the app is arm64 only there, as libzeyt), and the Swift bindings,
# in build/files. Only the extension links it; the app has libzeyt. The same engine and bindings as the Mac's
# (not here). Run by `xcodegen generate` (project.yml, preGenCommand) before the project is made.
set -eu
cd "$(dirname "$0")/.."
OUT="$PWD/build/files"
export IPHONEOS_DEPLOYMENT_TARGET=16.4
(cd isomorph && cargo build --release --locked -p isomorph-bridge --target aarch64-apple-ios \
  && cargo build --release --locked -p isomorph-bridge --target aarch64-apple-ios-sim \
  && cargo build --release --locked -p isomorph-bridge -p isomorph-bindgen --target aarch64-apple-darwin)
for sdk in iphoneos:aarch64-apple-ios iphonesimulator:aarch64-apple-ios-sim; do
  mkdir -p "$OUT/${sdk%%:*}"
  cp isomorph/target/"${sdk#*:}"/release/libisomorph_bridge.a "$OUT/${sdk%%:*}/libisomorph_bridge.a"
done
# The bindings come from the Mac's build of the same library: they do not depend on the platform.
mkdir -p "$OUT/bindings"
(cd isomorph && target/aarch64-apple-darwin/release/isomorph-bindgen generate \
  --library target/aarch64-apple-darwin/release/libisomorph_bridge.dylib \
  --language swift --no-format --out-dir "$OUT/bindings")
