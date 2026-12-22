// ApolloSnow — falling snow and snow caps, shared by the 4.2.0 What's New
// sheet (ApolloWhatsNewSnow) and Holiday Snow (ApolloHolidaySnow).
//
// Snowfall: the view's own layer is a CAEmitterLayer with a thin rectangle
// emitter just above its top edge. Three cells: two soft dots that drift slightly left or
// right as they fall, and a few six-armed flakes that turn slowly. The emitter
// is sized to the view on every layout, and its birth rate scales with the
// width, so a wide view (the open iPhone Duo) gets the same density as a
// phone. Flakes are white in Dark Mode and an icy blue in Light Mode, where
// white would vanish against a light background.
//
// Snow cap: a CAShapeLayer path (mounds along the top, draped over both
// corners, a few drips down the face) filled with a white-to-ice gradient and a
// soft shadow, so it reads on a light background and on any accent fill. The path is
// rebuilt only when the cap's size changes.

#import "ApolloSnow.h"

#import <QuartzCore/QuartzCore.h>

#import "ApolloCommon.h"

// MARK: - Flake images

static CGImageRef ApolloSnowDotImage(void) {
    static UIImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // A soft round flake: solid in the middle, feathered at the edge.
        CGSize size = CGSizeMake(10, 10);
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
        image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
            CGFloat comps[] = { 1, 1, 1, 1,   1, 1, 1, 0.85,   1, 1, 1, 0 };
            CGFloat locs[] = { 0, 0.45, 1 };
            CGGradientRef gradient = CGGradientCreateWithColorComponents(space, comps, locs, 3);
            CGPoint c = CGPointMake(size.width / 2, size.height / 2);
            CGContextDrawRadialGradient(ctx.CGContext, gradient, c, 0, c, size.width / 2, 0);
            CGGradientRelease(gradient);
            CGColorSpaceRelease(space);
        }];
    });
    return image.CGImage;
}

static CGImageRef ApolloSnowStarImage(void) {
    static UIImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // A six-armed flake, each arm with one pair of short branches.
        CGSize size = CGSizeMake(20, 20);
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
        image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            CGContextRef cg = ctx.CGContext;
            CGContextSetStrokeColorWithColor(cg, UIColor.whiteColor.CGColor);
            CGContextSetLineWidth(cg, 1.5);
            CGContextSetLineCap(cg, kCGLineCapRound);
            CGContextTranslateCTM(cg, size.width / 2, size.height / 2);
            for (int arm = 0; arm < 6; arm++) {
                CGContextMoveToPoint(cg, 0, 0);
                CGContextAddLineToPoint(cg, 0, -8.5);
                CGContextMoveToPoint(cg, 0, -5.0);
                CGContextAddLineToPoint(cg, -2.6, -7.4);
                CGContextMoveToPoint(cg, 0, -5.0);
                CGContextAddLineToPoint(cg, 2.6, -7.4);
                CGContextRotateCTM(cg, M_PI / 3.0);
            }
            CGContextStrokePath(cg);
        }];
    });
    return image.CGImage;
}

// MARK: - Snowfall

@interface ApolloSnowfallView : UIView
@end

@implementation ApolloSnowfallView {
    BOOL _wanted;      // the owner asked for snow (ApolloSnowStartSnowfall)
    BOOL _snowing;     // flakes are being emitted right now
    CGFloat _density;  // birth-rate multiplier; 1 is the What's New sheet's
}

+ (Class)layerClass {
    return [CAEmitterLayer class];
}

