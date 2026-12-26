#!/bin/sh
# Lifts the title search layout out of ApolloLiquidGlass.xm and runs it on a search
# field and suggestion label in Mac Catalyst.
set -eu

test_repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-jump-bar-search-alignment.XXXXXX")
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM

python3 - "$test_repo_root" "$test_build_dir" <<'PY'
from pathlib import Path
import sys

root, output = map(Path, sys.argv[1:])
source = (root / "src/ApolloLiquidGlass.xm").read_text()
start_marker = "static UITextField *ApolloVisibleTitleSearchField(UIView *root) {"
end_marker = "static BOOL ApolloViewIsProfileNavTitleView("
if source.count(start_marker) != 1 or source.count(end_marker) != 1:
    raise SystemExit("cannot uniquely locate the production title search layout")
start = source.index(start_marker)
production = source[start:source.index(end_marker, start)]
fixture = (root / "tests/jump_bar_search_alignment_tests.m").read_text()
marker = "// PRODUCTION_JUMP_BAR_SEARCH\n"
if fixture.count(marker) != 1:
    raise SystemExit("test fixture production marker is missing or duplicated")
(output / "JumpBarSearch.m").write_text(fixture.replace(marker, production))
PY

test_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror \
    -target "$(uname -m)-apple-ios15.0-macabi" -isysroot "$test_sdk" \
    -iframework "$test_sdk/System/iOSSupport/System/Library/Frameworks" -L"$test_sdk/System/iOSSupport/usr/lib" \
    -framework Foundation -framework UIKit -framework CoreGraphics \
    "$test_build_dir/JumpBarSearch.m" -o "$test_build_dir/jump_bar_search_alignment_tests"
"$test_build_dir/jump_bar_search_alignment_tests"
