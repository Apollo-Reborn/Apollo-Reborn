#import "ApolloDuoFeedRail.h"
#import "ApolloFeedShortcutsAppearance.h"
#import "ApolloGalleryImageLoader.h"
#import "ApolloNativeSubredditIcons.h"
#import "ApolloSubredditInfoCache.h"
#import "ApolloThemeRuntime.h"
#import "ApolloUserProfileCache.h"
#import "UserDefaultConstants.h"
#import "ApolloCommon.h"
#import "ApolloFollowingSection.h"
#import "ApolloMultiredditEdit.h"
#import "ApolloSpelling.h"
#import "ApolloState.h"

// The panel sits 12pt in from the display's top and bottom, like the
// subreddit drawer that opens beside it.
static const CGFloat kRailInset = 12;
// The buttons' width in either style. With kRailSideInset each side the
// column is 84pt, as wide as the tab rail across the feed, so the feed sits
// centered between them.
static const CGFloat kRailColumnWidth = 76;
// The buttons' distance from the display edge and from the divider before
// the feed; the rounded panel's too.
static const CGFloat kRailSideInset = 4;
static const CGFloat kRailButtonHeight = 62;
static const CGFloat kRailFavoriteHeight = 60;
// A favorite shown by name alone (Show Subreddit Icons off): room for two
// lines with space around them, a hairline between one name and the next.
static const CGFloat kRailNameOnlyHeight = 52;
static const CGFloat kRailNameOnlyFontSize = 12;
static const CGFloat kRailGlyphSize = 24;
static const CGFloat kRailAvatarSize = 32;
// The first highlight sits this far below the panel's top; every highlight
// sits 2pt inside its button's top and bottom.
static const CGFloat kRailSelectionInset = 4;
// The highlight's distance from the button's sides, and the name's from the
// highlight's: the closest a name comes while it clears the highlight's
// rounded bottom corners.
static const CGFloat kRailSelectionSideInset = 4;
static const CGFloat kRailLabelInset = 5;
// A rounded rectangle rather than the lens's capsule, whose curve would cut
// into the names along its bottom.
static const CGFloat kRailSelectionRadius = 16;
// Room under the last favorite, so its highlight clears the panel's rounded
// bottom when the list is scrolled to the end.
static const CGFloat kRailFavoritesBottomInset = 10;
static const NSInteger kRailSubredditsTag = -1;
static const NSInteger kRailFavoriteTag = -2;

// The highlight is the shade UIKit's lens gives the tab rail's selected tab,
// darker than the glass (sampled from the rail on iOS 26 and 27), with the
// item itself in the accent. The Standard column is solid and black in Dark
// Mode, where a darker shade can't show, so there it lightens instead.
static UIColor *ApolloDuoFeedRailSelectionColor(BOOL filled) {
    static UIColor *glass, *solid;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        glass = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
            return [UIColor colorWithWhite:0 alpha:dark ? 0.69 : 0.09];
        }];
        solid = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
            return [UIColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.14 : 0.09];
        }];
    });
    return filled ? solid : glass;
}

static char kApolloDuoFeedRailFavoritesContext;

// "u/name" favorites are followed users.
static NSString *ApolloDuoFeedRailUsername(NSString *favorite) {
    return [favorite.lowercaseString hasPrefix:@"u/"] && favorite.length > 2 ? [favorite substringFromIndex:2] : nil;
}

// The sidebar follows the Subreddits list's Show Subreddit Icons (Subreddit
// List Sections). Off, every favorite and multireddit shows its name alone.
static BOOL ApolloDuoFeedRailShowsIcons(void) {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:UDKeyShowSubredditIconsInSubredditList];
    return value ? [value boolValue] : YES;
}

