// ApolloSearchTabFixes.xm
//
// Search-tab fixes and enhancements:
//
// ── #646: suggestions list rests flush against the search bar (legacy/non-Liquid-Glass) ──
//
// Apollo's -[SearchViewController viewDidLoad] hardcodes
//   tableView.contentInset = UIEdgeInsetsMake(-35, 0, 0, 0)      (verified at 0x1002b3d84)
// to swallow the grouped table's automatic first-section top margin. The Trending state
// looks designed anyway because its first section carries the tall labelled
// "TRENDING SUBREDDITS" header — but the search-suggestions state ("Posts with …",
// subreddit autocomplete) has NO first-section header, so on the legacy (non-LG) chrome,
// where that automatic margin is exactly 35pt, the first card rests pixel-flush against
// the bar's hairline. Under Liquid Glass the same table geometry applies, but the floating
// search pill's chrome carries its own transparent breathing room below the pill, so the
// suggestions visibly rest ~19pt clear of it — that's why iOS 26 glass builds look correct
// and only legacy chrome shows the bug (verified A/B in the simulator on both shells). The
// same anchor mismatch is the "rows jump vertically" symptom when clearing/cancelling: the
// table cross-fades between two contents whose first sections rest 35pt apart.
//
// Fix (legacy chrome only — Liquid Glass is already right and must not gain extra air):
// while the search bar has text (suggestions/results showing), rest the first row a fixed
// 16pt below the bar by deriving the inset from the table's *measured* first-row origin
// (the empty self-sizing section-0 header, 35pt today) instead of trusting a constant:
//   inset.top = 16 - firstRowTop     (16 - 35 = -19 as shipped)
// When the text clears (keystroke delete, ⓧ, or Cancel), Apollo's own baseline inset is
// restored before the shared Search landing is shown again.
//
// ── #647: "Random Subreddit" shuffle icon is visibly thinner than its neighbours ──
//
// The random-subreddit asset (24×19pt) is drawn with ~1.0-1.3pt strokes while the
// option-trending icon (26×22pt) right above it uses ~1.7-2.0pt. Rather than swapping the
// glyph (an SF Symbol has a different shape), thicken the original artwork in place with a
// morphological dilation of its alpha mask (CIMorphologyMaximum, radius = scale/3 px ≈
// +0.33pt per side). Same glyph, same weave gaps, matched weight. The asset is referenced
// only by SearchViewController's cell provider (xrefs: 0x1002b3ab4 / 0x1002b4d58 /
// 0x1002b50e8), so patching it at the cell is complete coverage.
//
// ── #1887: no subreddit suggestions when a whole word is entered at once ──
//
// Apollo's text handler (0x1002b6894) treats the first change to an empty field as "enter
// search mode": it shows local matches (subscribed subreddits and so on) and returns. Only
// later changes schedule the 300 ms search_reddit_names request. Typing hides this, because
// the second letter asks. A swiped, pasted or dictated word is a single change, so Reddit
// was never asked and the list stayed empty.
//
// ── Reddit / Google search engine (feature request "In-app Google Search") ──
//
// This is the Search tab's one hook module, so Google mode rides on the hooks
// below instead of hooking SearchViewController a second time: viewDidLoad /
// viewDidAppear install and refresh the engine button (the field's magnifier)
// and the Google list, text changes and Cancel update that list, the keyboard's
// Search button is taken over only in Google mode, and a Search-tab re-select
// scrolls the Google list when it's up (ApolloGoogleSearchTab.{h,m}).
//
// ── Trending pull-to-refresh + Random NSFW action ──
//
// Hopper confirms the default state is section 2 = the Swift Optional<[String]>
// `trendingSubreddits` ivar and section 3 = one Random Subreddit row. Pull-to-refresh
// replaces that Swift value through ApolloSwiftIvarBridge, then reloads the native section.
// Random NSFW extends section 3 to two rows and still routes through the tweak's custom
// /r/randnsfw request rewrite; Reddit's original endpoint no longer exists.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreImage/CoreImage.h>
#import <objc/runtime.h>

#import "ApolloCommon.h"
#import "ApolloDuoSplitView.h"
#import "ApolloSearchLandingViewController.h"
#import "ApolloSearchRecents.h"
#import "ApolloSearchLandingPreferences.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloGoogleSearchTab.h"
#import "ApolloState.h"
#import "ApolloToast.h"
#import "Tweak.h"
#import "UserDefaultConstants.h"

@interface _TtC6Apollo20SearchViewController : UIViewController
- (void)apollo_refreshTrendingSubreddits:(UIRefreshControl *)refreshControl;
- (void)apollo_searchLandingChanged:(NSNotification *)notification;
@end

@interface ApolloSearchRefreshControl : UIRefreshControl
@end

@implementation ApolloSearchRefreshControl

- (void)layoutSubviews {
    [super layoutSubviews];
    if (!IsLiquidGlass()) return;

    // UIRefreshControl owns its transform while spinning, so a caller-applied
    // transform is reset. A negative bounds origin moves the rendered content
    // down without changing the table's pull threshold or content geometry.
    CGRect bounds = self.bounds;
    if (fabs(bounds.origin.y + 32.0) > 0.5) {
        bounds.origin.y = -32.0;
        self.bounds = bounds;
    }
}

