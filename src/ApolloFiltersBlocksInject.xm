// ApolloFiltersBlocksInject
//
// Owns the layout of Apollo's native Filters & Blocks screen
// (_TtC6Apollo29SettingsFiltersViewController). The screen shows seven sections:
//
//   Filtered Keywords            Apollo's own list (native section 0)
//   Filtered Subreddits          Apollo's own list (native section 1)
//   Blocked Users                Apollo's own list (native section 2)
//   Subreddit-Specific Filters   ours: subreddits with keyword / flair rules (ApolloPostFilterStore)
//   Subreddit Name Filters       ours: words that hide any subreddit containing them
//   Sort Alphabetically          ours: one switch for the order of Apollo's three lists
//   Tag Filters                  ours: the master switch, NSFW / Spoiler, per-subreddit overrides
//
// Every list section has the same shape: a HEADING row (title, item count, a
// chevron), the items, and the list's Add row. Tapping the heading folds the
// items away, so a long list costs two rows and its Add row stays one tap away.
// A list of up to kApolloFBAutoExpandMaxItems items starts open, a longer one
// starts folded, and the first thing the user does to a list (toggle, add,
// delete) pins its state for the rest of the visit. Edit opens every list that
// has items and Done folds the ones it opened again. The Tag Filters
// section follows the same idea: its heading row carries the master switch, and
// the rows under it exist only while it is on.
//
// ORDER. Our own lists are always A-Z (the stores hand them over sorted). Apollo's
// three are A-Z while Sort Alphabetically is on (the default) and in Apollo's own
// order when it is off. Nothing of Apollo's is reordered: each native list gets a
// display order (item shown i-th -> Apollo's row), worked out from the same model
// Apollo's cellForRow reads, and the row mapping below goes through it. What a
// row shows and what an action on it does both come from Apollo for that one
// native row, so the order can only ever change where a row sits, never what a
// delete removes.
//
// TWO ROW SPACES, ONE BOUNDARY
// The table shows DISPLAY rows: [heading] [items, when open] [Add]. Apollo's
// code knows only its NATIVE rows: [items] [Add], and (verified in the binary,
// see below) it both indexes its model by the row it is handed and asks the
// table how many rows the section has. So nothing of ours may leak into it:
//   - going in, each hook turns the display row into a native row before %orig
//     (ApolloFBScreen is the one place that maps them);
//   - coming back, %orig is handed ApolloFBNativeTableFacade instead of the real
//     table. It answers the three row-level messages Apollo sends its table
//     argument in native terms and passes everything else straight through.
// Our own rows never reach %orig at all.
//
// WHAT APOLLO DOES WITH ITS TABLE HERE (Ghidra, Apollo 1.15.11; re-check on a
// base-IPA bump). Row-level messages, complete list for this class:
//   numberOfRowsInSection:   canEditRow 0x100128e84, didSelect 0x1001295d8 ("last row = Add"),
//                            long press 0x100131ab4 (RES import, on the real table: display space)
//   deselectRowAtIndexPath:  didSelect 0x100129720 / 0x10012c978 (the path it was handed)
//   dequeueReusableCellWithIdentifier:forIndexPath:   cellForRow, 5 sites (the path it was handed)
//   indexPathForRowAtPoint:  long press 0x1001319f4 (real table)
// Every change to a list arrives as reloadData (keyword add/delete, the
// KeywordFiltersChanged observer, both refresh completions, block / unblock).
// The class never inserts, deletes, reloads or moves individual rows, so the only
// batch updates on this table are the ones below. cellForRow traps on a keyword
// row past the model's end (0x100127be0), which is why a native row is checked
// against Apollo's list as it is right now before it is forwarded.
// Where cellForRow (0x100127be0) reads each list, mirrored by -nativeTitlesInSection:
//   keywords     "KeywordFilters" in the app group's defaults, else the app's (0x1000bca84)
//   subreddits   currentUser.filteredSubreddits, then currentUser.locallyFilteredSubreddits
//   users        currentUser.blockedUsers, each a dictionary shown by its "name"
// with currentUser taken from the controller's temporaryPostingAccount (an
// account picked from the title) or else the account manager's current account.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#import "ApolloAccountCredentials.h"
#import "ApolloCommon.h"
#import "ApolloFilterAddPrompt.h"
#import "ApolloFilterText.h"
#import "settings/ApolloNewSettings.h"
#import "ApolloPostFilterStore.h"
#import "ApolloSpelling.h"
#import "ApolloState.h"
#import "ApolloSubredditFilterDetailViewController.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloTagFilterStore.h"
#import "ApolloThemeRuntime.h"
#import "TagFiltersViewController.h"
#import "UserDefaultConstants.h"
#import "settings/ApolloSettingsTableViewController.h"

@interface _TtC6Apollo29SettingsFiltersViewController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@end

#pragma mark - Layout

// Display order. The three native sections keep Apollo's own section numbers.
typedef NS_ENUM(NSInteger, ApolloFBSection) {
    ApolloFBSectionKeywords = 0,
    ApolloFBSectionSubreddits,
    ApolloFBSectionBlockedUsers,
    ApolloFBSectionSubredditFilters,
    ApolloFBSectionNameFilters,
    ApolloFBSectionListOrder,
    ApolloFBSectionTagFilters,
    ApolloFBSectionCount,
};

static const NSInteger kApolloFBNativeSectionCount = 3;                       // Apollo's own sections
static const NSInteger kApolloFBListSectionCount = ApolloFBSectionListOrder;  // sections 0..4 are lists
static const NSInteger kApolloFBAutoExpandMaxItems = 5;                       // longer lists start folded
static const CGFloat kApolloFBSectionSpacing = 20.0;                          // sections have no header label

static inline BOOL ApolloFBIsListSection(NSInteger section) {
    return section >= 0 && section < kApolloFBListSectionCount;
}
static inline BOOL ApolloFBIsNativeSection(NSInteger section) {
    return section >= 0 && section < kApolloFBNativeSectionCount;
}

static NSString *ApolloFBListTitle(NSInteger section) {
    switch (section) {
        case ApolloFBSectionKeywords: return @"Filtered Keywords";
        case ApolloFBSectionSubreddits: return @"Filtered Subreddits";
        case ApolloFBSectionBlockedUsers: return @"Blocked Users";
        case ApolloFBSectionSubredditFilters: return @"Subreddit-Specific Filters";
        default: return @"Subreddit Name Filters";
    }
}

// Footers of our own sections, and of Filtered Subreddits: Apollo's names only
// All Posts and Popular, and For You follows that list too (ApolloForYouFeed.xm).
static NSString *ApolloFBOwnFooterText(NSInteger section) {
    switch (section) {
        case ApolloFBSectionSubreddits:
            return @"Exclude these subreddits from “All Posts”, “Popular”, and “For You”.";
        case ApolloFBSectionSubredditFilters:
            return @"Exclude posts in one subreddit by keyword or post flair. Saved on this device.";
        case ApolloFBSectionNameFilters:
            return @"Exclude every subreddit whose name contains one of these words, in feeds and in search. For example, 'circlejerk' hides r/carscirclejerk. Saved on this device.";
        case ApolloFBSectionListOrder:
            return @"When off, keywords stay in the order you added them, and filtered subreddits and blocked users in Reddit's order.";
        default:
            return @"Cover NSFW and spoiler posts with a blur over the title and thumbnail. Tap the blur to reveal the post.";
    }
}

typedef NS_ENUM(NSInteger, ApolloFBRowKind) {
    ApolloFBRowHeading = 0,   // a list's heading: title, count, chevron
    ApolloFBRowItem,          // one list item (`item` = its index in the list)
    ApolloFBRowAdd,           // a list's Add row
    ApolloFBRowSort,          // "Sort Alphabetically" + its switch
    ApolloFBRowTagMaster,     // "Tag Filters" + the master switch
    ApolloFBRowTagNSFW,
    ApolloFBRowTagSpoiler,
    ApolloFBRowTagOverrides,  // "Customize by Subreddit"
};

