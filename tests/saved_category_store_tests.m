#import <Foundation/Foundation.h>
#import "ApolloSavedCategoryStore.h"
#import "UserDefaultConstants.h"

// Exercises src/ApolloSavedCategoryStore.m: which categories an item is in, the colors handed
// out to categories, editing them, and that a write by another defaults instance
// (Apollo's own) is picked up.

static NSString *const kSuite = @"apollo-saved-category-store-tests";
static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { failures++; NSLog(@"FAIL: %s", msg); } } while (0)
#define CHECK_EQ(actual, expected, msg) do { \
    id a_ = (actual); id e_ = (expected); \
    if (!(a_ == e_ || [a_ isEqual:e_])) { failures++; NSLog(@"FAIL: %s\n  got      %@\n  expected %@", msg, a_, e_); } \
} while (0)

// Writes the way Apollo does: a fresh instance of the suite each time.
static void WriteDatabase(NSDictionary *categories) {
    NSUserDefaults *group = [[NSUserDefaults alloc] initWithSuiteName:kSuite];
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{ @"categories": categories, @"creationDate": @1 }
                                                   options:0 error:NULL];
    [group setObject:data forKey:@"SavedItemsCategoriesDatabase"];
}

static void Clear(void) {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:UDKeySavedCategoryStyles];
    [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:kSuite];
}

