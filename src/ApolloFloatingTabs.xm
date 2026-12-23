// Floating Tabs — chat-heads-style bubbles that keep up to 8 posts and
// subreddits open.
//
// From the comments screen's "..." menu — or a feed post's ••• / long-press
// sheet, without ever opening the post — "Keep in Floating Tab" turns that
// post into a small draggable bubble floating (face = the post's
// thumbnail with a subreddit rim badge, or the subreddit icon for text posts
// — see the "Bubble identity" section for the disambiguation rules)
// above all of Apollo's UI, Messenger-chat-heads style. A comments-screen
// keep retains the live screen (exact-position restore); a feed keep is a
// cold tab that opens through Apollo's URL router. The bubble outlives
// navigation: browse anywhere, tap the bubble, and you're back on that post —
// EXACTLY where you left it, because the tab retains the live
// CommentsViewController and pops/pushes it back rather than reloading the
// thread. Feature master toggle (default OFF) + Magnetic Stacking and Hold
// to Preview sub-toggles live in Settings → Posts & Feeds → Floating Tabs.
//
// A feed's own "..." menu has the same row: a subreddit (also Popular, All,
// Moderator Posts or a multireddit) becomes a tab holding the live
// PostsViewController, so it too comes back at the same scroll position. Home
// is left out: it is one tap away and has no address of its own. "Post" below
// means either kind unless it says otherwise.
//
// Interaction model (all standard iOS gestures, PiP/chat-heads conventions):
//   - Drag: bubble follows the finger; on release it snaps to the nearest
//     left/right screen edge (free vertical position). A fling projects with
//     the same damped WWDC18 deceleration the tweak's PiP card uses.
//   - Tuck: dragging past the screen edge (or a decisive outward fling) parks
//     the bubble as a slim sliver with an inward-pointing chevron — the same
//     stash affordance as PiP. Tap the sliver to reveal the full bubble.
//   - Tap: opens the post. If the retained VC is still in some nav stack, we
//     select that tab and pop back to it; if it was popped (we keep it alive),
//     we push the SAME instance onto the active stack — scroll position,
//     collapsed comments, everything survives. Cold tabs (restored after a
//     relaunch, or after a memory-pressure drop) reopen via Apollo's own URL
//     router instead.
//   - Long-press ("Hold to Preview", toggleable): a snapshot card of the post
//     as you last saw it pops in while the finger stays down — 3D-Touch
//     peek-and-pop semantics: RELEASE to open the post, SLIDE AWAY first to
//     cancel (the card visibly deflates while in the cancel zone). No menu:
//     opening is the release, closing is the ✕ drag below, so a menu would
//     only duplicate gestures that already exist.
//   - Close: while any bubble is being dragged an ✕ target fades in
//     bottom-center (the Messenger convention); dropping the bubble on it
//     closes that tab (dropping a pile closes the whole pile). VoiceOver gets
//     Open/Close/Fan-out as accessibility custom actions instead.
//   - Magnetic Stacking (toggle, default ON): releasing a bubble within the
//     magnet radius of another clicks them together into a pile with a haptic
//     (the hovered target swells while dragging as the "will attach" hint).
//     Dragging any bubble of a pile moves the whole pile (followers trail with
//     a springy lag); tapping a pile fans the bubbles apart along the edge —
//     that IS the pull-apart gesture. Turning the toggle off fans piles out.
//
// State & lifecycle:
//   - Tabs persist across relaunches (title/subreddit/permalink/dock state in
//     NSUserDefaults). Restored tabs have no live VC or snapshot ("cold"):
//     tapping routes the permalink through Apollo's URL handler; snapshots
//     rebuild the next time the post is left while tabbed.
//   - Apollo's jump bar switches a feed screen to another subreddit in place,
//     with no appearance callback. A feed tab therefore checks what its screen
//     shows before using it, and lets it go when it has moved on.
//   - A cold tab adopts the comments screen it opens (viewDidAppear of a
//     CommentsViewController for a tabbed post whose tab has no live screen,
//     or whose retained screen is off-screen), so from the first reopen on it
//     behaves like a comments-screen keep: the next tap pops/pushes that same
//     instance, sort and scroll position included. Without this every tap of
//     a feed-kept or relaunch-restored tab re-routed the URL and the thread
//     came back on the default sort (user report: "when I reopen a tab using
//     the floating bubble, it resets the sorting").
//   - Each tab remembers the sort its screen was last on (captured when the
//     screen leaves view and at persist time, saved with the tab). A cold feed
//     tab writes it into the new screen before its first fetch.
//     A cold post publishes it for ApolloURLOpenCommentSort.xm, which opens
//     the thread on that sort — Live Update included, so a live thread comes
//     back live after a relaunch — instead of Apollo's default-sort chain.
//   - Retained VCs are the feature's soul, so a memory warning drops only the
//     preview snapshots, never the VCs.
//   - The overlay is a passthrough UIWindow (level Normal+50, PiP's proven
//     pattern): hitTest only claims points inside bubbles, and it must never
//     become key (see ApolloPiPWindow's scroll-to-top lesson).
//
// Both auth modes behave identically: everything here is client-side UI; the
// only network fetch is the subreddit icon via ApolloSubredditInfoCache (the
// same path the sidebar uses in both modes) with a monogram fallback.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

#import "ApolloFloatingTabs.h"
#import "ApolloPerPostCommentSort.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloUserFlair.h"
#import "ApolloFloatingTabsCrestFace.h"
#import "ApolloFloatingTabsCrests.h"
#import "ApolloActionMenu.h"
#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloDeviceDisplay.h"
#import "ApolloDeviceGeometry.h"
#import "ApolloDuoSplitView.h"
#import "ApolloState.h"
#import "ApolloSubredditInfoCache.h"
#import "ApolloThemeRuntime.h"
#import "UserDefaultConstants.h"

#if __has_include("ApolloReborn-Swift.h")
#import "ApolloReborn-Swift.h"
#else
// The Swift header isn't generated yet during Theos' ObjC(++) pass; this mirrors
// src/ApolloFloatingTabsActivity.swift.
@interface ApolloFloatingTabsActivity : NSObject
@property (class, nonatomic, readonly) BOOL isSupported;
@property (class, nonatomic, readonly) BOOL isAllowed;
@property (class, nonatomic, copy) void (^log)(NSString *line);
+ (void)showWithKeys:(NSArray<NSString *> *)keys titles:(NSArray<NSString *> *)titles faces:(NSArray<UIImage *> *)faces;
@end
#endif

// Defined in ApolloSubredditHeaders.xm: what a PostsViewController shows. The
// subreddit's name, the "popular"/"all"/"mod" slug or the multireddit's
// "/user/<owner>/m/<name>" path; each is nil on every other feed.
extern NSString *ApolloSubredditNameFromViewController(UIViewController *viewController);
extern NSString *ApolloSpecialFeedSlugFromViewController(UIViewController *viewController);
extern NSString *ApolloMultiredditPathFromViewController(UIViewController *viewController);
extern NSInteger ApolloPostsTypeTagFromViewController(UIViewController *viewController);

// =============================================================================
// MARK: - Tunables
// =============================================================================

static const CGFloat kFTBubbleSize = 58.0;          // chat-head diameter
static const CGFloat kFTEdgeMargin = 5.0;           // gap between bubble and screen edge when docked
static const CGFloat kFTTuckVisibleWidth = 21.0;    // sliver left on screen while tucked
static const CGFloat kFTMagnetRadius = 70.0;        // center distance that joins bubbles into a pile
static const CGFloat kFTFanSpacing = 80.0;          // vertical spacing after fanning a pile apart (> magnet radius); less when the edge is too short for it
static const CGFloat kFTStackPeek = 13.0;           // vertical offset per pile depth (how much back bubbles peek)
static const CGFloat kFTStackMaxPeek = 52.0;        // all of a pile's peeks together; a taller pile peeks less per bubble
static const CGFloat kFTCloseTargetSize = 56.0;     // ✕ drop target diameter
static const CGFloat kFTCloseHitRadius = 64.0;      // drop-to-close capture distance from the target center
static const CGFloat kFTFlingVelocityThreshold = 250.0;  // below this a release stays put (same as PiP)
static const CGFloat kFTTuckVelocityThreshold = 300.0;   // outward fling speed that tucks (same as PiP)
static const NSInteger kFTMaxTabs = 8;
static const NSInteger kFTSlotsPerEdge = 5;         // default docking slots down one screen edge
static const NSInteger kFTCrestMaxAttempts = 3;    // catalogue + image fetch attempts per tab (per launch)
// After a fan-out (magnet on), how long members linger spread out before
// springing back into the pile. Long enough to tap one open or start dragging
// one away, short enough that the pile feels like it never really left.
static const NSTimeInterval kFTRegatherDelay = 6.0;
// Hold-to-preview (peek-and-pop): finger travel from the press point beyond
// this radius flips the pending action from "release opens" to "cancelled"
// (sliding back inside re-arms it). Roomy enough that the natural hold jitter
// never cancels, small enough that a deliberate slide-away clearly does.
static const CGFloat kFTPreviewCancelRadius = 80.0;

// Deceleration projection (WWDC18 formula) with PiP's deliberately fast rate:
// a real fling still tosses the bubble, a casual release stays put.
static CGFloat ApolloFTProjectOffset(CGFloat velocity) {
    CGFloat rate = 0.99;
    return (velocity / 1000.0) * rate / (1.0 - rate);
}

// Vertical offset per depth in a pile of `count`: a full roster in one pile
// stays as tall as five bubbles used to be.
static CGFloat ApolloFTStackPeek(NSUInteger count) {
    return count > 1 ? MIN(kFTStackPeek, kFTStackMaxPeek / (CGFloat)(count - 1)) : kFTStackPeek;
}

// Persisted-tab dictionary keys (NSUserDefaults, UDKeyFloatingPostTabsSaved).
static NSString *const kFTSaveLinkKey = @"linkKey";
static NSString *const kFTSavePermalink = @"permalink";
static NSString *const kFTSaveTitle = @"title";
static NSString *const kFTSaveSubreddit = @"subreddit";
static NSString *const kFTSaveThumbURL = @"thumbURL";
static NSString *const kFTSaveSide = @"side";
static NSString *const kFTSaveYFrac = @"yFrac";
static NSString *const kFTSaveTucked = @"tucked";
static NSString *const kFTSaveStackID = @"stackID";
static NSString *const kFTSaveStackOrder = @"stackOrder";
static NSString *const kFTSaveSort = @"sort";           // sort raw the screen was last on (comment or feed sort, by tab kind); absent = never captured
static NSString *const kFTSaveTimeSort = @"timeSort";   // feed tabs: RDKTimeSortingMethod raw for Top/Controversial; absent = none

// RDKCommentSortingMethod raws (ApolloURLOpenCommentSort.xm has the full table):
// 1 Top ... 7 Random, 8 Live Update. Anything else is "no memory".
static BOOL ApolloFTIsRealCommentSort(int64_t raw) { return raw >= 1 && raw <= 8; }
// RDKLinkSortingMethod (1 Hot ... 6 Top) and RDKTimeSortingMethod (1 Hour ... 7
// All Time) raws; ApolloGalleryMenu.xm has the tables.
static BOOL ApolloFTIsRealFeedSort(int64_t raw) { return raw >= 1 && raw <= 6; }
static BOOL ApolloFTIsRealTimeSort(int64_t raw) { return raw >= 1 && raw <= 7; }

// A feed tab's linkKey: this prefix, then the feed's lowercased address.
static NSString *const kFTFeedKeyPrefix = @"feed:";

// How long a cold reopen's remembered sort stays published for the
// CommentsViewController the URL router is about to create. The route is
// synchronous and viewDidLoad follows within the same runloop turn or the
// next; the window only has to outlive a slow presentation, never a second
// open of the same post by other means (those use init(link:) and never read
// it — see ApolloURLOpenCommentSort.xm).
static const NSTimeInterval kFTPendingSortWindow = 15.0;

// =============================================================================
// MARK: - Haptics
// =============================================================================

static void ApolloFTHapticImpact(UIImpactFeedbackStyle style) {
    UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
    [gen impactOccurred];
}

// =============================================================================
// MARK: - Model
// =============================================================================

typedef NS_ENUM(NSInteger, ApolloFTCrestState) {
    ApolloFTCrestStateUnresolved = 0, // not looked at yet, or a catalogue fetch failed (worth retrying)
    ApolloFTCrestStatePending,        // catalogue lookup in flight
    ApolloFTCrestStateNone,           // final: not a match thread, or a side has no crest
    ApolloFTCrestStateMatched,        // crestURLs/crestKey set; face made, or its images still to fetch
};

@interface ApolloFloatingTab : NSObject
@property (nonatomic, copy) NSString *linkKey;        // identity: t3_xxx for a post, "feed:/r/name" for a feed; lowercased
@property (nonatomic, readonly) BOOL isFeed;          // a subreddit (or Popular/All/multireddit) rather than a post
@property (nonatomic, copy) NSString *permalink;      // "/r/sub/comments/..." or "/r/sub" (cold-reopen fallback; may be empty)
@property (nonatomic, copy) NSString *title;          // post title, or "r/name" (menus, accessibility)
@property (nonatomic, copy) NSString *subreddit;      // display name for the icon/monogram; empty for feeds that aren't one subreddit
@property (nonatomic, copy) NSString *thumbnailURL;   // post thumbnail (bubble face when present; empty for text/NSFW/spoiler posts)
@property (nonatomic, strong) UIViewController *liveVC; // the LIVE comments or feed screen; nil for cold tabs
@property (nonatomic, strong) UIImage *snapshot;      // last-seen preview; nil for cold tabs / after memory warning
@property (nonatomic, assign) int64_t rememberedSort;  // sort the screen was last on (RDKCommentSortingMethod or RDKLinkSortingMethod raw, 0 = unknown)
@property (nonatomic, assign) int64_t rememberedTimeSort; // feed tabs: Top/Controversial window (RDKTimeSortingMethod raw, 0 = none)
// Match-thread crest face, derived from title + subreddit (never persisted;
// re-resolved after a relaunch). See ApolloFloatingTabsCrests.h.
@property (nonatomic, assign) NSInteger crestState;          // ApolloFTCrestState
@property (nonatomic, assign) NSInteger crestAttempts;       // network attempts, capped at kFTCrestMaxAttempts
@property (nonatomic, copy) NSArray<NSString *> *crestURLs;  // [home, away] crest PNG URLs once matched
@property (nonatomic, copy) NSString *crestKey;              // composed-face cache key ("home|away")
// Dock state
@property (nonatomic, assign) NSInteger side;         // -1 left edge, +1 right edge
@property (nonatomic, assign) CGFloat yFrac;          // resting center Y as a fraction of window height
@property (nonatomic, assign) BOOL tucked;            // parked as an edge sliver (single bubbles only)
@property (nonatomic, copy) NSString *stackID;        // shared UUID while magnetized into a pile; nil when free
@property (nonatomic, assign) NSInteger stackOrder;   // 0 = pile front
@end

@implementation ApolloFloatingTab
- (BOOL)isFeed { return [self.linkKey hasPrefix:kFTFeedKeyPrefix]; }
@end

// The address of the feed a PostsViewController shows right now: "/r/name"
// (also /r/popular, /r/all and /r/mod) or "/user/owner/m/name". nil for Home,
// profile lists, search results and every other screen. `outSubreddit` gets the
// name only when the feed is one real subreddit, which is when it has an icon.
static NSString *ApolloFTFeedPathForVC(UIViewController *vc, NSString **outSubreddit) {
    if (outSubreddit) *outSubreddit = @"";
    if (!ApolloClassPostsViewController || ![vc isKindOfClass:ApolloClassPostsViewController]) return nil;
    NSString *subreddit = ApolloSubredditNameFromViewController(vc);
    if (subreddit.length > 0 && outSubreddit) *outSubreddit = subreddit;
    if (subreddit.length == 0) subreddit = ApolloSpecialFeedSlugFromViewController(vc);
    if (subreddit.length > 0) return [@"/r/" stringByAppendingString:subreddit];
    return ApolloMultiredditPathFromViewController(vc);
}

static NSString *ApolloFTFeedKeyForPath(NSString *path) {
    return path.length > 0 ? [kFTFeedKeyPrefix stringByAppendingString:path.lowercaseString] : nil;
}

// "r/name" or "m/name".
static NSString *ApolloFTFeedTitleForPath(NSString *path) {
    return [([path hasPrefix:@"/r/"] ? @"r/" : @"m/") stringByAppendingString:path.lastPathComponent ?: @""];
}

// Post identity of a live CommentsViewController, before or after its first
// fetch: the `link` ivar once Apollo holds the RDKLink (feed opens, or a URL
// open that has loaded), else the `linkID` Swift String ivar the URL router
// seeds — the bare post id loadComments fetches with. The link-info helper's
// definition lives with the menu plumbing further down. A PostsViewController
// answers with its feed's key.
static BOOL ApolloFTLinkInfoForLink(id link, NSString **outLinkKey, NSString **outPermalink,
                                    NSString **outTitle, NSString **outSubreddit);

static NSString *ApolloFTLinkKeyForVC(UIViewController *vc) {
    NSString *feedKey = ApolloFTFeedKeyForPath(ApolloFTFeedPathForVC(vc, NULL));
    if (feedKey) return feedKey;
    NSString *linkKey = nil;
    if (ApolloFTLinkInfoForLink(ApolloObjectIvar(vc, "link"), &linkKey, NULL, NULL, NULL)) return linkKey;
    NSString *postID = ApolloReadSwiftStringIvar(vc, "linkID");
    if ([postID hasPrefix:@"t3_"]) postID = [postID substringFromIndex:3];
    if (postID.length == 0) return nil;
    return [[@"t3_" stringByAppendingString:postID] lowercaseString];
}

// =============================================================================
// MARK: - Remembered sort hand-off for cold reopens
// =============================================================================
// A cold open goes through Apollo's URL router, which builds a link-less
// CommentsViewController that ApolloURLOpenCommentSort.xm steers onto the right
// comment sort. The tab's remembered sort is published here, keyed by post id,
// for the few seconds that open takes; that module reads it (top of its chain)
// in the new screen's viewDidLoad and again in the first fetch's completion.
// That completion lands AFTER the screen has appeared and been adopted by the
// tab, so adoption must not clear it: it is cleared when the tab closes, when
// another cold open replaces it, or by the window expiring. Main thread only,
// like everything else in this file.

static NSString *sApolloFTPendingSortPostID = nil;   // bare post id, lowercased
static int64_t sApolloFTPendingSortRaw = 0;
static CFAbsoluteTime sApolloFTPendingSortAt = 0;

static NSString *ApolloFTBarePostID(NSString *identifier) {
    return [identifier hasPrefix:@"t3_"] ? [identifier substringFromIndex:3] : identifier;
}

static void ApolloFTClearPendingSort(void) {
    sApolloFTPendingSortPostID = nil;
    sApolloFTPendingSortRaw = 0;
    sApolloFTPendingSortAt = 0;
}

