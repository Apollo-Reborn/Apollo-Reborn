// Profile lists that load nothing show a message instead of a spinner forever.
//
// Reddit answers a profile's comments or posts listing with an empty page for
// every viewer except the owner when the owner hides that history from their
// profile (Reddit's own site says "u/x likes to keep their comments hidden").
// Many accounts do: nearly half of a sample of recent r/all commenters (11 of
// 24) returned no comments to anyone else. Several of Apollo 1.15.11's list
// screens never leave their loading spinner when a first page comes back with
// nothing, or fails:
//
//   * UserCommentsViewController (a profile's Comments) and FriendsViewController
//     (its Posts and Comments tabs) have no empty state at all. Their ListAdapter
//     data sources answer emptyView(for:) with AutoThemedSpinner() every time.
//     The comments completion also returns early on an error, without ending a
//     pull to refresh.
//   * PostsViewController (a profile's Posts, Upvoted, Downvoted and Hidden, and
//     Home, subreddit and multireddit feeds) has real empty states ("No
//     submitted posts", "No posts in Home", "r/x has been set to private ..."),
//     picked once its pagination is nil or the subreddit has an issue. But
//     ListAdapter only asks for the empty view while updating the list, and
//     handleNewLinks(_:withPagination:error:) doesn't update an empty list, so
//     the spinner it got while loading stays up. A failure with no known issue
//     picks the spinner again.
//
// Each of these lists hands RedditKit the pagination object it keeps for itself
// on a first page, and every one of their listings goes through
// -[RDKClient listingTaskWithPath:parameters:pagination:completion:], so that
// call identifies the list and reports how its first page ended:
//
//   * Posts: once the page has been handled, ask ListAdapter to re-evaluate the
//     list (tableNode:numberOfRowsInSection: schedules its empty-view pass), so
//     Apollo's own empty state replaces the spinner.
//   * The other lists with nothing in them, and any of them after a failure:
//     while that outcome stands, hide each spinner ListAdapter installs as the
//     list's empty view (it removes and re-creates the view on every update)
//     and show a message styled like Apollo's EmptyStateLabel in its place.
//
// A new first page (pull to refresh, a sort change) brings the spinner back
// until it finishes.
//
// Rate limit (issues #1649, #1664): Reddit refuses every request from an
// API-Key-Free session once its ten-minute budget is spent, until the window
// resets. ApolloWebJSON then holds the account (ApolloWebJSONOptionalReadBackoff)
// and a toast says to try again in a few minutes, but a list whose first page
// failed stayed on "Pull down to try again" until the user did. A first page
// that fails while Reddit holds the account that sent it now says it will load
// once the limit resets, and the list reloads itself (through its own pull to
// refresh action) when that account's hold ends, or as soon as the app is back
// in the foreground after that. Each list waits on its own request's account,
// and switching to another account ends the wait. Like the outcome, the wait
// follows whichever first page Apollo shows: the one that arrives last.
//
// Next pages wait too. Apollo asks for a list's next page whenever it's
// scrolled near its end (ASDK batch fetching), and during a limit every one of
// those requests is refused and answered with a "Loading next page failed"
// banner: scrolling at the end of Home sent 20 refused requests and dropped 20
// banners in half a minute (report of 2026-11-22). While Reddit holds the
// account a list's next page would be sent as, the list isn't asked for it, a
// line under its last row says why, and when the hold ends the list is asked
// again, so the page loads without another scroll. Apollo's own banner
// ("Loading next page failed", "Error loading posts") for a list page Reddit
// refused as the limit began is dropped as well: the rate-limit notice goes up
// at that same moment and says more. That banner is found from the page's own
// request, not from its text or the time. See "Next pages wait for the rate
// limit" and "The banner for a page the limit began with" below.
//
// A list Houston is answering (ApolloHouston.h: a subreddit's posts or a
// thread, with Use GraphQL on) doesn't wait. Its pages come from Reddit's
// GraphQL API, which is counted apart from the cookie Reddit is refusing, so
// they keep loading through a limit. If Houston declines one of that list's
// pages, the list waits like the others.

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "ApolloCommon.h"
#import "ApolloThemeRuntime.h"
#import "ApolloWebJSON.h"
#import "ApolloWebSessionStore.h"
#import "ApolloAccountCredentials.h"
#import "ApolloHouston.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloClasses.h"

extern "C" void ApolloSwiftAssignOptionalString(void *storage, const char *utf8Value);
extern "C" void ApolloSwiftAssignString(void *storage, const char *utf8Value);

@interface RDKPagination : NSObject
@property (copy, nonatomic) NSString *after;
- (NSDictionary *)dictionaryValue;
@end

@interface RDKClient : NSObject
@end

typedef void (^ApolloListPageCompletion)(NSArray *items, RDKPagination *nextPagination, NSError *error);

typedef NS_ENUM(NSInteger, ApolloListKind) {
    ApolloListKindUserComments = 0,
    ApolloListKindPosts,           // Apollo has its own empty states
    ApolloListKindFriendsPosts,
    ApolloListKindFriendsComments,
};

typedef NS_ENUM(NSInteger, ApolloListOutcome) {
    ApolloListOutcomeNone = 0, // no first page has finished: Apollo's spinner is right
    ApolloListOutcomeEmpty,    // the first page had nothing and no next page
    ApolloListOutcomeFailed,   // the first page failed
};

// One ListAdapter-backed list on a controller: the adapter, the pagination
// object the controller passes to RedditKit for it, what it lists, and the
// action its pull to refresh sends (it ignores the sender).
typedef struct {
    Class controllerClass;
    Ivar adapterIvar;
    Ivar paginationIvar;
    ApolloListKind kind;
    SEL refreshSelector;
} ApolloListSlot;

// One first page of one list. A new first page (load, pull to refresh, sort)
// replaces the list's state, so a state also identifies the request it was
// made for.
@interface ApolloListLoadState : NSObject
@property (nonatomic) ApolloListKind kind;
@property (nonatomic) ApolloListOutcome outcome;
@property (nonatomic, copy) NSString *username;
@property (nonatomic) BOOL timeFiltered;
// The API-Key-Free account that sent this first page, lowercased; nil for an
// API-key account.
@property (nonatomic, copy) NSString *account;
// The listing path this first page was sent to, as RedditKit has it
// ("r/apple/hot.json"). The list's next pages go to the same one.
@property (nonatomic, copy) NSString *path;
// The first page failed while Reddit was rate-limiting `account`; the list
// reloads itself once that account's limit resets (see the header).
@property (nonatomic) BOOL waitingForRateLimit;
@property (nonatomic, weak) id adapter;
@property (nonatomic, weak) id controller;
@property (nonatomic) SEL refreshSelector;
@end

@implementation ApolloListLoadState
@end

#pragma mark - Rate-limit decisions

// Foundation-only, so tests/run_list_rate_limit_tests.sh runs this block as is
// (from the ApolloListKind enum to the end marker below).

// How long after an account's hold ends its waiting lists reload. The hold
// ends by this device's clock; a reload that reached Reddit just before its own
// window turned over would be refused, and a refusal right before a reset holds
// for a whole new window.
static NSTimeInterval const kApolloListRateLimitRetryMargin = 5.0;

// What Reddit's hold on the account that sent this list's first page has left;
// 0 when none is running, and always for an API-key account.
static NSTimeInterval ApolloListStateHold(ApolloListLoadState *state) {
    return state.account.length > 0 ? ApolloWebJSONOptionalReadBackoff(state.account) : 0;
}

