#import <UIKit/UIKit.h>
__BEGIN_DECLS
void ApolloDuoSplitScheduleUpdate(void);
/// A link tapped in `view` is about to go through Apollo's URL router; if it
/// opens from a split's detail page, the page it opens is pushed on top of it.
void ApolloDuoSplitNoteLinkSource(UIView *view);
/// The feed sidebar setting changed; Posts lays it out again.
void ApolloDuoSplitFeedSidebarChanged(void);
BOOL ApolloDuoSplitIsResizing(void);
/// A drag is moving the Posts columns; a cancelled one puts the old widths back.
BOOL ApolloDuoSplitIsColumnDragging(void);
/// The thread open beside the Posts feed page `feedPage` (its top page; one a
/// Back drag holds behind the feed counts), or nil.
UIViewController *ApolloDuoSplitThreadBesideFeed(UIViewController *feedPage);
/// `page`, open in the Posts thread pane, sits beside the feed column showing `layer`.
BOOL ApolloDuoSplitThreadBesideFeedLayer(UIViewController *page, CALayer *layer);
BOOL ApolloDuoSplitIsUnfolded(void);
BOOL ApolloDuoRequiresSubredditEnhancements(void);
/// Post & Comments: the comments row a post's left column shows instead (its
/// media row), folded to nothing, and its cell hidden while it is.
BOOL ApolloDuoPostSplitHidesRow(UITableView *table, NSIndexPath *path);
void ApolloDuoPostSplitDisplayCell(UITableView *table, UITableViewCell *cell, NSIndexPath *path);
/// YES (and pauses its video if anything started it) for a folded media row's
/// RichMediaHeaderCellNode or its RichMediaNode: it takes no visibility events
/// or unpause-all resumes while the left column plays the post.
BOOL ApolloDuoPostSplitSilencesHeader(id node);
/// A link post's CommentsHeaderCellNode leaves out its link card while the
/// left column shows the page. Safe off the main thread.
BOOL ApolloDuoPostSplitDropsLinkCard(id headerCellNode);
BOOL ApolloDuoSplitIsUnfoldedPortrait(void);
/// The window size the Duo layout follows: while a field is edited, a
/// height-only change keeps the size from before it.
CGSize ApolloDuoLayoutSize(CGSize liveSize);
/// Apollo shares the opened display with a window stacked above or below it
/// (Picture in Picture or another app on top): full width, but under 600pt tall.
BOOL ApolloDuoSplitIsShortPane(void);
/// Whether `table` is the subreddit list in the drawer that opens beside the
/// feed rail. The rail already holds the feed shortcuts and the favorites, so
/// the list leaves those rows out there.
BOOL ApolloDuoSplitListOmitsRailRows(UITableView *table);
/// The subreddit list reloaded; the feed rail rereads which shortcuts it has.
void ApolloDuoSplitSubredditListDidReload(UITableView *table);
/// The Original/Focused feed layout applies: unfolded, or a short pane.
BOOL ApolloDuoSplitShowsFeedLayout(void);
CGFloat ApolloDuoSplitTransitionContentWidth(UIView *view, CGFloat trailingInset);
UINavigationController *ApolloDuoSplitDetailNavigation(UINavigationController *navigation);
/// The feed column's own stack while the tab shows columns, else nil.
UINavigationController *ApolloDuoSplitFeedNavigation(UINavigationController *navigation);
/// The native tab root retained by Duo, including while its tab is offscreen.
/// Returns nil when the navigation controller has no Duo split state.
UIViewController *ApolloDuoSplitRootController(UINavigationController *navigation);
CGRect ApolloDuoSplitContentFrame(UIViewController *controller, UIView *coordinateView);
BOOL ApolloDuoSplitIsAccountFeedController(UIViewController *controller);
BOOL ApolloDuoSplitIsOwnAccountController(UIViewController *controller);
BOOL ApolloDuoSplitIsSubredditOverlayView(UIView *view);
/// Appearance only; both styles remain overlays for geometry and navigation.
BOOL ApolloDuoSplitIsGlassSubredditOverlayView(UIView *view);
BOOL ApolloDuoSplitIsSidebarController(UIViewController *controller);
BOOL ApolloDuoSplitRevealPostsList(UINavigationController *navigation);
/// Excludes containment controllers, the open drawer, and adapting columns.
BOOL ApolloDuoSplitAllowsNavigationSwipe(UINavigationController *navigation);
/// Only the Posts feed root can open its closed drawer with an edge swipe.
BOOL ApolloDuoSplitCanRevealPostsListWithSwipe(UINavigationController *navigation);
/// Closes the Posts subreddit drawer when it is open; NO when it was not.
BOOL ApolloDuoSplitDismissPostsList(UINavigationController *navigation);
/// The Posts subreddit drawer is open and not pinned.
BOOL ApolloDuoSplitPostsListCanClose(UINavigationController *navigation);
/// Returns from a visited profile dashboard to its retained Posts Back stack.
BOOL ApolloDuoSplitCanReturnFromVisitedProfile(UINavigationController *navigation);
BOOL ApolloDuoSplitReturnFromVisitedProfile(UINavigationController *navigation);
/// Forward swipes the split owns: back into a visited profile (after a Back
/// out of it, until the Posts pane moves on), and Account's detail pages.
BOOL ApolloDuoSplitCanForwardInSplit(UINavigationController *navigation);
/// The pane holds a forward page Apollo's own Back left.
BOOL ApolloDuoSplitHasForwardPage(UINavigationController *navigation);
/// The tab bar's pan drives Apollo's interactive Back on `navigation` (nil clears it).
void ApolloDuoSplitSetTabBarNativePan(UINavigationController *navigation, UIGestureRecognizer *pan);
/// Runs Apollo's own tab bar pan handler; on a Duo rail a held release
/// finishes past half the rail.
void ApolloDuoRunTabBarPanHandler(UINavigationController *navigation, UIPanGestureRecognizer *pan, void (^handler)(void));
BOOL ApolloDuoSplitForwardInSplit(UINavigationController *navigation);
/// Cover drags, Back and forward, for navigation the split lays out itself
/// (a visited profile, Account's detail, Back from a feed link beside a
/// thread): a picture of what shows now and a kept picture of the destination
/// slide with the finger; release swaps the real pages under them. NO from
/// Begin when there is no picture (Reduce Motion, a resize since); then
/// navigate on release.
BOOL ApolloDuoSplitBeginBackDrag(UINavigationController *navigation);
BOOL ApolloDuoSplitBeginForwardDrag(UINavigationController *navigation);
CGFloat ApolloDuoSplitCoverDragTravel(UINavigationController *navigation);
void ApolloDuoSplitMoveCoverDrag(UINavigationController *navigation, CGFloat shown);
void ApolloDuoSplitEndCoverDrag(UINavigationController *navigation, BOOL commit, CGFloat shown, CGFloat velocity);
/// The thread the last close (the button or a Back) took from beside the Posts
/// feed `nav`, while it can still come back: the feed page it was closed from
/// is on top and shows the same feed for the same account, no thread is open,
/// the split still pairs columns and nothing has forgotten it (another thread,
/// a feed change, an account switch, scrolling on when Forget Forward Swipe
/// After Scrolling is on, a memory warning, a long stay in the background).
/// Restore reopens it beside the feed, with any pages pushed over it, through
/// the normal open.
BOOL ApolloDuoSplitCanRestoreClosedThread(UINavigationController *nav);
BOOL ApolloDuoSplitRestoreClosedThread(UINavigationController *nav);
/// Forward drags: the closed thread's picture slides in with the finger.
/// NO from Begin when there is no picture to show; restore on release then.
BOOL ApolloDuoSplitBeginRestoreDrag(UINavigationController *nav);
CGFloat ApolloDuoSplitRestoreDragTravel(UINavigationController *nav);
void ApolloDuoSplitMoveRestoreDrag(UINavigationController *nav, CGFloat shown);
void ApolloDuoSplitEndRestoreDrag(UINavigationController *nav, BOOL restore, CGFloat shown, CGFloat velocity);
/// For ApolloForwardSwipeExpiry: the feed's closed thread counted as a forward
/// page (a token for it, nil without one) and its forget.
id ApolloDuoSplitClosedThreadToken(UINavigationController *nav);
void ApolloDuoSplitForgetClosedThreadAfterScrolling(UINavigationController *nav);
BOOL ApolloDuoSplitShowSidebar(UINavigationController *navigation);
/// A native pop here uncovers a real page of the same pane, not the Posts
/// backstop under a thread, an empty detail's placeholder or Account's Overview.
BOOL ApolloDuoSplitPopRevealsContent(UINavigationController *navigation);
/// The Posts thread pane shows a thread right above its backstop.
BOOL ApolloDuoSplitCanDragThreadClosed(UINavigationController *navigation);
/// Takes the thread pane from where it is; its offset, or -1 when it can't.
CGFloat ApolloDuoSplitBeginThreadDrag(UINavigationController *navigation);
void ApolloDuoSplitDragThread(UINavigationController *navigation, CGFloat offset);
CGFloat ApolloDuoSplitThreadDragTravel(UINavigationController *navigation);
/// Closes the thread from `offset` with the finger's velocity, or springs back.
void ApolloDuoSplitEndThreadDrag(UINavigationController *navigation, BOOL close, CGFloat offset, CGFloat velocity);
/// Subreddit list drags from the feed root. `shown` runs 0 (hidden) to travel.
BOOL ApolloDuoSplitBeginListDrag(UINavigationController *navigation);
/// A closing drag on the shown subreddit list.
BOOL ApolloDuoSplitBeginListCloseDrag(UINavigationController *navigation);
CGFloat ApolloDuoSplitListDragTravel(UINavigationController *navigation);
CGFloat ApolloDuoSplitListDragStart(UINavigationController *navigation);
void ApolloDuoSplitMoveListDrag(UINavigationController *navigation, CGFloat shown);
void ApolloDuoSplitEndListDrag(UINavigationController *navigation, BOOL show, CGFloat velocity);
__END_DECLS

void ApolloDuoSplitPrepareOverlaySurface(UIView *surface);

BOOL ApolloDuoSplitSuppressesFeedActions(UIViewController *controller);

UIColor *ApolloDuoSplitOverlayBackground(UIView *view, UIColor *color);
