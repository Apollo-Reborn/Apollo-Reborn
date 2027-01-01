// Issues #1998 and #1999: feeding the pet, or starting a game, while another game
// was still going crashed or took the new ball away. Apollo's animations of a toy
// kept running their completions after the toy had been removed. Runs the production
// guard on animations shaped like Apollo's, with real UIKit Dynamics for the drop.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static int sLogLines = 0;
#define ApolloLog(...) do { sLogLines++; (void)[NSString stringWithFormat:__VA_ARGS__]; } while (0)

// PRODUCTION_PIXEL_PAL_TOYS

static int failures = 0;
static void Check(BOOL passed, NSString *what) {
    printf("%s: %s\n", passed ? "PASS" : "FAIL", what.UTF8String);
    if (!passed) failures++;
}

// Stands in for ThemeableWindow: a command line test can't create a window. The toy
// answers the one -window question the guard asks when an animation ends from whether
// it is inside this view, and leaves UIKit's own questions alone.
static UIView *sWindow;
static BOOL sGuardIsAsking = NO;

// The setters do what the hooks on PixelPalAddedSceneElementImageView do.
@interface TestToy : UIImageView
@end
@implementation TestToy
- (UIWindow *)window {
    if (!sGuardIsAsking) return super.window;
    sGuardIsAsking = NO;
    return [self isDescendantOfView:sWindow] ? (UIWindow *)sWindow : nil;
}
- (void)setFrame:(CGRect)frame { ApolloPalNoteAnimatedToy(self); [super setFrame:frame]; }
- (void)setTransform:(CGAffineTransform)transform { ApolloPalNoteAnimatedToy(self); [super setTransform:transform]; }
- (void)setAlpha:(CGFloat)alpha { ApolloPalNoteAnimatedToy(self); [super setAlpha:alpha]; }
@end

static TestToy *AddToy(void) {
    TestToy *toy = [[TestToy alloc] initWithFrame:CGRectMake(177, 4, 10, 10)];
    ApolloPalTrackToy(toy);
    [sWindow addSubview:toy];
    return toy;
}

// One guarded animation. Returns the completion UIKit would call when it ends.
static void (^Animate(void (^animations)(void), void (^completion)(BOOL)))(BOOL) {
    void (^body)(BOOL) = completion;
    completion = ^(BOOL finished) {
        sGuardIsAsking = NO;
        body(finished);
    };
    ApolloPalGuardToyAnimation(&animations, &completion);
    animations();
    return ^(BOOL finished) {
        sGuardIsAsking = YES;
        completion(finished);
        sGuardIsAsking = NO;
    };
}

// Apollo's last step of the ball game (sub_100052964): drop the ball.
static BOOL DropRaises(UIView *ball) {
    UIDynamicAnimator *animator = [[UIDynamicAnimator alloc] initWithReferenceView:sWindow];
    @try {
        [animator addBehavior:[[UIGravityBehavior alloc] initWithItems:@[ball]]];
    } @catch (NSException *exception) {
        return [exception.name isEqualToString:NSInvalidArgumentException];
    }
    return NO;
}

