#import "settings/ApolloSettingsSearch.h"

#import <objc/runtime.h>
#import <string.h>

#import "ApolloCommon.h"
#import "localization/ApolloAppLanguage.h"
#import "ApolloState.h"
#import "ApolloDuoRail.h"
#import "ApolloSpelling.h"
#import "ApolloWebJSON.h"
#import "ApolloWhatsNew.h"
#import "settings/ApolloSettingsForm.h"
#import "settings/ApolloSettingsRouter.h"
#import "settings/ApolloSetupAssistant.h"
#import "settings/ApolloSettingsSearchNativeIndex.h"
#import "settings/ApolloSettingsTableViewController.h"

#pragma mark - Entry model

// One searchable row. Exactly one of routeId/nativePath is set:
//  - routeId: a Reborn screen (push via the route registry); rowTitle, when
//    set, is the row to scroll to and flash after the push.
//  - nativePath: labels of the rows to tap through from the Settings root
//    (empty = the root itself); rowTitle is the final row, either tapped
//    (pushesFinalRow, i.e. it discloses a screen) or scrolled to and flashed.
@interface ApolloSettingsSearchEntry : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *breadcrumb;
@property (nonatomic, copy) NSString *routeId;
@property (nonatomic, copy) NSArray<NSString *> *nativePath;
@property (nonatomic, copy) NSString *rowTitle;
@property (nonatomic, assign) BOOL pushesFinalRow;
// Native-style icon tile shown at the leading edge of the result row. Captured
// live from the real cell where the row has one, else inherited from the
// parent screen (see the icon resolution pass in the index build).
@property (nonatomic, strong) UIImage *iconImage;
@end

@implementation ApolloSettingsSearchEntry
@end

#pragma mark - Table scanning helpers

// First UILabel text in a view tree (fallback for custom cells whose title
// doesn't live in textLabel).
static NSString *ApolloSearchFirstLabelText(UIView *view) {
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) {
            NSString *text = ((UILabel *)sub).text;
            if (text.length > 0) return text;
        }
        NSString *nested = ApolloSearchFirstLabelText(sub);
        if (nested) return nested;
    }
    return nil;
}

static NSString *ApolloSearchTitleOfCell(UITableViewCell *cell) {
    NSString *title = cell.textLabel.text;
    if (title.length > 0) return title;
    return ApolloSearchFirstLabelText(cell.contentView);
}

static UITableView *ApolloSearchTableInView(UIView *view) {
    if ([view isKindOfClass:[UITableView class]]) return (UITableView *)view;
    for (UIView *subview in view.subviews) {
        UITableView *table = ApolloSearchTableInView(subview);
        if (table) return table;
    }
    return nil;
}

// The table view backing a settings screen: UITableViewController's own, a
// "tableView" ivar (the pattern Apollo's Swift VCs and ours both use), or the
// first UITableView anywhere in the view tree. Apollo's root table is nested
// under container views on newer UIKit, so checking direct children only made
// the search-results controller miss its theme donor and fall back to black.
static UITableView *ApolloSearchTableInViewController(UIViewController *vc) {
    if ([vc isKindOfClass:[UITableViewController class]]) return ((UITableViewController *)vc).tableView;
    Ivar ivar = class_getInstanceVariable([vc class], "tableView");
    if (ivar) {
        id value = object_getIvar(vc, ivar);
        if ([value isKindOfClass:[UITableView class]]) return value;
    }
    return ApolloSearchTableInView(vc.view);
}

// Visit every row the table's dataSource currently serves (display space, so
// remapped/hidden native rows and conditional form rows come out exactly as
// the user would see them).
static void ApolloSearchScanTable(UITableView *table,
                                  void (^visit)(NSIndexPath *indexPath, NSString *title, NSString *header, BOOL disclosure, UIImage *icon)) {
    id<UITableViewDataSource> dataSource = table.dataSource;
    if (!dataSource) return;

    NSInteger sections = 1;
    if ([dataSource respondsToSelector:@selector(numberOfSectionsInTableView:)]) {
        sections = [dataSource numberOfSectionsInTableView:table];
    }
    for (NSInteger s = 0; s < sections; s++) {
        NSString *header = nil;
        if ([dataSource respondsToSelector:@selector(tableView:titleForHeaderInSection:)]) {
            header = [dataSource tableView:table titleForHeaderInSection:s];
        }
        NSInteger rows = [dataSource tableView:table numberOfRowsInSection:s];
        for (NSInteger r = 0; r < rows; r++) {
            NSIndexPath *indexPath = [NSIndexPath indexPathForRow:r inSection:s];
            UITableViewCell *cell = nil;
            @try {
                cell = [dataSource tableView:table cellForRowAtIndexPath:indexPath];
            } @catch (NSException *exception) {
                ApolloLogError(@"[SettingsSearch] scan threw at %ld.%ld: %@", (long)s, (long)r, exception);
                continue;
            }
            if (!cell) continue;
            NSString *title = ApolloSearchTitleOfCell(cell);
            if (title.length == 0) continue;
            visit(indexPath, title, header, cell.accessoryType == UITableViewCellAccessoryDisclosureIndicator, cell.imageView.image);
        }
    }
}

static NSString *ApolloSearchCanonicalRowTitle(NSString *title) {
    NSString *trimmed = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    // The crawl snapshot names this row "Passcode". Native Settings includes
    // the device's biometric sensor in its label; all three open the same page.
    if ([trimmed caseInsensitiveCompare:@"Touch ID & Passcode"] == NSOrderedSame ||
        [trimmed caseInsensitiveCompare:@"Face ID & Passcode"] == NSOrderedSame) return @"Passcode";
    return trimmed;
}

// Find a row by its user-visible title, in display space. Trimmed,
// case-insensitive compare — labels sometimes carry stray whitespace.
static NSIndexPath *ApolloSearchFindRowTitled(UITableView *table, NSString *title) {
    __block NSIndexPath *found = nil;
    // Rows display British spelling when that style is picked; entry titles are written American.
    NSString *wanted = ApolloSearchCanonicalRowTitle(ApolloSpellingApply(title));
    ApolloSearchScanTable(table, ^(NSIndexPath *indexPath, NSString *rowTitle, __unused NSString *header, __unused BOOL disclosure, __unused UIImage *icon) {
        if (found) return;
        NSString *trimmed = ApolloSearchCanonicalRowTitle(rowTitle);
        if ([trimmed compare:wanted options:NSCaseInsensitiveSearch] == NSOrderedSame) found = indexPath;
    });
    return found;
}

