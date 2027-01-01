// ApolloYouTubeFullscreen.xm
//
// The fullscreen YouTube player (WebKit's: a window of its own with an
// AVPlayerViewController in it). Two things:
//
// 1. No flash of the app while the player opens.
//    Apollo covers the app with a black "Loading..." screen
//    (YouTubeLoadingView) and takes it away 400 ms after WebKit's window
//    appears (FUN_1007315b0 -> FUN_100731958, a fixed delay). The player fades
//    its own black background in over that window, and the fade starts late and
//    runs past the 400 ms (measured: 200 to 450 ms on iOS 27.2, later on a busy
//    phone), so the feed showed through the half-black player for a few frames.
//    The loading screen now stays until the player has finished presenting.
//
// 2. "Open in YouTube" in the player's own "..." menu.
//    Apollo has the option already, but only in a sheet behind a press and hold
//    (FUN_100731e78). AVKit's iPhone controls build that menu from
//    transportBarCustomMenuItems (public on tvOS only, hence the
//    respondsToSelector: checks): with an item set, the Playback Speed button
//    becomes "..." with our item on top of it.

#import "ApolloYouTubeFullscreen.h"

#import <WebKit/WebKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloYouTubeInPost.h"

#pragma mark - Shared by both YouTube players

AVPlayerViewController *ApolloYouTubeFullscreenPlayer(UIWindow *window) {
    if (![window isKindOfClass:UIWindow.class]) return nil;
    for (UIViewController *child in window.rootViewController.childViewControllers) {
        if ([child isKindOfClass:AVPlayerViewController.class]) return (AVPlayerViewController *)child;
    }
    return nil;
}

void ApolloYouTubeFullscreenAddOpenInYouTube(AVPlayerViewController *player, void (^handler)(void)) {
    SEL setter = NSSelectorFromString(@"setTransportBarCustomMenuItems:");
    if (!player || !handler) return;
    if (![player respondsToSelector:setter]) {
        ApolloLog(@"[YTFullscreen] this iOS has no custom items in the player's menu; Open in YouTube left out");
        return;
    }
    UIAction *open = [UIAction actionWithTitle:@"Open in YouTube"
                                         image:[UIImage systemImageNamed:@"play.rectangle.fill"]
                                    identifier:nil
                                       handler:^(__unused UIAction *action) { handler(); }];
    ((void (*)(id, SEL, NSArray *))objc_msgSend)(player, setter, @[open]);
}

// The same link Apollo's own "Open in YouTube" builds (FUN_1006731bc).
static NSString *ApolloYTShortLink(NSString *videoID, double seconds) {
    NSString *link = [@"youtu.be/" stringByAppendingString:videoID];
    return isfinite(seconds) && seconds >= 1 ? [link stringByAppendingFormat:@"?t=%ld", (long)seconds] : link;
}

BOOL ApolloYouTubeOpenVideoInYouTubeApp(NSString *videoID, double seconds) {
    if (videoID.length == 0) return NO;
    NSURL *app = [NSURL URLWithString:[@"vnd.youtube://" stringByAppendingString:ApolloYTShortLink(videoID, seconds)]];
    if (!app || ![UIApplication.sharedApplication canOpenURL:app]) return NO;
    ApolloLog(@"[YTFullscreen] opening the video in the YouTube app");
    [UIApplication.sharedApplication openURL:app options:@{} completionHandler:nil];
    return YES;
}

void ApolloYouTubeOpenVideoInYouTube(NSString *videoID, double seconds) {
    if (videoID.length == 0 || ApolloYouTubeOpenVideoInYouTubeApp(videoID, seconds)) return;
    ApolloLog(@"[YTFullscreen] opening the video in the browser (YouTube app not installed)");
    NSURL *site = [NSURL URLWithString:[@"https://" stringByAppendingString:ApolloYTShortLink(videoID, seconds)]];
    [UIApplication.sharedApplication openURL:site options:@{} completionHandler:nil];
}

#pragma mark - Classic player

// When Apollo first asked for the loading screen's removal (0: it hasn't).
static CFTimeInterval sLoadingScreenHeldSince;

// How long the loading screen may outstay Apollo's own removal. The player is
// settled well before this; it only bounds a presentation that never finishes.
static const CFTimeInterval kLoadingScreenHoldLimit = 2.0;
static const NSTimeInterval kLoadingScreenRecheck = 0.05;

