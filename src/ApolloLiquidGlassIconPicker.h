#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

__BEGIN_DECLS

// YES when the Liquid Glass icon picker lists this icon: a patched build whose
// catalog has it. Settings' new-setting dots use it to mark new icons.
BOOL ApolloLiquidGlassIconListed(NSString *iconID);

__END_DECLS

NS_ASSUME_NONNULL_END
