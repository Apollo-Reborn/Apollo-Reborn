#import <UIKit/UIKit.h>
__BEGIN_DECLS
void ApolloPaneInstallSidebar(UITabBarController *tabs);
void ApolloPaneSidebarTabBadgeDidChange(UITabBarItem *item);
// Copies a changed tab image (the profile avatar) to iPad Layout's tab for item.
void ApolloPaneSidebarTabImageDidChange(UITabBarItem *item);
// The Apollo tab item that iPad Layout's UITab, or the tab bar item UIKit links
// to it, stands for. Nil when presentation is neither.
UITabBarItem *ApolloPaneSidebarSourceItem(id presentation);
void ApolloPaneSidebarSetTabImage(UITabBarItem *item, UIImage *image);
NSArray<UIViewController *> *ApolloPaneSidebarRootControllers(UITabBarController *tabs);
NSUInteger ApolloPaneSidebarSelectedIndex(UITabBarController *tabs);
BOOL ApolloPaneSidebarSelectIndex(UITabBarController *tabs, NSUInteger index);
BOOL ApolloPaneSidebarSelectSubreddits(UITabBarController *tabs);
void ApolloPaneSidebarSelectPosts(UITabBarController *tabs);
void ApolloPaneSidebarFirstAppearance(UITabBarController *tabs);
void ApolloPaneUpdateNavigationPresentation(UITabBarController *tabs);
void ApolloPaneScheduleNavigationPresentation(UITabBarController *tabs);
BOOL ApolloPaneCanShowNavigationSidebar(UITabBarController *tabs);
void ApolloPaneShowNavigationSidebar(UITabBarController *tabs);
BOOL ApolloPaneCanOpenDetailInNewWindow(UISplitViewController *pane);
void ApolloPaneOpenDetailInNewWindow(UISplitViewController *pane);
void ApolloPaneInstallLinkInteractions(UISplitViewController *pane);
BOOL ApolloPaneReceiveSceneActivity(UIWindowScene *scene, NSUserActivity *activity);
void ApolloPaneOpenPendingSceneLink(UIWindowScene *scene);
__END_DECLS
