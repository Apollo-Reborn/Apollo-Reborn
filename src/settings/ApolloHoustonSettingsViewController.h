#import <UIKit/UIKit.h>

#import "settings/ApolloSettingsForm.h"

NS_ASSUME_NONNULL_BEGIN

// Settings → Apollo Reborn → Accounts & API Keys → Routes → GraphQL (Beta)
// (route `graphql`). The Use GraphQL switch (ApolloHoustonSetEnabled), whether
// Houston is running, paused after Reddit's rate limit or stopped until
// relaunch (with Resume), and how each endpoint it handles has gone since
// launch (ApolloHoustonStatusEndpoints). Copy Summary puts that on the
// pasteboard as plain text; nothing is sent anywhere.
@interface ApolloHoustonSettingsViewController : ApolloSettingsFormViewController
@end

NS_ASSUME_NONNULL_END
