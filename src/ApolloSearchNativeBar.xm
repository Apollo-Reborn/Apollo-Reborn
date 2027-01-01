// ApolloSearchNativeBar.xm
//
// Native Liquid Glass treatment for the feed / subreddit search bar (#975-style).
//
// Apollo's feed search is a custom ApolloSearchToolbar living INSIDE the feed
// ASTableView, and activating it runs a visual takeover (nav-bar hide, toolbar
// dock, inset churn) that the legacy ApolloSearchInPlace.xm spent hundreds of
// lines pinning back down. On Liquid Glass we replace all of that with the real
// thing: a UISearchController on navigationItem.searchController — UIKit renders
// the glass pill in the nav-bar palette, activates it in place (nothing moves),
// and provides the native round-glass cancel.
//
// Apollo's search *pipeline* is kept intact by bridging, not reimplementing:
// the results mode is gated solely on ASTableViewController's `isSearching`
// ivar, and the per-keystroke model update is `textFieldEditingChangedWithSender:`
// (text -> Swift vtable). So per keystroke we set isSearching, mirror the text
// into Apollo's (hidden) field, and call that handler; cancel calls Apollo's own
// `dismissSearchBarButtonTappedWithSender:`. Apollo's field never becomes first
// responder, so its takeover never fires (it lives in textFieldDidBeginEditing's
// delayed block). All verified against Apollo 1.15.11 with lldb before this was
// written.
//
// Resting behavior is the same as the Settings search (#975): the bar scrolls
// away with the feed and a pull at the top reveals it (attach visible, flip
// hidesSearchBarWhenScrolling once the first layout is done — plain YES on
// attach parks the bar off-screen because these screens have no large title).
// It also COMPRESSES with the drag the way Settings does, which needs UIKit to
// own the feed's top inset — see "Continuous collapse" below.
// The old "Keep Search Bar In Place" toggle is retired: the in-place
// ACTIVATION it used to opt into is simply how glass search works now.
//
// Non-glass is untouched: every entry point gates on IsLiquidGlass(), and the
// legacy module keeps full ownership there.
//
// The comments screen's "Find in Comments" bar is the same ApolloSearchToolbar
// on the same base class, so it gets the same treatment: the resting half
// (attach, toolbar hide, inset ownership, reveal) is shared here, and its
// active half — driving Apollo's in-thread match pipeline, the match navigator
// in the nav bar — lives in ApolloFindInCommentsGlass.xm. See
// NSBIsNativeSearchCommentsVC for the gate.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

#import "ApolloCommon.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloState.h"
#import "ApolloThemeRuntime.h"
#import "ApolloSearchNativeBar.h"
#import "ApolloDuoSplitView.h"
#import "ApolloDuoRail.h"
#import "ApolloDuoCompatibility.h"
#import "ipad/ApolloPaneChrome.h"
#import "ipad/ApolloPaneLayout.h"
#import "ApolloFindInCommentsGlass.h"
#import "ApolloClasses.h"

// ApolloSwipeUpComments.xm: YES for the CommentsViewController hosted in the
// media viewer's swipe-up comments sheet.
extern "C" BOOL ApolloSwipeCommentsIsPaneCommentsController(UIViewController *controller);

// ApolloInboxCommentScroll.xm: YES for a thread that opens on a linked comment
// (an Inbox reply, a comment permalink) rather than at the top of the post.
extern "C" BOOL ApolloInboxCommentScrollLandsOnLinkedComment(UIViewController *vc);

// Forward ref for the geometry hooks (same pattern as ApolloSearchInPlace.xm).
@interface ASTableView : UITableView
@end

// _UISearchBarLayoutState: how a search bar in a navigation bar is laid out.
static const NSInteger kNSBSearchLayoutStateResting = 2;     // the field on its own
static const NSInteger kNSBSearchLayoutStateSearching = 3;   // the field with its cancel button
@interface UISearchBar (ApolloLayoutState)
- (void)_driveTransitionToSearchLayoutState:(NSInteger)state;
@end

@interface _TtC6Apollo21ASTableViewController : UIViewController
- (void)textFieldEditingChangedWithSender:(id)sender;
- (BOOL)textFieldShouldReturn:(id)textField;
- (void)dismissSearchBarButtonTappedWithSender:(id)sender;
@end

static BOOL ApolloNSBReadBoolIvar(id object, const char *name, BOOL *outValue) {
    if (!object || !name) return NO;
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    if (!ivar) return NO;
    *outValue = *(BOOL *)((char *)(__bridge void *)object + ivar_getOffset(ivar));
    return YES;
}

static BOOL ApolloNSBWriteBoolIvar(id object, const char *name, BOOL value) {
    if (!object || !name) return NO;
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    if (!ivar) return NO;
    *(BOOL *)((char *)(__bridge void *)object + ivar_getOffset(ivar)) = value;
    return YES;
}

// Apollo computes "the top of the feed" as -contentInset.top — its tab-bar
// scroll-to-top does, and so do its re-parks after a search teardown. Once
// UIKit owns the top inset that number is 0, and those parks land a whole nav
// bar too low with the first row cut off underneath it. Retarget a settled
// programmatic park that lands exactly on Apollo's idea of the top; a drag,
// a decelerating flick, and every other destination are left alone.
static BOOL NSBRetargetApolloTopPark(UIScrollView *sv, CGFloat *y);

