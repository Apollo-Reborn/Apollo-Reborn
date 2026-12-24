// ApolloWhatsNewChristmas — Christmas look for the 4.2.1 and 4.3.0 What's New sheets
// (North Pole icon, red and green accents, twinkling lights, Santa's sleigh).
// See ApolloWhatsNewChristmas.h for when it applies and how to remove it.
//
// Lights: a CAShapeLayer wire hung in shallow swags across the view's width,
// with a small glowing bulb (a CAShapeLayer capsule plus a dark cap) every
// ~28pt, cycling red, gold, green and blue. Each bulb twinkles on its own
// period and phase. Rebuilt only when the width changes.
//
// Sleigh: one overlay view driven by a CADisplayLink. The team (four reindeer,
// Rudolph in front with a glowing nose, then the sleigh) follows a fixed
// Catmull-Rom path, every member a set distance behind the one in front, so the
// team bends around the curves together. Each member faces the way it's flying:
// the art faces right, flips through a quick squash when the path turns back,
// and pitches with the climb or dive, so the team never flies upside down. Reins
// join them, and a CAEmitterLayer whose position follows the back of the sleigh
// leaves a trail of falling sparkles. The reindeer are Apple's 🦌 emoji (cropped
// to their pixels and flipped to face right), Santa is 🎅 sitting in a drawn red
// and gold sleigh with a 🎁 behind him.

#import "ApolloWhatsNewChristmas.h"

#import <QuartzCore/QuartzCore.h>

#import "ApolloCommon.h"

// The Christmas releases (December 2026).
static NSArray<NSString *> *ApolloWhatsNewChristmasVersions(void) {
    return @[ @"4.2.1", @"4.3.0" ];
}

BOOL ApolloWhatsNewChristmasWantedForVersion(NSString *version) {
    return [ApolloWhatsNewChristmasVersions() containsObject:version];
}

static UIImage *ApolloWhatsNewChristmasBundledIcon(NSString *name) {
    NSString *path = ApolloBundledResourcePath(name, @"png");
    NSData *data = path ? [NSData dataWithContentsOfFile:path] : nil;
    return data ? [UIImage imageWithData:data scale:3.0] : nil;   // 192px = 64pt @3x
}

UIImage *ApolloWhatsNewChristmasIcon(void) {
    UIImage *light = ApolloWhatsNewChristmasBundledIcon(@"WhatsNewNorthPole");
    UIImage *dark = ApolloWhatsNewChristmasBundledIcon(@"WhatsNewNorthPoleDark");
    if (light && dark) {
        // One image whose variant follows the image view's appearance.
        UITraitCollection *lightTraits = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleLight];
        UITraitCollection *darkTraits = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleDark];
        UIImageAsset *asset = [[UIImageAsset alloc] init];
        [asset registerImage:light withTraitCollection:lightTraits];
        [asset registerImage:dark withTraitCollection:darkTraits];
        return [asset imageWithTraitCollection:lightTraits];
    }
    if (light) return light;

    // Fallback: Apollo's alternate icon files for "santapollo" (CFBundleIconFiles
    // app-icon-iphone-santapollo, @2x/@3x), with the iPad files after them.
    ApolloLog(@"[WhatsNew] North Pole icon missing from the bundle; trying Santapollo");
    for (NSString *name in @[ @"app-icon-iphone-santapollo",
                              @"app-icon-ipad-pro-santapollo",
                              @"app-icon-ipad-santapollo" ]) {
        UIImage *image = [UIImage imageNamed:name inBundle:NSBundle.mainBundle compatibleWithTraitCollection:nil];
        if (image) return image;
    }
    ApolloLog(@"[WhatsNew] Santapollo icon missing from Apollo's bundle; keeping the app icon");
    return nil;
}

UIColor *ApolloWhatsNewChristmasAccent(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.91 green:0.22 blue:0.24 alpha:1.0]
            : [UIColor colorWithRed:0.79 green:0.11 blue:0.15 alpha:1.0];
    }];
}

UIColor *ApolloWhatsNewChristmasGreen(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.22 green:0.70 blue:0.38 alpha:1.0]
            : [UIColor colorWithRed:0.08 green:0.50 blue:0.24 alpha:1.0];
    }];
}

static CGFloat ApolloXmasRandom(CGFloat lo, CGFloat hi) {
    return lo + (hi - lo) * ((CGFloat)arc4random_uniform(10001) / 10000.0);
}

// MARK: - Lights

static const CGFloat kApolloLightsHeight = 36.0;
static const CGFloat kApolloLightsAnchorY = 5.0;     // where the wire is pinned
static const CGFloat kApolloLightsSag = 13.0;        // how far each swag droops
static const CGFloat kApolloLightsBulbSpacing = 28.0;

CGFloat ApolloWhatsNewChristmasLightsHeight(void) {
    return kApolloLightsHeight;
}

