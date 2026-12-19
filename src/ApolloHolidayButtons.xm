// ApolloHolidayButtons — Reborn Themes > Holiday > Post Action Buttons.
//
// Keep Apollo's selection shape, recolor its fill and replace the art on vote,
// save, reply, share, score and comment count nodes. A tap bounces the icon. Activating a
// vote or save also flashes three lines. Reduce Motion skips both effects.
//   - Swipe actions: the icon a post or comment swipe shows for voting,
//     saving, replying and sharing, faded until the swipe reaches the action
//     and crossed out for undoing a vote or a save. The swipe keeps Apollo's
//     colors.
//   - The media viewer: its votes at the comments screen's size (Apollo draws
//     them smaller there), comments, share, ••• and close.
// Apollo's arrows fill their image, and the tree and the icicle are wider
// than an arrow: a score's arrow and a feed's vote buttons draw as tall as
// Apollo's, a little wider. Other art has the size of the Apollo image it
// replaces, so nothing moves. Only the tap animation extends past the icon.
// Apollo tints these icons with an image modification block, which would
// flatten the art to one color. While the art is in, Apollo's block is kept
// aside (and put back when the setting goes off) and the node draws without
// one.

#import "ApolloHolidayButtons.h"

#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>

#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloHolidayArt.h"
#import "ApolloState.h"
#import "ApolloSwiftRuntime.h"
#import "UserDefaultConstants.h"

#define HolidayButtonsLog(fmt, ...) ApolloLog(@"[HolidayButtons] " fmt, ##__VA_ARGS__)

@interface ASDisplayNode : NSObject
@property (nonatomic, strong) UIColor *backgroundColor;
- (CALayer *)layer;
- (BOOL)isNodeLoaded;
- (CGRect)frame;
- (void)setFrame:(CGRect)frame;
@end

@interface ASImageNode : ASDisplayNode
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, copy) id imageModificationBlock;
@end

@interface ASButtonNode : ASDisplayNode
- (void)addTarget:(id)target action:(SEL)action forControlEvents:(NSUInteger)events;
@property (nonatomic, readonly) ASImageNode *imageNode;
- (UIImage *)imageForState:(NSUInteger)state;
- (void)setImage:(UIImage *)image forState:(NSUInteger)state;
@end

#pragma mark - Apollo's tint, held aside

// Keep Apollo’s latest tint for when the setting goes off.
@interface ApolloHolidayTintHold : NSObject
@property (atomic, copy) id block;
@end

@implementation ApolloHolidayTintHold
@end

static char kTintHoldKey;

static void HolidayHoldTint(id imageNode) {
    ApolloHolidayTintHold *hold = objc_getAssociatedObject(imageNode, &kTintHoldKey);
    if (hold) return;
    hold = [ApolloHolidayTintHold new];
    hold.block = [(ASImageNode *)imageNode imageModificationBlock];
    objc_setAssociatedObject(imageNode, &kTintHoldKey, hold, OBJC_ASSOCIATION_RETAIN);
    [(ASImageNode *)imageNode setImageModificationBlock:nil];
}

static void HolidayReleaseTint(id imageNode) {
    ApolloHolidayTintHold *hold = objc_getAssociatedObject(imageNode, &kTintHoldKey);
    if (!hold) return;
    objc_setAssociatedObject(imageNode, &kTintHoldKey, nil, OBJC_ASSOCIATION_RETAIN);
    [(ASImageNode *)imageNode setImageModificationBlock:hold.block];
}

BOOL ApolloHolidayButtonsOwnsImageNode(id imageNode) {
    return imageNode && objc_getAssociatedObject(imageNode, &kTintHoldKey) != nil;
}

#pragma mark - Apollo's images

// Apollo images found by name, for buttons with no role of their own.
typedef NS_ENUM(NSInteger, HolidayAsset) {
    HolidayAssetPoints,        // a score's arrow
    HolidayAssetPointsSmall,
    HolidayAssetComments,      // a comment count's bubble
    HolidayAssetCommentsSmall,
    HolidayAssetCommentsNew,   // the bubble with room for the new comments dot
    HolidayAssetFeedUpvote,    // a post's vote buttons in a feed
    HolidayAssetFeedDownvote,
    HolidayAssetCount,
    HolidayAssetNone = -1,
};

