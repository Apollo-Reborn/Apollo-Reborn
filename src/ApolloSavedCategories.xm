// MARK: - Saved Categories Sort Fix
// This fixes a long-standing Apollo bug where saved categories appear in random order in various menus.
// 
// Apollo iterates a Swift Dictionary to build the categories action sheet / context menu.
// Swift Dictionary iteration order is non-deterministic (hash-based), so categories
// appear in random order on each invocation. Two UI flows are affected:
//
// 1. ActionController (SavedPostsCommentsView) — bookmark button or title label tap
//    Fix: sort the actions array in-place after Apollo builds the controller.
//
// 2. UIContextMenu (SetSavedCategoryButton on the "Saved!" toast)
//    Fix: wrap the actionProvider block to sort UIMenu children before display
//    (and open our own page for "Add Category", as the Saved screen's does).

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#import "ApolloActionMenu.h"
#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloGallerySource.h"
#import "ApolloGalleryViewController.h"
#import "ApolloSavedCategoryIcon.h"
#import "ApolloSavedItemsDeduplicator.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloThemeRuntime.h"
#import "settings/ApolloSavedCategoryEditViewController.h"

@class RDKPagination;
typedef void (^ApolloSavedItemsCompletion)(NSArray *items, RDKPagination *pagination, NSError *error);
static NSString *const ApolloSavedListingDidLoadNotification = @"ApolloSavedListingDidLoadNotification";

// MARK: - Saved-list refresh de-duplication

// SavedPostsCommentsViewController uses this category-aware API for both the
// unfiltered Saved screen (nil category) and category filters. Apollo replaces
// its savedPostsComments array with the response on a pull-to-refresh. Reddit
// can return the same thing twice in that response, so normalize at this data
// boundary before the Swift controller or ListAdapter sees it. Pagination and
// errors pass through untouched.
%hook RDKClient

- (id)savedLinksAndCommentsWithCategory:(id)category
                              pagination:(RDKPagination *)pagination
                              completion:(ApolloSavedItemsCompletion)completion {
    if (!completion) return %orig;

    ApolloSavedItemsCompletion deduplicatingCompletion = ^(NSArray *items,
                                                            RDKPagination *responsePagination,
                                                            NSError *error) {
        NSArray *deduplicated = ApolloDeduplicateSavedItems(items);
        if (deduplicated.count != items.count) {
            ApolloLog(@"[SavedItems] Removed %lu duplicate item(s) from refresh response",
                      (unsigned long)(items.count - deduplicated.count));
        }
        completion(deduplicated, responsePagination, error);
        if (!error) {
            // Let the native completion publish its array/cursor first. Warm
            // Gallery's first screen while the user is still browsing Saved.
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter] postNotificationName:ApolloSavedListingDidLoadNotification
                                                                    object:nil];
            });
        }
    };
    return %orig(category, pagination, deduplicatingCompletion);
}

%end

// MARK: - ActionController In-Place Sort