// A name too wide for one line, split for two. A word break comes first:
// at a space, after "_", "/" or "-", at a lowercase-to-uppercase step, after a number
// ("switch2|hacks"), or before the last capital of a run ("SBC|Gaming"),
// taking the most even split whose lines both fit. A name without one that
// shrinking a little won't fit is hyphenated as wrapped text is, with as much
// on the first line as fits ("classy-|women"). Failing both, the most even
// split of either kind ("ninten-|doswitchlite"), which the label shrinks; a
// name with no break at all stays on one line, shrunk or truncated.
static NSString *ApolloDuoFeedRailSplitName(NSString *name, UIFont *font, CGFloat width) {
    NSDictionary<NSAttributedStringKey, id> *attributes = @{ NSFontAttributeName: font };
    CGFloat nameWidth = [name sizeWithAttributes:attributes].width;
    if (nameWidth <= width) return name;
    NSUInteger length = name.length;
    // Each candidate's two lines and the wider of them.
    NSMutableArray<NSArray *> *words = [NSMutableArray array];
    NSMutableArray<NSArray *> *syllables = [NSMutableArray array];
    void (^add)(NSMutableArray<NSArray *> *, NSUInteger, BOOL) = ^(NSMutableArray<NSArray *> *list, NSUInteger index, BOOL hyphen) {
        NSCharacterSet *spaces = NSCharacterSet.whitespaceCharacterSet;
        NSString *head = [[name substringToIndex:index] stringByTrimmingCharactersInSet:spaces];
        NSString *tail = [[name substringFromIndex:index] stringByTrimmingCharactersInSet:spaces];
        if (hyphen) head = [head stringByAppendingString:@"-"];
        CGFloat wider = MAX([head sizeWithAttributes:attributes].width, [tail sizeWithAttributes:attributes].width);
        [list addObject:@[ head, tail, @(wider) ]];
    };
    NSCharacterSet *upper = NSCharacterSet.uppercaseLetterCharacterSet;
    NSCharacterSet *lower = NSCharacterSet.lowercaseLetterCharacterSet;
    NSCharacterSet *digits = NSCharacterSet.decimalDigitCharacterSet;
    NSCharacterSet *letters = NSCharacterSet.letterCharacterSet;
    for (NSUInteger index = 1; index < length; index++) {
        unichar previous = [name characterAtIndex:index - 1], current = [name characterAtIndex:index];
        BOOL boundary = (previous == ' ' || previous == '_' || previous == '/' || previous == '-')
            && current != ' ' && current != '_' && current != '/' && current != '-';
        boundary = boundary || ([lower characterIsMember:previous] && [upper characterIsMember:current]);
        boundary = boundary || ([digits characterIsMember:previous] && [letters characterIsMember:current]);
        boundary = boundary || (index + 1 < length && [upper characterIsMember:previous] && [upper characterIsMember:current]
                                && [lower characterIsMember:[name characterAtIndex:index + 1]]);
        if (boundary) add(words, index, NO);
    }
    NSArray *(^evenest)(NSArray<NSArray *> *, BOOL) = ^NSArray *(NSArray<NSArray *> *list, BOOL fitting) {
        NSArray *best = nil;
        for (NSArray *candidate in list) {
            if (fitting && [candidate[2] doubleValue] > width) continue;
            if (!best || [candidate[2] doubleValue] < [best[2] doubleValue]) best = candidate;
        }
        return best;
    };
    NSArray *split = evenest(words, YES);
    if (!split && nameWidth * 0.85 > width) {
        // Subreddit names are mostly English, whatever the device's language.
        static CFLocaleRef locale;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ locale = CFLocaleCreate(kCFAllocatorDefault, CFSTR("en_US")); });
        CFStringRef string = (__bridge CFStringRef)name;
        // Last to first; two letters at least on either line.
        CFIndex before = (CFIndex)length - 1;
        while (before > 2) {
            CFIndex point = CFStringGetHyphenationLocationBeforeIndex(string, before, CFRangeMake(0, (CFIndex)length), 0, locale, NULL);
            if (point == kCFNotFound || point < 2 || point >= before) break;
            before = point;
            add(syllables, (NSUInteger)point, YES);
        }
        // The fullest first line whose lines both fit, then the most even.
        for (NSArray *candidate in syllables) {
            if ([candidate[2] doubleValue] <= width) {
                split = candidate;
                break;
            }
        }
        if (!split) split = evenest([words arrayByAddingObjectsFromArray:syllables], NO);
    }
    return split ? [NSString stringWithFormat:@"%@\n%@", split[0], split[1]] : name;
}

// A glyph scaled into a square template image, so Apollo's bundled art and SF
// Symbols share one size.
static UIImage *ApolloDuoFeedRailGlyph(UIImage *source) {
    if (!source || source.size.width <= 0 || source.size.height <= 0) return nil;
    CGFloat scale = kRailGlyphSize / MAX(source.size.width, source.size.height);
    CGSize size = CGSizeMake(source.size.width * scale, source.size.height * scale);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(kRailGlyphSize, kRailGlyphSize)];
    UIImage *image = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        [[source imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]
            drawInRect:CGRectMake((kRailGlyphSize - size.width) / 2, (kRailGlyphSize - size.height) / 2, size.width, size.height)];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

// One entry: a glyph (feeds, Subreddits) or a subreddit's icon (favorites)
// over its name, on a rounded highlight while it is what the feed shows.
@interface ApolloDuoFeedRailButton : UIControl
@property(nonatomic, strong) UIView *selection;
@property(nonatomic, strong) UIImageView *icon;
@property(nonatomic, strong) UILabel *initial;
@property(nonatomic, strong) UILabel *label;
@property(nonatomic, copy) NSString *subreddit;
// The subreddit whose icon it shows, when that isn't `subreddit` (a
// multireddit shows its first member's, as the Subreddits list does).
@property(nonatomic, copy) NSString *iconSubreddit;
@property(nonatomic, strong) ApolloGalleryImageRequest *iconRequest;
// The subreddit info lookup has been asked for (once, when first in view).
@property(nonatomic) BOOL infoRequested;
// An icon is loading or shown.
@property(nonatomic) BOOL hasIcon;
@property(nonatomic) BOOL avatar;
// Show Subreddit Icons off: the name alone (-showNameOnly), with a hairline
// under it unless the next entry starts a new group or there is none.
@property(nonatomic) BOOL nameOnly;
@property(nonatomic, strong) UIView *divider;
@property(nonatomic) BOOL showsDivider;
// A feed shortcut drawn as a tile, circle or Classic icon, at the avatars' size.
@property(nonatomic) BOOL styled;
@property(nonatomic) BOOL chosen;
// The highlight's top corner radius: the panel's own curve, less the inset,
// for the button at the top of the panel; kRailSelectionRadius elsewhere.
@property(nonatomic) CGFloat selectionTopRadius;
// Shapes the top button's highlight under the panel's rounded top.
@property(nonatomic, strong) CAShapeLayer *domeMask;
@end

