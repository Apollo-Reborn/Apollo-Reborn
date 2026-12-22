#import "ApolloHolidayArt.h"
#import "localization/ApolloAppLanguage.h"

// Art for the Holiday page's effects. Path data and colors come from the
// design board ("Holiday effects options"). Every icon lives in a
// 24-unit box like an SVG viewBox; the peppermint in a 44-unit one and the
// holly sprig in 16 by 12.

#pragma mark - SVG paths

typedef struct {
    const char *cursor;
    const char *end;
} ApolloHolidayPathScanner;

static void ApolloHolidaySkipSeparators(ApolloHolidayPathScanner *s) {
    while (s->cursor < s->end && (*s->cursor == ' ' || *s->cursor == ',' || *s->cursor == '\n' ||
                                  *s->cursor == '\t' || *s->cursor == '\r')) {
        s->cursor++;
    }
}

static BOOL ApolloHolidayNextIsNumber(ApolloHolidayPathScanner *s) {
    ApolloHolidaySkipSeparators(s);
    if (s->cursor >= s->end) return NO;
    char c = *s->cursor;
    return (c >= '0' && c <= '9') || c == '-' || c == '+' || c == '.';
}

// One number. SVG lets them run together ("1.5.5" is 1.5 then .5, "2-3" is 2
// then -3), so strtod alone would read too far only for a second '.'.
static BOOL ApolloHolidayReadNumber(ApolloHolidayPathScanner *s, CGFloat *out) {
    if (!ApolloHolidayNextIsNumber(s)) return NO;
    const char *p = s->cursor;
    char buffer[64];
    size_t n = 0;
    BOOL dot = NO, exponent = NO;
    if (*p == '-' || *p == '+') buffer[n++] = *p++;
    while (p < s->end && n < sizeof buffer - 1) {
        char c = *p;
        if (c >= '0' && c <= '9') {
            buffer[n++] = c;
        } else if (c == '.' && !dot && !exponent) {
            dot = YES;
            buffer[n++] = c;
        } else if ((c == 'e' || c == 'E') && !exponent && n > 0) {
            exponent = YES;
            buffer[n++] = c;
            if (p + 1 < s->end && (p[1] == '-' || p[1] == '+')) buffer[n++] = *++p;
        } else {
            break;
        }
        p++;
    }
    buffer[n] = 0;
    if (n == 0 || (n == 1 && (buffer[0] == '-' || buffer[0] == '+' || buffer[0] == '.'))) return NO;
    *out = (CGFloat)strtod(buffer, NULL);
    s->cursor = p;
    return YES;
}

// An arc flag is a single 0 or 1 that may touch the next number ("a3 3 0 0 0-6 0", "a1 1 0 011 1").
static BOOL ApolloHolidayReadFlag(ApolloHolidayPathScanner *s, BOOL *out) {
    ApolloHolidaySkipSeparators(s);
    if (s->cursor >= s->end || (*s->cursor != '0' && *s->cursor != '1')) return NO;
    *out = *s->cursor == '1';
    s->cursor++;
    return YES;
}

static CGFloat ApolloHolidayVectorAngle(CGFloat ux, CGFloat uy, CGFloat vx, CGFloat vy) {
    CGFloat dot = ux * vx + uy * vy;
    CGFloat length = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy));
    CGFloat angle = acos(MAX(-1, MIN(1, length > 0 ? dot / length : 1)));
    return (ux * vy - uy * vx) < 0 ? -angle : angle;
}

// SVG's endpoint arc as cubic curves, at most a quarter turn each.
static void ApolloHolidayAddArc(UIBezierPath *path, CGPoint from, CGFloat rx, CGFloat ry, CGFloat degrees,
                                BOOL large, BOOL sweep, CGPoint to) {
    if (CGPointEqualToPoint(from, to)) return;
    rx = fabs(rx);
    ry = fabs(ry);
    if (rx == 0 || ry == 0) {
        [path addLineToPoint:to];
        return;
    }
    CGFloat phi = degrees * M_PI / 180.0;
    CGFloat cosPhi = cos(phi), sinPhi = sin(phi);
    CGFloat dx = (from.x - to.x) / 2, dy = (from.y - to.y) / 2;
    CGFloat x1 = cosPhi * dx + sinPhi * dy;
    CGFloat y1 = -sinPhi * dx + cosPhi * dy;
    CGFloat lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry);
    if (lambda > 1) {
        rx *= sqrt(lambda);
        ry *= sqrt(lambda);
    }
    CGFloat numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
    CGFloat denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1;
    CGFloat factor = denominator > 0 ? sqrt(MAX(0, numerator / denominator)) : 0;
    if (large == sweep) factor = -factor;
    CGFloat cxp = factor * rx * y1 / ry;
    CGFloat cyp = -factor * ry * x1 / rx;
    CGFloat cx = cosPhi * cxp - sinPhi * cyp + (from.x + to.x) / 2;
    CGFloat cy = sinPhi * cxp + cosPhi * cyp + (from.y + to.y) / 2;
    CGFloat start = ApolloHolidayVectorAngle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry);
    CGFloat delta = ApolloHolidayVectorAngle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry);
    if (!sweep && delta > 0) delta -= 2 * M_PI;
    if (sweep && delta < 0) delta += 2 * M_PI;
    NSInteger segments = (NSInteger)ceil(fabs(delta) / (M_PI / 2) - 1e-6);
    if (segments < 1) segments = 1;
    CGFloat step = delta / segments;
    CGFloat k = 4.0 / 3.0 * tan(step / 4);
    for (NSInteger i = 0; i < segments; i++) {
        CGFloat a0 = start + step * i, a1 = a0 + step;
        CGFloat c0 = cos(a0), s0 = sin(a0), c1 = cos(a1), s1 = sin(a1);
        // On the unit circle, then scaled, rotated and moved onto the ellipse.
        CGPoint p[3] = {
            CGPointMake(c0 - k * s0, s0 + k * c0),
            CGPointMake(c1 + k * s1, s1 - k * c1),
            CGPointMake(c1, s1),
        };
        for (int j = 0; j < 3; j++) {
            CGFloat x = p[j].x * rx, y = p[j].y * ry;
            p[j] = CGPointMake(cosPhi * x - sinPhi * y + cx, sinPhi * x + cosPhi * y + cy);
        }
        if (i == segments - 1) p[2] = to;
        [path addCurveToPoint:p[2] controlPoint1:p[0] controlPoint2:p[1]];
    }
}

