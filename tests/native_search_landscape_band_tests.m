#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// Stand-ins for the UIKit and session types the production code reads.
typedef struct { CGFloat top, left, bottom, right; } UIEdgeInsets;

@interface UIView : NSObject
@property(nonatomic) CGRect bounds;
@end
@implementation UIView
@end
@interface UIViewController : NSObject {
@public
    BOOL isSearching;   // Apollo's own flag, read by name
}
@property(nonatomic, strong) UIView *viewIfLoaded;
@end
@implementation UIViewController
@end
@interface ApolloNativeFeedSession : NSObject
@property(nonatomic, weak) UIViewController *controller;
@property(nonatomic) CGFloat toolbarBand;
@end
@implementation ApolloNativeFeedSession
@end
@interface UIScrollView : UIView
@property(nonatomic) UIEdgeInsets safeAreaInsets;
@property(nonatomic, strong) ApolloNativeFeedSession *session;
@property(nonatomic, strong) UIViewController *owner;
@property(nonatomic) BOOL pane;
@end
@implementation UIScrollView
@end

static ApolloNativeFeedSession *NSBSessionForView(UIView *view) { return ((UIScrollView *)view).session; }
static UIViewController *NSBFeedVCForView(UIView *view) { return ((UIScrollView *)view).owner; }
static BOOL ApolloPaneUsesUnifiedChrome(UIView *view) { return ((UIScrollView *)view).pane; }
static BOOL NSBCommentsKeyboardHeight(UIViewController *vc, CGFloat *outHeight) {
    (void)vc; (void)outHeight;
    return NO;
}

// PRODUCTION_CONVERSION

static int gFailures, gChecks;
static void check(NSString *name, CGFloat got, CGFloat want) {
    gChecks++;
    if (fabs(got - want) < 0.01) return;
    gFailures++;
    printf("FAIL: %s: got %.1f, want %.1f\n", name.UTF8String, got, want);
}

static UIScrollView *feed(CGFloat width, CGFloat height, CGFloat safeTop, BOOL searching) {
    UIScrollView *table = [UIScrollView new];
    table.owner = [UIViewController new];
    table.owner->isSearching = searching;
    table.owner.viewIfLoaded = [UIView new];
    table.owner.viewIfLoaded.bounds = CGRectMake(0, 0, width, height);
    table.bounds = table.owner.viewIfLoaded.bounds;
    table.safeAreaInsets = (UIEdgeInsets){safeTop, 0, 34, 0};
    table.session = [ApolloNativeFeedSession new];
    table.session.controller = table.owner;
    table.session.toolbarBand = 45;
    return table;
}

static CGFloat topAfter(UIScrollView *table, CGFloat write) {
    UIEdgeInsets inset = {write, 0, 0, 0};
    NSBRelativizeInset(table, &inset);
    return inset.top;
}

int main(void) {
    @autoreleasepool {
        // Open iPhone Duo, landscape: 951x669, 136pt of bar.
        UIScrollView *landscape = feed(951, 669, 136, YES);
        check(@"landscape search: Apollo's bare band leaves no room", topAfter(landscape, 45), 0);
        check(@"landscape search: our own 0 stays 0", topAfter(landscape, topAfter(landscape, 45)), 0);

        // The palette is a little shorter while the search is presented.
        check(@"landscape search, shorter bar", topAfter(feed(951, 669, 128, YES), 45), 0);

        // A page exactly as wide as tall takes Apollo's wide branch.
        check(@"square page", topAfter(feed(700, 700, 136, YES), 45), 0);

        // A feed restored after a post measures its toolbar at 37pt; Apollo
        // still writes 45.
        UIScrollView *restored = feed(951, 669, 136, YES);
        restored.session.toolbarBand = 37;
        check(@"landscape search, 37pt toolbar", topAfter(restored, 45), 0);

        // The nearest writes that are NOT the band keep their room.
        check(@"no search: 45 is somebody's room", topAfter(feed(951, 669, 136, NO), 45), 45);
        check(@"taller page: Apollo never sends the bare band", topAfter(feed(669, 951, 136, YES), 45), 45);
        check(@"landscape search: a 60pt spinner", topAfter(landscape, 60), 60);
        check(@"landscape search: a 44pt growth", topAfter(landscape, 44), 44);
        check(@"no safe area yet", topAfter(feed(951, 669, 0, YES), 45), 45);

        // Everything that already worked.
        check(@"landscape at rest", topAfter(feed(951, 669, 136, NO), 181), 0);
        check(@"portrait at rest", topAfter(feed(402, 874, 176, NO), 221), 0);
        check(@"portrait search", topAfter(feed(402, 874, 176, YES), 159), 0);
        check(@"spinner over the resting write", topAfter(feed(402, 874, 176, NO), 281), 60);
        UIScrollView *pane = feed(400, 669, 0, NO);
        pane.pane = YES;
        check(@"side pane", topAfter(pane, 45), 0);

        // A feed with no controller left must not trip over it.
        UIScrollView *orphan = feed(951, 669, 136, YES);
        orphan.session.controller = nil;
        check(@"controller gone", topAfter(orphan, 45), 45);
    }
    printf("native search landscape band: %d checks, %d failed\n", gChecks, gFailures);
    return gFailures ? 1 : 0;
}