static void ApolloFTPublishPendingSortForTab(ApolloFloatingTab *tab) {
    ApolloFTClearPendingSort();
    if (!ApolloFTIsRealCommentSort(tab.rememberedSort) || tab.linkKey.length == 0) return;
    sApolloFTPendingSortPostID = [ApolloFTBarePostID(tab.linkKey) copy];
    sApolloFTPendingSortRaw = tab.rememberedSort;
    sApolloFTPendingSortAt = CFAbsoluteTimeGetCurrent();
    ApolloLog(@"[FloatingTabs] Cold open of %@ asks for its remembered sort %@",
              tab.linkKey, ApolloCommentSortName(tab.rememberedSort));
}

static void ApolloFTClearPendingSortForLinkKey(NSString *linkKey) {
    if (sApolloFTPendingSortPostID && [sApolloFTPendingSortPostID isEqualToString:ApolloFTBarePostID(linkKey)]) {
        ApolloFTClearPendingSort();
    }
}

// The same hand-off for a feed: the router builds a PostsViewController that
// names its subreddit before viewDidLoad and fetches from there, so the sort
// goes straight into the new screen's ivars at the top of that call.
static NSString *sApolloFTPendingFeedKey = nil;
static int64_t sApolloFTPendingFeedSort = 0;
static int64_t sApolloFTPendingFeedTimeSort = 0;
static CFAbsoluteTime sApolloFTPendingFeedAt = 0;

static void ApolloFTPublishPendingFeedSortForTab(ApolloFloatingTab *tab) {
    sApolloFTPendingFeedKey = ApolloFTIsRealFeedSort(tab.rememberedSort) ? [tab.linkKey copy] : nil;
    sApolloFTPendingFeedSort = tab.rememberedSort;
    sApolloFTPendingFeedTimeSort = tab.rememberedTimeSort;
    sApolloFTPendingFeedAt = CFAbsoluteTimeGetCurrent();
}

static void ApolloFTApplyPendingFeedSort(UIViewController *feed) {
    if (!sApolloFTPendingFeedKey) return;
    if (CFAbsoluteTimeGetCurrent() - sApolloFTPendingFeedAt > kFTPendingSortWindow) {
        sApolloFTPendingFeedKey = nil;
        return;
    }
    // Nothing has named the screen yet; what it was built to show is all there
    // is: PostsType 0 (subreddit) or 1 (multireddit), and its name.
    NSString *subredditPrefix = [kFTFeedKeyPrefix stringByAppendingString:@"/r/"];
    NSInteger wantedType = [sApolloFTPendingFeedKey hasPrefix:subredditPrefix] ? 0 : 1;
    if (ApolloPostsTypeTagFromViewController(feed) != wantedType) return;
    NSString *name = ApolloReadSwiftStringIvar(feed, "currentPostsType").lowercaseString;
    if (![name isEqualToString:sApolloFTPendingFeedKey.lastPathComponent]) return;
    BOOL applied = ApolloWriteOptionalEnumIvar(feed, "currentSort", sApolloFTPendingFeedSort);
    if (applied && ApolloFTIsRealTimeSort(sApolloFTPendingFeedTimeSort)) {
        ApolloWriteOptionalEnumIvar(feed, "currentTimeSort", sApolloFTPendingFeedTimeSort);
    }
    ApolloLog(@"[FloatingTabs] Cold open of %@ on its remembered sort %lld/%lld (applied=%d)", sApolloFTPendingFeedKey,
              (long long)sApolloFTPendingFeedSort, (long long)sApolloFTPendingFeedTimeSort, applied);
    sApolloFTPendingFeedKey = nil;
}

int64_t ApolloFloatingTabsPendingCommentSortForPost(NSString *postID) {
    if (!sApolloFTPendingSortPostID || postID.length == 0) return 0;
    if (CFAbsoluteTimeGetCurrent() - sApolloFTPendingSortAt > kFTPendingSortWindow) {
        ApolloFTClearPendingSort();
        return 0;
    }
    NSString *bare = ApolloFTBarePostID(postID).lowercaseString;
    return [sApolloFTPendingSortPostID isEqualToString:bare] ? sApolloFTPendingSortRaw : 0;
}

// =============================================================================
// MARK: - Bubble view
// =============================================================================

@interface ApolloFloatingBubbleView : UIView
@property (nonatomic, strong) ApolloFloatingTab *tab;
@property (nonatomic, strong) UIView *iconContainer;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *monogramLabel;
@property (nonatomic, strong) UIImageView *chevronView;
// Rim badge (bottom-trailing, iOS-contact-badge style): shows the subreddit
// icon when the bubble face is a post thumbnail, or a letter (subreddit /
// post-title initial) when there's no image to show.
@property (nonatomic, strong) UIView *badgeContainer;
@property (nonatomic, strong) UIImageView *badgeImageView;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, assign) BOOL badgeConfigured;
// When set, the monogram face shows this instead of the subreddit's first
// letter (same-sub collision: the post's distinguishing letter becomes the
// face and the subreddit moves to the rim badge).
@property (nonatomic, copy) NSString *monogramOverride;
- (void)applyMainImage:(UIImage *)image;                          // nil → subreddit monogram
- (void)applyBadgeImage:(UIImage *)image initial:(NSString *)initial; // shows initial's first character; both nil → hidden
- (void)applyBadgeImage:(UIImage *)image text:(NSString *)text;       // shows text as it is; both nil → hidden
- (void)applyMonogramColors;
- (void)updateTuckAppearance;
- (void)refreshAccessibility;
- (UIImage *)faceImage; // the face as an image, letter faces drawn
@end

@implementation ApolloFloatingBubbleView

- (instancetype)initWithTab:(ApolloFloatingTab *)tab {
    self = [super initWithFrame:CGRectMake(0, 0, kFTBubbleSize, kFTBubbleSize)];
    if (!self) return nil;
    _tab = tab;

    // Soft drop shadow on the unclipped outer view; content clips in a child.
    self.backgroundColor = [UIColor clearColor];
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOpacity = 0.32;
    self.layer.shadowRadius = 7.0;
    self.layer.shadowOffset = CGSizeMake(0, 3);

    _iconContainer = [[UIView alloc] initWithFrame:self.bounds];
    _iconContainer.layer.cornerRadius = kFTBubbleSize / 2.0;
    _iconContainer.clipsToBounds = YES;
    _iconContainer.layer.borderWidth = 2.0;
    _iconContainer.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.88].CGColor;
    [self addSubview:_iconContainer];

    _monogramLabel = [[UILabel alloc] initWithFrame:self.bounds];
    _monogramLabel.textAlignment = NSTextAlignmentCenter;
    _monogramLabel.font = [UIFont systemFontOfSize:25 weight:UIFontWeightBold];
    [_iconContainer addSubview:_monogramLabel];

    _iconView = [[UIImageView alloc] initWithFrame:self.bounds];
    _iconView.contentMode = UIViewContentModeScaleAspectFill;
    _iconView.backgroundColor = [UIColor whiteColor]; // many subreddit icons are see-through
    _iconView.hidden = YES;
    [_iconContainer addSubview:_iconView];

    // Inward-pointing pull-out chevron, shown only while tucked (mirrors the
    // PiP stash handle). Positioned by updateTuckAppearance.
    _chevronView = [[UIImageView alloc] initWithFrame:CGRectZero];
    _chevronView.contentMode = UIViewContentModeCenter;
    _chevronView.tintColor = [UIColor whiteColor];
    _chevronView.layer.shadowColor = [UIColor blackColor].CGColor;
    _chevronView.layer.shadowOpacity = 0.6;
    _chevronView.layer.shadowRadius = 2.0;
    _chevronView.layer.shadowOffset = CGSizeZero;
    _chevronView.hidden = YES;
    [self addSubview:_chevronView];

    // Rim badge, overlapping the bottom-trailing edge like an iOS contact
    // badge. A sibling of the clipped icon container so it can sit on the rim.
    const CGFloat badgeSize = 24.0;
    _badgeContainer = [[UIView alloc] initWithFrame:CGRectMake(kFTBubbleSize - badgeSize + 2,
                                                               kFTBubbleSize - badgeSize + 2,
                                                               badgeSize, badgeSize)];
    _badgeContainer.layer.cornerRadius = badgeSize / 2.0;
    _badgeContainer.clipsToBounds = YES;
    _badgeContainer.layer.borderWidth = 1.5;
    _badgeContainer.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.92].CGColor;
    _badgeContainer.hidden = YES;
    [self addSubview:_badgeContainer];

    _badgeImageView = [[UIImageView alloc] initWithFrame:_badgeContainer.bounds];
    _badgeImageView.contentMode = UIViewContentModeScaleAspectFill;
    [_badgeContainer addSubview:_badgeImageView];

    _badgeLabel = [[UILabel alloc] initWithFrame:_badgeContainer.bounds];
    _badgeLabel.textAlignment = NSTextAlignmentCenter;
    _badgeLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightBold];
    _badgeLabel.hidden = YES;
    [_badgeContainer addSubview:_badgeLabel];

    [self applyMonogramColors];
    [self refreshAccessibility];
    return self;
}

// Monogram = accent-filled circle with the subreddit's first letter — always
// available, shown until (unless) the real subreddit icon arrives.
- (void)applyMonogramColors {
    UIColor *accent = ApolloThemeAccentColor() ?: [UIColor systemBlueColor];
    // Resolve the dynamic provider color against OUR traits before deriving
    // contrast (ambient resolution can pick the wrong variant — see the theme
    // accent rules in the repo docs).
    UIColor *resolved = [accent resolvedColorWithTraitCollection:self.traitCollection];
    self.iconContainer.backgroundColor = resolved;
    self.monogramLabel.textColor = ApolloColorIsLight(resolved) ? [UIColor blackColor] : [UIColor whiteColor];

    if (self.monogramOverride.length > 0) {
        self.monogramLabel.text = self.monogramOverride.uppercaseString;
        return;
    }
    NSString *name = self.tab.subreddit ?: @"";
    if ([name.lowercaseString hasPrefix:@"u_"] && name.length > 2) name = [name substringFromIndex:2];
    self.monogramLabel.text = name.length > 0 ? [[name substringToIndex:1] uppercaseString] : @"r";
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previous]) {
        [self applyMonogramColors];
        [self refreshBadgeColors];
        // A crest face carries light + dark renders; pick ours explicitly.
        UIImageAsset *asset = self.iconView.image.imageAsset;
        if (asset) self.iconView.image = [asset imageWithTraitCollection:self.traitCollection];
    }
}

- (void)applyMainImage:(UIImage *)image {
    self.iconView.image = image;
    self.iconView.hidden = (image == nil);
    self.monogramLabel.hidden = (image != nil);
}

- (void)applyBadgeImage:(UIImage *)image initial:(NSString *)initial {
    // First composed character only (surrogate-safe), so a longer string
    // can never widen the badge.
    NSString *first = initial.length > 0
        ? [initial substringWithRange:[initial rangeOfComposedCharacterSequenceAtIndex:0]].uppercaseString : nil;
    [self applyBadgeImage:image text:first];
}

- (void)applyBadgeImage:(UIImage *)image text:(NSString *)text {
    self.badgeConfigured = (image != nil || text.length > 0);
    if (image) {
        self.badgeImageView.image = image;
        self.badgeImageView.hidden = NO;
        self.badgeLabel.hidden = YES;
        self.badgeContainer.backgroundColor = [UIColor whiteColor]; // as behind the main icon
    } else if (text.length > 0) {
        self.badgeLabel.text = text;
        self.badgeLabel.hidden = NO;
        self.badgeImageView.hidden = YES;
        [self refreshBadgeColors];
    }
    self.badgeContainer.hidden = !self.badgeConfigured || self.tab.tucked;
}

- (void)refreshBadgeColors {
    if (self.badgeLabel.hidden) return;
    UIColor *accent = ApolloThemeAccentColor() ?: [UIColor systemBlueColor];
    UIColor *resolved = [accent resolvedColorWithTraitCollection:self.traitCollection];
    self.badgeContainer.backgroundColor = resolved;
    self.badgeLabel.textColor = ApolloColorIsLight(resolved) ? [UIColor blackColor] : [UIColor whiteColor];
}

- (void)updateTuckAppearance {
    BOOL tucked = self.tab.tucked;
    // In a tucked pile only the FRONT sliver wears the chevron — the back
    // members peek below it as plain layered rims.
    self.chevronView.hidden = !tucked || (self.tab.stackID && self.tab.stackOrder > 0);
    self.alpha = tucked ? 0.88 : 1.0;
    // The ~21pt sliver has no room for a rim badge.
    self.badgeContainer.hidden = tucked || !self.badgeConfigured;
    if (!tucked) return;
    // Chevron points inward — the direction to pull the bubble back out. The
    // visible sliver is the bubble's inner-facing portion: left part for a
    // right-edge tuck, right part for a left-edge tuck.
    NSString *symbol = (self.tab.side > 0) ? @"chevron.compact.left" : @"chevron.compact.right";
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightBold];
    self.chevronView.image = [UIImage systemImageNamed:symbol withConfiguration:config];
    CGFloat x = (self.tab.side > 0) ? 0 : (kFTBubbleSize - kFTTuckVisibleWidth);
    self.chevronView.frame = CGRectMake(x, 0, kFTTuckVisibleWidth, kFTBubbleSize);
    [self bringSubviewToFront:self.chevronView];
    [self refreshAccessibility];
}

- (UIImage *)faceImage {
    if (!self.iconView.hidden) return self.iconView.image;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:self.iconContainer.bounds];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [self.iconContainer.layer renderInContext:context.CGContext];
    }];
}

- (void)refreshAccessibility {
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.accessibilityLabel = [NSString stringWithFormat:@"Floating tab: %@", self.tab.title ?: @"post"];
    self.accessibilityValue = self.tab.tucked ? @"hidden at screen edge"
                             : (self.tab.stackID ? @"in a stack" : nil);
    self.accessibilityHint = self.tab.stackID ? @"Double tap to fan the stack out"
                             : (self.tab.isFeed ? @"Double tap to open the feed" : @"Double tap to open the post");
}

// A tucked sliver is only ~21pt wide; accept touches a bit inward of the
// visible part so it stays comfortably tappable.
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (!self.tab.tucked) return [super pointInside:point withEvent:event];
    CGRect expanded = CGRectInset(self.bounds, -10, -4);
    return CGRectContainsPoint(expanded, point);
}

@end

// =============================================================================
// MARK: - Overlay window
// =============================================================================

// Passthrough window: only touches inside a bubble are consumed; everything
// else falls through to Apollo's own windows. Must never become key — the
// status-bar scroll-to-top tap only searches the KEY window's scroll views, so
// a full-screen overlay that steals key silently breaks scroll-to-top (the
// hard-won ApolloPiPWindow lesson).
// (Historical note: an earlier revision used UIContextMenuInteraction for the
// long-press. iOS 26 hosts the menu UI inside THIS window, where the
// passthrough hitTest made the visible menu untouchable — taps fell through
// to Apollo behind it. The hold-to-preview card below is tweak-drawn and
// display-only, so the passthrough filter stays simple: bubbles and nothing
// else.)
@interface ApolloFloatingTabsWindow : UIWindow
@property (nonatomic, strong) NSHashTable<UIView *> *interactiveViews;
@end

@implementation ApolloFloatingTabsWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit) return nil;
    for (UIView *candidate in self.interactiveViews) {
        if (!candidate.hidden && (hit == candidate || [hit isDescendantOfView:candidate])) return hit;
    }
    return nil;
}
- (BOOL)canBecomeKeyWindow {
    return NO;
}
@end

@interface ApolloFloatingTabsRootViewController : UIViewController
@property (nonatomic, copy) void (^onGeometryChange)(void);
@property (nonatomic, assign) CGSize lastLaidOutSize;
@property (nonatomic, assign) BOOL geometryChangeScheduled;
@end

@implementation ApolloFloatingTabsRootViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
}
- (void)apollo_notifyGeometryChange {
    if (self.geometryChangeScheduled) return;
    self.geometryChangeScheduled = YES;
    __weak __typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloFloatingTabsRootViewController *controller = weakSelf;
        if (!controller) return;
        controller.geometryChangeScheduled = NO;
        if (controller.onGeometryChange) controller.onGeometryChange();
    });
}
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    __weak __typeof(self) weakSelf = self;
    [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        [weakSelf apollo_notifyGeometryChange];
    }];
}
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self apollo_notifyGeometryChange];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (previous.horizontalSizeClass != self.traitCollection.horizontalSizeClass
        || previous.verticalSizeClass != self.traitCollection.verticalSizeClass) {
        [self apollo_notifyGeometryChange];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize size = self.view.bounds.size;
    if (CGSizeEqualToSize(size, self.lastLaidOutSize)) return;
    self.lastLaidOutSize = size;
    [self apollo_notifyGeometryChange];
}
@end

// =============================================================================
// MARK: - Controller
// =============================================================================

@interface ApolloFloatingTabsController : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, strong) NSMutableArray<ApolloFloatingTab *> *tabs;
@property (nonatomic, strong) NSMapTable<ApolloFloatingTab *, ApolloFloatingBubbleView *> *bubbles; // strong->strong
@property (nonatomic, strong) ApolloFloatingTabsWindow *window;
@property (nonatomic, strong) ApolloFloatingTabsRootViewController *rootViewController;
@property (nonatomic, strong) UIView *closeTarget;
@property (nonatomic, strong) UIImageView *closeTargetIcon;
// Live drag state
@property (nonatomic, strong) NSArray<ApolloFloatingTab *> *dragGroup;  // grabbed first
@property (nonatomic, strong) ApolloFloatingTab *magnetCandidate;
@property (nonatomic, assign) BOOL closeHovering;
@property (nonatomic, assign) BOOL openInFlight;
// Auto-regather: fanning a pile is a temporary spread — members not dragged
// away during the window spring back into the pile (see fanOutStack).
@property (nonatomic, strong) NSMutableArray<ApolloFloatingTab *> *regatherGroup;
@property (nonatomic, assign) NSInteger regatherSide;
@property (nonatomic, assign) CGFloat regatherYFrac;
@property (nonatomic, assign) NSUInteger regatherGeneration;
// Hold-to-preview state (one preview at a time; finger is down for its whole
// lifetime, so all of this is torn down on the gesture's end/cancel)
@property (nonatomic, strong) ApolloFloatingTab *previewTab;
@property (nonatomic, strong) UIView *previewDim;
@property (nonatomic, strong) UIView *previewCard;
@property (nonatomic, strong) UILabel *previewFooter;
@property (nonatomic, assign) CGPoint previewPressStart;
@property (nonatomic, assign) BOOL previewCommitArmed;
// Icon pipeline. Kept while an open tab uses them, not in an NSCache: that
// empties itself in the background, so the next change to the tabs would find
// no pictures and put letters on every bubble.
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIImage *> *icons;      // lowercased subreddit -> image
@property (nonatomic, strong) NSMutableSet<NSString *> *iconFetchesInFlight;
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIImage *> *thumbs;     // thumbnail URL -> image
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIImage *> *crestFaces; // crestKey -> composed crest-pair face
@property (nonatomic, strong) NSMutableSet<NSString *> *crestFetchesInFlight;   // crestKey
@property (nonatomic, strong) NSMutableSet<NSString *> *thumbFetchesInFlight;
@property (nonatomic, assign) BOOL didAttemptRestore;

