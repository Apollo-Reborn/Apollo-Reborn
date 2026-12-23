// ApolloEditorToolbarLayout — which buttons the text editor's toolbar shows and
// in what order (Settings > Interface > Customize Editor Toolbar).
//
// One saved layout covers both versions of the toolbar. Liquid Glass shows every
// button in one strip that scrolls sideways. The classic toolbar has a fixed row
// ending in •••, so there each button also has a place: the row or the ••• menu.
// Glass keeps that place but ignores it.
//
// Foundation only, so tests/run_editor_toolbar_layout_tests.sh can run it.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ApolloEditorToolbarItem : NSObject
@property (nonatomic, copy, readonly) NSString *itemID;
@property (nonatomic, copy, readonly) NSString *title;
// Apollo's icon asset; nil for the tweak's own buttons (GIF, Translate).
@property (nonatomic, copy, readonly, nullable) NSString *assetName;
// Apollo's Action kind when the button is a row of its ••• sheet, NSNotFound
// when it is a button of the row itself.
@property (nonatomic, readonly) NSUInteger actionKind;
@end

#ifdef __cplusplus
extern "C" {
#endif

extern NSString *const ApolloEditorToolbarItemPhoto;
extern NSString *const ApolloEditorToolbarItemGIF;
extern NSString *const ApolloEditorToolbarItemLink;
extern NSString *const ApolloEditorToolbarItemBold;
extern NSString *const ApolloEditorToolbarItemItalic;
extern NSString *const ApolloEditorToolbarItemSubreddit;
extern NSString *const ApolloEditorToolbarItemUser;
extern NSString *const ApolloEditorToolbarItemTranslate;

// Every button in Apollo's order: the row's, then the ••• sheet's.
NSArray<ApolloEditorToolbarItem *> *ApolloEditorToolbarCatalog(void);
ApolloEditorToolbarItem *_Nullable ApolloEditorToolbarItemWithID(NSString *itemID);
NSString *_Nullable ApolloEditorToolbarItemIDForActionKind(NSUInteger kind);
// The catalogue's IDs without a button the editor doesn't have right now:
// Translate, while its switch in Translation settings is off. Its place and
// visibility stay saved.
NSArray<NSString *> *ApolloEditorToolbarOfferedItemIDs(void);

// Whether anything differs from Apollo's own toolbar. NO means the runtime
// leaves the toolbar exactly as it was built.
BOOL ApolloEditorToolbarIsCustomized(void);
BOOL ApolloEditorToolbarHasCustomOrder(void);
BOOL ApolloEditorToolbarHasHiddenItems(void);

// All catalogue IDs in the saved order. One the saved order doesn't know (added
// by a later version) follows the button it follows by default.
NSArray<NSString *> *ApolloEditorToolbarOrder(void);
BOOL ApolloEditorToolbarItemIsHidden(NSString *itemID);
// Classic only: the button's place is the ••• menu.
BOOL ApolloEditorToolbarItemIsInMenu(NSString *itemID);

// The offered buttons to show, in the saved order. An offered ID the catalogue
// doesn't know is never dropped; it stays after the button it was offered after.
NSArray<NSString *> *ApolloEditorToolbarArrange(NSArray<NSString *> *offered);

// Classic: splits the arranged buttons into the row and the ••• menu. `slots` is
// how many buttons fit in the row, ••• included; those that don't fit lead the
// menu. A button the catalogue doesn't know always stays in the row.
void ApolloEditorToolbarSplit(NSArray<NSString *> *offered, NSUInteger slots,
                              NSArray<NSString *> *_Nonnull *_Nonnull outRow,
                              NSArray<NSString *> *_Nonnull *_Nonnull outMenu);

/// Classic: how many buttons, ••• included, fit in a bar this wide.
NSUInteger ApolloEditorToolbarSlotsForWidth(CGFloat width);
/// Classic: each slot's leading edge. Buttons start at the left, never further
/// apart than in Apollo's own row, and ••• keeps its spot at the right.
NSArray<NSNumber *> *ApolloEditorToolbarSlotOffsets(CGFloat width, NSUInteger count, BOOL endsWithMore);
// One slot's width in the classic row.
extern const CGFloat ApolloEditorToolbarSlotWidth;

void ApolloEditorToolbarSetOrder(NSArray<NSString *> *order);
// Classic: the row's buttons and the ••• menu's, each in order.
void ApolloEditorToolbarSetRowAndMenu(NSArray<NSString *> *row, NSArray<NSString *> *menu);
void ApolloEditorToolbarSetItemHidden(NSString *itemID, BOOL hidden);
// Order and places back to Apollo's, visibility kept.
void ApolloEditorToolbarResetOrder(void);
void ApolloEditorToolbarReset(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
