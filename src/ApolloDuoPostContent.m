#import "ApolloDuoPostContent.h"
#import "ApolloDevvitPosts.h"
#import "ApolloFeedMediaMenu.h"
#import "ApolloFrameRate.h"
#import "ApolloGalleryFeed.h"
#import "ApolloGalleryImageLoader.h"
#import "ApolloGalleryImageViewer.h"
#import "ApolloGallerySource.h"
#import "ApolloHolidayEffects.h"
#import "ApolloSpelling.h"
#import "ApolloState.h"
#import "ApolloThemeRuntime.h"
#import "UserDefaultConstants.h"
#import "settings/ApolloSettingsRouter.h"
#import "ApolloCommon.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloClasses.h"
#import <SafariServices/SafariServices.h>
#import <objc/message.h>
#import <objc/runtime.h>

typedef NS_ENUM(NSInteger, ApolloDuoPostContentKind) {
    ApolloDuoPostContentKindNone = 0,
    ApolloDuoPostContentKindMedia,
    ApolloDuoPostContentKindWeb,
    ApolloDuoPostContentKindText,
    ApolloDuoPostContentKindCrosspost,
};

// On an RDKLink: its ApolloDuoPostContentKind, worked out once.
static char kApolloDuoPostContentKindKey;
// A hold menu's ApolloFeedMediaMenu session, on the menu.
static char kApolloDuoPostContentMenuSessionKey;

static id ApolloDuoPostObject(id link, SEL selector) {
    return [link respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(link, selector) : nil;
}

// RDKLink's isSelfPost; its selfPost property reads NO on text posts.
static BOOL ApolloDuoPostIsSelf(id link) {
    SEL selector = [link respondsToSelector:@selector(isSelfPost)] ? @selector(isSelfPost) : @selector(selfPost);
    return [link respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(link, selector);
}

// The post's fullname: a post reloaded with its comments is a new RDKLink.
static NSString *ApolloDuoPostKey(id link) {
    NSString *name = ApolloDuoPostObject(link, @selector(fullName));
    return [name isKindOfClass:NSString.class] && name.length ? name : nil;
}

// A page for the column: an http(s) address off Reddit's own hosts. Reddit's
// posts, galleries and media open in Apollo, never in a browser.
static NSURL *ApolloDuoPostWebURL(id link) {
    if (!link || ApolloDuoPostIsSelf(link)) return nil;
    NSURL *url = ApolloDuoPostObject(link, @selector(URL));
    if (![url isKindOfClass:NSURL.class]) return nil;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return nil;
    NSString *host = url.host.lowercaseString;
    if (!host.length || [host isEqualToString:@"reddit.com"] || [host hasSuffix:@".reddit.com"]
        || [host isEqualToString:@"redd.it"] || [host hasSuffix:@".redd.it"]) return nil;
    return url;
}

// The post's media as Gallery View items, from the JSON Apollo parsed it from:
// one item for an image, video or GIF, one per picture for a gallery. A text
// post's pictures stay in its text, and a media post's text in the header.
static ApolloGalleryFeed *ApolloDuoPostMediaFeed(id link) {
    NSDictionary *post = link ? ApolloGallerySourcePostForLink(link) : nil;
    if (!post) return nil;
    NSString *subreddit = ApolloDuoPostObject(link, @selector(subreddit));
    ApolloGalleryFeed *feed = [[ApolloGalleryFeed alloc]
        initWithSubreddit:[subreddit isKindOfClass:NSString.class] ? subreddit : @""];
    // No cursor: the feed is complete as seeded and never loads a page.
    BOOL seeded = [feed seedFromListing:@{@"children": @[@{@"kind": @"t3", @"data": post}], @"after": NSNull.null}];
    return seeded && feed.items.count ? feed : nil;
}

// A text post with words to read. A poll's text ends with a "[View Poll](…)"
// link Apollo leaves out when it draws the poll itself, and a post can carry
// only a zero-width space (&#x200B;), which draws as nothing.
static BOOL ApolloDuoPostHasText(id link) {
    if (!ApolloDuoPostIsSelf(link)) return NO;
    NSString *text = ApolloDuoPostObject(link, @selector(selfText));
    if (![text isKindOfClass:NSString.class]) return NO;
    static NSCharacterSet *blank;
    static NSRegularExpression *pollLink;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *set = [NSCharacterSet.whitespaceAndNewlineCharacterSet mutableCopy];
        [set addCharactersInString:@"\u200B\u200C\u200D\u2060\uFEFF"];
        blank = [set copy];
        pollLink = [NSRegularExpression regularExpressionWithPattern:@"\\[View Poll\\]\\([^)]*\\)" options:0 error:NULL];
    });
    NSMutableString *visible = [text mutableCopy];
    [visible replaceOccurrencesOfString:@"&#x200B;" withString:@"" options:NSCaseInsensitiveSearch
                                  range:NSMakeRange(0, visible.length)];
    if (ApolloPollsFeatureEnabled())
        [pollLink replaceMatchesInString:visible options:0 range:NSMakeRange(0, visible.length) withTemplate:@""];
    return [visible stringByTrimmingCharactersInSet:blank].length > 0;
}

static BOOL ApolloDuoPostHasPoll(id link) {
    return ApolloDuoPostObject(link, @selector(poll)) != nil;
}

// A crosspost, or a link post to another Reddit post or comment: Apollo
// draws a card of the post it shares, which opens it in the app.
static BOOL ApolloDuoPostIsCrosspost(id link) {
    if (ApolloDuoPostObject(link, @selector(crosspostParent))) return YES;
    if (!link || ApolloDuoPostIsSelf(link)) return NO;
    NSURL *url = ApolloDuoPostObject(link, @selector(URL));
    if (![url isKindOfClass:NSURL.class]) return NO;
    NSString *host = url.host.lowercaseString;
    // redd.it's own subdomains (i., v., preview.) serve media.
    if ([host isEqualToString:@"redd.it"]) return url.path.length > 1;
    BOOL reddit = [host isEqualToString:@"reddit.com"] || [host hasSuffix:@".reddit.com"];
    return reddit && [url.path rangeOfString:@"/comments/"].location != NSNotFound;
}

// An interactive post (Reddit's Developer Platform), whether or not Live
// Interactive Posts is on: its text is Reddit's fallback for old Reddit,
// linking the post itself.
static BOOL ApolloDuoPostIsInteractive(id link) {
    if (!ApolloDuoPostIsSelf(link)) return NO;
    NSString *text = ApolloDuoPostObject(link, @selector(selfText));
    NSString *name = ApolloDuoPostKey(link);
    if (![text isKindOfClass:NSString.class] || !name) return NO;
    return ApolloDevvitSelfTextIsInteractiveForPostID(text, [name hasPrefix:@"t3_"] ? [name substringFromIndex:3] : name);
}