int main(void) {
    @autoreleasepool {
        sWindow = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 402, 874)];

        // What crashed: the ball is taken away during its last roll, then dropped.
        TestToy *ball = AddToy();
        __block BOOL dropped = NO, raised = NO;
        void (^rollEnded)(BOOL) = Animate(^{ ball.frame = CGRectMake(168, 4, 10, 10); }, ^(BOOL finished) {
            (void)finished;
            dropped = YES;
            raised = DropRaises(ball);
        });
        [ball removeFromSuperview];
        Check(DropRaises(ball), @"dropping a ball that was taken away raises, as in the crash reports");
        rollEnded(NO);
        Check(!dropped && !raised, @"a ball taken away mid-roll is not dropped");
        Check(sLogLines == 1, @"the dropped completion is logged");

        // The same roll when nothing interferes, and when it is only cut short.
        for (NSNumber *finished in @[@YES, @NO]) {
            TestToy *kept = AddToy();
            dropped = raised = NO;
            rollEnded = Animate(^{ kept.frame = CGRectMake(168, 4, 10, 10); }, ^(BOOL done) {
                dropped = done == finished.boolValue;
                raised = DropRaises(kept);
            });
            rollEnded(finished.boolValue);
            Check(dropped && !raised, finished.boolValue ? @"a ball that is still there is dropped when its roll ends"
                                                         : @"a ball that is still there is dropped when its roll is cut short");
            [kept removeFromSuperview];
        }

        // A heart fades, then its completion removes it and puts the pet back to idle.
        TestToy *heart = AddToy();
        __block BOOL idle = NO;
        void (^fadeEnded)(BOOL) = Animate(^{ heart.alpha = 0; }, ^(BOOL finished) {
            (void)finished;
            [heart removeFromSuperview];
            idle = YES;
        });
        fadeEnded(YES);
        Check(idle, @"a heart that fades out by itself still ends the meal");

        // A new ball replaces a heart that is still up: the old heart must not end the new
        // game, and the new ball must keep its own.
        TestToy *oldHeart = AddToy();
        idle = NO;
        fadeEnded = Animate(^{ oldHeart.alpha = 0; }, ^(BOOL finished) { (void)finished; idle = YES; });
        [oldHeart removeFromSuperview];
        TestToy *newBall = AddToy();
        __block BOOL rolledOn = NO;
        rollEnded = Animate(^{ newBall.transform = CGAffineTransformMakeRotation(1); }, ^(BOOL finished) { (void)finished; rolledOn = YES; });
        fadeEnded(NO);
        rollEnded(YES);
        Check(!idle, @"a heart that was taken away doesn't end the next game");
        Check(rolledOn, @"the new ball keeps rolling next to the old heart's leftovers");

        // An animation that starts after its toy was taken away (the pet ran to where the ball was).
        rolledOn = NO;
        Animate(^{ oldHeart.frame = CGRectZero; }, ^(BOOL finished) { (void)finished; rolledOn = YES; })(YES);
        Check(!rolledOn, @"an animation of a toy that is already gone goes no further");

        // Everything else in the app animates as before, also while toys come and go.
        UIView *other = [UIView new];
        __block BOOL otherDone = NO;
        Animate(^{ other.alpha = 0; }, ^(BOOL finished) { otherDone = finished; })(YES);
        Check(otherDone, @"a view that isn't a toy, in no window, keeps its completion");

        // An animation block that starts another animation: each keeps to its own toy.
        __block BOOL outerDone = NO, innerDone = NO;
        __block void (^innerEnded)(BOOL) = nil;
        void (^outerEnded)(BOOL) = Animate(^{
            newBall.frame = CGRectMake(10, 4, 10, 10);
            innerEnded = Animate(^{ oldHeart.alpha = 1; }, ^(BOOL finished) { innerDone = finished; });
        }, ^(BOOL finished) { outerDone = finished; });
        innerEnded(YES);
        outerEnded(YES);
        Check(outerDone && !innerDone, @"nested animations each go by their own toy");
        Check(!sPalNotingAnimatedToy && !sPalAnimatedToy, @"nothing is left noted after the animations");

        // The count that switches the guard off when no toy exists.
        NSUInteger before = sPalLiveToyCount;
        @autoreleasepool {
            TestToy *brief = AddToy();
            ApolloPalTrackToy(brief);
            Check(sPalLiveToyCount == before + 1, @"a toy is counted once, also when it is added twice");
            [brief removeFromSuperview];
        }
        Check(sPalLiveToyCount == before, @"a freed toy is no longer counted");
    }
    if (failures) printf("%d pixel pal toy test(s) failed\n", failures);
    else printf("all pixel pal toy tests passed\n");
    return failures ? 1 : 0;
}
