#import <UIKit/UIKit.h>

// Holiday post actions tint Apollo’s selection box green, blue or gold. Tapping briefly
// animates the artwork unless Reduce Motion is enabled.

#ifdef __cplusplus
extern "C" {
#endif

// Save the setting and swap the art in or back out on screen.
void ApolloHolidayButtonsSetEnabled(BOOL enabled);

// YES for an image node showing our art, whose tint is held aside. The theme
// runtime's vote arrow accent leaves these alone.
BOOL ApolloHolidayButtonsOwnsImageNode(id _Nullable imageNode);

#ifdef __cplusplus
}
#endif