static ApolloDuoPostContentKind ApolloDuoPostContentKindForLink(id link, ApolloGalleryFeed **feedOut) {
    if (!link) return ApolloDuoPostContentKindNone;
    NSNumber *cached = objc_getAssociatedObject(link, &kApolloDuoPostContentKindKey);
    if (cached && !feedOut) return (ApolloDuoPostContentKind)cached.integerValue;
    ApolloGalleryFeed *feed = ApolloDuoPostMediaFeed(link);
    // A crosspost shows the card of the post it shares, even of a link.
    ApolloDuoPostContentKind kind = feed ? ApolloDuoPostContentKindMedia
        : ApolloDuoPostIsCrosspost(link) ? ApolloDuoPostContentKindCrosspost
        : ApolloDuoPostWebURL(link) ? ApolloDuoPostContentKindWeb
        : ApolloDuoPostHasText(link) || ApolloDuoPostHasPoll(link) ? ApolloDuoPostContentKindText
        : ApolloDuoPostContentKindNone;
    // A post opened from a link has its JSON only once its comments load, so
    // nothing to show isn't final until then.
    if (!cached) ApolloLog(@"[DuoPostContent] post kind %ld (self %d, text %d, poll %d)", (long)kind,
                           ApolloDuoPostIsSelf(link), ApolloDuoPostHasText(link), ApolloDuoPostHasPoll(link));
    if (kind != ApolloDuoPostContentKindNone || ApolloGallerySourcePostForLink(link))
        objc_setAssociatedObject(link, &kApolloDuoPostContentKindKey, @(kind), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (feedOut) *feedOut = feed;
    return kind;
}

// The column's media as the feed menu's items, or nil when one of them has no
// file to save yet (a hosted video still to resolve).
static NSArray<ApolloSaveAllMediaItem *> *ApolloDuoPostSaveItems(NSArray<ApolloGalleryItem *> *items) {
    NSMutableArray<ApolloSaveAllMediaItem *> *saves = [NSMutableArray arrayWithCapacity:items.count];
    for (ApolloGalleryItem *item in items) {
        BOOL video = item.kind == ApolloGalleryMediaKindVideo;
        NSURL *url = video ? (item.videoDownloadURL ?: item.videoURL) : item.imageURL;
        if (!url || (video && item.needsHostedVideoResolution)) return nil;
        // An animation served only as MP4 saves as a video.
        if (!video && [url.pathExtension.lowercaseString isEqualToString:@"mp4"]) video = YES;
        [saves addObject:[[ApolloSaveAllMediaItem alloc] initWithURL:url isVideo:video]];
    }
    return saves.count ? saves : nil;
}

// The column's videos follow Settings > Media > Unmute Videos in Comments:
// Always plays them with sound, Remember keeps the last choice made in a
// column, and Default starts them muted.
static NSString *const kApolloDuoPostContentMutedKey = @"ApolloDuoPostContentVideosMuted";

static BOOL ApolloDuoPostContentStartsMuted(void) {
    if (sUnmuteCommentsVideos == 2) return NO;
    if (sUnmuteCommentsVideos != 1) return YES;
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:kApolloDuoPostContentMutedKey];
    return stored ? [stored boolValue] : YES;
}

@interface NSObject (ApolloDuoPostTexture)
// ASDisplayNode's: a node whose view the block makes.
- (instancetype)initWithViewBlock:(UIView *(^)(void))viewBlock;
@end

@interface ApolloDuoPostContentViewController () <SFSafariViewControllerDelegate, UIGestureRecognizerDelegate>
@property(nonatomic, strong) UIPanGestureRecognizer *edgePan;
@property(nonatomic, weak, readwrite) id link;
@property(nonatomic, readwrite) BOOL showsMedia;
@property(nonatomic, strong) ApolloGalleryFeed *feed;
@property(nonatomic, strong) ApolloGalleryImageViewer *viewer;
@property(nonatomic, strong) UIView *cover;
@property(nonatomic, strong) ApolloGalleryImageRequest *coverRequest;
@property(nonatomic, strong) NSURL *pageURL;
@property(nonatomic, strong) SFSafariViewController *safari;
// A text or interactive post's body, a poll, or a crosspost's card,
// borrowed from the comments header.
@property(nonatomic, readwrite) BOOL showsBody;
@property(nonatomic, strong) id bodyScrollNode;
@property(nonatomic, copy) NSString *postKey;
// An interactive post: with Live Interactive Posts off, the column offers the
// setting in place of Reddit's fallback text.
@property(nonatomic) BOOL interactive;
@property(nonatomic, strong) UIView *interactivePrompt;
// The comments header that last handed its body over, to rebuild it once
// Live Interactive Posts turns on.
@property(nonatomic, weak) id bodyHeader;
@property(nonatomic, strong) id settingsObserver;
// The column's copy of the post's title (an ASTextNode), and what the last
// one was drawn from, so a header laying out again redraws it only on a change.
@property(nonatomic, strong) id titleCopyNode;
@property(nonatomic, copy) NSArray *titleCopySource;
@property(nonatomic) NSInteger titleCopyRetries;
// Tap to Load: the post's headline and preview until a tap loads the page.
@property(nonatomic, strong) UIView *linkPreview;
@property(nonatomic, strong) ApolloGalleryImageRequest *linkPreviewRequest;
@property(nonatomic, strong) UIView *edge;
// The feed card's video: its player and item (to hand the place back only to
// the same clip) and where it was when the post opened.
@property(nonatomic, weak) AVPlayer *feedPlayer;
@property(nonatomic, weak) AVPlayerItem *feedPlayerItem;
@property(nonatomic) CMTime feedPlaybackTime;
- (void)adoptPieces:(NSArray *)pieces header:(id)header;
- (void)releaseBody;
@end

@implementation ApolloDuoPostContentViewController

+ (BOOL)hasContentForLink:(id)link {
    return ApolloDuoPostContentKindForLink(link, NULL) != ApolloDuoPostContentKindNone;
}

+ (instancetype)contentForLink:(id)link {
    ApolloGalleryFeed *feed = nil;
    ApolloDuoPostContentKind kind = ApolloDuoPostContentKindForLink(link, &feed);
    if (kind == ApolloDuoPostContentKindNone) return nil;
    if (kind == ApolloDuoPostContentKindMedia && !feed) feed = ApolloDuoPostMediaFeed(link);
    ApolloDuoPostContentViewController *content = [[self alloc] initWithNibName:nil bundle:nil];
    content.link = link;
    content.postKey = ApolloDuoPostKey(link);
    content.feed = kind == ApolloDuoPostContentKindMedia ? feed : nil;
    content.showsMedia = content.feed != nil;
    content.pageURL = content.feed ? nil : ApolloDuoPostWebURL(link);
    content.showsBody = !content.feed && !content.pageURL
        && (kind == ApolloDuoPostContentKindText || kind == ApolloDuoPostContentKindCrosspost);
    content.interactive = content.showsBody && kind == ApolloDuoPostContentKindText && ApolloDuoPostIsInteractive(link);
    if (!content.feed && !content.pageURL && !content.showsBody) return nil;
    return content;
}

// A copy of the post's title leads a text post's, poll's or crosspost's card.
- (BOOL)showsTitle {
    return self.showsBody && !self.interactive;
}

- (void)dealloc {
    [_coverRequest cancel];
    [_linkPreviewRequest cancel];
    if (_settingsObserver) [NSNotificationCenter.defaultCenter removeObserver:_settingsObserver];
    [self releaseBody];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.clipsToBounds = YES;
    if (self.showsMedia) {
        self.view.backgroundColor = UIColor.blackColor;
        ApolloGalleryItem *first = self.feed.items.firstObject;
        // Apollo blurs NSFW (per the account and Tag Filters) and spoiler media
        // until it is tapped; the column does the same before playing anything.
        if (first.shouldBlurThumbnail) [self installCover:first];
        else [self embedViewer];
    } else if (self.showsBody) {
        self.view.backgroundColor = ApolloThemePageBackgroundColor() ?: UIColor.systemGroupedBackgroundColor;
        [self updateInteractivePrompt];
        if (self.interactive) {
            __weak ApolloDuoPostContentViewController *weakSelf = self;
            self.settingsObserver = [NSNotificationCenter.defaultCenter
                addObserverForName:ApolloDevvitFeedOwnershipChangedNotification object:nil queue:NSOperationQueue.mainQueue
                        usingBlock:^(__unused NSNotification *note) { [weakSelf updateInteractivePrompt]; }];
        }
    } else {
        self.view.backgroundColor = ApolloThemePageBackgroundColor() ?: UIColor.systemBackgroundColor;
        if (sDuoPostLinksLoadAutomatically) [self installSafari];
        else [self installLinkPreview];
    }
    // Back from the leading edge, as on the page this column covers. The
    // pager's and the page's own drags wait for it to fail there.
    self.edgePan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(edgePanned:)];
    self.edgePan.maximumNumberOfTouches = 1;
    self.edgePan.delegate = self;
    [self.view addGestureRecognizer:self.edgePan];
    self.edge = [UIView new];
    self.edge.userInteractionEnabled = NO;
    self.edge.backgroundColor = ApolloThemeSeparatorColor() ?: UIColor.separatorColor;
    [self.view addSubview:self.edge];
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self applyMargins];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    // The header redraws its title in place for light or dark, without
    // offering its body again.
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection])
        [self updateTitleCopyFromHeader:self.bodyHeader];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGFloat hairline = 1 / (self.view.window.screen.scale ?: UIScreen.mainScreen.scale);
    self.edge.frame = CGRectMake(CGRectGetMaxX(bounds) - hairline, 0, hairline, bounds.size.height);
    [self.view bringSubviewToFront:self.edge];
}

