#import "TagFiltersViewController.h"

#import "ApolloFilterAddPrompt.h"
#import "ApolloSpelling.h"
#import "ApolloState.h"

static NSString *const kMasterRowID = @"tag.enabled";
static NSString *const kNSFWRowID = @"tag.nsfw";
static NSString *const kSpoilerRowID = @"tag.spoiler";
static NSString *const kOverrideRowPrefix = @"override:"; // + the subreddit as its row shows it
static NSString *const kAddOverrideRowID = @"override.add";
static NSString *const kResetRowID = @"override.reset";
static NSString *const kRemoveRowID = @"override.remove";
static NSString *const kOverrideCellID = @"ApolloTagFilterOverride";

#pragma mark - One subreddit's settings

@interface TagFilterSubredditDetailViewController : ApolloSettingsFormViewController
- (instancetype)initWithSubreddit:(NSString *)subreddit;
@property (nonatomic, copy) NSString *subredditName; // normalized: lowercased, no r/
@end

@implementation TagFilterSubredditDetailViewController

- (instancetype)initWithSubreddit:(NSString *)subreddit {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _subredditName = [ApolloTagFilterStore normalizeSubreddit:subreddit];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [@"r/" stringByAppendingString:[ApolloTagFilterStore displayNameForSubreddit:self.subredditName]];
    ApolloSpellingSetExcluded(self.navigationItem, YES); // a subreddit's name, not our text
}

- (ApolloSettingsRow *)switchRowWithID:(NSString *)rowID title:(NSString *)title key:(NSString *)key {
    __weak __typeof(self) weakSelf = self;
    return [ApolloSettingsRow switchRowWithID:rowID
                                        title:title
                                         isOn:^BOOL {
        __typeof(self) strongSelf = weakSelf;
        return strongSelf ? [ApolloTagFilterStore effectiveValueForKey:key inSubreddit:strongSelf.subredditName] : NO;
    }
                                     onToggle:^(UISwitch *sender) {
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [ApolloTagFilterStore setOverrideValue:sender.isOn forKey:key inSubreddit:strongSelf.subredditName];
        [strongSelf reloadRowWithID:kResetRowID]; // there is now something to reset
    }];
}

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak __typeof(self) weakSelf = self;
    // The spelling the user typed, as in the title.
    NSString *subreddit = [ApolloTagFilterStore displayNameForSubreddit:self.subredditName];

    ApolloSettingsRow *reset =
        [ApolloSettingsRow buttonRowWithID:kResetRowID title:@"Reset to Global Settings" action:^{
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [ApolloTagFilterStore resetOverrideForSubreddit:strongSelf.subredditName];
        for (NSString *rowID in @[kNSFWRowID, kSpoilerRowID, kResetRowID]) [strongSelf reloadRowWithID:rowID];
    }];
    reset.enabled = ^BOOL {
        __typeof(self) strongSelf = weakSelf;
        return strongSelf && [ApolloTagFilterStore hasOverrideValuesForSubreddit:strongSelf.subredditName];
    };

    // Destructive red, so not a buttonRow (those take the accent color).
    ApolloSettingsRow *remove =
        [ApolloSettingsRow customRowWithID:kRemoveRowID
                                      cell:^UITableViewCell *(__unused UITableView *tableView, __unused ApolloSettingsRow *row) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = @"Remove Subreddit";
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        return cell;
    }
                                  onSelect:^{
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [ApolloTagFilterStore removeOverrideForSubreddit:strongSelf.subredditName];
        [strongSelf.navigationController popViewControllerAnimated:YES];
    }];

    return @[
        [ApolloSettingsSection sectionWithTitle:nil
                                         footer:[NSString stringWithFormat:@"What Tag Filters covers in r/%@. These take priority over the global NSFW and Spoiler switches.", subreddit]
                                           rows:@[
            [self switchRowWithID:kNSFWRowID title:@"NSFW" key:ApolloTagFilterOverrideNSFWKey],
            [self switchRowWithID:kSpoilerRowID title:@"Spoiler" key:ApolloTagFilterOverrideSpoilerKey],
        ]],
        [ApolloSettingsSection sectionWithTitle:nil
                                         footer:[NSString stringWithFormat:@"Reset makes r/%@ follow the global switches again.", subreddit]
                                           rows:@[ reset ]],
        [ApolloSettingsSection sectionWithTitle:nil footer:nil rows:@[ remove ]],
    ];
}

