#import "settings/ApolloSettingsSlider.h"

#import "ApolloCommon.h"

// A recognizer that begins the moment a touch lands on the slider and does
// nothing else. Every pan that could take the drag away (Apollo's Back and
// Forward swipes, the interactive pop, the table's own scroll) is told to wait
// for it to fail, so a touch that starts on the slider can never start one of
// them. It never cancels the slider's own touches.
@interface ApolloSettingsSliderClaim : UIGestureRecognizer
// The one touch it holds for this sequence, so a second finger can neither
// re-begin it nor end it while the first is still dragging.
@property (nonatomic, weak) UITouch *claimedTouch;
@end

@implementation ApolloSettingsSliderClaim

- (instancetype)initWithTarget:(id)target action:(SEL)action {
    if ((self = [super initWithTarget:target action:action])) {
        self.cancelsTouchesInView = NO;
        self.delaysTouchesBegan = NO;
        self.delaysTouchesEnded = NO;
    }
    return self;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.state != UIGestureRecognizerStatePossible) return;
    // A disabled slider lets an ordinary swipe back through.
    UISlider *slider = [self.view isKindOfClass:[UISlider class]] ? (UISlider *)self.view : nil;
    if (slider && !slider.isEnabled) { self.state = UIGestureRecognizerStateFailed; return; }
    self.claimedTouch = touches.anyObject;
    self.state = UIGestureRecognizerStateBegan;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.claimedTouch && ![touches containsObject:self.claimedTouch]) return;
    if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged) {
        self.state = UIGestureRecognizerStateChanged;
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.claimedTouch && ![touches containsObject:self.claimedTouch]) return;
    if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged) {
        self.state = UIGestureRecognizerStateEnded;
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.claimedTouch && ![touches containsObject:self.claimedTouch]) return;
    self.state = UIGestureRecognizerStateCancelled;
}

- (void)reset {
    [super reset];
    self.claimedTouch = nil;
}

@end

// One claim for every slider of this class, moved onto whichever one a touch
// lands on. A failure requirement can't be taken back and Apollo's pans live
// as long as the app, so a claim per slider would leave one more requirement
// on each of them every time a screen with a slider is opened.
static ApolloSettingsSliderClaim *ApolloSettingsSliderSharedClaim(void) {
    static ApolloSettingsSliderClaim *claim;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ claim = [[ApolloSettingsSliderClaim alloc] initWithTarget:nil action:NULL]; });
    return claim;
}

// The pans already waiting on the claim (weak: a table's pan goes with it).
static NSHashTable<UIGestureRecognizer *> *ApolloSettingsSliderWiredPans(void) {
    static NSHashTable<UIGestureRecognizer *> *wired;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ wired = [NSHashTable weakObjectsHashTable]; });
    return wired;
}

@implementation ApolloSettingsSlider {
    BOOL _apolloTracking;     // our own tracking flag, see -isTracking
    CGFloat _grabOffset;      // finger x minus thumb center x when the thumb was grabbed
    NSNumber *_heldStop;      // the magnet or end the thumb sits on, so its tick plays once
    UISelectionFeedbackGenerator *_feedback;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _magnetRange = 0.025f;
        _feedback = [[UISelectionFeedbackGenerator alloc] init];
    }
    return self;
}

#pragma mark - Keeping the drag

- (UIViewController *)apollo_owningViewController {
    for (UIResponder *responder = self.nextResponder; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:[UIViewController class]]) return (UIViewController *)responder;
    }
    return nil;
}

// Puts the shared claim on this slider and makes every pan above it wait for
// the claim. Safe to repeat: a pan is only ever wired once.
- (void)apollo_takeClaim {
    ApolloSettingsSliderClaim *claim = ApolloSettingsSliderSharedClaim();
    if (claim.view != self) [self addGestureRecognizer:claim];

    NSHashTable<UIGestureRecognizer *> *wired = ApolloSettingsSliderWiredPans();
    NSUInteger before = wired.count;
    UIGestureRecognizer *pop = [self apollo_owningViewController].navigationController.interactivePopGestureRecognizer;
    if (pop && ![wired containsObject:pop]) {
        [pop requireGestureRecognizerToFail:claim];
        [wired addObject:pop];
    }
    // All the way up, window included: a transition pan can sit on any of
    // them. Only a touch that lands on the slider ever holds these up.
    for (UIView *view = self.superview; view; view = view.superview) {
        for (UIGestureRecognizer *recognizer in view.gestureRecognizers) {
            if (recognizer == claim || [wired containsObject:recognizer]) continue;
            BOOL panLike = [recognizer isKindOfClass:[UIPanGestureRecognizer class]] ||
                [NSStringFromClass(recognizer.class) containsString:@"ParallaxTransition"];
            if (!panLike) continue;
            [recognizer requireGestureRecognizerToFail:claim];
            [wired addObject:recognizer];
        }
    }
    if (wired.count != before) {
        ApolloLog(@"[SettingsSlider] %lu pan(s) now wait for the slider's touch", (unsigned long)wired.count);
    }
}

// Hit testing runs before the touch's recognizers are gathered, so a claim
// taken here is in time for the touch that is about to begin.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit && self.window) [self apollo_takeClaim];
    return hit;
}

