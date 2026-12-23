// Show Deleted Comments in the comments "..." menu, turned on one thread at a time.
//
// Adds a "Show Deleted Comments" / "Hide Deleted Comments" item to the comments
// view's overflow menu. Row rendering on both the Liquid Glass UIMenu and the
// legacy ActionController sheet is owned entirely by ApolloActionMenu.{h,xm} —
// see that header for the single-owner rationale. This file supplies the
// feature-specific parts: WHICH sheet is "the comments' ... menu" (arming
// below), the title/icon toggling between Show and Hide, and what a tap does.
//
// The item is there only while Settings > Deleted Comments is on, and it is the
// only way to turn recovery on: for THIS post's thread, via a thread override in
// ApolloDeletedCommentsData. There is no "always" mode on purpose: it asked
// Arctic Shift, a free archive run by one person, about every post opened. The
// override dies when the last comments view showing that post is popped or
// dismissed, so the next thread starts with recovery off again.
//
// After a tap the thread is re-fetched through Apollo's own
// pull-to-refresh action so the recovered (or re-hidden) comments appear
// without leaving the screen.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

#import "ApolloActionMenu.h"
#import "ApolloCommon.h"
#import "ApolloState.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloDeletedCommentsData.h"
#import "ApolloDuoRail.h"

static NSString *const kApolloDCMenuShowTitle = @"Show Deleted Comments";
static NSString *const kApolloDCMenuHideTitle = @"Hide Deleted Comments";

// The comments VC currently presenting its "..." menu. Armed in the tap hook
// below; menu construction happens synchronously inside that tap (see
// ApolloActionMenu's per-controller `matches` memoization), but a short grace
// window keeps this robust if UIKit ever defers a runloop turn. The FIRST menu
// built while armed consumes the arm (the ActionController gets tagged with the
// owning VC below), so a different menu opened moments later can never pick
// up the item.
static __weak id sApolloDCMenuArmedVC = nil;
static CFAbsoluteTime sApolloDCMenuArmedAt = 0;

// Tag on the ActionController that IS the comments "..." menu: a weak-objects
// hash table holding the owning CommentsViewController (a plain weak assoc
// isn't possible with objc_setAssociatedObject).
static char kApolloDCMenuOwnerVCKey;

// linkFullName key -> weak set of CommentsViewController instances currently
// showing that post's thread. Main-thread only. When the last live VC for an
// overridden link leaves, the override is cleared.
static NSMutableDictionary<NSString *, NSHashTable *> *sApolloDCOverrideVCsByLink = nil;

// Every live CommentsViewController (weak, self-cleaning). Needed when an
// override is enabled from a nested "Continue this thread" push: the ancestor
// VCs showing the same post must be tracked too, or popping the nested VC
// would clear the override out from under the still-visible ancestor.
static NSHashTable *sApolloDCAllCommentsVCs = nil;

#pragma mark - Helpers

