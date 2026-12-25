#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// The saved categories as a menu, the ones holding `fullName` (t3_… or t1_…)
// checked, then Add Category. Picking one files the item there or takes it out;
// on iOS 16 and later the menu stays open for the next pick. `presenter` gives
// the screen to open the new category page from.
UIMenu *ApolloSavedCategoryMenu(NSString *fullName, UIViewController *_Nullable (^presenter)(void));

// Adds the same list as a "Categories" submenu below Unsave in the
// touch-and-hold menu of a post or comment (`item`, an RDKLink or RDKComment).
// Returns `menu` itself without an Unsave row: the item isn't saved, or this is
// the menu of an image or link in it.
UIMenu *_Nullable ApolloSavedCategoryAddToContextMenu(UIMenu *_Nullable menu, id _Nullable item, UIView *_Nullable sourceView);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
