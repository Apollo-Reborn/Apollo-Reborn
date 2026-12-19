// ApolloHolidayEffects — Reborn Themes > Holiday effects.
//
//   - Crystal Loader: Apollo's loading spinners (list loading views, the
//     comments, More Comments and next-page cells, the media viewer) draw in a
//     clear color and an ice-blue snowflake turns in their place. It sits
//     inside the spinner, so whatever hides, fades or stops the spinner does
//     the same to the snowflake. Pull to refresh draws the flake an arm at a
//     time as the pull goes on. Other system spinners are left alone.
//   - Candy Cane Threads: each comment's thread line becomes a striped cane
//     that hooks over at the top, red, green or gold by reply level. Apollo's
//     own line color is set aside and put back when the setting goes off.
//   - Peppermint Jump Button: the button that jumps to the next comment shows a
//     peppermint over Apollo's circle. With new comment navigation on, the
//     peppermint says NEW (ApolloCommentNavigator hides its own caption).
//   - Holly Flairs: a sprig of holly hangs over the top left corner of every
//     flair. It's a layer on the flair, so it never takes a touch.
//
// None of these change Apollo's layout: they only draw on layers Apollo has
// already placed.

#import "ApolloHolidayEffects.h"

#import <objc/message.h>
#import <objc/runtime.h>

#import "ApolloClasses.h"
#import "ApolloCommentNavigator.h"
#import "ApolloCommon.h"
#import "ApolloHolidayArt.h"
#import "ApolloState.h"
#import "ApolloSwiftRuntime.h"
#import "UserDefaultConstants.h"

#define HolidayEffectsLog(fmt, ...) ApolloLog(@"[HolidayEffects] " fmt, ##__VA_ARGS__)

static BOOL HolidayIsDark(UITraitCollection *traits) {
    return traits.userInterfaceStyle == UIUserInterfaceStyleDark;
}

static void HolidayTrack(NSHashTable *__strong *table, id object) {
    if (!object) return;
    if (!*table) *table = [NSHashTable weakObjectsHashTable];
    [*table addObject:object];
}

// Nil for a layer-backed node, which has no view.
static UIView *HolidayNodeView(id node) {
    if ([node respondsToSelector:@selector(isLayerBacked)] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(node, @selector(isLayerBacked))) return nil;
    id view = ApolloSendObject(node, @selector(view));
    return [view isKindOfClass:UIView.class] ? view : nil;
}

static CALayer *HolidayNodeLayer(id node) {
    if (![node respondsToSelector:@selector(isNodeLoaded)] ||
        !((BOOL (*)(id, SEL))objc_msgSend)(node, @selector(isNodeLoaded))) return nil;
    id layer = ApolloSendObject(node, @selector(layer));
    return [layer isKindOfClass:CALayer.class] ? layer : nil;
}

static long long HolidayDepth(id model) {
    if (![model respondsToSelector:@selector(depth)]) return 0;
    return ((long long (*)(id, SEL))objc_msgSend)(model, @selector(depth));
}

#pragma mark - Crystal Loader

static char kCrystalViewKey;
static char kCrystalColorKey;
static NSString *const kCrystalSpinKey = @"ApolloHolidayCrystalSpin";
static NSHashTable<UIActivityIndicatorView *> *sCrystalSpinners;
// While a spinner is ours, -setColor: stores Apollo's color here instead.
static BOOL sCrystalSettingColor;

static CGFloat HolidayCrystalSide(UIActivityIndicatorView *spinner) {
    // The spokes are drawn at the style's intrinsic size; Apollo's list
    // loading view stretches the spinner's bounds far past that.
    CGSize intrinsic = spinner.intrinsicContentSize;
    CGFloat side = MIN(intrinsic.width, intrinsic.height);
    CGSize bounds = spinner.bounds.size;
    CGFloat available = MIN(bounds.width, bounds.height);
    if (side <= 0) side = available;
    else if (available > 0) side = MIN(side, available);
    if (side <= 0) side = 20;
    // The flake fills about 85% of its square; match the spinner's own reach.
    return round(side * 1.2);
}

static void HolidayCrystalSpin(UIImageView *flake, BOOL spin) {
    CALayer *layer = flake.layer;
    if (!spin || UIAccessibilityIsReduceMotionEnabled()) {
        [layer removeAnimationForKey:kCrystalSpinKey];
        return;
    }
    if ([layer animationForKey:kCrystalSpinKey]) return;
    CABasicAnimation *rotation = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    rotation.fromValue = @0;
    rotation.toValue = @(2 * M_PI);
    rotation.duration = 2.6;
    rotation.repeatCount = HUGE_VALF;
    // Keep turning after the app comes back from the background.
    rotation.removedOnCompletion = NO;
    [layer addAnimation:rotation forKey:kCrystalSpinKey];
}

static char kCrystalApolloKey;