// Records how a first page of the list whose state this is ended. Apollo shows
// whichever first page arrives last, so its outcome goes on the list's current
// state even if a newer first page has started since, and the wait follows it:
// a late page that brought posts clears it, a late failure on an empty list
// sets it. A first page that failed while Reddit held the list's account, on a
// list with nothing in it yet, waits for the hold to end; a list that still
// shows posts keeps them and isn't reloaded under the reader.
static void ApolloListRecordOutcome(ApolloListLoadState *state, ApolloListOutcome outcome, BOOL listEmpty) {
    if (!state) return;
    state.outcome = outcome;
    state.waitingForRateLimit = outcome == ApolloListOutcomeFailed && listEmpty && ApolloListStateHold(state) > 0;
}

typedef NS_ENUM(NSInteger, ApolloListRetryAction) {
    ApolloListRetryActionNone = 0, // not waiting on a rate limit
    ApolloListRetryActionWait,     // its account's hold is still running
    ApolloListRetryActionLater,    // the hold is over, but the app isn't active
    ApolloListRetryActionReload,
    ApolloListRetryActionDiscard,  // another account is active now
};

// What a pass does with one list, judged by the account that sent its first
// page and that account's own hold. `activeAccount` is the lowercased username
// of the account active now, of either kind (nil when none is signed in). After
// a switch the list's request belongs to an account that's no longer active, so
// it stops waiting rather than reload as someone else.
static ApolloListRetryAction ApolloListRetryActionFor(ApolloListLoadState *state, NSString *activeAccount, BOOL appActive) {
    if (!state.waitingForRateLimit || state.outcome != ApolloListOutcomeFailed) return ApolloListRetryActionNone;
    if (activeAccount.length == 0 || ![state.account isEqualToString:activeAccount]) return ApolloListRetryActionDiscard;
    if (ApolloListStateHold(state) > 0) return ApolloListRetryActionWait;
    return appActive ? ApolloListRetryActionReload : ApolloListRetryActionLater;
}

// Sorts the lists a pass found into `reload` and `discard`, and returns how
// long until the next pass is due: the earliest hold still running among the
// lists that wait, plus the margin. -1 when none waits on a hold.
static NSTimeInterval ApolloListPlanRetry(NSArray<ApolloListLoadState *> *states, NSString *activeAccount, BOOL appActive,
                                          NSMutableArray<ApolloListLoadState *> *reload,
                                          NSMutableArray<ApolloListLoadState *> *discard) {
    NSTimeInterval next = -1;
    for (ApolloListLoadState *state in states) {
        switch (ApolloListRetryActionFor(state, activeAccount, appActive)) {
            case ApolloListRetryActionWait: {
                NSTimeInterval due = ApolloListStateHold(state) + kApolloListRateLimitRetryMargin;
                if (next < 0 || due < next) next = due;
                break;
            }
            case ApolloListRetryActionReload: [reload addObject:state]; break;
            case ApolloListRetryActionDiscard: [discard addObject:state]; break;
            case ApolloListRetryActionLater:
            case ApolloListRetryActionNone: break;
        }
    }
    return next;
}

// The account a list's next page would be sent as, lowercased; nil for nobody.
// Apollo sends a next page on the client of the account selected at that
// moment, and the tweak's rewrite takes the request's account from that
// client's token, so AccountManager's live selection (`liveAccount`) names it
// whenever it can be read. That holds for a list still showing the previous
// account's page after a switch too. When it can't be read, the list's own
// account stands in: the one that sent its first page (`state`, for the lists
// tracked here; its account is nil for an API-key account). The saved
// selection (`savedAccount`) comes last and only for a list with neither: it
// is written after a switch has already started reloading lists, so for a
// moment it still names the outgoing account, and that account's hold must
// not pause the incoming account's list.
static NSString *ApolloListNextPageAccountFor(ApolloListLoadState *state, NSString *liveAccount, NSString *savedAccount) {
    if (liveAccount.length > 0) return liveAccount;
    return state ? state.account : savedAccount;
}

// Defined below this block (the tests define their own): wall-clock time now,
// a wall-clock dispatch_after on main, and the pass itself.
static NSTimeInterval ApolloListWallClockNow(void);
static void ApolloListAfterWallClock(NSTimeInterval delay, dispatch_block_t block);
static void ApolloListRetryRateLimitedLists(void);

// Wall-clock time the earliest pending pass is due; 0 when none is.
static NSTimeInterval sListRateLimitRetryAt;

// Schedules a pass `delay` seconds from now unless one is already due no later
// (that pass plans the next one from the holds as they are then). A list that
// starts waiting on a shorter hold, such as another account's after a switch,
// moves the next pass earlier instead of waiting behind a longer one. A pass
// that fires after an earlier one has run finds nothing left or plans again.
// Wall-clock time, so a device that sleeps through the reset reloads as soon
// as the app runs again. Main thread.
static void ApolloListScheduleRateLimitRetry(NSTimeInterval delay) {
    delay = MAX(delay, 0.0);
    NSTimeInterval at = ApolloListWallClockNow() + delay;
    if (sListRateLimitRetryAt > 0 && sListRateLimitRetryAt <= at + 1.0) return;
    sListRateLimitRetryAt = at;
    ApolloListAfterWallClock(delay, ^{
        if (sListRateLimitRetryAt == at) sListRateLimitRetryAt = 0;
        ApolloListRetryRateLimitedLists();
    });
}

// End of the rate-limit decisions.

static ApolloListSlot sListSlots[4];
static NSUInteger sListSlotCount;
static Class sEmptySpinnerClass;
static Ivar sAdapterEmptyViewIvar;
// Live controllers that own one of the lists, so a request can be matched to
// the list that made it.
static NSHashTable<UIViewController *> *sListControllers;

static char kApolloListStateKey;
static char kApolloListMessageKey;
static char kApolloListHidSpinnerKey;

// State lives on the ListAdapter, so a screen with two lists (Friends) keeps
// one per list.
static ApolloListLoadState *ApolloListStateFor(id adapter) {
    return adapter ? objc_getAssociatedObject(adapter, &kApolloListStateKey) : nil;
}

// Posts with no posts get Apollo's own label instead (see the header).
static BOOL ApolloListStateShowsMessage(ApolloListLoadState *state) {
    if (state.outcome == ApolloListOutcomeFailed) return YES;
    return state.outcome == ApolloListOutcomeEmpty && state.kind != ApolloListKindPosts;
}

// The adapter of the list whose pagination this is. Compared as raw pointers:
// Posts keeps its pagination in lazy storage whose "not created yet" state is
// the non-pointer value 1, so it can't go through object_getIvar.
static id ApolloListAdapterForPagination(id pagination, ApolloListSlot *outSlot, UIViewController **outController) {
    if (!pagination) return nil;
    for (UIViewController *controller in sListControllers) {
        for (NSUInteger i = 0; i < sListSlotCount; i++) {
            ApolloListSlot slot = sListSlots[i];
            if (![controller isKindOfClass:slot.controllerClass]) continue;
            void *current = *(void **)((uint8_t *)(__bridge void *)controller + ivar_getOffset(slot.paginationIvar));
            if (current != (__bridge void *)pagination) continue;
            if (outSlot) *outSlot = slot;
            if (outController) *outController = controller;
            return object_getIvar(controller, slot.adapterIvar);
        }
    }
    return nil;
}