@implementation ApolloDuoFeedRailButton
- (instancetype)initWithTitle:(NSString *)title {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    self.selectionTopRadius = kRailSelectionRadius;
    self.selection = [UIView new];
    self.selection.userInteractionEnabled = NO;
    self.selection.backgroundColor = ApolloDuoFeedRailSelectionColor(NO);
    self.selection.layer.cornerRadius = kRailSelectionRadius;
    self.selection.layer.cornerCurve = kCACornerCurveContinuous;
    self.selection.hidden = YES;
    [self addSubview:self.selection];
    self.icon = [UIImageView new];
    self.icon.userInteractionEnabled = NO;
    [self addSubview:self.icon];
    self.label = [UILabel new];
    self.label.text = title;
    self.label.textAlignment = NSTextAlignmentCenter;
    // A long name shrinks a little, then truncates, so it stays inside the
    // highlight.
    self.label.adjustsFontSizeToFitWidth = YES;
    self.label.minimumScaleFactor = 0.8;
    self.label.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:self.label];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = title;
    return self;
}
- (instancetype)initWithGlyph:(UIImage *)glyph title:(NSString *)title {
    if (!(self = [self initWithTitle:title])) return nil;
    self.icon.image = ApolloDuoFeedRailGlyph(glyph);
    self.icon.contentMode = UIViewContentModeCenter;
    self.label.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    return self;
}
// A feed shortcut as the subreddit list draws it in the chosen icon style
// (Settings > Feed Shortcuts). Monochrome takes the rail's colors; the other
// styles keep their own. Bare glyphs (Tinted, Monochrome) are centered on the
// glyph box and overhang it as the list's do; tiles, circles and Classic sit
// at the avatars' size.
- (instancetype)initWithShortcutIcon:(UIImage *)icon style:(ApolloSubredditFeedIconStyle)style title:(NSString *)title {
    if (!(self = [self initWithTitle:title])) return nil;
    BOOL monochrome = style == ApolloSubredditFeedIconStyleMonochrome;
    BOOL bare = monochrome || style == ApolloSubredditFeedIconStyleTinted;
    self.styled = !bare;
    self.icon.image = [icon imageWithRenderingMode:monochrome ? UIImageRenderingModeAlwaysTemplate
                                                              : UIImageRenderingModeAlwaysOriginal];
    self.icon.contentMode = bare ? UIViewContentModeCenter : UIViewContentModeScaleAspectFit;
    self.label.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    return self;
}
- (instancetype)initWithSubreddit:(NSString *)subreddit iconURL:(NSURL *)iconURL {
    // A followed user shows without "u/", for room; its avatar (with icons on)
    // and the spoken label still say it is a user.
    NSString *username = ApolloDuoFeedRailUsername(subreddit);
    if (!(self = [self initWithTitle:username ?: subreddit])) return nil;
    ApolloSpellingSetExcluded(self.label, YES); // a name, not our text
    self.avatar = YES;
    self.subreddit = subreddit;
    self.accessibilityLabel = username ? subreddit : [@"r/" stringByAppendingString:subreddit];
    // A name that doesn't fit shrinks a little, then runs out at the edge
    // rather than ending in an ellipsis.
    self.label.font = [UIFont systemFontOfSize:10 weight:UIFontWeightMedium];
    self.label.adjustsFontSizeToFitWidth = YES;
    self.label.lineBreakMode = NSLineBreakByClipping;
    self.label.minimumScaleFactor = 0.85;
    self.icon.contentMode = UIViewContentModeScaleAspectFill;
    self.icon.clipsToBounds = YES;
    self.icon.layer.cornerRadius = kRailAvatarSize / 2;
    // Until the icon loads (or for a subreddit without one), its first letter.
    self.initial = [UILabel new];
    NSString *name = username ?: subreddit;
    self.initial.text = name.length ? [name substringToIndex:1].uppercaseString : @"r";
    self.initial.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    self.initial.textAlignment = NSTextAlignmentCenter;
    self.initial.clipsToBounds = YES;
    self.initial.layer.cornerRadius = kRailAvatarSize / 2;
    [self insertSubview:self.initial belowSubview:self.icon];
    [self loadIconFromURL:iconURL];
    return self;
}
// A multireddit: keyed by its path, under its custom icon or its first
// member subreddit's.
- (instancetype)initWithMultireddit:(NSDictionary<NSString *, id> *)entry iconURL:(NSURL *)iconURL {
    NSString *title = entry[ApolloMultiredditEntryTitle];
    if (!(self = [self initWithSubreddit:title iconURL:nil])) return nil;
    self.subreddit = entry[ApolloMultiredditEntryPath];
    self.iconSubreddit = entry[ApolloMultiredditEntrySubreddit];
    self.accessibilityLabel = [title stringByAppendingString:@", multireddit"];
    self.initial.text = title.length ? [title substringToIndex:1].uppercaseString : @"m";
    UIImage *custom = entry[ApolloMultiredditEntryIcon];
    if (custom) {
        self.icon.image = custom;
        self.initial.hidden = YES;
        self.hasIcon = YES;
    } else {
        [self loadIconFromURL:iconURL];
    }
    return self;
}
// Show Subreddit Icons off: no icon or letter, the name a size up instead,
// centered in its row and on two lines when it needs them.
- (void)showNameOnly {
    self.nameOnly = YES;
    [self.iconRequest cancel];
    self.icon.hidden = YES;
    self.initial.hidden = YES;
    self.divider = [UIView new];
    self.divider.userInteractionEnabled = NO;
    // Fainter than the separators between groups, but still visible on the
    // glass panel, where the separator colors nearly vanish.
    self.divider.backgroundColor = [UIColor.labelColor colorWithAlphaComponent:0.14];
    [self addSubview:self.divider];
    UIFont *font = [UIFont systemFontOfSize:kRailNameOnlyFontSize weight:UIFontWeightMedium];
    CGFloat width = kRailColumnWidth - (kRailSelectionSideInset + kRailLabelInset) * 2;
    self.label.text = ApolloDuoFeedRailSplitName(self.label.text ?: @"", font, width);
    self.label.font = font;
    self.label.numberOfLines = [self.label.text containsString:@"\n"] ? 2 : 1;
    self.label.lineBreakMode = NSLineBreakByTruncatingTail;
    self.label.adjustsFontSizeToFitWidth = YES;
    self.label.minimumScaleFactor = 0.75;
    [self setNeedsLayout];
}
- (void)loadIconFromURL:(NSURL *)url {
    if (!url || self.hasIcon || self.nameOnly) return;
    self.hasIcon = YES;
    [self.iconRequest cancel];
    __weak ApolloDuoFeedRailButton *weakSelf = self;
    self.iconRequest = [ApolloGalleryImageLoader.sharedLoader loadThumbnailAtURL:url completion:^(UIImage *image) {
        ApolloDuoFeedRailButton *button = weakSelf;
        if (!button) return;
        if (!image) {
            // A stale or broken URL: the info lookup may still find a working one.
            button.hasIcon = NO;
            return;
        }
        button.icon.image = image;
        button.initial.hidden = YES;
    }];
}
- (void)dealloc {
    [_iconRequest cancel];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGRect selection = CGRectInset(bounds, kRailSelectionSideInset, 2);
    self.selection.frame = selection;
    [self shapeSelection];
    if (self.nameOnly) {
        self.label.frame = CGRectInset(selection, kRailLabelInset, 2);
        CGFloat hairline = 1 / (self.window.screen.scale ?: UIScreen.mainScreen.scale);
        self.divider.frame = CGRectMake(16, bounds.size.height - hairline, bounds.size.width - 32, hairline);
        self.divider.hidden = !self.showsDivider;
        return;
    }
    // Icon and name sit in the middle of the highlight, the name inset from
    // its sides far enough to clear its rounded bottom corners.
    BOOL large = self.avatar || self.styled;
    CGFloat iconSize = large ? kRailAvatarSize : kRailGlyphSize;
    CGFloat iconTop = CGRectGetMinY(selection) + (large ? 5 : 8);
    self.icon.frame = CGRectMake((bounds.size.width - iconSize) / 2, iconTop, iconSize, iconSize);
    self.initial.frame = self.icon.frame;
    self.label.frame = CGRectMake(CGRectGetMinX(selection) + kRailLabelInset, CGRectGetMaxY(self.icon.frame) + (large ? 3 : 5),
                                  CGRectGetWidth(selection) - kRailLabelInset * 2, self.avatar ? 12 : 13);
}
// Under the panel's rounded top, the highlight's top follows it in circular
// arcs, as the panel's corners are, so the gap there matches the sides'.
// UIKit's corner radii are continuous curves, which hug the corner and pinch
// that gap.
- (void)shapeSelection {
    CGSize size = self.selection.bounds.size;
    CGFloat top = MIN(self.selectionTopRadius, size.width / 2);
    CGFloat bottom = MIN(kRailSelectionRadius, MIN(size.width / 2, size.height - top));
    BOOL dome = top > kRailSelectionRadius && bottom > 0;
    CGFloat radius = dome ? 0 : kRailSelectionRadius;
    if (@available(iOS 26.0, *)) {
        self.selection.cornerConfiguration = [UICornerConfiguration configurationWithUniformRadius:
            [UICornerRadius fixedRadius:radius]];
    } else {
        self.selection.layer.cornerRadius = radius;
    }
    if (!dome) {
        self.selection.layer.mask = nil;
        return;
    }
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(0, top)];
    [path addArcWithCenter:CGPointMake(top, top) radius:top startAngle:M_PI endAngle:M_PI * 1.5 clockwise:YES];
    [path addArcWithCenter:CGPointMake(size.width - top, top) radius:top startAngle:M_PI * 1.5 endAngle:0 clockwise:YES];
    [path addArcWithCenter:CGPointMake(size.width - bottom, size.height - bottom) radius:bottom
                startAngle:0 endAngle:M_PI_2 clockwise:YES];
    [path addArcWithCenter:CGPointMake(bottom, size.height - bottom) radius:bottom
                startAngle:M_PI_2 endAngle:M_PI clockwise:YES];
    [path closePath];
    if (!self.domeMask) self.domeMask = [CAShapeLayer layer];
    self.domeMask.frame = self.selection.bounds;
    self.domeMask.path = path.CGPath;
    self.selection.layer.mask = self.domeMask;
}
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.55 : 1;
}
- (void)applyAccent:(UIColor *)accent neutral:(UIColor *)neutral {
    self.selection.hidden = !self.chosen;
    self.icon.tintColor = self.chosen ? accent : neutral;
    self.label.textColor = self.chosen ? accent : neutral;
    self.initial.textColor = accent;
    self.initial.backgroundColor = [accent colorWithAlphaComponent:0.18];
    self.accessibilityTraits = UIAccessibilityTraitButton | (self.chosen ? UIAccessibilityTraitSelected : 0);
}
@end

