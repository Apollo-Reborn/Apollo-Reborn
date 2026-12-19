#!/bin/sh

set -eu

# Build the anime lookup's post reader (Foundation-only) as a macOS executable
# and run it against the naming habits of the anime subreddits.
test_repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-anime-detection-tests.XXXXXX")
test_binary="$test_build_dir/anime_detection_tests"
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM

xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
    -fsanitize=address,undefined -framework Foundation \
    -I "$test_repo_root/src" \
    "$test_repo_root/src/ApolloAnimeDetection.m" \
    "$test_repo_root/tests/anime_detection_tests.m" \
    -o "$test_binary"

"$test_binary"