// Sort the category entries in an ActionController's actions array in-place.
// Keeps "All" (index 0) fixed; sorts only the category entries after it.
//
// ActionController.actions is a Swift Array of 0x30-byte value-type structs:
//   buffer+0x10 = count, elements at buffer+0x20, stride 0x30
//   Each element: +0x08 = title word0, +0x10 = title word1
//   (Verified from assembly: madd x8, idx, #0x30, buf; str [x8, #0x20..#0x48])
//
// ActionController.actionHandlers is a Swift Dictionary (NOT a parallel array)
// keyed by description string — handler lookup is by key, not position, so
// only the actions array needs to be reordered.
static void sortActionControllerCategories(id actionController) {
    Class cls = object_getClass(actionController);
    Ivar actionsIvar = class_getInstanceVariable(cls, "actions");
    if (!actionsIvar) return;

    uint8_t *acBase = (uint8_t *)(__bridge void *)actionController;
    void *actBuf = *(void **)(acBase + ivar_getOffset(actionsIvar));
    if (!actBuf) return;

    int64_t count = *(int64_t *)((uint8_t *)actBuf + 0x10);
    if (count < 3) return; // Need "All" + ≥2 categories

    // Sort range: indices 1..count-1 (skip "All" at index 0)
    int64_t lo = 1, hi = count - 1;

    // Insertion sort (category count is small, elements are pure value types)
    uint8_t tmpAct[0x30];
    for (int64_t i = lo + 1; i <= hi; i++) {
        uint8_t *elemI = (uint8_t *)actBuf + 0x20 + i * 0x30;
        NSString *titleI = ApolloDecodeSwiftString(*(uint64_t *)(elemI + 0x08), *(uint64_t *)(elemI + 0x10));
        if (!titleI) continue;

        int64_t j = i - 1;
        while (j >= lo) {
            uint8_t *elemJ = (uint8_t *)actBuf + 0x20 + j * 0x30;
            NSString *titleJ = ApolloDecodeSwiftString(*(uint64_t *)(elemJ + 0x08), *(uint64_t *)(elemJ + 0x10));
            if (!titleJ || [titleJ localizedCaseInsensitiveCompare:titleI] <= 0) break;
            j--;
        }
        if (j + 1 == i) continue; // already in place

        // Save element[i], shift [j+1..i-1] right, insert at j+1
        int64_t ins = j + 1;
        memcpy(tmpAct, elemI, 0x30);

        memmove((uint8_t *)actBuf + 0x20 + (ins + 1) * 0x30,
                (uint8_t *)actBuf + 0x20 + ins * 0x30,
                (i - ins) * 0x30);

        memcpy((uint8_t *)actBuf + 0x20 + ins * 0x30, tmpAct, 0x30);
    }
}

static BOOL sSortNextActionController = NO;

// Keep Apollo's category item as the anchor, preserving any other navigation
// actions. Install once per controller and restore only if Apollo rebuilds its
// items on return; never change navigation geometry from a layout callback.
static char kApolloSavedGalleryButtonKey;
static void ApolloInstallSavedGalleryButton(UIViewController *controller) {
    UIBarButtonItem *categoryButton = ApolloObjectIvar(controller, "savedCategoriesBarButtonItem");
    if (![categoryButton isKindOfClass:UIBarButtonItem.class]) return;
    UINavigationItem *navigationItem = controller.navigationItem;
    BOOL onLeft = [navigationItem.leftBarButtonItems containsObject:categoryButton];
    NSArray<UIBarButtonItem *> *existing = onLeft
        ? navigationItem.leftBarButtonItems : navigationItem.rightBarButtonItems;
    NSUInteger categoryIndex = [existing indexOfObjectIdenticalTo:categoryButton];
    if (!existing || categoryIndex == NSNotFound) return;

    UIBarButtonItem *galleryButton = objc_getAssociatedObject(controller, &kApolloSavedGalleryButtonKey);
    if (!galleryButton) {
        galleryButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"square.grid.2x2"]
            style:UIBarButtonItemStylePlain target:controller action:@selector(apollo_savedGalleryTapped:)];
        galleryButton.accessibilityLabel = @"Gallery View";
        galleryButton.accessibilityIdentifier = @"ApolloSavedGallery";
        objc_setAssociatedObject(controller, &kApolloSavedGalleryButtonKey, galleryButton,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    galleryButton.tintColor = ApolloThemeAccentColor() ?: controller.view.tintColor;
    if ([existing containsObject:galleryButton]) return;
    NSMutableArray<UIBarButtonItem *> *buttons = [existing mutableCopy];
    [buttons insertObject:galleryButton atIndex:categoryIndex + 1];
    if (onLeft) navigationItem.leftBarButtonItems = buttons;
    else navigationItem.rightBarButtonItems = buttons;
    ApolloLog(@"[SavedGallery] installed gallery button beside categories");
}

static void ApolloPrepareVisibleSavedGallery(UIViewController *controller) {
    if (!controller.viewIfLoaded.window || controller.navigationController.topViewController != controller) return;
    ApolloGalleryPrepareSource(controller);
}

