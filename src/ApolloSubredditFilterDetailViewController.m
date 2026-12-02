#import "ApolloSubredditFilterDetailViewController.h"

#import "ApolloFilterAddPrompt.h"
#import "ApolloPostFilterStore.h"
#import "ApolloSpelling.h"

// Row identity. Item rows carry the text they show after the prefix (the keyword
// or flair as the user typed it), so editing callbacks resolve a row to its
// entry without any index math, and an entry added again with other capitals
// swaps its row.
static NSString *const kKeywordRowPrefix = @"keyword:";
static NSString *const kFlairRowPrefix = @"flair:";
static NSString *const kAddKeywordRowID = @"add.keyword";
static NSString *const kAddFlairRowID = @"add.flair";
static NSString *const kRemoveRowID = @"remove";
static NSString *const kItemCellID = @"ApolloPFDetailItem";

@interface ApolloSubredditFilterDetailViewController ()
@property (nonatomic, copy) NSString *subredditName; // normalized: lowercased, no r/
@end

@implementation ApolloSubredditFilterDetailViewController

- (instancetype)initWithSubreddit:(NSString *)subreddit {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _subredditName = [ApolloPostFilterStore normalizeSubreddit:subreddit];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [@"r/" stringByAppendingString:[ApolloPostFilterStore displayNameForSubreddit:self.subredditName]];
    ApolloSpellingSetExcluded(self.navigationItem, YES); // a subreddit's name, not our text
    [self updateEditButtonAnimated:NO];
}

#pragma mark - Form

- (NSArray<NSString *> *)keywords { return [ApolloPostFilterStore keywordsForSubreddit:self.subredditName]; }
- (NSArray<NSString *> *)flairs { return [ApolloPostFilterStore flairsForSubreddit:self.subredditName]; }

// One keyword or flair. Its own reuse pool: the label shows what the user
// typed, so it opts out of the British-spelling pass for good.
- (ApolloSettingsRow *)itemRowWithID:(NSString *)rowID text:(NSString *)text {
    __weak __typeof(self) weakSelf = self;
    return [ApolloSettingsRow customRowWithID:rowID
                                         cell:^UITableViewCell *(UITableView *tableView, __unused ApolloSettingsRow *row) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kItemCellID];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:kItemCellID];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            ApolloSpellingSetExcluded(cell.textLabel, YES);
        }
        cell.textLabel.text = text;
        [weakSelf apollo_applyPrimaryTextColorToCell:cell];
        return cell;
    }
                                     onSelect:nil];
}

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak __typeof(self) weakSelf = self;
    NSString *subreddit = [ApolloPostFilterStore displayNameForSubreddit:self.subredditName];

    NSMutableArray<ApolloSettingsRow *> *keywordRows = [NSMutableArray array];
    for (NSString *keyword in [self keywords]) {
        [keywordRows addObject:[self itemRowWithID:[kKeywordRowPrefix stringByAppendingString:keyword] text:keyword]];
    }
    [keywordRows addObject:[ApolloSettingsRow buttonRowWithID:kAddKeywordRowID title:@"Add Keyword" action:^{
        [weakSelf promptForKeyword];
    }]];

    NSMutableArray<ApolloSettingsRow *> *flairRows = [NSMutableArray array];
    for (NSString *flair in [self flairs]) {
        [flairRows addObject:[self itemRowWithID:[kFlairRowPrefix stringByAppendingString:flair] text:flair]];
    }
    [flairRows addObject:[ApolloSettingsRow buttonRowWithID:kAddFlairRowID title:@"Add Post Flair" action:^{
        [weakSelf promptForFlair];
    }]];

    // Destructive red, so not a buttonRow (those take the accent color).
    ApolloSettingsRow *remove =
        [ApolloSettingsRow customRowWithID:kRemoveRowID
                                      cell:^UITableViewCell *(__unused UITableView *tableView, __unused ApolloSettingsRow *row) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.text = @"Remove Subreddit Filter";
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        return cell;
    }
                                  onSelect:^{ [weakSelf confirmRemove]; }];

    return @[
        [ApolloSettingsSection sectionWithTitle:@"Keywords"
                                         footer:[NSString stringWithFormat:@"Exclude posts in r/%@ whose title or link contains one of these keywords. Capitalization doesn't matter.", subreddit]
                                           rows:keywordRows],
        [ApolloSettingsSection sectionWithTitle:@"Post Flairs"
                                         footer:[NSString stringWithFormat:@"Exclude posts in r/%@ with one of these post flairs. Enter a flair as it reads on a post. Capitalization doesn't matter.", subreddit]
                                           rows:flairRows],
        [ApolloSettingsSection sectionWithTitle:nil footer:nil rows:@[ remove ]],
    ];
}