static HolidayAsset HolidayAssetOf(UIImage *image) {
    static UIImage *assets[HolidayAssetCount];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *names[HolidayAssetCount] = {
            @"posts-points", @"posts-points-small", @"posts-comments", @"posts-comments-small",
            @"posts-comments-subtract", @"inline-upvote", @"inline-downvote",
        };
        for (NSInteger i = 0; i < HolidayAssetCount; i++) assets[i] = [UIImage imageNamed:names[i]];
    });
    if (!image) return HolidayAssetNone;
    UIImageAsset *imageAsset = image.imageAsset;
    for (NSInteger i = 0; i < HolidayAssetCount; i++) {
        UIImage *asset = assets[i];
        if (asset && (image == asset || (imageAsset && imageAsset == asset.imageAsset))) return (HolidayAsset)i;
    }
    return HolidayAssetNone;
}

#pragma mark - Vote and save buttons

@interface ApolloHolidayVoteArt : NSObject
@property (nonatomic) ApolloHolidayIcon icon;
@property (nonatomic, strong) UIImage *originalImage;
@property (atomic, strong) UIColor *originalFill;
@property (nonatomic, strong) CAShapeLayer *lines;
@end

@implementation ApolloHolidayVoteArt
@end

static UIColor *HolidaySelectionColor(ApolloHolidayIcon icon, CGFloat alpha) {
    // Tint only the box, preserving Apollo's fade and the icon's full color.
    CGFloat opacity = 0.32 * alpha;
    switch (icon) {
        case ApolloHolidayIconUpvote: return [UIColor colorWithRed:0.00 green:0.65 blue:0.42 alpha:opacity];
        case ApolloHolidayIconDownvote: return [UIColor colorWithRed:0.12 green:0.50 blue:0.94 alpha:opacity];
        case ApolloHolidayIconSave: return [UIColor colorWithRed:1 green:0.73 blue:0.16 alpha:opacity];
        default: return nil;
    }
}

static char kSelectionArtKey;
static char kVoteArtKey;
static char kVoteCanvasKey;  // NSValue: the size to draw at, when not Apollo's
static NSHashTable *sVoteButtons;  // main thread only
static ptrdiff_t sTypeOffset = -1, sActiveOffset = -1;

static BOOL HolidayVoteIcon(id button, ApolloHolidayIcon *icon) {
    if (sTypeOffset < 0) return NO;
    uint8_t type = *((uint8_t *)(__bridge void *)button + sTypeOffset);
    switch (type) {
        case 0: *icon = ApolloHolidayIconUpvote; return YES;
        case 1: *icon = ApolloHolidayIconDownvote; return YES;
        case 2: *icon = ApolloHolidayIconSave; return YES;
        default: return NO;
    }
}

static BOOL HolidayVoteIsActive(id button) {
    if (sActiveOffset < 0) return NO;
    return *((uint8_t *)(__bridge void *)button + sActiveOffset) != 0;
}

// Apollo's layout sizes the icon to the image it had then, and in a feed that
// is before the art goes in. Center the icon on its image's size instead.
// Main thread only.
static void HolidayVoteFitIcon(id button) {
    ASImageNode *icon = ApolloObjectIvar(button, "iconNode");
    CGSize size = icon.image.size;
    CGRect frame = icon.frame;
    if (!icon.isNodeLoaded || CGRectIsEmpty(frame) || size.width <= 0 || size.height <= 0) return;
    if (fabs(frame.size.width - size.width) < 0.01 && fabs(frame.size.height - size.height) < 0.01) return;
    CGFloat scale = icon.layer.contentsScale > 0 ? icon.layer.contentsScale : UIScreen.mainScreen.scale;
    CGFloat x = round((CGRectGetMidX(frame) - size.width / 2) * scale) / scale;
    CGFloat y = round((CGRectGetMidY(frame) - size.height / 2) * scale) / scale;
    icon.frame = (CGRect){{x, y}, size};
}

