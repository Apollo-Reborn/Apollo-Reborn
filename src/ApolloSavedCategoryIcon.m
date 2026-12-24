#import "ApolloSavedCategoryIcon.h"

#import <objc/runtime.h>

#import "ApolloCommon.h"
#import "ApolloSavedCategoryStore.h"

static char kSavedCategoryMenuIconKey;

// The outline version of a filled symbol, or the symbol itself when there is none.
static UIImage *ApolloSavedCategoryOutlineSymbol(NSString *name, UIImageSymbolConfiguration *config) {
    UIImage *outline = [name hasSuffix:@".fill"]
        ? [UIImage systemImageNamed:[name substringToIndex:name.length - @".fill".length] withConfiguration:config] : nil;
    return outline ?: [UIImage systemImageNamed:name withConfiguration:config];
}

UIImage *ApolloSavedCategoryMenuIcon(NSString *category, CGFloat side) {
    NSString *hex = category.length > 0 ? [ApolloSavedCategoryStore colorHexForCategory:category] : nil;
    UIColor *color = hex ? ApolloColorFromHexString(hex) : nil;
    if (!color || side <= 0) return nil;

    // About as large as Apollo's own icons; wider symbols are shrunk to fit.
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:side * 0.88
                                                                                         weight:UIImageSymbolWeightRegular];
    UIImage *symbol = ApolloSavedCategoryOutlineSymbol([ApolloSavedCategoryStore symbolNameForCategory:category], config)
        ?: ApolloSavedCategoryOutlineSymbol(ApolloSavedCategoryDefaultSymbol, config);
    symbol = [symbol imageWithTintColor:color renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (!symbol) return nil;

    CGFloat fit = MIN(1, MIN(side / symbol.size.width, side / symbol.size.height));
    CGSize size = CGSizeMake(symbol.size.width * fit, symbol.size.height * fit);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    UIImage *icon = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        [symbol drawInRect:CGRectMake((side - size.width) / 2, (side - size.height) / 2, size.width, size.height)];
    }];
    // Original, or the menu paints it in its own text color.
    icon = [icon imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    objc_setAssociatedObject(icon, &kSavedCategoryMenuIconKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return icon;
}

BOOL ApolloIsSavedCategoryMenuIcon(UIImage *image) {
    return image && objc_getAssociatedObject(image, &kSavedCategoryMenuIconKey) != nil;
}
