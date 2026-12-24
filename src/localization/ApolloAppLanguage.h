#import <Foundation/Foundation.h>

@class ApolloUICatalog;

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// The language of the app itself: menus, settings, buttons, alerts. Never the
// language of posts and comments (that is the Translation feature).
//
// Apollo ships in English only, with its text baked into the binary, so the app
// is translated as it draws: ApolloAppLanguageHooks.xm swaps each piece of UI
// text for its translation on its way into a label. Everything that *reads* text
// back (row matching, menus, title checks) still sees the English original.
// In English nothing is hooked and no catalog is loaded.
//
// Latched before UIKit starts: a change applies on the next launch.

// @"en", or the code of the catalog in use (@"zh-Hans", @"de", …).
NSString *ApolloAppLanguage(void);
BOOL ApolloAppLanguageIsEnglish(void);

// nil in English.
ApolloUICatalog *_Nullable ApolloAppLanguageCatalog(void);

// The translation of one of the app's own strings, or the string itself. Only for
// text that never passes through a label, such as a bitmap or another process.
NSString *ApolloLocalizedUIText(NSString *english);

// The saved choice: nil follows the iPhone.
NSString *_Nullable ApolloAppLanguageChoice(void);
void ApolloAppLanguageSetChoice(NSString *_Nullable code);

// The iPhone's own languages, without the one picked for the app. For anything that
// follows the iPhone rather than the menus, such as the language posts are translated
// into: NSLocale.preferredLanguages starts with the picked language.
NSArray<NSString *> *ApolloAppLanguageDeviceLanguages(void);

// What following the iPhone gives: @"en" when none of its languages has a catalog.
NSString *ApolloAppLanguageMatchingDevice(void);

// The language after the next launch, given the current choice.
NSString *ApolloAppLanguageAfterRestart(void);

// Languages with a catalog in this build, English first.
NSArray<NSString *> *ApolloAppLanguagesIncluded(void);
// Every other iPhone language: its catalog is made once, on this device, by
// translating the app's English text with Google.
NSArray<NSString *> *ApolloAppLanguagesOnDemand(void);

// "Deutsch", and the same language named in the app's current one ("German").
NSString *ApolloAppLanguageNativeName(NSString *code);
NSString *ApolloAppLanguageName(NSString *code);

// `object` (a label) shows Reddit's text from now on: puts its original back if it was translated.
// Called by ApolloSpellingSetExcluded, the marker for such labels.
void ApolloAppLanguageUserContentMarked(id object);

// The hooks that answer by who is asking. Called once, by the last file of the build.
void ApolloInstallAppLanguageReadingHooks(void);

// The app's English text, and where an on-demand language's catalog is kept.
NSArray<NSString *> *ApolloAppLanguageEnglishStrings(void);
NSString *ApolloAppLanguageDownloadedPath(NSString *code);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