#pragma mark - Result icons

// Native settings sections aren't scanned live (they come from the static
// snapshot), so their icons are mapped here — mirroring Apollo's own root icons
// (ApolloRootSettingsIconForTitle) plus the Reborn hub — and rendered in the
// same tile style the Reborn cells use, so the result list reads as one set.
static UIImage *ApolloSearchMappedIconTile(NSString *title, UITraitCollection *traits) {
    static NSDictionary<NSString *, NSArray *> *map; // title.lower -> @[symbol, UIColor]
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"general":            @[ @"gearshape.fill",   UIColor.systemGrayColor ],
            @"appearance":         @[ @"paintbrush.fill",  UIColor.systemBlueColor ],
            @"notifications":      @[ @"bell.fill",        UIColor.systemRedColor ],
            @"passcode":           @[ @"lock.fill",        UIColor.systemPinkColor ],
            @"face id & passcode": @[ @"lock.fill",        UIColor.systemPinkColor ],
            @"filters & blocks":   @[ @"nosign",           UIColor.systemGreenColor ],
            @"gestures":           @[ @"hand.tap.fill",    UIColor.systemIndigoColor ],
            @"about":              @[ @"info.circle.fill", UIColor.systemGray2Color ],
            @"apollo ultra":       @[ @"star.circle.fill", UIColor.systemOrangeColor ],
            @"apollo reborn":      @[ @"key.fill",         UIColor.systemTealColor ],
        };
    });
    NSArray *meta = title.length ? map[title.lowercaseString] : nil;
    return meta ? ApolloSettingsIconTileImage(meta[0], meta[1], traits) : nil;
}

#pragma mark - Index build

