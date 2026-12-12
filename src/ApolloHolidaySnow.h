#import <UIKit/UIKit.h>

// Holiday Snow: snowfall over the app.
// See ApolloHolidaySnow.xm.

#ifdef __cplusplus
extern "C" {
#endif

extern NSString *const ApolloHolidaySnowChangedNotification;

// Save the setting and add or remove the snow everywhere.
void ApolloHolidaySnowSetSnowfallEnabled(BOOL enabled);

#ifdef __cplusplus
}
#endif
