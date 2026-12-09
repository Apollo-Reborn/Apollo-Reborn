// iPad Liquid Glass uses text tabs at the top or bottom, with separate
// title/search rows beneath the top tabs. Under UIKit's top tabs (Liquid Glass
// or the classic look) the Search tab shows a search button that swaps the
// tabs for its field. The bottom tabs are UIKit's own floating bottom bar, so
// iPhone's tab bar code runs them unchanged.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "ApolloCommon.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"
#import "ApolloNavigationTitlePresentation.h"

#import "ApolloClasses.h"
#import "ApolloIPadTabBarBottom.h"
#import "ApolloUserAvatars.h"
#import "ApolloSwiftRuntime.h"
#import "ipad/ApolloPaneLayout.h"

static char kIPadTabGlyphViewKey;
static char kIPadTopTabsMovedKey;
static char kIPadPageSizeClassKey;
static CGFloat const ApolloIPadTabAvatarSide = 28.0;
static CGFloat const ApolloIPadTabIconSide = 24.0;

UIImage *ApolloIPadTabGlyph(UITabBarItem *item, BOOL *isAvatar) {
    UIImage *avatar = ApolloProfileTabAvatarImageForItem(item);
    if (isAvatar) *isAvatar = avatar != nil;
    if (avatar) return avatar;
    if (!sHideTabBarTitles) return nil;
    return [item.image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

UIImageView *ApolloIPadTabGlyphView(UIView *host, UIImage *glyph, BOOL isAvatar) {
    UIImageView *glyphView = objc_getAssociatedObject(host, &kIPadTabGlyphViewKey);
    if (!glyph) {
        [glyphView removeFromSuperview];
        return nil;
    }
    if (!glyphView) {
        glyphView = [UIImageView new];
        glyphView.contentMode = UIViewContentModeScaleAspectFit;
        glyphView.userInteractionEnabled = NO;
        glyphView.isAccessibilityElement = NO;
        objc_setAssociatedObject(host, &kIPadTabGlyphViewKey, glyphView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (glyphView.image != glyph) glyphView.image = glyph;
    glyphView.tag = isAvatar; // read back by ApolloIPadTabGlyphSize
    if (glyphView.superview != host) [host addSubview:glyphView];
    return glyphView;
}

CGSize ApolloIPadTabGlyphSize(UIImageView *glyphView) {
    CGFloat side = glyphView.tag ? ApolloIPadTabAvatarSide : ApolloIPadTabIconSide;
    return CGSizeMake(side, side);
}

CGFloat ApolloIPadTabEvenTitleWidth(UIFont *font) {
    if (!sHideTabBarTitles || !font) return 0;
    UIViewController *tabs = ApolloMainTabBarController();
    if (![tabs isKindOfClass:UITabBarController.class]) return 0;
    CGFloat total = 0;
    NSUInteger count = 0;
    for (UIViewController *page in ((UITabBarController *)tabs).viewControllers) {
        NSString *title = page.tabBarItem.title;
        if (!title.length) continue;
        total += ceil([title sizeWithAttributes:@{NSFontAttributeName: font}].width);
        count++;
    }
    return count ? ceil(total / count) : 0;
}

static char kIPadSearchReservation;
static char kIPadClearanceScheduled;
static char kIPadButtonRowHosts;
static char kIPadButtonRowReservation;
static char kIPadButtonNativeFrame;
static char kIPadButtonApplyingFrame;
static char kIPadSearchOpening;
static char kIPadSearchButtonItem;
static char kIPadSearchCancelItem;
static char kIPadSearchHidTabs;
static char kIPadSearchSettlePending;

// Search reserves a row on the navigation controller so UIKit measures its
// search field before presentation. Only the native button platter should
// counter that reservation: the title and search keep their separate rows.
// Keep the original controls, menus, accessibility and back action intact.
static void ApolloIPadAlignNavigationButtons(UINavigationController *nav) {
    if (!IsLiquidGlass()) return;
    UINavigationBar *bar = nav.navigationBar;
    CGFloat reservation = [objc_getAssociatedObject(nav, &kIPadSearchReservation) doubleValue];
    CGFloat wanted = sIPadTabBarBottom ? 0 : -reservation;
    NSMutableArray<UIView *> *hosts = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:bar];
    for (NSUInteger index = 0; index < queue.count; index++) {
        UIView *view = queue[index];
        if ([NSStringFromClass(view.class) containsString:@"NavigationBarPlatterContainer"]) {
            NSValue *savedFrame = objc_getAssociatedObject(view, &kIPadButtonNativeFrame);
            CGRect nativeFrame = savedFrame ? savedFrame.CGRectValue : view.frame;
            objc_setAssociatedObject(view, &kIPadButtonNativeFrame, [NSValue valueWithCGRect:nativeFrame], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(view, &kIPadButtonRowReservation, @(wanted), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CGRect target = CGRectOffset(nativeFrame, 0, wanted);
            if (!CGRectEqualToRect(view.frame, target)) {
                objc_setAssociatedObject(view, &kIPadButtonApplyingFrame, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                view.frame = target;
                objc_setAssociatedObject(view, &kIPadButtonApplyingFrame, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                ApolloLog(@"[IPadButtonRow] offset %.0fpt", wanted);
            }
            if (fabs(wanted) > 0.5) [hosts addObject:view];
            continue;
        }
        [queue addObjectsFromArray:view.subviews];
    }
    objc_setAssociatedObject(bar, &kIPadButtonRowHosts, hosts, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// The shifted buttons can sit above the navigation bar's bounds. Route only
// actual control hits through their native platter, leaving empty space to
// the floating tabs/content. A visual translation alone would lose the taps.
static UIView *ApolloIPadNavigationButtonHit(UINavigationBar *bar, CGPoint point, UIEvent *event) {
    NSArray<UIView *> *hosts = objc_getAssociatedObject(bar, &kIPadButtonRowHosts);
    for (UIView *host in hosts.reverseObjectEnumerator) {
        if (!host.window || host.hidden || host.alpha <= 0.01 || !host.userInteractionEnabled) continue;
        UIView *hit = [host hitTest:[host convertPoint:point fromView:bar] withEvent:event];
        for (UIView *view = hit; view && view != host; view = view.superview) {
            if ([view isKindOfClass:UIControl.class]) return hit;
        }
    }
    return nil;
}

// iPad Layout keeps UIKit's tabs and hides Tab Bar Position, so a Bottom saved
// before it was turned on doesn't apply there.
BOOL ApolloIPadTabsAtBottom(void) {
    return sIPadTabBarBottom && !ApolloPaneLayoutActive();
}

// iPad Layout's tabs stay put on scroll, as they always have.
static BOOL ApolloIPadTopTabsShown(UITabBarController *tabs) {
    return !sIPadTabBarBottom && !ApolloPaneLayoutActive() &&
        tabs.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular;
}

BOOL ApolloIPadTabsNeedScrollHiding(void) {
    if (!IsLiquidGlass() || UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) return NO;
    UIViewController *tabs = ApolloMainTabBarController();
    return [tabs isKindOfClass:UITabBarController.class] && ApolloIPadTopTabsShown((UITabBarController *)tabs);
}

// UIKit's top tabs: _UIFloatingTabBar in the controller's own tab container.
static UIView *ApolloIPadFloatingTabBar(UITabBarController *tabs) {
    if (!ApolloClassUIFloatingTabBar) return nil;
    for (UIView *container in tabs.view.subviews) {
        for (UIView *view in container.subviews) {
            if ([view isKindOfClass:ApolloClassUIFloatingTabBar]) return view;
        }
    }
    return nil;
}

// Top tabs sit above the header, so they go only when it does (Hide Header on
// Scroll), sliding up and fading with it.
void ApolloIPadTopTabsSetHeaderHidden(UITabBarController *tabs, BOOL hidden, BOOL animated) {
    if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad || !IsLiquidGlass()) return;
    UIView *bar = ApolloIPadTopTabsShown(tabs) ? ApolloIPadFloatingTabBar(tabs) : nil;
    if (!bar) return;
    // Slide by the untransformed bottom edge: frame already includes the slide,
    // so measuring it again would undo a hide on a repeated call.
    CGFloat bottom = bar.center.y + CGRectGetHeight(bar.bounds) / 2.0;
    CGAffineTransform target = hidden ? CGAffineTransformMakeTranslation(0, -bottom) : CGAffineTransformIdentity;
    CGFloat alpha = hidden ? 0 : 1;
    if (fabs(bar.alpha - alpha) < 0.01 && CGAffineTransformEqualToTransform(bar.transform, target)) return;
    objc_setAssociatedObject(tabs, &kIPadTopTabsMovedKey, hidden ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    bar.userInteractionEnabled = !hidden;
    bar.accessibilityElementsHidden = hidden;
    // UIKit places the title row against the tabs as they are when the
    // navigation bar lays out. A layout while they were away (the search row
    // collapsing mid-scroll) leaves the title in the tabs' row, so lay the bar
    // out again as they come back, without animation so the title rides in
    // with the header instead of sliding out from behind the tabs.
    UINavigationBar *navigationBar = hidden || ![tabs.selectedViewController isKindOfClass:UINavigationController.class]
        ? nil : ((UINavigationController *)tabs.selectedViewController).navigationBar;
    void (^apply)(void) = ^{
        bar.alpha = alpha;
        bar.transform = target;
        if (navigationBar) {
            [UIView performWithoutAnimation:^{
                [navigationBar setNeedsLayout];
                [navigationBar layoutIfNeeded];
            }];
        }
    };
    if (animated && !UIAccessibilityIsReduceMotionEnabled()) {
        [UIView animateWithDuration:0.25 delay:0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction |
                                    (hidden ? UIViewAnimationOptionCurveEaseIn : UIViewAnimationOptionCurveEaseOut)
                         animations:apply completion:nil];
    } else {
        apply();
    }
    ApolloLog(@"[IPadTabs] top %@ with header", hidden ? @"hidden" : @"shown");
}

// A Liquid Glass build keeps UIKit's floating tabs at the top in the classic
// appearance too. Tab Bar Position only applies with Liquid Glass on.
static BOOL ApolloIPadTabsFloatAtTop(void) {
    return IsLiquidGlass() ? !ApolloIPadTabsAtBottom() : ApolloLiquidGlassCanToggle();
}

static BOOL ApolloIPadNavUnderFloatingTabs(UINavigationController *nav) {
    UITabBarController *tabs = nav.tabBarController;
    return ApolloIPadTabsFloatAtTop() && tabs && nav.parentViewController == tabs &&
        nav.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular;
}

// The Search tab's field is its title view, so under floating tabs it shares
// their row. There the Search root shows a search button instead, and an open
// search hides the tabs (iPadOS 18+) to give the field that row.
static BOOL ApolloIPadSearchUsesButton(UINavigationController *nav, UIViewController *page) {
    if (@available(iOS 18.0, *)) {
        return page && [page isKindOfClass:ApolloClassSearchViewController] &&
            nav.viewControllers.firstObject == page && ApolloIPadNavUnderFloatingTabs(nav);
    }
    return NO;
}

static UISearchBar *ApolloIPadSearchBar(UIViewController *page) {
    UIView *titleView = page.navigationItem.titleView;
    if ([titleView isKindOfClass:UISearchBar.class]) return (UISearchBar *)titleView;
    id value = ApolloObjectIvar(page, "searchBar");
    return [value isKindOfClass:UISearchBar.class] ? value : nil;
}

// Open while the field is being opened, edited or holds a query, so returning
// to a search with results keeps its field.
static BOOL ApolloIPadSearchOpen(UIViewController *page) {
    UISearchBar *bar = ApolloIPadSearchBar(page);
    return bar && ([objc_getAssociatedObject(page, &kIPadSearchOpening) boolValue] ||
        bar.text.length > 0 || bar.searchTextField.isFirstResponder);
}

static void ApolloIPadUpdateTabPlacement(UITabBarController *tabs);

static BOOL ApolloIPadSearchHidesTabs(UITabBarController *tabs, BOOL current) {
    if (![tabs.selectedViewController isKindOfClass:UINavigationController.class]) return NO;
    UINavigationController *nav = (UINavigationController *)tabs.selectedViewController;
    UIViewController *root = nav.viewControllers.firstObject;
    if (!ApolloIPadSearchUsesButton(nav, root)) return NO;
    // Moving the tabs during a back swipe resizes the page under the finger,
    // and the swipe can still be cancelled until its animation ends, after the
    // finger lifts. Settle them once it completes.
    id<UIViewControllerTransitionCoordinator> coordinator = nav.transitionCoordinator;
    if (coordinator.initiallyInteractive) {
        if (objc_getAssociatedObject(nav, &kIPadSearchSettlePending)) return current;
        objc_setAssociatedObject(nav, &kIPadSearchSettlePending, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak UITabBarController *weakTabs = tabs;
        __weak UINavigationController *weakNav = nav;
        BOOL queued = [coordinator animateAlongsideTransition:nil completion:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
            dispatch_async(dispatch_get_main_queue(), ^{
                UINavigationController *strongNav = weakNav;
                if (strongNav) objc_setAssociatedObject(strongNav, &kIPadSearchSettlePending, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                UITabBarController *strongTabs = weakTabs;
                if (strongTabs) ApolloIPadUpdateTabPlacement(strongTabs);
            });
        }];
        if (queued) return current;
        objc_setAssociatedObject(nav, &kIPadSearchSettlePending, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return nav.topViewController == root && ApolloIPadSearchOpen(root);
}

// An open search on the Search tab hides the tabs and closing it brings them
// back. Nothing else here hides them: iPhone's tab bar code hides the bottom
// tabs on scroll, and a chat conversation hides them, with the same call.
//
// For the bottom tabs, UIKit draws its floating bottom bar, the one iPhone has,
// for a compact width. So the tab bar controller alone is told its width is
// compact, and its pages are told the real width again, which keeps their iPad
// layouts.
static void ApolloIPadUpdateTabPlacement(UITabBarController *tabs) {
    BOOL hidForSearch = [objc_getAssociatedObject(tabs, &kIPadSearchHidTabs) boolValue];
    BOOL searching = ApolloIPadSearchHidesTabs(tabs, hidForSearch);
    if (searching != hidForSearch) {
        objc_setAssociatedObject(tabs, &kIPadSearchHidTabs, searching ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloLog(@"[IPadSearchButton] tabs hidden for search=%d", searching);
    }
    if (@available(iOS 18.0, *)) {
        if (searching && !tabs.isTabBarHidden) [tabs setTabBarHidden:YES animated:!hidForSearch];
        else if (!searching && hidForSearch && tabs.isTabBarHidden) [tabs setTabBarHidden:NO animated:YES];
    }
    if (!IsLiquidGlass()) return;
    // Tabs slid away with the header come back once they stop being top tabs
    // (Bottom, a compact window), or they'd return invisible.
    if ([objc_getAssociatedObject(tabs, &kIPadTopTabsMovedKey) boolValue] && !ApolloIPadTopTabsShown(tabs)) {
        objc_setAssociatedObject(tabs, &kIPadTopTabsMovedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIView *bar = ApolloIPadFloatingTabBar(tabs);
        bar.alpha = 1;
        bar.transform = CGAffineTransformIdentity;
        bar.userInteractionEnabled = YES;
        bar.accessibilityElementsHidden = NO;
    }
    if (@available(iOS 17.0, *)) {
        id<UITraitOverrides> overrides = tabs.traitOverrides;
        Class sizeClassTrait = UITraitHorizontalSizeClass.class;
        if (!ApolloIPadTabsAtBottom()) {
            if (![overrides containsTrait:sizeClassTrait]) return;
            [overrides removeTrait:sizeClassTrait];
            // Only pages this module set; iPad Layout sets its own.
            for (UIViewController *page in tabs.viewControllers) {
                if (!objc_getAssociatedObject(page, &kIPadPageSizeClassKey)) continue;
                objc_setAssociatedObject(page, &kIPadPageSizeClassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                [page.traitOverrides removeTrait:sizeClassTrait];
            }
            ApolloLog(@"[IPadTabs] tabs back at the top");
            return;
        }
        UIUserInterfaceSizeClass real = tabs.view.window.windowScene.traitCollection.horizontalSizeClass;
        if (real == UIUserInterfaceSizeClassUnspecified) real = UIUserInterfaceSizeClassRegular;
        BOOL changed = ![overrides containsTrait:sizeClassTrait];
        if (changed) overrides.horizontalSizeClass = UIUserInterfaceSizeClassCompact;
        for (UIViewController *page in tabs.viewControllers) {
            id<UITraitOverrides> pageOverrides = page.traitOverrides;
            if ([pageOverrides containsTrait:sizeClassTrait] && pageOverrides.horizontalSizeClass == real) continue;
            pageOverrides.horizontalSizeClass = real;
            objc_setAssociatedObject(page, &kIPadPageSizeClassKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            changed = YES;
        }
        if (changed) ApolloLog(@"[IPadTabs] tabs at the bottom, pages %@", real == UIUserInterfaceSizeClassCompact ? @"compact" : @"regular");
    }
}

static void ApolloIPadPrepareSearchReservation(UINavigationController *nav, UIViewController *page) {
    if (!nav) return;
    // The Search root's field takes the tabs' row instead of a row of its own.
    BOOL floating = IsLiquidGlass() && ApolloIPadNavUnderFloatingTabs(nav) && !ApolloIPadSearchUsesButton(nav, page);
    BOOL nativeSearch = page.navigationItem.searchController != nil || [page isKindOfClass:ApolloClassSearchViewController] ||
        ApolloNavigationTitleContainsNativeSearchSurface(page.navigationItem.titleView);
    // A native searchController already gets a separate row below the title
    // from UIKit. Reserving another row on its navigation controller doubles
    // the space between the relocated title and search field. Only the Search
    // tab's title-hosted field needs the explicit top reservation.
    CGFloat wanted = floating && nativeSearch && !page.navigationItem.searchController ? 56.0 : 0;
    CGFloat previous = [objc_getAssociatedObject(nav, &kIPadSearchReservation) doubleValue];
    if (fabs(wanted - previous) < 0.5) return;
    UIEdgeInsets insets = nav.additionalSafeAreaInsets;
    insets.top += wanted - previous;
    objc_setAssociatedObject(nav, &kIPadSearchReservation, @(wanted), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    nav.additionalSafeAreaInsets = insets;
    ApolloLog(@"[IPadSearchRow] reserved %.0fpt", wanted);
}

static void ApolloIPadSyncSearchButton(UIViewController *page, BOOL animated);

static UIBarButtonItem *ApolloIPadSearchItem(UIViewController *page, BOOL cancel) {
    char *key = cancel ? &kIPadSearchCancelItem : &kIPadSearchButtonItem;
    UIBarButtonItem *item = objc_getAssociatedObject(page, key);
    if (item) return item;
    __weak UIViewController *weakPage = page;
    UIAction *action = [UIAction actionWithHandler:^(__unused UIAction *sender) {
        UIViewController *strongPage = weakPage;
        UISearchBar *bar = ApolloIPadSearchBar(strongPage);
        if (!bar) return;
        if (!cancel) {
            objc_setAssociatedObject(strongPage, &kIPadSearchOpening, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            ApolloIPadSyncSearchButton(strongPage, YES);
            [bar becomeFirstResponder];
            ApolloLog(@"[IPadSearchButton] opened search");
            return;
        }
        // Apollo's own Cancel clears the text and resets its suggestions and
        // the landing page.
        objc_setAssociatedObject(strongPage, &kIPadSearchOpening, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SEL cancelSelector = @selector(searchBarCancelButtonClicked:);
        if ([strongPage respondsToSelector:cancelSelector]) {
            ((void (*)(id, SEL, id))objc_msgSend)(strongPage, cancelSelector, bar);
        }
        [bar resignFirstResponder];
        ApolloIPadSyncSearchButton(strongPage, YES);
        ApolloLog(@"[IPadSearchButton] closed search");
    }];
    if (cancel) {
        item = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel primaryAction:action];
    } else {
        item = [[UIBarButtonItem alloc] initWithPrimaryAction:action];
        item.image = [UIImage systemImageNamed:@"magnifyingglass"];
        item.accessibilityLabel = @"Search";
    }
    objc_setAssociatedObject(page, key, item, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return item;
}

static void ApolloIPadSyncSearchButton(UIViewController *page, BOOL animated) {
    UISearchBar *bar = ApolloIPadSearchBar(page);
    if (!bar) return;
    UINavigationController *nav = page.navigationController;
    BOOL button = ApolloIPadSearchUsesButton(nav, page);
    BOOL open = button && ApolloIPadSearchOpen(page);
    if (!button) objc_setAssociatedObject(page, &kIPadSearchOpening, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Apollo never hides the field itself, so its hidden state is ours.
    BOOL hideField = button && !open;
    if (hideField != bar.hidden) {
        bar.hidden = hideField;
        if (!hideField && animated && !UIAccessibilityIsReduceMotionEnabled()) {
            bar.alpha = 0;
            [UIView animateWithDuration:0.25 animations:^{ bar.alpha = 1; }];
        }
    }

    // Leave any item Apollo itself puts there alone.
    UINavigationItem *item = page.navigationItem;
    UIBarButtonItem *current = item.rightBarButtonItem;
    BOOL ours = current && (current == objc_getAssociatedObject(page, &kIPadSearchButtonItem) ||
        current == objc_getAssociatedObject(page, &kIPadSearchCancelItem));
    UIBarButtonItem *wanted = button && (!current || ours) ? ApolloIPadSearchItem(page, open) : (ours ? nil : current);
    if (wanted != current) [item setRightBarButtonItem:wanted animated:animated];

    if (nav.tabBarController) ApolloIPadUpdateTabPlacement(nav.tabBarController);
}

static void ApolloIPadRefreshControllerTree(UIViewController *vc) {
    if ([vc isKindOfClass:UITabBarController.class]) ApolloIPadUpdateTabPlacement((UITabBarController *)vc);
    if ([vc isKindOfClass:UINavigationController.class]) {
        UIViewController *top = ((UINavigationController *)vc).topViewController;
        ApolloIPadPrepareSearchReservation((UINavigationController *)vc, top);
        if ([top isKindOfClass:ApolloClassSearchViewController]) ApolloIPadSyncSearchButton(top, NO);
        ApolloNavigationTitlePresentationRefresh(((UINavigationController *)vc).navigationBar);
    }
    for (UIViewController *child in vc.childViewControllers) ApolloIPadRefreshControllerTree(child);
    if (vc.presentedViewController) ApolloIPadRefreshControllerTree(vc.presentedViewController);
    if (vc.isViewLoaded) [vc.view setNeedsLayout];
}

%group ApolloIPadPlacement
%hook UITabBarController
- (void)viewWillAppear:(BOOL)animated {
    ApolloIPadUpdateTabPlacement(self);
    %orig(animated);
}
- (void)viewWillLayoutSubviews {
    ApolloIPadUpdateTabPlacement(self);
    %orig;
}
%end
%hook UINavigationController
- (void)viewDidLayoutSubviews {
    %orig;
    // Apply button presentation after UIKit finishes its navigation layout pass.
    if ([objc_getAssociatedObject(self, &kIPadClearanceScheduled) boolValue]) return;
    objc_setAssociatedObject(self, &kIPadClearanceScheduled, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UINavigationController *weakNav = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        UINavigationController *nav = weakNav;
        if (!nav) return;
        objc_setAssociatedObject(nav, &kIPadClearanceScheduled, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloIPadAlignNavigationButtons(nav);
        // Catches the top page settling, e.g. after a cancelled back swipe
        // from a search result to an open search.
        if (nav.tabBarController) ApolloIPadUpdateTabPlacement(nav.tabBarController);
    });
}
- (void)viewWillAppear:(BOOL)animated {
    ApolloIPadPrepareSearchReservation(self, self.topViewController);
    %orig(animated);
}
- (void)pushViewController:(UIViewController *)page animated:(BOOL)animated {
    ApolloIPadPrepareSearchReservation(self, page);
    %orig(page, animated);
    // A result pushed from an open search brings the tabs back.
    if (self.tabBarController) ApolloIPadUpdateTabPlacement(self.tabBarController);
}
- (UIViewController *)popViewControllerAnimated:(BOOL)animated {
    if (self.viewControllers.count > 1) {
        ApolloIPadPrepareSearchReservation(self, self.viewControllers[self.viewControllers.count - 2]);
    }
    return %orig(animated);
}
- (void)viewWillLayoutSubviews {
    UIViewController *top = self.topViewController;
    ApolloIPadPrepareSearchReservation(self, top);
    if ([top isKindOfClass:ApolloClassSearchViewController]) ApolloIPadSyncSearchButton(top, NO);
    ApolloIPadAlignNavigationButtons(self);
    %orig;
}
%end
%hook UINavigationBar
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (!self.hidden && self.alpha > 0.01 && self.userInteractionEnabled) {
        UIView *button = ApolloIPadNavigationButtonHit(self, point, event);
        if (button) return button;
    }
    return %orig(point, event);
}
%end
%hook _TtC6Apollo20SearchViewController
- (void)viewDidLoad {
    // The class is known before its native searchBar/titleView is constructed.
    // Reserve its row before UIKit's first measurement, not after presentation.
    UIViewController *page = (UIViewController *)self;
    ApolloIPadPrepareSearchReservation(page.navigationController, page);
    %orig;
    ApolloIPadPrepareSearchReservation(page.navigationController, page);
    ApolloIPadSyncSearchButton(page, NO);
}
- (void)viewWillAppear:(BOOL)animated {
    UIViewController *page = (UIViewController *)self;
    ApolloIPadPrepareSearchReservation(page.navigationController, page);
    ApolloIPadSyncSearchButton(page, NO);
    %orig(animated);
}
// Reselecting the tab and Apollo's own shortcuts focus the field directly.
- (void)searchBarTextDidBeginEditing:(UISearchBar *)bar {
    %orig(bar);
    ApolloIPadSyncSearchButton((UIViewController *)self, YES);
}
- (void)searchBarTextDidEndEditing:(UISearchBar *)bar {
    %orig(bar);
    UIViewController *page = (UIViewController *)self;
    objc_setAssociatedObject(page, &kIPadSearchOpening, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // Apollo's cancel (Esc on a keyboard) ends editing before it clears the
    // text, so decide once that has run.
    __weak UIViewController *weakPage = page;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *strongPage = weakPage;
        if (strongPage) ApolloIPadSyncSearchButton(strongPage, YES);
    });
}
%end
%end

// Adjust UIKit's requested platter frame at its source, so later SwiftUI
// layout passes cannot put the buttons back on the title row.
@interface ApolloIPadButtonPlatter : UIView
@end
%group ApolloIPadButtonRow
%hook ApolloIPadButtonPlatter
- (void)setFrame:(CGRect)frame {
    if (![objc_getAssociatedObject(self, &kIPadButtonApplyingFrame) boolValue]) {
        objc_setAssociatedObject(self, &kIPadButtonNativeFrame, [NSValue valueWithCGRect:frame], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CGFloat offset = [objc_getAssociatedObject(self, &kIPadButtonRowReservation) doubleValue];
        frame.origin.y += offset;
    }
    %orig(frame);
}
%end
%end

%ctor {
    if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) return;
    %init(ApolloIPadPlacement);
    Class platter = objc_getClass("UIKit.NavigationBarPlatterContainer_v2");
    if (platter) { %init(ApolloIPadButtonRow, ApolloIPadButtonPlatter = platter); }
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloIPadTabBarBottomChangedNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        for (UIWindow *window in ApolloAllWindows()) {
            ApolloIPadRefreshControllerTree(window.rootViewController);
            [window layoutIfNeeded];
        }
        ApolloLog(@"[IPadTabBarBottom] applied placement bottom=%d", sIPadTabBarBottom);
    }];
    // Icon-Only swaps each tab's name for its icon, top tabs and bottom tabs alike.
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloTabBarTitlesChangedNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        // Their widths change too, so the tab bars' layouts are measured again.
        Class itemViewClass = ApolloClassUIFloatingTabBarItemView;
        for (UIWindow *window in ApolloAllWindows()) {
            NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:window];
            for (NSUInteger i = 0; i < pending.count; i++) {
                UIView *view = pending[i];
                // The bottom tabs swap name and icon in place.
                if (ApolloClassUITabButton && [view isKindOfClass:ApolloClassUITabButton]) [view setNeedsLayout];
                if (itemViewClass && [view isKindOfClass:itemViewClass]) {
                    [view invalidateIntrinsicContentSize];
                    [view setNeedsLayout];
                    for (UIView *up = view.superview; up; up = up.superview) {
                        if (![up isKindOfClass:UICollectionView.class]) continue;
                        [((UICollectionView *)up).collectionViewLayout invalidateLayout];
                        break;
                    }
                }
                [pending addObjectsFromArray:view.subviews];
            }
        }
        ApolloLog(@"[IPadTabBarBottom] tab glyphs refreshed icon-only=%d", sHideTabBarTitles);
    }];
}
