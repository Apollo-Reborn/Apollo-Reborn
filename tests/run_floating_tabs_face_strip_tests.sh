#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
SDK="$(xcrun --sdk macosx --show-sdk-path)"
xcrun swiftc -parse-as-library -target arm64-apple-ios15.0-macabi -sdk "$SDK" \
    -Fsystem "$SDK/System/iOSSupport/System/Library/Frameworks" \
    "$ROOT/src/ApolloFloatingTabsFaceStrip.swift" "$ROOT/tests/floating_tabs_face_strip_tests.swift" -o "$OUT/tests"
"$OUT/tests"