// An SVG path's `d` attribute as a bezier path: M L H V C S Q T A Z, absolute
// and relative. Malformed input ends the path where it stops parsing.
static UIBezierPath *ApolloHolidayPath(NSString *svg) {
    UIBezierPath *path = [UIBezierPath bezierPath];
    const char *text = svg.UTF8String;
    if (!text) return path;
    ApolloHolidayPathScanner s = { text, text + strlen(text) };
    CGPoint current = CGPointZero, start = CGPointZero, control = CGPointZero;
    char command = 0, previous = 0;
    BOOL open = NO;
    while (YES) {
        ApolloHolidaySkipSeparators(&s);
        if (s.cursor >= s.end) break;
        char c = *s.cursor;
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) {
            command = c;
            s.cursor++;
        } else if (!command) {
            break;
        }
        BOOL relative = command >= 'a';
        char upper = (char)(relative ? command - 32 : command);
        CGFloat ox = relative ? current.x : 0, oy = relative ? current.y : 0;
        CGFloat v[6];
        if (upper == 'Z') {
            if (open) [path closePath];
            current = start;
            open = NO;
            previous = 'Z';
            command = 0;  // Z takes no numbers; a number after it is an error
            continue;
        }
        if (upper == 'M') {
            if (!ApolloHolidayReadNumber(&s, &v[0]) || !ApolloHolidayReadNumber(&s, &v[1])) break;
            current = CGPointMake(ox + v[0], oy + v[1]);
            start = current;
            [path moveToPoint:current];
            open = YES;
            // Further pairs after a moveto are linetos.
            command = relative ? 'l' : 'L';
            previous = 'M';
            continue;
        }
        if (!open) {
            [path moveToPoint:current];
            start = current;
            open = YES;
        }
        switch (upper) {
            case 'L':
                if (!ApolloHolidayReadNumber(&s, &v[0]) || !ApolloHolidayReadNumber(&s, &v[1])) goto done;
                current = CGPointMake(ox + v[0], oy + v[1]);
                [path addLineToPoint:current];
                break;
            case 'H':
                if (!ApolloHolidayReadNumber(&s, &v[0])) goto done;
                current = CGPointMake(ox + v[0], current.y);
                [path addLineToPoint:current];
                break;
            case 'V':
                if (!ApolloHolidayReadNumber(&s, &v[0])) goto done;
                current = CGPointMake(current.x, oy + v[0]);
                [path addLineToPoint:current];
                break;
            case 'C': {
                for (int i = 0; i < 6; i++) if (!ApolloHolidayReadNumber(&s, &v[i])) goto done;
                CGPoint c1 = CGPointMake(ox + v[0], oy + v[1]);
                control = CGPointMake(ox + v[2], oy + v[3]);
                current = CGPointMake(ox + v[4], oy + v[5]);
                [path addCurveToPoint:current controlPoint1:c1 controlPoint2:control];
                break;
            }
            case 'S': {
                for (int i = 0; i < 4; i++) if (!ApolloHolidayReadNumber(&s, &v[i])) goto done;
                CGPoint c1 = (previous == 'C' || previous == 'S')
                    ? CGPointMake(2 * current.x - control.x, 2 * current.y - control.y) : current;
                control = CGPointMake(ox + v[0], oy + v[1]);
                current = CGPointMake(ox + v[2], oy + v[3]);
                [path addCurveToPoint:current controlPoint1:c1 controlPoint2:control];
                break;
            }
            case 'Q': {
                for (int i = 0; i < 4; i++) if (!ApolloHolidayReadNumber(&s, &v[i])) goto done;
                control = CGPointMake(ox + v[0], oy + v[1]);
                current = CGPointMake(ox + v[2], oy + v[3]);
                [path addQuadCurveToPoint:current controlPoint:control];
                break;
            }
            case 'T': {
                for (int i = 0; i < 2; i++) if (!ApolloHolidayReadNumber(&s, &v[i])) goto done;
                control = (previous == 'Q' || previous == 'T')
                    ? CGPointMake(2 * current.x - control.x, 2 * current.y - control.y) : current;
                current = CGPointMake(ox + v[0], oy + v[1]);
                [path addQuadCurveToPoint:current controlPoint:control];
                break;
            }
            case 'A': {
                BOOL large = NO, sweep = NO;
                if (!ApolloHolidayReadNumber(&s, &v[0]) || !ApolloHolidayReadNumber(&s, &v[1]) ||
                    !ApolloHolidayReadNumber(&s, &v[2]) || !ApolloHolidayReadFlag(&s, &large) ||
                    !ApolloHolidayReadFlag(&s, &sweep) || !ApolloHolidayReadNumber(&s, &v[3]) ||
                    !ApolloHolidayReadNumber(&s, &v[4])) goto done;
                CGPoint to = CGPointMake(ox + v[3], oy + v[4]);
                ApolloHolidayAddArc(path, current, v[0], v[1], v[2], large, sweep, to);
                current = to;
                break;
            }
            default:
                goto done;
        }
        previous = upper;
    }
done:
    return path;
}

#pragma mark - Colors

