#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
xcrun clang -fobjc-arc -Wall -Werror -framework Foundation -I"$ROOT/src" \
    "$ROOT/tests/floating_tabs_crest_tests.m" "$ROOT/src/ApolloFloatingTabsCrests.m" -o "$OUT/tests"
"$OUT/tests"