+ (instancetype)shared;
+ (instancetype)sharedIfExists;
- (ApolloFloatingTab *)tabForLinkKey:(NSString *)linkKey;
- (void)addTabWithLinkKey:(NSString *)linkKey permalink:(NSString *)permalink title:(NSString *)title
                subreddit:(NSString *)subreddit thumbnailURL:(NSString *)thumbnailURL
           viewController:(UIViewController *)vc;
- (void)closeTabs:(NSArray<ApolloFloatingTab *> *)tabsToClose animated:(BOOL)animated;
- (void)closeAll;
- (void)refreshSnapshotForViewController:(UIViewController *)vc;
- (void)rememberSortForViewController:(UIViewController *)vc;
- (BOOL)refreshRememberedSortForTab:(ApolloFloatingTab *)tab;
- (void)adoptViewControllerIfTabbed:(UIViewController *)vc;
- (void)persist;
- (void)restoreSavedTabsIfNeeded;
- (void)showTabsOutside;
- (void)openTab:(ApolloFloatingTab *)tab;
- (void)dropSnapshots;
- (void)fanOutAllStacks;
// Shared drag pipeline (pan handler + sim debug bridge)
- (void)beginDragForTab:(ApolloFloatingTab *)tab;
- (void)updateDragWithGrabbedCenter:(CGPoint)center;
- (void)endDragAtCenter:(CGPoint)center velocity:(CGPoint)velocity;
// Shared hold-to-preview pipeline (long-press handler + sim debug bridge)
- (void)beginPreviewForTab:(ApolloFloatingTab *)tab atPoint:(CGPoint)point;
- (void)updatePreviewWithLocation:(CGPoint)location;
- (void)endPreviewCommitting:(BOOL)commit;
// Shared tap ladder (tap handler + sim debug bridge): reveal a tucked
// bubble/pile → fan a pile → open a single.
- (void)performTapOnTab:(ApolloFloatingTab *)tab;
@end

static ApolloFloatingTabsController *sFTController = nil;

@implementation ApolloFloatingTabsController

+ (instancetype)shared {
    if (!sFTController) sFTController = [[ApolloFloatingTabsController alloc] init];
    return sFTController;
}

// For teardown paths that must not lazily create the controller.
+ (instancetype)sharedIfExists {
    return sFTController;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _tabs = [NSMutableArray array];
    _bubbles = [NSMapTable strongToStrongObjectsMapTable];
    _icons = [NSMutableDictionary dictionary];
    _iconFetchesInFlight = [NSMutableSet set];
    _thumbs = [NSMutableDictionary dictionary];
    _thumbFetchesInFlight = [NSMutableSet set];
    _crestFaces = [NSMutableDictionary dictionary];
    _crestFetchesInFlight = [NSMutableSet set];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleMemoryWarning)
                                                 name:UIApplicationDidReceiveMemoryWarningNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleSceneActivation:)
                                                 name:UISceneDidActivateNotification
                                               object:nil];
    return self;
}

// Snapshots are disposable previews; the retained VCs are the feature and are
// deliberately NOT dropped (Apollo keeps whole nav stacks alive as a matter of
// course; eight kept feeds and threads measured about 150 MB).
- (void)handleMemoryWarning {
    [self dropSnapshots];
}

- (void)dropSnapshots {
    BOOL dropped = NO;
    for (ApolloFloatingTab *tab in self.tabs) {
        if (tab.snapshot) { tab.snapshot = nil; dropped = YES; }
    }
    if (dropped) ApolloLog(@"[FloatingTabs] Dropped preview snapshots (memory warning)");
}

// =============================================================================
// MARK: Window lifecycle
// =============================================================================

- (void)bindOverlayToPreferredScene {
    // Stay on the app window's scene so a full-size overlay cannot sit on
    // the inner Duo panel while ThemeableWindow is letterboxed on the cover
    // (or the other way around) and swallow hits on the unused chrome.
    UIWindow *appWindow = ApolloDeviceAppWindow();
    UIWindowScene *scene = appWindow.windowScene ?: ApolloDevicePreferredWindowScene();
    if (!self.window || !scene || self.window.windowScene == scene) return;
    self.window.windowScene = scene;
    ApolloLog(@"[FloatingTabs] Overlay rebound to scene %p", scene);
    [self layoutBubblesAnimated:NO];
}

- (void)handleSceneActivation:(NSNotification *)notification {
    if (self.tabs.count == 0 || !self.window) return;
    [self bindOverlayToPreferredScene];
    self.window.hidden = NO;
}

- (void)ensureWindow {
    if (self.window) {
        [self bindOverlayToPreferredScene];
        self.window.hidden = NO;
        return;
    }
    UIWindow *appWindow = ApolloDeviceAppWindow();
    UIWindowScene *scene = appWindow.windowScene ?: ApolloDevicePreferredWindowScene();
    ApolloFloatingTabsWindow *window;
    if (scene) {
        window = [[ApolloFloatingTabsWindow alloc] initWithWindowScene:scene];
    } else {
        // No scene yet (very early launch). Bind on UISceneDidActivate.
        // Do not size from UIScreen.mainScreen — that is the wrong panel
        // on a foldable / dual-display host.
        window = [[ApolloFloatingTabsWindow alloc] initWithFrame:CGRectZero];
        ApolloLog(@"[FloatingTabs] Overlay created without a scene; waiting to bind");
    }
    window.windowLevel = UIWindowLevelNormal + 50; // above app UI, below alerts/keyboard (PiP's slot)
    window.backgroundColor = [UIColor clearColor];
    window.interactiveViews = [NSHashTable weakObjectsHashTable];

    ApolloFloatingTabsRootViewController *rootVC = [[ApolloFloatingTabsRootViewController alloc] init];
    __weak __typeof(self) weakSelf = self;
    rootVC.onGeometryChange = ^{
        [weakSelf layoutBubblesAnimated:NO];
        if (weakSelf.closeTarget && !weakSelf.closeTarget.hidden) {
            weakSelf.closeTarget.center = [weakSelf closeTargetCenter];
        }
    };
    window.rootViewController = rootVC;

    self.window = window;
    self.rootViewController = rootVC;
    window.hidden = NO;
    ApolloLog(@"[FloatingTabs] Overlay window created (scene=%@)", scene ? @"yes" : @"no");
    for (UIWindow *candidate in ApolloAllWindows()) {
        if ([self syncOverlayAppearanceWithWindow:candidate]) break;
    }
}

// The overlay is its own UIWindow, so it follows the SYSTEM appearance while
// Apollo's window may be forced dark or light (Theme Manager › Light/Dark Mode
// set to manual, or a schedule). Everything on a bubble resolves against the
// bubble's traits — accent monogram, badge, the crest disc — so the overlay
// mirrors Apollo's window override, here at creation and from the
// setOverrideUserInterfaceStyle: hook below whenever Apollo changes it.
// Returns NO when `candidate` isn't Apollo's app window.
- (BOOL)syncOverlayAppearanceWithWindow:(UIWindow *)candidate {
    if (!self.window || candidate == self.window) return NO;
    if (!candidate.rootViewController || candidate.windowLevel != UIWindowLevelNormal) return NO;
    UIUserInterfaceStyle style = candidate.overrideUserInterfaceStyle;
    if (self.window.overrideUserInterfaceStyle != style) {
        self.window.overrideUserInterfaceStyle = style;
        ApolloLog(@"[FloatingTabs] Overlay appearance mirrors app window override=%ld", (long)style);
    }
    return YES;
}

- (void)tearDownWindowIfEmpty {
    if (self.tabs.count > 0 || !self.window) return;
    self.window.hidden = YES;
    self.window = nil;
    self.rootViewController = nil;
    self.closeTarget = nil;
    self.closeTargetIcon = nil;
    ApolloLog(@"[FloatingTabs] Overlay window torn down (no tabs left)");
}

// =============================================================================
// MARK: Tab CRUD
// =============================================================================

- (ApolloFloatingTab *)tabForLinkKey:(NSString *)linkKey {
    if (linkKey.length == 0) return nil;
    for (ApolloFloatingTab *tab in self.tabs) {
        if ([tab.linkKey isEqualToString:linkKey]) return tab;
    }
    return nil;
}

- (ApolloFloatingBubbleView *)bubbleForTab:(ApolloFloatingTab *)tab {
    return [self.bubbles objectForKey:tab];
}

- (ApolloFloatingTab *)tabForBubble:(UIView *)view {
    for (ApolloFloatingTab *tab in self.tabs) {
        if ([self.bubbles objectForKey:tab] == view) return tab;
    }
    return nil;
}

// Docks a new bubble at the first free default slot, so new ones stagger down
// instead of stacking invisibly on top of each other: five down the right edge,
// 0.14 of the screen apart starting at 0.30 (the fifth lands at 0.86, still
// above the dock clamp's bottom margin), then the same down the left edge.
- (void)dockNewTab:(ApolloFloatingTab *)newTab {
    for (NSInteger i = 0; i < 2 * kFTSlotsPerEdge; i++) {
        newTab.side = i < kFTSlotsPerEdge ? 1 : -1;
        newTab.yFrac = 0.30 + 0.14 * (CGFloat)(i % kFTSlotsPerEdge);
        BOOL taken = NO;
        for (ApolloFloatingTab *tab in self.tabs) {
            if (tab.side == newTab.side && fabs(tab.yFrac - newTab.yFrac) < 0.08) { taken = YES; break; }
        }
        if (!taken) return;
    }
    // Every slot is taken (bubbles parked between slots block two each): the last one it is.
}

- (void)addTabWithLinkKey:(NSString *)linkKey permalink:(NSString *)permalink title:(NSString *)title
                subreddit:(NSString *)subreddit thumbnailURL:(NSString *)thumbnailURL
           viewController:(UIViewController *)vc {
    if (linkKey.length == 0 || [self tabForLinkKey:linkKey] || self.tabs.count >= kFTMaxTabs) return;

    ApolloFloatingTab *tab = [[ApolloFloatingTab alloc] init];
    tab.linkKey = linkKey;
    tab.permalink = permalink ?: @"";
    tab.title = title ?: @"Post";
    tab.subreddit = subreddit ?: @"";
    tab.thumbnailURL = thumbnailURL ?: @"";
    tab.liveVC = vc;
    [self dockNewTab:tab];
    [self.tabs addObject:tab];

    [self installBubbleForTab:tab];
    [self resolveIconForTab:tab];
    [self resolveThumbnailForTab:tab];
    [self refreshAllIdentities];

    // Capture "where you left off" right now, while the post is on screen (the
    // presented menu/sheet lives in other windows / presentation containers,
    // so it never contaminates the snapshot).
    tab.snapshot = [self snapshotOfViewController:vc];

    // Fly-in at the dock point.
    ApolloFloatingBubbleView *bubble = [self bubbleForTab:tab];
    bubble.center = [self dockCenterForTab:tab];
    bubble.transform = CGAffineTransformMakeScale(0.2, 0.2);
    bubble.alpha = 0.0;
    [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.72 initialSpringVelocity:0.4
                        options:UIViewAnimationOptionAllowUserInteraction animations:^{
        bubble.transform = CGAffineTransformIdentity;
        bubble.alpha = 1.0;
    } completion:nil];
    ApolloFTHapticImpact(UIImpactFeedbackStyleMedium);

    [self persist];
    ApolloLog(@"[FloatingTabs] Added tab %@ (%@) — %lu/%d", linkKey,
              tab.isFeed ? @"feed" : [@"r/" stringByAppendingString:tab.subreddit], (unsigned long)self.tabs.count, (int)kFTMaxTabs);
}

// Shared by live creation and cold restore: bubble view + gestures + overlay
// bookkeeping (no animation, no snapshot, no persistence here).
- (void)installBubbleForTab:(ApolloFloatingTab *)tab {
    [self ensureWindow];
    ApolloFloatingBubbleView *bubble = [[ApolloFloatingBubbleView alloc] initWithTab:tab];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    pan.maximumNumberOfTouches = 1;
    pan.delegate = self;
    [bubble addGestureRecognizer:pan];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    tap.delegate = self;
    [bubble addGestureRecognizer:tap];

    // Hold-to-preview: a still press pops the snapshot card; moving early
    // fails this recognizer (default allowable movement) and the pan drags
    // instead, so drag vs preview disambiguate exactly like chat heads.
    UILongPressGestureRecognizer *press =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
    press.minimumPressDuration = 0.35;
    press.delegate = self;
    [bubble addGestureRecognizer:press];

    [self.rootViewController.view addSubview:bubble];
    [self.window.interactiveViews addObject:bubble];
    [self.bubbles setObject:bubble forKey:tab];
    [self refreshIdentityForTab:tab];
    [bubble updateTuckAppearance];
    [self applyZOrder];
}

- (void)closeTabs:(NSArray<ApolloFloatingTab *> *)tabsToClose animated:(BOOL)animated {
    if (tabsToClose.count == 0) return;
    for (ApolloFloatingTab *tab in tabsToClose) {
        ApolloFloatingBubbleView *bubble = [self bubbleForTab:tab];
        ApolloFTClearPendingSortForLinkKey(tab.linkKey);
        [self.tabs removeObject:tab];
        [self.bubbles removeObjectForKey:tab];
        if (!bubble) continue;
        if (animated) {
            [UIView animateWithDuration:0.22 animations:^{
                bubble.transform = CGAffineTransformMakeScale(0.1, 0.1);
                bubble.alpha = 0.0;
            } completion:^(BOOL finished) {
                [bubble removeFromSuperview];
            }];
        } else {
            [bubble removeFromSuperview];
        }
    }
    if (self.regatherGroup) {
        [self.regatherGroup removeObjectsInArray:tabsToClose];
        if (self.regatherGroup.count < 2) {
            self.regatherGroup = nil;
            self.regatherGeneration++;
        }
    }
    [self normalizeStacks];
    [self dropUnusedImages];
    [self refreshAllIdentities]; // a departing duplicate may clear collision badges
    [self layoutBubblesAnimated:animated];
    [self persist];
    if (self.tabs.count == 0) [self showTabsOutside];
    [self tearDownWindowIfEmpty];
    ApolloLog(@"[FloatingTabs] Closed %lu tab(s), %lu remain",
              (unsigned long)tabsToClose.count, (unsigned long)self.tabs.count);
}

- (void)closeAll {
    [self closeTabs:[self.tabs copy] animated:NO];
}

// =============================================================================
// MARK: Outside Apollo (ApolloFloatingTabsActivity.swift)
// =============================================================================

// Hands the open tabs to the Live Activity, newest first; none ends it. Leaving
// the app is the moment that matters, as iOS shows it only while Apollo is away.
- (void)showTabsOutside {
    if (!sFloatingPostTabsOutside) return;
    NSMutableArray<NSString *> *keys = [NSMutableArray array], *titles = [NSMutableArray array];
    NSMutableArray<UIImage *> *faces = [NSMutableArray array];
    for (ApolloFloatingTab *tab in self.tabs.reverseObjectEnumerator) {
        UIImage *face = [[self bubbleForTab:tab] faceImage];
        if (!face) continue;
        // "Rio Ave – Benfica": with room for a few words, "Match Thread:" says nothing.
        NSString *home = nil, *away = nil;
        BOOL match = !tab.isFeed && ApolloFTCrestTeamsFromTitle(tab.title, &home, &away);
        [keys addObject:tab.linkKey];
        [titles addObject:match ? [NSString stringWithFormat:@"%@ – %@", home, away] : (tab.title ?: @"")];
        [faces addObject:face];
    }
    [ApolloFloatingTabsActivity showWithKeys:keys titles:titles faces:faces];
}

// =============================================================================
// MARK: Snapshots
// =============================================================================

// Downscaled render of the live screen — the hold-to-preview card.
// 0.66 of point size at 1x keeps each snapshot ~1MB while staying readable in
// the (smaller-than-screen) preview.
- (UIImage *)snapshotOfViewController:(UIViewController *)vc {
    if (!vc || !vc.viewLoaded || !vc.view.window) return nil;
    CGSize size = vc.view.bounds.size;
    if (size.width < 50 || size.height < 50) return nil;
    CGSize scaled = CGSizeMake(floor(size.width * 0.66), floor(size.height * 0.66));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1.0;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:scaled format:format];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [vc.view drawViewHierarchyInRect:CGRectMake(0, 0, scaled.width, scaled.height) afterScreenUpdates:NO];
    }];
    return image;
}

- (void)refreshSnapshotForViewController:(UIViewController *)vc {
    if (!vc) return;
    for (ApolloFloatingTab *tab in self.tabs) {
        if (tab.liveVC == vc && [self liveScreenShowsTab:tab]) {
            UIImage *snap = [self snapshotOfViewController:vc];
            if (snap) tab.snapshot = snap;
            return;
        }
    }
}

// =============================================================================
// MARK: Remembered sort + screen adoption
// =============================================================================

// YES while the tab's live screen still shows what the tab is for. Always so
// for a post; a feed screen can have been sent to another subreddit by the jump
// bar, and then the tab lets go of it, so a tap opens the tab's own feed again.
- (BOOL)liveScreenShowsTab:(ApolloFloatingTab *)tab {
    if (!tab.liveVC) return NO;
    if (!tab.isFeed) return YES;
    NSString *shown = ApolloFTLinkKeyForVC(tab.liveVC);
    if (!shown || [shown isEqualToString:tab.linkKey]) return YES;
    ApolloLog(@"[FloatingTabs] Tab %@ let go of its screen, which now shows %@", tab.linkKey, shown);
    tab.liveVC = nil;
    return NO;
}

// The sort a tab's live screen is on, folded into the tab whenever the
// screen leaves view (and at persist time) so a cold reopen — after a relaunch
// or a memory-pressure drop — puts the thread back on it.
- (void)rememberSortForViewController:(UIViewController *)vc {
    if (!vc) return;
    for (ApolloFloatingTab *tab in self.tabs) {
        if (tab.liveVC != vc) continue;
        if ([self refreshRememberedSortForTab:tab]) [self persist];
        return;
    }
}

// YES when the tab's memory changed. A screen whose sort cannot be read (still
// loading, unknown layout) leaves the last memory alone.
- (BOOL)refreshRememberedSortForTab:(ApolloFloatingTab *)tab {
    if (![self liveScreenShowsTab:tab]) return NO;
    int64_t raw = 0;
    if (tab.isFeed) {
        int64_t time = 0;
        if (!ApolloReadOptionalEnumIvar(tab.liveVC, "currentSort", &raw) || !ApolloFTIsRealFeedSort(raw)) return NO;
        if (!ApolloReadOptionalEnumIvar(tab.liveVC, "currentTimeSort", &time) || !ApolloFTIsRealTimeSort(time)) time = 0;
        if (raw == tab.rememberedSort && time == tab.rememberedTimeSort) return NO;
        tab.rememberedSort = raw;
        tab.rememberedTimeSort = time;
        ApolloLog(@"[FloatingTabs] Tab %@ now remembers sort %lld/%lld", tab.linkKey, (long long)raw, (long long)time);
        return YES;
    }
    if (!ApolloCommentsVCReadCurrentSort(tab.liveVC, &raw) || !ApolloFTIsRealCommentSort(raw)) return NO;
    if (raw == tab.rememberedSort) return NO;
    tab.rememberedSort = raw;
    ApolloLog(@"[FloatingTabs] Tab %@ now remembers sort %@", tab.linkKey, ApolloCommentSortName(raw));
    return YES;
}

