#import "settings/ApolloHolidayThemeViewController.h"

#import "ApolloCommon.h"
#import "ApolloHolidayTheme.h"
#import "ApolloRebornThemes.h"
#import "settings/ApolloSettingsSlider.h"

static NSString *const kRowTheme = @"holiday.theme";
static NSString *const kRowSnowfall = @"holiday.snowfall";
static NSString *const kRowSnowAmount = @"holiday.snowAmount";
static NSString *const kRowSnowCap = @"holiday.snowCap";
static NSString *const kRowTabIcons = @"holiday.tabIcons";
static NSString *const kRowListIcons = @"holiday.listIcons";
static NSString *const kRowButtons = @"holiday.buttons";
static NSString *const kRowCrystalLoader = @"holiday.crystalLoader";
static NSString *const kRowCandyCaneThreads = @"holiday.candyCaneThreads";
static NSString *const kRowPeppermintJump = @"holiday.peppermintJump";
static NSString *const kRowHollyFlairs = @"holiday.hollyFlairs";
static NSString *const kRowLights = @"holiday.lightsOrnaments";

@interface ApolloHolidayThemeViewController ()
// One cell, kept: the slider must not be rebuilt under a finger.
@property (nonatomic, strong) UITableViewCell *amountCell;
@property (nonatomic, strong) ApolloSettingsSlider *amountSlider;
@end

@implementation ApolloHolidayThemeViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Holiday";
    // An option can go off from elsewhere (another theme's icons taking the
    // tab bar), and every switch here follows from the others.
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(apollo_themeChanged)
                                               name:ApolloRebornThemesChangedNotification
                                             object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self apollo_syncControlsAnimated:NO];
}

- (ApolloSettingsRow *)optionRow:(ApolloHolidayOption)option
                           rowID:(NSString *)rowID
                           title:(NSString *)title
                          symbol:(NSString *)symbol
                           color:(UIColor *)color {
    ApolloSettingsRow *row =
        [ApolloSettingsRow switchRowWithID:rowID
                                     title:title
                                      isOn:^BOOL { return ApolloHolidayThemeOptionIsOn(option); }
                                  onToggle:^(UISwitch *sender) { ApolloHolidayThemeSetOption(option, sender.isOn); }];
    row.iconSystemName = symbol;
    row.iconTileColor = color;
    return row;
}

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak typeof(self) weakSelf = self;

    ApolloSettingsRow *theme =
        [ApolloSettingsRow switchRowWithID:kRowTheme
                                     title:@"Holiday Theme"
                                      isOn:^BOOL { return ApolloHolidayThemeIsOn(); }
                                  onToggle:^(UISwitch *sender) { ApolloHolidayThemeSetOn(sender.isOn); }];
    ApolloSettingsSection *themeSection =
        [ApolloSettingsSection sectionWithTitle:nil
                                         footer:@"Turns everything below on or off together."
                                           rows:@[ theme ]];

    ApolloSettingsRow *snowfall = [self optionRow:ApolloHolidayOptionSnowfall
                                            rowID:kRowSnowfall
                                            title:@"Snowfall"
                                           symbol:@"snowflake"
                                            color:UIColor.systemTealColor];
    ApolloSettingsRow *amount =
        [ApolloSettingsRow customRowWithID:kRowSnowAmount
                                      cell:^UITableViewCell *(UITableView *tableView, ApolloSettingsRow *row) {
            return [weakSelf apollo_amountCell];
        }
                                  onSelect:nil];
    ApolloSettingsRow *snowCap = [self optionRow:ApolloHolidayOptionSnowCap
                                           rowID:kRowSnowCap
                                           title:@"Snow on Tab Bar"
                                          symbol:@"cloud.snow.fill"
                                           color:UIColor.systemBlueColor];
    ApolloSettingsSection *snowSection =
        [ApolloSettingsSection sectionWithTitle:@"Snow"
                                         footer:@"Slide from a light flurry to heavy snow."
                                           rows:@[ snowfall, amount, snowCap ]];

    ApolloSettingsRow *tabIcons = [self optionRow:ApolloHolidayOptionTabIcons
                                            rowID:kRowTabIcons
                                            title:@"Tab Bar Icons"
                                           symbol:@"gift.fill"
                                            color:UIColor.systemRedColor];
    ApolloSettingsRow *listIcons = [self optionRow:ApolloHolidayOptionListIcons
                                             rowID:kRowListIcons
                                             title:@"Subreddit List Icons"
                                            symbol:@"list.bullet"
                                             color:UIColor.systemGreenColor];
    ApolloSettingsRow *buttons = [self optionRow:ApolloHolidayOptionButtons
                                           rowID:kRowButtons
                                           title:@"Post Action Buttons"
                                          symbol:@"arrow.up"
                                           color:UIColor.systemOrangeColor];
    ApolloSettingsSection *iconsSection =
        [ApolloSettingsSection sectionWithTitle:@"Icons"
                                         footer:@"Subreddit List Icons are Home, Popular, All and Moderator at the top of the Subreddits list. Post Action Buttons cover votes, saves, replies, shares and swipes."
                                           rows:@[ tabIcons, listIcons, buttons ]];

    ApolloSettingsRow *loader = [self optionRow:ApolloHolidayOptionCrystalLoader
                                          rowID:kRowCrystalLoader
                                          title:@"Crystal Loader"
                                         symbol:@"arrow.triangle.2.circlepath"
                                          color:UIColor.systemIndigoColor];
    ApolloSettingsRow *threads = [self optionRow:ApolloHolidayOptionCandyCaneThreads
                                           rowID:kRowCandyCaneThreads
                                           title:@"Candy Cane Threads"
                                          symbol:@"text.bubble.fill"
                                           color:UIColor.systemPinkColor];
    ApolloSettingsRow *jump = [self optionRow:ApolloHolidayOptionPeppermintJump
                                        rowID:kRowPeppermintJump
                                        title:@"Peppermint Jump Button"
                                       symbol:@"chevron.down.circle.fill"
                                        color:UIColor.systemRedColor];
    ApolloSettingsRow *flairs = [self optionRow:ApolloHolidayOptionHollyFlairs
                                          rowID:kRowHollyFlairs
                                          title:@"Holly Flairs"
                                         symbol:@"tag.fill"
                                          color:UIColor.systemGreenColor];
    ApolloSettingsRow *lights = [self optionRow:ApolloHolidayOptionLights
                                          rowID:kRowLights
                                          title:@"Lights & Ornaments"
                                         symbol:@"star.fill"
                                          color:UIColor.systemYellowColor];
    ApolloSettingsSection *effectsSection =
        [ApolloSettingsSection sectionWithTitle:@"Effects"
                                         footer:@"Lights need Modern Subreddit Dividers. Nothing moves with Reduce Motion on."
                                           rows:@[ loader, threads, jump, flairs, lights ]];

    return @[ themeSection, snowSection, iconsSection, effectsSection ];
}

