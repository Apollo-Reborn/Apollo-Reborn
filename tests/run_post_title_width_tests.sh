#!/bin/sh
set -eu

test_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
build=$(mktemp -d "${TMPDIR:-/tmp}/apollo-post-title-width.XXXXXX")
trap 'rm -rf "$build"' EXIT HUP INT TERM

xcrun --sdk macosx clang \
    -std=c11 -Wall -Wextra -Werror -pedantic \
    -fsanitize=address,undefined \
    -I"$test_root/src" \
    "$test_root/tests/post_title_width_tests.c" \
    -o "$build/post_title_width_tests"

"$build/post_title_width_tests"
