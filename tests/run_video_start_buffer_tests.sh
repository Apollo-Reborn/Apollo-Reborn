#!/bin/sh

set -eu

# Build the real start-of-stream read-ahead limit (AVFoundation-only) as a macOS
# executable and check when it is applied and when it is lifted (#1950).
test_repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-video-start-buffer-tests.XXXXXX")
test_binary="$test_build_dir/video_start_buffer_tests"
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM

xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
    -fsanitize=address,undefined -framework Foundation -framework AVFoundation \
    -I "$test_repo_root/src" \
    "$test_repo_root/src/ApolloVideoStartBuffer.m" \
    "$test_repo_root/tests/video_start_buffer_tests.m" \
    -o "$test_binary"

"$test_binary"
