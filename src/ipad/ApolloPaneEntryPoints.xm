// ApolloPaneEntryPoints.xm
//
// Compatibility adapter for Apollo's native external-entry callbacks.
//
// Apollo 1.15.11 assumes every tab child is an ApolloNavigationController:
// warm URL, APNs, Handoff/Siri, and shortcut handlers either cast
// selectedViewController directly or index viewControllers and cast the result.
// Pane mode intentionally makes each tab child an ApolloPaneSplitViewController,
// so those handlers otherwise select the right tab and then silently fail to
// push their destination.
//
// During only those native callback bodies, the two getters Apollo uses expose
// each pane's primary navigation controller. UIKit selection setters are run
// with the adapter suspended and translate a synthetic navigation controller
// back to its real pane child. The actual tab hierarchy is never mutated.

#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "ApolloPaneLayout.h"
#import "ApolloPaneSplitViewController.h"
#import "ApolloPaneSidebar.h"
#import "../ApolloCommon.h"

// UIKit entry callbacks are main-thread APIs. A counter, rather than a BOOL,
// preserves the scope if another hooked entry point is invoked synchronously.
static NSUInteger sApolloPaneNativeEntryDepth = 0;
static NSMutableArray *sApolloPaneEntryTabs;
static UITabBarController *ApolloPaneEntryTabsForDelegate(id delegate) {
    Ivar ivar = class_getInstanceVariable([delegate class], "tabBarController");
    id value = ivar ? object_getIvar(delegate, ivar) : nil;
    return [value isKindOfClass:UITabBarController.class] ? value : nil;
}

static BOOL ApolloPaneNativeEntryCompatibilityActive(UITabBarController *tabs) {
    return sApolloPaneNativeEntryDepth > 0 && ApolloPaneLayoutActive() &&
        sApolloPaneEntryTabs.lastObject == tabs;
}

static void ApolloPaneBeginNativeEntry(UITabBarController *tabs) {
    if (!sApolloPaneEntryTabs) sApolloPaneEntryTabs = [NSMutableArray array];
    [sApolloPaneEntryTabs addObject:tabs ?: NSNull.null];
    sApolloPaneNativeEntryDepth++;
}

static void ApolloPaneEndNativeEntry(void) {
    if (sApolloPaneNativeEntryDepth > 0) sApolloPaneNativeEntryDepth--;
    [sApolloPaneEntryTabs removeLastObject];
}

static NSArray<UIViewController *> *ApolloPaneActualTabChildren(UITabBarController *tabBarController) {
    NSUInteger savedDepth = sApolloPaneNativeEntryDepth;
    sApolloPaneNativeEntryDepth = 0;
    NSArray<UIViewController *> *children = nil;
    @try {
        children = ApolloPaneSidebarRootControllers(tabBarController) ?: tabBarController.viewControllers;
    } @finally {
        sApolloPaneNativeEntryDepth = savedDepth;
    }
    return children ?: @[];
}

// ---------------------------------------------------------------------------
// Video autoplay visibility (issues #1837, #1483).
//
// Apollo decides whether a feed card's, a comments header's or a crosspost
// header's video is on screen inside that cell's
// cellNodeVisibilityEvent:inScrollView:withCellFrame: (LargePostCellNode
// FUN_100307a14, RichMediaHeaderCellNode FUN_1002063d8, CommentsHeaderCellNode
// FUN_10056c3b8). All three cast window.rootViewController.selectedViewController
// to UINavigationController, read its navigationBar for the top edge, and answer
// "not visible" when the cast fails. In pane mode the tab child is an
// ApolloPaneSplitViewController, so no video is ever marked visible: a GIF never
// starts loading (FUN_10057b104 only loads once the visible flag is set) and
// sits on its blurred preview, and a shared v.redd.it player is paused on every
// scroll check.
//
// While only those three native bodies run, selectedViewController exposes the
// navigation controller that holds the cell (the list or the detail column),
// so Apollo measures against the bar above that cell. Like the entry adapter,
// nothing in the real hierarchy changes.
// ---------------------------------------------------------------------------
static NSMutableArray<NSArray *> *sApolloPaneAutoplayScopes;   // [tabs, navigation controller]

