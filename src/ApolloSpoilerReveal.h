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
// `revealedTexts` replaced by the revealed text, or nil when nothing changes.
// Two texts match when they have the same number of spoiler runs and the same
// characters outside them (ends trimmed), so a spoiler is only ever revealed in
// another rendering of the same comment body, at the same position. The copied
// text drops the "Spoiler" attribute, so it draws as plain body text, and takes
// the copy's own body font and color where those differ from the source's.
NSAttributedString *_Nullable ApolloSpoilerRevealCopy(NSAttributedString *copy,
                                                      NSArray<NSAttributedString *> *revealedTexts);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