static UIColor *ApolloHolidayRGB(uint32_t rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:1];
}

static UIColor *ApolloHolidayIceColor(void) { return ApolloHolidayRGB(0x8FD8FF); }

UIColor *ApolloHolidayCaneColor(NSInteger level) {
    static const uint32_t colors[3] = { 0xE1343F, 0x1E9A58, 0xD9A21E };
    NSInteger i = ((MAX(level, 1) - 1) % 3 + 3) % 3;
    return ApolloHolidayRGB(colors[i]);
}

UIColor *ApolloHolidayCaneCream(NSInteger level, BOOL dark) {
    if (dark) return UIColor.whiteColor;
    static const uint32_t creams[3] = { 0xFBE1DC, 0xDCF1E4, 0xFBEDCB };
    NSInteger i = ((MAX(level, 1) - 1) % 3 + 3) % 3;
    return ApolloHolidayRGB(creams[i]);
}

#pragma mark - Button art

// The tree and ice arrow share a silhouette, rotated around (12, 12).
static NSString *const kVoteArrow = @"M12 2L19 10H16L21 15H15V21H9V15H3L8 10H5Z";
static NSString *const kSnowCap = @"M7.6 7L12 2L16.4 7Q15 8.3 13.5 7.5T10.5 7.5Q9 8.2 7.6 7Z";
static NSString *const kRibbon = @"M5.5 21V5Q5.5 3 7.5 3H16.5Q18.5 3 18.5 5V21L12 17Z";
static NSString *const kStar = @"M0 -3.20L0.80 -1.10 3.04 -0.99 1.29 0.42 1.88 2.59 0 1.36 -1.88 2.59 -1.29 0.42 -3.04 -0.99 -0.80 -1.10Z";
static NSString *const kReply = @"M2 11.5L11 3.5V8Q22 8 21.5 20Q18 14 11 15V19.5Z";
static NSString *const kShareArrow = @"M12 1.5L18 8H14V15H10V8H6Z";
static NSString *const kTray = @"M4 11H7V15H17V11H20V19Q20 21 18 21H6Q4 21 4 19Z";
static NSString *const kBubble = @"M12 3.2C17.3 3.2 21.6 6.42 21.6 10.4C21.6 14.38 17.3 17.6 12 17.6C10.85 17.6 9.75 17.45 8.7 17.17"
                                 @"L4.7 20.6Q5.6 18.4 5.5 15.75C3.6 14.4 2.4 12.5 2.4 10.4C2.4 6.42 6.7 3.2 12 3.2Z";
// The flair holly's leaves, in its 16-unit space.
static NSString *const kHollyLeft = @"M7.6 6.6C5.8 4 2.6 3.6 1.2 4.8c1.2.4 1.6 1.4 1.4 2.4 1.2-.4 2.2 0 2.6 1 .6-.8 1.4-1.4 2.4-1.6Z";
static NSString *const kHollyRight = @"M8.4 6.6C10.2 4 13.4 3.6 14.8 4.8c-1.2.4-1.6 1.4-1.4 2.4-1.2-.4-2.2 0-2.6 1-.6-.8-1.4-1.4-2.4-1.6Z";

// Parsed once; the art is drawn on Texture's background threads too.
static UIBezierPath *ApolloHolidayCachedPath(NSString *svg) {
    static NSCache<NSString *, UIBezierPath *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    UIBezierPath *path = [cache objectForKey:svg];
    if (!path) {
        path = ApolloHolidayPath(svg);
        [cache setObject:path forKey:svg];
    }
    return [path copy];
}

static void ApolloHolidayFill(CGContextRef ctx, UIBezierPath *path, uint32_t rgb) {
    CGContextSetFillColorWithColor(ctx, ApolloHolidayRGB(rgb).CGColor);
    CGContextAddPath(ctx, path.CGPath);
    CGContextFillPath(ctx);
}

static void ApolloHolidayFillOval(CGContextRef ctx, CGFloat x, CGFloat y, CGFloat r, uint32_t rgb) {
    ApolloHolidayFill(ctx, [UIBezierPath bezierPathWithOvalInRect:CGRectMake(x - r, y - r, 2 * r, 2 * r)], rgb);
}

static void ApolloHolidayStroke(CGContextRef ctx, UIBezierPath *path, UIColor *color, CGFloat width,
                                CGLineCap cap, CGLineJoin join) {
    CGContextSetStrokeColorWithColor(ctx, color.CGColor);
    CGContextSetLineWidth(ctx, width);
    CGContextSetLineCap(ctx, cap);
    CGContextSetLineJoin(ctx, join);
    CGContextAddPath(ctx, path.CGPath);
    CGContextStrokePath(ctx);
}

// The Holiday Tab Icons' look: every piece shaded lighter at the top and
// darker at the bottom, a dark plum outline, and a white highlight.
static const uint32_t kOutline = 0x392432;
static const CGFloat kOutlineWidth = 1.05;

static void ApolloHolidayShade(CGContextRef ctx, UIBezierPath *path, uint32_t top, uint32_t bottom) {
    CGRect bounds = path.bounds;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    NSArray *colors = @[ (__bridge id)ApolloHolidayRGB(top).CGColor, (__bridge id)ApolloHolidayRGB(bottom).CGColor ];
    CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, NULL);
    CGContextSaveGState(ctx);
    CGContextAddPath(ctx, path.CGPath);
    CGContextClip(ctx);
    CGContextDrawLinearGradient(ctx, gradient, CGPointMake(0, CGRectGetMinY(bounds)),
                                CGPointMake(0, CGRectGetMaxY(bounds)), 0);
    CGContextRestoreGState(ctx);
    CGGradientRelease(gradient);
    CGColorSpaceRelease(space);
}

