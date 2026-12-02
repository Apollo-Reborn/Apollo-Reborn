#import "ApolloSuspensionBanner.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "ApolloAccountSuspension.h"
#import "ApolloAccountCredentials.h"
#import "ApolloCommon.h"
#import "ApolloProfileEditorWebViewController.h" // ApolloRedditWebPageOpenOnNavigationController
#import "ApolloState.h" // sSuspensionBannerEnabled
#import "ApolloThemeRuntime.h"
#import "ApolloWebJSON.h" // ApolloWebJSONOptionalReadBackoff
#import "UserDefaultConstants.h" // UDKeyAccountSuspensions

// The red of the bar on Reddit's website. Fixed rather than themed: it marks an
// account problem, and white text keeps a 6:1 contrast on it in light and dark.
static UIColor *ApolloSuspensionBannerRed(void) {
    return [UIColor colorWithRed:0.69 green:0.165 blue:0.12 alpha:1.0];
}

// How often the banner may go up is ApolloSuspensionBannerIsDue's call
// (ApolloAccountSuspension.h): once per account a day, or a week when the
// suspension is permanent, with Reddit's answer about the account changing
// starting that over. That holds for an unprompted banner (launch, a return to
// the app, an account switch) and for one that names a limit Reddit has just
// put on the account; a limit that starts in between gets the ordinary
// rate-limit notice. When it last went up is stored, so a fresh
// launch doesn't start the count again. The banner's ••• button holds it back
// for a week or stops it for that suspension, and the Suspension Banner switch
// (Accounts & API Keys) turns it off for every account.
// The banner goes over the app's root screen, under anything presented over it (the
// What's New sheet at launch, the account switcher, a composer, an alert) and
// under the Touch ID & Passcode lock. A request made while the screen is
// covered waits for it to clear, checking this often, for at most this many
// checks (five minutes), then gives up.
static const NSTimeInterval kApolloSuspensionBannerCoveredCheckInterval = 0.75;
static const NSUInteger kApolloSuspensionBannerCoveredChecks = 400;

// The ••• at the banner's trailing edge. A tap opens its menu (UIButton's own,
// showsMenuAsPrimaryAction); the banner needs to know while it is open so it
// doesn't leave from under it.
@interface ApolloSuspensionBannerMenuButton : UIButton
@property (nonatomic, copy) void (^menuOpenChanged)(BOOL open);
@end

@implementation ApolloSuspensionBannerMenuButton

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
    willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration
                           animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willDisplayMenuForConfiguration:configuration animator:animator];
    if (self.menuOpenChanged) self.menuOpenChanged(YES);
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
        willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                       animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willEndForConfiguration:configuration animator:animator];
    if (self.menuOpenChanged) self.menuOpenChanged(NO);
}

@end

@interface ApolloSuspensionBannerView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, copy) NSString *account;            // lowercased username it was shown for
@property (nonatomic, copy) dispatch_block_t tapHandler;
@property (nonatomic, copy) dispatch_block_t dismissHandler;
@property (nonatomic, weak) UIButton *menuButton;
// Its reminder menu is open: it stays until that closes.
@property (nonatomic, assign) BOOL menuOpen;
// On its way out: nothing brings it back or takes it down twice.
@property (nonatomic, assign) BOOL leaving;
// Each scheduled leave carries the count it was scheduled at; a later one, or
// the menu opening, makes it a no-op.
@property (nonatomic, assign) NSUInteger leaveGeneration;
@end

@implementation ApolloSuspensionBannerView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(apollo_swipedUp:)];
        swipe.direction = UISwipeGestureRecognizerDirectionUp;
        swipe.delegate = self;
        [self addGestureRecognizer:swipe];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(apollo_tapped:)];
        tap.delegate = self;
        [self addGestureRecognizer:tap];
    }
    return self;
}

// A touch on the ••• button is the button's: it must not also open Reddit's
// notice or flick the banner away.
- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    UIButton *button = self.menuButton;
    return !(button && [touch.view isDescendantOfView:button]);
}