static void HolidayVoteRemove(id button) {
    ApolloHolidayVoteArt *art = objc_getAssociatedObject(button, &kVoteArtKey);
    if (!art) return;
    objc_setAssociatedObject(button, &kVoteArtKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ASDisplayNode *background = ApolloObjectIvar(button, "backgroundNode");
    if (background && objc_getAssociatedObject(background, &kSelectionArtKey) == art) {
        objc_setAssociatedObject(background, &kSelectionArtKey, nil, OBJC_ASSOCIATION_RETAIN);
        background.backgroundColor = art.originalFill;
    }
    [art.lines removeFromSuperlayer];
    ASImageNode *icon = ApolloObjectIvar(button, "iconNode");
    if (icon) {
        if (icon.isNodeLoaded) [icon.layer removeAnimationForKey:@"ApolloHolidayPop"];
        HolidayReleaseTint(icon);
        if (art.originalImage) icon.image = art.originalImage;
        HolidayVoteFitIcon(button);
    }
}

static void HolidayVoteInstall(id button) {
    if (!sHolidayButtonsEnabled) {
        HolidayVoteRemove(button);
        return;
    }
    if (objc_getAssociatedObject(button, &kVoteArtKey)) return;
    ApolloHolidayIcon kind;
    ASImageNode *icon = ApolloObjectIvar(button, "iconNode");
    UIImage *original = icon.image;
    if (!icon || !HolidayVoteIcon(button, &kind) || original.size.width <= 0 || original.size.height <= 0) return;
    ApolloHolidayVoteArt *art = [ApolloHolidayVoteArt new];
    art.icon = kind;
    art.originalImage = original;
    objc_setAssociatedObject(button, &kVoteArtKey, art, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ASDisplayNode *background = ApolloObjectIvar(button, "backgroundNode");
    if (background) {
        objc_setAssociatedObject(background, &kSelectionArtKey, art, OBJC_ASSOCIATION_RETAIN);
        // Route the current color through the same hook as later state changes.
        [background setBackgroundColor:background.backgroundColor];
    }
    HolidayHoldTint(icon);
    NSValue *canvas = objc_getAssociatedObject(button, &kVoteCanvasKey);
    CGSize size = canvas ? canvas.CGSizeValue : original.size;
    HolidayAsset asset = canvas ? HolidayAssetNone : HolidayAssetOf(original);
    if (asset == HolidayAssetFeedUpvote || asset == HolidayAssetFeedDownvote) {
        // The button keeps its size; the icon centers in it.
        size = ApolloHolidayTallCanvas(kind, size);
    }
    icon.image = ApolloHolidayButtonImage(kind, size);
    HolidayVoteFitIcon(button);
}

static void HolidayVoteTrack(id button) {
    if (!sVoteButtons) sVoteButtons = [NSHashTable weakObjectsHashTable];
    [sVoteButtons addObject:button];
}

static CAKeyframeAnimation *HolidayKeyframes(NSString *keyPath, NSArray *values, NSArray *times, CFTimeInterval duration) {
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:keyPath];
    animation.values = values;
    animation.keyTimes = times;
    animation.duration = duration;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    return animation;
}

static void HolidayPopLayer(CALayer *layer, BOOL activating) {
    if (!layer || UIAccessibilityIsReduceMotionEnabled()) return;
    NSArray *scales = activating ? @[ @1, @0.87, @1.16, @0.98, @1 ] : @[ @1, @0.9, @1.06, @1 ];
    NSArray *times = activating ? @[ @0, @0.18, @0.48, @0.8, @1 ] : @[ @0, @0.3, @0.65, @1 ];
    [layer addAnimation:HolidayKeyframes(@"transform.scale", scales, times, activating ? 0.36 : 0.24)
                 forKey:@"ApolloHolidayPop"];
}

static void HolidayPop(ASDisplayNode *icon, BOOL activating) {
    if (icon.isNodeLoaded) HolidayPopLayer(icon.layer, activating);
}

static void HolidayVotePlay(id button, BOOL activating) {
    ApolloHolidayVoteArt *art = objc_getAssociatedObject(button, &kVoteArtKey);
    if (!art) return;
    [art.lines removeAnimationForKey:@"ApolloHolidayLines"];
    ASDisplayNode *icon = ApolloObjectIvar(button, "iconNode");
    HolidayPop(icon, activating);
    if (!activating || UIAccessibilityIsReduceMotionEnabled() || !icon.isNodeLoaded) return;

    CGRect frame = icon.frame;
    if (CGRectIsEmpty(frame)) return;
    CGRect box = ApolloHolidayIconBox(art.icon, frame.size);
    CGFloat unit = box.size.width / 24;
    CGPoint anchor = ApolloHolidayShineAnchor(art.icon);
    UIBezierPath *path = ApolloHolidayShineLinesPath(art.icon);
    [path applyTransform:CGAffineTransformMakeScale(unit, unit)];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!art.lines) {
        art.lines = [CAShapeLayer layer];
        art.lines.fillColor = nil;
        art.lines.lineCap = kCALineCapRound;
        art.lines.strokeColor = UIColor.whiteColor.CGColor;
        art.lines.opacity = 0;
        art.lines.zPosition = 10;
        [[(ASDisplayNode *)button layer] addSublayer:art.lines];
    }
    art.lines.bounds = (CGRect){CGPointZero, box.size};
    art.lines.anchorPoint = CGPointMake(anchor.x / 24, anchor.y / 24);
    art.lines.position = CGPointMake(frame.origin.x + box.origin.x + anchor.x * unit,
                                     frame.origin.y + box.origin.y + anchor.y * unit);
    art.lines.path = path.CGPath;
    art.lines.lineWidth = 1.5 * unit;
    CAAnimationGroup *shine = [CAAnimationGroup animation];
    shine.duration = 0.48;
    shine.animations = @[
        HolidayKeyframes(@"opacity", @[ @0, @0, @1, @1, @0 ], @[ @0, @0.16, @0.32, @0.62, @1 ], shine.duration),
        HolidayKeyframes(@"transform.scale", @[ @0.1, @0.1, @1, @1.35 ], @[ @0, @0.16, @0.55, @1 ], shine.duration),
    ];
    [art.lines addAnimation:shine forKey:@"ApolloHolidayLines"];
    [CATransaction commit];
}