// MARK: - Session state
//
// A controller owns its query and geometry corrections. Views carry an O(1)
// association to that session; no window traversal or process-global “active
// search” can make a second scene cancel the first scene's pending work.
@class ApolloNSBScrollTween;
@interface ApolloNativeFeedSession : NSObject
@property (nonatomic, weak) UIViewController *controller;
@property (nonatomic, weak) UIScrollView *table;
@property (nonatomic, weak) UINavigationBar *navigationBar;
@property (nonatomic) BOOL typed;
@property (nonatomic) BOOL transitioning;
@property (nonatomic) BOOL userScrolled;
@property (nonatomic) NSUInteger dismissGeneration;
@property (nonatomic) NSUInteger clearGeneration;
@property (nonatomic) BOOL guardRefreshControl;
@property (nonatomic) BOOL dismissWindow;
@property (nonatomic) BOOL dismissScrolling;
@property (nonatomic) BOOL awaitingScroll;
@property (nonatomic) BOOL chromeUpdatePending;
@property (nonatomic) CGFloat dismissTargetTop;
@property (nonatomic) CGFloat toolbarBand;
// Room for a surfaced search (NSBRoomForSurfacing): the table's own content
// height from its last measurement, and the taller height written in its place
// (0 while none is).
@property (nonatomic) CGFloat naturalContentHeight;
@property (nonatomic) CGFloat surfacingContentHeight;
@property (nonatomic, strong) ApolloNSBScrollTween *tween;
@end
@implementation ApolloNativeFeedSession
- (instancetype)init {
    if ((self = [super init])) _toolbarBand = 45.0;
    return self;
}
@end
@interface ApolloNativeFeedSession (SceneLifetime)
- (void)sceneDeactivated:(NSNotification *)notification;
@end
static const void *kNSBSessionKey = &kNSBSessionKey;
static ApolloNativeFeedSession *NSBSessionForView(UIView *view) {
    return view ? objc_getAssociatedObject(view, kNSBSessionKey) : nil;
}
static ApolloNativeFeedSession *NSBSessionForVC(UIViewController *vc) {
    if (!vc) return nil;
    ApolloNativeFeedSession *session = objc_getAssociatedObject(vc, kNSBSessionKey);
    if (!session) {
        session = [ApolloNativeFeedSession new];
        session.controller = vc;
        [NSNotificationCenter.defaultCenter addObserver:session selector:@selector(sceneDeactivated:) name:UISceneWillDeactivateNotification object:nil];
        objc_setAssociatedObject(vc, kNSBSessionKey, session, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return session;
}
static void NSBMarkSessionView(UIView *view, ApolloNativeFeedSession *session) {
    if (view && NSBSessionForView(view) != session)
        objc_setAssociatedObject(view, kNSBSessionKey, session, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static const void *kNSBBridgeKey     = &kNSBBridgeKey;      // VC -> bridge delegate object
static const void *kNSBNativeBarKey  = &kNSBNativeBarKey;   // UISearchBar -> @YES for the bars this module attaches
static const void *kNSBFeedTableKey  = &kNSBFeedTableKey;   // ASTableView -> @YES (native-managed table: a feed, or a comments screen)
static const void *kNSBAppearedKey   = &kNSBAppearedKey;    // VC -> @YES once it has appeared at least once
static const void *kNSBParkedForLandingKey = &kNSBParkedForLandingKey; // VC -> @YES: attached scrolled away for a linked comment, until it first appears
// How far above the safe area a resting write may sit and still count as one:
// the toolbar band (45pt fresh, 37pt on a feed restored after a post) plus
// room for the taller values Apollo computes mid nav-morph.
static const CGFloat kNSBBandSlack = 60.0;

// MARK: - Continuous collapse
//
// UIKit only compresses the search palette with the drag when it owns the
// feed's top inset through the safe area. The Settings search has always had
// that (contentInsetAdjustmentBehavior Automatic, contentInset.top 0,
// adjustedContentInset.top 116) and squeezes smoothly; Apollo's feed table
// ships as Never with a manual 176pt top inset, and with no coupling UIKit can
// only animate a discrete collapse — measured as the bar stepping 60 -> 49.8
// -> 30 -> 0 through four plateaus while the safe area interpolated on its own
// timeline.
//
// So the managed feed tables are flipped to Automatic and Apollo's absolute
// inset writes are rewritten as deltas above the safe area, which puts
// adjustedContentInset.top on exactly the number Apollo used to write into
// contentInset.top. Measured after: 60 -> 56.7 -> 50 -> 43.3 -> 36.7 -> 30 ->
// 23.3 -> 16.5 -> 10 -> 3.3 -> 0, one step per frame, matching the drag 1:1.
//
// Everything downstream reads adjustedContentInset, which is the same number
// in both ownership models, so the rest of the module did not have to fork.
//
// APOLLO_NSB_TRACE=1 logs every inset write and every scroll frame with the
// bar's height — that trace is what measured the plateaus above, and it is the
// fastest way to re-check this geometry after an Apollo update.
static BOOL NSBTraceEnabled(void) {
    static BOOL enabled = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *env = getenv("APOLLO_NSB_TRACE");
        enabled = (env && env[0] == '1');
    });
    return enabled;
}

static UIViewController *NSBFeedVCForView(UIView *view);

// The comments screen sizes its bottom inset for a visible keyboard as the
// ABSOLUTE keyboard height (Apollo's CommentsViewController keyboard hook, from
// the keyboardFrame ivar its keyboardWillChangeFrame handler stores; plus its
// own toolbar band only while its bar is docked, which the native bar never
// lets happen) — not safe area + extra like every other bottom write. Report
// that height so the relativizer can recognise the write and take the safe
// area back out of it. NO while the keyboard is hidden: Apollo parks the frame
// at the view's bottom edge then (ApolloListBottomInsetGuard normalises a
// no-overlap frame to that same sentinel).
static BOOL NSBCommentsKeyboardHeight(UIViewController *vc, CGFloat *outHeight) {
    if (![vc isKindOfClass:ApolloClassCommentsViewController]) return NO;
    Ivar ivar = class_getInstanceVariable(object_getClass(vc), "keyboardFrame");
    if (!ivar) return NO;
    const char *base = (const char *)(__bridge void *)vc + ivar_getOffset(ivar);
    if (*(const uint8_t *)(base + sizeof(CGRect)) != 0) return NO;   // Optional.none
    CGRect frame = *(const CGRect *)base;
    if (frame.size.height <= 1.0) return NO;
    UIView *view = vc.viewIfLoaded;
    if (view && fabs(CGRectGetMinY(frame) - CGRectGetHeight(view.bounds)) < 0.5) return NO;
    *outHeight = frame.size.height;
    return YES;
}

// While a search is on, a page at least as wide as it is tall is the one case
// where Apollo leaves the safe area out of its top write: it sends the band by
// itself (-[ASTableViewController viewDidLayoutSubviews], sub_1002c1990 — a
// literal 45, against "navigation bar + 45" for a taller page). Matched on
// Apollo's own condition, because the number alone could equally be room a
// spinner asked for; and on its literal, not on toolbarBand, which is measured
// from the live toolbar and can come out shorter.
static const CGFloat kNSBBareSearchBand = 45.0;
static BOOL NSBIsBareSearchBand(UIScrollView *sv, UIViewController *vc, CGFloat top) {
    if (fabs(top - kNSBBareSearchBand) >= 0.5) return NO;
    BOOL searching = NO;
    if (!ApolloNSBReadBoolIvar(vc, "isSearching", &searching) || !searching) return NO;
    CGSize page = (vc.viewIfLoaded ?: sv).bounds.size;
    return page.width >= page.height;
}

// Convert Apollo's absolute inset writes into the deltas Automatic expects.
//
// Apollo sizes the feed as "safe area, plus a band for its own — now hidden —
// toolbar" (measured: an exact +45 against the table's own safeAreaInsets.top,
// on every single write). It keeps doing that no matter who owns the inset, so
// left alone every write would stack on top of the safe area UIKit already
// provides. The conversion has to be stateless: UIKit and Texture echo our own
// output back at us, and an earlier subtract-and-floor attempt compounded on
// those echoes.
static void NSBRelativizeInset(UIScrollView *sv, UIEdgeInsets *inset) {
    ApolloNativeFeedSession *session = NSBSessionForView(sv);
    UIEdgeInsets safe = sv.safeAreaInsets;
    // Pane hosts put the table below the real context row, so their safe top
    // is legitimately zero. The hidden native toolbar still writes its band;
    // the phone-only safe.top > 1 guard used to leave a blank 45pt pane row.
    if (safe.top <= 1.0 && ApolloPaneUsesUnifiedChrome(sv) &&
        inset->top >= 0.0 && inset->top <= kNSBBandSlack) inset->top = 0.0;

    // The band on its own is a resting write too, but on an open iPhone Duo in
    // landscape it is too far below the safe area (45 against 136) for the
    // reach below, and used to stay as a blank strip under the search bar.
    if (safe.top > 1.0 && NSBIsBareSearchBand(sv, session.controller, inset->top)) inset->top = 0.0;

    // Top. A write within a band's reach of the safe area is a resting write —
    // that covers the settled shape, the smaller value Apollo runs while a
    // search is active (159 against a 176 safe area), and the transiently tall
    // ones computed mid nav-morph (213) — and it collapses to a flush rest.
    // Anything taller keeps its surplus, so a growth Apollo does own (a
    // spinner) still gets its room. Idempotent: 0 maps back to 0.
    if (safe.top > 1.0 && inset->top >= safe.top - kNSBBandSlack) {
        CGFloat extra = inset->top - safe.top;
        inset->top = (extra <= kNSBBandSlack) ? 0.0 : (extra - session.toolbarBand);
        if (inset->top < 0.0) inset->top = 0.0;
    }

    // Bottom. Apollo sizes it for the tab bar, which the safe area now also
    // provides (measured: an exact 83 against an 83pt safe area), and stacking
    // the two would open a gap under the last row. Converted only when the
    // result is small enough that it cannot read as absolute on the way back
    // in — that is what keeps the echoes from walking this down to zero.
    //
    // The comments screen's keyboard write is the one absolute bottom that is
    // NOT safe area + extra (see NSBCommentsKeyboardHeight): matched against
    // Apollo's own keyboard height, it loses the safe area the same way, and
    // the echo (height minus safe area) no longer matches, so it stays put.
    CGFloat keyboard = 0.0;
    UIViewController *owner = (safe.bottom > 1.0) ? NSBFeedVCForView(sv) : nil;
    if (owner && NSBCommentsKeyboardHeight(owner, &keyboard) && fabs(inset->bottom - keyboard) < 1.5) {
        inset->bottom = MAX(0.0, inset->bottom - safe.bottom);
    } else if (safe.bottom > 1.0 && inset->bottom >= safe.bottom - 1.0) {
        CGFloat rel = inset->bottom - safe.bottom;
        if (rel < 0.0) rel = 0.0;
        if (rel < safe.bottom - 1.0) inset->bottom = rel;
    }
}

BOOL ApolloNativeFeedSearchEnabled(void) {
    return IsLiquidGlass() || ApolloPaneLayoutActive();
}

// MARK: - Search Bars setting
//
// UDKeySearchBarMode covers the feed's bar and a thread's Find in Comments bar.
//
// Off: no search controller, since an attached one always shows something
// (at least UIKit's Search button). The table stays managed, so the content
// starts right under the title. A search in use when the mode changes keeps its
// bar until it ends, and ••• Find in Comments attaches one for a single search
// ("Find search" below).
//
// Hidden: attached with the scroll-away policy on and never revealed in code.
// UIKit still opens it for a list that is still loading (NSBHiddenBarContent),
// and for Apollo's loading inset at launch or after a Duo fold or rotation
// (NSBEnsureBarConcealedAtTop). A bar the user pulls open stays open until
// scrolled away, across a push, a tab switch, a fold or a column move.
//
// Liquid Glass only, like the row: a non-glass pane layout keeps the bar.
static ApolloSearchBarMode NSBSearchBarMode(void) {
    if (@available(iOS 26.0, *)) {
        if (IsLiquidGlass()) return (ApolloSearchBarMode)sSearchBarMode;
    }
    return ApolloSearchBarModeOn;
}

static BOOL NSBSearchBarTurnedOff(void) {
    return NSBSearchBarMode() == ApolloSearchBarModeOff;
}

static BOOL NSBSearchBarKeptHidden(void) {
    return NSBSearchBarMode() == ApolloSearchBarModeHidden;
}

// The search on this screen is in use: open, holding a query (Apollo's field
// keeps it across a push), or still being torn down.
static BOOL NSBSearchInUse(UIViewController *vc) {
    if (vc.navigationItem.searchController.active) return YES;
    UITextField *field = (UITextField *)ApolloObjectIvar(vc, "searchTextField");
    if ([field isKindOfClass:[UITextField class]] && field.text.length > 0) return YES;
    ApolloNativeFeedSession *session = objc_getAssociatedObject(vc, kNSBSessionKey);
    return session.dismissWindow;
}

// MARK: - Find search
//
// With Search Bars Off, ••• Find in Comments and Cmd-F attach a bar for one
// search: under the title on an iPhone (the Duo too), in the navigation bar on
// an iPad. While attached it owns the item's search placement
// (NSBUpdateSearchPlacement and the iPad pane leave it alone); the values it
// changes are saved and put back when it comes off.
//
// VC -> @YES while a Find search is attached.
static const void *kNSBFindSearchKey = &kNSBFindSearchKey;
// Navigation item -> @[ placement, allowsExternal, allowsToolbar ] before the Find search.
static const void *kNSBFindPlacementKey = &kNSBFindPlacementKey;

static BOOL NSBIsFindSearch(UIViewController *vc) {
    return vc && objc_getAssociatedObject(vc, kNSBFindSearchKey) != nil;
}

BOOL ApolloNativeFeedSearchIsFindSearch(UIViewController *vc) {
    return NSBIsFindSearch(vc);
}

static void NSBApplyFindSearchPlacement(UINavigationItem *item) {
    if (@available(iOS 26.0, *)) {
        if (!objc_getAssociatedObject(item, kNSBFindPlacementKey)) {
            NSArray *saved = @[ @(item.preferredSearchBarPlacement),
                                @(item.searchBarPlacementAllowsExternalIntegration),
                                @(item.searchBarPlacementAllowsToolbarIntegration) ];
            objc_setAssociatedObject(item, kNSBFindPlacementKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (item.searchBarPlacementAllowsExternalIntegration) item.searchBarPlacementAllowsExternalIntegration = NO;
        if (item.searchBarPlacementAllowsToolbarIntegration) item.searchBarPlacementAllowsToolbarIntegration = NO;
        // An open field in an iPhone's navigation bar covers the match arrows,
        // so it goes under the title there, like the bar On shows.
        UINavigationItemSearchBarPlacement placement =
            [UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad
                ? UINavigationItemSearchBarPlacementIntegratedButton
                : UINavigationItemSearchBarPlacementStacked;
        if (item.preferredSearchBarPlacement != placement) item.preferredSearchBarPlacement = placement;
    }
}

static void NSBRestoreFindSearchPlacement(UINavigationItem *item) {
    NSArray<NSNumber *> *saved = objc_getAssociatedObject(item, kNSBFindPlacementKey);
    if (saved.count != 3) return;
    objc_setAssociatedObject(item, kNSBFindPlacementKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (@available(iOS 26.0, *)) {
        item.preferredSearchBarPlacement = (UINavigationItemSearchBarPlacement)saved[0].integerValue;
        item.searchBarPlacementAllowsExternalIntegration = saved[1].boolValue;
        item.searchBarPlacementAllowsToolbarIntegration = saved[2].boolValue;
    }
}

static BOOL NSBRetargetApolloTopPark(UIScrollView *sv, CGFloat *y) {
    if (!sv) return NO;
    if (objc_getAssociatedObject(sv, kNSBFeedTableKey) == nil) return NO;
    if (sv.isDragging || sv.isTracking || sv.isDecelerating) return NO;
    CGFloat apolloTop = -sv.contentInset.top;        // where Apollo thinks the top is
    CGFloat realTop   = -sv.adjustedContentInset.top; // where it actually is
    if (realTop >= apolloTop - 0.5) return NO;        // UIKit is adding nothing
    if (fabs(*y - apolloTop) > 0.5) return NO;        // not a park at Apollo's top
    *y = realTop;
    return YES;
}

static NSString *NSBSessionQueryText(ApolloNativeFeedSession *session) {
    UIViewController *vc = session.controller;
    if (!vc) return nil;
    UITextField *field = (UITextField *)ApolloObjectIvar(vc, "searchTextField");
    return [field isKindOfClass:[UITextField class]] ? field.text : nil;
}

BOOL ApolloNativeFeedSearchActiveQuery(UIScrollView *tableView) {
    ApolloNativeFeedSession *session = NSBSessionForView(tableView);
    return ApolloNativeFeedSearchEnabled() && tableView != nil &&
           tableView == session.table && session.typed &&
           NSBSessionQueryText(session).length > 0;
}

// A feed controller we manage: an ASTableViewController with Apollo's search
// toolbar, excluding the comments in-thread search (stick-to-keyboard layout).
static BOOL NSBIsNativeSearchFeedVC(UIViewController *vc) {
    if (![vc isKindOfClass:ApolloClassASTableViewController]) return NO;
    BOOL stick = NO;
    if (ApolloNSBReadBoolIvar(vc, "searchBarShouldStickToKeyboard", &stick) && stick) return NO;
    return ApolloObjectIvar(vc, "upperToolbar") != nil &&
           ApolloObjectIvar(vc, "searchTextField") != nil;
}

// A comments controller we manage the same way: Apollo's in-thread "Find in
// Comments" (the stick-to-keyboard layout) on a CommentsViewController whose
// toolbar exists. The resting bar is shared with the feed; the active half —
// driving Apollo's match pipeline, the match navigator in the nav bar — lives
// in ApolloFindInCommentsGlass.xm. Left to Apollo: the media viewer's swipe-up
// comments sheet (its chrome is the sheet's glass, not a navigation bar) and a
// 3D-touch preview (no navigation bar to host a palette).
static BOOL NSBIsNativeSearchCommentsVC(UIViewController *vc) {
    if (![vc isKindOfClass:ApolloClassCommentsViewController]) return NO;
    BOOL stick = NO;
    if (!ApolloNSBReadBoolIvar(vc, "searchBarShouldStickToKeyboard", &stick) || !stick) return NO;
    if (ApolloObjectIvar(vc, "upperToolbar") == nil ||
        ApolloObjectIvar(vc, "searchTextField") == nil) return NO;
    BOOL preview = NO;
    if (ApolloNSBReadBoolIvar(vc, "isShowingIn3DTouchPreview", &preview) && preview) return NO;
    return !ApolloSwipeCommentsIsPaneCommentsController(vc);
}

// Any controller the native bar owns.
static BOOL NSBIsNativeSearchVC(UIViewController *vc) {
    return NSBIsNativeSearchFeedVC(vc) || NSBIsNativeSearchCommentsVC(vc);
}

static UIScrollView *NSBTableForVC(UIViewController *vc) {
    id tableNode = ApolloObjectIvar(vc, "tableNode");
    UIView *tv = ApolloNodeView(tableNode);
    if (![tv isKindOfClass:ApolloClassASTableView]) return nil;
    ApolloNativeFeedSession *session = NSBSessionForVC(vc);
    session.table = (UIScrollView *)tv;
    NSBMarkSessionView(tv, session);
    return (UIScrollView *)tv;
}

// MARK: - Feed controller lookup

// A screen being torn down can still sit in its views' responder chain while
// Texture flushes a last batch update into its table. Forming a weak reference
// to it then is fatal in the runtime, so such a screen is treated as gone.
static BOOL NSBIsDeallocating(id object) {
    return [object respondsToSelector:@selector(_isDeallocating)] &&
           ((BOOL (*)(id, SEL))objc_msgSend)(object, @selector(_isDeallocating));
}

static UIViewController *NSBFeedVCForView(UIView *view) {
    UIResponder *r = view.nextResponder;
    int guard = 0;
    while (r && guard++ < 40) {
        if ([r isKindOfClass:[UIViewController class]])
            return NSBIsDeallocating(r) ? nil : (UIViewController *)r;
        r = r.nextResponder;
    }
    return nil;
}

// MARK: - End feed controller lookup

// MARK: - Driving Apollo's pipeline

// Both defined with the tween, below.
static void NSBFinishScrollBack(ApolloNativeFeedSession *session);
static void NSBDissolveSwap(UIScrollView *table);
static void NSBScrollBackAfterClear(UIViewController *vc, BOOL animated,
                                    void (^completion)(BOOL didScroll));
// Defined with the results surfacing, below.
static void NSBRefreshRoomForSurfacing(UIScrollView *sv);

static void NSBDriveApolloQuery(UIViewController *vc, NSString *text) {
    ApolloNativeFeedSession *session = NSBSessionForVC(vc);
    UITextField *field = (UITextField *)ApolloObjectIvar(vc, "searchTextField");
    if (![field isKindOfClass:[UITextField class]]) return;
    // A new query supersedes an in-flight dismiss: drop the geometry correction
    // AND bump the generation so a pending scroll-back completion can't tear
    // down the session the user just re-entered.
    session.dismissWindow = NO;
    ++session.dismissGeneration;
    // Bump the clear generation BEFORE ending the scroll-back. -finish runs the
    // tween's completion SYNCHRONOUSLY, and that completion is the one carrying
    // the deferred reload — so with the bump after, its `clearGen != session.clearGeneration`
    // guard still compared equal and a superseded clear fired an empty-query
    // reload immediately before the real one, doubling the work on the very path
    // the deferral exists to keep clear.
    NSUInteger clearGen = ++session.clearGeneration;
    // End the scroll-back outright rather than letting it run out its clock:
    // it holds the offset against every other writer (NSBTweenHoldsOffset), so
    // left alive it would drag the feed to rest under the query the user is
    // typing and hand over to the surfacing pin only when it finished.
    NSBFinishScrollBack(session);
    ApolloNSBWriteBoolIvar(vc, "isSearching", YES);
    session.typed = YES;
    if (![field.text isEqualToString:(text ?: @"")]) field.text = text ?: @"";

    __weak UIViewController *weakVC = vc;
    void (^reload)(void) = ^{
        UIViewController *v = weakVC;
        if (!v) return;
        id f = ApolloObjectIvar(v, "searchTextField");
        if ([v respondsToSelector:@selector(textFieldEditingChangedWithSender:)]) {
            ((void (*)(id, SEL, id))objc_msgSend)(v, @selector(textFieldEditingChangedWithSender:), f);
        }
    };

    if (text.length > 0) {
        // Room for the surfaced offset before and after Apollo swaps the rows:
        // a keystroke that keeps the same rows never re-measures the table.
        NSBRefreshRoomForSurfacing(NSBTableForVC(vc));
        reload();
        NSBRefreshRoomForSurfacing(NSBTableForVC(vc));
        return;
    }

    // Query cleared while the session stays active — the field's own clear
    // button, which leaves the bar focused. The chrome is parked hundreds of
    // points off the top, and dropping a banner-sized header back into place in
    // one frame reads as a flash, so this gets the cancel's treatment: scroll
    // the chrome back first, with the results still on screen, and only then
    // let Apollo swap the rows.
    //
    // The ORDER is the point. Driving Apollo's reload first and animating
    // afterwards was measured dropping the scroll-back from 19 frames to 16
    // with two ~110pt steps in the middle — the reload's layout work and the
    // tween were competing for the same main thread, and a 110pt jump mid-slide
    // is the jerk this was supposed to remove. Deferring the reload into the
    // tween's completion is exactly what the cancel path does, and it measures
    // a clean 60fps scroll there.
    // Clearing is a restore, not a query, so forget any drag the user did while
    // browsing the results — the cancel resets this for the same reason. Left
    // set, NSBScrollBackAfterClear refuses outright and Apollo's reload collapses
    // the surfaced offset in one frame with nothing opposing it, which is the
    // flash in its worst form: no scroll at all. A drag DURING the restore still
    // wins; the tween bails on it in -step:.
    session.userScrolled = NO;
    NSBScrollBackAfterClear(vc, YES, ^(BOOL didScroll) {
        if (clearGen != session.clearGeneration) return;  // typed again, or dismissed
        if (!didScroll) NSBDissolveSwap(NSBTableForVC(weakVC));
        reload();
        NSBRefreshRoomForSurfacing(NSBTableForVC(weakVC));  // back at the rest: give the room back
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.85 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (clearGen != session.clearGeneration) return;
        NSBScrollBackAfterClear(weakVC, NO, nil);
        NSBRefreshRoomForSurfacing(NSBTableForVC(weakVC));
    });
}

// MARK: - Scroll tween
//
// ASTableView applies both -setContentOffset:animated: and a contentOffset set
// inside a UIView animation block INSTANTLY (verified: one-frame teleports in
// both cases), so the chrome restore has to be driven frame by frame. A short
// display-link tween gives us a real, predictable scroll that lands exactly on
// the target.
@interface ApolloNSBScrollTween : NSObject
@property (nonatomic, weak) UIScrollView *scrollView;
@property (nonatomic, assign) CGFloat fromY;
@property (nonatomic, assign) CGFloat toY;
@property (nonatomic, assign) CFTimeInterval startTime;
@property (nonatomic, assign) CFTimeInterval duration;
@property (nonatomic, strong) CADisplayLink *link;
// The offset this tween last asked for. Its own writes match it, so it doubles
// as the value the pin below re-asserts against everyone else's.
@property (nonatomic, assign) CGFloat currentY;
@property (nonatomic, copy) void (^completion)(void);
@end

@implementation ApolloNSBScrollTween

- (void)start {
    self.startTime = 0.0;
    // Armed before the link so the pin holds the starting offset over the gap
    // between here and the first frame — the teardown's first re-clamp lands
    // inside it (measured ~62ms in, first frame ~118ms in).
    self.currentY = self.fromY;
    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(step:)];
    [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)step:(CADisplayLink *)link {
    UIScrollView *sv = self.scrollView;
    if (!sv.window || sv.window.windowScene.activationState != UISceneActivationStateForegroundActive) {
        self.completion = nil;
        [self finish];
        return;
    }
    if (self.startTime == 0.0) self.startTime = link.timestamp;
    CGFloat t = (CGFloat)((link.timestamp - self.startTime) / self.duration);
    if (t < 0.0) t = 0.0;
    if (t > 1.0) t = 1.0;
    // easeInOutCubic
    CGFloat e = (t < 0.5) ? (4.0 * t * t * t) : (1.0 - pow(-2.0 * t + 2.0, 3.0) / 2.0);
    CGFloat y = self.fromY + (self.toY - self.fromY) * e;
    // The user grabbing the feed mid-restore wins outright.
    if (sv.isDragging || sv.isTracking) { [self finish]; return; }
    self.currentY = y;
    sv.contentOffset = CGPointMake(sv.contentOffset.x, y);
    if (t >= 1.0) [self finish];
}

- (void)finish {
    [self.link invalidate];
    self.link = nil;
    void (^done)(void) = self.completion;
    self.completion = nil;
    if (done) done();
}

@end


@implementation ApolloNativeFeedSession (SceneLifetime)
- (void)sceneDeactivated:(NSNotification *)notification {
    if (notification.object != self.controller.viewIfLoaded.window.windowScene) return;
    self.dismissGeneration++;
    self.clearGeneration++;
    self.dismissWindow = NO;
    self.dismissScrolling = NO;
    self.awaitingScroll = NO;
    self.guardRefreshControl = NO;
    self.tween.completion = nil;
    [self.tween finish];
    self.tween = nil;
}
@end

// End a scroll-back early (a new query supersedes it). Safe on nil, and on a
// tween that already finished — -finish clears its own link and completion.
static void NSBFinishScrollBack(ApolloNativeFeedSession *session) {
    [session.tween finish];
}

// A running scroll-back owns its table's offset outright.
//
// The surfaced offset is deliberately PAST the end of the results content:
// the header is hundreds of points tall and the results are often a single
// row, so nothing but the session pins — which rewrite the offset every frame
// — keeps the feed up there. While they are up, UIKit's periodic re-clamp is
// invisible, because the very next frame forces the offset back.
//
// The teardown stands those pins down (session cleared, session.awaitingScroll
// set) so the scroll-back has room to travel, and that is exactly when the
// clamp becomes visible. Any inset or row-count change during the dismissal
// runs -[UIScrollView _adjustContentOffsetIfNecessary], which drags the offset
// back to the content's legal maximum in one frame — the chrome pops fully
// into place, and the tween's next frame yanks it back to where it was. That
// one-frame pop was the cancel flash (traced from setContentInset: and from
// the reload's _restoreOrAdjustContentOffsetWithRowCount:, ~62ms after the
// tap; measured as a lone +8.9 mean-brightness spike between two dark frames).
//
// So while the tween runs it is the only writer that counts: re-assert its
// current value over everything else. A user grab still wins — the tween
// bails on it in -step: and the pin stands down here.
static BOOL NSBTweenHoldsOffset(UIScrollView *sv, CGFloat *y) {
    ApolloNativeFeedSession *session = NSBSessionForView(sv);
    ApolloNSBScrollTween *tween = session.tween;
    if (!tween || !tween.link || tween.scrollView != sv) return NO;
    if (sv.isDragging || sv.isTracking) return NO;
    *y = tween.currentY;
    return YES;
}

static void NSBRestoreHeaderForTable(UIScrollView *sv);

// Dissolve the row swap when there is no scroll to hide it behind.
//
// Dismissing a search puts the feed's own posts back in place of the results.
// When the restore scrolls — a subreddit whose chrome was surfaced — that swap
// happens off-screen behind the moving header and nobody sees it. When there is
// nothing to scroll, it is a straight cut, and on a query that returned NOTHING
// it is a cut from a BLACK screen to a full feed: measured 13.9 -> 45.8 -> 87.0
// in two frames. That is the flash people actually report, and it has nothing to
// do with the header — it happens on Home, and on any feed whose header is not
// surfaced.
//
// So in exactly those cases, cover the table with a snapshot of what is on
// screen, let Apollo swap the rows underneath, and fade the snapshot out. The
// nav bar is not covered, so the bar's own dismissal is untouched.
static void NSBDissolveSwap(UIScrollView *table) {
    if (!table.window || UIAccessibilityIsReduceMotionEnabled()) return;
    UIView *host = table.superview;
    if (!host || CGRectIsEmpty(table.bounds)) return;
    UIView *snap = [table snapshotViewAfterScreenUpdates:NO];
    if (!snap) return;
    snap.frame = table.frame;
    snap.userInteractionEnabled = NO;
    [host addSubview:snap];
    // Linear: an eased alpha spends most of the change in a couple of frames,
    // which is the thing being removed. Measured with ease-in-out the swap still
    // landed 23.5 -> 50.3 in one frame; linear spreads it across the whole fade.
    [UIView animateWithDuration:0.30 delay:0.0
                        options:UIViewAnimationOptionCurveLinear |
                                UIViewAnimationOptionAllowUserInteraction
                     animations:^{ snap.alpha = 0.0; }
                     completion:^(BOOL finished) { [snap removeFromSuperview]; }];
}

// Restore the feed after the query is cleared with the bar left focused.
// `animated` runs the same 0.32s scroll-back the cancel uses; the delayed
// backstop passes NO and only snaps whatever Apollo's reload left out of
// place, never while a scroll-back still owns the offset.
static void NSBScrollBackAfterClear(UIViewController *vc, BOOL animated,
                                    void (^completion)(BOOL didScroll)) {
    ApolloNativeFeedSession *session = NSBSessionForVC(vc);
    void (^done)(void) = ^{ if (completion) completion(NO); };
    if (!vc) { done(); return; }
    UIScrollView *sv = NSBTableForVC(vc);
    if (NSBTraceEnabled()) {
        ApolloLog(@"[NSBTrace] clear(anim=%d): sv=%d same=%d userScrolled=%d drag=%d/%d/%d "
                   "q=%lu tweenLive=%d off=%.1f rest=%.1f",
                  (int)animated, (int)(sv != nil), (int)(sv == session.table),
                  (int)session.userScrolled, (int)sv.isDragging, (int)sv.isDecelerating,
                  (int)sv.isTracking, (unsigned long)NSBSessionQueryText(session).length,
                  (int)(session.tween && session.tween.link), sv.contentOffset.y,
                  -sv.adjustedContentInset.top);
    }
    if (!sv || sv != session.table || session.userScrolled) { done(); return; }
    if (sv.isDragging || sv.isDecelerating || sv.isTracking) { done(); return; }
    if (NSBSessionQueryText(session).length > 0) { done(); return; }  // user typed again
    if (session.tween && session.tween.link) return;  // a scroll-back owns it; its own
                                              // completion will run the reload
    CGFloat rest = -sv.adjustedContentInset.top;
    if (sv.contentOffset.y <= rest + 1.0) { done(); return; }
    // The banner has to be on screen to be seen sliding in; the surfacing pins
    // are already down (the query is empty), so nothing re-hides it.
    NSBRestoreHeaderForTable(sv);
    if (!animated || UIAccessibilityIsReduceMotionEnabled()) {
        [sv setContentOffset:CGPointMake(0.0, rest) animated:NO];
        done();
        return;
    }
    ApolloNSBScrollTween *tween = [[ApolloNSBScrollTween alloc] init];
    tween.scrollView = sv;
    tween.fromY = sv.contentOffset.y;
    tween.toY = rest;
    tween.duration = 0.32;
    tween.completion = ^{ session.tween = nil; if (completion) completion(YES); };
    session.tween = tween;
    [tween start];
}

static CGFloat NSBNavBottomForTable(UIScrollView *table, UIViewController *vc);
static void NSBApolloDismissNow(UIViewController *vc);
static void NSBReleaseDismissWindowForUserScroll(UIScrollView *sv, const char *why);

static void NSBApolloDismiss(UIViewController *vc) {
    ApolloNativeFeedSession *session = NSBSessionForVC(vc);
    if (!vc) return;
    ++session.clearGeneration;  // a cancel supersedes a clear's deferred reload
    UIScrollView *table = NSBTableForVC(vc);
    // Clear the session BEFORE Apollo's dismiss so our geometry pins are inert
    // and Apollo's own restore (offset/inset re-park) runs stock — verified clean.
    session.typed = NO;
    session.userScrolled = NO;
    if (table) NSBRestoreHeaderForTable(table);
    session.dismissTargetTop = table ? NSBNavBottomForTable(table, vc) : 0.0;
    session.dismissWindow = (session.dismissTargetTop > 1.0);

    // Surfaced subreddit search: the chrome (banner + highlights) is parked
    // hundreds of points off the top. Teleporting it back is what read as a
    // flash — a bright header materialising behind the translucent nav in one
    // frame, twice over (the header's alpha restore, then the offset jump).
    // Scroll it back FIRST, animated, while the results are still on screen:
    // the banner slides into place under the nav, and only then does Apollo's
    // reload swap the rows — by which point everything behind the glass is
    // already the banner, so the swap is invisible up there.
    if (!UIAccessibilityIsReduceMotionEnabled() && session.dismissWindow && table &&
        table.contentOffset.y > -session.dismissTargetTop + 8.0 &&
        !table.isDragging && !table.isTracking) {
        // Give the feed its FINAL top inset before animating. While the search
        // is active Apollo runs a smaller inset (the palette is in its active
        // shape), and a scroll view clamps contentOffset to -contentInset.top —
        // so animating to the real rest landed short, and Apollo's own re-park
        // then hopped it twice more (measured: -159, then -213, then -176).
        // The current offset is far from either boundary, so raising the inset
        // here moves nothing on screen; it just makes the target reachable.
        // Hold the search bar expanded for the whole teardown. Left alone,
        // UIKit collapses the palette the moment the bar deactivates and the
        // auto-reveal expands it again a beat later — measured as navBottom
        // 176 -> 116 -> 176. That moves the feed's rest twice underneath the
        // scroll, which reads as a hop. Pinned, the rest is a constant for the
        // whole teardown; the scroll-away policy is restored once the window
        // closes (we end at the top, where flipping it back leaves the bar
        // revealed).
        vc.navigationItem.hidesSearchBarWhenScrolling = NO;

        // Hold the pins down for the animation: firing one snaps the feed to
        // the rest in a single frame and leaves the scroll nothing to travel.
        session.awaitingScroll = YES;

        // Scroll the chrome back first, then let Apollo swap the rows. Apollo's
        // own teardown scroll (aimed at ITS resting inset) is retargeted by the
        // setContentOffset:animated: hook below, so it agrees with this one
        // instead of cancelling it mid-flight.
        NSUInteger scrollGen = ++session.dismissGeneration;
        __weak UIViewController *weakVC = vc;
        [session.tween finish];
        ApolloNSBScrollTween *tween = [[ApolloNSBScrollTween alloc] init];
        tween.scrollView = table;
        tween.fromY = table.contentOffset.y;
        tween.toY = -session.dismissTargetTop;
        tween.duration = 0.32;
        tween.completion = ^{
            session.awaitingScroll = NO;
            session.tween = nil;
            if (scrollGen != session.dismissGeneration) return; // re-focused meanwhile
            NSBApolloDismissNow(weakVC);
        };
        session.tween = tween;
        [tween start];
        return;
    }

    // No scroll-back on this path — dissolve the row swap instead of cutting it.
    NSBDissolveSwap(table);
    NSBApolloDismissNow(vc);
}

// The teardown proper: hand the session back to Apollo and settle the geometry.
static void NSBApolloDismissNow(UIViewController *vc) {
    ApolloNativeFeedSession *session = NSBSessionForVC(vc);
    if (!vc) return;
    UIScrollView *table = NSBTableForVC(vc);
    id field = ApolloObjectIvar(vc, "searchTextField");
    // Apollo's dismiss ends by restoring a `priorRefreshControl` ivar it stashes
    // when IT presents its own search UI. The native bar never runs that
    // presentation, so the ivar is nil and the restore reads as "put nil back":
    // the feed loses its UIRefreshControl and pull-to-refresh is dead for the
    // rest of the screen's life. Measured: rc=Apollo.ApolloRefreshControl on a
    // fresh feed, rc=nil after one search + cancel.
    //
    // BLOCK the write rather than repairing after it. Re-assigning the same
    // control afterwards puts the view back but not the behaviour — measured:
    // the control returns, and a pull still never reaches isRefreshing, because
    // the nil write has already torn down UIKit's refresh host. Refusing the
    // write leaves that host intact.
    session.guardRefreshControl = YES;
    if ([vc respondsToSelector:@selector(dismissSearchBarButtonTappedWithSender:)]) {
        ((void (*)(id, SEL, id))objc_msgSend)(vc, @selector(dismissSearchBarButtonTappedWithSender:), field);
    }
    ApolloNSBWriteBoolIvar(vc, "isSearching", NO);
    // Apollo's restore lands in an animation completion, so the guard has to
    // outlive this call; the dismiss window is the same shape.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ session.guardRefreshControl = NO; });

    // Apollo's dismiss re-parks the offset for ITS resting inset (toolbar band
    // included), which leaves the feed a few rows' worth low against the native
    // rest. Once the dismiss animation settles, snap a near-top rest back flush.
    // Two checks because the re-park lands at slightly different times.
    NSUInteger gen = ++session.dismissGeneration;
    __weak UIScrollView *weakTable = table;
    void (^settle)(void) = ^{
        UIScrollView *sv = weakTable;
        if (!sv.window || sv.window.windowScene.activationState != UISceneActivationStateForegroundActive ||
            gen != session.dismissGeneration || session.typed ||
            session.dismissScrolling || session.awaitingScroll) return;
        if (sv.isDragging || sv.isDecelerating || sv.isTracking) return;
        // The inset needs no correction here any more: writes landing mid
        // nav-morph are computed against a transient height, but relativizing
        // them against the safe area collapses every one of them to the same
        // flush rest, so only the offset can still be out of place.
        CGFloat rest = -sv.adjustedContentInset.top;
        CGFloat y = sv.contentOffset.y;
        // Unbounded above: a surfaced subreddit search parks hundreds of points
        // down (header height); dismiss always returns to the resting top, the
        // same restore the legacy teardown clamp performed.
        if (y > rest + 1.0) [sv setContentOffset:CGPointMake(0.0, rest) animated:NO];
        NSBRefreshRoomForSurfacing(sv);  // home: hand back any surfacing room still held
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), dispatch_get_main_queue(), settle);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.65 * NSEC_PER_SEC)), dispatch_get_main_queue(), settle);
    __weak UIViewController *weakPolicyVC = vc;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.40 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (gen == session.dismissGeneration) {
            session.dismissWindow = NO;
            UIViewController *pvc = weakPolicyVC;
            if (pvc && !pvc.navigationItem.hidesSearchBarWhenScrolling) {
                pvc.navigationItem.hidesSearchBarWhenScrolling = YES;
            }
        }
        settle();
    });
}

