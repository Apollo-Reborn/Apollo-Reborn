#import "ApolloProfileRoles.h"

#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <stdatomic.h>

#import "ApolloCommon.h"
#import "ApolloSpelling.h"
#import "ApolloThemeRuntime.h"

NSNotificationName const ApolloProfileRolesDidChangeNotification = @"ApolloProfileRolesDidChangeNotification";

#pragma mark - Roles

static NSString *ApolloProfileRoleTitle(ApolloProfileRole role) {
    switch (role) {
        case ApolloProfileRoleCreator: return @"Creator of Helios";
        case ApolloProfileRoleDeveloper: return @"Helios developer";
        case ApolloProfileRoleContributor: return @"Helios contributor";
        case ApolloProfileRoleSupporter: return @"Helios supporter";
        case ApolloProfileRolePatron: return @"Helios patron";
        case ApolloProfileRoleNone: return nil;
    }
    return nil;
}

static NSString *ApolloProfileRoleNote(ApolloProfileRole role) {
    switch (role) {
        case ApolloProfileRoleCreator: return @"Made Helios";
        case ApolloProfileRoleDeveloper: return @"Builds Helios";
        case ApolloProfileRoleContributor: return @"Helped build Helios";
        case ApolloProfileRoleSupporter: return @"Supports Helios";
        case ApolloProfileRolePatron: return @"Patron of Helios";
        case ApolloProfileRoleNone: return nil;
    }
    return nil;
}

static NSString *ApolloProfileRoleSymbolName(ApolloProfileRole role) {
    switch (role) {
        case ApolloProfileRoleCreator: return @"sun.max.fill";
        case ApolloProfileRoleDeveloper: return @"moon.stars.fill";
        case ApolloProfileRoleContributor: return @"sparkle";
        case ApolloProfileRoleSupporter: return @"star.fill";
        case ApolloProfileRolePatron: return @"star.circle.fill";
        case ApolloProfileRoleNone: return nil;
    }
    return nil;
}

BOOL ApolloProfileRoleHasRing(ApolloProfileRole role) {
    return role == ApolloProfileRoleCreator || role == ApolloProfileRoleDeveloper;
}

static UIColor *ApolloProfileRoleHex(uint32_t hex) {
    return [UIColor colorWithRed:((hex >> 16) & 0xFF) / 255.0
                           green:((hex >> 8) & 0xFF) / 255.0
                            blue:(hex & 0xFF) / 255.0
                           alpha:1.0];
}

// Left to right. Plain colors, not dynamic ones: bylines are drawn off the main
// thread, where a dynamic color can resolve to the wrong side.
static NSArray<UIColor *> *ApolloProfileRoleColors(ApolloProfileRole role, BOOL dark) {
    switch (role) {
        case ApolloProfileRoleCreator: // sunrise
            return @[ApolloProfileRoleHex(0xFFB52E), ApolloProfileRoleHex(0xFF7A3D), ApolloProfileRoleHex(0xD9486B)];
        case ApolloProfileRoleDeveloper: // twilight
            return dark ? @[ApolloProfileRoleHex(0xC9B2FF), ApolloProfileRoleHex(0x8A8CFF)]
                        : @[ApolloProfileRoleHex(0x8B5CF6), ApolloProfileRoleHex(0x4C46C9)];
        case ApolloProfileRoleContributor: // golden hour
            return @[ApolloProfileRoleHex(dark ? 0xF2B14C : 0xA35F00)];
        case ApolloProfileRoleSupporter: // aurora
        case ApolloProfileRolePatron:
            return dark ? @[ApolloProfileRoleHex(0x4FD6C1), ApolloProfileRoleHex(0x7BE495), ApolloProfileRoleHex(0x7FB2FF)]
                        : @[ApolloProfileRoleHex(0x0B7F73), ApolloProfileRoleHex(0x14804A), ApolloProfileRoleHex(0x2563C9)];
        case ApolloProfileRoleNone: return @[];
    }
    return @[];
}

// The role's color at 12% over the page's own. Solid, so the pill reads the same on a
// banner as it does on the plain page.
static UIColor *ApolloProfileRolePillColor(ApolloProfileRole role, UITraitCollection *traits) {
    BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    NSArray<UIColor *> *colors = ApolloProfileRoleColors(role, dark);
    BOOL paid = role == ApolloProfileRoleSupporter || role == ApolloProfileRolePatron;
    UIColor *page = [(ApolloThemePageBackgroundColor() ?: UIColor.systemBackgroundColor) resolvedColorWithTraitCollection:traits];
    CGFloat r = 0, g = 0, b = 0, pr = 0, pg = 0, pb = 0, a = 0;
    [(paid ? colors.firstObject : colors.lastObject) getRed:&r green:&g blue:&b alpha:&a];
    [page getRed:&pr green:&pg blue:&pb alpha:&a];
    static CGFloat const tint = 0.12;
    return [UIColor colorWithRed:pr + (r - pr) * tint green:pg + (g - pg) * tint blue:pb + (b - pb) * tint alpha:1];
}

static UIColor *ApolloProfileRoleColorAt(NSArray<UIColor *> *colors, CGFloat fraction) {
    if (colors.count < 2) return colors.firstObject;
    CGFloat position = MIN(1.0, MAX(0.0, fraction)) * (colors.count - 1);
    NSUInteger index = MIN((NSUInteger)position, colors.count - 2);
    CGFloat t = position - index;
    CGFloat a[4], b[4];
    [colors[index] getRed:&a[0] green:&a[1] blue:&a[2] alpha:&a[3]];
    [colors[index + 1] getRed:&b[0] green:&b[1] blue:&b[2] alpha:&b[3]];
    return [UIColor colorWithRed:a[0] + (b[0] - a[0]) * t
                           green:a[1] + (b[1] - a[1]) * t
                            blue:a[2] + (b[2] - a[2]) * t
                           alpha:1.0];
}

// Whether Apollo is showing a dark theme, which can differ from the phone's own
// setting. Read from the window on the main thread, kept for the others.
static atomic_bool sApolloProfileRolesDark;

static BOOL ApolloProfileRolesDark(void) {
    if ([NSThread isMainThread]) {
        UITraitCollection *traits = ApolloAllWindows().firstObject.traitCollection;
        if (traits) atomic_store(&sApolloProfileRolesDark, traits.userInterfaceStyle == UIUserInterfaceStyleDark);
    }
    return atomic_load(&sApolloProfileRolesDark);
}

void ApolloProfileRolesNoteAppearance(void) { (void)ApolloProfileRolesDark(); }

#pragma mark - Who has one

static NSString *ApolloProfileRoleKey(NSString *username) {
    if (![username isKindOfClass:[NSString class]]) return nil;
    NSString *name = [username stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([name hasPrefix:@"u/"] || [name hasPrefix:@"U/"]) name = [name substringFromIndex:2];
    return name.length > 0 ? name.lowercaseString : nil;
}

static NSDictionary<NSString *, NSNumber *> *ApolloProfileRoleTeam(void) {
    static NSDictionary *team;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        team = @{
            @"IllIIllIllIllII".lowercaseString: @(ApolloProfileRoleCreator),
            @"ReadingSteiner_v2".lowercaseString: @(ApolloProfileRoleCreator),
            @"ChrisHeliosDev".lowercaseString: @(ApolloProfileRoleDeveloper),
            @"iChopPryde".lowercaseString: @(ApolloProfileRoleContributor),
        };
    });
    return team;
}

// Someone on the supporter list.
@interface ApolloProfileSupporter : NSObject
@property(nonatomic) ApolloProfileRole role;
// Mid-month at noon UTC, so it's the same month in every time zone. Nil when the list doesn't say.
@property(nonatomic, strong) NSDate *since;
@end
@implementation ApolloProfileSupporter
- (BOOL)isEqual:(id)other {
    if (![other isKindOfClass:[ApolloProfileSupporter class]]) return NO;
    ApolloProfileSupporter *supporter = other;
    return supporter.role == self.role && (supporter.since == self.since || [supporter.since isEqualToDate:self.since]);
}
- (NSUInteger)hash { return self.since.hash ^ (NSUInteger)self.role; }
@end