%hook _TtC6Apollo32SavedPostsCommentsViewController

- (void)viewDidLoad {
    ApolloGalleryBindSavedSourceToCurrentAccount((UIViewController *)self);
    %orig;
    ApolloInstallSavedGalleryButton((UIViewController *)self);
    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(apollo_prepareSavedGallery:)
        name:ApolloSavedListingDidLoadNotification object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    ApolloInstallSavedGalleryButton((UIViewController *)self);
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    ApolloPrepareVisibleSavedGallery((UIViewController *)self);
}

%new
- (void)apollo_prepareSavedGallery:(NSNotification *)notification {
    ApolloPrepareVisibleSavedGallery((UIViewController *)self);
}

%new
- (void)apollo_savedGalleryTapped:(id)sender {
    // Read at tap time: the category picker can change the current filter
    // without recreating the Saved controller or its navigation items.
    NSString *category = ApolloReadSwiftStringIvar(self, "filteredSaveCategory");
    [ApolloGalleryViewController presentGalleryForSavedCategory:category
                                           fromViewController:(UIViewController *)self];
}

- (void)savedCategoriesButtonTappedWithSender:(id)sender {
    sSortNextActionController = YES;
    %orig;
    sSortNextActionController = NO;
}

- (void)titleViewTappedWithSender:(id)sender {
    sSortNextActionController = YES;
    %orig;
    sSortNextActionController = NO;
}

- (void)presentViewController:(UIViewController *)vc animated:(BOOL)animated completion:(void (^)(void))completion {
    if (sSortNextActionController && [vc isKindOfClass:objc_getClass("_TtC6Apollo16ActionController")]) {
        sSortNextActionController = NO;
        sortActionControllerCategories(vc);
    }
    %orig;
}

%end

// MARK: - Add Category on the Saved screen
// The last row of its category menu opens an alert that asks for a name and adds
// an empty category (0x100658d64). Our own page does that and sets the color and
// symbol too, so it is presented in the alert's place.

%hook UIViewController

- (void)presentViewController:(UIViewController *)vc animated:(BOOL)animated completion:(void (^)(void))completion {
    if ([vc isKindOfClass:UIAlertController.class] && [vc.title isEqualToString:@"New Saved Category"] &&
        [self isKindOfClass:UINavigationController.class]) {
        UIViewController *screen = ((UINavigationController *)self).topViewController;
        if (ApolloClassSavedPostsCommentsViewController && [screen isKindOfClass:ApolloClassSavedPostsCommentsViewController]) {
            UIViewController *editor = [[ApolloSavedCategoryEditViewController alloc] initWithCategory:nil];
            %orig([[UINavigationController alloc] initWithRootViewController:editor], animated, completion);
            return;
        }
    }
    %orig;
}

%end

// MARK: - Category icons in the classic sheet
// Without Liquid Glass the Saved screen's categories are rows of Apollo's own
// sheet, all with the same icon. Give each its category's. (With Liquid Glass
// the sheet is never shown; ApolloNativeActionMenus.xm builds a menu from it.)

%hook _TtC6Apollo16ActionController

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = %orig;
    void *actions = ApolloReadRawIvar(self, "actions");
    if (indexPath.section != 0 || indexPath.row >= ApolloSwiftArrayCount(actions)) return cell;
    uint8_t *action = (uint8_t *)actions + 0x20 + indexPath.row * 0x30;
    if (*(uint16_t *)action != ApolloActionMenuKindSavedCategory) return cell;

    // Apollo sets the image again whenever it reuses a cell for another row.
    NSString *title = ApolloDecodeSwiftString(*(uint64_t *)(action + 0x08), *(uint64_t *)(action + 0x10));
    UIImageView *iconView = ApolloObjectIvar(cell, "iconImageView");
    if (![iconView isKindOfClass:UIImageView.class] || !iconView.image) return cell;
    UIImage *icon = ApolloSavedCategoryMenuIcon(title, MAX(iconView.image.size.width, iconView.image.size.height));
    if (icon) iconView.image = icon;
    return cell;
}

