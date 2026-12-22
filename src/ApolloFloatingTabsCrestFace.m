#import "ApolloFloatingTabsCrestFace.h"
#import "ApolloFloatingTabsCrests.h"

// Crests are measured on a square raster this wide, and drawn from their own
// pixels.
static const size_t kFTCrestRaster = 128;

// =============================================================================
// MARK: - One crest, ready to draw
// =============================================================================

@interface ApolloFTCrestArt : NSObject
@property (nonatomic, strong) UIImage *image;   // trimmed of its transparent margin
@property (nonatomic, strong) UIImage *outline; // its shape in white; nil for a picture with no shape of its own
@property (nonatomic, strong) UIColor *colour;
@end
@implementation ApolloFTCrestArt
@end

static UIImage *ApolloFTRender(CGSize size, CGFloat scale, void (^draw)(CGContextRef context)) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    if (scale > 0) format.scale = scale;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) { draw(context.CGContext); }];
}

static CGRect ApolloFTAspectFit(CGSize image, CGRect box) {
    CGFloat scale = MIN(CGRectGetWidth(box) / image.width, CGRectGetHeight(box) / image.height);
    CGSize fitted = CGSizeMake(image.width * scale, image.height * scale);
    return CGRectMake(CGRectGetMidX(box) - fitted.width / 2.0, CGRectGetMidY(box) - fitted.height / 2.0,
                      fitted.width, fitted.height);
}