static NSTimeInterval const kApolloSupporterListInterval = 6 * 3600;
static NSTimeInterval const kApolloSupporterListRetry = 15 * 60;
static NSUInteger const kApolloSupporterListLargest = 2000000;
static NSUInteger const kApolloSupporterListLongest = 20000;

// "2026-03", or a full date, which counts as its month.
static NSDate *ApolloSupporterMonth(id value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSArray<NSString *> *parts = [value componentsSeparatedByString:@"-"];
    if ((parts.count != 2 && parts.count != 3) || parts[0].length != 4 || parts[1].length != 2) return nil;
    NSInteger year = parts[0].integerValue, month = parts[1].integerValue;
    if (year < 2000 || month < 1 || month > 12) return nil;
    NSCalendar *calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    NSDateComponents *components = [NSDateComponents new];
    components.year = year; components.month = month; components.day = 15; components.hour = 12;
    return [calendar dateFromComponents:components];
}

// {"supporters": [{"name": "someone", "level": "patron", "since": "2026-03"}]}, keyed by
// lowercased name; nil when `data` isn't a list at all. Odd entries are skipped, and one
// without a level is a supporter.
static NSDictionary<NSString *, ApolloProfileSupporter *> *ApolloSupportersFromData(NSData *data) {
    if (data.length == 0 || data.length > kApolloSupporterListLargest) return nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSArray *entries = [json isKindOfClass:[NSDictionary class]] ? json[@"supporters"] : nil;
    if (![entries isKindOfClass:[NSArray class]]) return nil;
    NSCharacterSet *notInNames = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyz0123456789_-"].invertedSet;
    NSMutableDictionary *supporters = [NSMutableDictionary dictionary];
    for (id entry in entries) {
        if (supporters.count >= kApolloSupporterListLongest) break;
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        NSString *name = entry[@"name"];
        if (![name isKindOfClass:[NSString class]] || name.length == 0 || name.length > 20) continue;
        name = name.lowercaseString;
        if ([name rangeOfCharacterFromSet:notInNames].location != NSNotFound || supporters[name]) continue;
        id level = entry[@"level"];
        ApolloProfileSupporter *supporter = [ApolloProfileSupporter new];
        if (!level || [level isEqual:@"supporter"]) supporter.role = ApolloProfileRoleSupporter;
        else if ([level isEqual:@"patron"]) supporter.role = ApolloProfileRolePatron;
        else continue;
        supporter.since = ApolloSupporterMonth(entry[@"since"]);
        supporters[name] = supporter;
    }
    return supporters;
}

static NSDictionary<NSString *, ApolloProfileSupporter *> *sApolloSupporters; // @synchronized on the class below
static NSDate *sApolloSupportersFetched;

static NSURL *ApolloSupporterListURL(void) {
    NSString *app = @"helios";
    NSURLComponents *address = [NSURLComponents new];
    address.scheme = @"https";
    address.host = [NSString stringWithFormat:@"%@-reports.%@-ios.workers.dev", app, app];
    address.path = [@"/supporters" stringByAppendingPathExtension:@"json"];
    return address.URL;
}

static NSURL *ApolloSupporterListFile(void) {
    // In Caches: never backed up, and a lost copy is fetched again.
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"ApolloProfileRoles.json"];
}

static NSDictionary<NSString *, ApolloProfileSupporter *> *ApolloSupporters(void) {
    @synchronized ([ApolloProfileSupporter class]) {
        if (!sApolloSupporters) {
            NSURL *file = ApolloSupporterListFile();
            sApolloSupporters = ApolloSupportersFromData([NSData dataWithContentsOfURL:file]);
            if (sApolloSupporters) {
                NSDate *saved = nil;
                [file getResourceValue:&saved forKey:NSURLContentModificationDateKey error:nil];
                sApolloSupportersFetched = saved;
            } else {
                sApolloSupporters = @{};
            }
        }
        return sApolloSupporters;
    }
}

#if APOLLO_SIM_BUILD
// APOLLO_PROFILE_ROLES="name=creator,other=patron:2025-11" gives made-up test
// accounts a role, so every look can be checked without a real one.
static NSDictionary<NSString *, ApolloProfileSupporter *> *ApolloProfileRoleTesters(void) {
    static NSDictionary *testers;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSDictionary *roles = @{ @"creator": @(ApolloProfileRoleCreator), @"developer": @(ApolloProfileRoleDeveloper),
                                 @"contributor": @(ApolloProfileRoleContributor), @"supporter": @(ApolloProfileRoleSupporter),
                                 @"patron": @(ApolloProfileRolePatron) };
        NSMutableDictionary *found = [NSMutableDictionary dictionary];
        for (NSString *entry in [NSProcessInfo.processInfo.environment[@"APOLLO_PROFILE_ROLES"] componentsSeparatedByString:@","]) {
            NSArray<NSString *> *pair = [entry componentsSeparatedByString:@"="];
            if (pair.count != 2) continue;
            NSArray<NSString *> *value = [pair[1] componentsSeparatedByString:@":"];
            if (!roles[value[0]]) continue;
            ApolloProfileSupporter *tester = [ApolloProfileSupporter new];
            tester.role = [roles[value[0]] integerValue];
            tester.since = value.count > 1 ? ApolloSupporterMonth(value[1]) : nil;
            found[pair[0].lowercaseString] = tester;
        }
        testers = found;
    });
    return testers;
}
#endif

ApolloProfileRole ApolloProfileRoleForUsername(NSString *username) {
    NSString *key = ApolloProfileRoleKey(username);
    if (!key) return ApolloProfileRoleNone;
    NSNumber *team = ApolloProfileRoleTeam()[key];
    if (team) return team.integerValue;
#if APOLLO_SIM_BUILD
    ApolloProfileSupporter *tester = ApolloProfileRoleTesters()[key];
    if (tester) return tester.role;
#endif
    return ApolloSupporters()[key].role;
}

// "Since November 2025", for people on the supporter list.
static NSString *ApolloProfileRoleSince(NSString *username) {
    NSString *key = ApolloProfileRoleKey(username);
    if (!key || ApolloProfileRoleTeam()[key]) return nil;
    NSDate *since = ApolloSupporters()[key].since;
#if APOLLO_SIM_BUILD
    since = ApolloProfileRoleTesters()[key].since ?: since;
#endif
    if (!since) return nil;
    NSDateFormatter *formatter = [NSDateFormatter new];
    [formatter setLocalizedDateFormatFromTemplate:@"MMMMyyyy"];
    return [@"Since " stringByAppendingString:[formatter stringFromDate:since]];
}

void ApolloProfileRolesRefreshIfNeeded(void) {
    static BOOL fetching;
    static NSDate *lastTry;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ ApolloProfileRolesRefreshIfNeeded(); });
        return;
    }
    ApolloSupporters();
    if (fetching || (lastTry && -lastTry.timeIntervalSinceNow < kApolloSupporterListRetry)) return;
    NSDate *fetched;
    @synchronized ([ApolloProfileSupporter class]) { fetched = sApolloSupportersFetched; }
    if (fetched && -fetched.timeIntervalSinceNow < kApolloSupporterListInterval) return;
    fetching = YES;
    lastTry = [NSDate date];

    // A plain download: no cookies, no account, and nothing about who is being looked at.
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.HTTPCookieStorage = nil;
        configuration.URLCache = nil;
        configuration.timeoutIntervalForRequest = 20;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    [[session dataTaskWithURL:ApolloSupporterListURL()
            completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        NSDictionary *supporters = !error && status == 200 ? ApolloSupportersFromData(data) : nil;
        if (supporters) [data writeToURL:ApolloSupporterListFile() atomically:YES];
        dispatch_async(dispatch_get_main_queue(), ^{
            fetching = NO;
            ApolloLog(@"[ProfileRoles] supporter list status=%ld count=%ld", (long)status, supporters ? (long)supporters.count : -1L);
            if (!supporters) return;
            BOOL changed;
            @synchronized ([ApolloProfileSupporter class]) {
                changed = ![supporters isEqualToDictionary:sApolloSupporters ?: @{}];
                sApolloSupporters = supporters;
                sApolloSupportersFetched = [NSDate date];
            }
            if (changed) [NSNotificationCenter.defaultCenter postNotificationName:ApolloProfileRolesDidChangeNotification object:nil];
        });
    }] resume];
}