typedef struct {
    ApolloFBRowKind kind;
    NSInteger item;
} ApolloFBRow;

// How a list decides whether its items show.
typedef NS_ENUM(NSInteger, ApolloFBExpansion) {
    ApolloFBExpansionAuto = 0,   // by length: open up to kApolloFBAutoExpandMaxItems
    ApolloFBExpansionOpen,
    ApolloFBExpansionFolded,
};

@class ApolloFBScreen;

#pragma mark - Native table facade

// Stands in for the table in every %orig call that hands Apollo a native row.
// See the header comment for the three messages it answers itself.
@interface ApolloFBNativeTableFacade : NSProxy
- (instancetype)initWithScreen:(ApolloFBScreen *)screen;
@end

#pragma mark - Screen model

static NSString *const kApolloFBPlainCellID = @"ApolloFB.Plain";
static NSString *const kApolloFBDetailCellID = @"ApolloFB.Detail";
static const NSInteger kApolloFBChevronTag = 0xFB01;

@interface ApolloFBScreen : NSObject
- (instancetype)initWithController:(UIViewController *)controller table:(UITableView *)table;

@property (nonatomic, weak, readonly) UIViewController *controller;
@property (nonatomic, weak, readonly) UITableView *table;
@property (nonatomic, strong, readonly) ApolloFBNativeTableFacade *facade;

// YES while we ask the controller's own numberOfRowsInSection: for Apollo's
// count; the hook then answers with %orig instead of the display count.
@property (nonatomic, assign) BOOL answeringNatively;
// The display row the table asked about, for the duration of one %orig call.
@property (nonatomic, strong) NSIndexPath *activeDisplayIndexPath;

// Display geometry. The list counts are a snapshot taken when the table asks.
- (NSInteger)displayRowCountForList:(NSInteger)section itemCount:(NSInteger)itemCount;
- (NSInteger)displayRowCountForOwnSection:(NSInteger)section;
- (ApolloFBRow)rowAtIndexPath:(NSIndexPath *)indexPath;
- (BOOL)shouldHighlightRow:(ApolloFBRow)row inSection:(NSInteger)section editing:(BOOL)editing;

// Native rows. `nativeIndexPathForRow:` returns nil for an item when Apollo's
// list is no longer the one the table was built from (it is then reloaded).
- (NSInteger)nativeItemCountInSection:(NSInteger)section;
- (NSIndexPath *)nativeIndexPathForRow:(ApolloFBRow)row inSection:(NSInteger)section;
- (NSIndexPath *)displayIndexPathForNativeIndexPath:(NSIndexPath *)nativeIndexPath;
- (void)reloadSoon;

// Our own rows.
- (UITableViewCell *)cellForRow:(ApolloFBRow)row atIndexPath:(NSIndexPath *)indexPath;
- (UITableViewCell *)placeholderCellAtIndexPath:(NSIndexPath *)indexPath;
- (void)didSelectRow:(ApolloFBRow)row atIndexPath:(NSIndexPath *)indexPath;
- (void)deleteOwnItem:(NSInteger)item inSection:(NSInteger)section;

// State changes.
- (void)userWillChangeList:(NSInteger)section;
- (void)toggleList:(NSInteger)section;
- (void)editingDidChange:(BOOL)editing animated:(BOOL)animated;
@end

@implementation ApolloFBNativeTableFacade {
    __weak ApolloFBScreen *_screen;
}

- (instancetype)initWithScreen:(ApolloFBScreen *)screen {
    _screen = screen;
    return self;
}

// Apollo: "is this the last row?" (canEditRow, didSelect). The last NATIVE row.
- (NSInteger)numberOfRowsInSection:(NSInteger)section {
    ApolloFBScreen *screen = _screen;
    if (ApolloFBIsNativeSection(section)) return [screen nativeItemCountInSection:section] + 1;
    return [screen.table numberOfRowsInSection:section];
}

// Apollo dequeues for the native path it was handed; the cell belongs to the
// display row the table is building.
- (UITableViewCell *)dequeueReusableCellWithIdentifier:(NSString *)identifier forIndexPath:(NSIndexPath *)indexPath {
    ApolloFBScreen *screen = _screen;
    NSIndexPath *display = screen.activeDisplayIndexPath ?: [screen displayIndexPathForNativeIndexPath:indexPath];
    if (!display) return [screen.table dequeueReusableCellWithIdentifier:identifier];
    return [screen.table dequeueReusableCellWithIdentifier:identifier forIndexPath:display];
}

- (void)deselectRowAtIndexPath:(NSIndexPath *)indexPath animated:(BOOL)animated {
    ApolloFBScreen *screen = _screen;
    NSIndexPath *display = screen.activeDisplayIndexPath ?: [screen displayIndexPathForNativeIndexPath:indexPath];
    if (display) [screen.table deselectRowAtIndexPath:display animated:animated];
}

// Everything else (reloadData from Apollo's delete / unblock completions, which
// keep this object alive after the call returns) goes to the real table.
- (id)forwardingTargetForSelector:(SEL)selector {
    return _screen.table;
}

// Only reached once the table is gone: answer like a message to nil.
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    return [UITableView instanceMethodSignatureForSelector:selector] ?: [NSMethodSignature signatureWithObjCTypes:"v@:"];
}

- (void)forwardInvocation:(NSInvocation *)invocation {
    NSUInteger length = invocation.methodSignature.methodReturnLength;
    if (length == 0) return;
    void *zero = calloc(1, length);
    [invocation setReturnValue:zero];
    free(zero);
}

- (BOOL)respondsToSelector:(SEL)selector {
    return [UITableView instancesRespondToSelector:selector];
}

- (BOOL)isKindOfClass:(Class)aClass {
    return [UITableView isSubclassOfClass:aClass];
}

@end

@implementation ApolloFBScreen {
    NSInteger _itemCount[kApolloFBListSectionCount];            // as last reported to the table
    BOOL _open[kApolloFBListSectionCount];                      // as last reported to the table
    ApolloFBExpansion _expansion[kApolloFBListSectionCount];
    BOOL _openedForEditing[kApolloFBListSectionCount];          // Edit opened it; Done folds it again
    ApolloFBExpansion _expansionBeforeEditing[kApolloFBListSectionCount];
    // Apollo's own lists as they were when the table last asked for their rows.
    NSArray<NSString *> *_nativeTitles[kApolloFBNativeSectionCount];   // in Apollo's order; nil = could not be read
    NSArray<NSNumber *> *_nativeOrder[kApolloFBNativeSectionCount];    // item shown i-th -> Apollo's row; nil = Apollo's order
    BOOL _nativeMismatchLogged[kApolloFBNativeSectionCount];
    NSUserDefaults *_groupDefaults;
    BOOL _tagRowsShown;                                         // as last reported to the table
    BOOL _applyingOwnChange;                                    // our own store write: we update the rows ourselves
    BOOL _reloadScheduled;
    NSArray<id> *_observers;
}

