// MARK: - Comments screen's save button: the category's color, and a menu of them
//
// The bar under a post has a save button: while the post is saved, a white
// bookmark on a filled background. For a post filed in a saved category the
// background takes that category's color, like the saved triangle does in lists
// (ApolloSavedCategoryIndicator.xm). In several, the first one's, A-Z.
//
// Apollo tints the bookmark whenever the button's state is set or tapped
// (0x10044b264), after setting isActive, so that is when the color is looked up.
// It fills the background only on theme changes (0x10044bc94); that color is
// kept, to put back when the post leaves its category.
//
// Holding the button down while the post is saved lists the categories, the ones
// the post is in checked. Picking one files the post there or takes it out.
//
// VoiceOver reads the button as "Unsave", then the categories as its value.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

#import "ApolloCommon.h"
#import "ApolloActionMenu.h"
#import "ApolloHolidayButtons.h"
#import "ApolloSavedCategoryIcon.h"
#import "ApolloSavedCategoryStore.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloTextureDecls.h"
#import "settings/ApolloSavedCategoryEditViewController.h"

@interface ASImageNode : ASDisplayNode
@property (nonatomic, copy) id imageModificationBlock;
@end

// On the button's bookmark and background.
@interface ApolloSavedButtonState : NSObject <UIContextMenuInteractionDelegate>
@property (nonatomic, weak) id header;           // the comments header, which has the post
@property (nonatomic, weak) id button;
@property (atomic, strong) UIColor *apolloFill;  // what Apollo last filled the background with
@property (atomic, strong) UIColor *fill;        // the category's color, or nil for Apollo's
@end

@implementation ApolloSavedButtonState

- (NSString *)fullName {
    return ApolloSendObject(ApolloObjectIvar(self.header, "link"), @selector(fullName));
}

- (UIMenu *)menuForInteraction:(UIContextMenuInteraction *)interaction {
    NSString *fullName = self.fullName;
    NSArray<NSString *> *filedIn = [ApolloSavedCategoryStore categoriesForFullName:fullName];
    NSMutableArray<UIMenuElement *> *children = [NSMutableArray array];
    __weak __typeof__(self) weakSelf = self;
    __weak UIContextMenuInteraction *weakInteraction = interaction;
    for (NSString *category in [ApolloSavedCategoryStore allCategories]) {
        BOOL filed = [filedIn containsObject:category];
        UIAction *action = [UIAction actionWithTitle:category
                                               image:ApolloSavedCategoryMenuIcon(category, ApolloActionMenuIconBoxSide)
                                          identifier:nil
                                             handler:^(__unused UIAction *picked) {
            [ApolloSavedCategoryStore setItem:fullName inCategory:category filed:!filed];
            // Still open on iOS 16 and later, so that moving the post is one visit.
            [weakInteraction updateVisibleMenuWithBlock:^UIMenu *(UIMenu *visible) {
                return [weakSelf menuForInteraction:weakInteraction] ?: visible;
            }];
        }];
        action.state = filed ? UIMenuElementStateOn : UIMenuElementStateOff;
        if (@available(iOS 16.0, *)) action.attributes = UIMenuElementAttributesKeepsMenuPresented;
        [children addObject:action];
    }
    UIAction *add = [UIAction actionWithTitle:@"Add Category" image:[UIImage systemImageNamed:@"plus"] identifier:nil
                                      handler:^(__unused UIAction *picked) {
        UIViewController *source = ApolloSendObject(weakSelf.header, @selector(closestViewController));
        ApolloSavedCategoryEditViewController *editor = [[ApolloSavedCategoryEditViewController alloc] initWithCategory:nil];
        editor.itemFullName = fullName;
        [source.navigationController ?: source presentViewController:[[UINavigationController alloc] initWithRootViewController:editor]
                                                             animated:YES completion:nil];
    }];
    [children addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ add ]]];
    return [UIMenu menuWithTitle:@"" children:children];
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(__unused CGPoint)location {
    // Only something saved can be in a category.
    if (!self.button || !ApolloReadBoolIvar(self.button, "isActive", NO) || self.fullName.length == 0) return nil;
    __weak __typeof__(self) weakSelf = self;
    __weak UIContextMenuInteraction *weakInteraction = interaction;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
                                                    actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggested) {
        return [weakSelf menuForInteraction:weakInteraction];
    }];
}

// Lifts the button alone, without a box of background around it.
- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
    previewForHighlightingMenuWithConfiguration:(__unused UIContextMenuConfiguration *)configuration {
    if (!interaction.view.window) return nil;
    UIPreviewParameters *parameters = [UIPreviewParameters new];
    parameters.backgroundColor = UIColor.clearColor;
    return [[UITargetedPreview alloc] initWithView:interaction.view parameters:parameters];
}

@end

static char kSavedButtonStateKey;
// Every node in the app passes the hooks below; stays NO until a button is tracked.
static BOOL sAnyButtonTracked = NO;
static NSHashTable<ApolloSavedButtonState *> *sSavedButtonStates; // main thread

