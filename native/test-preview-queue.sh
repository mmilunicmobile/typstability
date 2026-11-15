#!/usr/bin/env bash
set -euo pipefail

native_dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
sources="$native_dir/macos/Sources/Typstability"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/typstability-preview-queue.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

xcrun --sdk macosx swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "$scratch/module-cache" \
    "$sources/Engine.swift" "$sources/PreviewQueue.swift" \
    "$native_dir/macos/Tests/PreviewQueueTests.swift" -o "$scratch/tests"
"$scratch/tests"