- (instancetype)initWithController:(UIViewController *)controller table:(UITableView *)table {
    if (!(self = [super init])) return nil;
    _controller = controller;
    _table = table;
    _facade = [[ApolloFBNativeTableFacade alloc] initWithScreen:self];

    // Our rows use Apollo's own cell classes (same fonts, theme and row height
    // as the native rows) from pools of their own, so nothing we set on a cell
    // can come back on one of Apollo's rows.
    [table registerClass:objc_getClass("_TtC6Apollo26ApolloDefaultTableViewCell") ?: [UITableViewCell class]
        forCellReuseIdentifier:kApolloFBPlainCellID];
    [table registerClass:objc_getClass("_TtC6Apollo30ApolloRightDetailTableViewCell") ?: [UITableViewCell class]
        forCellReuseIdentifier:kApolloFBDetailCellID];
    // Headings and Add rows stay usable while the nav bar's Edit is on.
    table.allowsSelectionDuringEditing = YES;

    // A filter changed somewhere else (a pushed detail screen, a restore): redraw.
    // Changes made from this screen update their own rows and are skipped here,
    // which is why the block runs on the posting thread (queue nil = inside the
    // store call, while _applyingOwnChange is still set). Both stores post on main.
    __weak __typeof__(self) weakSelf = self;
    NSMutableArray *observers = [NSMutableArray array];
    for (NSString *name in @[ApolloPostFiltersChangedNotification, ApolloTagFiltersChangedNotification]) {
        [observers addObject:[[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil
                                                                         usingBlock:^(__unused NSNotification *note) {
            __typeof__(self) strongSelf = weakSelf;
            if (!strongSelf || strongSelf->_applyingOwnChange || ![NSThread isMainThread]) return;
            [strongSelf.table reloadData];
        }]];
    }
    _observers = [observers copy];
    return self;
}

- (void)dealloc {
    for (id observer in _observers) [[NSNotificationCenter defaultCenter] removeObserver:observer];
}

#pragma mark Geometry

- (BOOL)resolvedOpenStateForList:(NSInteger)section {
    NSInteger count = _itemCount[section];
    if (count == 0) return NO;
    switch (_expansion[section]) {
        case ApolloFBExpansionOpen: return YES;
        case ApolloFBExpansionFolded: return NO;
        case ApolloFBExpansionAuto: return count <= kApolloFBAutoExpandMaxItems;
    }
    return NO;
}

- (NSInteger)displayRowCountForList:(NSInteger)section itemCount:(NSInteger)itemCount {
    itemCount = MAX((NSInteger)0, itemCount);
    if (itemCount != _itemCount[section]) {
        ApolloLog(@"[FiltersBlocks] %@: %ld -> %ld items", ApolloFBListTitle(section), (long)_itemCount[section], (long)itemCount);
    }
    _itemCount[section] = itemCount;
    _open[section] = [self resolvedOpenStateForList:section];
    if (ApolloFBIsNativeSection(section)) [self noteNativeListInSection:section];
    return 1 + (_open[section] ? _itemCount[section] : 0) + 1; // heading + items + Add
}

// Our own lists, A-Z from the stores. Items are what the stores take back
// (a subreddit's key, a word); titles are what the rows show.
- (NSArray<NSString *> *)ownItemsInSection:(NSInteger)section {
    return section == ApolloFBSectionSubredditFilters ? [ApolloPostFilterStore allSubreddits]
                                                      : [ApolloPostFilterStore nameSubstrings];
}

- (NSArray<NSString *> *)ownTitlesInSection:(NSInteger)section {
    NSArray<NSString *> *items = [self ownItemsInSection:section];
    if (section != ApolloFBSectionSubredditFilters) return items;
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:items.count];
    for (NSString *subreddit in items) {
        [titles addObject:[@"r/" stringByAppendingString:[ApolloPostFilterStore displayNameForSubreddit:subreddit]]];
    }
    return titles;
}

- (NSInteger)displayRowCountForOwnSection:(NSInteger)section {
    if (section == ApolloFBSectionListOrder) return 1;
    if (section == ApolloFBSectionTagFilters) {
        _tagRowsShown = sTagFilterEnabled;
        return _tagRowsShown ? 4 : 1;
    }
    return [self displayRowCountForList:section itemCount:(NSInteger)[self ownItemsInSection:section].count];
}

- (ApolloFBRow)rowAtIndexPath:(NSIndexPath *)indexPath {
    ApolloFBRow row = { ApolloFBRowHeading, 0 };
    NSInteger section = indexPath.section;
    if (ApolloFBIsListSection(section)) {
        NSInteger shown = _open[section] ? _itemCount[section] : 0;
        if (indexPath.row == 0) return row;
        if (indexPath.row <= shown) {
            row.kind = ApolloFBRowItem;
            row.item = indexPath.row - 1;
        } else {
            row.kind = ApolloFBRowAdd;
        }
        return row;
    }
    if (section == ApolloFBSectionListOrder) {
        row.kind = ApolloFBRowSort;
        return row;
    }
    switch (indexPath.row) {
        case 0: row.kind = ApolloFBRowTagMaster; break;
        case 1: row.kind = ApolloFBRowTagNSFW; break;
        case 2: row.kind = ApolloFBRowTagSpoiler; break;
        default: row.kind = ApolloFBRowTagOverrides; break;
    }
    return row;
}

// Where `row` of `section` sits now (the inverse of -rowAtIndexPath:). An item of
// a folded list answers with the list's heading.
- (NSIndexPath *)indexPathForRow:(ApolloFBRow)row inSection:(NSInteger)section {
    if (ApolloFBIsListSection(section)) {
        NSInteger shown = _open[section] ? _itemCount[section] : 0;
        if (row.kind == ApolloFBRowAdd) return [NSIndexPath indexPathForRow:shown + 1 inSection:section];
        if (row.kind == ApolloFBRowItem && row.item < shown) return [NSIndexPath indexPathForRow:row.item + 1 inSection:section];
        return [NSIndexPath indexPathForRow:0 inSection:section];
    }
    if (section != ApolloFBSectionTagFilters) return [NSIndexPath indexPathForRow:0 inSection:section];
    NSInteger index = _tagRowsShown ? MAX((NSInteger)0, MIN((NSInteger)3, (NSInteger)row.kind - ApolloFBRowTagMaster)) : 0;
    return [NSIndexPath indexPathForRow:index inSection:section];
}

- (NSIndexPath *)headingIndexPathForList:(NSInteger)section {
    return [NSIndexPath indexPathForRow:0 inSection:section];
}

- (NSArray<NSIndexPath *> *)itemIndexPathsForList:(NSInteger)section {
    NSMutableArray<NSIndexPath *> *paths = [NSMutableArray arrayWithCapacity:(NSUInteger)_itemCount[section]];
    for (NSInteger item = 0; item < _itemCount[section]; item++) {
        [paths addObject:[NSIndexPath indexPathForRow:item + 1 inSection:section]];
    }
    return paths;
}

- (BOOL)shouldHighlightRow:(ApolloFBRow)row inSection:(NSInteger)section editing:(BOOL)editing {
    switch (row.kind) {
        case ApolloFBRowHeading: return _itemCount[section] > 0;
        case ApolloFBRowAdd: return YES;
        case ApolloFBRowItem:
            if (editing) return NO; // the delete control is the only thing to tap
            return section != ApolloFBSectionNameFilters;
        case ApolloFBRowTagOverrides: return YES;
        default: return NO;
    }
}

#pragma mark Native rows

- (NSInteger)nativeItemCountInSection:(NSInteger)section {
    UIViewController *controller = self.controller;
    UITableView *table = self.table;
    if (!controller || !table || !ApolloFBIsNativeSection(section)) return 0;
    BOOL was = self.answeringNatively;
    self.answeringNatively = YES;
    NSInteger rows = 0;
    @try {
        rows = [(id<UITableViewDataSource>)controller tableView:table numberOfRowsInSection:section];
    } @finally {
        self.answeringNatively = was;
    }
    return MAX((NSInteger)0, rows - 1); // Apollo counts its Add row
}

// The account this screen lists subreddits and users for: the one picked from
// its title, else the app's current one (the choice Apollo's cellForRow makes).
- (id)listedAccountUser {
    UIViewController *controller = self.controller;
    id client = (controller ? ApolloObjectIvar(controller, "temporaryPostingAccount") : nil) ?: ApolloActiveAccountClient();
    return [client respondsToSelector:@selector(currentUser)] ? [client valueForKey:@"currentUser"] : nil;
}

