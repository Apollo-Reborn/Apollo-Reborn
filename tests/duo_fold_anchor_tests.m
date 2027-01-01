#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Only UIKit's table and pan plumbing is doubled. The runner inserts the
// shipping fold-anchor capture/restore code from src/ApolloDuoRail.xm.
typedef struct { CGFloat top, left, bottom, right; } UIEdgeInsets;
typedef NS_ENUM(NSInteger, UIGestureRecognizerState) {
    UIGestureRecognizerStatePossible,
    UIGestureRecognizerStateBegan,
    UIGestureRecognizerStateChanged,
    UIGestureRecognizerStateEnded,
    UIGestureRecognizerStateCancelled,
    UIGestureRecognizerStateFailed,
};

@interface NSIndexPath (DuoFoldAnchorTests)
+ (instancetype)indexPathForRow:(NSInteger)row inSection:(NSInteger)section;
@property(nonatomic, readonly) NSInteger row;
@property(nonatomic, readonly) NSInteger item;
@property(nonatomic, readonly) NSInteger section;
@end
@implementation NSIndexPath (DuoFoldAnchorTests)
+ (instancetype)indexPathForRow:(NSInteger)row inSection:(NSInteger)section {
    NSUInteger indexes[2] = {(NSUInteger)section, (NSUInteger)row};
    return [self indexPathWithIndexes:indexes length:2];
}
- (NSInteger)section { return (NSInteger)[self indexAtPosition:0]; }
- (NSInteger)row { return (NSInteger)[self indexAtPosition:1]; }
- (NSInteger)item { return self.row; }
@end

@interface UIView : NSObject @end
@implementation UIView @end

@interface UIPanGestureRecognizer : NSObject
@property(nonatomic) UIGestureRecognizerState state;
@property(nonatomic, weak) UIView *view;
@property(nonatomic, strong) NSMutableArray<NSArray *> *targets;
- (void)addTarget:(id)target action:(SEL)action;
- (void)deliver:(UIGestureRecognizerState)state;
@end
@implementation UIPanGestureRecognizer
- (void)addTarget:(id)target action:(SEL)action {
    if (!self.targets) self.targets = [NSMutableArray array];
    NSArray *pair = @[target, NSStringFromSelector(action)];
    // UIKit ignores a target-action pair that was already added.
    if (![self.targets containsObject:pair]) [self.targets addObject:pair];
}
- (void)deliver:(UIGestureRecognizerState)state {
    self.state = state;
    for (NSArray *pair in [self.targets copy]) {
        ((void (*)(id, SEL, id))objc_msgSend)(pair[0], NSSelectorFromString(pair[1]), self);
    }
}
@end

@interface UIScrollView : UIView
@property(nonatomic, strong) id window;
@property(nonatomic) CGPoint contentOffset;
@property(nonatomic) UIEdgeInsets adjustedContentInset;
@property(nonatomic) CGRect bounds;
@property(nonatomic, readonly) CGSize contentSize;
@property(nonatomic, copy) NSArray<NSNumber *> *rowHeights;
// A grouped table's section header above the first row (0 in a feed).
@property(nonatomic) CGFloat headerHeight;
@property(nonatomic, getter=isDragging) BOOL dragging;
@property(nonatomic, getter=isDecelerating) BOOL decelerating;
@property(nonatomic, getter=isTracking) BOOL tracking;
@property(nonatomic, strong) UIPanGestureRecognizer *panGestureRecognizer;
- (void)setContentOffset:(CGPoint)offset animated:(BOOL)animated;
- (void)layoutIfNeeded;
@end
@implementation UIScrollView
- (instancetype)init {
    if ((self = [super init])) {
        _panGestureRecognizer = [UIPanGestureRecognizer new];
        _panGestureRecognizer.view = self;
        _bounds = CGRectMake(0, 0, 400, 800);
    }
    return self;
}
- (CGSize)contentSize {
    CGFloat height = self.headerHeight;
    for (NSNumber *value in self.rowHeights) height += value.doubleValue;
    return CGSizeMake(CGRectGetWidth(self.bounds), height);
}
- (void)setContentOffset:(CGPoint)offset animated:(__unused BOOL)animated { self.contentOffset = offset; }
- (void)layoutIfNeeded {}
- (void)waitUntilAllUpdatesAreCommitted {}
@end

