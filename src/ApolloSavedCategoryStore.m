#import "ApolloSavedCategoryStore.h"

#import <os/lock.h>

#import "UserDefaultConstants.h"

NSString *const ApolloSavedCategoriesChangedNotification = @"ApolloSavedCategoriesChangedNotification";
NSString *const ApolloSavedCategoryDefaultSymbol = @"bookmark.fill";
NSString *const ApolloSavedCategoryApolloGreenHex = @"30D158";

static NSString *const kGroupSuiteName = @"group.com.christianselig.apollo";
static NSString *const kDatabaseKey = @"SavedItemsCategoriesDatabase";
static NSString *const kCategoriesKey = @"categories";
static NSString *const kCreationDateKey = @"creationDate";
static NSString *const kStyleColorKey = @"color";
static NSString *const kStyleSymbolKey = @"symbol";
static NSString *const kStyleHidesSymbolKey = @"hidesSymbol"; // only there when YES

// Handed out in this order. No green: Apollo's own saved triangle is green, and
// that is what an item in no category keeps. It can still be picked.
static NSArray<NSString *> *ApolloSavedCategoryPalette(void) {
    return @[ @"0A84FF", @"FF9F0A", @"BF5AF2", @"FF453A", @"40C8E0",
              @"FF6FAE", @"FFD60A", @"8E7CFF", @"B08D57", @"8E9AAF" ];
}

// Everything a read needs, built once and swapped whole.
@interface ApolloSavedCategorySnapshot : NSObject
@property (nonatomic, copy) NSDictionary<NSString *, NSArray<NSString *> *> *categoriesByFullName;
@property (nonatomic, copy) NSDictionary<NSString *, NSDictionary<NSString *, id> *> *styles;
@end

@implementation ApolloSavedCategorySnapshot
@end

@interface ApolloSavedCategoryStore ()
@property (nonatomic, strong) NSUserDefaults *groupDefaults;
@end

@implementation ApolloSavedCategoryStore {
    os_unfair_lock _snapshotLock;
    ApolloSavedCategorySnapshot *_snapshot;
    // The two inputs the snapshot was built from. Guarded by @synchronized(self).
    NSData *_loadedData;
    NSDictionary *_loadedStyles;
}

+ (instancetype)sharedStore {
    static ApolloSavedCategoryStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        store = [[ApolloSavedCategoryStore alloc] init];
    });
    return store;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _snapshotLock = OS_UNFAIR_LOCK_INIT;
        _snapshot = [ApolloSavedCategorySnapshot new];
        _groupDefaults = [[NSUserDefaults alloc] initWithSuiteName:kGroupSuiteName];
        [self reloadAndNotify:NO];
        // Apollo files an item through its own NSUserDefaults instance; KVO on
        // the suite reports writes from any of them.
        [_groupDefaults addObserver:self forKeyPath:kDatabaseKey options:0 context:NULL];
    }
    return self;
}

- (void)observeValueForKeyPath:(__unused NSString *)keyPath
                      ofObject:(__unused id)object
                        change:(__unused NSDictionary *)change
                       context:(__unused void *)context {
    [self reloadAndNotify:YES];
}

- (ApolloSavedCategorySnapshot *)snapshot {
    os_unfair_lock_lock(&_snapshotLock);
    ApolloSavedCategorySnapshot *snapshot = _snapshot;
    os_unfair_lock_unlock(&_snapshotLock);
    return snapshot;
}

static NSDictionary *ApolloSavedCategoryStoredStyles(void) {
    return [[NSUserDefaults standardUserDefaults] dictionaryForKey:UDKeySavedCategoryStyles] ?: @{};
}

static NSArray<NSString *> *ApolloSavedCategorySorted(NSArray<NSString *> *names) {
    return [names sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSComparisonResult order = [a localizedCaseInsensitiveCompare:b];
        return order != NSOrderedSame ? order : [a compare:b];
    }];
}

// The first palette color no category uses yet; past that, colors repeat.
static NSString *ApolloSavedCategoryNextColor(NSArray<NSString *> *used) {
    NSArray<NSString *> *palette = ApolloSavedCategoryPalette();
    NSCountedSet<NSString *> *counts = [NSCountedSet setWithArray:used];
    NSString *best = palette.firstObject;
    for (NSString *hex in palette) {
        if ([counts countForObject:hex] < [counts countForObject:best]) best = hex;
    }
    return best;
}