- (void)apollo_swipedUp:(__unused UISwipeGestureRecognizer *)recognizer {
    if (self.dismissHandler) self.dismissHandler();
}

- (void)apollo_tapped:(__unused UITapGestureRecognizer *)recognizer {
    if (self.tapHandler) self.tapHandler();
}

// VoiceOver's double tap.
- (BOOL)accessibilityActivate {
    if (!self.tapHandler) return NO;
    self.tapHandler();
    return YES;
}

@end

// Main thread only, like everything below.
static __weak ApolloSuspensionBannerView *sApolloSuspensionBanner = nil;
// Lowercased username -> when the limit its banner last named resets (epoch
// seconds), so that limit is announced once. In memory: a limit lasts ten
// minutes at most. When a banner last went up is stored
// (ApolloAccountSuspensionBannerLastShown).
static NSMutableDictionary<NSString *, NSNumber *> *sApolloSuspensionBannerAnnouncedLimitEnd = nil;

static UIWindow *ApolloSuspensionBannerWindow(void) {
    UIWindow *keyWindow = ApolloKeyWindow();
    if (keyWindow && !keyWindow.isHidden) return keyWindow;
    for (UIWindow *window in ApolloAllWindows()) {
        if (!window.isHidden && window.windowScene.activationState == UISceneActivationStateForegroundActive) return window;
    }
    return nil;
}

static void ApolloSuspensionBannerDismiss(ApolloSuspensionBannerView *banner, BOOL animated) {
    if (!banner || banner.superview == nil) return;
    if (sApolloSuspensionBanner == banner) sApolloSuspensionBanner = nil;
    if (banner.leaving && animated) return;
    banner.leaving = YES;
    banner.leaveGeneration++;
    banner.tapHandler = nil;
    banner.dismissHandler = nil;
    // Its menu goes with it, rather than being left open over nothing.
    [banner.menuButton.contextMenuInteraction dismissMenu];
    if (!animated) {
        [banner removeFromSuperview];
        return;
    }
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    CGFloat lift = CGRectGetMaxY(banner.frame) + 12.0;
    [UIView animateWithDuration:reduceMotion ? 0.15 : 0.25
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        if (reduceMotion) banner.alpha = 0.0;
        else banner.transform = CGAffineTransformMakeTranslation(0.0, -lift);
    } completion:^(__unused BOOL finished) {
        [banner removeFromSuperview];
    }];
}

static NSString *ApolloSuspensionBannerActiveAccount(void);

// Reddit's notice about a suspension ("Your account has been permanently
// banned", from u/reddit) is an announcement in its website's notifications
// (www.reddit.com/notifications/a/ann_...), which is where the website's own
// red bar sends people ("Visit inbox"). It isn't a private message:
// message/inbox and message/messages don't list it, so Apollo's Inbox never
// shows it. A tap opens that page in Apollo, signed in
// as the account, on the stack of the tab that's showing.
static NSString *const kApolloSuspensionNoticeURLString = @"https://www.reddit.com/notifications";

static void ApolloSuspensionBannerOpenNotice(UIWindow *window, NSString *account) {
    // An account switch takes the old account's banner down a beat later; a
    // tap in between would open the page signed in as the new account.
    if (![ApolloSuspensionBannerActiveAccount() isEqualToString:account]) {
        ApolloLog(@"[Suspension] banner tapped after its account stopped being the active one; nothing opened");
        return;
    }
    UIViewController *tabs = ApolloMainTabBarControllerForScene(window.windowScene);
    // Something is presented over the tabs (a composer, Settings): a page
    // pushed underneath would only be found after it closes.
    if (tabs.presentedViewController) {
        ApolloLog(@"[Suspension] banner tapped under a presented screen; nothing opened");
        return;
    }
    UINavigationController *navigation = [tabs isKindOfClass:[UITabBarController class]]
        ? ApolloNavigationControllerForTabChild(((UITabBarController *)tabs).selectedViewController) : nil;
    BOOL inApollo = ApolloRedditWebPageOpenOnNavigationController(navigation, [NSURL URLWithString:kApolloSuspensionNoticeURLString]);
    ApolloLog(@"[Suspension] banner tapped; Reddit's notifications %@", inApollo ? @"opened in Apollo" : @"handed to the system");
}

