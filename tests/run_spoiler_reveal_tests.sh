#!/bin/sh
set -eu

# Revealed spoilers copied into Share as Image / Select Text renderings (#1804):
# the Foundation-only matcher in src/ApolloSpoilerReveal.m.
repo=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
build=$(mktemp -d "${TMPDIR:-/tmp}/apollo-spoiler-reveal.XXXXXX")
trap 'rm -rf -- "$build"' EXIT HUP INT TERM

xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror \
    -I "$repo/src" -framework Foundation \
    "$repo/src/ApolloSpoilerReveal.m" "$repo/tests/spoiler_reveal_tests.m" \
    -o "$build/spoiler-reveal-tests"
"$build/spoiler-reveal-tests"