- (CAEmitterLayer *)apollo_emitter {
    return (CAEmitterLayer *)self.layer;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = NO;
        self.clipsToBounds = YES;
        self.isAccessibilityElement = NO;
        self.accessibilityElementsHidden = YES;
        CAEmitterLayer *emitter = [self apollo_emitter];
        // A 1pt-tall rectangle, not kCAEmitterLayerLine: a line emitter only
        // spawned from its position rightward, leaving the left half bare.
        emitter.emitterShape = kCAEmitterLayerRectangle;
        emitter.emitterMode = kCAEmitterLayerVolume;
        emitter.birthRate = 0;   // nothing until ApolloSnowStartSnowfall
        _density = 1.0;
        // Reduce Motion can be switched on while the sheet is up; stop then,
        // and start again if it's switched back off.
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(apollo_reduceMotionChanged:)
                                                   name:UIAccessibilityReduceMotionStatusDidChangeNotification
                                                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (UIColor *)apollo_flakeColor {
    // White reads on the dark sheet; on the light one it would disappear, so
    // the flakes turn a pale icy blue there.
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    return dark ? [UIColor colorWithWhite:1.0 alpha:0.85]
                : [UIColor colorWithRed:0.58 green:0.72 blue:0.89 alpha:0.85];
}

- (CAEmitterCell *)apollo_cellNamed:(NSString *)name image:(CGImageRef)image {
    CAEmitterCell *cell = [CAEmitterCell emitterCell];
    cell.name = name;
    cell.contents = (__bridge id)image;
    cell.contentsScale = UIScreen.mainScreen.scale;
    cell.color = [self apollo_flakeColor].CGColor;
    cell.alphaRange = 0.3;
    cell.lifetime = 40;   // long enough to cross an iPad-tall window
    cell.emissionLongitude = M_PI_2;     // straight down (+y)
    cell.emissionRange = M_PI / 12;
    return cell;
}

- (void)apollo_installCells {
    CAEmitterCell *left = [self apollo_cellNamed:@"dotLeft" image:ApolloSnowDotImage()];
    left.birthRate = 2.8;
    left.velocity = 30;
    left.velocityRange = 14;
    left.yAcceleration = 2.5;
    left.xAcceleration = -1.4;
    left.scale = 0.5;
    left.scaleRange = 0.3;

    CAEmitterCell *right = [self apollo_cellNamed:@"dotRight" image:ApolloSnowDotImage()];
    right.birthRate = 2.8;
    right.velocity = 30;
    right.velocityRange = 14;
    right.yAcceleration = 2.5;
    right.xAcceleration = 1.4;
    right.scale = 0.5;
    right.scaleRange = 0.3;

    CAEmitterCell *star = [self apollo_cellNamed:@"star" image:ApolloSnowStarImage()];
    star.birthRate = 1.1;
    star.velocity = 24;
    star.velocityRange = 8;
    star.yAcceleration = 1.5;
    star.scale = 0.55;
    star.scaleRange = 0.18;
    star.spinRange = 1.4;

    [self apollo_emitter].emitterCells = @[ left, right, star ];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    // Emitter geometry only (no Auto Layout inputs): keep the line spanning the
    // top edge after folds, rotations and detent changes, and scale the birth
    // rate so wider sheets snow as densely as a phone-width one.
    CGRect bounds = self.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CAEmitterLayer *emitter = [self apollo_emitter];
    emitter.emitterPosition = CGPointMake(CGRectGetMidX(bounds), -12);
    emitter.emitterSize = CGSizeMake(CGRectGetWidth(bounds) * 1.1, 1);
    emitter.birthRate = _snowing ? (float)(_density * MAX(0.6, CGRectGetWidth(bounds) / 390.0)) : 0;
    [CATransaction commit];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (![self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previous]) return;
    CGColorRef color = [self apollo_flakeColor].CGColor;
    for (CAEmitterCell *cell in [self apollo_emitter].emitterCells) {
        [[self apollo_emitter] setValue:(__bridge id)color forKeyPath:[NSString stringWithFormat:@"emitterCells.%@.color", cell.name]];
    }
}

- (void)apollo_startSnowing {
    // Start ten seconds in, so flakes are already drifting down the top half
    // of the sheet as the header lands instead of all entering at the top.
    [self apollo_startSnowingSecondsIn:10.0];
}

- (void)apollo_startSnowingSecondsIn:(CFTimeInterval)secondsIn {
    _wanted = YES;
    if (_snowing) return;
    if (UIAccessibilityIsReduceMotionEnabled()) {
        ApolloLog(@"[Snow] Snowfall skipped (Reduce Motion)");
        return;
    }
    _snowing = YES;
    [self apollo_installCells];
    // beginTime is in the superlayer's clock. The emitter's own clock already
    // carries the previous beginTime, so converting into it would push a
    // restart (Reduce Motion switched back off) far into the past.
    CAEmitterLayer *emitter = [self apollo_emitter];
    emitter.beginTime = [emitter.superlayer convertTime:CACurrentMediaTime() fromLayer:nil] - secondsIn;
    [self setNeedsLayout];
    [self layoutIfNeeded];
    ApolloLog(@"[Snow] Snowfall started across %.0fx%.0f (birth rate x%.2f)",
              CGRectGetWidth(self.bounds), CGRectGetHeight(self.bounds), emitter.birthRate);
}

- (void)apollo_setDensity:(CGFloat)density {
    _density = MAX(0.0, density);
    [self setNeedsLayout];
}

// A flake crosses a phone-tall view in under 20 s and an open iPhone Duo in
// under 30, so starting that far in shows the view as full as this density
// ever gets it.
- (void)apollo_refill {
    if (!_snowing) return;
    [self apollo_clearSnow];
    [self apollo_startSnowingSecondsIn:30.0];
}

// Stops and clears the flakes already falling, not just new ones.
- (void)apollo_clearSnow {
    _snowing = NO;
    CAEmitterLayer *emitter = [self apollo_emitter];
    emitter.birthRate = 0;
    emitter.emitterCells = nil;
}

- (void)apollo_stopSnowing {
    _wanted = NO;
    if (_snowing) [self apollo_clearSnow];
}

- (void)apollo_reduceMotionChanged:(NSNotification *)note {
    // Before the sheet has appeared there's nothing to stop or resume.
    if (!_wanted) return;
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        [self apollo_startSnowing];
        return;
    }
    if (!_snowing) return;
    [self apollo_clearSnow];
    ApolloLog(@"[Snow] Snowfall stopped (Reduce Motion turned on)");
}

