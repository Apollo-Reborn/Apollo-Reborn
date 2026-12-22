// ApolloHolidayLights — Reborn Themes > Holiday > Lights & Ornaments.
//
//   - Lights: each line the subreddit list draws beside a section title
//     (Modern Subreddit Dividers) becomes a strand of small bulbs, red, gold,
//     green and blue, that twinkle on their own. The strand fades out where the
//     line did. ApolloSubredditIndexPolish hands over each line it styles; the
//     line's own fill is hidden while the lights hang there.
//   - Ornaments: Apollo's favorite star (the "star" image on the list's
//     buttons) becomes a glass ornament while it's a favorite, and an
//     ornament in Apollo's gray otherwise. Apollo shows a favorite by tinting
//     the star with the theme's accent; that tint picks the ornament. Each
//     subreddit keeps one of five colors: red, gold, green, blue or silver.
//
// Both are views and images of our own; Apollo's layout is untouched.

#import "ApolloHolidayLights.h"

#import <objc/runtime.h>

#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloHolidayArt.h"
#import "ApolloState.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloThemeRuntime.h"
#import "UserDefaultConstants.h"

#define HolidayLightsLog(fmt, ...) ApolloLog(@"[HolidayLights] " fmt, ##__VA_ARGS__)

#pragma mark - Lights

static const CGFloat kLightsHeight = 20;  // room for the glow under the bulbs
static const CGFloat kLightsWireY = 3;      // the wire runs along the line's middle
static const CGFloat kLightsSpacing = 16;
static NSString *const kTwinkleKey = @"ApolloHolidayTwinkle";
static NSString *const kGlowKey = @"ApolloHolidayGlow";

@interface ApolloHolidayLightsView : UIView
@property (nonatomic) CGFloat fadeStart;
- (void)updateTwinkle;
@end

@implementation ApolloHolidayLightsView {
    CGFloat _builtWidth;
    CAShapeLayer *_wire;
    CAGradientLayer *_fade;
    NSMutableArray<CAShapeLayer *> *_glass;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = NO;
    self.accessibilityElementsHidden = YES;
    _glass = [NSMutableArray array];
    _wire = [CAShapeLayer layer];
    _wire.fillColor = nil;
    _wire.lineWidth = 1.2;
    _wire.lineCap = kCALineCapRound;
    [self.layer addSublayer:_wire];
    _fade = [CAGradientLayer layer];
    _fade.startPoint = CGPointMake(0, 0.5);
    _fade.endPoint = CGPointMake(1, 0.5);
    _fade.colors = @[ (__bridge id)UIColor.blackColor.CGColor, (__bridge id)UIColor.blackColor.CGColor,
                      (__bridge id)UIColor.clearColor.CGColor ];
    self.layer.mask = _fade;
    _fadeStart = 0.85;
    [self applyWireColor];
    return self;
}

- (void)applyWireColor {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    _wire.strokeColor = (dark ? [UIColor colorWithRed:0.30 green:0.42 blue:0.32 alpha:1]
                              : [UIColor colorWithRed:0.12 green:0.26 blue:0.15 alpha:1]).CGColor;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previous]) [self applyWireColor];
}

- (void)setFadeStart:(CGFloat)fadeStart {
    _fadeStart = MAX(0, MIN(fadeStart, 1));
    _fade.locations = @[ @0, @(_fadeStart), @1 ];
}

static NSArray<UIColor *> *HolidayBulbColors(void) {
    return @[ [UIColor colorWithRed:0.98 green:0.20 blue:0.22 alpha:1],    // red
              [UIColor colorWithRed:1.00 green:0.78 blue:0.20 alpha:1],    // gold
              [UIColor colorWithRed:0.18 green:0.80 blue:0.36 alpha:1],    // green
              [UIColor colorWithRed:0.25 green:0.55 blue:1.00 alpha:1] ];  // blue
}

- (void)layoutSubviews {
    [super layoutSubviews];
    // Layer geometry only; nothing here feeds Auto Layout.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fade.frame = self.bounds;
    _fade.locations = @[ @0, @(_fadeStart), @1 ];
    CGFloat width = CGRectGetWidth(self.bounds);
    if (fabs(width - _builtWidth) >= 0.5) {
        _builtWidth = width;
        [self buildForWidth:width];
    }
    [CATransaction commit];
}

