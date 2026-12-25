#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// A saved category's symbol in its color, for a menu row: outlined like Apollo's
// own menu icons, and centered in a square of `side` points, so the titles beside
// different symbols line up. nil for a name that is not a category.
UIImage *_Nullable ApolloSavedCategoryMenuIcon(NSString *_Nullable category, CGFloat side);

// Whether `image` came from the function above, so a theme leaves its color alone.
BOOL ApolloIsSavedCategoryMenuIcon(UIImage *_Nullable image);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
