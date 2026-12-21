// ApolloComposerTranslateText — the text side of the composer's Translate
// button (ApolloComposerTranslate.xm): what an engine is handed, and how its
// answer becomes the user's text again.
//
// A comment is Markdown. Engines translate words, but they also "translate"
// what must not change: a link's address, u/ and r/ names, code, a GIF's
// ![gif](giphy|…) token, the >! !< of a spoiler, list and quote markers. So
// those spans are swapped for placeholder words before the text goes out and
// swapped back after. The placeholder is the all-caps single word the bulk
// translator already uses for links (ApolloTranslation.xm), a shape Google,
// Microsoft, LibreTranslate, Apple Translate and the on-device model all leave
// alone. An engine that drops or repeats one fails the request, so the caller
// tries the next engine instead of posting a comment with a link missing.
//
// Foundation + NaturalLanguage only: tests/run_composer_translate_text_tests.sh
// compiles this file as shipped on the Mac.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

FOUNDATION_EXPORT NSString *const ApolloComposerTranslationErrorDomain;

typedef NS_ENUM(NSInteger, ApolloComposerTranslationError) {
    // The engine lost, repeated or garbled a placeholder.
    ApolloComposerTranslationErrorLostPlaceholder = 1,
    // The engine answered with nothing.
    ApolloComposerTranslationErrorEmpty = 2,
};

@interface ApolloComposerTranslationPayload : NSObject
// The text the user wrote, as given.
@property (nonatomic, copy, readonly) NSString *originalText;
// What an engine translates: the original without its outer whitespace, with
// every protected span swapped for a placeholder.
@property (nonatomic, copy, readonly) NSString *engineText;
// Placeholder -> the span it stands for.
@property (nonatomic, copy, readonly) NSDictionary<NSString *, NSString *> *placeholders;
// NO when nothing is left to translate once the protected spans are set aside
// (only a link, a GIF, a name, emoji or punctuation).
@property (nonatomic, readonly) BOOL hasTranslatableText;
@end

ApolloComposerTranslationPayload *ApolloComposerTranslationPrepare(NSString *text);

// Puts the protected spans and the outer whitespace back. nil, with *error set,
// when a placeholder is missing, repeated, made up or no longer whole.
NSString *_Nullable ApolloComposerTranslationFinish(ApolloComposerTranslationPayload *payload,
                                                    NSString *engineOutput,
                                                    NSError *_Nullable *_Nullable error);

// A language model sometimes wraps its answer: quotes, a code fence, the
// """ marks the prompt used (both, or only one of them), or a "Translation:"
// line. Strips those when the engine text had none of them.
NSString *ApolloComposerTranslationCleanModelOutput(NSString *output, NSString *engineText);

// Base language code for an identifier: "pt-BR" -> "pt", "zh-Hans" -> "zh",
// "nb" -> "no", the withdrawn "iw"/"in" -> "he"/"id". nil for "und" or junk.
NSString *_Nullable ApolloComposerTranslationBaseLanguageCode(NSString *_Nullable identifier);

// The language of a piece of text (placeholders and protected spans set aside),
// as a base code, with the recognizer's confidence (0...1). nil when there is
// too little text to tell or the best guess is under `minimumConfidence`.
NSString *_Nullable ApolloComposerTranslationDetectLanguage(NSString *text,
                                                            double minimumConfidence,
                                                            double *_Nullable confidence);

__END_DECLS
NS_ASSUME_NONNULL_END
