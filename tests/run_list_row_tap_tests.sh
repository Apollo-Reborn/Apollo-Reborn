#!/bin/sh
set -eu

test_repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-list-row-tap-tests.XXXXXX")
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM

# The bridge names UIKit types, so build for Mac Catalyst: UIKit, but it runs right here.
sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx swiftc -parse-as-library -O -warnings-as-errors \
    -target "$(uname -m)-apple-ios15.0-macabi" \
    -Fsystem "$sdk/System/iOSSupport/System/Library/Frameworks" \
    -I "$sdk/System/iOSSupport/usr/lib/swift" \
    "$test_repo_root/src/ApolloSwiftIvarBridge.swift" \
    "$test_repo_root/tests/list_row_tap_tests.swift" \
    -o "$test_build_dir/list_row_tap_tests"
"$test_build_dir/list_row_tap_tests"
