#!/bin/bash
# Saved category lookup and styles (src/ApolloSavedCategoryStore.m), compiled as shipped.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The suite is the app group's own name; an app installed on this Mac under that
# name must not be touched, so the test builds with a name of its own.
sed 's/group\.com\.christianselig\.apollo/apollo-saved-category-store-tests/' \
    src/ApolloSavedCategoryStore.m > "$work/ApolloSavedCategoryStore.m"
xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-const-variable \
    -fsanitize=address,undefined -framework Foundation -Isrc \
    "$work/ApolloSavedCategoryStore.m" tests/saved_category_store_tests.m -o "$work/tests"
"$work/tests"