#pragma mark - Symbols

static CGFloat ApolloProfileRoleScale(void) {
    static CGFloat scale;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ scale = UIScreen.mainScreen.scale; });
    return scale > 0 ? scale : 2;
}

static UIImage *ApolloProfileRoleSystemImage(NSString *name, NSString *fallback, CGFloat size, UIImageSymbolWeight weight) {
    UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:size weight:weight];
    return [UIImage systemImageNamed:name withConfiguration:configuration]
        ?: [UIImage systemImageNamed:fallback withConfiguration:configuration];
}

static void ApolloProfileRoleFillGradient(CGContextRef context, NSArray<UIColor *> *colors, CGRect rect) {
    if (colors.count < 2) {
        CGContextSetFillColorWithColor(context, colors.firstObject.CGColor);
        CGContextFillRect(context, rect);
        return;
    }
    NSMutableArray *cgColors = [NSMutableArray array];
    for (UIColor *color in colors) [cgColors addObject:(id)color.CGColor];
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)cgColors, NULL);
    CGContextSaveGState(context);
    CGContextClipToRect(context, rect);
    CGContextDrawLinearGradient(context, gradient, CGPointMake(CGRectGetMinX(rect), 0), CGPointMake(CGRectGetMaxX(rect), 0),
                                kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    CGContextRestoreGState(context);
    CGGradientRelease(gradient);
    CGColorSpaceRelease(space);
}

// A role's symbol painted in its colors. A supporter's star is drawn the size of the
// one inside a patron's circle, in the same space, so the two levels match.
static UIImage *ApolloProfileRoleSymbol(ApolloProfileRole role, NSString *symbol, CGFloat size, UIImageSymbolWeight weight, BOOL dark) {
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    NSString *name = symbol ?: ApolloProfileRoleSymbolName(role);
    if (!name) return nil;
    NSString *key = [NSString stringWithFormat:@"%ld|%@|%.2f|%ld|%d", (long)role, name, size, (long)weight, dark];
    UIImage *cached = [cache objectForKey:key];
    if (cached) return cached;

    static CGFloat const innerStar = 0.52;
    BOOL small = role == ApolloProfileRoleSupporter;
    NSString *fallback = role == ApolloProfileRoleContributor ? @"sparkles" : ApolloProfileRoleSymbolName(role);
    UIImage *glyph = ApolloProfileRoleSystemImage(name, fallback, small ? size * innerStar : size, weight);
    if (!glyph) return nil;
    CGSize canvas = small ? ApolloProfileRoleSystemImage(@"star.circle.fill", nil, size, weight).size : glyph.size;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = ApolloProfileRoleScale();
    format.opaque = NO;
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:canvas format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGRect rect = CGRectMake((canvas.width - glyph.size.width) / 2, (canvas.height - glyph.size.height) / 2, glyph.size.width, glyph.size.height);
        [[glyph imageWithTintColor:UIColor.blackColor renderingMode:UIImageRenderingModeAlwaysOriginal] drawInRect:rect];
        CGContextSetBlendMode(context.CGContext, kCGBlendModeSourceIn);
        ApolloProfileRoleFillGradient(context.CGContext, ApolloProfileRoleColors(role, dark), rect);
    }];
    image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    [cache setObject:image forKey:key];
    return image;
}

#pragma mark - Bylines

// The name's own characters, valued with the username, and the badge after it.
static NSAttributedStringKey const kApolloProfileRoleNameAttribute = @"ApolloProfileRoleName";
static NSAttributedStringKey const kApolloProfileRoleBadgeAttribute = @"ApolloProfileRoleBadge";

static NSRange ApolloProfileRoleMarkedRange(NSAttributedString *text, NSAttributedStringKey attribute, NSString **value) {
    __block NSRange found = NSMakeRange(NSNotFound, 0);
    __block NSString *name = nil;
    [text enumerateAttribute:attribute inRange:NSMakeRange(0, text.length) options:0
                  usingBlock:^(id marked, NSRange range, BOOL *stop) {
        if (!marked) return;
        found = range;
        name = marked;
        *stop = YES;
    }];
    if (value) *value = name;
    return found;
}

BOOL ApolloProfileRoleBylineIsStyled(NSAttributedString *text) {
    return text.length > 0 && ApolloProfileRoleMarkedRange(text, kApolloProfileRoleNameAttribute, NULL).location != NSNotFound;
}

// The first username in a byline ("someone", "u/someone", "by someone") with a role.
static NSRange ApolloProfileRoleFindName(NSString *string) {
    static NSRegularExpression *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSRegularExpression regularExpressionWithPattern:@"(?<![A-Za-z0-9_-])[A-Za-z0-9_-]{3,20}(?![A-Za-z0-9_-])" options:0 error:nil];
    });
    __block NSRange found = NSMakeRange(NSNotFound, 0);
    [names enumerateMatchesInString:string options:0 range:NSMakeRange(0, string.length)
                         usingBlock:^(NSTextCheckingResult *match, __unused NSMatchingFlags flags, BOOL *stop) {
        if (ApolloProfileRoleForUsername([string substringWithRange:match.range]) == ApolloProfileRoleNone) return;
        found = match.range;
        *stop = YES;
    }];
    return found;
}

static void ApolloProfileRoleRefreshRing(NSMutableAttributedString *text, BOOL dark);

static void ApolloProfileRolePaint(NSMutableAttributedString *text, NSRange nameRange, ApolloProfileRole role, BOOL dark) {
    NSArray<UIColor *> *colors = ApolloProfileRoleColors(role, dark);
    for (NSUInteger i = 0; i < nameRange.length; i++) {
        CGFloat fraction = nameRange.length > 1 ? (CGFloat)i / (nameRange.length - 1) : 0;
        [text addAttribute:NSForegroundColorAttributeName value:ApolloProfileRoleColorAt(colors, fraction)
                     range:NSMakeRange(nameRange.location + i, 1)];
    }
}

// One badge for each look and size, so the same text is equal to itself however often it's marked.
// `plain` draws it in that one color instead of the role's.
static NSTextAttachment *ApolloProfileRoleBadge(ApolloProfileRole role, UIFont *font, BOOL dark, UIColor *plain) {
    static NSCache<NSString *, NSTextAttachment *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    NSString *key = [NSString stringWithFormat:@"%ld|%.2f|%.2f|%d|%@", (long)role, font.pointSize, font.capHeight, dark, plain ?: @""];
    NSTextAttachment *badge = [cache objectForKey:key];
    if (badge) return badge;
    UIImage *symbol = ApolloProfileRoleSymbol(role, nil, round(font.pointSize * 0.86), UIImageSymbolWeightBold, dark);
    if (!symbol) return nil;
    if (plain) symbol = [symbol imageWithTintColor:plain renderingMode:UIImageRenderingModeAlwaysOriginal];
    badge = [NSTextAttachment new];
    badge.image = symbol;
    badge.bounds = CGRectMake(0, (font.capHeight - symbol.size.height) / 2, symbol.size.width, symbol.size.height);
    [cache setObject:badge forKey:key];
    return badge;
}