// Whether a spinner is one of Apollo's loaders: the list loading view's
// AutoThemedSpinner, a loading cell's spinner (the node's own view, or a
// subview of the cell's), or the media viewer's.
static BOOL HolidayCrystalIsApolloSpinner(UIActivityIndicatorView *spinner) {
    if (ApolloClassAutoThemedSpinner && [spinner isKindOfClass:ApolloClassAutoThemedSpinner]) return YES;
    Class cells[] = { ApolloClassSpinnerCellNode, ApolloClassMoreCommentsCellNode, ApolloClassLoadNextPageCellNode };
    UIView *view = spinner.superview;
    for (int depth = 0; view && depth < 3; depth++, view = view.superview) {
        id node = ApolloSendObject(view, @selector(asyncdisplaykit_node));
        if (!node) continue;
        for (size_t i = 0; i < sizeof(cells) / sizeof(cells[0]); i++) {
            if (cells[i] && [node isKindOfClass:cells[i]]) return YES;
        }
    }
    if (ApolloClassMediaViewerController) {
        UIResponder *responder = spinner.nextResponder;
        for (int depth = 0; responder && depth < 6; depth++, responder = responder.nextResponder) {
            if ([responder isKindOfClass:ApolloClassMediaViewerController]) return YES;
        }
    }
    return NO;
}

// Decided each time the spinner joins a window; cells are reused.
static BOOL HolidayCrystalOwnsSpinner(UIActivityIndicatorView *spinner) {
    return [objc_getAssociatedObject(spinner, &kCrystalApolloKey) boolValue];
}