static UIColor *ApolloSavedButtonCategoryColor(ApolloSavedButtonState *state) {
    id link = ApolloObjectIvar(state.header, "link");
    NSString *category = [ApolloSavedCategoryStore categoriesForFullName:ApolloSendObject(link, @selector(fullName))].firstObject;
    NSString *hex = category ? [ApolloSavedCategoryStore colorHexForCategory:category] : nil;
    // Apollo's green is what the button has anyway, in the theme's shade.
    if (!hex || [hex isEqualToString:ApolloSavedCategoryApolloGreenHex]) return nil;
    return ApolloColorFromHexString(hex);
}

static id ApolloSavedButtonTintBlock(UIColor *color) {
    static id (*tint)(UIColor *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ tint = (id (*)(UIColor *))dlsym(RTLD_DEFAULT, "ASImageNodeTintColorModificationBlock"); });
    return tint ? tint(color) : nil;
}

// Looks up the color for a saved post and fills the background with it. An
// unsaved one keeps its color, since the background is still fading out.
static void ApolloSavedButtonUpdateFill(ApolloSavedButtonState *state) {
    if (!state.button || !ApolloReadBoolIvar(state.button, "isActive", NO)) return;
    UIColor *fill = ApolloSavedButtonCategoryColor(state);
    if (state.fill == fill || [state.fill isEqual:fill]) return;
    state.fill = fill;
    ASDisplayNode *background = ApolloObjectIvar(state.button, "backgroundNode");
    background.backgroundColor = state.apolloFill; // the hook puts the category's in its place
}

static void ApolloSavedButtonUpdateSpoken(ApolloSavedButtonState *state) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ ApolloSavedButtonUpdateSpoken(state); });
        return;
    }
    BOOL active = state.button && ApolloReadBoolIvar(state.button, "isActive", NO);
    NSString *names = active ? [ApolloSavedCategoryStore spokenCategoriesForFullName:state.fullName] : nil;
    ((ASDisplayNode *)state.button).view.accessibilityValue = names ? [NSString stringWithFormat:@"Saved in %@", names] : nil;
}

static void ApolloSavedButtonTrack(id header) {
    id button = ApolloObjectIvar(ApolloObjectIvar(header, "quickBarNode"), "saveButton");
    ASImageNode *icon = ApolloObjectIvar(button, "iconNode");
    ASDisplayNode *background = ApolloObjectIvar(button, "backgroundNode");
    if (!icon || !background || objc_getAssociatedObject(icon, &kSavedButtonStateKey)) return;

    ApolloSavedButtonState *state = [ApolloSavedButtonState new];
    state.header = header;
    state.button = button;
    state.apolloFill = background.backgroundColor;
    objc_setAssociatedObject(icon, &kSavedButtonStateKey, state, OBJC_ASSOCIATION_RETAIN);
    objc_setAssociatedObject(background, &kSavedButtonStateKey, state, OBJC_ASSOCIATION_RETAIN);
    [sSavedButtonStates addObject:state];
    sAnyButtonTracked = YES;
    [((ASDisplayNode *)button).view addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:state]];
    icon.imageModificationBlock = icon.imageModificationBlock; // through the hook, now that it's tracked
    [icon setNeedsDisplay];
}

%hook ASImageNode
- (void)setImageModificationBlock:(id)block {
    ApolloSavedButtonState *state = sAnyButtonTracked ? objc_getAssociatedObject(self, &kSavedButtonStateKey) : nil;
    if (state) ApolloSavedButtonUpdateSpoken(state);
    // Post Action Buttons draw this one in their own colors.
    if (!state || ApolloHolidayButtonsOwnsImageNode(self)) {
        %orig;
        return;
    }
    ApolloSavedButtonUpdateFill(state);
    // White can't be read on a light color.
    BOOL active = ApolloReadBoolIvar(state.button, "isActive", NO);
    id dark = active && state.fill && ApolloColorIsLight(state.fill) ? ApolloSavedButtonTintBlock(UIColor.blackColor) : nil;
    if (dark) %orig(dark);
    else %orig;
}
%end

%hook ASDisplayNode
- (void)setBackgroundColor:(UIColor *)color {
    ApolloSavedButtonState *state = sAnyButtonTracked ? objc_getAssociatedObject(self, &kSavedButtonStateKey) : nil;
    if (!state) {
        %orig;
        return;
    }
    state.apolloFill = color;
    %orig(state.fill ?: color);
}
%end

%hook _TtC6Apollo22CommentsHeaderCellNode
- (void)didLoad {
    %orig;
    ApolloSavedButtonTrack(self);
}
%end

%ctor {
    sSavedButtonStates = [NSHashTable weakObjectsHashTable];
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloSavedCategoriesChangedNotification
                                                      object:nil
                                                       queue:nil
                                                  usingBlock:^(__unused NSNotification *note) {
        for (ApolloSavedButtonState *state in sSavedButtonStates.allObjects) {
            if (!state.button || !ApolloReadBoolIvar(state.button, "isActive", NO)) continue;
            ApolloSavedButtonUpdateSpoken(state);
            ASImageNode *icon = ApolloObjectIvar(state.button, "iconNode");
            if (ApolloHolidayButtonsOwnsImageNode(icon)) continue;
            // Active, so Apollo's own tint is white.
            icon.imageModificationBlock = ApolloSavedButtonTintBlock(UIColor.whiteColor) ?: icon.imageModificationBlock;
            [icon setNeedsDisplay];
        }
    }];
    ApolloLog(@"[SavedCategories] save button hooks installed");
}
