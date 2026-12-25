// ApolloSavedCategoryStore
//
// Which saved categories a post or comment is in, and each category's color and
// symbol. Apollo keeps the categories themselves (name -> fullnames) as JSON in
// its app-group defaults and rewrites that JSON whenever an item is filed, so
// the colors and symbols live under a key of our own, UDKeySavedCategoryStyles.
//
// Reads are safe from any thread. Foundation only; host test:
// tests/run_saved_category_store_tests.sh.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Posted on the main thread after a category, its items or its style changes.
extern NSString *const ApolloSavedCategoriesChangedNotification;

// The symbol a category has until one is picked.
extern NSString *const ApolloSavedCategoryDefaultSymbol;

// Picked, this stands for the green Apollo itself gives the saved triangle, which
// differs between light and dark. The value is what settings show for it.
extern NSString *const ApolloSavedCategoryApolloGreenHex;

@interface ApolloSavedCategoryStore : NSObject

// Names of the categories holding `fullName` (t3_… or t1_…), A-Z. An unsaved
// item stays listed in its categories, so check that it is still saved first.
+ (NSArray<NSString *> *)categoriesForFullName:(nullable NSString *)fullName;
// The same names for VoiceOver ("Games, Recipes and Tweaks"), nil for none.
+ (nullable NSString *)spokenCategoriesForFullName:(nullable NSString *)fullName;

// "RRGGBB". nil for a name that is not a category.
+ (nullable NSString *)colorHexForCategory:(NSString *)category;
+ (NSString *)symbolNameForCategory:(NSString *)category;
// Whether the saved triangle has the symbol on it, or only the color. YES until turned off.
+ (BOOL)showsSymbolForCategory:(NSString *)category;

// The colors categories are given automatically, in order. Apollo's green is not one.
@property (class, nonatomic, readonly) NSArray<NSString *> *paletteColorHexes;
// The one the next new category would get.
+ (NSString *)suggestedColorHex;

// All names, A-Z.
+ (NSArray<NSString *> *)allCategories;
// Whether another category than `category` has this name, ignoring case.
+ (BOOL)isNameTaken:(NSString *)name exceptByCategory:(nullable NSString *)category;

// Saves `category` under `name` with this look, keeping its items; nil adds a
// new one. `fullName`, if given, is added to its items. Check
// -isNameTaken:exceptByCategory: first.
+ (void)saveCategory:(nullable NSString *)category
              asName:(NSString *)name
            colorHex:(NSString *)colorHex
          symbolName:(NSString *)symbolName
         showsSymbol:(BOOL)showsSymbol
          addingItem:(nullable NSString *)fullName;
// Files an item in an existing category, or takes it out. It stays saved either way.
+ (void)setItem:(NSString *)fullName inCategory:(NSString *)category filed:(BOOL)filed;
// The items in it stay saved.
+ (void)deleteCategory:(NSString *)category;

// Re-reads Apollo's database now. Its changes are observed anyway; this is for
// a caller that needs the result on the next line.
+ (void)reload;

@end

NS_ASSUME_NONNULL_END