// MARK: - The user takes over during the dismiss window
//
// Everything in the dismiss window assumes the feed is parked at its resting
// top while Apollo's teardown re-parks around it: the search bar is held
// expanded so the rest is a constant, the offset pins hold that rest, and the
// settle timers snap any drift back to it. The user grabbing the feed ends
// that premise — their scroll position is the truth from then on — so every
// remaining piece of the window stands down at once:
//
// - the policy hold, or the bar stays pinned while rows scroll under it until
//   the 1.40s timer flips it back and UIKit snaps it away in one frame.
//   Measured on cancel + drag 1.5s later: 335pt of scrolling under a 60pt bar,
//   then a 60 -> 0 snap at exactly the timer. That is the lingering bar this
//   exists for;
// - the settle timers, or a short drag that stops inside the window is yanked
//   back to the top by the next one to fire;
// - the offset pin, for the same reason the moment the drag ends.
//
// WHEN the policy is restored is the whole point. UIKit caches the nav bar's
// collapsible height range as the interactive scroll begins
// (-[UINavigationController _observeScrollViewWillBeginDragging:] ->
// _setInteractiveScrollActive: -> _reloadCachedInteractiveScrollMeasurements),
// and a range computed with the hold still up has no room to collapse into.
// The scroll view posts _UIScrollViewWillBeginDraggingNotification just before
// it walks those observers, so a release from that notification lands the
// policy before the range is cached, and the bar compresses with the drag from
// its very first frame — indistinguishable from a plain scroll. The geometry
// setters carry the same release as a fallback for a drag that arrives without
// the notification: a policy change resizes the bar, and
// _navigationBarChangedSize: reloads the cached range mid-scroll, so the bar
// still goes — as the snap the timer used to produce, only without the wait.
//
// A scroll-back still in flight when the finger lands ends here as well. Its
// completion is what runs Apollo's dismiss, so it is finished (not dropped)
// before the window it re-opens is retired; the tween's own step already
// bails on a tracking touch, so this is normally a no-op by the time the pan
// begins and only matters when both land inside one frame.
static void NSBReleaseDismissWindowForUserScroll(UIScrollView *sv, const char *why) {
    ApolloNativeFeedSession *session = NSBSessionForView(sv);
    if (!sv || sv != session.table) return;
    if (!session.dismissWindow && !session.awaitingScroll) return;
    if (session.typed) return; // a live query owns the geometry, not the window
    UIViewController *vc = session.controller ?: NSBFeedVCForView(sv);
    NSBFinishScrollBack(session);
    session.dismissWindow = NO;
    session.dismissScrolling = NO;
    session.awaitingScroll = NO;
    ++session.dismissGeneration; // retires this controller's settle timers
    UINavigationItem *item = vc.navigationItem;
    if (item.searchController && !item.hidesSearchBarWhenScrolling &&
        objc_getAssociatedObject(vc, kNSBAppearedKey) != nil) {
        item.hidesSearchBarWhenScrolling = YES;
    }
    if (NSBTraceEnabled()) {
        ApolloLog(@"[NSBTrace] dismiss window released on %s: y=%.1f adjTop=%.1f bar=%.1f",
                  why, sv.contentOffset.y, sv.adjustedContentInset.top,
                  CGRectGetHeight(item.searchController.searchBar.bounds));
    }
}

// MARK: - Results surfacing (subreddit chrome)
//
// Same behavior the legacy module shipped for #534, re-anchored: while a query
// is live, a subreddit's full header (banner + description + Community
// Highlights — Reborn's ApolloSubredditHeaderWrapperView) is scrolled off the
// top so the first results row sits right under the bar, and the header view is
// alpha-hidden so the scrolled-up chrome doesn't bleed through the glass.

static BOOL NSBManagedHeader(UIScrollView *sv) {
    UIView *hdr = [sv respondsToSelector:@selector(tableHeaderView)] ? [(UITableView *)sv tableHeaderView] : nil;
    return [hdr isMemberOfClass:ApolloClassApolloSubredditHeaderWrapperView];
}

static CGFloat NSBDesiredOffsetY(UIScrollView *sv) {
    ApolloNativeFeedSession *session = NSBSessionForView(sv);
    // adjustedContentInset, not contentInset: it is the full chrome above the
    // first row in either inset-ownership mode (they are equal while the feed
    // runs behavior Never, and only the adjusted value is right once UIKit
    // owns the top through the safe area).
    CGFloat rest = -sv.adjustedContentInset.top;
    if (!NSBManagedHeader(sv)) return rest;
    if (NSBSessionQueryText(session).length == 0) return rest;
    UIView *hdr = [(UITableView *)sv tableHeaderView];
    CGFloat height = CGRectGetHeight(hdr.frame);
    if (height <= 1.0) return rest;
    CGFloat surfaced = height - sv.adjustedContentInset.top;
    // Every non-empty query surfaces, however few results it has (#1711).
    //
    // This used to back off to the rest whenever the results were too short to
    // carry the header past the top, which made the header depend on the
    // result count: hidden for "t" (posts match), back for "tes" (only the
    // "Search r/x" row), hidden again on backspace. The short case now gets the
    // scroll room it lacks instead (NSBRoomForSurfacing), so the target below is
    // always inside the scrollable range.
    return surfaced > rest ? surfaced : rest;
}

static BOOL NSBIsSurfaced(UIScrollView *sv) {
    ApolloNativeFeedSession *session = NSBSessionForView(sv);
    if (!sv || sv != session.table || !session.typed || session.userScrolled) return NO;
    if (NSBSessionQueryText(session).length == 0) return NO;
    return NSBDesiredOffsetY(sv) > (-sv.adjustedContentInset.top + 1.0);
}

// The feed is still moving under the user's own scroll: the drag, its
// deceleration, or the bounce back from an overscroll, which UIKit runs as a
// scroll animation rather than a deceleration (iOS 17.4+ reports it).
static BOOL NSBUserScrollMoving(UIScrollView *sv) {
    if (sv.isDragging || sv.isDecelerating) return YES;
    if (@available(iOS 17.4, *)) return sv.isScrollAnimating;
    return NO;
}

// Whether the header should be hidden with the feed at offset `y`. Surfaced
// (pinned): always. While the user scrolls the results it follows where the
// feed actually is: hidden once the whole header is above the top (it is only
// chrome bleeding through the glass there), shown when they scroll back into
// it — a scroll toward the header shows the header, not a blank band.
static BOOL NSBHeaderHiddenAt(UIScrollView *sv, CGFloat y) {
    if (NSBIsSurfaced(sv)) return YES;
    ApolloNativeFeedSession *session = NSBSessionForView(sv);
    if (!sv || sv != session.table || !session.typed || !session.userScrolled) return NO;
    if (NSBSessionQueryText(session).length == 0) return NO;
    CGFloat target = NSBDesiredOffsetY(sv);
    if (target <= -sv.adjustedContentInset.top + 1.0) return NO;
    return y >= target - 1.0;
}

static void NSBSetHeaderHidden(UIScrollView *sv, BOOL hidden) {
    if (!NSBManagedHeader(sv)) return;
    UIView *hdr = [(UITableView *)sv tableHeaderView];
    NSBMarkSessionView(hdr, NSBSessionForView(sv));
    CGFloat a = hidden ? 0.0 : 1.0;
    if (hdr.alpha != a) {
        if (NSBTraceEnabled()) {
            ApolloLog(@"[NSBTrace] header %@ at y=%.1f (drag=%d decel=%d userScrolled=%d)",
                      hidden ? @"hidden" : @"shown", sv.contentOffset.y, (int)sv.isDragging,
                      (int)sv.isDecelerating, (int)NSBSessionForView(sv).userScrolled);
        }
        // Never animate this: the restore runs inside Apollo's dismiss
        // animation context, and a banner-sized header cross-fading over the
        // feed reads as a full-screen flash. Show/hide is an instant cut.
        [UIView performWithoutAnimation:^{ hdr.alpha = a; }];
        [hdr.layer removeAnimationForKey:@"opacity"];
    }
}

static void NSBRestoreHeaderForTable(UIScrollView *sv) {
    if (sv) NSBSetHeaderHidden(sv, NO);
}

// MARK: - Results surfacing: scroll room for short results
//
// The surfaced offset puts the header (hundreds of points) above the top, so
// a short result list (a query matching no posts leaves just the "Search r/x"
// row) has nothing below to reach it: UIKit clamps it back to the content's
// end and the header drops back into view. While a query is surfaced the
// table's content height is therefore raised to exactly what makes the
// surfaced offset the end of the scrollable range: short results sit under the
// bar with blank feed below and rubber-band like any short list, instead of
// scrolling away into empty room. The inputs (header, insets, bounds) all
// re-run it when they change.
//
// Written through -setContentSize: (hooked below), so every measurement the
// table makes passes through it and nothing else changes: no views, no
// insets. Once the query ends, the extra is held only while a scroll-back is
// still bringing the feed home (cancel, clear), and only as far as the current
// offset needs it, so the restore never has the floor pulled out from under it
// (the clamp pop NSBTweenHoldsOffset describes); after that the table is back
// at its own height.

// The content height a surfaced search needs, or 0 when it isn't surfacing:
// the one whose maximum offset (height - bounds + bottom inset) is the
// surfaced offset, plus a point so rounding never leaves it a hair short.
static CGFloat NSBSurfacingContentHeight(UIScrollView *sv) {
    ApolloNativeFeedSession *session = NSBSessionForView(sv);
    if (!sv || sv != session.table || !session.typed) return 0.0;
    CGFloat target = NSBDesiredOffsetY(sv);
    if (target <= -sv.adjustedContentInset.top + 1.0) return 0.0;
    return ceil(target + CGRectGetHeight(sv.bounds) - sv.adjustedContentInset.bottom) + 1.0;
}

// Filter for -setContentSize: on the session's table.
static CGSize NSBRoomForSurfacing(UIScrollView *sv, CGSize size) {
    ApolloNativeFeedSession *session = NSBSessionForView(sv);
    if (!session || sv != session.table) return size;
    // Our own raised height coming back round (UIKit and Texture echo the
    // current size) is not a measurement; keep the last real one.
    if (session.surfacingContentHeight > 0.0 &&
        fabs(size.height - session.surfacingContentHeight) < 0.5) {
        size.height = session.naturalContentHeight;
    }
    session.naturalContentHeight = size.height;
    CGFloat need = NSBSurfacingContentHeight(sv);
    BOOL restoring = (session.tween && session.tween.link) || session.awaitingScroll ||
                     session.dismissWindow;
    if (need <= 0.0 && session.surfacingContentHeight > 0.0 && restoring) {
        need = MIN(session.surfacingContentHeight,
                   ceil(sv.contentOffset.y + CGRectGetHeight(sv.bounds)));
    }
    if (need > size.height + 0.5) {
        if (NSBTraceEnabled() && fabs(need - session.surfacingContentHeight) > 0.5) {
            ApolloLog(@"[NSBTrace] surfacing room: content %.1f -> %.1f (y=%.1f)",
                      size.height, need, sv.contentOffset.y);
        }
        size.height = need;
        session.surfacingContentHeight = need;
    } else {
        if (NSBTraceEnabled() && session.surfacingContentHeight > 0.0) {
            ApolloLog(@"[NSBTrace] surfacing room released: content %.1f (y=%.1f)",
                      size.height, sv.contentOffset.y);
        }
        session.surfacingContentHeight = 0.0;
    }
    return size;
}

// Re-run the filter when its inputs changed without a new measurement (the
// query, the session, the bounds). The current size goes back in; the filter
// resolves it to the table's own height before raising it again.
static void NSBRefreshRoomForSurfacing(UIScrollView *sv) {
    static BOOL refreshing = NO;  // a size change can re-enter through the inset/bounds hooks
    ApolloNativeFeedSession *session = NSBSessionForView(sv);
    if (refreshing || !sv || sv != session.table) return;
    if (session.surfacingContentHeight <= 0.0 && NSBSurfacingContentHeight(sv) <= 0.0) return;
    refreshing = YES;
    [sv setContentSize:sv.contentSize];
    refreshing = NO;
}

// MARK: - Bridge delegate

@interface ApolloNativeSearchBridge : NSObject <UISearchBarDelegate, UISearchControllerDelegate>
@property (nonatomic, weak) UIViewController *feedVC;
@end

// Defined with the resting state, below.
static void NSBApplyScrollAwayPolicy(UIViewController *vc, UIScrollView *table);

@implementation ApolloNativeSearchBridge

// Clearing a restored query opens the search in the same tap. The policy its
// bar was pinned for (NSBFeedHoldsQuery) can't come back while that runs, and
// the feed may not move again afterwards, so look once it is done.
- (void)didPresentSearchController:(UISearchController *)searchController {
    __weak UIViewController *weakVC = self.feedVC;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *vc = weakVC;
        if (vc) NSBApplyScrollAwayPolicy(vc, NSBTableForVC(vc));
    });
}

// Opening the results beside the list on an open iPhone Duo re-hosts the list:
// it leaves, which ends the search UI, and is back a few frames later, before
// UIKit has finished. The navigation bar then never plays its half of the
// dismissal, and the bar of a query that is still live stays laid out as
// searching, with a cancel button that no longer goes away. Put it at rest the
// way UIKit does, which a bar already at rest ignores. Never under a search
// opened again since: resting a focused bar also empties its field.
- (void)didDismissSearchController:(UISearchController *)searchController {
    __weak UISearchController *weakSearch = searchController;
    dispatch_async(dispatch_get_main_queue(), ^{
        UISearchController *sc = weakSearch;
        UISearchBar *bar = sc.searchBar;
        if (!bar || sc.active || bar.isFirstResponder ||
            ![bar respondsToSelector:@selector(_driveTransitionToSearchLayoutState:)]) return;
        [UIView performWithoutAnimation:^{
            [bar _driveTransitionToSearchLayoutState:kNSBSearchLayoutStateResting];
        }];
    });
}

- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar {
    ApolloNativeFeedSession *session = NSBSessionForVC(self.feedVC);
    UIViewController *vc = self.feedVC;
    if (!vc) return;
    session.controller = vc;
    session.table = NSBTableForVC(vc);
    session.navigationBar = vc.navigationController.navigationBar;
    NSBMarkSessionView(session.navigationBar, session);
    session.userScrolled = NO;
    session.dismissWindow = NO;
    ++session.dismissGeneration; // re-focusing cancels any pending dismiss work
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    ApolloNativeFeedSession *session = NSBSessionForVC(self.feedVC);
    UIViewController *vc = self.feedVC;
    if (!vc) return;
    // An empty change with the field unfocused is one of two very different
    // things. During a push/pop transition it is UIKit clearing the bar as a
    // side effect of deactivating the search UI — ignore it, or it would wipe
    // the results the user is navigating into. At rest it is the user tapping
    // the bar's clear button on a restored query. UIKit focuses the field right
    // after telling us, so look again next turn: focused, it is the same clear
    // as one made while typing, and only without focus does it end the search.
    // Ending it straight away let the focus call off the scroll back to the
    // header, and Apollo's half of the teardown with it: an empty field over a
    // feed still filtered by the old query (#1984).
    if (searchText.length == 0 && !searchBar.isFirstResponder) {
        if (session.transitioning || !session.typed) return;
        __weak UIViewController *weakVC = vc;
        __weak UISearchBar *weakBar = searchBar;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *strongVC = weakVC;
            UISearchBar *bar = weakBar;
            // A cancel in the same turn has already ended the search.
            if (!strongVC || !bar || bar.text.length > 0 ||
                session.transitioning || !session.typed) return;
            if (bar.isFirstResponder) NSBDriveApolloQuery(strongVC, @"");
            else NSBApolloDismiss(strongVC);
        });
        return;
    }
    session.controller = vc;
    if (!session.table) session.table = NSBTableForVC(vc);
    NSBDriveApolloQuery(vc, searchText);
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    // Mirror Apollo's return-key behavior (runs the full server search).
    UIViewController *vc = self.feedVC;
    if (!vc) return;
    id field = ApolloObjectIvar(vc, "searchTextField");
    if ([vc respondsToSelector:@selector(textFieldShouldReturn:)]) {
        ((void (*)(id, SEL, id))objc_msgSend)(vc, @selector(textFieldShouldReturn:), field);
    }
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    ApolloNativeFeedSession *session = NSBSessionForVC(self.feedVC);
    // The explicit cancel is the ONLY place we end Apollo's session. A nav push
    // may deactivate the UIKit search UI without cancel — the results must
    // survive that so returning from a result keeps the search, like today.
    UIViewController *vc = self.feedVC;
    if (searchBar.text.length > 0) searchBar.text = @"";
    if (session.typed) NSBApolloDismiss(vc);
}

