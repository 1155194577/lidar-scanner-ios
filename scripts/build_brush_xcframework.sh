#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
crate="$repo_root/rust/brush-ios"
frameworks="$repo_root/Frameworks"
output="$frameworks/BrushIOS.xcframework"

for target in aarch64-apple-ios aarch64-apple-ios-sim; do
    cargo build --manifest-path "$crate/Cargo.toml" --release --locked \
        --target-dir "$crate/target" --target "$target"
done

mkdir -p "$frameworks"
staging="$(mktemp -d "$frameworks/.brush-xcframework.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

xcodebuild -create-xcframework \
    -library "$crate/target/aarch64-apple-ios/release/libbrush_ios.a" -headers "$crate/include" \
    -library "$crate/target/aarch64-apple-ios-sim/release/libbrush_ios.a" -headers "$crate/include" \
    -output "$staging/BrushIOS.xcframework"

rm -rf "$output"
mv "$staging/BrushIOS.xcframework" "$output"