@end

UIView *ApolloSnowMakeSnowfallView(void) {
    return [[ApolloSnowfallView alloc] initWithFrame:CGRectZero];
}

void ApolloSnowStartSnowfall(UIView *snowfallView) {
    if ([snowfallView isKindOfClass:[ApolloSnowfallView class]]) {
        [(ApolloSnowfallView *)snowfallView apollo_startSnowing];
    }
}

void ApolloSnowStopSnowfall(UIView *snowfallView) {
    if ([snowfallView isKindOfClass:[ApolloSnowfallView class]]) {
        [(ApolloSnowfallView *)snowfallView apollo_stopSnowing];
    }
}

void ApolloSnowSetSnowfallDensity(UIView *snowfallView, CGFloat density) {
    if ([snowfallView isKindOfClass:[ApolloSnowfallView class]]) {
        [(ApolloSnowfallView *)snowfallView apollo_setDensity:density];
    }
}

void ApolloSnowRefillSnowfall(UIView *snowfallView) {
    if ([snowfallView isKindOfClass:[ApolloSnowfallView class]]) {
        [(ApolloSnowfallView *)snowfallView apollo_refill];
    }
}

// MARK: - Snow cap

@interface ApolloSnowCapView : UIView
- (instancetype)initWithCornerRadius:(CGFloat)cornerRadius rise:(CGFloat)rise inset:(CGFloat)inset seed:(uint32_t)seed;
- (void)apollo_setTarget:(UIView *)target;
- (UIView *)apollo_target;
- (CGFloat)apollo_rise;
- (CGFloat)apollo_inset;
- (CGFloat)apollo_hang;
- (void)apollo_setHang:(CGFloat)hang;
@end

// Extra room above the mound, so the highest lumps stay inside the cap's
// bounds (the gradient fill only covers the bounds).
static const CGFloat kApolloSnowCapHeadroom = 3.0;

@implementation ApolloSnowCapView {
    CGFloat _cornerRadius;   // the target's corner radius; < 0 follows the target as a capsule
    __weak UIView *_target;  // read for a capsule's radius
    CGFloat _builtForRadius;
    CGFloat _rise;           // how far the mound sits above the target's top edge
    CGFloat _inset;          // how far the cap overhangs each side of the target
    CGFloat _hang;           // how far the cap reaches below the target's top edge
    uint32_t _seed;
    CGSize _builtForSize;
    // The most mounds and drips a width has needed. The path keeps that many
    // segments, so a resize morphs it (Core Animation only morphs paths with
    // matching segments); a narrower width flattens the ones it doesn't use.
    NSInteger _mounds;
    NSInteger _drips;
    CAGradientLayer *_fill;
    CAShapeLayer *_shape;
}

