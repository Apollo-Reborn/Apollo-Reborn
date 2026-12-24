#import "settings/ApolloSettingsForm.h"

NS_ASSUME_NONNULL_BEGIN

// One saved category's name, color and symbol. Nothing is stored until Save.
// Present it in a navigation controller; it dismisses itself.
@interface ApolloSavedCategoryEditViewController : ApolloSettingsFormViewController
// nil adds a new category.
- (instancetype)initWithCategory:(nullable NSString *)category;
@end

NS_ASSUME_NONNULL_END
