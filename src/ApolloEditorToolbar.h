// ApolloEditorToolbar — applies the saved toolbar layout (ApolloEditorToolbarLayout)
// to the text editor's formatting bar, Apollo's QuickBarKeyboardView.
//
// This file lays out the classic bar and its ••• menu. On Liquid Glass the strip
// (ApolloComposerGlassToolbar) arranges its own buttons and shares the helpers.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

/// The layout ID of a button in Apollo's row. A button the catalogue doesn't
/// know gets an ID of its own, so the layout keeps it in place.
NSString *ApolloEditorToolbarItemIDForControl(UIView *bar, UIControl *control);
UIImage *_Nullable ApolloEditorToolbarIcon(NSString *itemID);

/// Presses a button of Apollo's row. When a subreddit blocks images, pressing
/// the photo button presses the overlay that explains why instead.
void ApolloEditorToolbarPressControl(UIView *_Nullable bar, UIControl *control);
/// Apollo's ••• handler builds its sheet synchronously; this returns that sheet,
/// all rows in it, without presenting it. `source` anchors any follow-up sheet.
id _Nullable ApolloEditorToolbarCaptureMoreSheet(UIView *_Nullable bar, UIView *source);
/// Runs a row of the ••• sheet from a button of its own. Every press builds a
/// fresh sheet, so the row acts on the current text and selection.
void ApolloEditorToolbarPerformMoreAction(UIView *_Nullable bar, UIView *source, NSUInteger actionKind);

/// Classic: how many buttons, ••• included, fit in a bar this wide.
NSUInteger ApolloEditorToolbarSlotsForWidth(CGFloat width);
/// Classic: each slot's leading edge. Buttons start at the left, never further
/// apart than in Apollo's own row, and ••• keeps its spot at the right.
NSArray<NSNumber *> *ApolloEditorToolbarSlotOffsets(CGFloat width, NSUInteger count, BOOL endsWithMore);
/// Classic: whether this lays out the bar's row right now. The GIF button's
/// spacing (ApolloMarkdownToolbarGif) leaves such a row alone.
BOOL ApolloEditorToolbarOwnsRow(UIView *_Nullable view);
/// Lay the row out again after a control was added to `view`'s bar. Not from the
/// bar's own layout pass, which would never finish.
void ApolloEditorToolbarSetNeedsLayout(UIView *_Nullable view);
/// Classic: called for every sheet about to be presented. Gives the one the •••
/// button is opening the rows the saved layout has there.
void ApolloEditorToolbarPrepareMoreSheet(UIViewController *controller);

__END_DECLS
NS_ASSUME_NONNULL_END
