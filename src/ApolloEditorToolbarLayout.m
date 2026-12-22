#import "ApolloEditorToolbarLayout.h"

#import "UserDefaultConstants.h"

NSString *const ApolloEditorToolbarItemPhoto = @"photo";
NSString *const ApolloEditorToolbarItemGIF = @"gif";
NSString *const ApolloEditorToolbarItemLink = @"link";
NSString *const ApolloEditorToolbarItemBold = @"bold";
NSString *const ApolloEditorToolbarItemItalic = @"italic";
NSString *const ApolloEditorToolbarItemSubreddit = @"subreddit";
NSString *const ApolloEditorToolbarItemUser = @"user";
NSString *const ApolloEditorToolbarItemTranslate = @"translate";

static NSString *const kApolloEditorToolbarOrderKey = @"order";
static NSString *const kApolloEditorToolbarHiddenKey = @"hidden";
static NSString *const kApolloEditorToolbarMenuKey = @"menu";

// Translation settings' switch for the composer's Translate button (on by
// default where the button exists; unset, so off, in a build without it).
static NSString *const kApolloEditorToolbarTranslateSwitchKey = @"ComposerTranslateButton";

#pragma mark - Catalogue

@interface ApolloEditorToolbarItem ()
@property (nonatomic, copy, readwrite) NSString *itemID;
@property (nonatomic, copy, readwrite) NSString *title;
@property (nonatomic, copy, readwrite, nullable) NSString *assetName;
@property (nonatomic, readwrite) NSUInteger actionKind;
@end

@implementation ApolloEditorToolbarItem

+ (instancetype)itemWithID:(NSString *)itemID title:(NSString *)title asset:(NSString *)assetName kind:(NSUInteger)kind {
    ApolloEditorToolbarItem *item = [ApolloEditorToolbarItem new];
    item.itemID = itemID;
    item.title = title;
    item.assetName = assetName;
    item.actionKind = kind;
    return item;
}

@end

// The row's buttons and their icons are QuickBarKeyboardView.nib's, plus the GIF
// and Translate buttons, where the tweak puts them. The rest are the rows Apollo's
// ••• handler (sub_1001baa98) adds to its sheet, always all twelve and in this
// order, with the titles the sheet shows.
NSArray<ApolloEditorToolbarItem *> *ApolloEditorToolbarCatalog(void) {
    static NSArray<ApolloEditorToolbarItem *> *catalog;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ApolloEditorToolbarItem *(^item)(NSString *, NSString *, NSString *, NSUInteger) =
            ^(NSString *itemID, NSString *title, NSString *asset, NSUInteger kind) {
            return [ApolloEditorToolbarItem itemWithID:itemID title:title asset:asset kind:kind];
        };
        catalog = @[
            item(ApolloEditorToolbarItemPhoto, @"Photo", @"option-photo", NSNotFound),
            item(ApolloEditorToolbarItemGIF, @"GIF", nil, NSNotFound),
            item(ApolloEditorToolbarItemLink, @"Link", @"option-link", NSNotFound),
            item(ApolloEditorToolbarItemBold, @"Bold", @"option-bold", NSNotFound),
            item(ApolloEditorToolbarItemItalic, @"Italic", @"option-italic", NSNotFound),
            item(ApolloEditorToolbarItemSubreddit, @"Subreddit", @"option-subreddit", NSNotFound),
            item(ApolloEditorToolbarItemUser, @"User", @"option-author", NSNotFound),
            item(ApolloEditorToolbarItemTranslate, @"Translate", nil, NSNotFound),
            item(@"preview", @"Preview", @"option-preview", 56),
            item(@"superscript", @"Superscript", @"option-superscript", 58),
            item(@"quote", @"Quote", @"option-quote", 59),
            item(@"spoiler", @"Spoiler", @"option-spoiler", 49),
            item(@"strikethrough", @"Strikethrough", @"option-strikethrough", 64),
            item(@"header", @"Header", @"option-header", 69),
            item(@"unordered-list", @"Unordered List", @"option-unordered-list", 66),
            item(@"ordered-list", @"Ordered List", @"option-ordered-list", 65),
            item(@"horizontal-line", @"Horizontal Line", @"option-horizontal-rule", 68),
            item(@"code", @"Code", @"option-code", 67),
            item(@"text-faces", @"Text Faces", @"option-text-faces", 104),
            item(@"spongetext", @"SpongeText", @"option-spongetext", 105),
        ];
    });
    return catalog;
}