// A comments or feed screen that a tab is for just came on screen inside a
// navigation stack. Cold tabs (feed keeps, relaunch restores, memory-pressure drops) have
// no screen yet: this one becomes theirs, so the next bubble tap pops/pushes
// it back instead of re-routing the URL — sort, scroll position and collapsed
// comments all survive from here on. A tab whose retained screen is off-screen
// (popped but kept alive) moves to the new screen too: the post was reopened
// by other means and this is now "where you left it". A tab whose screen is
// still showing somewhere keeps it. The media-owned glass comments pane shares
// the class but is not "the post's screen" (see ApolloSwipeUpComments), and
// previews / detached instances have no navigation controller.
- (void)adoptViewControllerIfTabbed:(UIViewController *)vc {
    if (!vc || !vc.navigationController) return;
    if (ApolloSwipeCommentsIsPaneCommentsController(vc)) return;
    NSString *linkKey = ApolloFTLinkKeyForVC(vc);
    if (!linkKey) return;
    // A feed screen the jump bar moved leaves the tab it was opened for, so no
    // two tabs ever hold the same screen.
    for (ApolloFloatingTab *other in self.tabs) {
        if (other.liveVC == vc) [self liveScreenShowsTab:other];
    }
    ApolloFloatingTab *tab = [self tabForLinkKey:linkKey];
    if (!tab || tab.liveVC == vc) return;
    UIViewController *previous = tab.liveVC;
    if (previous && previous.viewLoaded && previous.view.window) return;
    tab.liveVC = vc;
    if (previous) tab.snapshot = nil;   // pictured the old screen; rebuilt when this one leaves view
    // The sort is not captured here: the screen's first fetch may still be in flight and
    // ApolloURLOpenCommentSort.xm can move it when that lands. It is read when the screen
    // leaves view and at persist time, both of which come after.
    ApolloLog(@"[FloatingTabs] Tab %@ adopted its %s screen", linkKey, previous ? "reopened" : "first");
}

// =============================================================================
// MARK: Bubble identity (post thumbnail / subreddit icon / badges)
// =============================================================================
// What a bubble looks like, in priority order:
//   1. Match thread: the two teams' crests, half and half, as the face + the
//      subreddit on the rim. They outrank a thumbnail, which on a club's match
//      post is usually that club's own logo. The crests come from the
//      subreddit's own flair emoji catalogue or r/soccer's
//      (ApolloFloatingTabsCrests.h), so no outside service is involved.
//      Resolved asynchronously; until (unless) they land the tab is treated
//      like any other post below.
//   2. Post thumbnail as the face + subreddit icon (or its letter) as the rim
//      badge — every tab reads distinctly even when several come from one
//      subreddit, and the badge keeps the community identity visible.
//   3. No thumbnail (text/NSFW/spoiler post): subreddit icon (or monogram) as
//      the face. If ANOTHER such tab shares the subreddit, each becomes a big
//      accent monogram of its post title's distinguishing letter with the
//      subreddit on the rim. The letter skips the words the colliding titles
//      share ("Match Thread:", "[Serious]", "Daily Discussion"), so two
//      r/soccer match threads read R / B instead of both wearing an M — see
//      ApolloFTBadgeLettersForTitles.
//   4. A feed tab always wears the subreddit's icon (or a letter) with "r/" on
//      the rim ("m/" for a multireddit): the badge says this one opens the
//      subreddit itself. A text post that would wear the same icon gets its
//      letter then, exactly as if another post shared it.
// Recomputed wholesale on every add/close/restore and image arrival —
// identity is derived state, never patched incrementally.

// First alphanumeric character of `word` (taken as a composed sequence, so an
// accented or non-BMP letter survives), uppercased; nil when the word has
// none ("|", "—", an emoji).
static NSString *ApolloFTWordInitial(NSString *word) {
    NSCharacterSet *alphanumerics = [NSCharacterSet alphanumericCharacterSet];
    NSUInteger index = 0;
    while (index < word.length) {
        NSRange range = [word rangeOfComposedCharacterSequenceAtIndex:index];
        NSString *character = [word substringWithRange:range];
        if ([character rangeOfCharacterFromSet:alphanumerics].location != NSNotFound) {
            return character.uppercaseString;
        }
        index = NSMaxRange(range);
    }
    return nil;
}

// One badge letter per member of a same-subreddit collision group. Titles are
// compared word by word: members that share an initial at `depth` are refined
// one word deeper until they split, so each badge is the first word that tells
// its tab apart from the others, never a prefix they all share:
//   "Match Thread: Real Madrid vs Inter" / "Match Thread: Bayern vs Chelsea"
//     → R / B   (not M / M)
//   "Match Thread: Real Madrid …" / "Post Match Thread: Real Madrid …"
//     → M / P   (a match thread and its post-match thread stay distinct)
//   "Match Thread: Real Madrid …" / "Match Thread: Real Sociedad …"
//     → M / S
// A title that runs out of words while the others continue keeps its first
// initial ("•" when it has none), so it still differs from the rest.
static void ApolloFTAssignBadgeLetters(NSArray<NSArray<NSString *> *> *initials,
                                       NSIndexSet *members, NSUInteger depth,
                                       NSMutableArray<NSString *> *letters) {
    // Partition members by their initial at `depth`; @"" = title exhausted.
    NSMutableDictionary<NSString *, NSMutableIndexSet *> *buckets = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *bucketOrder = [NSMutableArray array];
    [members enumerateIndexesUsingBlock:^(NSUInteger member, BOOL *stop) {
        NSArray<NSString *> *words = initials[member];
        NSString *key = depth < words.count ? words[depth] : @"";
        if (!buckets[key]) {
            buckets[key] = [NSMutableIndexSet indexSet];
            [bucketOrder addObject:key];
        }
        [buckets[key] addIndex:member];
    }];
    for (NSString *key in bucketOrder) {
        NSIndexSet *bucket = buckets[key];
        if (key.length > 0 && bucket.count > 1) {
            // Still tied on this word — split on the next one.
            ApolloFTAssignBadgeLetters(initials, bucket, depth + 1, letters);
            continue;
        }
        [bucket enumerateIndexesUsingBlock:^(NSUInteger member, BOOL *stop) {
            NSString *letter = key.length > 0 ? key : initials[member].firstObject;
            letters[member] = letter ?: @"•";
        }];
    }
}

static NSArray<NSString *> *ApolloFTBadgeLettersForTitles(NSArray<NSString *> *titles) {
    NSMutableArray<NSArray<NSString *> *> *initials = [NSMutableArray arrayWithCapacity:titles.count];
    NSMutableArray<NSString *> *letters = [NSMutableArray arrayWithCapacity:titles.count];
    NSCharacterSet *separators = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    for (NSString *title in titles) {
        NSMutableArray<NSString *> *words = [NSMutableArray array];
        for (NSString *word in [title componentsSeparatedByCharactersInSet:separators]) {
            NSString *initial = ApolloFTWordInitial(word);
            if (initial) [words addObject:initial];
        }
        [initials addObject:words];
        [letters addObject:@"•"];
    }
    if (titles.count > 0) {
        NSIndexSet *all = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, titles.count)];
        ApolloFTAssignBadgeLetters(initials, all, 0, letters);
    }
    return letters;
}

- (UIImage *)crestFaceForTab:(ApolloFloatingTab *)tab {
    return tab.crestKey.length > 0 ? self.crestFaces[tab.crestKey] : nil;
}

// A post that shows its SUBREDDIT as the face: no thumbnail and no crest pair
// (yet). Judged by stored URL / cached face, so nothing flickers mid-download.
- (BOOL)tabWearsSubredditFace:(ApolloFloatingTab *)tab {
    return tab.thumbnailURL.length == 0 && ![self crestFaceForTab:tab];
}

- (void)refreshIdentityForTab:(ApolloFloatingTab *)tab {
    ApolloFloatingBubbleView *bubble = [self bubbleForTab:tab];
    if (!bubble) return;
    NSString *subKey = tab.subreddit.lowercaseString;
    UIImage *subIcon = subKey.length > 0 ? self.icons[subKey] : nil;

    if (tab.isFeed) {
        // "r/name" / "m/name": the rim says which, the face is the name's.
        NSString *kind = [tab.title substringToIndex:MIN((NSUInteger)2, tab.title.length)];
        NSString *name = [tab.title substringFromIndex:kind.length];
        if ([name.lowercaseString hasPrefix:@"u_"] && name.length > 2) name = [name substringFromIndex:2];
        bubble.monogramOverride = name.length > 0
            ? [name substringWithRange:[name rangeOfComposedCharacterSequenceAtIndex:0]] : nil;
        [bubble applyMonogramColors];
        [bubble applyMainImage:subIcon]; // nil → monogram
        [bubble applyBadgeImage:nil text:kind];
        return;
    }

    UIImage *own = [self crestFaceForTab:tab];
    if (!own) {
        [self resolveCrestsForTab:tab]; // no-op unless unresolved (or its images failed)
        if (tab.thumbnailURL.length > 0) own = self.thumbs[tab.thumbnailURL];
    }
    if (own) {
        bubble.monogramOverride = nil;
        [bubble applyMonogramColors];
        [bubble applyMainImage:own];
        NSString *subInitial = subKey.length > 0 ? [subKey substringToIndex:1] : @"r";
        [bubble applyBadgeImage:subIcon initial:(subIcon ? nil : subInitial)];
        return;
    }

    // Collision group = every post that wears this subreddit's face. The
    // subreddit's own tab always does, and never gives it up.
    NSMutableArray<ApolloFloatingTab *> *group = [NSMutableArray array];
    BOOL subredditTabbed = NO;
    for (ApolloFloatingTab *other in self.tabs) {
        if (![other.subreddit.lowercaseString isEqualToString:subKey]) continue;
        if (other.isFeed) subredditTabbed = YES;
        else if ([self tabWearsSubredditFace:other]) [group addObject:other];
    }
    if (![group containsObject:tab]) [group addObject:tab]; // refreshed before joining the roster
    if (group.count == 1 && !subredditTabbed) {
        // Alone: the subreddit icon (or monogram) IS the identity.
        bubble.monogramOverride = nil;
        [bubble applyMonogramColors];
        [bubble applyMainImage:subIcon]; // nil → monogram
        [bubble applyBadgeImage:nil initial:nil];
        return;
    }
    // Several tabs of one sub: the group's titles are lettered together
    // (ApolloFTBadgeLettersForTitles) and each tab's distinguishing letter
    // becomes its FACE — a big accent monogram — while the subreddit moves
    // to the rim badge, exactly the thumbnail layout (unique face, community
    // on the rim). A tiny badge letter on identical icons read as twins.
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:group.count];
    for (ApolloFloatingTab *member in group) [titles addObject:member.title ?: @""];
    bubble.monogramOverride = ApolloFTBadgeLettersForTitles(titles)[[group indexOfObject:tab]];
    [bubble applyMonogramColors];
    [bubble applyMainImage:nil]; // monogram face
    NSString *subInitial = subKey.length > 0 ? [subKey substringToIndex:1] : @"r";
    [bubble applyBadgeImage:subIcon initial:(subIcon ? nil : subInitial)];
}

// Forgets the pictures no open tab wears.
- (void)dropUnusedImages {
    NSMutableSet<NSString *> *used = [NSMutableSet set];
    for (ApolloFloatingTab *tab in self.tabs) {
        for (NSString *key in @[tab.subreddit.lowercaseString ?: @"", tab.thumbnailURL ?: @"", tab.crestKey ?: @""]) [used addObject:key];
    }
    for (NSMutableDictionary<NSString *, UIImage *> *images in @[self.icons, self.thumbs, self.crestFaces]) {
        for (NSString *key in images.allKeys) if (![used containsObject:key]) [images removeObjectForKey:key];
    }
}

- (void)refreshAllIdentities {
    for (ApolloFloatingTab *tab in self.tabs) [self refreshIdentityForTab:tab];
}

// Match-thread crests: title → two sides → a flair emoji catalogue that has
// both → two crest PNGs → one composed face. Every step is a no-op once
// it has a verdict; a network failure leaves the tab retryable (next identity
// refresh, within kFTCrestMaxAttempts) rather than caching "no crests".
- (void)resolveCrestsForTab:(ApolloFloatingTab *)tab {
    if (tab.crestState == ApolloFTCrestStateMatched) {
        [self fetchCrestPairForTab:tab]; // the images failed last time
        return;
    }
    if (tab.crestState != ApolloFTCrestStateUnresolved || tab.crestAttempts >= kFTCrestMaxAttempts) return;
    NSString *home = nil, *away = nil;
    if (!ApolloFTCrestTeamsFromTitle(tab.title, &home, &away)) {
        tab.crestState = ApolloFTCrestStateNone; // not a match thread — final, and free to decide
        return;
    }
    tab.crestState = ApolloFTCrestStatePending;
    tab.crestAttempts++;
    [self lookUpCrestsForTab:tab home:home away:away
                inSubreddits:ApolloFTCrestCatalogueSubreddits(tab.subreddit, home, away) missed:NO];
}

// Tries one catalogue after another until one has both sides; a pair is never
// mixed from two. `missed` = an earlier one couldn't be read, so running out of
// catalogues is not a verdict.
- (void)lookUpCrestsForTab:(ApolloFloatingTab *)tab home:(NSString *)home away:(NSString *)away
              inSubreddits:(NSArray<NSString *> *)subreddits missed:(BOOL)missed {
    NSString *subreddit = subreddits.firstObject;
    if (!subreddit) {
        tab.crestState = missed ? ApolloFTCrestStateUnresolved : ApolloFTCrestStateNone;
        return;
    }
    // Weak on both sides: a closed tab (or a torn-down controller) must not be
    // kept alive by a slow catalogue fetch, and a verdict for a gone tab is moot.
    __weak __typeof(self) weakSelf = self;
    __weak ApolloFloatingTab *weakTab = tab;
    ApolloUserFlairEnsureEmojisForSubreddit(subreddit, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            __typeof(self) strongSelf = weakSelf;
            ApolloFloatingTab *tab = weakTab;
            if (!strongSelf || !tab) return;
            NSArray<NSDictionary<NSString *, NSString *> *> *catalogue = ApolloUserFlairCachedEmojisForSubreddit(subreddit);
            NSString *homeName = nil, *awayName = nil;
            NSString *homeURL = ApolloFTCrestURLForTeam(home, subreddit, tab.subreddit, catalogue, &homeName);
            NSString *awayURL = ApolloFTCrestURLForTeam(away, subreddit, tab.subreddit, catalogue, &awayName);
            if (homeURL.length == 0 || awayURL.length == 0) {
                // An empty list is one that couldn't be read (offline, or the fetch failed).
                if (catalogue.count == 0) {
                    ApolloLog(@"[FloatingTabs] Crests: no flair emoji catalogue for r/%@ (attempt %ld)",
                              subreddit, (long)tab.crestAttempts);
                } else {
                    ApolloLog(@"[FloatingTabs] Crests: r/%@ \"%@\" → %@, \"%@\" → %@",
                              subreddit, home, homeName ?: @"no crest", away, awayName ?: @"no crest");
                }
                [strongSelf lookUpCrestsForTab:tab home:home away:away
                                  inSubreddits:[subreddits subarrayWithRange:NSMakeRange(1, subreddits.count - 1)]
                                        missed:missed || catalogue.count == 0];
                return;
            }
            tab.crestURLs = @[homeURL, awayURL];
            tab.crestKey = [NSString stringWithFormat:@"%@|%@", homeURL, awayURL];
            tab.crestState = ApolloFTCrestStateMatched;
            ApolloLog(@"[FloatingTabs] Crests: r/%@ %@ / %@", subreddit, homeName, awayName);
            if (strongSelf.crestFaces[tab.crestKey]) {
                [strongSelf refreshAllIdentities]; // same fixture as another tab — face already composed
                return;
            }
            [strongSelf fetchCrestPairForTab:tab];
        });
    });
}

- (void)fetchCrestPairForTab:(ApolloFloatingTab *)tab {
    NSString *key = tab.crestKey;
    if (key.length == 0 || tab.crestURLs.count != 2) return;
    if (self.crestFaces[key] || [self.crestFetchesInFlight containsObject:key]) return;
    if (tab.crestAttempts >= kFTCrestMaxAttempts) return;
    NSURL *homeURL = [NSURL URLWithString:tab.crestURLs[0]];
    NSURL *awayURL = [NSURL URLWithString:tab.crestURLs[1]];
    if (!homeURL || !awayURL) { tab.crestState = ApolloFTCrestStateNone; return; }
    tab.crestAttempts++;
    [self.crestFetchesInFlight addObject:key];

    // Two bounded downloads, composed once both have landed (main queue). A
    // failure just drops the in-flight mark: the state stays Matched, so the
    // next identity refresh retries within the attempt cap, and nothing
    // re-triggers a refresh here (no failure loop).
    __block UIImage *homeImage = nil, *awayImage = nil;
    __block NSUInteger remaining = 2;
    __weak __typeof(self) weakSelf = self;
    __weak ApolloFloatingTab *weakTab = tab;
    void (^landed)(void) = ^{
        if (--remaining > 0) return;
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.crestFetchesInFlight removeObject:key];
        UIImage *face = (homeImage && awayImage) ? ApolloFTCrestPairFace(homeImage, awayImage, kFTBubbleSize) : nil;
        if (!face) {
            ApolloLog(@"[FloatingTabs] Crests: image fetch failed (attempt %ld)", (long)weakTab.crestAttempts);
            return;
        }
        strongSelf.crestFaces[key] = face;
        [strongSelf refreshAllIdentities];
    };
    ApolloBoundedDataCompletion homeDone = ^(NSData *data, __unused NSHTTPURLResponse *response, __unused NSError *error) {
        homeImage = data ? [UIImage imageWithData:data] : nil;
        landed();
    };
    ApolloBoundedDataCompletion awayDone = ^(NSData *data, __unused NSHTTPURLResponse *response, __unused NSError *error) {
        awayImage = data ? [UIImage imageWithData:data] : nil;
        landed();
    };
    ApolloStartBoundedDataRequest([NSURLRequest requestWithURL:homeURL], 2 * 1024 * 1024, nil,
                                  dispatch_get_main_queue(), homeDone);
    ApolloStartBoundedDataRequest([NSURLRequest requestWithURL:awayURL], 2 * 1024 * 1024, nil,
                                  dispatch_get_main_queue(), awayDone);
}

