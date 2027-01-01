#!/bin/sh
# Lifts the toy animation guard out of ApolloPixelPals.xm and runs it on toys that are
# taken away mid-game, in Mac Catalyst.
set -eu

test_repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-pixel-pal-toys.XXXXXX")
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM

python3 - "$test_repo_root" "$test_build_dir" <<'PY'
from pathlib import Path
import sys

root, output = map(Path, sys.argv[1:])
source = (root / "src/ApolloPixelPals.xm").read_text()
start_marker = "static NSUInteger sPalLiveToyCount = 0;"
end_marker = "%hook UIDynamicAnimator"
if source.count(start_marker) != 1 or source.count(end_marker) != 1:
    raise SystemExit("cannot uniquely locate the production toy guard")
start = source.index(start_marker)
production = source[start:source.index(end_marker, start)]
# The guard only helps if the hooks use it.
hooks = source[source.index(end_marker, start):]
for needed, count in (("ApolloPalNoteAnimatedToy((UIView *)self);", 3),
                      ("ApolloPalGuardToyAnimation(&animations, &completion);", 1),
                      ("ApolloPalTrackToy(view);", 1)):
    if hooks.count(needed) != count:
        raise SystemExit("expected %d use(s) of %s in the hooks" % (count, needed))
fixture = (root / "tests/pixel_pal_toy_tests.m").read_text()
marker = "// PRODUCTION_PIXEL_PAL_TOYS\n"
if fixture.count(marker) != 1:
    raise SystemExit("test fixture production marker is missing or duplicated")
(output / "PixelPalToys.m").write_text(fixture.replace(marker, production))
PY

test_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror \
    -target "$(uname -m)-apple-ios15.0-macabi" -isysroot "$test_sdk" \
    -iframework "$test_sdk/System/iOSSupport/System/Library/Frameworks" -L"$test_sdk/System/iOSSupport/usr/lib" \
    -framework Foundation -framework UIKit -framework CoreGraphics \
    "$test_build_dir/PixelPalToys.m" -o "$test_build_dir/pixel_pal_toy_tests"
"$test_build_dir/pixel_pal_toy_tests"
