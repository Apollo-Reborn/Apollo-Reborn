#!/bin/sh

set -eu

# Profile roles (src/ApolloProfileRoles.h): the badge, colored name and picture ring
# some people carry, on profiles, beside names and in chats. Their code is apart from the profile header's, so a change to the
# header can drop a hook without anything failing to build. The first half checks that
# every hook is still there, the second runs the logic.
test_repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
header="$test_repo_root/src/ApolloUserAvatars.xm"
bylines="$test_repo_root/src/ApolloProfileRolesBylines.xm"
failed=0

# method <file> <start of its first line>: that function or method, to its closing brace. In the
# profile header's file only that class's methods count.
method() {
    awk -v start="$2" 'BEGIN { any = (ARGV[1] !~ /ApolloUserAvatars/); inside = any } /^@implementation/ { inside = any || ($2 == "ApolloProfileHeaderView") } /^@end/ { inside = any }
        index($0, start) == 1 && !/\);/ && !/;$/ && (inside || start !~ /^-/) { on = 1 } on { print } on && /^}/ { exit }' "$1"
}
needs() { # needs <file> <method> <text> <what breaks without it>
    if ! method "$1" "$2" | grep -qF -- "$3"; then
        echo "FAIL: \"$3\" is missing from \"$2\" ($(basename "$1")): $4" >&2
        failed=1
    fi
}

needs "$header" '- (instancetype)initWithFrame:' 'initWithHeader:self' 'no marks on profiles'
needs "$header" '- (void)applyProfileInfo:' 'self.roleDecoration.username =' 'the header never learns whose profile it is'
needs "$header" '- (void)layoutSubviews' '[self.roleDecoration layout]' 'the marks are never placed'
needs "$header" '- (void)traitCollectionDidChange:' '[self.roleDecoration refreshAppearance]' 'a light/dark change paints over the name'
needs "$header" '- (CGFloat)apollo_actionsYForLayout:' 'self.roleDecoration.rowHeight' 'the pill overlaps what is under it'
needs "$header" '- (CGFloat)apollo_layoutDuoCompactForWidth:' 'self.roleDecoration.rowHeight' 'the pill overlaps what is under it (iPhone Duo, Classic)'
needs "$header" '- (CGFloat)duoHeaderHeightForWidth:' '+ self.roleDecoration.rowHeight' 'the header is too short (iPhone Duo)'
needs "$header" '- (void)apollo_layoutContent' '+ self.roleDecoration.rowHeight' 'the pill overlaps what is under it (iPhone Duo)'
needs "$header" 'static NSAttributedString *ApolloAttributedTextByPrependingAvatar(' 'ApolloProfileRoleRingedAvatar(' 'no ring on inline pictures'
needs "$header" 'static void ApolloProfileInstallOrUpdateHeader(' 'ApolloProfileRoleUpdatePlainHeader(' 'no pill on the stock profile'
needs "$test_repo_root/src/ApolloChatsFilter.xm" 'static void ApolloInboxCellApplyAvatar(' 'ApolloProfileRoleRingPicture(' 'no ring on inbox pictures'
for class in _TtC6Apollo15CommentCellNode _TtC6Apollo12PostInfoNode _TtC6Apollo13InboxCellNode ASTextNode ASTextNode2 _TtC6Apollo16ApolloButtonNode; do
    grep -qx "%hook $class" "$bylines" || { echo "FAIL: $class is no longer hooked in ApolloProfileRolesBylines.xm" >&2; failed=1; }
done
chat="$test_repo_root/src/ApolloChatInlineImages.xm"
needs "$chat" 'static void ApolloChatApplyAvatarToCell(' 'ApolloProfileRoleStyledHeader(' 'no badge in message bubbles'
needs "$chat" 'static UIImage *ApolloChatAvatarImage(' 'ApolloProfileRoleRingedAvatar(' 'no ring in message bubbles'
needs "$chat" '- (CGRect)boundingRectWithSize:' 'ApolloChatRoleHeaderWidth(' 'a short message wraps its header line'
needs "$chat" 'static CGFloat ApolloChatBubbleDrawnTextHeight(' 'ApolloProfileRoleStyledHeader(' 'a bubble is measured without its badge'
needs "$test_repo_root/src/ApolloChatComposer.xm" 'static void ApolloComposerResolveTitle(' 'ApolloProfileRoleMarkTitleButton(' "no badge in a message thread's title"
needs "$test_repo_root/src/ApolloChatComposer.xm" 'static UIImage *ApolloComposerHeaderAvatar(' 'ApolloProfileRoleRingedAvatar(' "no ring in a message thread's title"
theme="$test_repo_root/src/ApolloThemeRuntime.xm"
needs "$theme" 'static NSAttributedString *NavigationTitleAttributedText(' 'ApolloProfileRoleRepaintName(' "a thread's title is painted one color"
needs "$theme" 'static void ApplyThemeToNavigationTitleContent(' 'ApolloProfileRoleButtonTitle(' "a thread's title loses its badge once it's on screen"
needs "$theme" '- (void)setAttributedTitle:(NSAttributedString *)title forState:(UIControlState)state {' 'ApolloProfileRoleButtonTitle(' "a thread's title never gets its badge"
web="$test_repo_root/src/ApolloDirectChatWeb.xm"
grep -qF 'ApolloProfileRolesWebScript(' "$web" && grep -qF 'ApolloProfileRolesDidChangeNotification' "$web" && grep -qF 'window.__apolloChatMarkRoles?.(' "$web" ||
    { echo "FAIL: ApolloDirectChatWeb.xm no longer marks Reddit's chat page, or not after a theme change" >&2; failed=1; }
grep -qF '"recipientButtonNode"' "$bylines" || { echo "FAIL: \"to someone\" on a sent message isn't marked" >&2; failed=1; }
needs "$test_repo_root/src/ApolloMaintainerTint.m" 'static BOOL ApolloIsMaintainerUsername(' 'ApolloProfileRoleForUsername(' "a maintainer's own tint shows through beside the name"
needs "$bylines" 'static void ApolloRoleRepaintBylines(' 'ApolloProfileRolesNoteAppearance(' 'light colors on dark rows after a theme change'
[ "$(grep -cF 'ApolloProfileRolesNoteAppearance(' "$bylines")" -ge 2 ] || { echo "FAIL: nothing reads dark at launch, so the first rows get light colors" >&2; failed=1; }
for file in ApolloProfileRoles.m ApolloProfileRolesBylines.xm; do
    grep -qF "\$(SRC_DIR)/$file" "$test_repo_root/Makefile" || { echo "FAIL: $file is not in the Makefile" >&2; failed=1; }
done
[ "$failed" -eq 0 ] || exit 1
echo "profile roles: every hook is in place"

test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-profile-roles-tests.XXXXXX")
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM
test_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx clang -target arm64-apple-ios17.0-macabi -fobjc-arc -fblocks -Wall -Wno-deprecated-declarations \
    -iframework "$test_sdk/System/iOSSupport/System/Library/Frameworks" -framework UIKit \
    -framework QuartzCore -framework CoreGraphics -framework WebKit \
    -I "$test_repo_root/src" \
    "$test_repo_root/tests/profile_roles_tests.m" \
    -o "$test_build_dir/profile_roles_tests"
"$test_build_dir/profile_roles_tests"
