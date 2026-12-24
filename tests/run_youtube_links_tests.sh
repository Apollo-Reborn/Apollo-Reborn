#!/bin/sh
set -eu
root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
tmp=$(mktemp -d /tmp/apollo-youtube-links-tests.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
xcrun --sdk macosx clang -fobjc-arc -Wall -Werror -I "$root/src" -framework Foundation \
    "$root/tests/youtube_links_tests.m" "$root/src/ApolloYouTubeLinks.m" -o "$tmp/tests"
"$tmp/tests"