@interface ApolloDuoFeedRail () <UIScrollViewDelegate>
@property(nonatomic, strong) UIVisualEffectView *panel;
@property(nonatomic, strong) NSArray<ApolloDuoFeedRailButton *> *feedButtons;
@property(nonatomic, strong) NSArray<ApolloDuoFeedRailButton *> *favoriteButtons;
@property(nonatomic, strong) ApolloDuoFeedRailButton *subredditsButton;
@property(nonatomic, strong) UIScrollView *favorites;
@property(nonatomic, strong) UIView *separator;
// The hairline on the column's trailing edge, where the feed begins.
@property(nonatomic, strong) UIView *divider;
@property(nonatomic, copy) NSArray<NSNumber *> *shortcuts;
@property(nonatomic) NSInteger shortcutStyle;
// What the listed entries were built from, to rebuild only on a change.
@property(nonatomic, copy) NSArray<NSString *> *favoriteKeys;
@property(nonatomic) BOOL showsIcons;
// Favorites and multireddits both listed: the hairline between them, and the
// index in favoriteButtons where the second group starts (NSNotFound alone).
@property(nonatomic, strong) UIView *groupSeparator;
@property(nonatomic) NSUInteger groupBreak;
@end

@implementation ApolloDuoFeedRail

+ (CGFloat)reservedWidth { return kRailSideInset * 2 + kRailColumnWidth; }
+ (CGFloat)panelMaxXFilled:(BOOL)filled {
    return filled ? ApolloDuoFeedRail.reservedWidth : kRailSideInset + kRailColumnWidth;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _selectedFeed = -1;
    self.panel = [[UIVisualEffectView alloc] initWithEffect:nil];
    self.panel.clipsToBounds = YES;
    [self applyPanelStyle];
    [self addSubview:self.panel];
    self.favorites = [UIScrollView new];
    self.favorites.delegate = self;
    self.favorites.showsVerticalScrollIndicator = NO;
    self.favorites.alwaysBounceVertical = NO;
    self.favorites.contentInset = UIEdgeInsetsMake(0, 0, kRailFavoritesBottomInset, 0);
    [self.panel.contentView addSubview:self.favorites];
    self.separator = [UIView new];
    self.separator.userInteractionEnabled = NO;
    [self.panel.contentView addSubview:self.separator];
    self.groupSeparator = [UIView new];
    self.groupSeparator.userInteractionEnabled = NO;
    self.groupSeparator.hidden = YES;
    [self.favorites addSubview:self.groupSeparator];
    self.groupBreak = NSNotFound;
    self.divider = [UIView new];
    self.divider.userInteractionEnabled = NO;
    [self addSubview:self.divider];
    UIImageSymbolConfiguration *symbol = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold];
    self.subredditsButton = [[ApolloDuoFeedRailButton alloc]
        initWithGlyph:[UIImage systemImageNamed:@"list.bullet" withConfiguration:symbol] title:@"Subreddits"];
    self.subredditsButton.tag = kRailSubredditsTag;
    [self.subredditsButton addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
    [self.panel.contentView addSubview:self.subredditsButton];
    self.accessibilityLabel = @"Feeds";
    for (NSString *name in @[ApolloFavoriteSubredditsUpdatedNotification, ApolloFeedShortcutsChangedNotification,
                             ApolloMultiredditsCapturedNotification, ApolloSubredditListIconsChangedNotification]) {
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reloadShortcuts) name:name object:nil];
    }
    // Apollo saves a star from the subreddit list (or a confirmed unfavorite)
    // without posting anything, so the column watches the saved list itself.
    [NSUserDefaults.standardUserDefaults addObserver:self forKeyPath:UDKeyApolloFavoriteSubreddits options:0
                                             context:&kApolloDuoFeedRailFavoritesContext];
    [self reloadShortcuts];
    return self;
}