static void HolidayCrystalApply(UIActivityIndicatorView *spinner) {
    HolidayTrack(&sCrystalSpinners, spinner);
    UIImageView *flake = objc_getAssociatedObject(spinner, &kCrystalViewKey);
    if (!sHolidayCrystalLoaderEnabled || !HolidayCrystalOwnsSpinner(spinner)) {
        if (!flake) return;
        [flake removeFromSuperview];
        objc_setAssociatedObject(spinner, &kCrystalViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIColor *original = objc_getAssociatedObject(spinner, &kCrystalColorKey);
        objc_setAssociatedObject(spinner, &kCrystalColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        sCrystalSettingColor = YES;
        spinner.color = original;
        sCrystalSettingColor = NO;
        return;
    }
    if (!flake) {
        objc_setAssociatedObject(spinner, &kCrystalColorKey, spinner.color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        sCrystalSettingColor = YES;
        spinner.color = UIColor.clearColor;
        sCrystalSettingColor = NO;
        flake = [UIImageView new];
        flake.userInteractionEnabled = NO;
        flake.isAccessibilityElement = NO;
        [spinner addSubview:flake];
        objc_setAssociatedObject(spinner, &kCrystalViewKey, flake, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CGFloat side = HolidayCrystalSide(spinner);
    if (flake.image.size.width != side) flake.image = ApolloHolidayCrystalImage(side);
    flake.bounds = CGRectMake(0, 0, side, side);
    flake.center = CGPointMake(CGRectGetMidX(spinner.bounds), CGRectGetMidY(spinner.bounds));
    HolidayCrystalSpin(flake, spinner.isAnimating && spinner.window != nil);
}

static void HolidayCrystalRefreshAll(void) {
    for (UIActivityIndicatorView *spinner in sCrystalSpinners.allObjects) HolidayCrystalApply(spinner);
}

#pragma mark Pull to refresh

// UIRefreshControl's spinner is a replicator of one tick, its ticks showing
// one by one as the pull goes on. Here the replicator is hidden and a flake
// in the same spot grows an arm for every sixth of the pull, then turns while
// the refresh runs. It sits in UIKit's container, so the reveal, bloom and
// fade UIKit plays on the spinner play on the flake.

@interface ApolloHolidayRefreshFlake : NSObject
@property (nonatomic, strong) UIImageView *flake;
@property (nonatomic, weak) UIView *replicator;
@property (nonatomic) NSInteger arms;
@end

@implementation ApolloHolidayRefreshFlake
@end

static char kRefreshFlakeKey;
static NSHashTable<UIView *> *sRefreshContents;  // main thread only
static const CGFloat kRefreshFlakeSide = 30;

static UIView *HolidayRefreshReplicator(UIView *content) {
    for (UIView *container in content.subviews) {
        for (UIView *view in container.subviews) {
            if ([view.layer isKindOfClass:CAReplicatorLayer.class]) return view;
        }
    }
    return nil;
}

static UIRefreshControl *HolidayRefreshControl(UIView *content) {
    UIView *view = content.superview;
    return [view isKindOfClass:UIRefreshControl.class] ? (UIRefreshControl *)view : nil;
}

// How much of the pull is done, 0 to 1. UIKit's own reading of it; a full
// flake if it isn't there.
static CGFloat HolidayRefreshProgress(UIView *content) {
    if (![content respondsToSelector:@selector(_percentageShowing)]) return 1;
    double value = ((double (*)(id, SEL))objc_msgSend)(content, @selector(_percentageShowing));
    return isfinite(value) ? MAX(0, MIN(value, 1)) : 1;
}

static void HolidayRefreshRemove(UIView *content) {
    ApolloHolidayRefreshFlake *state = objc_getAssociatedObject(content, &kRefreshFlakeKey);
    if (!state) return;
    [state.flake removeFromSuperview];
    state.replicator.hidden = NO;
    objc_setAssociatedObject(content, &kRefreshFlakeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void HolidayRefreshApply(UIView *content) {
    HolidayTrack(&sRefreshContents, content);
    if (!sHolidayCrystalLoaderEnabled) {
        HolidayRefreshRemove(content);
        return;
    }
    UIView *replicator = HolidayRefreshReplicator(content);
    if (!replicator) return;
    ApolloHolidayRefreshFlake *state = objc_getAssociatedObject(content, &kRefreshFlakeKey);
    if (state && state.replicator != replicator) {
        HolidayRefreshRemove(content);
        state = nil;
    }
    if (!state) {
        state = [ApolloHolidayRefreshFlake new];
        state.replicator = replicator;
        state.arms = -1;
        state.flake = [UIImageView new];
        state.flake.userInteractionEnabled = NO;
        state.flake.isAccessibilityElement = NO;
        objc_setAssociatedObject(content, &kRefreshFlakeKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIView *container = replicator.superview;
    if (state.flake.superview != container) [container addSubview:state.flake];
    replicator.hidden = YES;
    state.flake.bounds = CGRectMake(0, 0, kRefreshFlakeSide, kRefreshFlakeSide);
    state.flake.center = CGPointMake(CGRectGetMidX(replicator.frame), CGRectGetMidY(replicator.frame));

    BOOL refreshing = HolidayRefreshControl(content).isRefreshing;
    NSInteger arms = refreshing ? 6 : (NSInteger)floor(HolidayRefreshProgress(content) * 6 + 0.001);
    arms = MAX(0, MIN(arms, 6));
    if (arms != state.arms) {
        state.arms = arms;
        state.flake.image = ApolloHolidayCrystalImageWithArms(kRefreshFlakeSide, arms);
    }
    HolidayCrystalSpin(state.flake, refreshing && content.window != nil);
}

static void HolidayRefreshRefreshAll(void) {
    for (UIView *content in sRefreshContents.allObjects) HolidayRefreshApply(content);
}

void ApolloHolidaySetCrystalLoaderEnabled(BOOL enabled) {
    if (sHolidayCrystalLoaderEnabled == enabled) return;
    sHolidayCrystalLoaderEnabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:UDKeyHolidayCrystalLoaderEnabled];
    HolidayCrystalRefreshAll();
    HolidayRefreshRefreshAll();
}

%group HolidayCrystal
%hook UIActivityIndicatorView

- (void)setColor:(UIColor *)color {
    // Turning the setting off takes every snowflake out, so there's none to
    // look up while it's off.
    if (sHolidayCrystalLoaderEnabled && !sCrystalSettingColor && objc_getAssociatedObject(self, &kCrystalViewKey)) {
        // Apollo retinting for a theme change: keep its color for later.
        objc_setAssociatedObject(self, &kCrystalColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    %orig(color);
}

- (void)didMoveToWindow {
    %orig;
    if (!self.window) return;
    if (!sHolidayCrystalLoaderEnabled && !objc_getAssociatedObject(self, &kCrystalViewKey)) return;
    BOOL apollo = HolidayCrystalIsApolloSpinner(self);
    objc_setAssociatedObject(self, &kCrystalApolloKey, apollo ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    HolidayCrystalApply(self);
}

- (void)layoutSubviews {
    %orig;
    // Only positions the snowflake, a subview of our own.
    if (sHolidayCrystalLoaderEnabled && HolidayCrystalOwnsSpinner(self)) HolidayCrystalApply(self);
}

- (void)startAnimating {
    %orig;
    if (sHolidayCrystalLoaderEnabled && HolidayCrystalOwnsSpinner(self)) HolidayCrystalApply(self);
}

- (void)stopAnimating {
    %orig;
    if (!sHolidayCrystalLoaderEnabled) return;
    UIImageView *flake = objc_getAssociatedObject(self, &kCrystalViewKey);
    if (flake) HolidayCrystalSpin(flake, NO);
}

%end
%end

%group HolidayRefresh
%hook _UIRefreshControlModernContentView

- (void)layoutSubviews {
    %orig;
    // Only places the flake, a subview of our own.
    HolidayTrack(&sRefreshContents, self);
    if (sHolidayCrystalLoaderEnabled || objc_getAssociatedObject(self, &kRefreshFlakeKey)) HolidayRefreshApply((UIView *)self);
}

- (void)_updateTimeOffsetOfRelevantLayers {
    %orig;
    // UIKit moves its ticks along with the pull here.
    if (sHolidayCrystalLoaderEnabled) HolidayRefreshApply((UIView *)self);
}

- (void)didTransitionFromState:(long)from toState:(long)to {
    %orig;
    if (sHolidayCrystalLoaderEnabled) HolidayRefreshApply((UIView *)self);
}

%end
%end

#pragma mark - Candy Cane Threads

@interface ApolloHolidayCane : NSObject
@property (nonatomic, strong) CALayer *container;
@property (nonatomic, strong) CAShapeLayer *cream;
@property (nonatomic, strong) CAShapeLayer *stripes;
@property (nonatomic, strong) CAShapeLayer *mask;
@property (nonatomic, strong) UIColor *original;  // Apollo's line color, put back when off
@property (nonatomic) CGSize size;
@property (nonatomic) NSInteger level;
@property (nonatomic) BOOL dark;
@property (nonatomic) BOOL railClipped;  // Apollo's line clipped, put back when off
@end

@implementation ApolloHolidayCane
@end

static char kCaneKey;
static NSHashTable *sCaneCells;
static const CGFloat kCaneWidth = 3.0;

// A straight line up the depth line, then a hook over to the left, like the
// design's "M5.5 {L-1.5}V6.5a3 3 0 0 0-6 0v1" around the line's center.
static UIBezierPath *HolidayCanePath(CGSize size) {
    CGFloat cx = size.width / 2, h = size.height;
    UIBezierPath *path = [UIBezierPath bezierPath];
    if (h < 14) {
        [path moveToPoint:CGPointMake(cx, MIN(1.5, h / 2))];
        [path addLineToPoint:CGPointMake(cx, MAX(h - 1.5, h / 2))];
        return path;
    }
    [path moveToPoint:CGPointMake(cx, h - 1.5)];
    [path addLineToPoint:CGPointMake(cx, 6.5)];
    [path addArcWithCenter:CGPointMake(cx - 3, 6.5) radius:3 startAngle:0 endAngle:-M_PI clockwise:NO];
    [path addLineToPoint:CGPointMake(cx - 6, 7.5)];
    return path;
}

// Diagonal bands 2.8 wide every 5.6, tilted like the design's rotate(-40)
// pattern, over the cane's box.
static UIBezierPath *HolidayCaneStripes(CGRect box) {
    const CGFloat a = -40 * M_PI / 180;
    CGPoint across = CGPointMake(cos(a), sin(a));      // from one band to the next
    CGPoint along = CGPointMake(-sin(a), cos(a));      // down a band
    CGFloat cMin = CGFLOAT_MAX, cMax = -CGFLOAT_MAX, tMin = CGFLOAT_MAX, tMax = -CGFLOAT_MAX;
    CGPoint corners[4] = {
        box.origin, CGPointMake(CGRectGetMaxX(box), CGRectGetMinY(box)),
        CGPointMake(CGRectGetMinX(box), CGRectGetMaxY(box)), CGPointMake(CGRectGetMaxX(box), CGRectGetMaxY(box)),
    };
    for (int i = 0; i < 4; i++) {
        CGFloat c = corners[i].x * across.x + corners[i].y * across.y;
        CGFloat t = corners[i].x * along.x + corners[i].y * along.y;
        cMin = MIN(cMin, c); cMax = MAX(cMax, c);
        tMin = MIN(tMin, t); tMax = MAX(tMax, t);
    }
    UIBezierPath *bands = [UIBezierPath bezierPath];
    for (CGFloat c = floor(cMin / 5.6) * 5.6; c < cMax; c += 5.6) {
        CGFloat c2 = c + 2.8;
        CGPoint p[4] = {
            CGPointMake(c * across.x + tMin * along.x, c * across.y + tMin * along.y),
            CGPointMake(c * across.x + tMax * along.x, c * across.y + tMax * along.y),
            CGPointMake(c2 * across.x + tMax * along.x, c2 * across.y + tMax * along.y),
            CGPointMake(c2 * across.x + tMin * along.x, c2 * across.y + tMin * along.y),
        };
        [bands moveToPoint:p[0]];
        for (int i = 1; i < 4; i++) [bands addLineToPoint:p[i]];
        [bands closePath];
    }
    return bands;
}

static void HolidayCaneRemove(id cell, id node, ApolloHolidayCane *cane) {
    if (cane.railClipped) cane.container.superlayer.masksToBounds = YES;
    [cane.container removeFromSuperlayer];
    if (cane.original && node) ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setBackgroundColor:), cane.original);
    objc_setAssociatedObject(cell, &kCaneKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void HolidayCaneApply(id cell) {
    // Tracked while off too, so turning the setting on reaches the threads
    // already on screen.
    HolidayTrack(&sCaneCells, cell);
    ApolloHolidayCane *cane = objc_getAssociatedObject(cell, &kCaneKey);
    if (!sHolidayCandyCaneThreadsEnabled && !cane) return;
    id node = ApolloObjectIvar(cell, "depthIndicatorNode");
    CALayer *rail = HolidayNodeLayer(node);
    if (!sHolidayCandyCaneThreadsEnabled || !rail) {
        if (cane) HolidayCaneRemove(cell, node, cane);
        return;
    }

    // Apollo's line color: a new one replaces what we set aside (a theme
    // change); clear means Apollo shows no line here.
    UIColor *current = ((UIColor *(*)(id, SEL))objc_msgSend)(node, @selector(backgroundColor));
    CGFloat alpha = 0;
    [current getRed:NULL green:NULL blue:NULL alpha:&alpha];
    if (!cane) {
        cane = [ApolloHolidayCane new];
        objc_setAssociatedObject(cell, &kCaneKey, cane, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (current && alpha > 0.01) {
        cane.original = current;
        ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setBackgroundColor:), UIColor.clearColor);
    }

    CGSize size = rail.bounds.size;
    CGFloat originalAlpha = 0;
    [cane.original getRed:NULL green:NULL blue:NULL alpha:&originalAlpha];
    BOOL show = originalAlpha > 0.01 && size.width > 0 && size.width <= 12 && size.height > 0;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!cane.container) {
        cane.container = [CALayer layer];
        cane.cream = [CAShapeLayer layer];
        cane.stripes = [CAShapeLayer layer];
        cane.mask = [CAShapeLayer layer];
        for (CAShapeLayer *shape in @[ cane.cream, cane.mask ]) {
            shape.fillColor = nil;
            shape.lineWidth = kCaneWidth;
            shape.lineCap = kCALineCapRound;
            shape.lineJoin = kCALineJoinRound;
        }
        cane.mask.strokeColor = UIColor.blackColor.CGColor;
        cane.stripes.mask = cane.mask;
        [cane.container addSublayer:cane.cream];
        [cane.container addSublayer:cane.stripes];
    }
    if (cane.container.superlayer != rail) [rail addSublayer:cane.container];
    // The hook reaches past the line's left edge.
    if (rail.masksToBounds) {
        rail.masksToBounds = NO;
        cane.railClipped = YES;
    }
    cane.container.hidden = !show;
    if (show) {
        id model = ApolloObjectIvar(cell, "comment") ?: ApolloObjectIvar(cell, "moreComments");
        NSInteger level = (NSInteger)MAX(HolidayDepth(model), 1);
        UITraitCollection *traits = HolidayNodeView(cell).traitCollection;
        BOOL dark = HolidayIsDark(traits ?: UITraitCollection.currentTraitCollection);
        if (!CGSizeEqualToSize(size, cane.size)) {
            cane.size = size;
            CGRect bounds = CGRectMake(0, 0, size.width, size.height);
            UIBezierPath *path = HolidayCanePath(size);
            cane.container.frame = bounds;
            cane.cream.frame = bounds;
            cane.stripes.frame = bounds;
            cane.mask.frame = bounds;
            cane.cream.path = path.CGPath;
            cane.mask.path = path.CGPath;
            cane.stripes.path = HolidayCaneStripes(CGRectInset(bounds, -10, -2)).CGPath;
            cane.level = 0;  // recolor below
        }
        if (cane.level != level || cane.dark != dark) {
            cane.level = level;
            cane.dark = dark;
            cane.cream.strokeColor = ApolloHolidayCaneCream(level, dark).CGColor;
            cane.stripes.fillColor = ApolloHolidayCaneColor(level).CGColor;
        }
    }
    [CATransaction commit];
}

void ApolloHolidaySetCandyCaneThreadsEnabled(BOOL enabled) {
    if (sHolidayCandyCaneThreadsEnabled == enabled) return;
    sHolidayCandyCaneThreadsEnabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:UDKeyHolidayCandyCaneThreadsEnabled];
    for (id cell in sCaneCells.allObjects) HolidayCaneApply(cell);
}

%group HolidayCanes
%hook _TtC6Apollo15CommentCellNode
- (void)layoutDidFinish {
    %orig;
    HolidayCaneApply(self);
}
%end

%hook _TtC6Apollo20MoreCommentsCellNode
- (void)layoutDidFinish {
    %orig;
    HolidayCaneApply(self);
}
%end
%end

#pragma mark - Peppermint Jump Button

static char kPeppermintViewKey;
static char kPeppermintNewKey;
static NSHashTable<UIButton *> *sPeppermintButtons;

// Apollo masks the 70 pt button to a centered 44 pt circle (an image mask,
// measured at runtime); the rest is touch target. The art is drawn half a
// point past the mask's edge so the accent fill behind it can't fringe.
static CGRect HolidayPeppermintFrame(UIButton *button) {
    CGRect bounds = button.bounds;
    CGFloat side = MIN(45, MIN(bounds.size.width, bounds.size.height));
    return CGRectMake(CGRectGetMidX(bounds) - side / 2, CGRectGetMidY(bounds) - side / 2, side, side);
}

BOOL ApolloHolidayPeppermintActive(void) {
    return sHolidayPeppermintJumpEnabled;
}

void ApolloHolidayPeppermintStyleJumpButton(UIButton *button) {
    if (!button) return;
    HolidayTrack(&sPeppermintButtons, button);
    UIImageView *mint = objc_getAssociatedObject(button, &kPeppermintViewKey);
    if (!sHolidayPeppermintJumpEnabled) {
        if (!mint) return;
        [mint removeFromSuperview];
        objc_setAssociatedObject(button, &kPeppermintViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        button.imageView.alpha = 1;
        return;
    }
    if (!mint) {
        mint = [UIImageView new];
        mint.userInteractionEnabled = NO;
        mint.isAccessibilityElement = NO;
        objc_setAssociatedObject(button, &kPeppermintViewKey, mint, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (mint.superview != button) [button addSubview:mint];
    if (button.subviews.lastObject != mint) [button bringSubviewToFront:mint];
    button.imageView.alpha = 0;
    CGRect frame = HolidayPeppermintFrame(button);
    BOOL showsNew = ApolloCommentNavigatorMode() == ApolloCommentNavigationModeNewComments;
    if (!CGSizeEqualToSize(mint.image.size, frame.size) ||
        [objc_getAssociatedObject(button, &kPeppermintNewKey) boolValue] != showsNew) {
        mint.image = frame.size.width > 0 ? ApolloHolidayPeppermintImage(frame.size.width, showsNew) : nil;
        objc_setAssociatedObject(button, &kPeppermintNewKey, @(showsNew), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    mint.frame = frame;
}

void ApolloHolidaySetPeppermintJumpEnabled(BOOL enabled) {
    if (sHolidayPeppermintJumpEnabled == enabled) return;
    sHolidayPeppermintJumpEnabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:UDKeyHolidayPeppermintJumpEnabled];
    // The navigator restyles every jump button, which calls back here.
    ApolloCommentNavigatorRefreshButtons();
}

%group HolidayPeppermint
%hook _TtC6Apollo20FloatingActionButton
- (void)layoutSubviews {
    %orig;
    // Only positions the peppermint, a subview of our own.
    if (objc_getAssociatedObject(self, &kPeppermintViewKey)) ApolloHolidayPeppermintStyleJumpButton((UIButton *)self);
}
%end
%end

#pragma mark - Holly Flairs

static char kHollyLayerKey;
static char kHollyClipsKey;  // Apollo's clipping, saved while a sprig shows
static NSHashTable *sHollyFlairs;
static const CGFloat kHollyWidth = 20.0;

// The page color behind the flair outlines the holly, so the leaves stay
// clear of a green flair. Found on the layers, as some flairs (the author's,
// in a post's header) have no view.
static UIColor *HolidayHollyEdge(CALayer *layer) {
    for (CALayer *above = layer.superlayer; above; above = above.superlayer) {
        CGColorRef color = above.backgroundColor;
        if (color && CGColorGetAlpha(color) > 0.9) return [UIColor colorWithCGColor:color];
    }
    return nil;
}

static UIImage *HolidayHollyImageForEdge(UIColor *edge) {
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    CGFloat r = 0, g = 0, b = 0, a = 0;
    [edge getRed:&r green:&g blue:&b alpha:&a];
    NSString *key = edge ? [NSString stringWithFormat:@"%.3f,%.3f,%.3f", r, g, b] : @"none";
    UIImage *image = [cache objectForKey:key];
    if (!image) {
        image = ApolloHolidayHollyImage(kHollyWidth, edge);
        [cache setObject:image forKey:key];
    }
    return image;
}

// The sprig hangs over the corner, so a flair showing one stops clipping. Its
// corner radius still rounds the fill.
static void HolidayHollySetUnclipped(id flair, BOOL unclipped) {
    NSNumber *saved = objc_getAssociatedObject(flair, &kHollyClipsKey);
    if (unclipped) {
        BOOL clips = ((BOOL (*)(id, SEL))objc_msgSend)(flair, @selector(clipsToBounds));
        if (!saved) objc_setAssociatedObject(flair, &kHollyClipsKey, @(clips), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (clips) ((void (*)(id, SEL, BOOL))objc_msgSend)(flair, @selector(setClipsToBounds:), NO);
    } else if (saved) {
        objc_setAssociatedObject(flair, &kHollyClipsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ((void (*)(id, SEL, BOOL))objc_msgSend)(flair, @selector(setClipsToBounds:), saved.boolValue);
    }
}

static void HolidayHollyRemove(id flair) {
    CALayer *holly = objc_getAssociatedObject(flair, &kHollyLayerKey);
    if (!holly) return;
    [holly removeFromSuperlayer];
    objc_setAssociatedObject(flair, &kHollyLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    HolidayHollySetUnclipped(flair, NO);
}

// A flair squeezed to almost nothing (a long name) gets no holly.
static BOOL HolidayHollyFitsSize(CGSize size) {
    return size.width >= 24 && size.height >= 8;
}

// Apollo squeezes a flair beside a long name and lets clipping hide what no
// longer fits. Such a flair keeps its clipping and gets no holly.
static BOOL HolidayHollyContentFits(CALayer *layer, CALayer *holly) {
    CGRect bounds = CGRectInset(layer.bounds, -0.5, -0.5);
    for (CALayer *sublayer in layer.sublayers) {
        if (sublayer == holly || sublayer.hidden) continue;
        if (!CGRectContainsRect(bounds, sublayer.frame)) return NO;
    }
    return YES;
}

static void HolidayHollyApply(id flair) {
    // Tracked while off too, so turning the setting on reaches the flairs
    // already on screen.
    HolidayTrack(&sHollyFlairs, flair);
    if (!sHolidayHollyFlairsEnabled) {
        HolidayHollyRemove(flair);
        return;
    }
    if (ApolloReadBoolIvar(flair, "isForAlert", NO)) return;
    CALayer *layer = HolidayNodeLayer(flair);
    if (!layer) return;
    CALayer *holly = objc_getAssociatedObject(flair, &kHollyLayerKey);
    BOOL show = HolidayHollyFitsSize(layer.bounds.size) && HolidayHollyContentFits(layer, holly);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!holly) {
        holly = [CALayer layer];
        holly.zPosition = 1000;
        holly.contentsGravity = kCAGravityResizeAspect;
        objc_setAssociatedObject(flair, &kHollyLayerKey, holly, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (holly.superlayer != layer) [layer addSublayer:holly];
    HolidayHollySetUnclipped(flair, show);
    holly.hidden = !show;
    if (show) {
        UIImage *image = HolidayHollyImageForEdge(HolidayHollyEdge(layer));
        holly.contents = (__bridge id)image.CGImage;
        holly.contentsScale = image.scale;
        holly.frame = CGRectMake(-9, -9, image.size.width, image.size.height);
    }
    [CATransaction commit];
}

BOOL ApolloHolidayHollyKeepsFlairUnclipped(id flair) {
    return sHolidayHollyFlairsEnabled && objc_getAssociatedObject(flair, &kHollyClipsKey) != nil;
}

void ApolloHolidayHollyFlairRethemed(id flair) {
    if (!ApolloHolidayHollyKeepsFlairUnclipped(flair)) return;
    // Once the rest of the re-theme has repainted the page behind it.
    __weak id weakFlair = flair;
    dispatch_async(dispatch_get_main_queue(), ^{
        id strongFlair = weakFlair;
        if (strongFlair) HolidayHollyApply(strongFlair);
    });
}

#pragma mark Holly on a copy of a title

static char kHollyTextIndexesKey;  // NSArray<NSNumber *>, on the text node
static char kHollyTextEdgeKey;     // UIColor
static char kHollyTextLayersKey;   // NSMutableArray<CALayer *>
static NSHashTable *sHollyTexts;   // main thread only

BOOL ApolloHolidayHollyFitsFlair(id flair) {
    if (!flair || !ApolloClassFlairNode || ![flair isKindOfClass:ApolloClassFlairNode]) return NO;
    if (ApolloReadBoolIvar(flair, "isForAlert", NO)) return NO;
    return HolidayHollyFitsSize(((CGRect (*)(id, SEL))objc_msgSend)(flair, @selector(frame)).size);
}

void ApolloHolidayHollyDrawFlairWithoutSprig(id flair, void (NS_NOESCAPE ^draw)(void)) {
    CALayer *holly = flair ? objc_getAssociatedObject(flair, &kHollyLayerKey) : nil;
    if (!holly || holly.hidden) {
        draw();
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    holly.hidden = YES;
    draw();
    holly.hidden = NO;
    [CATransaction commit];
}

void ApolloHolidayHollySetTextFlairs(id textNode, NSArray<NSNumber *> *indexes, UIColor *edge) {
    if (!textNode) return;
    HolidayTrack(&sHollyTexts, textNode);
    objc_setAssociatedObject(textNode, &kHollyTextIndexesKey, indexes.count ? [indexes copy] : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(textNode, &kHollyTextEdgeKey, edge, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void ApolloHolidayHollyHangOnText(id textNode) {
    if (!textNode) return;
    NSMutableArray<CALayer *> *layers = objc_getAssociatedObject(textNode, &kHollyTextLayersKey);
    NSArray<NSNumber *> *indexes = objc_getAssociatedObject(textNode, &kHollyTextIndexesKey);
    if (!layers && (!indexes.count || !sHolidayHollyFlairsEnabled)) return;
    CALayer *layer = HolidayNodeLayer(textNode);
    NSAttributedString *text = [textNode respondsToSelector:@selector(attributedText)]
        ? ((id (*)(id, SEL))objc_msgSend)(textNode, @selector(attributedText)) : nil;
    NSUInteger hung = 0;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (sHolidayHollyFlairsEnabled && layer && [text isKindOfClass:NSAttributedString.class]) {
        UIColor *edge = objc_getAssociatedObject(textNode, &kHollyTextEdgeKey);
        UITraitCollection *traits = HolidayNodeView(textNode).traitCollection;
        if (edge && traits) edge = [edge resolvedColorWithTraitCollection:traits];
        UIImage *image = HolidayHollyImageForEdge(edge);
        for (NSNumber *number in indexes) {
            NSUInteger index = number.unsignedIntegerValue;
            if (index >= text.length) continue;
            NSTextAttachment *attachment = [text attribute:NSAttachmentAttributeName atIndex:index effectiveRange:NULL];
            UIFont *font = [text attribute:NSFontAttributeName atIndex:index effectiveRange:NULL];
            if (![attachment isKindOfClass:NSTextAttachment.class] || ![font isKindOfClass:UIFont.class]) continue;
            // The picture's line, as the text node reports it; a picture cut
            // off by the line limit has none.
            CGRect line = ((CGRect (*)(id, SEL, NSRange))objc_msgSend)(textNode, @selector(frameForTextRange:), NSMakeRange(index, 1));
            if (CGRectIsNull(line) || CGRectIsEmpty(line) || !isfinite(line.origin.x) || !isfinite(line.origin.y)) continue;
            // The picture sits on the line's baseline, below the taller of
            // the font's ascender and the picture itself.
            CGRect box = attachment.bounds;
            CGFloat ascent = MAX(font.ascender, CGRectGetMaxY(box));
            CGPoint corner = CGPointMake(CGRectGetMinX(line), CGRectGetMinY(line) + ascent - CGRectGetMaxY(box));
            CALayer *holly = hung < layers.count ? layers[hung] : nil;
            if (!holly) {
                holly = [CALayer layer];
                holly.zPosition = 1000;
                if (!layers) {
                    layers = [NSMutableArray array];
                    objc_setAssociatedObject(textNode, &kHollyTextLayersKey, layers, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                [layers addObject:holly];
            }
            if (holly.superlayer != layer) [layer addSublayer:holly];
            holly.contents = (__bridge id)image.CGImage;
            holly.contentsScale = image.scale;
            CGRect frame = CGRectMake(corner.x - 9, corner.y - 9, image.size.width, image.size.height);
            if (!CGRectEqualToRect(holly.frame, frame)) {
                holly.frame = frame;
                HolidayEffectsLog(@"holly on a title copy: index=%lu line=%@ corner=%@", (unsigned long)index,
                                  NSStringFromCGRect(line), NSStringFromCGPoint(corner));
            }
            hung++;
        }
    }
    while (layers.count > hung) {
        [layers.lastObject removeFromSuperlayer];
        [layers removeLastObject];
    }
    [CATransaction commit];
}

void ApolloHolidaySetHollyFlairsEnabled(BOOL enabled) {
    if (sHolidayHollyFlairsEnabled == enabled) return;
    sHolidayHollyFlairsEnabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:UDKeyHolidayHollyFlairsEnabled];
    for (id flair in sHollyFlairs.allObjects) HolidayHollyApply(flair);
    for (id text in sHollyTexts.allObjects) ApolloHolidayHollyHangOnText(text);
}

%group HolidayHolly
%hook _TtC6Apollo9FlairNode
- (void)layoutDidFinish {
    %orig;
    HolidayHollyApply(self);
}

- (void)didEnterVisibleState {
    %orig;
    HolidayHollyApply(self);
}
%end
%end

#pragma mark - Setup

%ctor {
    Class comment = ApolloClassCommentCellNode;
    Class more = ApolloClassMoreCommentsCellNode;
    Class jump = objc_getClass("_TtC6Apollo20FloatingActionButton");
    Class flair = objc_getClass("_TtC6Apollo9FlairNode");
    Class refresh = objc_getClass("_UIRefreshControlModernContentView");
    BOOL refreshHooks = refresh &&
        class_getInstanceMethod(refresh, @selector(_updateTimeOffsetOfRelevantLayers)) &&
        class_getInstanceMethod(refresh, @selector(didTransitionFromState:toState:));
    %init(HolidayCrystal);
    if (refreshHooks) %init(HolidayRefresh);
    if (comment && more) %init(HolidayCanes);
    if (jump) %init(HolidayPeppermint);
    if (flair) %init(HolidayHolly);
    [NSNotificationCenter.defaultCenter addObserverForName:UIAccessibilityReduceMotionStatusDidChangeNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(__unused NSNotification *note) {
        HolidayCrystalRefreshAll();
        HolidayRefreshRefreshAll();
    }];
    HolidayEffectsLog(@"hooks installed: spinners=%d/%d/%d refresh=%d canes=%d jump=%d flair=%d",
                      ApolloClassAutoThemedSpinner != Nil, ApolloClassSpinnerCellNode != Nil,
                      ApolloClassLoadNextPageCellNode != Nil, refreshHooks, comment && more, jump != Nil, flair != Nil);
}
