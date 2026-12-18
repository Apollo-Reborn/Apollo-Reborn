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

// How much snow falls, 0...1: 0.5 is the amount Snowfall shipped with, 1 is
// four times that, and it thins out evenly to nothing at 0. With `settled` NO
// (a slider on its way) only the snow that comes next changes. With YES the
// amount is saved, unless it is 0, and the snow on screen is redrawn at it.
void ApolloHolidaySnowSetSnowfallAmount(CGFloat amount, BOOL settled);

#ifdef __cplusplus
}
#endif
