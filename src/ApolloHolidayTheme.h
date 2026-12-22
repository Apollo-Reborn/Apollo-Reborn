#import <UIKit/UIKit.h>

// The Holiday Reborn Theme (Theme Manager > Reborn Themes > Holiday): one
// place for the seasonal extras, with a switch over all of them.
//
// The extras themselves are ApolloHolidaySnow (snowfall, the tab bar's snow
// cap), ApolloHolidayTabIcons, the Holiday feed shortcut art in
// ApolloFeedShortcutsAppearance, ApolloHolidayButtons, ApolloHolidayEffects
// (loader, threads, jump button, holly) and ApolloHolidayLights. Each keeps its
// own setting. The theme as a
// whole has no setting of its own: it is on while any of them is, so the two
// can never disagree.
NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

extern NSString *const ApolloHolidayThemeID;

typedef NS_ENUM(NSInteger, ApolloHolidayOption) {
    ApolloHolidayOptionSnowfall = 0,
    ApolloHolidayOptionSnowCap,
    ApolloHolidayOptionTabIcons,
    ApolloHolidayOptionListIcons,
    ApolloHolidayOptionButtons,
    ApolloHolidayOptionCrystalLoader,
    ApolloHolidayOptionCandyCaneThreads,
    ApolloHolidayOptionPeppermintJump,
    ApolloHolidayOptionHollyFlairs,
    ApolloHolidayOptionLights,
    ApolloHolidayOptionCount,
};

BOOL ApolloHolidayThemeOptionIsOn(ApolloHolidayOption option);
void ApolloHolidayThemeSetOption(ApolloHolidayOption option, BOOL on);

// On while any option is. Switching it off remembers which options were on
// and switches them all off; switching it on brings those back (all of them,
// the first time).
BOOL ApolloHolidayThemeIsOn(void);
void ApolloHolidayThemeSetOn(BOOL on);

// What the Snowfall slider shows, 0...1: 0 while Snowfall is off, else the
// saved amount (0.5 is the amount Snowfall shipped with).
CGFloat ApolloHolidayThemeSnowfallAmount(void);
// The slider moved. While it is on its way (`settled` NO) only the snow
// changes. Where it stops is saved: above 0 switches Snowfall on if it was
// off, and 0 switches it off, keeping the last amount for the next time.
void ApolloHolidayThemeSetSnowfallAmount(CGFloat amount, BOOL settled);

__END_DECLS
NS_ASSUME_NONNULL_END
