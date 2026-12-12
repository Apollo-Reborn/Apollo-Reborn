#import <UIKit/UIKit.h>

// Holiday Tab Icons: festive full-color icons on the five tabs.
// See ApolloHolidayTabIcons.xm.

#ifdef __cplusplus
extern "C" {
#endif

// Save the setting and swap the icons in or back out.
void ApolloHolidayTabIconsSetEnabled(BOOL enabled);

// YES while the item shows a holiday icon (the setting is on and the profile
// picture icon isn't using the item). The Liquid Glass and Tint Inactive Tab
// Icons code leave such items' images alone.
BOOL ApolloHolidayTabIconsShowOnItem(UITabBarItem *_Nullable item);

// The full-color icon a Liquid Glass tab button should keep showing for the
// item, or nil. Used by the clamp in ApolloUserAvatars.xm that keeps iOS 26's
// gray unselected-tab treatment off the profile picture icon.
UIImage *_Nullable ApolloHolidayTabIconsGlassImageForItem(UITabBarItem *_Nullable item);

// YES for an image this module drew.
BOOL ApolloHolidayTabIconsImageIsOurs(UIImage *_Nullable image);

// Puts the icons on a tab bar controller whose tabs were just rebuilt (the
// iPad Layout sidebar).
void ApolloHolidayTabIconsApplyToTabBarController(UITabBarController *_Nullable tabs);

#ifdef __cplusplus
}
#endif