static NSArray<ApolloSettingsSearchEntry *> *ApolloSettingsSearchBuildIndex(UITraitCollection *traits) {
    NSMutableArray<ApolloSettingsSearchEntry *> *entries = [NSMutableArray array];
    // title.lower -> the icon tile the row renders in the real settings UI,
    // captured live while scanning (covers every Reborn hub/screen row that has
    // one). Parent lookups resolve against this too.
    NSMutableDictionary<NSString *, UIImage *> *iconByTitle = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *registeredScreenTitles = [NSMutableSet set];
    for (NSString *routeId in ApolloSettingsRouteIds()) {
        NSString *title = ApolloSettingsRouteTitle(routeId).lowercaseString;
        if (title.length > 0) [registeredScreenTitles addObject:title];
    }

    // Reborn screens: scanned live so the index always reflects the rows a
    // user would actually find (conditional rows appear/disappear with their
    // flags). Instantiating + loading a screen runs its viewDidLoad, which for
    // these VCs is model construction plus at most a cache-priming request.
    for (NSString *routeId in ApolloSettingsRouteIds()) {
        NSString *screenTitle = ApolloSettingsRouteTitle(routeId);

        ApolloSettingsSearchEntry *screen = [[ApolloSettingsSearchEntry alloc] init];
        screen.title = screenTitle;
        screen.breadcrumb = ApolloSettingsRouteBreadcrumb(routeId) ?: @"Apollo Reborn";
        screen.routeId = routeId;
        [entries addObject:screen];

        UIViewController *vc = ApolloSettingsRouteInstantiate(routeId);
        @try {
            [vc loadViewIfNeeded];
        } @catch (NSException *exception) {
            ApolloLogError(@"[SettingsSearch] load of '%@' threw: %@", routeId, exception);
            continue;
        }
        UITableView *table = ApolloSearchTableInViewController(vc);
        if (!table) continue;

        ApolloSearchScanTable(table, ^(__unused NSIndexPath *indexPath, NSString *title, NSString *header, BOOL disclosure, UIImage *icon) {
            // Record the row's real icon first — even for rows we won't add as
            // their own entry (a disclosure that's a registered destination),
            // because that's exactly where a screen's parent icon lives (e.g.
            // the hub's "Translation" row supplies the Translation screen icon).
            if (icon && title.length && !iconByTitle[title.lowercaseString]) {
                iconByTitle[title.lowercaseString] = icon;
            }
            if ([title compare:screenTitle options:NSCaseInsensitiveSearch] == NSOrderedSame) return;
            // A disclosure whose title is itself a registered destination is
            // already represented by that destination's screen entry. Keeping
            // both produces duplicate-looking results, and the weaker copy
            // merely opens the parent screen and flashes its disclosure row.
            if (disclosure && [registeredScreenTitles containsObject:title.lowercaseString]) return;
            ApolloSettingsSearchEntry *entry = [[ApolloSettingsSearchEntry alloc] init];
            entry.title = title;
            entry.breadcrumb = header.length > 0
                ? [NSString stringWithFormat:@"%@ → %@", screenTitle, header]
                : screenTitle;
            entry.routeId = routeId;
            entry.rowTitle = title;
            entry.iconImage = icon; // own icon if the row has one; else resolved below
            [entries addObject:entry];
        });
    }

    // Native rows: the generated crawl snapshot (see the header's provenance
    // note). Navigation is label-matched at selection time, so a moved row
    // degrades to "lands on its screen", never a wrong tap.
    for (NSArray *row in ApolloSettingsSearchNativeRows()) {
        if (ApolloDuoDeviceDetected() && [row[0] isEqualToString:@"Pixel Pals"]) continue;
        // Reborn replaces this dead Apollo row with its Translation disclosure
        // in General → Other. Keeping the snapshot entry would return a result
        // that can no longer be found or flashed after navigation.
        if ([row[0] isEqualToString:@"Always Offer Translate"]) continue;
        // Reborn hides these native General → Other rows and relocates them
        // onto its own screens (Open in App / Interface) against the same
        // native keys — see ApolloSettingsNativeInjections.xm. The moved rows
        // are indexed from the live Reborn screen crawl above, so the snapshot
        // entries would navigate to a row that no longer exists.
        if ([row[0] isEqualToString:@"Open Links in"]) continue;
        if ([row[0] isEqualToString:@"Open Videos in YouTube App"]) continue;
        if ([row[0] isEqualToString:@"Hide Username on Tab Bar"]) continue;
        if ([row[0] isEqualToString:@"Hide Bars on Scroll"]) continue;
        // Reborn owns the prominent Feature Requests entry (Apollo Reborn →
        // About → Fider board), already indexed from the live Reborn crawl.
        // The native About row now just opens a new-vs-archived chooser, so a
        // second "Feature Requests" result would look like a duplicate.
        if ([row[0] isEqualToString:@"Feature Requests"]) continue;
        ApolloSettingsSearchEntry *entry = [[ApolloSettingsSearchEntry alloc] init];
        entry.title = row[0];
        entry.breadcrumb = row[1];
        NSString *path = row[2];
        entry.nativePath = path.length > 0 ? [path componentsSeparatedByString:@"|"] : @[];
        entry.rowTitle = row[0];
        entry.pushesFinalRow = [row[3] boolValue];
        [entries addObject:entry];
    }

    // The tweak's What's New row on the Settings root (ApolloSettings.xm). As a row that is tapped
    // (it opens the sheet) it ranks above About's What's New, which shows Apollo's old notes.
    if (ApolloWhatsNewAvailable()) {
        ApolloSettingsSearchEntry *whatsNew = [[ApolloSettingsSearchEntry alloc] init];
        whatsNew.title = @"What's New";
        whatsNew.breadcrumb = @"Settings";
        whatsNew.nativePath = @[];
        whatsNew.rowTitle = @"What's New";
        whatsNew.pushesFinalRow = YES;
        whatsNew.iconImage = ApolloSettingsIconTileImage(@"megaphone.fill", UIColor.systemBlueColor, traits);
        [entries addObject:whatsNew];
    }

    // Runtime-injected leaf rows do not exist in the generated native crawl.
    // Disclosure injections are already represented by router entries above;
    // the switches appended to Apollo's Appearance sections (Color Flairs,
    // Bold Post Titles) have no dedicated screen/route, so index them here.
    ApolloSettingsSearchEntry *colorFlairs = [[ApolloSettingsSearchEntry alloc] init];
    colorFlairs.title = @"Color Flairs";
    colorFlairs.breadcrumb = @"Appearance → Flair";
    colorFlairs.nativePath = @[ @"Appearance" ];
    colorFlairs.rowTitle = @"Color Flairs";
    [entries addObject:colorFlairs];
    ApolloSettingsSearchEntry *boldPostTitles = [[ApolloSettingsSearchEntry alloc] init];
    boldPostTitles.title = @"Bold Post Titles";
    boldPostTitles.breadcrumb = @"Appearance → Posts";
    boldPostTitles.nativePath = @[ @"Appearance" ];
    boldPostTitles.rowTitle = @"Bold Post Titles";
    [entries addObject:boldPostTitles];
    ApolloSettingsSearchEntry *iconTheme = [[ApolloSettingsSearchEntry alloc] init];
    iconTheme.title = @"Settings Icon Theme";
    iconTheme.breadcrumb = @"Appearance → Other";
    iconTheme.nativePath = @[ @"Appearance" ];
    iconTheme.rowTitle = @"Settings Icon Theme";
    [entries addObject:iconTheme];

    // Injected beside Apollo's native jump-button controls, so this does not
    // appear in either the generated native snapshot or a Reborn form crawl.
    ApolloSettingsSearchEntry *commentNavigator = [[ApolloSettingsSearchEntry alloc] init];
    commentNavigator.title = @"Jump Button Navigation";
    commentNavigator.breadcrumb = @"General → Comments";
    commentNavigator.nativePath = @[ @"General" ];
    commentNavigator.rowTitle = @"Jump Button Navigation";
    [entries addObject:commentNavigator];

    // Appended to Apollo's native Mark Read / Hiding Posts screen (ApolloStickiedMarkRead.xm).
    ApolloSettingsSearchEntry *stickiedMarkRead = [[ApolloSettingsSearchEntry alloc] init];
    stickiedMarkRead.title = @"Mark Stickied Posts Read";
    stickiedMarkRead.breadcrumb = @"General → Mark Read / Hiding Posts";
    stickiedMarkRead.nativePath = @[ @"General", @"Mark Read / Hiding Posts" ];
    stickiedMarkRead.rowTitle = @"Mark Stickied Posts Read";
    [entries addObject:stickiedMarkRead];

    // Appended to Mark Read / Hiding Posts by ApolloShowHiddenPostsSettings.xm,
    // which leaves the section out for API-key-free accounts.
    for (NSString *title in ApolloWebJSONHasUsableSession() ? @[] : @[ @"Show Hidden Posts", @"Remember Per Subreddit" ]) {
        ApolloSettingsSearchEntry *entry = [[ApolloSettingsSearchEntry alloc] init];
        entry.title = title;
        entry.breadcrumb = @"General → Mark Read / Hiding Posts → Subreddit Feeds";
        entry.nativePath = @[ @"General", @"Mark Read / Hiding Posts" ];
        entry.rowTitle = title;
        [entries addObject:entry];
    }

    // Resolve a leading icon for every result so the list is visually uniform:
    //   own row icon (captured above) → the parent screen/section's icon (by
    //   breadcrumb) → a neutral generic. Parent lookup consults both the live
    //   capture and the native map.
    UIImage *(^lookup)(NSString *) = ^UIImage *(NSString *name) {
        if (name.length == 0) return nil;
        return iconByTitle[name.lowercaseString] ?: ApolloSearchMappedIconTile(name, traits);
    };
    UIImage *generic = ApolloSettingsIconTileImage(@"magnifyingglass", UIColor.systemGray2Color, traits);
    for (ApolloSettingsSearchEntry *entry in entries) {
        if (entry.iconImage) continue;
        UIImage *icon = lookup(entry.title);              // the row/screen's own icon
        if (!icon && entry.breadcrumb.length) {
            NSArray<NSString *> *crumbs = [entry.breadcrumb componentsSeparatedByString:@" → "];
            icon = lookup(crumbs.firstObject);            // top-level parent (General, Apollo Reborn, …)
            if (!icon && crumbs.count > 1) icon = lookup(crumbs.lastObject); // nearest parent
        }
        entry.iconImage = icon ?: generic;
    }

    return entries;
}

#pragma mark - Matching

