#import <UIKit/UIKit.h>

// Holiday Snow: snowfall over the app and a snow cap on the tab bar.
// See ApolloHolidaySnow.xm.

#ifdef __cplusplus
extern "C" {
#endif

extern NSString *const ApolloHolidaySnowChangedNotification;

// Save the setting and add or remove that snow everywhere.
void ApolloHolidaySnowSetSnowfallEnabled(BOOL enabled);
void ApolloHolidaySnowSetCapEnabled(BOOL enabled);

#ifdef __cplusplus
}
#endif
