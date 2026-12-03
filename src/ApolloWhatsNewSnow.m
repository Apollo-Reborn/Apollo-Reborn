// ApolloWhatsNewSnow — snowy look for the 4.2.0 What's New sheet (Ye Snow
// Guardian icon, falling snow, snow caps). See ApolloWhatsNewSnow.h for when it
// applies and how to remove it.
//
// Snowfall: the view's own layer is a CAEmitterLayer with a thin rectangle
// emitter just above its top edge. Three cells: two soft dots that drift slightly left or
// right as they fall, and a few six-armed flakes that turn slowly. The emitter
// is sized to the view on every layout, and its birth rate scales with the
// width, so a wide sheet (the open iPhone Duo) gets the same density as a
// phone. Flakes are white in Dark Mode and an icy blue in Light Mode, where
// white would vanish against the sheet.
//
// Snow cap: a CAShapeLayer path (mounds along the top, draped over both
// corners, a few drips down the face) filled with a white-to-ice gradient and a
// soft shadow, so it reads on a light sheet and on any accent fill. The path is
// rebuilt only when the cap's size changes.

#import "ApolloWhatsNewSnow.h"

#import <QuartzCore/QuartzCore.h>

#import "ApolloCommon.h"

// The snowy release (December 2026).
static NSArray<NSString *> *ApolloWhatsNewSnowVersions(void) {
    return @[ @"4.2.0" ];
}

BOOL ApolloWhatsNewSnowWantedForVersion(NSString *version) {
    return [ApolloWhatsNewSnowVersions() containsObject:version];
}

UIImage *ApolloWhatsNewSnowIcon(void) {
    // Apollo's alternate icon files for "ye-snow-guardian" (CFBundleIconFiles
    // app-icon-iphone-ye-snow-guardian, @2x/@3x), with the iPad files as a
    // fallback. imageNamed: reads Apollo's crushed PNGs and picks the scale.
    for (NSString *name in @[ @"app-icon-iphone-ye-snow-guardian",
                              @"app-icon-ipad-pro-ye-snow-guardian",
                              @"app-icon-ipad-ye-snow-guardian" ]) {
        UIImage *image = [UIImage imageNamed:name inBundle:NSBundle.mainBundle compatibleWithTraitCollection:nil];
        if (image) return image;
    }
    ApolloLog(@"[WhatsNew] Ye Snow Guardian icon missing from Apollo's bundle; keeping the app icon");
    return nil;
}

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

@interface ApolloWhatsNewSnowfallView : UIView
@end

@implementation ApolloWhatsNewSnowfallView {
    BOOL _wanted;    // the sheet asked for snow (ApolloWhatsNewStartSnowfall)
    BOOL _snowing;   // flakes are being emitted right now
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
        emitter.birthRate = 0;   // nothing until ApolloWhatsNewStartSnowfall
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
    cell.lifetime = 26;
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
    emitter.birthRate = _snowing ? (float)MAX(0.6, CGRectGetWidth(bounds) / 390.0) : 0;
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
    _wanted = YES;
    if (_snowing) return;
    if (UIAccessibilityIsReduceMotionEnabled()) {
        ApolloLog(@"[WhatsNew] Snowfall skipped (Reduce Motion)");
        return;
    }
    _snowing = YES;
    [self apollo_installCells];
    // Start ten seconds in, so flakes are already drifting down the top half
    // of the sheet as the header lands instead of all entering at the top.
    // beginTime is in the superlayer's clock. The emitter's own clock already
    // carries the previous beginTime, so converting into it would push a
    // restart (Reduce Motion switched back off) far into the past.
    CAEmitterLayer *emitter = [self apollo_emitter];
    emitter.beginTime = [emitter.superlayer convertTime:CACurrentMediaTime() fromLayer:nil] - 10.0;
    [self setNeedsLayout];
    [self layoutIfNeeded];
    ApolloLog(@"[WhatsNew] Snowfall started across %.0fx%.0f (birth rate x%.2f)",
              CGRectGetWidth(self.bounds), CGRectGetHeight(self.bounds), emitter.birthRate);
}

- (void)apollo_reduceMotionChanged:(NSNotification *)note {
    // Before the sheet has appeared there's nothing to stop or resume.
    if (!_wanted) return;
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        [self apollo_startSnowing];
        return;
    }
    if (!_snowing) return;
    _snowing = NO;
    // Dropping the cells clears the flakes already falling, not just new ones.
    CAEmitterLayer *emitter = [self apollo_emitter];
    emitter.birthRate = 0;
    emitter.emitterCells = nil;
    ApolloLog(@"[WhatsNew] Snowfall stopped (Reduce Motion turned on)");
}

@end

UIView *ApolloWhatsNewMakeSnowfallView(void) {
    return [[ApolloWhatsNewSnowfallView alloc] initWithFrame:CGRectZero];
}

void ApolloWhatsNewStartSnowfall(UIView *snowfallView) {
    if ([snowfallView isKindOfClass:[ApolloWhatsNewSnowfallView class]]) {
        [(ApolloWhatsNewSnowfallView *)snowfallView apollo_startSnowing];
    }
}

