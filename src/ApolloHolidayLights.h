#import <UIKit/UIKit.h>

// Theme Manager > Reborn Themes > Holiday > Lights & Ornaments: a string of
// lights twinkles on each section line in the subreddit list (Modern Subreddit
// Dividers), and the favorite stars become ornaments.

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

void ApolloHolidaySetLightsEnabled(BOOL enabled);

// The subreddit list calls this for every section header line it styles.
// `gradient` is the line's own fill, hidden while the lights hang there;
// `fadeStart` is where along the line (0 to 1) it starts to fade out.
void ApolloHolidayLightsStyleHeaderLine(UIView *line, CALayer *gradient, CGFloat fadeStart);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