static NSArray<UIColor *> *ApolloLightsBulbColors(void) {
    return @[ [UIColor colorWithRed:0.98 green:0.20 blue:0.22 alpha:1.0],    // red
              [UIColor colorWithRed:1.00 green:0.78 blue:0.20 alpha:1.0],    // gold
              [UIColor colorWithRed:0.18 green:0.80 blue:0.36 alpha:1.0],    // green
              [UIColor colorWithRed:0.25 green:0.55 blue:1.00 alpha:1.0] ];  // blue
}

@interface ApolloWhatsNewChristmasLightsView : UIView
@end

@implementation ApolloWhatsNewChristmasLightsView {
    CGFloat _builtForWidth;
    CAShapeLayer *_wire;
    NSMutableArray<CALayer *> *_bulbs;   // the glowing glass of each bulb (twinkles)
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        self.accessibilityElementsHidden = YES;
        _bulbs = [NSMutableArray array];
        _wire = [CAShapeLayer layer];
        _wire.fillColor = nil;
        _wire.lineWidth = 1.5;
        _wire.lineCap = kCALineCapRound;
        [self.layer addSublayer:_wire];
        [self apollo_applyWireColor];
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

- (void)apollo_applyWireColor {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    _wire.strokeColor = (dark ? [UIColor colorWithRed:0.30 green:0.42 blue:0.32 alpha:1.0]
                              : [UIColor colorWithRed:0.12 green:0.26 blue:0.15 alpha:1.0]).CGColor;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previous]) {
        [self apollo_applyWireColor];
    }
}

// The point and slope at t (0...1) on the quadratic swag from a to b.
static CGPoint ApolloLightsSwagPoint(CGPoint a, CGPoint c, CGPoint b, CGFloat t, CGFloat *outAngle) {
    CGFloat u = 1.0 - t;
    CGPoint p = CGPointMake(u * u * a.x + 2 * u * t * c.x + t * t * b.x,
                            u * u * a.y + 2 * u * t * c.y + t * t * b.y);
    if (outAngle) {
        CGFloat dx = 2 * u * (c.x - a.x) + 2 * t * (b.x - c.x);
        CGFloat dy = 2 * u * (c.y - a.y) + 2 * t * (b.y - c.y);
        *outAngle = atan2(dy, dx);
    }
    return p;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    // Layer geometry only; nothing here feeds Auto Layout.
    CGFloat width = CGRectGetWidth(self.bounds);
    if (width < 40.0 || fabs(width - _builtForWidth) < 0.5) return;
    _builtForWidth = width;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *bulb in _bulbs) [bulb.superlayer removeFromSuperlayer];
    [_bulbs removeAllObjects];
    _wire.frame = self.bounds;

    // Pinned a little in from each edge, clear of the sheet's rounded corners.
    CGFloat inset = 16.0;
    CGFloat span = width - 2.0 * inset;
    // An odd number of swags, so the middle of the strip is a dip and the wire
    // stays clear of the sheet's grabber.
    NSInteger swags = MAX(3, (NSInteger)lround(span / 140.0)) | 1;
    CGFloat swagWidth = span / swags;
    UIBezierPath *wire = [UIBezierPath bezierPath];
    NSArray<UIColor *> *colors = ApolloLightsBulbColors();
    NSUInteger colorIndex = 0;
    for (NSInteger s = 0; s < swags; s++) {
        CGPoint a = CGPointMake(inset + s * swagWidth, kApolloLightsAnchorY);
        CGPoint b = CGPointMake(a.x + swagWidth, kApolloLightsAnchorY);
        // Control point twice the sag down puts the curve's lowest point at the sag.
        CGPoint c = CGPointMake((a.x + b.x) / 2.0, kApolloLightsAnchorY + 2.0 * kApolloLightsSag);
        if (s == 0) [wire moveToPoint:a];
        [wire addQuadCurveToPoint:b controlPoint:c];

        NSInteger count = MAX(2, (NSInteger)lround(swagWidth / kApolloLightsBulbSpacing));
        for (NSInteger i = 0; i < count; i++) {
            CGFloat t = (i + 0.5) / count;
            CGFloat angle = 0;
            CGPoint p = ApolloLightsSwagPoint(a, c, b, t, &angle);
            [self apollo_addBulbAt:p wireAngle:angle color:colors[colorIndex++ % colors.count]];
        }
    }
    _wire.path = wire.CGPath;
    [CATransaction commit];
    [self apollo_updateTwinkle];
}

