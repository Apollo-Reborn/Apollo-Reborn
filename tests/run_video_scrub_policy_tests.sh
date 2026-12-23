#!/bin/sh

set -eu

# Build the scrub rules (#1785) as a macOS executable and run whole drags through
# them, with the control bar coming and going under the finger.
test_repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-video-scrub-policy-tests.XXXXXX")
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM

xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror \
    -fsanitize=address,undefined -framework Foundation -I "$test_repo_root/src" \
    "$test_repo_root/tests/video_scrub_policy_tests.m" -o "$test_build_dir/tests"

"$test_build_dir/tests"
