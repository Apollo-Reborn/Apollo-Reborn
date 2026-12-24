#import "settings/ApolloAnimeLookupSettingsViewController.h"

#import "ApolloAnimeTracker.h"
#import "ApolloAnimeTrackerAuth.h"
#import "ApolloCommon.h"
#import "ApolloState.h"
#import "ApolloToast.h"
#import "UserDefaultConstants.h"

@interface ApolloAnimeLookupSettingsViewController ()
// The sign-in page is up (or its token exchange is running); ignores re-taps.
@property (nonatomic) BOOL signingIn;
@end

@implementation ApolloAnimeLookupSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Anime Lookup";
}

- (ApolloAnimeTrackerService)service {
    return ApolloAnimeTrackerPreferredService();
}

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak typeof(self) weakSelf = self;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

    ApolloSettingsRow *enabled =
        [ApolloSettingsRow switchRowWithID:@"enabled"
                                     title:@"Anime Lookup"
                                      isOn:^BOOL { return sAnimeLookup; }
                                  onToggle:^(UISwitch *sender) {
            sAnimeLookup = sender.isOn;
            [defaults setBool:sAnimeLookup forKey:UDKeyAnimeLookupEnabled];
            [weakSelf visibilityDidChange];
        }];

    ApolloSettingsRow *tracker =
        [ApolloSettingsRow valueRowWithID:@"tracker"
                                    title:@"Tracker"
                                   detail:^NSString * { return ApolloAnimeTrackerServiceName([weakSelf service]); }
                                 onSelect:^{ [weakSelf presentTrackerPicker]; }];
    ApolloSettingsRow *titles =
        [ApolloSettingsRow valueRowWithID:@"titles"
                                    title:@"Titles"
                                   detail:^NSString * {
            switch (ApolloAnimeTrackerPreferredTitleLanguage()) {
                case ApolloAnimeTitleLanguageRomaji: return @"Romaji";
                case ApolloAnimeTitleLanguageNative: return @"Native";
                case ApolloAnimeTitleLanguageEnglish: break;
            }
            return @"English";
        }
                                 onSelect:^{ [weakSelf presentTitlesPicker]; }];
    ApolloSettingsRow *openIn =
        [ApolloSettingsRow valueRowWithID:@"open-in"
                                    title:@"Open Series In"
                                   detail:^NSString * {
            return ApolloAnimeOpenDestinationName(ApolloAnimeTrackerPreferredOpenDestination());
        }
                                 onSelect:^{ [weakSelf presentOpenInPicker]; }];
    ApolloSettingsRow *links =
        [ApolloSettingsRow switchRowWithID:@"links"
                                     title:@"Tracker Links"
                                      isOn:^BOOL { return sAnimeTrackerLinks; }
                                  onToggle:^(UISwitch *sender) {
            sAnimeTrackerLinks = sender.isOn;
            [defaults setBool:sAnimeTrackerLinks forKey:UDKeyAnimeTrackerLinks];
        }];

    ApolloSettingsRow *clientID =
        [ApolloSettingsRow valueRowWithID:@"client-id"
                                    title:@"Client ID"
                                   detail:^NSString * {
            return [ApolloAnimeTrackerAuth savedClientIDForService:[weakSelf service]] ? @"Set" : @"Not Set";
        }
                                 onSelect:^{ [weakSelf presentClientIDEditor]; }];
    // The three setup rows are only for a tracker the user must bring a client
    // to: not Kitsu (it has none) and not one the build carries a client for.
    BOOL (^needsClient)(void) = ^BOOL { return [ApolloAnimeTrackerAuth needsClientIDForService:[weakSelf service]]; };
    clientID.visible = needsClient;
    ApolloSettingsRow *redirect =
        [ApolloSettingsRow buttonRowWithID:@"copy-redirect"
                                     title:@"Copy Redirect URL"
                                    action:^{
            UIPasteboard.generalPasteboard.string = [ApolloAnimeTrackerAuth redirectURIForService:[weakSelf service]];
            ApolloShowToast(@"Copied");
        }];
    redirect.visible = needsClient;
    ApolloSettingsRow *developerPage =
        [ApolloSettingsRow buttonRowWithID:@"developer-page"
                                     title:@"Open API Client Page"
                                    action:^{
            typeof(self) self = weakSelf;
            if (self) ApolloPresentWebURLFromViewController(self, [ApolloAnimeTrackerAuth developerPageURLForService:[self service]]);
        }];
    developerPage.visible = needsClient;
    ApolloSettingsRow *account =
        [ApolloSettingsRow valueRowWithID:@"account"
                                    title:@"Signed In"
                                   detail:^NSString * {
            return [ApolloAnimeTrackerAuth accountNameForService:[weakSelf service]] ?: @"Yes";
        }
                                 onSelect:^{}];
    account.visible = ^BOOL { return [ApolloAnimeTrackerAuth isSignedInToService:[weakSelf service]]; };
    ApolloSettingsRow *signIn =
        [ApolloSettingsRow buttonRowWithID:@"sign-in"
                                     title:@"Sign In"
                                    action:^{ [weakSelf signIn]; }];
    signIn.visible = ^BOOL { return ![ApolloAnimeTrackerAuth isSignedInToService:[weakSelf service]]; };
    signIn.enabled = ^BOOL {
        typeof(self) self = weakSelf;
        return self && !self.signingIn && [ApolloAnimeTrackerAuth canStartSignInForService:[self service]];
    };
    ApolloSettingsRow *signOut =
        [ApolloSettingsRow buttonRowWithID:@"sign-out"
                                     title:@"Sign Out"
                                    action:^{
            typeof(self) self = weakSelf;
            if (!self) return;
            [ApolloAnimeTrackerAuth signOutOfService:[self service]];
            [self visibilityDidChange];
        }];
    signOut.visible = account.visible;

    ApolloSettingsSection *main =
        [ApolloSettingsSection sectionWithTitle:nil
                                         footer:@"Adds Look Up Anime to a post’s ••• menu. It finds the series the post is about, in English, romaji, Japanese or Korean, so you can add it to your list."
                                           rows:@[ enabled ]];
    ApolloSettingsSection *trackerSection =
        [ApolloSettingsSection sectionWithTitle:@"Tracker"
                                         footer:@"Open Series In: Tracker App uses MyAniList or AniHyou when one is installed. Tracker Links: tapping an AniList, MyAnimeList, Kitsu or AniDB link shows that series on your tracker."
                                           rows:@[ tracker, titles, openIn, links ]];
    trackerSection.visible = ^BOOL { return sAnimeLookup; };
    ApolloSettingsSection *accountSection =
        [ApolloSettingsSection sectionWithTitle:@"Account"
                                         footer:nil
                                           rows:@[ account, clientID, redirect, developerPage, signIn, signOut ]];
    accountSection.visible = ^BOOL { return sAnimeLookup; };
    accountSection.footer = [self accountFooter];
    return @[ main, trackerSection, accountSection ];
}

