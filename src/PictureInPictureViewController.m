#import "PictureInPictureViewController.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"
#import "ApolloPiPPolicy.h"

extern NSString *const ApolloPictureInPictureChangedNotification;
NSString *const ApolloPictureInPictureChangedNotification = @"ApolloPictureInPictureChangedNotification";

// Options live under the feature they belong to: the core miniplayer rows and
// its overlay-control rows get sibling "In-App PiP…" sections; Activate For
// and Loop apply to both features and sit in their own clearly-labeled
// section. Longer explanations live as grey description text inside the cells
// themselves (the repo-wide subtitle-cell pattern) rather than as footers.
//
// Sections, in order (the form model has no section IDs; these names are the
// ones other code refers to in comments):
//   miniplayer "In-App PiP":          pipEnabled, returnToPost, startPosition, startHidden
//   sound      "In-App PiP Sound":    soundConflict, unmuteOnOpen
//   controls   "In-App PiP Controls": skipButtons, skipSeconds, progressBar
//   system     "System PiP":          nativeEnabled
//   global     "Global Options":      activation, loop
@implementation PictureInPictureViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Picture-in-Picture";
}

#pragma mark - Helpers

- (void)postChange {
    [[NSNotificationCenter defaultCenter] postNotificationName:ApolloPictureInPictureChangedNotification
                                                        object:nil];
}

// Switch row with optional grey description text inside the cell (subtitle
// style, repo-wide pattern — see CustomAPIViewController). nil description
// gives the plain single-line row.
- (UITableViewCell *)switchCellLabel:(NSString *)label description:(NSString *)description
                                  on:(BOOL)on enabled:(BOOL)enabled action:(SEL)action {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = label;
    cell.textLabel.enabled = enabled;
    cell.detailTextLabel.text = description;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 0;
    UISwitch *sw = [[UISwitch alloc] init];
    sw.on = on;
    sw.enabled = enabled;
    [sw addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = sw;
    if (enabled) [self apollo_applyPrimaryTextColorToCell:cell];
    return cell;
}

// Form row for a switch with an optional description line. The form's own
// switchRow has no subtitle, so this is a customRow (README: subtitles are a
// customRow case) whose cell comes from switchCellLabel:…. `enabled` is read
// on every configure, like the built-in rows'.
- (ApolloSettingsRow *)switchRowWithID:(NSString *)rowID
                                 title:(NSString *)title
                           description:(NSString *)description
                                  isOn:(BOOL (^)(void))isOn
                               enabled:(nullable BOOL (^)(void))enabled
                                action:(SEL)action {
    __weak __typeof(self) weakSelf = self;
    ApolloSettingsRow *row = [ApolloSettingsRow customRowWithID:rowID
                                                           cell:^UITableViewCell *(__unused UITableView *tableView, ApolloSettingsRow *r) {
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return [[UITableViewCell alloc] init];
        return [strongSelf switchCellLabel:title
                               description:description
                                        on:isOn()
                                   enabled:(r.enabled ? r.enabled() : YES)
                                    action:action];
    }
                                                       onSelect:nil];
    row.enabled = enabled;
    return row;
}

// Multi-choice row matching the repo-wide pattern (CustomAPIViewController's
// "Body Link Previews"/"Autoplay Inline GIFs" etc.): Value1 cell with a
// disclosure indicator, tap presents an anchored action sheet with a
// "(Current)" suffix on the active choice. The form dims the title and blocks
// selection while `enabled` is NO; configure keeps this screen's long-standing
// look for the rest (disclosure indicator and secondary detail colour always).
- (ApolloSettingsRow *)valueRowWithID:(NSString *)rowID
                                title:(NSString *)title
                               detail:(NSString * (^)(void))detail
                              enabled:(BOOL (^)(void))enabled
                             onSelect:(void (^)(void))onSelect {
    ApolloSettingsRow *row = [ApolloSettingsRow valueRowWithID:rowID title:title detail:detail onSelect:onSelect];
    row.enabled = enabled;
    row.configure = ^(UITableViewCell *cell) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    };
    return row;
}

- (NSString *)activationModeText {
    switch (sPiPActivationMode) {
        case ApolloPiPActivationModeUnmutedOnly:    return @"Unmuted Videos Only";
        case ApolloPiPActivationModeAllVideosAndGifs: return @"All Videos & GIFs";
        default:                                    return @"All Videos";
    }
}