// The ListAdapter driving the table a view sits in (the table node's data
// source), or nil for any other table.
static id ApolloListAdapterForTableView(UIView *tableView) {
    if (![tableView respondsToSelector:@selector(tableNode)]) return nil;
    id tableNode = ((id (*)(id, SEL))objc_msgSend)(tableView, @selector(tableNode));
    return [tableNode respondsToSelector:@selector(dataSource)] ? ((id (*)(id, SEL))objc_msgSend)(tableNode, @selector(dataSource)) : nil;
}

// The spinner ListAdapter currently has installed as the list's empty view.
static UIView *ApolloListInstalledSpinner(id adapter) {
    id emptyView = adapter ? object_getIvar(adapter, sAdapterEmptyViewIvar) : nil;
    return [emptyView isKindOfClass:sEmptySpinnerClass] ? emptyView : nil;
}

// ListAdapter's tableNode:numberOfRowsInSection: schedules its empty-view pass,
// which removes the old empty view and asks the data source for a new one.
static void ApolloListReevaluateEmptyView(id adapter) {
    UIView *tableView = ApolloListInstalledSpinner(adapter).superview;
    if (![tableView respondsToSelector:@selector(tableNode)]) return;
    id tableNode = ((id (*)(id, SEL))objc_msgSend)(tableView, @selector(tableNode));
    SEL rowsSelector = @selector(tableNode:numberOfRowsInSection:);
    if (![adapter respondsToSelector:rowsSelector]) return;
    ((NSInteger (*)(id, SEL, id, NSInteger))objc_msgSend)(adapter, rowsSelector, tableNode, 0);
}

// Apollo returns before ending a pull to refresh when a first page fails.
static void ApolloListEndRefreshing(id adapter) {
    UIScrollView *tableView = (UIScrollView *)ApolloListInstalledSpinner(adapter).superview;
    if (![tableView isKindOfClass:UIScrollView.class]) return;
    UIRefreshControl *refreshControl = tableView.refreshControl;
    for (UIView *subview in tableView.subviews) {
        if (refreshControl) break;
        if ([subview isKindOfClass:UIRefreshControl.class]) refreshControl = (UIRefreshControl *)subview;
    }
    if (refreshControl.refreshing) [refreshControl endRefreshing];
}

static NSString *ApolloListMessageText(ApolloListLoadState *state) {
    BOOL comments = state.kind == ApolloListKindUserComments || state.kind == ApolloListKindFriendsComments;
    if (state.outcome == ApolloListOutcomeFailed && state.waitingForRateLimit) {
        return comments ? @"Reddit's rate limit was reached.\nComments will load when it resets."
                        : @"Reddit's rate limit was reached.\nPosts will load when it resets.";
    }
    if (state.outcome == ApolloListOutcomeFailed) {
        return comments ? @"Couldn't load comments.\nPull down to try again." : @"Couldn't load posts.\nPull down to try again.";
    }
    if (state.kind == ApolloListKindFriendsPosts) return @"No posts from friends";
    if (state.kind == ApolloListKindFriendsComments) return @"No comments from friends";
    if (state.timeFiltered) return @"No comments in this time range";
    if (state.username.length == 0) return @"No comments to show.\nThis user may keep their comments hidden.";
    // U+2060 WORD JOINER: UILabel otherwise wraps between "u/" and the name.
    return [NSString stringWithFormat:@"No comments to show.\nu/\u2060%@ may keep their comments hidden.", state.username];
}

