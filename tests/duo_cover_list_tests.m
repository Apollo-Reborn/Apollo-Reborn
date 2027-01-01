#import <Foundation/Foundation.h>

// The split's state and controllers, reduced to what the rule reads.
@interface UIViewController : NSObject
@property(nonatomic, weak) UIViewController *parentViewController;
@property(nonatomic, strong) UIViewController *presentedViewController;
@end
@implementation UIViewController @end
@interface UINavigationController : UIViewController
@property(nonatomic, copy) NSArray<UIViewController *> *viewControllers;
- (void)setViewControllers:(NSArray<UIViewController *> *)pages animated:(BOOL)animated;
@end
@implementation UINavigationController
- (void)setViewControllers:(NSArray<UIViewController *> *)pages animated:(__unused BOOL)animated { self.viewControllers = pages; }
@end
typedef NS_ENUM(NSInteger, UITableViewStyle) { UITableViewStyleInsetGrouped };
@interface CustomAPIViewController : UIViewController
- (instancetype)initWithStyle:(UITableViewStyle)style;
@end
@implementation CustomAPIViewController
- (instancetype)initWithStyle:(__unused UITableViewStyle)style { return [super init]; }
@end
@interface ApolloDuoSplitState : NSObject
@property(nonatomic, strong) UINavigationController *outer, *secondary;
@property(nonatomic, strong) UIViewController *root;
@property(nonatomic, strong) id split;
@property(nonatomic, strong) NSArray<UIViewController *> *lastSettings;
@property(nonatomic, strong) NSPointerArray *automaticDetail;
@property(nonatomic, copy) NSString *kind;
@property(nonatomic) BOOL needsDefault, changing;
@end
@implementation ApolloDuoSplitState @end

// Apollo's row tap: it pushes the row's page, which the split puts in the detail column.
static ApolloDuoSplitState *sCurrent;
static BOOL sRowsReady = YES;
static NSSet *sPickedLabels;
static BOOL ApolloDuoSplitSelectRow(__unused UIViewController *root, NSSet<NSString *> *labels) {
    if (!sRowsReady) return NO;
    sPickedLabels = labels;
    sCurrent.secondary.viewControllers = @[[UIViewController new]];
    return YES;
}
static BOOL ApolloDuoSplitOpenStartupFeed(__unused ApolloDuoSplitState *state) { return YES; }
// INCLUDE_PRODUCTION_COVER_HELPERS

static NSUInteger checks;
static void Check(BOOL valid, NSString *message) {
    checks++;
    if (!valid) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}
// A split that just opened, with the pages the cover display had over its list.
static ApolloDuoSplitState *Opened(NSString *kind, NSArray<UIViewController *> *carried) {
    ApolloDuoSplitState *state = [ApolloDuoSplitState new];
    state.kind = kind;
    state.split = @YES;
    state.root = [UIViewController new];
    state.outer = [UINavigationController new];
    state.secondary = [UINavigationController new];
    state.secondary.viewControllers = carried;
    state.needsDefault = carried.count == 0;
    sCurrent = state;
    ApolloDuoSplitOpenDefault(state);
    return state;
}
static BOOL ListOnCover(ApolloDuoSplitState *state) {
    return ApolloDuoSplitShowsListOnCover(state, state.secondary.viewControllers);
}

int main(void) {
    @autoreleasepool {
        UIViewController *box = [UIViewController new], *thread = [UIViewController new];

        // The reported case: a message thread open over its box.
        ApolloDuoSplitState *inbox = Opened(@"inbox", @[box, thread]);
        Check(!ListOnCover(inbox), @"a message thread stays open when the Duo closes");
        Check(!ListOnCover(Opened(@"inbox", @[box])), @"a box that was open on the cover stays open");

        // Unfolded on the list: the split fills the column with Inbox (All) itself.
        inbox = Opened(@"inbox", @[]);
        Check(inbox.secondary.viewControllers.count == 1 && [sPickedLabels containsObject:@"Inbox (All)"],
              @"the split picks Inbox (All) when nothing is open");
        Check(ListOnCover(inbox), @"the split's own pick gives way to the list");
        NSArray *own = inbox.secondary.viewControllers;
        inbox.secondary.viewControllers = [own arrayByAddingObject:thread];
        Check(!ListOnCover(inbox), @"a thread opened from the split's own pick stays open");
        inbox.secondary.viewControllers = own;
        Check(ListOnCover(inbox), @"back on the split's own pick, the list returns");
        inbox.secondary.viewControllers = @[box];
        Check(!ListOnCover(inbox), @"another box picked in the sidebar stays open");

        // The list isn't loaded yet: nothing is picked, and the pick comes later.
        sRowsReady = NO;
        inbox = Opened(@"inbox", @[]);
        Check(inbox.needsDefault && ListOnCover(inbox), @"an empty column leaves the list");
        sRowsReady = YES;
        ApolloDuoSplitOpenDefault(inbox);
        Check(!inbox.needsDefault && ListOnCover(inbox), @"a late pick is still the split's own");

        // Settings keeps the rule it had.
        ApolloDuoSplitState *settings = Opened(@"settings", @[]);
        Check(ListOnCover(settings), @"the split's own Settings page gives way to the list");
        settings.secondary.viewControllers = @[box];
        Check(!ListOnCover(settings), @"a Settings page the reader opened stays open");

        // The other tabs never go back to a list this way.
        for (NSString *kind in @[@"account", @"subreddits", @"search"]) {
            Check(!ListOnCover(Opened(kind, @[])) && !ListOnCover(Opened(kind, @[box])), kind);
        }
        printf("PASS: %lu checks of what stays open when the Duo closes\n", (unsigned long)checks);
    }
    return 0;
}