// Resolve and permanently tag the ActionController presenting the armed
// comments menu. Both the ApolloActionMenu `matches` block and any later
// re-ask (e.g. `title`, `perform`) use this same one-shot claim, whichever
// asks first.
static id ApolloDCMenuOwnerForController(id actionController) {
    if (!actionController) return nil;
    NSHashTable *holder = objc_getAssociatedObject(actionController, &kApolloDCMenuOwnerVCKey);
    if (holder) return holder.anyObject;

    id vc = sApolloDCMenuArmedVC;
    if (!vc) return nil;
    if (CFAbsoluteTimeGetCurrent() - sApolloDCMenuArmedAt > 1.5) {
        sApolloDCMenuArmedVC = nil;
        return nil;
    }

    holder = [NSHashTable weakObjectsHashTable];
    [holder addObject:vc];
    objc_setAssociatedObject(actionController, &kApolloDCMenuOwnerVCKey,
                             holder, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    sApolloDCMenuArmedVC = nil;
    return vc;
}

// Post fullName (t3_xxx, lowercased) for a CommentsViewController, from its
// RDKLink ivar. Nil until the first fetch completes (URL-scheme opens), but by
// the time the "..." menu is usable the link is loaded.
static NSString *ApolloDCMenuLinkKeyForVC(id vc) {
    id link = ApolloObjectIvar(vc, "link");
    if (!link) return nil;
    NSString *fullName = nil;
    if ([link respondsToSelector:@selector(fullName)]) {
        fullName = ((NSString *(*)(id, SEL))objc_msgSend)(link, @selector(fullName));
    }
    if (![fullName isKindOfClass:[NSString class]] || fullName.length == 0) {
        if ([link respondsToSelector:@selector(identifier)]) {
            NSString *identifier = ((NSString *(*)(id, SEL))objc_msgSend)(link, @selector(identifier));
            if ([identifier isKindOfClass:[NSString class]] && identifier.length > 0) {
                fullName = [@"t3_" stringByAppendingString:identifier];
            }
        }
    }
    if (![fullName isKindOfClass:[NSString class]] || fullName.length == 0) return nil;
    return [fullName lowercaseString];
}

static void ApolloDCMenuTrackVC(NSString *key, id vc) {
    if (key.length == 0 || !vc) return;
    if (!sApolloDCOverrideVCsByLink) sApolloDCOverrideVCsByLink = [NSMutableDictionary dictionary];
    NSHashTable *table = sApolloDCOverrideVCsByLink[key];
    if (!table) {
        table = [NSHashTable weakObjectsHashTable];
        sApolloDCOverrideVCsByLink[key] = table;
    }
    [table addObject:vc];
}

static void ApolloDCMenuUntrackVCAndMaybeClear(NSString *key, id vc) {
    if (key.length == 0) return;
    NSHashTable *table = sApolloDCOverrideVCsByLink[key];
    if (vc) [table removeObject:vc];
    if (table.allObjects.count == 0) {
        [sApolloDCOverrideVCsByLink removeObjectForKey:key];
        ApolloDeletedCommentsSetThreadOverride(key, NO);
        ApolloLog(@"[DeletedCommentsMenu] Cleared per-thread override for %@ (last thread view left)", key);
    }
}

// Self-heal: an override whose every VC deallocated without a clean pop (e.g.
// a torn-down navigation stack) would linger forever; drop those.
static void ApolloDCMenuSweepDeadOverrides(void) {
    if (sApolloDCOverrideVCsByLink.count == 0) return;
    for (NSString *key in sApolloDCOverrideVCsByLink.allKeys) {
        if ([sApolloDCOverrideVCsByLink[key] allObjects].count == 0) {
            ApolloDCMenuUntrackVCAndMaybeClear(key, nil);
        }
    }
}

// Re-fetch the thread through Apollo's own pull-to-refresh action so the
// recovered (or re-hidden) comments appear in place.
static void ApolloDCMenuRefreshComments(id vc) {
    if (!vc) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        // vc is always a CommentsViewController, which implements this
        // @objc action (-[_TtC6Apollo22CommentsViewController refreshControlActivatedWithSender:]).
        ((void (*)(id, SEL, id))objc_msgSend)(vc, @selector(refreshControlActivatedWithSender:), nil);
        ApolloLog(@"[DeletedCommentsMenu] Triggered comments refresh after toggle");
    });
}

// Once per tap, when the archive doesn't answer: the comments stay as Reddit
// shows them, and without this that looks like Apollo ignored the tap (#1951).
static void ApolloDCMenuPresentArchiveUnavailable(id vc, NSString *linkKey) {
    // Give the context menu's / sheet's dismissal animation a beat before presenting.
    __weak UIViewController *weakHost = (UIViewController *)vc;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *host = weakHost;
        if (![host isKindOfClass:[UIViewController class]] || !host.viewLoaded || !host.view.window) return;
        // Hidden again, or left, while the archive was being asked.
        if (!ApolloDeletedCommentsHasThreadOverride(linkKey)) return;
        if ([host.presentedViewController isKindOfClass:[UIAlertController class]]) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Couldn't Load Deleted Comments"
                                                                       message:ApolloArcticShiftUnavailableMessage
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        UIViewController *presenter = host.presentedViewController ?: host;
        [presenter presentViewController:alert animated:YES completion:nil];
    });
}

