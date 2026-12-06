#!/usr/bin/env bash
# Builds AIOStreams' torrent and usenet engine (native/engine, a wrapper around the upstream
# engine's `host` crate) into build/AIOStreamsEngine.xcframework, which the iOS app links.
#
# Needs macOS with Xcode and rustup.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
crate="$here/native/engine"
out="$here/build/AIOStreamsEngine.xcframework"

# The app's own floor, so the linker doesn't warn about objects built for an older iOS.
export IPHONEOS_DEPLOYMENT_TARGET=18.0

targets=(aarch64-apple-ios aarch64-apple-ios-sim)
rustup target add "${targets[@]}"
for target in "${targets[@]}"; do
  cargo build --locked --release --manifest-path "$crate/Cargo.toml" --target "$target"
done

# The headers sit in a folder named after the module: Xcode copies every xcframework's headers
# into one include folder, where a module.modulemap at the top would clash with LibDovi's.
rm -rf "$out"
mkdir -p "$here/build"
xcodebuild -create-xcframework \
  -library "$crate/target/aarch64-apple-ios/release/libaiostreams_engine.a" -headers "$crate/include" \
  -library "$crate/target/aarch64-apple-ios-sim/release/libaiostreams_engine.a" -headers "$crate/include" \
  -output "$out"
echo "engine $(grep -o 'tag = "[^"]*"' "$crate/Cargo.toml") -> $out"
