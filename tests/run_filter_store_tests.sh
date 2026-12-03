#!/bin/bash
# Filter list text, order and storage (src/ApolloFilterText.m, src/ApolloPostFilterStore.m,
# src/ApolloTagFilterStore.m), compiled as shipped.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-const-variable \
    -fsanitize=address,undefined -framework Foundation -Isrc \
    src/ApolloFilterText.m src/ApolloPostFilterStore.m src/ApolloTagFilterStore.m \
    tests/filter_store_tests.m -o "$work/tests"
# The binary's defaults domain is its own name, and the test clears its keys when done.
"$work/tests"