static void ApolloHolidayOutline(CGContextRef ctx, UIBezierPath *path) {
    ApolloHolidayStroke(ctx, path, ApolloHolidayRGB(kOutline), kOutlineWidth, kCGLineCapRound, kCGLineJoinRound);
}

static void ApolloHolidayShadedPiece(CGContextRef ctx, NSString *svg, uint32_t top, uint32_t bottom) {
    UIBezierPath *path = ApolloHolidayCachedPath(svg);
    ApolloHolidayShade(ctx, path, top, bottom);
    ApolloHolidayOutline(ctx, path);
}

// The holly sprig in its 16-unit space, leaves and berries outlined.
static void ApolloHolidayDrawSprig(CGContextRef ctx, UIColor *outline, CGFloat leafWidth, CGFloat berryWidth) {
    UIBezierPath *left = ApolloHolidayCachedPath(kHollyLeft);
    UIBezierPath *right = ApolloHolidayCachedPath(kHollyRight);
    ApolloHolidayFill(ctx, left, 0x1E8A4C);
    ApolloHolidayStroke(ctx, left, outline, leafWidth, kCGLineCapButt, kCGLineJoinRound);
    ApolloHolidayFill(ctx, right, 0x26A35B);
    ApolloHolidayStroke(ctx, right, outline, leafWidth, kCGLineCapButt, kCGLineJoinRound);
    const struct { CGFloat x, y, r; uint32_t rgb; } berries[3] = {
        { 6.6, 8.2, 1.7, 0xE1343F }, { 9.4, 8.2, 1.7, 0xE1343F }, { 8, 5.9, 1.6, 0xF04A55 },
    };
    for (int i = 0; i < 3; i++) {
        UIBezierPath *berry = [UIBezierPath bezierPathWithOvalInRect:
            CGRectMake(berries[i].x - berries[i].r, berries[i].y - berries[i].r, 2 * berries[i].r, 2 * berries[i].r)];
        ApolloHolidayFill(ctx, berry, berries[i].rgb);
        ApolloHolidayStroke(ctx, berry, outline, berryWidth, kCGLineCapButt, kCGLineJoinRound);
    }
}