static UIFont *ApolloProfileRoleFontAt(NSAttributedString *text, NSUInteger index) {
    UIFont *font = [text attribute:NSFontAttributeName atIndex:index effectiveRange:NULL];
    return [font isKindOfClass:[UIFont class]] ? font : [UIFont systemFontOfSize:13];
}

void ApolloProfileRoleRepaintName(NSMutableAttributedString *text) {
    NSString *username = nil;
    NSRange nameRange = text.length > 0 ? ApolloProfileRoleMarkedRange(text, kApolloProfileRoleNameAttribute, &username) : NSMakeRange(NSNotFound, 0);
    ApolloProfileRole role = nameRange.location == NSNotFound ? ApolloProfileRoleNone : ApolloProfileRoleForUsername(username);
    if (role == ApolloProfileRoleNone) return;
    BOOL dark = ApolloProfileRolesDark();
    ApolloProfileRolePaint(text, nameRange, role, dark);
    NSRange badgeRange = ApolloProfileRoleMarkedRange(text, kApolloProfileRoleBadgeAttribute, NULL);
    if (badgeRange.location == NSNotFound) return;
    NSRange symbol = NSMakeRange(NSMaxRange(badgeRange) - 1, 1);
    NSTextAttachment *badge = ApolloProfileRoleBadge(role, ApolloProfileRoleFontAt(text, symbol.location), dark, nil);
    if (badge) [text addAttribute:NSAttachmentAttributeName value:badge range:symbol];
}

// The name at `nameRange` in its role's colors, with the badge after it. `plain` leaves the name's
// own color and gives the badge the same one.
static NSAttributedString *ApolloProfileRoleStyledName(NSAttributedString *text, NSRange nameRange, NSString *username, BOOL plain) {
    ApolloProfileRole role = ApolloProfileRoleForUsername(username);
    if (role == ApolloProfileRoleNone) return text;
    BOOL dark = ApolloProfileRolesDark();
    NSMutableAttributedString *styled = [text mutableCopy];
    UIColor *color = plain ? ([text attribute:NSForegroundColorAttributeName atIndex:nameRange.location effectiveRange:NULL] ?: UIColor.whiteColor) : nil;
    if (!plain) [styled addAttribute:kApolloProfileRoleNameAttribute value:username range:nameRange];
    ApolloProfileRoleRefreshRing(styled, dark);
    if (ApolloProfileRoleMarkedRange(styled, kApolloProfileRoleBadgeAttribute, NULL).location == NSNotFound) {
        UIFont *font = ApolloProfileRoleFontAt(text, NSMaxRange(nameRange) - 1);
        NSTextAttachment *attachment = ApolloProfileRoleBadge(role, font, dark, color);
        if (attachment) {
            NSMutableAttributedString *badge = [[NSMutableAttributedString alloc] initWithString:@"\u2009"];
            [badge appendAttributedString:[NSAttributedString attributedStringWithAttachment:attachment]];
            NSRange whole = NSMakeRange(0, badge.length);
            [badge addAttribute:NSFontAttributeName value:font range:whole];
            [badge addAttribute:kApolloProfileRoleBadgeAttribute value:username range:whole];
            id paragraph = [text attribute:NSParagraphStyleAttributeName atIndex:NSMaxRange(nameRange) - 1 effectiveRange:NULL];
            if (paragraph) [badge addAttribute:NSParagraphStyleAttributeName value:paragraph range:whole];
            [styled insertAttributedString:badge atIndex:NSMaxRange(nameRange)];
        }
    }
    if (!plain) ApolloProfileRoleRepaintName(styled);
    return [styled copy];
}

NSAttributedString *ApolloProfileRoleStyledByline(NSAttributedString *text) {
    if (![text isKindOfClass:[NSAttributedString class]] || text.length < 3 || text.length > 120) return text;
    NSString *username = nil;
    NSRange nameRange = ApolloProfileRoleMarkedRange(text, kApolloProfileRoleNameAttribute, &username);
    if (nameRange.location == NSNotFound) {
        nameRange = ApolloProfileRoleFindName(text.string);
        if (nameRange.location == NSNotFound) return text;
        username = [text.string substringWithRange:nameRange];
    }
    return ApolloProfileRoleStyledName(text, nameRange, username, NO);
}

// The first word of the first line, past a picture in front of it.
static NSRange ApolloProfileRoleHeaderName(NSString *string) {
    static NSCharacterSet *before, *name;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        before = [NSCharacterSet characterSetWithCharactersInString:@" \u2009\uFFFC"];
        name = [NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"];
    });
    NSUInteger start = 0, length = string.length;
    while (start < length && start < 4 && [before characterIsMember:[string characterAtIndex:start]]) start++;
    if (start + 2 < length && [[string substringWithRange:NSMakeRange(start, 2)] isEqualToString:@"u/"]) start += 2;
    NSUInteger end = start;
    while (end < length && end - start <= 20 && [name characterIsMember:[string characterAtIndex:end]]) end++;
    BOOL whole = end == length || [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[string characterAtIndex:end]];
    return whole && end > start ? NSMakeRange(start, end - start) : NSMakeRange(NSNotFound, 0);
}

NSString *ApolloProfileRoleHeaderUsername(NSAttributedString *text) {
    if (![text isKindOfClass:[NSAttributedString class]] || text.length < 3) return nil;
    NSRange range = ApolloProfileRoleHeaderName(text.string);
    if (range.location == NSNotFound) return nil;
    NSString *username = [text.string substringWithRange:range];
    return ApolloProfileRoleForUsername(username) == ApolloProfileRoleNone ? nil : username;
}

NSAttributedString *ApolloProfileRoleStyledHeader(NSAttributedString *text, BOOL plain) {
    NSString *username = ApolloProfileRoleHeaderUsername(text);
    return username ? ApolloProfileRoleStyledName(text, ApolloProfileRoleHeaderName(text.string), username, plain) : text;
}

static char kApolloProfileRoleTitleButtonKey;

NSAttributedString *ApolloProfileRoleButtonTitle(UIButton *button, NSAttributedString *title) {
    return title && objc_getAssociatedObject(button, &kApolloProfileRoleTitleButtonKey) ? ApolloProfileRoleStyledHeader(title, NO) : title;
}