#pragma mark Media

- (void)embedViewer {
    if (self.viewer || !self.feed) return;
    ApolloGalleryImageViewer *viewer = [[ApolloGalleryImageViewer alloc] initWithFeed:self.feed
                                                                      initialIndex:self.startIndex];
    viewer.embedded = YES;
    // What the feed card already shows: its pictures until the full-size ones
    // land, and its video from where it was.
    [self.feedImages enumerateKeysAndObjectsUsingBlock:^(NSNumber *index, UIImage *image, __unused BOOL *stop) {
        [viewer setPlaceholderImage:image forItemAtIndex:index.integerValue];
    }];
    AVPlayer *feedPlayer = self.feedPlayer;
    if (feedPlayer && feedPlayer.currentItem == self.feedPlayerItem) {
        viewer.initialPlaybackTime = CMTIME_IS_VALID(feedPlayer.currentTime) ? feedPlayer.currentTime : self.feedPlaybackTime;
    } else if (CMTIME_IS_VALID(self.feedPlaybackTime)) {
        viewer.initialPlaybackTime = self.feedPlaybackTime;
    }
    viewer.embeddedVideosMuted = @(ApolloDuoPostContentStartsMuted());
    viewer.embeddedMuteChanged = ^(BOOL muted) {
        if (sUnmuteCommentsVideos == 1) [NSUserDefaults.standardUserDefaults setBool:muted forKey:kApolloDuoPostContentMutedKey];
    };
    // Holding the media, or its Share button, opens the feed's menu for it.
    __weak ApolloDuoPostContentViewController *weakSelf = self;
    viewer.embeddedMenu = ^UIMenu *(NSInteger index, UIView *sourceView) {
        ApolloDuoPostContentViewController *content = weakSelf;
        NSArray<ApolloSaveAllMediaItem *> *items = ApolloDuoPostSaveItems(content.feed.items);
        if (!content || index < 0 || (!content.link && !items)) return nil;
        // Its sheets come up from the viewer the menu opened in: the column's,
        // or the one it opened full screen.
        UIViewController *presenter = content;
        for (UIResponder *responder = sourceView; responder; responder = responder.nextResponder) {
            if ([responder isKindOfClass:UIViewController.class]) {
                presenter = (UIViewController *)responder;
                break;
            }
        }
        id session = ApolloFeedMediaMenuSession(content.link, (NSUInteger)index, content.feed.items.count > 1,
                                                presenter, sourceView, items);
        UIMenu *menu = ApolloFeedMediaMenuForSession(session);
        // Each menu ends its own session: the next hold can ask for a menu
        // while this one is still closing.
        if (menu) objc_setAssociatedObject(menu, &kApolloDuoPostContentMenuSessionKey, session, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return menu;
    };
    viewer.embeddedMenuDidEnd = ^(UIMenu *menu) {
        ApolloFeedMediaMenuSessionDidEnd(objc_getAssociatedObject(menu, &kApolloDuoPostContentMenuSessionKey));
    };
    [self addChildViewController:viewer];
    viewer.view.frame = self.view.bounds;
    viewer.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view insertSubview:viewer.view atIndex:0];
    [viewer didMoveToParentViewController:self];
    self.viewer = viewer;
    ApolloLog(@"[DuoPostContent] showing %lu media item(s)", (unsigned long)self.feed.items.count);
}

- (void)installCover:(ApolloGalleryItem *)item {
    UIView *cover = [[UIView alloc] initWithFrame:self.view.bounds];
    cover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    cover.backgroundColor = UIColor.blackColor;
    UIImageView *thumbnail = [[UIImageView alloc] initWithFrame:cover.bounds];
    thumbnail.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    thumbnail.contentMode = UIViewContentModeScaleAspectFill;
    thumbnail.clipsToBounds = YES;
    [cover addSubview:thumbnail];
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark]];
    blur.frame = cover.bounds;
    blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [cover addSubview:blur];
    UILabel *title = [UILabel new];
    title.text = item.isSpoiler ? @"Spoiler" : @"NSFW";
    title.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
    UILabel *detail = [UILabel new];
    detail.text = @"Tap to Show";
    detail.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    for (UILabel *label in @[title, detail]) {
        label.textColor = UIColor.whiteColor;
        label.textAlignment = NSTextAlignmentCenter;
    }
    detail.textColor = [UIColor colorWithWhite:1 alpha:0.7];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, detail]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 4;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [cover addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerXAnchor constraintEqualToAnchor:cover.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:cover.centerYAnchor],
    ]];
    cover.isAccessibilityElement = YES;
    cover.accessibilityLabel = [NSString stringWithFormat:@"%@, hidden", title.text];
    cover.accessibilityTraits = UIAccessibilityTraitButton;
    cover.accessibilityHint = @"Shows the media";
    [cover addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(reveal)]];
    [self.view addSubview:cover];
    self.cover = cover;
    if (item.thumbnailURL) {
        self.coverRequest = [ApolloGalleryImageLoader.sharedLoader loadThumbnailAtURL:item.thumbnailURL completion:^(UIImage *image) {
            thumbnail.image = image;
        }];
    }
}

- (void)reveal {
    UIView *cover = self.cover;
    self.cover = nil;
    [self embedViewer];
    [self.view bringSubviewToFront:cover];
    [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.2 animations:^{
        cover.alpha = 0;
    } completion:^(__unused BOOL finished) {
        [cover removeFromSuperview];
    }];
}

#pragma mark Body

// The post's body moves here from the comments header, as Apollo built it:
// its text (Apollo's own markdown node, so the fonts, text size, spoilers,
// tables, inline pictures and link taps are the post's), its poll, or the card
// of the post a crosspost or a link to Reddit shares, on a card under a copy
// of the post's title; or an interactive post's live widget, edge to edge.
// The header leaves them out of its layout meanwhile (ApolloMediaHinge) and
// offers them here each time it lays out; Texture moves them back into the
// header once the header includes them again. A body that fits the column
// sits in its middle; a longer one starts level with the comments header
// beside it.

typedef struct { CGSize min; CGSize max; } ApolloDuoPostSizeRange;

// The column's copy of the post's title, above the pieces. Set on the main
// thread and read by the layout, so atomic.
static char kApolloDuoPostBodyTitleKey;

static UIColor *ApolloDuoPostCardColor(void) {
    return ApolloThemeCardBackgroundColor() ?: UIColor.secondarySystemGroupedBackgroundColor;
}

// Once the column has laid out, the holly goes on the title copy's flairs.
static void ApolloDuoPostBodyLayoutDidFinish(id self, SEL _cmd) {
    struct objc_super base = { self, class_getSuperclass(object_getClass(self)) };
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&base, _cmd);
    ApolloHolidayHollyHangOnText(objc_getAssociatedObject(self, &kApolloDuoPostBodyTitleKey));
}

// An ASScrollNode with a `link` ivar: the inline-picture code finds a body's
// post by walking up its supernodes for one, as it does in the header.
static Class ApolloDuoPostBodyScrollNodeClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class base = objc_getClass("ASScrollNode");
        if (!base) return;
        Class made = objc_allocateClassPair(base, "ApolloDuoPostBodyScrollNode", 0);
        if (!made) { cls = objc_getClass("ApolloDuoPostBodyScrollNode"); return; }
        class_addIvar(made, "link", sizeof(id), (uint8_t)log2(sizeof(id)), "@");
        class_addMethod(made, @selector(layoutDidFinish), (IMP)ApolloDuoPostBodyLayoutDidFinish, "v@:");
        objc_registerClassPair(made);
        cls = made;
    });
    return cls;
}

static char kApolloDuoPostBodyLinkKey;
// On the scroll node, for its layout, which may run off the main thread: the
// pieces it shows (an NSArray), the card behind them, and the home
// indicator's space below them.
static char kApolloDuoPostBodyPiecesKey;
static char kApolloDuoPostBodyCardKey;
static char kApolloDuoPostBodyBottomKey;

// Apollo's own pieces go on the card; the live widget is the one that isn't.
static BOOL ApolloDuoPostPiecesAreWidget(NSArray *pieces) {
    if (pieces.count != 1) return NO;
    id piece = pieces.firstObject;
    return !(ApolloClassMarkdownNode && [piece isKindOfClass:ApolloClassMarkdownNode])
        && !(ApolloClassPollNode && [piece isKindOfClass:ApolloClassPollNode])
        && !(ApolloClassCrosspostNode && [piece isKindOfClass:ApolloClassCrosspostNode])
        && !(ApolloClassLinkButtonNode && [piece isKindOfClass:ApolloClassLinkButtonNode]);
}