ApolloEditorToolbarItem *ApolloEditorToolbarItemWithID(NSString *itemID) {
    for (ApolloEditorToolbarItem *item in ApolloEditorToolbarCatalog()) {
        if ([item.itemID isEqualToString:itemID]) return item;
    }
    return nil;
}

NSString *ApolloEditorToolbarItemIDForActionKind(NSUInteger kind) {
    if (kind == NSNotFound) return nil;
    for (ApolloEditorToolbarItem *item in ApolloEditorToolbarCatalog()) {
        if (item.actionKind == kind) return item.itemID;
    }
    return nil;
}

static NSArray<NSString *> *ApolloEditorToolbarDefaultOrder(void) {
    return [ApolloEditorToolbarCatalog() valueForKey:@"itemID"];
}

NSArray<NSString *> *ApolloEditorToolbarOfferedItemIDs(void) {
    NSMutableArray<NSString *> *offered = [ApolloEditorToolbarDefaultOrder() mutableCopy];
    if (![NSUserDefaults.standardUserDefaults boolForKey:kApolloEditorToolbarTranslateSwitchKey]) {
        [offered removeObject:ApolloEditorToolbarItemTranslate];
    }
    return offered;
}

static BOOL ApolloEditorToolbarItemIsInMenuByDefault(NSString *itemID) {
    ApolloEditorToolbarItem *item = ApolloEditorToolbarItemWithID(itemID);
    return item && item.actionKind != NSNotFound;
}

#pragma mark - Storage

static NSDictionary *ApolloEditorToolbarStoredLayout(void) {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:UDKeyEditorToolbarLayout];
    return [stored isKindOfClass:[NSDictionary class]] ? stored : nil;
}

// The stored list under `key` without anything the catalogue doesn't know or a
// repeat (a restored backup can hold either); nil when nothing is stored.
static NSArray<NSString *> *ApolloEditorToolbarStoredIDs(NSDictionary *layout, NSString *key) {
    id stored = layout[key];
    if (![stored isKindOfClass:[NSArray class]]) return nil;
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    for (id itemID in stored) {
        if ([itemID isKindOfClass:[NSString class]] && ApolloEditorToolbarItemWithID(itemID) && ![ids containsObject:itemID]) {
            [ids addObject:itemID];
        }
    }
    return ids;
}

// `order` with everything in `reference` it lacks: each goes right after the
// nearest one before it in `reference`, or to the front when there is none.
static NSArray<NSString *> *ApolloEditorToolbarMergedOrder(NSArray<NSString *> *order, NSArray<NSString *> *reference) {
    NSMutableArray<NSString *> *merged = [order mutableCopy];
    for (NSUInteger i = 0; i < reference.count; i++) {
        if ([merged containsObject:reference[i]]) continue;
        [merged insertObject:reference[i] atIndex:i == 0 ? 0 : [merged indexOfObject:reference[i - 1]] + 1];
    }
    return merged;
}

static NSArray<NSString *> *ApolloEditorToolbarOrderInLayout(NSDictionary *layout) {
    return ApolloEditorToolbarMergedOrder(ApolloEditorToolbarStoredIDs(layout, kApolloEditorToolbarOrderKey) ?: @[],
                                          ApolloEditorToolbarDefaultOrder());
}

static NSSet<NSString *> *ApolloEditorToolbarHiddenInLayout(NSDictionary *layout) {
    return [NSSet setWithArray:ApolloEditorToolbarStoredIDs(layout, kApolloEditorToolbarHiddenKey) ?: @[]];
}