#pragma mark - Reply and share

static char kPlainArtKey;      // on an ASButtonNode: NSNumber, the icon it shows
static char kPlainOriginalKey; // its Apollo image
static char kPointsKey;        // on a score button: its vote, as Apollo's title color says
static char kCommentsKey;      // on a comment count: NSNumber, its bubble icon
static NSHashTable *sPlainButtons;
static os_unfair_lock sPlainLock = OS_UNFAIR_LOCK_INIT;

static void HolidayPlainTrack(id button) {
    os_unfair_lock_lock(&sPlainLock);
    if (!sPlainButtons) sPlainButtons = [NSHashTable weakObjectsHashTable];
    [sPlainButtons addObject:button];
    os_unfair_lock_unlock(&sPlainLock);
}

static NSArray *HolidayPlainButtons(void) {
    os_unfair_lock_lock(&sPlainLock);
    NSArray *buttons = sPlainButtons.allObjects;
    os_unfair_lock_unlock(&sPlainLock);
    return buttons;
}

// Set while we change a button's image ourselves. Per thread: Texture sets
// button images off the main thread too.
static __thread BOOL sPlainSetting;

// Apollo turns a downvoted score's arrow upside down (a half turn on its
// image node), so the score's blue arrow is drawn upside down to point down.
static UIImage *HolidayPlainImage(ASButtonNode *button, ApolloHolidayIcon icon, CGSize size) {
    if (objc_getAssociatedObject(button, &kPointsKey)) {
        size = ApolloHolidayTallCanvas(icon, size);
        if (icon == ApolloHolidayIconDownvote) return ApolloHolidayButtonImageUpsideDown(icon, size);
    }
    return ApolloHolidayButtonImage(icon, size);
}

static void HolidayPlainSetImage(ASButtonNode *button, UIImage *image) {
    sPlainSetting = YES;
    [button setImage:image forState:0];
    sPlainSetting = NO;
}

// Texture uses bit 4 for TouchUpInside. Attach only to the quick bar's
// action buttons, since ASButtonNode also backs scores and unrelated UI.
@interface ApolloHolidayTapTarget : NSObject
@end

@implementation ApolloHolidayTapTarget
+ (void)tap:(ASButtonNode *)sender {
    if (objc_getAssociatedObject(sender, &kPlainArtKey)) HolidayPop(sender.imageNode, NO);
}
@end

