#import "settings/ApolloSettingsForm.h"

NS_ASSUME_NONNULL_BEGIN

// One saved category's name, color and symbol. Nothing is stored until Save.
// Present it in a navigation controller; it dismisses itself.
@interface ApolloSavedCategoryEditViewController : ApolloSettingsFormViewController
// nil adds a new category.
- (instancetype)initWithCategory:(nullable NSString *)category;
// A saved post or comment (t3_… or t1_…) to file in the category on Save.
@property (nonatomic, copy, nullable) NSString *itemFullName;
@end

NS_ASSUME_NONNULL_END