// The places are only saved along with an order. A button that order doesn't
// know (added by a later version) goes to its default place.
static NSSet<NSString *> *ApolloEditorToolbarMenuInLayout(NSDictionary *layout) {
    NSArray<NSString *> *placed = ApolloEditorToolbarStoredIDs(layout, kApolloEditorToolbarOrderKey);
    NSArray<NSString *> *stored = ApolloEditorToolbarStoredIDs(layout, kApolloEditorToolbarMenuKey);
    NSMutableSet<NSString *> *menu = [NSMutableSet set];
    for (NSString *itemID in ApolloEditorToolbarDefaultOrder()) {
        BOOL inMenu = stored && [placed containsObject:itemID] ? [stored containsObject:itemID]
                                                               : ApolloEditorToolbarItemIsInMenuByDefault(itemID);
        if (inMenu) [menu addObject:itemID];
    }
    return menu;
}

static NSSet<NSString *> *ApolloEditorToolbarDefaultMenu(void) {
    return ApolloEditorToolbarMenuInLayout(nil);
}

// Saves only what differs from the default, so "nothing saved" always means
// "Apollo's own toolbar". Lists are written in order so backups compare cleanly.
static void ApolloEditorToolbarWrite(NSArray<NSString *> *order, NSSet<NSString *> *hidden, NSSet<NSString *> *menu) {
    NSMutableDictionary *layout = [NSMutableDictionary dictionary];
    NSArray<NSString *> *(^sorted)(NSSet<NSString *> *) = ^(NSSet<NSString *> *ids) {
        return [order filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF IN %@", ids]];
    };
    BOOL customMenu = ![menu isEqualToSet:ApolloEditorToolbarDefaultMenu()];
    if (customMenu || ![order isEqualToArray:ApolloEditorToolbarDefaultOrder()]) layout[kApolloEditorToolbarOrderKey] = order;
    if (customMenu) layout[kApolloEditorToolbarMenuKey] = sorted(menu);
    if (hidden.count > 0) layout[kApolloEditorToolbarHiddenKey] = sorted(hidden);

    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (layout.count > 0) [defaults setObject:layout forKey:UDKeyEditorToolbarLayout];
    else [defaults removeObjectForKey:UDKeyEditorToolbarLayout];
}

#pragma mark - Reading

BOOL ApolloEditorToolbarHasCustomOrder(void) {
    NSDictionary *layout = ApolloEditorToolbarStoredLayout();
    if (!layout) return NO;
    return ![ApolloEditorToolbarOrderInLayout(layout) isEqualToArray:ApolloEditorToolbarDefaultOrder()] ||
           ![ApolloEditorToolbarMenuInLayout(layout) isEqualToSet:ApolloEditorToolbarDefaultMenu()];
}

BOOL ApolloEditorToolbarHasHiddenItems(void) {
    return ApolloEditorToolbarHiddenInLayout(ApolloEditorToolbarStoredLayout()).count > 0;
}

BOOL ApolloEditorToolbarIsCustomized(void) {
    return ApolloEditorToolbarHasHiddenItems() || ApolloEditorToolbarHasCustomOrder();
}

NSArray<NSString *> *ApolloEditorToolbarOrder(void) {
    return ApolloEditorToolbarOrderInLayout(ApolloEditorToolbarStoredLayout());
}

BOOL ApolloEditorToolbarItemIsHidden(NSString *itemID) {
    return [ApolloEditorToolbarHiddenInLayout(ApolloEditorToolbarStoredLayout()) containsObject:itemID];
}

BOOL ApolloEditorToolbarItemIsInMenu(NSString *itemID) {
    return [ApolloEditorToolbarMenuInLayout(ApolloEditorToolbarStoredLayout()) containsObject:itemID];
}

NSArray<NSString *> *ApolloEditorToolbarArrange(NSArray<NSString *> *offered) {
    NSDictionary *layout = ApolloEditorToolbarStoredLayout();
    NSSet<NSString *> *hidden = ApolloEditorToolbarHiddenInLayout(layout);
    NSMutableArray<NSString *> *arranged = [NSMutableArray array];
    for (NSString *itemID in ApolloEditorToolbarMergedOrder(ApolloEditorToolbarOrderInLayout(layout), offered)) {
        if ([offered containsObject:itemID] && ![hidden containsObject:itemID]) [arranged addObject:itemID];
    }
    return arranged;
}

void ApolloEditorToolbarSplit(NSArray<NSString *> *offered, NSUInteger slots,
                              NSArray<NSString *> **outRow, NSArray<NSString *> **outMenu) {
    NSSet<NSString *> *placedInMenu = ApolloEditorToolbarMenuInLayout(ApolloEditorToolbarStoredLayout());
    NSMutableArray<NSString *> *row = [NSMutableArray array];
    NSMutableArray<NSString *> *menu = [NSMutableArray array];
    for (NSString *itemID in ApolloEditorToolbarArrange(offered)) {
        [([placedInMenu containsObject:itemID] ? menu : row) addObject:itemID];
    }
    // Too many for the row: the last ones move to the front of the menu, whose
    // ••• then needs a slot of its own.
    if (row.count + (menu.count > 0 ? 1 : 0) > slots) {
        NSUInteger room = slots > 1 ? slots - 1 : 0;
        NSMutableArray<NSString *> *moved = [NSMutableArray array];
        for (NSInteger i = (NSInteger)row.count - 1; i >= 0 && row.count > room; i--) {
            NSString *itemID = row[(NSUInteger)i];
            if (!ApolloEditorToolbarItemWithID(itemID)) continue;
            [row removeObjectAtIndex:(NSUInteger)i];
            [moved insertObject:itemID atIndex:0];
        }
        [menu insertObjects:moved atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, moved.count)]];
    }
    *outRow = row;
    *outMenu = menu;
}

