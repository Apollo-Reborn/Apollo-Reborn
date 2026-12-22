#import "ApolloSubredditSwitcherHold.h"
#import "ApolloCommon.h"
#import "ApolloNativeActionMenus.h"
#import "ApolloNavigationMenuHold.h"
#import "ApolloSubredditSwitcherSheet.h"
#import <objc/runtime.h>

// How far the finger moves before it counts as sliding. The sheet can open under a
// finger that never left the title, and a slow tap on a list's last row must not
// scroll it to another one.
static const CGFloat kSwitcherSlideDistance = 10.0;
// The list scrolls while the finger is this close to its top or bottom, faster
// nearer the edge.
static const CGFloat kSwitcherScrollEdge = 36.0;
static const CGFloat kSwitcherScrollSpeed = 500.0;   // points per second

static char kSwitcherHoldKey;
static CGRect sKeyboardFrame;   // screen coordinates

// The part of the list a finger can point at. Apollo's inline list runs on under
// the keyboard.
static CGRect ApolloSwitcherVisibleRect(UITableView *list) {
    CGRect visible = UIEdgeInsetsInsetRect(list.bounds, list.adjustedContentInset);
    if (CGRectIsEmpty(sKeyboardFrame)) return visible;
    CGRect keyboard = [list convertRect:sKeyboardFrame fromCoordinateSpace:list.window.screen.coordinateSpace];
    if (!CGRectIntersectsRect(visible, keyboard)) return visible;
    visible.size.height = MAX(0.0, CGRectGetMinY(keyboard) - CGRectGetMinY(visible));
    return visible;
}

static CGFloat ApolloSwitcherLastRowBottom(UITableView *list) {
    for (NSInteger section = list.numberOfSections - 1; section >= 0; section--) {
        NSInteger rows = [list numberOfRowsInSection:section];
        if (rows > 0) return CGRectGetMaxY([list rectForRowAtIndexPath:[NSIndexPath indexPathForRow:rows - 1 inSection:section]]);
    }
    return 0.0;
}

@interface ApolloSubredditSwitcherHold : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIControl *title;      // a hold on the title, else
@property (nonatomic, weak) UITableView *list;     // a press on a row of this list
@property (nonatomic) BOOL atOnce;
// Apollo's own hit test: only the name and its arrow take a press, not the empty
// parts of the title view.
@property (nonatomic) BOOL pressedTitle;
@property (nonatomic, strong) UILongPressGestureRecognizer *press;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, strong) UISelectionFeedbackGenerator *feedback;
@property (nonatomic) CGPoint start;
@property (nonatomic) BOOL sliding;
@property (nonatomic, weak) UITableView *highlightedList;
@property (nonatomic, strong) NSIndexPath *row;
@end

@implementation ApolloSubredditSwitcherHold

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    self.pressedTitle = NO;
    UITableView *list = self.list;
    BOOL fits = list && list.contentSize.height <= CGRectGetHeight(ApolloSwitcherVisibleRect(list)) + 0.5;
    self.press.minimumPressDuration = self.atOnce && fits ? 0.0 : ApolloNavigationMenuHoldDuration;
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    return !self.title || self.pressedTitle;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return ApolloIsNavigationBarHold(other);
}

- (void)held:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        UIControl *title = self.title;
        self.start = [gesture locationInView:nil];
        self.sliding = NO;
        self.feedback = [UISelectionFeedbackGenerator new];
        [self.feedback prepare];
        if (title) {
            // What a lift on the title runs: Apollo's inline list, or our sheet.
            ApolloLog(@"[SwitcherHold] opening the subreddit list from a hold");
            [title endTrackingWithTouch:nil withEvent:nil];
        }
        // Every frame, not every move: the list also scrolls, reloads with search
        // results and moves with the keyboard under a still finger. Only runs
        // while the finger is down.
        [self.link invalidate];
        self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(follow)];
        [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        [self follow];
    } else if (gesture.state == UIGestureRecognizerStateEnded) {
        [self follow];
        UITableView *list = self.highlightedList;
        NSIndexPath *row = self.row;
        [self stop];
        if (!list || !row) return;   // lifted elsewhere: the list stays open, like a menu
        ApolloLog(@"[SwitcherHold] picked row %ld.%ld", (long)row.section, (long)row.row);
        [list.delegate tableView:list didSelectRowAtIndexPath:row];
    } else if (gesture.state != UIGestureRecognizerStateChanged) {
        [self stop];
    }
}

- (void)stop {
    [self highlightRow:nil inList:nil];
    [self.link invalidate];
    self.link = nil;
    self.feedback = nil;
}