// The icon in its 24-unit space; the caller has already mapped that space.
static void ApolloHolidayDrawBody(CGContextRef ctx, ApolloHolidayIcon icon) {
    switch (icon) {
        case ApolloHolidayIconUpvote: {
            UIBezierPath *tree = ApolloHolidayCachedPath(kVoteArrow);
            ApolloHolidayShade(ctx, tree, 0x50DE94, 0x009564);
            ApolloHolidayFill(ctx, ApolloHolidayCachedPath(kSnowCap), 0xFFFAFA);
            ApolloHolidayOutline(ctx, tree);
            ApolloHolidayFill(ctx, [UIBezierPath bezierPathWithOvalInRect:CGRectMake(8.75, 10.15, 2.5, 2.5)], 0xFFDF52);
            ApolloHolidayFill(ctx, [UIBezierPath bezierPathWithOvalInRect:CGRectMake(12.95, 11.85, 2.3, 2.3)], 0xFF6263);
            break;
        }
        case ApolloHolidayIconDownvote: {
            CGContextSaveGState(ctx);
            CGContextTranslateCTM(ctx, 24, 24);
            CGContextScaleCTM(ctx, -1, -1);
            UIBezierPath *ice = ApolloHolidayCachedPath(kVoteArrow);
            ApolloHolidayShade(ctx, ice, 0xA8EBFF, 0x398BE9);
            ApolloHolidayFill(ctx, ApolloHolidayCachedPath(@"M12 2L19 10H16L21 15H15V21H12Z"), 0x479DEC);
            ApolloHolidayFill(ctx, ApolloHolidayCachedPath(@"M12 2L8 10H10L12 15Z"), 0xDCFAFF);
            ApolloHolidayOutline(ctx, ice);
            CGContextRestoreGState(ctx);
            ApolloHolidayStroke(ctx, ApolloHolidayCachedPath(@"M11 5H13"), ApolloHolidayRGB(0xEDFAFF),
                                1.35, kCGLineCapRound, kCGLineJoinRound);
            break;
        }
        case ApolloHolidayIconSave: {
            ApolloHolidayShadedPiece(ctx, kRibbon, 0xFA5364, 0xB91840);
            UIBezierPath *star = ApolloHolidayCachedPath(kStar);
            [star applyTransform:CGAffineTransformMake(1.35, 0, 0, 1.35, 12, 10)];
            ApolloHolidayShade(ctx, star, 0xFFEB93, 0xFFBA28);
            break;
        }
        case ApolloHolidayIconReply: {
            // Apollo's arrow, striped like a candy cane.
            UIBezierPath *arrow = ApolloHolidayCachedPath(kReply);
            ApolloHolidayShade(ctx, arrow, 0xFD5D5F, 0xD6203A);
            UIBezierPath *stripes = [UIBezierPath bezierPath];
            for (CGFloat x = -16; x < 24; x += 6.5) {
                [stripes moveToPoint:CGPointMake(x, 24)];
                [stripes addLineToPoint:CGPointMake(x + 2.3, 24)];
                [stripes addLineToPoint:CGPointMake(x + 26.3, 0)];
                [stripes addLineToPoint:CGPointMake(x + 24, 0)];
                [stripes closePath];
            }
            CGContextSaveGState(ctx);
            CGContextAddPath(ctx, arrow.CGPath);
            CGContextClip(ctx);
            ApolloHolidayShade(ctx, stripes, 0xFFFFFF, 0xF4D3D6);
            CGContextRestoreGState(ctx);
            ApolloHolidayOutline(ctx, arrow);
            break;
        }
        case ApolloHolidayIconShare: {
            ApolloHolidayShadedPiece(ctx, kShareArrow, 0x50DE94, 0x009564);
            ApolloHolidayShadedPiece(ctx, kTray, 0xFA5364, 0xB91840);
            UIBezierPath *band = [UIBezierPath bezierPathWithRect:CGRectMake(10.5, 15.55, 3, 4.9)];
            ApolloHolidayShade(ctx, band, 0xFFEB93, 0xFFBA28);
            break;
        }
        case ApolloHolidayIconComments: {
            // Apollo's bubble in snow white, red dots, and the flairs' holly
            // on its top right.
            UIBezierPath *bubble = ApolloHolidayCachedPath(kBubble);
            ApolloHolidayShade(ctx, bubble, 0xFFFFFF, 0xD5E2F0);
            ApolloHolidayOutline(ctx, bubble);
            for (int i = 0; i < 3; i++) ApolloHolidayFillOval(ctx, 8 + 4 * i, 12.2, 1.2, 0xE1343F);
            CGContextSaveGState(ctx);
            CGContextTranslateCTM(ctx, 11.2, -0.1);
            CGContextScaleCTM(ctx, 0.7, 0.7);
            ApolloHolidayDrawSprig(ctx, ApolloHolidayRGB(kOutline), 0.7, 0.7);
            CGContextRestoreGState(ctx);
            break;
        }
        case ApolloHolidayIconCommentsNew: {
            // Apollo lays its 6 point new comments dot over the bubble's top
            // right corner, where the holly is (centered at 18.86, 5.52 here,
            // 4.4 units across its radius). The holly steps aside, the bubble
            // leaves a gap around the dot like Apollo's, and the red dots
            // move left to clear it.
            UIBezierPath *bubble = ApolloHolidayCachedPath(kBubble);
            UIBezierPath *bite = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(18.86 - 5.3, 5.52 - 5.3, 10.6, 10.6)];
            UIBezierPath *outside = [UIBezierPath bezierPathWithRect:CGRectMake(-24, -24, 72, 72)];
            [outside appendPath:bite];
            outside.usesEvenOddFillRule = YES;
            CGContextSaveGState(ctx);
            [outside addClip];
            ApolloHolidayShade(ctx, bubble, 0xFFFFFF, 0xD5E2F0);
            ApolloHolidayOutline(ctx, bubble);
            for (int i = 0; i < 3; i++) ApolloHolidayFillOval(ctx, 7.2 + 4 * i, 12.2, 1.2, 0xE1343F);
            // The bite's edge, outlined. Only its outer half shows.
            CGContextSaveGState(ctx);
            [bubble addClip];
            ApolloHolidayStroke(ctx, bite, ApolloHolidayRGB(kOutline), 1.6, kCGLineCapRound, kCGLineJoinRound);
            CGContextRestoreGState(ctx);
            CGContextRestoreGState(ctx);
            break;
        }
        case ApolloHolidayIconMore: {
            // Three snowballs in a row, wider than the 24-unit box.
            for (int i = 0; i < 3; i++) {
                UIBezierPath *ball = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(1.7 + 10 * i, 1.7, 6.6, 6.6)];
                ApolloHolidayShade(ctx, ball, 0xFFFFFF, 0xC9DAEE);
                ApolloHolidayStroke(ctx, ball, ApolloHolidayRGB(kOutline), 0.8, kCGLineCapRound, kCGLineJoinRound);
                ApolloHolidayFillOval(ctx, 3.9 + 10 * i, 3.9, 0.8, 0xFFFFFF);
            }
            break;
        }
        case ApolloHolidayIconClose: {
            // An X of packed snow: outline, a frosty blue base, white on top.
            UIBezierPath *x = ApolloHolidayCachedPath(@"M5 5L19 19M19 5L5 19");
            ApolloHolidayStroke(ctx, x, ApolloHolidayRGB(kOutline), 5.3, kCGLineCapRound, kCGLineJoinRound);
            ApolloHolidayStroke(ctx, x, ApolloHolidayRGB(0xBFD8F0), 4.2, kCGLineCapRound, kCGLineJoinRound);
            [x applyTransform:CGAffineTransformMakeTranslation(0, -0.6)];
            ApolloHolidayStroke(ctx, x, UIColor.whiteColor, 2.4, kCGLineCapRound, kCGLineJoinRound);
            break;
        }
    }
}

#pragma mark - Tap animation

CGPoint ApolloHolidayShineAnchor(ApolloHolidayIcon icon) {
    switch (icon) {
        case ApolloHolidayIconUpvote: return CGPointMake(16.6, 4.8);
        case ApolloHolidayIconDownvote: return CGPointMake(18.6, 3.2);
        case ApolloHolidayIconSave: return CGPointMake(18.4, 2.6);
        default: return CGPointMake(18.4, 3.0);
    }
}

// Three short lines fanning out of the top right corner. They start apart, so
// they read as shine and not as an arrow; the middle one is the longest.
UIBezierPath *ApolloHolidayShineLinesPath(ApolloHolidayIcon icon) {
    CGPoint anchor = ApolloHolidayShineAnchor(icon);
    static const CGFloat angles[3] = { -80, -35, 10 };
    static const CGFloat lengths[3] = { 4.8, 5.6, 4.8 };
    UIBezierPath *path = [UIBezierPath bezierPath];
    for (int i = 0; i < 3; i++) {
        CGFloat a = angles[i] * M_PI / 180.0;
        [path moveToPoint:CGPointMake(anchor.x + 2.8 * cos(a), anchor.y + 2.8 * sin(a))];
        [path addLineToPoint:CGPointMake(anchor.x + lengths[i] * cos(a), anchor.y + lengths[i] * sin(a))];
    }
    return path;
}