#pragma mark - Changing

void ApolloEditorToolbarSetOrder(NSArray<NSString *> *order) {
    NSDictionary *layout = ApolloEditorToolbarStoredLayout();
    NSArray<NSString *> *known = ApolloEditorToolbarStoredIDs(@{ kApolloEditorToolbarOrderKey: order }, kApolloEditorToolbarOrderKey);
    ApolloEditorToolbarWrite(ApolloEditorToolbarMergedOrder(known, ApolloEditorToolbarOrderInLayout(layout)),
                             ApolloEditorToolbarHiddenInLayout(layout), ApolloEditorToolbarMenuInLayout(layout));
}

void ApolloEditorToolbarSetRowAndMenu(NSArray<NSString *> *row, NSArray<NSString *> *menu) {
    NSDictionary *layout = ApolloEditorToolbarStoredLayout();
    NSArray<NSString *> *known = ApolloEditorToolbarStoredIDs(@{ kApolloEditorToolbarOrderKey: [row arrayByAddingObjectsFromArray:menu] },
                                                              kApolloEditorToolbarOrderKey);
    // One in neither list isn't offered right now and keeps its place.
    NSMutableSet<NSString *> *inMenu = [ApolloEditorToolbarMenuInLayout(layout) mutableCopy];
    [inMenu minusSet:[NSSet setWithArray:known]];
    for (NSString *itemID in known) {
        if (![row containsObject:itemID]) [inMenu addObject:itemID];
    }
    ApolloEditorToolbarWrite(ApolloEditorToolbarMergedOrder(known, ApolloEditorToolbarOrderInLayout(layout)),
                             ApolloEditorToolbarHiddenInLayout(layout), inMenu);
}

void ApolloEditorToolbarSetItemHidden(NSString *itemID, BOOL hidden) {
    if (!ApolloEditorToolbarItemWithID(itemID)) return;
    NSDictionary *layout = ApolloEditorToolbarStoredLayout();
    NSMutableSet<NSString *> *ids = [ApolloEditorToolbarHiddenInLayout(layout) mutableCopy];
    if (hidden) [ids addObject:itemID];
    else [ids removeObject:itemID];
    ApolloEditorToolbarWrite(ApolloEditorToolbarOrderInLayout(layout), ids, ApolloEditorToolbarMenuInLayout(layout));
}

void ApolloEditorToolbarResetOrder(void) {
    ApolloEditorToolbarWrite(ApolloEditorToolbarDefaultOrder(), ApolloEditorToolbarHiddenInLayout(ApolloEditorToolbarStoredLayout()),
                             ApolloEditorToolbarDefaultMenu());
}

void ApolloEditorToolbarReset(void) {
    ApolloEditorToolbarWrite(ApolloEditorToolbarDefaultOrder(), [NSSet set], ApolloEditorToolbarDefaultMenu());
}