// The setup the tracker asks for, in one place. Rebuilt when the tracker changes.
- (NSString *)accountFooter {
    ApolloAnimeTrackerService service = [self service];
    if (service == ApolloAnimeTrackerServiceKitsu) {
        return @"Signing in lets you add a series to your list from Apollo. Your email and password go straight to Kitsu and aren’t saved.";
    }
    if (![ApolloAnimeTrackerAuth needsClientIDForService:service]) {
        return @"Signing in lets you add a series to your list from Apollo.";
    }
    if (service == ApolloAnimeTrackerServiceMyAnimeList) {
        return @"Signing in lets you add a series to your list from Apollo. Make an API client on MyAnimeList (App Type: other) with the redirect URL above, then paste its Client ID here.";
    }
    return @"Signing in lets you add a series to your list from Apollo. Make an API client on AniList with the redirect URL above, then paste its Client ID here.";
}

#pragma mark - Pickers

- (void)presentTrackerPicker {
    __weak typeof(self) weakSelf = self;
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSInteger raw = 0; raw < ApolloAnimeTrackerServiceCount; raw++) {
        [names addObject:ApolloAnimeTrackerServiceName((ApolloAnimeTrackerService)raw)];
    }
    ApolloSettingsPresentPicker(self, [self cellForRowID:@"tracker"], @"Tracker", names,
                                (NSInteger)[self service], ^(NSInteger picked) {
        typeof(self) self = weakSelf;
        if (!self || picked < 0 || picked >= ApolloAnimeTrackerServiceCount) return;
        [[NSUserDefaults standardUserDefaults] setInteger:picked forKey:UDKeyAnimeTrackerService];
        // Every account row and the footer are the other tracker's now.
        [self rebuildForm];
    });
}