@interface UITableView : UIScrollView @end
@implementation UITableView
- (CGRect)rectForRowAtIndexPath:(NSIndexPath *)path {
    CGFloat y = self.headerHeight;
    for (NSInteger row = 0; row < path.row; row++) y += self.rowHeights[(NSUInteger)row].doubleValue;
    return CGRectMake(0, y, CGRectGetWidth(self.bounds), self.rowHeights[(NSUInteger)path.row].doubleValue);
}
- (NSArray<NSIndexPath *> *)indexPathsForVisibleRows {
    CGFloat top = self.contentOffset.y + self.adjustedContentInset.top;
    CGFloat bottom = self.contentOffset.y + CGRectGetHeight(self.bounds);
    NSMutableArray *rows = [NSMutableArray array];
    for (NSInteger row = 0; row < (NSInteger)self.rowHeights.count; row++) {
        CGRect rect = [self rectForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]];
        if (CGRectGetMaxY(rect) > top && CGRectGetMinY(rect) < bottom)
            [rows addObject:[NSIndexPath indexPathForRow:row inSection:0]];
    }
    return rows;
}
- (NSInteger)numberOfSections { return 1; }
- (NSInteger)numberOfRowsInSection:(__unused NSInteger)section { return (NSInteger)self.rowHeights.count; }
@end

// A message thread: one section per message, each holding one item, as in
// MessageKit. The visible items come back in no particular order.
@interface UICollectionViewLayoutAttributes : NSObject
@property(nonatomic) CGRect frame;
@end
@implementation UICollectionViewLayoutAttributes @end

@interface UICollectionView : UIScrollView @end
@implementation UICollectionView
- (UICollectionViewLayoutAttributes *)layoutAttributesForItemAtIndexPath:(NSIndexPath *)path {
    CGFloat y = 0;
    for (NSInteger message = 0; message < path.section; message++) y += self.rowHeights[(NSUInteger)message].doubleValue;
    UICollectionViewLayoutAttributes *attributes = [UICollectionViewLayoutAttributes new];
    attributes.frame = CGRectMake(0, y, CGRectGetWidth(self.bounds), self.rowHeights[(NSUInteger)path.section].doubleValue);
    return attributes;
}
- (NSArray<NSIndexPath *> *)indexPathsForVisibleItems {
    CGRect visible = self.bounds;
    visible.origin = self.contentOffset;
    NSMutableArray *paths = [NSMutableArray array];
    for (NSInteger message = (NSInteger)self.rowHeights.count - 1; message >= 0; message--) {
        NSIndexPath *path = [NSIndexPath indexPathForRow:0 inSection:message];
        if (CGRectIntersectsRect([self layoutAttributesForItemAtIndexPath:path].frame, visible)) [paths addObject:path];
    }
    return paths;
}
- (NSInteger)numberOfSections { return (NSInteger)self.rowHeights.count; }
- (NSInteger)numberOfItemsInSection:(__unused NSInteger)section { return 1; }
@end

#define ApolloLog(...) ((void)0)

// INCLUDE_PRODUCTION_FOLD_ANCHOR

static unsigned checks;
static void Check(BOOL condition, NSString *message) {
    checks++;
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}

static NSArray<NSNumber *> *Rows(CGFloat height) {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger index = 0; index < 200; index++) [rows addObject:@(height)];
    return rows;
}

// Folded rows are 100pt; 520pt down shows 20% of row 5. Unfolding rewraps
// them to 60pt, and media then settles them to 50pt a beat later.
static UITableView *FoldedTable(void) {
    UITableView *table = [UITableView new];
    table.window = NSNull.null;
    table.rowHeights = Rows(100);
    table.contentOffset = CGPointMake(0, 520);
    ApolloDuoCaptureFoldAnchor(table);
    table.rowHeights = Rows(60);
    return table;
}

// The same fold on a message thread of 20 messages: 100pt each on the cover,
// 50pt each on the open display, which is also shorter than the cover.
static void LayOut(UICollectionView *thread, BOOL open) {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger index = 0; index < 20; index++) [rows addObject:open ? @50 : @100];
    thread.rowHeights = rows;
    thread.bounds = CGRectMake(0, 0, open ? 800 : 400, open ? 500 : 600);
}
static void Fold(UICollectionView *thread, BOOL open) {
    ApolloDuoCaptureFoldAnchor(thread);
    LayOut(thread, open);
    ApolloDuoRestoreFoldAnchor(thread, NO);
    ApolloDuoRestoreFoldAnchor(thread, YES);
}
static UICollectionView *Thread(CGFloat offset) {
    UICollectionView *thread = [UICollectionView new];
    thread.window = NSNull.null;
    LayOut(thread, NO);
    thread.contentOffset = CGPointMake(0, offset);
    return thread;
}