- (void)apollo_addBulbAt:(CGPoint)point wireAngle:(CGFloat)wireAngle color:(UIColor *)color {
    // A bulb hangs straight off the wire: rotate it so it points away from the
    // wire's slope, with a little random tilt so the strand looks hand-hung.
    CALayer *holder = [CALayer layer];
    holder.bounds = CGRectMake(0, 0, 9, 15);
    holder.anchorPoint = CGPointMake(0.5, 0.0);
    holder.position = point;
    holder.transform = CATransform3DMakeRotation(wireAngle + ApolloXmasRandom(-0.18, 0.18), 0, 0, 1);
    [self.layer addSublayer:holder];

    CALayer *cap = [CALayer layer];
    cap.frame = CGRectMake(2.5, 0, 4, 3.5);
    cap.cornerRadius = 1.0;
    cap.backgroundColor = [UIColor colorWithRed:0.20 green:0.24 blue:0.20 alpha:1.0].CGColor;
    [holder addSublayer:cap];

    CAShapeLayer *glass = [CAShapeLayer layer];
    glass.frame = CGRectMake(0, 3, 9, 12);
    // A rounded teardrop: narrow at the cap, full at the bottom.
    UIBezierPath *drop = [UIBezierPath bezierPath];
    [drop moveToPoint:CGPointMake(3.0, 0)];
    [drop addLineToPoint:CGPointMake(6.0, 0)];
    [drop addCurveToPoint:CGPointMake(4.5, 12) controlPoint1:CGPointMake(10.5, 3.5) controlPoint2:CGPointMake(9.0, 12)];
    [drop addCurveToPoint:CGPointMake(3.0, 0) controlPoint1:CGPointMake(0.0, 12) controlPoint2:CGPointMake(-1.5, 3.5)];
    [drop closePath];
    glass.path = drop.CGPath;
    glass.fillColor = color.CGColor;
    glass.shadowColor = color.CGColor;
    glass.shadowOffset = CGSizeZero;
    glass.shadowRadius = 4.5;
    glass.shadowOpacity = 0.9f;
    glass.shadowPath = drop.CGPath;
    [holder addSublayer:glass];

    // A small highlight so the bulb reads as glass.
    CALayer *shine = [CALayer layer];
    shine.frame = CGRectMake(2.2, 3.0, 1.6, 3.4);
    shine.cornerRadius = 0.8;
    shine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
    [glass addSublayer:shine];

    [_bulbs addObject:glass];
}

- (void)apollo_updateTwinkle {
    BOOL still = UIAccessibilityIsReduceMotionEnabled();
    for (CALayer *glass in _bulbs) {
        if (still) {
            [glass removeAnimationForKey:@"apollo.xmas.twinkle"];
            [glass removeAnimationForKey:@"apollo.xmas.glow"];
            continue;
        }
        if ([glass animationForKey:@"apollo.xmas.twinkle"]) continue;
        CFTimeInterval period = ApolloXmasRandom(0.7, 1.6);
        CFTimeInterval phase = ApolloXmasRandom(0.0, 2.0 * period);
        CABasicAnimation *twinkle = [CABasicAnimation animationWithKeyPath:@"opacity"];
        twinkle.fromValue = @1.0;
        twinkle.toValue = @0.35;
        twinkle.duration = period;
        twinkle.timeOffset = phase;
        twinkle.autoreverses = YES;
        twinkle.repeatCount = HUGE_VALF;
        twinkle.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [glass addAnimation:twinkle forKey:@"apollo.xmas.twinkle"];

        CABasicAnimation *glow = [CABasicAnimation animationWithKeyPath:@"shadowOpacity"];
        glow.fromValue = @0.95;
        glow.toValue = @0.2;
        glow.duration = period;
        glow.timeOffset = phase;
        glow.autoreverses = YES;
        glow.repeatCount = HUGE_VALF;
        glow.timingFunction = twinkle.timingFunction;
        [glass addAnimation:glow forKey:@"apollo.xmas.glow"];
    }
}

- (void)apollo_reduceMotionChanged:(NSNotification *)note {
    [self apollo_updateTwinkle];
    ApolloLog(@"[WhatsNew] Christmas lights %@ (Reduce Motion %@)",
              UIAccessibilityIsReduceMotionEnabled() ? @"steady" : @"twinkling",
              UIAccessibilityIsReduceMotionEnabled() ? @"on" : @"off");
}

@end

UIView *ApolloWhatsNewMakeChristmasLightsView(void) {
    return [[ApolloWhatsNewChristmasLightsView alloc] initWithFrame:CGRectZero];
}

// MARK: - Sleigh art