// Takes the banner away `after` seconds from now, unless its menu is open then
// or something scheduled a later leave.
static void ApolloSuspensionBannerLeaveAfter(ApolloSuspensionBannerView *banner, NSTimeInterval after) {
    if (!banner || banner.leaving) return;
    NSUInteger generation = ++banner.leaveGeneration;
    __weak ApolloSuspensionBannerView *weakBanner = banner;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloSuspensionBannerView *strongBanner = weakBanner;
        if (!strongBanner || strongBanner.leaveGeneration != generation || strongBanner.menuOpen) return;
        ApolloSuspensionBannerDismiss(strongBanner, YES);
    });
}

// Whether a week from now the account will still be suspended, so "Remind Me
// in a Week" has something to remind of.
static BOOL ApolloSuspensionBannerOutlastsSnooze(NSString *account) {
    if (ApolloAccountSuspensionIsPermanent(account)) return YES;
    NSDate *end = ApolloAccountSuspensionEnd(account);
    return end && [end timeIntervalSinceNow] > ApolloSuspensionBannerSnoozeLength;
}

// What the ••• button and VoiceOver's actions offer, as title, SF Symbol and
// what to do. Both choices are about this account's suspension only.
static NSArray<NSArray *> *ApolloSuspensionBannerReminderChoices(NSString *account, ApolloSuspensionBannerView *banner) {
    __weak ApolloSuspensionBannerView *weakBanner = banner;
    NSMutableArray<NSArray *> *choices = [NSMutableArray array];
    if (ApolloSuspensionBannerOutlastsSnooze(account)) {
        [choices addObject:@[ @"Remind Me in a Week", @"clock", ^{
            ApolloAccountSuspensionBannerSnooze(account);
            ApolloLog(@"[Suspension] banner for u/%@ held back for a week", account);
            ApolloSuspensionBannerDismiss(weakBanner, YES);
        } ]];
    }
    [choices addObject:@[ @"Don't Remind Me Again", @"bell.slash", ^{
        ApolloAccountSuspensionBannerSilence(account);
        ApolloLog(@"[Suspension] banner for u/%@ turned off for this suspension", account);
        ApolloSuspensionBannerDismiss(weakBanner, YES);
    } ]];
    return choices;
}