- (void)buildForWidth:(CGFloat)width {
    for (CALayer *glass in _glass) [glass.superlayer removeFromSuperlayer];
    [_glass removeAllObjects];
    _wire.frame = self.bounds;
    if (width < kLightsSpacing) {
        _wire.path = nil;
        return;
    }
    // The wire dips a little between sockets; each bulb hangs from one,
    // tipped left and right in turn like a hand-hung strand.
    UIBezierPath *wire = [UIBezierPath bezierPath];
    NSArray<UIColor *> *colors = HolidayBulbColors();
    CGFloat x = 4;
    [wire moveToPoint:CGPointMake(0, kLightsWireY)];
    [wire addLineToPoint:CGPointMake(x, kLightsWireY)];
    for (NSInteger i = 0; x <= width; i++, x += kLightsSpacing) {
        [self addBulbAt:CGPointMake(x, kLightsWireY) tilt:(i % 2 ? 0.22 : -0.22) color:colors[i % colors.count]];
        CGFloat next = MIN(x + kLightsSpacing, width);
        if (next > x) {
            [wire addQuadCurveToPoint:CGPointMake(next, kLightsWireY)
                         controlPoint:CGPointMake((x + next) / 2, kLightsWireY + 3)];
        }
    }
    _wire.path = wire.CGPath;
    [self updateTwinkle];
}

- (void)addBulbAt:(CGPoint)point tilt:(CGFloat)tilt color:(UIColor *)color {
    CALayer *holder = [CALayer layer];
    holder.bounds = CGRectMake(0, 0, 6, 10);
    holder.anchorPoint = CGPointMake(0.5, 0);
    holder.position = point;
    holder.transform = CATransform3DMakeRotation(tilt, 0, 0, 1);
    [self.layer addSublayer:holder];

    CALayer *cap = [CALayer layer];
    cap.frame = CGRectMake(1.7, 0, 2.6, 2.4);
    cap.cornerRadius = 0.7;
    cap.backgroundColor = [UIColor colorWithRed:0.20 green:0.24 blue:0.20 alpha:1].CGColor;
    [holder addSublayer:cap];

    // A rounded teardrop: narrow at the cap, full at the bottom.
    UIBezierPath *drop = [UIBezierPath bezierPath];
    [drop moveToPoint:CGPointMake(2, 0)];
    [drop addLineToPoint:CGPointMake(4, 0)];
    [drop addCurveToPoint:CGPointMake(3, 8) controlPoint1:CGPointMake(7, 2.3) controlPoint2:CGPointMake(6, 8)];
    [drop addCurveToPoint:CGPointMake(2, 0) controlPoint1:CGPointMake(0, 8) controlPoint2:CGPointMake(-1, 2.3)];
    [drop closePath];
    CAShapeLayer *glass = [CAShapeLayer layer];
    glass.frame = CGRectMake(0, 2, 6, 8);
    glass.path = drop.CGPath;
    glass.fillColor = color.CGColor;
    glass.shadowColor = color.CGColor;
    glass.shadowOffset = CGSizeZero;
    glass.shadowRadius = 3;
    glass.shadowOpacity = 0.85f;
    glass.shadowPath = drop.CGPath;
    [holder addSublayer:glass];

    CALayer *shine = [CALayer layer];
    shine.frame = CGRectMake(1.4, 1.8, 1.1, 2.3);
    shine.cornerRadius = 0.55;
    shine.backgroundColor = [UIColor colorWithWhite:1 alpha:0.55].CGColor;
    [glass addSublayer:shine];
    [_glass addObject:glass];
}

- (void)updateTwinkle {
    BOOL still = UIAccessibilityIsReduceMotionEnabled();
    for (CAShapeLayer *glass in _glass) {
        if (still) {
            [glass removeAnimationForKey:kTwinkleKey];
            [glass removeAnimationForKey:kGlowKey];
            continue;
        }
        if ([glass animationForKey:kTwinkleKey]) continue;
        // Each bulb on its own period and phase, so the strand never pulses as one.
        CFTimeInterval period = 0.8 + (double)arc4random_uniform(900) / 1000.0;
        CFTimeInterval phase = (double)arc4random_uniform(2000) / 1000.0 * period;
        CABasicAnimation *twinkle = [CABasicAnimation animationWithKeyPath:@"opacity"];
        twinkle.fromValue = @1.0;
        twinkle.toValue = @0.4;
        twinkle.duration = period;
        twinkle.timeOffset = phase;
        twinkle.autoreverses = YES;
        twinkle.repeatCount = HUGE_VALF;
        // Keep twinkling after the app comes back from the background.
        twinkle.removedOnCompletion = NO;
        twinkle.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [glass addAnimation:twinkle forKey:kTwinkleKey];
        CABasicAnimation *glow = [twinkle copy];
        glow.keyPath = @"shadowOpacity";
        glow.fromValue = @0.9;
        glow.toValue = @0.15;
        [glass addAnimation:glow forKey:kGlowKey];
    }
}

@end

// What the subreddit list said about a header line, kept so turning the
// setting on reaches lines already on screen.
@interface ApolloHolidayLine : NSObject
@property (nonatomic, weak) CALayer *gradient;
@property (nonatomic, strong) ApolloHolidayLightsView *lights;
@property (nonatomic) CGFloat fadeStart;
@end