- (void)reloadAndNotify:(BOOL)notify {
    @synchronized (self) {
        NSData *data = [self.groupDefaults dataForKey:kDatabaseKey];
        NSDictionary *stored = ApolloSavedCategoryStoredStyles();
        if (_loadedStyles && [stored isEqual:_loadedStyles] &&
            (data == _loadedData || [data isEqual:_loadedData])) return;

        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        id rawCategories = [json isKindOfClass:NSDictionary.class] ? json[kCategoriesKey] : nil;
        NSDictionary *categories = [rawCategories isKindOfClass:NSDictionary.class] ? rawCategories : @{};
        NSArray<NSString *> *names = ApolloSavedCategorySorted(categories.allKeys);

        NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *index = [NSMutableDictionary dictionary];
        for (NSString *name in names) {
            NSArray *fullNames = categories[name];
            if (![fullNames isKindOfClass:NSArray.class]) continue;
            for (id value in fullNames) {
                if (![value isKindOfClass:NSString.class]) continue;
                NSString *key = [value lowercaseString]; // Apollo matches them ignoring case
                NSMutableArray<NSString *> *holding = index[key];
                if (!holding) index[key] = holding = [NSMutableArray array];
                if (![holding containsObject:name]) [holding addObject:name];
            }
        }

        // A category seen for the first time gets a color that sticks, so adding
        // or deleting another one never recolors it.
        NSMutableArray<NSString *> *used = [NSMutableArray array];
        for (NSString *name in names) {
            NSString *hex = ApolloSavedCategoryStyleValue(stored, name, kStyleColorKey);
            if (hex) [used addObject:hex];
        }
        NSMutableDictionary *allStyles = [stored mutableCopy];
        NSMutableDictionary *liveStyles = [NSMutableDictionary dictionary];
        for (NSString *name in names) {
            NSMutableDictionary *style = [NSMutableDictionary dictionary];
            style[kStyleSymbolKey] = ApolloSavedCategoryStyleValue(stored, name, kStyleSymbolKey);
            if (ApolloSavedCategoryStyleHidesSymbol(stored, name)) style[kStyleHidesSymbolKey] = @YES;
            NSString *hex = ApolloSavedCategoryStyleValue(stored, name, kStyleColorKey);
            if (!hex) {
                hex = ApolloSavedCategoryNextColor(used);
                [used addObject:hex];
            }
            style[kStyleColorKey] = hex;
            liveStyles[name] = [style copy];
            allStyles[name] = [style copy];
        }
        if (![allStyles isEqual:stored]) {
            [[NSUserDefaults standardUserDefaults] setObject:allStyles forKey:UDKeySavedCategoryStyles];
        }

        ApolloSavedCategorySnapshot *snapshot = [ApolloSavedCategorySnapshot new];
        snapshot.categoriesByFullName = index;
        snapshot.styles = liveStyles;
        os_unfair_lock_lock(&_snapshotLock);
        _snapshot = snapshot;
        os_unfair_lock_unlock(&_snapshotLock);
        _loadedData = data;
        _loadedStyles = [allStyles copy];
    }
    if (!notify) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:ApolloSavedCategoriesChangedNotification
                                                            object:nil];
    });
}

static NSString *ApolloSavedCategoryStyleValue(NSDictionary *styles, NSString *category, NSString *key) {
    NSDictionary *style = styles[category];
    id value = [style isKindOfClass:NSDictionary.class] ? style[key] : nil;
    return [value isKindOfClass:NSString.class] && [value length] > 0 ? value : nil;
}

static BOOL ApolloSavedCategoryStyleHidesSymbol(NSDictionary *styles, NSString *category) {
    NSDictionary *style = styles[category];
    id value = [style isKindOfClass:NSDictionary.class] ? style[kStyleHidesSymbolKey] : nil;
    return [value isKindOfClass:NSNumber.class] && [value boolValue];
}

- (void)updateStyles:(void (^)(NSMutableDictionary *styles))change {
    @synchronized (self) {
        NSMutableDictionary *styles = [ApolloSavedCategoryStoredStyles() mutableCopy];
        change(styles);
        [[NSUserDefaults standardUserDefaults] setObject:styles forKey:UDKeySavedCategoryStyles];
    }
    [self reloadAndNotify:YES];
}

// Apollo's database, for editing. It also holds a creationDate, which has to
// survive a write; Apollo sets one when it starts a database (0x1002590c4), so
// one started here gets it too, in the form Swift's JSONEncoder writes a Date.
- (NSMutableDictionary *)editableDatabase {
    NSData *data = [self.groupDefaults dataForKey:kDatabaseKey];
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL] : nil;
    NSMutableDictionary *database = [json isKindOfClass:NSMutableDictionary.class] ? json : [NSMutableDictionary dictionary];
    if (![database[kCategoriesKey] isKindOfClass:NSMutableDictionary.class]) {
        database[kCategoriesKey] = [NSMutableDictionary dictionary];
    }
    if (!database[kCreationDateKey]) database[kCreationDateKey] = @(NSDate.timeIntervalSinceReferenceDate);
    return database;
}

- (void)writeDatabase:(NSDictionary *)database {
    NSData *data = [NSJSONSerialization dataWithJSONObject:database options:0 error:NULL];
    if (!data) return;
    [self.groupDefaults setObject:data forKey:kDatabaseKey];
    [self reloadAndNotify:YES];
}

#pragma mark - API