static void ApolloSuspensionBannerPresent(NSString *account, NSString *title, NSString *detail, UIWindow *window) {
    ApolloSuspensionBannerDismiss(sApolloSuspensionBanner, NO);

    ApolloSuspensionBannerView *banner = [[ApolloSuspensionBannerView alloc] initWithFrame:CGRectZero];
    banner.account = account;
    banner.translatesAutoresizingMaskIntoConstraints = NO;
    banner.backgroundColor = ApolloSuspensionBannerRed();
    banner.layer.cornerRadius = 14.0;
    banner.layer.cornerCurve = kCACornerCurveContinuous;
    banner.layer.shadowColor = UIColor.blackColor.CGColor;
    banner.layer.shadowOpacity = 0.22;
    banner.layer.shadowRadius = 10.0;
    banner.layer.shadowOffset = CGSizeMake(0.0, 4.0);
    banner.isAccessibilityElement = YES;
    banner.accessibilityTraits = UIAccessibilityTraitButton;
    banner.accessibilityLabel = detail.length > 0 ? [NSString stringWithFormat:@"%@. %@", title, detail] : title;
    banner.accessibilityHint = @"Opens Reddit's notice";
    // In the root view controller's view rather than in the window itself:
    // the ••• button's menu is presented from the nearest view controller
    // above the button, and a view that sits straight in the window has none
    // (UIKit then logs "Failed to find a presenting view controller" and
    // nothing opens). It is the same place on screen, and still under
    // whatever gets presented.
    UIView *host = window.rootViewController.viewIfLoaded;
    if (host.window != window) host = window;
    [host addSubview:banner];
    sApolloSuspensionBanner = banner;

    UIImageSymbolConfiguration *glyphConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:18.0 weight:UIImageSymbolWeightSemibold];
    UIImageView *glyph = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"exclamationmark.octagon.fill" withConfiguration:glyphConfiguration]];
    glyph.tintColor = UIColor.whiteColor;
    glyph.contentMode = UIViewContentModeScaleAspectFit;
    [glyph setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [glyph setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = title;
    titleLabel.font = ApolloThemeRuntimeFont([UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold]);
    titleLabel.textColor = UIColor.whiteColor;
    titleLabel.numberOfLines = 1;
    titleLabel.adjustsFontSizeToFitWidth = YES;
    titleLabel.minimumScaleFactor = 0.8;
    titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;

    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[ titleLabel ]];
    text.axis = UILayoutConstraintAxisVertical;
    text.alignment = UIStackViewAlignmentLeading;
    text.spacing = 2.0;
    if (detail.length > 0) {
        UILabel *detailLabel = [[UILabel alloc] init];
        detailLabel.text = detail;
        detailLabel.font = ApolloThemeRuntimeFont([UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular]);
        detailLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
        detailLabel.numberOfLines = 2;
        [text addArrangedSubview:detailLabel];
    }

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ glyph, text ]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12.0;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.userInteractionEnabled = NO;
    [banner addSubview:row];

    // Fewer reminders, from the banner itself: seeing it again is what
    // prompts the wish, and Settings is a long way from here.
    NSArray<NSArray *> *choices = ApolloSuspensionBannerReminderChoices(account, banner);
    ApolloSuspensionBannerMenuButton *menuButton = [ApolloSuspensionBannerMenuButton buttonWithType:UIButtonTypeSystem];
    menuButton.translatesAutoresizingMaskIntoConstraints = NO;
    [menuButton setImage:[UIImage systemImageNamed:@"ellipsis.circle" withConfiguration:glyphConfiguration] forState:UIControlStateNormal];
    menuButton.tintColor = UIColor.whiteColor;
    menuButton.accessibilityLabel = @"Reminders";
    NSMutableArray<UIMenuElement *> *menuItems = [NSMutableArray array];
    NSMutableArray<UIAccessibilityCustomAction *> *accessibilityActions = [NSMutableArray array];
    for (NSArray *choice in choices) {
        NSString *choiceTitle = choice[0];
        dispatch_block_t choose = choice[2];
        [menuItems addObject:[UIAction actionWithTitle:choiceTitle
                                                 image:[UIImage systemImageNamed:choice[1]]
                                            identifier:nil
                                               handler:^(__unused UIAction *action) { choose(); }]];
        // The banner is one VoiceOver element, so the button inside it isn't
        // reachable there: the same choices as its actions.
        [accessibilityActions addObject:[[UIAccessibilityCustomAction alloc] initWithName:choiceTitle
                                                                            actionHandler:^BOOL(__unused UIAccessibilityCustomAction *action) {
            choose();
            return YES;
        }]];
    }
    // No account name in the title: the banner right beside it names the
    // account, and a long one wrapped the title mid-name.
    menuButton.menu = [UIMenu menuWithTitle:@"Suspension Reminders" children:menuItems];
    menuButton.showsMenuAsPrimaryAction = YES;
    banner.accessibilityCustomActions = accessibilityActions;
    [banner addSubview:menuButton];
    banner.menuButton = menuButton;

    UILayoutGuide *safe = window.safeAreaLayoutGuide;
    // As wide as the screen allows up to a comfortable reading width, centered
    // in the safe area (clear of the Duo's side rail and the notch in landscape).
    NSLayoutConstraint *fill = [banner.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-20.0];
    fill.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:banner.topAnchor constant:11.0],
        [row.bottomAnchor constraintEqualToAnchor:banner.bottomAnchor constant:-11.0],
        [row.leadingAnchor constraintEqualToAnchor:banner.leadingAnchor constant:14.0],
        [row.trailingAnchor constraintEqualToAnchor:menuButton.leadingAnchor constant:-4.0],
        // A full-height, 44-point-wide target at the trailing edge.
        [menuButton.topAnchor constraintEqualToAnchor:banner.topAnchor],
        [menuButton.bottomAnchor constraintEqualToAnchor:banner.bottomAnchor],
        [menuButton.trailingAnchor constraintEqualToAnchor:banner.trailingAnchor constant:-4.0],
        [menuButton.widthAnchor constraintEqualToConstant:44.0],
        [banner.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6.0],
        [banner.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [banner.widthAnchor constraintLessThanOrEqualToConstant:560.0],
        [banner.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:10.0],
        [banner.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-10.0],
        fill,
    ]];
    [window layoutIfNeeded];

    __weak ApolloSuspensionBannerView *weakBanner = banner;
    __weak UIWindow *weakWindow = window;
    banner.dismissHandler = ^{
        ApolloSuspensionBannerDismiss(weakBanner, YES);
    };
    banner.tapHandler = ^{
        UIWindow *strongWindow = weakWindow;
        ApolloSuspensionBannerDismiss(weakBanner, YES);
        if (strongWindow) ApolloSuspensionBannerOpenNotice(strongWindow, account);
    };

    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    if (reduceMotion) banner.alpha = 0.0;
    else banner.transform = CGAffineTransformMakeTranslation(0.0, -(CGRectGetMaxY(banner.frame) + 12.0));
    [UIView animateWithDuration:reduceMotion ? 0.18 : 0.45
                          delay:0.0
         usingSpringWithDamping:0.86
          initialSpringVelocity:0.3
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        banner.alpha = 1.0;
        banner.transform = CGAffineTransformIdentity;
    } completion:nil];

    [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeWarning];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, banner.accessibilityLabel);

    // Two lines to read, and it explains something the user didn't expect.
    ApolloSuspensionBannerLeaveAfter(banner, UIAccessibilityIsVoiceOverRunning() ? 12.0 : 8.0);
    // It waits while its menu is open, and for a little after one that was
    // closed without a choice.
    menuButton.menuOpenChanged = ^(BOOL open) {
        ApolloSuspensionBannerView *strongBanner = weakBanner;
        if (!strongBanner || strongBanner.leaving) return;
        strongBanner.menuOpen = open;
        if (open) strongBanner.leaveGeneration++;
        else ApolloSuspensionBannerLeaveAfter(strongBanner, 4.0);
    };
}

