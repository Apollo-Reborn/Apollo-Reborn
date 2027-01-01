#!/bin/sh
# A message thread around the keyboard and a Duo fold, on the real code from ApolloMessagesKeyboardInset.xm and ApolloDuoSplitView.xm.
set -eu
thread_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
thread_build=$(mktemp -d "${TMPDIR:-/tmp}/apollo-message-thread.XXXXXX")
trap 'rm -rf -- "$thread_build"' EXIT HUP INT TERM
python3 - "$thread_root" "$thread_build" <<'PY'
from pathlib import Path
import sys
root, build = map(Path, sys.argv[1:])
inset = (root / 'src/ApolloMessagesKeyboardInset.xm').read_text()
split = (root / 'src/ApolloDuoSplitView.xm').read_text()
def function(source, signature):
    start = source.index(signature)
    return source[start:source.index('\n}', start) + 2]
helpers = [function(inset, 'static void ApolloMessagesKeepListInRange('),
           function(split, 'static UIView *ApolloDuoMessageField('),
           'static __weak UIView *sDuoFoldTypingField;',
           function(split, 'static NSTimeInterval ApolloDuoRefreshReplyBar(')]
hook = function(inset, '- (void)handleKeyboardDidChangeState:')
if 'ApolloMessagesKeepListInRange(' not in hook.split('%orig', 1)[1]:
    sys.exit('FAIL: the keyboard handler no longer checks where it left the thread')
if 'ApolloDuoRefreshReplyBar(weakTabs)' not in split:
    sys.exit('FAIL: a fold no longer refreshes the reply bar')
fixture = (root / 'tests/message_thread_tests.m').read_text()
(build / 'tests.m').write_text(fixture.replace('// INCLUDE_PRODUCTION_THREAD_HELPERS', '\n'.join(helpers)))
PY
xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
    -fsanitize=address,undefined -framework Foundation -framework CoreGraphics \
    "$thread_build/tests.m" -o "$thread_build/tests"
"$thread_build/tests"