@end

#ifdef __cplusplus
extern "C" {
#endif
extern void ApolloSwiftAssignOptionalStringArray(void *storage, const void *arrayObject);
extern void *ApolloSwiftCopyOptionalStringArray(const void *storage);
#ifdef __cplusplus
}
#endif

// MARK: - #646 helpers

// Visible padding between the search bar's bottom hairline and the first suggestions card.
// Matches what the Liquid Glass variant already shows (~16pt) and the reporter's mock (~14pt).
static const CGFloat kApolloSearchSuggestionsGap = 16.0;

static const void *kApolloSearchBaselineInsetKey = &kApolloSearchBaselineInsetKey;
static const void *kApolloSearchBaselineBounceKey = &kApolloSearchBaselineBounceKey;
static const void *kApolloSearchRefreshControlKey = &kApolloSearchRefreshControlKey;
static const void *kApolloSearchRefreshInFlightKey = &kApolloSearchRefreshInFlightKey;
static const void *kApolloSearchRandomNSFWActiveKey = &kApolloSearchRandomNSFWActiveKey;
static const void *kApolloSearchRandomNSFWSuppressedKey = &kApolloSearchRandomNSFWSuppressedKey;
static const void *kApolloSearchRandomNSFWInFlightKey = &kApolloSearchRandomNSFWInFlightKey;
static NSString *const kApolloRandomNSFWTitle = @"Random NSFW Subreddit";

// The controller's grouped UITableView. SearchViewController subclasses
// ApolloTableViewController, whose `tableView` ivar is ObjC-visible; fall back to a subview
// scan if the ivar ever moves.
static UITableView *ApolloSearchTabTableView(UIViewController *vc) {
    id tv = ApolloObjectIvar(vc, "tableView");
    if ([tv isKindOfClass:[UITableView class]]) return (UITableView *)tv;
    for (UIView *v in vc.viewIfLoaded.subviews) {
        if ([v isKindOfClass:[UITableView class]]) return (UITableView *)v;
    }
    return nil;
}

static UISearchBar *ApolloSearchTabSearchBar(UIViewController *vc) {
    UIView *titleView = vc.navigationItem.titleView;
    if ([titleView isKindOfClass:[UISearchBar class]]) return (UISearchBar *)titleView;

    id value = ApolloObjectIvar(vc, "searchBar");
    return [value isKindOfClass:[UISearchBar class]] ? value : nil;
}

static UIRefreshControl *ApolloSearchTabRefreshControl(UIViewController *vc) {
    UIRefreshControl *refresh =
        objc_getAssociatedObject(vc, kApolloSearchRefreshControlKey);
    if (refresh) return refresh;
    return ApolloSearchTabTableView(vc).refreshControl;
}

static BOOL ApolloSearchTabIsDefaultState(UIViewController *vc) {
    return ApolloSearchTabSearchBar(vc).text.length == 0;
}

static void ApolloSearchTabUpdateRefreshAvailability(UIViewController *vc) {
    UIRefreshControl *refresh = ApolloSearchTabRefreshControl(vc);
    BOOL defaultState = ApolloSearchTabIsDefaultState(vc);
    UITableView *tableView = ApolloSearchTabTableView(vc);
    if (refresh && tableView) {
        refresh.enabled = defaultState;
        if (defaultState) {
            if (tableView.refreshControl != refresh) {
                tableView.refreshControl = refresh;
            }
        } else {
            [refresh endRefreshing];
            if (tableView.refreshControl == refresh) {
                tableView.refreshControl = nil;
            }
        }
    }

    NSNumber *baselineBounce =
        objc_getAssociatedObject(vc, kApolloSearchBaselineBounceKey);
    if (tableView && baselineBounce) {
        tableView.alwaysBounceVertical =
            defaultState ? YES : baselineBounce.boolValue;
    }
}

static void *ApolloSearchTabTrendingStorage(UIViewController *vc) {
    if (!vc) return NULL;
    ptrdiff_t offset = ApolloIvarOffset(object_getClass(vc), "trendingSubreddits");
    return offset >= 0 ? (uint8_t *)(__bridge void *)vc + offset : NULL;
}

static NSArray<NSString *> *ApolloSearchTabCopyTrending(UIViewController *vc) {
    return (__bridge_transfer NSArray *)ApolloSwiftCopyOptionalStringArray(ApolloSearchTabTrendingStorage(vc));
}

static BOOL ApolloSearchTabAssignTrendingSubreddits(UIViewController *vc, NSArray<NSString *> *subreddits) {
    void *storage = ApolloSearchTabTrendingStorage(vc);
    if (!storage || !subreddits) return NO;
    ApolloSwiftAssignOptionalStringArray(storage, (__bridge const void *)subreddits);
    return YES;
}

static BOOL ApolloSearchTabRandomNSFWEnabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyShowRandNsfw];
}

static BOOL ApolloSearchTabRandomNSFWActive(UIViewController *vc) {
    NSNumber *active = objc_getAssociatedObject(vc, kApolloSearchRandomNSFWActiveKey);
    return active ? active.boolValue : ApolloSearchTabRandomNSFWEnabled();
}