- (NSString *)startPositionText {
    switch (sPiPStartPosition) {
        case ApolloPiPStartPositionTopLeft:      return @"Top Left";
        case ApolloPiPStartPositionBottomLeft:   return @"Bottom Left";
        case ApolloPiPStartPositionBottomRight:  return @"Bottom Right";
        case ApolloPiPStartPositionLastPosition: return @"Last Position";
        default:                                 return @"Top Right";
    }
}

// Option titles for the two sound pickers, indexed by the policy enum's raw
// value (so picker index == stored value).
static NSArray<NSString *> *PiPSoundConflictTitles(void) {
    return @[ @"PiP Keeps Sound", @"Other Video Takes Sound", @"Close PiP" ];
}

static NSArray<NSString *> *PiPUnmuteOnOpenTitles(void) {
    return @[ @"Always", @"Only When I Open It", @"Never" ];
}

- (NSString *)soundConflictText {
    return PiPSoundConflictTitles()[(NSUInteger)ApolloPiPSoundConflictFromStored(sPiPSoundConflict)];
}

- (NSString *)unmuteOnOpenText {
    return PiPUnmuteOnOpenTitles()[(NSUInteger)ApolloPiPUnmuteOnOpenFromStored(sPiPUnmuteOnOpen)];
}

- (NSString *)skipSecondsText {
    return [NSString stringWithFormat:@"%ld Seconds", (long)sPiPSkipSeconds];
}

// Shared (Global Options) rows stay live while either capability is on.
- (BOOL)anyPiPEnabled {
    return sPiPEnabled || sPiPNativeEnabled;
}

