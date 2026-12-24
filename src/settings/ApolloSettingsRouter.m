#import "ApolloSettingsShortcutsViewController.h"
#import "ApolloSettingsRouter.h"
#import "ApolloSettingsForm.h"
#import "ApolloSettingsSearch.h"
#import "settings/ApolloSetupAssistant.h"
#import "ApolloSiriSettingsViewController.h"

#import <objc/message.h>

#import "ApolloCommon.h"
#import "ApolloThemeManagerViewController.h"
#import "ApolloRebornThemes.h"
#import "PictureInPictureViewController.h"
#import "TagFiltersViewController.h"
#import "settings/ApolloAISettingsViewController.h"
#import "settings/ApolloActionMenuSettingsViewController.h"
#import "settings/ApolloEditorToolbarSettingsViewController.h"
#import "ApolloActionMenuLayout.h"
#import "settings/ApolloAutomaticBackupViewController.h"
#import "settings/ApolloDeletedCommentsSettingsViewController.h"
#import "settings/ApolloLinkPreviewSettingsViewController.h"
#import "settings/ApolloOpenInAppViewController.h"
#import "settings/ApolloAnimeLookupSettingsViewController.h"
#import "settings/ApolloLinkCompanionViewController.h"
#import "settings/CustomAPIViewController.h"
#import "crash/ApolloCrashReportsViewController.h"
#import "settings/ApolloLanguageViewController.h"
#import "settings/ApolloKeylessRouteStatusViewController.h"
#import "settings/ApolloHoustonSettingsViewController.h"
#import "settings/InfoRowSettingsViewController.h"
#import "settings/InlineMediaSettingsViewController.h"
#import "settings/ApolloRedditTrackingViewController.h"
#import "settings/SavedCategoriesViewController.h"
#import "settings/ApolloSubredditLayoutViewController.h"
#import "settings/ApolloSubredditSectionsViewController.h"
#import "settings/ApolloProfileLayoutViewController.h"
#import "settings/TranslationSettingsViewController.h"

typedef UIViewController *(^ApolloSettingsRouteBuilder)(void);

// Inset-grouped is what every settings screen in the tweak uses; a shared
// builder keeps the table below down to one line per route.
static ApolloSettingsRouteBuilder ApolloSettingsInsetGrouped(Class cls) {
    return ^UIViewController *{
        return [(UITableViewController *)[cls alloc] initWithStyle:UITableViewStyleInsetGrouped];
    };
}

static NSArray<NSString *> *sRouteIds = nil;                                  // presentation order, no aliases
static NSDictionary<NSString *, NSString *> *sRouteTitles = nil;              // id -> screen title
static NSDictionary<NSString *, NSString *> *sRouteBreadcrumbs = nil;         // id -> UI location
static NSDictionary<NSString *, ApolloSettingsRouteBuilder> *sRouteBuilders = nil; // id (incl. aliases) -> builder
static NSDictionary<NSString *, NSString *> *sRouteAliases = nil;             // alias -> canonical id

