#!/bin/sh

set -eu

# Build Anime Lookup's client and sign-in code as shipped (the sign-in half uses
# UIKit, hence Mac Catalyst) and run it against made-up trackers. No network.
test_repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-anime-client-tests.XXXXXX")
test_binary="$test_build_dir/anime_tracker_client_tests"
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM
test_sdk=$(xcrun --sdk macosx --show-sdk-path)

xcrun --sdk macosx clang -target arm64-apple-ios17.0-macabi -fobjc-arc -fblocks -Wall -Wextra \
    -iframework "$test_sdk/System/iOSSupport/System/Library/Frameworks" \
    -framework UIKit -framework AuthenticationServices -framework Security \
    -I "$test_repo_root/src" -I "$test_repo_root/tests" \
    "$test_repo_root/src/ApolloAnimeDetection.m" \
    "$test_repo_root/src/ApolloAnimeTracker.m" \
    "$test_repo_root/src/ApolloAnimeTrackerAuth.m" \
    "$test_repo_root/tests/anime_tracker_client_tests.m" \
    -o "$test_binary"

"$test_binary"
