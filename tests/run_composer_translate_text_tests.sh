#!/bin/bash
# The composer Translate button's text handling (src/ApolloComposerTranslateText.m),
# compiled as shipped.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-const-variable \
    -fsanitize=address,undefined -framework Foundation -framework NaturalLanguage -Isrc \
    src/ApolloComposerTranslateText.m tests/composer_translate_text_tests.m -o "$work/tests"
"$work/tests"