- (instancetype)initWithCornerRadius:(CGFloat)cornerRadius rise:(CGFloat)rise inset:(CGFloat)inset seed:(uint32_t)seed {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _cornerRadius = cornerRadius;
        _rise = rise;
        _inset = inset;
        _seed = seed;
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        self.accessibilityElementsHidden = YES;

        _shape = [CAShapeLayer layer];
        _fill = [CAGradientLayer layer];
        _fill.startPoint = CGPointMake(0.5, 0.0);
        _fill.endPoint = CGPointMake(0.5, 1.0);
        _fill.mask = _shape;
        [self.layer addSublayer:_fill];
        self.layer.shadowOffset = CGSizeMake(0, 0.8);
        [self apollo_applyColors];
    }
    return self;
}

- (void)apollo_applyColors {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *top = dark ? [UIColor colorWithWhite:0.96 alpha:1.0] : UIColor.whiteColor;
    UIColor *bottom = dark ? [UIColor colorWithRed:0.80 green:0.87 blue:0.95 alpha:1.0]
                           : [UIColor colorWithRed:0.86 green:0.92 blue:0.98 alpha:1.0];
    _fill.colors = @[ (id)top.CGColor, (id)top.CGColor, (id)bottom.CGColor ];
    _fill.locations = @[ @0.0, @0.35, @1.0 ];
    // A soft edge so the white mound still reads against a white sheet.
    self.layer.shadowColor = (dark ? UIColor.blackColor
                                   : [UIColor colorWithRed:0.22 green:0.32 blue:0.48 alpha:1.0]).CGColor;
    self.layer.shadowOpacity = dark ? 0.5f : 0.32f;
    self.layer.shadowRadius = dark ? 1.5 : 1.2;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previous]) {
        [self apollo_applyColors];
    }
}

// Deterministic jitter, so a cap keeps its shape across relayouts.
static CGFloat ApolloSnowCapRandom(uint32_t *state) {
    *state = *state * 1664525u + 1013904223u;
    return (CGFloat)(*state >> 8) / (CGFloat)(1u << 24);
}

- (void)apollo_setTarget:(UIView *)target {
    _target = target;
}

- (UIView *)apollo_target { return _target; }
- (CGFloat)apollo_rise { return _rise; }
- (CGFloat)apollo_inset { return _inset; }
- (CGFloat)apollo_hang { return _hang; }
- (void)apollo_setHang:(CGFloat)hang { _hang = hang; }

// A capsule's radius is half its target's narrower side (its height on a bottom
// bar, its width on a vertical rail), which changes as a tab bar minimizes.
- (CGFloat)apollo_currentCornerRadius {
    if (_cornerRadius >= 0) return _cornerRadius;
    CGSize size = _target.bounds.size;
    return MIN(size.width, size.height) / 2.0;
}

// The control point for the snow's underside between the end of a drape and
// the face: on a rounded target, the chord's midpoint pulled toward the
// corner's center, so the underside stays on the target rather than showing a
// sliver of background under the snow.
static CGPoint ApolloSnowCapUnderside(CGPoint a, CGPoint b, CGPoint center, BOOL rounded, CGPoint squareControl) {
    if (!rounded) return squareControl;
    CGPoint mid = CGPointMake((a.x + b.x) / 2.0, (a.y + b.y) / 2.0);
    CGFloat dx = center.x - mid.x, dy = center.y - mid.y, len = hypot(dx, dy);
    if (len < 0.01) return mid;
    return CGPointMake(mid.x + dx / len * 2.0, mid.y + dy / len * 2.0);
}