int main(void) {
    @autoreleasepool {
        Clear();
        WriteDatabase(@{ @"recipes": @[ @"t3_AbC", @"t1_x" ], @"Games": @[ @"t3_abc", @5 ], @"Empty": @[] });

        CHECK_EQ([ApolloSavedCategoryStore categoriesForFullName:@"t3_abc"], (@[ @"Games", @"recipes" ]),
                 "several categories come back A-Z, ignoring case");
        CHECK_EQ([ApolloSavedCategoryStore categoriesForFullName:@"t1_x"], (@[ @"recipes" ]), "a comment");
        CHECK_EQ([ApolloSavedCategoryStore categoriesForFullName:@"t3_none"], @[], "an item in none");
        CHECK_EQ([ApolloSavedCategoryStore categoriesForFullName:nil], @[], "no fullname");
        CHECK_EQ([ApolloSavedCategoryStore spokenCategoriesForFullName:@"t3_abc"], @"Games and recipes", "two, spoken");
        CHECK_EQ([ApolloSavedCategoryStore spokenCategoriesForFullName:@"t1_x"], @"recipes", "one, spoken");
        CHECK_EQ([ApolloSavedCategoryStore spokenCategoriesForFullName:@"t3_none"], nil, "none, spoken");

        NSString *games = [ApolloSavedCategoryStore colorHexForCategory:@"Games"];
        NSString *recipes = [ApolloSavedCategoryStore colorHexForCategory:@"recipes"];
        CHECK(games.length == 6 && recipes.length == 6 && ![games isEqual:recipes], "distinct automatic colors");
        CHECK_EQ([ApolloSavedCategoryStore colorHexForCategory:@"nope"], nil, "no color for a name that isn't one");
        CHECK_EQ([ApolloSavedCategoryStore symbolNameForCategory:@"Games"], ApolloSavedCategoryDefaultSymbol, "default symbol");

        // Another instance's write arrives without -reload.
        __block BOOL notified = NO;
        [[NSNotificationCenter defaultCenter] addObserverForName:ApolloSavedCategoriesChangedNotification object:nil
                                                           queue:nil usingBlock:^(__unused NSNotification *n) { notified = YES; }];
        WriteDatabase(@{ @"Aardvark": @[ @"t3_new" ], @"recipes": @[ @"t3_abc" ], @"Games": @[] });
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
        CHECK(notified, "a change posts the notification");
        CHECK_EQ([ApolloSavedCategoryStore categoriesForFullName:@"t3_new"], (@[ @"Aardvark" ]), "the new item is found");
        CHECK_EQ([ApolloSavedCategoryStore colorHexForCategory:@"Games"], games, "a new category recolors no other");
        CHECK_EQ([ApolloSavedCategoryStore colorHexForCategory:@"recipes"], recipes, "a new category recolors no other");

        CHECK(![ApolloSavedCategoryStore.paletteColorHexes containsObject:ApolloSavedCategoryApolloGreenHex],
              "no category is given Apollo's green automatically");

        // Editing.
        CHECK([ApolloSavedCategoryStore isNameTaken:@"GAMES" exceptByCategory:nil], "a taken name, ignoring case");
        CHECK(![ApolloSavedCategoryStore isNameTaken:@"GAMES" exceptByCategory:@"Games"], "its own name in another case");
        [ApolloSavedCategoryStore saveCategory:@"recipes" asName:@"recipes" colorHex:@"123456" symbolName:@"leaf.fill" showsSymbol:YES addingItem:nil];
        CHECK_EQ([ApolloSavedCategoryStore colorHexForCategory:@"recipes"], @"123456", "picked color");
        [ApolloSavedCategoryStore saveCategory:@"recipes" asName:@"Cooking" colorHex:@"654321" symbolName:@"flame.fill" showsSymbol:YES addingItem:nil];
        CHECK_EQ([ApolloSavedCategoryStore allCategories], (@[ @"Aardvark", @"Cooking", @"Games" ]), "renamed");
        CHECK_EQ([ApolloSavedCategoryStore categoriesForFullName:@"t3_abc"], (@[ @"Cooking" ]), "a rename keeps the items");
        CHECK_EQ([ApolloSavedCategoryStore colorHexForCategory:@"Cooking"], @"654321", "color saved with a rename");
        CHECK_EQ([ApolloSavedCategoryStore symbolNameForCategory:@"Cooking"], @"flame.fill", "symbol saved with a rename");
        CHECK_EQ([[NSUserDefaults standardUserDefaults] dictionaryForKey:UDKeySavedCategoryStyles][@"recipes"], nil,
                 "the old name's style is gone");
        [ApolloSavedCategoryStore saveCategory:nil asName:@"New" colorHex:@"ABCDEF" symbolName:@"star.fill" showsSymbol:YES addingItem:nil];
        CHECK_EQ([ApolloSavedCategoryStore colorHexForCategory:@"New"], @"ABCDEF", "a new category keeps the picked color");
        [ApolloSavedCategoryStore saveCategory:nil asName:@"Filed" colorHex:@"ABCDEF" symbolName:@"star.fill" showsSymbol:YES addingItem:@"t3_filed"];
        CHECK_EQ([ApolloSavedCategoryStore categoriesForFullName:@"t3_filed"], (@[ @"Filed" ]), "a new category with its first item");
        [ApolloSavedCategoryStore setItem:@"t3_filed" inCategory:@"New" filed:YES];
        [ApolloSavedCategoryStore setItem:@"T3_FILED" inCategory:@"New" filed:YES];
        CHECK_EQ([ApolloSavedCategoryStore categoriesForFullName:@"t3_filed"], (@[ @"Filed", @"New" ]), "filed in a second category");
        [ApolloSavedCategoryStore setItem:@"t3_filed" inCategory:@"Games" filed:YES];
        CHECK_EQ([ApolloSavedCategoryStore spokenCategoriesForFullName:@"t3_filed"], @"Filed, Games and New", "three, spoken");
        [ApolloSavedCategoryStore setItem:@"t3_filed" inCategory:@"Games" filed:NO];
        [ApolloSavedCategoryStore setItem:@"T3_filed" inCategory:@"New" filed:NO];
        CHECK_EQ([ApolloSavedCategoryStore categoriesForFullName:@"t3_filed"], (@[ @"Filed" ]), "taken out of one, ignoring case");
        [ApolloSavedCategoryStore setItem:@"t3_filed" inCategory:@"Gone" filed:YES];
        CHECK(![[ApolloSavedCategoryStore allCategories] containsObject:@"Gone"], "filing starts no category");
        CHECK([ApolloSavedCategoryStore showsSymbolForCategory:@"Filed"], "the symbol shows by default");
        [ApolloSavedCategoryStore saveCategory:@"Filed" asName:@"Plain" colorHex:@"ABCDEF" symbolName:@"star.fill" showsSymbol:NO addingItem:nil];
        CHECK(![ApolloSavedCategoryStore showsSymbolForCategory:@"Plain"], "symbol hidden, through a rename");
        CHECK_EQ([ApolloSavedCategoryStore symbolNameForCategory:@"Plain"], @"star.fill", "a hidden symbol is kept");
        [ApolloSavedCategoryStore saveCategory:@"Plain" asName:@"Plain" colorHex:@"ABCDEF" symbolName:@"star.fill" showsSymbol:YES addingItem:nil];
        CHECK([ApolloSavedCategoryStore showsSymbolForCategory:@"Plain"], "symbol shown again");
        [ApolloSavedCategoryStore deleteCategory:@"Plain"];
        [ApolloSavedCategoryStore deleteCategory:@"Cooking"];
        CHECK_EQ([ApolloSavedCategoryStore allCategories], (@[ @"Aardvark", @"Games", @"New" ]), "deleted");
        CHECK_EQ([ApolloSavedCategoryStore categoriesForFullName:@"t3_abc"], @[], "its items are in none");
        NSData *written = [[[NSUserDefaults alloc] initWithSuiteName:kSuite] dataForKey:@"SavedItemsCategoriesDatabase"];
        CHECK_EQ([NSJSONSerialization JSONObjectWithData:written options:0 error:NULL][@"creationDate"], @1,
                 "editing keeps the rest of Apollo's database");

        Clear();
        [ApolloSavedCategoryStore reload];
        CHECK_EQ([ApolloSavedCategoryStore categoriesForFullName:@"t3_abc"], @[], "no database");
        [ApolloSavedCategoryStore saveCategory:nil asName:@"First" colorHex:@"ABCDEF" symbolName:@"star.fill" showsSymbol:YES addingItem:nil];
        NSData *started = [[[NSUserDefaults alloc] initWithSuiteName:kSuite] dataForKey:@"SavedItemsCategoriesDatabase"];
        CHECK([[NSJSONSerialization JSONObjectWithData:started options:0 error:NULL][@"creationDate"] isKindOfClass:NSNumber.class],
              "a database started here has the date Apollo expects");
        Clear();
    }
    if (failures == 0) NSLog(@"saved category store tests passed");
    return failures ? 1 : 0;
}
