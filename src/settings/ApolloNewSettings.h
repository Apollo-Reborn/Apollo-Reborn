#import <UIKit/UIKit.h>
#import "ApolloNewSettingsModel.h"

// A dot in the leading margin of a settings row marks a setting added in an
// update, and every row on the way to it from Settings. Tapping the setting's
// own row once clears it and its trail; a new app icon clears once its pack has
// been looked at. The list lives in ApolloNewSettings.m.
//
// Each settings screen's owner calls ApolloNewSettingsDecorateCell as its rows
// are displayed: the tweak's own screens through ApolloSettingsTableViewController,
// and Apollo's Settings root, General, Mark Read / Hiding Posts, Appearance and
// Filters & Blocks through their single owners. Other native screens show no dots.

NS_ASSUME_NONNULL_BEGIN

__BEGIN_DECLS

// The title a screen's rows are matched under: the controller's title, in
// American spelling. Nil when it has none. Apollo's Settings root passes
// ApolloNewSettingsRootScreen instead.
NSString *_Nullable ApolloNewSettingsScreenTitle(UIViewController *_Nullable controller);

// Shows or hides the dot on a row of table as it is displayed.
void ApolloNewSettingsDecorateCell(UITableView *_Nullable table, UITableViewCell *_Nullable cell,
                                   NSString *_Nullable screen);

// A setting changed which rows show. Redraws the dots on the screens still
// open, since an entry's available: can follow other settings.
void ApolloNewSettingsRowsShownChanged(void);

// Counts a selection that didn't come from a touch (VoiceOver, keyboard) as
// the tap that clears a new setting. Touches are seen by the dotted row itself.
void ApolloNewSettingsRowSelected(UITableViewCell *_Nullable cell, NSString *_Nullable screen);

// For choices that aren't table rows (the icon picker's pack cards and icon
// tiles): shows or hides a dot before label's text, inside view, with label's
// text as the row. The dot redraws itself when a setting is seen.
void ApolloNewSettingsDecorateLabel(UIView *_Nullable view, UILabel *_Nullable label, NSString *_Nullable screen);

// The choice titled row on screen was picked: clears it and its trail if it's new.
void ApolloNewSettingsTitleSelected(NSString *_Nullable screen, NSString *_Nullable row);

// Whether the choice titled row on screen still has its dot.
BOOL ApolloNewSettingsTitleIsNew(NSString *_Nullable screen, NSString *_Nullable row);

// A screen of choices was looked at and left: clears every new choice on it and
// their trails. For screens where picking a choice changes something (an icon
// pack: picking one changes the app icon), so looking is what counts.
void ApolloNewSettingsScreenSeen(NSString *_Nullable screen);

__END_DECLS

NS_ASSUME_NONNULL_END