- (UIBezierPath *)apollo_pathForSize:(CGSize)size radius:(CGFloat)radius {
    uint32_t state = _seed * 2654435761u + 1u;
    CGFloat W = size.width, H = size.height;
    CGFloat x0 = _inset, x1 = W - _inset;          // the target's left and right edges
    CGFloat top = _rise + kApolloSnowCapHeadroom;  // the target's top edge
    CGFloat R = MIN(radius, (x1 - x0) / 2.0);
    CGFloat hang = H - top;                        // room below the target's top edge
    CGFloat drape = MIN(R * 0.65, hang - 2.0);     // how far the ends slide over the corners
    CGFloat face = top + MIN(6.0, hang * 0.38);    // the snow's lower edge on the face
    CGFloat maxDrip = MAX(1.0, H - face - 0.5);
    CGFloat shoulder = R * 0.55;

    // Each end drapes over the corner with a rounded top and lands on the
    // target's edge. On a rounded target that edge curves inward, so the end
    // lands on the corner's arc (plus a hair of overhang) rather than out at
    // the straight side, where it would hang in the air past the corner.
    BOOL rounded = R >= 4.0;
    CGFloat overhang = 1.0;
    CGFloat cornerInset = rounded ? R - sqrt(MAX(0.0, R * R - (R - drape) * (R - drape))) : 0;
    CGPoint leftCenter = CGPointMake(x0 + R, top + R), rightCenter = CGPointMake(x1 - R, top + R);
    CGPoint leftEnd = CGPointMake(x0 + cornerInset - overhang, top + drape);
    CGPoint rightEnd = CGPointMake(W - leftEnd.x, leftEnd.y);

    UIBezierPath *path = [UIBezierPath bezierPath];
    // Left end, draped over the corner, then up onto the top edge.
    [path moveToPoint:leftEnd];
    [path addQuadCurveToPoint:CGPointMake(x0 + shoulder, top - _rise * 0.78)
                 controlPoint:CGPointMake(leftEnd.x - 1.5, top - _rise * 0.55)];

    // Mounds along the top, of uneven widths and heights so it reads as a
    // drift rather than a scalloped trim. As many as this width needs, so a cap
    // that shrank looks just like one made at this size.
    CGFloat spanStart = x0 + shoulder, spanEnd = x1 - shoulder;
    NSInteger mounds = MIN(64, MAX(2, (NSInteger)lround((spanEnd - spanStart) / 64.0)));
    _mounds = MAX(_mounds, mounds);
    CGFloat weights[64], total = 0;
    for (NSInteger i = 0; i < mounds; i++) {
        weights[i] = 0.65 + 0.7 * ApolloSnowCapRandom(&state);
        total += weights[i];
    }
    CGFloat startX = spanStart;
    for (NSInteger i = 0; i < mounds; i++) {
        CGFloat width = (spanEnd - spanStart) * weights[i] / total;
        BOOL last = (i == mounds - 1);
        CGFloat endY = last ? top - _rise * 0.78 : top - _rise * (0.5 + 0.3 * ApolloSnowCapRandom(&state));
        CGFloat peakX = startX + width * (0.3 + 0.4 * ApolloSnowCapRandom(&state));
        CGFloat peakY = top - _rise * (1.05 + 0.35 * ApolloSnowCapRandom(&state));
        [path addQuadCurveToPoint:CGPointMake(startX + width, endY) controlPoint:CGPointMake(peakX, peakY)];
        startX += width;
    }
    // The mounds a wider size had, flat at the end of the top edge.
    CGPoint topEnd = path.currentPoint;
    for (NSInteger i = mounds; i < _mounds; i++) [path addQuadCurveToPoint:topEnd controlPoint:topEnd];

    // Right end, over the corner and down.
    [path addQuadCurveToPoint:rightEnd controlPoint:CGPointMake(rightEnd.x + 1.5, top - _rise * 0.55)];
    CGPoint rightFace = CGPointMake(x1 - R * 0.45, face);
    [path addQuadCurveToPoint:rightFace
                 controlPoint:ApolloSnowCapUnderside(rightEnd, rightFace, rightCenter, rounded, CGPointMake(x1 - 1.0, face + 1.0))];

    // The lower edge back to the left, with a few drips down the face.
    CGFloat dripLeft = x0 + R, dripRight = x1 - R;
    NSInteger drips = MAX(1, (NSInteger)((dripRight - dripLeft) / 70.0));
    _drips = MAX(_drips, drips);
    CGFloat cursor = x1 - R * 0.45;
    // The drips a wider size had, flat where the lower edge starts.
    for (NSInteger i = drips; i < _drips; i++) {
        CGPoint flat = path.currentPoint;
        [path addQuadCurveToPoint:flat controlPoint:flat];
        [path addCurveToPoint:flat controlPoint1:flat controlPoint2:flat];
        [path addCurveToPoint:flat controlPoint1:flat controlPoint2:flat];
    }
    for (NSInteger i = drips - 1; i >= 0; i--) {
        CGFloat slot = (dripRight - dripLeft) / drips;
        CGFloat cx = dripLeft + slot * (i + 0.3 + 0.4 * ApolloSnowCapRandom(&state));
        CGFloat w = MIN(slot * 0.3, 3.5 + 3.0 * ApolloSnowCapRandom(&state));
        CGFloat L = MIN(maxDrip, (0.3 + 0.7 * ApolloSnowCapRandom(&state)) * maxDrip);
        // A round button has no room for a drip. As one stretches (a morph, a tab
        // bar shrinking to its pill) a full-length drip would hang as a thin
        // sliver, so drips shrink away as their slot narrows.
        CGFloat room = MIN(1.0, MAX(0.0, (slot - 14.0) / 16.0));
        w *= room;
        L *= room;
        // A gentle wave up to the drip.
        [path addQuadCurveToPoint:CGPointMake(cx + w, face)
                     controlPoint:CGPointMake((cursor + cx + w) / 2.0, face + 0.5 + 2.5 * ApolloSnowCapRandom(&state))];
        [path addCurveToPoint:CGPointMake(cx, face + L)
                controlPoint1:CGPointMake(cx + w * 0.9, face + L * 0.6)
                controlPoint2:CGPointMake(cx + w * 0.6, face + L)];
        [path addCurveToPoint:CGPointMake(cx - w, face)
                controlPoint1:CGPointMake(cx - w * 0.6, face + L)
                controlPoint2:CGPointMake(cx - w * 0.9, face + L * 0.6)];
        cursor = cx - w;
    }
    CGFloat leftFace = x0 + R * 0.45;
    [path addQuadCurveToPoint:CGPointMake(leftFace, face)
                 controlPoint:CGPointMake((cursor + leftFace) / 2.0, face + 0.5 + 2.5 * ApolloSnowCapRandom(&state))];
    [path addQuadCurveToPoint:leftEnd
                 controlPoint:ApolloSnowCapUnderside(CGPointMake(leftFace, face), leftEnd, leftCenter, rounded,
                                                     CGPointMake(x0 + 1.0, face + 1.0))];
    [path closePath];
    return path;
}