@end

// MARK: - Attach / policy

static char kNSBDuoSearchPlacementKey;
static char kNSBDuoSearchPlacementScheduledKey;
static char kNSBDuoLeadingControlsKey;
static char kNSBDuoTrailingControlsKey;
static char kNSBDuoControlsSupplementBackKey;

NSArray<UIBarButtonItem *> *ApolloNativeFeedSearchDuoTrailingItems(UINavigationItem *item,
                                                                NSArray<UIBarButtonItem *> *items) {
    NSArray *trailing = objc_getAssociatedObject(item, &kNSBDuoTrailingControlsKey);
    if (!trailing) return items;
    // Apollo rebuilds its trailing actions when comments appear or their sort
    // changes. Keep the registered host control in that same update instead
    // of removing it and adding it back on the next layout pass.
    NSMutableArray *result = [NSMutableArray array];
    for (UIBarButtonItem *candidate in items) {
        if (![candidate.accessibilityIdentifier isEqualToString:@"ApolloDuoFeedControl"])
            [result addObject:candidate];
    }
    // rightBarButtonItems is trailing-first. Keep horizontal host controls at
    // the other end, so their separate glass section cannot sit between the
    // vertical page actions and UIKit's generated overflow section. UIKit
    // still places Feed Layout in the top bar, but the rail now shares a pill.
    [result addObjectsFromArray:trailing];
    return result;
}

