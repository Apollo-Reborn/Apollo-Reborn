// MARK: - "Categories" in the menus of a saved post or comment
//
// Apollo only offers categories in the "Saved!" toast, right after saving. This
// adds them to the item's own menus while it is saved: its ••• menu and its
// touch-and-hold menu. Both open a submenu, except Apollo's classic ••• sheet,
// which can't: there the row closes the sheet and opens the list in its place.
//
// The ••• row is a registered spec, armed by the tap like the other rows about
// one post (ApolloAnimeTrackerMenu.xm). The touch-and-hold menus are built by
// Apollo itself; ApolloNativeActionMenus.xm passes them through here.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "ApolloSavedCategoryMenu.h"

#import "ApolloActionMenu.h"
#import "ApolloActionMenuLayout.h"
#import "ApolloCommon.h"
#import "ApolloNativeActionMenus.h"
#import "ApolloSavedCategoryIcon.h"
#import "ApolloSavedCategoryStore.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloTextureDecls.h"
#import "settings/ApolloSavedCategoryEditViewController.h"

static NSString *const kSpecIdentifier = @"SavedCategories";
static NSString *const kRowTitle = @"Categories";
static NSString *const kMenuIdentifier = @"apollofix.saved-categories";
static const uint16_t kUnsaveKind = 11; // ApolloNativeActionMetadata.h

#pragma mark - The list

static NSArray<UIMenuElement *> *ApolloSavedCategoryMenuRows(NSString *fullName, UIViewController *(^presenter)(void)) {
    NSArray<NSString *> *filedIn = [ApolloSavedCategoryStore categoriesForFullName:fullName];
    NSMutableArray<UIMenuElement *> *rows = [NSMutableArray array];
    for (NSString *category in [ApolloSavedCategoryStore allCategories]) {
        BOOL filed = [filedIn containsObject:category];
        UIAction *action = [UIAction actionWithTitle:category
                                               image:ApolloSavedCategoryMenuIcon(category, ApolloActionMenuIconBoxSide)
                                          identifier:nil
                                             handler:^(UIAction *picked) {
            [ApolloSavedCategoryStore setItem:fullName inCategory:category filed:!filed];
            // Still open on iOS 16 and later, so that moving an item is one visit.
            UIContextMenuInteraction *interaction = picked.sender;
            if (![interaction isKindOfClass:UIContextMenuInteraction.class]) return;
            // Called for each open menu, the one this is a submenu of included.
            [interaction updateVisibleMenuWithBlock:^UIMenu *(UIMenu *visible) {
                if (![visible.identifier isEqualToString:kMenuIdentifier]) return visible;
                return [visible menuByReplacingChildren:ApolloSavedCategoryMenuRows(fullName, presenter)];
            }];
        }];
        action.state = filed ? UIMenuElementStateOn : UIMenuElementStateOff;
        if (@available(iOS 16.0, *)) action.attributes = UIMenuElementAttributesKeepsMenuPresented;
        [rows addObject:action];
    }
    UIAction *add = [UIAction actionWithTitle:@"Add Category" image:[UIImage systemImageNamed:@"plus"] identifier:nil
                                      handler:^(__unused UIAction *picked) {
        UIViewController *source = presenter();
        ApolloSavedCategoryEditViewController *editor = [[ApolloSavedCategoryEditViewController alloc] initWithCategory:nil];
        editor.itemFullName = fullName;
        [source.navigationController ?: source presentViewController:[[UINavigationController alloc] initWithRootViewController:editor]
                                                             animated:YES completion:nil];
    }];
    [rows addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ add ]]];
    return rows;
}

UIMenu *ApolloSavedCategoryMenu(NSString *fullName, UIViewController *(^presenter)(void)) {
    return [UIMenu menuWithTitle:@"" image:nil identifier:kMenuIdentifier options:0
                        children:ApolloSavedCategoryMenuRows(fullName, presenter)];
}

static UIImage *ApolloSavedCategoryRowIcon(void) {
    return ApolloActionMenuSymbolIcon(@"folder");
}

static UIMenu *ApolloSavedCategorySubmenu(NSString *fullName, UIViewController *(^presenter)(void)) {
    return [UIMenu menuWithTitle:kRowTitle image:ApolloSavedCategoryRowIcon() identifier:kMenuIdentifier options:0
                        children:ApolloSavedCategoryMenuRows(fullName, presenter)];
}

#pragma mark - Touch and hold

UIMenu *ApolloSavedCategoryAddToContextMenu(UIMenu *menu, id item, UIView *sourceView) {
    NSString *fullName = ApolloSendObject(item, @selector(fullName));
    if (![menu isKindOfClass:UIMenu.class] || fullName.length == 0) return menu;
    NSUInteger unsave = [menu.children indexOfObjectPassingTest:^BOOL(UIMenuElement *row, __unused NSUInteger i, __unused BOOL *stop) {
        return [row isKindOfClass:UIAction.class] && [row.title isEqualToString:@"Unsave"];
    }];
    if (unsave == NSNotFound) return menu;

    __weak UIView *weakSource = sourceView;
    UIMenu *submenu = ApolloSavedCategorySubmenu(fullName, ^UIViewController *{
        UIResponder *responder = weakSource;
        while (responder && ![responder isKindOfClass:UIViewController.class]) responder = responder.nextResponder;
        return (UIViewController *)responder;
    });
    ApolloActionMenuTagElementWithSpec(submenu, kSpecIdentifier);
    NSMutableArray<UIMenuElement *> *children = [menu.children mutableCopy];
    [children insertObject:submenu atIndex:unsave + 1];
    return [menu menuByReplacingChildren:children];
}