// Shows `icon` on an Apollo button (or Apollo's own image again while the
// setting is off). The original image is kept for when it goes off.
static void HolidayPlainApply(ASButtonNode *button, ApolloHolidayIcon icon) {
    if (!button) return;
    HolidayPlainTrack(button);
    if (!objc_getAssociatedObject(button, &kPlainOriginalKey)) {
        UIImage *original = [button imageForState:0];
        if (!original) return;
        if (icon == ApolloHolidayIconReply || icon == ApolloHolidayIconShare) {
            [button addTarget:ApolloHolidayTapTarget.class action:@selector(tap:) forControlEvents:1 << 4];
        }
        objc_setAssociatedObject(button, &kPlainOriginalKey, original, OBJC_ASSOCIATION_RETAIN);
    }
    UIImage *original = objc_getAssociatedObject(button, &kPlainOriginalKey);
    if (!sHolidayButtonsEnabled) {
        if (!objc_getAssociatedObject(button, &kPlainArtKey)) return;
        objc_setAssociatedObject(button, &kPlainArtKey, nil, OBJC_ASSOCIATION_RETAIN);
        HolidayReleaseTint(button.imageNode);
        HolidayPlainSetImage(button, original);
        return;
    }
    NSNumber *shown = objc_getAssociatedObject(button, &kPlainArtKey);
    if (shown && shown.integerValue == icon) return;
    objc_setAssociatedObject(button, &kPlainArtKey, @(icon), OBJC_ASSOCIATION_RETAIN);
    HolidayHoldTint(button.imageNode);
    HolidayPlainSetImage(button, HolidayPlainImage(button, icon, original.size));
}

static NSHashTable *sQuickBars;  // main thread only

static void HolidayQuickBarApply(id bar) {
    if (!sQuickBars) sQuickBars = [NSHashTable weakObjectsHashTable];
    [sQuickBars addObject:bar];
    HolidayPlainApply(ApolloObjectIvar(bar, "replyButton"), ApolloHolidayIconReply);
    HolidayPlainApply(ApolloObjectIvar(bar, "shareButton"), ApolloHolidayIconShare);
}

#pragma mark - Scores and comment counts

// A score's arrow or a comment count's bubble, by Apollo's image. Tracked
// even while the setting is off, so turning it on reaches the ones on screen.
static BOOL HolidayFoundIcon(ASButtonNode *button, UIImage *image, ApolloHolidayIcon *icon) {
    switch (HolidayAssetOf(image)) {
        case HolidayAssetPoints:
        case HolidayAssetPointsSmall:
            if (!objc_getAssociatedObject(button, &kPointsKey)) {
                objc_setAssociatedObject(button, &kPointsKey, @NO, OBJC_ASSOCIATION_RETAIN);
            }
            *icon = [objc_getAssociatedObject(button, &kPointsKey) boolValue] ? ApolloHolidayIconDownvote
                                                                               : ApolloHolidayIconUpvote;
            return YES;
        case HolidayAssetComments:
        case HolidayAssetCommentsSmall: *icon = ApolloHolidayIconComments; break;
        case HolidayAssetCommentsNew: *icon = ApolloHolidayIconCommentsNew; break;
        default: return NO;
    }
    objc_setAssociatedObject(button, &kCommentsKey, @(*icon), OBJC_ASSOCIATION_RETAIN);
    return YES;
}

// Apollo colors the score orange while upvoted and blue-violet while
// downvoted; that hue is the vote.
static BOOL HolidayTitleIsDownvote(NSAttributedString *title) {
    if (title.length == 0) return NO;
    UIColor *color = [title attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL];
    if (![color isKindOfClass:UIColor.class]) return NO;
    color = [color resolvedColorWithTraitCollection:UITraitCollection.currentTraitCollection];
    CGFloat hue = 0, saturation = 0, brightness = 0, alpha = 0;
    if (![color getHue:&hue saturation:&saturation brightness:&brightness alpha:&alpha]) return NO;
    return saturation > 0.3 && hue > 0.55 && hue < 0.8;
}

#pragma mark - Media viewer

// The vote art's size in the comments screen's bar. The media viewer's own
// arrows are smaller, which made the art look shrunken beside its comments
// and share icons.
static const CGSize kMediaVoteCanvas = {19, 24};

static char kMediaArtKey;       // on a UIButton: the art it shows
static char kMediaOriginalKey;  // its Apollo image
static char kMediaImageKey;     // on an image of ours
static NSHashTable *sMediaPages;  // main thread only

@implementation ApolloHolidayTapTarget (MediaViewer)
+ (void)tapView:(UIButton *)sender {
    if (objc_getAssociatedObject(sender, &kMediaArtKey)) HolidayPopLayer(sender.imageView.layer, NO);
}
@end