// What Apollo's list holds right now, one title per native row in Apollo's
// order (see the header for where Apollo reads each list). Nil when the model
// is not shaped the way this was written against; the list then simply stays in
// Apollo's order.
- (NSArray<NSString *> *)nativeTitlesInSection:(NSInteger)section {
    if (section == ApolloFBSectionKeywords) {
        static NSString *const kKeywordsKey = @"KeywordFilters";
        if (!_groupDefaults) _groupDefaults = [[NSUserDefaults alloc] initWithSuiteName:@"group.com.christianselig.apollo"];
        NSArray<NSString *> *keywords = [_groupDefaults stringArrayForKey:kKeywordsKey];
        if (keywords.count == 0) keywords = [[NSUserDefaults standardUserDefaults] stringArrayForKey:kKeywordsKey];
        return keywords ?: @[];
    }
    id user = [self listedAccountUser];
    if (!user) return @[]; // signed out: Apollo shows both lists empty
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    if (section == ApolloFBSectionSubreddits) {
        for (NSString *list in @[@"filteredSubreddits", @"locallyFilteredSubreddits"]) {
            if (![user respondsToSelector:NSSelectorFromString(list)]) return nil;
            id names = [user valueForKey:list];
            if (names && ![names isKindOfClass:[NSArray class]]) return nil;
            for (id name in (NSArray *)names) {
                if (![name isKindOfClass:[NSString class]]) return nil;
                [titles addObject:name];
            }
        }
        return titles;
    }
    if (![user respondsToSelector:@selector(blockedUsers)]) return nil;
    id blocked = [user valueForKey:@"blockedUsers"];
    if (blocked && ![blocked isKindOfClass:[NSArray class]]) return nil;
    for (id entry in (NSArray *)blocked) {
        if (![entry isKindOfClass:[NSDictionary class]]) return nil;
        id name = ((NSDictionary *)entry)[@"name"];
        [titles addObject:[name isKindOfClass:[NSString class]] ? name : @""];
    }
    return titles;
}

// Called as the table takes this list's row count: remember the list the rows
// are being built from, and the order to show it in.
- (void)noteNativeListInSection:(NSInteger)section {
    NSArray<NSString *> *titles = [[self nativeTitlesInSection:section] copy];
    if (titles && (NSInteger)titles.count != _itemCount[section]) {
        // Our read of the model and Apollo's own count disagree: do not guess.
        if (!_nativeMismatchLogged[section]) {
            _nativeMismatchLogged[section] = YES;
            ApolloLog(@"[FiltersBlocks] %@: read %lu items where Apollo has %ld; leaving the list in Apollo's order",
                      ApolloFBListTitle(section), (unsigned long)titles.count, (long)_itemCount[section]);
        }
        titles = nil;
    }
    _nativeTitles[section] = titles;
    _nativeOrder[section] = (titles && sFilterListsSortAlphabetically) ? ApolloFilterListSortedOrder(titles) : nil;
}

// YES when Apollo's list is no longer the one the table's rows were built from.
// Apollo's lists only change together with a reloadData, except between the two
// answers of one refresh (blocked users lands, the reload waits for the filtered
// subreddits); a row taken from the old list could then be a different item.
- (BOOL)nativeListChangedInSection:(NSInteger)section {
    if ([self nativeItemCountInSection:section] != _itemCount[section]) return YES;
    NSArray<NSString *> *known = _nativeTitles[section];
    if (!known) return NO;
    NSArray<NSString *> *titles = [self nativeTitlesInSection:section];
    return !titles || ![titles isEqualToArray:known];
}

- (NSIndexPath *)nativeIndexPathForRow:(ApolloFBRow)row inSection:(NSInteger)section {
    BOOL changed = [self nativeListChangedInSection:section];
    if (changed) [self reloadSoon];
    if (row.kind == ApolloFBRowAdd) return [NSIndexPath indexPathForRow:[self nativeItemCountInSection:section] inSection:section];
    if (row.kind != ApolloFBRowItem || changed || row.item < 0 || row.item >= _itemCount[section]) return nil;
    NSArray<NSNumber *> *order = _nativeOrder[section];
    return [NSIndexPath indexPathForRow:order ? order[(NSUInteger)row.item].integerValue : row.item inSection:section];
}

- (NSIndexPath *)displayIndexPathForNativeIndexPath:(NSIndexPath *)nativeIndexPath {
    NSInteger section = nativeIndexPath.section;
    if (!ApolloFBIsNativeSection(section)) return nativeIndexPath;
    NSInteger shown = _open[section] ? _itemCount[section] : 0;
    if (nativeIndexPath.row >= _itemCount[section]) return [NSIndexPath indexPathForRow:shown + 1 inSection:section]; // Add
    if (!_open[section]) return nil;
    NSArray<NSNumber *> *order = _nativeOrder[section];
    NSUInteger item = order ? [order indexOfObject:@(nativeIndexPath.row)] : (NSUInteger)nativeIndexPath.row;
    return item == NSNotFound ? nil : [NSIndexPath indexPathForRow:(NSInteger)item + 1 inSection:section];
}

// A batch update while Apollo's lists are ahead of the table would not add up,
// so the caller reloads instead.
- (BOOL)nativeListsChangedSinceReload {
    for (NSInteger section = 0; section < kApolloFBNativeSectionCount; section++) {
        if ([self nativeListChangedInSection:section]) return YES;
    }
    return NO;
}

- (void)reloadSoon {
    if (_reloadScheduled) return;
    _reloadScheduled = YES;
    ApolloLog(@"[FiltersBlocks] a native list changed under the table; reloading");
    __weak __typeof__(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __typeof__(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_reloadScheduled = NO;
        [strongSelf.table reloadData];
    });
}

#pragma mark Cells

- (UIColor *)accentColor {
    return ApolloThemeAccentColor() ?: self.table.tintColor ?: [UIColor systemBlueColor];
}

- (UIColor *)secondaryTextColor {
    return ApolloThemeSettingsSecondaryTextColor() ?: [UIColor secondaryLabelColor];
}

// One place that sets everything a row of ours can vary, so a reused cell never
// keeps another row's state.
- (UITableViewCell *)cellWithID:(NSString *)reuseID atIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [self.table dequeueReusableCellWithIdentifier:reuseID forIndexPath:indexPath];
    cell.imageView.image = nil;
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.textLabel.textColor = ApolloSettingsPrimaryTextColor();
    cell.detailTextLabel.text = nil;
    cell.detailTextLabel.textColor = [self secondaryTextColor];
    cell.accessibilityTraits = UIAccessibilityTraitNone;
    cell.accessibilityValue = nil;
    cell.accessibilityHint = nil;
    [self setHeadingWeight:NO onCell:cell];
    // Rows that show what the user typed opt out of the British-spelling pass.
    ApolloSpellingSetExcluded(cell.textLabel, NO);
    return cell;
}

// Heading rows use the bold face of whatever font the row already has (Apollo's
// text size setting and a theme's custom font both come through the cell).
- (void)setHeadingWeight:(BOOL)heading onCell:(UITableViewCell *)cell {
    UIFont *font = cell.textLabel.font;
    if (!font) return;
    UIFontDescriptorSymbolicTraits traits = font.fontDescriptor.symbolicTraits;
    BOOL isBold = (traits & UIFontDescriptorTraitBold) != 0;
    if (isBold == heading) return;
    UIFontDescriptorSymbolicTraits wanted = heading ? (traits | UIFontDescriptorTraitBold) : (traits & ~UIFontDescriptorTraitBold);
    UIFontDescriptor *descriptor = [font.fontDescriptor fontDescriptorWithSymbolicTraits:wanted];
    if (descriptor) cell.textLabel.font = [UIFont fontWithDescriptor:descriptor size:font.pointSize];
}

