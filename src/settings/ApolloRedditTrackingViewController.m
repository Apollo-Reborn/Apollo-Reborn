#import "settings/ApolloRedditTrackingViewController.h"

#import "ApolloCommon.h"
#import "ApolloRedditTracking.h"
#import "ApolloScrapeWebView.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"

// The User Agent row's choices. The value itself is the same string the User
// Agent field on Accounts & API Keys edits (sUserAgent / UDKeyUserAgent): empty
// means the built-in default. Custom is only offered while a typed one is set.
typedef NS_ENUM(NSInteger, ApolloUserAgentChoice) {
    ApolloUserAgentChoiceDefault = 0,
    ApolloUserAgentChoiceSafari,
    ApolloUserAgentChoiceCustom,
};

@implementation ApolloRedditTrackingViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Reddit Tracking";
}

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak typeof(self) weakSelf = self;

    ApolloSettingsRow *deviceID =
        [ApolloSettingsRow switchRowWithID:@"tracking.deviceID"
                                     title:@"Send Device ID"
                                      isOn:^BOOL { return sSendRedditDeviceID; }
                                  onToggle:^(UISwitch *sender) {
            sSendRedditDeviceID = sender.isOn;
            [NSUserDefaults.standardUserDefaults setBool:sender.isOn forKey:UDKeySendRedditDeviceID];
        }];
    deviceID.iconSystemName = @"iphone";
    deviceID.iconTileColor = UIColor.systemGrayColor;

    ApolloSettingsRow *cookies =
        [ApolloSettingsRow switchRowWithID:@"tracking.cookies"
                                     title:@"Keep Reddit Cookies"
                                      isOn:^BOOL { return sKeepRedditCookies; }
                                  onToggle:^(UISwitch *sender) {
            sKeepRedditCookies = sender.isOn;
            [NSUserDefaults.standardUserDefaults setBool:sender.isOn forKey:UDKeyKeepRedditCookies];
            // Turning it off drops the ones collected while it was on, now
            // rather than at the next launch.
            if (!sender.isOn) ApolloRedditTrackingForgetStoredCookies();
        }];
    cookies.iconSystemName = @"hand.raised";
    cookies.iconTileColor = UIColor.systemBlueColor;

    ApolloSettingsRow *userAgent =
        [ApolloSettingsRow valueRowWithID:@"tracking.userAgent"
                                    title:@"User Agent"
                                   detail:^NSString * { return [weakSelf titleForUserAgentChoice:[weakSelf currentUserAgentChoice]]; }
                                 onSelect:^{ [weakSelf chooseUserAgent]; }];
    userAgent.iconSystemName = @"globe";
    userAgent.iconTileColor = UIColor.systemTealColor;

    return @[
        [ApolloSettingsSection sectionWithTitle:nil
                                         footer:@"Apollo sends an ID for this device when it asks Reddit for a logged-out token. Off sends Reddit's \"do not track\" value instead."
                                           rows:@[ deviceID ]],
        [ApolloSettingsSection sectionWithTitle:nil
                                         footer:@"Off keeps Reddit's visitor cookie away from requests made as one of your accounts, so the same cookie doesn't follow every account. Reddit still sees your IP address and the API key each account signs in with."
                                           rows:@[ cookies ]],
        [ApolloSettingsSection sectionWithTitle:nil
                                         footer:@"What Apollo calls itself on Reddit requests. The default is a desktop Chrome browser. Safari matches this device. Type your own under Accounts & API Keys."
                                           rows:@[ userAgent ]],
    ];
}

#pragma mark - User agent

- (ApolloUserAgentChoice)currentUserAgentChoice {
    if (sUserAgent.length == 0) return ApolloUserAgentChoiceDefault;
    if ([sUserAgent isEqualToString:ApolloScrapeSafariUserAgent()]) return ApolloUserAgentChoiceSafari;
    return ApolloUserAgentChoiceCustom;
}

- (NSString *)titleForUserAgentChoice:(ApolloUserAgentChoice)choice {
    switch (choice) {
        case ApolloUserAgentChoiceDefault: return @"Default";
        case ApolloUserAgentChoiceSafari:  return @"Safari";
        case ApolloUserAgentChoiceCustom:  return @"Custom";
    }
    return @"Default";
}

- (void)chooseUserAgent {
    ApolloUserAgentChoice current = [self currentUserAgentChoice];
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithObjects:
        [self titleForUserAgentChoice:ApolloUserAgentChoiceDefault],
        [self titleForUserAgentChoice:ApolloUserAgentChoiceSafari], nil];
    // A typed user agent stays listed so the sheet can show it as current;
    // picking it again changes nothing.
    if (current == ApolloUserAgentChoiceCustom) [titles addObject:[self titleForUserAgentChoice:ApolloUserAgentChoiceCustom]];

    __weak typeof(self) weakSelf = self;
    ApolloSettingsPresentPicker(self, [self cellForRowID:@"tracking.userAgent"], @"User Agent",
                                titles, (NSInteger)current, ^(NSInteger pickedIndex) {
        if (pickedIndex == ApolloUserAgentChoiceCustom) return;
        sUserAgent = pickedIndex == ApolloUserAgentChoiceSafari ? [ApolloScrapeSafariUserAgent() copy] : @"";
        [NSUserDefaults.standardUserDefaults setObject:sUserAgent forKey:UDKeyUserAgent];
        ApolloLog(@"[RedditTracking] User agent set to %@", pickedIndex == ApolloUserAgentChoiceSafari ? @"Safari for this device" : @"the default");
        [weakSelf reloadRowWithID:@"tracking.userAgent"];
    });
}

@end