static void ApolloDCMenuHandleToggle(id vc, NSString *linkKey, BOOL wasEffective) {
    if (wasEffective) {
        [sApolloDCOverrideVCsByLink removeObjectForKey:linkKey];
        ApolloDeletedCommentsSetThreadOverride(linkKey, NO);
    } else {
        // Never set an override without a live VC to hang it on — it could
        // never be cleared (nothing would ever untrack it).
        if (!vc) {
            ApolloLog(@"[DeletedCommentsMenu] WARN: comments VC gone before toggle; ignoring");
            return;
        }
        ApolloDeletedCommentsSetThreadOverride(linkKey, YES);
        ApolloDCMenuTrackVC(linkKey, vc);
        // Track ancestor/sibling comments views of the SAME post (nested
        // "Continue this thread" pushes) so popping the one that enabled the
        // override doesn't clear it while another is still on the stack.
        for (id other in sApolloDCAllCommentsVCs.allObjects) {
            if (other != vc && [ApolloDCMenuLinkKeyForVC(other) isEqualToString:linkKey]) {
                ApolloDCMenuTrackVC(linkKey, other);
            }
        }
        ApolloLog(@"[DeletedCommentsMenu] Per-thread override ON for %@", linkKey);
        // Before the refresh below, whose own lookup then joins this one.
        __weak id weakVC = vc;
        ApolloDeletedCommentsCheckArchive(linkKey, ^(BOOL unavailable) {
            if (!unavailable) return;
            ApolloLog(@"[DeletedCommentsMenu] Archive didn't answer for %@", linkKey);
            ApolloDCMenuPresentArchiveUnavailable(weakVC, linkKey);
        });
    }
    ApolloDCMenuRefreshComments(vc);
}

void ApolloDeletedCommentsTurnOffOpenThreads(void) {
    NSArray<NSHashTable *> *tracked = sApolloDCOverrideVCsByLink.allValues;
    [sApolloDCOverrideVCsByLink removeAllObjects];
    ApolloDeletedCommentsClearThreadOverrides();
    // A thread open in another tab would otherwise keep the recovered text,
    // with nothing left to say it came from the archive.
    for (NSHashTable *vcs in tracked) {
        for (id vc in vcs.allObjects) ApolloDCMenuRefreshComments(vc);
    }
}

#pragma mark - Resolving whether/how the row applies

// Resolves the owning comments VC, its per-thread link key, and whether
// deleted-comment recovery is CURRENTLY effective for it. Returns NO when the
// setting is off, when this isn't the comments "..." menu, or when there's no
// post to key a per-thread override on. Called fresh from `matches`, `title`,
// and `perform` — never memoized beyond ApolloActionMenu's own
// once-per-controller `matches` call, so a change in the setting or the thread's
// state between build and tap is always picked up.
static BOOL ApolloDCMenuResolveState(id actionController, id *outVC,
                                     NSString **outLinkKey, BOOL *outEffective) {
    if (!sPassiveDeletedComments) return NO;
    id vc = ApolloDCMenuOwnerForController(actionController);
    if (!vc) return NO;
    NSString *linkKey = ApolloDCMenuLinkKeyForVC(vc);
    if (linkKey.length == 0) return NO;
    if (outVC) *outVC = vc;
    if (outLinkKey) *outLinkKey = linkKey;
    if (outEffective) *outEffective = ApolloDeletedCommentsHasThreadOverride(linkKey);
    return YES;
}

#pragma mark - CommentsViewController lifecycle

%hook _TtC6Apollo22CommentsViewController

