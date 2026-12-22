#import "settings/ApolloLanguageViewController.h"

#import "ApolloCommon.h"
#import "ApolloSpelling.h"
#import "ApolloThemeRuntime.h"
#import "localization/ApolloAppLanguage.h"
#import "localization/ApolloAppLanguageDownload.h"

@interface ApolloLanguageViewController ()
@property (nonatomic, strong) ApolloAppLanguageDownload *download;
@property (nonatomic, copy) NSString *downloadingCode;
@property (nonatomic) double downloadFraction;
@end

@implementation ApolloLanguageViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Language";
}

- (void)dealloc {
    [_download cancel];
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
    BOOL downloading = [self.downloadingCode isEqualToString:code];
    cell.detailTextLabel.text = downloading ? [self progressText] : ([name isEqualToString:cell.textLabel.text] ? nil : name);
    [self mark:cell selected:[ApolloAppLanguageChoice() isEqualToString:code]];
    if (downloading) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
    }
}

- (NSString *)progressText {
    return ApolloLocalizedUIText([NSString stringWithFormat:@"Translating… %d%%", (int)(self.downloadFraction * 100)]);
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
    if (self.download) {
        if ([code isEqualToString:self.downloadingCode]) return;
        // What was translated so far is kept for the next time it's picked.
        [self.download cancel];
        self.download = nil;
        self.downloadingCode = nil;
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
    self.downloadingCode = code;
    self.downloadFraction = 0;
    __weak typeof(self) weakSelf = self;
    self.download = [ApolloAppLanguageDownload startWithLanguage:code progress:^(double fraction) {
        weakSelf.downloadFraction = fraction;
        UITableViewCell *cell = [weakSelf cellForRowID:[@"language." stringByAppendingString:code]];
        cell.detailTextLabel.text = [weakSelf progressText];
    } completion:^(NSError *error) {
        typeof(self) self = weakSelf;
        self.download = nil;
        self.downloadingCode = nil;
        [self refreshRows];
        if (!error) { [self apply:code]; return; }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Couldn't Translate Apollo"
                                                                       message:@"Google didn't answer. Check your connection and pick the language again to continue."
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    }];
    [self refreshRows];
}

- (void)apply:(NSString *)code {
    ApolloAppLanguageSetChoice(code);
    [self refreshRows];
    ApolloLog(@"[Language] chose %@, now %@, next launch %@", code ?: @"(iPhone)", ApolloAppLanguage(), ApolloAppLanguageAfterRestart());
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