// Fold punctuation/diacritics to spaces once per comparison. Settings names
// contain hyphens, ampersands and curly punctuation, and users should not need
// to type those exactly ("pip" and acronym matching are handled below).
static NSString *ApolloSearchNormalized(NSString *string) {
    NSString *folded = [[string ?: @"" stringByFoldingWithOptions:NSDiacriticInsensitiveSearch
                                                            locale:NSLocale.currentLocale] lowercaseString];
    NSMutableString *result = [NSMutableString stringWithCapacity:folded.length];
    BOOL lastWasSpace = YES;
    for (NSUInteger i = 0; i < folded.length; i++) {
        unichar c = [folded characterAtIndex:i];
        if ([NSCharacterSet.alphanumericCharacterSet characterIsMember:c]) {
            [result appendFormat:@"%C", c];
            lastWasSpace = NO;
        } else if (!lastWasSpace) {
            [result appendString:@" "];
            lastWasSpace = YES;
        }
    }
    if ([result hasSuffix:@" "]) [result deleteCharactersInRange:NSMakeRange(result.length - 1, 1)];
    return result;
}

static NSArray<NSString *> *ApolloSearchWords(NSString *normalized) {
    if (normalized.length == 0) return @[];
    return [normalized componentsSeparatedByString:@" "];
}

// Bounded Levenshtein distance. We only accept one typo for normal-sized
// words, so abandon a row as soon as its cheapest candidate exceeds the cap.
// The search index is only a few hundred entries, but this keeps each keypress
// predictably cheap and avoids broad/noisy fuzzy results for short queries.
static NSUInteger ApolloSearchEditDistanceAtMost(NSString *a, NSString *b, NSUInteger limit) {
    if (a.length > b.length + limit || b.length > a.length + limit) return limit + 1;
    NSUInteger previous[b.length + 1], current[b.length + 1];
    for (NSUInteger j = 0; j <= b.length; j++) previous[j] = j;
    for (NSUInteger i = 1; i <= a.length; i++) {
        current[0] = i;
        NSUInteger rowMin = current[0];
        unichar ac = [a characterAtIndex:i - 1];
        for (NSUInteger j = 1; j <= b.length; j++) {
            NSUInteger substitution = previous[j - 1] + (ac == [b characterAtIndex:j - 1] ? 0 : 1);
            current[j] = MIN(MIN(previous[j] + 1, current[j - 1] + 1), substitution);
            rowMin = MIN(rowMin, current[j]);
        }
        if (rowMin > limit) return limit + 1;
        memcpy(previous, current, sizeof(NSUInteger) * (b.length + 1));
    }
    return previous[b.length];
}

static BOOL ApolloSearchTokenFuzzyMatchesWord(NSString *token, NSString *word) {
    if (token.length < 4 || word.length < 4) return NO;
    if ([word hasPrefix:token] || [token hasPrefix:word]) return YES;
    return ApolloSearchEditDistanceAtMost(token, word, 1) <= 1;
}

// The keyboard types a curly apostrophe (Smart Punctuation) and row titles use either kind.
static NSString *ApolloSearchStraightApostrophes(NSString *string) {
    return [string stringByReplacingOccurrencesOfString:@"\u2019" withString:@"'"];
}

static NSInteger ApolloSearchScoreText(ApolloSettingsSearchEntry *entry, NSString *title, NSString *breadcrumb, NSString *query) {
    static NSStringCompareOptions const opts = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
    title = ApolloSearchStraightApostrophes(title);

    NSInteger score = -1;
    if ([title rangeOfString:query options:opts | NSAnchoredSearch].location != NSNotFound) {
        score = 100;
    } else {
        NSRange inTitle = [title rangeOfString:query options:opts];
        if (inTitle.location != NSNotFound) {
            // Word-boundary prefix ranks above a mid-word hit.
            unichar before = [title characterAtIndex:inTitle.location - 1];
            score = [NSCharacterSet.alphanumericCharacterSet characterIsMember:before] ? 55 : 80;
        } else if ([breadcrumb rangeOfString:query options:opts].location != NSNotFound) {
            score = 25;
        } else {
            // Multi-word query: every token must land somewhere in title+crumb.
            NSArray<NSString *> *tokens = [query componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            NSString *haystack = [NSString stringWithFormat:@"%@ %@", title, breadcrumb];
            BOOL allLiteral = tokens.count >= 2;
            for (NSString *token in tokens) {
                if (token.length > 0 && [haystack rangeOfString:token options:opts].location == NSNotFound) {
                    allLiteral = NO;
                    break;
                }
            }
            if (allLiteral) {
                score = 40;
            } else {
                NSString *normalizedQuery = ApolloSearchNormalized(query);
                NSArray<NSString *> *queryWords = ApolloSearchWords(normalizedQuery);
                NSArray<NSString *> *haystackWords = ApolloSearchWords(ApolloSearchNormalized(haystack));

                // Initialisms are useful for settings vocabulary: "pip" finds
                // Picture-in-Picture and "api" finds Accounts & API Keys.
                NSMutableString *initials = [NSMutableString string];
                for (NSString *word in ApolloSearchWords(ApolloSearchNormalized(title))) {
                    if (word.length > 0) [initials appendString:[word substringToIndex:1]];
                }
                if (normalizedQuery.length >= 2 && [initials hasPrefix:normalizedQuery]) {
                    score = 48;
                } else {
                    BOOL allFuzzy = queryWords.count > 0;
                    for (NSString *token in queryWords) {
                        BOOL tokenMatched = NO;
                        for (NSString *word in haystackWords) {
                            if (ApolloSearchTokenFuzzyMatchesWord(token, word)) {
                                tokenMatched = YES;
                                break;
                            }
                        }
                        if (!tokenMatched) {
                            allFuzzy = NO;
                            break;
                        }
                    }
                    if (!allFuzzy) return -1;
                    score = 32;
                }
            }
        }
    }
    // Prefer the tweak's own rows ever so slightly on ties, and screens over
    // leaf rows of the same name.
    if (entry.routeId) score += 2;
    if (!entry.rowTitle || entry.pushesFinalRow) score += 1;
    return score;
}

// Rows are found by the name they show, and still by their English one.
static NSInteger ApolloSearchScore(ApolloSettingsSearchEntry *entry, NSString *query) {
    NSInteger score = ApolloSearchScoreText(entry, entry.title, entry.breadcrumb, query);
    if (ApolloAppLanguageIsEnglish()) return score;
    return MAX(score, ApolloSearchScoreText(entry, ApolloLocalizedUIText(entry.title), ApolloLocalizedUIText(entry.breadcrumb), query));
}

#pragma mark - Navigation

void ApolloSettingsSearchFlashRow(UITableView *table, NSIndexPath *indexPath) {
    [table scrollToRowAtIndexPath:indexPath atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [table selectRowAtIndexPath:indexPath animated:YES scrollPosition:UITableViewScrollPositionNone];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [table deselectRowAtIndexPath:indexPath animated:YES];
        });
    });
}