static ApolloFTCrestArt *ApolloFTPrepareCrest(UIImage *crest) {
    ApolloFTCrestArt *art = [ApolloFTCrestArt new];
    art.image = crest;
    art.colour = UIColor.grayColor;
    if (crest.size.width <= 0 || crest.size.height <= 0) return art;

    const size_t side = kFTCrestRaster;
    NSMutableData *pixels = [NSMutableData dataWithLength:side * side * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(pixels.mutableBytes, side, side, 8, side * 4, space,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) return art;
    CGContextTranslateCTM(context, 0, side);
    CGContextScaleCTM(context, 1, -1);
    CGRect drawn = ApolloFTAspectFit(crest.size, CGRectMake(0, 0, side, side));
    UIGraphicsPushContext(context);
    [crest drawInRect:drawn];
    UIGraphicsPopContext();

    const uint8_t *bytes = pixels.bytes;
    size_t left = side, right = 0, top = side, bottom = 0, solid = 0;
    for (size_t y = 0; y < side; y++) {
        for (size_t x = 0; x < side; x++) {
            uint8_t alpha = bytes[(y * side + x) * 4 + 3];
            if (alpha < 24) continue;
            left = MIN(left, x); right = MAX(right, x);
            top = MIN(top, y); bottom = MAX(bottom, y);
            if (alpha > 200) solid++;
        }
    }
    if (right >= left && bottom >= top) {
        CGFloat rgb[3];
        ApolloFTCrestColour(bytes, side * side, rgb);
        CGRect shape = CGRectMake(left, top, right - left + 1, bottom - top + 1);
        CGFloat own = CGImageGetWidth(crest.CGImage) / CGRectGetWidth(drawn);
        CGRect ownShape = CGRectMake((CGRectGetMinX(shape) - CGRectGetMinX(drawn)) * own,
                                     (CGRectGetMinY(shape) - CGRectGetMinY(drawn)) * own,
                                     CGRectGetWidth(shape) * own, CGRectGetHeight(shape) * own);
        CGImageRef trimmed = CGImageCreateWithImageInRect(crest.CGImage, CGRectIntegral(ownShape));
        if (trimmed) art.image = [UIImage imageWithCGImage:trimmed scale:1 orientation:UIImageOrientationUp];
        CGImageRelease(trimmed);

        // A picture that fills its own rectangle carries its background with it:
        // match that instead, so no box shows.
        if (solid >= CGRectGetWidth(shape) * CGRectGetHeight(shape) * 0.97) {
            const uint8_t *corner = bytes + ((top + 1) * side + left + 1) * 4;
            for (int c = 0; c < 3; c++) rgb[c] = corner[c] / 255.0;
        } else {
            UIImage *image = art.image;
            CGRect bounds = (CGRect){CGPointZero, image.size};
            art.outline = ApolloFTRender(image.size, 1, ^(CGContextRef c) {
                [image drawInRect:bounds];
                CGContextSetBlendMode(c, kCGBlendModeSourceIn);
                [UIColor.whiteColor setFill];
                CGContextFillRect(c, bounds);
            });
        }
        art.colour = [UIColor colorWithRed:rgb[0] green:rgb[1] blue:rgb[2] alpha:1.0];
    }
    CGContextRelease(context);
    return art;
}

// =============================================================================
// MARK: - The face
// =============================================================================

// Two reds (or two whites) either side of the line would read as one club.
static UIColor *ApolloFTAwayColour(UIColor *home, UIColor *away) {
    CGFloat h[4], a[4];
    [home getRed:&h[0] green:&h[1] blue:&h[2] alpha:&h[3]];
    [away getRed:&a[0] green:&a[1] blue:&a[2] alpha:&a[3]];
    CGFloat distance = fabs(h[0] - a[0]) * 0.3 + fabs(h[1] - a[1]) * 0.59 + fabs(h[2] - a[2]) * 0.11;
    CGFloat widest = MAX(fabs(h[0] - a[0]), MAX(fabs(h[1] - a[1]), fabs(h[2] - a[2])));
    if (distance > 0.17 || widest > 0.30) return away;
    CGFloat luma = a[0] * 0.3 + a[1] * 0.59 + a[2] * 0.11;
    if (luma < 0.2) return [UIColor colorWithRed:a[0] + 0.22 green:a[1] + 0.22 blue:a[2] + 0.22 alpha:1.0];
    return [UIColor colorWithRed:a[0] * 0.58 green:a[1] * 0.58 blue:a[2] * 0.58 alpha:1.0];
}

static void ApolloFTDrawSide(ApolloFTCrestArt *art, UIColor *colour, CGPoint centre, CGFloat crest,
                             UIBezierPath *side, CGContextRef context) {
    CGContextSaveGState(context);
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    [side addClip];
    [colour setFill];
    CGContextFillRect(context, side.bounds);
    CGRect box = ApolloFTAspectFit(art.image.size, CGRectMake(centre.x - crest / 2.0, centre.y - crest / 2.0, crest, crest));
    const CGFloat rim = crest / 30.0;
    for (int step = 0; art.outline && step < 16; step++) {
        CGFloat angle = step * M_PI / 8.0;
        [art.outline drawInRect:CGRectOffset(box, cos(angle) * rim, sin(angle) * rim)];
    }
    [art.image drawInRect:box];
    CGContextRestoreGState(context);
}

UIImage *ApolloFTCrestPairFace(UIImage *home, UIImage *away, CGFloat size) {
    ApolloFTCrestArt *homeArt = ApolloFTPrepareCrest(home), *awayArt = ApolloFTPrepareCrest(away);
    UIColor *awayColour = ApolloFTAwayColour(homeArt.colour, awayArt.colour);
    // Leans like a slash: the line crosses the middle, `lean` either side of it
    // at the top and bottom.
    const CGFloat lean = size * 0.19, crest = size * 0.61;
    CGPoint top = CGPointMake(size / 2.0 + lean, 0), bottom = CGPointMake(size / 2.0 - lean, size);
    UIBezierPath *left = [UIBezierPath bezierPath], *right = [UIBezierPath bezierPath], *line = [UIBezierPath bezierPath];
    [left moveToPoint:CGPointZero]; [left addLineToPoint:top]; [left addLineToPoint:bottom];
    [left addLineToPoint:CGPointMake(0, size)]; [left closePath];
    [right moveToPoint:top]; [right addLineToPoint:CGPointMake(size, 0)]; [right addLineToPoint:CGPointMake(size, size)];
    [right addLineToPoint:bottom]; [right closePath];
    [line moveToPoint:top]; [line addLineToPoint:bottom];

    return ApolloFTRender(CGSizeMake(size, size), 0, ^(CGContextRef context) {
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, size, size)] addClip];
        ApolloFTDrawSide(homeArt, homeArt.colour, CGPointMake(size * 0.30, size * 0.47), crest, left, context);
        // Higher than its half's middle: the subreddit's badge covers the corner below.
        ApolloFTDrawSide(awayArt, awayColour, CGPointMake(size * 0.71, size * 0.43), crest, right, context);
        [[UIColor colorWithWhite:0.45 alpha:1.0] setStroke];
        line.lineWidth = size * 0.052; [line stroke];
        [[UIColor colorWithWhite:0.90 alpha:1.0] setStroke];
        line.lineWidth = size * 0.030; [line stroke];
    });
}
