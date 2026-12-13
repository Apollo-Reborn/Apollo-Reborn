#!/bin/sh
set -eu

test_repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-feed-video-prewarm.XXXXXX")
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM

# Extract the shipping pre-warm build code, not a second implementation of it.
# ASVideoNode and the AVFoundation asset, item and player are doubled by the
# Foundation-only harness.
python3 - "$test_repo_root" "$test_build_dir" "${1:-$test_repo_root/src/ApolloFeedVideoScrolling.xm}" <<'PY'
from pathlib import Path
import sys

root, output, source_path = map(Path, sys.argv[1:])
source = source_path.read_text()
start = source.index('// Background builds per asset: the first build plus one retry')
end = source.rindex('// ====', start, source.index('// MARK: - Video cells draw asynchronously'))
test = (root / 'tests/feed_video_prewarm_lifetime_tests.m').read_text()
marker = '// INCLUDE_PRODUCTION_FEED_VIDEO_PREWARM'
assert test.count(marker) == 1, 'pre-warm insertion marker missing or duplicated'
(output / 'FeedVideoPrewarm.m').write_text(test.replace(marker, source[start:end]))
PY

xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
    -fsanitize=address,undefined -framework Foundation \
    "$test_build_dir/FeedVideoPrewarm.m" -o "$test_build_dir/feed_video_prewarm_lifetime_tests"
"$test_build_dir/feed_video_prewarm_lifetime_tests"