static UINavigationController *ApolloPaneAutoplayScopedNavigation(UITabBarController *tabs) {
    // The scope is only ever pushed and popped on the main thread.
    if (!NSThread.isMainThread) return nil;
    NSArray *scope = sApolloPaneAutoplayScopes.lastObject;
    return scope && scope[0] == tabs ? scope[1] : nil;
}

// The navigation controller Apollo should measure this cell against, or nil to
// leave the native check untouched (not pane mode, node not loaded, no tab root).
static UINavigationController *ApolloPaneAutoplayNavigationForCell(id cellNode, UITabBarController **outTabs) {
    if (!NSThread.isMainThread || !ApolloPaneLayoutActive()) return nil;
    // Same guard as the native check's first step ([self view]), without
    // forcing a view to load for a node that hasn't made one yet.
    if (![cellNode respondsToSelector:@selector(isNodeLoaded)] ||
        !((BOOL (*)(id, SEL))objc_msgSend)(cellNode, @selector(isNodeLoaded))) return nil;
    UIView *view = ((UIView *(*)(id, SEL))objc_msgSend)(cellNode, @selector(view));
    UIViewController *root = view.window.rootViewController;
    if (![root isKindOfClass:UITabBarController.class]) return nil;
    UITabBarController *tabs = (UITabBarController *)root;
    UIViewController *selected = tabs.selectedViewController;
    if (![selected isKindOfClass:[ApolloPaneSplitViewController class]]) return nil;

    // The nearest view controller that owns the cell, then its navigation stack.
    UINavigationController *nav = nil;
    for (UIResponder *responder = view; responder; responder = responder.nextResponder) {
        if (![responder isKindOfClass:UIViewController.class]) continue;
        UIViewController *owner = (UIViewController *)responder;
        nav = [owner isKindOfClass:UINavigationController.class]
            ? (UINavigationController *)owner : owner.navigationController;
        break;
    }
    // Only a stack inside the selected pane. Anything else (a cell in a
    // presented sheet) gets the list column, as the entry adapter does; a
    // non-pane build would have measured against the tab's own stack there.
    BOOL insidePane = NO;
    for (UIViewController *parent = nav; parent; parent = parent.parentViewController) {
        if (parent == selected) { insidePane = YES; break; }
    }
    if (!insidePane) {
        nav = [(ApolloPaneSplitViewController *)selected
            apollo_navigationControllerForColumn:ApolloPaneColumnPrimary];
    }
    if (!nav) return nil;

    // One line per cell class and column, not per scroll tick.
    static NSMapTable *logged;
    if (!logged) logged = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsOpaquePersonality |
                                                              NSPointerFunctionsOpaqueMemory
                                                valueOptions:NSPointerFunctionsStrongMemory];
    NSUInteger code = !insidePane ? 2 : (nav == [(ApolloPaneSplitViewController *)selected
                                           apollo_navigationControllerForColumn:ApolloPaneColumnPrimary] ? 0 : 1);
    Class cellClass = object_getClass(cellNode);
    NSUInteger seen = [[logged objectForKey:cellClass] unsignedIntegerValue];
    if (!(seen & (1u << code))) {
        [logged setObject:@(seen | (1u << code)) forKey:cellClass];
        ApolloLog(@"[PaneAutoplay] %@ checks video visibility against the %@ navigation bar",
                  NSStringFromClass(cellClass),
                  code == 0 ? @"list column's" : code == 1 ? @"detail column's" : @"list column's (cell outside the pane)");
    }
    if (outTabs) *outTabs = tabs;
    return nav;
}

