#import "settings/ApolloLanguageViewController.h"

#import "ApolloCommon.h"
#import "ApolloSpelling.h"
#import "ApolloThemeRuntime.h"
#import "localization/ApolloAppLanguage.h"
#import "localization/ApolloAppLanguageDownload.h"

// One at a time. It goes on when this page is left, and the page says how it
// ended the next time it's open.
static ApolloAppLanguageDownload *sDownload;
static NSString *sDownloadingCode;
static double sDownloadFraction;
static BOOL sDownloadEnded, sDownloadFailed;
static __weak ApolloLanguageViewController *sLanguagePage;

@implementation ApolloLanguageViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Language";
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    sLanguagePage = self;
    [self refreshRows];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self showHowDownloadEnded];
}

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak typeof(self) weakSelf = self;
    NSString *match = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? @"Match iPad" : @"Match iPhone";
    ApolloSettingsRow *automatic = [ApolloSettingsRow valueRowWithID:@"language.auto" title:match detail:nil onSelect:^{ [weakSelf choose:nil]; }];
    automatic.configure = ^(UITableViewCell *cell) {
        [weakSelf mark:cell selected:ApolloAppLanguageChoice() == nil];
    };

    NSMutableArray<ApolloSettingsRow *> *included = [NSMutableArray array];
    for (NSString *code in ApolloAppLanguagesIncluded()) [included addObject:[self rowForLanguage:code]];
    NSMutableArray<ApolloSettingsRow *> *more = [NSMutableArray array];
    for (NSString *code in ApolloAppLanguagesOnDemand()) [more addObject:[self rowForLanguage:code]];

    return @[
        [ApolloSettingsSection sectionWithTitle:nil
                                         footer:@"Changes Apollo's menus, settings and buttons. To translate posts and comments, use Translation in General."
                                           rows:@[ automatic ]],
        [ApolloSettingsSection sectionWithTitle:@"Languages" footer:nil rows:included],
        [ApolloSettingsSection sectionWithTitle:@"More Languages"
                                         footer:@"Translated by Google the first time you pick one. Only Apollo's own text is sent."
                                           rows:more],
    ];
}

// A language in its own words, with its name in the app's language under it.
- (ApolloSettingsRow *)rowForLanguage:(NSString *)code {
    __weak typeof(self) weakSelf = self;
    return [ApolloSettingsRow customRowWithID:[@"language." stringByAppendingString:code]
                                         cell:^UITableViewCell *(UITableView *tableView, __unused ApolloSettingsRow *row) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"Cell_Language"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"Cell_Language"];
            // Names of languages, already in the right one: "English" stays "English".
            ApolloSpellingSetExcluded(cell.textLabel, YES);
            ApolloSpellingSetExcluded(cell.detailTextLabel, YES);
            cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        }
        cell.textLabel.text = ApolloAppLanguageNativeName(code);
        [weakSelf configureCell:cell forLanguage:code];
        [weakSelf apollo_applyPrimaryTextColorToCell:cell];
        return cell;
    }
                                     onSelect:^{ [weakSelf choose:code]; }];
}

- (void)configureCell:(UITableViewCell *)cell forLanguage:(NSString *)code {
    NSString *name = ApolloAppLanguageName(code);
    BOOL downloading = [sDownloadingCode isEqualToString:code];
    cell.detailTextLabel.text = downloading ? [self progressText] : ([name isEqualToString:cell.textLabel.text] ? nil : name);
    [self mark:cell selected:[ApolloAppLanguageChoice() isEqualToString:code]];
    if (downloading) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
    }
}

- (NSString *)progressText {
    return ApolloLocalizedUIText([NSString stringWithFormat:@"Translating… %d%%", (int)(sDownloadFraction * 100)]);
}

- (void)mark:(UITableViewCell *)cell selected:(BOOL)selected {
    cell.accessoryView = nil;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.accessibilityTraits = UIAccessibilityTraitButton | (selected ? UIAccessibilityTraitSelected : 0);
}

- (void)refreshRows {
    for (NSString *code in [ApolloAppLanguagesIncluded() arrayByAddingObjectsFromArray:ApolloAppLanguagesOnDemand()]) {
        UITableViewCell *cell = [self cellForRowID:[@"language." stringByAppendingString:code]];
        if (cell) [self configureCell:cell forLanguage:code];
    }
    [self mark:[self cellForRowID:@"language.auto"] selected:ApolloAppLanguageChoice() == nil];
}

#pragma mark - Choosing

- (void)choose:(NSString *)code {
    NSString *current = ApolloAppLanguageChoice();
    if (sDownload) {
        if ([code isEqualToString:sDownloadingCode]) return;
        // What was translated so far is kept for the next time it's picked.
        [sDownload cancel];
        sDownload = nil;
        sDownloadingCode = nil;
        [self refreshRows];
    }
    // A restored backup can name a language whose translation isn't on this device:
    // that one can be picked again.
    if (code == current || ([code isEqualToString:current] && [ApolloAppLanguageAfterRestart() isEqualToString:code])) return;
    if (!code || [ApolloAppLanguagesIncluded() containsObject:code]
        || [NSFileManager.defaultManager fileExistsAtPath:ApolloAppLanguageDownloadedPath(code)]) {
        [self apply:code];
        return;
    }
    sDownloadingCode = [code copy];
    sDownloadFraction = 0;
    sDownload = [ApolloAppLanguageDownload startWithLanguage:code progress:^(double fraction) {
        sDownloadFraction = fraction;
        ApolloLanguageViewController *page = sLanguagePage;
        UITableViewCell *cell = [page cellForRowID:[@"language." stringByAppendingString:code]];
        cell.detailTextLabel.text = [page progressText];
    } completion:^(NSError *error) {
        sDownload = nil;
        sDownloadingCode = nil;
        sDownloadEnded = YES;
        sDownloadFailed = error != nil;
        if (!error) [ApolloLanguageViewController save:code];
        ApolloLanguageViewController *page = sLanguagePage;
        [page refreshRows];
        if (page.viewIfLoaded.window) [page showHowDownloadEnded];
    }];
    [self refreshRows];
}

- (void)showHowDownloadEnded {
    if (!sDownloadEnded) return;
    sDownloadEnded = NO;
    if (!sDownloadFailed) { [self offerRestart]; return; }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Couldn't Translate Apollo"
                                                                   message:@"Google didn't answer. Check your connection and pick the language again to continue."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)apply:(NSString *)code {
    [ApolloLanguageViewController save:code];
    [self refreshRows];
    [self offerRestart];
}

+ (void)save:(NSString *)code {
    ApolloAppLanguageSetChoice(code);
    ApolloLog(@"[Language] chose %@, now %@, next launch %@", code ?: @"(iPhone)", ApolloAppLanguage(), ApolloAppLanguageAfterRestart());
}

- (void)offerRestart {
    if ([ApolloAppLanguageAfterRestart() isEqualToString:ApolloAppLanguage()]) return;

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Restart Required"
                                                                   message:@"Quit and reopen Apollo for this change to take effect."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Quit & Reopen" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [NSUserDefaults.standardUserDefaults synchronize];
        exit(0);
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Later" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