static void ApolloListRemoveMessage(UIView *spinner) {
    UILabel *message = objc_getAssociatedObject(spinner, &kApolloListMessageKey);
    [message removeFromSuperview];
    objc_setAssociatedObject(spinner, &kApolloListMessageKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ApolloListRestoreSpinner(UIView *spinner) {
    ApolloListRemoveMessage(spinner);
    if (![objc_getAssociatedObject(spinner, &kApolloListHidSpinnerKey) boolValue]) return;
    objc_setAssociatedObject(spinner, &kApolloListHidSpinnerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    spinner.hidden = NO;
    [(UIActivityIndicatorView *)spinner startAnimating];
}

static void ApolloListShowMessage(UIView *spinner, ApolloListLoadState *state) {
    UIView *host = spinner.superview;
    if (!host) return;
    UILabel *message = objc_getAssociatedObject(spinner, &kApolloListMessageKey);
    if (!message) {
        // Apollo's EmptyStateLabel ("No submitted posts"): 15pt regular, its
        // secondary text color, centered, in the frame ListAdapter gave the
        // spinner (250x200 centered in the table, flexible width and height).
        message = [UILabel new];
        message.numberOfLines = 0;
        message.textAlignment = NSTextAlignmentCenter;
        message.font = ApolloThemeRuntimeFont([UIFont systemFontOfSize:15.0]);
        message.textColor = ApolloThemeSubredditListSecondaryTextColor() ?: UIColor.secondaryLabelColor;
        objc_setAssociatedObject(spinner, &kApolloListMessageKey, message, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    message.text = ApolloListMessageText(state);
    message.frame = spinner.frame;
    message.autoresizingMask = spinner.autoresizingMask;
    if (message.superview != host) [host insertSubview:message aboveSubview:spinner];

    if (!spinner.hidden) {
        objc_setAssociatedObject(spinner, &kApolloListHidSpinnerKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        spinner.hidden = YES;
    }
    [(UIActivityIndicatorView *)spinner stopAnimating];
}

static void ApolloListApply(id adapter) {
    UIView *spinner = ApolloListInstalledSpinner(adapter);
    if (!spinner.superview) return;
    ApolloListLoadState *state = ApolloListStateFor(adapter);
    if (ApolloListStateShowsMessage(state)) {
        ApolloListShowMessage(spinner, state);
    } else {
        ApolloListRestoreSpinner(spinner);
    }
}

#pragma mark - Reload once Reddit's rate limit resets

static NSTimeInterval ApolloListWallClockNow(void) {
    return [[NSDate date] timeIntervalSince1970];
}

static void ApolloListAfterWallClock(NSTimeInterval delay, dispatch_block_t block) {
    dispatch_after(dispatch_walltime(NULL, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

// AccountManager's live selection: the lowercased username of the account
// active now, of either kind, or nil when it can't be read (or nobody is
// signed in). On AccountManager's account-change notification it has already
// moved, while the defaults copy ApolloActiveWebSessionUsername() reads is
// written afterwards.
static NSString *ApolloListLiveAccount(void) {
    NSString *username = nil;
    if (ApolloResolveLiveActiveAccountIdentity(&username) != ApolloPersistedAccountIdentitySignedIn) return nil;
    return username.length > 0 ? username.lowercaseString : nil;
}

// The lowercased username of the account active now, of either kind: the live
// selection, or the saved one when that can't be read.
static NSString *ApolloListActiveAccount(void) {
    NSString *live = ApolloListLiveAccount();
    NSString *persisted = ApolloActiveWebSessionUsername().lowercaseString;
    if (!live) return persisted;
    if (![live isEqualToString:persisted ?: @""]) {
        ApolloLog(@"[ListEmptyState] Active account is u/%@ (the saved selection still says u/%@)", live, persisted ?: @"-");
    }
    return live;
}

#pragma mark - Next pages wait for the rate limit

// Tables whose next page was held back, so they can be asked again when the
// hold ends. Weak: a list that goes away just drops out.
static NSHashTable<UITableView *> *sListNextPageTables;
// On a held table: the lowercased account its next page waits on, and the line
// installed under its last row.
static char kApolloListNextPageAccountKey;
static char kApolloListNextPageFooterKey;
// On a table whose next page Houston answers during a hold: when that hold
// ends (wall clock), so the log says so once per hold and not on every scroll.
static char kApolloListNextPageHoustonKey;

// "More will load when it resets", as the table's footer: the place the reader
// is looking when a list stops growing. Worded for any list (posts, comments,
// messages). A table that already has a footer keeps it.
static void ApolloListShowNextPageFooter(UITableView *table) {
    if (objc_getAssociatedObject(table, &kApolloListNextPageFooterKey) || table.tableFooterView) return;
    // Styled like the first page's message above (Apollo's EmptyStateLabel).
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, CGRectGetWidth(table.bounds), 76.0)];
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    label.numberOfLines = 2;
    label.textAlignment = NSTextAlignmentCenter;
    label.font = ApolloThemeRuntimeFont([UIFont systemFontOfSize:15.0]);
    label.textColor = ApolloThemeSubredditListSecondaryTextColor() ?: UIColor.secondaryLabelColor;
    label.text = @"Reddit's rate limit was reached.\nMore will load when it resets.";
    objc_setAssociatedObject(table, &kApolloListNextPageFooterKey, label, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    table.tableFooterView = label;
}

static void ApolloListRemoveNextPageFooter(UITableView *table) {
    UIView *label = objc_getAssociatedObject(table, &kApolloListNextPageFooterKey);
    if (!label) return;
    objc_setAssociatedObject(table, &kApolloListNextPageFooterKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (table.tableFooterView == label) table.tableFooterView = nil;
}

// The account `table`'s next page would be sent as (ApolloListNextPageAccountFor),
// lowercased. `table` may be nil: then there's no list to ask, only the
// selection.
static NSString *ApolloListNextPageAccount(UITableView *table) {
    ApolloListLoadState *state = table ? ApolloListStateFor(ApolloListAdapterForTableView(table)) : nil;
    return ApolloListNextPageAccountFor(state, ApolloListLiveAccount(), ApolloActiveWebSessionUsername().lowercaseString);
}

// The controller a table's ListAdapter belongs to, or nil.
static id ApolloListControllerForTable(UITableView *table) {
    id adapter = table ? ApolloListAdapterForTableView(table) : nil;
    return adapter && class_getInstanceVariable(object_getClass(adapter), "viewController")
        ? ApolloReadSwiftWeakObjectIvar(adapter, "viewController") : nil;
}

// What a table lists, for the log: its ListAdapter's controller.
static NSString *ApolloListNextPageName(UITableView *table) {
    id controller = ApolloListControllerForTable(table);
    return controller ? NSStringFromClass([controller class]) : @"a list";
}

// Where `table`'s next page is asked from, as a legacy path
// (ApolloHoustonAnswersListing takes it), or nil when that isn't known. For a
// list tracked here it's the listing its first page went to. For a thread it's
// the thread itself: what CommentsViewController batch-fetches at its end is
// the "load more" for the post it shows.
static NSString *ApolloListNextPagePath(UITableView *table) {
    ApolloListLoadState *state = table ? ApolloListStateFor(ApolloListAdapterForTableView(table)) : nil;
    if (state.path.length > 0) return state.path;
    id controller = ApolloListControllerForTable(table);
    if (!controller || !ApolloClassCommentsViewController || ![controller isKindOfClass:ApolloClassCommentsViewController]) return nil;
    id link = ApolloObjectIvar(controller, "link");
    NSString *identifier = [link respondsToSelector:@selector(identifier)] ? ((id (*)(id, SEL))objc_msgSend)(link, @selector(identifier)) : nil;
    if (![identifier isKindOfClass:NSString.class] || identifier.length == 0) return nil;
    return [NSString stringWithFormat:@"comments/%@.json", identifier];
}

// That account while Reddit is refusing it, with the seconds left in
// `outHold`; nil when no limit is running on it. API-Key-Free accounts only
// (the primary web-session index, as in ApolloReduceRateLimitingActive): an
// API-key account's lists ride its key, and a limit on the web session it
// keeps for Chat and polls says nothing about them. The index is only read
// once a hold is found, so the usual answer costs the selection and one
// lookup.
//
// Nil as well for a list Houston is answering (ApolloHoustonAnswersListing):
// its next page goes to the listing its first page named, or for a thread to
// the thread's own "load more", and Houston answers that from the GraphQL API,
// which Reddit counts apart from the cookie it is refusing. Should Houston
// decline a feed's page, the usual route sends it, Reddit refuses it, and from
// then on the list waits like any other.
static NSString *ApolloListNextPageHeldAccount(UITableView *table, NSTimeInterval *outHold) {
    NSString *account = ApolloListNextPageAccount(table);
    NSTimeInterval hold = account.length > 0 ? ApolloWebJSONOptionalReadBackoff(account) : 0;
    if (hold <= 0 || ![ApolloWebSessionUsernames() containsObject:account]) return nil;
    NSString *path = ApolloListNextPagePath(table);
    if (path.length > 0 && ApolloHoustonAnswersListing(path, account)) {
        NSTimeInterval until = ApolloListWallClockNow() + hold;
        NSNumber *logged = objc_getAssociatedObject(table, &kApolloListNextPageHoustonKey);
        if (!logged || fabs(logged.doubleValue - until) > 5.0) {
            objc_setAssociatedObject(table, &kApolloListNextPageHoustonKey, @(until), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            ApolloLog(@"[ListEmptyState] Reddit's rate limit holds u/%@ for %.0fs, but Houston answers this list from the GraphQL API; the next page of %@ doesn't wait",
                      account, hold, ApolloListNextPageName(table));
        }
        return nil;
    }
    if (outHold) *outHold = hold;
    return account;
}

// Starts a table's wait on `account`'s hold: remembered so it can be asked
// again, a line under its last row, and a pass for when the hold ends.
static void ApolloListHoldNextPage(UITableView *table, NSString *account, NSTimeInterval hold) {
    objc_setAssociatedObject(table, &kApolloListNextPageAccountKey, account, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (!sListNextPageTables) sListNextPageTables = [NSHashTable weakObjectsHashTable];
    [sListNextPageTables addObject:table];
    ApolloLog(@"[ListEmptyState] Reddit's rate limit holds u/%@ for %.0fs; the next page of %@ waits for the reset (nothing sent)",
              account, hold, ApolloListNextPageName(table));
    // ASDK asks from inside the table's scroll and layout callbacks; the footer
    // changes the content size, so it goes in after this one has returned.
    __weak UITableView *weakTable = table;
    dispatch_async(dispatch_get_main_queue(), ^{
        UITableView *strongTable = weakTable;
        if (strongTable && objc_getAssociatedObject(strongTable, &kApolloListNextPageAccountKey)) ApolloListShowNextPageFooter(strongTable);
    });
    ApolloListScheduleRateLimitRetry(hold + kApolloListRateLimitRetryMargin);
}

// How long after a table is asked again a refusal of that request is looked
// for (see below).
static NSTimeInterval const kApolloListNextPageRecheck = 3.0;

// Ends a table's wait. `askAgain`: have ASDK check now whether a next page is
// due, as it does after a scroll, so a list left sitting at its end loads the
// page by itself. It asks ListAdapter again on the way, so nothing is fetched
// that Apollo wouldn't fetch. Should Reddit refuse that request too (its
// window ending a little after this device thinks it does), the account is
// held again and nothing would ask until the next scroll, so the table goes
// back to waiting.
static void ApolloListReleaseNextPage(UITableView *table, BOOL askAgain) {
    NSString *account = objc_getAssociatedObject(table, &kApolloListNextPageAccountKey);
    objc_setAssociatedObject(table, &kApolloListNextPageAccountKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [sListNextPageTables removeObject:table];
    ApolloListRemoveNextPageFooter(table);
    if (!askAgain || !table.window) return;
    SEL check = NSSelectorFromString(@"_checkForBatchFetching"); // ASTableView
    if (![table respondsToSelector:check]) return;
    ApolloLog(@"[ListEmptyState] Reddit's rate limit on u/%@ has reset; asking %@ for its next page again", account,
              ApolloListNextPageName(table));
    ((void (*)(id, SEL))objc_msgSend)(table, check);
    __weak UITableView *weakTable = table;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kApolloListNextPageRecheck * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UITableView *strongTable = weakTable;
        if (!strongTable || objc_getAssociatedObject(strongTable, &kApolloListNextPageAccountKey)) return;
        NSTimeInterval hold = 0;
        NSString *held = ApolloListNextPageHeldAccount(strongTable, &hold);
        if (held && [held isEqualToString:account]) ApolloListHoldNextPage(strongTable, held, hold);
    });
}

// Whether `tableNode`'s next page waits for Reddit's limit on the account it
// would be sent as. Called from -[ListAdapter shouldBatchFetchForTableNode:]
// (ApolloEmptyFeedNextPage.xm) once Apollo has decided to fetch; YES turns that
// into "not now". ASDK asks on every scroll near the end of a list. Main
// thread.
extern "C" BOOL ApolloListNextPageWaitsForRateLimit(id tableNode) {
    if (![NSThread isMainThread]) return NO;
    UITableView *table = [tableNode respondsToSelector:@selector(view)] ? ((id (*)(id, SEL))objc_msgSend)(tableNode, @selector(view)) : nil;
    if (![table isKindOfClass:UITableView.class]) table = nil;
    // Judged by the account this list's request goes out as, not by whichever
    // account the saved selection names (see ApolloListNextPageAccountFor).
    NSTimeInterval hold = 0;
    NSString *account = ApolloListNextPageHeldAccount(table, &hold);
    if (!account) {
        // The pass below usually gets here first; a scroll in the seconds
        // between the reset and that pass ends the wait just the same.
        if (table && objc_getAssociatedObject(table, &kApolloListNextPageAccountKey)) ApolloListReleaseNextPage(table, NO);
        return NO;
    }
    if (!table) return YES;
    NSString *waitingOn = objc_getAssociatedObject(table, &kApolloListNextPageAccountKey);
    if (![waitingOn isEqualToString:account]) ApolloListHoldNextPage(table, account, hold);
    return YES;
}

// Part of each pass (ApolloListRetryRateLimitedLists): a table whose account's
// hold has ended is asked for its next page again once the app is active, one
// whose hold still runs waits for the next pass, and after an account switch
// the wait just ends (Apollo reloads its lists for the new account). Each
// table is judged by the account its next page would go out as now, the same
// answer the gate above gives, so the two can't disagree about a list. (A held
// list Houston has started answering again isn't looked for here: the gate
// lets it go on its next scroll.)
static void ApolloListReleaseHeldNextPages(void) {
    if (sListNextPageTables.count == 0) return;
    BOOL appActive = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    NSTimeInterval next = -1;
    for (UITableView *table in sListNextPageTables.allObjects) {
        NSString *account = objc_getAssociatedObject(table, &kApolloListNextPageAccountKey);
        BOOL sameAccount = account.length > 0 && [account isEqualToString:ApolloListNextPageAccount(table) ?: @""];
        NSTimeInterval hold = sameAccount ? ApolloWebJSONOptionalReadBackoff(account) : 0;
        if (hold > 0) {
            NSTimeInterval due = hold + kApolloListRateLimitRetryMargin;
            if (next < 0 || due < next) next = due;
            continue;
        }
        if (sameAccount && !appActive) continue; // when the app is back
        ApolloListReleaseNextPage(table, sameAccount);
    }
    if (next >= 0) ApolloListScheduleRateLimitRetry(next);
}

// Runs on each scheduled pass, on UIApplicationDidBecomeActiveNotification and
// after an account switch. Every waiting list is judged by its own account's
// hold (ApolloListPlanRetry): it reloads once that hold has ended and the app
// is active, keeps waiting while it runs, and stops waiting once another
// account is active (it shows "Pull down to try again" instead). Lists off
// screen reload too: each is one request right after a reset, and the
// alternative is the user finding it still failed when they go back to it.
// Main thread.
static void ApolloListRetryRateLimitedLists(void) {
    ApolloListReleaseHeldNextPages();
    NSMutableArray<ApolloListLoadState *> *states = [NSMutableArray array];
    for (UIViewController *controller in sListControllers.allObjects) {
        for (NSUInteger i = 0; i < sListSlotCount; i++) {
            ApolloListSlot slot = sListSlots[i];
            if (![controller isKindOfClass:slot.controllerClass]) continue;
            ApolloListLoadState *state = ApolloListStateFor(object_getIvar(controller, slot.adapterIvar));
            if (state.waitingForRateLimit) [states addObject:state];
        }
    }
    if (states.count == 0) return;
    NSString *activeAccount = ApolloListActiveAccount();
    BOOL appActive = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    NSMutableArray<ApolloListLoadState *> *reload = [NSMutableArray array];
    NSMutableArray<ApolloListLoadState *> *discard = [NSMutableArray array];
    NSTimeInterval next = ApolloListPlanRetry(states, activeAccount, appActive, reload, discard);
    for (ApolloListLoadState *state in discard) {
        state.waitingForRateLimit = NO;
        ApolloLog(@"[ListEmptyState] u/%@ is no longer the active account; its failed list stops waiting for the rate limit",
                  state.account);
        ApolloListApply(state.adapter);
    }
    if (next >= 0) {
        ApolloLog(@"[ListEmptyState] Reddit's rate limit still holds; checking again in %.0fs", next);
        ApolloListScheduleRateLimitRetry(next);
    }
    for (ApolloListLoadState *state in reload) {
        state.waitingForRateLimit = NO;
        // Nothing reloads under the reader: a list that has posts again keeps them.
        if (!ApolloListInstalledSpinner(state.adapter)) continue;
        id controller = state.controller;
        SEL refresh = state.refreshSelector;
        if (!controller || !refresh || ![controller respondsToSelector:refresh]) continue;
        ApolloLog(@"[ListEmptyState] Reddit's rate limit on u/%@ has reset; reloading %@ (%@)", state.account,
                  NSStringFromClass([controller class]), NSStringFromSelector(refresh));
        ((void (*)(id, SEL, id))objc_msgSend)(controller, refresh, nil);
    }
}

// After Apollo has handled a first page that ended `outcome`. Apollo shows
// whichever page arrives last, so the outcome goes on the list's current
// state even if a newer first page has started since this one.
static void ApolloListFinishFirstPage(id adapter, NSString *path, ApolloListOutcome outcome, NSError *error) {
    ApolloListLoadState *state = ApolloListStateFor(adapter);
    if (!state || outcome == ApolloListOutcomeNone) return;
    NSTimeInterval hold = ApolloListStateHold(state);
    ApolloLog(@"[ListEmptyState] First page of %@ %@; %@%@", path,
              outcome == ApolloListOutcomeFailed ? [NSString stringWithFormat:@"failed (%@ %ld)", error.domain, (long)error.code] : @"was empty",
              ApolloListStateShowsMessage(state) ? @"showing a message instead of the loading spinner"
                                                 : @"asking the list for Apollo's empty state",
              state.waitingForRateLimit ? [NSString stringWithFormat:@"; reloading when Reddit's rate limit on u/%@ resets in %.0fs",
                                                                     state.account, hold] : @"");
    if (state.waitingForRateLimit) ApolloListScheduleRateLimitRetry(hold + kApolloListRateLimitRetryMargin);
    if (outcome == ApolloListOutcomeFailed) ApolloListEndRefreshing(adapter);
    ApolloListApply(adapter);
    // Posts: let Apollo pick its own empty state ("No submitted posts", a
    // subreddit's issue). A failure it has nothing for comes back as a
    // spinner, which the spinner hook replaces again.
    if (state.kind == ApolloListKindPosts) ApolloListReevaluateEmptyView(adapter);
}

// The API-Key-Free account sending a first page, lowercased, or nil for an
// API-key account: the requesting client's own user, or the active account
// when RedditKit hasn't set that user yet (early in launch).
static NSString *ApolloListRequestAccount(id client) {
    id user = [client respondsToSelector:@selector(currentUser)] ? ((id (*)(id, SEL))objc_msgSend)(client, @selector(currentUser)) : nil;
    NSString *username = [user respondsToSelector:@selector(username)] ? ((id (*)(id, SEL))objc_msgSend)(user, @selector(username)) : nil;
    if (![username isKindOfClass:NSString.class] || username.length == 0) username = ApolloListActiveAccount();
    return username.length > 0 && ApolloWebSessionFor(username) ? username.lowercaseString : nil;
}

// "user/<name>/comments.json" -> "<name>".
static NSString *ApolloUsernameFromListingPath(NSString *path) {
    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    NSUInteger index = [parts indexOfObject:@"user"];
    return index != NSNotFound && index + 1 < parts.count ? parts[index + 1] : nil;
}

// Defined in Tweak.xm, next to the /r/random request rewrite.
NSString *ApolloRandomPickExcluding(BOOL nsfw, NSString *excluded);

// For a Random listing path ("r/random/best.json"): 1 for Random, 2 for Random
// NSFW, else 0, with the index of the "random" component in `parts`.
static NSInteger ApolloListRandomKind(NSArray<NSString *> *parts, NSUInteger *nameIndex) {
    NSUInteger index = 0;
    while (index < parts.count && parts[index].length == 0) index++; // leading "/"
    if (index + 1 >= parts.count || ![parts[index] isEqualToString:@"r"]) return 0;
    NSString *name = parts[index + 1].stringByDeletingPathExtension.lowercaseString;
    NSInteger kind = [name isEqualToString:@"random"] ? 1 : [name isEqualToString:@"randnsfw"] ? 2 : 0;
    if (kind && nameIndex) *nameIndex = index + 1;
    return kind;
}

// A Random feed's first page came back with no posts (a banned or private
// pick). Apollo only learns a random feed's community from a loaded post, so
// both places it names the feed keep the previous community:
//   * the error text ("r/x has been banned ..."), built from the Swift
//     randomSubredditName (see the message switch at 0x10059b668), and
//   * the title, the JumpBar's dropDownTitle and nameLabel.
// Called before Apollo handles the page: point randomSubredditName at the pick.
static void ApolloListNameFailedRandomPick(UIViewController *controller, NSString *pick) {
    ptrdiff_t offset = controller ? ApolloIvarOffset(object_getClass(controller), "randomSubredditName") : -1;
    if (offset < 0) {
        ApolloLog(@"[Random] PostsViewController.randomSubredditName not found; error text keeps the old name");
        return;
    }
    NSString *previous = ApolloReadSwiftStringIvar(controller, "randomSubredditName");
    ApolloSwiftAssignOptionalString((uint8_t *)(__bridge void *)controller + offset, pick.UTF8String);
    ApolloLog(@"[Random] failed random listing: randomSubredditName %@ -> %@", previous ?: @"nil", pick);
}

// Called after Apollo handled that page: title the feed with the pick, as
// Apollo's own success path (0x1005b1504) does: the navigation item's title
// (which ApolloSubredditHeaders reads) and the JumpBar's.
static void ApolloListTitleFailedRandomPick(UIViewController *controller, NSString *pick) {
    controller.navigationItem.title = pick;
    // The success path then runs 0x1005988e0, which for a Random feed sets
    // searchBarPlaceholder to "Search r/<randomSubredditName>" and puts it on
    // searchTextField as an attributed placeholder (0x1002bd100).
    NSString *placeholder = [@"Search r/" stringByAppendingString:pick];
    ptrdiff_t placeholderOffset = controller ? ApolloIvarOffset(object_getClass(controller), "searchBarPlaceholder") : -1;
    if (placeholderOffset >= 0) ApolloSwiftAssignString((uint8_t *)(__bridge void *)controller + placeholderOffset, placeholder.UTF8String);
    UITextField *searchField = controller ? ApolloObjectIvar(controller, "searchTextField") : nil;
    NSAttributedString *oldPlaceholder = [searchField isKindOfClass:UITextField.class] ? searchField.attributedPlaceholder : nil;
    if (oldPlaceholder.length > 0) {
        searchField.attributedPlaceholder = [[NSAttributedString alloc] initWithString:placeholder
            attributes:[oldPlaceholder attributesAtIndex:0 effectiveRange:NULL]];
    }
    UIView *jumpBar = controller ? ApolloObjectIvar(controller, "jumpBar") : nil;
    if (!ApolloClassJumpBar || ![jumpBar isKindOfClass:ApolloClassJumpBar]) {
        ApolloLog(@"[Random] no JumpBar on the random feed; title keeps the old name");
        return;
    }
    ptrdiff_t titleOffset = ApolloIvarOffset(object_getClass(jumpBar), "dropDownTitle");
    if (titleOffset >= 0) ApolloSwiftAssignString((uint8_t *)(__bridge void *)jumpBar + titleOffset, pick.UTF8String);
    // -setText:, as dropDownTitle's didSet (0x10062d154) does. Not
    // -setAttributedText:: ApolloThemeRuntime keeps a label's attributed text
    // and re-applies it, which would outlast Apollo's next title.
    UILabel *label = ApolloObjectIvar(jumpBar, "nameLabel");
    if ([label isKindOfClass:UILabel.class]) {
        ApolloLog(@"[Random] failed random listing: title %@ -> %@", label.text ?: @"nil", pick);
        label.text = pick;
    }
    [jumpBar invalidateIntrinsicContentSize];
    [jumpBar setNeedsLayout];
}

static void ApolloListRegisterController(UIViewController *controller) {
    [sListControllers addObject:controller];
}

#pragma mark - The banner for a page the limit began with

// One listing request, of any list: what it takes, when it finishes, to tell
// whether Reddit refused it as a rate limit began
// (ApolloWebJSONTaskHitRateLimitStart).
@interface ApolloListPageRequest : NSObject
// Weak: the networking stack keeps a task alive through its completion, and
// nothing here should keep one alive past it.
@property (nonatomic, weak) NSURLSessionTask *task;
// Wall-clock time the request was made.
@property (nonatomic) NSTimeInterval sentAt;
// Once it has finished as one of those refusals: the account, lowercased.
@property (nonatomic, copy) NSString *account;
@end

@implementation ApolloListPageRequest
@end

// Pages Reddit refused as a rate limit began, each from the moment Apollo's
// completion for it starts until the main queue has run what that completion
// queued. Apollo's "failed" banner for such a page attaches inside that span:
// its handler (0x1005b4860 for a next page, 0x1005b00b4 for a first one) calls
// Holla's show (0x100518214) from the completion, which queues the banner on
// the main queue (DispatchQueue.main.async), and that block (0x10051847c) adds
// the status view before it returns. Main thread only.
static NSMutableArray<ApolloListPageRequest *> *sListRateLimitBannersDue;

// Called on main as a listing's completion is about to run. YES when the page
// failed as one of the refusals a rate limit began with; Apollo's banner for
// it is then due until ApolloListRateLimitBannerPassed.
static BOOL ApolloListExpectRateLimitBanner(ApolloListPageRequest *request, NSArray *items, NSError *error) {
    if (items && !error) return NO;
    NSString *account = nil;
    if (!ApolloWebJSONTaskHitRateLimitStart(request.task, request.sentAt, &account)) return NO;
    request.account = account;
    if (!sListRateLimitBannersDue) sListRateLimitBannersDue = [NSMutableArray array];
    [sListRateLimitBannersDue addObject:request];
    return YES;
}

// Called once that completion has returned. A block queued now runs after
// everything the completion queued, the banner included, so the page stops
// being due exactly then, whether or not Apollo raised a banner for it (it
// raises none for some errors, or while Holla shows a status indefinitely).
static void ApolloListRateLimitBannerPassed(ApolloListPageRequest *request) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [sListRateLimitBannersDue removeObjectIdenticalTo:request];
    });
}

// Apollo's drop-down banner (Holla) as it attaches, from the one hook on its
// status view (-[HollaStatusView didMoveToSuperview], ApolloSaveAllMedia.xm).
// When Reddit refuses a list's page as a rate limit begins, Apollo answers the
// failure with "Loading next page failed" or "Error loading posts" just as the
// rate-limit notice goes up, over the same spot. The list already says why on
// the page (the line under the last row, the first page's message above), so
// that one banner says nothing new and isn't shown.
//
// Only that one, and it's found by its request: a banner is dropped when it
// attaches while a refused page is due one (above), and each such page drops
// one banner. Its text and the time alone would also match a list that failed
// for some other reason in the same moment. So a page that fails any other way
// keeps its banner, and so does one asked for while the limit already runs (a
// pull to refresh, the "load page" row with Infinite Scrolling off): that
// banner answers something the user did. Holla attaches a new status view per
// banner with its text already set, and runs the banner's usual life on the
// hidden one. Main thread.
extern "C" void ApolloListFailedBannerAttached(UIView *banner) {
    if (sListRateLimitBannersDue.count == 0 || !banner.superview) return;
    UILabel *label = ApolloObjectIvar(banner, "textLabel");
    NSString *text = [label isKindOfClass:UILabel.class] ? label.text : nil;
    if (![text isEqualToString:@"Loading next page failed"] && ![text isEqualToString:@"Error loading posts"]) return;
    ApolloListPageRequest *request = sListRateLimitBannersDue.firstObject;
    [sListRateLimitBannersDue removeObjectAtIndex:0];
    banner.hidden = YES;
    ApolloLog(@"[ListEmptyState] Reddit refused this page as its rate limit on u/%@ began (asked for %.1fs ago); Apollo's \"%@\" banner not shown",
              request.account, ApolloListWallClockNow() - request.sentAt, text);
}

@interface ApolloCommentsListController : UIViewController
@end

@interface ApolloPostsListController : UIViewController
@end

@interface ApolloFriendsListController : UIViewController
@end

@interface ApolloListEmptySpinner : UIActivityIndicatorView
@end

%group ApolloListEmptyStateHooks

// Register before Apollo's viewDidLoad: that's where the first page is requested.
%hook ApolloCommentsListController
- (void)viewDidLoad {
    ApolloListRegisterController(self);
    %orig;
}
%end

%hook ApolloPostsListController
- (void)viewDidLoad {
    ApolloListRegisterController(self);
    %orig;
}
%end

%hook ApolloFriendsListController
- (void)viewDidLoad {
    ApolloListRegisterController(self);
    %orig;
}
%end

%hook RDKClient

- (id)listingTaskWithPath:(NSString *)path parameters:(id)parameters pagination:(RDKPagination *)pagination completion:(ApolloListPageCompletion)completion {
    if (!completion) return %orig;
    // Every listing: its task, to tell when it finishes whether Reddit refused
    // it as a rate limit began (the banner section above).
    ApolloListPageRequest *request = [ApolloListPageRequest new];
    request.sentAt = ApolloListWallClockNow();
    // First pages start on main (load, refresh, sort); later pages can start
    // on ASDK's batch-fetch queue and only ever append.
    ApolloListSlot slot;
    UIViewController *controller = nil;
    id adapter = [NSThread isMainThread] && pagination && pagination.after.length == 0
        ? ApolloListAdapterForPagination(pagination, &slot, &controller) : nil;
    if (!adapter) {
        // A later page, or a list with no empty state here: Apollo's
        // completion as it is, with only the banner bookkeeping around it.
        ApolloListPageCompletion passed = ^(NSArray *items, RDKPagination *nextPagination, NSError *error) {
            BOOL bannerDue = [NSThread isMainThread] && ApolloListExpectRateLimitBanner(request, items, error);
            completion(items, nextPagination, error);
            if (bannerDue) ApolloListRateLimitBannerPassed(request);
        };
        id task = %orig(path, parameters, pagination, passed);
        if ([task isKindOfClass:NSURLSessionTask.class]) request.task = task;
        return task;
    }
    ApolloListKind kind = slot.kind;

    ApolloListLoadState *state = [ApolloListLoadState new];
    state.kind = kind;
    state.account = ApolloListRequestAccount(self);
    state.adapter = adapter;
    state.controller = controller;
    state.refreshSelector = slot.refreshSelector;
    if (kind == ApolloListKindUserComments) {
        state.username = ApolloUsernameFromListingPath(path);
        NSString *time = [pagination respondsToSelector:@selector(dictionaryValue)] ? [pagination dictionaryValue][@"t"] : nil;
        state.timeFiltered = [time isKindOfClass:NSString.class] && time.length > 0 && ![time isEqualToString:@"all"];
    }
    objc_setAssociatedObject(adapter, &kApolloListStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloListApply(adapter);

    // Random / Random NSFW: pick this feed's next community here, where the
    // feed is known, leaving out the one it shows (its randomSubredditName,
    // which a failed pick also sets below), and send Apollo's path to it.
    // Apollo still handles the page as a random listing and names the feed
    // from its posts.
    NSMutableArray<NSString *> *pathParts = [[path componentsSeparatedByString:@"/"] mutableCopy];
    NSUInteger randomNameIndex = 0;
    NSInteger randomKind = kind == ApolloListKindPosts ? ApolloListRandomKind(pathParts, &randomNameIndex) : 0;
    NSString *randomPick = nil;
    if (randomKind) {
        NSString *shown = ApolloReadSwiftStringIvar(controller, "randomSubredditName");
        randomPick = ApolloRandomPickExcluding(randomKind == 2, shown);
        if (randomPick.length > 0) {
            NSString *extension = pathParts[randomNameIndex].pathExtension;
            pathParts[randomNameIndex] = extension.length > 0 ? [randomPick stringByAppendingPathExtension:extension] : randomPick;
            NSString *randomPath = [pathParts componentsJoinedByString:@"/"];
            ApolloLog(@"[Random] feed %p shows %@: %@ -> %@", controller, shown ?: @"nothing", path, randomPath);
            path = randomPath;
        } else {
            ApolloLog(@"[Random] feed %p: no list loaded; %@ goes out unchanged", controller, path);
        }
    }
    // After the Random pick: the path the request, and the list's next pages,
    // really go to.
    state.path = path;
    __weak UIViewController *weakController = controller;
    __weak id weakAdapter = adapter;
    ApolloListPageCompletion wrapped = ^(NSArray *items, RDKPagination *nextPagination, NSError *error) {
        ApolloListOutcome outcome = ApolloListOutcomeNone;
        if (!items || error) {
            outcome = ApolloListOutcomeFailed;
        } else if (items.count == 0 && !nextPagination) {
            outcome = ApolloListOutcomeEmpty;
        }
        if (![NSThread isMainThread]) {
            // RedditKit delivers listings on main; if that ever changes, keep
            // this bookkeeping and the UIKit work it leads to on main anyway.
            completion(items, nextPagination, error);
            dispatch_async(dispatch_get_main_queue(), ^{
                id strongAdapter = weakAdapter;
                ApolloListRecordOutcome(ApolloListStateFor(strongAdapter), outcome, ApolloListInstalledSpinner(strongAdapter) != nil);
                ApolloListFinishFirstPage(strongAdapter, path, outcome, error);
            });
            return;
        }
        // Record the outcome before Apollo handles the page: ListAdapter can
        // re-install its spinner synchronously inside that call.
        id strongAdapter = weakAdapter;
        ApolloListRecordOutcome(ApolloListStateFor(strongAdapter), outcome, ApolloListInstalledSpinner(strongAdapter) != nil);
        UIViewController *strongController = weakController;
        NSString *failedPick = items.count == 0 ? randomPick : nil;
        if (failedPick.length > 0) ApolloListNameFailedRandomPick(strongController, failedPick);
        BOOL bannerDue = ApolloListExpectRateLimitBanner(request, items, error);
        completion(items, nextPagination, error);
        if (bannerDue) ApolloListRateLimitBannerPassed(request);
        if (failedPick.length > 0) ApolloListTitleFailedRandomPick(strongController, failedPick);
        ApolloListFinishFirstPage(strongAdapter, path, outcome, error);
    };
    id task = %orig(path, parameters, pagination, wrapped);
    if ([task isKindOfClass:NSURLSessionTask.class]) request.task = task;
    return task;
}

%end

%hook ApolloListEmptySpinner

- (void)didMoveToSuperview {
    %orig;
    UIView *spinner = (UIView *)self;
    if (!spinner.superview) {
        // ListAdapter removes its empty view before every update.
        ApolloListRemoveMessage(spinner);
        return;
    }
    if (sListControllers.count == 0 || ![spinner.superview isKindOfClass:UITableView.class]) return;
    id adapter = ApolloListAdapterForTableView(spinner.superview);
    if (!ApolloListStateShowsMessage(ApolloListStateFor(adapter))) return;
    // ListAdapter frames the view and stores it as its emptyView right after
    // inserting it; act once it has.
    __weak id weakAdapter = adapter;
    __weak UIView *weakSpinner = spinner;
    dispatch_async(dispatch_get_main_queue(), ^{
        id strongAdapter = weakAdapter;
        UIView *strongSpinner = weakSpinner;
        if (!strongAdapter || !strongSpinner.superview) return;
        if (ApolloListInstalledSpinner(strongAdapter) != strongSpinner) return;
        ApolloListApply(strongAdapter);
    });
}

%end

%end

// `refreshName` is the list's pull to refresh action; a binary without it
// keeps the empty states, just not the reload after a rate limit.
static BOOL ApolloListAddSlot(Class controllerClass, const char *adapterName, const char *paginationName, ApolloListKind kind,
                              const char *refreshName) {
    Ivar adapterIvar = class_getInstanceVariable(controllerClass, adapterName);
    Ivar paginationIvar = class_getInstanceVariable(controllerClass, paginationName);
    if (!adapterIvar || !paginationIvar || sListSlotCount >= sizeof(sListSlots) / sizeof(sListSlots[0])) return NO;
    ApolloListSlot slot;
    slot.controllerClass = controllerClass;
    slot.adapterIvar = adapterIvar;
    slot.paginationIvar = paginationIvar;
    slot.kind = kind;
    SEL refresh = sel_registerName(refreshName);
    slot.refreshSelector = class_getInstanceMethod(controllerClass, refresh) ? refresh : NULL;
    if (!slot.refreshSelector) ApolloLog(@"[ListEmptyState] %s has no -%s; its list won't reload after a rate limit", class_getName(controllerClass), refreshName);
    sListSlots[sListSlotCount++] = slot;
    return YES;
}

%ctor {
    Class commentsClass = objc_getClass("_TtC6Apollo26UserCommentsViewController");
    Class postsClass = objc_getClass("_TtC6Apollo19PostsViewController");
    Class friendsClass = objc_getClass("_TtC6Apollo21FriendsViewController");
    Class spinnerClass = objc_getClass("_TtC6Apollo17AutoThemedSpinner");
    Class adapterClass = objc_getClass("_TtC6Apollo11ListAdapter");
    Class clientClass = objc_getClass("RDKClient");
    sAdapterEmptyViewIvar = adapterClass ? class_getInstanceVariable(adapterClass, "emptyView") : NULL;
    if (!commentsClass || !postsClass || !friendsClass || !spinnerClass || !sAdapterEmptyViewIvar ||
        !class_getInstanceMethod(clientClass, @selector(listingTaskWithPath:parameters:pagination:completion:)) ||
        !ApolloListAddSlot(commentsClass, "listAdapter", "currentPagination", ApolloListKindUserComments,
                           "refreshControlActivatedWithSender:") ||
        !ApolloListAddSlot(postsClass, "listAdapter", "$__lazy_storage_$_pagination", ApolloListKindPosts,
                           "refreshControlActivatedWithSender:") ||
        !ApolloListAddSlot(friendsClass, "friendsLinksListAdapter", "friendsLinksPagination", ApolloListKindFriendsPosts,
                           "friendsLinksRefreshControlActivatedWithSender:") ||
        !ApolloListAddSlot(friendsClass, "friendsCommentsListAdapter", "friendsCommentsPagination", ApolloListKindFriendsComments,
                           "friendsCommentsRefreshControlActivatedWithSender:")) {
        ApolloLog(@"[ListEmptyState] Apollo's list screens changed shape; empty states not installed");
        return;
    }
    sEmptySpinnerClass = spinnerClass;
    sListControllers = [NSHashTable weakObjectsHashTable];
    %init(ApolloListEmptyStateHooks, ApolloCommentsListController = commentsClass,
          ApolloPostsListController = postsClass, ApolloFriendsListController = friendsClass,
          ApolloListEmptySpinner = spinnerClass);
    // A reset that came while the app was in the background reloads the
    // waiting lists when it comes back (see ApolloListRetryRateLimitedLists).
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *note) {
        ApolloListRetryRateLimitedLists();
    }];
    // After an account switch, lists still waiting on the previous account's
    // limit stop waiting right away. Apollo posts these while it switches, so
    // the pass runs once it has.
    for (NSString *name in @[ @"com.christianselig.RedditCurrentAccountChanged", @"com.christianselig.RedditAccountChanged" ]) {
        [[NSNotificationCenter defaultCenter] addObserverForName:name
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{ ApolloListRetryRateLimitedLists(); });
        }];
    }
    ApolloLog(@"[ListEmptyState] Comments, Posts and Friends empty state hooks installed (reload after a rate limit)");
}