static void NSBUpdateDuoControls(UIViewController *vc) {
    // Keep the host's List/Split/Layout controls in the native navigation
    // arrays, independent of the search field beneath the title.
    if (@available(iOS 27.0, *)) {
        UINavigationItem *item = vc.navigationItem;
        NSArray *leading = objc_getAssociatedObject(vc, &kNSBDuoLeadingControlsKey) ?: @[];
        NSMutableArray *left = [NSMutableArray array];
        NSMutableArray *right = [NSMutableArray array];
        NSMutableArray *returnItems = [NSMutableArray array];
        for (UIBarButtonItem *candidate in item.leftBarButtonItems) {
            if ([candidate.accessibilityIdentifier isEqualToString:@"ApolloDuoFeedControl"]) continue;
            // Keep the host's controls anchored at the edge when Return
            // appears, in every pose. Native Back stays ahead of them. Putting
            // Return first in portrait moved it to the edge whenever the
            // drawer or a layout pass rebuilt these items.
            if ([candidate.customView.accessibilityIdentifier isEqualToString:@"apollo.scrollReturn"])
                [returnItems addObject:candidate];
            else
                [left addObject:candidate];
        }
        for (UIBarButtonItem *candidate in item.rightBarButtonItems) {
            if (![candidate.accessibilityIdentifier isEqualToString:@"ApolloDuoFeedControl"])
                [right addObject:candidate];
        }
        [left addObjectsFromArray:leading];
        [left addObjectsFromArray:returnItems];
        NSArray *rightControls = ApolloNativeFeedSearchDuoTrailingItems(item, right);
        NSNumber *supplementBack = objc_getAssociatedObject(item, &kNSBDuoControlsSupplementBackKey);
        if (leading.count) {
            if (!supplementBack) objc_setAssociatedObject(item, &kNSBDuoControlsSupplementBackKey,
                @(item.leftItemsSupplementBackButton), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (!item.leftItemsSupplementBackButton) item.leftItemsSupplementBackButton = YES;
        } else if (supplementBack) {
            if (item.leftItemsSupplementBackButton != supplementBack.boolValue)
                item.leftItemsSupplementBackButton = supplementBack.boolValue;
            objc_setAssociatedObject(item, &kNSBDuoControlsSupplementBackKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (![(item.leftBarButtonItems ?: @[]) isEqualToArray:left]) item.leftBarButtonItems = left;
        if (![(item.rightBarButtonItems ?: @[]) isEqualToArray:rightControls]) item.rightBarButtonItems = rightControls;
    }
}

void ApolloNativeFeedSearchSetDuoControls(UIViewController *vc, UIBarButtonItem *list,
                                        UIBarButtonItem *split, UIBarButtonItem *layout,
                                        BOOL layoutLeading) {
    if (!vc) return;
    NSMutableArray *leading = [NSMutableArray array];
    if (list) [leading addObject:list];
    if (layout && layoutLeading) [leading addObject:layout];
    if (split) [leading addObject:split];
    NSArray *trailing = layout && !layoutLeading ? @[layout] : @[];
    for (UIBarButtonItem *control in [leading arrayByAddingObjectsFromArray:trailing])
        control.accessibilityIdentifier = @"ApolloDuoFeedControl";
    objc_setAssociatedObject(vc, &kNSBDuoLeadingControlsKey, [leading copy], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(vc.navigationItem, &kNSBDuoTrailingControlsKey, trailing, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSBUpdateDuoControls(vc);
}

static void NSBUpdateSearchPlacement(UIViewController *vc) {
    if (@available(iOS 16.0, *)) {
        UINavigationItem *item = vc.navigationItem;
        // Every Duo pose keeps the field beneath the title. The live rail
        // also identifies closed landscape, and the Duo check a video pinned
        // above Apollo; both windows classify as Phone.
        BOOL stacked = ApolloDuoSplitIsUnfolded();
        if (@available(iOS 27.0, *)) {
            stacked |= ApolloDuoCurrentMode() != ApolloDuoModePhone || ApolloDuoRailHasVisibleSideBar()
                || ApolloDuoDeviceDetected();
        }
        // A Find search owns the placement while it is attached ("Find search").
        if (NSBIsFindSearch(vc)) {
            NSBApplyFindSearchPlacement(item);
            NSBUpdateDuoControls(vc);
            return;
        }
        NSNumber *original = objc_getAssociatedObject(item, &kNSBDuoSearchPlacementKey);
        if (stacked && !original) {
            original = @(item.preferredSearchBarPlacement);
            objc_setAssociatedObject(item, &kNSBDuoSearchPlacementKey, original, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!stacked && !original) return;
        UINavigationItemSearchBarPlacement placement = stacked
            ? UINavigationItemSearchBarPlacementStacked : (UINavigationItemSearchBarPlacement)original.integerValue;
        if (item.preferredSearchBarPlacement != placement) item.preferredSearchBarPlacement = placement;
        NSBUpdateDuoControls(vc);
        if (!stacked) objc_setAssociatedObject(item, &kNSBDuoSearchPlacementKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void NSBScheduleSearchPlacement(UIViewController *vc) {
    if ([objc_getAssociatedObject(vc, &kNSBDuoSearchPlacementScheduledKey) boolValue]) return;
    objc_setAssociatedObject(vc, &kNSBDuoSearchPlacementScheduledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIViewController *weakVC = vc;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *strongVC = weakVC;
        if (!strongVC) return;
        objc_setAssociatedObject(strongVC, &kNSBDuoSearchPlacementScheduledKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSBUpdateSearchPlacement(strongVC);
    });
}

// Point UIKit's bar collapse tracking at the actual feed table and hand it the
// table's top inset. Once per table; the Off path retries until the table exists.
static void NSBManageFeedTable(UIViewController *vc) {
    UIScrollView *table = NSBTableForVC(vc);
    if (!table || objc_getAssociatedObject(table, kNSBFeedTableKey) != nil) return;
    // Automatic detection lands on Apollo's full-screen intercepting scroll
    // view, which never scrolls, so the bar would never collapse.
    objc_setAssociatedObject(table, kNSBFeedTableKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [table.panGestureRecognizer addTarget:table action:@selector(apollo_nativeSearchPanBegan:)];
    if (@available(iOS 15.0, *)) {
        [vc setContentScrollView:table forEdge:NSDirectionalRectEdgeTop];
    }
    // Hand the top inset to UIKit so the palette can compress with the
    // drag instead of animating a discrete collapse. Apollo's own inset
    // writes are relativized in setContentInset: below.
    if (table.contentInsetAdjustmentBehavior != UIScrollViewContentInsetAdjustmentAutomatic) {
        table.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAutomatic;
        UIEdgeInsets cur = table.contentInset;
        NSBRelativizeInset(table, &cur);
        table.contentInset = cur;
    }
}

static void NSBAttachNativeSearch(UIViewController *vc) {
    UINavigationItem *navItem = vc.navigationItem;
    if (NSBSearchBarTurnedOff() && !NSBIsFindSearch(vc)) {
        // Search Bars Off: an open screen drops our bar once its search is idle.
        UISearchController *attached = navItem.searchController;
        if (attached && objc_getAssociatedObject(attached.searchBar, kNSBNativeBarKey) && !NSBSearchInUse(vc)) {
            navItem.searchController = nil;
            ApolloLog(@"[NativeSearch] Search Bars off: detached the search controller from %s",
                      object_getClassName(vc));
        }
        if (!navItem.searchController) {
            NSBManageFeedTable(vc);
            return;
        }
    }
    if (navItem.searchController != nil) {
        NSBScheduleSearchPlacement(vc);
        return;
    }

    // The comments screen gets the comments bridge (ApolloFindInCommentsGlass.xm
    // drives Apollo's in-thread match pipeline); feeds get the results bridge.
    BOOL comments = NSBIsNativeSearchCommentsVC(vc);
    id<UISearchBarDelegate, UISearchControllerDelegate> bridge = nil;
    if (comments) {
        bridge = ApolloFindInCommentsGlassBridgeForController(vc);
    } else {
        ApolloNativeSearchBridge *feedBridge = objc_getAssociatedObject(vc, kNSBBridgeKey);
        if (!feedBridge) {
            feedBridge = [[ApolloNativeSearchBridge alloc] init];
            feedBridge.feedVC = vc;
            objc_setAssociatedObject(vc, kNSBBridgeKey, feedBridge, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        bridge = feedBridge;
    }

    UISearchController *sc = [[UISearchController alloc] initWithSearchResultsController:nil];
    sc.obscuresBackgroundDuringPresentation = NO; // results render in the feed itself
    // Keep the nav bar (title + buttons) while the search is active — the whole
    // point of this treatment is that activation moves nothing. It also removes
    // the fragile hide/restore dance across result pushes (a hidden nav bar
    // could come back unrestored after an interactive pop).
    sc.hidesNavigationBarDuringPresentation = NO;
    sc.delegate = bridge;
    sc.searchBar.placeholder = comments ? ApolloFindInCommentsGlassPlaceholder() : @"Search";
    sc.searchBar.delegate = bridge;
    UIColor *accent = ApolloThemeAccentColor();
    if (accent) sc.searchBar.tintColor = accent;
    // Hard header style: keep the field clear of the band's edge.
    ApolloHeaderStyleRegisterSearchBar(sc.searchBar);
    objc_setAssociatedObject(sc.searchBar, kNSBNativeBarKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if (@available(iOS 16.0, *)) {
        // iPhone stacks by default; force it on iPad too so the bar keeps the
        // under-the-title placement instead of jumping to the trailing edge.
        if ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad && !NSBIsFindSearch(vc)) {
            navItem.preferredSearchBarPlacement = UINavigationItemSearchBarPlacementStacked;
        }
    }

    NSBUpdateSearchPlacement(vc);

    // Attach laid-out-visible; the scroll-away policy flips it after the first
    // appearance (plain YES here parks the bar off-screen — no large title).
    // Except a thread that opens on a linked comment: the landing scrolls it
    // straight past the post, so the bar was on screen for the push and then
    // vanished a beat after the comment landed, when the policy flipped. Park it
    // instead: the push lays it out scrolled away, it stays that way at the
    // comment, and it comes back like any scrolled-away bar (a pull at the top
    // of the post). viewDidAppear skips the
    // appearance reveal for it, so a short thread that lands at the top rest
    // doesn't push everything down a bar's height once it's on screen.
    // Search Bars set to Hidden parks it too, but as a standing preference:
    // only the linked comment sets kNSBParkedForLandingKey.
    BOOL parkForLanding = comments && objc_getAssociatedObject(vc, kNSBAppearedKey) == nil &&
                          ApolloInboxCommentScrollLandsOnLinkedComment(vc);
    navItem.searchController = sc;
    ApolloPaneApplySearchPlacement(vc);
    navItem.hidesSearchBarWhenScrolling = parkForLanding || NSBSearchBarKeptHidden();
    if (parkForLanding) {
        objc_setAssociatedObject(vc, kNSBParkedForLandingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    NSBManageFeedTable(vc);
    UIScrollView *table = NSBTableForVC(vc);
    // Hard header style: while the bar is pinned like this (here and in the
    // other holds), UIKit draws it inside the band; keep the look it has once
    // the scroll-away policy takes over (ApolloScrollEdgeEffect.xm, #1361).
    ApolloHeaderStyleRegisterScrollAwaySearchBar(sc.searchBar, navItem, table);
    ApolloLog(@"[NativeSearch] attached search controller to %s%s", object_getClassName(vc),
              parkForLanding ? " (scrolled away: opens on a linked comment)" : "");
}

// Hide Apollo's own toolbar (the resting pill inside the feed). Re-asserted
// every layout pass — Apollo can recreate or re-show it across reloads.
static void NSBHideApolloToolbar(UIViewController *vc) {
    ApolloNativeFeedSession *session = NSBSessionForVC(vc);
    UIView *toolbar = (UIView *)ApolloObjectIvar(vc, "upperToolbar");
    if (![toolbar isKindOfClass:[UIView class]]) return;
    if (!toolbar.hidden) {
        // Measure the band ONLY from the live (pre-hide) toolbar — once hidden
        // its layout drifts to junk heights that must not update the band.
        CGFloat h = CGRectGetHeight(toolbar.bounds);
        if (h > 1.0 && h < 100.0) session.toolbarBand = h;
        toolbar.hidden = YES;
    }
}

// Nav-bar bottom (including the search palette, which is part of the bar's
// frame) measured in the table's frame space — the value contentInset.top must
// clear for content to rest below the bar.
static CGFloat NSBNavBottomForTable(UIScrollView *table, UIViewController *vc) {
    UINavigationBar *nav = vc.navigationController.navigationBar;
    if (!nav || !nav.window || !table.window) return 0.0;
    CGFloat navBottomW = CGRectGetMaxY([nav convertRect:nav.bounds toView:nil]);
    CGFloat tableTopW = [table.superview convertPoint:table.frame.origin toView:nil].y;
    return navBottomW - tableTopW;
}

// Navigation can temporarily collapse the search bar, including a deferred
// layout after cancellation. Scope recovery to one visible appearance, and
// restore the geometry and scroll policy together before another frame is drawn.
@interface ApolloNativeSearchRestingState : NSObject
@property (nonatomic) BOOL visible;
@property (nonatomic) NSUInteger generation;
@property (nonatomic) BOOL revealInFlight;
// The reveal is armed only by a PROGRAMMATIC route to the top rest (see
// NSBArmReveal) and consumed by the one attempt it permits; a user gesture
// disarms it. A collapsed palette the user scrolled to is theirs to keep.
@property (nonatomic) BOOL revealArmed;
// Search Bars Hidden (NSBEnsureBarConcealedAtTop): recent tucks, and the
// bounded rechecks while a fold or rotation settles.
@property (nonatomic) NSUInteger concealCount;
@property (nonatomic) CFTimeInterval lastConcealTime;
@property (nonatomic) CFTimeInterval concealRecheckStart;
@property (nonatomic) BOOL concealRecheckPending;
@property (nonatomic) BOOL revealCheckPending;
@property (nonatomic) BOOL revealAfterRefreshPending;
// Notes that outlive an appearance, so NSBInvalidateRestingSearch leaves them
// alone: leftAtTop is written by viewWillDisappear when the feed leaves from
// its top rest and consumed (one-shot) by the next viewWillAppear, which may
// then hold the scroll-away policy off through the transition —
// reappearanceHold — until viewDidAppear releases it (or viewWillDisappear
// does, when the transition into the feed was cancelled).
@property (nonatomic) BOOL leftAtTop;
@property (nonatomic) BOOL reappearanceHold;
// The counterpart note: the list left resting at the collapsed rest with the
// bar scrolled away (the user's doing). Consumed by the next viewWillAppear
// into keepCollapsedOnAppear, which holds for that appearance: no hold, and
// no appearance-driven reveal, so the screen comes back the way it was left.
// Without it a round trip (swipe back to the subreddit list, forward again)
// brought the bar back whenever the list had stopped exactly where the bar
// hid, while a list scrolled a little further came back untouched.
@property (nonatomic) BOOL leftCollapsedAtRest;
@property (nonatomic) BOOL keepCollapsedOnAppear;
// Search Bars Hidden: where the user's own scrolling last left the bar, and
// when they last scrolled (NSBDisarmReveal).
@property (nonatomic) BOOL userOpenedBar;
@property (nonatomic) CFTimeInterval lastUserScrollTime;
// The transition whose viewWillAppear: consumed the notes above. A swipe-back
// out of a thread sends viewWillAppear: TWICE for one appearance:
// ApolloVideoSwipeFix runs only UIKit's half when the swipe begins (so a
// cancelled swipe leaves the thread's video where it is) and replays the whole
// method once the swipe commits, inside the same transition. The replay found
// the notes already spent and cleared keepCollapsedOnAppear, so viewDidAppear
// armed the appearance reveal and a bar the user had scrolled away popped back
// in a beat after the swipe landed (#1243; the back button sends no replay).
// Weak: a finished transition reads as nil and never matches a later one.
@property (nonatomic, weak) id notesTransition;
// The palette's fully expanded height, learned from settled observations (60pt
// on an iPhone). A refresh that ends on a full reload can leave the palette
// parked PART way collapsed with the list resting flush under it — the same
// dead end as a collapsed bar, just shorter — and only a known full height
// tells that state apart from a revealed one.
@property (nonatomic) CGFloat paletteFullHeight;
@property (nonatomic) CGFloat paletteFullWidth;   // the width that height was learned at (a rotation relearns)
// The drag in progress began at the collapsed rest with the bar scrolled away
// (set at pan begin, consumed when the drag ends): a release that is still
// pulled down then opens the bar instead of snapping shut. pullRestOffset is
// the offset the drag started from.
@property (nonatomic) BOOL pullFromCollapsedRest;
@property (nonatomic) CGFloat pullRestOffset;
// The Duo split is moving this page to its other column with the list resting
// at its revealed top (ApolloNativeFeedSearchWillMoveBetweenColumns). One-shot,
// consumed by ApolloNativeFeedSearchFinishColumnMove.
@property (nonatomic) BOOL columnMoveRevealed;
@end
@implementation ApolloNativeSearchRestingState
@end

// MARK: - Overlay return policy
//
// Apollo presents its fullscreen media viewer without sending the covered feed
// viewWillDisappear:, but it does send viewWillAppear:/viewDidAppear: again when
// the viewer is swiped away. `wasVisible` distinguishes that unmatched return
// from a real navigation appearance, whose disappear hook has already cleared
// the flag and recorded leftAtTop / leftCollapsedAtRest. Preserve only the
// exact user-owned collapsed rest; active search, revealed chrome, overscroll,
// and a list that has moved past the rest keep their existing behavior.
static BOOL NSBShouldKeepCollapsedAfterOverlayReturn(BOOL wasVisible,
                                                     BOOL searchActive,
                                                     CGFloat barHeight,
                                                     CGFloat offsetY,
                                                     CGFloat adjustedTop) {
    if (!wasVisible || searchActive || barHeight > 1.0) return NO;
    return fabs(offsetY + adjustedTop) <= 2.0;
}
// MARK: - End overlay return policy

static const void *kNSBRestingStateKey = &kNSBRestingStateKey;

static ApolloNativeSearchRestingState *NSBRestingStateForVC(UIViewController *vc) {
    if (!vc) return nil;
    ApolloNativeSearchRestingState *state = objc_getAssociatedObject(vc, kNSBRestingStateKey);
    if (!state) {
        state = [ApolloNativeSearchRestingState new];
        objc_setAssociatedObject(vc, kNSBRestingStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

static BOOL NSBHasSettledFeedGeometry(UIViewController *vc, UIScrollView *table) {
    if (!vc || !table.window || table.window != vc.viewIfLoaded.window) return NO;
    ApolloNativeSearchRestingState *state = NSBRestingStateForVC(vc);
    UINavigationController *nav = vc.navigationController;
    return state.visible && nav.topViewController == vc && nav.visibleViewController == vc &&
           !ApolloDuoSplitIsResizing() &&
           !nav.transitionCoordinator && !vc.transitionCoordinator;
}

static void NSBInvalidateRestingSearch(UIViewController *vc) {
    ApolloNativeFeedSession *session = NSBSessionForVC(vc);
    ApolloNativeSearchRestingState *state = objc_getAssociatedObject(vc, kNSBRestingStateKey);
    if (!state) return;
    state.visible = NO;
    state.generation++;
    state.revealCheckPending = NO;
    state.revealAfterRefreshPending = NO;
    state.revealArmed = NO;
    BOOL wasRevealing = state.revealInFlight;
    state.revealInFlight = NO;
    // End only our own temporary reveal, before the appearance callback lets
    // UIKit capture the navigation item's policy for the transition.
    if (wasRevealing && !(session.dismissWindow && vc == session.controller)) {
        vc.navigationItem.hidesSearchBarWhenScrolling = YES;
    }
}

// A feed that still holds a query. Its bar is the only way to see, change or
// clear that query, so it stays on screen for as long as the search lasts,
// the way UIKit pins an open one. Opening the results (or a post, or another
// tab) closes the search UI but not the search, and a subreddit's results rest
// with the header scrolled off the top, where the scroll-away policy counts
// the bar as scrolled away: Back from the results showed the results row under
// an empty title, with no field to clear it (#1984).
static BOOL NSBFeedHoldsQuery(UIViewController *vc) {
    if (!NSBIsNativeSearchFeedVC(vc)) return NO;
    UITextField *field = (UITextField *)ApolloObjectIvar(vc, "searchTextField");
    return [field isKindOfClass:[UITextField class]] && field.text.length > 0;
}

static void NSBApplyScrollAwayPolicy(UIViewController *vc, UIScrollView *table) {
    ApolloNativeFeedSession *session = NSBSessionForVC(vc);
    if (!NSBHasSettledFeedGeometry(vc, table)) return;
    UINavigationItem *item = vc.navigationItem;
    ApolloNativeSearchRestingState *state = NSBRestingStateForVC(vc);
    if (item.searchController && !item.hidesSearchBarWhenScrolling &&
        objc_getAssociatedObject(vc, kNSBAppearedKey) != nil &&
        !state.revealInFlight && !state.reappearanceHold && !session.dismissWindow &&
        !(session.typed && NSBFeedHoldsQuery(vc))) {
        // Flushed without animation, like the reveal repair: restored bare,
        // UIKit animated the field's style change and its glass outline
        // flashed for a few frames at the end of every transition the
        // re-appearance hold had covered (measured on a Duo screen recording).
        UIView *navigationView = vc.navigationController.view;
        [UIView performWithoutAnimation:^{
            item.hidesSearchBarWhenScrolling = YES;
            [navigationView layoutIfNeeded];
        }];
    }
}

// Resting at the very top with the palette collapsed is a dead-end state: it
// is reached through pull-to-refresh spring-backs and programmatic snaps (the
// collapse tracking only re-expands on a settling drag), and it leaves the bar
// unreachable without another pull. When the feed settles exactly at its top
// rest with the bar away, expand and re-anchor it in one layout transaction.
// Restore the scroll-away policy before returning to the run loop, so a new
// drag can never cache a non-collapsible search bar.
// MARK: - Who brought the list to the top?
//
// Resting at the top with the palette collapsed means two very different
// things. Reached by the USER — a drag that stops exactly where the bar has
// just scrolled away, or a flick UIKit's own collapse tracking settles there —
// it is the state every scroll-away search bar in iOS rests in, and the bar
// comes back with a pull, the way it does everywhere else. Reached by CODE —
// Apollo's tab-bar scroll-to-top, a jump to the first comment, a refresh that
// ends on a reload, a re-appearance — it is a dead end that nothing but another
// pull can leave, and the reveal below repairs it.
//
// The repair used to fire on every arrival at the rest regardless of who made
// it, which was #1138: stop a drag right where the bar disappears and it
// sprang back open (UIKit's settling animation lands on the rest a beat after
// the finger lifts, with neither isDragging nor isDecelerating set), and a
// list resting a couple of points past the collapsed rest re-opened the bar on
// the next unrelated offset write — collapsing a comment was enough.
//
// So the reveal is now ARMED by the programmatic routes to the top, and only
// by them, and a user gesture on the list disarms it. Each arm permits one
// attempt; the async check consumes it once the list has settled.
static void NSBArmReveal(UIScrollView *table, const char *why) {
    if (!table || objc_getAssociatedObject(table, kNSBFeedTableKey) == nil) return;
    if (NSBSearchBarKeptHidden()) return;   // Search Bars: Hidden until the user pulls
    ApolloNativeSearchRestingState *state = NSBRestingStateForVC(NSBFeedVCForView(table));
    if (!state || state.revealInFlight) return;
    if (!state.revealArmed && NSBTraceEnabled()) {
        ApolloLog(@"[NSBTrace] reveal armed (%s): y=%.1f adjTop=%.1f", why,
                  table.contentOffset.y, table.adjustedContentInset.top);
    }
    state.revealArmed = YES;
}

static void NSBDisarmReveal(UIScrollView *table, const char *why) {
    if (!table || objc_getAssociatedObject(table, kNSBFeedTableKey) == nil) return;
    UIViewController *vc = NSBFeedVCForView(table);
    ApolloNativeSearchRestingState *state = NSBRestingStateForVC(vc);
    if (!state) return;
    // Search Bars Hidden: where the user's scrolling leaves the bar is theirs.
    state.lastUserScrollTime = CACurrentMediaTime();
    state.userOpenedBar = CGRectGetHeight(vc.navigationItem.searchController.searchBar.bounds) > 1.0;
    if (!state.revealArmed) return;
    state.revealArmed = NO;
    if (NSBTraceEnabled()) {
        ApolloLog(@"[NSBTrace] reveal disarmed (%s): y=%.1f adjTop=%.1f", why,
                  table.contentOffset.y, table.adjustedContentInset.top);
    }
}

// The user's finger, or the momentum it left behind, is moving the list:
// UIKit's collapse tracking owns the palette and decides where it settles.
static BOOL NSBUserIsScrolling(UIScrollView *table) {
    return table.isDragging || table.isTracking || table.isDecelerating;
}

// Poll a live refresh out and then re-run the reveal check. Bounded so a stuck
// refresh cannot keep this alive forever.
static void NSBScheduleRevealCheck(UIScrollView *table);
static void NSBRecheckRevealAfterRefresh(UIViewController *vc, UIScrollView *table,
                                        NSUInteger generation, NSUInteger attempt) {
    __weak UIViewController *weakVC = vc;
    __weak UIScrollView *weakTable = table;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIViewController *strongVC = weakVC;
        UIScrollView *sv = weakTable;
        ApolloNativeSearchRestingState *state = NSBRestingStateForVC(strongVC);
        if (!state || state.generation != generation) return;
        if (!NSBHasSettledFeedGeometry(strongVC, sv)) {
            state.revealAfterRefreshPending = NO;
            return;
        }
        UIRefreshControl *rc = [sv respondsToSelector:@selector(refreshControl)]
            ? [(UITableView *)sv refreshControl] : nil;
        if (attempt < 25 && (rc.isRefreshing || sv.isDragging || sv.isTracking)) {
            NSBRecheckRevealAfterRefresh(strongVC, sv, generation, attempt + 1);
            return;
        }
        state.revealAfterRefreshPending = NO;
        // A refresh ending on a full reload can leave the palette parked
        // collapsed (or part way) with the list flush beneath it — the dead
        // end this exists for, reached by code, not by the finger that
        // started the refresh.
        NSBArmReveal(sv, "refresh ended");
        NSBScheduleRevealCheck(sv);
    });
}

// A programmatic scroll (setContentOffset:animated:) reaches the rest only when
// its animation ends, and the last frame's write can be checked while UIKit
// still counts the animation as running. Look again shortly, a bounded number
// of times, rather than spinning on the run loop.
static void NSBRecheckRevealAfterAnimation(UIViewController *vc, UIScrollView *table,
                                          NSUInteger generation, NSUInteger attempt) {
    if (attempt >= 40) return;   // ~2s: an animation that long is not a scroll to the top
    __weak UIViewController *weakVC = vc;
    __weak UIScrollView *weakTable = table;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIViewController *strongVC = weakVC;
        UIScrollView *sv = weakTable;
        ApolloNativeSearchRestingState *state = NSBRestingStateForVC(strongVC);
        if (!sv || !state || state.generation != generation || !state.revealArmed) return;
        if (@available(iOS 17.4, *)) {
            if (sv.isScrollAnimating) {
                NSBRecheckRevealAfterAnimation(strongVC, sv, generation, attempt + 1);
                return;
            }
        }
        NSBScheduleRevealCheck(sv);
    });
}

static void NSBEnsureBarRevealedAtTop(UIViewController *vc, UIScrollView *table) {
    ApolloNativeFeedSession *session = NSBSessionForVC(vc);
    if (ApolloPaneUsesUnifiedChrome(vc.viewIfLoaded)) return;
    if (!NSBHasSettledFeedGeometry(vc, table)) return;
    ApolloNativeSearchRestingState *state = NSBRestingStateForVC(vc);
    if (state.revealInFlight || session.dismissWindow) return;
    if (NSBUserIsScrolling(table)) return;
    UINavigationItem *navItem = vc.navigationItem;
    UISearchController *sc = navItem.searchController;
    if (!sc || sc.active || !navItem.hidesSearchBarWhenScrolling) return;
    // Two-sided, and never during a refresh. iOS 26 hosts the feed's
    // UIRefreshControl inside the navigation bar (the search palette gives the
    // bar the variable height that makes it eligible), so the spinner shares a
    // band with the search bar. A one-sided test let every OVERSCROLLED offset
    // read as "the top rest": pull the feed down and this fired mid-pull,
    // expanded the palette straight over the spinner, and then re-parked the
    // offset out from under the gesture — measured as a pull that refreshes but
    // shows nothing. While refreshing the offset sits exactly at the (grown)
    // rest, so that case needs its own bail rather than a distance test.
    UIRefreshControl *rc = [table respondsToSelector:@selector(refreshControl)]
        ? [(UITableView *)table refreshControl] : nil;
    if (rc.isRefreshing) return;
    if (fabs(table.contentOffset.y + table.adjustedContentInset.top) > 2.0) return; // not at the rest
    // Learn the expanded height from settled states only (the drag / refresh
    // bails above keep a rubber-band-stretched palette out of it), then treat
    // anything short of it as needing the same repair as a collapsed bar. Seen
    // on the comments screen: a pull-to-refresh whose reload re-parks the list
    // leaves the palette at ~32pt of 60 with the content resting flush beneath.
    CGFloat barHeight = CGRectGetHeight(sc.searchBar.bounds);
    CGFloat barWidth = CGRectGetWidth(sc.searchBar.bounds);
    if (fabs(barWidth - state.paletteFullWidth) > 0.5) {   // rotation / split change: relearn
        state.paletteFullWidth = barWidth;
        state.paletteFullHeight = 0.0;
    }
    if (barHeight > state.paletteFullHeight && barHeight < 100.0) state.paletteFullHeight = barHeight;
    BOOL revealed = barHeight > 1.0 &&
                    (state.paletteFullHeight <= 1.0 || barHeight >= state.paletteFullHeight - 1.0);
    if (!state.revealArmed) return;   // the user left it like this (NSBArmReveal)
    // A programmatic scroll still animating has not settled: the arm survives
    // and the check comes back once the animation is over. (UIKit's own
    // palette settle after a drag is a scroll animation too, but a drag has
    // already disarmed the reveal by the time it runs.)
    if (@available(iOS 17.4, *)) {
        if (table.isScrollAnimating) {
            NSBRecheckRevealAfterAnimation(vc, table, state.generation, 0);
            return;
        }
    }
    // One attempt per arm, whether or not it turns out to be needed.
    state.revealArmed = NO;
    if (revealed) return;                                              // already revealed
    if (NSBTraceEnabled()) {
        ApolloLog(@"[NSBTrace] reveal at top rest: y=%.1f adjTop=%.1f bar=%.1f/%.1f",
                  table.contentOffset.y, table.adjustedContentInset.top, barHeight,
                  state.paletteFullHeight);
    }
    state.revealInFlight = YES;
    // A delayed policy restore kept the bar non-collapsible through the next
    // drag; a delayed offset correction exposed the collapsed frame on cancel.
    // Flush UIKit's expanded inset before re-anchoring, then re-enable collapse
    // while the table is still at that expanded top. No timer owns the policy.
    [UIView performWithoutAnimation:^{
        navItem.hidesSearchBarWhenScrolling = NO;
        UIView *navigationView = vc.navigationController.view;
        [navigationView setNeedsLayout];
        [navigationView layoutIfNeeded];
        [table setContentOffset:CGPointMake(table.contentOffset.x, -table.adjustedContentInset.top) animated:NO];
        navItem.hidesSearchBarWhenScrolling = YES;
        [navigationView layoutIfNeeded];
    }];
    state.revealInFlight = NO;
}

// Search Bars Hidden. Wherever the user's own scrolling leaves the bar is
// theirs (userOpenedBar). A bar that opens with nobody scrolling is tucked away
// once its list settles at the top: Apollo's loading inset at launch, which
// UIKit reads as a pull, or a Duo fold or rotation, whose size change can lay
// the bar out open again. Scrolling by the bar's height collapses the palette
// with it.
static void NSBScheduleConcealRecheck(UIViewController *vc, UIScrollView *table);

static void NSBEnsureBarConcealedAtTop(UIViewController *vc, UIScrollView *table) {
    if (!NSBSearchBarKeptHidden()) return;
    ApolloNativeSearchRestingState *state = NSBRestingStateForVC(vc);
    UINavigationItem *navItem = vc.navigationItem;
    UISearchController *sc = navItem.searchController;
    if (!state || !sc || NSBSearchInUse(vc) || ApolloPaneUsesUnifiedChrome(vc.viewIfLoaded)) return;
    CGFloat barHeight = CGRectGetHeight(sc.searchBar.bounds);
    CFTimeInterval now = CACurrentMediaTime();
    // The user's scrolling is still settling (a bounce, the palette's snap).
    if (now - state.lastUserScrollTime < 0.5) {
        state.userOpenedBar = barHeight > 1.0;
        return;
    }
    if (barHeight <= 1.0) {
        // Collapsed at rest: whatever opens it next isn't the user.
        if (NSBHasSettledFeedGeometry(vc, table)) state.userOpenedBar = NO;
        return;
    }
    if (state.userOpenedBar) return;
    BOOL animating = NO;
    if (@available(iOS 17.4, *)) animating = table.isScrollAnimating;
    if (!NSBHasSettledFeedGeometry(vc, table) || animating) {
        NSBScheduleConcealRecheck(vc, table);
        return;
    }
    if (state.revealInFlight || NSBSessionForVC(vc).dismissWindow || NSBUserIsScrolling(table)) return;
    if (!navItem.hidesSearchBarWhenScrolling) return;
    UIRefreshControl *rc = [table respondsToSelector:@selector(refreshControl)]
        ? [(UITableView *)table refreshControl] : nil;
    if (rc.isRefreshing) return;
    CGFloat x = table.contentOffset.x;
    CGFloat restY = table.contentOffset.y;
    if (fabs(restY + table.adjustedContentInset.top) > 2.0) return;
    if (now - state.lastConcealTime > 1.0) state.concealCount = 0;
    if (state.concealCount >= 3) return;   // something keeps reopening it at once: no fight
    // revealInFlight keeps the offset hook from scheduling a check of its own.
    state.revealInFlight = YES;
    __block BOOL collapsed = NO;
    [UIView performWithoutAnimation:^{
        UIView *navigationView = vc.navigationController.view;
        [table setContentOffset:CGPointMake(x, restY + barHeight) animated:NO];
        [navigationView layoutIfNeeded];
        collapsed = CGRectGetHeight(sc.searchBar.bounds) <= 1.0;
        // The collapse shrinks the inset and UIKit shifts the offset by another
        // bar height, so pin the list back to the top. If UIKit kept the bar
        // open, put the list back where it was.
        CGFloat y = collapsed ? -table.adjustedContentInset.top : restY;
        [table setContentOffset:CGPointMake(x, y) animated:NO];
        [navigationView layoutIfNeeded];
    }];
    state.revealInFlight = NO;
    if (!collapsed) {
        ApolloLog(@"[NativeSearch] Search Bars hidden: the bar would not collapse (bar=%.1f)", barHeight);
        return;
    }
    state.concealCount += 1;
    state.lastConcealTime = now;
    ApolloLog(@"[NativeSearch] Search Bars hidden: tucked the bar away (y=%.1f adjTop=%.1f)",
              table.contentOffset.y, table.adjustedContentInset.top);
}

// Nothing promises another offset change once a fold settles, so poll for it.
// A layout still unsettled after 2s is not a fold: stop until the next change.
static void NSBScheduleConcealRecheck(UIViewController *vc, UIScrollView *table) {
    ApolloNativeSearchRestingState *state = NSBRestingStateForVC(vc);
    if (state.concealRecheckPending) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - state.concealRecheckStart > 3.0) state.concealRecheckStart = now;
    else if (now - state.concealRecheckStart > 2.0) return;
    state.concealRecheckPending = YES;
    NSUInteger generation = state.generation;
    __weak UIViewController *weakVC = vc;
    __weak UIScrollView *weakTable = table;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIViewController *strongVC = weakVC;
        UIScrollView *sv = weakTable;
        if (!strongVC) return;
        ApolloNativeSearchRestingState *current = NSBRestingStateForVC(strongVC);
        current.concealRecheckPending = NO;
        if (!sv.window || current.generation != generation) return;
        NSBEnsureBarConcealedAtTop(strongVC, sv);
    });
}

void ApolloNativeFeedSearchWillScrollToTop(UIScrollView *scrollView) {
    if (!ApolloNativeFeedSearchEnabled() || !scrollView) return;
    if (NSBUserIsScrolling(scrollView)) return;
    NSBArmReveal(scrollView, "scroll-to-top jump");
}

void ApolloNativeFeedSearchRestoreCancelledNavigation(UIViewController *vc) {
    if (!ApolloNativeFeedSearchEnabled() || !vc || !NSBIsNativeSearchVC(vc)) return;
    UIScrollView *table = NSBTableForVC(vc);
    if (!NSBHasSettledFeedGeometry(vc, table)) return;
    if (NSBRestingStateForVC(vc).keepCollapsedOnAppear) return;   // left with the bar away: keep it
    // completeTransition: restores the item stack before UIKit's next layout
    // collapses the returned search. Flush that layout and repair in the same
    // transaction, while the presentation still has the pre-cancel geometry.
    [UIView performWithoutAnimation:^{
        UIView *navigationView = vc.navigationController.view;
        [navigationView setNeedsLayout];
        [navigationView layoutIfNeeded];
        NSBArmReveal(table, "cancelled navigation");
        NSBEnsureBarRevealedAtTop(vc, table);
    }];
}

// The Duo split moves the feed page between its columns whenever a thread
// opens or closes beside it. UIKit lays the moved page out with the palette
// collapsed (the scroll-away policy has no say in it) and sends only
// viewDidAppear:, so the appearance reveal, a turn later, drew the feed bar-less
// for a frame and then shoved it down a bar's height. Note the revealed top
// here; ApolloNativeFeedSearchFinishColumnMove repairs it before it is drawn.
void ApolloNativeFeedSearchWillMoveBetweenColumns(UIViewController *vc) {
    if (!ApolloNativeFeedSearchEnabled() || !vc || !NSBIsNativeSearchVC(vc)) return;
    UIScrollView *table = NSBTableForVC(vc);
    BOOL atRest = table && fabs(table.contentOffset.y + table.adjustedContentInset.top) <= 2.0;
    BOOL revealed = CGRectGetHeight(vc.navigationItem.searchController.searchBar.bounds) > 1.0;
    NSBRestingStateForVC(vc).columnMoveRevealed = atRest && revealed;
    if (NSBTraceEnabled()) {
        ApolloLog(@"[DuoColumnMove] will move: y=%.1f adjTop=%.1f revealed=%d -> noted=%d",
                  table.contentOffset.y, table.adjustedContentInset.top, (int)revealed, (int)(atRest && revealed));
    }
}

// The move has been laid out: UIKit has collapsed the palette by now. Repair
// it in this transaction, before the split captures the geometry its slide
// animates to (or before viewDidAppear: returns, when the split didn't call).
// The appearance may have begun (viewWillAppear: drops `visible`), so this
// checks the moved list directly rather than through the settled-geometry gate.
void ApolloNativeFeedSearchFinishColumnMove(UIViewController *vc) {
    if (!ApolloNativeFeedSearchEnabled() || !vc || !NSBIsNativeSearchVC(vc)) return;
    ApolloNativeSearchRestingState *state = NSBRestingStateForVC(vc);
    if (!state.columnMoveRevealed) return;
    state.columnMoveRevealed = NO;
    if (NSBSearchBarKeptHidden() && !state.userOpenedBar) return;
    UIScrollView *table = NSBTableForVC(vc);
    UINavigationItem *navItem = vc.navigationItem;
    UISearchController *sc = navItem.searchController;
    UIView *navigationView = vc.navigationController.view;
    if (!table.window || !navigationView || !sc || sc.active || NSBUserIsScrolling(table)) return;
    [UIView performWithoutAnimation:^{
        [navigationView setNeedsLayout];
        [navigationView layoutIfNeeded];
    }];
    CGFloat barHeight = CGRectGetHeight(sc.searchBar.bounds);
    BOOL atRest = fabs(table.contentOffset.y + table.adjustedContentInset.top) <= 2.0;
    if (NSBTraceEnabled()) {
        ApolloLog(@"[DuoColumnMove] finish: y=%.1f adjTop=%.1f bar=%.1f hides=%d",
                  table.contentOffset.y, table.adjustedContentInset.top, barHeight,
                  (int)navItem.hidesSearchBarWhenScrolling);
    }
    if (!atRest || barHeight > 1.0 || !navItem.hidesSearchBarWhenScrolling) return;
    // NSBEnsureBarRevealedAtTop's repair; revealInFlight keeps the offset
    // hook from scheduling a check of its own.
    state.revealInFlight = YES;
    [UIView performWithoutAnimation:^{
        navItem.hidesSearchBarWhenScrolling = NO;
        [navigationView setNeedsLayout];
        [navigationView layoutIfNeeded];
        [table setContentOffset:CGPointMake(table.contentOffset.x, -table.adjustedContentInset.top) animated:NO];
        navItem.hidesSearchBarWhenScrolling = YES;
        [navigationView layoutIfNeeded];
    }];
    state.revealInFlight = NO;
    if (NSBTraceEnabled()) {
        ApolloLog(@"[DuoColumnMove] repaired: y=%.1f adjTop=%.1f bar=%.1f", table.contentOffset.y,
                  table.adjustedContentInset.top, CGRectGetHeight(sc.searchBar.bounds));
    }
}

// The reveal above only ever ran from the controller's layout pass, and a
// programmatic scroll — the tab-bar scroll-to-top, a pull-to-refresh settling —
// does not trigger one, so the bar stayed collapsed at the top until the user
// pulled it down by hand. The feed's own geometry setters DO run on those
// paths, so ask from there as well, coalesced to one check per runloop turn.
static void NSBScheduleRevealCheck(UIScrollView *table) {
    // Off screen there is no bar to reveal: a closed thread's table can still
    // receive Texture updates after its screen has gone.
    if (!table.window) return;
    if (ApolloPaneUsesUnifiedChrome(table)) return;
    if (objc_getAssociatedObject(table, kNSBFeedTableKey) == nil) return;
    UIViewController *vc = NSBFeedVCForView(table);
    ApolloNativeSearchRestingState *state = NSBRestingStateForVC(vc);
    if (!state.visible || state.revealCheckPending || state.revealInFlight) return;
    // The user has the list: wherever their gesture leaves the palette is
    // where it stays (NSBArmReveal). A live drag reveals on its own anyway.
    if (NSBUserIsScrolling(table)) {
        NSBDisarmReveal(table, "user scrolling");
        return;
    }
    NSUInteger generation = state.generation;
    // A refresh in flight holds the feed above its rest and owns the band the
    // palette would expand into, so the reveal has to wait it out — but it must
    // still happen afterwards, or a pull-to-refresh leaves the bar collapsed
    // (the very thing 63765ad fixed). Come back and look again.
    if ([table respondsToSelector:@selector(refreshControl)] &&
        [(UITableView *)table refreshControl].isRefreshing) {
        if (!state.revealAfterRefreshPending) {
            state.revealAfterRefreshPending = YES;
            NSBRecheckRevealAfterRefresh(vc, table, generation, 0);
        }
        return;
    }
    state.revealCheckPending = YES;
    __weak UIViewController *weakVC = vc;
    __weak UIScrollView *weakTable = table;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *strongVC = weakVC;
        ApolloNativeSearchRestingState *currentState = NSBRestingStateForVC(strongVC);
        if (!currentState || currentState.generation != generation) return;
        currentState.revealCheckPending = NO;
        UIScrollView *sv = weakTable;
        if (!sv) return;
        if (NSBUserIsScrolling(sv)) {
            NSBDisarmReveal(sv, "user scrolling at check");
            return;
        }
        NSBApplyScrollAwayPolicy(strongVC, sv);
        NSBEnsureBarRevealedAtTop(strongVC, sv);
        NSBEnsureBarConcealedAtTop(strongVC, sv);
    });
}

// Leaving a managed screen (feed or comments): note whether it left resting
// at its top for the re-appearance hold, restore the policy after a cancelled
// transition, and deactivate the search UI for the push. Shared by the base
// hook (feeds) and the CommentsViewController hook (comments).
static void NSBViewWillDisappear(UIViewController *vc) {
    if (NSBIsNativeSearchCommentsVC(vc)) ApolloFindInCommentsGlassViewWillDisappear(vc);
    else {
        ApolloNativeFeedSession *session = NSBSessionForVC(vc);
        session.transitioning = YES;
        if (NSBSessionForView(session.navigationBar) == session) NSBMarkSessionView(session.navigationBar, nil);
        ++session.dismissGeneration;
        ++session.clearGeneration;
        session.dismissWindow = NO;
        session.awaitingScroll = NO;
        session.dismissScrolling = NO;
        session.guardRefreshControl = NO;
        session.tween.completion = nil;
        NSBFinishScrollBack(session);
        session.tween = nil;
    }
    // Remember whether the list is leaving from its top rest; a re-appearance
    // uses it to lay the bar out revealed for the transition (viewWillAppear).
    // Measured live here, before the deactivation below can move the palette:
    // once the view is off-screen its safe area — and so the adjusted inset
    // the rest is measured against — is no longer trustworthy. Feeds and the
    // comments screen alike.
    // "At the top" is the REVEALED top: resting at the collapsed rest with the
    // bar scrolled away is the user's arrangement and is noted separately so
    // the re-appearance keeps it (leftCollapsedAtRest).
    ApolloNativeSearchRestingState *leavingState = NSBRestingStateForVC(vc);
    UIScrollView *leavingTable = NSBTableForVC(vc);
    BOOL leavingAtRest = leavingTable &&
        leavingTable.contentOffset.y <= -leavingTable.adjustedContentInset.top + 2.0;
    BOOL leavingRevealed = CGRectGetHeight([vc navigationItem].searchController.searchBar.bounds) > 1.0;
    leavingState.leftAtTop = leavingAtRest && leavingRevealed;
    leavingState.leftCollapsedAtRest = leavingAtRest && !leavingRevealed;
    // Fresh notes: the next viewWillAppear: is a new appearance even if it
    // arrives inside the transition this one ran in (a cancelled pop).
    leavingState.notesTransition = nil;
    // A push into a linked-comment thread that never finished appearing (a
    // cancelled forward swipe) leaves the park note unspent; it was for that
    // first appearance only.
    objc_setAssociatedObject(vc, kNSBParkedForLandingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (NSBTraceEnabled()) {
        ApolloLog(@"[NSBTrace] leaving: y=%.1f adjTop=%.1f bar=%.1f -> leftAtTop=%d leftCollapsedAtRest=%d",
                  leavingTable.contentOffset.y, leavingTable.adjustedContentInset.top,
                  CGRectGetHeight([vc navigationItem].searchController.searchBar.bounds),
                  (int)leavingState.leftAtTop, (int)leavingState.leftCollapsedAtRest);
    }
    if (leavingState.reappearanceHold) {
        // Still held here means viewDidAppear never ran (a cancelled
        // interactive pop or forward swipe into this screen): put the scroll-away
        // policy back so the next re-appearance can take the hold again
        // instead of the next transition running with the policy stuck off.
        leavingState.reappearanceHold = NO;
        [vc navigationItem].hidesSearchBarWhenScrolling = YES;
        ApolloLog(@"[NativeSearch] transition into the list cancelled with the hold still set: scroll-away policy restored");
    }
    // Leaving the feed (e.g. opening a result) with the search UI presented:
    // deactivate it cleanly. Keeping it active across a push leaves UIKit's
    // presentation half-restored after the pop (missing nav bar, collapsed
    // inset). Apollo's query/results live on the VC, not on the controller, so
    // nothing is lost — viewWillAppear re-syncs the bar text on return.
    UISearchController *sc = [vc navigationItem].searchController;
    if (!sc.active) return;
    // Not during a swipe: deactivating here animates UIKit's dismissal inside
    // the interactive transition, and letting go plays it back in reverse, so
    // the bar stays laid out as searching (narrow field, cancel button, no
    // title) for an inactive controller. UIKit already ends it without
    // animation as a pop starts and the item leaves the bar
    // (-[UINavigationBar _setItems:transition:reset:]). Apollo's forward swipe
    // is a push, which keeps the item on the stack, so end it the same way
    // once that swipe goes ahead.
    id<UIViewControllerTransitionCoordinator> coordinator = vc.transitionCoordinator;
    if (coordinator.isInteractive) {
        [coordinator notifyWhenInteractionChangesUsingBlock:^(id<UIViewControllerTransitionCoordinatorContext> context) {
            if (context.isCancelled || !sc.active) return;
            [UIView performWithoutAnimation:^{ sc.active = NO; }];
        }];
        return;
    }
    sc.active = NO;
}

%hook _TtC6Apollo21ASTableViewController

- (void)viewWillAppear:(BOOL)animated {
    ApolloNativeFeedSession *session = (ApolloNativeFeedSearchEnabled() && NSBIsNativeSearchFeedVC((id)self))
        ? NSBSessionForVC((UIViewController *)self) : nil;
    // A fullscreen media viewer covers the feed without a matching
    // viewWillDisappear:, then re-enters here when it is swiped away. Capture
    // the still-live resting geometry before invalidation clears `visible`, so
    // viewDidAppear does not mistake the return for a programmatic trip to the
    // top and reveal a bar the user had scrolled away.
    BOOL keepCollapsedAfterOverlayReturn = NO;
    if (ApolloNativeFeedSearchEnabled() && NSBIsNativeSearchVC((id)self)) {
        UIViewController *controller = (UIViewController *)self;
        ApolloNativeSearchRestingState *state = NSBRestingStateForVC(controller);
        UISearchController *searchController = controller.navigationItem.searchController;
        UIScrollView *table = NSBTableForVC(controller);
        keepCollapsedAfterOverlayReturn = searchController && table &&
            NSBShouldKeepCollapsedAfterOverlayReturn(state.visible,
                                                     searchController.active,
                                                     CGRectGetHeight(searchController.searchBar.bounds),
                                                     table.contentOffset.y,
                                                     table.adjustedContentInset.top);
    }
    if (ApolloNativeFeedSearchEnabled()) NSBInvalidateRestingSearch((UIViewController *)self);
    %orig;
    if (!ApolloNativeFeedSearchEnabled() || !NSBIsNativeSearchVC(self)) return;
    session.navigationBar = [(UIViewController *)self navigationController].navigationBar;
    NSBMarkSessionView(session.navigationBar, session);
    // A Find search a push deactivated with nothing typed ends here, before
    // the transition lays the bar out.
    ApolloNativeFeedSearchEndIdleFindSearch((UIViewController *)self);
    NSBAttachNativeSearch((UIViewController *)self);
    NSBHideApolloToolbar((UIViewController *)self);
    UINavigationItem *navItem = [(UIViewController *)self navigationItem];

    // Re-appearance of a feed that was resting at its top when it left: the
    // forward swipe re-pushing Home from the subreddit list, a pop back to
    // it, a tab return. The scroll-away policy has been on since the first
    // appearance, and with no large title UIKit lays a scroll-away bar out
    // COLLAPSED for the transition, so the feed slid in bar-less and the
    // top-rest reveal (NSBEnsureBarRevealedAtTop) only expanded the palette
    // once it had landed — the whole feed shoving down a bar's height a beat
    // late (measured on the forward swipe from Subreddits to Home; a fresh
    // feed never did this because it attaches with the policy off). Give the
    // re-appearance the first appearance's treatment: policy off for the
    // transition so the bar is on screen from the first frame, put back by
    // the policy application once viewDidAppear has released the hold
    // (NSBApplyScrollAwayPolicy stands down for it, and nothing applies the
    // policy before the appearance is recorded anyway). Never while a search
    // is active (its palette is UIKit's to run) or inside a dismiss window
    // (which pins the policy on its own schedule).
    // The note is one-shot: written by viewWillDisappear for the very next
    // appearance and consumed here whether or not the hold engages. Apollo's
    // media viewer returns to the feed through viewWillAppear without having
    // sent viewWillDisappear when it opened, so a note left over from the last
    // navigation trip would otherwise engage the hold on a feed the user has
    // since scrolled: UIKit lays the pinned bar out over the scrolled feed for
    // the dismissal and the policy application collapses it straight back —
    // the bar that flashed on closing an image after a subreddit-list round trip.
    ApolloNativeSearchRestingState *reappearState = NSBRestingStateForVC((UIViewController *)self);
    // A second viewWillAppear: inside the same transition replays this
    // appearance (see notesTransition): the first call already consumed the
    // notes and took the hold, so the replay leaves both as it set them.
    id<UIViewControllerTransitionCoordinator> appearingTransition =
        [(UIViewController *)self transitionCoordinator];
    BOOL replayedAppearance = appearingTransition != nil &&
                              appearingTransition == reappearState.notesTransition;
    reappearState.notesTransition = appearingTransition;
    BOOL leftAtTop = NO;
    if (replayedAppearance) {
        ApolloLog(@"[NativeSearch] viewWillAppear: replayed in the same transition: keeping this appearance's notes (keepCollapsed=%d hold=%d)",
                  (int)reappearState.keepCollapsedOnAppear, (int)reappearState.reappearanceHold);
    } else {
        leftAtTop = reappearState.leftAtTop;
        reappearState.leftAtTop = NO;
        // One-shot as well: a list that left with the bar scrolled away comes
        // back that way (viewDidAppear skips the appearance reveal for this
        // appearance).
        BOOL recordedCollapsedDeparture = reappearState.leftCollapsedAtRest;
        reappearState.keepCollapsedOnAppear = recordedCollapsedDeparture ||
                                               keepCollapsedAfterOverlayReturn;
        reappearState.leftCollapsedAtRest = NO;
        if (reappearState.keepCollapsedOnAppear && NSBTraceEnabled()) {
            ApolloLog(@"[NSBTrace] re-appearance: collapsed rest preserved (recorded departure=%d overlay return=%d)",
                      (int)recordedCollapsedDeparture,
                      (int)keepCollapsedAfterOverlayReturn);
        }
    }
    // A feed that comes back to a live query takes the hold wherever it was
    // scrolled, and in Search Bars: Hidden too (the user opened that bar to
    // search). NSBApplyScrollAwayPolicy then leaves the policy off until the
    // query is gone.
    UISearchController *reappearSC = navItem.searchController;
    BOOL liveQuery = NSBFeedHoldsQuery((UIViewController *)self);
    if (reappearSC && !reappearSC.active && navItem.hidesSearchBarWhenScrolling &&
        !session.dismissWindow &&
        (liveQuery || (leftAtTop && (!NSBSearchBarKeptHidden() || reappearState.userOpenedBar)))) {
        navItem.hidesSearchBarWhenScrolling = NO;
        reappearState.reappearanceHold = YES;
        ApolloLog(@"[NativeSearch] re-appearance %s: holding the bar revealed through the transition",
                  liveQuery ? "with a live query" : "at top rest");
    }
    // (The comments screen takes the same hold: popping back to a thread that
    // left resting at its top would otherwise slide in bar-less the same way.)

    if (NSBIsNativeSearchCommentsVC(self)) {
        // The comments query lives on Apollo's field too; its bar text and
        // match navigator come back with the screen.
        ApolloFindInCommentsGlassViewWillAppear((UIViewController *)self);
        return;
    }

    // Returning to a live search (e.g. back from an opened result): keep the
    // native bar's text in step with Apollo's field so the query stays visible.
    UISearchBar *bar = navItem.searchController.searchBar;
    UITextField *field = (UITextField *)ApolloObjectIvar(self, "searchTextField");
    if ([field isKindOfClass:[UITextField class]] && field.text.length > 0) {
        if (![bar.text isEqualToString:field.text]) bar.text = field.text;
        // Returning to a live query: Apollo's restore re-applies its
        // search-active layout (nav-bar transform/alpha hide) straight from
        // isSearching — no focus involved — so arm the whole session (including
        // its controller-owned typed state)
        // before it runs.
        session.controller = (UIViewController *)self;
        session.table = NSBTableForVC((UIViewController *)self);
        session.navigationBar = [(UIViewController *)self navigationController].navigationBar;
        NSBMarkSessionView(session.navigationBar, session);
        session.typed = YES;
    }
}

- (void)viewDidAppear:(BOOL)animated {
    ApolloNativeFeedSession *session = (ApolloNativeFeedSearchEnabled() && NSBIsNativeSearchFeedVC((id)self))
        ? NSBSessionForVC((UIViewController *)self) : nil;
    %orig;
    if (!ApolloNativeFeedSearchEnabled() || !NSBIsNativeSearchVC(self)) return;
    if (NSBIsNativeSearchCommentsVC(self)) ApolloFindInCommentsGlassViewDidAppear((UIViewController *)self);
    else session.transitioning = NO;
    // Record the appearance before anything can bail: the scroll-away policy is
    // applied from the layout pass too (see below), and on the paths where the
    // search controller is attached late this is the only thing that tells that
    // pass the first appearance is behind us.
    objc_setAssociatedObject(self, kNSBAppearedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloNativeSearchRestingState *appearedState = NSBRestingStateForVC((UIViewController *)self);
    appearedState.visible = YES;
    // The transition is over: release the re-appearance hold (viewWillAppear)
    // so the policy application scheduled below puts scroll-away back on.
    appearedState.reappearanceHold = NO;
    // ...and the appearance a replayed viewWillAppear: could belong to.
    appearedState.notesTransition = nil;
    UINavigationItem *navItem = [(UIViewController *)self navigationItem];
    if (!navItem.searchController) return;
    // Cancellation sends didAppear from inside completeTransition:, before
    // UIKit finishes restoring the palette. Read its geometry next turn.
    UIScrollView *appearedTable = NSBTableForVC((UIViewController *)self);
    // A bar parked for a linked comment (NSBAttachNativeSearch) stays away on
    // its first appearance, the same as one the user left scrolled away.
    BOOL parkedForLanding = objc_getAssociatedObject(self, kNSBParkedForLandingKey) != nil;
    objc_setAssociatedObject(self, kNSBParkedForLandingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!appearedState.keepCollapsedOnAppear && !parkedForLanding) NSBArmReveal(appearedTable, "appeared");
    // A Duo column move the split did not finish repairs here
    // (ApolloNativeFeedSearchFinishColumnMove).
    ApolloNativeFeedSearchFinishColumnMove((UIViewController *)self);
    NSBScheduleRevealCheck(appearedTable);
    // Safety net for the return-to-live-query path: if Apollo's search-active
    // layout hid the nav bar before the guard armed, put it back.
    UINavigationBar *nav = [(UIViewController *)self navigationController].navigationBar;
    if (session.typed && nav && nav == session.navigationBar) {
        if (nav.transform.ty < -1.0) nav.transform = CGAffineTransformIdentity;
        if (nav.alpha < 1.0) nav.alpha = 1.0;
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    if (ApolloNativeFeedSearchEnabled()) NSBInvalidateRestingSearch((UIViewController *)self);
    %orig;
    if (!ApolloNativeFeedSearchEnabled() || !NSBIsNativeSearchVC(self)) return;
    // The comments screen and the feed are handled by their own hooks below:
    // they inherit this method, and an inherited method reached through other
    // modules' subclass hooks does not reliably arrive here.
    if (NSBIsNativeSearchCommentsVC(self)) return;
    if (ApolloClassPostsViewController && [self isKindOfClass:ApolloClassPostsViewController]) return;
    NSBViewWillDisappear((UIViewController *)self);
}

- (void)viewDidLayoutSubviews {
    ApolloNativeFeedSession *session = (ApolloNativeFeedSearchEnabled() && NSBIsNativeSearchVC((id)self))
        ? NSBSessionForVC((UIViewController *)self) : nil;
    %orig;
    if (!ApolloNativeFeedSearchEnabled() || !NSBIsNativeSearchVC(self)) return;
    // Native toolbar ivars can arrive after willAppear. Coalesce late setup
    // outside UIKit's layout callback; never change layout inputs recursively.
    if (session.chromeUpdatePending) return;
    session.chromeUpdatePending = YES;
    __weak UIViewController *weakVC = (UIViewController *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        session.chromeUpdatePending = NO;
        UIViewController *vc = weakVC;
        if (!vc.viewIfLoaded.window) return;
        NSBAttachNativeSearch(vc);
        NSBHideApolloToolbar(vc);
        UIScrollView *table = NSBTableForVC(vc);
        if (table) NSBSetHeaderHidden(table, NSBHeaderHiddenAt(table, table.contentOffset.y));
        NSBScheduleRevealCheck(table);
    });
}

%end

// MARK: - Comment jump lookup (#1092 / #1093)
//
// Apollo 1.15.11's current-comment helper (0x10070ec10) probes its table at
// (0, bounds.origin.y + contentInset.top + 1). Both the tap handler
// (0x100726594) and long-press handler (0x10070f1b0) call it synchronously.
// Native search moves the chrome into adjustedContentInset, so that probe
// lands ABOVE the visible parent and repeatedly selects the same destination.
// Correct only that probe, keeping Apollo's tree traversal and animation.
// Never alter the table's actual insets or offset to influence the lookup.
// Thread-local, save/restored scope prevents unrelated tables, nested actions,
// and Texture background work from inheriting the correction.
static __thread void *sNSBCommentJumpTable;

static void *NSBCommentJumpTableForController(UIViewController *vc) {
    if (!NSThread.isMainThread || !ApolloNativeFeedSearchEnabled() ||
        !NSBIsNativeSearchCommentsVC(vc)) return NULL;
    UIScrollView *table = NSBTableForVC(vc);
    if (!table || objc_getAssociatedObject(table, kNSBFeedTableKey) == nil) return NULL;
    return (__bridge void *)table;
}

// MARK: - Comment jump handlers
%hook _TtC6Apollo22CommentsViewController

- (void)commentJumpButtonTappedWithSender:(id)sender {
    void *previous = sNSBCommentJumpTable;
    sNSBCommentJumpTable = NSBCommentJumpTableForController((UIViewController *)self);
    @try {
        %orig(sender);
    } @finally {
        sNSBCommentJumpTable = previous;
    }
}

- (void)commentJumpButtonLongPressedWithSender:(id)sender {
    void *previous = sNSBCommentJumpTable;
    sNSBCommentJumpTable = NSBCommentJumpTableForController((UIViewController *)self);
    @try {
        %orig(sender);
    } @finally {
        sNSBCommentJumpTable = previous;
    }
}

%end

// MARK: - Comment jump probe
%hook ASTableView

- (NSIndexPath *)indexPathForRowAtPoint:(CGPoint)point {
    if (sNSBCommentJumpTable == (__bridge void *)self) {
        UIScrollView *table = (UIScrollView *)self;
        CGFloat nativeY = table.bounds.origin.y + table.contentInset.top + 1.0;
        if (point.x == 0.0 && fabs(point.y - nativeY) < 0.01) {
            CGFloat correctedY = table.bounds.origin.y + table.adjustedContentInset.top + 1.0;
            // Consume the probe before entering UIKit/Texture: any reentrant
            // geometry lookup must see the real point it was passed.
            sNSBCommentJumpTable = NULL;
            if (NSBTraceEnabled()) {
                ApolloLog(@"[NativeSearch] comment jump probe %.1f -> %.1f", point.y, correctedY);
            }
            point.y = correctedY;
        }
    }
    return %orig(point);
}

%end
// MARK: - End comment jump lookup

// CommentsViewController does not implement viewWillDisappear: itself and
// other modules hook it on the subclass. With the runtime's own dispatch a
// subclass hook of an inherited method captures the superclass IMP at install
// time, so the base-class hook above is skipped for it (seen on the sim: the
// leave-at-top note was never written for a thread). Hook the subclass
// directly; the base hook stands down for comments so this runs once.
%hook _TtC6Apollo22CommentsViewController

- (void)viewWillDisappear:(BOOL)animated {
    if (ApolloNativeFeedSearchEnabled()) NSBInvalidateRestingSearch((UIViewController *)self);
    %orig;
    if (!ApolloNativeFeedSearchEnabled() || !NSBIsNativeSearchCommentsVC((UIViewController *)self)) return;
    NSBViewWillDisappear((UIViewController *)self);
}

%end

// The feed has the same shape: PostsViewController inherits viewWillDisappear:
// and ApolloSubredditHeaders hooks it on the subclass, so the base hook never
// wrote the feed's leave-at-top note either. Every return to a feed resting at
// its top (Back, a forward swipe, a Duo feed link) then laid the page out with
// the bar collapsed and the appearance reveal shoved it down a turn later.
%hook _TtC6Apollo19PostsViewController

- (void)viewWillDisappear:(BOOL)animated {
    if (ApolloNativeFeedSearchEnabled()) NSBInvalidateRestingSearch((UIViewController *)self);
    %orig;
    if (!ApolloNativeFeedSearchEnabled() || !NSBIsNativeSearchVC((UIViewController *)self)) return;
    NSBViewWillDisappear((UIViewController *)self);
}

%end

// MARK: - Apollo's field must never take focus
//
// Apollo re-focuses its own field when restoring a search on return-to-feed
// (becomeFirstResponder -> textFieldShouldBeginEditing reparents the toolbar +
// the didBeginEditing block runs the takeover). With the native bar installed
// that whole path must stay dark — the field is a hidden model object only.
//
// On the comments screen the request is also Apollo's way INTO a search: the
// ••• menu's Find in Comments row focuses this field. The native bar takes
// that request instead (ApolloFindInCommentsGlass.xm).
%hook _TtC6Apollo24ApolloSearchBarTextField

- (BOOL)becomeFirstResponder {
    if (ApolloNativeFeedSearchEnabled()) {
        UIViewController *vc = NSBFeedVCForView((UIView *)self);
        // Search Bars Off: the ••• menu's Find in Comments gets a Find search.
        // Apollo restoring a search of its own (isSearching) is not a way in.
        if (vc && !ApolloReadBoolIvar(vc, "isSearching", NO)) ApolloNativeFeedSearchAttachFindSearch(vc);
        if (vc && NSBIsNativeSearchVC(vc) && vc.navigationItem.searchController != nil) {
            if (NSBIsNativeSearchCommentsVC(vc)) ApolloFindInCommentsGlassApolloFieldFocusRequested(vc);
            // A Find search the bar could not open comes off again.
            ApolloNativeFeedSearchEndIdleFindSearch(vc);
            return NO;
        }
    }
    return %orig;
}

%end

// MARK: - Find search: start and end

BOOL ApolloNativeFeedSearchAttachFindSearch(UIViewController *vc) {
    if (!vc || !ApolloNativeFeedSearchEnabled() || !NSBIsNativeSearchCommentsVC(vc)) return NO;
    UINavigationItem *navItem = vc.navigationItem;
    if (navItem.searchController) return YES;
    if (!NSBSearchBarTurnedOff()) return NO;
    objc_setAssociatedObject(vc, kNSBFindSearchKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // Saved before the attach writes anything to the item.
    NSBApplyFindSearchPlacement(navItem);
    NSBAttachNativeSearch(vc);
    // The bar can only take focus once it is laid out.
    [vc.navigationController.view layoutIfNeeded];
    ApolloLog(@"[NativeSearch] Search Bars off: attached a Find search to %s", object_getClassName(vc));
    return navItem.searchController != nil;
}

void ApolloNativeFeedSearchEndIdleFindSearch(UIViewController *vc) {
    if (!NSBIsFindSearch(vc) || NSBSearchInUse(vc)) return;
    objc_setAssociatedObject(vc, kNSBFindSearchKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UINavigationItem *navItem = vc.navigationItem;
    if (objc_getAssociatedObject(navItem.searchController.searchBar, kNSBNativeBarKey)) navItem.searchController = nil;
    NSBRestoreFindSearchPlacement(navItem);
    ApolloLog(@"[NativeSearch] Find search ended: detached it from %s", object_getClassName(vc));
    // Search Bars changed during the search: put the screen's own bar back.
    NSBAttachNativeSearch(vc);
}

// MARK: - Feed geometry
//
// Inset: UIKit owns the top through the safe area (see "Continuous collapse"
// above), so Apollo's absolute writes are relativized on the way in and
// adjustedContentInset.top carries the real resting chrome height. Nothing
// here has to chase the palette any more — it tracks expand, collapse and
// overscroll stretch for free, which is the whole point of the arrangement.
//
// Offset: while a query is live, clamp Apollo's programmatic re-parks so the
// results stay put (and, with a full subreddit header, hold the chrome scrolled
// off the top). Released the instant the user drags; re-armed at the top.
// bounds.origin IS contentOffset and Texture re-parks through setBounds: too —
// both setters carry the pin or it doesn't hold (#534's key lesson).
%hook ASTableView

%new
- (void)apollo_nativeSearchPanBegan:(UIPanGestureRecognizer *)pan {
    if (pan.state != UIGestureRecognizerStateBegan || !ApolloNativeFeedSearchEnabled()) return;
    UIScrollView *table = (UIScrollView *)self;
    // The finger is down: whatever the palette does from here is the user's.
    NSBDisarmReveal(table, "pan began");
    // Note a drag that starts at the collapsed rest with the bar away, for the
    // release retarget below (NSBPaletteSnap).
    UIViewController *vc = NSBFeedVCForView((UIView *)self);
    ApolloNativeSearchRestingState *state = vc ? NSBRestingStateForVC(vc) : nil;
    if (state) {
        UINavigationItem *navItem = vc.navigationItem;
        UISearchController *sc = navItem.searchController;
        BOOL atRest = fabs(table.contentOffset.y + table.adjustedContentInset.top) < 2.0;
        BOOL barAway = CGRectGetHeight(sc.searchBar.bounds) <= 1.0;
        state.pullFromCollapsedRest = sc && !sc.active && navItem.hidesSearchBarWhenScrolling && atRest && barAway;
        state.pullRestOffset = table.contentOffset.y;
        if (NSBTraceEnabled() && state.pullFromCollapsedRest) {
            ApolloLog(@"[NSBTrace] drag began at the collapsed rest: y=%.1f", table.contentOffset.y);
        }
    }
    if (@available(iOS 17.4, *)) {
        if (table.isScrollAnimating) {
            // UIKit's search-palette settling animation can outlive the old
            // drag and keep re-parking the table during the next one. Cancel
            // that animation when the new gesture takes ownership.
            [table setContentOffset:table.contentOffset animated:NO];
            ApolloLog(@"[NativeSearch] interrupted settling animation on new drag (remaining=%d)", table.isScrollAnimating);
        }
    }
}

- (void)setContentInset:(UIEdgeInsets)inset {
    if (ApolloNativeFeedSearchEnabled() &&
        objc_getAssociatedObject(self, kNSBFeedTableKey) != nil) {
        UIScrollView *sv = (UIScrollView *)self;
        UIEdgeInsets was = inset;
        NSBRelativizeInset(sv, &inset);
        if (NSBTraceEnabled()) {
            UIViewController *vc = NSBFeedVCForView((UIView *)self);
            ApolloLog(@"[NSBTrace] inset in=(%.1f,%.1f) out=(%.1f,%.1f) safe=(%.1f,%.1f) "
                       "navBottom=%.1f adjTop=%.1f offY=%.1f bar=%.1f",
                      was.top, was.bottom, inset.top, inset.bottom,
                      sv.safeAreaInsets.top, sv.safeAreaInsets.bottom,
                      vc ? NSBNavBottomForTable(sv, vc) : 0.0, sv.adjustedContentInset.top,
                      sv.contentOffset.y,
                      CGRectGetHeight(vc.navigationItem.searchController.searchBar.bounds));
        }
    }
    %orig(inset);
}

// Apollo re-asserts Never on its own layout passes; hold Automatic for the
// tables we manage or the coupling would be lost the first time it does.
- (void)setContentInsetAdjustmentBehavior:(UIScrollViewContentInsetAdjustmentBehavior)behavior {
    if (ApolloNativeFeedSearchEnabled() &&
        objc_getAssociatedObject(self, kNSBFeedTableKey) != nil) {
        behavior = UIScrollViewContentInsetAdjustmentAutomatic;
    }
    %orig(behavior);
}

- (void)setContentOffset:(CGPoint)offset {
    ApolloNativeFeedSession *session = NSBSessionForView((UIView *)self);
    UIScrollView *sv = (UIScrollView *)self;
    if (ApolloNativeFeedSearchEnabled()) NSBScheduleRevealCheck(sv);
    if (ApolloNativeFeedSearchEnabled() && NSBRetargetApolloTopPark(sv, &offset.y)) {
        // A settled park on Apollo's idea of the top is code asking for the
        // top of the feed; the bar belongs with it.
        NSBArmReveal(sv, "top park (offset)");
        if (NSBTraceEnabled()) {
            ApolloLog(@"[NSBTrace] retarget offset -> %.1f (inTop=%.1f adjTop=%.1f)",
                      offset.y, sv.contentInset.top, sv.adjustedContentInset.top);
        }
    }
    // The user grabbing the feed ends the dismiss window (fallback for a drag
    // the will-begin-dragging notification did not announce).
    if (ApolloNativeFeedSearchEnabled() && session.dismissWindow &&
        sv == session.table && sv.isDragging) {
        NSBReleaseDismissWindowForUserScroll(sv, "drag (offset)");
    }
    if (ApolloNativeFeedSearchEnabled() && session.dismissWindow &&
        !session.dismissScrolling && !session.awaitingScroll &&
        sv == session.table && !sv.isDragging && !sv.isTracking && !sv.isDecelerating &&
        fabs(offset.y + session.dismissTargetTop) > 0.5) {
        // Pin in BOTH directions: Apollo's teardown re-park overshoots ABOVE
        // the top (into the rubber-band region) as well as landing below it.
        offset.y = -session.dismissTargetTop;
    }
    if (ApolloNativeFeedSearchEnabled() && sv == session.table &&
        session.typed && NSBSessionQueryText(session).length > 0) {
        CGFloat target = NSBDesiredOffsetY(sv);
        // Re-arm only on a re-park, never on the frames of the user's own
        // scroll. A flick back toward the header used to re-arm on its
        // bounce (UIKit's bounce-back runs as a scroll animation, so it is
        // not "decelerating"): the header was hidden under the user's
        // scroll, and the animation's own frames won over the pin, leaving a
        // header-sized blank band under the bar until the next keystroke.
        // Left armed off, the header the user scrolled to stays visible, and
        // the next keystroke's re-park surfaces the results again.
        if (sv.isDragging) session.userScrolled = YES;
        else if (!NSBUserScrollMoving(sv) && offset.y <= target + 1.0) session.userScrolled = NO;
        if (!sv.isDragging && !sv.isDecelerating && !session.userScrolled) {
            if (NSBManagedHeader(sv) && target > -sv.adjustedContentInset.top + 1.0) {
                offset.y = target;          // surfaced: chrome held off the top
            } else if (offset.y > target) {
                offset.y = target;          // clamp keystroke re-parks; keep pull-to-refresh
            }
        }
        NSBSetHeaderHidden(sv, NSBHeaderHiddenAt(sv, offset.y));
    }
    // Last: a live scroll-back outranks every pin above it (see
    // NSBTweenHoldsOffset).
    CGFloat tweenY = 0.0;
    if (ApolloNativeFeedSearchEnabled() && NSBTweenHoldsOffset(sv, &tweenY) &&
        fabs(offset.y - tweenY) > 0.5) {
        if (NSBTraceEnabled()) {
            ApolloLog(@"[NSBTrace] tween hold: %.1f -> %.1f", offset.y, tweenY);
        }
        offset.y = tweenY;
    }
    %orig(offset);
}

// Every content measurement passes the surfacing-room filter (#1711): while a
// query is surfaced, a short result list still reaches the surfaced offset.
- (void)setContentSize:(CGSize)contentSize {
    if (ApolloNativeFeedSearchEnabled() && objc_getAssociatedObject(self, kNSBFeedTableKey) != nil) {
        contentSize = NSBRoomForSurfacing((UIScrollView *)self, contentSize);
    }
    %orig(contentSize);
}

// The room is sized against the insets (keyboard, bar), so it follows them.
- (void)adjustedContentInsetDidChange {
    %orig;
    if (ApolloNativeFeedSearchEnabled() && objc_getAssociatedObject(self, kNSBFeedTableKey) != nil) {
        NSBRefreshRoomForSurfacing((UIScrollView *)self);
    }
}

- (void)setBounds:(CGRect)bounds {
    ApolloNativeFeedSession *session = NSBSessionForView((UIView *)self);
    UIScrollView *sv = (UIScrollView *)self;
    // A new height (rotation, a Duo fold) changes the room a surfaced search
    // needs; re-measure once the new bounds are in.
    BOOL resized = fabs(bounds.size.height - sv.bounds.size.height) > 0.5;
    if (NSBTraceEnabled() && objc_getAssociatedObject(self, kNSBFeedTableKey) != nil &&
        bounds.origin.y < -sv.adjustedContentInset.top - 4.0) {
        UIRefreshControl *rc = [sv respondsToSelector:@selector(refreshControl)]
            ? [(UITableView *)sv refreshControl] : nil;
        ApolloLog(@"[NSBTrace] PTR y=%.1f adjTop=%.1f inTop=%.1f safeTop=%.1f rc=%@ f=%@ hid=%d a=%.2f refreshing=%d",
                  bounds.origin.y, sv.adjustedContentInset.top, sv.contentInset.top,
                  sv.safeAreaInsets.top, rc ? NSStringFromClass(rc.class) : @"nil",
                  rc ? NSStringFromCGRect(rc.frame) : @"-", (int)rc.hidden, rc.alpha,
                  (int)rc.isRefreshing);
    }
    if (ApolloNativeFeedSearchEnabled()) NSBScheduleRevealCheck(sv);
    if (NSBTraceEnabled() && ApolloNativeFeedSearchEnabled() &&
        objc_getAssociatedObject(self, kNSBFeedTableKey) != nil &&
        fabs(bounds.origin.y - sv.bounds.origin.y) > 0.01) {
        UIViewController *tvc = NSBFeedVCForView((UIView *)self);
        UISearchBar *tbar = tvc.navigationItem.searchController.searchBar;
        // The signal that says whether the collapse tracks the drag: bar
        // heights stepping through intermediate values are a compression,
        // a single 60 -> 0 jump is the snap.
        ApolloLog(@"[NSBTrace] scroll y=%.1f bar=%.1f safeTop=%.1f adjTop=%.1f inTop=%.1f drag=%d",
                  bounds.origin.y, CGRectGetHeight(tbar.bounds), sv.safeAreaInsets.top,
                  sv.adjustedContentInset.top, sv.contentInset.top, (int)sv.isDragging);
    }
    if (ApolloNativeFeedSearchEnabled() && NSBRetargetApolloTopPark(sv, &bounds.origin.y)) {
        NSBArmReveal(sv, "top park (bounds)");
        if (NSBTraceEnabled()) {
            ApolloLog(@"[NSBTrace] retarget bounds -> %.1f (inTop=%.1f adjTop=%.1f)",
                      bounds.origin.y, sv.contentInset.top, sv.adjustedContentInset.top);
        }
    }
    if (ApolloNativeFeedSearchEnabled() && session.dismissWindow &&
        sv == session.table && sv.isDragging) {
        NSBReleaseDismissWindowForUserScroll(sv, "drag (bounds)");
    }
    if (ApolloNativeFeedSearchEnabled() && session.dismissWindow &&
        !session.dismissScrolling && !session.awaitingScroll &&
        sv == session.table && !sv.isDragging && !sv.isTracking && !sv.isDecelerating &&
        fabs(bounds.origin.y + session.dismissTargetTop) > 0.5) {
        bounds.origin.y = -session.dismissTargetTop;
    }
    // A drag moves the feed through here, frame by frame, without going
    // through -setContentOffset:, so the drag has to be noted here as well.
    // Without it the header stayed hidden while the user scrolled back over
    // it: a header-sized blank band under the bar.
    BOOL liveQuery = ApolloNativeFeedSearchEnabled() && sv == session.table && session.typed &&
                     NSBSessionQueryText(session).length > 0;
    if (liveQuery && sv.isDragging) session.userScrolled = YES;
    if (ApolloNativeFeedSearchEnabled() && sv == session.table &&
        !sv.isDragging && !sv.isDecelerating && NSBIsSurfaced(sv)) {
        CGFloat want = NSBDesiredOffsetY(sv);
        if (fabs(bounds.origin.y - want) > 0.5) bounds.origin.y = want;
        NSBSetHeaderHidden(sv, YES);
    } else if (liveQuery && session.userScrolled) {
        NSBSetHeaderHidden(sv, NSBHeaderHiddenAt(sv, bounds.origin.y));
    }
    // bounds.origin IS contentOffset and Texture re-parks through setBounds:
    // too, so the tween hold has to carry on both setters or it doesn't hold.
    CGFloat tweenY = 0.0;
    if (ApolloNativeFeedSearchEnabled() && NSBTweenHoldsOffset(sv, &tweenY) &&
        fabs(bounds.origin.y - tweenY) > 0.5) {
        bounds.origin.y = tweenY;
    }
    %orig(bounds);
    if (resized && ApolloNativeFeedSearchEnabled()) NSBRefreshRoomForSurfacing(sv);
}

// See NSBApolloDismissNow: Apollo's search teardown restores a
// priorRefreshControl it never captured under the native bar, which nils the
// feed's control and kills pull-to-refresh for the rest of the screen's life.
- (void)setRefreshControl:(UIRefreshControl *)refreshControl {
    ApolloNativeFeedSession *session = NSBSessionForView((UIView *)self);
    if (ApolloNativeFeedSearchEnabled() && refreshControl == nil &&
        session.guardRefreshControl &&
        objc_getAssociatedObject(self, kNSBFeedTableKey) != nil &&
        [(UITableView *)self refreshControl] != nil) {
        if (NSBTraceEnabled()) ApolloLog(@"[NSBTrace] blocked refreshControl=nil during dismiss");
        return;
    }
    %orig;
}

- (void)setTableHeaderView:(UIView *)header {
    %orig;
    UIScrollView *sv = (UIScrollView *)self;
    if (header && ApolloNativeFeedSearchEnabled() && NSBHeaderHiddenAt(sv, sv.contentOffset.y)) {
        NSBSetHeaderHidden(sv, YES);
    }
}

%end

// The subreddit header wrapper force-restores its own alpha in layoutSubviews
// (anti-flash); hold it hidden while the native session has it surfaced.
// (ApolloSearchInPlace.xm has the same hook for the legacy session — both
// gates are session-scoped, so at most one ever fires.)
@interface ApolloSubredditHeaderWrapperView : UIView
@end

%hook ApolloSubredditHeaderWrapperView

- (void)setAlpha:(CGFloat)alpha {
    ApolloNativeFeedSession *session = NSBSessionForView((UIView *)self);
    if (alpha > 0.0 && session.table &&
        (UIView *)self == [(UITableView *)session.table tableHeaderView] &&
        NSBHeaderHiddenAt(session.table, session.table.contentOffset.y)) {
        %orig(0.0);
        return;
    }
    %orig;
}

%end

// MARK: - Nav-bar guard (session-scoped)
//
// Apollo's search-active layout hides the nav bar with a transform + fade. With
// the native bar that must never happen — the treatment's whole premise is the
// nav stays put — and the hide can arrive WITHOUT any focus event (the
// return-to-feed restore applies it straight from isSearching). Block it for
// the session's bar only, while a query is live; every other nav bar (and the
// Hide Bars on Scroll feature outside a search) passes through untouched.
// (ApolloSearchInPlace.xm has the same hooks for the legacy session; its
// captured bar stays nil while the native system owns glass, so only one of
// the two ever acts.)
%hook UINavigationBar

- (void)setTransform:(CGAffineTransform)transform {
    ApolloNativeFeedSession *session = NSBSessionForView((UIView *)self);
    if (ApolloNativeFeedSearchEnabled() && self == session.navigationBar &&
        session.typed && transform.ty < -1.0) {
        %orig(CGAffineTransformIdentity);
        return;
    }
    %orig;
}

- (void)setAlpha:(CGFloat)alpha {
    ApolloNativeFeedSession *session = NSBSessionForView((UIView *)self);
    if (ApolloNativeFeedSearchEnabled() && self == session.navigationBar &&
        session.typed && alpha < 1.0) {
        %orig(1.0);
        return;
    }
    %orig;
}

%end

// MARK: - Retarget Apollo's teardown scroll
//
// Apollo restores the feed position on dismiss with an animated
// setContentOffset:, computed against its own resting inset — which is not
// where the feed rests under the native bar. Left alone that call also
// cancels any scroll of ours already in flight. Rewrite its destination to
// the real rest (and make sure it animates): the chrome then slides back in
// one continuous native motion that lands exactly where the feed settles.
%hook UIScrollView

- (void)setContentOffset:(CGPoint)offset animated:(BOOL)animated {
    ApolloNativeFeedSession *session = NSBSessionForView((UIView *)self);
    // The animated entry point is how Apollo's tab-bar scroll-to-top travels;
    // retarget it here so the whole animation aims at the real rest rather
    // than landing short and being corrected afterwards.
    if (ApolloNativeFeedSearchEnabled() &&
        NSBRetargetApolloTopPark((UIScrollView *)self, &offset.y) && NSBTraceEnabled()) {
        ApolloLog(@"[NSBTrace] retarget animated -> %.1f (inTop=%.1f adjTop=%.1f)",
                  offset.y, self.contentInset.top, self.adjustedContentInset.top);
    }
    // An animated scroll aimed EXACTLY at the top rest of a managed list is
    // code asking for the top — the status-bar tap, a scroll-to-top of
    // Apollo's own (the Posts tab's is armed at its source, in
    // ApolloScrollToTop.xm) — so arm the reveal to bring the bar with it; it
    // resolves once the animation has settled. Exactly, not "within reach":
    // Apollo's comment collapse keeps the thread in place with an animated
    // scroll whose target is the content clamp, and on a short thread that
    // clamp lands a couple of points shy of the rest — a content correction,
    // not a request for the top (#1138's second symptom). Never for a gesture
    // in flight: UIKit routes its own palette settle through here too.
    if (ApolloNativeFeedSearchEnabled() && animated &&
        objc_getAssociatedObject(self, kNSBFeedTableKey) != nil &&
        !NSBUserIsScrolling((UIScrollView *)self) &&
        fabs(offset.y + self.adjustedContentInset.top) < 0.5) {
        NSBArmReveal((UIScrollView *)self, "animated scroll to top");
    }
    if (ApolloNativeFeedSearchEnabled() && session.dismissWindow &&
        (UIScrollView *)self == session.table &&
        !self.isDragging && !self.isTracking) {
        CGFloat want = -session.dismissTargetTop;
        if (fabs(offset.y - want) > 0.5) offset.y = want;
        animated = !UIAccessibilityIsReduceMotionEnabled();
        // Stand the per-frame pins down for the length of the animation, or
        // they would clamp it back to a standstill on its first frame.
        session.dismissScrolling = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            session.dismissScrolling = NO;
            session.awaitingScroll = NO; // pins take over holding the final rest
        });
    }
    %orig(offset, animated);
}

%end

// MARK: - iOS 27: the cancel button's entrance, drawn by the module
//
// Activating a nav-bar-hosted search bar runs UIKit's search presentation
// transition: the field shrinks and the cancel button slides in from the
// trailing edge while fading up. On iOS 26 that is what shows. On iOS 27 the
// button's layer animates exactly the same way (sampled every 33ms: opacity
// 0 -> 1, x 386 -> 342) but nothing of it is composited until the transition
// completes, so the X pops in fully formed once the field has settled — on
// Home and in comments, in every header style, with UIKit's glass button and
// with a plain filled one alike. Nothing the module does to that button
// changes it (un-hiding it early, re-driving its alpha, swapping its
// configuration were all tried), so on iOS 27 the entrance is drawn by a
// stand-in instead: a button built from UIKit's own configuration, added to
// the navigation bar above the search bar (outside the container whose
// layout the transition freezes) at the parked slot when the transition is
// prepared, moved to the final slot inside UIKit's animation block so it
// keeps UIKit's timing and curve, and removed when the transition completes
// or is cancelled — by then UIKit's button is on screen in the same place.
// For the bars this module attaches and for any other navigation-bar-hosted
// search bar that keeps the navigation bar up while searching (the Settings
// search, ApolloSettingsSearch.m — same transition, same gap); only on iOS 27.
@interface _UISearchBarVisualProviderIOS : NSObject
- (UISearchBar *)searchBar;
@end

static const void *kNSBCancelStandInKey = &kNSBCancelStandInKey;   // UISearchBar -> stand-in button

static UINavigationBar *NSBNavigationBarHosting(UIView *view) {
    UIView *v = view.superview;
    while (v && ![v isKindOfClass:UINavigationBar.class]) v = v.superview;
    return (UINavigationBar *)v;
}

// A bar whose cancel entrance the module draws: one this module attaches, or
// a navigation item's search bar whose controller keeps the navigation bar
// during the presentation (the Settings search). A controller that hides the
// bar runs a different transition — the whole bar moves — and is left to
// UIKit.
static BOOL NSBWantsCancelStandIn(UISearchBar *bar) {
    if (objc_getAssociatedObject(bar, kNSBNativeBarKey)) return YES;
    UISearchController *controller = NSBNavigationBarHosting(bar).topItem.searchController;
    return controller != nil && controller.searchBar == bar && !controller.hidesNavigationBarDuringPresentation;
}

static void NSBRemoveCancelStandIn(UISearchBar *bar, const char *why) {
    UIButton *standIn = objc_getAssociatedObject(bar, kNSBCancelStandInKey);
    if (!standIn) return;
    objc_setAssociatedObject(bar, kNSBCancelStandInKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [standIn removeFromSuperview];
    if (NSBTraceEnabled()) ApolloLog(@"[NSBTrace] cancel stand-in removed (%s)", why);
}

// The fill the search field actually shows: the theme runtime paints its own
// opaque pill over UIKit's material (ApolloThemeRuntime.xm), and UIKit's
// cancel button takes the field's material too, so a stand-in filled with that
// pill colour hands over to UIKit's button without a visible change. Without
// a pill (stock look) the nearest is a glass capsule.
static UIButton *NSBMakeCancelStandIn(UIButton *original, UISearchBar *bar) {
    // Same glyph as UIKit's button, label-coloured like it, on the stock glass
    // look. Not UIKit's own material: its button carries the search field's
    // dynamic background, and that material is exactly what the transition
    // does not composite — a stand-in given the same material (via the
    // private configuration call) vanished with it, while a plain view in the
    // same place showed. Not the theme's pill colour either: UIKit's button
    // keeps the stock material whatever the theme paints on the field, so a
    // stand-in sampled from the field matched the field and not the button,
    // and the glass "bubble" only arrived with UIKit's button when the
    // transition ended (icpryde, dark custom theme). The glass configuration
    // measures within 0.1–0.4 luma of the settled button in dark and light
    // custom themes and under Blur and Hard; prominent glass is far brighter.
    if (@available(iOS 26.0, *)) {
        UIButtonConfiguration *configuration = [UIButtonConfiguration glassButtonConfiguration];
        configuration.image = original.configuration.image ?: [original imageForState:UIControlStateNormal];
        configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        configuration.baseForegroundColor = UIColor.labelColor;
        configuration.contentInsets = NSDirectionalEdgeInsetsZero;
        UIButton *standIn = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
        standIn.userInteractionEnabled = NO;    // the real button underneath takes the tap
        standIn.accessibilityElementsHidden = YES;
        return standIn;
    }
    return nil;
}

%group NSBCancelStandIn
%hook _UISearchBarVisualProviderIOS

- (void)prepareForTransitionToSearchLayoutState:(NSInteger)state {
    %orig;
    if (!ApolloNativeFeedSearchEnabled()) return;
    UISearchBar *bar = [self searchBar];
    if (!bar || !NSBWantsCancelStandIn(bar)) return;
    NSBRemoveCancelStandIn(bar, "new transition");
    if (state != kNSBSearchLayoutStateSearching) return;
    UIButton *button = MSHookIvar<UIButton *>(self, "_cancelButton");
    UINavigationBar *navBar = NSBNavigationBarHosting(bar);
    if (!button || !button.superview || !navBar) return;
    UIButton *standIn = NSBMakeCancelStandIn(button, bar);
    if (!standIn) return;
    // The resting layout has just been applied: the button sits parked past
    // the trailing edge, where the entrance starts.
    standIn.frame = [button.superview convertRect:button.frame toView:navBar];
    standIn.alpha = 0.0;
    [navBar addSubview:standIn];
    objc_setAssociatedObject(bar, kNSBCancelStandInKey, standIn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (NSBTraceEnabled()) {
        ApolloLog(@"[NSBTrace] cancel stand-in parked at %@", NSStringFromCGRect(standIn.frame));
    }
}

- (void)animateTransitionToSearchLayoutState:(NSInteger)state {
    %orig;
    if (state != kNSBSearchLayoutStateSearching) return;
    UISearchBar *bar = [self searchBar];
    UIButton *standIn = bar ? objc_getAssociatedObject(bar, kNSBCancelStandInKey) : nil;
    UIButton *button = standIn ? MSHookIvar<UIButton *>(self, "_cancelButton") : nil;
    if (!standIn || !button.superview || !standIn.superview) return;
    // Called inside the transition's animation block, after the searching
    // layout has been applied: the button's model frame is its final slot.
    // The glass background does not ride a frame animation — UIKit places it
    // from the model frame — so animating the frame parked the bubble at the
    // final slot while the glyph slid into it from the bottom right. Lay the
    // stand-in out at its final frame without animation and slide it in with
    // a transform instead, so bubble and glyph move as one piece.
    CGRect finalFrame = [button.superview convertRect:button.frame toView:standIn.superview];
    CGRect parked = standIn.frame;
    [UIView performWithoutAnimation:^{
        standIn.frame = finalFrame;
        standIn.transform = CGAffineTransformMakeTranslation(CGRectGetMinX(parked) - CGRectGetMinX(finalFrame),
                                                             CGRectGetMinY(parked) - CGRectGetMinY(finalFrame));
        [standIn layoutIfNeeded];
    }];
    standIn.transform = CGAffineTransformIdentity;
    standIn.alpha = 1.0;
    if (NSBTraceEnabled()) {
        ApolloLog(@"[NSBTrace] cancel stand-in animating to %@ (in animation block: %d)",
                  NSStringFromCGRect(standIn.frame), (int)[UIView areAnimationsEnabled]);
    }
}

- (void)completeTransitionToSearchLayoutState:(NSInteger)state {
    %orig;
    UISearchBar *bar = [self searchBar];
    if (bar) NSBRemoveCancelStandIn(bar, "transition complete");
}

- (void)cancelTransitionToSearchLayoutState:(NSInteger)state {
    %orig;
    UISearchBar *bar = [self searchBar];
    if (bar) NSBRemoveCancelStandIn(bar, "transition cancelled");
}

%end
%end

static __attribute__((constructor)) void NSBCancelStandInInstall(void) {
    if (@available(iOS 27.0, *)) {
        Class provider = objc_getClass("_UISearchBarVisualProviderIOS");
        if (provider && class_getInstanceMethod(provider, @selector(prepareForTransitionToSearchLayoutState:)) &&
            class_getInstanceMethod(provider, @selector(animateTransitionToSearchLayoutState:)) &&
            class_getInstanceMethod(provider, @selector(completeTransitionToSearchLayoutState:)) &&
            class_getInstanceMethod(provider, @selector(cancelTransitionToSearchLayoutState:)) &&
            class_getInstanceVariable(provider, "_cancelButton")) {
            %init(NSBCancelStandIn, _UISearchBarVisualProviderIOS = provider);
            ApolloLog(@"[NativeSearch] cancel stand-in hooks installed (iOS 27)");
        } else {
            ApolloLog(@"[NativeSearch] cancel stand-in hooks NOT installed: provider/selectors/ivar missing");
        }
    }
}

// MARK: - A pull at the collapsed rest opens the bar
//
// UIKit snaps a released palette to the nearer of its two rests (the midpoint
// rule in -_scrollOffsetRetargettedToDetentOffsetIfNecessary:...), so a short
// pull down at the collapsed rest peeks the top of the field and then snaps it
// away again. That reads as a glitch, and before this branch the module hid it
// by re-expanding the bar after the snap (peek, snap shut, snap open). Retarget
// the release instead: a drag that began at the collapsed rest with the bar
// away and is still pulled down when the finger lifts ends at the revealed
// rest, so the peek continues into the open bar in one motion. Anything else
// (a drag that started elsewhere, a pull that went back past the rest, a
// release already headed for the revealed rest) is left to UIKit.
%group NSBPaletteSnap
%hook UINavigationController

- (void)_observeScrollView:(UIScrollView *)scrollView willEndDraggingWithVelocity:(CGPoint)velocity
      targetContentOffset:(CGPoint *)targetContentOffset unclampedOriginalTarget:(CGPoint)unclampedTarget {
    %orig;
    if (!targetContentOffset || !ApolloNativeFeedSearchEnabled() ||
        objc_getAssociatedObject(scrollView, kNSBFeedTableKey) == nil) return;
    UIViewController *vc = NSBFeedVCForView(scrollView);
    ApolloNativeSearchRestingState *state = vc ? NSBRestingStateForVC(vc) : nil;
    if (!state || !state.pullFromCollapsedRest) return;
    state.pullFromCollapsedRest = NO;
    CGFloat y = scrollView.contentOffset.y;
    if (y >= state.pullRestOffset - 0.5) return;               // not pulled past the collapsed rest
    SEL detentsSel = @selector(_scrollDetentOffsetsForScrollView:);
    if (![self respondsToSelector:detentsSel]) return;
    NSArray<NSNumber *> *detents = ((id (*)(id, SEL, id))objc_msgSend)(self, detentsSel, scrollView);
    if (![detents isKindOfClass:NSArray.class] || detents.count < 2) return;
    NSNumber *revealed = [detents valueForKeyPath:@"@min.self"];
    if (!revealed || targetContentOffset->y <= revealed.doubleValue + 0.5) return;   // already opening
    if (NSBTraceEnabled()) {
        ApolloLog(@"[NSBTrace] pull at the collapsed rest: y=%.1f target %.1f -> %.1f (detents %@)",
                  y, targetContentOffset->y, revealed.doubleValue, detents);
    }
    targetContentOffset->y = revealed.doubleValue;
}

%end
%end

// Installed from its own constructor (the selector is private, so its
// presence is checked first) rather than from the module's %ctor below.
static __attribute__((constructor)) void NSBPaletteSnapInstall(void) {
    if (class_getInstanceMethod(UINavigationController.class,
            @selector(_observeScrollView:willEndDraggingWithVelocity:targetContentOffset:unclampedOriginalTarget:))) {
        %init(NSBPaletteSnap);
        ApolloLog(@"[NativeSearch] palette snap hook installed");
    } else {
        ApolloLog(@"[NativeSearch] palette snap hook NOT installed: selector missing");
    }
}

// MARK: - Search Bars Hidden: an empty list still collapses the bar
//
// UIKit sizes the bar from the offset only while the list has content
// (-_hasContentForBarInteractions: a non-zero contentSize). A feed still
// loading at a push or at launch has none, so the bar is laid out open. With
// Hidden, managed lists always report content and the bar comes in collapsed.
%group NSBHiddenBarContent
%hook UIScrollView

- (BOOL)_hasContentForBarInteractions {
    if (!NSBSearchBarKeptHidden() || objc_getAssociatedObject(self, kNSBFeedTableKey) == nil) return %orig;
    return YES;
}

%end
%end

static __attribute__((constructor)) void NSBHiddenBarContentInstall(void) {
    if (class_getInstanceMethod(UIScrollView.class, @selector(_hasContentForBarInteractions))) {
        %init(NSBHiddenBarContent);
        ApolloLog(@"[NativeSearch] Search Bars hidden content hook installed");
    } else {
        ApolloLog(@"[NativeSearch] Search Bars hidden content hook NOT installed: selector missing");
    }
}

%ctor {
    %init;
    // Release the dismiss window the instant a drag begins on the session's
    // feed — before UINavigationController caches the bar's collapsible range
    // for the interactive scroll (see NSBReleaseDismissWindowForUserScroll).
    // One pointer compare per drag start app-wide; the name has been posted
    // by -[UIScrollView _scrollViewWillBeginDragging] for many releases, and
    // if it ever stops arriving the geometry-setter fallback still releases.
    if (ApolloNativeFeedSearchEnabled()) {
        [[NSNotificationCenter defaultCenter]
            addObserverForName:@"_UIScrollViewWillBeginDraggingNotification"
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
            UIScrollView *sv = note.object;
            if (sv && sv == NSBSessionForView(sv).table) {
                NSBReleaseDismissWindowForUserScroll(sv, "will begin dragging");
            }
        }];
    }
}