// Draws a button into `box`, the art's 24-unit square.
static void ApolloHolidayDrawIcon(CGContextRef ctx, ApolloHolidayIcon icon, CGRect box) {
    if (!ctx || CGRectIsEmpty(box)) return;
    CGFloat unit = box.size.width / 24.0;
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, box.origin.x, box.origin.y);
    CGContextScaleCTM(ctx, unit, unit);
    ApolloHolidayDrawBody(ctx, icon);
    CGContextRestoreGState(ctx);
}

// Ink bounds including the outline, used to center the art in Apollo’s canvas.
static CGRect ApolloHolidayIconExtent(ApolloHolidayIcon icon) {
    switch (icon) {
        case ApolloHolidayIconUpvote: return CGRectMake(2.4, 1.4, 19.2, 20.2);
        case ApolloHolidayIconDownvote: return CGRectMake(2.4, 2.4, 19.2, 20.2);
        case ApolloHolidayIconSave: return CGRectMake(4.9, 2.4, 14.2, 19.2);
        case ApolloHolidayIconReply: return CGRectMake(1.4, 2.9, 20.8, 17.7);
        case ApolloHolidayIconShare: return CGRectMake(3.4, 0.9, 17.2, 20.7);
        case ApolloHolidayIconComments:
        case ApolloHolidayIconCommentsNew: return CGRectMake(1.9, 2.1, 20.2, 19.1);
        case ApolloHolidayIconMore: return CGRectMake(1.3, 1.3, 27.4, 7.4);
        case ApolloHolidayIconClose: return CGRectMake(2.35, 2.35, 19.3, 19.3);
    }
    return CGRectMake(0, 0, 24, 24);
}

CGRect ApolloHolidayIconBox(ApolloHolidayIcon icon, CGSize canvas) {
    CGRect extent = ApolloHolidayIconExtent(icon);
    if (canvas.width <= 0 || canvas.height <= 0) return CGRectZero;
    CGFloat unit = MIN(canvas.width / extent.size.width, canvas.height / extent.size.height);
    CGFloat side = 24 * unit;
    CGFloat x = (canvas.width - extent.size.width * unit) / 2 - extent.origin.x * unit;
    CGFloat y = (canvas.height - extent.size.height * unit) / 2 - extent.origin.y * unit;
    return CGRectMake(x, y, side, side);
}

CGSize ApolloHolidayTallCanvas(ApolloHolidayIcon icon, CGSize size) {
    CGRect extent = ApolloHolidayIconExtent(icon);
    if (size.height <= 0) return size;
    // The dark outline barely shows on a dark page, so the fill inside it is
    // what matches Apollo's line.
    CGFloat height = size.height * extent.size.height / (extent.size.height - kOutlineWidth);
    CGFloat width = height * extent.size.width / extent.size.height;
    return CGSizeMake(MAX(size.width, width), height);
}

static NSCache<NSString *, UIImage *> *ApolloHolidayImageCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    return cache;
}

static UIImage *ApolloHolidayRenderButton(ApolloHolidayIcon icon, CGSize canvas, BOOL upsideDown) {
    if (canvas.width <= 0 || canvas.height <= 0) return [UIImage new];
    NSString *key = [NSString stringWithFormat:@"button-%ld-%.2fx%.2f-%d", (long)icon, canvas.width, canvas.height, upsideDown];
    UIImage *image = [ApolloHolidayImageCache() objectForKey:key];
    if (image) return image;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:canvas format:format];
    image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef ctx = context.CGContext;
        if (upsideDown) {
            CGContextTranslateCTM(ctx, canvas.width, canvas.height);
            CGContextRotateCTM(ctx, M_PI);
        }
        ApolloHolidayDrawIcon(ctx, icon, ApolloHolidayIconBox(icon, canvas));
    }];
    // Full color: never tinted by a template rendering.
    image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    [ApolloHolidayImageCache() setObject:image forKey:key];
    return image;
}

UIImage *ApolloHolidayButtonImage(ApolloHolidayIcon icon, CGSize canvas) {
    return ApolloHolidayRenderButton(icon, canvas, NO);
}

UIImage *ApolloHolidayButtonImageUpsideDown(ApolloHolidayIcon icon, CGSize canvas) {
    return ApolloHolidayRenderButton(icon, canvas, YES);
}

UIImage *ApolloHolidaySwipeImage(ApolloHolidayIcon icon, CGSize canvas, BOOL undo, BOOL active) {
    if (canvas.width <= 0 || canvas.height <= 0) return [UIImage new];
    NSString *key = [NSString stringWithFormat:@"swipe-%ld-%.2fx%.2f-%d-%d", (long)icon, canvas.width, canvas.height,
                                               undo, active];
    UIImage *image = [ApolloHolidayImageCache() objectForKey:key];
    if (image) return image;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:canvas format:format];
    image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef ctx = context.CGContext;
        // Apollo's thin icon shows until the swipe reaches the action.
        CGContextSetAlpha(ctx, active ? 1.0 : 0.55);
        CGContextBeginTransparencyLayer(ctx, NULL);
        CGSize art = CGSizeMake(canvas.width, canvas.height * 0.92);
        CGRect box = ApolloHolidayIconBox(icon, art);
        box.origin.y += (canvas.height - art.height) / 2;
        ApolloHolidayDrawIcon(ctx, icon, box);
        if (undo) {
            // Crossed out, like Apollo's undo icons.
            UIBezierPath *slash = [UIBezierPath bezierPath];
            [slash moveToPoint:CGPointMake(canvas.width * 0.24, canvas.height * 0.1)];
            [slash addLineToPoint:CGPointMake(canvas.width * 0.76, canvas.height * 0.9)];
            CGFloat width = canvas.height / 12.0;
            ApolloHolidayStroke(ctx, slash, ApolloHolidayRGB(kOutline), width + 1.6, kCGLineCapRound, kCGLineJoinRound);
            ApolloHolidayStroke(ctx, slash, UIColor.whiteColor, width, kCGLineCapRound, kCGLineJoinRound);
        }
        CGContextEndTransparencyLayer(ctx);
    }];
    image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    [ApolloHolidayImageCache() setObject:image forKey:key];
    return image;
}

