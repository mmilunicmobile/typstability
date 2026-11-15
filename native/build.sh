#!/usr/bin/env bash
set -euo pipefail

usage() {
    echo "Usage: $0 [--tinymist /path/to/tinymist]"
    echo "Build a local macOS app bundle. TINYMIST_BIN can also specify the optional language server."
}

tinymist_bin=${TINYMIST_BIN:-}
if [[ $# -eq 1 && ( $1 == --help || $1 == -h ) ]]; then
    usage
    exit 0
fi
if [[ $# -gt 0 ]]; then
    if [[ $# -ne 2 || $1 != --tinymist ]]; then
        usage >&2
        exit 2
    fi
    tinymist_bin=$2
fi

if [[ $(uname -s) != Darwin ]]; then
    echo 'Building Typstability requires macOS.' >&2
    exit 1
fi
if [[ -n $tinymist_bin && ! -f $tinymist_bin ]]; then
    echo "Tinymist binary could not be found at $tinymist_bin" >&2
    exit 1
fi

native_dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
repo_dir=$(dirname -- "$native_dir")
engine_dir="$native_dir/engine"
build_dir="$native_dir/build"
app="$build_dir/Typstability.app"
mkdir -p "$build_dir"
staging=$(mktemp -d "$build_dir/.staging.XXXXXX")
trap 'rm -rf "$staging"' EXIT
contents="$staging/Typstability.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources/fonts"

export MACOSX_DEPLOYMENT_TARGET=14.0
cargo build --locked --release --manifest-path "$engine_dir/Cargo.toml" --target-dir "$engine_dir/target"
xcrun --sdk macosx swiftc -swift-version 5 -O -whole-module-optimization \
    -target "$(uname -m)-apple-macosx${MACOSX_DEPLOYMENT_TARGET}" \
    -module-cache-path "$build_dir/module-cache" \
    -I "$native_dir/include" \
    "$native_dir/macos/Sources/Typstability/"*.swift \
    "$engine_dir/target/release/libtypstability_engine.a" \
    -liconv -Xlinker -dead_strip -o "$contents/MacOS/Typstability"

cp "$native_dir/macos/Info.plist" "$contents/Info.plist"
cp "$repo_dir/src/assets/fonts/"*.otf "$contents/Resources/fonts/"

xcrun --sdk macosx swift -module-cache-path "$build_dir/module-cache" \
    "$native_dir/macos/BuildIcon.swift" "$repo_dir/public/typstability-logo.png" "$contents/Resources/AppIcon.icns"

if [[ -n $tinymist_bin ]]; then
    install -m 0755 "$tinymist_bin" "$contents/MacOS/tinymist"
    codesign --force --sign - "$contents/MacOS/tinymist"
fi
codesign --force --sign - "$staging/Typstability.app"
codesign --verify --deep --strict "$staging/Typstability.app"

rm -rf "$app"
mv "$staging/Typstability.app" "$app"
printf '%s\n' "$app"
