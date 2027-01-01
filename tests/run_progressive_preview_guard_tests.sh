#!/bin/sh
# Lifts the PINProgressiveImage hook body out of ApolloAsyncDisplayGuard.xm and runs it
# around an original that draws, returns nothing, or raises.
set -eu

test_repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-progressive-preview.XXXXXX")
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM

python3 - "$test_repo_root" "$test_build_dir" <<'PY'
from pathlib import Path
import sys

root, output = map(Path, sys.argv[1:])
source = (root / "src/ApolloAsyncDisplayGuard.xm").read_text()
start_marker = "%hook PINProgressiveImage\n"
if source.count(start_marker) != 1:
    raise SystemExit("cannot uniquely locate the production preview hook")
start = source.index(start_marker) + len(start_marker)
production = source[start:source.index("%end", start)]
if production.count("%orig") != 1 or "- (id)l_postProcessImage:(UIImage *)image withProgress:(float)progress" not in production:
    raise SystemExit("the production preview hook no longer has the expected shape")
production = production.replace("%orig", "sOriginal(image, progress)")
fixture = (root / "tests/progressive_preview_guard_tests.m").read_text()
marker = "// PRODUCTION_PREVIEW_HOOK\n"
if fixture.count(marker) != 1:
    raise SystemExit("test fixture production marker is missing or duplicated")
fixture = fixture.replace("@interface PreviewHook : NSObject\n",
                          "@interface PreviewHook : NSObject\n- (id)l_postProcessImage:(UIImage *)image withProgress:(float)progress;\n")
(output / "PreviewGuard.m").write_text(fixture.replace(marker, production))
PY

xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -framework Foundation \
    "$test_build_dir/PreviewGuard.m" -o "$test_build_dir/progressive_preview_guard_tests"
"$test_build_dir/progressive_preview_guard_tests"