// Land on the entry's final row in the (already visible) top view controller.
// Retries briefly — the just-pushed screen's table may still be loading.
static void ApolloSearchFinishOnTopOfNav(UINavigationController *nav, ApolloSettingsSearchEntry *entry, NSUInteger attempt) {
    UITableView *table = ApolloSearchTableInViewController(nav.topViewController);
    NSIndexPath *indexPath = table ? ApolloSearchFindRowTitled(table, entry.rowTitle) : nil;
    if (!indexPath) {
        if (attempt < 4) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                ApolloSearchFinishOnTopOfNav(nav, entry, attempt + 1);
            });
        } else {
            // Fail soft: the screen is open, the row moved/hid — leave it there.
            ApolloLog(@"[SettingsSearch] row '%@' not found on %@", entry.rowTitle, nav.topViewController);
        }
        return;
    }
    if (entry.pushesFinalRow) {
        [table.delegate tableView:table didSelectRowAtIndexPath:indexPath];
    } else {
        ApolloSettingsSearchFlashRow(table, indexPath);
    }
}

// Tap through entry.nativePath from the Settings root, one nav push at a time.
static void ApolloSearchWalkNativePath(UINavigationController *nav, ApolloSettingsSearchEntry *entry, NSUInteger hop) {
    if (hop >= entry.nativePath.count) {
        ApolloSearchFinishOnTopOfNav(nav, entry, 0);
        return;
    }
    UITableView *table = ApolloSearchTableInViewController(nav.topViewController);
    NSIndexPath *indexPath = table ? ApolloSearchFindRowTitled(table, entry.nativePath[hop]) : nil;
    if (!indexPath) {
        ApolloLog(@"[SettingsSearch] hop '%@' not found on %@", entry.nativePath[hop], nav.topViewController);
        return;
    }
    [table.delegate tableView:table didSelectRowAtIndexPath:indexPath];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloSearchWalkNativePath(nav, entry, hop + 1);
    });
}

static void ApolloSettingsSearchOpenEntry(UIViewController *settingsVC, ApolloSettingsSearchEntry *entry) {
    UINavigationController *nav = settingsVC.navigationController;
    if (!nav) return;
    [nav popToViewController:settingsVC animated:NO];

    if ([entry.routeId isEqualToString:@"setup-assistant"]) {
        ApolloSetupAssistantPresentFrom(nav);
        return;
    }
    if (entry.routeId) {
        UIViewController *vc = ApolloSettingsRouteInstantiate(entry.routeId);
        if (!vc) return;
        [nav pushViewController:vc animated:YES];
        ApolloLog(@"[SettingsSearch] opened route '%@' (row '%@')", entry.routeId, entry.rowTitle);
        if (entry.rowTitle) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                ApolloSearchFinishOnTopOfNav(nav, entry, 0);
            });
        }
        return;
    }

    ApolloLog(@"[SettingsSearch] walking native path %@ → '%@'", entry.nativePath, entry.rowTitle);
    ApolloSearchWalkNativePath(nav, entry, 0);
}

#pragma mark - Results controller

@interface ApolloSettingsSearchResultsController : ApolloSettingsTableViewController <UISearchResultsUpdating, UISearchControllerDelegate>
@property (nonatomic, weak) UIViewController *settingsVC;
@property (nonatomic, weak) UISearchController *searchController;
@property (nonatomic, copy) NSArray<ApolloSettingsSearchEntry *> *index;
@property (nonatomic, copy) NSArray<ApolloSettingsSearchEntry *> *results;
// Result picked while the search UI was up; navigation runs from
// didDismissSearchController: — pushing any earlier lands inside the search
// dismissal transition and UIKit drops it ("while an existing transition or
// presentation is occurring").
@property (nonatomic, strong) ApolloSettingsSearchEntry *pendingEntry;
@end

@implementation ApolloSettingsSearchResultsController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

// Search-results controllers are presented by UISearchController rather than
// pushed onto the navigation stack, so the normal "previous controller"
// lookup cannot find Apollo's Settings table. Point the shared theming layer at
// the root table explicitly so custom themes carry through to the background,
// separators, cells, disclosure indicators, and accent color.
- (UITableView *)apollo_sourceThemeTableView {
    return ApolloSearchTableInViewController(self.settingsVC);
}

// Rebuild on every search session, not once per launch: conditional rows
// (visible blocks, remapped native rows) change with the flags the user just
// toggled, and the scan is ~a dozen lightweight VC loads.
- (void)willPresentSearchController:(__unused UISearchController *)searchController {
    // UISearchController may load its results view before settingsVC is wired
    // up, so repeat the inherited-theme pass at presentation time when the
    // live root Settings table is guaranteed to exist.
    [self apollo_applyTheme];
    self.index = ApolloSettingsSearchBuildIndex(self.traitCollection);
    ApolloLog(@"[SettingsSearch] index built: %lu entries", (unsigned long)self.index.count);
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *query = ApolloSearchStraightApostrophes([searchController.searchBar.text
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]);
    if (query.length == 0) {
        self.results = @[];
        [self.tableView reloadData];
        return;
    }
    if (!self.index) self.index = ApolloSettingsSearchBuildIndex(self.traitCollection);

    NSMutableArray<NSDictionary *> *scored = [NSMutableArray array];
    for (ApolloSettingsSearchEntry *entry in self.index) {
        NSInteger score = ApolloSearchScore(entry, query);
        if (score > 0) [scored addObject:@{ @"e": entry, @"s": @(score) }];
    }
    [scored sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSInteger sa = [a[@"s"] integerValue], sb = [b[@"s"] integerValue];
        if (sa != sb) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
        return [((ApolloSettingsSearchEntry *)a[@"e"]).title
                caseInsensitiveCompare:((ApolloSettingsSearchEntry *)b[@"e"]).title];
    }];
    NSMutableArray<ApolloSettingsSearchEntry *> *results = [NSMutableArray array];
    for (NSDictionary *item in scored) {
        [results addObject:item[@"e"]];
        if (results.count >= 50) break;
    }
    self.results = results;
    [self.tableView reloadData];
}