- (void)resolveIconForTab:(ApolloFloatingTab *)tab {
    NSString *key = tab.subreddit.lowercaseString;
    if (key.length == 0 || self.icons[key]) return;
    if ([self.iconFetchesInFlight containsObject:key]) return;
    [self.iconFetchesInFlight addObject:key];

    __weak __typeof(self) weakSelf = self;
    [[ApolloSubredditInfoCache sharedCache] requestInfoForSubreddit:tab.subreddit
                                                         completion:^(ApolloSubredditInfo *info) {
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSURL *iconURL = info.iconURL;
        if (!iconURL) {
            [strongSelf.iconFetchesInFlight removeObject:key];
            return; // monogram stays — perfectly fine end state
        }
        NSURLRequest *request = [NSURLRequest requestWithURL:iconURL];
        ApolloStartBoundedDataRequest(request, 4 * 1024 * 1024, nil, nil,
                                      ^(NSData *data, NSHTTPURLResponse *response, NSError *error) {
            __typeof(self) innerSelf = weakSelf;
            if (!innerSelf) return;
            [innerSelf.iconFetchesInFlight removeObject:key];
            UIImage *image = data ? [UIImage imageWithData:data] : nil;
            if (!image) return;
            innerSelf.icons[key] = image;
            [innerSelf refreshAllIdentities];
        });
    }];
}

- (void)resolveThumbnailForTab:(ApolloFloatingTab *)tab {
    NSString *urlString = tab.thumbnailURL;
    if (urlString.length == 0 || self.thumbs[urlString]) return;
    if ([self.thumbFetchesInFlight containsObject:urlString]) return;
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return;
    [self.thumbFetchesInFlight addObject:urlString];

    __weak __typeof(self) weakSelf = self;
    NSURLRequest *request = [NSURLRequest requestWithURL:url];
    ApolloStartBoundedDataRequest(request, 4 * 1024 * 1024, nil, nil,
                                  ^(NSData *data, NSHTTPURLResponse *response, NSError *error) {
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.thumbFetchesInFlight removeObject:urlString];
        UIImage *image = data ? [UIImage imageWithData:data] : nil;
        if (!image) return; // face falls back to the subreddit icon
        strongSelf.thumbs[urlString] = image;
        [strongSelf refreshAllIdentities];
    });
}

// =============================================================================
// MARK: Dock geometry & layout
// =============================================================================

- (NSArray<ApolloFloatingTab *> *)tabsInStack:(NSString *)stackID {
    if (stackID.length == 0) return @[];
    NSMutableArray *members = [NSMutableArray array];
    for (ApolloFloatingTab *tab in self.tabs) {
        if ([tab.stackID isEqualToString:stackID]) [members addObject:tab];
    }
    [members sortUsingComparator:^NSComparisonResult(ApolloFloatingTab *a, ApolloFloatingTab *b) {
        if (a.stackOrder == b.stackOrder) return NSOrderedSame;
        return a.stackOrder < b.stackOrder ? NSOrderedAscending : NSOrderedDescending;
    }];
    return members;
}

// Single-member "stacks" dissolve; surviving members get dense orders.
- (void)normalizeStacks {
    NSMutableSet<NSString *> *stackIDs = [NSMutableSet set];
    for (ApolloFloatingTab *tab in self.tabs) {
        if (tab.stackID) [stackIDs addObject:tab.stackID];
    }
    for (NSString *stackID in stackIDs) {
        NSArray<ApolloFloatingTab *> *members = [self tabsInStack:stackID];
        if (members.count <= 1) {
            for (ApolloFloatingTab *tab in members) { tab.stackID = nil; tab.stackOrder = 0; }
        } else {
            NSInteger order = 0;
            for (ApolloFloatingTab *tab in members) { tab.stackOrder = order++; }
        }
    }
}

- (CGPoint)dockCenterForTab:(ApolloFloatingTab *)tab {
    UIView *container = self.rootViewController.view;
    CGRect bounds = container.bounds;
    UIEdgeInsets insets = ApolloDeviceChromeInsetsForView(container);
    CGFloat r = kFTBubbleSize / 2.0;

    CGFloat minY = insets.top + kFTEdgeMargin + r;
    CGFloat maxY = bounds.size.height - insets.bottom - kFTEdgeMargin - r;

    CGFloat y = tab.yFrac * bounds.size.height;
    NSInteger depth = 0;
    if (tab.stackID) {
        NSArray<ApolloFloatingTab *> *members = [self tabsInStack:tab.stackID];
        depth = tab.stackOrder;
        // Clamp the ANCHOR so the whole pile (front + peeking backs) fits.
        CGFloat peek = ApolloFTStackPeek(members.count);
        CGFloat pileMaxY = maxY - (CGFloat)(members.count - 1) * peek;
        y = MAX(minY, MIN(pileMaxY, y)) + (CGFloat)depth * peek;
    } else {
        y = MAX(minY, MIN(maxY, y));
    }

    CGFloat x;
    if (tab.tucked) {
        // Sliver stays in the scene's usable band (not under a hinge strip).
        x = (tab.side < 0) ? (insets.left + kFTTuckVisibleWidth - r)
                           : (bounds.size.width - insets.right - kFTTuckVisibleWidth + r);
    } else {
        x = (tab.side < 0) ? (insets.left + kFTEdgeMargin + r)
                           : (bounds.size.width - insets.right - kFTEdgeMargin - r);
    }
    return CGPointMake(x, y);
}

- (void)applyZOrder {
    // hitTest walks subviews in reverse order (zPosition is rendering-only!),
    // so subview order and zPosition are maintained together: pile fronts and
    // later tabs end up on top.
    NSArray<ApolloFloatingTab *> *sorted = [self.tabs sortedArrayUsingComparator:
        ^NSComparisonResult(ApolloFloatingTab *a, ApolloFloatingTab *b) {
        // Higher priority = later subview = topmost. Stack backs sink.
        NSInteger pa = 100 - a.stackOrder * 10;
        NSInteger pb = 100 - b.stackOrder * 10;
        if (pa == pb) return NSOrderedSame;
        return pa < pb ? NSOrderedAscending : NSOrderedDescending;
    }];
    for (ApolloFloatingTab *tab in sorted) {
        ApolloFloatingBubbleView *bubble = [self bubbleForTab:tab];
        if (!bubble) continue;
        [self.rootViewController.view bringSubviewToFront:bubble];
        bubble.layer.zPosition = 100 - tab.stackOrder;
    }
    // The close target renders above bubbles while shown.
    if (self.closeTarget) {
        [self.rootViewController.view bringSubviewToFront:self.closeTarget];
        self.closeTarget.layer.zPosition = 500;
    }
}

- (void)layoutBubblesAnimated:(BOOL)animated {
    [self applyZOrder];
    void (^apply)(void) = ^{
        for (ApolloFloatingTab *tab in self.tabs) {
            if ([self.dragGroup containsObject:tab]) continue; // never fight the finger
            ApolloFloatingBubbleView *bubble = [self bubbleForTab:tab];
            if (!bubble) continue;
            bubble.center = [self dockCenterForTab:tab];
            CGFloat scale = tab.stackID ? MAX(0.80, 1.0 - 0.07 * (CGFloat)tab.stackOrder) : 1.0;
            bubble.transform = CGAffineTransformMakeScale(scale, scale);
        }
    };
    for (ApolloFloatingTab *tab in self.tabs) {
        [[self bubbleForTab:tab] updateTuckAppearance];
        [[self bubbleForTab:tab] refreshAccessibility];
        [self refreshAccessibilityActionsForTab:tab];
    }
    if (animated) {
        [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.3
                            options:UIViewAnimationOptionAllowUserInteraction animations:apply completion:nil];
    } else {
        apply();
    }
}

// VoiceOver can't drag onto the ✕ or hold-and-slide, so every gesture gets a
// custom-action equivalent on the bubble itself.
- (void)refreshAccessibilityActionsForTab:(ApolloFloatingTab *)tab {
    ApolloFloatingBubbleView *bubble = [self bubbleForTab:tab];
    if (!bubble) return;
    __weak __typeof(self) weakSelf = self;
    NSString *linkKey = tab.linkKey;
    NSMutableArray<UIAccessibilityCustomAction *> *actions = [NSMutableArray array];
    [actions addObject:[[UIAccessibilityCustomAction alloc] initWithName:(tab.isFeed ? @"Open Feed" : @"Open Post")
                                                           actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
        ApolloFloatingTab *live = [weakSelf tabForLinkKey:linkKey];
        if (live) [weakSelf openTab:live];
        return live != nil;
    }]];
    if (tab.stackID) {
        [actions addObject:[[UIAccessibilityCustomAction alloc] initWithName:@"Fan Out Stack"
                                                               actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
            ApolloFloatingTab *live = [weakSelf tabForLinkKey:linkKey];
            if (live.stackID) [weakSelf fanOutStack:live.stackID];
            return live.stackID == nil;
        }]];
    }
    [actions addObject:[[UIAccessibilityCustomAction alloc] initWithName:@"Close Tab"
                                                           actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
        ApolloFloatingTab *live = [weakSelf tabForLinkKey:linkKey];
        if (live) [weakSelf closeTabs:@[live] animated:YES];
        return live != nil;
    }]];
    bubble.accessibilityCustomActions = actions;
}

// =============================================================================
// MARK: Close target (drag-to-✕)
// =============================================================================

- (void)ensureCloseTarget {
    if (self.closeTarget) return;
    UIView *target = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kFTCloseTargetSize, kFTCloseTargetSize)];
    target.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.72];
    target.layer.cornerRadius = kFTCloseTargetSize / 2.0;
    target.layer.borderWidth = 1.5;
    target.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.85].CGColor;
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"xmark" withConfiguration:config]];
    icon.tintColor = [UIColor whiteColor];
    icon.center = CGPointMake(kFTCloseTargetSize / 2.0, kFTCloseTargetSize / 2.0);
    [target addSubview:icon];
    target.hidden = YES;
    target.isAccessibilityElement = NO;
    [self.rootViewController.view addSubview:target];
    self.closeTarget = target;
    self.closeTargetIcon = icon;
}

- (CGPoint)closeTargetCenter {
    UIView *container = self.rootViewController.view;
    CGRect bounds = container.bounds;
    UIEdgeInsets insets = ApolloDeviceChromeInsetsForView(container);
    CGFloat usableWidth = bounds.size.width - insets.left - insets.right;
    return CGPointMake(insets.left + usableWidth / 2.0,
                       bounds.size.height - insets.bottom - 64.0);
}

- (void)showCloseTarget {
    [self ensureCloseTarget];
    self.closeTarget.center = CGPointMake([self closeTargetCenter].x, [self closeTargetCenter].y + 30);
    self.closeTarget.alpha = 0.0;
    self.closeTarget.transform = CGAffineTransformIdentity;
    self.closeTarget.hidden = NO;
    [self applyZOrder];
    [UIView animateWithDuration:0.25 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.closeTarget.alpha = 1.0;
        self.closeTarget.center = [self closeTargetCenter];
    } completion:nil];
}

- (void)hideCloseTarget {
    if (!self.closeTarget || self.closeTarget.hidden) return;
    UIView *target = self.closeTarget;
    [UIView animateWithDuration:0.2 animations:^{
        target.alpha = 0.0;
        target.center = CGPointMake(target.center.x, target.center.y + 30);
    } completion:^(BOOL finished) {
        target.hidden = YES;
    }];
}

- (void)setCloseHoverHighlighted:(BOOL)highlighted {
    if (self.closeHovering == highlighted) return;
    self.closeHovering = highlighted;
    ApolloFTHapticImpact(UIImpactFeedbackStyleLight);
    [UIView animateWithDuration:0.18 animations:^{
        self.closeTarget.transform = highlighted
            ? CGAffineTransformMakeScale(1.28, 1.28) : CGAffineTransformIdentity;
        self.closeTarget.backgroundColor = highlighted
            ? [UIColor colorWithRed:0.85 green:0.12 blue:0.12 alpha:0.85]
            : [UIColor colorWithWhite:0.08 alpha:0.72];
    }];
}

// =============================================================================
// MARK: Drag pipeline (pan gesture + sim debug bridge share these)
// =============================================================================

- (void)beginDragForTab:(ApolloFloatingTab *)tab {
    // Grabbing any pile member drags the whole pile, grabbed-first so it
    // becomes the pile front on release.
    NSMutableArray<ApolloFloatingTab *> *group = [NSMutableArray arrayWithObject:tab];
    if (tab.stackID) {
        for (ApolloFloatingTab *member in [self tabsInStack:tab.stackID]) {
            if (member != tab) [group addObject:member];
        }
    }
    self.dragGroup = group;
    self.magnetCandidate = nil;
    self.closeHovering = NO;

    // Dragging a just-fanned member is the "keep this one out" gesture — it
    // leaves the pending regather; the untouched rest still spring back.
    if (self.regatherGroup) {
        [self.regatherGroup removeObjectsInArray:group];
        if (self.regatherGroup.count < 2) {
            self.regatherGroup = nil;
            self.regatherGeneration++;
        }
    }

    ApolloFloatingBubbleView *bubble = [self bubbleForTab:tab];
    bubble.layer.zPosition = 300;
    [self.rootViewController.view bringSubviewToFront:bubble];
    // A tucked bubble (or pile — every member shares tuck state) un-tucks
    // into the hand; the dock state is committed on release.
    for (ApolloFloatingTab *member in group) {
        if (member.tucked) {
            member.tucked = NO;
            [[self bubbleForTab:member] updateTuckAppearance];
        }
    }
    [UIView animateWithDuration:0.15 animations:^{
        bubble.transform = CGAffineTransformIdentity;
        bubble.alpha = 1.0;
    }];
    [self showCloseTarget];
}

- (void)updateDragWithGrabbedCenter:(CGPoint)center {
    if (self.dragGroup.count == 0) return;
    ApolloFloatingTab *grabbed = self.dragGroup.firstObject;
    ApolloFloatingBubbleView *grabbedBubble = [self bubbleForTab:grabbed];
    grabbedBubble.center = center;

    // Pile followers chase the leader with an exponential lag — the classic
    // springy chat-heads trail, computed per pan event (no display link).
    NSInteger depth = 1;
    CGFloat peek = ApolloFTStackPeek(self.dragGroup.count);
    for (NSUInteger i = 1; i < self.dragGroup.count; i++) {
        ApolloFloatingTab *follower = self.dragGroup[i];
        ApolloFloatingBubbleView *bubble = [self bubbleForTab:follower];
        CGPoint target = CGPointMake(center.x, center.y + (CGFloat)depth * peek);
        CGPoint current = bubble.center;
        bubble.center = CGPointMake(current.x + (target.x - current.x) * 0.45,
                                    current.y + (target.y - current.y) * 0.45);
        depth++;
    }

    // Drop-to-close hover?
    BOOL overClose = NO;
    if (self.closeTarget && !self.closeTarget.hidden) {
        CGPoint closeCenter = [self closeTargetCenter];
        CGFloat dx = center.x - closeCenter.x, dy = center.y - closeCenter.y;
        overClose = sqrt(dx * dx + dy * dy) <= kFTCloseHitRadius;
    }
    [self setCloseHoverHighlighted:overClose];

    // Magnet "will attach" hint: nearest resting bubble within radius swells.
    ApolloFloatingTab *candidate = nil;
    if (sFloatingPostTabsMagnet && !overClose) {
        CGFloat best = kFTMagnetRadius;
        for (ApolloFloatingTab *other in self.tabs) {
            if ([self.dragGroup containsObject:other]) continue;
            if (other.stackID && other.stackOrder != 0) continue; // pile representative = front
            ApolloFloatingBubbleView *bubble = [self bubbleForTab:other];
            CGFloat dx = center.x - bubble.center.x, dy = center.y - bubble.center.y;
            CGFloat distance = sqrt(dx * dx + dy * dy);
            if (distance < best) { best = distance; candidate = other; }
        }
    }
    if (candidate != self.magnetCandidate) {
        ApolloFloatingBubbleView *oldBubble = [self bubbleForTab:self.magnetCandidate];
        ApolloFloatingBubbleView *newBubble = [self bubbleForTab:candidate];
        self.magnetCandidate = candidate;
        if (candidate) ApolloFTHapticImpact(UIImpactFeedbackStyleLight);
        [UIView animateWithDuration:0.18 animations:^{
            if (oldBubble) oldBubble.transform = CGAffineTransformIdentity;
            if (newBubble) newBubble.transform = CGAffineTransformMakeScale(1.14, 1.14);
        }];
    }
}

- (void)endDragAtCenter:(CGPoint)center velocity:(CGPoint)velocity {
    NSArray<ApolloFloatingTab *> *group = self.dragGroup;
    ApolloFloatingTab *candidate = self.magnetCandidate;
    BOOL wasCloseHovering = self.closeHovering;
    self.dragGroup = nil;
    self.magnetCandidate = nil;
    self.closeHovering = NO;
    [self hideCloseTarget];
    if (group.count == 0) return;
    ApolloFloatingTab *grabbed = group.firstObject;

    // 1) Dropped on the ✕ → close the dragged tab / whole dragged pile.
    if (wasCloseHovering) {
        CGPoint closeCenter = [self closeTargetCenter];
        for (ApolloFloatingTab *tab in group) {
            ApolloFloatingBubbleView *bubble = [self bubbleForTab:tab];
            [UIView animateWithDuration:0.18 animations:^{ bubble.center = closeCenter; }];
        }
        ApolloFTHapticImpact(UIImpactFeedbackStyleHeavy);
        [self closeTabs:group animated:YES];
        return;
    }

    // 2) Magnet join: dragged bubble/pile clicks onto the candidate's pile.
    if (candidate) {
        [[self bubbleForTab:candidate] setTransform:CGAffineTransformIdentity];
        [self joinDragGroup:group ontoTab:candidate];
        return;
    }

    UIView *container = self.rootViewController.view;
    CGRect bounds = container.bounds;
    UIEdgeInsets insets = ApolloDeviceChromeInsetsForView(container);
    CGFloat speed = sqrt(velocity.x * velocity.x + velocity.y * velocity.y);
    CGPoint projected = center;
    if (speed >= kFTFlingVelocityThreshold) {
        projected.x += ApolloFTProjectOffset(velocity.x);
        projected.y += ApolloFTProjectOffset(velocity.y);
    }

    // 3) Tuck intent (singles AND piles — a tucked pile renders as layered
    //    slivers via the stack peek offset, chevron on the front only):
    //    physically dragged past the edge, or a decisive horizontally-dominant
    //    outward fling.
    BOOL tucked = NO;
    NSInteger side;
    {
        BOOL horizontalFling = fabs(velocity.x) > kFTTuckVelocityThreshold && fabs(velocity.x) > fabs(velocity.y);
        if (center.x < 0 || (projected.x < 0 && horizontalFling && velocity.x < 0)) {
            tucked = YES;
        } else if (center.x > bounds.size.width
                   || (projected.x > bounds.size.width && horizontalFling && velocity.x > 0)) {
            tucked = YES;
        }
    }

    // 4) Dock: chat heads always live on an edge — snap to the nearer
    //    usable edge (scene mid-point, not a hinge strip).
    CGFloat usableMidX = insets.left + (bounds.size.width - insets.left - insets.right) / 2.0;
    side = (projected.x < usableMidX) ? -1 : 1;
    CGFloat yFrac = projected.y / MAX(1.0, bounds.size.height);

    for (ApolloFloatingTab *tab in group) {
        tab.side = side;
        tab.yFrac = yFrac;
        tab.tucked = tucked;
    }

    // 5) Magnet OFF anti-overlap: an untucked single released on top of
    //    another resting bubble on the same edge nudges down so nothing hides.
    if (!sFloatingPostTabsMagnet && group.count == 1 && !tucked) {
        for (ApolloFloatingTab *other in self.tabs) {
            if (other == grabbed || other.side != side || other.tucked) continue;
            if (fabs(other.yFrac - grabbed.yFrac) * bounds.size.height < kFTBubbleSize) {
                grabbed.yFrac = other.yFrac + (kFTBubbleSize + 8.0) / bounds.size.height;
            }
        }
    }

    if (tucked) ApolloFTHapticImpact(UIImpactFeedbackStyleMedium);
    [self layoutBubblesAnimated:YES];
    [self persist];
}

