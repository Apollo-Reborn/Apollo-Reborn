#import "ApolloNavigationMenuHold.h"
#import "ApolloCommon.h"
#import "ApolloNativeActionMenus.h"
#import <objc/runtime.h>

// A tap and a hold end in the same open menu, so the hold can be brief. It still
// outlasts a slow tap, which must not slide onto the first row (Upvote in a post).
static const NSTimeInterval kMenuHoldDuration = 0.25;
// A tap on a collapsed ••• expands the pill instead; leave room for a slow one.
static const NSTimeInterval kMenuHoldCollapsedDuration = 0.4;
// UIKit's menu buttons let the finger start sliding right away.
static const CGFloat kMenuHoldAllowableMovement = 60.0;

static char kMenuHoldKey;

// Apollo's navigation button actions that present an ActionController, which
// ApolloNativeActionMenus.xm turns into a glass menu.
static BOOL ApolloMenuHoldIsMenuAction(NSString *action) {
    static NSSet<NSString *> *actions;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        actions = [NSSet setWithArray:@[
            @"moreOptionsBarButtonItemTappedWithSender:",
            @"sortBarButtonItemTappedWithSender:",
            @"moderatorBarButtonItemTappedWithSender:",
            @"moreBarButtonItemTappedWithSender:",           // private message
            @"modActionsBarButtonItemTappedWithSender:",
            @"sortButtonTappedWithSender:",                  // Modmail inbox
            @"moreOptionsButtonTappedWithSender:",
            @"savedCategoriesButtonTappedWithSender:",
            @"markAllReadBarButtonItemTappedWithSender:",
            @"tappedAddBarButtonItem:",                      // Subreddits +
        ]];
    });
    return action && [actions containsObject:action];
}

static BOOL ApolloMenuHoldButtonOpensMenu(UIButton *button) {
    if (button.showsMenuAsPrimaryAction) return NO;   // UIKit already does this
    for (id target in button.allTargets) {
        for (NSString *action in [button actionsForTarget:target forControlEvent:UIControlEventTouchUpInside]) {
            if (ApolloMenuHoldIsMenuAction(action)) return YES;
        }
    }
    return NO;
}

@interface ApolloNavigationMenuHold : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIControl *control;
@property (nonatomic, weak) UIBarButtonItem *item;
@property (nonatomic, copy) UIButton *(^pillButton)(void);
@end

@implementation ApolloNavigationMenuHold

// What opens the menu right now, or nil. `tapOpensIt` is NO when a tap does
// something else first (a collapsed pill expands).
- (dispatch_block_t)openerTapOpensIt:(BOOL *)tapOpensIt {
    UIControl *control = self.control;
    if (!control.enabled) return nil;
    UIBarButtonItem *item = self.item;
    if (item) {
        id target = item.target;
        SEL action = item.action;
        if (!item.enabled || item.menu || !target || !ApolloMenuHoldIsMenuAction(NSStringFromSelector(action))) return nil;
        // NavigationActions gives a collapsed ••• a primary action that expands.
        *tapOpensIt = item.primaryAction == nil;
        return ^{ [UIApplication.sharedApplication sendAction:action to:target from:item forEvent:nil]; };
    }
    UIButton *button = self.pillButton ? self.pillButton() : (UIButton *)control;
    if (!button.enabled || !ApolloMenuHoldButtonOpensMenu(button)) return nil;
    *tapOpensIt = !self.pillButton;
    return ^{ [button sendActionsForControlEvents:UIControlEventTouchUpInside]; };
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    BOOL tapOpensIt = YES;
    if (![self openerTapOpensIt:&tapOpensIt]) return NO;
    ((UILongPressGestureRecognizer *)gesture).minimumPressDuration = tapOpensIt ? kMenuHoldDuration : kMenuHoldCollapsedDuration;
    return YES;
}

// Apollo's own 0.25 s hold on the whole navigation bar (longPressedNavigationBar:,
// which switches light and dark) would win this press and cancel ours. It still
// gets every hold that isn't on a menu button.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return [other isKindOfClass:UILongPressGestureRecognizer.class] && [other.view isKindOfClass:UINavigationBar.class];
}

- (void)held:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    BOOL tapOpensIt = YES;
    dispatch_block_t open = [self openerTapOpensIt:&tapOpensIt];
    if (!open) return;
    ApolloLog(@"[NavigationMenuHold] opening %@ from a hold%@",
              self.control.accessibilityLabel ?: NSStringFromClass(self.control.class), tapOpensIt ? @"" : @" (collapsed)");
    open();
}

@end

static ApolloNavigationMenuHold *ApolloMenuHoldInstall(UIControl *control) {
    ApolloNavigationMenuHold *hold = objc_getAssociatedObject(control, &kMenuHoldKey);
    if (hold) return hold;
    hold = [ApolloNavigationMenuHold new];
    hold.control = control;
    UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:hold action:@selector(held:)];
    press.name = @"ApolloReborn.navigation-menu-hold";
    press.allowableMovement = kMenuHoldAllowableMovement;
    press.delegate = hold;
    [control addGestureRecognizer:press];
    objc_setAssociatedObject(control, &kMenuHoldKey, hold, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return hold;
}

// Without the glass menus these buttons open Apollo's own sheet, which has nothing
// to slide onto, so nothing is installed.
void ApolloNavigationMenuHoldPrepareContent(UIView *content) {
    if (!ApolloNativeActionMenusActive()) return;
    if ([content isKindOfClass:UIButton.class]) {
        if (ApolloMenuHoldButtonOpensMenu((UIButton *)content)) ApolloMenuHoldInstall((UIControl *)content);
        return;
    }
    for (UIView *child in content.subviews) ApolloNavigationMenuHoldPrepareContent(child);
}

void ApolloNavigationMenuHoldPrepareBarButton(UIControl *button, UIBarButtonItem *item) {
    if (!ApolloNativeActionMenusActive() || ![button isKindOfClass:UIControl.class]) return;
    ApolloNavigationMenuHold *hold = objc_getAssociatedObject(button, &kMenuHoldKey);
    if (!hold && !ApolloMenuHoldIsMenuAction(NSStringFromSelector(item.action))) return;
    // UIKit reuses these buttons for other items.
    (hold ?: ApolloMenuHoldInstall(button)).item = item;
}

void ApolloNavigationMenuHoldPreparePill(UIControl *pill, UIButton *(^menuButton)(void)) {
    if (ApolloNativeActionMenusActive()) ApolloMenuHoldInstall(pill).pillButton = menuButton;
}