void ApolloProfileRoleMarkTitleButton(UIButton *button) {
    if (![button isKindOfClass:[UIButton class]] || objc_getAssociatedObject(button, &kApolloProfileRoleTitleButtonKey)) return;
    objc_setAssociatedObject(button, &kApolloProfileRoleTitleButtonKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSAttributedString *title = [button attributedTitleForState:UIControlStateNormal];
    if (ApolloProfileRoleHeaderUsername(title)) [button setAttributedTitle:title forState:UIControlStateNormal];
}

BOOL ApolloProfileRoleBylineBadge(NSAttributedString *text, NSString **username, CGFloat *x, CGFloat *width) {
    if (text.length == 0) return NO;
    NSRange range = ApolloProfileRoleMarkedRange(text, kApolloProfileRoleBadgeAttribute, username);
    if (range.location == NSNotFound) return NO;
    CGFloat before = range.location > 0 ? [text attributedSubstringFromRange:NSMakeRange(0, range.location)].size.width : 0;
    if (x) *x = before;
    if (width) *width = [text attributedSubstringFromRange:range].size.width;
    return YES;
}

// A ringed picture remembers what it was made from, so its ring can follow light and dark.
@interface ApolloProfileRoleRingedSource : NSObject
@property(nonatomic, strong) UIImage *avatar;
@property(nonatomic, copy) NSString *username;
@property(nonatomic, copy) UIBezierPath *(^clipPath)(CGRect);
@property(nonatomic) BOOL dark;
@end
@implementation ApolloProfileRoleRingedSource
@end
static char kApolloProfileRoleRingedSourceKey;

UIImage *ApolloProfileRoleRingedAvatar(UIImage *avatar, NSString *username, UIBezierPath *(^clipPath)(CGRect), CGFloat *outset) {
    if (outset) *outset = 0;
    ApolloProfileRole role = ApolloProfileRoleForUsername(username);
    if (!avatar || !ApolloProfileRoleHasRing(role)) return avatar;
    static CGFloat const line = 1.5, gap = 1.25, grow = kApolloProfileRoleRingOutset;
    CGSize size = CGSizeMake(avatar.size.width + grow * 2, avatar.size.height + grow * 2);
    BOOL dark = ApolloProfileRolesDark();
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = ApolloProfileRoleScale();
    format.opaque = NO;
    UIImage *ringed = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGRect bounds = CGRectMake(0, 0, size.width, size.height);
        CGContextSaveGState(context.CGContext);
        CGContextAddPath(context.CGContext, clipPath(CGRectInset(bounds, line / 2, line / 2)).CGPath);
        CGContextSetLineWidth(context.CGContext, line);
        CGContextSetLineJoin(context.CGContext, kCGLineJoinRound);
        CGContextReplacePathWithStrokedPath(context.CGContext);
        CGContextClip(context.CGContext);
        ApolloProfileRoleFillGradient(context.CGContext, ApolloProfileRoleColors(role, dark), bounds);
        CGContextRestoreGState(context.CGContext);
        [avatar drawInRect:CGRectInset(bounds, line + gap, line + gap)];
    }];
    ApolloProfileRoleRingedSource *source = [ApolloProfileRoleRingedSource new];
    source.avatar = avatar;
    source.username = username;
    source.clipPath = clipPath;
    source.dark = dark;
    objc_setAssociatedObject(ringed, &kApolloProfileRoleRingedSourceKey, source, OBJC_ASSOCIATION_RETAIN);
    if (outset) *outset = grow;
    return ringed;
}

// Redraws a byline's ringed picture when light or dark changed since it was made.
static void ApolloProfileRoleRefreshRing(NSMutableAttributedString *text, BOOL dark) {
    NSRange range = NSMakeRange(0, text.length);
    [text enumerateAttribute:NSAttachmentAttributeName inRange:range options:0 usingBlock:^(NSTextAttachment *attachment, NSRange at, BOOL *stop) {
        if (![attachment isKindOfClass:[NSTextAttachment class]] || !attachment.image) return;
        ApolloProfileRoleRingedSource *source = objc_getAssociatedObject(attachment.image, &kApolloProfileRoleRingedSourceKey);
        if (!source || source.dark == dark) return;
        NSTextAttachment *fresh = [NSTextAttachment new];
        fresh.image = ApolloProfileRoleRingedAvatar(source.avatar, source.username, source.clipPath, NULL);
        fresh.bounds = attachment.bounds;
        [text addAttribute:NSAttachmentAttributeName value:fresh range:at];
        *stop = YES;
    }];
}

#pragma mark - Reddit's chat page

static NSString *ApolloProfileRoleCSSGradient(ApolloProfileRole role, BOOL dark) {
    NSMutableArray<NSString *> *stops = [NSMutableArray array];
    for (UIColor *color in ApolloProfileRoleColors(role, dark)) {
        CGFloat r = 0, g = 0, b = 0, a = 0;
        [color getRed:&r green:&g blue:&b alpha:&a];
        [stops addObject:[NSString stringWithFormat:@"rgb(%.0f,%.0f,%.0f)", r * 255, g * 255, b * 255]];
    }
    if (stops.count == 1) [stops addObject:stops[0]];
    return [NSString stringWithFormat:@"linear-gradient(90deg,%@)", [stops componentsJoinedByString:@","]];
}

// The looks as a stylesheet for the page: [data-apollo-role] is a name, [data-apollo-role-ring]
// a picture. Each value is the role's number.
static NSString *ApolloProfileRoleCSS(BOOL dark) {
    NSMutableString *css = [NSMutableString stringWithString:
        @"[data-apollo-role]{-webkit-text-fill-color:transparent!important;-webkit-background-clip:text!important;background-clip:text!important;"
         "background-repeat:no-repeat!important;background-size:calc(100% - 1.06em) 100%!important;white-space:nowrap!important;}"
        // The room's title is a clamped -webkit-box, which would put the badge on a line of its own.
         "header [data-apollo-role]{display:flex!important;align-items:center!important;width:fit-content!important;max-width:100%!important;}"
         "[data-apollo-role]::after{content:\"\";display:inline-block;flex:none;align-self:center;width:.86em;height:.86em;margin-inline-start:.2em;"
         "vertical-align:-.06em;background-position:center;background-size:contain;background-repeat:no-repeat;}"
         "[data-apollo-role-ring]{position:relative!important;overflow:visible!important;}"
         "[data-apollo-role-ring]::before{content:\"\";position:absolute;top:-3px;right:-3px;bottom:-3px;left:-3px;padding:1.5px;border-radius:50%;"
         "pointer-events:none;-webkit-mask:linear-gradient(#000 0 0) content-box,linear-gradient(#000 0 0);-webkit-mask-composite:xor;mask-composite:exclude;}"];
    for (NSInteger role = ApolloProfileRoleCreator; role <= ApolloProfileRolePatron; role++) {
        NSString *gradient = ApolloProfileRoleCSSGradient(role, dark);
        NSData *badge = UIImagePNGRepresentation(ApolloProfileRoleSymbol(role, nil, 26, UIImageSymbolWeightBold, dark));
        [css appendFormat:@"[data-apollo-role=\"%ld\"]{background-image:%@!important;}", (long)role, gradient];
        if (badge) [css appendFormat:@"[data-apollo-role=\"%ld\"]::after{background-image:url(data:image/png;base64,%@);}", (long)role, [badge base64EncodedStringWithOptions:0]];
        if (ApolloProfileRoleHasRing(role)) [css appendFormat:@"[data-apollo-role-ring=\"%ld\"]::before{background-image:%@;}", (long)role, gradient];
    }
    return css;
}

// [name, role] pairs, not an object: a username can be "constructor" or "__proto__".
static NSArray<NSArray *> *ApolloProfileRoleNamePairs(void) {
    NSMutableDictionary<NSString *, NSNumber *> *roles = [NSMutableDictionary dictionary];
    [ApolloSupporters() enumerateKeysAndObjectsUsingBlock:^(NSString *name, ApolloProfileSupporter *supporter, __unused BOOL *stop) {
        roles[name] = @(supporter.role);
    }];
#if APOLLO_SIM_BUILD
    [ApolloProfileRoleTesters() enumerateKeysAndObjectsUsingBlock:^(NSString *name, ApolloProfileSupporter *tester, __unused BOOL *stop) {
        roles[name] = @(tester.role);
    }];
#endif
    [roles addEntriesFromDictionary:ApolloProfileRoleTeam()];
    NSMutableArray *pairs = [NSMutableArray arrayWithCapacity:roles.count];
    for (NSString *name in roles) [pairs addObject:@[name, roles[name]]];
    return pairs;
}

