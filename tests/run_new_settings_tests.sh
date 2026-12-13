#!/bin/sh

set -eu

# Build the new-setting dot rules as a macOS Foundation executable and run them.
test_repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-new-settings-tests.XXXXXX")
test_binary="$test_build_dir/new_settings_tests"
trap 'rm -f -- "$test_binary"; rmdir -- "$test_build_dir"' EXIT HUP INT TERM

xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
    -framework Foundation \
    -I "$test_repo_root/src" \
    "$test_repo_root/src/settings/ApolloNewSettingsModel.m" \
    "$test_repo_root/tests/new_settings_tests.m" \
    -o "$test_binary"

"$test_binary"