// The active account as Reddit spells it, for the title; `fallback` otherwise.
static NSString *ApolloSuspensionBannerDisplayName(NSString *fallback) {
    id client = ApolloActiveAccountClient();
    id name = nil;
    @try { name = [client valueForKeyPath:@"currentUser.username"]; }
    @catch (__unused NSException *e) { name = nil; }
    if ([name isKindOfClass:[NSString class]] && [(NSString *)name caseInsensitiveCompare:fallback] == NSOrderedSame) return name;
    return fallback;
}

// The account Apollo has selected right now. AccountManager changes its live
// selection before the defaults mirror ApolloActiveAccountUsername reads is
// written, so the live one is asked first (an account switch lands here).
static NSString *ApolloSuspensionBannerActiveAccount(void) {
    NSString *live = nil;
    if (ApolloResolveLiveActiveAccountIdentity(&live) == ApolloPersistedAccountIdentitySignedIn && live.length > 0) {
        return live.lowercaseString;
    }
    return ApolloActiveAccountUsername().lowercaseString;
}

// A request waiting for the screen to clear. Main thread only.
static BOOL sApolloSuspensionBannerPending = NO;
static ApolloSuspensionBannerOccasion sApolloSuspensionBannerPendingOccasion = ApolloSuspensionBannerOccasionUnprompted;
static NSString *sApolloSuspensionBannerPendingReason = nil;
static NSUInteger sApolloSuspensionBannerPendingChecksLeft = 0;