static BOOL ApolloSearchTabRandomNSFWSuppressed(UIViewController *vc) {
    return [objc_getAssociatedObject(vc, kApolloSearchRandomNSFWSuppressedKey) boolValue];
}

static BOOL ApolloSearchTabIsRandomNSFWIndexPath(
    UIViewController *vc,
    NSIndexPath *indexPath
) {
    return indexPath.section == 3 &&
           indexPath.row == 1 &&
           ApolloSearchTabRandomNSFWActive(vc) &&
           !ApolloSearchTabRandomNSFWSuppressed(vc);
}

static void ApolloSearchTabSyncRandomNSFWSection(UIViewController *vc) {
    BOOL desired = ApolloSearchTabRandomNSFWEnabled();
    BOOL active = ApolloSearchTabRandomNSFWActive(vc);
    if (desired == active) return;
    UITableView *tableView = ApolloSearchTabTableView(vc);
    if (tableView.numberOfSections <= 3) return;

    if (!ApolloSearchTabIsDefaultState(vc)) {
        objc_setAssociatedObject(vc, kApolloSearchRandomNSFWActiveKey, @(desired),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(vc, kApolloSearchRandomNSFWSuppressedKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    NSIndexPath *extraRow = [NSIndexPath indexPathForRow:1 inSection:3];
    if (desired) {
        objc_setAssociatedObject(vc, kApolloSearchRandomNSFWActiveKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(vc, kApolloSearchRandomNSFWSuppressedKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [tableView insertRowsAtIndexPaths:@[extraRow]
                         withRowAnimation:UITableViewRowAnimationNone];
    } else {
        objc_setAssociatedObject(vc, kApolloSearchRandomNSFWSuppressedKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(vc, kApolloSearchRandomNSFWActiveKey, @NO,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [tableView deleteRowsAtIndexPaths:@[extraRow]
                         withRowAnimation:UITableViewRowAnimationNone];
    }
}

static BOOL ApolloSearchTabNativeSearching(UIViewController *vc) {
    ptrdiff_t offset = ApolloIvarOffset(object_getClass(vc), "searching");
    if (offset < 0) return !ApolloSearchTabIsDefaultState(vc);
    return (*((const uint8_t *)(__bridge const void *)vc + offset) & 1) != 0;
}

// Apollo's native text-change batch inserts/deletes exactly one section-3 row.
// Remove our extra row before entering search, then restore it after Apollo has
// inserted its native row when returning to the default state.
static void ApolloSearchTabPrepareForModeTransition(
    UIViewController *vc,
    BOOL nextDefaultState
) {
    BOOL wasSearching = ApolloSearchTabNativeSearching(vc);
    BOOL enteringSearch = !wasSearching && !nextDefaultState;
    if (!enteringSearch ||
        !ApolloSearchTabRandomNSFWActive(vc) ||
        ApolloSearchTabRandomNSFWSuppressed(vc)) {
        if (!nextDefaultState) {
            objc_setAssociatedObject(vc, kApolloSearchRandomNSFWSuppressedKey, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    UITableView *tableView = ApolloSearchTabTableView(vc);
    if (tableView.numberOfSections <= 3) return;
    objc_setAssociatedObject(vc, kApolloSearchRandomNSFWSuppressedKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [tableView deleteRowsAtIndexPaths:@[
        [NSIndexPath indexPathForRow:1 inSection:3]
    ] withRowAnimation:UITableViewRowAnimationNone];
}

static void ApolloSearchTabFinishModeTransition(
    UIViewController *vc,
    BOOL nextDefaultState
) {
    if (!nextDefaultState ||
        !ApolloSearchTabRandomNSFWActive(vc) ||
        !ApolloSearchTabRandomNSFWSuppressed(vc)) {
        return;
    }

    UITableView *tableView = ApolloSearchTabTableView(vc);
    if (tableView.numberOfSections <= 3) return;
    objc_setAssociatedObject(vc, kApolloSearchRandomNSFWSuppressedKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [tableView insertRowsAtIndexPaths:@[
        [NSIndexPath indexPathForRow:1 inSection:3]
    ] withRowAnimation:UITableViewRowAnimationNone];
}

// Re-anchor the table's top inset for the current mode. `searching` == the bar has text
// (Apollo shows suggestions/results); otherwise Apollo's own baseline inset is restored.
static void ApolloSearchTabApplyTopInset(UIViewController *vc, UISearchBar *bar) {
    UITableView *tv = ApolloSearchTabTableView(vc);
    if (!tv) return;

    // Capture Apollo's baseline (-35 as shipped) the first time through, before we have
    // ever written to the inset, so restores always land on the app's own value.
    NSNumber *baseline = objc_getAssociatedObject(vc, kApolloSearchBaselineInsetKey);
    if (!baseline) {
        baseline = @(tv.contentInset.top);
        objc_setAssociatedObject(vc, kApolloSearchBaselineInsetKey, baseline,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGFloat target = (CGFloat)baseline.doubleValue;
    BOOL searching = bar.text.length > 0;
    if (searching && !IsLiquidGlass() && tv.numberOfSections > 0) {
        // The suggestions section carries an *empty* self-sizing header (Apollo's spacer),
        // so the first visible content is row 0, resting at content-y == that header's
        // height (35pt today). Measure it rather than assume, in case UIKit resizes it.
        CGFloat firstRowTop = [tv numberOfRowsInSection:0] > 0
            ? CGRectGetMinY([tv rectForRowAtIndexPath:[NSIndexPath indexPathForRow:0
                                                                         inSection:0]])
            : CGRectGetHeight([tv rectForHeaderInSection:0]);
        CGFloat padded = kApolloSearchSuggestionsGap - firstRowTop;
        // Never tighter than Apollo's own inset (paranoia against a weird readback).
        if (padded > target) target = padded;
    }

    UIEdgeInsets inset = tv.contentInset;
    if (fabs(inset.top - target) < 1.0) return;   // LG computes ≈ baseline → true no-op

    // Was the table parked at its rest offset? (It always is during the type/clear/cancel
    // transitions this hook runs on; only a mid-scroll change should keep the offset.)
    BOOL parked = tv.contentOffset.y <= -(tv.adjustedContentInset.top - 0.5) &&
                  !tv.isDragging && !tv.isDecelerating;

    CGFloat oldTop = inset.top;
    inset.top = target;
    tv.contentInset = inset;

    // Changing contentInset does not move contentOffset, so re-park at the new rest or the
    // padding stays invisible until the next user scroll.
    if (parked) {
        [tv setContentOffset:CGPointMake(tv.contentOffset.x, -tv.adjustedContentInset.top)
                    animated:NO];
    }
    ApolloLog(@"[SearchTabFixes] top inset %.1f → %.1f (searching=%d, parked=%d)",
              oldTop, target, searching, parked);
}

// MARK: - #647 helpers

// Two distinct associations: the source image caches its thickened output (render once per
// asset load), while the output itself carries a marker so a re-dequeued cell already
// showing our image is recognized and left alone.
static const void *kApolloThickenedIconCacheKey  = &kApolloThickenedIconCacheKey;
static const void *kApolloThickenedIconMarkerKey = &kApolloThickenedIconMarkerKey;

// Dilate the template icon's alpha by ~scale/3 px per side (≈0.33pt): the 1pt strokes of
// random-subreddit come out ~1.7pt, matching option-trending. Cached on the source UIImage
// so the CI render runs once per asset load.
static UIImage *ApolloThickenedTemplateIcon(UIImage *src) {
    if (!src || !src.CGImage) return nil;
    UIImage *cached = objc_getAssociatedObject(src, kApolloThickenedIconCacheKey);
    if (cached) return cached;

    CIFilter *dilate = [CIFilter filterWithName:@"CIMorphologyMaximum"];
    if (!dilate) return nil;
    [dilate setValue:[CIImage imageWithCGImage:src.CGImage] forKey:kCIInputImageKey];
    [dilate setValue:@(src.scale / 3.0) forKey:@"inputRadius"];
    CIImage *out = dilate.outputImage;
    if (!out) return nil;

    static CIContext *ctx;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ ctx = [CIContext contextWithOptions:nil]; });
    CGImageRef cg = [ctx createCGImage:out fromRect:out.extent];
    if (!cg) return nil;

    UIImage *thick = [[UIImage imageWithCGImage:cg scale:src.scale orientation:src.imageOrientation]
                          imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    CGImageRelease(cg);
    if (thick) {
        objc_setAssociatedObject(src, kApolloThickenedIconCacheKey, thick,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(thick, kApolloThickenedIconMarkerKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloLog(@"[SearchTabFixes] thickened random-subreddit icon %@ → %@",
                  NSStringFromCGSize(src.size), NSStringFromCGSize(thick.size));
    }
    return thick;
}

// MARK: - Shared Search landing
// The native table keeps owning search state, trending data and navigation.
// Only its empty-query presentation is replaced; narrowing a split pane is
// handled by the child controller's ordinary Auto Layout stack.
static char kSearchLandingController, kSearchLandingUpdatePending, kSearchLandingPriorTopEdge, kSearchLandingTableWasHidden, kSearchLandingReplayCount, kSearchTrendingConfiguration;

static ApolloSearchLandingViewController *ApolloSearchTabLanding(UIViewController *vc) {
    return objc_getAssociatedObject(vc, &kSearchLandingController);
}

static void ApolloSearchTabSetLandingVisible(UIViewController *vc, BOOL show) {
    ApolloSearchLandingViewController *landing = ApolloSearchTabLanding(vc);
    if (!landing || show == !landing.view.hidden) return;
    UITableView *table = ApolloSearchTabTableView(vc);
    if (show) {
        objc_setAssociatedObject(vc, &kSearchLandingTableWasHidden, @(table.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        table.hidden = YES;
        [vc.view bringSubviewToFront:landing.view];
    } else {
        NSNumber *wasHidden = objc_getAssociatedObject(vc, &kSearchLandingTableWasHidden);
        if (wasHidden) table.hidden = wasHidden.boolValue;
        objc_setAssociatedObject(vc, &kSearchLandingTableWasHidden, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [landing.refreshControl endRefreshing];
    }
    landing.view.hidden = !show;
    landing.scrollView.scrollsToTop = show;
    if (@available(iOS 15.0, *)) {
        if (show) {
            id previous = [vc contentScrollViewForEdge:NSDirectionalRectEdgeTop];
            objc_setAssociatedObject(vc, &kSearchLandingPriorTopEdge, previous ?: NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [vc setContentScrollView:landing.scrollView forEdge:NSDirectionalRectEdgeTop];
        } else {
            id previous = objc_getAssociatedObject(vc, &kSearchLandingPriorTopEdge);
            if (previous && [vc contentScrollViewForEdge:NSDirectionalRectEdgeTop] == landing.scrollView)
                [vc setContentScrollView:previous == NSNull.null ? nil : previous forEdge:NSDirectionalRectEdgeTop];
            objc_setAssociatedObject(vc, &kSearchLandingPriorTopEdge, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void ApolloSearchTabOpenSubreddit(UIViewController *vc, NSString *name) {
    UITableView *table = ApolloSearchTabTableView(vc);
    if (ApolloDuoSplitIsResizing() ||
        !vc.viewIfLoaded.window || !name.length || !ApolloSearchTabIsDefaultState(vc) ||
        vc.navigationController.transitionCoordinator || vc.presentedViewController) return;
    [ApolloSearchTabSearchBar(vc) resignFirstResponder];
    NSArray<NSString *> *trending = ApolloSearchTabCopyTrending(vc);
    NSUInteger row = [trending indexOfObjectPassingTest:^BOOL(NSString *value, NSUInteger index, BOOL *stop) {
        return [value caseInsensitiveCompare:name] == NSOrderedSame;
    }];
    if (!trending) row = NSNotFound;
    if (row != NSNotFound) {
        [table.delegate tableView:table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:2]];
        return;
    }

    // Search's section-2 delegate synchronously reads a Swift string, creates
    // PostsType.subreddit, then pushes on its own navigation controller (Apollo
    // 1.15.11: 0x1002b6238–0x1002b638c). It has no ObjC name-based initializer.
    // Replay that native route for a recent item. Keep the native row count
    // stable during synchronous navigation/layout reentry, and invalidate any
    // cells materialized during the replay after restoring the exact model.
    // The global URL router would take the user out of the Search tab.
    void *storage = ApolloSearchTabTrendingStorage(vc);
    if (!storage) return;
    NSMutableArray<NSString *> *selectionModel = trending ? [trending mutableCopy] : [NSMutableArray array];
    if (selectionModel.count) selectionModel[0] = name;
    else [selectionModel addObject:name];
    objc_setAssociatedObject(vc, &kSearchLandingReplayCount, @(trending.count), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        ApolloSwiftAssignOptionalStringArray(storage, (__bridge const void *)selectionModel);
        [table.delegate tableView:table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:2]];
    } @finally {
        ApolloSwiftAssignOptionalStringArray(storage, (__bridge const void *)trending);
        objc_setAssociatedObject(vc, &kSearchLandingReplayCount, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [table reloadData];
    }
}

static NSArray<NSString *> *ApolloSearchTabTrendingConfiguration(void) {
    return @[sTrendingSubredditsSource ?: @"", sTrendingSubredditsLimit ?: @""];
}

static void ApolloSearchTabRefreshChangedTrending(UIViewController *vc) {
    // Returning from Settings should apply a larger limit/source immediately.
    // History visits and section reordering must never cause a network refresh.
    if (!vc.viewIfLoaded.window || !ApolloSearchTabIsDefaultState(vc) ||
        [objc_getAssociatedObject(vc, kApolloSearchRefreshInFlightKey) boolValue]) return;
    NSArray *previous = objc_getAssociatedObject(vc, &kSearchTrendingConfiguration);
    NSArray *current = ApolloSearchTabTrendingConfiguration();
    if (previous && ![previous isEqualToArray:current])
        [(_TtC6Apollo20SearchViewController *)vc apollo_refreshTrendingSubreddits:nil];
}

static void ApolloSearchTabUpdateLanding(UIViewController *vc) {
    BOOL show = ApolloSearchTabIsDefaultState(vc);
    ApolloSearchLandingViewController *landing = ApolloSearchTabLanding(vc);
    if (!landing && show && ApolloSearchTabTableView(vc)) {
        // Use Apollo's original artwork, including the same #647 weight fix
        // applied to its native Random Subreddit row below.
        UIImage *trendingIcon = [[UIImage imageNamed:@"option-trending"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        UIImage *randomSource = [UIImage imageNamed:@"random-subreddit"];
        UIImage *randomIcon = ApolloThickenedTemplateIcon(randomSource) ?: [randomSource imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        landing = [[ApolloSearchLandingViewController alloc] initWithTrendingIcon:trendingIcon randomIcon:randomIcon];
        __weak UIViewController *weakVC = vc;
        landing.selectSubreddit = ^(NSString *name) {
            UIViewController *controller = weakVC;
            if (controller) ApolloSearchTabOpenSubreddit(controller, name);
        };
        landing.selectRandom = ^(BOOL nsfw) {
            UIViewController *controller = weakVC;
            UITableView *table = ApolloSearchTabTableView(controller);
            if (ApolloDuoSplitIsResizing() ||
                !controller.viewIfLoaded.window || !ApolloSearchTabIsDefaultState(controller) ||
                controller.navigationController.transitionCoordinator) return;
            [ApolloSearchTabSearchBar(controller) resignFirstResponder];
            [table.delegate tableView:table didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:nsfw ? 1 : 0 inSection:3]];
        };
        landing.refreshRequested = ^(UIRefreshControl *refresh) {
            [(_TtC6Apollo20SearchViewController *)weakVC apollo_refreshTrendingSubreddits:refresh];
        };
        [vc addChildViewController:landing];
        landing.view.frame = vc.view.bounds;
        landing.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        landing.view.hidden = YES;
        [vc.view addSubview:landing.view];
        [landing didMoveToParentViewController:vc];
        objc_setAssociatedObject(vc, &kSearchLandingController, landing, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [NSNotificationCenter.defaultCenter addObserver:vc selector:@selector(apollo_searchLandingChanged:)
            name:ApolloSearchRecentsDidChangeNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:vc selector:@selector(apollo_searchLandingChanged:)
            name:ApolloSearchLandingSettingsDidChangeNotification object:nil];
    }
    if (show && landing) {
        NSArray<NSString *> *trending = ApolloSearchTabCopyTrending(vc) ?: @[];
        if (sTrendingSubredditsLimit.length) {
            NSUInteger limit = (NSUInteger)MAX(0, sTrendingSubredditsLimit.integerValue);
            if (trending.count > limit) trending = [trending subarrayWithRange:NSMakeRange(0, limit)];
        }
        [landing updateTrending:trending
                         recent:ApolloSearchRecentSubreddits()
                     randomNSFW:ApolloSearchTabRandomNSFWActive(vc) && !ApolloSearchTabRandomNSFWSuppressed(vc)];
    }
    ApolloSearchTabSetLandingVisible(vc, show);
}

static void ApolloSearchTabScheduleLandingUpdate(UIViewController *vc) {
    if (objc_getAssociatedObject(vc, &kSearchLandingUpdatePending)) return;
    objc_setAssociatedObject(vc, &kSearchLandingUpdatePending, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIViewController *weakVC = vc;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *controller = weakVC;
        if (!controller) return;
        objc_setAssociatedObject(controller, &kSearchLandingUpdatePending, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloSearchTabUpdateLanding(controller);
    });
}

%hook _TtC6Apollo20SearchViewController

// MARK: Trending refresh

- (void)viewDidLoad {
    %orig;

    UITableView *tableView = ApolloSearchTabTableView(self);
    if (tableView && !ApolloSearchTabRefreshControl(self)) {
        objc_setAssociatedObject(self, kApolloSearchBaselineBounceKey,
                                 @(tableView.alwaysBounceVertical),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIRefreshControl *refresh = [[ApolloSearchRefreshControl alloc] init];
        [refresh addTarget:self
                    action:@selector(apollo_refreshTrendingSubreddits:)
          forControlEvents:UIControlEventValueChanged];
        tableView.refreshControl = refresh;
        objc_setAssociatedObject(self, kApolloSearchRefreshControlKey, refresh,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    objc_setAssociatedObject(self, kApolloSearchRandomNSFWActiveKey,
                             @(ApolloSearchTabRandomNSFWEnabled()),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, kApolloSearchRandomNSFWSuppressedKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloSearchTabUpdateRefreshAvailability(self);
    ApolloGoogleSearchTabViewDidLoad(self);
    objc_setAssociatedObject(self, &kSearchTrendingConfiguration,
        ApolloSearchTabTrendingConfiguration(), OBJC_ASSOCIATION_COPY_NONATOMIC);
    ApolloSearchTabScheduleLandingUpdate(self);
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    ApolloSearchTabSyncRandomNSFWSection(self);
    ApolloSearchTabUpdateRefreshAvailability(self);
    ApolloGoogleSearchTabViewDidAppear(self);
    ApolloSearchTabRefreshChangedTrending(self);
    ApolloSearchTabUpdateLanding(self);
    [ApolloSearchTabLanding(self) refreshTheme];
}

- (void)viewDidLayoutSubviews {
    %orig;
    ApolloSearchLandingViewController *landing = ApolloSearchTabLanding(self);
    BOOL shouldShow = ApolloSearchTabIsDefaultState(self);
    if (shouldShow != (landing && !landing.view.hidden)) ApolloSearchTabScheduleLandingUpdate(self);
}

%new
- (void)apollo_searchLandingChanged:(NSNotification *)notification {
    if ([notification.name isEqualToString:ApolloSearchLandingSettingsDidChangeNotification])
        ApolloSearchTabRefreshChangedTrending(self);
    ApolloSearchTabScheduleLandingUpdate(self);
}

%new
- (void)apollo_refreshTrendingSubreddits:(UIRefreshControl *)refreshControl {
    if (!ApolloSearchTabIsDefaultState(self)) {
        [refreshControl endRefreshing];
        return;
    }
    if ([objc_getAssociatedObject(self, kApolloSearchRefreshInFlightKey) boolValue]) {
        [refreshControl endRefreshing];
        return;
    }
    objc_setAssociatedObject(self, kApolloSearchRefreshInFlightKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    objc_setAssociatedObject(self, &kSearchTrendingConfiguration,
        ApolloSearchTabTrendingConfiguration(), OBJC_ASSOCIATION_COPY_NONATOMIC);
    __weak UIViewController *weakSelf = self;
    __weak UIRefreshControl *weakRefresh = refreshControl;
    ApolloRefreshTrendingSubreddits(
        ^(NSArray<NSString *> *subreddits, NSError *error) {
            UIViewController *controller = weakSelf;
            [weakRefresh endRefreshing];
            if (!controller) return;
            objc_setAssociatedObject(controller, kApolloSearchRefreshInFlightKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);

            if (error) {
                ApolloLogError(@"[SearchTabFixes] trending refresh failed: %@",
                          error.localizedDescription);
                ApolloShowToastWithStyle(
                    @"Couldn't Refresh Trending Subreddits",
                    error.localizedDescription,
                    ApolloToastStyleError,
                    nil);
                return;
            }

            if (!ApolloSearchTabAssignTrendingSubreddits(controller, subreddits ?: @[])) {
                ApolloLog(@"[SearchTabFixes] trendingSubreddits ivar unavailable");
                ApolloShowToastWithStyle(
                    @"Couldn't Refresh Trending Subreddits",
                    @"Apollo's trending list storage was unavailable.",
                    ApolloToastStyleError,
                    nil);
                return;
            }

            UITableView *tableView = ApolloSearchTabTableView(controller);
            if (ApolloSearchTabIsDefaultState(controller) &&
                tableView.numberOfSections > 2) {
                [tableView reloadSections:[NSIndexSet indexSetWithIndex:2]
                         withRowAnimation:UITableViewRowAnimationAutomatic];
            }
            ApolloSearchTabScheduleLandingUpdate(controller);
            ApolloSearchTabRefreshChangedTrending(controller);
            ApolloLog(@"[SearchTabFixes] refreshed %lu trending subreddit(s)",
                      (unsigned long)subreddits.count);
        });
}

// MARK: #646 — re-anchor on every state change that swaps the table's content mode.

- (void)searchBar:(UISearchBar *)bar textDidChange:(NSString *)text {
    BOOL nextDefaultState = text.length == 0;
    BOOL wasSearching = ApolloSearchTabNativeSearching(self);
    if (!nextDefaultState) ApolloSearchTabSetLandingVisible(self, NO);
    ApolloSearchTabPrepareForModeTransition(self, nextDefaultState);
    %orig;
    // #1887: that call only entered search mode. Run Apollo's handler again as if
    // another key was pressed, which asks Reddit for suggestions. A lone first letter
    // is left alone, so typing normally sends no extra request.
    if (!wasSearching && text.length > 1 && ApolloSearchTabNativeSearching(self)) {
        ApolloLog(@"[SearchTabFixes] %lu characters entered at once; asking Reddit for suggestions",
                  (unsigned long)text.length);
        %orig;
    }
    ApolloSearchTabFinishModeTransition(self, nextDefaultState);
    ApolloSearchTabApplyTopInset(self, bar);
    ApolloSearchTabUpdateRefreshAvailability(self);
    // Google mode: Apollo's own suggestions above still update (hidden under
    // the Google list), so switching back to Reddit shows current ones.
    ApolloGoogleSearchTabTextDidChange(self, text);
    ApolloSearchTabRefreshChangedTrending(self);
    ApolloSearchTabUpdateLanding(self);
}

// Google mode runs its own search; Reddit mode is Apollo's, untouched.
- (void)searchBarSearchButtonClicked:(UISearchBar *)bar {
    if (ApolloGoogleSearchTabHandleSearchButton(self, bar)) return;
    %orig;
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)bar {
    ApolloSearchTabPrepareForModeTransition(self, YES);
    %orig;
    ApolloSearchTabFinishModeTransition(self, YES);
    ApolloSearchTabApplyTopInset(self, bar);
    ApolloSearchTabUpdateRefreshAvailability(self);
    ApolloGoogleSearchTabDidCancel(self);
    ApolloSearchTabRefreshChangedTrending(self);
    ApolloSearchTabUpdateLanding(self);
}

// MARK: Random action group

- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    NSInteger count = %orig;
    NSNumber *replayCount = objc_getAssociatedObject(self, &kSearchLandingReplayCount);
    if (section == 2 && replayCount) return replayCount.integerValue;
    // Native trending arrives asynchronously and reloads section 2. Coalesce
    // its datasource callback so the landing follows the same model.
    if (section == 2) ApolloSearchTabScheduleLandingUpdate(self);
    if (section == 3 &&
        count == 1 &&
        ApolloSearchTabRandomNSFWActive(self) &&
        !ApolloSearchTabRandomNSFWSuppressed(self)) {
        return 2;
    }
    return count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = %orig;
    if (ApolloSearchTabIsRandomNSFWIndexPath(self, indexPath)) {
        cell.textLabel.text = kApolloRandomNSFWTitle;
        cell.accessibilityLabel = kApolloRandomNSFWTitle;
    }

    // #647 — swap in the weight-matched icon on both random-action rows.
    if ([cell.reuseIdentifier isEqualToString:@"RandomSubredditCell"]) {
        cell.accessibilityLabel = cell.textLabel.text;
        UIImage *src = cell.imageView.image;
        // Idempotent: a re-dequeued cell already showing our output is left alone.
        if (src && !objc_getAssociatedObject(src, kApolloThickenedIconMarkerKey)) {
            UIImage *thick = ApolloThickenedTemplateIcon(src);
            if (thick) {
                cell.imageView.image = thick;
                if (cell.imageView.highlightedImage) {
                    cell.imageView.highlightedImage = thick;
                }
            }
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView
 didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (!ApolloSearchTabIsRandomNSFWIndexPath(self, indexPath)) {
        %orig;
        return;
    }

    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (sRandNsfwSubredditsSource.length == 0) {
        ApolloShowToastWithStyle(
            @"Random NSFW Source Required",
            @"Configure a Random NSFW source in Apollo Reborn settings.",
            ApolloToastStyleError,
            nil);
        return;
    }
    if ([objc_getAssociatedObject(self, kApolloSearchRandomNSFWInFlightKey) boolValue]) {
        return;
    }
    objc_setAssociatedObject(self, kApolloSearchRandomNSFWInFlightKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    __weak UIViewController *weakSelf = self;
    ApolloPrepareRandomNSFWSubredditSource(^(NSError *error) {
        UIViewController *controller = weakSelf;
        if (!controller) return;
        objc_setAssociatedObject(controller, kApolloSearchRandomNSFWInFlightKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (error) {
            ApolloLog(@"[SearchTabFixes] Random NSFW source unavailable: %@",
                      error.localizedDescription);
            ApolloShowToastWithStyle(
                @"Couldn't Load Random NSFW Subreddit",
                error.localizedDescription,
                ApolloToastStyleError,
                nil);
            return;
        }

        NSURL *url = [NSURL URLWithString:@"https://reddit.com/r/randnsfw"];
        if (!ApolloRouteResolvedURLViaApolloScheme(url)) {
            ApolloShowToastWithStyle(
                @"Couldn't Open Random NSFW Subreddit",
                @"Apollo's native subreddit router was unavailable.",
                ApolloToastStyleError,
                nil);
        }
    });
}

%end

// Apollo requires an exact top-offset match before focusing Search (0x10008907c).
// Handle Search-root re-selection here so subpixel offsets cannot block focus.
%hook ApolloSearchTabSceneDelegate

- (BOOL)tabBarController:(UITabBarController *)tabs
 shouldSelectViewController:(UIViewController *)page {
    if (page != tabs.selectedViewController ||
        ![page isKindOfClass:UINavigationController.class]) {
        return %orig(tabs, page);
    }
    UINavigationController *nav = (UINavigationController *)page;
    UIViewController *root = nav.viewControllers.firstObject;
    if (nav.viewControllers.count != 1 ||
        ![root isKindOfClass:objc_getClass("_TtC6Apollo20SearchViewController")]) {
        return %orig(tabs, page);
    }
    if (tabs.presentedViewController || nav.presentedViewController ||
        root.presentedViewController || nav.transitionCoordinator ||
        !root.viewIfLoaded.window) return NO;
    // Google mode's result list sits over Apollo's table; it gets the reselect.
    if (ApolloGoogleSearchTabHandleReselect(root)) return NO;
    ApolloSearchLandingViewController *landing = ApolloSearchTabLanding(root);
    if (landing && !landing.view.hidden) {
        UIScrollView *scroll = landing.scrollView;
        if (scroll.dragging || scroll.decelerating) return NO;
        if (scroll.contentOffset.y > -scroll.adjustedContentInset.top + 1)
            [landing scrollToTopAnimated:!UIAccessibilityIsReduceMotionEnabled()];
        else [ApolloSearchTabSearchBar(root) becomeFirstResponder];
        return NO;
    }

    UITableView *table = ApolloSearchTabTableView(root);
    UISearchBar *bar = ApolloSearchTabSearchBar(root);
    if (!table || !bar.window) return %orig(tabs, page);
    if (table.isDragging || table.isDecelerating) return NO;

    // Allow one point for rounding; scroll to the top before focusing on the next tap.
    CGFloat top = -table.adjustedContentInset.top;
    CGFloat offset = table.contentOffset.y;
    if (offset > top + 1.0) {
        [table setContentOffset:CGPointMake(table.contentOffset.x, top)
                       animated:!UIAccessibilityIsReduceMotionEnabled()];
        ApolloLog(@"[SearchTabFixes] reselect scroll-to-top offset=%.3f top=%.3f",
                  offset, top);
    } else {
        BOOL focused = [bar becomeFirstResponder];
        ApolloLog(@"[SearchTabFixes] reselect focus=%d offset=%.3f top=%.3f nativeTop=%.3f",
                  focused, offset, top,
                  -root.view.safeAreaInsets.top - table.contentInset.top);
    }
    // Prevent UIKit from handling the same re-selection again.
    return NO;
}

%end

%ctor {
    %init(ApolloSearchTabSceneDelegate = objc_getClass("_TtC6Apollo13SceneDelegate"));
}
