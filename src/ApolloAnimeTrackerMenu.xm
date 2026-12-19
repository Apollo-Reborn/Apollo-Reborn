#import <objc/runtime.h>
#import <objc/message.h>

#import "ApolloAnimeTrackerMenu.h"

#import "ApolloActionMenu.h"
#import "ApolloAnimeDetection.h"
#import "ApolloAnimeLookupViewController.h"
#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloNativeActionMenus.h"
#import "ApolloState.h"
#import "ApolloSwiftRuntime.h"
#import "Tweak.h"

// "Look Up Anime" in a post's menus.
//
// The row is offered on every post while Anime Lookup is on: which posts are
// about a series can't be known without asking a tracker, and asking for every
// post on screen would spend its rate limit on posts nobody looks up. What the
// post names is read when the row is tapped (ApolloAnimeDetect), and the sheet
// searches from there.
//
// Same one-shot arm as the other per-post rows (ApolloFloatingTabs.xm,
// ApolloRecentlyRead.xm): the tap entry points below remember the post, the
// registered spec claims it for the sheet that tap builds.
//
// Touch-and-hold arms on the recognizer's Began only. Apollo's handler opens
// its menu on that state alone and returns at once for every other one, so an
// arm taken when the finger lifts would sit unclaimed and go to the next menu
// built in its window (a sub-menu opened straight after).

static NSString *const kAnimeLookupSpecIdentifier = @"AnimeLookup";
static NSString *const kAnimeLookupRowTitle = @"Look Up Anime";

static __weak id sAnimeArmedLink = nil;
static __weak UIViewController *sAnimeArmedPresenter = nil;
static CFAbsoluteTime sAnimeArmedAt = 0;
static char kAnimeMenuLinkKey;
static char kAnimeMenuPresenterKey;

static void ApolloAnimeArm(id link, id presenter) {
    if (!sAnimeLookup) return;
    if (![link isKindOfClass:ApolloClassRDKLink]) return;
    sAnimeArmedLink = link;
    sAnimeArmedPresenter = [presenter isKindOfClass:[UIViewController class]] ? presenter : nil;
    sAnimeArmedAt = CFAbsoluteTimeGetCurrent();
}

// A feed cell's ••• button or touch-and-hold. Both post cells keep the post in
// a plain ObjC `link` ivar.
static void ApolloAnimeArmFromPostCellNode(id node) {
    if (!sAnimeLookup) return;
    id presenter = nil;
    if ([node respondsToSelector:@selector(closestViewController)]) {
        presenter = ((id (*)(id, SEL))objc_msgSend)(node, @selector(closestViewController));
    }
    ApolloAnimeArm(ApolloObjectIvar(node, "link"), presenter);
}

static ApolloAnimeDetection *ApolloAnimeDetectionForLink(RDKLink *link) {
    NSURL *url = [link.URL isKindOfClass:[NSURL class]] ? link.URL : nil;
    NSString *title = [link.title isKindOfClass:[NSString class]] ? link.title : nil;
    NSString *subreddit = [link.subreddit isKindOfClass:[NSString class]] ? link.subreddit : nil;
    NSString *body = [link.selfTextHTML isKindOfClass:[NSString class]] ? link.selfTextHTML : nil;
    return ApolloAnimeDetect(title, subreddit, url, body);
}

%hook _TtC6Apollo17LargePostCellNode
- (void)moreOptionsButtonTappedWithSender:(id)sender {
    ApolloAnimeArmFromPostCellNode(self);
    %orig;
}
- (void)longPressedWithGestureRecognizer:(UIGestureRecognizer *)recognizer {
    if (recognizer.state == UIGestureRecognizerStateBegan) ApolloAnimeArmFromPostCellNode(self);
    %orig;
}
%end

%hook _TtC6Apollo19CompactPostCellNode
- (void)moreOptionsButtonTappedWithSender:(id)sender {
    ApolloAnimeArmFromPostCellNode(self);
    %orig;
}
- (void)longPressedWithGestureRecognizer:(UIGestureRecognizer *)recognizer {
    if (recognizer.state == UIGestureRecognizerStateBegan) ApolloAnimeArmFromPostCellNode(self);
    %orig;
}
%end

// The ••• in the nav bar while reading a post's comments.
%hook _TtC6Apollo22CommentsViewController
- (void)moreOptionsBarButtonItemTappedWithSender:(id)sender {
    // The media viewer's comments pane shares this class; its ••• is the
    // media's menu, not the post's.
    if (sAnimeLookup && !ApolloSwipeCommentsIsPaneCommentsController((UIViewController *)self)) {
        ApolloAnimeArm(ApolloObjectIvar(self, "link"), self);
    }
    %orig;
}
%end

BOOL ApolloAnimeTrackerHandleTappedURL(NSURL *url) {
    if (!sAnimeLookup || !sAnimeTrackerLinks) return NO;
    // Narrower than what a post is read for: only a series' own page on the
    // four trackers the setting names, never one of its tabs.
    ApolloAnimeReference *reference = ApolloAnimeReferenceForTappedURL(url);
    if (!reference) return NO;
    ApolloAnimeDetection *detection = [ApolloAnimeDetection new];
    detection.references = @[reference];
    detection.preferredKind = reference.kind;
    ApolloLog(@"[AnimeTracker] tapped a tracker link (site %ld); showing it on the user's tracker", (long)reference.site);
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloAnimeLookupPresentForLink(detection, url, nil);
    });
    return YES;
}

%ctor {
    %init;

    ApolloActionMenuSpec *spec = [ApolloActionMenuSpec new];
    spec.identifier = kAnimeLookupSpecIdentifier;
    spec.placement = ApolloActionMenuPlacementAppend;
    spec.legacyDismissesSheet = YES;
    spec.matches = ^BOOL(id actionController, __unused NSString *menuTitle) {
        id link = sAnimeArmedLink;
        UIViewController *presenter = sAnimeArmedPresenter;
        sAnimeArmedLink = nil;
        sAnimeArmedPresenter = nil;
        if (!sAnimeLookup || !link || CFAbsoluteTimeGetCurrent() - sAnimeArmedAt > 1.5) return NO;
        objc_setAssociatedObject(actionController, &kAnimeMenuLinkKey, link, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSHashTable *holder = [NSHashTable weakObjectsHashTable];
        if (presenter) [holder addObject:presenter];
        objc_setAssociatedObject(actionController, &kAnimeMenuPresenterKey, holder, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return YES;
    };
    spec.title = ^NSString *(__unused id controller, __unused UITableViewCell *donor) { return kAnimeLookupRowTitle; };
    spec.image = ^UIImage *(__unused id controller, __unused UITableViewCell *donor) {
        return ApolloActionMenuSymbolIcon(@"sparkle.magnifyingglass") ?: ApolloActionMenuSymbolIcon(@"magnifyingglass");
    };
    spec.perform = ^(id controller) {
        RDKLink *link = objc_getAssociatedObject(controller, &kAnimeMenuLinkKey);
        if (!link) return;
        UIViewController *presenter = [objc_getAssociatedObject(controller, &kAnimeMenuPresenterKey) anyObject];
        ApolloAnimeDetection *detection = ApolloAnimeDetectionForLink(link);
        __weak UIViewController *weakPresenter = presenter;
        dispatch_block_t show = ^{ ApolloAnimeLookupPresent(detection, weakPresenter); };
        if (!ApolloNativeActionMenuPerformAfterDismissal(controller, show)) show();
    };
    ApolloActionMenuRegister(spec);
    ApolloLog(@"[AnimeTracker] post menu hook installed");
}
