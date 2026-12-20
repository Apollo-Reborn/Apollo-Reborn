// Text half of the revealed-spoiler fix (#1804): finds Apollo's spoiler runs in
// a rendered comment body and copies a spoiler the reader has revealed into
// another rendering of the same body. Foundation-only so
// tests/run_spoiler_reveal_tests.sh can compile it on the host; the hooks that
// track revealed comments and rewrite the copies live in
// ApolloSpoilerRevealCopies.xm.
//
// How Apollo marks a spoiler: its markdown renderer gives every `>!...!<` span
// one "Spoiler" attribute run whose value is a boxed Swift MarkdownSpoiler
// (isExpanded + the hidden text). Hidden, the run's characters are " SPOILER "
// drawn as a pill. Tapping it swaps the run's characters for the hidden text,
// still under one "Spoiler" run, and sets the comment's text node again. Every
// other rendering of the comment (Share as Image, the long-press preview,
// Select Text) is built from the markdown again, so it starts hidden.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Called from Logos (.xm, Objective-C++) as well as plain .m files.
#ifdef __cplusplus
extern "C" {
#endif

extern NSString *const ApolloSpoilerAttributeName;

// The ranges of `text`'s spoiler runs, in order.
NSArray<NSValue *> *ApolloSpoilerRuns(NSAttributedString *text);

// YES if the spoiler run at `range` is still hidden (shows Apollo's SPOILER pill).
BOOL ApolloSpoilerRunIsHidden(NSAttributedString *text, NSRange range);

// YES if `text` has at least one spoiler run the reader has revealed.
BOOL ApolloSpoilerTextHasRevealedRun(NSAttributedString *text);

// `copy` with every hidden spoiler that is revealed in a matching text of
// `revealedByComment[comment]` replaced by the revealed text, or nil when
// nothing changes. `comment` names the comment `copy` renders (its fullname);
// with no comment, or none recorded under it, the copy stays as Apollo drew it.
// Texts recorded under other comments are never used, however alike they look.
// Within the comment, two texts match when they have the same number of
// spoiler runs and the same characters outside them (ends trimmed), so a
// spoiler is only revealed at the same position in the same body. The copied
// text drops the "Spoiler" attribute, so it draws as plain body text, and takes
// the copy's own body font and color where those differ from the source's.
NSAttributedString *_Nullable ApolloSpoilerRevealCopy(
    NSAttributedString *copy, NSString *_Nullable comment,
    NSDictionary<NSString *, NSArray<NSAttributedString *> *> *revealedByComment);

// NO if one of `others` (the comment's other text nodes) matches `text` the
// way two renderings of one text match in ApolloSpoilerRevealCopy, so a
// revealed spoiler in `text` could be copied into the wrong node. Only texts
// that are unique in their comment are recorded as revealed.
BOOL ApolloSpoilerTextIsUniqueAmong(NSAttributedString *text, NSArray<NSAttributedString *> *others);

// The comment Select Text renders: `menuComment` (the fullname of the comment
// whose action menu opened last) while its raw markdown body
// `menuCommentBody` is exactly `markdown`, the text Select Text was given;
// nil otherwise. Select Text gets only the markdown, and two comments can share
// one body, so it is tied to the comment whose menu opened it, never to some
// other comment with the same body.
NSString *_Nullable ApolloSpoilerCommentForSelectText(NSString *_Nullable markdown, NSString *_Nullable menuComment,
                                                      NSString *_Nullable menuCommentBody);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