static void ApolloPaneAutoplayBegin(UITabBarController *tabs, UINavigationController *nav) {
    if (!sApolloPaneAutoplayScopes) sApolloPaneAutoplayScopes = [NSMutableArray array];
    [sApolloPaneAutoplayScopes addObject:@[tabs, nav]];
}

static void ApolloPaneAutoplayEnd(void) {
    [sApolloPaneAutoplayScopes removeLastObject];
}

static UIViewController *ApolloPaneActualChildForSyntheticChild(UITabBarController *tabBarController,
                                                                 UIViewController *candidate) {
    if (!candidate) return candidate;
    for (UIViewController *actual in ApolloPaneActualTabChildren(tabBarController)) {
        if (actual == candidate) return actual;
        if ([actual isKindOfClass:[ApolloPaneSplitViewController class]]) {
            UINavigationController *primary =
                [(ApolloPaneSplitViewController *)actual
                    apollo_navigationControllerForColumn:ApolloPaneColumnPrimary];
            if (primary == candidate) return actual;
        }
    }
    return candidate;
}

%group ApolloPaneEntryPointsGroup

%hook UITabBarController

- (UIViewController *)selectedViewController {
    UIViewController *actual = %orig;
    // Autoplay visibility scope first: it names the exact stack holding the cell.
    UINavigationController *autoplayNav = ApolloPaneAutoplayScopedNavigation(self);
    if (autoplayNav && [actual isKindOfClass:[ApolloPaneSplitViewController class]]) return autoplayNav;
    if (!ApolloPaneNativeEntryCompatibilityActive(self) ||
        ![actual isKindOfClass:[ApolloPaneSplitViewController class]]) return actual;
    UIViewController *compatible = [(ApolloPaneSplitViewController *)actual
        apollo_navigationControllerForColumn:ApolloPaneColumnPrimary] ?: actual;
    ApolloLog(@"[PaneEntry] exposed selected pane as %@", NSStringFromClass(compatible.class));
    return compatible;
}

- (NSArray<UIViewController *> *)viewControllers {
    NSArray<UIViewController *> *actual = %orig;
    if (!ApolloPaneNativeEntryCompatibilityActive(self)) return actual;
    actual = ApolloPaneSidebarRootControllers(self) ?: actual;

    NSMutableArray<UIViewController *> *compatible =
        [NSMutableArray arrayWithCapacity:actual.count];
    for (UIViewController *child in actual) {
        if ([child isKindOfClass:[ApolloPaneSplitViewController class]]) {
            UINavigationController *primary =
                [(ApolloPaneSplitViewController *)child
                    apollo_navigationControllerForColumn:ApolloPaneColumnPrimary];
            [compatible addObject:primary ?: child];
        } else {
            [compatible addObject:child];
        }
    }
    return compatible;
}

- (NSUInteger)selectedIndex {
    if (!ApolloPaneNativeEntryCompatibilityActive(self)) return %orig;
    NSUInteger index = ApolloPaneSidebarSelectedIndex(self);
    return index != NSNotFound ? index : %orig;
}

- (void)setSelectedIndex:(NSUInteger)selectedIndex {
    if (!ApolloPaneNativeEntryCompatibilityActive(self)) { %orig; return; }
    NSUInteger savedDepth = sApolloPaneNativeEntryDepth;
    sApolloPaneNativeEntryDepth = 0;
    @try {
        if (!ApolloPaneSidebarSelectIndex(self, selectedIndex)) %orig(selectedIndex);
    } @finally {
        sApolloPaneNativeEntryDepth = savedDepth;
    }
}

- (void)setSelectedViewController:(UIViewController *)selectedViewController {
    if (!ApolloPaneNativeEntryCompatibilityActive(self)) { %orig; return; }
    UIViewController *actual = ApolloPaneActualChildForSyntheticChild(self, selectedViewController);
    NSArray *roots = ApolloPaneSidebarRootControllers(self);
    NSUInteger rootIndex = [roots indexOfObjectIdenticalTo:actual];
    NSUInteger savedDepth = sApolloPaneNativeEntryDepth;
    sApolloPaneNativeEntryDepth = 0;
    @try {
        if (!roots || rootIndex == NSNotFound || !ApolloPaneSidebarSelectIndex(self, rootIndex)) %orig(actual);
    } @finally {
        sApolloPaneNativeEntryDepth = savedDepth;
    }
}

