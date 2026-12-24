#import <Foundation/Foundation.h>

// Which settings rows get a "new" dot. Foundation-only, so the host harness
// (tests/run_new_settings_tests.sh) builds it as is. ApolloNewSettings.m has
// the list of new settings and draws the dots.

NS_ASSUME_NONNULL_BEGIN

// The title rows on Apollo's Settings root are matched under. Every path starts there.
extern NSString *const ApolloNewSettingsRootScreen;

typedef NS_ENUM(NSInteger, ApolloNewSettingsRowMark) {
    ApolloNewSettingsRowMarkNone = 0,
    ApolloNewSettingsRowMarkTrail,    // the row leads to a new setting
    ApolloNewSettingsRowMarkSetting,  // the row is a new setting
};

// A setting added in an update. Its path is the titles of the rows a user taps
// from the Settings root to reach it, ending with the setting's own row, e.g.
// @[@"Apollo Reborn", @"Interface", @"Tab Bar Position"]. Each screen is matched
// by its title, which is the title of the row that opens it.
@interface ApolloNewSetting : NSObject
+ (instancetype)settingAtPath:(NSArray<NSString *> *)path;
// available: whether this device and build show the row at all; nil means always.
+ (instancetype)settingAtPath:(NSArray<NSString *> *)path available:(nullable BOOL (^)(void))available;
@property (nonatomic, copy, readonly) NSArray<NSString *> *path;
// The path joined with " > ". It is what the seen list stores.
@property (nonatomic, copy, readonly) NSString *identifier;
@property (nonatomic, copy, readonly, nullable) BOOL (^available)(void);
@end

__BEGIN_DECLS

// How the row titled row on the screen titled screen is marked. Titles compare
// trimmed and case-insensitively, without inline images (U+FFFC). A row that is
// both a new setting and on the way to another is marked as the setting.
ApolloNewSettingsRowMark ApolloNewSettingsMarkForRow(NSArray<ApolloNewSetting *> *settings,
                                                     NSSet<NSString *> *seen,
                                                     NSString *screen, NSString *row);

// The identifiers of the unseen settings whose own row this is.
NSArray<NSString *> *ApolloNewSettingsIdentifiersAtRow(NSArray<ApolloNewSetting *> *settings,
                                                       NSSet<NSString *> *seen,
                                                       NSString *screen, NSString *row);

// The identifiers of the unseen settings whose own row is on screen.
NSArray<NSString *> *ApolloNewSettingsIdentifiersOnScreen(NSArray<ApolloNewSetting *> *settings,
                                                          NSSet<NSString *> *seen, NSString *screen);

// YES while any available setting is unseen.
BOOL ApolloNewSettingsHasUnseen(NSArray<ApolloNewSetting *> *settings, NSSet<NSString *> *seen);

// The seen list to keep at launch. stored is nil on the first launch with this
// feature: a new install starts having seen every listed setting, an update
// none. Identifiers no longer listed are dropped.
NSArray<NSString *> *ApolloNewSettingsSeenAtLaunch(NSArray<ApolloNewSetting *> *settings,
                                                   NSArray *_Nullable stored, BOOL newInstall);

__END_DECLS

NS_ASSUME_NONNULL_END