// The dragged group lands at the front of the target's pile (or forms a new
// one), adopting the target's dock — the "click together" moment.
- (void)joinDragGroup:(NSArray<ApolloFloatingTab *> *)group ontoTab:(ApolloFloatingTab *)target {
    NSString *stackID = target.stackID ?: [[NSUUID UUID] UUIDString];
    NSArray<ApolloFloatingTab *> *existing = target.stackID ? [self tabsInStack:target.stackID] : @[target];

    NSMutableArray<ApolloFloatingTab *> *newOrder = [NSMutableArray arrayWithArray:group];
    for (ApolloFloatingTab *tab in existing) {
        if (![newOrder containsObject:tab]) [newOrder addObject:tab];
    }
    NSInteger order = 0;
    for (ApolloFloatingTab *tab in newOrder) {
        tab.stackID = stackID;
        tab.stackOrder = order++;
        tab.side = target.side;
        tab.yFrac = target.yFrac;
        tab.tucked = NO;
    }
    ApolloFTHapticImpact(UIImpactFeedbackStyleRigid);
    [self layoutBubblesAnimated:YES];
    [self persist];
    ApolloLog(@"[FloatingTabs] Magnetized %lu tab(s) into pile of %lu",
              (unsigned long)group.count, (unsigned long)newOrder.count);
}

- (void)fanOutStack:(NSString *)stackID {
    NSArray<ApolloFloatingTab *> *members = [self tabsInStack:stackID];
    if (members.count == 0) return;
    // Defensive: fanning implies fully visible bubbles — never leave a member
    // behind the edge as a stray tucked sliver.
    for (ApolloFloatingTab *member in members) member.tucked = NO;
    UIView *container = self.rootViewController.view;
    CGRect bounds = container.bounds;
    UIEdgeInsets insets = ApolloDeviceChromeInsetsForView(container);
    CGFloat r = kFTBubbleSize / 2.0;
    CGFloat minY = insets.top + kFTEdgeMargin + r;
    CGFloat maxY = bounds.size.height - insets.bottom - kFTEdgeMargin - r;

    // Space the members around the pile's anchor, shifted as a block so the
    // whole fan fits on screen with full spacing (spacing > magnet radius, so
    // a fresh fan never immediately re-clumps). A fan longer than the edge —
    // a full roster in landscape or on the Duo's cover — closes up instead, so
    // its last bubbles never land on top of each other at the bottom.
    ApolloFloatingTab *anchor = members.firstObject;
    CGFloat anchorY = anchor.yFrac * bounds.size.height;
    CGFloat gaps = MAX(1.0, (CGFloat)(members.count - 1));
    CGFloat spacing = MIN(kFTFanSpacing, MAX(0.0, maxY - minY) / gaps);
    CGFloat blockHeight = (CGFloat)(members.count - 1) * spacing;
    CGFloat startY = MAX(minY, MIN(maxY - blockHeight, anchorY - blockHeight / 2.0));

    NSInteger anchorSide = anchor.side;
    CGFloat anchorYFrac = anchor.yFrac;

    NSInteger i = 0;
    for (ApolloFloatingTab *tab in members) {
        tab.stackID = nil;
        tab.stackOrder = 0;
        tab.yFrac = (startY + (CGFloat)i * spacing) / bounds.size.height;
        i++;
    }
    ApolloFTHapticImpact(UIImpactFeedbackStyleLight);
    [self layoutBubblesAnimated:YES];
    [self persist];
    ApolloLog(@"[FloatingTabs] Fanned pile of %lu apart", (unsigned long)members.count);

    // The fan is a peek, not a disband: after a beat the members spring back
    // into the pile at its old anchor. Dragging a member away during the
    // window keeps THAT one out (spatial intent); tap-to-open doesn't cancel
    // — coming back from the post finds the pile re-formed. Magnet off keeps
    // the old permanent-disband behavior.
    self.regatherGeneration++;
    if (sFloatingPostTabsMagnet && members.count >= 2) {
        self.regatherGroup = [members mutableCopy];
        self.regatherSide = anchorSide;
        self.regatherYFrac = anchorYFrac;
        NSUInteger generation = self.regatherGeneration;
        __weak __typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kFTRegatherDelay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [weakSelf performRegatherForGeneration:generation];
        });
    } else {
        self.regatherGroup = nil;
    }
}

// Spring the un-dragged remains of the last fan back into one pile.
- (void)performRegatherForGeneration:(NSUInteger)generation {
    if (generation != self.regatherGeneration) return;
    NSMutableArray<ApolloFloatingTab *> *members = [NSMutableArray array];
    for (ApolloFloatingTab *tab in self.regatherGroup) {
        if ([self.tabs containsObject:tab] && !tab.stackID && !tab.tucked) [members addObject:tab];
    }
    self.regatherGroup = nil;
    if (!sFloatingPostTabsMagnet || members.count < 2) return;
    // A finger is down (drag or hold-preview): moving bubbles now would fight
    // it — this fan window just ends without regathering.
    if (self.dragGroup.count > 0 || self.previewTab) return;

    NSString *stackID = [[NSUUID UUID] UUIDString];
    NSInteger order = 0;
    for (ApolloFloatingTab *tab in members) {
        tab.stackID = stackID;
        tab.stackOrder = order++;
        tab.side = self.regatherSide;
        tab.yFrac = self.regatherYFrac;
    }
    ApolloFTHapticImpact(UIImpactFeedbackStyleLight);
    [self applyZOrder];
    [self layoutBubblesAnimated:YES];
    [self persist];
    ApolloLog(@"[FloatingTabs] Regathered %lu tab(s) into a pile", (unsigned long)members.count);
}

- (void)fanOutAllStacks {
    NSMutableSet<NSString *> *stackIDs = [NSMutableSet set];
    for (ApolloFloatingTab *tab in self.tabs) {
        if (tab.stackID) [stackIDs addObject:tab.stackID];
    }
    for (NSString *stackID in stackIDs) [self fanOutStack:stackID];
}

// =============================================================================
// MARK: Gesture handlers
// =============================================================================

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    // While a preview is up the finger belongs to the long-press; while a
    // drag is live the finger belongs to the pan. Neither may start under
    // the other.
    if ([gestureRecognizer isKindOfClass:[UILongPressGestureRecognizer class]]) {
        return sFloatingPostTabsPreview && self.dragGroup.count == 0;
    }
    return self.previewTab == nil;
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    ApolloFloatingBubbleView *bubble = (ApolloFloatingBubbleView *)pan.view;
    ApolloFloatingTab *tab = [self tabForBubble:bubble];
    if (!tab) return;
    UIView *container = self.rootViewController.view;

    switch (pan.state) {
        case UIGestureRecognizerStateBegan:
            [self beginDragForTab:tab];
            break;
        case UIGestureRecognizerStateChanged: {
            if (self.dragGroup.count == 0) break;
            CGPoint translation = [pan translationInView:container];
            CGPoint center = [self bubbleForTab:self.dragGroup.firstObject].center;
            [self updateDragWithGrabbedCenter:CGPointMake(center.x + translation.x, center.y + translation.y)];
            [pan setTranslation:CGPointZero inView:container];
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled: {
            if (self.dragGroup.count == 0) break;
            CGPoint center = [self bubbleForTab:self.dragGroup.firstObject].center;
            [self endDragAtCenter:center velocity:[pan velocityInView:container]];
            break;
        }
        default:
            break;
    }
}

- (void)handleTap:(UITapGestureRecognizer *)tap {
    if (tap.state != UIGestureRecognizerStateEnded) return;
    ApolloFloatingTab *tab = [self tabForBubble:tap.view];
    if (tab) [self performTapOnTab:tab];
}

- (void)performTapOnTab:(ApolloFloatingTab *)tab {
    // Tucked comes first: a tap on a tucked pile REVEALS it (untucks every
    // member as one), it never fans out from behind the edge.
    if (tab.tucked) {
        NSArray<ApolloFloatingTab *> *members = tab.stackID ? [self tabsInStack:tab.stackID] : @[tab];
        for (ApolloFloatingTab *member in members) member.tucked = NO;
        ApolloFTHapticImpact(UIImpactFeedbackStyleLight);
        [self layoutBubblesAnimated:YES];
        [self persist];
        return;
    }
    if (tab.stackID) {
        // Tap on a pile = the pull-apart gesture (Messenger's fan-out).
        [self fanOutStack:tab.stackID];
        return;
    }
    [self openTab:tab];
}

// =============================================================================
// MARK: Opening a tab
// =============================================================================

- (void)bounceBubbleForTab:(ApolloFloatingTab *)tab {
    ApolloFloatingBubbleView *bubble = [self bubbleForTab:tab];
    [UIView animateWithDuration:0.12 animations:^{
        bubble.transform = CGAffineTransformMakeScale(1.18, 1.18);
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.5 initialSpringVelocity:0.5
                            options:UIViewAnimationOptionAllowUserInteraction animations:^{
            bubble.transform = CGAffineTransformIdentity;
        } completion:nil];
    }];
}

// A tab with no live screen (restored after a relaunch, kept from a feed row):
// its address goes through Apollo's own URL handler, a fresh native open.
- (void)routeTab:(ApolloFloatingTab *)tab {
    NSURL *url = tab.permalink.length > 0
        ? [NSURL URLWithString:[@"https://reddit.com" stringByAppendingString:tab.permalink]] : nil;
    if (tab.isFeed) ApolloFTPublishPendingFeedSortForTab(tab);
    else ApolloFTPublishPendingSortForTab(tab);
    ApolloLog(@"[FloatingTabs] Opening cold tab %@ via URL router", tab.linkKey);
    if (url && ApolloRouteResolvedURLViaApolloScheme(url)) return;
    ApolloFTClearPendingSort();
    sApolloFTPendingFeedKey = nil;
    ApolloLog(@"[FloatingTabs] URL route failed for %@", tab.linkKey);
    [self bounceBubbleForTab:tab];
}

// The reader can see the screen: in its window, inside the window's bounds and
// nothing over its middle. "Top of its stack" is not enough where two stacks
// share the window (the Duo's feed stays under a full-width thread).
static BOOL ApolloFTScreenIsInFront(UIViewController *vc) {
    UIWindow *window = vc.viewIfLoaded.window;
    if (!window) return NO;
    CGRect shown = CGRectIntersection([vc.view convertRect:vc.view.bounds toView:window], window.bounds);
    if (CGRectIsEmpty(shown)) return NO;
    UIView *hit = [window hitTest:CGPointMake(CGRectGetMidX(shown), CGRectGetMidY(shown)) withEvent:nil];
    return [hit isDescendantOfView:vc.view];
}

// Index of the app tab `vc` lives in, through any split view between them;
// NSNotFound while it is in none.
static NSUInteger ApolloFTTabIndexHolding(UIViewController *vc, UITabBarController *tabBarController) {
    for (UIViewController *parent = vc; parent; parent = parent.parentViewController) {
        NSUInteger index = [tabBarController.viewControllers indexOfObjectIdenticalTo:parent];
        if (tabBarController && index != NSNotFound) return index;
    }
    return NSNotFound;
}

- (void)openTab:(ApolloFloatingTab *)tab {
    if (self.openInFlight) return;
    UIViewController *mainTabVC = ApolloMainTabBarController();
    UITabBarController *tabBarController =
        [mainTabVC isKindOfClass:[UITabBarController class]] ? (UITabBarController *)mainTabVC : nil;

    // The jump bar can also have brought the feed on screen to this tab's
    // subreddit, unannounced; that one is the tab's screen then.
    if (![self liveScreenShowsTab:tab]) {
        for (UINavigationController *nav in ApolloAllNavigationControllersForTabChild(tabBarController.selectedViewController)) {
            UINavigationController *feedNav = ApolloDuoSplitFeedNavigation(nav) ?: nav;
            [self adoptViewControllerIfTabbed:feedNav.topViewController];
        }
    }
    UIViewController *vc = tab.liveVC;

    // Already the frontmost screen (visible, top of its stack, nothing
    // presented over the tab UI)? Just acknowledge the tap.
    UINavigationController *owningNav = vc.navigationController;
    if (owningNav && owningNav.topViewController == vc && ApolloFTScreenIsInFront(vc)
        && !vc.presentedViewController && !owningNav.presentedViewController
        && !(tabBarController && tabBarController.presentedViewController)) {
        [self bounceBubbleForTab:tab];
        return;
    }

    self.openInFlight = YES;
    __weak __typeof(self) weakSelf = self;
    void (^clearInFlight)(void) = ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ weakSelf.openInFlight = NO; });
    };

    void (^navigate)(void) = ^{
        if (!vc) {
            [weakSelf routeTab:tab];
            clearInFlight();
            return;
        }
        UINavigationController *nav = vc.navigationController;
        UINavigationController *activeNav = ApolloNavigationControllerForTabChild(tabBarController.selectedViewController);
        if ([nav.viewControllers containsObject:vc]) {
            // The live screen is still in a stack somewhere: select its tab
            // (if we can find it) and pop back to it.
            NSUInteger index = ApolloFTTabIndexHolding(vc, tabBarController);
            BOOL switchingTab = (index != NSNotFound && tabBarController.selectedIndex != index);
            if (switchingTab) tabBarController.selectedIndex = index;
            ApolloLog(@"[FloatingTabs] Popping back to live tab %@ (tabSwitch=%d)", tab.linkKey, switchingTab);
            [nav popToViewController:vc animated:!switchingTab];
        } else if (!vc.parentViewController && activeNav) {
            // Popped-but-retained: push the SAME instance back — this is the
            // "exactly where you left off" path.
            ApolloLog(@"[FloatingTabs] Pushing retained VC for tab %@", tab.linkKey);
            [activeNav pushViewController:vc animated:YES];
        } else {
            ApolloLog(@"[FloatingTabs] No stack to put tab %@ back on; falling back to URL route", tab.linkKey);
            [weakSelf routeTab:tab];
        }
        clearInFlight();
    };

    // Anything presented over the tab UI (settings, media viewer, share sheet)
    // comes down first — "take me to my post" wins. A cold tab needs it too:
    // Apollo's router shows its screen in a sheet when it finds one presented.
    UIViewController *presenter = tabBarController ?: mainTabVC;
    if (presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed) {
        [presenter dismissViewControllerAnimated:YES completion:navigate];
    } else {
        navigate();
    }
}

// =============================================================================
// MARK: Hold to Preview (peek-and-pop)
// =============================================================================
// A still press pops a snapshot card of the post as last seen. The finger
// stays down for the card's whole life: RELEASING while armed opens the post
// (the "pop"), sliding beyond kFTPreviewCancelRadius first disarms it — the
// card deflates and dims so the pending cancel is visible — and sliding back
// re-arms. All tweak-drawn and display-only, so the passthrough window needs
// no special casing (unlike the UIContextMenuInteraction attempt this
// replaced — see the window's historical note).

- (void)handleLongPress:(UILongPressGestureRecognizer *)press {
    UIView *container = self.rootViewController.view;
    switch (press.state) {
        case UIGestureRecognizerStateBegan: {
            ApolloFloatingTab *tab = [self tabForBubble:press.view];
            if (!tab || self.previewTab) return;
            [self beginPreviewForTab:tab atPoint:[press locationInView:container]];
            break;
        }
        case UIGestureRecognizerStateChanged:
            if (self.previewTab) [self updatePreviewWithLocation:[press locationInView:container]];
            break;
        case UIGestureRecognizerStateEnded:
            if (self.previewTab) [self endPreviewCommitting:self.previewCommitArmed];
            break;
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            if (self.previewTab) [self endPreviewCommitting:NO];
            break;
        default:
            break;
    }
}

- (void)beginPreviewForTab:(ApolloFloatingTab *)tab atPoint:(CGPoint)point {
    UIView *container = self.rootViewController.view;
    CGRect bounds = container.bounds;
    self.previewTab = tab;
    self.previewPressStart = point;
    self.previewCommitArmed = YES;

    // Dim layer (display-only; the window's passthrough filter never returns
    // it, so a second finger can't get trapped on it either).
    UIView *dim = [[UIView alloc] initWithFrame:bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.28];
    dim.userInteractionEnabled = NO;
    dim.alpha = 0;
    [container addSubview:dim];
    self.previewDim = dim;

    // Card: the snapshot when we have one, otherwise icon + title placeholder.
    UIEdgeInsets insets = ApolloDeviceChromeInsetsForView(container);
    CGFloat usableWidth = bounds.size.width - insets.left - insets.right;
    CGFloat cardWidth = MIN(MAX(0.0, usableWidth - 56.0), 340.0);
    CGFloat maxHeight = bounds.size.height - insets.top - insets.bottom - 180.0;
    UIImage *snapshot = tab.snapshot;
    CGFloat aspect = snapshot ? (snapshot.size.height / MAX(1.0, snapshot.size.width)) : 1.1;
    CGFloat cardHeight = MIN(cardWidth * aspect, maxHeight);

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, cardWidth, cardHeight)];
    card.layer.cornerRadius = 18.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.4;
    card.layer.shadowRadius = 22.0;
    card.layer.shadowOffset = CGSizeMake(0, 10);
    card.userInteractionEnabled = NO;

    UIView *content = [[UIView alloc] initWithFrame:card.bounds];
    content.layer.cornerRadius = 18.0;
    content.layer.cornerCurve = kCACornerCurveContinuous;
    content.clipsToBounds = YES;
    content.backgroundColor = [UIColor secondarySystemBackgroundColor];
    [card addSubview:content];

    if (snapshot) {
        UIImageView *imageView = [[UIImageView alloc] initWithImage:snapshot];
        imageView.frame = content.bounds;
        imageView.contentMode = UIViewContentModeScaleAspectFill;
        [content addSubview:imageView];
    } else {
        // Cold tab: no snapshot to show — icon + title placeholder card.
        UIImageView *icon = [[UIImageView alloc] initWithImage:[[self bubbleForTab:tab] faceImage]];
        icon.frame = CGRectMake((cardWidth - 72) / 2.0, cardHeight * 0.22, 72, 72);
        icon.layer.cornerRadius = 36;
        icon.clipsToBounds = YES;
        icon.contentMode = UIViewContentModeScaleAspectFill;
        [content addSubview:icon];
        UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(20, CGRectGetMaxY(icon.frame) + 16,
                                                                   cardWidth - 40, cardHeight * 0.5)];
        title.text = tab.title;
        title.numberOfLines = 0;
        title.textAlignment = NSTextAlignmentCenter;
        title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        title.textColor = [UIColor labelColor];
        [title sizeToFit];
        title.frame = CGRectMake(20, CGRectGetMaxY(icon.frame) + 16, cardWidth - 40, title.frame.size.height);
        [content addSubview:title];
    }

    card.center = CGPointMake(insets.left + usableWidth / 2.0,
                             insets.top + (bounds.size.height - insets.top - insets.bottom) / 2.0 - 24.0);
    [container addSubview:card];
    self.previewCard = card;

    // Footer under the card: post title + the gesture contract.
    NSString *titleText = tab.title ?: @"";
    if (titleText.length > 90) titleText = [[titleText substringToIndex:89] stringByAppendingString:@"…"];
    UILabel *footer = [[UILabel alloc] init];
    NSMutableAttributedString *footerText = [[NSMutableAttributedString alloc] initWithString:titleText
        attributes:@{ NSFontAttributeName: [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold],
                      NSForegroundColorAttributeName: [UIColor whiteColor] }];
    [footerText appendAttributedString:[[NSAttributedString alloc] initWithString:@"\nRelease to open — slide away to cancel"
        attributes:@{ NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightRegular],
                      NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.7] }]];
    footer.attributedText = footerText;
    footer.numberOfLines = 3;
    footer.textAlignment = NSTextAlignmentCenter;
    footer.userInteractionEnabled = NO;
    footer.layer.shadowColor = [UIColor blackColor].CGColor;
    footer.layer.shadowOpacity = 0.8;
    footer.layer.shadowRadius = 4.0;
    footer.layer.shadowOffset = CGSizeZero;
    CGSize footerSize = [footer sizeThatFits:CGSizeMake(cardWidth, 100)];
    footer.frame = CGRectMake(insets.left + (usableWidth - cardWidth) / 2.0,
                             CGRectGetMaxY(card.frame) + 14.0,
                             cardWidth, footerSize.height);
    footer.alpha = 0;
    [container addSubview:footer];
    self.previewFooter = footer;

    ApolloFTHapticImpact(UIImpactFeedbackStyleMedium);
    card.transform = CGAffineTransformMakeScale(0.55, 0.55);
    card.alpha = 0;
    [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0.4
                        options:UIViewAnimationOptionAllowUserInteraction animations:^{
        card.transform = CGAffineTransformIdentity;
        card.alpha = 1.0;
        dim.alpha = 1.0;
        footer.alpha = 1.0;
    } completion:nil];
}