// A copy of the animation resizing this view (a tab bar minimizing or
// expanding), for the path, so the snow reshapes with its target instead of
// snapping to the final shape.
- (CAAnimation *)apollo_pathAnimationFrom:(CGPathRef)from to:(CGPathRef)to {
    CAAnimation *resize = nil;
    for (NSString *key in @[ @"bounds.size", @"bounds", @"bounds.size.width" ]) {
        resize = [self.layer animationForKey:key];
        if (resize) break;
    }
    if (!resize || !from) return nil;
    CABasicAnimation *animation;
    if ([resize isKindOfClass:CASpringAnimation.class]) {
        CASpringAnimation *spring = (CASpringAnimation *)resize;
        CASpringAnimation *copy = [CASpringAnimation animationWithKeyPath:@"path"];
        copy.mass = spring.mass;
        copy.stiffness = spring.stiffness;
        copy.damping = spring.damping;
        copy.initialVelocity = spring.initialVelocity;
        animation = copy;
    } else {
        animation = [CABasicAnimation animationWithKeyPath:@"path"];
    }
    animation.duration = resize.duration;
    animation.beginTime = resize.beginTime;
    animation.timingFunction = resize.timingFunction;
    animation.fillMode = kCAFillModeBackwards;
    animation.fromValue = (__bridge id)from;
    animation.toValue = (__bridge id)to;
    return animation;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    // Layer geometry only; nothing here feeds Auto Layout.
    CGSize size = self.bounds.size;
    CGFloat radius = [self apollo_currentCornerRadius];
    if (size.width < 8 || size.height < 4) return;
    if (CGSizeEqualToSize(size, _builtForSize) && radius == _builtForRadius) return;
    _builtForSize = size;
    _builtForRadius = radius;
    UIBezierPath *path = [self apollo_pathForSize:size radius:radius];
    CGPathRef shown = ((CAShapeLayer *)_shape.presentationLayer ?: _shape).path;
    CAAnimation *animation = [self apollo_pathAnimationFrom:shown to:path.CGPath];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // Wider than any target, so only the path changes as the cap resizes; the
    // gradient runs top to bottom, so its width doesn't show.
    CGRect fill = CGRectMake(0, 0, MAX(4000.0, size.width), size.height);
    _fill.frame = fill;
    _shape.frame = fill;
    _shape.path = path.CGPath;
    self.layer.shadowPath = path.CGPath;
    if (animation) {
        [_shape addAnimation:animation forKey:@"path"];
        CABasicAnimation *shadow = [animation copy];
        shadow.keyPath = @"shadowPath";
        [self.layer addAnimation:shadow forKey:@"shadowPath"];
    }
    [CATransaction commit];
}