#pragma mark - Snowfall amount

- (UITableViewCell *)apollo_amountCell {
    if (self.amountCell) return self.amountCell;

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    ApolloSettingsSlider *slider = [[ApolloSettingsSlider alloc] init];
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    slider.minimumValue = 0.0f;
    slider.maximumValue = 1.0f;
    // The middle is the amount Snowfall shipped with: easy to find again.
    slider.magnetValues = @[ @0.5f ];
    slider.value = (float)ApolloHolidayThemeSnowfallAmount();
    slider.accessibilityLabel = @"Snowfall amount";
    slider.onChange = ^(float value, BOOL settled) {
        ApolloHolidayThemeSetSnowfallAmount(value, settled);
    };

    // A few flakes at one end, many at the other, like a brightness slider.
    UIImageView *less = [self apollo_snowGlyphOfSize:11.0];
    UIImageView *more = [self apollo_snowGlyphOfSize:20.0];

    UIView *content = cell.contentView;
    [content addSubview:less];
    [content addSubview:slider];
    [content addSubview:more];
    UILayoutGuide *margins = content.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [less.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [less.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [less.widthAnchor constraintEqualToConstant:24.0],
        [slider.leadingAnchor constraintEqualToAnchor:less.trailingAnchor constant:8.0],
        [slider.trailingAnchor constraintEqualToAnchor:more.leadingAnchor constant:-8.0],
        [slider.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [more.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [more.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [more.widthAnchor constraintEqualToConstant:24.0],
        [content.heightAnchor constraintGreaterThanOrEqualToConstant:52.0],
    ]];

    self.amountSlider = slider;
    self.amountCell = cell;
    return cell;
}

- (UIImageView *)apollo_snowGlyphOfSize:(CGFloat)pointSize {
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightMedium];
    UIImageView *glyph = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"snowflake" withConfiguration:config]];
    glyph.translatesAutoresizingMaskIntoConstraints = NO;
    glyph.contentMode = UIViewContentModeCenter;
    glyph.tintColor = UIColor.secondaryLabelColor;
    glyph.isAccessibilityElement = NO;
    return glyph;
}

#pragma mark - Keeping the controls in step

- (void)apollo_themeChanged {
    [self apollo_syncControlsAnimated:YES];
}

// Every control is read again from the theme: the Holiday Theme switch follows
// the options, the options follow it, and the slider follows Snowfall. Only
// the controls move; no row is reloaded, so a switch mid-flip isn't cut short.
- (void)apollo_syncControlsAnimated:(BOOL)animated {
    if (!self.isViewLoaded) return;
    NSDictionary<NSString *, NSNumber *> *states = @{
        kRowTheme: @(ApolloHolidayThemeIsOn()),
        kRowSnowfall: @(ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionSnowfall)),
        kRowSnowCap: @(ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionSnowCap)),
        kRowTabIcons: @(ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionTabIcons)),
        kRowListIcons: @(ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionListIcons)),
        kRowButtons: @(ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionButtons)),
        kRowCrystalLoader: @(ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionCrystalLoader)),
        kRowCandyCaneThreads: @(ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionCandyCaneThreads)),
        kRowPeppermintJump: @(ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionPeppermintJump)),
        kRowHollyFlairs: @(ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionHollyFlairs)),
        kRowLights: @(ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionLights)),
    };
    [states enumerateKeysAndObjectsUsingBlock:^(NSString *rowID, NSNumber *on, BOOL *stop) {
        UISwitch *toggle = (UISwitch *)[self cellForRowID:rowID].accessoryView;
        if (![toggle isKindOfClass:[UISwitch class]] || toggle.isOn == on.boolValue) return;
        [toggle setOn:on.boolValue animated:animated];
    }];
    // Not under a finger: the drag is where the amount is coming from.
    ApolloSettingsSlider *slider = self.amountSlider;
    float amount = (float)ApolloHolidayThemeSnowfallAmount();
    if (slider && !slider.isTracking && slider.value != amount) [slider setValue:amount animated:animated];
}

@end
