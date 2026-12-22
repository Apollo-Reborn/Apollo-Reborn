#!/bin/sh
# Builds the production hook out of ApolloCommentVoteFlicker.xm for Mac Catalyst
# and runs it against UIKit's real trait collections.
set -eu

test_repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
test_logos=${LOGOS:-${THEOS:-$HOME/theos}/bin/logos.pl}
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-mac-focus-theme.XXXXXX")
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM

if [ ! -f "$test_logos" ]; then
    printf 'Logos not found at %s; set THEOS or LOGOS.\n' "$test_logos" >&2
    exit 1
fi

python3 - "$test_repo_root" "$test_build_dir" <<'PY'
from pathlib import Path
import sys

root, output = map(Path, sys.argv[1:])
source = (root / "src/ApolloCommentVoteFlicker.xm").read_text()
start_marker = "// MARK: - Mac window focus is not a theme change\n"
end_marker = "// MARK: - end Mac window focus is not a theme change\n"
if source.count(start_marker) != 1 or source.count(end_marker) != 1:
    raise SystemExit("cannot uniquely locate the production Mac focus fix")
start = source.index(start_marker) + len(start_marker)
production = source[start:source.index(end_marker, start)]
fixture = (root / "tests/mac_focus_theme_tests.m").read_text()
marker = "// PRODUCTION_MAC_FOCUS_THEME\n"
if fixture.count(marker) != 1:
    raise SystemExit("test fixture production marker is missing or duplicated")
(output / "MacFocusTheme.xm").write_text(fixture.replace(marker, production))
PY

perl "$test_logos" -c generator=internal "$test_build_dir/MacFocusTheme.xm" > "$test_build_dir/MacFocusTheme.mm"
test_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx clang++ -fobjc-arc -Wall -Wextra -Werror -Wno-deprecated-declarations \
    -target "$(uname -m)-apple-ios16.0-macabi" -isysroot "$test_sdk" \
    -iframework "$test_sdk/System/iOSSupport/System/Library/Frameworks" -L"$test_sdk/System/iOSSupport/usr/lib" \
    -framework Foundation -framework UIKit \
    "$test_build_dir/MacFocusTheme.mm" -o "$test_build_dir/mac_focus_theme_tests"
"$test_build_dir/mac_focus_theme_tests"