@end

#pragma mark - Tag Filters

@implementation TagFiltersViewController {
    id _changeObserver;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.overridesOnly ? @"Customize by Subreddit" : @"Tag Filters";

    // A pushed subreddit screen changed or removed its subreddit: bring that list
    // up to date now, while this screen is covered (not from viewWillAppear, which
    // also runs when a swipe back is cancelled). Changes made on this screen itself
    // update their own rows.
    __weak __typeof(self) weakSelf = self;
    _changeObserver = [[NSNotificationCenter defaultCenter] addObserverForName:ApolloTagFiltersChangedNotification
                                                                        object:nil
                                                                         queue:[NSOperationQueue mainQueue]
                                                                    usingBlock:^(__unused NSNotification *note) {
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.isViewLoaded) return;
        if (strongSelf.navigationController.topViewController == strongSelf) return;
        [strongSelf rebuildSectionContainingRowID:kAddOverrideRowID withRowAnimation:UITableViewRowAnimationNone];
    }];
}

- (void)dealloc {
    if (_changeObserver) [[NSNotificationCenter defaultCenter] removeObserver:_changeObserver];
}

#pragma mark Form

// One subreddit with settings of its own: its name over a line saying what is set.
- (ApolloSettingsRow *)overrideRowForSubreddit:(NSString *)subreddit {
    __weak __typeof(self) weakSelf = self;
    // The row is identified by the spelling it shows, so a subreddit added again
    // with other capitals swaps its row instead of keeping the old text.
    NSString *name = [ApolloTagFilterStore displayNameForSubreddit:subreddit];
    return [ApolloSettingsRow customRowWithID:[kOverrideRowPrefix stringByAppendingString:name]
                                         cell:^UITableViewCell *(UITableView *tableView, __unused ApolloSettingsRow *row) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kOverrideCellID];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:kOverrideCellID];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            ApolloSpellingSetExcluded(cell.textLabel, YES); // a subreddit's name, not our text
        }
        cell.textLabel.text = [@"r/" stringByAppendingString:name];
        cell.detailTextLabel.text = [ApolloTagFilterStore summaryForSubreddit:subreddit];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        [weakSelf apollo_applyPrimaryTextColorToCell:cell];
        return cell;
    }
                                     onSelect:^{ [weakSelf openSubreddit:subreddit]; }];
}

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak __typeof(self) weakSelf = self;
    NSMutableArray<ApolloSettingsSection *> *sections = [NSMutableArray array];

    if (!self.overridesOnly) {
        ApolloSettingsRow *master =
            [ApolloSettingsRow switchRowWithID:kMasterRowID
                                         title:@"Tag Filters"
                                          isOn:^BOOL { return sTagFilterEnabled; }
                                      onToggle:^(UISwitch *sender) {
            [ApolloTagFilterStore setEnabled:sender.isOn];
            [weakSelf visibilityDidChange]; // the rows below exist only while it is on
        }];
        ApolloSettingsRow *nsfw =
            [ApolloSettingsRow switchRowWithID:kNSFWRowID
                                         title:@"NSFW"
                                          isOn:^BOOL { return sTagFilterNSFW; }
                                      onToggle:^(UISwitch *sender) { [ApolloTagFilterStore setFiltersNSFW:sender.isOn]; }];
        nsfw.visible = ^BOOL { return sTagFilterEnabled; };
        ApolloSettingsRow *spoiler =
            [ApolloSettingsRow switchRowWithID:kSpoilerRowID
                                         title:@"Spoiler"
                                          isOn:^BOOL { return sTagFilterSpoiler; }
                                      onToggle:^(UISwitch *sender) { [ApolloTagFilterStore setFiltersSpoilers:sender.isOn]; }];
        spoiler.visible = ^BOOL { return sTagFilterEnabled; };
        [sections addObject:[ApolloSettingsSection sectionWithTitle:nil
                                                             footer:@"Cover NSFW and spoiler posts with a blur over the title and thumbnail. Tap the blur to reveal the post. Brand Affiliate is unavailable because Apollo does not store that tag."
                                                               rows:@[ master, nsfw, spoiler ]]];
    }

    NSMutableArray<ApolloSettingsRow *> *overrideRows = [NSMutableArray array];
    for (NSString *subreddit in [ApolloTagFilterStore overrideSubreddits]) {
        [overrideRows addObject:[self overrideRowForSubreddit:subreddit]];
    }
    [overrideRows addObject:[ApolloSettingsRow buttonRowWithID:kAddOverrideRowID title:@"Add Subreddit" action:^{
        [weakSelf promptForSubreddit];
    }]];
    ApolloSettingsSection *overrides =
        [ApolloSettingsSection sectionWithTitle:self.overridesOnly ? nil : @"Customize by Subreddit"
                                         footer:@"Choose what is covered in one subreddit. A subreddit's own settings take priority over the global NSFW and Spoiler switches."
                                           rows:overrideRows];
    // Nothing here applies while Tag Filters is off.
    if (!self.overridesOnly) overrides.visible = ^BOOL { return sTagFilterEnabled; };
    [sections addObject:overrides];
    return sections;
}

