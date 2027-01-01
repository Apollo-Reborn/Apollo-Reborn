#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// Stand-ins for the UIKit and session types the production code reads.
@interface UIView : NSObject
+ (void)performWithoutAnimation:(void (^)(void))actions;
- (void)layoutIfNeeded;
@end
@implementation UIView
+ (void)performWithoutAnimation:(void (^)(void))actions { actions(); }
- (void)layoutIfNeeded {}
@end
@interface UIScrollView : UIView
@end
@implementation UIScrollView
@end
@interface UITextField : UIView
@property(nonatomic, copy) NSString *text;
@end
@implementation UITextField
@end
@interface UISearchBar : UIView
@property(nonatomic, copy) NSString *text;
@property(nonatomic) BOOL isFirstResponder;
@property(nonatomic) NSInteger layoutState;   // 2 at rest, 3 searching (with the cancel button)
@property(nonatomic) BOOL olderUIKit;
- (void)_driveTransitionToSearchLayoutState:(NSInteger)state;
@end
@implementation UISearchBar
- (BOOL)respondsToSelector:(SEL)selector {
    if (self.olderUIKit && selector == @selector(_driveTransitionToSearchLayoutState:)) return NO;
    return [super respondsToSelector:selector];
}
- (void)_driveTransitionToSearchLayoutState:(NSInteger)state {
    if (self.layoutState == state) return;
    self.layoutState = state;
    if (state == 2 && self.isFirstResponder) self.text = @"";   // what UIKit does to a focused bar
}
@end
@interface UISearchController : NSObject
@property(nonatomic) BOOL active;
@property(nonatomic, strong) UISearchBar *searchBar;
@end
@implementation UISearchController
@end
@interface UINavigationItem : NSObject
@property(nonatomic, strong) UISearchController *searchController;
@property(nonatomic) BOOL hidesSearchBarWhenScrolling;
@end
@implementation UINavigationItem
@end
@interface UINavigationController : NSObject
@property(nonatomic, strong) UIView *view;
@end
@implementation UINavigationController
@end

@class UIViewController;
@interface ApolloNativeFeedSession : NSObject
@property(nonatomic) BOOL typed, transitioning, dismissWindow;
@property(nonatomic, weak) UIViewController *controller;
@property(nonatomic, strong) UIScrollView *table;
@end
@implementation ApolloNativeFeedSession
@end
@interface ApolloNativeSearchRestingState : NSObject
@property(nonatomic) BOOL revealInFlight, reappearanceHold, userOpenedBar;
@end
@implementation ApolloNativeSearchRestingState
@end

@interface UIViewController : NSObject
@property(nonatomic, strong) UINavigationItem *navigationItem;
@property(nonatomic, strong) UINavigationController *navigationController;
@property(nonatomic, strong) ApolloNativeFeedSession *session;
@property(nonatomic, strong) ApolloNativeSearchRestingState *state;
@property(nonatomic, strong) UITextField *field;
@property(nonatomic) BOOL nativeFeed;
@end

static const void *kNSBAppearedKey = &kNSBAppearedKey;
static BOOL gBarsHidden;
static NSMutableArray<NSString *> *gCalls;   // what reached Apollo's search

static ApolloNativeFeedSession *NSBSessionForVC(UIViewController *vc) { return vc.session; }
static ApolloNativeSearchRestingState *NSBRestingStateForVC(UIViewController *vc) { return vc.state; }
static BOOL NSBHasSettledFeedGeometry(UIViewController *vc, UIScrollView *table) { return vc && table; }
static UIScrollView *NSBTableForVC(UIViewController *vc) { return vc.session.table ?: [UIScrollView new]; }
static BOOL NSBSearchBarKeptHidden(void) { return gBarsHidden; }
__unused static BOOL NSBIsNativeSearchFeedVC(UIViewController *vc) { return vc.nativeFeed; }
__unused static id ApolloObjectIvar(UIViewController *vc, const char *name) {
    return strcmp(name, "searchTextField") == 0 ? vc.field : nil;
}
static void NSBDriveApolloQuery(UIViewController *vc, NSString *query) {
    vc.field.text = query;
    [gCalls addObject:[@"query:" stringByAppendingString:query]];
}
static void NSBApolloDismiss(UIViewController *vc) {
    vc.session.typed = NO;
    [gCalls addObject:@"dismiss"];
}
#define ApolloLog(...) do { if (0) NSLog(__VA_ARGS__); } while (0)

// PRODUCTION_POLICY

@interface ApolloNativeSearchBridge : NSObject
@property(nonatomic, weak) UIViewController *feedVC;
@end
@implementation ApolloNativeSearchBridge
// PRODUCTION_CLEAR
// PRODUCTION_DISMISSED
@end