- (void)dealloc {
    [NSUserDefaults.standardUserDefaults removeObserver:self forKeyPath:UDKeyApolloFavoriteSubreddits
                                                context:&kApolloDuoFeedRailFavoritesContext];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != &kApolloDuoFeedRailFavoritesContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    // After the write that changed it; a burst of writes (the alphabetizing
    // pass writes again) rebuilds once, the rest find nothing new.
    __weak ApolloDuoFeedRail *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf reloadShortcuts]; });
}

- (void)reloadShortcuts {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self reloadShortcuts]; });
        return;
    }
    // The feed shortcuts Settings > Feed Shortcuts shows, in its icon style.
    NSMutableArray<NSNumber *> *shortcuts = [NSMutableArray array];
    for (NSNumber *index in ApolloFeedShortcutVisibleIndexes()) {
        if (index.integerValue <= 2 || self.showsModerator) [shortcuts addObject:index];
    }
    NSInteger style = ApolloFeedShortcutActiveIconStyle();
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (id name in [NSUserDefaults.standardUserDefaults arrayForKey:UDKeyApolloFavoriteSubreddits] ?: @[]) {
        if ([name isKindOfClass:NSString.class] && [name length]) [names addObject:name];
    }
    BOOL shortcutsChanged = !self.feedButtons || ![shortcuts isEqualToArray:self.shortcuts ?: @[]]
        || style != self.shortcutStyle;
    BOOL showsFavorites = self.content != ApolloDuoFeedSidebarContentMultireddits;
    BOOL showsMultireddits = self.content != ApolloDuoFeedSidebarContentFavorites;
    if (!showsFavorites) [names removeAllObjects];
    NSArray<NSDictionary<NSString *, id> *> *multireddits = showsMultireddits ? ApolloActiveAccountMultiredditEntries() : @[];
    // Both: in the order Subreddit List Sections gives them.
    NSArray<NSString *> *order = ApolloSubredditSectionsResolvedOrder();
    BOOL multiredditsFirst = [order indexOfObject:ApolloSubredditSectionTokenMultireddits]
        < [order indexOfObject:ApolloSubredditSectionTokenFavorites];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *name in names) [keys addObject:[@"f:" stringByAppendingString:name]];
    NSMutableArray<NSString *> *multiredditKeys = [NSMutableArray array];
    for (NSDictionary<NSString *, id> *entry in multireddits) {
        [multiredditKeys addObject:[NSString stringWithFormat:@"m:%@|%@|%@|%d", entry[ApolloMultiredditEntryPath],
            entry[ApolloMultiredditEntryTitle], entry[ApolloMultiredditEntrySubreddit] ?: @"", entry[ApolloMultiredditEntryIcon] != nil]];
    }
    [keys insertObjects:multiredditKeys atIndexes:[NSIndexSet indexSetWithIndexesInRange:
        NSMakeRange(multiredditsFirst ? 0 : keys.count, multiredditKeys.count)]];
    BOOL showsIcons = ApolloDuoFeedRailShowsIcons();
    BOOL favoritesChanged = !self.favoriteButtons || showsIcons != self.showsIcons
        || ![keys isEqualToArray:self.favoriteKeys ?: @[]];
    if (!shortcutsChanged && !favoritesChanged) return;
    if (shortcutsChanged) {
        self.shortcuts = shortcuts;
        self.shortcutStyle = style;
        for (UIView *view in self.feedButtons) [view removeFromSuperview];
        NSMutableArray<ApolloDuoFeedRailButton *> *buttons = [NSMutableArray array];
        for (NSNumber *index in shortcuts) {
            NSString *title = ApolloFeedShortcutShortTitle(index.integerValue);
            // Monochrome's shape is Tinted's, drawn here in the rail's colors.
            ApolloSubredditFeedIconStyle drawn = style == ApolloSubredditFeedIconStyleMonochrome
                ? ApolloSubredditFeedIconStyleTinted : (ApolloSubredditFeedIconStyle)style;
            UIImage *icon = ApolloFeedShortcutIconImage(index.integerValue, drawn, ApolloSubredditFeedLayoutRows, shortcuts.count);
            ApolloDuoFeedRailButton *button = icon
                ? [[ApolloDuoFeedRailButton alloc] initWithShortcutIcon:icon style:(ApolloSubredditFeedIconStyle)style title:title]
                : [[ApolloDuoFeedRailButton alloc] initWithGlyph:ApolloFeedShortcutTemplateGlyph(index.integerValue) title:title];
            button.tag = index.integerValue;
            [button addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.panel.contentView addSubview:button];
            [buttons addObject:button];
        }
        self.feedButtons = buttons;
    }
    if (favoritesChanged) {
        if (self.favoriteKeys) ApolloLog(@"[DuoFeedRail] entries changed: %lu favorites, %lu multireddits",
                                         (unsigned long)names.count, (unsigned long)multireddits.count);
        self.favoriteKeys = keys;
        self.showsIcons = showsIcons;
        for (UIView *view in self.favoriteButtons) [view removeFromSuperview];
        // The subreddit list's own icon cache first, then Apollo's icon
        // tracker. Either way the image itself usually comes out of a cache.
        NSDictionary<NSString *, NSURL *> *icons = showsIcons && (names.count || multireddits.count)
            ? ApolloNativeSubredditIconURLs([NSUserDefaults.standardUserDefaults dataForKey:@"SubredditIconData"]) : @{};
        ApolloSubredditInfoCache *cache = ApolloSubredditInfoCache.sharedCache;
        NSMutableArray<ApolloDuoFeedRailButton *> *buttons = [NSMutableArray array];
        for (NSString *name in names) {
            // A followed user's avatar comes from the profile cache Apollo's
            // comment and feed avatars use.
            NSString *username = ApolloDuoFeedRailUsername(name);
            NSURL *iconURL = !showsIcons ? nil
                : username ? [ApolloUserProfileCache.sharedCache cachedInfoForUsername:username].iconURL
                : ([cache cachedInfoForSubreddit:name].iconURL ?: icons[name.lowercaseString]);
            ApolloDuoFeedRailButton *button = [[ApolloDuoFeedRailButton alloc] initWithSubreddit:name iconURL:iconURL];
            if (!showsIcons) [button showNameOnly];
            button.tag = kRailFavoriteTag;
            [button addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.favorites addSubview:button];
            [buttons addObject:button];
        }
        NSMutableArray<ApolloDuoFeedRailButton *> *multiredditButtons = [NSMutableArray array];
        for (NSDictionary<NSString *, id> *entry in multireddits) {
            NSString *member = entry[ApolloMultiredditEntrySubreddit];
            NSURL *iconURL = showsIcons && member
                ? ([cache cachedInfoForSubreddit:member].iconURL ?: icons[member.lowercaseString]) : nil;
            ApolloDuoFeedRailButton *button = [[ApolloDuoFeedRailButton alloc] initWithMultireddit:entry iconURL:iconURL];
            if (!showsIcons) [button showNameOnly];
            button.tag = kRailFavoriteTag;
            [button addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.favorites addSubview:button];
            [multiredditButtons addObject:button];
        }
        BOOL bothGroups = buttons.count && multiredditButtons.count;
        self.groupBreak = !bothGroups ? NSNotFound : multiredditsFirst ? multiredditButtons.count : buttons.count;
        [buttons insertObjects:multiredditButtons atIndexes:[NSIndexSet indexSetWithIndexesInRange:
            NSMakeRange(multiredditsFirst ? 0 : buttons.count, multiredditButtons.count)]];
        self.groupSeparator.hidden = !bothGroups;
        for (NSUInteger index = 0; index < buttons.count; index++) {
            buttons[index].showsDivider = index + 1 < buttons.count && index + 1 != self.groupBreak;
        }
        self.favoriteButtons = buttons;
    }
    [self refreshColors];
    [self setNeedsLayout];
}