%end

// MARK: - Set Saved Category Context Menu
// The "Set Category" button on the saved-post toast uses a UIContextMenu built
// from the same non-deterministic Swift Dictionary iteration, with "Add
// Category" last. Fix: intercept the UIContextMenuConfiguration creation and
// wrap its actionProvider block with one that sorts the categories, gives each
// its own icon and points "Add Category" at the tweak's own page, where Apollo
// only asks for a name (0x10051d69c).

// Set while Apollo creates the configuration.
static UIView *sSavedCategoryMenuButton = nil;

// The replacement for Apollo's "Add Category" action, or nil to keep it.
// The toast leaves on its own, so what the page needs is read from it now.
static UIAction *ApolloAddSavedCategoryAction(UIView *button, UIMenuElement *original) {
    UIView *toast = button;
    Class toastClass = objc_getClass("_TtC6Apollo24HollaSavedItemStatusView");
    while (toast && toastClass && ![toast isKindOfClass:toastClass]) toast = toast.superview;
    if (!toast || !toastClass) return nil;
    NSString *fullName = ApolloReadSwiftStringIvar(toast, "savedItemFullName");
    UIViewController *source = ApolloReadSwiftWeakObjectIvar(toast, "viewController");
    if (fullName.length == 0 || !source) {
        ApolloLog(@"[SavedCategories] toast has no item or screen, keeping Apollo's prompt");
        return nil;
    }
    __weak UIViewController *weakPresenter = source.navigationController ?: source;
    return [UIAction actionWithTitle:original.title image:original.image identifier:nil handler:^(__unused UIAction *action) {
        ApolloSavedCategoryEditViewController *editor = [[ApolloSavedCategoryEditViewController alloc] initWithCategory:nil];
        editor.itemFullName = fullName;
        [weakPresenter presentViewController:[[UINavigationController alloc] initWithRootViewController:editor]
                                    animated:YES completion:nil];
    }];
}

%hook _TtC6Apollo22SetSavedCategoryButton

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction configurationForMenuAtLocation:(CGPoint)location {
    sSavedCategoryMenuButton = (UIView *)self;
    UIContextMenuConfiguration *config = %orig;
    sSavedCategoryMenuButton = nil;
    return config;
}

%end

%hook UIContextMenuConfiguration

+ (instancetype)configurationWithIdentifier:(id)identifier previewProvider:(id)previewProvider actionProvider:(UIMenu *(^)(NSArray<UIMenuElement *> *))actionProvider {
    if (sSavedCategoryMenuButton && actionProvider) {
        UIView *button = sSavedCategoryMenuButton;
        sSavedCategoryMenuButton = nil;
        UIMenu *(^wrappedProvider)(NSArray<UIMenuElement *> *) = ^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
            UIMenu *menu = actionProvider(suggestedActions);
            UIMenuElement *add = menu.children.lastObject;
            if (!add) return menu;

            NSMutableArray<UIMenuElement *> *children = [menu.children mutableCopy];
            [children removeLastObject];
            [children sortUsingComparator:^NSComparisonResult(UIMenuElement *a, UIMenuElement *b) {
                return [a.title localizedCaseInsensitiveCompare:b.title];
            }];
            for (UIMenuElement *child in children) {
                UIImage *icon = ApolloSavedCategoryMenuIcon(child.title, ApolloActionMenuIconBoxSide);
                if (icon && [child isKindOfClass:UIAction.class]) ((UIAction *)child).image = icon;
            }
            [children addObject:ApolloAddSavedCategoryAction(button, add) ?: add];

            return [UIMenu menuWithTitle:menu.title image:menu.image identifier:menu.identifier options:menu.options children:children];
        };
        return %orig(identifier, previewProvider, wrappedProvider);
    }
    return %orig;
}

%end