@implementation UIViewController
- (void)returnWithFeedLeftAtTop:(BOOL)leftAtTop {
    UINavigationItem *navItem = self.navigationItem;
    ApolloNativeFeedSession *session = self.session;
    ApolloNativeSearchRestingState *reappearState = self.state;
// PRODUCTION_RETURN
}
@end

static NSUInteger gChecks, gFailures;

static void Check(BOOL condition, NSString *message) {
    gChecks++;
    if (condition) return;
    gFailures++;
    printf("FAIL: %s\n", message.UTF8String);
}

// A subreddit feed as it is after leaving it: search UI closed, bar set to
// scroll away.
static UIViewController *Feed(NSString *query) {
    UIViewController *vc = [UIViewController new];
    vc.nativeFeed = YES;
    vc.navigationItem = [UINavigationItem new];
    vc.navigationItem.searchController = [UISearchController new];
    vc.navigationItem.hidesSearchBarWhenScrolling = YES;
    vc.navigationController = [UINavigationController new];
    vc.navigationController.view = [UIView new];
    vc.state = [ApolloNativeSearchRestingState new];
    vc.session = [ApolloNativeFeedSession new];
    vc.session.table = [UIScrollView new];
    vc.session.typed = query.length > 0;
    vc.field = [UITextField new];
    vc.field.text = query;
    objc_setAssociatedObject(vc, kNSBAppearedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return vc;
}

static BOOL Pinned(UIViewController *vc) { return !vc.navigationItem.hidesSearchBarWhenScrolling; }

static void ApplyPolicy(UIViewController *vc) { NSBApplyScrollAwayPolicy(vc, vc.session.table); }

static void NextTurn(void) {
    __block BOOL done = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ done = YES; });
    while (!done) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
}

static void TestReturn(void) {
    UIViewController *vc = Feed(@"battery");
    [vc returnWithFeedLeftAtTop:NO];
    Check(Pinned(vc) && vc.state.reappearanceHold, @"a query brings the bar back though the feed rests past its header");

    // The transition ends: its hold is dropped and the policy looks again.
    vc.state.reappearanceHold = NO;
    ApplyPolicy(vc);
    Check(Pinned(vc), @"the bar stays for as long as the query does");
    vc.field.text = @"";
    ApplyPolicy(vc);
    Check(!Pinned(vc), @"the bar scrolls away again once the query is cleared");

    vc = Feed(nil);
    [vc returnWithFeedLeftAtTop:NO];
    Check(!Pinned(vc) && !vc.state.reappearanceHold, @"without a query, a feed left scrolled down keeps its bar away");
    [vc returnWithFeedLeftAtTop:YES];
    Check(Pinned(vc) && vc.state.reappearanceHold, @"without a query, a feed left at its top still holds the bar");
    vc.state.reappearanceHold = NO;
    ApplyPolicy(vc);
    Check(!Pinned(vc), @"and lets it scroll away afterwards");

    vc = Feed(@"battery");
    vc.session.dismissWindow = YES;
    [vc returnWithFeedLeftAtTop:NO];
    Check(!vc.state.reappearanceHold, @"a search that is being dismissed takes no hold");
    vc = Feed(@"battery");
    vc.navigationItem.searchController.active = YES;
    [vc returnWithFeedLeftAtTop:NO];
    Check(!vc.state.reappearanceHold, @"an open search is UIKit's to pin");
}

static void TestHiddenBars(void) {
    gBarsHidden = YES;
    UIViewController *vc = Feed(nil);
    [vc returnWithFeedLeftAtTop:YES];
    Check(!Pinned(vc), @"Search Bars: Hidden keeps an unused bar away on return");
    vc = Feed(@"battery");
    [vc returnWithFeedLeftAtTop:NO];
    Check(Pinned(vc), @"Search Bars: Hidden still brings back the bar that holds a query");
    gBarsHidden = NO;
}

static void TestPolicyScope(void) {
    UIViewController *vc = Feed(@"battery");
    vc.navigationItem.hidesSearchBarWhenScrolling = NO;
    vc.session.typed = NO;
    ApplyPolicy(vc);
    Check(!Pinned(vc), @"leftover text of a search that has ended does not pin the bar");
    vc = Feed(@"battery");
    vc.navigationItem.hidesSearchBarWhenScrolling = NO;
    vc.nativeFeed = NO;
    ApplyPolicy(vc);
    Check(!Pinned(vc), @"another screen's search field does not pin its bar");
}