// The heading's chevron: a glyph the size and tint of UIKit's own disclosure
// indicator, turned a quarter when the list is open. The accessory view is only
// as wide as the glyph, which is what puts it in line with the disclosure
// indicators of the rows under it (measured: within half a point of them); the
// glyph itself sits in a square view so turning it changes nothing around it.
- (UIView *)chevronAccessory {
    static const CGFloat kGlyphSide = 14.0;
    UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:14.0 weight:UIImageSymbolWeightSemibold];
    UIImageView *glyph = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.forward" withConfiguration:configuration]];
    glyph.tintColor = [UIColor tertiaryLabelColor];
    glyph.contentMode = UIViewContentModeCenter;
    glyph.bounds = CGRectMake(0.0, 0.0, kGlyphSide, kGlyphSide);
    CGFloat width = MAX((CGFloat)1.0, ceil(glyph.image.size.width));
    UIView *holder = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, width, kGlyphSide)];
    holder.tag = kApolloFBChevronTag;
    glyph.center = CGPointMake(width / 2.0, kGlyphSide / 2.0);
    [holder addSubview:glyph];
    return holder;
}

- (CGAffineTransform)chevronTransformForOpen:(BOOL)open {
    if (!open) return CGAffineTransformIdentity;
    BOOL rightToLeft = self.table.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    return CGAffineTransformMakeRotation(rightToLeft ? -(CGFloat)M_PI_2 : (CGFloat)M_PI_2);
}

- (void)configureHeadingCell:(UITableViewCell *)cell forList:(NSInteger)section {
    NSInteger count = _itemCount[section];
    BOOL open = _open[section];
    cell.textLabel.text = ApolloFBListTitle(section);
    [self setHeadingWeight:YES onCell:cell];
    cell.detailTextLabel.text = count > 0 ? [NSString stringWithFormat:@"%ld", (long)count] : nil;
    cell.selectionStyle = count > 0 ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    if (count > 0) {
        UIView *chevron = cell.accessoryView.tag == kApolloFBChevronTag ? cell.accessoryView : [self chevronAccessory];
        chevron.subviews.firstObject.transform = [self chevronTransformForOpen:open];
        cell.accessoryView = chevron;
    } else {
        cell.accessoryView = nil;
    }
    cell.accessibilityTraits = count > 0 ? (UIAccessibilityTraitHeader | UIAccessibilityTraitButton) : UIAccessibilityTraitHeader;
    cell.accessibilityValue = count > 0 ? [NSString stringWithFormat:@"%ld, %@", (long)count, open ? @"expanded" : @"collapsed"] : @"none";
    cell.accessibilityHint = count > 0 ? (open ? @"Double tap to hide the list." : @"Double tap to show the list.") : nil;
}

// The heading that is on screen, brought up to date in place (a row reload would
// flash it and re-lay-out the section's footer).
- (void)refreshHeadingForList:(NSInteger)section animated:(BOOL)animated {
    UITableViewCell *cell = [self.table cellForRowAtIndexPath:[self headingIndexPathForList:section]];
    if (!cell) return;
    UIView *glyph = cell.accessoryView.tag == kApolloFBChevronTag ? cell.accessoryView.subviews.firstObject : nil;
    CGAffineTransform from = glyph ? glyph.transform : CGAffineTransformIdentity;
    [self configureHeadingCell:cell forList:section];
    UIView *current = cell.accessoryView.tag == kApolloFBChevronTag ? cell.accessoryView.subviews.firstObject : nil;
    if (!animated || !glyph || current != glyph) return;
    CGAffineTransform to = current.transform;
    current.transform = from;
    [UIView animateWithDuration:0.25 delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseInOut
                     animations:^{ current.transform = to; } completion:nil];
}