int main(void) {
    @autoreleasepool {
        UITableView *table = FoldedTable();
        ApolloDuoRestoreFoldAnchor(table, NO);
        Check(fabs(table.contentOffset.y - 312) < 0.01, @"first pass keeps the same row in view after the fold");
        table.rowHeights = Rows(50);
        ApolloDuoRestoreFoldAnchor(table, YES);
        Check(fabs(table.contentOffset.y - 260) < 0.01, @"final pass follows rows that settled a beat later");

        table = FoldedTable();
        ApolloDuoRestoreFoldAnchor(table, NO);
        // The reader scrolls before the settle pass and lifts without a fling.
        [table.panGestureRecognizer deliver:UIGestureRecognizerStateBegan];
        table.contentOffset = CGPointMake(0, 700);
        [table.panGestureRecognizer deliver:UIGestureRecognizerStateEnded];
        table.rowHeights = Rows(50);
        ApolloDuoRestoreFoldAnchor(table, YES);
        Check(fabs(table.contentOffset.y - 700) < 0.01, @"a finished scroll inside the settle window is not undone");

        table = FoldedTable();
        // A scroll that starts while UIKit is still resizing also wins.
        [table.panGestureRecognizer deliver:UIGestureRecognizerStateBegan];
        table.contentOffset = CGPointMake(0, 640);
        [table.panGestureRecognizer deliver:UIGestureRecognizerStateEnded];
        ApolloDuoRestoreFoldAnchor(table, NO);
        ApolloDuoRestoreFoldAnchor(table, YES);
        Check(fabs(table.contentOffset.y - 640) < 0.01, @"a scroll during the transition is not undone by either pass");

        table = FoldedTable();
        // Gesture changes other than a new scroll leave the anchor in place.
        [table.panGestureRecognizer deliver:UIGestureRecognizerStateFailed];
        ApolloDuoRestoreFoldAnchor(table, NO);
        Check(fabs(table.contentOffset.y - 312) < 0.01, @"a pan that never began does not drop the anchor");

        table = FoldedTable();
        table.rowHeights = Rows(100);
        table.contentOffset = CGPointMake(0, 520);
        ApolloDuoCaptureFoldAnchor(table);
        Check(table.panGestureRecognizer.targets.count <= 1, @"repeated folds observe the pan once");
        table.rowHeights = Rows(60);
        ApolloDuoRestoreFoldAnchor(table, NO);
        Check(fabs(table.contentOffset.y - 312) < 0.01, @"a repeated capture still restores");

        // A grouped Settings table resting on the header above its first row:
        // the row keeps its distance from the top edge when the rows rewrap.
        table = [UITableView new];
        table.window = NSNull.null;
        table.headerHeight = 40;
        table.rowHeights = Rows(50);
        table.contentOffset = CGPointMake(0, 10);
        ApolloDuoCaptureFoldAnchor(table);
        table.rowHeights = Rows(44);
        ApolloDuoRestoreFoldAnchor(table, NO);
        Check(fabs(table.contentOffset.y - 10) < 0.01, @"a table resting on a section header stays on it");

        // The same table at its very top stays at the top.
        table.contentOffset = CGPointZero;
        ApolloDuoCaptureFoldAnchor(table);
        table.rowHeights = Rows(60);
        ApolloDuoRestoreFoldAnchor(table, YES);
        Check(fabs(table.contentOffset.y) < 0.01, @"a table at its top stays at its top");

        // A thread at its top beside the Post & Comments column: the media row
        // above its title has no height there, and gets it back on the cover.
        NSMutableArray<NSNumber *> *thread = [Rows(60) mutableCopy];
        thread[0] = @0;
        table = [UITableView new];
        table.window = NSNull.null;
        table.rowHeights = thread;
        table.adjustedContentInset = (UIEdgeInsets){100, 0, 0, 0};
        table.contentOffset = CGPointMake(0, -100);
        ApolloDuoCaptureFoldAnchor(table);
        thread[0] = @300;
        table.rowHeights = thread;
        ApolloDuoRestoreFoldAnchor(table, YES);
        Check(fabs(table.contentOffset.y + 100) < 0.01, @"a thread at its top shows the post again, not the row below it");

        // Scrolled into the comments, the same thread keeps its comment.
        thread[0] = @0;
        table.rowHeights = thread;
        table.contentOffset = CGPointMake(0, 530);
        ApolloDuoCaptureFoldAnchor(table);
        thread[0] = @300;
        table.rowHeights = thread;
        ApolloDuoRestoreFoldAnchor(table, YES);
        Check(fabs(table.contentOffset.y - 830) < 0.01, @"a thread read past its post keeps its comment");

        // Message threads, drawn upside down: they start at the newest message and end
        // at the oldest. Message 6, half past the edge, stays there both ways.
        UICollectionView *messages = Thread(650);
        Fold(messages, YES);
        Check(fabs(messages.contentOffset.y - 325) < 0.01, @"unfolding keeps the message at the edge");
        Fold(messages, NO);
        Check(fabs(messages.contentOffset.y - 650) < 0.01, @"folding back keeps it too");

        // At the newest message, the thread stays at the newest message.
        messages = Thread(0);
        Fold(messages, YES);
        Check(fabs(messages.contentOffset.y) < 0.01, @"a thread at its newest message unfolds there");
        Fold(messages, NO);
        Check(fabs(messages.contentOffset.y) < 0.01, @"and folds back there");

        // Also when the open display shows all of it, which is its oldest end too.
        messages = Thread(0);
        messages.rowHeights = @[@50, @50, @50, @50, @50, @50, @50, @50];
        messages.bounds = CGRectMake(0, 0, 800, 500);
        ApolloDuoCaptureFoldAnchor(messages);
        messages.rowHeights = @[@100, @100, @100, @100, @100, @100, @100, @100];
        messages.bounds = CGRectMake(0, 0, 400, 600);
        ApolloDuoRestoreFoldAnchor(messages, YES);
        Check(fabs(messages.contentOffset.y) < 0.01, @"a thread that fits on the open display folds to its newest message");

        // At the oldest message, it stays at the oldest message.
        messages = Thread(1400);
        Fold(messages, YES);
        Check(fabs(messages.contentOffset.y - 500) < 0.01, @"a thread at its end unfolds at its end");
        Fold(messages, NO);
        Check(fabs(messages.contentOffset.y - 1400) < 0.01, @"and folds back at its end");

        // Message 12 can't reach the edge of the open display: the thread ends
        // first. Folding back still finds it, however many folds later.
        messages = Thread(1200);
        Fold(messages, YES);
        Check(fabs(messages.contentOffset.y - 500) < 0.01, @"a thread near its end stops at its end when opened");
        Fold(messages, YES);
        Fold(messages, NO);
        Check(fabs(messages.contentOffset.y - 1200) < 0.01, @"and folds back to the message that was being read");

        // Scrolled on the open display in between: the new place counts.
        messages = Thread(1200);
        Fold(messages, YES);
        messages.contentOffset = CGPointMake(0, 150);
        Fold(messages, NO);
        Check(fabs(messages.contentOffset.y - 300) < 0.01, @"a scroll on the open display replaces the old place");

        // So does a new message, which Apollo scrolls to.
        messages = Thread(1200);
        Fold(messages, YES);
        messages.rowHeights = [messages.rowHeights arrayByAddingObject:@50];
        messages.contentOffset = CGPointMake(0, 550);
        ApolloDuoCaptureFoldAnchor(messages);
        NSArray *longer = [Thread(0).rowHeights arrayByAddingObject:@100];
        messages.rowHeights = longer;
        messages.bounds = CGRectMake(0, 0, 400, 600);
        ApolloDuoRestoreFoldAnchor(messages, YES);
        Check(fabs(messages.contentOffset.y - 1500) < 0.01, @"a message sent on the open display is still in view");

        // So does one sent while the fold is still settling.
        messages = Thread(1200);
        ApolloDuoCaptureFoldAnchor(messages);
        LayOut(messages, YES);
        messages.rowHeights = [messages.rowHeights arrayByAddingObject:@50];
        messages.contentOffset = CGPointZero;
        ApolloDuoRestoreFoldAnchor(messages, YES);
        Check(fabs(messages.contentOffset.y) < 0.01, @"a message sent during the fold is not scrolled away from");

        // A thread that lost messages in the meantime is left alone.
        messages = Thread(650);
        ApolloDuoCaptureFoldAnchor(messages);
        messages.rowHeights = @[@50, @50];
        messages.contentOffset = CGPointZero;
        ApolloDuoRestoreFoldAnchor(messages, YES);
        Check(fabs(messages.contentOffset.y) < 0.01, @"a message that is gone moves nothing");
    }
    printf("duo fold anchor tests: %u checks passed\n", checks);
    return 0;
}
