#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// The app's English UI text and its translation into one language, with the
// matching that turns a string about to be drawn into its translation. Foundation
// only, thread-safe, no UIKit (host test: tests/run_app_language_tests.sh).
//
// Keys are the English text exactly as the app draws it. Text that changes is a
// placeholder: {0} for words (a username, a title), {#0} for a number. A
// translation uses the same placeholders in any order. It is a string, or for
// text that depends on a number a dictionary of plural forms
// ({"one": ..., "few": ..., "many": ..., "other": ...}).
@interface ApolloUICatalog : NSObject

@property (nonatomic, readonly) NSString *language;
@property (nonatomic, readonly) NSUInteger count;

- (instancetype)initWithLanguage:(NSString *)language translations:(NSDictionary<NSString *, id> *)translations NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

// nil when the text isn't the app's own, or has no translation.
- (nullable NSString *)translationForText:(nullable NSString *)text;

// What VoiceOver reads for a whole row: the app's words around a title, a name or
// a comment, which stay as they were written.
- (nullable NSString *)spokenTranslationForText:(nullable NSString *)text;

// `translationForText:`, keeping each part's styling: a name inside the sentence keeps its
// own, and text made of several styled pieces is matched piece by piece.
- (nullable NSAttributedString *)translationForAttributedText:(nullable NSAttributedString *)text;

@end

// "one" / "few" / "many" / "other" for a number as the app prints it ("3", "1,204", "2.1K").
NSString *ApolloPluralCategory(NSString *language, NSString *number);

// YES when `translation` (a string or a plural dictionary) uses exactly the placeholders of `key`.
BOOL ApolloUITranslationIsUsable(NSString *key, id _Nullable translation);

NS_ASSUME_NONNULL_END