- (void)updatePreviewWithLocation:(CGPoint)location {
    CGFloat dx = location.x - self.previewPressStart.x;
    CGFloat dy = location.y - self.previewPressStart.y;
    BOOL armed = sqrt(dx * dx + dy * dy) <= kFTPreviewCancelRadius;
    if (armed == self.previewCommitArmed) return;
    self.previewCommitArmed = armed;
    ApolloFTHapticImpact(UIImpactFeedbackStyleLight);
    UIView *card = self.previewCard;
    UIView *dim = self.previewDim;
    UILabel *footer = self.previewFooter;
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        card.transform = armed ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.9, 0.9);
        card.alpha = armed ? 1.0 : 0.55;
        dim.alpha = armed ? 1.0 : 0.5;
        footer.alpha = armed ? 1.0 : 0.35;
    } completion:nil];
}

- (void)endPreviewCommitting:(BOOL)commit {
    ApolloFloatingTab *tab = self.previewTab;
    UIView *card = self.previewCard;
    UIView *dim = self.previewDim;
    UILabel *footer = self.previewFooter;
    ApolloFloatingBubbleView *bubble = tab ? [self bubbleForTab:tab] : nil;
    self.previewTab = nil;
    self.previewCard = nil;
    self.previewDim = nil;
    self.previewFooter = nil;
    if (!card) return;

    if (commit && tab) {
        // Pop: the card swells slightly as it hands off to the real screen.
        ApolloFTHapticImpact(UIImpactFeedbackStyleMedium);
        [UIView animateWithDuration:0.18 animations:^{
            card.transform = CGAffineTransformMakeScale(1.06, 1.06);
            card.alpha = 0;
            dim.alpha = 0;
            footer.alpha = 0;
        } completion:^(BOOL finished) {
            [card removeFromSuperview];
            [dim removeFromSuperview];
            [footer removeFromSuperview];
        }];
        [self openTab:tab];
    } else {
        // Cancel: the card shrinks back into its bubble.
        CGPoint target = bubble ? bubble.center : self.previewPressStart;
        [UIView animateWithDuration:0.25 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
            card.center = target;
            card.transform = CGAffineTransformMakeScale(0.05, 0.05);
            card.alpha = 0;
            dim.alpha = 0;
            footer.alpha = 0;
        } completion:^(BOOL finished) {
            [card removeFromSuperview];
            [dim removeFromSuperview];
            [footer removeFromSuperview];
        }];
    }
}

// =============================================================================
// MARK: Persistence
// =============================================================================

- (void)persist {
    NSMutableArray<NSDictionary *> *saved = [NSMutableArray array];
    for (ApolloFloatingTab *tab in self.tabs) [self refreshRememberedSortForTab:tab];
    for (ApolloFloatingTab *tab in self.tabs) {
        if (tab.permalink.length == 0) continue; // nothing to reopen cold — skip
        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        dict[kFTSaveLinkKey] = tab.linkKey;
        dict[kFTSavePermalink] = tab.permalink;
        dict[kFTSaveTitle] = tab.title ?: @"";
        dict[kFTSaveSubreddit] = tab.subreddit ?: @"";
        if (tab.thumbnailURL.length > 0) dict[kFTSaveThumbURL] = tab.thumbnailURL;
        dict[kFTSaveSide] = @(tab.side);
        dict[kFTSaveYFrac] = @(tab.yFrac);
        dict[kFTSaveTucked] = @(tab.tucked);
        if (tab.stackID) {
            dict[kFTSaveStackID] = tab.stackID;
            dict[kFTSaveStackOrder] = @(tab.stackOrder);
        }
        if (tab.rememberedSort) dict[kFTSaveSort] = @(tab.rememberedSort);
        if (tab.rememberedTimeSort) dict[kFTSaveTimeSort] = @(tab.rememberedTimeSort);
        [saved addObject:dict];
    }
    [[NSUserDefaults standardUserDefaults] setObject:saved forKey:UDKeyFloatingPostTabsSaved];
}

- (void)restoreSavedTabsIfNeeded {
    if (self.didAttemptRestore) return;
    self.didAttemptRestore = YES;
    if (!sFloatingPostTabs || self.tabs.count > 0) return;
    NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:UDKeyFloatingPostTabsSaved];
    if (![saved isKindOfClass:[NSArray class]] || saved.count == 0) return;

    for (NSDictionary *dict in saved) {
        if (![dict isKindOfClass:[NSDictionary class]]) continue;
        NSString *linkKey = dict[kFTSaveLinkKey];
        NSString *permalink = dict[kFTSavePermalink];
        if (![linkKey isKindOfClass:[NSString class]] || linkKey.length == 0) continue;
        if (![permalink isKindOfClass:[NSString class]] || permalink.length == 0) continue;
        if (self.tabs.count >= kFTMaxTabs || [self tabForLinkKey:linkKey]) continue;

        ApolloFloatingTab *tab = [[ApolloFloatingTab alloc] init];
        tab.linkKey = linkKey;
        tab.permalink = permalink;
        tab.title = [dict[kFTSaveTitle] isKindOfClass:[NSString class]] ? dict[kFTSaveTitle] : @"Post";
        tab.subreddit = [dict[kFTSaveSubreddit] isKindOfClass:[NSString class]] ? dict[kFTSaveSubreddit] : @"";
        tab.thumbnailURL = [dict[kFTSaveThumbURL] isKindOfClass:[NSString class]] ? dict[kFTSaveThumbURL] : @"";
        tab.side = [dict[kFTSaveSide] respondsToSelector:@selector(integerValue)]
            ? (([dict[kFTSaveSide] integerValue] < 0) ? -1 : 1) : 1;
        tab.yFrac = [dict[kFTSaveYFrac] respondsToSelector:@selector(doubleValue)]
            ? (CGFloat)[dict[kFTSaveYFrac] doubleValue] : 0.3;
        tab.tucked = [dict[kFTSaveTucked] respondsToSelector:@selector(boolValue)]
            ? [dict[kFTSaveTucked] boolValue] : NO;
        if ([dict[kFTSaveStackID] isKindOfClass:[NSString class]]) {
            tab.stackID = dict[kFTSaveStackID];
            tab.stackOrder = [dict[kFTSaveStackOrder] respondsToSelector:@selector(integerValue)]
                ? [dict[kFTSaveStackOrder] integerValue] : 0;
        }
        int64_t savedSort = [dict[kFTSaveSort] respondsToSelector:@selector(longLongValue)]
            ? [dict[kFTSaveSort] longLongValue] : 0;
        tab.rememberedSort = (tab.isFeed ? ApolloFTIsRealFeedSort(savedSort) : ApolloFTIsRealCommentSort(savedSort)) ? savedSort : 0;
        int64_t savedTimeSort = [dict[kFTSaveTimeSort] respondsToSelector:@selector(longLongValue)]
            ? [dict[kFTSaveTimeSort] longLongValue] : 0;
        tab.rememberedTimeSort = tab.isFeed && ApolloFTIsRealTimeSort(savedTimeSort) ? savedTimeSort : 0;
        [self.tabs addObject:tab];
        [self installBubbleForTab:tab];
        [self resolveIconForTab:tab];
        [self resolveThumbnailForTab:tab];
    }
    if (self.tabs.count == 0) return;
    [self normalizeStacks];
    [self refreshAllIdentities];
    [self layoutBubblesAnimated:NO];
    ApolloLog(@"[FloatingTabs] Restored %lu saved tab(s) (cold — reopen via URL router)",
              (unsigned long)self.tabs.count);
}

@end

// =============================================================================
// MARK: - Cross-module entry points (ApolloFloatingTabs.h)
// =============================================================================

void ApolloFloatingTabsCloseAll(void) {
    [[ApolloFloatingTabsController sharedIfExists] closeAll];
    // Also clear persisted tabs even if the controller never spun up this
    // launch — a disabled feature must not resurrect bubbles later.
    [[NSUserDefaults standardUserDefaults] setObject:@[] forKey:UDKeyFloatingPostTabsSaved];
}

void ApolloFloatingTabsMagnetSettingChanged(void) {
    if (!sFloatingPostTabsMagnet) [[ApolloFloatingTabsController sharedIfExists] fanOutAllStacks];
}

BOOL ApolloFloatingTabsOutsideSupported(void) {
    return ApolloFloatingTabsActivity.isSupported;
}

BOOL ApolloFloatingTabsOutsideAllowed(void) {
    return ApolloFloatingTabsActivity.isAllowed;
}

void ApolloFloatingTabsOutsideSettingChanged(void) {
    if (!sFloatingPostTabsOutside) [ApolloFloatingTabsActivity showWithKeys:@[] titles:@[] faces:@[]];
}

BOOL ApolloFloatingTabsOpenTabWithKey(NSString *key) {
    ApolloFloatingTabsController *controller = [ApolloFloatingTabsController sharedIfExists];
    if (!controller.didAttemptRestore || !ApolloMainTabBarController()) return NO;
    ApolloFloatingTab *tab = [controller tabForLinkKey:key];
    ApolloLog(@"[FloatingTabs] Asked from outside Apollo for tab %@%@", key, tab ? @"" : @", which is closed");
    if (tab) [controller openTab:tab];
    return YES;
}

// =============================================================================
// MARK: - Sim debug bridge (ApolloSimDebugTap.xm calls these; sim builds only)
// =============================================================================

#if APOLLO_SIM_BUILD
// "floattab keep" — create a tab from the topmost comments VC (same code path
// as the menu row). Implemented below once the link helpers exist.
void ApolloFloatingTabsDebugCommand(NSString *payload);
#endif

// =============================================================================
// MARK: - Comments "..." menu row + VC lifecycle hooks
// =============================================================================

// The comments or feed VC currently presenting its "..." menu. Mirrors the armed-VC
// one-shot claim pattern documented in ApolloDeletedCommentsMenu.xm (each
// feature keeps its own arm + associated tag; they compose independently).
static __weak id sApolloFTArmedVC = nil;
static CFAbsoluteTime sApolloFTArmedAt = 0;
static char kApolloFTMenuOwnerVCKey;

// The FEED surface: tapping ••• (or long-pressing) on a post cell arms the
// cell's RDKLink instead of a VC — the resulting tab is a cold tab (opens via
// the URL router; there's no comments screen to retain yet). Same one-shot
// claim pattern, separate arm so the two surfaces compose independently.
static __weak id sApolloFTArmedLink = nil;
static __weak UIViewController *sApolloFTArmedLinkPresenter = nil;  // cap-alert host
static CFAbsoluteTime sApolloFTArmedLinkAt = 0;
static char kApolloFTMenuOwnerLinkKey;