// An emoji drawn at `pointSize`, cropped to its visible pixels. `flip` mirrors
// it left to right. `nose`, when asked for, gets the leftmost visible point in
// the top 60% of the unflipped glyph as a fraction of the cropped image (for
// the reindeer, the tip of its nose), mirrored with the image.
static UIImage *ApolloXmasEmojiImage(NSString *emoji, CGFloat pointSize, BOOL flip, CGPoint *nose) {
    NSDictionary *attrs = @{ NSFontAttributeName: [UIFont systemFontOfSize:pointSize] };
    CGSize box = [emoji sizeWithAttributes:attrs];
    if (box.width < 1 || box.height < 1) return nil;
    CGFloat scale = UIScreen.mainScreen.scale;
    size_t pw = (size_t)ceil(box.width * scale), ph = (size_t)ceil(box.height * scale);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, pw, ph, 8, pw * 4, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) return nil;
    UIGraphicsPushContext(ctx);
    CGContextTranslateCTM(ctx, 0, ph);
    CGContextScaleCTM(ctx, scale, -scale);
    [emoji drawAtPoint:CGPointZero withAttributes:attrs];
    UIGraphicsPopContext();

    // Crop to the pixels with any real alpha. Rows run top to bottom in memory.
    const uint8_t *px = CGBitmapContextGetData(ctx);
    size_t minX = pw, maxX = 0, minY = ph, maxY = 0;
    for (size_t y = 0; y < ph; y++) {
        for (size_t x = 0; x < pw; x++) {
            if (px[(y * pw + x) * 4 + 3] > 40) {
                if (x < minX) minX = x;
                if (x > maxX) maxX = x;
                if (y < minY) minY = y;
                if (y > maxY) maxY = y;
            }
        }
    }
    if (minX > maxX || minY > maxY) { CGContextRelease(ctx); return nil; }
    if (nose) {
        size_t bestX = maxX, bestY = minY;
        size_t limitY = minY + (maxY - minY) * 6 / 10;
        for (size_t y = minY; y <= limitY; y++) {
            for (size_t x = minX; x < bestX; x++) {
                if (px[(y * pw + x) * 4 + 3] > 120) { bestX = x; bestY = y; break; }
            }
        }
        CGFloat fx = (CGFloat)(bestX - minX) / (CGFloat)(maxX - minX + 1);
        CGFloat fy = (CGFloat)(bestY - minY) / (CGFloat)(maxY - minY + 1);
        *nose = CGPointMake(flip ? 1.0 - fx : fx, fy);
    }
    CGImageRef full = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGImageRef cropped = CGImageCreateWithImageInRect(full, CGRectMake(minX, minY, maxX - minX + 1, maxY - minY + 1));
    CGImageRelease(full);
    UIImage *image = [UIImage imageWithCGImage:cropped scale:scale
                                   orientation:flip ? UIImageOrientationUpMirrored : UIImageOrientationUp];
    CGImageRelease(cropped);
    if (flip) {
        // Bake the mirroring into the pixels, since a layer's contents ignore
        // UIImage orientation.
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:image.size];
        image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
            [image drawAtPoint:CGPointZero];
        }];
    }
    return image;
}

static const CGSize kApolloSleighSize = { 74.0, 48.0 };

// Santa in his sleigh, facing right: a 🎁 at the back, 🎅 in the seat, then the
// red body with gold trim drawn over their lower halves, on curled gold runners.
static UIImage *ApolloXmasSleighImage(void) {
    UIImage *santa = ApolloXmasEmojiImage(@"🎅", 25, NO, NULL);
    UIImage *gift = ApolloXmasEmojiImage(@"🎁", 15, NO, NULL);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:kApolloSleighSize];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGContextRef cg = rc.CGContext;
        if (gift) [gift drawInRect:CGRectMake(5, 9, 15, 15 * gift.size.height / MAX(1.0, gift.size.width))];
        if (santa) {
            CGFloat h = 26.0, w = h * santa.size.width / MAX(1.0, santa.size.height);
            [santa drawInRect:CGRectMake(21, 2, w, h)];
        }

        UIBezierPath *body = [UIBezierPath bezierPath];
        [body moveToPoint:CGPointMake(9, 15)];                                            // back, top
        [body addCurveToPoint:CGPointMake(15, 38) controlPoint1:CGPointMake(3, 22) controlPoint2:CGPointMake(5, 36)];
        [body addLineToPoint:CGPointMake(50, 38)];                                         // bottom
        [body addCurveToPoint:CGPointMake(64, 22) controlPoint1:CGPointMake(60, 38) controlPoint2:CGPointMake(64, 30)];
        [body addCurveToPoint:CGPointMake(58, 17) controlPoint1:CGPointMake(65, 17) controlPoint2:CGPointMake(61, 15)];  // front curl
        [body addCurveToPoint:CGPointMake(46, 26) controlPoint1:CGPointMake(55, 20) controlPoint2:CGPointMake(52, 25)];
        [body addLineToPoint:CGPointMake(22, 26)];                                         // seat edge
        [body addCurveToPoint:CGPointMake(9, 15) controlPoint1:CGPointMake(16, 26) controlPoint2:CGPointMake(13, 16)];
        [body closePath];

        CGContextSaveGState(cg);
        [body addClip];
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGFloat comps[] = { 0.90, 0.13, 0.15, 1.0,   0.58, 0.04, 0.08, 1.0 };
        CGFloat locs[] = { 0.0, 1.0 };
        CGGradientRef gradient = CGGradientCreateWithColorComponents(space, comps, locs, 2);
        CGContextDrawLinearGradient(cg, gradient, CGPointMake(0, 14), CGPointMake(0, 38), 0);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);
        CGContextRestoreGState(cg);

        UIColor *gold = [UIColor colorWithRed:0.98 green:0.78 blue:0.28 alpha:1.0];
        [gold setStroke];
        body.lineWidth = 1.4;
        [body stroke];
        // A gold scroll on the side panel.
        UIBezierPath *scroll = [UIBezierPath bezierPath];
        [scroll moveToPoint:CGPointMake(24, 32)];
        [scroll addCurveToPoint:CGPointMake(44, 32) controlPoint1:CGPointMake(30, 28) controlPoint2:CGPointMake(38, 36)];
        scroll.lineWidth = 1.1;
        [scroll stroke];

        UIBezierPath *runner = [UIBezierPath bezierPath];
        [runner moveToPoint:CGPointMake(6, 44)];
        [runner addLineToPoint:CGPointMake(56, 44)];
        [runner addCurveToPoint:CGPointMake(70, 35) controlPoint1:CGPointMake(66, 44) controlPoint2:CGPointMake(71, 40)];
        [runner addCurveToPoint:CGPointMake(64, 31) controlPoint1:CGPointMake(69, 31) controlPoint2:CGPointMake(66, 30)];
        runner.lineWidth = 2.2;
        runner.lineCapStyle = kCGLineCapRound;
        [runner stroke];
        UIBezierPath *struts = [UIBezierPath bezierPath];
        [struts moveToPoint:CGPointMake(20, 38)];
        [struts addLineToPoint:CGPointMake(20, 44)];
        [struts moveToPoint:CGPointMake(46, 38)];
        [struts addLineToPoint:CGPointMake(46, 44)];
        struts.lineWidth = 1.6;
        [struts stroke];
    }];
}