- (void)follow {
    UIGestureRecognizerState state = self.press.state;
    if (state != UIGestureRecognizerStateBegan && state != UIGestureRecognizerStateChanged &&
        state != UIGestureRecognizerStateEnded) {
        // The press went away without telling us, with the view it was on.
        [self stop];
        return;
    }
    UITableView *list = self.title ? ApolloOpenSubredditSwitcherList(self.title) : self.list;
    if (!self.sliding) {
        CGPoint point = [self.press locationInView:nil];
        self.sliding = hypot(point.x - self.start.x, point.y - self.start.y) > kSwitcherSlideDistance;
    }
    if (!list.window || (self.title && !self.sliding)) {
        [self highlightRow:nil inList:nil];
        return;
    }
    if (self.sliding) [self scrollListNearEdge:list];
    CGPoint point = [self.press locationInView:list];
    // Hit testing, so a section title pinned over a row is not that row.
    UIView *hit = CGRectContainsPoint(ApolloSwitcherVisibleRect(list), point) ? [list hitTest:point withEvent:nil] : nil;
    while (hit && ![hit isKindOfClass:UITableViewCell.class]) hit = hit.superview;
    [self highlightRow:hit ? [list indexPathForCell:(UITableViewCell *)hit] : nil inList:list];
}

- (void)scrollListNearEdge:(UITableView *)list {
    CGPoint point = [self.press locationInView:list];
    CGRect visible = ApolloSwitcherVisibleRect(list);
    if (!CGRectContainsPoint(visible, point)) return;
    CGFloat above = kSwitcherScrollEdge - (point.y - CGRectGetMinY(visible));
    CGFloat below = kSwitcherScrollEdge - (CGRectGetMaxY(visible) - point.y);
    CGFloat depth = below > 0.0 ? below : (above > 0.0 ? -above : 0.0);
    CGFloat top = -list.adjustedContentInset.top;
    CGPoint offset = list.contentOffset;
    // Until the last row is out from under the keyboard and no further: the empty
    // space below it would end up under the finger instead.
    CGFloat bottom = MAX(offset.y, ApolloSwitcherLastRowBottom(list) - CGRectGetHeight(visible) - list.adjustedContentInset.top);
    CGFloat y = offset.y + depth / kSwitcherScrollEdge * kSwitcherScrollSpeed * self.link.duration;
    y = MIN(bottom, MAX(top, y));
    if (depth == 0.0 || y == offset.y) return;
    list.contentOffset = CGPointMake(offset.x, y);
    [list layoutIfNeeded];
}

- (void)highlightRow:(NSIndexPath *)row inList:(UITableView *)list {
    if (list != self.highlightedList || (row != self.row && ![row isEqual:self.row])) {
        [[self.highlightedList cellForRowAtIndexPath:self.row] setHighlighted:NO animated:NO];
        if (row) [self.feedback selectionChanged];
        self.highlightedList = list;
        self.row = row;
    }
    // Set again whenever it's gone: the list drops it on a reload, and when our
    // press takes the touch over from the row.
    UITableViewCell *cell = row ? [list cellForRowAtIndexPath:row] : nil;
    if (cell && !cell.highlighted) [cell setHighlighted:YES animated:NO];
}

@end

static ApolloSubredditSwitcherHold *ApolloSwitcherHoldInstall(UIView *view) {
    ApolloSubredditSwitcherHold *hold = objc_getAssociatedObject(view, &kSwitcherHoldKey);
    if (hold) return hold;
    hold = [ApolloSubredditSwitcherHold new];
    hold.press = [[UILongPressGestureRecognizer alloc] initWithTarget:hold action:@selector(held:)];
    hold.press.name = @"ApolloReborn.subreddit-switcher-hold";
    hold.press.delegate = hold;
    [view addGestureRecognizer:hold.press];
    objc_setAssociatedObject(view, &kSwitcherHoldKey, hold, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return hold;
}

void ApolloSubredditSwitcherHoldPrepareList(UITableView *list, BOOL atOnce) {
    if (!ApolloNativeActionMenusActive()) return;
    ApolloSubredditSwitcherHold *hold = ApolloSwitcherHoldInstall(list);
    hold.list = list;
    hold.atOnce = atOnce;
}

%hook _TtC6Apollo7JumpBar

- (void)didMoveToWindow {
    %orig;
    UIControl *title = (UIControl *)self;
    if (!title.window || !ApolloNativeActionMenusActive()) return;
    ApolloSubredditSwitcherHold *hold = ApolloSwitcherHoldInstall(title);
    hold.title = title;
    // The finger can start sliding right away, as on the menu buttons.
    hold.press.allowableMovement = ApolloNavigationMenuHoldAllowableMovement;
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    BOOL pressed = %orig;
    ApolloSubredditSwitcherHold *hold = objc_getAssociatedObject(self, &kSwitcherHoldKey);
    hold.pressedTitle = pressed;
    return pressed;
}

%end

%ctor {
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:UIKeyboardWillChangeFrameNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        sKeyboardFrame = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    }];
    ApolloLog(@"[SwitcherHold] title hold hook installed");
}
