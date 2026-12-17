#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

// Press, slide and lift on the feed title ("Home ▾"), as on the navigation
// buttons that open a menu (ApolloNavigationMenuHold.h, issue #1871).
//
// The title opens Apollo's own scrolling list, or our sheet, not a menu, so UIKit
// doesn't carry the touch into it. This follows the finger instead: it highlights
// the row under it, scrolls at the list's edges and picks the row on lift. A tap
// on the title works exactly as before.

// Lets a press that starts on a row of the open list slide to another row.
// `atOnce`: no hold is needed while all rows fit, because a drag there does
// nothing else.
void ApolloSubredditSwitcherHoldPrepareList(UITableView *list, BOOL atOnce);

__END_DECLS
NS_ASSUME_NONNULL_END