- (void)setContent:(NSInteger)content {
    if (_content == content) return;
    _content = content;
    [self reloadShortcuts];
}

- (void)setFilled:(BOOL)filled {
    if (_filled == filled) return;
    _filled = filled;
    [self applyPanelStyle];
    [self refreshColors];
    [self setNeedsLayout];
}

// Rounded is glass, its corners following the display's concentrically as
// the drawer's do. Filled is solid, on the subreddit list's own background
// like the drawer's Standard style, and square at the divider; its left
// corners follow the display, which rounds them there anyway, so the top
// highlight can follow it too.
- (void)applyPanelStyle {
    UIVisualEffect *effect = nil;
    if (!self.filled) {
        if (@available(iOS 26.0, *)) effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
        else effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
    }
    self.panel.effect = effect;
    if (@available(iOS 26.0, *)) {
        self.panel.cornerConfiguration = self.filled
            ? [UICornerConfiguration configurationWithUniformLeftRadius:[UICornerRadius containerConcentricRadius]
                                                      uniformRightRadius:[UICornerRadius fixedRadius:0]]
            : [UICornerConfiguration configurationWithUniformRadius:[UICornerRadius containerConcentricRadiusWithMinimum:24]];
    } else {
        self.panel.layer.cornerRadius = self.filled ? 0 : 24;
        self.panel.layer.cornerCurve = kCACornerCurveContinuous;
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat height = MAX(0, self.bounds.size.height - kRailInset * 2);
    CGFloat scale = self.window.screen.scale ?: UIScreen.mainScreen.scale;
    CGFloat hairline = 1 / scale;
    // Filled, the panel runs to the display edges and the divider; the
    // buttons keep the rounded panel's place.
    CGFloat contentX = 0, contentY = 0, columnWidth = kRailColumnWidth;
    if (self.filled) {
        self.panel.frame = CGRectMake(0, 0, MAX(0, self.bounds.size.width - hairline), self.bounds.size.height);
        contentX = kRailSideInset;
        contentY = kRailInset;
    } else {
        self.panel.frame = CGRectMake(kRailSideInset, kRailInset, kRailColumnWidth, height);
    }
    self.divider.frame = CGRectMake(self.bounds.size.width - hairline, 0, hairline, self.bounds.size.height);
    // The top button's highlight follows the panel's rounded top-left from
    // inside it, no closer to it than the highlight sits from its edges.
    CGFloat cornerRadius = self.filled ? 0 : columnWidth / 2;
    if (@available(iOS 26.0, *)) cornerRadius = [self.panel effectiveRadiusForCorner:UIRectCornerTopLeft];
    CGFloat cornerInset = MAX(contentX + kRailSelectionSideInset, contentY + kRailSelectionInset);
    CGFloat topRadius = MAX(kRailSelectionRadius,
                            MIN(columnWidth / 2 - kRailSelectionSideInset, cornerRadius - cornerInset));
    // Home, Popular and All, then Subreddits, which opens the drawer.
    NSMutableArray<ApolloDuoFeedRailButton *> *buttons = [self.feedButtons mutableCopy] ?: [NSMutableArray array];
    [buttons addObject:self.subredditsButton];
    CGFloat y = kRailSelectionInset - 2;
    for (ApolloDuoFeedRailButton *button in buttons) {
        CGFloat radius = button == buttons.firstObject ? topRadius : kRailSelectionRadius;
        if (fabs(button.selectionTopRadius - radius) > 0.5) {
            button.selectionTopRadius = radius;
            [button setNeedsLayout];
        }
        button.frame = CGRectMake(contentX, contentY + y, columnWidth, kRailButtonHeight);
        y += kRailButtonHeight;
    }
    self.separator.frame = CGRectMake(contentX + 16, contentY + y + 6, columnWidth - 32, hairline * 2);
    y += 12;
    // The favorites fill the rest of the panel and scroll when they don't fit.
    // Filled, the list runs to the display's bottom edge instead of stopping
    // at the rounded panel's inset, and scrolls its last favorite that much
    // further so it still clears the corner.
    CGFloat favoritesBottom = self.filled ? self.bounds.size.height : contentY + height;
    self.favorites.frame = CGRectMake(contentX, contentY + y, columnWidth, MAX(0, favoritesBottom - contentY - y));
    CGFloat bottomInset = kRailFavoritesBottomInset + (self.filled ? kRailInset : 0);
    if (fabs(self.favorites.contentInset.bottom - bottomInset) > 0.5) {
        self.favorites.contentInset = UIEdgeInsetsMake(0, 0, bottomInset, 0);
    }
    CGFloat favoriteY = 0;
    for (NSUInteger index = 0; index < self.favoriteButtons.count; index++) {
        if (index == self.groupBreak) {
            self.groupSeparator.frame = CGRectMake(16, favoriteY + 5, columnWidth - 32, hairline * 2);
            favoriteY += 12;
        }
        CGFloat rowHeight = self.showsIcons ? kRailFavoriteHeight : kRailNameOnlyHeight;
        self.favoriteButtons[index].frame = CGRectMake(0, favoriteY, columnWidth, rowHeight);
        favoriteY += rowHeight;
    }
    self.favorites.contentSize = CGSizeMake(columnWidth, favoriteY);
    self.favorites.alwaysBounceVertical = favoriteY + bottomInset > self.favorites.bounds.size.height;
    self.separator.hidden = self.favoriteButtons.count == 0;
    [self requestVisibleIcons];
}

// A favorite with no icon on hand asks once it is in view, as the subreddit
// list does for its rows: the subreddit info cache, or for a followed user
// the profile cache. Both coalesce and keep what they learn, so this costs at
// most one lookup per favorite.
- (void)requestVisibleIcons {
    if (!self.showsIcons || !self.window || self.hidden || self.alpha < 0.01) return;
    CGRect visible = self.favorites.bounds;
    for (ApolloDuoFeedRailButton *button in self.favoriteButtons) {
        if (button.hasIcon || button.infoRequested || !CGRectIntersectsRect(button.frame, visible)) continue;
        button.infoRequested = YES;
        __weak ApolloDuoFeedRailButton *weakButton = button;
        NSString *subreddit = button.iconSubreddit ?: button.subreddit;
        // A multireddit with no member subreddits keeps its initial.
        if ([subreddit hasPrefix:@"/"]) continue;
        NSString *username = ApolloDuoFeedRailUsername(subreddit);
        if (username) {
            // Completes on the main queue, from the cache first when it can.
            [ApolloUserProfileCache.sharedCache requestInfoForUsername:username completion:^(ApolloUserProfileInfo *info) {
                if (info.iconURL) [weakButton loadIconFromURL:info.iconURL];
            }];
            continue;
        }
        [ApolloSubredditInfoCache.sharedCache requestInfoForSubreddit:subreddit completion:^(ApolloSubredditInfo *info) {
            if (!info.iconURL) return;
            dispatch_async(dispatch_get_main_queue(), ^{ [weakButton loadIconFromURL:info.iconURL]; });
        }];
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    [self requestVisibleIcons];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self setNeedsLayout];
}

// The panel alone takes touches; the gap beside it passes them on.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}

- (void)setSelectedFeed:(NSInteger)selectedFeed {
    if (_selectedFeed == selectedFeed) return;
    _selectedFeed = selectedFeed;
    [self refreshColors];
}

- (void)setSelectedSubreddit:(NSString *)selectedSubreddit {
    if (_selectedSubreddit == selectedSubreddit || [_selectedSubreddit isEqualToString:selectedSubreddit]) return;
    _selectedSubreddit = [selectedSubreddit copy];
    [self refreshColors];
}

- (void)setSubredditsSelected:(BOOL)subredditsSelected {
    if (_subredditsSelected == subredditsSelected) return;
    _subredditsSelected = subredditsSelected;
    [self refreshColors];
}

- (void)refreshColors {
    UIColor *accent = ApolloThemeAccentColor() ?: self.tintColor ?: UIColor.systemBlueColor;
    UIColor *neutral = ApolloNavigationChromeColor() ?: UIColor.labelColor;
    // A system color that shows on the glass panel, which washes out the
    // separator colors (the theme's and UIKit's both nearly vanish there).
    self.separator.backgroundColor = UIColor.tertiaryLabelColor;
    self.groupSeparator.backgroundColor = UIColor.tertiaryLabelColor;
    self.divider.backgroundColor = ApolloThemeSeparatorColor() ?: UIColor.separatorColor;
    // The column has its own plain backdrop, so the feed's rows end at the
    // divider instead of running behind the panel.
    self.backgroundColor = ApolloThemePageBackgroundColor() ?: UIColor.systemBackgroundColor;
    self.panel.backgroundColor = self.filled
        ? (ApolloThemeSubredditListBackgroundColor() ?: UIColor.secondarySystemBackgroundColor) : nil;
    UIColor *selection = ApolloDuoFeedRailSelectionColor(self.filled);
    for (ApolloDuoFeedRailButton *button in self.feedButtons) {
        button.chosen = button.tag == self.selectedFeed;
        button.selection.backgroundColor = selection;
        [button applyAccent:accent neutral:neutral];
    }
    for (ApolloDuoFeedRailButton *button in self.favoriteButtons) {
        button.chosen = self.selectedSubreddit && [button.subreddit caseInsensitiveCompare:self.selectedSubreddit] == NSOrderedSame;
        button.selection.backgroundColor = selection;
        [button applyAccent:accent neutral:neutral];
    }
    self.subredditsButton.chosen = self.subredditsSelected;
    self.subredditsButton.selection.backgroundColor = selection;
    [self.subredditsButton applyAccent:accent neutral:neutral];
}

- (void)tintColorDidChange {
    [super tintColorDidChange];
    [self refreshColors];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self refreshColors];
}

- (void)setAlpha:(CGFloat)alpha {
    [super setAlpha:alpha];
    if (alpha > 0.01) [self requestVisibleIcons];
}

- (void)tapped:(ApolloDuoFeedRailButton *)button {
    if (button.tag == kRailSubredditsTag) {
        if (self.toggleSubreddits) self.toggleSubreddits();
    } else if (button.tag == kRailFavoriteTag) {
        if (self.selectSubreddit && button.subreddit.length) self.selectSubreddit(button.subreddit);
    } else if (self.selectFeed) {
        self.selectFeed(button.tag);
    }
}

@end