- (UISwitch *)switchWithValue:(BOOL)on kind:(ApolloFBRowKind)kind {
    UISwitch *control = [[UISwitch alloc] init];
    control.on = on;
    control.tag = kind;
    SEL action = kind == ApolloFBRowSort ? @selector(sortSwitchChanged:) : @selector(tagSwitchChanged:);
    [control addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    return control;
}

- (UITableViewCell *)placeholderCellAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [self cellWithID:kApolloFBPlainCellID atIndexPath:indexPath];
    cell.textLabel.text = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (UITableViewCell *)cellForRow:(ApolloFBRow)row atIndexPath:(NSIndexPath *)indexPath {
    NSInteger section = indexPath.section;
    switch (row.kind) {
        case ApolloFBRowHeading: {
            UITableViewCell *cell = [self cellWithID:kApolloFBDetailCellID atIndexPath:indexPath];
            [self configureHeadingCell:cell forList:section];
            return cell;
        }
        case ApolloFBRowAdd: {
            UITableViewCell *cell = [self cellWithID:kApolloFBPlainCellID atIndexPath:indexPath];
            cell.textLabel.text = section == ApolloFBSectionSubredditFilters ? @"Add Subreddit Filter" : @"Add Word";
            cell.textLabel.textColor = [self accentColor];
            cell.accessibilityTraits = UIAccessibilityTraitButton;
            return cell;
        }
        case ApolloFBRowItem: {
            NSArray<NSString *> *titles = [self ownTitlesInSection:section];
            if ((NSUInteger)row.item >= titles.count) return [self placeholderCellAtIndexPath:indexPath];
            UITableViewCell *cell = [self cellWithID:kApolloFBPlainCellID atIndexPath:indexPath];
            ApolloSpellingSetExcluded(cell.textLabel, YES);
            cell.textLabel.text = titles[(NSUInteger)row.item];
            if (section == ApolloFBSectionSubredditFilters) {
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            } else {
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            }
            return cell;
        }
        case ApolloFBRowSort: {
            UITableViewCell *cell = [self cellWithID:kApolloFBPlainCellID atIndexPath:indexPath];
            cell.textLabel.text = @"Sort Alphabetically";
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.accessoryView = [self switchWithValue:sFilterListsSortAlphabetically kind:row.kind];
            return cell;
        }
        case ApolloFBRowTagMaster: {
            UITableViewCell *cell = [self cellWithID:kApolloFBPlainCellID atIndexPath:indexPath];
            cell.textLabel.text = @"Tag Filters";
            [self setHeadingWeight:YES onCell:cell];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.accessoryView = [self switchWithValue:sTagFilterEnabled kind:row.kind];
            return cell;
        }
        case ApolloFBRowTagNSFW:
        case ApolloFBRowTagSpoiler: {
            BOOL nsfw = row.kind == ApolloFBRowTagNSFW;
            UITableViewCell *cell = [self cellWithID:kApolloFBPlainCellID atIndexPath:indexPath];
            cell.textLabel.text = nsfw ? @"NSFW" : @"Spoiler";
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.accessoryView = [self switchWithValue:nsfw ? sTagFilterNSFW : sTagFilterSpoiler kind:row.kind];
            return cell;
        }
        case ApolloFBRowTagOverrides: {
            UITableViewCell *cell = [self cellWithID:kApolloFBDetailCellID atIndexPath:indexPath];
            NSUInteger count = [ApolloTagFilterStore overrideSubreddits].count;
            cell.textLabel.text = @"Customize by Subreddit";
            cell.detailTextLabel.text = count > 0 ? [NSString stringWithFormat:@"%lu", (unsigned long)count] : nil;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
    }
    return [self placeholderCellAtIndexPath:indexPath];
}

#pragma mark Updating the table

// `updates` inserts / deletes rows to match the state already set. Outside a
// window, or while Apollo's lists are ahead of the table, a plain reload gets to
// the same place. `completion` runs once the rows have settled.
- (void)performRowUpdates:(void (NS_NOESCAPE ^)(UITableView *table))updates
                 animated:(BOOL)animated
               completion:(void (^)(void))completion {
    UITableView *table = self.table;
    if (!table) return;
    BOOL behind = [self nativeListsChangedSinceReload];
    if (behind) ApolloLog(@"[FiltersBlocks] a native list changed since the last reload; reloading instead of a row update");
    if (!animated || !table.window || behind) {
        [table reloadData];
        [table layoutIfNeeded];
        if (completion) completion();
        return;
    }
    [table performBatchUpdates:^{ updates(table); } completion:^(__unused BOOL finished) {
        if (completion) completion();
    }];
}

// Brings every list whose items should now show / hide in line with its state.
- (void)applyOpenStatesAnimated:(BOOL)animated completion:(void (^)(void))completion {
    NSMutableArray<NSIndexPath *> *inserts = [NSMutableArray array];
    NSMutableArray<NSIndexPath *> *deletes = [NSMutableArray array];
    NSMutableIndexSet *changed = [NSMutableIndexSet indexSet];
    for (NSInteger section = 0; section < kApolloFBListSectionCount; section++) {
        BOOL open = [self resolvedOpenStateForList:section];
        if (open == _open[section]) continue;
        [(open ? inserts : deletes) addObjectsFromArray:[self itemIndexPathsForList:section]];
        _open[section] = open;
        [changed addIndex:(NSUInteger)section];
    }
    if (changed.count == 0) return;
    [self performRowUpdates:^(UITableView *table) {
        if (deletes.count) [table deleteRowsAtIndexPaths:deletes withRowAnimation:UITableViewRowAnimationFade];
        if (inserts.count) [table insertRowsAtIndexPaths:inserts withRowAnimation:UITableViewRowAnimationFade];
    } animated:animated completion:completion];
    [changed enumerateIndexesUsingBlock:^(NSUInteger section, BOOL *stop) {
        [self refreshHeadingForList:(NSInteger)section animated:animated];
    }];
}

// Lists opening or folding above the part of the screen the user is looking at
// (Edit opens every list, Done folds them again) would slide it away under them.
// Note the first row on screen, make the change, and put that row back where it was.
- (void)keepingFirstVisibleRowInPlace:(void (NS_NOESCAPE ^)(void))changes {
    UITableView *table = self.table;
    CGFloat offsetY = table.contentOffset.y;
    CGFloat visibleTop = offsetY + table.adjustedContentInset.top;
    NSIndexPath *anchor = nil;
    if (table.window && visibleTop > 0.5) { // at the very top the list simply stays at the top
        for (NSIndexPath *indexPath in [table.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)]) {
            if (CGRectGetMaxY([table rectForRowAtIndexPath:indexPath]) <= visibleTop) continue; // under the bars
            anchor = indexPath;
            break;
        }
    }
    if (!anchor) {
        changes();
        return;
    }
    ApolloFBRow row = [self rowAtIndexPath:anchor];
    NSInteger section = anchor.section;
    CGFloat anchorOffset = CGRectGetMinY([table rectForRowAtIndexPath:anchor]) - offsetY;
    changes();
    CGRect rect = [table rectForRowAtIndexPath:[self indexPathForRow:row inSection:section]];
    if (CGRectIsEmpty(rect)) return;
    UIEdgeInsets insets = table.adjustedContentInset;
    CGFloat minY = -insets.top;
    CGFloat maxY = MAX(minY, table.contentSize.height + insets.bottom - CGRectGetHeight(table.bounds));
    CGFloat target = MIN(MAX(CGRectGetMinY(rect) - anchorOffset, minY), maxY);
    if (fabs(target - table.contentOffset.y) >= 0.5) table.contentOffset = CGPointMake(table.contentOffset.x, target);
}

// After opening a list: bring as much of it on screen as fits, heading first.
// Called once the new rows are in, when the table's content is its full size
// (a list near the end has nowhere to scroll to before that).
- (void)revealList:(NSInteger)section {
    UITableView *table = self.table;
    if (!table.window || !_open[section]) return;
    CGRect top = [table rectForRowAtIndexPath:[self headingIndexPathForList:section]];
    CGRect bottom = [table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:_itemCount[section] + 1 inSection:section]];
    if (CGRectIsEmpty(top) || CGRectIsEmpty(bottom)) return;
    CGRect target = CGRectUnion(top, bottom);
    UIEdgeInsets insets = table.adjustedContentInset;
    CGFloat room = CGRectGetHeight(table.bounds) - insets.top - insets.bottom;
    if (room > 0.0 && CGRectGetHeight(target) > room) target.size.height = room;
    [table scrollRectToVisible:target animated:YES];
}

// The user is about to change this list (tapped its Add row, deleted an item):
// from now on its state is theirs, so the change itself can never fold the list
// under them (adding a sixth item to an open list of five).
- (void)userWillChangeList:(NSInteger)section {
    if (!ApolloFBIsListSection(section) || _expansion[section] != ApolloFBExpansionAuto) return;
    _expansion[section] = _itemCount[section] <= kApolloFBAutoExpandMaxItems ? ApolloFBExpansionOpen : ApolloFBExpansionFolded;
}

- (void)toggleList:(NSInteger)section {
    if (!ApolloFBIsListSection(section) || _itemCount[section] == 0) return;
    BOOL open = !_open[section];
    _expansion[section] = open ? ApolloFBExpansionOpen : ApolloFBExpansionFolded;
    _openedForEditing[section] = NO;
    void (^reveal)(void) = nil;
    if (open) {
        __weak __typeof__(self) weakSelf = self;
        reveal = ^{ [weakSelf revealList:section]; };
    }
    [self applyOpenStatesAnimated:YES completion:reveal];
}

// Edit shows a delete control on every item, so every list that has items opens.
// Done folds the ones Edit opened again, unless the user toggled them meanwhile.
- (void)editingDidChange:(BOOL)editing animated:(BOOL)animated {
    for (NSInteger section = 0; section < kApolloFBListSectionCount; section++) {
        if (editing) {
            if (_itemCount[section] == 0 || [self resolvedOpenStateForList:section]) continue;
            _expansionBeforeEditing[section] = _expansion[section];
            _openedForEditing[section] = YES;
            _expansion[section] = ApolloFBExpansionOpen;
        } else if (_openedForEditing[section]) {
            _openedForEditing[section] = NO;
            _expansion[section] = _expansionBeforeEditing[section];
        }
    }
    [self keepingFirstVisibleRowInPlace:^{
        [self applyOpenStatesAnimated:animated completion:nil];
    }];
}

// A change to one of our own lists: write through the store, then insert / delete
// just the rows that differ. Rows are told apart by what they show (unique, and
// sorted both before and after), so an entry added again with other capitals
// swaps its row for the new spelling.
- (void)changeOwnList:(NSInteger)section with:(void (NS_NOESCAPE ^)(void))write {
    NSArray<NSString *> *before = _open[section] ? [self ownTitlesInSection:section] : @[];
    _applyingOwnChange = YES;
    @try {
        write();
    } @finally {
        _applyingOwnChange = NO;
    }
    NSArray<NSString *> *titles = [self ownTitlesInSection:section];
    _itemCount[section] = (NSInteger)titles.count;
    _open[section] = [self resolvedOpenStateForList:section];
    NSArray<NSString *> *after = _open[section] ? titles : @[];

    NSMutableArray<NSIndexPath *> *deletes = [NSMutableArray array];
    NSMutableArray<NSIndexPath *> *inserts = [NSMutableArray array];
    [before enumerateObjectsUsingBlock:^(NSString *item, NSUInteger index, BOOL *stop) {
        if (![after containsObject:item]) [deletes addObject:[NSIndexPath indexPathForRow:(NSInteger)index + 1 inSection:section]];
    }];
    [after enumerateObjectsUsingBlock:^(NSString *item, NSUInteger index, BOOL *stop) {
        if (![before containsObject:item]) [inserts addObject:[NSIndexPath indexPathForRow:(NSInteger)index + 1 inSection:section]];
    }];
    if (deletes.count || inserts.count) {
        [self performRowUpdates:^(UITableView *table) {
            if (deletes.count) [table deleteRowsAtIndexPaths:deletes withRowAnimation:UITableViewRowAnimationAutomatic];
            if (inserts.count) [table insertRowsAtIndexPaths:inserts withRowAnimation:UITableViewRowAnimationAutomatic];
        } animated:YES completion:nil];
    }
    [self refreshHeadingForList:section animated:YES];
}

