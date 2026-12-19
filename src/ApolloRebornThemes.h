#import <UIKit/UIKit.h>

// Reborn Themes: the themed sets of extras that go past a color theme (snow,
// festive icons, ...). Each one is listed under Theme Manager > Reborn Themes
// and has its own page of options there, so none of them is spread over other
// settings screens.
//
// A theme registers itself once, at load. The Theme Manager's list, the
// settings routes (and through them settings search) are built from what is
// registered, so adding a theme touches none of them.
NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

@interface ApolloRebornTheme : NSObject
// Stable id. Also the theme's settings route, as "<themeID>-theme".
@property (nonatomic, copy) NSString *themeID;
// The row's title in the list, and the page's title.
@property (nonatomic, copy) NSString *title;
// The row's glyph, an SF Symbol, drawn like the Browse rows' above it.
@property (nonatomic, copy) NSString *symbolName;
// YES while anything of the theme shows. Read each time the list is drawn.
@property (nonatomic, copy) BOOL (^isOn)(void);
// A fresh options page.
@property (nonatomic, copy) UIViewController * (^makePage)(void);
// YES while this theme's art fills one of the places below (a
// ApolloRebornThemeSlot... name). Optional: a theme with no icons leaves it nil.
@property (nonatomic, copy, nullable) BOOL (^fillsSlot)(NSString *slot);
@end

// Main thread. A second theme with an id already listed is ignored.
void ApolloRebornThemesRegister(ApolloRebornTheme *theme);
// In the order they registered.
NSArray<ApolloRebornTheme *> *ApolloRebornThemesAll(void);
NSString *ApolloRebornThemeRouteID(ApolloRebornTheme *theme);

// Posted on the main thread after a theme, or one of its options, went on or
// off, so a list or page that is open redraws its switches.
extern NSString *const ApolloRebornThemesChangedNotification;
void ApolloRebornThemesNoteChanged(void);

// Places only one set of art fits: the tab bar's icons, and the feed shortcut
// icons at the top of the Subreddits list. The last switch turned on wins:
// whoever turns one on claims the place, and every other theme that was
// filling it switches its own off, so the switches always say what shows.
extern NSString *const ApolloRebornThemeSlotTabIcons;
extern NSString *const ApolloRebornThemeSlotListIcons;
// userInfo: ApolloRebornThemeSlotKey (the place) and ApolloRebornThemeOwnerKey
// (the claiming theme's id, or absent when an ordinary setting took it, e.g. a
// picked Icon Style).
extern NSString *const ApolloRebornThemeSlotClaimedNotification;
extern NSString *const ApolloRebornThemeSlotKey;
extern NSString *const ApolloRebornThemeOwnerKey;
void ApolloRebornThemesClaimSlot(NSString *slot, NSString *_Nullable ownerThemeID);
// The theme whose art fills a place right now, or nil when the ordinary
// setting does (for the list icons, Feed Shortcuts > Icon Style).
ApolloRebornTheme *_Nullable ApolloRebornThemesSlotOwner(NSString *slot);

__END_DECLS
NS_ASSUME_NONNULL_END