// Whether something is presented over the app's own screens, or on its way in
// or out. The banner would sit behind it, and a tap meant for the banner would
// land on whatever covers it.
static BOOL ApolloSuspensionBannerScreenIsCovered(UIWindow *window) {
    UIViewController *root = window.rootViewController;
    if (!root) return YES;
    if (root.presentedViewController != nil || root.transitionCoordinator != nil) return YES;
    // Touch ID & Passcode: while Apollo is locked its Padlock keeps a blur
    // (Padlock.blurOverlayView, a PadlockBlurView) over the whole window. A
    // banner added now would sit above it and name the account on a locked app.
    static Class padlockBlurClass;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ padlockBlurClass = objc_getClass("_TtC6Apollo15PadlockBlurView"); });
    if (padlockBlurClass) {
        for (UIView *subview in window.subviews) {
            if ([subview isKindOfClass:padlockBlurClass] && !subview.hidden && subview.alpha > 0.01) return YES;
        }
    }
    return NO;
}

static BOOL ApolloSuspensionBannerShow(NSString *reason, ApolloSuspensionBannerOccasion occasion);

// Of two requests waiting for the screen, the one to keep: a limit starting is
// news, a reminder of one is next, and an unprompted banner gives way to both.
static ApolloSuspensionBannerOccasion ApolloSuspensionBannerStrongerOccasion(ApolloSuspensionBannerOccasion a,
                                                                           ApolloSuspensionBannerOccasion b) {
    if (a == ApolloSuspensionBannerOccasionLimitStarted || b == ApolloSuspensionBannerOccasionLimitStarted) {
        return ApolloSuspensionBannerOccasionLimitStarted;
    }
    if (a == ApolloSuspensionBannerOccasionBackDuringLimit || b == ApolloSuspensionBannerOccasionBackDuringLimit) {
        return ApolloSuspensionBannerOccasionBackDuringLimit;
    }
    return ApolloSuspensionBannerOccasionUnprompted;
}

// One waiting request at a time; a newer one makes the older check a no-op.
static NSUInteger sApolloSuspensionBannerPendingGeneration = 0;

static void ApolloSuspensionBannerCheckPending(NSUInteger generation) {
    if (!sApolloSuspensionBannerPending || generation != sApolloSuspensionBannerPendingGeneration) return;
    UIWindow *window = ApolloSuspensionBannerWindow();
    BOOL covered = !window || ApolloSuspensionBannerScreenIsCovered(window);
    if (covered && sApolloSuspensionBannerPendingChecksLeft > 0) {
        sApolloSuspensionBannerPendingChecksLeft--;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kApolloSuspensionBannerCoveredCheckInterval * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ ApolloSuspensionBannerCheckPending(generation); });
        return;
    }
    ApolloSuspensionBannerOccasion occasion = sApolloSuspensionBannerPendingOccasion;
    NSString *reason = sApolloSuspensionBannerPendingReason;
    sApolloSuspensionBannerPending = NO;
    sApolloSuspensionBannerPendingOccasion = ApolloSuspensionBannerOccasionUnprompted;
    sApolloSuspensionBannerPendingReason = nil;
    if (covered) {
        ApolloLog(@"[Suspension] banner gave up waiting for the screen to clear (%@)", reason);
        return;
    }
    ApolloSuspensionBannerShow(reason, occasion);
}

static void ApolloSuspensionBannerWaitForScreen(NSString *reason, ApolloSuspensionBannerOccasion occasion) {
    sApolloSuspensionBannerPendingOccasion = sApolloSuspensionBannerPending
        ? ApolloSuspensionBannerStrongerOccasion(sApolloSuspensionBannerPendingOccasion, occasion) : occasion;
    sApolloSuspensionBannerPendingReason = [reason copy];
    if (sApolloSuspensionBannerPending) return;
    sApolloSuspensionBannerPending = YES;
    sApolloSuspensionBannerPendingChecksLeft = kApolloSuspensionBannerCoveredChecks;
    NSUInteger generation = ++sApolloSuspensionBannerPendingGeneration;
    ApolloLog(@"[Suspension] banner waiting for the screen to clear (%@)", reason);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kApolloSuspensionBannerCoveredCheckInterval * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ ApolloSuspensionBannerCheckPending(generation); });
}