- (NSInteger)tableView:(__unused UITableView *)tableView numberOfRowsInSection:(__unused NSInteger)section {
    return (NSInteger)self.results.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const reuseID = @"ApolloSettingsSearchResult";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuseID];
    ApolloSettingsSearchEntry *entry = self.results[(NSUInteger)indexPath.row];
    cell.textLabel.text = entry.title;
    cell.detailTextLabel.text = entry.breadcrumb;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.imageView.image = ApolloResolveSettingsIconImage(entry.iconImage, tableView.traitCollection);
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    [self apollo_applyPrimaryTextColorToCell:cell];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.row >= self.results.count) return;
    // Dismiss the search UI first; didDismissSearchController: navigates once
    // the dismissal transition has fully completed.
    self.pendingEntry = self.results[(NSUInteger)indexPath.row];
    self.searchController.active = NO;
}

- (void)didDismissSearchController:(__unused UISearchController *)searchController {
    ApolloSettingsSearchEntry *entry = self.pendingEntry;
    if (!entry) return;
    self.pendingEntry = nil;
    UIViewController *settingsVC = self.settingsVC;
    // Next runloop turn: let UIKit finish tearing down the presentation state
    // before we start pushing.
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloSettingsSearchOpenEntry(settingsVC, entry);
    });
}

@end

#pragma mark - Attach

#pragma mark - Pull to search

// A deliberate downward pull on the settings list opens search outright, rather
// than only revealing the field the way the system does.
//
// This coexists with the native reveal rather than replacing it. UIKit spends
// the first part of a downward drag expanding the search bar back into the
// navigation palette, and grows adjustedContentInset.top by exactly what it
// expands — so the overscroll below stays at zero for that whole stretch and
// only starts counting once the field is fully on screen. Keep pulling from
// there and search opens. Overscroll is read off the table's own pan
// recognizer, so Apollo's scroll delegate is untouched.
static const CGFloat kPullActivateThreshold = 62.0;
static const CGFloat kPullRevealStart = 6.0;

@interface ApolloSettingsSearchPullToActivate : NSObject
@property (nonatomic, weak) UISearchController *searchController;
@property (nonatomic, weak) UIScrollView *scrollView;
@property (nonatomic, strong) UIView *affordance;
@property (nonatomic, strong) UIImageView *glassIcon;
@property (nonatomic, strong) UILabel *caption;
@property (nonatomic, strong) UIImpactFeedbackGenerator *haptic;
@property (nonatomic) BOOL armed;
@end

@implementation ApolloSettingsSearchPullToActivate

- (void)installAffordanceInContainer:(UIView *)container {
    UIView *host = [[UIView alloc] init];
    host.translatesAutoresizingMaskIntoConstraints = NO;
    host.userInteractionEnabled = NO;
    host.alpha = 0.0;

    UIImageView *glass = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"magnifyingglass"
                withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20.0
                                                                                  weight:UIImageSymbolWeightSemibold]]];
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    glass.tintColor = [UIColor secondaryLabelColor];
    [host addSubview:glass];

    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
    label.textColor = [UIColor secondaryLabelColor];
    label.text = @"Pull to search";
    [host addSubview:label];

    [container addSubview:host];
    // Anchored to the safe area, which tracks the navigation palette: while the
    // system is still expanding the search bar the affordance rides down with
    // it, then sits in the overscroll gap the pull opens underneath the field.
    UILayoutGuide *safe = container.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [host.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6.0],
        [host.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [host.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [glass.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
        [glass.topAnchor constraintEqualToAnchor:host.topAnchor],
        [label.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
        [label.topAnchor constraintEqualToAnchor:glass.bottomAnchor constant:6.0],
        [label.bottomAnchor constraintEqualToAnchor:host.bottomAnchor],
    ]];
    self.affordance = host;
    self.glassIcon = glass;
    self.caption = label;
    self.haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
}

- (void)resetAffordance {
    self.armed = NO;
    self.caption.text = @"Pull to search";
    self.caption.textColor = [UIColor secondaryLabelColor];
    self.glassIcon.tintColor = [UIColor secondaryLabelColor];
    self.affordance.alpha = 0.0;
    self.glassIcon.transform = CGAffineTransformMakeScale(0.6, 0.6);
}

- (void)renderOverscroll:(CGFloat)overscroll {
    CGFloat progress = 0.0;
    if (overscroll > kPullRevealStart) {
        progress = (overscroll - kPullRevealStart) / (kPullActivateThreshold - kPullRevealStart);
        progress = MAX(0.0, MIN(1.0, progress));
    }
    self.affordance.alpha = progress;
    CGFloat scale = 0.6 + 0.4 * progress;
    self.glassIcon.transform = CGAffineTransformMakeScale(scale, scale);

    BOOL armed = overscroll >= kPullActivateThreshold;
    if (armed != self.armed) {
        self.armed = armed;
        self.caption.text = armed ? @"Release to search" : @"Pull to search";
        UIColor *accent = [self.searchController.searchResultsUpdater
                              respondsToSelector:@selector(apollo_themeAccentColor)]
            ? [(id)self.searchController.searchResultsUpdater apollo_themeAccentColor] : nil;
        UIColor *tint = armed ? (accent ?: [UIColor systemBlueColor]) : [UIColor secondaryLabelColor];
        [UIView animateWithDuration:0.15 animations:^{
            self.glassIcon.tintColor = tint;
            self.caption.textColor = tint;
        }];
        if (armed) {
            [self.haptic impactOccurred];
            [self.haptic prepare];
        }
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIScrollView *sv = self.scrollView;
    UISearchController *sc = self.searchController;
    if (!sv || !sc) return;
    if (sc.active) {
        [self resetAffordance];
        return;
    }

    CGFloat overscroll = -(sv.contentOffset.y + sv.adjustedContentInset.top);
    switch (pan.state) {
        case UIGestureRecognizerStateBegan:
            [self resetAffordance];
            [self.haptic prepare];
            break;
        case UIGestureRecognizerStateChanged:
            [self renderOverscroll:overscroll];
            break;
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            BOOL shouldActivate = pan.state == UIGestureRecognizerStateEnded && self.armed && !sc.active;
            [UIView animateWithDuration:0.2 animations:^{ [self resetAffordance]; }];
            if (shouldActivate) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    sc.active = YES;
                    [sc.searchBar becomeFirstResponder];
                });
            }
            break;
        }
        default:
            break;
    }
}