#pragma mark - Adding and removing

- (void)promptForKeyword {
    __weak __typeof(self) weakSelf = self;
    ApolloFilterPresentAddPrompt(self, @"Add Keyword",
                                 [NSString stringWithFormat:@"Posts in r/%@ with this keyword in their title or link are excluded.", [ApolloPostFilterStore displayNameForSubreddit:self.subredditName]],
                                 @"Keyword", ^(NSString *text) {
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [ApolloPostFilterStore addKeyword:text forSubreddit:strongSelf.subredditName];
        [strongSelf listDidChangeAtRowID:kAddKeywordRowID];
    });
}

- (void)promptForFlair {
    __weak __typeof(self) weakSelf = self;
    ApolloFilterPresentAddPrompt(self, @"Add Post Flair",
                                 [NSString stringWithFormat:@"Posts in r/%@ with this post flair are excluded.", [ApolloPostFilterStore displayNameForSubreddit:self.subredditName]],
                                 @"Post flair", ^(NSString *text) {
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [ApolloPostFilterStore addFlair:text forSubreddit:strongSelf.subredditName];
        [strongSelf listDidChangeAtRowID:kAddFlairRowID];
    });
}

// Rebuilds the one list that changed (its Add row names the section), with the
// rows on screen kept where they are.
- (void)listDidChangeAtRowID:(NSString *)addRowID {
    [self performUpdateKeepingVisibleRowsInPlace:^{
        [self rebuildSectionContainingRowID:addRowID withRowAnimation:UITableViewRowAnimationAutomatic];
    }];
    [self updateEditButtonAnimated:YES];
}

// Removing clears every keyword and flair saved for the subreddit, so it asks
// first when there is something to lose.
- (void)confirmRemove {
    if ([ApolloPostFilterStore ruleCountForSubreddit:self.subredditName] == 0) {
        [self removeSubreddit];
        return;
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:nil
                                                                   message:[NSString stringWithFormat:@"This removes every keyword and post flair saved for r/%@.", [ApolloPostFilterStore displayNameForSubreddit:self.subredditName]]
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak __typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Remove Subreddit Filter" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        [weakSelf removeSubreddit];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    // iPad shows an action sheet as a popover, which must have an anchor.
    UIView *anchor = [self cellForRowID:kRemoveRowID] ?: self.view;
    sheet.popoverPresentationController.sourceView = anchor;
    sheet.popoverPresentationController.sourceRect = anchor.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)removeSubreddit {
    [ApolloPostFilterStore removeSubreddit:self.subredditName];
    [self.navigationController popViewControllerAnimated:YES];
}

#pragma mark - Editing (keyword and flair rows)

// The standard Edit button, shown while there is something to delete. Swipe to
// delete works either way.
- (void)updateEditButtonAnimated:(BOOL)animated {
    BOOL hasItems = ([self keywords].count + [self flairs].count) > 0;
    if (hasItems) {
        if (self.navigationItem.rightBarButtonItem != self.editButtonItem) {
            [self.navigationItem setRightBarButtonItem:self.editButtonItem animated:animated];
        }
        return;
    }
    if (self.isEditing) [self setEditing:NO animated:animated];
    if (self.navigationItem.rightBarButtonItem) [self.navigationItem setRightBarButtonItem:nil animated:animated];
}

- (BOOL)isItemRowID:(NSString *)rowID {
    return [rowID hasPrefix:kKeywordRowPrefix] || [rowID hasPrefix:kFlairRowPrefix];
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return [self isItemRowID:[self rowAtIndexPath:indexPath].rowID];
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    return [self isItemRowID:[self rowAtIndexPath:indexPath].rowID] ? UITableViewCellEditingStyleDelete : UITableViewCellEditingStyleNone;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) return;
    NSString *rowID = [self rowAtIndexPath:indexPath].rowID;
    NSString *addRowID = nil;
    if ([rowID hasPrefix:kKeywordRowPrefix]) {
        [ApolloPostFilterStore removeKeyword:[rowID substringFromIndex:kKeywordRowPrefix.length] forSubreddit:self.subredditName];
        addRowID = kAddKeywordRowID;
    } else if ([rowID hasPrefix:kFlairRowPrefix]) {
        [ApolloPostFilterStore removeFlair:[rowID substringFromIndex:kFlairRowPrefix.length] forSubreddit:self.subredditName];
        addRowID = kAddFlairRowID;
    } else {
        return;
    }
    [self rebuildSectionContainingRowID:addRowID withRowAnimation:UITableViewRowAnimationAutomatic];
    // Dropping the Edit button can end editing; let the delete animation go first.
    __weak __typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf updateEditButtonAnimated:YES]; });
}

@end