static id ApolloDuoPostInsetSpec(UIEdgeInsets insets, id child) {
    return ((id (*)(id, SEL, UIEdgeInsets, id))objc_msgSend)(ApolloClassASInsetLayoutSpec,
        @selector(insetLayoutSpecWithInsets:child:), insets, child);
}

// A vertical stack whose children take its width. Texture's enums: direction
// vertical 0, justify start 0 or center 1, align items stretch 3.
static id ApolloDuoPostColumnSpec(NSArray *children, CGFloat spacing, BOOL centered) {
    id stack = [ApolloClassASStackLayoutSpec new];
    ((void (*)(id, SEL, NSUInteger))objc_msgSend)(stack, @selector(setDirection:), 0);
    ((void (*)(id, SEL, NSUInteger))objc_msgSend)(stack, @selector(setJustifyContent:), centered ? 1 : 0);
    ((void (*)(id, SEL, NSUInteger))objc_msgSend)(stack, @selector(setAlignItems:), 3);
    ((void (*)(id, SEL, CGFloat))objc_msgSend)(stack, @selector(setSpacing:), spacing);
    ((void (*)(id, SEL, id))objc_msgSend)(stack, @selector(setChildren:), children);
    return stack;
}

// Bodies the comments headers have left out, by post, until they take them
// back: a column that loads after its header laid out finds its body here.
// Each entry holds the header (weak) and its pieces (weak).
static NSMutableDictionary<NSString *, NSPointerArray *> *sApolloDuoPostOfferedBodies;
static NSHashTable<ApolloDuoPostContentViewController *> *sApolloDuoPostBodyColumns;

void ApolloDuoPostContentDrawNewNode(id node) {
    if (!node || !sApolloDuoPostBodyColumns.count) return;
    Class scrollClass = ApolloDuoPostBodyScrollNodeClass();
    id ancestor = node;
    for (int depth = 0; ancestor && depth < 8; depth++) {
        ancestor = ((id (*)(id, SEL))objc_msgSend)(ancestor, @selector(supernode));
        if (scrollClass && [ancestor isKindOfClass:scrollClass]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(node, @selector(recursivelyEnsureDisplaySynchronously:), YES);
            return;
        }
    }
}