@implementation ApolloHolidayLine
@end

static char kLineKey;
static NSHashTable<UIView *> *sLines;  // main thread only

static void HolidayLineApply(UIView *line) {
    ApolloHolidayLine *state = objc_getAssociatedObject(line, &kLineKey);
    if (!state) return;
    BOOL show = sHolidayLightsEnabled;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!show) {
        if (state.lights) {
            [state.lights removeFromSuperview];
            state.lights = nil;
            state.gradient.hidden = NO;
        }
    } else {
        if (!state.lights) {
            state.lights = [[ApolloHolidayLightsView alloc] initWithFrame:CGRectZero];
            [line addSubview:state.lights];
        }
        state.lights.fadeStart = state.fadeStart;
        state.lights.frame = CGRectMake(0, CGRectGetMidY(line.bounds) - kLightsWireY,
                                        CGRectGetWidth(line.bounds), kLightsHeight);
        state.gradient.hidden = YES;
    }
    [CATransaction commit];
}

void ApolloHolidayLightsStyleHeaderLine(UIView *line, CALayer *gradient, CGFloat fadeStart) {
    if (!line) return;
    ApolloHolidayLine *state = objc_getAssociatedObject(line, &kLineKey);
    if (!state) {
        state = [ApolloHolidayLine new];
        objc_setAssociatedObject(line, &kLineKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!sLines) sLines = [NSHashTable weakObjectsHashTable];
        [sLines addObject:line];
    }
    state.gradient = gradient;
    state.fadeStart = fadeStart;
    HolidayLineApply(line);
}

#pragma mark - Ornaments

// On a button showing Apollo's star: the star, kept for when the setting goes
// off, and the ornament shown for it.
@interface ApolloHolidayOrnament : NSObject
@property (nonatomic, strong) UIImage *star;
@property (nonatomic) NSInteger shown;  // -1 none, 0 unlit, else 1 + its color
@end

@implementation ApolloHolidayOrnament
@end

static char kOrnamentKey;
static NSHashTable<UIButton *> *sStarButtons;  // main thread only
static BOOL sOrnamentSetting;

static UIImage *HolidayStarImage(void) {
    static UIImage *star;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ star = [UIImage imageNamed:@"star"]; });
    return star;
}

static BOOL HolidayIsStar(UIImage *image) {
    UIImage *star = HolidayStarImage();
    if (!image || !star) return NO;
    return image == star || (image.imageAsset && image.imageAsset == star.imageAsset);
}

static void HolidayOrnamentSetImage(UIButton *button, UIImage *image) {
    sOrnamentSetting = YES;
    [button setImage:image forState:UIControlStateNormal];
    sOrnamentSetting = NO;
}

static BOOL HolidayColorsMatch(UIColor *a, UIColor *b) {
    CGFloat ar = 0, ag = 0, ab = 0, aa = 0, br = 0, bg = 0, bb = 0, ba = 0;
    if (![a getRed:&ar green:&ag blue:&ab alpha:&aa] || ![b getRed:&br green:&bg blue:&bb alpha:&ba]) return NO;
    return fabs(ar - br) < 0.06 && fabs(ag - bg) < 0.06 && fabs(ab - bb) < 0.06 && fabs(aa - ba) < 0.1;
}

// Apollo tints a favorite's star with the theme's accent.
static BOOL HolidayOrnamentLit(UIButton *button) {
    if (button.tintAdjustmentMode == UIViewTintAdjustmentModeDimmed) return NO;
    UITraitCollection *traits = button.traitCollection;
    UIColor *accent = ApolloThemeAccentColor();
    if (!accent) return NO;
    return HolidayColorsMatch([button.tintColor resolvedColorWithTraitCollection:traits],
                              [accent resolvedColorWithTraitCollection:traits]);
}

// Each subreddit keeps one color, handed out in the order the list first shows
// them, so neighbors differ.
static NSMutableDictionary<NSString *, NSNumber *> *sOrnamentColors;  // main thread only

static NSUInteger HolidayOrnamentColor(UIButton *button) {
    UIView *cell = button.superview;
    for (int depth = 0; cell && depth < 6; depth++, cell = cell.superview) {
        if (ApolloClassRedditListTableViewCell && [cell isKindOfClass:ApolloClassRedditListTableViewCell]) break;
    }
    NSString *name = cell ? ApolloReadSwiftStringIvar(cell, "redditTitle").lowercaseString : nil;
    if (name.length == 0) return 0;
    if (!sOrnamentColors) sOrnamentColors = [NSMutableDictionary dictionary];
    NSNumber *color = sOrnamentColors[name];
    if (!color) {
        color = @(sOrnamentColors.count % ApolloHolidayOrnamentColorCount());
        sOrnamentColors[name] = color;
    }
    return color.unsignedIntegerValue;
}