NSString *ApolloProfileRolesWebScript(BOOL dark) {
    NSMutableArray *ringed = [NSMutableArray array];
    for (NSInteger role = ApolloProfileRoleCreator; role <= ApolloProfileRolePatron; role++) {
        if (ApolloProfileRoleHasRing(role)) [ringed addObject:@(role)];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:@[ApolloProfileRoleNamePairs(), ringed, ApolloProfileRoleCSS(dark)] options:0 error:nil];
    NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    if (!json) return @"";
    // The page's sweep (ApolloDirectChatWeb.xm) calls this with its open shadow roots after every
    // change. A name is marked where the page shows one on its own: a conversation's row, a
    // message's author, the room's title and the card above its first message. What people
    // write is never touched. Rows are reused, so anything not marked again loses its mark.
    return [NSString stringWithFormat:
        @"(()=>{const [pairs,ringed,css]=%@;const roles=new Map(pairs);"
         "const places='.room-name,.user-name,header .font-semibold,.text-14.font-semibold',pictures='rs-room-icon,.user-avatar';"
         "const style=r=>{let s=r.querySelector('style[data-apollo-roles]');if(!s){s=document.createElement('style');s.setAttribute('data-apollo-roles','');(r===document?(document.head||document.documentElement):r).appendChild(s);}if(s.textContent!==css)s.textContent=css;};"
         "const mark=(e,attribute,role,kept)=>{kept.add(e);if(e.getAttribute(attribute)!==String(role))e.setAttribute(attribute,role);style(e.getRootNode());};"
         "window.__apolloChatMarkRoles=roots=>{const names=new Set(),rings=new Set();"
         "if(!location.pathname.startsWith('/mail/'))for(const r of roots)for(const e of r.querySelectorAll(places)){"
         "if(e.firstElementChild)continue;const role=roles.get((e.textContent||'').trim().replace(/^u\\//i,'').toLowerCase());if(!role)continue;"
         "mark(e,'data-apollo-role',role,names);if(!ringed.includes(role))continue;"
         "let picture=null;for(let near=e.parentNode;near&&!picture;near=near.parentNode)picture=near.querySelector?.(pictures);"
         "if(picture)mark(picture.matches('.user-avatar')?picture.querySelector('[avatar]')||picture:picture,'data-apollo-role-ring',role,rings);}"
         "for(const r of roots){for(const e of r.querySelectorAll('[data-apollo-role]'))if(!names.has(e))e.removeAttribute('data-apollo-role');"
         "for(const e of r.querySelectorAll('[data-apollo-role-ring]'))if(!rings.has(e))e.removeAttribute('data-apollo-role-ring');}"
         "return names.size;};})()", json];
}

#pragma mark - The note

@interface ApolloProfileRoleNoteController : UIViewController <UIPopoverPresentationControllerDelegate>
@property(nonatomic) ApolloProfileRole role;
@property(nonatomic, copy) NSString *since;
@end

// A gradient that can drift slowly back and forth, showing through its mask.
@interface ApolloProfileRoleGradientView : UIView
@property(nonatomic) BOOL drifts;
@property(nonatomic, copy) NSArray<UIColor *> *colors;
@end

@implementation ApolloProfileRoleGradientView

+ (Class)layerClass { return [CAGradientLayer class]; }

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = NO;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateDrift)
                                                   name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
    }
    return self;
}

- (void)setColors:(NSArray<UIColor *> *)colors {
    if ([_colors isEqualToArray:colors]) return;
    _colors = [colors copy];
    NSMutableArray *shown = [NSMutableArray array];
    for (UIColor *color in colors) [shown addObject:(id)color.CGColor];
    if (colors.count == 1) [shown addObject:shown.firstObject];
    // Out and back (a, b, c, b, a) over twice the width, so the drift can slide along it.
    if (self.drifts) for (NSInteger i = (NSInteger)colors.count - 2; i >= 0; i--) [shown addObject:(id)colors[i].CGColor];
    CAGradientLayer *layer = (CAGradientLayer *)self.layer;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.colors = shown;
    layer.startPoint = CGPointMake(0, 0.5);
    layer.endPoint = CGPointMake(self.drifts ? 2 : 1, 0.5);
    [CATransaction commit];
    [self updateDrift];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self updateDrift];
}

- (void)updateDrift {
    static NSString *const key = @"ApolloProfileRoleDrift";
    BOOL moves = self.drifts && self.window && self.colors.count > 1 && !UIAccessibilityIsReduceMotionEnabled();
    if (!moves) {
        [self.layer removeAnimationForKey:key];
        return;
    }
    if ([self.layer animationForKey:key]) return;
    CABasicAnimation *start = [CABasicAnimation animationWithKeyPath:@"startPoint"];
    start.fromValue = [NSValue valueWithCGPoint:CGPointMake(0, 0.5)];
    start.toValue = [NSValue valueWithCGPoint:CGPointMake(-1, 0.5)];
    CABasicAnimation *end = [CABasicAnimation animationWithKeyPath:@"endPoint"];
    end.fromValue = [NSValue valueWithCGPoint:CGPointMake(2, 0.5)];
    end.toValue = [NSValue valueWithCGPoint:CGPointMake(1, 0.5)];
    CAAnimationGroup *drift = [CAAnimationGroup animation];
    drift.animations = @[start, end];
    drift.duration = 8;
    drift.autoreverses = YES;
    drift.repeatCount = HUGE_VALF;
    drift.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    drift.removedOnCompletion = NO; // survives a trip to the background
    [self.layer addAnimation:drift forKey:key];
}

@end

@implementation ApolloProfileRoleNoteController

- (void)viewDidLoad {
    [super viewDidLoad];
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIFont *font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
        scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]];
    NSString *symbol = nil;
    if (self.role == ApolloProfileRoleCreator && [UIImage systemImageNamed:@"sun.horizon.fill"]) symbol = @"sun.horizon.fill";
    UIImageView *icon = [[UIImageView alloc] initWithImage:
        ApolloProfileRoleSymbol(self.role, symbol, font.pointSize, UIImageSymbolWeightSemibold, dark)];
    icon.contentMode = UIViewContentModeCenter;
    [icon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UILabel *title = [UILabel new];
    title.font = font;
    title.numberOfLines = 0;
    title.attributedText = [self coloredTitle:ApolloProfileRoleNote(self.role) font:font dark:dark];
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[icon, title]];
    line.spacing = 6;
    line.alignment = UIStackViewAlignmentCenter;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[line]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentLeading;
    stack.spacing = 2;
    if (self.since.length > 0) {
        UILabel *since = [UILabel new];
        since.text = self.since;
        since.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        since.textColor = UIColor.secondaryLabelColor;
        [stack addArrangedSubview:since];
    }
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
    ]];
    CGSize fit = [stack systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    self.preferredContentSize = CGSizeMake(ceil(fit.width) + 28, ceil(fit.height) + 20);
}

- (NSAttributedString *)coloredTitle:(NSString *)title font:(UIFont *)font dark:(BOOL)dark {
    NSArray<UIColor *> *colors = ApolloProfileRoleColors(self.role, dark);
    NSMutableAttributedString *colored = [[NSMutableAttributedString alloc] initWithString:title attributes:@{ NSFontAttributeName: font }];
    for (NSUInteger i = 0; i < title.length; i++) {
        [colored addAttribute:NSForegroundColorAttributeName
                        value:ApolloProfileRoleColorAt(colors, title.length > 1 ? (CGFloat)i / (title.length - 1) : 0)
                        range:NSMakeRange(i, 1)];
    }
    return colored;
}

- (UIModalPresentationStyle)adaptivePresentationStyleForPresentationController:(UIPresentationController *)controller {
    return UIModalPresentationNone;
}

- (UIModalPresentationStyle)adaptivePresentationStyleForPresentationController:(UIPresentationController *)controller
                                                              traitCollection:(UITraitCollection *)traitCollection {
    return UIModalPresentationNone;
}

@end

void ApolloProfileRolePresentNote(NSString *username, UIView *sourceView, CGRect sourceRect) {
    ApolloProfileRole role = ApolloProfileRoleForUsername(username);
    if (role == ApolloProfileRoleNone || !sourceView.window) return;
    UIViewController *presenter = nil;
    for (UIResponder *responder = sourceView; responder && !presenter; responder = responder.nextResponder) {
        if ([responder isKindOfClass:[UIViewController class]]) presenter = (UIViewController *)responder;
    }
    presenter = presenter ?: sourceView.window.rootViewController;
    if (!presenter || presenter.presentedViewController) return;
    ApolloProfileRoleNoteController *note = [ApolloProfileRoleNoteController new];
    note.role = role;
    note.since = ApolloProfileRoleSince(username);
    note.modalPresentationStyle = UIModalPresentationPopover;
    UIPopoverPresentationController *popover = note.popoverPresentationController;
    popover.delegate = note;
    popover.sourceView = sourceView;
    popover.sourceRect = sourceRect;
    popover.permittedArrowDirections = UIPopoverArrowDirectionUp | UIPopoverArrowDirectionDown;
    [presenter presentViewController:note animated:YES completion:nil];
    ApolloLog(@"[ProfileRoles] note opened role=%ld", (long)role);
}