- (void)deleteOwnItem:(NSInteger)item inSection:(NSInteger)section {
    NSArray<NSString *> *items = [self ownItemsInSection:section];
    if (item < 0 || (NSUInteger)item >= items.count) return;
    NSString *value = items[(NSUInteger)item];
    [self userWillChangeList:section];
    [self changeOwnList:section with:^{
        if (section == ApolloFBSectionSubredditFilters) [ApolloPostFilterStore removeSubreddit:value];
        else [ApolloPostFilterStore removeNameSubstring:value];
    }];
}

#pragma mark Actions

- (void)push:(UIViewController *)viewController {
    UIViewController *controller = self.controller;
    if (controller.navigationController) {
        [controller.navigationController pushViewController:viewController animated:YES];
    } else {
        [controller presentViewController:[[UINavigationController alloc] initWithRootViewController:viewController] animated:YES completion:nil];
    }
}

- (void)openSubredditFilter:(NSString *)subreddit {
    [self push:[[ApolloSubredditFilterDetailViewController alloc] initWithSubreddit:subreddit]];
}

- (void)promptForSubredditFilter {
    UIViewController *controller = self.controller;
    if (!controller) return;
    __weak __typeof__(self) weakSelf = self;
    ApolloFilterPresentAddPrompt(controller, @"Add Subreddit Filter",
                                 @"Enter the subreddit, then add the keywords or post flairs to exclude in it.",
                                 @"Subreddit name", ^(NSString *text) {
        __typeof__(self) strongSelf = weakSelf;
        NSString *subreddit = [ApolloPostFilterStore normalizeSubreddit:text];
        if (!strongSelf || subreddit.length == 0) return;
        // As typed: that is the spelling the subreddit's row and screen show.
        [strongSelf changeOwnList:ApolloFBSectionSubredditFilters with:^{ [ApolloPostFilterStore ensureSubreddit:text]; }];
        [strongSelf openSubredditFilter:subreddit];
    });
}

- (void)promptForNameFilter {
    UIViewController *controller = self.controller;
    if (!controller) return;
    __weak __typeof__(self) weakSelf = self;
    ApolloFilterPresentAddPrompt(controller, @"Add Word",
                                 @"Subreddits whose name contains this word are excluded from feeds and search.",
                                 @"Word", ^(NSString *text) {
        [weakSelf changeOwnList:ApolloFBSectionNameFilters with:^{ [ApolloPostFilterStore addNameSubstring:text]; }];
    });
}