static void HolidayOrnamentShow(UIButton *button, ApolloHolidayOrnament *ornament) {
    BOOL lit = HolidayOrnamentLit(button);
    NSUInteger color = lit ? HolidayOrnamentColor(button) : 0;
    NSInteger shown = lit ? 1 + (NSInteger)color : 0;
    if (ornament.shown == shown) return;
    ornament.shown = shown;
    HolidayOrnamentSetImage(button, ApolloHolidayOrnamentImage(ornament.star.size, lit, color));
}

static void HolidayOrnamentStart(UIButton *button, UIImage *star) {
    ApolloHolidayOrnament *ornament = objc_getAssociatedObject(button, &kOrnamentKey);
    if (!ornament) {
        ornament = [ApolloHolidayOrnament new];
        objc_setAssociatedObject(button, &kOrnamentKey, ornament, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ornament.star = star;
    ornament.shown = -1;
    HolidayOrnamentShow(button, ornament);
}

static void HolidayOrnamentStop(UIButton *button) {
    ApolloHolidayOrnament *ornament = objc_getAssociatedObject(button, &kOrnamentKey);
    if (!ornament) return;
    objc_setAssociatedObject(button, &kOrnamentKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    HolidayOrnamentSetImage(button, ornament.star);
}

#pragma mark - Toggle

void ApolloHolidaySetLightsEnabled(BOOL enabled) {
    if (sHolidayLightsEnabled == enabled) return;
    sHolidayLightsEnabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:UDKeyHolidayLightsEnabled];
    for (UIView *line in sLines.allObjects) HolidayLineApply(line);
    for (UIButton *button in sStarButtons.allObjects) {
        if (!enabled) {
            HolidayOrnamentStop(button);
            continue;
        }
        UIImage *current = [button imageForState:UIControlStateNormal];
        if (HolidayIsStar(current)) HolidayOrnamentStart(button, current);
    }
    HolidayLightsLog(@"%@: lines=%lu stars=%lu", enabled ? @"on" : @"off",
                        (unsigned long)sLines.allObjects.count, (unsigned long)sStarButtons.allObjects.count);
}

#pragma mark - Hooks

%hook UIButton
- (void)setImage:(UIImage *)image forState:(UIControlState)state {
    if (sOrnamentSetting || state != UIControlStateNormal) {
        %orig;
        return;
    }
    BOOL star = HolidayIsStar(image);
    if (!sHolidayLightsEnabled) {
        // Turning the setting off took every ornament out. Stars are only
        // noted, so turning it on reaches the ones on screen.
        if (star) {
            if (!sStarButtons) sStarButtons = [NSHashTable weakObjectsHashTable];
            [sStarButtons addObject:self];
        }
        %orig;
        return;
    }
    if (!star) {
        // Apollo reusing the button for another image (a multireddit's chevron).
        objc_setAssociatedObject(self, &kOrnamentKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        %orig;
        return;
    }
    if (!sStarButtons) sStarButtons = [NSHashTable weakObjectsHashTable];
    [sStarButtons addObject:self];
    %orig;
    HolidayOrnamentStart(self, image);
}

- (void)tintColorDidChange {
    %orig;
    // Apollo marks a favorite by its tint.
    if (!sHolidayLightsEnabled) return;
    ApolloHolidayOrnament *ornament = objc_getAssociatedObject(self, &kOrnamentKey);
    if (ornament) HolidayOrnamentShow(self, ornament);
}
%end

// Apollo sets a row's star before its subreddit name, so the ornament's color
// is picked again once the row lays out. On UITableViewCell, not the subclass:
// a subclass hook would freeze the inherited method in sim builds.
%hook UITableViewCell
- (void)layoutSubviews {
    %orig;
    if (!sHolidayLightsEnabled) return;
    if (!ApolloClassRedditListTableViewCell || ![self isMemberOfClass:ApolloClassRedditListTableViewCell]) return;
    UIButton *button = ApolloObjectIvar(self, "accessoryButton");
    ApolloHolidayOrnament *ornament = button ? objc_getAssociatedObject(button, &kOrnamentKey) : nil;
    if (ornament) HolidayOrnamentShow(button, ornament);
}
%end

%ctor {
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:UIAccessibilityReduceMotionStatusDidChangeNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(__unused NSNotification *note) {
        for (UIView *line in sLines.allObjects) {
            ApolloHolidayLine *state = objc_getAssociatedObject(line, &kLineKey);
            [state.lights updateTwinkle];
        }
    }];
    HolidayLightsLog(@"hooks installed: buttons=1 rows=%d", ApolloClassRedditListTableViewCell != Nil);
}