@end

static char kApolloSettingsSearchAttachedKey;
static char kApolloSettingsSearchPullKey;
static char kApolloSettingsSearchScrollAwayKey;
static char kApolloSettingsSearchHiddenKey;   // the Search Bars mode the bar is set up for

// Every Settings root with a search bar, for a Search Bars change.
static NSHashTable<UIViewController *> *sApolloSettingsSearchRoots;
static void ApolloSettingsSearchObserveFolds(void);

// Search Bars Hidden, or Off: Off doesn't remove this bar, since it's the only
// way to search Settings (and to find the Search Bars row again).
static BOOL ApolloSettingsSearchKeptHidden(void) {
    if (@available(iOS 26.0, *)) {
        return IsLiquidGlass() && sSearchBarMode != ApolloSearchBarModeOn;
    }
    return NO;
}

void ApolloSettingsSearchAttach(UIViewController *settingsVC) {
    if (!settingsVC || objc_getAssociatedObject(settingsVC, &kApolloSettingsSearchAttachedKey)) return;

    ApolloSettingsSearchResultsController *results = [[ApolloSettingsSearchResultsController alloc] init];
    results.settingsVC = settingsVC;

    UISearchController *searchController = [[UISearchController alloc] initWithSearchResultsController:results];
    searchController.searchResultsUpdater = results;
    searchController.delegate = results;
    searchController.searchBar.placeholder = @"Search Settings";
    searchController.obscuresBackgroundDuringPresentation = NO;
    results.searchController = searchController;
    ApolloHeaderStyleRegisterSearchBar(searchController.searchBar);

    settingsVC.navigationItem.searchController = searchController;
    // Start pinned so the bar is laid out visible on the very first appearance
    // (Apollo's Settings root has no large title, and with scroll-away on from
    // the start UIKit parks the bar off-screen until you pull down — the search
    // field is then invisible on arrival). ApolloSettingsSearchEnableScrollAway
    // flips this to the native scroll-away behavior once the screen is up.
    // Search Bars Hidden wants exactly that parked bar, so it starts with
    // scroll-away on.
    BOOL hidden = ApolloSettingsSearchKeptHidden();
    settingsVC.navigationItem.hidesSearchBarWhenScrolling = hidden;
    objc_setAssociatedObject(settingsVC, &kApolloSettingsSearchHiddenKey, @(hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!sApolloSettingsSearchRoots) sApolloSettingsSearchRoots = [NSHashTable weakObjectsHashTable];
    [sApolloSettingsSearchRoots addObject:settingsVC];
    if (ApolloDeviceIsDuo()) ApolloSettingsSearchObserveFolds();
    settingsVC.definesPresentationContext = YES;
    // Liquid Glass: keep the navigation bar up while the search is active,
    // the same treatment the feed search bar gets (ApolloSearchNativeBar.xm).
    // UISearchController hides the bar for its presentation by default, which
    // on the glass chrome reads as the field sliding up over the "Settings"
    // title and the title vanishing — the only search bar in the app that
    // moved on activation. With the bar kept, the field stays in the palette
    // and just gains its cancel button. Non-glass keeps the stock presentation.
    if (IsLiquidGlass()) searchController.hidesNavigationBarDuringPresentation = NO;
    // Duo: under the title in every pose, like the feed's bar. Unfolded, UIKit
    // would put it beside the title, where it can't scroll away for Hidden.
    if (@available(iOS 16.0, *)) {
        if (IsLiquidGlass() && ApolloDeviceIsDuo()) {
            settingsVC.navigationItem.preferredSearchBarPlacement = UINavigationItemSearchBarPlacementStacked;
        }
    }

    objc_setAssociatedObject(settingsVC, &kApolloSettingsSearchAttachedKey, searchController, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UITableView *rootTable = ApolloSearchTableInViewController(settingsVC);
    if (rootTable) {
        ApolloSettingsSearchPullToActivate *pull = [[ApolloSettingsSearchPullToActivate alloc] init];
        pull.searchController = searchController;
        pull.scrollView = rootTable;
        [pull installAffordanceInContainer:settingsVC.view];
        [rootTable.panGestureRecognizer addTarget:pull action:@selector(handlePan:)];
        objc_setAssociatedObject(settingsVC, &kApolloSettingsSearchPullKey, pull, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    ApolloLog(@"[SettingsSearch] attached to %@ (nav bar kept during search: %d, hidden: %d)", settingsVC,
              !searchController.hidesNavigationBarDuringPresentation, hidden);
}

// Hidden: an open field at the top of the list is scrolled away the way a
// user would when Settings appears or its tab is tapped again, then the list
// is pinned back to the top. A list that fits on screen (the open Duo) can't
// scroll it away itself. Lower down it's left for the user to scroll away.
static BOOL ApolloSettingsSearchTuckBar(UIViewController *settingsVC) {
    if (!ApolloSettingsSearchKeptHidden()) return NO;
    UISearchController *sc = objc_getAssociatedObject(settingsVC, &kApolloSettingsSearchAttachedKey);
    UITableView *table = ApolloSearchTableInViewController(settingsVC);
    if (!sc || sc.active || !table.window || table.isTracking || table.isDecelerating) return NO;

    CGFloat barHeight = CGRectGetHeight(sc.searchBar.bounds);
    CGFloat x = table.contentOffset.x;
    CGFloat restY = table.contentOffset.y;
    if (barHeight <= 1.0 || !settingsVC.navigationItem.hidesSearchBarWhenScrolling ||
        fabs(restY + table.adjustedContentInset.top) > 2.0) return NO;
    __block BOOL collapsed = NO;
    [UIView performWithoutAnimation:^{
        UIView *navigationView = settingsVC.navigationController.view;
        [table setContentOffset:CGPointMake(x, restY + barHeight) animated:NO];
        [navigationView layoutIfNeeded];
        // The collapse shrinks the inset and UIKit shifts the offset again.
        collapsed = CGRectGetHeight(sc.searchBar.bounds) <= 1.0;
        CGFloat y = collapsed ? -table.adjustedContentInset.top : restY;
        [table setContentOffset:CGPointMake(x, y) animated:NO];
        [navigationView layoutIfNeeded];
    }];
    ApolloLog(@"[SettingsSearch] Search Bars hidden: tucked the field away: %d", collapsed);
    return collapsed;
}

// A Duo fold can lay the field out open again as Settings moves to the other
// display, and nothing scrolls afterward, so recheck while it settles: every
// 0.15s for 2s, at most 3 tucks so it never fights UIKit. A newer fold takes over.
static NSUInteger sApolloSettingsSearchFoldGeneration;

static void ApolloSettingsSearchRecheckAfterFold(UIViewController *settingsVC, NSUInteger generation,
                                                 NSUInteger step, NSUInteger tucks) {
    if (step >= 14 || tucks >= 3) return;
    __weak UIViewController *weakVC = settingsVC;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *strongVC = weakVC;
        if (!strongVC || generation != sApolloSettingsSearchFoldGeneration) return;
        BOOL tucked = ApolloSettingsSearchTuckBar(strongVC);
        ApolloSettingsSearchRecheckAfterFold(strongVC, generation, step + 1, tucks + (tucked ? 1 : 0));
    });
}

static void ApolloSettingsSearchObserveFolds(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:ApolloDuoHingeStatusDidChangeNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(__unused NSNotification *note) {
            if (!ApolloSettingsSearchKeptHidden()) return;
            NSUInteger generation = ++sApolloSettingsSearchFoldGeneration;
            for (UIViewController *settingsVC in sApolloSettingsSearchRoots.allObjects) {
                ApolloSettingsSearchRecheckAfterFold(settingsVC, generation, 0, 0);
            }
        }];
    });
}