#pragma mark - Form

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak __typeof(self) weakSelf = self;
    BOOL (^inAppEnabled)(void) = ^BOOL { return sPiPEnabled; };
    BOOL (^anyEnabled)(void) = ^BOOL { return [weakSelf anyPiPEnabled]; };

    // miniplayer: "In-App PiP"
    ApolloSettingsRow *pipEnabled =
        [self switchRowWithID:@"pipEnabled"
                        title:@"Enable In-App PiP"
                  description:@"Video playback continues in miniplayer as you scroll through comments."
                         isOn:^BOOL { return sPiPEnabled; }
                      enabled:nil
                       action:@selector(miniPlayerChanged:)];

    ApolloSettingsRow *returnToPost =
        [self switchRowWithID:@"returnToPost"
                        title:@"Return Video to Post When Scrolled Back"
                  description:@"When off, the miniplayer keeps playing until you close it."
                         isOn:^BOOL { return sPiPReturnToPost; }
                      enabled:inAppEnabled
                       action:@selector(returnToPostChanged:)];

    ApolloSettingsRow *startPosition =
        [self valueRowWithID:@"startPosition"
                       title:@"Default Position"
                      detail:^NSString * { return [weakSelf startPositionText]; }
                     enabled:inAppEnabled
                    onSelect:^{
        [weakSelf presentStartPositionSheetFromSourceView:[weakSelf cellForRowID:@"startPosition"]];
    }];

    // Hidden by Default is absent (not greyed) while Default Position is Last
    // Position, which remembers its own hidden state.
    ApolloSettingsRow *startHidden =
        [self switchRowWithID:@"startHidden"
                        title:@"Hidden by Default"
                  description:@"Miniplayer starts in hidden state against edge of screen."
                         isOn:^BOOL { return sPiPStartHidden; }
                      enabled:inAppEnabled
                       action:@selector(startHiddenChanged:)];
    startHidden.visible = ^BOOL { return sPiPStartPosition != ApolloPiPStartPositionLastPosition; };

    // sound: "In-App PiP Sound". Both pickers have no icons and stay live
    // while the in-app miniplayer is on.
    ApolloSettingsRow *soundConflict =
        [self valueRowWithID:@"soundConflict"
                       title:@"When Another Video Gets Sound"
                      detail:^NSString * { return [weakSelf soundConflictText]; }
                     enabled:inAppEnabled
                    onSelect:^{
        [weakSelf presentSoundConflictPicker];
    }];
    // The title is long, so the value goes on a subtitle line instead of
    // being truncated beside it.
    soundConflict.detailAsSubtitle = YES;

    ApolloSettingsRow *unmuteOnOpen =
        [self valueRowWithID:@"unmuteOnOpen"
                       title:@"Unmute When Opened"
                      detail:^NSString * { return [weakSelf unmuteOnOpenText]; }
                     enabled:inAppEnabled
                    onSelect:^{
        [weakSelf presentUnmuteOnOpenPicker];
    }];
    unmuteOnOpen.detailAsSubtitle = YES; // matches Sound Conflict above

    // controls: "In-App PiP Controls"
    ApolloSettingsRow *skipButtons =
        [self switchRowWithID:@"skipButtons"
                        title:@"Show Skip Buttons"
                  description:nil
                         isOn:^BOOL { return sPiPSkipButtons; }
                      enabled:inAppEnabled
                       action:@selector(skipButtonsChanged:)];

    // Skip Amount is absent (not greyed) while Show Skip Buttons is off.
    ApolloSettingsRow *skipSeconds =
        [self valueRowWithID:@"skipSeconds"
                       title:@"Skip Amount"
                      detail:^NSString * { return [weakSelf skipSecondsText]; }
                     enabled:inAppEnabled
                    onSelect:^{
        [weakSelf presentSkipSecondsSheetFromSourceView:[weakSelf cellForRowID:@"skipSeconds"]];
    }];
    skipSeconds.visible = ^BOOL { return sPiPSkipButtons; };

    ApolloSettingsRow *progressBar =
        [self switchRowWithID:@"progressBar"
                        title:@"Show Progress Bar"
                  description:nil
                         isOn:^BOOL { return sPiPProgressBar; }
                      enabled:inAppEnabled
                       action:@selector(progressBarChanged:)];

    // system: "System PiP". Mirrors Apple's own toggle wording for this
    // behavior (Settings > General > Picture in Picture: "Start PiP
    // Automatically").
    ApolloSettingsRow *nativeEnabled =
        [self switchRowWithID:@"nativeEnabled"
                        title:@"Enable PiP When Leaving App"
                  description:@"Video playback continues in system PiP window when leaving Apollo."
                         isOn:^BOOL { return sPiPNativeEnabled; }
                      enabled:nil
                       action:@selector(nativeChanged:)];

    // global: "Global Options"
    ApolloSettingsRow *activation =
        [self valueRowWithID:@"activation"
                       title:@"Activate For"
                      detail:^NSString * { return [weakSelf activationModeText]; }
                     enabled:anyEnabled
                    onSelect:^{
        [weakSelf presentActivationModeSheetFromSourceView:[weakSelf cellForRowID:@"activation"]];
    }];

    ApolloSettingsRow *loop =
        [self switchRowWithID:@"loop"
                        title:@"Loop Videos"
                  description:nil
                         isOn:^BOOL { return sPiPLoop; }
                      enabled:anyEnabled
                       action:@selector(loopChanged:)];

    return @[
        [ApolloSettingsSection sectionWithTitle:@"In-App PiP"
                                         footer:nil
                                           rows:@[ pipEnabled, returnToPost, startPosition, startHidden ]],
        // sound: placed by order, right after the miniplayer section.
        [ApolloSettingsSection sectionWithTitle:@"In-App PiP Sound"
                                         footer:@"Applies to the in-app miniplayer only."
                                           rows:@[ soundConflict, unmuteOnOpen ]],
        [ApolloSettingsSection sectionWithTitle:@"In-App PiP Controls"
                                         footer:nil
                                           rows:@[ skipButtons, skipSeconds, progressBar ]],
        [ApolloSettingsSection sectionWithTitle:@"System PiP"
                                         footer:@"This doesn't apply to fullscreen videos, which Apollo already supports. "
                                                @"In feeds, only unmuted videos can trigger it."
                                           rows:@[ nativeEnabled ]],
        [ApolloSettingsSection sectionWithTitle:@"Global Options"
                                         footer:nil
                                           rows:@[ activation, loop ]],
    ];
}

#pragma mark - Sheets

// UIAlertAction accepts an image via the long-stable "image" KVC key.
// Takes the first symbol name that resolves (fallback chain); purely
// cosmetic, so failures are ignored.
static void PiPSetSheetActionIcon(UIAlertAction *action, NSArray<NSString *> *symbolNames) {
    for (NSString *name in symbolNames) {
        UIImage *image = [UIImage systemImageNamed:name];
        if (!image) continue;
        @try {
            [action setValue:image forKey:@"image"];
        } @catch (NSException *exception) {}
        return;
    }
}