- (void)moreOptionsBarButtonItemTappedWithSender:(id)sender {
    sApolloDCMenuArmedVC = self;
    sApolloDCMenuArmedAt = CFAbsoluteTimeGetCurrent();
    %orig;
    // The arm is consumed by the first menu build (see ApolloDCMenuOwnerForController);
    // the timestamp grace window expires it if no menu was built at all.
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (!sApolloDCAllCommentsVCs) sApolloDCAllCommentsVCs = [NSHashTable weakObjectsHashTable];
    [sApolloDCAllCommentsVCs addObject:self];
    ApolloDCMenuSweepDeadOverrides();
    NSString *linkKey = ApolloDCMenuLinkKeyForVC(self);
    if (linkKey.length > 0 && ApolloDeletedCommentsHasThreadOverride(linkKey)) {
        // Nested "Continue this thread" pushes of the same post keep the
        // override alive until the whole thread is left.
        ApolloDCMenuTrackVC(linkKey, self);
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    // Only a pop/dismissal means the user left the thread; presentations
    // (media viewer, share sheet) and pushes deeper must not clear anything.
    // DidDisappear, not Will: a cancelled swipe back never gets here.
    UIViewController *vc = (UIViewController *)self;
    BOOL dismissed = [vc isBeingDismissed] || [vc.navigationController isBeingDismissed];
    if (!dismissed && ![vc isMovingFromParentViewController]) return;
    NSString *linkKey = ApolloDCMenuLinkKeyForVC(self);
    if (linkKey.length == 0 || !ApolloDeletedCommentsHasThreadOverride(linkKey)) return;
    if (animated || !ApolloDuoDeviceDetected()) {
        ApolloDCMenuUntrackVCAndMaybeClear(linkKey, vc);
        return;
    }
    // Folding or unfolding an iPhone Duo also removes the thread from its
    // navigation stack, then puts it in the other layout's, never animated: look
    // again once that has settled, and keep the override if the thread is open.
    __weak UIViewController *weakVC = vc;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *later = weakVC;
        if (later.viewIfLoaded.window || (!dismissed && later.parentViewController)) return;
        if (!ApolloDeletedCommentsHasThreadOverride(linkKey)) return;
        ApolloDCMenuUntrackVCAndMaybeClear(linkKey, later);
    });
}

%end

#pragma mark - Row icon

// Contributed vector icons (issue #962) drawn to sit with Apollo's own
// `option-*` comment icons rather than the SF Symbol eye/eye.slash pair they
// replace. The PDFs were drawn at the option-* assets' own ~24pt weight, and
// ApolloActionMenuIconBoxSide is that same box (ApolloNativeActionMenuSizedIcon
// fits Apollo's rows into it), so rendering to it shows the art at the size it
// was drawn for next to same-weight neighbours in the Liquid Glass menu; the
// legacy sheet aspect-fits it into the donor cell's icon frame either way.
// Falls back to the original SF Symbols (through the same box, so the weight
// still matches) when the tweak's resources aren't staged in this install
// layout.
static UIImage *ApolloDCMenuIcon(BOOL effective) {
    NSString *name = effective ? @"option-hide-deleted-comments" : @"option-show-deleted-comments";
    CGSize box = CGSizeMake(ApolloActionMenuIconBoxSide, ApolloActionMenuIconBoxSide);
    UIImage *icon = ApolloBundledPDFTemplateImage(name, box);
    if (icon) return icon;
    NSString *symbolName = effective ? @"eye.slash" : @"eye";
    return ApolloActionMenuSymbolIcon(symbolName) ?: [UIImage systemImageNamed:symbolName];
}

#pragma mark - Registration

%ctor {
    %init;

    ApolloActionMenuSpec *spec = [ApolloActionMenuSpec new];
    spec.identifier = @"DeletedComments";
    spec.placement = ApolloActionMenuPlacementAppend;
    spec.inlineSection = NO;
    spec.legacyDismissesSheet = YES;

    spec.matches = ^BOOL(id actionController, NSString *menuTitle) {
        (void)menuTitle;
        return ApolloDCMenuResolveState(actionController, NULL, NULL, NULL);
    };
    spec.title = ^NSString *(id actionController, UITableViewCell *donor) {
        (void)donor;
        BOOL effective = NO;
        if (!ApolloDCMenuResolveState(actionController, NULL, NULL, &effective)) return nil;
        return effective ? kApolloDCMenuHideTitle : kApolloDCMenuShowTitle;
    };
    spec.image = ^UIImage *(id actionController, UITableViewCell *donor) {
        (void)donor;
        BOOL effective = NO;
        if (!ApolloDCMenuResolveState(actionController, NULL, NULL, &effective)) return nil;
        return ApolloDCMenuIcon(effective);
    };
    spec.perform = ^(id actionController) {
        id vc = nil;
        NSString *linkKey = nil;
        BOOL effective = NO;
        if (!ApolloDCMenuResolveState(actionController, &vc, &linkKey, &effective)) return;
        ApolloDCMenuHandleToggle(vc, linkKey, effective);
    };

    ApolloActionMenuRegister(spec);
    ApolloLog(@"[DeletedCommentsMenu] Deleted-comments menu spec registered");
}