static void ApolloSettingsRouterEnsureRegistry(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray<NSString *> *ids = [NSMutableArray array];
        NSMutableDictionary<NSString *, NSString *> *titles = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSString *> *crumbs = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, ApolloSettingsRouteBuilder> *builders = [NSMutableDictionary dictionary];

        // The breadcrumb is the screen's home in the settings UI (IA
        // restructure: some Reborn screens live inside Apollo's native
        // screens now, not under the Reborn hub). Purely descriptive — shown
        // under search results — so updating one when a screen moves is safe.
        void (^add)(NSString *, NSString *, NSString *, ApolloSettingsRouteBuilder) =
            ^(NSString *routeId, NSString *title, NSString *breadcrumb, ApolloSettingsRouteBuilder builder) {
                [ids addObject:routeId];
                titles[routeId] = title;
                crumbs[routeId] = breadcrumb;
                builders[routeId] = builder;
            };

        add(@"reborn", @"Apollo Reborn", @"Settings", ApolloSettingsInsetGrouped([CustomAPIViewController class]));
        add(@"setup-assistant", @"Setup Assistant", @"Apollo Reborn → Setup", ^UIViewController *{ return [ApolloSetupAssistantViewController new]; });
        add(@"language", @"Language", @"Apollo Reborn → Setup", ApolloSettingsInsetGrouped([ApolloLanguageViewController class]));
        if (NSClassFromString(@"ApolloContentBridge")) {
            add(@"siri-spotlight", @"Siri & Spotlight", @"Apollo Reborn", ApolloSettingsInsetGrouped([ApolloSiriSettingsViewController class]));
        }
        // The hub's group screens (settings IA restructure).
        add(@"accounts-api-keys", @"Accounts & API Keys", @"Apollo Reborn → Setup", ApolloSettingsInsetGrouped([ApolloAccountsAPIKeysViewController class]));
        add(@"posts-feeds", @"Posts & Feeds", @"Apollo Reborn → Features", ApolloSettingsInsetGrouped([ApolloPostsFeedsViewController class]));
        add(@"info-row", @"Info Row", @"Apollo Reborn → Features → Posts & Feeds", ApolloSettingsInsetGrouped([InfoRowSettingsViewController class]));
        add(@"comments", @"Comments", @"Apollo Reborn → Features", ApolloSettingsInsetGrouped([ApolloCommentsSettingsViewController class]));
        add(@"media", @"Media", @"Apollo Reborn → Features", ApolloSettingsInsetGrouped([ApolloMediaSettingsViewController class]));
        add(@"subreddits", @"Subreddits", @"Apollo Reborn → Features", ApolloSettingsInsetGrouped([ApolloSubredditsSettingsViewController class]));
        add(@"feed-shortcuts", @"Feed Shortcuts", @"Apollo Reborn → Features → Subreddits", ^UIViewController *{
            return [[ApolloFeedShortcutsSettingsViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
        });
        add(@"subreddit-layout", @"Subreddit Layout", @"Apollo Reborn → Features → Subreddits", ApolloSettingsInsetGrouped([ApolloSubredditLayoutViewController class]));
        add(@"subreddit-sections", @"Subreddit List Sections", @"Apollo Reborn → Features → Subreddits", ^UIViewController *{
            return [[ApolloSubredditSectionsViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
        });
        add(@"user-profiles", @"User Profiles", @"Apollo Reborn → Features", ApolloSettingsInsetGrouped([ApolloUserProfilesSettingsViewController class]));
        add(@"profile-layout", @"Profile Layout", @"Apollo Reborn → Features → User Profiles", ApolloSettingsInsetGrouped([ApolloProfileLayoutViewController class]));
        add(@"settings-shortcuts", @"Settings Shortcuts", @"Apollo Reborn → Interface → Tab Bar", ApolloSettingsInsetGrouped([ApolloSettingsShortcutsViewController class]));
        add(@"interface", @"Interface", @"Apollo Reborn → Features", ApolloSettingsInsetGrouped([ApolloInterfaceSettingsViewController class]));
        if (ApolloDeviceIsDuo() && IsLiquidGlass()) {
            add(@"iphone-duo", @"iPhone Duo", @"Apollo Reborn → Features", ApolloSettingsInsetGrouped([ApolloDuoSettingsViewController class]));
        }
        add(@"action-menus", @"Customize Action Menus", @"Apollo Reborn → Features → Interface", ApolloSettingsInsetGrouped([ApolloActionMenuSettingsViewController class]));
        // One route per menu editor (settings search indexes a screen per route,
        // so each menu's items stay searchable and open in the right editor).
        for (NSString *context in [@[ ApolloActionMenuEditorAllMenus ] arrayByAddingObjectsFromArray:ApolloActionMenuAllContexts()]) {
            BOOL all = [context isEqualToString:ApolloActionMenuEditorAllMenus];
            add([@"action-menus-" stringByAppendingString:context],
                all ? @"All Menus" : ApolloActionMenuContextTitle(context),
                @"Apollo Reborn → Features → Interface → Customize Action Menus",
                ^UIViewController *{ return [[ApolloActionMenuEditorViewController alloc] initWithContext:context]; });
        }
        add(@"editor-toolbar", @"Customize Editor Toolbar", @"Apollo Reborn → Features → Interface", ApolloSettingsInsetGrouped([ApolloEditorToolbarSettingsViewController class]));
        add(@"notification-backend", @"Notification Backend", @"Apollo Reborn → Advanced", ApolloSettingsInsetGrouped([ApolloNotificationBackendViewController class]));
        add(@"automatic-backups", @"Automatic Backups", @"Apollo Reborn → Data", ApolloSettingsInsetGrouped([ApolloAutomaticBackupViewController class]));
        add(@"saved-categories", @"Saved Categories", @"General → Other", ApolloSettingsInsetGrouped([SavedCategoriesViewController class]));
        add(@"translation", @"Translation", @"General → Other", ApolloSettingsInsetGrouped([TranslationSettingsViewController class]));
        add(@"tag-filters", @"Tag Filters", @"Filters & Blocks", ApolloSettingsInsetGrouped([TagFiltersViewController class]));
        add(@"picture-in-picture", @"Picture-in-Picture", @"General → Media", ApolloSettingsInsetGrouped([PictureInPictureViewController class]));
        add(@"apollo-ai", @"Apollo AI", @"Apollo Reborn → Features", ApolloSettingsInsetGrouped([ApolloAISettingsViewController class]));
        add(@"deleted-comments", @"Deleted Comments", @"Apollo Reborn → Comments", ApolloSettingsInsetGrouped([ApolloDeletedCommentsSettingsViewController class]));
        add(@"rich-link-previews", @"Rich Link Previews", @"Apollo Reborn → Features", ApolloSettingsInsetGrouped([ApolloLinkPreviewSettingsViewController class]));
        add(@"inline-media", @"Inline Media", @"Apollo Reborn → Media", ApolloSettingsInsetGrouped([InlineMediaSettingsViewController class]));
        add(@"open-in-app", @"Open in App", @"General → Open Links", ApolloSettingsInsetGrouped([ApolloOpenInAppViewController class]));
        add(@"anime-lookup", @"Anime Lookup", @"Apollo Reborn → Features", ApolloSettingsInsetGrouped([ApolloAnimeLookupSettingsViewController class]));
        add(@"link-companion", @"Link Companion", @"General → Open Links → Open in App", ^UIViewController *{
            return [[ApolloLinkCompanionViewController alloc] init]; // hero page, not a table
        });
        add(@"crash-reports", @"Crash Reports", @"Apollo Reborn → Privacy", ApolloSettingsInsetGrouped([ApolloCrashReportsViewController class]));
        add(@"reddit-tracking", @"Reddit Tracking", @"Apollo Reborn → Privacy", ApolloSettingsInsetGrouped([ApolloRedditTrackingViewController class]));
        add(@"keyless-route-status", @"Routes", @"Apollo Reborn → Accounts & API Keys", ApolloSettingsInsetGrouped([ApolloKeylessRouteStatusViewController class]));
        add(@"graphql", @"GraphQL (Beta)", @"Apollo Reborn → Accounts & API Keys → Routes", ApolloSettingsInsetGrouped([ApolloHoustonSettingsViewController class]));
        add(@"theme-manager", @"Theme Manager", @"Appearance", ^UIViewController *{
            return [[ApolloThemeManagerViewController alloc] init]; // default init = hub/list mode
        });
        // The Reborn Themes' own pages ("holiday-theme", ...): themes register
        // at load, before anything can ask for a route.
        for (ApolloRebornTheme *theme in ApolloRebornThemesAll()) {
            UIViewController * (^makePage)(void) = theme.makePage;
            add(ApolloRebornThemeRouteID(theme), theme.title, @"Appearance → Theme Manager → Reborn Themes",
                ^UIViewController *{ return makePage(); });
        }

        sRouteAliases = @{ @"pip": @"picture-in-picture", @"ai": @"apollo-ai", @"profiles": @"user-profiles" };
        [sRouteAliases enumerateKeysAndObjectsUsingBlock:^(NSString *alias, NSString *canonical, BOOL *stop) {
            builders[alias] = builders[canonical];
            titles[alias] = titles[canonical];
            crumbs[alias] = crumbs[canonical];
        }];

        sRouteIds = [ids copy];
        sRouteTitles = [titles copy];
        sRouteBreadcrumbs = [crumbs copy];
        sRouteBuilders = [builders copy];
    });
}

BOOL ApolloSettingsRouteExists(NSString *routeId) {
    if (![routeId isKindOfClass:[NSString class]]) return NO;
    ApolloSettingsRouterEnsureRegistry();
    return sRouteBuilders[routeId.lowercaseString] != nil;
}

NSString *ApolloSettingsRouteTitle(NSString *routeId) {
    if (![routeId isKindOfClass:[NSString class]]) return nil;
    ApolloSettingsRouterEnsureRegistry();
    return sRouteTitles[routeId.lowercaseString];
}

NSString *ApolloSettingsRouteBreadcrumb(NSString *routeId) {
    if (![routeId isKindOfClass:[NSString class]]) return nil;
    ApolloSettingsRouterEnsureRegistry();
    return sRouteBreadcrumbs[routeId.lowercaseString];
}

NSArray<NSString *> *ApolloSettingsRouteIds(void) {
    ApolloSettingsRouterEnsureRegistry();
    return sRouteIds;
}

UIViewController *ApolloSettingsRouteInstantiate(NSString *routeId) {
    if (![routeId isKindOfClass:[NSString class]]) return nil;
    ApolloSettingsRouterEnsureRegistry();
    ApolloSettingsRouteBuilder builder = sRouteBuilders[routeId.lowercaseString];
    return builder ? builder() : nil;
}

// The screen the last route pushed, for ApolloSettingsRouteOpenAtRow: a
// container (the Duo's split host) can stand on top of the stack instead.
static __weak UIViewController *sApolloSettingsRouteLastScreen;

BOOL ApolloSettingsRouteOpenNowInScene(NSString *routeId, UIWindowScene *scene) {
    ApolloSettingsRouterEnsureRegistry();
    ApolloSettingsRouteBuilder builder = [routeId isKindOfClass:[NSString class]] ? sRouteBuilders[routeId.lowercaseString] : nil;
    if (!builder) return NO;

    UIViewController *tabBarController = ApolloMainTabBarControllerForScene(scene);
    if (!tabBarController) return NO;

    if ([tabBarController respondsToSelector:@selector(goToSettingsTab)]) {
        @try {
            ((void (*)(id, SEL))objc_msgSend)(tabBarController, @selector(goToSettingsTab));
        } @catch (NSException *exception) {
            ApolloLogError(@"[SettingsRouter] goToSettingsTab threw: %@", exception);
        }
    }

    if (![tabBarController isKindOfClass:UITabBarController.class]) return NO;
    UIViewController *selected = [(UITabBarController *)tabBarController selectedViewController];
    // Unwraps the iPad pane layout's split view controller; identity otherwise.
    UINavigationController *nav = ApolloNavigationControllerForTabChild(selected);
    if (!nav) return NO;

    // A modal over the settings tab (e.g. account switcher) would swallow the
    // push — clear it first.
    if (nav.presentedViewController) {
        [nav dismissViewControllerAnimated:NO completion:nil];
    }
    [nav popToRootViewControllerAnimated:NO];
    if ([routeId.lowercaseString isEqualToString:@"setup-assistant"]) {
        ApolloSetupAssistantPresentFrom(nav);
    } else {
        UIViewController *screen = builder();
        sApolloSettingsRouteLastScreen = screen;
        [nav pushViewController:screen animated:YES];
    }
    ApolloLog(@"[SettingsRouter] Opened route '%@'", routeId);
    return YES;
}

BOOL ApolloSettingsRouteOpenNow(NSString *routeId) {
    return ApolloSettingsRouteOpenNowInScene(routeId, nil);
}

static void ApolloSettingsRouteOpenWithRetry(NSString *routeId, NSUInteger attempt) {
    if (ApolloSettingsRouteOpenNow(routeId)) return;
    if (attempt >= 8) {
        ApolloLog(@"[SettingsRouter] Gave up opening route '%@'", routeId);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloSettingsRouteOpenWithRetry(routeId, attempt + 1);
    });
}

void ApolloSettingsRouteOpen(NSString *routeId) {
    if (!ApolloSettingsRouteExists(routeId)) {
        ApolloLog(@"[SettingsRouter] Unknown route '%@'", routeId);
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloSettingsRouteOpenWithRetry(routeId, 0);
    });
}