#pragma mark - The pill

static CGFloat const kApolloProfileRolePillGap = 8;

// The role in words, in a capsule tinted with its color. Tapping it opens the note.
@interface ApolloProfileRolePill : UIControl
@property(nonatomic, copy) NSString *username;
- (void)refresh;
@end

@implementation ApolloProfileRolePill {
    ApolloProfileRoleGradientView *_paint;
    UIView *_mask;
    UIImageView *_icon;
    UILabel *_label;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _mask = [UIView new];
        _icon = [UIImageView new];
        _icon.contentMode = UIViewContentModeCenter;
        _label = [UILabel new];
        [_mask addSubview:_icon];
        [_mask addSubview:_label];
        _paint = [ApolloProfileRoleGradientView new];
        _paint.maskView = _mask;
        [self addSubview:_paint];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        [self addTarget:self action:@selector(openNote) forControlEvents:UIControlEventTouchUpInside];
    }
    return self;
}

- (void)openNote { ApolloProfileRolePresentNote(self.username, self, self.bounds); }

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.6 : 1;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return CGRectContainsPoint(CGRectInset(self.bounds, -8, -9), point);
}

- (void)refresh {
    ApolloProfileRole role = ApolloProfileRoleForUsername(self.username);
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIFont *font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
        scaledFontForFont:[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]];
    _label.font = font;
    _label.text = ApolloProfileRoleTitle(role);
    _icon.image = ApolloProfileRoleSymbol(role, nil, font.pointSize, UIImageSymbolWeightSemibold, dark);
    _paint.colors = ApolloProfileRoleColors(role, dark);
    self.backgroundColor = ApolloProfileRolePillColor(role, self.traitCollection);
    self.accessibilityLabel = _label.text;
    self.accessibilityValue = ApolloProfileRoleSince(self.username);
    CGSize icon = _icon.image.size;
    CGSize text = [_label sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGFloat height = ceil(MAX(font.lineHeight, icon.height)) + 10;
    _mask.frame = CGRectMake(0, 0, ceil(icon.width) + 5 + ceil(text.width), height);
    _icon.frame = CGRectMake(0, 0, ceil(icon.width), height);
    _label.frame = CGRectMake(ceil(icon.width) + 5, 0, ceil(text.width), height);
    _paint.frame = CGRectMake(10, 0, _mask.bounds.size.width, height);
    self.bounds = CGRectMake(0, 0, _mask.bounds.size.width + 20, height);
    self.layer.cornerRadius = height / 2;
}

@end

#pragma mark - The ring

// Around a picture: a rim in the page's color, then the role's colors.
@interface ApolloProfileRoleRing : UIView
- (void)wrapPicture:(CGRect)picture cornerRadius:(CGFloat)radius role:(ApolloProfileRole)role
                gap:(CGFloat)gap line:(CGFloat)line rim:(UIColor *)rim;
@end

@implementation ApolloProfileRoleRing {
    ApolloProfileRole _role;
    UIColor *_rimColor;
    CAShapeLayer *_rim;
    ApolloProfileRoleGradientView *_paint;
    CAShapeLayer *_stroke;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        _rim = [CAShapeLayer layer];
        [self.layer addSublayer:_rim];
        _stroke = [CAShapeLayer layer];
        _stroke.fillColor = nil;
        _stroke.strokeColor = UIColor.blackColor.CGColor;
        _paint = [ApolloProfileRoleGradientView new];
        _paint.layer.mask = _stroke;
        [self addSubview:_paint];
    }
    return self;
}

// `gap` is from the picture's edge to the middle of the line.
- (void)wrapPicture:(CGRect)picture cornerRadius:(CGFloat)radius role:(ApolloProfileRole)role
                gap:(CGFloat)gap line:(CGFloat)line rim:(UIColor *)rim {
    _role = role;
    _rimColor = rim;
    self.frame = CGRectInset(picture, -(gap + line / 2), -(gap + line / 2));
    CGRect edge = CGRectInset(self.bounds, line / 2, line / 2);
    CGPathRef path = [UIBezierPath bezierPathWithRoundedRect:edge cornerRadius:MIN(radius + gap, CGRectGetWidth(edge) / 2)].CGPath;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _rim.frame = self.bounds;
    _rim.path = path;
    _paint.frame = self.bounds;
    _stroke.frame = self.bounds;
    _stroke.lineWidth = line;
    _stroke.path = path;
    [CATransaction commit];
    [self paint];
}