#pragma mark - Crystal loader

UIImage *ApolloHolidayCrystalImage(CGFloat side) {
    return ApolloHolidayCrystalImageWithArms(side, 6);
}

UIImage *ApolloHolidayCrystalImageWithArms(CGFloat side, NSInteger arms) {
    if (side <= 0) return [UIImage new];
    arms = MAX(0, MIN(arms, 6));
    NSString *key = [NSString stringWithFormat:@"crystal-%.2f-%ld", side, (long)arms];
    UIImage *image = [ApolloHolidayImageCache() objectForKey:key];
    if (image) return image;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        if (arms == 0) return;
        CGContextRef ctx = context.CGContext;
        CGContextScaleCTM(ctx, side / 24.0, side / 24.0);
        UIBezierPath *arm = ApolloHolidayCachedPath(@"M12 12V2.6M12 5.4 9.7 3.5M12 5.4l2.3-1.9M12 8.6 10.1 7.1M12 8.6l1.9-1.5");
        UIBezierPath *crystal = [UIBezierPath bezierPath];
        // Clockwise from the top, like the system spinner's ticks.
        for (int k = 0; k < arms; k++) {
            UIBezierPath *copy = [arm copy];
            CGAffineTransform t = CGAffineTransformMakeTranslation(12, 12);
            t = CGAffineTransformRotate(t, k * M_PI / 3);
            t = CGAffineTransformTranslate(t, -12, -12);
            [copy applyTransform:t];
            [crystal appendPath:copy];
        }
        UIColor *ice = ApolloHolidayIceColor();
        ApolloHolidayStroke(ctx, crystal, ice, 1.7, kCGLineCapRound, kCGLineJoinRound);
        CGContextSetFillColorWithColor(ctx, ice.CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(10.8, 10.8, 2.4, 2.4));
    }];
    [ApolloHolidayImageCache() setObject:image forKey:key];
    return image;
}

#pragma mark - Peppermint jump button

UIImage *ApolloHolidayPeppermintImage(CGFloat side, BOOL newComments) {
    if (side <= 0) return [UIImage new];
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef ctx = context.CGContext;
        CGContextScaleCTM(ctx, side / 44.0, side / 44.0);
        CGContextSetFillColorWithColor(ctx, UIColor.whiteColor.CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(0, 0, 44, 44));
        // Four red wedges that curl like a swirl.
        ApolloHolidayFill(ctx, ApolloHolidayCachedPath(
            @"M22 22Q16.00 11.61 22.00 0.60A21.4 21.4 0 0 1 37.13 6.87Q25.11 10.41 22 22Z"
            @"M22 22Q32.39 16.00 43.40 22.00A21.4 21.4 0 0 1 37.13 37.13Q33.59 25.11 22 22Z"
            @"M22 22Q28.00 32.39 22.00 43.40A21.4 21.4 0 0 1 6.87 37.13Q18.89 33.59 22 22Z"
            @"M22 22Q11.61 28.00 0.60 22.00A21.4 21.4 0 0 1 6.87 6.87Q10.41 18.89 22 22Z"), 0xE0262F);
        ApolloHolidayStroke(ctx, [UIBezierPath bezierPathWithOvalInRect:CGRectMake(.6, .6, 42.8, 42.8)],
                            ApolloHolidayRGB(0xC81E27), 1.2, kCGLineCapButt, kCGLineJoinRound);
        UIBezierPath *center = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(8.8, 8.8, 26.4, 26.4)];
        ApolloHolidayFill(ctx, center, 0xFFFFFF);
        ApolloHolidayStroke(ctx, center, ApolloHolidayRGB(0xF1C9CB), .8, kCGLineCapButt, kCGLineJoinRound);

        // Apollo's chevron, in peppermint red; NEW sits under it.
        UIColor *red = ApolloHolidayRGB(0xD31F2A);
        CGFloat w = 6.4 * .78;
        CGFloat base = newComments ? 16.8 : 22;
        UIBezierPath *chevron = [UIBezierPath bezierPath];
        [chevron moveToPoint:CGPointMake(22 - w, base - w / 2)];
        [chevron addLineToPoint:CGPointMake(22, base + w / 2)];
        [chevron addLineToPoint:CGPointMake(22 + w, base - w / 2)];
        ApolloHolidayStroke(ctx, chevron, red, 2.6, kCGLineCapRound, kCGLineJoinRound);
        if (newComments) {
            // Drawn into the picture, so it's translated here instead of by a
            // label. A longer word gets smaller to stay on the white center.
            NSString *text = ApolloLocalizedUIText(@"NEW");
            const CGFloat widest = 19;
            NSMutableDictionary *attributes = [@{
                NSFontAttributeName: [UIFont systemFontOfSize:6.6 weight:UIFontWeightBold],
                NSForegroundColorAttributeName: red,
                NSKernAttributeName: @.3,
            } mutableCopy];
            CGFloat width = [text sizeWithAttributes:attributes].width;
            if (width > widest) {
                attributes[NSFontAttributeName] = [UIFont systemFontOfSize:6.6 * widest / width weight:UIFontWeightBold];
            }
            NSAttributedString *label = [[NSAttributedString alloc] initWithString:text attributes:attributes];
            CGSize size = label.size;
            // The board puts the text's baseline at 29.2.
            UIFont *font = attributes[NSFontAttributeName];
            [label drawAtPoint:CGPointMake(22 - size.width / 2, 29.2 - font.ascender)];
        }
    }];
}

#pragma mark - Ornament

// The glass, lit from the upper left, and the band around it.
typedef struct {
    uint32_t light, mid, dark, band;
} ApolloHolidayOrnamentColors;

