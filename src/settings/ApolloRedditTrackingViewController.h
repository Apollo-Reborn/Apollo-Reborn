#import <UIKit/UIKit.h>

#import "settings/ApolloSettingsForm.h"

NS_ASSUME_NONNULL_BEGIN

// Settings > Apollo Reborn > Privacy > Reddit Tracking: the two identifiers
// Apollo no longer shares across accounts by default (src/ApolloRedditTracking.h),
// each with a switch that puts the old behaviour back, and a preset picker for
// the User Agent field on Accounts & API Keys.
@interface ApolloRedditTrackingViewController : ApolloSettingsFormViewController
@end

NS_ASSUME_NONNULL_END