static id ApolloFTMenuOwnerForController(id actionController) {
    if (!actionController) return nil;
    NSHashTable *holder = objc_getAssociatedObject(actionController, &kApolloFTMenuOwnerVCKey);
    if (holder) return holder.anyObject;

    id vc = sApolloFTArmedVC;
    if (!vc) return nil;
    if (CFAbsoluteTimeGetCurrent() - sApolloFTArmedAt > 1.5) {
        sApolloFTArmedVC = nil;
        return nil;
    }
    holder = [NSHashTable weakObjectsHashTable];
    [holder addObject:vc];
    objc_setAssociatedObject(actionController, &kApolloFTMenuOwnerVCKey,
                             holder, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    sApolloFTArmedVC = nil;
    return vc;
}

static id ApolloFTMenuLinkForController(id actionController) {
    if (!actionController) return nil;
    NSHashTable *holder = objc_getAssociatedObject(actionController, &kApolloFTMenuOwnerLinkKey);
    if (holder) return holder.anyObject;

    id link = sApolloFTArmedLink;
    if (!link) return nil;
    if (CFAbsoluteTimeGetCurrent() - sApolloFTArmedLinkAt > 1.5) {
        sApolloFTArmedLink = nil;
        return nil;
    }
    holder = [NSHashTable weakObjectsHashTable];
    [holder addObject:link];
    objc_setAssociatedObject(actionController, &kApolloFTMenuOwnerLinkKey,
                             holder, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    sApolloFTArmedLink = nil;
    return link;
}

static NSString *ApolloFTStringFromSelector(id object, SEL selector) {
    if (!object || ![object respondsToSelector:selector]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(object, selector);
    return [value isKindOfClass:[NSString class]] ? (NSString *)value : nil;
}

// The post's thumbnail URL, for the bubble face. Deliberately nil for NSFW and
// spoiler posts — a floating bubble is visible over everything, everywhere.
// The http(s) scheme check also drops reddit's "self"/"default" placeholder
// values (same validation as Recently Read's thumbnail path).
static NSString *ApolloFTThumbnailURLStringForLink(id link) {
    if (!link) return nil;
    SEL nsfwSel = @selector(isNSFW);
    if ([link respondsToSelector:nsfwSel] && ((BOOL (*)(id, SEL))objc_msgSend)(link, nsfwSel)) return nil;
    SEL spoilerSel = @selector(isSpoiler);
    if ([link respondsToSelector:spoilerSel] && ((BOOL (*)(id, SEL))objc_msgSend)(link, spoilerSel)) return nil;
    SEL thumbSel = @selector(thumbnailURL);
    if (![link respondsToSelector:thumbSel]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(link, thumbSel);
    NSString *urlString = [value isKindOfClass:[NSURL class]] ? [(NSURL *)value absoluteString]
                        : ([value isKindOfClass:[NSString class]] ? (NSString *)value : nil);
    NSString *lower = urlString.lowercaseString;
    if (!([lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"])) return nil;
    return urlString;
}

// Post identity + metadata from an RDKLink. linkKey (t3_xxx, lowercased) is
// required; the rest degrade gracefully.
static BOOL ApolloFTLinkInfoForLink(id link, NSString **outLinkKey, NSString **outPermalink,
                                    NSString **outTitle, NSString **outSubreddit) {
    if (!link) return NO;
    NSString *fullName = ApolloFTStringFromSelector(link, @selector(fullName));
    if (fullName.length == 0) {
        NSString *identifier = ApolloFTStringFromSelector(link, @selector(identifier));
        if (identifier.length > 0) fullName = [@"t3_" stringByAppendingString:identifier];
    }
    if (fullName.length == 0) return NO;
    if (outLinkKey) *outLinkKey = fullName.lowercaseString;

    if (outPermalink) {
        NSString *permalink = ApolloFTStringFromSelector(link, @selector(permalink));
        if (permalink.length == 0) {
            // Some paths bridge permalink as NSURL; take its path form.
            id value = [link respondsToSelector:@selector(permalink)]
                ? ((id (*)(id, SEL))objc_msgSend)(link, @selector(permalink)) : nil;
            if ([value isKindOfClass:[NSURL class]]) permalink = [(NSURL *)value path];
        }
        *outPermalink = permalink ?: @"";
    }
    if (outTitle) *outTitle = ApolloFTStringFromSelector(link, @selector(title)) ?: @"Post";
    if (outSubreddit) *outSubreddit = ApolloFTStringFromSelector(link, @selector(subreddit)) ?: @"";
    return YES;
}

// Same, from a CommentsViewController's RDKLink ivar or the feed a
// PostsViewController shows.
static BOOL ApolloFTLinkInfoForVC(UIViewController *vc, NSString **outLinkKey, NSString **outPermalink,
                                  NSString **outTitle, NSString **outSubreddit) {
    NSString *feedPath = ApolloFTFeedPathForVC(vc, outSubreddit);
    if (feedPath) {
        if (outLinkKey) *outLinkKey = ApolloFTFeedKeyForPath(feedPath);
        if (outPermalink) *outPermalink = feedPath;
        if (outTitle) *outTitle = ApolloFTFeedTitleForPath(feedPath);
        return YES;
    }
    return ApolloFTLinkInfoForLink(ApolloObjectIvar(vc, "link"),
                                   outLinkKey, outPermalink, outTitle, outSubreddit);
}

// Full row-state resolve, shared by matches/title/image/perform. Exactly one
// of *outVC (comments screen or a feed's own menu — warm keep) / *outLink (a
// post in a feed — cold keep) is set on success.
static BOOL ApolloFTMenuResolveState(id actionController, id *outVC, id *outLink,
                                     NSString **outLinkKey) {
    if (!sFloatingPostTabs) return NO;
    id vc = ApolloFTMenuOwnerForController(actionController);
    if (vc) {
        NSString *linkKey = nil;
        if (!ApolloFTLinkInfoForVC(vc, &linkKey, NULL, NULL, NULL)) return NO;
        if (outVC) *outVC = vc;
        if (outLink) *outLink = nil;
        if (outLinkKey) *outLinkKey = linkKey;
        return YES;
    }
    id link = ApolloFTMenuLinkForController(actionController);
    if (!link) return NO;
    NSString *linkKey = nil;
    if (!ApolloFTLinkInfoForLink(link, &linkKey, NULL, NULL, NULL)) return NO;
    if (outVC) *outVC = nil;
    if (outLink) *outLink = link;
    if (outLinkKey) *outLinkKey = linkKey;
    return YES;
}

static void ApolloFTPresentTabsFullAlert(id vc) {
    // Give the menu/sheet dismissal a beat before presenting (DC's timing).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *host = (UIViewController *)vc;
        if (![host isKindOfClass:[UIViewController class]] || !host.viewLoaded || !host.view.window) return;
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"Floating Tabs Full"
                             message:[NSString stringWithFormat:
                                      @"You can keep up to %d floating tabs. Close one first — drag a bubble onto the ✕ that appears while dragging.",
                                      (int)kFTMaxTabs]
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        UIViewController *presenter = host.presentedViewController ?: host;
        [presenter presentViewController:alert animated:YES completion:nil];
    });
}

// Shared by the menu row's perform and the sim debug bridge: toggle the
// current screen's tab (create / remove), with the cap alert on a full roster.
static void ApolloFTKeepOrToggleForVC(UIViewController *vc) {
    NSString *linkKey = nil;
    if (!ApolloFTLinkInfoForVC(vc, &linkKey, NULL, NULL, NULL)) return;

    ApolloFloatingTabsController *controller = [ApolloFloatingTabsController shared];
    ApolloFloatingTab *existing = [controller tabForLinkKey:linkKey];
    if (existing) {
        [controller closeTabs:@[existing] animated:YES];
        return;
    }
    if (controller.tabs.count >= kFTMaxTabs) {
        ApolloLog(@"[FloatingTabs] Keep requested at cap (%d) — presenting full alert", (int)kFTMaxTabs);
        ApolloFTPresentTabsFullAlert(vc);
        return;
    }
    NSString *permalink = nil, *title = nil, *subreddit = nil;
    ApolloFTLinkInfoForVC(vc, &linkKey, &permalink, &title, &subreddit);
    NSString *thumbnailURL = ApolloFTThumbnailURLStringForLink(ApolloObjectIvar(vc, "link")); // nil for a feed
    [controller addTabWithLinkKey:linkKey permalink:permalink title:title
                        subreddit:subreddit thumbnailURL:thumbnailURL
                   viewController:vc];
}

// Feed-surface twin of ApolloFTKeepOrToggleForVC: no comments screen exists
// yet, so the new tab is a cold tab (URL-router open) — but it still carries
// the full identity (title, subreddit, thumbnail) straight off the RDKLink.
static void ApolloFTKeepOrToggleForLink(id link) {
    NSString *linkKey = nil, *permalink = nil, *title = nil, *subreddit = nil;
    if (!ApolloFTLinkInfoForLink(link, &linkKey, &permalink, &title, &subreddit)) return;

    ApolloFloatingTabsController *controller = [ApolloFloatingTabsController shared];
    ApolloFloatingTab *existing = [controller tabForLinkKey:linkKey];
    if (existing) {
        [controller closeTabs:@[existing] animated:YES];
        return;
    }
    if (controller.tabs.count >= kFTMaxTabs) {
        ApolloLog(@"[FloatingTabs] Keep (feed) requested at cap (%d) — presenting full alert", (int)kFTMaxTabs);
        ApolloFTPresentTabsFullAlert(sApolloFTArmedLinkPresenter);
        return;
    }
    NSString *thumbnailURL = ApolloFTThumbnailURLStringForLink(link);
    [controller addTabWithLinkKey:linkKey permalink:permalink title:title
                        subreddit:subreddit thumbnailURL:thumbnailURL
                   viewController:nil];
}

static void ApolloFTMenuPerform(id actionController) {
    id vc = nil, link = nil;
    if (!ApolloFTMenuResolveState(actionController, &vc, &link, NULL)) return;
    if (vc) ApolloFTKeepOrToggleForVC(vc);
    else if (link) ApolloFTKeepOrToggleForLink(link);
}

// Apollo forces its window's style for manual/scheduled Light/Dark Mode; the
// overlay window must follow or its bubbles resolve to the system appearance.
// Cheap and rare: a real style change, or the theme runtime's one-turn flip.
%hook UIWindow
- (void)setOverrideUserInterfaceStyle:(UIUserInterfaceStyle)style {
    %orig;
    ApolloFloatingTabsController *controller = [ApolloFloatingTabsController sharedIfExists];
    if (!controller.window || self == controller.window) return;
    // Deferred one runloop turn on purpose: ApolloThemeRuntime's repaint flips
    // EVERY window's override (ours included) and restores each from a
    // snapshot on the next turn. Mirroring synchronously inside that loop
    // would be captured as the overlay's snapshot and restored as if it were
    // real, leaving the overlay dark on a light app. After the turn, the app
    // window holds its true value again and the mirror reads that.
    __weak UIWindow *weakWindow = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = weakWindow;
        if (window) [[ApolloFloatingTabsController sharedIfExists] syncOverlayAppearanceWithWindow:window];
    });
}
%end

%hook _TtC6Apollo22CommentsViewController

- (void)moreOptionsBarButtonItemTappedWithSender:(id)sender {
    // Never arm from the media-owned glass comments pane (it shares this class
    // but is not "the post's screen" — see ApolloSwipeUpComments).
    if (sFloatingPostTabs && !ApolloSwipeCommentsIsPaneCommentsController((UIViewController *)self)) {
        sApolloFTArmedVC = self;
        sApolloFTArmedAt = CFAbsoluteTimeGetCurrent();
    }
    %orig;
}

// A comments screen coming on screen may be the one a cold tab (or a tab whose
// retained screen is off-screen) should hold from now on.
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (!sFloatingPostTabs) return;
    [[ApolloFloatingTabsController sharedIfExists] adoptViewControllerIfTabbed:(UIViewController *)self];
}

// Keep the preview snapshot equal to "the post as you last saw it" and the
// remembered sort equal to the one it is on: refresh both whenever a tabbed
// post's screen goes off-screen (pop, push-over, tab switch).
- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    ApolloFloatingTabsController *controller = [ApolloFloatingTabsController sharedIfExists];
    if (!controller) return;
    [controller refreshSnapshotForViewController:(UIViewController *)self];
    [controller rememberSortForViewController:(UIViewController *)self];
}

%end

// A feed's own ••• and its screen's lifecycle, as on the comments screen above.
%hook _TtC6Apollo19PostsViewController

- (void)moreOptionsBarButtonItemTappedWithSender:(id)sender {
    if (sFloatingPostTabs && ApolloFTFeedPathForVC((UIViewController *)self, NULL)) {
        sApolloFTArmedVC = self;
        sApolloFTArmedAt = CFAbsoluteTimeGetCurrent();
    }
    %orig;
}

- (void)viewDidLoad {
    ApolloFTApplyPendingFeedSort((UIViewController *)self);
    %orig;
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (!sFloatingPostTabs) return;
    [[ApolloFloatingTabsController sharedIfExists] adoptViewControllerIfTabbed:(UIViewController *)self];
}

- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    ApolloFloatingTabsController *controller = [ApolloFloatingTabsController sharedIfExists];
    if (!controller) return;
    // The jump bar may have brought this screen to a tabbed subreddit since it appeared.
    [controller adoptViewControllerIfTabbed:(UIViewController *)self];
    [controller refreshSnapshotForViewController:(UIViewController *)self];
    [controller rememberSortForViewController:(UIViewController *)self];
}

%end

// Feed surface: the per-post ••• button and the post long-press both present
// the same actions sheet. Arm the tapped cell's RDKLink (plus its closest VC
// for the cap alert) so the registered spec resolves on feed/search/profile
// lists too — anywhere these cells render. (Both cells hold the link in a
// plain ObjC `link` ivar — verified via Hopper .cxx_destruct.)
static void ApolloFTArmFromPostCellNode(id node) {
    if (!sFloatingPostTabs) return;
    id link = ApolloObjectIvar(node, "link");
    if (!link) return;
    sApolloFTArmedLink = link;
    sApolloFTArmedLinkAt = CFAbsoluteTimeGetCurrent();
    if ([node respondsToSelector:@selector(closestViewController)]) {
        id vc = ((id (*)(id, SEL))objc_msgSend)(node, @selector(closestViewController));
        if ([vc isKindOfClass:[UIViewController class]]) sApolloFTArmedLinkPresenter = vc;
    }
}

%hook _TtC6Apollo17LargePostCellNode

- (void)moreOptionsButtonTappedWithSender:(id)sender {
    ApolloFTArmFromPostCellNode(self);
    %orig;
}

- (void)longPressedWithGestureRecognizer:(UIGestureRecognizer *)recognizer {
    ApolloFTArmFromPostCellNode(self);
    %orig;
}

%end

%hook _TtC6Apollo19CompactPostCellNode

- (void)moreOptionsButtonTappedWithSender:(id)sender {
    ApolloFTArmFromPostCellNode(self);
    %orig;
}

- (void)longPressedWithGestureRecognizer:(UIGestureRecognizer *)recognizer {
    ApolloFTArmFromPostCellNode(self);
    %orig;
}

%end

// =============================================================================
// MARK: - Sim debug bridge implementation
// =============================================================================

#if APOLLO_SIM_BUILD
#include <dlfcn.h>

// Apollo keeps its Live Update NSTimer in the weak Swift ivar `liveSortTimer`
// (scheduled by the comments-fetch completion while currentSort == Live,
// invalidated by the next sort pick). Read through the Swift runtime's weak
// loader so the state dump can show whether a tab's screen is still polling.
static NSTimer *ApolloFTDebugLiveTimer(id vc) {
    id timer = ApolloReadSwiftWeakObjectIvar(vc, "liveSortTimer");
    return [timer isKindOfClass:[NSTimer class]] ? (NSTimer *)timer : nil;
}

// Headless drivers for the sim: create/tap/drag-release/close tabs and dump
// state without HID. Wired into the "floattab ..." command in
// ApolloSimDebugTap.xm. The release command runs the REAL end-of-drag pipeline
// (projection, magnet join, tuck, dock), so gesture logic is testable
// deterministically.
void ApolloFloatingTabsDebugCommand(NSString *payload) {
    ApolloFloatingTabsController *controller = [ApolloFloatingTabsController shared];
    NSArray<NSString *> *parts = [payload componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    NSString *command = parts.count > 0 ? parts[0] : @"";

    if ([command isEqualToString:@"keep"]) {
        // Find the topmost live comments VC — or, with "keep feed", the
        // topmost feed — and tab it (menu-perform parity).
        BOOL wantsFeed = parts.count > 1 && [parts[1] isEqualToString:@"feed"];
        Class wantedClass = wantsFeed ? ApolloClassPostsViewController : objc_getClass("_TtC6Apollo22CommentsViewController");
        UIViewController *found = nil;
        for (UIWindow *window in ApolloAllWindows()) {
            UIViewController *vc = window.rootViewController;
            NSMutableArray<UIViewController *> *queue = vc ? [NSMutableArray arrayWithObject:vc] : [NSMutableArray array];
            while (queue.count > 0) {
                UIViewController *current = queue.firstObject;
                [queue removeObjectAtIndex:0];
                if ([current isKindOfClass:wantedClass] && current.viewIfLoaded.window
                    && !ApolloSwipeCommentsIsPaneCommentsController(current)) {
                    found = current;
                }
                [queue addObjectsFromArray:current.childViewControllers];
                if (current.presentedViewController) [queue addObject:current.presentedViewController];
            }
        }
        if (!found) { ApolloLog(@"[FloatingTabs][debug] keep: no such screen on show"); return; }
        // Same code path as the menu row (toggle + cap alert).
        ApolloFTKeepOrToggleForVC(found);
        return;
    }

    if ([command isEqualToString:@"emojis"] && parts.count > 1) {
        // floattab emojis <subreddit> — dump the flair emoji catalogue names
        // (the crest lookup's search space) so matcher rules can be checked
        // against real data.
        NSString *sub = parts[1];
        ApolloUserFlairEnsureEmojisForSubreddit(sub, ^{
            NSArray<NSDictionary<NSString *, NSString *> *> *emojis = ApolloUserFlairCachedEmojisForSubreddit(sub);
            ApolloLog(@"[FloatingTabs][debug] emojis r/%@: %lu entries", sub, (unsigned long)emojis.count);
            NSMutableArray<NSString *> *names = [NSMutableArray array];
            for (NSDictionary *e in emojis) [names addObject:e[@"name"] ?: @"?"];
            for (NSUInteger i = 0; i < names.count; i += 40) {
                NSRange range = NSMakeRange(i, MIN(40, names.count - i));
                ApolloLog(@"[FloatingTabs][debug] emojis[%lu]: %@", (unsigned long)i,
                          [[names subarrayWithRange:range] componentsJoinedByString:@" "]);
            }
        });
        return;
    }

    if ([command isEqualToString:@"state"]) {
        UIWindow *appWindow = nil;
        for (UIWindow *w in ApolloAllWindows()) {
            if (w != controller.window && w.rootViewController) { appWindow = w; break; }
        }
        ApolloLog(@"[FloatingTabs][debug] state: %lu tab(s), magnet=%d overlayStyle=%ld appWindowOverride=%ld appWindowStyle=%ld",
                  (unsigned long)controller.tabs.count, sFloatingPostTabsMagnet ? 1 : 0,
                  (long)controller.window.traitCollection.userInterfaceStyle,
                  (long)appWindow.overrideUserInterfaceStyle,
                  (long)appWindow.traitCollection.userInterfaceStyle);
        NSInteger i = 0;
        for (ApolloFloatingTab *tab in controller.tabs) {
            ApolloFloatingBubbleView *bubble = [controller bubbleForTab:tab];
            int64_t liveSort = 0;
            BOOL liveSortSet = tab.liveVC && ApolloReadOptionalEnumIvar(tab.liveVC, "currentSort", &liveSort);
            NSTimer *liveTimer = tab.isFeed ? nil : ApolloFTDebugLiveTimer(tab.liveVC);
            NSString *(^sortName)(int64_t) = ^NSString *(int64_t raw) {
                return tab.isFeed ? [NSString stringWithFormat:@"feed%lld", (long long)raw] : ApolloCommentSortName(raw);
            };
            ApolloLog(@"[FloatingTabs][debug]   [%ld] %@ r/%@ side=%ld yFrac=%.3f tucked=%d stack=%@/%ld vc=%d onscreen=%d sort=%@ remembered=%@ live=%@ snap=%d center=(%.0f,%.0f) face=%@ badge=%@",
                      (long)i, tab.linkKey, tab.subreddit, (long)tab.side, tab.yFrac, tab.tucked,
                      tab.stackID ?: @"-", (long)tab.stackOrder,
                      tab.liveVC != nil, tab.liveVC.viewIfLoaded.window != nil,
                      liveSortSet ? sortName(liveSort) : @"-",
                      tab.rememberedSort ? sortName(tab.rememberedSort) : @"-",
                      liveTimer ? [NSString stringWithFormat:@"%.0fs%s", liveTimer.timeInterval, liveTimer.valid ? "" : "(invalid)"] : @"-",
                      tab.snapshot != nil,
                      bubble.center.x, bubble.center.y,
                      bubble.iconView.hidden ? @"monogram"
                          : ([controller crestFaceForTab:tab]
                             && bubble.iconView.image.imageAsset == [controller crestFaceForTab:tab].imageAsset
                             ? @"crests" : @"image"),
                      bubble.badgeContainer.hidden ? @"-"
                          : (bubble.badgeLabel.hidden ? @"image" : bubble.badgeLabel.text));
            i++;
        }
        return;
    }

    NSInteger index = parts.count > 1 ? [parts[1] integerValue] : -1;
    if (index < 0 || index >= (NSInteger)controller.tabs.count) {
        ApolloLog(@"[FloatingTabs][debug] %@: bad index", command);
        return;
    }
    ApolloFloatingTab *tab = controller.tabs[index];

    if ([command isEqualToString:@"tap"]) {
        [controller performTapOnTab:tab];
        return;
    }
    if ([command isEqualToString:@"close"]) {
        [controller closeTabs:@[tab] animated:NO];
        return;
    }
    if ([command isEqualToString:@"release"] && parts.count >= 6) {
        // floattab release <idx> <cx> <cy> <vx> <vy>
        CGPoint center = CGPointMake([parts[2] doubleValue], [parts[3] doubleValue]);
        CGPoint velocity = CGPointMake([parts[4] doubleValue], [parts[5] doubleValue]);
        [controller beginDragForTab:tab];
        [controller updateDragWithGrabbedCenter:center];
        [controller endDragAtCenter:center velocity:velocity];
        return;
    }
    if ([command isEqualToString:@"preview"] && parts.count >= 3) {
        // floattab preview <idx> commit|cancel — runs the REAL peek pipeline:
        // begin at the bubble, slide (cancel path only), then release.
        BOOL commit = [parts[2] isEqualToString:@"commit"];
        CGPoint start = [controller bubbleForTab:tab].center;
        [controller beginPreviewForTab:tab atPoint:start];
        if (!commit) {
            [controller updatePreviewWithLocation:CGPointMake(start.x - 120, start.y)];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [controller endPreviewCommitting:controller.previewCommitArmed];
        });
        return;
    }
    ApolloLog(@"[FloatingTabs][debug] unknown command: %@", payload);
}
#endif

// =============================================================================
// MARK: - Registration
// =============================================================================

%ctor {
    %init;

    ApolloActionMenuSpec *spec = [ApolloActionMenuSpec new];
    spec.identifier = @"FloatingTabs";
    spec.placement = ApolloActionMenuPlacementAppend;
    spec.inlineSection = NO;
    spec.legacyDismissesSheet = YES;

    spec.matches = ^BOOL(id actionController, NSString *menuTitle) {
        (void)menuTitle;
        return ApolloFTMenuResolveState(actionController, NULL, NULL, NULL);
    };
    spec.title = ^NSString *(id actionController, UITableViewCell *donor) {
        (void)donor;
        NSString *linkKey = nil;
        if (!ApolloFTMenuResolveState(actionController, NULL, NULL, &linkKey)) return nil;
        BOOL tabbed = [[ApolloFloatingTabsController sharedIfExists] tabForLinkKey:linkKey] != nil;
        return tabbed ? @"Remove Floating Tab" : @"Keep in Floating Tab";
    };
    spec.image = ^UIImage *(id actionController, UITableViewCell *donor) {
        (void)donor;
        NSString *linkKey = nil;
        if (!ApolloFTMenuResolveState(actionController, NULL, NULL, &linkKey)) return nil;
        BOOL tabbed = [[ApolloFloatingTabsController sharedIfExists] tabForLinkKey:linkKey] != nil;
        return [UIImage systemImageNamed:(tabbed ? @"pin.slash" : @"pin.circle")];
    };
    spec.perform = ^(id actionController) {
        ApolloFTMenuPerform(actionController);
    };
    ApolloActionMenuRegister(spec);

    // Restore persisted tabs once the app is actually up (window scenes exist
    // by the first didBecomeActive; %ctor is far too early for UI).
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        [[ApolloFloatingTabsController shared] restoreSavedTabsIfNeeded];
    }];

    ApolloFloatingTabsActivity.log = ^(NSString *line) { ApolloLog(@"[FloatingTabs] %@", line); };

    // A sort picked on a tabbed screen that is still on view is only folded in
    // at persist time; do that before a suspend (and a possible kill) loses it.
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillResignActiveNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        [[ApolloFloatingTabsController sharedIfExists] persist];
        [[ApolloFloatingTabsController sharedIfExists] showTabsOutside];
    }];

    ApolloLog(@"[FloatingTabs] Module loaded; menu spec registered");
}