// WebKit shows its window first and adds the player to it afterwards, so the
// player is looked up when it matters rather than kept from the notification.
static AVPlayerViewController *ApolloYTVisibleFullscreenPlayer(UIWindow **outWindow) {
    for (UIWindow *window in ApolloAllWindows()) {
        if (window.hidden) continue;
        AVPlayerViewController *player = ApolloYouTubeFullscreenPlayer(window);
        if (!player) continue;
        if (outWindow) *outWindow = window;
        return player;
    }
    return nil;
}

// YES while the player is still fading in over the app.
static BOOL ApolloYTClassicPlayerIsStillOpening(void) {
    UIWindow *window = nil;
    if (!ApolloYTVisibleFullscreenPlayer(&window)) return NO;
    UIViewController *presented = window.rootViewController.presentedViewController;
    return !presented || presented.isBeingPresented;
}

// Pauses first: with PiP When Leaving App on, a playing fullscreen video would
// otherwise go on playing in PiP over the YouTube app.
static void ApolloYTClassicOpenInYouTube(id controller) {
    NSString *videoID = ApolloReadSwiftStringIvar(controller, "videoID");
    WKWebView *webView = ApolloReadObjectIvar(controller, "webView");
    if (videoID.length == 0) return;
    if (![webView isKindOfClass:WKWebView.class]) {
        ApolloYouTubeOpenVideoInYouTube(videoID, 0);
        return;
    }
    [webView evaluateJavaScript:@"(function () { try { var t = player.getCurrentTime(); player.pauseVideo(); return t; } catch (e) { return 0; } })();"
              completionHandler:^(id result, __unused NSError *error) {
        ApolloYouTubeOpenVideoInYouTube(videoID, [result isKindOfClass:NSNumber.class] ? [result doubleValue] : 0);
    }];
}

// Adds the menu item once the player is in its window (a few turns after the
// window shows).
static void ApolloYTClassicAddMenuItem(__weak id weakController, __weak UIWindow *weakWindow, NSUInteger attempts) {
    id controller = weakController;
    UIWindow *window = weakWindow;
    if (!controller || !window || window.hidden || !ApolloReadObjectIvar(controller, "webView")) return;
    AVPlayerViewController *player = ApolloYouTubeFullscreenPlayer(window);
    if (player) {
        ApolloYouTubeFullscreenAddOpenInYouTube(player, ^{ ApolloYTClassicOpenInYouTube(weakController); });
        return;
    }
    if (attempts == 0) return; // a keyboard or an alert, not the player's window
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloYTClassicAddMenuItem(weakController, weakWindow, attempts - 1);
    });
}

%hook _TtC6Apollo23YouTubePlayerController

- (void)windowBecameVisibleNotificationWithNotification:(NSNotification *)notification {
    // Every window in the app comes through here; only one that shows while a
    // YouTube video is loading or playing can be its player.
    if (ApolloReadObjectIvar(self, "webView")) {
        %orig;
        ApolloYTClassicAddMenuItem(self, notification.object, 20);
        return;
    }
    // Not Apollo's player but the one of a video in a post. Apollo would put its
    // scrubbing and press-and-hold gestures on any fullscreen video window, and
    // they act on a web view it doesn't have here (FUN_100733b58 unwraps it).
    if (ApolloYouTubePostPlayer.current) return;
    %orig;
}

%end

%hook _TtC6Apollo18YouTubeLoadingView

- (void)removeFromSuperview {
    UIView *view = (UIView *)self;
    CFTimeInterval now = CACurrentMediaTime();
    BOOL opening = view.superview && ApolloYTClassicPlayerIsStillOpening();
    if (opening && sLoadingScreenHeldSince == 0) sLoadingScreenHeldSince = now;
    if (!opening || now - sLoadingScreenHeldSince > kLoadingScreenHoldLimit) {
        if (sLoadingScreenHeldSince > 0) {
            ApolloLog(@"[YTFullscreen] loading screen kept %.0f ms longer, until the player covered the app",
                      (now - sLoadingScreenHeldSince) * 1000);
        }
        sLoadingScreenHeldSince = 0;
        %orig;
        return;
    }
    // Its superview keeps it alive: Apollo may drop its own reference.
    __weak UIView *weakSelf = view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kLoadingScreenRecheck * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf removeFromSuperview];
    });
}

%end

%ctor {
    if (!ApolloClassYouTubePlayerController || !objc_getClass("_TtC6Apollo18YouTubeLoadingView")) {
        ApolloLog(@"[YTFullscreen] YouTube classes missing; hook NOT installed");
        return;
    }
    %init;
    ApolloLog(@"[YTFullscreen] hook installed (loading screen waits for the player; Open in YouTube in its menu)");
}
