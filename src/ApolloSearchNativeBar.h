// ApolloSearchNativeBar.h
//
// Native Liquid Glass feed search (see ApolloSearchNativeBar.xm). Exports the
// gates other modules key on so the legacy in-place machinery and the
// Community Highlights re-attach can defer to the native session.

#import <UIKit/UIKit.h>

// C linkage: ApolloPaneChrome.m (Objective-C) calls into this module too.
__BEGIN_DECLS

// YES when the native nav-bar search system owns feed search (Liquid Glass).
BOOL ApolloNativeFeedSearchEnabled(void);

// YES while THIS feed table is mid-native-search with a non-empty query.
BOOL ApolloNativeFeedSearchActiveQuery(UIScrollView *tableView);

// Flush and restore an expanded feed search before a cancelled navigation is drawn.
void ApolloNativeFeedSearchRestoreCancelledNavigation(UIViewController *vc);

// The Duo split is about to move this feed or comments page to its other
// column. A list resting at its revealed top keeps the bar revealed through
// the move.
void ApolloNativeFeedSearchWillMoveBetweenColumns(UIViewController *vc);
// ...and the move has been laid out: repair the bar before anything captures it.
void ApolloNativeFeedSearchFinishColumnMove(UIViewController *vc);

// A programmatic scroll to the top of a managed list is about to run (the
// status-bar tap's jump). The bar is revealed once the list lands at its rest;
// a collapsed bar reached by the user's own scrolling is left alone otherwise.
void ApolloNativeFeedSearchWillScrollToTop(UIScrollView *scrollView);

// Host-owned Duo controls use UIKit's native navigation layout above Search.
// Pass nil controls to remove this host's items when changing owner or folding.
// layoutLeading places Layout right after List (opened portrait) instead of at
// the trailing edge (opened landscape).
void ApolloNativeFeedSearchSetDuoControls(UIViewController *vc, UIBarButtonItem *list,
                                        UIBarButtonItem *split, UIBarButtonItem *layout,
                                        BOOL layoutLeading);

// Search Bars Off: ••• Find in Comments and Cmd-F attach a bar for one search.
// YES when the thread has a bar to search with.
BOOL ApolloNativeFeedSearchAttachFindSearch(UIViewController *vc);
// Ends an idle Find search: detaches its bar and restores the item's placement.
void ApolloNativeFeedSearchEndIdleFindSearch(UIViewController *vc);
// YES while a Find search is attached (the iPad pane leaves its placement alone).
BOOL ApolloNativeFeedSearchIsFindSearch(UIViewController *vc);

// Preserve registered trailing controls when Apollo replaces its action items.
NSArray<UIBarButtonItem *> *ApolloNativeFeedSearchDuoTrailingItems(UINavigationItem *item,
                                                                NSArray<UIBarButtonItem *> *items);

__END_DECLS