+ (NSArray<NSString *> *)categoriesForFullName:(NSString *)fullName {
    if (fullName.length == 0) return @[];
    return [[self sharedStore] snapshot].categoriesByFullName[fullName.lowercaseString] ?: @[];
}

+ (NSString *)spokenCategoriesForFullName:(NSString *)fullName {
    NSArray<NSString *> *names = [self categoriesForFullName:fullName];
    if (names.count < 2) return names.firstObject;
    NSArray<NSString *> *leading = [names subarrayWithRange:NSMakeRange(0, names.count - 1)];
    return [NSString stringWithFormat:@"%@ and %@", [leading componentsJoinedByString:@", "], names.lastObject];
}

+ (NSString *)colorHexForCategory:(NSString *)category {
    return ApolloSavedCategoryStyleValue([[self sharedStore] snapshot].styles, category, kStyleColorKey);
}

+ (NSString *)symbolNameForCategory:(NSString *)category {
    return ApolloSavedCategoryStyleValue([[self sharedStore] snapshot].styles, category, kStyleSymbolKey)
        ?: ApolloSavedCategoryDefaultSymbol;
}

+ (BOOL)showsSymbolForCategory:(NSString *)category {
    return !ApolloSavedCategoryStyleHidesSymbol([[self sharedStore] snapshot].styles, category);
}

+ (NSArray<NSString *> *)paletteColorHexes {
    return ApolloSavedCategoryPalette();
}

+ (NSString *)suggestedColorHex {
    NSDictionary *styles = [[self sharedStore] snapshot].styles;
    NSMutableArray<NSString *> *used = [NSMutableArray array];
    for (NSString *name in styles) [used addObject:styles[name][kStyleColorKey]];
    return ApolloSavedCategoryNextColor(used);
}

+ (NSArray<NSString *> *)allCategories {
    return ApolloSavedCategorySorted([[self sharedStore] snapshot].styles.allKeys ?: @[]);
}

+ (BOOL)isNameTaken:(NSString *)name exceptByCategory:(NSString *)category {
    for (NSString *existing in [self allCategories]) {
        if (![existing isEqualToString:category] && [existing caseInsensitiveCompare:name] == NSOrderedSame) return YES;
    }
    return NO;
}

+ (void)saveCategory:(NSString *)category
              asName:(NSString *)name
            colorHex:(NSString *)colorHex
          symbolName:(NSString *)symbolName
         showsSymbol:(BOOL)showsSymbol
          addingItem:(NSString *)fullName {
    if (name.length == 0) return;
    ApolloSavedCategoryStore *store = [self sharedStore];
    // The style goes first, so the new name is never seen without one.
    [store updateStyles:^(NSMutableDictionary *styles) {
        NSMutableDictionary *style = [@{ kStyleColorKey: colorHex, kStyleSymbolKey: symbolName } mutableCopy];
        if (!showsSymbol) style[kStyleHidesSymbolKey] = @YES;
        styles[name] = style;
    }];
    if ([category isEqualToString:name] && fullName.length == 0) return;

    NSMutableDictionary *database = [store editableDatabase];
    NSMutableDictionary *categories = database[kCategoriesKey];
    NSArray *items = (category ? categories[category] : nil) ?: @[];
    if (category) [categories removeObjectForKey:category];
    if (fullName.length > 0 && ![items containsObject:fullName]) items = [items arrayByAddingObject:fullName];
    categories[name] = items;
    [store writeDatabase:database];
    if (category && ![category isEqualToString:name]) [store updateStyles:^(NSMutableDictionary *styles) { [styles removeObjectForKey:category]; }];
}

+ (void)setItem:(NSString *)fullName inCategory:(NSString *)category filed:(BOOL)filed {
    if (fullName.length == 0) return;
    ApolloSavedCategoryStore *store = [self sharedStore];
    NSMutableDictionary *database = [store editableDatabase];
    NSArray *items = database[kCategoriesKey][category];
    if (![items isKindOfClass:NSArray.class]) return; // deleted meanwhile
    NSMutableArray *kept = [NSMutableArray array];
    for (id item in items) {
        BOOL same = [item isKindOfClass:NSString.class] && [item caseInsensitiveCompare:fullName] == NSOrderedSame;
        if (!same) [kept addObject:item];
        else if (filed) return; // already there
    }
    if (filed) [kept addObject:fullName];
    database[kCategoriesKey][category] = kept;
    [store writeDatabase:database];
}

+ (void)deleteCategory:(NSString *)category {
    ApolloSavedCategoryStore *store = [self sharedStore];
    NSMutableDictionary *database = [store editableDatabase];
    [database[kCategoriesKey] removeObjectForKey:category];
    [store writeDatabase:database];
    [store updateStyles:^(NSMutableDictionary *styles) { [styles removeObjectForKey:category]; }];
}

+ (void)reload {
    [[self sharedStore] reloadAndNotify:YES];
}

@end