// The glass thumb is a short pill; give the bar a finger-sized row to land on.
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat grow = MAX(0.0, (44.0 - CGRectGetHeight(self.bounds)) / 2.0);
    return CGRectContainsPoint(CGRectInset(self.bounds, 0.0, -grow), point);
}

// iOS 26 gives every UISlider a private fluid interaction that moves the thumb
// itself and plays a running haptic. Once the claim has begun that interaction
// can't recognize, so it is refused and the thumb is moved from the classic
// UIControl tracking calls below.
- (void)addInteraction:(id<UIInteraction>)interaction {
    if ([NSStringFromClass([interaction class]) containsString:@"FluidSliderInteraction"]) return;
    [super addInteraction:interaction];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) return;
    for (id<UIInteraction> interaction in [self.interactions copy]) {
        if ([NSStringFromClass([interaction class]) containsString:@"FluidSliderInteraction"]) {
            [self removeInteraction:interaction];
        }
    }
    [self apollo_takeClaim];
}

// With the fluid element installed, -[UISlider isTracking] reports the
// element's own drag (never ours) and -_deferFinalActions makes UIControl
// leave the touch-up to the interaction that was refused. Both go back to the
// classic sequence: begin, continue, end.
- (BOOL)isTracking {
    return _apolloTracking;
}

- (BOOL)_deferFinalActions {
    return NO;
}

#pragma mark - Tracking

- (CGFloat)apollo_thumbCenterX {
    CGRect track = [self trackRectForBounds:self.bounds];
    return CGRectGetMidX([self thumbRectForBounds:self.bounds trackRect:track value:self.value]);
}

// The value that puts the thumb's center at x. The thumb's center only
// travels the track less one thumb width, so map over that span, not the
// whole track.
- (float)apollo_valueForThumbCenterX:(CGFloat)x {
    CGRect track = [self trackRectForBounds:self.bounds];
    CGFloat low = CGRectGetMidX([self thumbRectForBounds:self.bounds trackRect:track value:self.minimumValue]);
    CGFloat high = CGRectGetMidX([self thumbRectForBounds:self.bounds trackRect:track value:self.maximumValue]);
    if (self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
        CGFloat swap = low; low = high; high = swap;
    }
    CGFloat span = high - low;
    if (fabs(span) < 1.0) return self.value;
    CGFloat fraction = MIN(1.0, MAX(0.0, (x - low) / span));
    return self.minimumValue + (float)fraction * (self.maximumValue - self.minimumValue);
}

// The stop the thumb is on at this value, nil between stops: either end of the
// track, or a magnet. The ends don't pull (0 turns the setting off on the page
// that uses this, so it has to be reached on purpose); they only tick.
- (NSNumber *)apollo_stopAtValue:(float)value {
    if (value <= self.minimumValue) return @(self.minimumValue);
    if (value >= self.maximumValue) return @(self.maximumValue);
    for (NSNumber *candidate in self.magnetValues) {
        if (candidate.floatValue == value) return candidate;
    }
    return nil;
}

- (void)apollo_moveToTouch:(UITouch *)touch {
    float value = [self apollo_valueForThumbCenterX:[touch locationInView:self].x - _grabOffset];
    for (NSNumber *candidate in self.magnetValues) {
        if (fabsf(value - candidate.floatValue) <= self.magnetRange) { value = candidate.floatValue; break; }
    }
    // One tick on arriving at a stop, none while the thumb stays on it.
    NSNumber *stop = [self apollo_stopAtValue:value];
    if (stop && ![_heldStop isEqualToNumber:stop]) {
        [_feedback selectionChanged];
        [_feedback prepare];
        ApolloLog(@"[SettingsSlider] tick at %.2f", stop.floatValue);
    }
    _heldStop = stop;
    if (value == self.value) return;
    [self setValue:value animated:NO];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
    if (self.onChange) self.onChange(self.value, NO);
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    [self apollo_takeClaim];
    _apolloTracking = YES;
    // Grabbed on the thumb: keep the finger's place on it, so the value
    // doesn't jump by the miss. On the bare track the thumb comes to the touch.
    CGFloat x = [touch locationInView:self].x;
    CGFloat thumbX = [self apollo_thumbCenterX];
    _grabOffset = fabs(x - thumbX) <= 22.0 ? x - thumbX : 0.0;
    // A thumb already resting on a stop doesn't tick again for being touched.
    _heldStop = [self apollo_stopAtValue:self.value];
    [_feedback prepare];
    [self apollo_moveToTouch:touch];
    return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    [self apollo_moveToTouch:touch];
    return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    [super endTrackingWithTouch:touch withEvent:event];
    if (touch) [self apollo_moveToTouch:touch];
    [self apollo_settle];
}

// A cancelled touch keeps the value the drag had reached.
- (void)cancelTrackingWithEvent:(UIEvent *)event {
    [super cancelTrackingWithEvent:event];
    [self apollo_settle];
}

- (void)apollo_settle {
    if (!_apolloTracking) return;
    _apolloTracking = NO;
    if (self.onChange) self.onChange(self.value, YES);
}

@end
