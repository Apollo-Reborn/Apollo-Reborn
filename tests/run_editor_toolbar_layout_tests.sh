#!/bin/sh

set -eu

# Build the editor toolbar's layout rules as a macOS Foundation executable and run them.
test_repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-editor-toolbar-tests.XXXXXX")
test_binary="$test_build_dir/editor_toolbar_layout_tests"
trap 'rm -f -- "$test_binary"; rmdir -- "$test_build_dir"' EXIT HUP INT TERM

xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-const-variable \
    -framework Foundation \
    -I "$test_repo_root/src" \
    "$test_repo_root/src/ApolloEditorToolbarLayout.m" \
    "$test_repo_root/tests/editor_toolbar_layout_tests.m" \
    -o "$test_binary"

"$test_binary"