static void TestClear(void) {
    UIViewController *vc = Feed(@"battery");
    ApolloNativeSearchBridge *bridge = [ApolloNativeSearchBridge new];
    bridge.feedVC = vc;
    UISearchBar *bar = [UISearchBar new];
    void (^emptied)(void) = ^{
        gCalls = [NSMutableArray array];
        vc.session.typed = YES;
        vc.session.transitioning = NO;
        vc.field.text = @"battery";
        bar.text = @"";
        bar.isFirstResponder = NO;
        [bridge searchBar:bar textDidChange:@""];
    };

    // The clear button on a restored query: UIKit empties the field, tells the
    // delegate, then focuses the field, all in one turn.
    emptied();
    bar.isFirstResponder = YES;
    NextTurn();
    Check([gCalls isEqual:@[@"query:"]], @"clearing a restored query clears it in Apollo and keeps the search open");

    emptied();
    NextTurn();
    Check([gCalls isEqual:@[@"dismiss"]], @"emptied without focus, the search ends");

    emptied();
    vc.session.typed = NO;
    NextTurn();
    Check(gCalls.count == 0, @"a cancel in the same turn is not followed by a second teardown");

    emptied();
    vc.session.transitioning = YES;
    NextTurn();
    Check(gCalls.count == 0, @"a transition that starts in the same turn keeps the query");

    emptied();
    bar.isFirstResponder = YES;
    bar.text = @"case";
    NextTurn();
    Check(gCalls.count == 0, @"text entered in the same turn is not wiped");

    gCalls = [NSMutableArray array];
    vc.session.typed = YES;
    vc.session.transitioning = YES;
    bar.text = @"";
    bar.isFirstResponder = NO;
    [bridge searchBar:bar textDidChange:@""];
    vc.session.transitioning = NO;
    NextTurn();
    Check(gCalls.count == 0, @"UIKit emptying the bar during a transition keeps the query");

    bar.isFirstResponder = YES;
    [bridge searchBar:bar textDidChange:@"bat"];
    Check([gCalls isEqual:@[@"query:bat"]], @"typing reaches Apollo straight away");
    [bridge searchBar:bar textDidChange:@""];
    Check([gCalls isEqual:(@[@"query:bat", @"query:"])], @"clearing while typing reaches Apollo straight away");

    gCalls = [NSMutableArray array];
    @autoreleasepool {
        UIViewController *gone = Feed(@"battery");
        bridge.feedVC = gone;
        bar.isFirstResponder = NO;
        [bridge searchBar:bar textDidChange:@""];
    }
    NextTurn();
    Check(gCalls.count == 0, @"a feed that has gone away is left alone");
}

// The search UI has finished closing (#1984, open iPhone Duo in landscape).
static void TestDismissed(void) {
    ApolloNativeSearchBridge *bridge = [ApolloNativeSearchBridge new];
    __block UISearchController *sc;
    void (^closed)(NSInteger) = ^(NSInteger layoutState) {
        sc = [UISearchController new];
        sc.searchBar = [UISearchBar new];
        sc.searchBar.text = @"battery";
        sc.searchBar.layoutState = layoutState;
        if ([bridge respondsToSelector:@selector(didDismissSearchController:)])
            [bridge performSelector:@selector(didDismissSearchController:) withObject:sc];
    };

    closed(3);
    NextTurn();
    Check(sc.searchBar.layoutState == 2, @"a bar UIKit left laid out as searching loses its cancel button");
    Check([sc.searchBar.text isEqual:@"battery"], @"and keeps its query");

    closed(2);
    NextTurn();
    Check(sc.searchBar.layoutState == 2 && [sc.searchBar.text isEqual:@"battery"], @"a bar already at rest is left as it is");

    closed(3);
    sc.active = YES;
    NextTurn();
    Check(sc.searchBar.layoutState == 3, @"a search opened again in the same turn keeps its cancel button");

    closed(3);
    sc.searchBar.isFirstResponder = YES;
    NextTurn();
    Check(sc.searchBar.layoutState == 3 && [sc.searchBar.text isEqual:@"battery"], @"a field focused again in the same turn is not emptied");

    closed(3);
    sc.searchBar.olderUIKit = YES;
    NextTurn();
    Check(sc.searchBar.layoutState == 3, @"a UIKit without the call is left alone");

    @autoreleasepool {
        closed(3);
        sc = nil;
    }
    NextTurn();
    Check(sc == nil, @"a search controller that has gone away is left alone");
}

int main(void) {
    @autoreleasepool {
        TestReturn();
        TestHiddenBars();
        TestPolicyScope();
        TestClear();
        TestDismissed();
        printf("native search live query: %lu of %lu checks passed\n",
               (unsigned long)(gChecks - gFailures), (unsigned long)gChecks);
    }
    return gFailures ? 1 : 0;
}