// The comments button keeps its image in a UIButtonConfiguration; the
// others have a plain image.
static UIImage *HolidayMediaImage(UIButton *button) {
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *configuration = button.configuration;
        if (configuration) return configuration.image;
    }
    return [button imageForState:UIControlStateNormal];
}

static void HolidayMediaSetImage(UIButton *button, UIImage *image) {
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *configuration = button.configuration;
        if (configuration) {
            configuration.image = image;
            button.configuration = configuration;
            return;
        }
    }
    [button setImage:image forState:UIControlStateNormal];
}

static void HolidayMediaButtonApply(UIButton *button, ApolloHolidayIcon icon) {
    if (![button isKindOfClass:UIButton.class]) return;
    UIImage *current = HolidayMediaImage(button);
    BOOL showingArt = current && objc_getAssociatedObject(current, &kMediaImageKey);
    if (!sHolidayButtonsEnabled) {
        UIImage *original = objc_getAssociatedObject(button, &kMediaOriginalKey);
        if (!objc_getAssociatedObject(button, &kMediaArtKey)) return;
        objc_setAssociatedObject(button, &kMediaArtKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (showingArt && original) HolidayMediaSetImage(button, original);
        return;
    }
    if (showingArt || current.size.width <= 0 || current.size.height <= 0) return;
    if (!objc_getAssociatedObject(button, &kMediaOriginalKey)) {
        [button addTarget:ApolloHolidayTapTarget.class
                      action:@selector(tapView:)
            forControlEvents:UIControlEventTouchUpInside];
    }
    objc_setAssociatedObject(button, &kMediaOriginalKey, current, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGSize canvas = current.size;
    // Apollo's dots fill its image's height. Grow it by the snowballs'
    // outline so each ball is a dot's size.
    if (icon == ApolloHolidayIconMore) canvas.height *= 7.4 / 6.6;
    UIImage *art = ApolloHolidayButtonImage(icon, canvas);
    objc_setAssociatedObject(art, &kMediaImageKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, &kMediaArtKey, art, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    HolidayMediaSetImage(button, art);
}

static void HolidayMediaPageApply(id page) {
    if (!sMediaPages) sMediaPages = [NSHashTable weakObjectsHashTable];
    [sMediaPages addObject:page];
    const char *votes[] = { "upvoteButton", "downvoteButton" };
    for (const char *name : votes) {
        id node = ApolloObjectIvar(page, name);
        if (!node || objc_getAssociatedObject(node, &kVoteCanvasKey)) continue;
        objc_setAssociatedObject(node, &kVoteCanvasKey, [NSValue valueWithCGSize:kMediaVoteCanvas],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // Already drawn at Apollo's size: draw it again.
        if (objc_getAssociatedObject(node, &kVoteArtKey)) {
            HolidayVoteRemove(node);
            HolidayVoteInstall(node);
        }
    }
    HolidayMediaButtonApply(ApolloObjectIvar(page, "commentsButton"), ApolloHolidayIconComments);
    HolidayMediaButtonApply(ApolloObjectIvar(page, "shareButton"), ApolloHolidayIconShare);
    HolidayMediaButtonApply(ApolloObjectIvar(page, "moreButton"), ApolloHolidayIconMore);
    HolidayMediaButtonApply(ApolloObjectIvar(page, "closeButton"), ApolloHolidayIconClose);
}

#pragma mark - Toggle

void ApolloHolidayButtonsSetEnabled(BOOL enabled) {
    if (sHolidayButtonsEnabled == enabled) return;
    sHolidayButtonsEnabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:UDKeyHolidayButtonsEnabled];
    for (id button in sVoteButtons.allObjects) HolidayVoteInstall(button);
    for (id bar in sQuickBars.allObjects) HolidayQuickBarApply(bar);
    for (id page in sMediaPages.allObjects) HolidayMediaPageApply(page);
    for (ASButtonNode *button in HolidayPlainButtons()) {
        NSNumber *points = objc_getAssociatedObject(button, &kPointsKey);
        NSNumber *comments = objc_getAssociatedObject(button, &kCommentsKey);
        if (points) HolidayPlainApply(button, points.boolValue ? ApolloHolidayIconDownvote : ApolloHolidayIconUpvote);
        else if (comments) HolidayPlainApply(button, (ApolloHolidayIcon)comments.integerValue);
    }
    HolidayButtonsLog(@"%@", enabled ? @"on" : @"off");
}

#pragma mark - Hooks

%hook ASDisplayNode
- (void)setBackgroundColor:(UIColor *)color {
    ApolloHolidayVoteArt *art = sHolidayButtonsEnabled ? objc_getAssociatedObject(self, &kSelectionArtKey) : nil;
    if (art) {
        // Preserve Apollo's clear state and any alpha used during transitions.
        art.originalFill = color;
        CGFloat alpha = color ? CGColorGetAlpha(color.CGColor) : 0;
        if (alpha > 0) color = HolidaySelectionColor(art.icon, alpha);
    }
    %orig(color);
}
%end

%hook ASImageNode
- (void)setImageModificationBlock:(id)block {
    // Every image node in the app passes here. Turning the setting off lets
    // go of every hold first, so there's none to look up while it's off.
    ApolloHolidayTintHold *hold = sHolidayButtonsEnabled ? objc_getAssociatedObject(self, &kTintHoldKey) : nil;
    if (!hold) {
        %orig;
        return;
    }
    // Apollo's tint for this state, kept for later. The art draws untinted.
    if (block) hold.block = block;
    %orig(nil);
}
%end

%hook ASButtonNode
- (void)setImage:(UIImage *)image forState:(NSUInteger)state {
    if (sPlainSetting || state != 0) {
        %orig;
        return;
    }
    ApolloHolidayIcon found;
    if (HolidayFoundIcon((ASButtonNode *)self, image, &found)) {
        // A score or a comment count: show the art for Apollo's latest image
        // (the bubble changes when there are new comments).
        objc_setAssociatedObject(self, &kPlainOriginalKey, image, OBJC_ASSOCIATION_RETAIN);
        HolidayPlainTrack(self);
        if (sHolidayButtonsEnabled) {
            objc_setAssociatedObject(self, &kPlainArtKey, @(found), OBJC_ASSOCIATION_RETAIN);
            HolidayHoldTint(((ASButtonNode *)self).imageNode);
            %orig(HolidayPlainImage((ASButtonNode *)self, found, image.size), state);
            return;
        }
        %orig;
        return;
    }
    if (objc_getAssociatedObject(self, &kPlainOriginalKey)) {
        // Apollo setting its image again: keep it for later, show ours.
        if (image) objc_setAssociatedObject(self, &kPlainOriginalKey, image, OBJC_ASSOCIATION_RETAIN);
        NSNumber *shown = objc_getAssociatedObject(self, &kPlainArtKey);
        if (shown && image) {
            %orig(HolidayPlainImage((ASButtonNode *)self, (ApolloHolidayIcon)shown.integerValue, image.size), state);
            return;
        }
    }
    %orig;
}

- (void)setAttributedTitle:(NSAttributedString *)title forState:(NSUInteger)state {
    %orig;
    NSNumber *points = objc_getAssociatedObject(self, &kPointsKey);
    if (!points || state != 0) return;
    BOOL down = HolidayTitleIsDownvote(title);
    if (down == points.boolValue) return;
    objc_setAssociatedObject(self, &kPointsKey, @(down), OBJC_ASSOCIATION_RETAIN);
    if (sHolidayButtonsEnabled && objc_getAssociatedObject(self, &kPlainArtKey)) {
        HolidayPlainApply((ASButtonNode *)self, down ? ApolloHolidayIconDownvote : ApolloHolidayIconUpvote);
    }
}
%end

%group HolidayVotes
%hook _TtC6Apollo19DualStateButtonNode
- (void)didLoad {
    %orig;
    HolidayVoteTrack(self);
    if (sHolidayButtonsEnabled) HolidayVoteInstall(self);
}

- (void)layout {
    %orig;
    if (objc_getAssociatedObject(self, &kVoteArtKey)) HolidayVoteFitIcon(self);
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    BOOL wasActive = HolidayVoteIsActive(self);
    %orig;
    if (!objc_getAssociatedObject(self, &kVoteArtKey)) return;
    __weak id weakSelf = self;
    // Apollo may settle the new vote after the touch; look once it has.
    dispatch_async(dispatch_get_main_queue(), ^{
        id button = weakSelf;
        if (!button) return;
        BOOL active = HolidayVoteIsActive(button);
        if (active != wasActive) HolidayVotePlay(button, active);
    });
}
%end
%end

#pragma mark - Swipe actions

// Apollo's SlideGestureBuilder shows a swipe's action in its gestureDisplayIcon
// while it handles the pan: "slide-<action>-hollow" until the swipe reaches
// the action, "-solid" once it does.
typedef struct {
    const char *name;
    ApolloHolidayIcon icon;
    BOOL undo;
} HolidaySwipeAction;

static const HolidaySwipeAction kSwipeActions[] = {
    { "upvote", ApolloHolidayIconUpvote, NO },     { "unupvote", ApolloHolidayIconUpvote, YES },
    { "downvote", ApolloHolidayIconDownvote, NO }, { "undownvote", ApolloHolidayIconDownvote, YES },
    { "save", ApolloHolidayIconSave, NO },         { "unsave", ApolloHolidayIconSave, YES },
    { "reply", ApolloHolidayIconReply, NO },       { "share", ApolloHolidayIconShare, NO },
};
#define kSwipeActionCount (sizeof(kSwipeActions) / sizeof(kSwipeActions[0]))

static char kSwipeArtKey;  // on an image of ours

// Apollo's slide images, [action][0 hollow, 1 solid]. Main thread only.
static UIImage *HolidaySwipeAsset(NSUInteger action, NSUInteger solid) {
    static UIImage *assets[kSwipeActionCount][2];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (NSUInteger i = 0; i < kSwipeActionCount; i++) {
            for (NSUInteger j = 0; j < 2; j++) {
                NSString *name = [NSString stringWithFormat:@"slide-%s-%@", kSwipeActions[i].name, j ? @"solid" : @"hollow"];
                assets[i][j] = [UIImage imageNamed:name];
            }
        }
    });
    return assets[action][solid];
}

static void HolidaySwipeApply(UIImageView *iconView) {
    UIImage *image = iconView.image;
    if (!image || objc_getAssociatedObject(image, &kSwipeArtKey)) return;
    for (NSUInteger i = 0; i < kSwipeActionCount; i++) {
        for (NSUInteger j = 0; j < 2; j++) {
            UIImage *asset = HolidaySwipeAsset(i, j);
            if (!asset || (image != asset && (!image.imageAsset || image.imageAsset != asset.imageAsset))) continue;
            UIImage *art = ApolloHolidaySwipeImage(kSwipeActions[i].icon, image.size, kSwipeActions[i].undo, j == 1);
            objc_setAssociatedObject(art, &kSwipeArtKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            iconView.image = art;
            return;
        }
    }
}

%group HolidaySwipes
%hook _TtC6Apollo19SlideGestureBuilder
- (void)slidingViewPannedWithGestureRecognizer:(UIPanGestureRecognizer *)gesture {
    %orig(gesture);
    if (!sHolidayButtonsEnabled) return;
    UIImageView *iconView = ApolloObjectIvar(self, "gestureDisplayIcon");
    if ([iconView isKindOfClass:UIImageView.class]) HolidaySwipeApply(iconView);
}
%end
%end

%group HolidayQuickBar
%hook _TtC6Apollo20CommentsQuickBarNode
- (void)didLoad {
    %orig;
    HolidayQuickBarApply(self);
}

- (void)layoutDidFinish {
    %orig;
    HolidayQuickBarApply(self);
}
%end
%end

%group HolidayMediaViewer
%hook _TtC6Apollo23MediaPageViewController
- (void)viewDidLoad {
    %orig;
    HolidayMediaPageApply(self);
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    HolidayMediaPageApply(self);
}
%end
%end

%ctor {
    Class vote = ApolloClassDualStateButtonNode;
    Class bar = objc_getClass("_TtC6Apollo20CommentsQuickBarNode");
    Class swipes = objc_getClass("_TtC6Apollo19SlideGestureBuilder");
    if (vote) {
        sTypeOffset = ApolloIvarOffset(vote, "type");
        sActiveOffset = ApolloIvarOffset(vote, "isActive");
    }
    %init;
    if (vote && sTypeOffset >= 0 && sActiveOffset >= 0) %init(HolidayVotes);
    if (bar) %init(HolidayQuickBar);
    if (swipes) %init(HolidaySwipes);
    if (ApolloClassMediaPageViewController) %init(HolidayMediaViewer);
    HolidayButtonsLog(@"hooks installed: votes=%d quickBar=%d swipes=%d mediaViewer=%d",
                      vote && sTypeOffset >= 0 && sActiveOffset >= 0, bar != Nil, swipes != Nil,
                      ApolloClassMediaPageViewController != Nil);
}
