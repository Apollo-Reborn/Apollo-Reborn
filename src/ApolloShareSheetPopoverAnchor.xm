// Stop unanchored share sheets from crashing on iPad (#1810).
//
// On iPad a UIActivityViewController is presented as a popover, and UIKit
// throws NSGenericException from -[UIPopoverPresentationController
// presentationTransitionWillBegin] when that popover has no sourceView,
// barButtonItem or sourceItem ("... should have a non-nil sourceView or
// barButtonItem set before the presentation occurs"). On iPhone (and on the
// iPhone Duo's open screen) the share sheet adapts to a sheet instead, so the
// same code is fine there.
//
// Apollo's native YouTube player hits this: long-press the playing video >
// Share runs YouTubePlayerController's share closure (FUN_100733794 in the
// 1.15.x binary), which builds UIActivityViewController([youtube URL]) and calls
// presentViewController:animated:completion: on the presenter with no anchor.
// The tweak's glass action menu (ApolloNativeActionMenus) runs the same closure,
// so glass iPads crash the same way. Apollo's other share sheets anchor
// themselves, directly or through its share helper FUN_1004befec.
//
// The fix hooks the method that throws. Before the original runs, an
// unanchored share sheet gets UIKit's own "center the popover if no source view
// was set" mode (the private flag UIAlertController uses for the same case).
// UIKit reads it at the exact point it would otherwise throw, after the
// popover delegate's prepareForPopoverPresentation: has had its chance to
// anchor. It then anchors the popover to its container view, centered and
// without an arrow, and keeps it centered through rotation and resizing. If a
// future iOS drops that flag, the popover is anchored to the center of its
// container view through public API instead.
//
// Scope: share sheets only, and only when nothing anchored them. Any caller
// that sets an anchor (before or after presenting) is untouched.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import "ApolloCommon.h"

static BOOL ApolloPopoverHasAnchor(UIPopoverPresentationController *popover) {
    if (popover.sourceView || popover.barButtonItem) return YES;
    if (@available(iOS 16.0, *)) {
        if (popover.sourceItem) return YES;
    }
    return NO;
}

%hook UIPopoverPresentationController

- (void)presentationTransitionWillBegin {
    // Called once per popover presentation, not per frame. Anchored popovers
    // and anything that isn't a share sheet keep stock behaviour.
    UIViewController *presented = self.presentedViewController;
    if (![presented isKindOfClass:UIActivityViewController.class] || ApolloPopoverHasAnchor(self)) {
        %orig;
        return;
    }

    NSString *presenter = NSStringFromClass(self.presentingViewController.class) ?: @"(nil)";
    SEL centersSel = NSSelectorFromString(@"_setCentersPopoverIfSourceViewNotSet:");
    if ([self respondsToSelector:centersSel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(self, centersSel, YES);
        ApolloLog(@"[ShareSheetAnchor] share sheet from %@ had no popover anchor; using UIKit's centered fallback", presenter);
    } else {
        UIView *container = self.containerView;
        if (container) {
            self.sourceView = container;
            self.sourceRect = CGRectMake(CGRectGetMidX(container.bounds), CGRectGetMidY(container.bounds), 0, 0);
            self.permittedArrowDirections = (UIPopoverArrowDirection)0;
            ApolloLog(@"[ShareSheetAnchor] share sheet from %@ had no popover anchor; anchored to its container center", presenter);
        } else {
            // Nothing to anchor to: UIKit raises as it did before this fix.
            ApolloLog(@"[ShareSheetAnchor] share sheet from %@ has no popover anchor and no container view; leaving it to UIKit", presenter);
        }
    }
    %orig;
}

%end

%ctor {
    %init;
    ApolloLog(@"[ShareSheetAnchor] share sheet popover anchor hook installed");
}