// MARK: - Snow cap

@interface ApolloWhatsNewSnowCapView : UIView
- (instancetype)initWithCornerRadius:(CGFloat)cornerRadius rise:(CGFloat)rise inset:(CGFloat)inset seed:(uint32_t)seed;
@end

// Extra room above the mound, so the highest lumps stay inside the cap's
// bounds (the gradient fill only covers the bounds).
static const CGFloat kApolloSnowCapHeadroom = 3.0;

@implementation ApolloWhatsNewSnowCapView {
    CGFloat _cornerRadius;   // the target's corner radius
    CGFloat _rise;           // how far the mound sits above the target's top edge
    CGFloat _inset;          // how far the cap overhangs each side of the target
    uint32_t _seed;
    CGSize _builtForSize;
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

- (UIBezierPath *)apollo_pathForSize:(CGSize)size {
    uint32_t state = _seed * 2654435761u + 1u;
    CGFloat W = size.width, H = size.height;
    CGFloat x0 = _inset, x1 = W - _inset;          // the target's left and right edges
    CGFloat top = _rise + kApolloSnowCapHeadroom;  // the target's top edge
    CGFloat R = MIN(_cornerRadius, (x1 - x0) / 2.0);
    CGFloat hang = H - top;                        // room below the target's top edge
    CGFloat drape = MIN(R * 0.65, hang - 2.0);     // how far the ends slide over the corners
    CGFloat face = top + MIN(6.0, hang * 0.38);    // the snow's lower edge on the face
    CGFloat maxDrip = MAX(1.0, H - face - 0.5);
    CGFloat shoulder = R * 0.55;

    UIBezierPath *path = [UIBezierPath bezierPath];
    // Left end, draped over the corner, then up onto the top edge.
    [path moveToPoint:CGPointMake(x0 - 1.0, top + drape)];
    [path addQuadCurveToPoint:CGPointMake(x0 + shoulder, top - _rise * 0.78)
                 controlPoint:CGPointMake(x0 - 2.5, top - _rise * 0.55)];

    // Mounds along the top, of uneven widths and heights so it reads as a
    // drift rather than a scalloped trim.
    CGFloat spanStart = x0 + shoulder, spanEnd = x1 - shoulder;
    NSInteger mounds = MAX(2, (NSInteger)lround((spanEnd - spanStart) / 64.0));
    CGFloat weights[64], total = 0;
    mounds = MIN(mounds, 64);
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

    // Right end, over the corner and down.
    [path addQuadCurveToPoint:CGPointMake(x1 + 1.0, top + drape)
                 controlPoint:CGPointMake(x1 + 2.5, top - _rise * 0.55)];
    [path addQuadCurveToPoint:CGPointMake(x1 - R * 0.45, face)
                 controlPoint:CGPointMake(x1 - 1.0, face + 1.0)];

    // The lower edge back to the left, with a few drips down the face.
    CGFloat dripLeft = x0 + R, dripRight = x1 - R;
    NSInteger drips = MAX(1, (NSInteger)((dripRight - dripLeft) / 70.0));
    CGFloat cursor = x1 - R * 0.45;
    for (NSInteger i = drips - 1; i >= 0; i--) {
        CGFloat slot = (dripRight - dripLeft) / drips;
        CGFloat cx = dripLeft + slot * (i + 0.3 + 0.4 * ApolloSnowCapRandom(&state));
        CGFloat w = MIN(slot * 0.3, 3.5 + 3.0 * ApolloSnowCapRandom(&state));
        CGFloat L = MIN(maxDrip, (0.3 + 0.7 * ApolloSnowCapRandom(&state)) * maxDrip);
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
    [path addQuadCurveToPoint:CGPointMake(x0 - 1.0, top + drape)
                 controlPoint:CGPointMake(x0 + 1.0, face + 1.0)];
    [path closePath];
    return path;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    // Layer geometry only; nothing here feeds Auto Layout.
    CGSize size = self.bounds.size;
    if (size.width < 8 || size.height < 4 || CGSizeEqualToSize(size, _builtForSize)) return;
    _builtForSize = size;
    UIBezierPath *path = [self apollo_pathForSize:size];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fill.frame = self.bounds;
    _shape.frame = self.bounds;
    _shape.path = path.CGPath;
    self.layer.shadowPath = path.CGPath;
    [CATransaction commit];
}

@end

UIView *ApolloWhatsNewAddSnowCap(UIView *target, UIView *container, CGFloat cornerRadius, BOOL compact, uint32_t seed) {
    // A button gets a taller mound and longer drips than the 64pt header icon.
    CGFloat rise = compact ? 6.0 : 10.0;
    CGFloat hang = compact ? 9.0 : 16.0;
    CGFloat inset = compact ? 2.0 : 3.0;
    ApolloWhatsNewSnowCapView *cap = [[ApolloWhatsNewSnowCapView alloc] initWithCornerRadius:cornerRadius rise:rise inset:inset seed:seed];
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