%end

%hook _TtC6Apollo11AppDelegate

- (BOOL)application:(UIApplication *)application openURL:(NSURL *)url options:(NSDictionary *)options {
    ApolloPaneBeginNativeEntry(ApolloPaneEntryTabsForDelegate(self));
    ApolloLog(@"[PaneEntry] AppDelegate URL callback active=%d", ApolloPaneLayoutActive());
    @try {
        return %orig(application, url, options);
    } @finally {
        ApolloPaneEndNativeEntry();
    }
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
 didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completionHandler {
    ApolloPaneBeginNativeEntry(ApolloPaneEntryTabsForDelegate(self));
    ApolloLog(@"[PaneEntry] AppDelegate notification callback active=%d", ApolloPaneLayoutActive());
    @try {
        %orig(center, response, completionHandler);
    } @finally {
        ApolloPaneEndNativeEntry();
    }
}

%end


%hook _TtC6Apollo13SceneDelegate

- (BOOL)tabBarController:(UITabBarController *)tabBarController
 shouldSelectViewController:(UIViewController *)viewController {
    if (ApolloPaneLayoutActive() &&
        [viewController isKindOfClass:ApolloPaneSplitViewController.class] &&
        [(ApolloPaneSplitViewController *)viewController apollo_restoreSidebarPostsIfNeeded]) {
        // This tap means resume the feed we suspended for Subreddits. Do not
        // also run Apollo's same-tab scroll-to-top / pop-to-root action.
        return YES;
    }
    // Apollo dynamically casts this candidate to ApolloNavigationController to
    // implement native same-tab behavior (scroll to top, then Back when already
    // at top). Pane children are split controllers, so without this scoped
    // translation the cast fails and reselection silently does nothing.
    UIViewController *compatible = viewController;
    if (ApolloPaneLayoutActive() &&
        [viewController isKindOfClass:[ApolloPaneSplitViewController class]]) {
        compatible = [(ApolloPaneSplitViewController *)viewController
            apollo_navigationControllerForColumn:ApolloPaneColumnPrimary] ?: viewController;
    }
    ApolloPaneBeginNativeEntry(tabBarController);
    @try {
        return %orig(tabBarController, compatible);
    } @finally {
        ApolloPaneEndNativeEntry();
    }
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet *)URLContexts {
    ApolloPaneBeginNativeEntry(ApolloPaneEntryTabsForDelegate(self));
    ApolloLog(@"[PaneEntry] SceneDelegate URL callback active=%d", ApolloPaneLayoutActive());
    @try {
        %orig(scene, URLContexts);
    } @finally {
        ApolloPaneEndNativeEntry();
    }
}

- (void)windowScene:(UIWindowScene *)windowScene
 performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem
   completionHandler:(void (^)(BOOL succeeded))completionHandler {
    ApolloPaneBeginNativeEntry(ApolloPaneEntryTabsForDelegate(self));
    ApolloLog(@"[PaneEntry] SceneDelegate shortcut callback active=%d", ApolloPaneLayoutActive());
    @try {
        %orig(windowScene, shortcutItem, completionHandler);
    } @finally {
        ApolloPaneEndNativeEntry();
    }
}

- (void)scene:(UIScene *)scene continueUserActivity:(NSUserActivity *)userActivity {
    if ([scene isKindOfClass:UIWindowScene.class] &&
        ApolloPaneReceiveSceneActivity((UIWindowScene *)scene, userActivity)) {
        ApolloPaneOpenPendingSceneLink((UIWindowScene *)scene);
        return;
    }
    ApolloPaneBeginNativeEntry(ApolloPaneEntryTabsForDelegate(self));
    ApolloLog(@"[PaneEntry] SceneDelegate activity callback active=%d", ApolloPaneLayoutActive());
    @try {
        %orig(scene, userActivity);
    } @finally {
        ApolloPaneEndNativeEntry();
    }
}

%end

%end

// The three native autoplay checks described above. Each body reads
// selectedViewController once (after its super call) to measure the cell; the
// scope covers only that call. Other tweak hooks on these selectors (unmute,
// PiP, swipe-back, scrubber) don't read the tab controller.
%group ApolloPaneAutoplayGroup

%hook PaneAutoplayFeedCell

- (void)cellNodeVisibilityEvent:(unsigned long long)event
                   inScrollView:(UIScrollView *)scrollView
                  withCellFrame:(CGRect)cellFrame {
    UITabBarController *tabs = nil;
    UINavigationController *nav = event < 2 ? ApolloPaneAutoplayNavigationForCell(self, &tabs) : nil;
    if (!nav) { %orig; return; }
    ApolloPaneAutoplayBegin(tabs, nav);
    @try {
        %orig;
    } @finally {
        ApolloPaneAutoplayEnd();
    }
}

%end

%hook PaneAutoplayMediaHeaderCell

- (void)cellNodeVisibilityEvent:(unsigned long long)event
                   inScrollView:(UIScrollView *)scrollView
                  withCellFrame:(CGRect)cellFrame {
    UITabBarController *tabs = nil;
    UINavigationController *nav = event < 2 ? ApolloPaneAutoplayNavigationForCell(self, &tabs) : nil;
    if (!nav) { %orig; return; }
    ApolloPaneAutoplayBegin(tabs, nav);
    @try {
        %orig;
    } @finally {
        ApolloPaneAutoplayEnd();
    }
}

%end

%hook PaneAutoplayCrosspostHeaderCell

- (void)cellNodeVisibilityEvent:(unsigned long long)event
                   inScrollView:(UIScrollView *)scrollView
                  withCellFrame:(CGRect)cellFrame {
    UITabBarController *tabs = nil;
    UINavigationController *nav = event < 2 ? ApolloPaneAutoplayNavigationForCell(self, &tabs) : nil;
    if (!nav) { %orig; return; }
    ApolloPaneAutoplayBegin(tabs, nav);
    @try {
        %orig;
    } @finally {
        ApolloPaneAutoplayEnd();
    }
}

%end

%end

%ctor {
    if (!ApolloPaneLayoutEnabled()) return;
    %init(ApolloPaneEntryPointsGroup);
    ApolloPaneEntryPointsSetReady();
    ApolloLog(@"[PaneEntry] installed scoped native-entry compatibility adapter");

    Class feedCell = objc_getClass("_TtC6Apollo17LargePostCellNode");
    Class mediaHeaderCell = objc_getClass("_TtC6Apollo23RichMediaHeaderCellNode");
    Class crosspostHeaderCell = objc_getClass("_TtC6Apollo22CommentsHeaderCellNode");
    SEL visibility = @selector(cellNodeVisibilityEvent:inScrollView:withCellFrame:);
    if (class_getInstanceMethod(feedCell, visibility) &&
        class_getInstanceMethod(mediaHeaderCell, visibility) &&
        class_getInstanceMethod(crosspostHeaderCell, visibility)) {
        %init(ApolloPaneAutoplayGroup,
              PaneAutoplayFeedCell = feedCell,
              PaneAutoplayMediaHeaderCell = mediaHeaderCell,
              PaneAutoplayCrosspostHeaderCell = crosspostHeaderCell);
        ApolloLog(@"[PaneAutoplay] installed: feed, comments header and crosspost header videos measure against their own column");
    } else {
        ApolloLogError(@"[PaneAutoplay] cell classes missing; iPad Layout videos keep native visibility");
    }
}