- (void)paint {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _rim.fillColor = [_rimColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    [CATransaction commit];
    _paint.colors = ApolloProfileRoleColors(_role, self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self paint];
}

@end

void ApolloProfileRoleRingPicture(UIView *picture, NSString *username) {
    static char ringKey;
    if (!picture) return;
    ApolloProfileRoleRing *ring = objc_getAssociatedObject(picture, &ringKey);
    ApolloProfileRole role = ApolloProfileRoleForUsername(username);
    if (!ApolloProfileRoleHasRing(role) || picture.hidden || !picture.superview) {
        ring.hidden = YES;
        return;
    }
    if (!ring) {
        ring = [ApolloProfileRoleRing new];
        objc_setAssociatedObject(picture, &ringKey, ring, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ring.hidden = NO;
    [picture.superview insertSubview:ring aboveSubview:picture];
    [ring wrapPicture:picture.frame cornerRadius:picture.layer.cornerRadius role:role gap:2 line:1.5 rim:nil];
}

#pragma mark - The profile header

@interface ApolloProfileRoleBadgeButton : UIButton
@end
@implementation ApolloProfileRoleBadgeButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return CGRectContainsPoint(CGRectInset(self.bounds, -12, -12), point);
}
@end

@implementation ApolloProfileRoleDecoration {
    __weak UIView *_header;
    __weak UILabel *_nameLabel;
    __weak UILabel *_handleLabel;
    __weak UIView *_avatarView;
    __weak UIView *_snoovatarView;
    ApolloProfileRole _role;
    ApolloProfileRoleGradientView *_namePaint;
    UILabel *_nameMask;
    ApolloProfileRoleRing *_ring;
    ApolloProfileRoleBadgeButton *_badge;
    ApolloProfileRolePill *_pill;
}

- (instancetype)initWithHeader:(UIView *)header nameLabel:(UILabel *)nameLabel handleLabel:(UILabel *)handleLabel
                    avatarView:(UIView *)avatarView snoovatarView:(UIView *)snoovatarView {
    if ((self = [super init])) {
        _header = header;
        _nameLabel = nameLabel;
        _handleLabel = handleLabel;
        _avatarView = avatarView;
        _snoovatarView = snoovatarView;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(rolesChanged)
                                                   name:ApolloProfileRolesDidChangeNotification object:nil];
    }
    return self;
}

- (void)setUsername:(NSString *)username {
    _username = [username copy];
    [self updateRole];
}

- (void)rolesChanged {
    if (![self updateRole]) return;
    [_header setNeedsLayout];
    if (self.changedBlock) self.changedBlock();
}

- (BOOL)updateRole {
    ApolloProfileRole role = ApolloProfileRoleForUsername(_username);
    BOOL changed = role != _role;
    _role = role;
    if (role == ApolloProfileRoleNone) {
        if (!_pill) return changed;
        [_namePaint removeFromSuperview];
        [_ring removeFromSuperview];
        [_badge removeFromSuperview];
        [_pill removeFromSuperview];
        _namePaint = nil; _nameMask = nil; _ring = nil; _badge = nil; _pill = nil;
        _nameLabel.textColor = UIColor.labelColor;
        return changed;
    }
    if (!_pill) {
        _namePaint = [ApolloProfileRoleGradientView new];
        _namePaint.drifts = YES;
        _nameMask = [UILabel new];
        ApolloSpellingSetExcluded(_nameMask, YES);
        _namePaint.maskView = _nameMask;
        // Inside the label, so it hides, fades and lifts with the name it paints.
        [_nameLabel addSubview:_namePaint];
        _ring = [ApolloProfileRoleRing new];
        [_header insertSubview:_ring belowSubview:_avatarView];
        _badge = [ApolloProfileRoleBadgeButton buttonWithType:UIButtonTypeCustom];
        [_badge addTarget:self action:@selector(openNote) forControlEvents:UIControlEventTouchUpInside];
        [_header addSubview:_badge];
        _pill = [ApolloProfileRolePill new];
        [_header addSubview:_pill];
    }
    _pill.username = _username;
    [_pill refresh];
    if (changed) ApolloLog(@"[ProfileRoles] profile u/%@ role=%ld", _username, (long)role);
    return changed;
}

- (void)openNote { ApolloProfileRolePresentNote(_username, _badge, _badge.bounds); }

- (CGFloat)rowHeight {
    if (_role == ApolloProfileRoleNone) return 0;
    [_pill refresh];
    return kApolloProfileRolePillGap + CGRectGetHeight(_pill.bounds);
}

- (void)refreshAppearance {
    // Only a full pass: -layout moves the "u/name" line from where the header put it.
    if (_role != ApolloProfileRoleNone) [_header setNeedsLayout];
}

- (void)layout {
    if (_role == ApolloProfileRoleNone) return;
    UIView *header = _header;
    UILabel *name = _nameLabel, *handle = _handleLabel;
    BOOL dark = header.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    BOOL rtl = header.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;

    // The name, painted over its own label. The label keeps its text for VoiceOver,
    // its copy menu and everything that measures it.
    name.textColor = UIColor.clearColor;
    _nameMask.text = name.text;
    _nameMask.font = name.font;
    _nameMask.lineBreakMode = name.lineBreakMode;
    _nameMask.adjustsFontSizeToFitWidth = name.adjustsFontSizeToFitWidth;
    _nameMask.minimumScaleFactor = name.minimumScaleFactor;
    _nameMask.baselineAdjustment = name.baselineAdjustment;
    _namePaint.frame = [self textRectInLabel:name rtl:rtl];
    _nameMask.frame = _namePaint.bounds;
    _namePaint.colors = ApolloProfileRoleColors(_role, dark);

    // The badge after "u/name". Without that line the pill carries the symbol alone.
    BOOL showsHandle = !handle.hidden && handle.text.length > 0;
    _badge.hidden = !showsHandle;
    if (showsHandle) {
        UIImage *symbol = ApolloProfileRoleSymbol(_role, nil, round(handle.font.pointSize * 0.86), UIImageSymbolWeightBold, dark);
        [_badge setImage:symbol forState:UIControlStateNormal];
        _badge.accessibilityLabel = ApolloProfileRoleTitle(_role);
        static CGFloat const gap = 4;
        CGFloat side = symbol.size.width + gap;
        // Keep the two centered together.
        if (handle.textAlignment == NSTextAlignmentCenter) handle.frame = CGRectOffset(handle.frame, rtl ? side / 2 : -side / 2, 0);
        CGRect text = [handle convertRect:[self textRectInLabel:handle rtl:rtl] toView:header];
        _badge.bounds = CGRectMake(0, 0, symbol.size.width, symbol.size.height);
        _badge.center = CGPointMake(rtl ? CGRectGetMinX(text) - gap - symbol.size.width / 2
                                        : CGRectGetMaxX(text) + gap + symbol.size.width / 2, CGRectGetMidY(text));
    }

    [_pill refresh];
    CGRect above = showsHandle ? handle.frame : name.frame;
    CGFloat pillWidth = CGRectGetWidth(_pill.bounds), pillHeight = CGRectGetHeight(_pill.bounds);
    CGFloat pillX;
    if (name.textAlignment == NSTextAlignmentCenter) pillX = CGRectGetMidX(name.frame) - pillWidth / 2;
    else pillX = rtl && name.textAlignment == NSTextAlignmentNatural ? CGRectGetMaxX(name.frame) - pillWidth : CGRectGetMinX(name.frame);
    _pill.frame = CGRectMake(round(pillX), CGRectGetMaxY(above) + kApolloProfileRolePillGap, pillWidth, pillHeight);

    BOOL snoo = !_snoovatarView.hidden;
    CGRect picture = _avatarView.frame;
    _ring.hidden = !ApolloProfileRoleHasRing(_role) || (_avatarView.hidden && !snoo) || CGRectIsEmpty(picture);
    if (!_ring.hidden) {
        CGFloat radius = snoo ? CGRectGetWidth(picture) / 2 : _avatarView.layer.cornerRadius;
        // Behind a cut-out Snoo the rim is the picture's own backdrop.
        UIColor *rim = snoo ? (ApolloThemeCardBackgroundColor() ?: UIColor.secondarySystemBackgroundColor)
                            : (ApolloThemePageBackgroundColor() ?: UIColor.systemBackgroundColor);
        [_ring wrapPicture:picture cornerRadius:radius role:_role gap:4 line:3 rim:rim];
        // A full-body Snoo is drawn larger than the picture's circle. Stand it inside the ring.
        if (snoo) _snoovatarView.frame = CGRectInset(picture, CGRectGetWidth(picture) * 0.04, CGRectGetWidth(picture) * 0.04);
    }
}

// Where a one-line label's text is drawn, in the label's own space.
- (CGRect)textRectInLabel:(UILabel *)label rtl:(BOOL)rtl {
    CGFloat available = CGRectGetWidth(label.bounds);
    CGFloat width = MIN(available, ceil([label sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)].width) + 1);
    CGFloat x = 0;
    if (label.textAlignment == NSTextAlignmentCenter) x = (available - width) / 2;
    else if (label.textAlignment == NSTextAlignmentRight || (rtl && label.textAlignment == NSTextAlignmentNatural)) x = available - width;
    return CGRectMake(x, 0, width, CGRectGetHeight(label.bounds));
}

@end

#pragma mark - The stock profile

// The pill on its own, for the profile page without the detailed header.
@interface ApolloProfileRolePlainHeader : UIView
@property(nonatomic, strong) ApolloProfileRolePill *pill;
@end

@implementation ApolloProfileRolePlainHeader

- (void)layoutSubviews {
    [super layoutSubviews];
    [self.pill refresh];
    self.pill.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetHeight(self.bounds) - CGRectGetHeight(self.pill.bounds) / 2);
}

@end

void ApolloProfileRoleUpdatePlainHeader(UITableView *tableView, NSString *username) {
    if (!tableView) return;
    UIView *current = tableView.tableHeaderView;
    BOOL ours = [current isKindOfClass:[ApolloProfileRolePlainHeader class]];
    if (ApolloProfileRoleForUsername(username) == ApolloProfileRoleNone) {
        if (ours) tableView.tableHeaderView = nil;
        return;
    }
    if (current && !ours) return;
    CGFloat width = CGRectGetWidth(tableView.bounds);
    ApolloProfileRolePlainHeader *header = (ApolloProfileRolePlainHeader *)current;
    if (!header) {
        header = [ApolloProfileRolePlainHeader new];
        header.pill = [ApolloProfileRolePill new];
        [header addSubview:header.pill];
    }
    header.pill.username = username;
    [header.pill refresh];
    CGRect frame = CGRectMake(0, 0, width, 12 + CGRectGetHeight(header.pill.bounds));
    [header setNeedsLayout];
    if (ours && CGRectEqualToRect(header.frame, frame)) return;
    header.frame = frame;
    tableView.tableHeaderView = header;
}