#pragma mark Subreddits

- (void)openSubreddit:(NSString *)subreddit {
    [self.navigationController pushViewController:[[TagFilterSubredditDetailViewController alloc] initWithSubreddit:subreddit] animated:YES];
}

- (void)rebuildSubredditList {
    [self performUpdateKeepingVisibleRowsInPlace:^{
        [self rebuildSectionContainingRowID:kAddOverrideRowID withRowAnimation:UITableViewRowAnimationAutomatic];
    }];
}

- (void)promptForSubreddit {
    __weak __typeof(self) weakSelf = self;
    ApolloFilterPresentAddPrompt(self, @"Add Subreddit",
                                 @"Enter the subreddit, then choose what Tag Filters covers in it.",
                                 @"Subreddit name", ^(NSString *text) {
        __typeof(self) strongSelf = weakSelf;
        NSString *subreddit = [ApolloTagFilterStore normalizeSubreddit:text];
        if (!strongSelf || subreddit.length == 0) return;
        [ApolloTagFilterStore ensureOverrideForSubreddit:text]; // as typed: that is the spelling its row shows
        [strongSelf rebuildSubredditList];
        [strongSelf openSubreddit:subreddit];
    });
}

#pragma mark Editing (the subreddit rows)

- (NSString *)subredditForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *rowID = [self rowAtIndexPath:indexPath].rowID;
    return [rowID hasPrefix:kOverrideRowPrefix] ? [rowID substringFromIndex:kOverrideRowPrefix.length] : nil;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return [self subredditForRowAtIndexPath:indexPath] != nil;
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    return [self subredditForRowAtIndexPath:indexPath] ? UITableViewCellEditingStyleDelete : UITableViewCellEditingStyleNone;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *subreddit = [self subredditForRowAtIndexPath:indexPath];
    if (editingStyle != UITableViewCellEditingStyleDelete || !subreddit) return;
    [ApolloTagFilterStore removeOverrideForSubreddit:subreddit];
    [self rebuildSectionContainingRowID:kAddOverrideRowID withRowAnimation:UITableViewRowAnimationAutomatic];
}

@end