// The pushed screen's table may still be loading: retry briefly.
static void ApolloSettingsRouteFlashRow(NSString *rowID, NSUInteger attempt) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *top = sApolloSettingsRouteLastScreen;
        ApolloSettingsFormViewController *form = [top isKindOfClass:ApolloSettingsFormViewController.class] ? (ApolloSettingsFormViewController *)top : nil;
        NSIndexPath *path = form.tableView.window ? [form indexPathForRowID:rowID] : nil;
        if (path) {
            ApolloSettingsSearchFlashRow(form.tableView, path);
        } else if (attempt < 4) {
            ApolloSettingsRouteFlashRow(rowID, attempt + 1);
        } else {
            ApolloLog(@"[SettingsRouter] row '%@' not found on %@", rowID, top);
        }
    });
}

static void ApolloSettingsRouteOpenAtRowWithRetry(NSString *routeId, NSString *rowID, NSUInteger attempt) {
    if (ApolloSettingsRouteOpenNow(routeId)) {
        if (rowID.length) ApolloSettingsRouteFlashRow(rowID, 0);
        return;
    }
    if (attempt >= 8) {
        ApolloLog(@"[SettingsRouter] Gave up opening route '%@'", routeId);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloSettingsRouteOpenAtRowWithRetry(routeId, rowID, attempt + 1);
    });
}

void ApolloSettingsRouteOpenAtRow(NSString *routeId, NSString *rowID) {
    if (!ApolloSettingsRouteExists(routeId)) {
        ApolloLog(@"[SettingsRouter] Unknown route '%@'", routeId);
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloSettingsRouteOpenAtRowWithRetry(routeId, rowID, 0);
    });
}
