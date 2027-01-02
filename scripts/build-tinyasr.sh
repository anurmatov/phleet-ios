#!/usr/bin/env bash
# No git checkout: upstream also holds the entire model catalogue.
set -euo pipefail
cd "$(dirname "$0")/.."
rev=17d480f8b9fba8cce6e46d91e4c66a339df0e00a
rust=1.93.0
root="$PWD/.tools/tinyasr"
manifest="$PWD/scripts/tinyasr.sha256"
rm -rf "$root"
mkdir -p "$root"
cd "$root"
while read -r digest path; do
    mkdir -p "$(dirname "$path")"
    curl -fsSL --proto '=https' --retry 3 --max-time 90 \
        "https://raw.githubusercontent.com/dkaraush/tinyasr/$rev/$path" -o "$path"
done < "$manifest"
shasum -a 256 -c "$manifest"
rustup toolchain install "$rust" --profile minimal --target aarch64-apple-ios,aarch64-apple-ios-sim
export IPHONEOS_DEPLOYMENT_TARGET=17.0
rustup run "$rust" cargo build --offline --release --features c-api \
    --target aarch64-apple-ios --target aarch64-apple-ios-sim
cat >include/module.modulemap <<'MAP'
module TinyASR {
    header "tinyasr.h"
    header "tinylid.h"
    export *
}
MAP
xcodebuild -create-xcframework \
    -library "$root/target/aarch64-apple-ios/release/libtinyasr.a" -headers "$root/include" \
    -library "$root/target/aarch64-apple-ios-sim/release/libtinyasr.a" -headers "$root/include" \
    -output "$root/TinyASR.xcframework"