- (void)presentActivationModeSheetFromSourceView:(UIView *)sourceView {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Activate For"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    // Increasing inclusiveness: unmuted videos → all videos → all videos + GIFs.
    NSString *unmutedTitle = (sPiPActivationMode == ApolloPiPActivationModeUnmutedOnly)
        ? @"Unmuted Videos Only (Current)" : @"Unmuted Videos Only";
    NSString *allTitle = (sPiPActivationMode == ApolloPiPActivationModeAllVideos)
        ? @"All Videos (Current)" : @"All Videos";
    NSString *gifsTitle = (sPiPActivationMode == ApolloPiPActivationModeAllVideosAndGifs)
        ? @"All Videos & GIFs (Current)" : @"All Videos & GIFs";

    __weak __typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:unmutedTitle style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf setActivationMode:ApolloPiPActivationModeUnmutedOnly];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:allTitle style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf setActivationMode:ApolloPiPActivationModeAllVideos];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:gifsTitle style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf setActivationMode:ApolloPiPActivationModeAllVideosAndGifs];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    UIPopoverPresentationController *popover = sheet.popoverPresentationController;
    if (popover && sourceView) {
        popover.sourceView = sourceView;
        popover.sourceRect = sourceView.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentStartPositionSheetFromSourceView:(UIView *)sourceView {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Default Position"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    NSArray<NSString *> *titles = @[@"Top Left", @"Top Right", @"Bottom Left", @"Bottom Right", @"Last Position"];
    // Corner glyphs show a small rect docked in the matching corner; Last
    // Position uses the center-inset rect from the same family ("wherever
    // you left it"), with the history glyph as fallback.
    NSArray<NSArray<NSString *> *> *symbols = @[
        @[@"rectangle.inset.topleft.filled"],
        @[@"rectangle.inset.topright.filled"],
        @[@"rectangle.inset.bottomleft.filled"],
        @[@"rectangle.inset.bottomright.filled"],
        @[@"rectangle.center.inset.filled", @"clock.arrow.circlepath"],
    ];
    __weak __typeof(self) weakSelf = self;
    for (NSInteger position = ApolloPiPStartPositionTopLeft;
         position <= ApolloPiPStartPositionLastPosition; position++) {
        NSString *title = (sPiPStartPosition == position)
            ? [titles[(NSUInteger)position] stringByAppendingString:@" (Current)"]
            : titles[(NSUInteger)position];
        UIAlertAction *action = [UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
                                                       handler:^(__unused UIAlertAction *a) {
            [weakSelf setStartPosition:position];
        }];
        PiPSetSheetActionIcon(action, symbols[(NSUInteger)position]);
        [sheet addAction:action];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    UIPopoverPresentationController *popover = sheet.popoverPresentationController;
    if (popover && sourceView) {
        popover.sourceView = sourceView;
        popover.sourceRect = sourceView.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentSoundConflictPicker {
    __weak __typeof(self) weakSelf = self;
    ApolloSettingsPresentPicker(self, [self cellForRowID:@"soundConflict"], @"When Another Video Gets Sound",
                                PiPSoundConflictTitles(),
                                (NSInteger)ApolloPiPSoundConflictFromStored(sPiPSoundConflict),
                                ^(NSInteger picked) {
        [weakSelf setSoundConflict:picked];
    });
}

- (void)presentUnmuteOnOpenPicker {
    __weak __typeof(self) weakSelf = self;
    ApolloSettingsPresentPicker(self, [self cellForRowID:@"unmuteOnOpen"], @"Unmute When Opened",
                                PiPUnmuteOnOpenTitles(),
                                (NSInteger)ApolloPiPUnmuteOnOpenFromStored(sPiPUnmuteOnOpen),
                                ^(NSInteger picked) {
        [weakSelf setUnmuteOnOpen:picked];
    });
}

- (void)presentSkipSecondsSheetFromSourceView:(UIView *)sourceView {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Skip Amount"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];

    __weak __typeof(self) weakSelf = self;
    for (NSNumber *seconds in @[@5, @10, @15, @30]) {
        NSString *title = [NSString stringWithFormat:@"%@ Seconds", seconds];
        if (sPiPSkipSeconds == seconds.integerValue) {
            title = [title stringByAppendingString:@" (Current)"];
        }
        UIAlertAction *action = [UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
                                                       handler:^(__unused UIAlertAction *a) {
            [weakSelf setSkipSeconds:seconds.integerValue];
        }];
        [sheet addAction:action];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    UIPopoverPresentationController *popover = sheet.popoverPresentationController;
    if (popover && sourceView) {
        popover.sourceView = sourceView;
        popover.sourceRect = sourceView.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - Actions

- (void)miniPlayerChanged:(UISwitch *)sw {
    sPiPEnabled = sw.on;
    [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:UDKeyPictureInPictureEnabled];
    [self postChange];
    // Refresh dependent enabled-states: every other in-app row, plus the
    // Global Options rows. The toggle row itself is not reloaded (that would
    // interrupt the switch animation); reloadRowWithID: skips hidden rows.
    for (NSString *rowID in @[ @"returnToPost", @"startPosition", @"startHidden", @"soundConflict", @"unmuteOnOpen",
                               @"skipButtons", @"skipSeconds",
                               @"progressBar", @"activation", @"loop" ]) {
        [self reloadRowWithID:rowID];
    }
}

- (void)returnToPostChanged:(UISwitch *)sw {
    sPiPReturnToPost = sw.on;
    [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:UDKeyPictureInPictureReturnToPost];
    [self postChange];
}

- (void)startHiddenChanged:(UISwitch *)sw {
    sPiPStartHidden = sw.on;
    [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:UDKeyPictureInPictureStartHidden];
    [self postChange];
}

- (void)skipButtonsChanged:(UISwitch *)sw {
    sPiPSkipButtons = sw.on;
    [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:UDKeyPictureInPictureSkipButtons];
    [self postChange];
    // Skip Amount is hidden (not greyed) while Show Skip Buttons is off — the
    // form diffs its visibility and inserts/removes the row.
    [self visibilityDidChange];
}

- (void)progressBarChanged:(UISwitch *)sw {
    sPiPProgressBar = sw.on;
    [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:UDKeyPictureInPictureProgressBar];
    [self postChange];
}

- (void)setSkipSeconds:(NSInteger)seconds {
    sPiPSkipSeconds = seconds;
    [[NSUserDefaults standardUserDefaults] setInteger:seconds forKey:UDKeyPictureInPictureSkipSeconds];
    [self postChange];
    [self reloadRowWithID:@"skipSeconds"];
}

- (void)nativeChanged:(UISwitch *)sw {
    sPiPNativeEnabled = sw.on;
    [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:UDKeyPictureInPictureNative];
    [self postChange];
    // Global Options rows are live while either capability is on.
    [self reloadRowWithID:@"activation"];
    [self reloadRowWithID:@"loop"];
}

- (void)loopChanged:(UISwitch *)sw {
    sPiPLoop = sw.on;
    [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:UDKeyPictureInPictureLoop];
    [self postChange];
}

- (void)setActivationMode:(NSInteger)mode {
    sPiPActivationMode = mode;
    [[NSUserDefaults standardUserDefaults] setInteger:mode forKey:UDKeyPictureInPictureActivation];
    [self postChange];
    [self reloadRowWithID:@"activation"];
}

// The picker index is the enum's raw value; the mapper clamps anything odd so
// only 0-2 can ever reach the global or the default.
- (void)setSoundConflict:(NSInteger)picked {
    sPiPSoundConflict = ApolloPiPSoundConflictFromStored(picked);
    [[NSUserDefaults standardUserDefaults] setInteger:sPiPSoundConflict forKey:UDKeyPictureInPictureSoundConflict];
    [self postChange];
    [self reloadRowWithID:@"soundConflict"];
}

- (void)setUnmuteOnOpen:(NSInteger)picked {
    sPiPUnmuteOnOpen = ApolloPiPUnmuteOnOpenFromStored(picked);
    [[NSUserDefaults standardUserDefaults] setInteger:sPiPUnmuteOnOpen forKey:UDKeyPictureInPictureUnmuteOnOpen];
    [self postChange];
    [self reloadRowWithID:@"unmuteOnOpen"];
}

- (void)setStartPosition:(NSInteger)position {
    sPiPStartPosition = position;
    [[NSUserDefaults standardUserDefaults] setInteger:position forKey:UDKeyPictureInPictureStartPosition];
    [self postChange];
    // Hidden by Default exists only for fixed corners — the form diffs its
    // visibility and inserts/removes the row when crossing the Last Position
    // boundary; then refresh the Default Position detail.
    [self visibilityDidChange];
    [self reloadRowWithID:@"startPosition"];
}

@end