static CGImageRef ApolloXmasSparkleImage(void) {
    static UIImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // A four-pointed twinkle with a soft middle.
        CGSize size = CGSizeMake(14, 14);
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
        image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
            CGFloat c = 7.0;
            UIBezierPath *star = [UIBezierPath bezierPath];
            [star moveToPoint:CGPointMake(c, 0)];
            [star addQuadCurveToPoint:CGPointMake(14, c) controlPoint:CGPointMake(c, c)];
            [star addQuadCurveToPoint:CGPointMake(c, 14) controlPoint:CGPointMake(c, c)];
            [star addQuadCurveToPoint:CGPointMake(0, c) controlPoint:CGPointMake(c, c)];
            [star addQuadCurveToPoint:CGPointMake(c, 0) controlPoint:CGPointMake(c, c)];
            [UIColor.whiteColor setFill];
            [star fill];
        }];
    });
    return image.CGImage;
}

// MARK: - Sleigh flight

static const NSUInteger kApolloReindeerCount = 4;
static const CGFloat kApolloReindeerSize = 30.0;          // emoji point size
static const CGFloat kApolloReindeerSpacing = 34.0;       // centre to centre along the path
static const CGFloat kApolloSleighGap = 52.0;             // last reindeer to the sleigh's centre
static const CFTimeInterval kApolloSleighDuration = 6.4;  // Rudolph enters to the sleigh leaving

// One member of the team: where it is on the path and which way it faces.
@interface ApolloXmasTeamMember : NSObject
@property (nonatomic, strong) CALayer *layer;
@property (nonatomic) CGFloat lag;       // distance behind Rudolph along the path
@property (nonatomic) CGFloat facing;    // -1...1, eases toward the travel direction
@property (nonatomic) CGFloat phase;     // gallop offset
@property (nonatomic) CGPoint harness;   // reins attach here, in the layer's unit space
@end

@implementation ApolloXmasTeamMember
@end

@interface ApolloWhatsNewSleighOverlay : UIView
- (BOOL)apollo_startAfterDelay:(NSTimeInterval)delay;
@end

@implementation ApolloWhatsNewSleighOverlay {
    CADisplayLink *_link;
    CFTimeInterval _start;
    CFTimeInterval _last;
    NSMutableArray<ApolloXmasTeamMember *> *_team;   // Rudolph first, the sleigh last
    CAShapeLayer *_reins;
    CALayer *_noseGlow;
    CAEmitterLayer *_sparkles;
    // The flight path, sampled finely, with the distance along it at each sample.
    CGPoint *_samples;
    CGFloat *_lengths;
    NSUInteger _sampleCount;
    CGFloat _pathLength;
    CGSize _pathSize;   // the size the path was built for
    BOOL _finished;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        self.accessibilityElementsHidden = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(apollo_reduceMotionChanged:)
                                                   name:UIAccessibilityReduceMotionStatusDidChangeNotification
                                                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_link invalidate];
    free(_samples);
    free(_lengths);
}