static const ApolloHolidayOrnamentColors kOrnamentColors[] = {
    { 0xF75C66, 0xD61F30, 0x8C0A1C, 0xF2C14E },  // red, gold band
    { 0xFFE58A, 0xE7AE2C, 0x9E6A0C, 0xD6203A },  // gold, red band
    { 0x6EDB98, 0x1A9F58, 0x0B5A31, 0xF2C14E },  // green
    { 0x86C5FF, 0x2F7BE0, 0x163C86, 0xF2C14E },  // blue
    { 0xFAFBFD, 0xB9C1CD, 0x6F7887, 0xD6203A },  // silver
};

NSUInteger ApolloHolidayOrnamentColorCount(void) {
    return sizeof(kOrnamentColors) / sizeof(kOrnamentColors[0]);
}

UIImage *ApolloHolidayOrnamentImage(CGSize canvas, BOOL lit, NSUInteger color) {
    if (canvas.width <= 0 || canvas.height <= 0) return [UIImage new];
    color = lit ? color % ApolloHolidayOrnamentColorCount() : 0;
    const ApolloHolidayOrnamentColors colors = kOrnamentColors[color];
    NSString *key = [NSString stringWithFormat:@"ornament-%.2fx%.2f-%d-%lu", canvas.width, canvas.height, lit,
                                               (unsigned long)color];
    UIImage *image = [ApolloHolidayImageCache() objectForKey:key];
    if (image) return image;
    // The ornament's ink in its 24-unit box: the hanging loop to the ball's foot.
    const CGRect extent = CGRectMake(3.6, 0.4, 16.8, 22.2);
    CGFloat unit = MIN(canvas.width / extent.size.width, canvas.height / extent.size.height);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:canvas format:format];
    image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef ctx = context.CGContext;
        CGContextTranslateCTM(ctx, (canvas.width - extent.size.width * unit) / 2 - extent.origin.x * unit,
                              (canvas.height - extent.size.height * unit) / 2 - extent.origin.y * unit);
        CGContextScaleCTM(ctx, unit, unit);
        UIBezierPath *loop = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(10.6, 0.9, 2.8, 2.8)];
        UIBezierPath *cap = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(9.3, 3.5, 5.4, 3.1) cornerRadius:0.8];
        UIBezierPath *ball = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(3.8, 6.0, 16.4, 16.4)];
        UIBezierPath *band = [UIBezierPath bezierPath];
        [band moveToPoint:CGPointMake(4.4, 12.6)];
        [band addQuadCurveToPoint:CGPointMake(19.6, 12.6) controlPoint:CGPointMake(12, 16.2)];
        UIBezierPath *shine = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(-1.1, -2.1, 2.2, 4.2)];
        [shine applyTransform:CGAffineTransformMakeRotation(0.55)];
        [shine applyTransform:CGAffineTransformMakeTranslation(8.6, 10.6)];
        if (!lit) {
            // One color, Apollo's tint; the band and shine show as gaps.
            UIColor *ink = UIColor.blackColor;
            ApolloHolidayStroke(ctx, loop, ink, 1.1, kCGLineCapRound, kCGLineJoinRound);
            CGContextSetFillColorWithColor(ctx, ink.CGColor);
            CGContextAddPath(ctx, cap.CGPath);
            CGContextAddPath(ctx, ball.CGPath);
            CGContextFillPath(ctx);
            CGContextSetBlendMode(ctx, kCGBlendModeClear);
            ApolloHolidayStroke(ctx, band, ink, 1.3, kCGLineCapRound, kCGLineJoinRound);
            CGContextAddPath(ctx, shine.CGPath);
            CGContextFillPath(ctx);
            return;
        }
        ApolloHolidayStroke(ctx, loop, ApolloHolidayRGB(0xC99A2E), 1.1, kCGLineCapRound, kCGLineJoinRound);
        ApolloHolidayFill(ctx, cap, 0xE0AE3E);
        ApolloHolidayStroke(ctx, cap, ApolloHolidayRGB(0xB8862A), 0.6, kCGLineCapButt, kCGLineJoinRound);
        // The glass, lit from the upper left.
        CGContextSaveGState(ctx);
        CGContextAddPath(ctx, ball.CGPath);
        CGContextClip(ctx);
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        NSArray *glass = @[ (__bridge id)ApolloHolidayRGB(colors.light).CGColor,
                            (__bridge id)ApolloHolidayRGB(colors.mid).CGColor,
                            (__bridge id)ApolloHolidayRGB(colors.dark).CGColor ];
        CGFloat locations[] = { 0, 0.55, 1 };
        CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)glass, locations);
        CGContextDrawRadialGradient(ctx, gradient, CGPointMake(9.4, 10.8), 0, CGPointMake(12, 14.2), 9.4,
                                    kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);
        CGContextRestoreGState(ctx);
        ApolloHolidayStroke(ctx, band, ApolloHolidayRGB(colors.band), 1.3, kCGLineCapRound, kCGLineJoinRound);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:0.75].CGColor);
        CGContextAddPath(ctx, shine.CGPath);
        CGContextFillPath(ctx);
    }];
    image = [image imageWithRenderingMode:lit ? UIImageRenderingModeAlwaysOriginal : UIImageRenderingModeAlwaysTemplate];
    [ApolloHolidayImageCache() setObject:image forKey:key];
    return image;
}

#pragma mark - Holly

UIImage *ApolloHolidayHollyImage(CGFloat width, UIColor *edge) {
    if (width <= 0) return [UIImage new];
    CGSize size = CGSizeMake(width, width * .75);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef ctx = context.CGContext;
        CGContextScaleCTM(ctx, width / 16.0, width / 16.0);
        ApolloHolidayDrawSprig(ctx, edge ?: UIColor.clearColor, .6, .5);
    }];
}