- (void)installBody {
    Class scrollClass = ApolloDuoPostBodyScrollNodeClass();
    if (!scrollClass || !ApolloClassASInsetLayoutSpec || !ApolloClassASStackLayoutSpec || !ApolloClassASBackgroundLayoutSpec
        || !ApolloClassASDisplayNode) {
        ApolloLog(@"[DuoPostContent] missing Texture classes; the body stays in the post");
        return;
    }
    id scroll = [scrollClass new];
    id link = self.link;
    // The runtime ivar doesn't retain; the associated object keeps the post.
    objc_setAssociatedObject(scroll, &kApolloDuoPostBodyLinkKey, link, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    Ivar linkIvar = class_getInstanceVariable(scrollClass, "link");
    if (linkIvar) object_setIvar(scroll, linkIvar, link);
    // The card is a plain view, so its color follows light and dark itself.
    UIColor *cardColor = ApolloDuoPostCardColor();
    id card = [[ApolloClassASDisplayNode alloc] initWithViewBlock:^UIView *{
        UIView *view = [UIView new];
        view.backgroundColor = cardColor;
        view.layer.cornerRadius = 20;
        view.layer.cornerCurve = kCACornerCurveContinuous;
        return view;
    }];
    objc_setAssociatedObject(scroll, &kApolloDuoPostBodyCardKey, card, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(scroll, @selector(setAutomaticallyManagesSubnodes:), YES);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(scroll, @selector(setAutomaticallyManagesContentSize:), YES);
    ((void (*)(id, SEL, NSUInteger))objc_msgSend)(scroll, @selector(setScrollableDirections:),
                                                  UISwipeGestureRecognizerDirectionUp | UISwipeGestureRecognizerDirectionDown);
    // The scroll node lays its content out at least as tall as itself, so a
    // centered stack fills the column between the margins: a body that fits
    // sits in the middle, and a longer one starts at the top.
    id (^spec)(id, ApolloDuoPostSizeRange) = ^id(id node, __unused ApolloDuoPostSizeRange range) {
        NSArray *pieces = objc_getAssociatedObject(node, &kApolloDuoPostBodyPiecesKey);
        if (!pieces.count) return [ApolloClassASStackLayoutSpec new];
        CGFloat bottom = [objc_getAssociatedObject(node, &kApolloDuoPostBodyBottomKey) doubleValue];
        id backing = objc_getAssociatedObject(node, &kApolloDuoPostBodyCardKey);
        BOOL widget = ApolloDuoPostPiecesAreWidget(pieces);
        id title = widget ? nil : objc_getAssociatedObject(node, &kApolloDuoPostBodyTitleKey);
        NSArray *children = title ? [@[title] arrayByAddingObjectsFromArray:pieces] : pieces;
        id content = pieces.firstObject;
        if (!widget) {
            id inner = ApolloDuoPostInsetSpec(UIEdgeInsetsMake(20, 20, 20, 20), ApolloDuoPostColumnSpec(children, 16, NO));
            if (backing) {
                inner = ((id (*)(id, SEL, id, id))objc_msgSend)(ApolloClassASBackgroundLayoutSpec,
                    @selector(backgroundLayoutSpecWithChild:background:), inner, backing);
            }
            content = ApolloDuoPostInsetSpec(UIEdgeInsetsMake(0, 16, 0, 16), inner);
        }
        // Even margins; the bottom one also keeps clear of the home indicator.
        CGFloat edge = bottom + 16;
        return ApolloDuoPostInsetSpec(UIEdgeInsetsMake(edge, 0, edge, 0), ApolloDuoPostColumnSpec(@[content], 0, YES));
    };
    ((void (*)(id, SEL, id))objc_msgSend)(scroll, @selector(setLayoutSpecBlock:), spec);
    UIView *view = ((UIView *(*)(id, SEL))objc_msgSend)(scroll, @selector(view));
    view.frame = self.view.bounds;
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    view.backgroundColor = UIColor.clearColor;
    if ([view isKindOfClass:UIScrollView.class]) {
        UIScrollView *scrollView = (UIScrollView *)view;
        scrollView.alwaysBounceVertical = YES;
        // The layout keeps the floating buttons' and home indicator's space.
        scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    }
    [self.view insertSubview:view atIndex:0];
    self.bodyScrollNode = scroll;
    [self applyMargins];
    if (!sApolloDuoPostBodyColumns) sApolloDuoPostBodyColumns = [NSHashTable weakObjectsHashTable];
    [sApolloDuoPostBodyColumns addObject:self];
    // The header may have handed its body over before this column loaded.
    NSPointerArray *offered = self.postKey ? sApolloDuoPostOfferedBodies[self.postKey] : nil;
    NSArray *offeredObjects = offered.allObjects;
    if (offered.count && [offered pointerAtIndex:0] && offeredObjects.count > 1)
        [self adoptPieces:[offeredObjects subarrayWithRange:NSMakeRange(1, offeredObjects.count - 1)] header:offeredObjects.firstObject];
    else ApolloLog(@"[DuoPostContent] waiting for the post's body");
}

- (void)removeBody {
    id scroll = self.bodyScrollNode;
    if (!scroll) return;
    [self releaseBody];
    [((UIView *(*)(id, SEL))objc_msgSend)(scroll, @selector(view)) removeFromSuperview];
    self.bodyScrollNode = nil;
    self.titleCopyNode = nil;
    self.titleCopySource = nil;
    [sApolloDuoPostBodyColumns removeObject:self];
}

// The space kept below (the home indicator) and the same above, for the
// body's layout and the cards'.
- (void)applyMargins {
    CGFloat bottom = self.viewIfLoaded.safeAreaInsets.bottom;
    UIEdgeInsets margins = UIEdgeInsetsMake(bottom + 16, 16, bottom + 16, 16);
    self.linkPreview.layoutMargins = margins;
    self.interactivePrompt.layoutMargins = margins;
    id scroll = self.bodyScrollNode;
    if (!scroll) return;
    NSNumber *oldBottom = objc_getAssociatedObject(scroll, &kApolloDuoPostBodyBottomKey);
    if (oldBottom && oldBottom.doubleValue == bottom) return;
    objc_setAssociatedObject(scroll, &kApolloDuoPostBodyBottomKey, @(bottom), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIView *view = ((UIView *(*)(id, SEL))objc_msgSend)(scroll, @selector(view));
    if ([view isKindOfClass:UIScrollView.class])
        ((UIScrollView *)view).verticalScrollIndicatorInsets = UIEdgeInsetsMake(bottom + 16, 0, bottom, 0);
    ((void (*)(id, SEL))objc_msgSend)(scroll, @selector(setNeedsLayout));
}

- (void)adoptPieces:(NSArray *)pieces header:(id)header {
    id scroll = self.bodyScrollNode;
    if (!scroll || !pieces.count) return;
    if (header) self.bodyHeader = header;
    [self updateTitleCopyFromHeader:header];
    NSArray *current = objc_getAssociatedObject(scroll, &kApolloDuoPostBodyPiecesKey);
    BOOL changed = ![current isEqualToArray:pieces];
    if (changed) {
        objc_setAssociatedObject(scroll, &kApolloDuoPostBodyPiecesKey, [pieces copy], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloLog(@"[DuoPostContent] showing the post's %@ (%lu pieces)",
                  ApolloDuoPostPiecesAreWidget(pieces) ? @"interactive widget" : @"body", (unsigned long)pieces.count);
    }
    // Also for the same pieces: a widget's height is set on it while the
    // header lays out, which re-measures nothing here by itself.
    ((void (*)(id, SEL))objc_msgSend)(scroll, @selector(setNeedsLayout));
    if (!changed) return;
    // Back from the header (after the app or the post was away), a piece
    // comes with its drawing cleared and the header's off-screen state: once
    // it has joined the column, give it the column's state and draw it again.
    __weak ApolloDuoPostContentViewController *weakSelf = self;
    NSArray *adopted = [pieces copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloDuoPostContentViewController *column = weakSelf;
        id liveScroll = column.bodyScrollNode;
        NSArray *shown = liveScroll ? objc_getAssociatedObject(liveScroll, &kApolloDuoPostBodyPiecesKey) : nil;
        if (![shown isEqualToArray:adopted]) return;
        ((void (*)(id, SEL))objc_msgSend)(liveScroll, @selector(layoutIfNeeded));
        NSUInteger state = ((NSUInteger (*)(id, SEL))objc_msgSend)(liveScroll, @selector(interfaceState));
        for (id piece in adopted) {
            if (((id (*)(id, SEL))objc_msgSend)(piece, @selector(supernode)) != liveScroll) {
                ApolloLog(@"[DuoPostContent] a piece of the body didn't join the column");
                continue;
            }
            ((void (*)(id, SEL, NSUInteger))objc_msgSend)(piece, @selector(recursivelySetInterfaceState:), state);
            ((void (*)(id, SEL, BOOL))objc_msgSend)(piece, @selector(recursivelyEnsureDisplaySynchronously:), YES);
        }
    });
}

// The header's title, with its flair and NSFW or spoiler tags after it as
// Apollo draws them: on the title's last line when they fit there, else on a
// line of their own, as text wraps around an inline picture. The tags are
// pictures of the header's own, which hold Reddit's flair emoji. A flair's
// holly sprig hangs past its edges, so it's left out of the picture and hung
// on the copy instead.
static UIImage *ApolloDuoPostTitleTagImage(id tag, CGSize size) {
    ((void (*)(id, SEL, BOOL))objc_msgSend)(tag, @selector(recursivelyEnsureDisplaySynchronously:), YES);
    CALayer *layer = ((CALayer *(*)(id, SEL))objc_msgSend)(tag, @selector(layer));
    if (!layer) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    __block UIImage *image = nil;
    ApolloHolidayHollyDrawFlairWithoutSprig(tag, ^{
        image = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [layer renderInContext:context.CGContext];
        }];
    });
    return image;
}

// The header's title text and the sizes of its laid-out tags, or nil before
// it has its text. `complete` is NO while a tag waits for its layout.
static NSArray *ApolloDuoPostTitleParts(id title, NSArray **tagsOut, BOOL *complete) {
    id textNode = ApolloObjectIvar(title, "titleNode");
    NSAttributedString *text = [textNode respondsToSelector:@selector(attributedText)]
        ? ((id (*)(id, SEL))objc_msgSend)(textNode, @selector(attributedText)) : nil;
    if (![text isKindOfClass:NSAttributedString.class] || !text.length) return nil;
    NSMutableArray *tags = [NSMutableArray array];
    NSMutableArray *source = [NSMutableArray arrayWithObject:text];
    *complete = YES;
    for (NSString *name in @[@"nsfwNode", @"spoilerNode", @"flairNode"]) {
        id tag = ApolloObjectIvar(title, name.UTF8String);
        if (!tag || ((id (*)(id, SEL))objc_msgSend)(tag, @selector(supernode)) != title) continue;
        CGRect frame = ((CGRect (*)(id, SEL))objc_msgSend)(tag, @selector(frame));
        if (CGRectIsEmpty(frame)) {
            *complete = NO;
            continue;
        }
        [tags addObject:tag];
        [source addObject:[NSValue valueWithCGSize:frame.size]];
    }
    // In the order Apollo placed them.
    [tags sortUsingComparator:^NSComparisonResult(id a, id b) {
        CGRect fa = ((CGRect (*)(id, SEL))objc_msgSend)(a, @selector(frame));
        CGRect fb = ((CGRect (*)(id, SEL))objc_msgSend)(b, @selector(frame));
        if (fabs(fa.origin.y - fb.origin.y) > 1) return fa.origin.y < fb.origin.y ? NSOrderedAscending : NSOrderedDescending;
        return fa.origin.x < fb.origin.x ? NSOrderedAscending : fa.origin.x > fb.origin.x ? NSOrderedDescending : NSOrderedSame;
    }];
    *tagsOut = tags;
    return source;
}

- (void)updateTitleCopyFromHeader:(id)header {
    id scroll = self.bodyScrollNode;
    id title = header ? ApolloObjectIvar(header, "titleNode") : nil;
    if (!self.showsTitle || !scroll || !title || !ApolloClassASTextNode) return;
    NSArray *tags = nil;
    BOOL complete = NO;
    NSArray *parts = ApolloDuoPostTitleParts(title, &tags, &complete);
    if (!parts) return;
    // Apollo's colors follow its theme and light or dark.
    UITraitCollection *traits = self.traitCollection;
    NSArray *source = [parts arrayByAddingObjectsFromArray:@[@(traits.userInterfaceStyle), @(traits.accessibilityContrast)]];
    if (![source isEqualToArray:self.titleCopySource]) {
        self.titleCopySource = source;
        NSAttributedString *text = parts.firstObject;
        NSMutableAttributedString *copy = [text mutableCopy];
        // Drawn in the column's light or dark, the one this copy is for.
        [copy enumerateAttribute:NSForegroundColorAttributeName inRange:NSMakeRange(0, copy.length) options:0
                      usingBlock:^(id color, NSRange range, __unused BOOL *stop) {
            if ([color isKindOfClass:UIColor.class])
                [copy addAttribute:NSForegroundColorAttributeName value:[color resolvedColorWithTraitCollection:traits] range:range];
        }];
        NSDictionary *attributes = [text attributesAtIndex:text.length - 1 effectiveRange:NULL];
        UIFont *font = attributes[NSFontAttributeName] ?: [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        NSMutableArray<NSNumber *> *hollyIndexes = [NSMutableArray array];
        for (id tag in tags) {
            CGSize size = ((CGRect (*)(id, SEL))objc_msgSend)(tag, @selector(frame)).size;
            UIImage *image = ApolloDuoPostTitleTagImage(tag, size);
            if (!image) continue;
            NSTextAttachment *attachment = [NSTextAttachment new];
            attachment.image = image;
            attachment.bounds = CGRectMake(0, round((font.capHeight - size.height) / 2.0), size.width, size.height);
            NSMutableAttributedString *picture = [[NSAttributedString attributedStringWithAttachment:attachment] mutableCopy];
            [picture addAttributes:attributes range:NSMakeRange(0, picture.length)];
            [copy appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:attributes]];
            if (ApolloHolidayHollyFitsFlair(tag)) [hollyIndexes addObject:@(copy.length)];
            [copy appendAttributedString:picture];
        }
        id node = self.titleCopyNode;
        if (!node) {
            node = [ApolloClassASTextNode new];
            self.titleCopyNode = node;
        }
        ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setAttributedText:), copy);
        ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setAccessibilityLabel:), text.string);
        ApolloHolidayHollySetTextFlairs(node, hollyIndexes, ApolloDuoPostCardColor());
        objc_setAssociatedObject(scroll, &kApolloDuoPostBodyTitleKey, node, OBJC_ASSOCIATION_RETAIN);
        ((void (*)(id, SEL))objc_msgSend)(scroll, @selector(setNeedsLayout));
        ApolloLog(@"[DuoPostContent] title copied onto the card (%lu tags%@)", (unsigned long)tags.count,
                  complete ? @"" : @", one still laying out");
    }
    // A tag laid out after the header offered its body: look again shortly.
    if (complete) {
        self.titleCopyRetries = 0;
        return;
    }
    if (self.titleCopyRetries >= 10) return;
    self.titleCopyRetries++;
    __weak ApolloDuoPostContentViewController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloDuoPostContentViewController *column = weakSelf;
        [column updateTitleCopyFromHeader:column.bodyHeader];
    });
}