// Catmull-Rom through the control points, sampled every few points of travel.
// Rebuilt when the sheet changes size mid-flight (a fold, a rotation), so the
// team keeps its place along the loop instead of flying off the old one.
- (void)apollo_buildPathInSize:(CGSize)size {
    free(_samples);
    free(_lengths);
    _pathSize = size;
    CGFloat w = size.width;
    // The loop stays in the upper part of the sheet: over the header and the
    // first rows, not down by the Continue button.
    CGFloat A = MIN(size.height * 0.62, 540.0);
    CGFloat offLeft = -(kApolloReindeerCount * kApolloReindeerSpacing + kApolloSleighGap + 80.0);
    CGPoint pts[] = {
        { offLeft - 60.0, 0.58 * A },
        { offLeft,        0.55 * A },
        { 0.18 * w,       0.44 * A },
        { 0.55 * w,       0.24 * A },
        { 0.86 * w,       0.30 * A },
        { 0.82 * w,       0.62 * A },   // swings down and around to the left
        { 0.46 * w,       0.72 * A },
        { 0.16 * w,       0.52 * A },
        { 0.24 * w,       0.18 * A },   // and back up around to the right
        { 0.62 * w,       0.07 * A },
        { w - offLeft,    -0.04 * A },  // off the right edge with room for the team
        { w - offLeft + 60.0, -0.07 * A },
    };
    NSUInteger n = sizeof(pts) / sizeof(pts[0]);
    NSUInteger perSegment = 40;
    _sampleCount = (n - 3) * perSegment + 1;
    _samples = calloc(_sampleCount, sizeof(CGPoint));
    _lengths = calloc(_sampleCount, sizeof(CGFloat));
    NSUInteger k = 0;
    for (NSUInteger i = 1; i + 2 < n; i++) {
        CGPoint p0 = pts[i - 1], p1 = pts[i], p2 = pts[i + 1], p3 = pts[i + 2];
        for (NSUInteger j = 0; j < perSegment || (i + 3 == n && j == perSegment); j++) {
            CGFloat t = (CGFloat)j / perSegment, t2 = t * t, t3 = t2 * t;
            CGPoint p = CGPointMake(0.5 * ((2 * p1.x) + (-p0.x + p2.x) * t + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2 + (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3),
                                    0.5 * ((2 * p1.y) + (-p0.y + p2.y) * t + (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2 + (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t3));
            if (k < _sampleCount) _samples[k++] = p;
        }
    }
    _sampleCount = k;
    _lengths[0] = 0;
    for (NSUInteger i = 1; i < _sampleCount; i++) {
        _lengths[i] = _lengths[i - 1] + hypot(_samples[i].x - _samples[i - 1].x, _samples[i].y - _samples[i - 1].y);
    }
    _pathLength = _lengths[_sampleCount - 1];
}

// The point and travel direction `s` along the path (clamped to its ends).
- (CGPoint)apollo_pointAt:(CGFloat)s direction:(CGVector *)direction {
    s = MAX(0.0, MIN(_pathLength, s));
    NSUInteger lo = 0, hi = _sampleCount - 1;
    while (hi - lo > 1) {
        NSUInteger mid = (lo + hi) / 2;
        if (_lengths[mid] < s) lo = mid; else hi = mid;
    }
    CGFloat segment = MAX(0.0001, _lengths[hi] - _lengths[lo]);
    CGFloat f = (s - _lengths[lo]) / segment;
    CGPoint a = _samples[lo], b = _samples[hi];
    if (direction) *direction = CGVectorMake(b.x - a.x, b.y - a.y);
    return CGPointMake(a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f);
}

- (void)apollo_buildTeam {
    _team = [NSMutableArray array];
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;

    _sparkles = [CAEmitterLayer layer];
    _sparkles.frame = self.bounds;
    _sparkles.emitterShape = kCAEmitterLayerPoint;
    _sparkles.birthRate = 0;
    CAEmitterCell *sparkle = [CAEmitterCell emitterCell];
    sparkle.contents = (__bridge id)ApolloXmasSparkleImage();
    sparkle.contentsScale = UIScreen.mainScreen.scale;
    sparkle.birthRate = 55;
    sparkle.lifetime = 1.1;
    sparkle.lifetimeRange = 0.4;
    sparkle.velocity = 16;
    sparkle.velocityRange = 12;
    sparkle.emissionRange = 2.0 * M_PI;
    sparkle.yAcceleration = 26;
    sparkle.scale = 0.45;
    sparkle.scaleRange = 0.25;
    sparkle.scaleSpeed = -0.3;
    sparkle.alphaSpeed = -0.85;
    sparkle.spinRange = 3.0;
    // Gold on the dark sheet; a deeper amber that still shows on the light one.
    sparkle.color = (dark ? [UIColor colorWithRed:1.0 green:0.86 blue:0.45 alpha:1.0]
                          : [UIColor colorWithRed:0.93 green:0.62 blue:0.05 alpha:1.0]).CGColor;
    sparkle.greenRange = 0.15;
    sparkle.blueRange = 0.3;
    _sparkles.emitterCells = @[ sparkle ];
    [self.layer addSublayer:_sparkles];

    _reins = [CAShapeLayer layer];
    _reins.frame = self.bounds;
    _reins.fillColor = nil;
    _reins.lineWidth = 1.1;
    _reins.strokeColor = (dark ? [UIColor colorWithRed:0.98 green:0.80 blue:0.35 alpha:0.85]
                               : [UIColor colorWithRed:0.55 green:0.33 blue:0.10 alpha:0.85]).CGColor;
    [self.layer addSublayer:_reins];

    CGPoint nose = CGPointMake(0.97, 0.3);
    UIImage *deer = ApolloXmasEmojiImage(@"🦌", kApolloReindeerSize, YES, &nose);
    for (NSUInteger i = 0; i < kApolloReindeerCount; i++) {
        ApolloXmasTeamMember *member = [ApolloXmasTeamMember new];
        CALayer *layer = [CALayer layer];
        CGSize size = deer ? deer.size : CGSizeMake(kApolloReindeerSize, kApolloReindeerSize);
        layer.bounds = CGRectMake(0, 0, size.width, size.height);
        layer.contents = (__bridge id)deer.CGImage;
        layer.contentsScale = deer.scale;
        // Off the left edge until the flight reaches it.
        layer.position = CGPointMake(-200, -200);
        if (dark) {
            // A faint warm glow keeps the brown reindeer visible on black.
            layer.shadowColor = [UIColor colorWithRed:1.0 green:0.85 blue:0.55 alpha:1.0].CGColor;
            layer.shadowOffset = CGSizeZero;
            layer.shadowRadius = 3.0;
            layer.shadowOpacity = 0.35f;
        }
        member.layer = layer;
        member.lag = i * kApolloReindeerSpacing;
        member.facing = 1.0;
        member.phase = ApolloXmasRandom(0, 2.0 * M_PI);
        member.harness = CGPointMake(0.45, 0.55);   // the chest
        [self.layer addSublayer:layer];
        [_team addObject:member];

        if (i == 0) {
            // Rudolph's nose.
            _noseGlow = [CALayer layer];
            _noseGlow.bounds = CGRectMake(0, 0, 5, 5);
            _noseGlow.cornerRadius = 2.5;
            _noseGlow.backgroundColor = [UIColor colorWithRed:1.0 green:0.12 blue:0.10 alpha:1.0].CGColor;
            _noseGlow.shadowColor = [UIColor colorWithRed:1.0 green:0.15 blue:0.10 alpha:1.0].CGColor;
            _noseGlow.shadowOffset = CGSizeZero;
            _noseGlow.shadowRadius = 4.0;
            _noseGlow.shadowOpacity = 1.0f;
            _noseGlow.position = CGPointMake(nose.x * size.width, nose.y * size.height);
            [layer addSublayer:_noseGlow];
        }
    }

    UIImage *sleigh = ApolloXmasSleighImage();
    ApolloXmasTeamMember *santa = [ApolloXmasTeamMember new];
    CALayer *sleighLayer = [CALayer layer];
    sleighLayer.bounds = CGRectMake(0, 0, kApolloSleighSize.width, kApolloSleighSize.height);
    sleighLayer.contents = (__bridge id)sleigh.CGImage;
    sleighLayer.contentsScale = sleigh.scale;
    sleighLayer.position = CGPointMake(-200, -200);
    if (dark) {
        sleighLayer.shadowColor = [UIColor colorWithRed:1.0 green:0.85 blue:0.55 alpha:1.0].CGColor;
        sleighLayer.shadowOffset = CGSizeZero;
        sleighLayer.shadowRadius = 3.0;
        sleighLayer.shadowOpacity = 0.3f;
    }
    santa.layer = sleighLayer;
    santa.lag = (kApolloReindeerCount - 1) * kApolloReindeerSpacing + kApolloSleighGap;
    santa.facing = 1.0;
    santa.phase = ApolloXmasRandom(0, 2.0 * M_PI);
    santa.harness = CGPointMake(0.86, 0.45);   // the front curl
    [self.layer addSublayer:sleighLayer];
    [_team addObject:santa];
}

- (BOOL)apollo_startAfterDelay:(NSTimeInterval)delay {
    CGSize size = self.bounds.size;
    if (size.width < 1.0 || size.height < 1.0) return NO;
    [self apollo_buildPathInSize:size];
    if (_sampleCount < 2) return NO;
    [self apollo_buildTeam];
    _start = CACurrentMediaTime() + delay;
    _last = _start;
    // CADisplayLink retains its target; the link is invalidated when the
    // flight ends or the overlay leaves its window (apollo_finish).
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(apollo_tick:)];
    _link.preferredFramesPerSecond = 60;
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    return YES;
}

- (void)apollo_tick:(CADisplayLink *)link {
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval t = now - _start;
    CFTimeInterval dt = MAX(0.0, MIN(0.1, now - _last));
    _last = now;
    if (t < 0) return;

    CGSize size = self.bounds.size;
    if (size.width >= 1.0 && size.height >= 1.0 && !CGSizeEqualToSize(size, _pathSize)) {
        [self apollo_buildPathInSize:size];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _sparkles.frame = self.bounds;
        _reins.frame = self.bounds;
        [CATransaction commit];
        ApolloLog(@"[WhatsNew] Santa's sleigh: sheet is now %.0fx%.0f, path rebuilt", size.width, size.height);
    }

    ApolloXmasTeamMember *sleigh = _team.lastObject;
    CGFloat travel = _pathLength + sleigh.lag;
    CGFloat lead = travel * MIN(1.0, t / kApolloSleighDuration);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    UIBezierPath *reins = [UIBezierPath bezierPath];
    CGPoint previousHarness = CGPointZero;
    for (NSUInteger i = 0; i < _team.count; i++) {
        ApolloXmasTeamMember *member = _team[i];
        CGVector d = CGVectorMake(1, 0);
        CGPoint p = [self apollo_pointAt:lead - member.lag direction:&d];
        CGFloat len = MAX(0.0001, hypot(d.dx, d.dy));
        CGFloat ux = d.dx / len, uy = d.dy / len;

        // Face the way it's flying, easing through a squash when it turns back.
        CGFloat target = ux >= 0 ? 1.0 : -1.0;
        member.facing += (target - member.facing) * MIN(1.0, dt * 9.0);
        CGFloat sx = member.facing;
        if (fabs(sx) < 0.12) sx = sx < 0 ? -0.12 : 0.12;
        // Pitch with the climb or dive, never past ~35 degrees.
        CGFloat pitch = ux >= 0 ? atan2(uy, ux) : atan2(-uy, -ux);
        pitch = MAX(-0.6, MIN(0.6, pitch));

        BOOL isSleigh = (member == sleigh);
        CGFloat bob = (isSleigh ? 1.5 : 2.6) * sin(t * (isSleigh ? 5.0 : 13.0) + member.phase);
        CATransform3D transform = CATransform3DMakeRotation(pitch, 0, 0, 1);
        transform = CATransform3DScale(transform, sx, 1.0, 1.0);
        member.layer.position = CGPointMake(p.x, p.y + bob);
        member.layer.transform = transform;

        // Reins: from each reindeer's chest to the next one back, ending at
        // the sleigh's front curl.
        CGSize art = member.layer.bounds.size;
        CGPoint local = CGPointMake((member.harness.x - 0.5) * art.width, (member.harness.y - 0.5) * art.height);
        CGPoint harness = CGPointApplyAffineTransform(local, CATransform3DGetAffineTransform(transform));
        harness = CGPointMake(harness.x + member.layer.position.x, harness.y + member.layer.position.y);
        if (i > 0) {
            [reins moveToPoint:previousHarness];
            [reins addLineToPoint:harness];
        }
        previousHarness = harness;

        if (isSleigh) {
            // Sparkles stream off the back of the sleigh while it's on screen.
            CGPoint back = CGPointMake(p.x - ux * art.width * 0.42, p.y - uy * art.width * 0.42 + bob + 6.0);
            _sparkles.emitterPosition = back;
            BOOL onScreen = CGRectContainsPoint(CGRectInset(self.bounds, -40, -40), p);
            _sparkles.birthRate = onScreen ? 1.0f : 0.0f;
        }
    }
    _reins.path = reins.CGPath;
    _noseGlow.opacity = (float)(0.7 + 0.3 * sin(t * 6.0));
    [CATransaction commit];

    if (t >= kApolloSleighDuration) {
        [self apollo_finishWithReason:@"landed off screen"];
    }
}

- (void)apollo_finishWithReason:(NSString *)reason {
    if (_finished) return;
    _finished = YES;
    [_link invalidate];
    _link = nil;
    _sparkles.birthRate = 0;
    ApolloLog(@"[WhatsNew] Santa's sleigh done (%@)", reason);
    // Let the last sparkles fade before the overlay goes.
    __weak UIView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf removeFromSuperview];
    });
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    // The sheet was dismissed mid-flight: stop driving the team.
    if (!self.window && _link) {
        [self apollo_finishWithReason:@"sheet went away"];
    }
}