static void ApolloSettingsSearchApplySearchBarMode(UIViewController *settingsVC, BOOL onScreenNow) {
    UISearchController *sc = settingsVC ? objc_getAssociatedObject(settingsVC, &kApolloSettingsSearchAttachedKey) : nil;
    // A search in use keeps its bar; the change applies when Settings next appears.
    if (!sc || sc.active) return;
    BOOL hidden = ApolloSettingsSearchKeptHidden();
    if ([objc_getAssociatedObject(settingsVC, &kApolloSettingsSearchHiddenKey) boolValue] == hidden) return;
    objc_setAssociatedObject(settingsVC, &kApolloSettingsSearchHiddenKey, @(hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UINavigationItem *item = settingsVC.navigationItem;
    if (hidden) {
        item.hidesSearchBarWhenScrolling = YES;
        if (onScreenNow) ApolloSettingsSearchTuckBar(settingsVC);
        return;
    }

    // Back to On: show the field as it shows on arrival, then let it scroll away.
    item.hidesSearchBarWhenScrolling = NO;
    UIWindow *window = onScreenNow ? settingsVC.viewIfLoaded.window : nil;
    if (window) {
        [window layoutIfNeeded];
        item.hidesSearchBarWhenScrolling = YES;
    } else {
        // The next -viewDidAppear: hands it back to scroll-away.
        objc_setAssociatedObject(settingsVC, &kApolloSettingsSearchScrollAwayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

void ApolloSettingsSearchSyncSearchBarMode(UIViewController *settingsVC) {
    // From -viewWillAppear:, mid-transition: no layout here, -viewDidAppear: tucks.
    ApolloSettingsSearchApplySearchBarMode(settingsVC, NO);
}

void ApolloSettingsSearchSearchBarModeDidChange(void) {
    for (UIViewController *settingsVC in sApolloSettingsSearchRoots.allObjects) {
        ApolloSettingsSearchApplySearchBarMode(settingsVC, settingsVC.viewIfLoaded.window != nil);
    }
}

void ApolloSettingsSearchEnableScrollAway(UIViewController *settingsVC) {
    if (!settingsVC || !objc_getAssociatedObject(settingsVC, &kApolloSettingsSearchAttachedKey)) return;
    ApolloSettingsSearchTuckBar(settingsVC);
    // Once only, and only after the first appearance: hand the bar over to the
    // system's scroll-away behavior with it already on screen, so it collapses
    // as the list scrolls up and comes back on a scroll to the top. Re-running
    // this on later appearances would re-expand the bar mid-scroll when you pop
    // back to a screen you had scrolled down.
    if (objc_getAssociatedObject(settingsVC, &kApolloSettingsSearchScrollAwayKey)) return;
    objc_setAssociatedObject(settingsVC, &kApolloSettingsSearchScrollAwayKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    settingsVC.navigationItem.hidesSearchBarWhenScrolling = YES;
    ApolloLog(@"[SettingsSearch] scroll-away enabled");
}

// Tapping an already-selected tab makes Apollo scroll that tab's table to
// -safeAreaInsets.top (SceneDelegate's tabBarController:shouldSelectViewController:).
// With the search bar scrolled away that measures the navigation bar alone, so
// the list lands one search-bar short of the real top and the field stays
// hidden — the entry point vanishes for a tap that was meant to bring the user
// home. Put the bar back in the palette *before* Apollo measures, so its own
// arithmetic carries the field along, then hand it back to scroll-away once the
// scroll has settled.
void ApolloSettingsSearchPrepareForScrollToTop(UIViewController *settingsVC) {
    if (!settingsVC || !objc_getAssociatedObject(settingsVC, &kApolloSettingsSearchAttachedKey)) return;
    // Still pinned (before the first -viewDidAppear:): nothing has scrolled away.
    if (!objc_getAssociatedObject(settingsVC, &kApolloSettingsSearchScrollAwayKey)) return;
    // Search Bars Hidden: back to the top with the field still out of sight.
    if (ApolloSettingsSearchKeptHidden()) return;

    settingsVC.navigationItem.hidesSearchBarWhenScrolling = NO;
    [settingsVC.view.window layoutIfNeeded];
}

void ApolloSettingsSearchFinishScrollToTop(UIViewController *settingsVC) {
    if (!settingsVC || !objc_getAssociatedObject(settingsVC, &kApolloSettingsSearchAttachedKey)) return;
    if (!objc_getAssociatedObject(settingsVC, &kApolloSettingsSearchScrollAwayKey)) return;
    if (ApolloSettingsSearchKeptHidden()) {
        ApolloSettingsSearchTuckBar(settingsVC);
        return;
    }

    settingsVC.navigationItem.hidesSearchBarWhenScrolling = YES;
}