// Takes down whatever banner is up or waiting for the screen.
static void ApolloSuspensionBannerStandDown(void) {
    sApolloSuspensionBannerPending = NO;
    sApolloSuspensionBannerPendingOccasion = ApolloSuspensionBannerOccasionUnprompted;
    sApolloSuspensionBannerPendingReason = nil;
    ApolloSuspensionBannerView *visible = sApolloSuspensionBanner;
    if (visible) ApolloSuspensionBannerDismiss(visible, YES);
}

// Shows the banner for the active account when it's suspended and one is due
// (ApolloSuspensionBannerIsDue), now or once the screen is clear. Returns
// whether the banner speaks for that account: YES when it's suspended (shown,
// waiting to be shown, or not due), NO when it isn't, or when the banner has
// been turned off for it (the switch in Settings, or a choice from its menu).
static BOOL ApolloSuspensionBannerShow(NSString *reason, ApolloSuspensionBannerOccasion occasion) {
    NSString *account = ApolloSuspensionBannerActiveAccount();
    ApolloSuspensionBannerView *visible = sApolloSuspensionBanner;
    // Off in Settings, an account that isn't suspended (whatever is up or
    // waiting belongs to another account, or to a suspension that ended), or
    // one whose banner was held back or stopped from its menu.
    if (!sSuspensionBannerEnabled || account.length == 0 || !ApolloAccountIsSuspended(account) ||
        ApolloAccountSuspensionBannerIsSilenced(account)) {
        ApolloSuspensionBannerStandDown();
        return NO;
    }
    if (visible && ![visible.account isEqualToString:account]) ApolloSuspensionBannerDismiss(visible, NO);

    // Wall-clock time: when a banner last went up is kept across launches.
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (!sApolloSuspensionBannerAnnouncedLimitEnd) sApolloSuspensionBannerAnnouncedLimitEnd = [NSMutableDictionary dictionary];
    // While Reddit is refusing the account's requests the banner says that and
    // for how long; read now, since the banner may have waited for the screen.
    NSTimeInterval limited = ApolloWebJSONOptionalReadBackoff(account);
    NSTimeInterval limitEndsAt = limited > 0 ? now + limited : 0;
    NSTimeInterval announcedLimitEndsAt = sApolloSuspensionBannerAnnouncedLimitEnd[account].doubleValue;
    if (!ApolloSuspensionBannerIsDue(occasion, now, ApolloAccountSuspensionBannerLastShown(account),
                                     ApolloAccountSuspensionBannerQuietPeriod(account), limitEndsAt, announcedLimitEndsAt)) {
        // Nothing to show. For a limit that is YES only while the banner has
        // already named that same limit; a limit it hasn't named and isn't due
        // for (its reminder went up earlier today, or this week when the
        // suspension is permanent) is the caller's to announce, with the
        // ordinary rate-limit notice.
        if (occasion == ApolloSuspensionBannerOccasionUnprompted) return YES;
        return occasion == ApolloSuspensionBannerOccasionLimitStarted && announcedLimitEndsAt > now;
    }

    UIWindow *window = ApolloSuspensionBannerWindow();
    if (!window || ApolloSuspensionBannerScreenIsCovered(window)) {
        ApolloSuspensionBannerWaitForScreen(reason, occasion);
        return YES;
    }
    ApolloAccountSuspensionBannerNoteShown(account);
    // Whatever brought it up, a banner that names the limit has announced it.
    if (limited > 0) sApolloSuspensionBannerAnnouncedLimitEnd[account] = @(limitEndsAt);

    NSString *title = [NSString stringWithFormat:@"Reddit suspended u/%@", ApolloSuspensionBannerDisplayName(account)];
    // "7 days left", or "Permanently" when Reddit gave no end date: without it
    // the banner for a permanent suspension reads like a leftover of the
    // temporary one that came before it.
    NSString *length = ApolloAccountSuspensionTimeLeftText(account)
        ?: (ApolloAccountSuspensionIsPermanent(account) ? @"Permanently" : nil);
    NSString *detail = nil;
    if (limited > 0) {
        NSString *wait = limited < 60.0 ? @"under a minute"
            : [NSString stringWithFormat:@"about %lu min", (unsigned long)ceil(limited / 60.0)];
        detail = [NSString stringWithFormat:@"Reddit limits suspended accounts. Try again in %@.", wait];
    } else {
        detail = length ? [NSString stringWithFormat:@"%@. Tap to read Reddit's notice.", length]
                        : @"Tap to read Reddit's notice.";
    }
    ApolloSuspensionBannerPresent(account, title, detail, window);
    ApolloLog(@"[Suspension] banner shown for u/%@ (%@; %@%@)", account, reason, length.lowercaseString ?: @"ending now",
              limited > 0 ? @"; rate limited" : @"");
    return YES;
}