- (void)presentTitlesPicker {
    __weak typeof(self) weakSelf = self;
    ApolloSettingsPresentPicker(self, [self cellForRowID:@"titles"], @"Titles", @[ @"English", @"Romaji", @"Native" ],
                                (NSInteger)ApolloAnimeTrackerPreferredTitleLanguage(), ^(NSInteger picked) {
        if (picked < 0 || picked > 2) return;
        [[NSUserDefaults standardUserDefaults] setInteger:picked forKey:UDKeyAnimeTrackerTitleLanguage];
        [weakSelf reloadRowWithID:@"titles"];
    });
}

- (void)presentOpenInPicker {
    __weak typeof(self) weakSelf = self;
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSInteger raw = 0; raw < ApolloAnimeOpenDestinationCount; raw++) {
        [names addObject:ApolloAnimeOpenDestinationName((ApolloAnimeOpenDestination)raw)];
    }
    ApolloSettingsPresentPicker(self, [self cellForRowID:@"open-in"], @"Open Series In", names,
                                (NSInteger)ApolloAnimeTrackerPreferredOpenDestination(), ^(NSInteger picked) {
        if (picked < 0 || picked >= ApolloAnimeOpenDestinationCount) return;
        [[NSUserDefaults standardUserDefaults] setInteger:picked forKey:UDKeyAnimeTrackerOpenIn];
        [weakSelf reloadRowWithID:@"open-in"];
    });
}

#pragma mark - Account

- (void)presentClientIDEditor {
    ApolloAnimeTrackerService service = [self service];
    NSString *name = ApolloAnimeTrackerServiceName(service);
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:[name stringByAppendingString:@" Client ID"]
                                            message:@"Paste the ID of your API client."
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = [ApolloAnimeTrackerAuth savedClientIDForService:service];
        field.placeholder = @"Client ID";
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        typeof(self) self = weakSelf;
        if (!self) return;
        [ApolloAnimeTrackerAuth saveClientID:weakAlert.textFields.firstObject.text forService:service];
        // A new id signs the old sign-in out, so the account rows can change too.
        [self visibilityDidChange];
        [self reloadRowWithID:@"client-id"];
        [self reloadRowWithID:@"sign-in"];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)signIn {
    if (self.signingIn) return;
    ApolloAnimeTrackerService service = [self service];
    self.signingIn = YES;
    [self reloadRowWithID:@"sign-in"];
    __weak typeof(self) weakSelf = self;
    [ApolloAnimeTrackerAuth signInToService:service fromViewController:self completion:^(BOOL signedIn, NSString *message) {
        typeof(self) self = weakSelf;
        if (!self) return;
        self.signingIn = NO;
        [self visibilityDidChange];
        [self reloadRowWithID:@"sign-in"];
        [self reloadRowWithID:@"account"];
        if (signedIn) {
            ApolloShowToast([@"Signed in to " stringByAppendingString:ApolloAnimeTrackerServiceName(service)]);
        } else if (message.length) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Couldn’t Sign In" message:message
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
        }
    }];
}

@end