- (void)releaseBody {
    id scroll = self.bodyScrollNode;
    if (!scroll) return;
    NSArray *pieces = objc_getAssociatedObject(scroll, &kApolloDuoPostBodyPiecesKey);
    objc_setAssociatedObject(scroll, &kApolloDuoPostBodyPiecesKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!pieces.count) return;
    // A layout without the pieces takes them out, so the column's layout
    // matches what it holds: removing one by hand left it in the last layout,
    // and a later layout with it again then saw nothing to add.
    ((void (*)(id, SEL))objc_msgSend)(scroll, @selector(setNeedsLayout));
    [((UIView *(*)(id, SEL))objc_msgSend)(scroll, @selector(view)) layoutIfNeeded];
    for (id piece in pieces) {
        if (((id (*)(id, SEL))objc_msgSend)(piece, @selector(supernode)) == scroll)
            ((void (*)(id, SEL))objc_msgSend)(piece, @selector(removeFromSupernode));
    }
    ApolloLog(@"[DuoPostContent] handed the body back to the post");
}

#pragma mark Interactive posts

// With Live Interactive Posts off, Apollo shows Reddit's "not supported on
// old Reddit" text for an interactive post. The column asks to turn the
// setting on instead, and takes the user to it. Once it's on, the post's
// header is rebuilt so it mounts the widget, which then comes over here.
- (void)updateInteractivePrompt {
    BOOL prompt = self.interactive && !sDevvitInteractivePosts;
    if (prompt && !self.interactivePrompt) {
        [self removeBody];
        [self installInteractivePrompt];
        return;
    }
    if (prompt || self.bodyScrollNode) return;
    UIView *shown = self.interactivePrompt;
    self.interactivePrompt = nil;
    [self installBody];
    if (shown) {
        [self.view bringSubviewToFront:shown];
        [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.2 animations:^{
            shown.alpha = 0;
        } completion:^(__unused BOOL finished) {
            [shown removeFromSuperview];
        }];
        [self rebuildBodyHeader];
    }
}

// The header of a post opened with the setting off has no widget host:
// republishing the post rebuilds it (as voting in a poll does).
- (void)rebuildBodyHeader {
    id header = self.bodyHeader;
    id link = header ? ApolloObjectIvar(header, "link") : nil;
    id copy = [link respondsToSelector:@selector(copyWithZone:)] ? [link copy] : nil;
    if (!copy) {
        ApolloLog(@"[DuoPostContent] no header to rebuild for the interactive post");
        return;
    }
    ApolloLog(@"[DuoPostContent] Live Interactive Posts on: rebuilding the post's header");
    [NSNotificationCenter.defaultCenter postNotificationName:@"com.christianselig.ModelObjectUpdated" object:link
                                                    userInfo:@{@"newModel": copy}];
}

- (void)installInteractivePrompt {
    UIColor *accent = ApolloThemeAccentColor() ?: self.view.tintColor ?: UIColor.systemBlueColor;
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"hand.tap"]];
    icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleLargeTitle];
    icon.tintColor = accent;
    icon.contentMode = UIViewContentModeCenter;

    UILabel *title = [UILabel new];
    title.text = @"Interactive Post";
    UIFontDescriptor *titleDescriptor = [[UIFontDescriptor preferredFontDescriptorWithTextStyle:UIFontTextStyleTitle3]
        fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold];
    title.font = [UIFont fontWithDescriptor:titleDescriptor size:0];
    title.adjustsFontForContentSizeCategory = YES;
    title.textColor = ApolloThemeRuntimeColor(ApolloThemeTokenLabel) ?: UIColor.labelColor;
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 0;

    UILabel *message = [UILabel new];
    message.text = @"This post is live, like a game, a scoreboard or a bracket. Turn on Live Interactive Posts to use it here.";
    message.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    message.adjustsFontForContentSizeCategory = YES;
    message.textColor = ApolloThemeRuntimeColor(ApolloThemeTokenSecondaryLabel) ?: UIColor.secondaryLabelColor;
    message.textAlignment = NSTextAlignmentCenter;
    message.numberOfLines = 0;

    UIButton *open = nil;
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *configuration = [UIButtonConfiguration tintedButtonConfiguration];
        configuration.title = @"Turn On in Settings";
        configuration.image = [UIImage systemImageNamed:@"gearshape"];
        configuration.imagePadding = 6;
        configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        configuration.baseForegroundColor = accent;
        configuration.baseBackgroundColor = accent;
        open = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    } else {
        open = [UIButton buttonWithType:UIButtonTypeSystem];
        [open setTitle:@"Turn On in Settings" forState:UIControlStateNormal];
        open.tintColor = accent;
    }
    [open addTarget:self action:@selector(openInteractivePostsSetting) forControlEvents:UIControlEventPrimaryActionTriggered];
    [open.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, title, message, open]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 8;
    [stack setCustomSpacing:12 afterView:icon];
    [stack setCustomSpacing:20 afterView:message];
    self.interactivePrompt = [self installCardHolding:stack maxWidth:400];
    ApolloLog(@"[DuoPostContent] Live Interactive Posts is off; offering it for the interactive post");
}

- (void)openInteractivePostsSetting {
    ApolloLog(@"[DuoPostContent] opening Live Interactive Posts in Settings");
    ApolloSettingsRouteOpenAtRow(@"posts-feeds", @"gen.devvitPosts");
}

// A card on the page background holding `content`, in the middle of the
// column, as a text post's card sits.
- (UIView *)installCardHolding:(UIView *)content maxWidth:(CGFloat)maxWidth {
    UIView *holder = [[UIView alloc] initWithFrame:self.view.bounds];
    holder.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    holder.insetsLayoutMarginsFromSafeArea = NO;
    UIView *card = [UIView new];
    card.backgroundColor = ApolloDuoPostCardColor();
    card.layer.cornerRadius = 20;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:content];
    [holder addSubview:card];
    UILayoutGuide *margins = holder.layoutMarginsGuide;
    NSLayoutConstraint *preferredWidth = [card.widthAnchor constraintEqualToAnchor:margins.widthAnchor];
    preferredWidth.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:card.topAnchor constant:20],
        [content.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-20],
        [content.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20],
        [content.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20],
        [card.centerXAnchor constraintEqualToAnchor:margins.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:margins.centerYAnchor],
        [card.topAnchor constraintGreaterThanOrEqualToAnchor:margins.topAnchor],
        [card.widthAnchor constraintLessThanOrEqualToAnchor:margins.widthAnchor],
        [card.widthAnchor constraintLessThanOrEqualToConstant:maxWidth + 40],
        preferredWidth,
    ]];
    [self.view insertSubview:holder atIndex:0];
    CGFloat edge = self.view.safeAreaInsets.bottom + 16;
    holder.layoutMargins = UIEdgeInsetsMake(edge, 16, edge, 16);
    return holder;
}

