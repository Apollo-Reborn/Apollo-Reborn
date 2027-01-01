#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// A message thread, its list and its reply bar, reduced to what the fixes read.
typedef struct { CGFloat top, left, bottom, right; } UIEdgeInsets;
static NSNotificationName const UIKeyboardDidShowNotification = @"UIKeyboardDidShowNotification";

@interface UIView : NSObject
@property(nonatomic, strong) NSArray<UIView *> *subviews;
@property(nonatomic) BOOL isFirstResponder;
- (BOOL)becomeFirstResponder;
- (BOOL)resignFirstResponder;
@end
@interface UIScrollView : UIView
@property(nonatomic) CGPoint contentOffset;
@property(nonatomic) UIEdgeInsets adjustedContentInset;
@property(nonatomic) BOOL tracking, dragging, decelerating;
- (void)setContentOffset:(CGPoint)offset animated:(BOOL)animated;
@end
@implementation UIScrollView
- (void)setContentOffset:(CGPoint)offset animated:(__unused BOOL)animated { self.contentOffset = offset; }
@end
@interface _TtC6Apollo13InputTextView : UIView @end
@implementation _TtC6Apollo13InputTextView @end
@interface UIViewController : NSObject
@property(nonatomic, strong) UIView *inputAccessoryView;
@property(nonatomic, strong) UIViewController *presentedViewController;
@property(nonatomic, strong) UIScrollView *list;
@property(nonatomic) BOOL isFirstResponder;
@property(nonatomic) NSUInteger reloads;
- (BOOL)becomeFirstResponder;
- (void)reloadInputViews;
@end
@interface UITabBarController : UIViewController
@property(nonatomic, strong) UIViewController *openThread;
@end
@implementation UITabBarController @end

// One first responder at a time, as in UIKit.
static __weak id sResponder;
static BOOL Focus(id next) {
    [sResponder setIsFirstResponder:NO];
    sResponder = next;
    [next setIsFirstResponder:YES];
    return YES;
}
@implementation UIView
- (BOOL)becomeFirstResponder { return Focus(self); }
- (BOOL)resignFirstResponder { if (self.isFirstResponder) Focus(nil); return YES; }
@end
@implementation UIViewController
- (BOOL)becomeFirstResponder { return Focus(self); }
- (void)reloadInputViews { self.reloads++; }
@end

static BOOL sInsetFixOn = YES;
static BOOL ApolloMessagesKeyboardInsetEnabled(void) { return sInsetFixOn; }
static UIScrollView *ApolloMessagesCollectionView(UIViewController *controller) { return controller.list; }
static UIViewController *ApolloDuoOpenMessageThread(UITabBarController *tabs) { return tabs.openThread; }
static NSUInteger sMeasured;
static void ApolloMessagesMeasureReplyBar(UIViewController *thread) { if (thread) sMeasured++; }
#define ApolloLog(...) do { } while (0)
static NSMutableArray<dispatch_block_t> *sLater;
#undef dispatch_after
#define dispatch_after(when, queue, ...) [sLater addObject:[__VA_ARGS__ copy]]
// INCLUDE_PRODUCTION_THREAD_HELPERS

static NSUInteger checks;
static void Check(BOOL valid, NSString *message) {
    checks++;
    if (!valid) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}
// Where the list ends up after the keyboard handler left it at `offset`, with the
// newest message at -124 (drawn upside down, so that is the start of the list).
static CGFloat Settled(CGFloat offset, BOOL tracking, BOOL dragging, BOOL decelerating) {
    UIViewController *thread = [UIViewController new];
    thread.list = [UIScrollView new];
    thread.list.adjustedContentInset = (UIEdgeInsets){ 124, 0, 0, 0 };
    thread.list.contentOffset = CGPointMake(0, offset);
    thread.list.tracking = tracking;
    thread.list.dragging = dragging;
    thread.list.decelerating = decelerating;
    ApolloMessagesKeepListInRange(thread);
    return thread.list.contentOffset.y;
}
// An open thread whose reply bar holds the message field one level down.
static UITabBarController *Thread(_TtC6Apollo13InputTextView **field) {
    UITabBarController *tabs = [UITabBarController new];
    tabs.openThread = [UIViewController new];
    UIView *bar = [UIView new], *row = [UIView new];
    *field = [_TtC6Apollo13InputTextView new];
    row.subviews = @[[UIView new], *field];
    bar.subviews = @[row];
    tabs.openThread.inputAccessoryView = bar;
    Focus(nil);
    sMeasured = 0;
    sLater = [NSMutableArray array];
    sDuoFoldTypingField = nil;
    return tabs;
}