@end

static ApolloSnowCapView *ApolloSnowMakeCapView(UIView *target, CGFloat cornerRadius, BOOL compact, uint32_t seed) {
    // A button gets a taller mound and longer drips than the 64pt header icon.
    CGFloat rise = compact ? 6.0 : 10.0;
    CGFloat hang = compact ? 9.0 : 16.0;
    CGFloat inset = compact ? 2.0 : 3.0;
    ApolloSnowCapView *cap = [[ApolloSnowCapView alloc] initWithCornerRadius:cornerRadius rise:rise inset:inset seed:seed];
    [cap apollo_setTarget:target];
    [cap apollo_setHang:hang];
    return cap;
}

UIView *ApolloSnowAddCap(UIView *target, UIView *container, CGFloat cornerRadius, BOOL compact, uint32_t seed) {
    ApolloSnowCapView *cap = ApolloSnowMakeCapView(target, cornerRadius, compact, seed);
    CGFloat rise = [cap apollo_rise], inset = [cap apollo_inset], hang = [cap apollo_hang];
    if (container == target) {
        // Inside the target, sized by autoresizing: no constraint reaches
        // outside it, so UIKit can move a view it owns (a tab bar platter)
        // between parents without tearing down our constraints.
        CGRect bounds = target.bounds;
        CGFloat height = rise + kApolloSnowCapHeadroom + hang;
        cap.frame = CGRectMake(-inset, -(rise + kApolloSnowCapHeadroom), CGRectGetWidth(bounds) + 2 * inset, height);
        cap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleBottomMargin;
        // Over the target's own content (icons, and the glass that swells as it's
        // pressed), whatever UIKit adds to it later, so the snow stays solid.
        cap.layer.zPosition = 1000;
        [target addSubview:cap];
        return cap;
    }
    cap.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:cap];
    [NSLayoutConstraint activateConstraints:@[
        [cap.leadingAnchor constraintEqualToAnchor:target.leadingAnchor constant:-inset],
        [cap.trailingAnchor constraintEqualToAnchor:target.trailingAnchor constant:inset],
        [cap.topAnchor constraintEqualToAnchor:target.topAnchor constant:-(rise + kApolloSnowCapHeadroom)],
        [cap.heightAnchor constraintEqualToConstant:rise + kApolloSnowCapHeadroom + hang],
    ]];
    return cap;
}

UIView *ApolloSnowMakeFloatingCap(CGFloat cornerRadius, BOOL compact, uint32_t seed) {
    return ApolloSnowMakeCapView(nil, cornerRadius, compact, seed);
}

void ApolloSnowPlaceCap(UIView *capView, UIView *target) {
    if (!capView.superview) return;
    ApolloSnowPlaceCapOverFrame(capView, target, [target convertRect:target.bounds toView:capView.superview]);
}

void ApolloSnowPlaceCapOverFrame(UIView *capView, UIView *target, CGRect frame) {
    if (![capView isKindOfClass:ApolloSnowCapView.class] || !capView.superview) return;
    ApolloSnowCapView *cap = (ApolloSnowCapView *)capView;
    CGFloat rise = [cap apollo_rise], inset = [cap apollo_inset];
    CGRect capFrame = CGRectMake(CGRectGetMinX(frame) - inset, CGRectGetMinY(frame) - (rise + kApolloSnowCapHeadroom),
                                 CGRectGetWidth(frame) + 2 * inset, rise + kApolloSnowCapHeadroom + [cap apollo_hang]);
    // Already there: a slide in flight carries on.
    if ([cap apollo_target] == target && CGRectEqualToRect(cap.frame, capFrame)) return;
    [cap apollo_setTarget:target];
    cap.frame = capFrame;
    // Rebuild the path now, inside any animation block, so it reshapes with the frame.
    [cap layoutIfNeeded];
}

UIView *ApolloSnowCapTarget(UIView *capView) {
    if (![capView isKindOfClass:ApolloSnowCapView.class]) return nil;
    return [(ApolloSnowCapView *)capView apollo_target];
}