#pragma mark Web

// Apollo's in-app browser is Safari's own view controller; the column embeds
// the same, with Safari's toolbar and Reader. It enters Reader by itself, as
// Apollo's does, when Settings > General > Safari > Always Use Reader Mode is on.
- (void)installSafari {
    SFSafariViewControllerConfiguration *configuration = [SFSafariViewControllerConfiguration new];
    configuration.entersReaderIfAvailable = [NSUserDefaults.standardUserDefaults boolForKey:UDKeyAlwaysUseReaderMode];
    SFSafariViewController *safari = [[SFSafariViewController alloc] initWithURL:self.pageURL configuration:configuration];
    safari.delegate = self;
    [self addChildViewController:safari];
    safari.view.frame = self.view.bounds;
    safari.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view insertSubview:safari.view atIndex:0];
    [safari didMoveToParentViewController:self];
    self.safari = safari;
    ApolloLog(@"[DuoPostContent] loading the post's page in Safari (reader %d)", configuration.entersReaderIfAvailable);
}

// Safari's close button closes the page, not the post: the column goes back
// to the link's preview and its Load Page button, as Tap to Load starts.
- (void)safariViewControllerDidFinish:(SFSafariViewController *)controller {
    SFSafariViewController *safari = self.safari;
    if (!safari || controller != safari) return;
    self.safari = nil;
    [self installLinkPreview];
    UIView *preview = self.linkPreview;
    [self.view insertSubview:preview aboveSubview:safari.view];
    preview.alpha = 0;
    [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.2 animations:^{
        preview.alpha = 1;
    } completion:^(__unused BOOL finished) {
        [safari willMoveToParentViewController:nil];
        [safari.view removeFromSuperview];
        [safari removeFromParentViewController];
    }];
    ApolloLog(@"[DuoPostContent] closed the page; showing the link's preview");
}

// The picture Reddit made of the page, as a large-thumbnail card shows it:
// the smallest of its sizes that fills `pixelWidth`, else the largest, with
// its size in pixels. nil when Reddit has none.
static NSURL *ApolloDuoPostPreviewPicture(id link, CGFloat pixelWidth, CGSize *sizeOut) {
    id media = ApolloDuoPostObject(link, @selector(previewMedia));
    if (!media) return nil;
    NSMutableArray *candidates = [NSMutableArray array];
    id images = ApolloDuoPostObject(media, @selector(images));
    if ([images isKindOfClass:NSArray.class]) [candidates addObjectsFromArray:images];
    id source = ApolloDuoPostObject(media, @selector(sourceImage));
    if (source) [candidates addObject:source];
    NSURL *best = nil, *largest = nil;
    CGSize bestSize = CGSizeZero, largestSize = CGSizeZero;
    for (id item in candidates) {
        NSURL *url = ApolloDuoPostObject(item, @selector(URL));
        if (![url isKindOfClass:NSURL.class] || ![item respondsToSelector:@selector(width)]
            || ![item respondsToSelector:@selector(height)]) continue;
        CGFloat width = ((double (*)(id, SEL))objc_msgSend)(item, @selector(width));
        CGFloat height = ((double (*)(id, SEL))objc_msgSend)(item, @selector(height));
        if (width <= 0 || height <= 0) continue;
        if (width > largestSize.width) {
            largest = url;
            largestSize = CGSizeMake(width, height);
        }
        if (width >= pixelWidth && (!best || width < bestSize.width)) {
            best = url;
            bestSize = CGSizeMake(width, height);
        }
    }
    if (sizeOut) *sizeOut = best ? bestSize : largestSize;
    return best ?: largest;
}

// The address as the card's link bar reads it: the host without "www.", then
// the rest of the address dimmed.
static NSAttributedString *ApolloDuoPostLinkBarText(NSURL *url, UIFont *font) {
    NSString *host = url.host ?: url.absoluteString ?: @"";
    if ([host.lowercaseString hasPrefix:@"www."]) host = [host substringFromIndex:4];
    NSString *path = url.path ?: @"";
    if ([path isEqualToString:@"/"]) path = @"";
    UIFont *bold = [UIFont systemFontOfSize:font.pointSize weight:UIFontWeightSemibold];
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:host attributes:@{
        NSFontAttributeName: bold, NSForegroundColorAttributeName: UIColor.whiteColor}];
    if (path.length) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:path attributes:@{
            NSFontAttributeName: font, NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.65]}]];
    }
    return text;
}