int main(void) {
    @autoreleasepool {
        // Tapping the message field blanked the thread: the moves for one keyboard added up.
        Check(Settled(-924, NO, NO, NO) == -124, @"a thread left past its newest message goes back to it");
        Check(Settled(-124, NO, NO, NO) == -124, @"a thread at its newest message stays");
        Check(Settled(-124.3, NO, NO, NO) == -124.3, @"a rounding difference is left alone");
        Check(Settled(588, NO, NO, NO) == 588, @"a thread part-way up stays where it is");
        Check(Settled(-180, YES, NO, NO) == -180, @"a finger on the list keeps it");
        Check(Settled(-180, NO, YES, NO) == -180, @"a pull past the newest message is the reader's");
        Check(Settled(-180, NO, NO, YES) == -180, @"and so is its bounce back");
        sInsetFixOn = NO;
        Check(Settled(-924, NO, NO, NO) == -924, @"iOS before 26 keeps its own handling");
        sInsetFixOn = YES;
        ApolloMessagesKeepListInRange([UIViewController new]);

        // A fold keeps the thread's old input views, and the next tap lost the bar.
        _TtC6Apollo13InputTextView *field = nil;
        UITabBarController *tabs = Thread(&field);
        Focus(tabs.openThread);
        Check(ApolloDuoRefreshReplyBar(tabs) > 0 && tabs.openThread.reloads == 1, @"the bar is read again after a fold");
        Check(tabs.openThread.isFirstResponder && !field.isFirstResponder, @"without opening the keyboard by itself");

        tabs = Thread(&field);
        Focus(field);
        ApolloDuoRefreshReplyBar(tabs);
        Check(tabs.openThread.reloads == 1 && tabs.openThread.isFirstResponder && !field.isFirstResponder,
              @"a field left focused with no keyboard up gives it back to the thread");

        tabs = Thread(&field);
        Focus(tabs.openThread);
        sDuoFoldTypingField = field;
        NSTimeInterval typing = ApolloDuoRefreshReplyBar(tabs);
        Check(tabs.openThread.reloads == 1 && field.isFirstResponder, @"typing goes on after the fold");
        Check(typing > 2.0 && sLater.count == 1, @"the thread's place is held until the keyboard is back");
        [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardDidShowNotification object:nil];
        Check(sMeasured == 1, @"the bar is measured when the keyboard is up");
        sLater.firstObject();
        Check(sMeasured == 2, @"and once more at the end");
        [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardDidShowNotification object:nil];
        Check(sMeasured == 2, @"then no longer");
        Check(sDuoFoldTypingField == nil, @"the next fold starts afresh");

        // Cases that look alike and must be left alone.
        _TtC6Apollo13InputTextView *other = [_TtC6Apollo13InputTextView new];
        tabs = Thread(&field);
        Focus(tabs.openThread);
        sDuoFoldTypingField = other;
        ApolloDuoRefreshReplyBar(tabs);
        Check(!field.isFirstResponder, @"typing in another thread does not open the keyboard in this one");

        tabs = Thread(&field);
        Focus(tabs.openThread);
        sDuoFoldTypingField = field;
        tabs.openThread.presentedViewController = [UIViewController new];
        Check(ApolloDuoRefreshReplyBar(tabs) == 0 && tabs.openThread.reloads == 0, @"a sheet over the thread is left alone");

        tabs = Thread(&field);
        UIView *elsewhere = [UIView new];
        Focus(elsewhere);
        Check(ApolloDuoRefreshReplyBar(tabs) == 0 && elsewhere.isFirstResponder, @"another field keeps the keyboard");

        tabs = Thread(&field);
        tabs.openThread = nil;
        Check(ApolloDuoRefreshReplyBar(tabs) == 0, @"no thread open, nothing to do");
        printf("PASS: %lu message thread checks\n", (unsigned long)checks);
    }
    return 0;
}
