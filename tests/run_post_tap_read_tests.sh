#!/bin/sh
# A tap on a post's media or link that the tweak answers itself (YouTube, X through
# Nitter, an app of its own) has to mark the post read, as Apollo's own does.
set -eu
root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
source="$root/src/ApolloShareLinks.xm"
tmp=$(mktemp -d /tmp/apollo-post-tap-read-tests.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

# Every `if` that answers a tap with one of these marks the post before it returns.
awk '
    pending { if (/ApolloMarkTappedPostRead\((self|owner)\);/) marked++; else { print "FAIL: line " NR - 1 " answers a tap without marking the post read"; bad = 1 } pending = 0 }
    /^ *if .*(ApolloTryOpenInDedicatedApp|ApolloTryOpenLinkPostThumbnailViaNitter|ApolloTryOpenYouTubeAsWebLink|ApolloTryOpenYouTubePostThumbnailAsWebLink|ApolloYouTubeInPostPlay)\(/ { pending = 1 }
    END { if (marked != 4) { print "FAIL: " marked + 0 " places mark the post, expected 4"; bad = 1 } else print "ok: all 4 places mark the post"; exit bad }
' "$source"

sed -n '/^static void ApolloMarkTappedPostRead(id node) {$/,/^}$/p' "$source" > "$tmp/post_tap_read_under_test.h"
grep -q ApolloReadSwiftWeakObjectIvar "$tmp/post_tap_read_under_test.h"
xcrun --sdk macosx clang -fobjc-arc -Wall -Werror -I "$root/src" -I "$tmp" -framework Foundation \
    "$root/tests/post_tap_read_tests.m" -o "$tmp/tests"
"$tmp/tests"
