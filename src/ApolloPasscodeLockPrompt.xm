// Touch ID & Passcode lock: cover the app switcher snapshot, and start the
// relaunch prompt once the scene is active.
//
// Snapshot (#1522): when the scene goes to the background Apollo adds its
// Padlock blur to the window (sub_1001003dc, from sceneDidEnterBackground:) but
// never sizes it there. Only the locking path of sceneWillEnterForeground: gives
// it a frame. So after the lock is turned on in Settings, the first trip to the
// background adds a 0x0 blur, the system snapshot shows the feed in full, and
// reopening the app shows that snapshot before the lock covers it. A window that
// changed size while unlocked (rotation, iPad resizing, folding a Duo) leaves the
// same blur with a stale frame. After Apollo adds it, size it to the window.
//
// With the lock on, Apollo's sceneWillEnterForeground: blurs the window and
// asks for Touch ID right away (Padlock, sub_1000ffea4 in 1.15.11). The scene
// is still inactive then, and if the app was left in landscape it's still in
// the portrait orientation of the Home Screen. The system places its Touch ID
// hint for that orientation, so on a landscape device it points at the bottom
// right instead of at the side button.
//
// The blur still goes up right away. Only the Touch ID request made during
// sceneWillEnterForeground: waits for UISceneDidActivateNotification, when the
// scene is back in its real orientation. Other requests (the "Tap above to
// unlock" button, the Settings toggle) run as normal.

#import <UIKit/UIKit.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <objc/runtime.h>
#import "ApolloCommon.h"

// Set only while Apollo's sceneWillEnterForeground: runs, so other Touch ID
// requests pass straight through.
static __weak UIScene *sForegroundingScene = nil;

// The one held request. Apollo asks again on every foreground, so a newer
// request replaces one whose scene never became active.
static LAContext *sPendingContext = nil;
static LAPolicy sPendingPolicy = LAPolicyDeviceOwnerAuthentication;
static NSString *sPendingReason = nil;
static void (^sPendingReply)(BOOL, NSError *) = nil;
static id sPendingObserver = nil;

// Size Apollo's Padlock blur to its window, so the snapshot taken after
// sceneDidEnterBackground: shows the blur over the whole screen.
static void ApolloPasscodeLockFitSnapshotBlur(UIScene *scene) {
    static Class padlockBlurClass;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ padlockBlurClass = objc_getClass("_TtC6Apollo15PadlockBlurView"); });
    if (!padlockBlurClass || ![scene isKindOfClass:[UIWindowScene class]]) return;

    for (UIWindow *window in ((UIWindowScene *)scene).windows) {
        for (UIView *subview in window.subviews) {
            if (![subview isKindOfClass:padlockBlurClass]) continue;
            CGRect before = subview.frame;
            subview.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            subview.frame = window.bounds;
            if (!CGRectEqualToRect(before, window.bounds)) {
                ApolloLog(@"[PasscodePrompt] sized the lock blur for the background snapshot: %@ -> %@",
                          NSStringFromCGRect(before), NSStringFromCGRect(window.bounds));
            }
        }
    }
}

static void ApolloPasscodePromptClearPending(void) {
    if (sPendingObserver) [[NSNotificationCenter defaultCenter] removeObserver:sPendingObserver];
    sPendingObserver = nil;
    sPendingContext = nil;
    sPendingReason = nil;
    sPendingReply = nil;
}

static void ApolloPasscodePromptRunPending(NSString *why) {
    LAContext *context = sPendingContext;
    LAPolicy policy = sPendingPolicy;
    NSString *reason = sPendingReason;
    void (^reply)(BOOL, NSError *) = sPendingReply;
    ApolloPasscodePromptClearPending();
    if (!context || !reply) return;
    ApolloLog(@"[PasscodePrompt] running held lock prompt (%@)", why);
    [context evaluatePolicy:policy localizedReason:reason reply:reply];
}

%group ApolloPasscodeLockPromptHooks

%hook LAContext

- (void)evaluatePolicy:(LAPolicy)policy localizedReason:(NSString *)localizedReason reply:(void (^)(BOOL, NSError *))reply {
    UIScene *scene = sForegroundingScene;
    if (!scene || !reply || ![NSThread isMainThread] ||
        scene.activationState == UISceneActivationStateForegroundActive) {
        %orig;
        return;
    }

    if (sPendingReply) ApolloLog(@"[PasscodePrompt] replacing a held lock prompt whose scene never activated");
    ApolloPasscodePromptClearPending();
    sPendingContext = self;
    sPendingPolicy = policy;
    sPendingReason = [localizedReason copy];
    sPendingReply = [reply copy];

    __weak UIScene *weakScene = scene;
    sPendingObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:UISceneDidActivateNotification object:scene queue:NSOperationQueue.mainQueue
                usingBlock:^(__unused NSNotification *note) {
        // Wait one more main-queue turn so the rotation finishes before the
        // system places the hint.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!weakScene) {
                ApolloPasscodePromptClearPending();
                return;
            }
            ApolloPasscodePromptRunPending(@"scene activated");
        });
    }];
    ApolloLog(@"[PasscodePrompt] holding lock prompt until the scene activates (state=%ld)",
              (long)scene.activationState);
}

%end

%hook ApolloSceneDelegate

- (void)sceneWillEnterForeground:(UIScene *)scene {
    UIScene *previous = sForegroundingScene;
    sForegroundingScene = scene;
    %orig;
    sForegroundingScene = previous;
}

%end

%end

%group ApolloPasscodeLockSnapshotHooks

%hook ApolloSceneDelegate

// Apollo adds the blur inside %orig (only while the lock is on), and the
// system takes the snapshot after this returns.
- (void)sceneDidEnterBackground:(UIScene *)scene {
    %orig;
    ApolloPasscodeLockFitSnapshotBlur(scene);
}

%end

%end

%ctor {
    Class sceneDelegateClass = objc_getClass("_TtC6Apollo13SceneDelegate");
    if (class_getInstanceMethod(sceneDelegateClass, @selector(sceneWillEnterForeground:))) {
        %init(ApolloPasscodeLockPromptHooks, ApolloSceneDelegate = sceneDelegateClass);
        ApolloLog(@"[PasscodePrompt] lock prompt deferral hook installed");
    } else {
        ApolloLog(@"[PasscodePrompt] SceneDelegate changed shape; prompt deferral hook NOT installed");
    }
    if (class_getInstanceMethod(sceneDelegateClass, @selector(sceneDidEnterBackground:)) &&
        objc_getClass("_TtC6Apollo15PadlockBlurView")) {
        %init(ApolloPasscodeLockSnapshotHooks, ApolloSceneDelegate = sceneDelegateClass);
        ApolloLog(@"[PasscodePrompt] snapshot blur sizing hook installed");
    } else {
        ApolloLog(@"[PasscodePrompt] SceneDelegate or PadlockBlurView changed shape; snapshot blur hook NOT installed");
    }
}