#pragma mark - The ••• menu

// What a ••• tap was about, kept on the sheet that claims it.
@interface ApolloSavedCategoryMenuTarget : NSObject
@property (nonatomic, copy) NSString *fullName;
@property (nonatomic, weak) UIViewController *screen;
@property (nonatomic) CGPoint point; // of the ••• button, in the screen's view
@property (nonatomic) CFAbsoluteTime armedAt;
@end

@implementation ApolloSavedCategoryMenuTarget
@end

static ApolloSavedCategoryMenuTarget *sArmedTarget = nil;
static char kTargetKey;

static void ApolloSavedCategoryArm(id item, UIViewController *screen, id sender) {
    sArmedTarget = nil;
    if (![item respondsToSelector:@selector(saved)] || !((BOOL (*)(id, SEL))objc_msgSend)(item, @selector(saved))) return;
    if (![screen isKindOfClass:UIViewController.class]) return;
    ApolloSavedCategoryMenuTarget *target = [ApolloSavedCategoryMenuTarget new];
    target.fullName = ApolloSendObject(item, @selector(fullName));
    if (target.fullName.length == 0) return;
    target.screen = screen;
    UIView *button = [sender respondsToSelector:@selector(view)] ? ApolloSendObject(sender, @selector(view)) : nil;
    // The nav bar's ••• is a bar button item, without a view of its own.
    target.point = [button isKindOfClass:UIView.class] && button.window
        ? [button convertPoint:CGPointMake(CGRectGetMidX(button.bounds), CGRectGetMidY(button.bounds)) toView:screen.view]
        : CGPointMake(CGRectGetMaxX(screen.view.bounds) - 30, CGRectGetMinY(screen.view.bounds) + screen.view.safeAreaInsets.top);
    target.armedAt = CFAbsoluteTimeGetCurrent();
    sArmedTarget = target;
}

%hook _TtC6Apollo17LargePostCellNode
- (void)moreOptionsButtonTappedWithSender:(id)sender {
    ApolloSavedCategoryArm(ApolloObjectIvar(self, "link"), ApolloSendObject(self, @selector(closestViewController)), sender);
    %orig;
}
%end

%hook _TtC6Apollo19CompactPostCellNode
- (void)moreOptionsButtonTappedWithSender:(id)sender {
    ApolloSavedCategoryArm(ApolloObjectIvar(self, "link"), ApolloSendObject(self, @selector(closestViewController)), sender);
    %orig;
}
%end

%hook _TtC6Apollo13RichMediaNode
- (void)moreOptionsButtonTappedWithSender:(id)sender {
    ApolloSavedCategoryArm(ApolloObjectIvar(self, "link"), ApolloSendObject(self, @selector(closestViewController)), sender);
    %orig;
}
%end

%hook _TtC6Apollo15CommentCellNode
- (void)moreOptionsTappedWithSender:(id)sender {
    ApolloSavedCategoryArm(ApolloObjectIvar(self, "comment"), ApolloSendObject(self, @selector(closestViewController)), sender);
    %orig;
}
%end

%hook _TtC6Apollo22CommentsViewController
- (void)moreOptionsBarButtonItemTappedWithSender:(id)sender {
    ApolloSavedCategoryArm(ApolloObjectIvar(self, "link"), (UIViewController *)self, sender);
    %orig;
}
%end

%ctor {
    %init;

    ApolloActionMenuSpec *spec = [ApolloActionMenuSpec new];
    spec.identifier = kSpecIdentifier;
    spec.placement = ApolloActionMenuPlacementAppend;
    spec.legacyDismissesSheet = YES;
    spec.matches = ^BOOL(id controller, __unused NSString *menuTitle) {
        ApolloSavedCategoryMenuTarget *target = sArmedTarget;
        sArmedTarget = nil;
        if (!target || CFAbsoluteTimeGetCurrent() - target.armedAt > 1.5) return NO;
        objc_setAssociatedObject(controller, &kTargetKey, target, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return YES;
    };
    spec.title = ^NSString *(__unused id controller, __unused UITableViewCell *donor) { return kRowTitle; };
    spec.image = ^UIImage *(__unused id controller, __unused UITableViewCell *donor) { return ApolloSavedCategoryRowIcon(); };
    spec.buildElement = ^(id controller, NSMutableArray<UIMenuElement *> *children) {
        ApolloSavedCategoryMenuTarget *target = objc_getAssociatedObject(controller, &kTargetKey);
        if (!target) return;
        NSUInteger unsave = [children indexOfObjectPassingTest:^BOOL(UIMenuElement *row, __unused NSUInteger i, __unused BOOL *stop) {
            return ApolloActionMenuNativeKindForElement(row) == kUnsaveKind;
        }];
        [children insertObject:ApolloSavedCategorySubmenu(target.fullName, ^{ return target.screen; })
                       atIndex:unsave == NSNotFound ? children.count : unsave + 1];
    };
    // The classic sheet, which has closed by now.
    spec.perform = ^(id controller) {
        ApolloSavedCategoryMenuTarget *target = objc_getAssociatedObject(controller, &kTargetKey);
        UIView *view = target.screen.viewIfLoaded;
        if (!view.window) return;
        UIMenu *menu = ApolloSavedCategoryMenu(target.fullName, ^{ return target.screen; });
        if (!ApolloNativeActionMenuPresentCapturedAtPoint(menu, view, target.point, controller, nil)) {
            ApolloLogError(@"[SavedCategories] category list could not open");
        }
    };
    ApolloActionMenuRegister(spec);
    ApolloLog(@"[SavedCategories] item menu hooks installed");
}