// Tap to Load (Settings > Features > iPhone Duo > Link Posts): on a card, the
// post's headline over its preview picture, with the address in a bar along
// the picture's foot, as a large-thumbnail card shows a link post. A tap on
// the picture or the button loads the page.
- (void)installLinkPreview {
    id link = self.link;
    UIColor *accent = ApolloThemeAccentColor() ?: self.view.tintColor ?: UIColor.systemBlueColor;

    UILabel *headline = [UILabel new];
    ApolloSpellingSetExcluded(headline, YES); // the post's own title
    NSString *title = ApolloDuoPostObject(link, @selector(title));
    headline.text = [title isKindOfClass:NSString.class] ? title : nil;
    UIFontDescriptor *titleDescriptor = [[UIFontDescriptor preferredFontDescriptorWithTextStyle:UIFontTextStyleTitle2]
        fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold];
    headline.font = [UIFont fontWithDescriptor:titleDescriptor size:0];
    headline.adjustsFontForContentSizeCategory = YES;
    headline.textColor = ApolloThemeRuntimeColor(ApolloThemeTokenLabel) ?: UIColor.labelColor;
    headline.numberOfLines = 5;
    headline.lineBreakMode = NSLineBreakByTruncatingTail;

    UIView *card = [UIView new];
    card.backgroundColor = ApolloThemeRuntimeColor(ApolloThemeTokenSecondaryFill) ?: UIColor.secondarySystemFillColor;
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.clipsToBounds = YES;
    UIImageView *picture = [UIImageView new];
    picture.contentMode = UIViewContentModeScaleAspectFill;
    picture.clipsToBounds = YES;
    picture.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:picture];

    UIVisualEffectView *bar = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark]];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:bar];
    UIImageView *compass = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"safari"]];
    compass.tintColor = UIColor.whiteColor;
    compass.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleSubheadline];
    UILabel *address = [UILabel new];
    UIFont *addressFont = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    address.attributedText = ApolloDuoPostLinkBarText(self.pageURL, addressFont);
    address.lineBreakMode = NSLineBreakByTruncatingTail;
    UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
    chevron.tintColor = [UIColor colorWithWhite:1 alpha:0.65];
    chevron.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleFootnote
                                                                                            scale:UIImageSymbolScaleSmall];
    for (UIView *icon in @[compass, chevron]) {
        [icon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [icon setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    }
    UIStackView *barRow = [[UIStackView alloc] initWithArrangedSubviews:@[compass, address, chevron]];
    barRow.axis = UILayoutConstraintAxisHorizontal;
    barRow.alignment = UIStackViewAlignmentCenter;
    barRow.spacing = 8;
    barRow.translatesAutoresizingMaskIntoConstraints = NO;
    [bar.contentView addSubview:barRow];

    // The Duo runs iOS 27; the plain button only keeps the iOS 14 build honest.
    UIButton *load = nil;
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *loadConfiguration = [UIButtonConfiguration tintedButtonConfiguration];
        loadConfiguration.title = @"Load Page";
        loadConfiguration.image = [UIImage systemImageNamed:@"arrow.down.circle"];
        loadConfiguration.imagePadding = 6;
        loadConfiguration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        loadConfiguration.baseForegroundColor = accent;
        loadConfiguration.baseBackgroundColor = accent;
        load = [UIButton buttonWithConfiguration:loadConfiguration primaryAction:nil];
    } else {
        load = [UIButton buttonWithType:UIButtonTypeSystem];
        [load setTitle:@"Load Page" forState:UIControlStateNormal];
        load.tintColor = accent;
    }
    [load addTarget:self action:@selector(loadLinkPreview) forControlEvents:UIControlEventPrimaryActionTriggered];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[headline, card, load]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 14;
    [stack setCustomSpacing:18 afterView:card];
    UIView *preview = [self installCardHolding:stack maxWidth:560];
    load.translatesAutoresizingMaskIntoConstraints = NO;

    // With no picture the card is the link bar alone.
    CGFloat scale = UIScreen.mainScreen.scale;
    CGSize pictureSize = CGSizeZero;
    NSURL *pictureURL = ApolloDuoPostPreviewPicture(link, 560 * scale, &pictureSize);
    BOOL hasPicture = pictureURL != nil;
    // Very tall or very wide pictures are cropped, as the card crops them.
    CGFloat ratio = hasPicture ? MIN(MAX(pictureSize.height / pictureSize.width, 0.4), 1.25) : 0;
    NSLayoutConstraint *pictureShape = [picture.heightAnchor constraintEqualToAnchor:picture.widthAnchor multiplier:ratio];
    pictureShape.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [picture.topAnchor constraintEqualToAnchor:card.topAnchor],
        [picture.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [picture.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [picture.bottomAnchor constraintEqualToAnchor:bar.topAnchor],
        pictureShape,
        [bar.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [bar.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [bar.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
        [barRow.topAnchor constraintEqualToAnchor:bar.contentView.topAnchor constant:11],
        [barRow.bottomAnchor constraintEqualToAnchor:bar.contentView.bottomAnchor constant:-11],
        [barRow.leadingAnchor constraintEqualToAnchor:bar.contentView.leadingAnchor constant:12],
        [barRow.trailingAnchor constraintEqualToAnchor:bar.contentView.trailingAnchor constant:-12],
        [load.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];
    // A tall picture gives way before the headline and button do.
    [picture setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
    [headline setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [load setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];

    card.isAccessibilityElement = YES;
    card.accessibilityLabel = [NSString stringWithFormat:@"Link, %@", address.attributedText.string];
    card.accessibilityTraits = UIAccessibilityTraitLink;
    card.accessibilityHint = @"Loads the page";
    [card addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(loadLinkPreview)]];
    self.linkPreview = preview;

    if (hasPicture) {
        // Full size: the grid's thumbnail tier is too small for the card.
        self.linkPreviewRequest = [ApolloGalleryImageLoader.sharedLoader loadImageAtURL:pictureURL progress:nil
                                                                             completion:^(ApolloGalleryDecodedImage *decoded, __unused NSData *data) {
            picture.image = decoded.image;
        }];
    }
    ApolloLog(@"[DuoPostContent] showing the link's preview until tapped (picture %d)", hasPicture);
}

- (void)loadLinkPreview {
    UIView *preview = self.linkPreview;
    if (!preview || self.safari) return;
    self.linkPreview = nil;
    [self.linkPreviewRequest cancel];
    self.linkPreviewRequest = nil;
    [self installSafari];
    [self.view bringSubviewToFront:preview];
    [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.2 animations:^{
        preview.alpha = 0;
    } completion:^(__unused BOOL finished) {
        [preview removeFromSuperview];
    }];
}

#pragma mark Back

- (void)edgePanned:(UIPanGestureRecognizer *)pan {
    ApolloFullFrameRateFollowGesture(pan, 0.5);
    if (self.edgeBack) self.edgeBack(pan);
}

// The same strip the Duo's Back swipe uses on a page. Over media a rightward
// swipe anywhere goes Back, as it does across a post's comments, unless the
// media takes it (paging back through an album, a zoomed picture, the video
// controls). A page in Safari keeps its touches in Safari's own process; the
// only ones the column sees start in the 24pt strip Safari leaves to the app
// along its leading edge.
static const CGFloat kApolloDuoPostContentBackStrip = 28;

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (gesture != self.edgePan) return YES;
    // Apollo's Disable Navigation Gestures turns the Duo's Back
    // swipe off entirely, edge strip included; the column's goes with it.
    if (!self.edgeBack || [NSUserDefaults.standardUserDefaults boolForKey:@"DisableNavigationGestures"]) return NO;
    if ([touch locationInView:self.view].x <= kApolloDuoPostContentBackStrip) return YES;
    // Anywhere on a card too, but not on a live widget, which takes its own drags.
    NSArray *pieces = self.bodyScrollNode ? objc_getAssociatedObject(self.bodyScrollNode, &kApolloDuoPostBodyPiecesKey) : nil;
    BOOL card = self.linkPreview || self.interactivePrompt || (pieces.count && !ApolloDuoPostPiecesAreWidget(pieces));
    return (self.showsMedia || card) && ![touch.view isKindOfClass:UIControl.class];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (gesture != self.edgePan) return YES;
    CGPoint velocity = [self.edgePan velocityInView:self.view];
    if (velocity.x <= 0 || fabs(velocity.x) <= fabs(velocity.y)) return NO;
    CGPoint start = [self.edgePan locationInView:self.view];
    start.x -= [self.edgePan translationInView:self.view].x;
    if (start.x <= kApolloDuoPostContentBackStrip) return YES;
    return !self.viewer || ![self.viewer ownsRightwardDragAtPoint:[self.view convertPoint:start toView:self.viewer.view]];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return gesture == self.edgePan && other != gesture && [other.view isDescendantOfView:self.view]
        && [other isKindOfClass:UIPanGestureRecognizer.class];
}

#pragma mark Playback

- (void)continueFromPlayer:(AVPlayer *)player {
    self.feedPlayer = player;
    self.feedPlayerItem = player.currentItem;
    self.feedPlaybackTime = player.currentItem ? player.currentTime : kCMTimeInvalid;
    if (CMTIME_IS_VALID(self.feedPlaybackTime))
        ApolloLog(@"[DuoPostContent] continuing the card's video at %.1fs", CMTimeGetSeconds(self.feedPlaybackTime));
}

- (void)pausePlayback {
    // The card's player picks up from here when the post closes.
    CMTime time = self.viewer.currentPlaybackTime;
    AVPlayer *feedPlayer = self.feedPlayer;
    if (feedPlayer && feedPlayer.currentItem == self.feedPlayerItem && CMTIME_IS_VALID(time) && CMTimeGetSeconds(time) > 0) {
        [feedPlayer seekToTime:time toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    }
    [self.viewer pausePlayback];
}

- (void)cancelEdgeBack {
    // Turning an active recognizer off ends it as cancelled, so the Back it
    // drives settles before the column leaves the screen.
    if (self.edgePan.state != UIGestureRecognizerStateBegan && self.edgePan.state != UIGestureRecognizerStateChanged) return;
    self.edgePan.enabled = NO;
    self.edgePan.enabled = YES;
    ApolloLog(@"[DuoPostContent] cancelled the column's Back swipe before it left");
}

@end

void ApolloDuoPostContentOfferBody(id header, id link, NSArray *pieces) {
    if (!header || !link || !pieces.count) return;
    // Weak, as the header's own: the header gets them back from Texture.
    NSPointerArray *offer = [NSPointerArray weakObjectsPointerArray];
    [offer addPointer:(__bridge void *)header];
    for (id piece in pieces) [offer addPointer:(__bridge void *)piece];
    __weak id weakLink = link;
    dispatch_async(dispatch_get_main_queue(), ^{
        id strongLink = weakLink;
        NSArray *objects = offer.allObjects;
        if (!strongLink || ![offer pointerAtIndex:0] || objects.count < 2) return;
        NSString *key = ApolloDuoPostKey(strongLink);
        if (!key) return;
        if (!sApolloDuoPostOfferedBodies) sApolloDuoPostOfferedBodies = [NSMutableDictionary dictionary];
        sApolloDuoPostOfferedBodies[key] = offer;
        NSArray *offeredPieces = [objects subarrayWithRange:NSMakeRange(1, objects.count - 1)];
        for (ApolloDuoPostContentViewController *column in sApolloDuoPostBodyColumns.allObjects) {
            if ([column.postKey isEqualToString:key]) [column adoptPieces:offeredPieces header:objects.firstObject];
        }
    });
}

void ApolloDuoPostContentReleaseBody(id link) {
    if (!link) return;
    NSString *key = ApolloDuoPostKey(link);
    if (!key) return;
    [sApolloDuoPostOfferedBodies removeObjectForKey:key];
    for (ApolloDuoPostContentViewController *column in sApolloDuoPostBodyColumns.allObjects) {
        if ([column.postKey isEqualToString:key]) [column releaseBody];
    }
}
