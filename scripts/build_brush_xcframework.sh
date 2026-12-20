#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
crate="$repo_root/rust/brush-ios"
frameworks="$repo_root/Frameworks"
output="$frameworks/BrushIOS.xcframework"

targets=(aarch64-apple-ios aarch64-apple-ios-sim)
case "${1:-}" in
    --device-only) targets=(aarch64-apple-ios) ;;
    "") ;;
    *) echo "Usage: $0 [--device-only]" >&2; exit 2 ;;
esac
if (( $# > 1 )); then
    echo "Usage: $0 [--device-only]" >&2
    exit 2
fi

libraries=()
for target in "${targets[@]}"; do
    cargo build --manifest-path "$crate/Cargo.toml" --release --locked \
        --target-dir "$crate/target" --target "$target"
    libraries+=(-library "$crate/target/$target/release/libbrush_ios.a" -headers "$crate/include")
done

mkdir -p "$frameworks"
staging="$(mktemp -d "$frameworks/.brush-xcframework.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

xcodebuild -create-xcframework "${libraries[@]}" -output "$staging/BrushIOS.xcframework"

rm -rf "$output"
mv "$staging/BrushIOS.xcframework" "$output"