- (void)didSelectRow:(ApolloFBRow)row atIndexPath:(NSIndexPath *)indexPath {
    NSInteger section = indexPath.section;
    [self.table deselectRowAtIndexPath:indexPath animated:YES];
    switch (row.kind) {
        case ApolloFBRowHeading:
            [self toggleList:section];
            break;
        case ApolloFBRowAdd:
            [self userWillChangeList:section];
            if (section == ApolloFBSectionSubredditFilters) [self promptForSubredditFilter];
            else [self promptForNameFilter];
            break;
        case ApolloFBRowItem: {
            if (section != ApolloFBSectionSubredditFilters || self.table.isEditing) break;
            NSArray<NSString *> *subreddits = [self ownItemsInSection:section];
            if ((NSUInteger)row.item < subreddits.count) [self openSubredditFilter:subreddits[(NSUInteger)row.item]];
            break;
        }
        case ApolloFBRowTagOverrides: {
            TagFiltersViewController *overrides = [[TagFiltersViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
            overrides.overridesOnly = YES;
            [self push:overrides];
            break;
        }
        default:
            break;
    }
}

// Only where Apollo's three lists sit changes, so the table is rebuilt in place
// (every list keeps its open / folded state) with a short fade.
- (void)sortSwitchChanged:(UISwitch *)sender {
    if (sFilterListsSortAlphabetically == sender.on) return;
    sFilterListsSortAlphabetically = sender.on;
    [[NSUserDefaults standardUserDefaults] setBool:sender.on forKey:UDKeyFilterListsSortAlphabetically];
    ApolloLog(@"[FiltersBlocks] sort alphabetically: %d", (int)sender.on);
    UITableView *table = self.table;
    if (!table.window) {
        [table reloadData];
        return;
    }
    [UIView transitionWithView:table duration:0.2 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{
        [table reloadData];
        [table layoutIfNeeded];
    } completion:nil];
}

- (void)tagSwitchChanged:(UISwitch *)sender {
    _applyingOwnChange = YES;
    @try {
        switch ((ApolloFBRowKind)sender.tag) {
            case ApolloFBRowTagNSFW: [ApolloTagFilterStore setFiltersNSFW:sender.on]; break;
            case ApolloFBRowTagSpoiler: [ApolloTagFilterStore setFiltersSpoilers:sender.on]; break;
            default: [ApolloTagFilterStore setEnabled:sender.on]; break;
        }
    } @finally {
        _applyingOwnChange = NO;
    }
    if (sender.tag != ApolloFBRowTagMaster || _tagRowsShown == sTagFilterEnabled) return;
    // The rows under the master switch exist only while it is on.
    _tagRowsShown = sTagFilterEnabled;
    BOOL show = _tagRowsShown;
    NSMutableArray<NSIndexPath *> *rows = [NSMutableArray array];
    for (NSInteger index = 1; index <= 3; index++) [rows addObject:[NSIndexPath indexPathForRow:index inSection:ApolloFBSectionTagFilters]];
    [self performRowUpdates:^(UITableView *table) {
        if (show) [table insertRowsAtIndexPaths:rows withRowAnimation:UITableViewRowAnimationFade];
        else [table deleteRowsAtIndexPaths:rows withRowAnimation:UITableViewRowAnimationFade];
    } animated:YES completion:nil];
}

@end

#pragma mark - Attaching to the controller

static const void *kApolloFBScreenKey = &kApolloFBScreenKey;

static ApolloFBScreen *ApolloFBScreenFor(id controller) {
    return objc_getAssociatedObject(controller, kApolloFBScreenKey);
}

// Called from numberOfSectionsInTableView:, the first data-source call of every
// reload (the controller is a plain UIViewController with no -tableView, so the
// table UIKit hands us is the one to keep). Attaches only to the layout this
// file was written against; anything else is left to Apollo untouched.
static ApolloFBScreen *ApolloFBScreenAttach(UIViewController *controller, UITableView *tableView, NSInteger nativeSections) {
    ApolloFBScreen *screen = ApolloFBScreenFor(controller);
    if (screen) return screen;
    if (nativeSections != kApolloFBNativeSectionCount || ![tableView isKindOfClass:[UITableView class]]) {
        static BOOL logged;
        if (!logged) {
            logged = YES;
            ApolloLog(@"[FiltersBlocks] NOT attached: native screen has %ld sections (expected %ld); leaving it stock",
                      (long)nativeSections, (long)kApolloFBNativeSectionCount);
        }
        return nil;
    }
    screen = [[ApolloFBScreen alloc] initWithController:controller table:tableView];
    objc_setAssociatedObject(controller, kApolloFBScreenKey, screen, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return screen;
}

// Apollo's own footer view with our text in it, so our footers size, wrap and
// theme exactly like the native ones. Nil when the view is not the label-holding
// ApolloHeaderFooterView this was written against: no footer beats the wrong text.
static UIView *ApolloFBOwnFooter(UIView *nativeFooter, NSString *text) {
    for (UIView *view in nativeFooter.subviews) {
        if (![view isKindOfClass:[UILabel class]]) continue;
        ((UILabel *)view).text = text;
        [nativeFooter setNeedsLayout];
        return nativeFooter;
    }
    static BOOL logged;
    if (!logged) {
        logged = YES;
        ApolloLog(@"[FiltersBlocks] native footer %@ has no label; our footer text is left out", NSStringFromClass(nativeFooter.class));
    }
    return nil;
}

// Left to itself the table sizes these footers (Apollo's own plain views, not
// UITableViewHeaderFooterView) for its full width and then lays them out at the
// narrower inset-grouped width, so a footer that wraps one line more there spills
// over whatever comes next. Stock Apollo hides that under the next section's
// header label; with no header labels the footer has to be measured properly.
static CGFloat ApolloFBFooterHeight(UITableView *tableView, UIView *footer) {
    UIEdgeInsets margins = tableView.layoutMargins;
    CGFloat width = CGRectGetWidth(tableView.bounds) - margins.left - margins.right;
    if (!footer || width <= 0.0) return UITableViewAutomaticDimension;
    return ceil([footer sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height);
}

#pragma mark - Hook

%hook _TtC6Apollo29SettingsFiltersViewController

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    NSInteger native = %orig;
    return ApolloFBScreenAttach(self, tableView, native) ? ApolloFBSectionCount : native;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    ApolloFBScreen *screen = ApolloFBScreenFor(self);
    if (!screen || screen.answeringNatively) return %orig;
    if (!ApolloFBIsNativeSection(section)) return [screen displayRowCountForOwnSection:section];
    return [screen displayRowCountForList:section itemCount:%orig - 1]; // Apollo counts its Add row
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    ApolloFBScreen *screen = ApolloFBScreenFor(self);
    UITableViewCell *cell = nil;
    if (!screen) {
        cell = %orig;
    } else {
        ApolloFBRow row = [screen rowAtIndexPath:indexPath];
        NSIndexPath *native = nil;
        if (!ApolloFBIsNativeSection(indexPath.section) || row.kind == ApolloFBRowHeading) {
            cell = [screen cellForRow:row atIndexPath:indexPath];
        } else if (!(native = [screen nativeIndexPathForRow:row inSection:indexPath.section])) {
            cell = [screen placeholderCellAtIndexPath:indexPath];
        } else {
            screen.activeDisplayIndexPath = indexPath;
            @try {
                cell = %orig((UITableView *)screen.facade, native);
            } @finally {
                screen.activeDisplayIndexPath = nil;
            }
        }
    }
    ApolloNewSettingsDecorateCell(tableView, cell, ApolloNewSettingsScreenTitle((UIViewController *)self));
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    ApolloFBScreen *screen = ApolloFBScreenFor(self);
    if (!screen) { %orig; return; }
    ApolloFBRow row = [screen rowAtIndexPath:indexPath];
    if (!ApolloFBIsNativeSection(indexPath.section) || row.kind == ApolloFBRowHeading) {
        [screen didSelectRow:row atIndexPath:indexPath];
        return;
    }
    NSIndexPath *native = (row.kind == ApolloFBRowItem && tableView.isEditing) ? nil
        : [screen nativeIndexPathForRow:row inSection:indexPath.section];
    if (!native) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        return;
    }
    if (row.kind == ApolloFBRowAdd) [screen userWillChangeList:indexPath.section];
    screen.activeDisplayIndexPath = indexPath;
    @try {
        %orig((UITableView *)screen.facade, native);
    } @finally {
        screen.activeDisplayIndexPath = nil;
    }
}

%new
- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath {
    ApolloFBScreen *screen = ApolloFBScreenFor(self);
    if (!screen) return YES;
    return [screen shouldHighlightRow:[screen rowAtIndexPath:indexPath] inSection:indexPath.section editing:tableView.isEditing];
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    ApolloFBScreen *screen = ApolloFBScreenFor(self);
    if (!screen) return %orig;
    ApolloFBRow row = [screen rowAtIndexPath:indexPath];
    if (row.kind != ApolloFBRowItem) return NO; // headings, Add rows, the Tag Filters rows
    if (!ApolloFBIsNativeSection(indexPath.section)) return YES;
    NSIndexPath *native = [screen nativeIndexPathForRow:row inSection:indexPath.section];
    return native ? %orig((UITableView *)screen.facade, native) : NO;
}

- (BOOL)tableView:(UITableView *)tableView canMoveRowAtIndexPath:(NSIndexPath *)indexPath {
    return ApolloFBScreenFor(self) ? NO : %orig; // Apollo's answer is NO for every row too
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    ApolloFBScreen *screen = ApolloFBScreenFor(self);
    if (!screen) { %orig; return; }
    ApolloFBRow row = [screen rowAtIndexPath:indexPath];
    if (row.kind != ApolloFBRowItem || editingStyle != UITableViewCellEditingStyleDelete) return;
    if (!ApolloFBIsNativeSection(indexPath.section)) {
        [screen deleteOwnItem:row.item inSection:indexPath.section];
        return;
    }
    NSIndexPath *native = [screen nativeIndexPathForRow:row inSection:indexPath.section];
    if (!native) return;
    [screen userWillChangeList:indexPath.section];
    // Apollo removes the item (keywords at once, a subreddit / user when Reddit
    // answers) and reloads the table through the facade.
    %orig((UITableView *)screen.facade, editingStyle, native);
}

- (NSString *)tableView:(UITableView *)tableView titleForDeleteConfirmationButtonForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (!ApolloFBScreenFor(self) || ApolloFBIsNativeSection(indexPath.section)) return %orig; // by section only
    return @"Delete";
}

// No section has a header label any more (each list's first row is its heading),
// so the header is only the gap between one section and the next.
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    if (!ApolloFBScreenFor(self)) return %orig;
    return [[UIView alloc] initWithFrame:CGRectZero];
}

%new
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return ApolloFBScreenFor(self) ? kApolloFBSectionSpacing : tableView.sectionHeaderHeight;
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    // Apollo builds a fresh footer view on every call, so these are ours to relabel.
    if (ApolloFBScreenFor(self) && section == ApolloFBSectionSubreddits) {
        UIView *footer = %orig;
        return ApolloFBOwnFooter(footer, ApolloFBOwnFooterText(section)) ?: footer;
    }
    if (!ApolloFBScreenFor(self) || ApolloFBIsNativeSection(section)) return %orig;
    return ApolloFBOwnFooter(%orig(tableView, ApolloFBSectionKeywords), ApolloFBOwnFooterText(section));
}

%new
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    if (!ApolloFBScreenFor(self)) return tableView.sectionFooterHeight;
    return ApolloFBFooterHeight(tableView, [self tableView:tableView viewForFooterInSection:section]);
}

- (void)setEditing:(BOOL)editing animated:(BOOL)animated {
    %orig;
    [ApolloFBScreenFor(self) editingDidChange:editing animated:animated];
}

%end

%ctor {
    Class filtersClass = objc_getClass("_TtC6Apollo29SettingsFiltersViewController");
    if (!filtersClass) {
        ApolloLog(@"[FiltersBlocks] hooks NOT installed: SettingsFiltersViewController is missing");
        return;
    }
    %init(_TtC6Apollo29SettingsFiltersViewController = filtersClass);
    ApolloLog(@"[FiltersBlocks] hook installed (collapsible lists on Filters & Blocks)");
}