BOOL ApolloSuspensionBannerShowForRateLimit(BOOL backAfterAway) {
    if (!NSThread.isMainThread) return NO;
    return backAfterAway ? ApolloSuspensionBannerShow(@"back during the rate limit", ApolloSuspensionBannerOccasionBackDuringLimit)
                         : ApolloSuspensionBannerShow(@"rate limit", ApolloSuspensionBannerOccasionLimitStarted);
}

void ApolloSuspensionBannerSettingDidChange(void) {
    if (!NSThread.isMainThread) return;
    if (sSuspensionBannerEnabled) {
        // Back on: with every "Remind Me in a Week" and "Don't Remind Me
        // Again" undone, which is the way to get those reminders back.
        ApolloAccountSuspensionBannerForgetChoices();
        ApolloLog(@"[Suspension] banner turned on; reminder choices cleared");
    } else {
        ApolloSuspensionBannerStandDown();
        ApolloLog(@"[Suspension] banner turned off");
    }
}

void ApolloSuspensionBannerInstall(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        NSOperationQueue *main = [NSOperationQueue mainQueue];
        // Reddit's answer about an account changed: show it for the active one,
        // or take the banner down when its suspension is over.
        [center addObserverForName:ApolloAccountSuspensionDidChangeNotification object:nil queue:main
                        usingBlock:^(NSNotification *note) {
            NSString *username = note.userInfo[@"username"];
            ApolloLog(@"[Suspension] u/%@ is %@", username,
                      ApolloAccountIsSuspended(username)
                          ? [NSString stringWithFormat:@"suspended by Reddit (%@)", ApolloAccountSuspensionTimeLeftText(username) ?: @"permanently"]
                          : @"not suspended any more");
            // News about the account: what was remembered about its banner
            // went with the old answer (ApolloAccountSuspension.m), so neither
            // the wait since its last banner nor a choice from its menu applies.
            ApolloSuspensionBannerShow(@"suspension changed", ApolloSuspensionBannerOccasionUnprompted);
        }];
        // Launch and every return to the app, from what the last launch stored.
        // A beat later, so it drops in over a drawn screen.
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:main
                        usingBlock:^(__unused NSNotification *note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                ApolloSuspensionBannerShow(@"app active", ApolloSuspensionBannerOccasionUnprompted);
            });
        }];
        // Switching accounts: the new one's banner, or the old one's taken down.
        // After the switcher has closed, so the banner isn't lost behind it.
        void (^accountChanged)(NSNotification *) = ^(__unused NSNotification *note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                ApolloSuspensionBannerShow(@"account switch", ApolloSuspensionBannerOccasionUnprompted);
            });
        };
        [center addObserverForName:@"com.christianselig.RedditCurrentAccountChanged" object:nil queue:main usingBlock:accountChanged];
        [center addObserverForName:@"com.christianselig.RedditAccountChanged" object:nil queue:main usingBlock:accountChanged];

        // Accounts removed since the last launch leave nothing stored. Only
        // when something is stored (so a launch with no suspended account
        // doesn't read the account list for this), and only on a full read of
        // that list: an unreadable one isn't an empty one.
        if ([[NSUserDefaults standardUserDefaults] dictionaryForKey:UDKeyAccountSuspensions].count > 0) {
            NSSet<NSString *> *accounts = nil;
            if (ApolloResolvePersistedAccountUsernames(&accounts) && accounts) ApolloAccountSuspensionKeepOnly(accounts);
        }
        ApolloLog(@"[Suspension] banner observers installed");
    });
}