- (void)apollo_reduceMotionChanged:(NSNotification *)note {
    if (!UIAccessibilityIsReduceMotionEnabled() || _finished) return;
    [self apollo_finishWithReason:@"Reduce Motion turned on"];
    [self removeFromSuperview];
}

@end

UIView *ApolloWhatsNewPlaySleigh(UIView *hostView, NSTimeInterval delay) {
    if (!hostView) return nil;
    if (UIAccessibilityIsReduceMotionEnabled()) {
        ApolloLog(@"[WhatsNew] Santa's sleigh skipped (Reduce Motion)");
        return nil;
    }
    ApolloWhatsNewSleighOverlay *overlay = [[ApolloWhatsNewSleighOverlay alloc] initWithFrame:hostView.bounds];
    [hostView addSubview:overlay];
    if (![overlay apollo_startAfterDelay:delay]) {
        [overlay removeFromSuperview];
        ApolloLog(@"[WhatsNew] Santa's sleigh skipped (no room to fly)");
        return nil;
    }
    ApolloLog(@"[WhatsNew] Santa's sleigh: %lu reindeer across %.0fx%.0f in %.1fs, after %.1fs",
              (unsigned long)kApolloReindeerCount, CGRectGetWidth(hostView.bounds), CGRectGetHeight(hostView.bounds),
              kApolloSleighDuration, delay);
    return overlay;
}
