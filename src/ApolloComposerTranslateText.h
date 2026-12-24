// ApolloComposerTranslateText — the text side of the composer's Translate
// button (ApolloComposerTranslate.xm): what an engine is handed, and how its
// answer becomes the user's text again.
//
// A comment is Markdown. Engines translate words, but they also "translate"
// what must not change: a link's address, u/ and r/ names, code, a GIF's
// ![gif](giphy|…) token, list and quote markers. So those spans are swapped for
// placeholder words before the text goes out and swapped back after. The placeholder is the all-caps single word the bulk
// translator already uses for links (ApolloTranslation.xm), a shape Google,
// Microsoft, LibreTranslate, Apple Translate and the on-device model all leave
// alone. An engine that drops or repeats one fails the request, so the caller
// tries the next engine instead of posting a comment with a link missing.
//
// A spoiler is one placeholder too, and its words go out as a text of their own:
// word order changes between languages, and with only the >! and !< marked, words
// that belong inside came back outside, in plain sight.
//
// Foundation + NaturalLanguage only: tests/run_composer_translate_text_tests.sh
// compiles this file as shipped on the Mac.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

FOUNDATION_EXPORT NSString *const ApolloComposerTranslationErrorDomain;

typedef NS_ENUM(NSInteger, ApolloComposerTranslationError) {
    // The engine lost, repeated or garbled a link, a name, code or a spoiler.
    ApolloComposerTranslationErrorLostPlaceholder = 1,
    // The engine answered with nothing.
    ApolloComposerTranslationErrorEmpty = 2,
};

@interface ApolloComposerTranslationPayload : NSObject
// The text the user wrote, as given.
@property (nonatomic, copy, readonly) NSString *originalText;
// The original without its outer whitespace, with every protected span swapped
// for a placeholder.
@property (nonatomic, copy, readonly) NSString *engineText;
// What an engine translates, each on its own: engineText, when it has any words,
// then the words of each spoiler.
@property (nonatomic, copy, readonly) NSArray<NSString *> *engineTexts;
// Placeholder -> the span it stands for.
@property (nonatomic, copy, readonly) NSDictionary<NSString *, NSString *> *placeholders;
// NO when nothing is left to translate once the protected spans are set aside
// (only a link, a GIF, a name, emoji or punctuation).
@property (nonatomic, readonly) BOOL hasTranslatableText;
@end

ApolloComposerTranslationPayload *ApolloComposerTranslationPrepare(NSString *text);

// Puts the protected spans, the spoilers and the outer whitespace back. `answers`
// has one for each of the payload's engineTexts. Bold, italic or strikethrough
// that no longer surrounds words is left out. nil, with *error set, when any
// other placeholder is missing, repeated, made up or no longer whole.
NSString *_Nullable ApolloComposerTranslationFinish(ApolloComposerTranslationPayload *payload,
                                                    NSArray<NSString *> *answers,
                                                    NSError *_Nullable *_Nullable error);

// A language model sometimes wraps its answer: quotes, a code fence, the
// """ marks the prompt used (whole, cut short like "", or only at one end), or
// a "Translation:" line. Strips those the engine text doesn't have, keeping
// any quote mark a quotation in the translation needs.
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

// The language to translate from: the text's own guess, else the keyboard's,
// else the device's, and never `target`. A short or mixed text can read as the
// language it is going into ("Vamos Benfica, what a game" reads as Portuguese
// at 0.62), and an engine given the same language twice refuses. nil when all
// that's left is the target.
NSString *_Nullable ApolloComposerTranslationSourceLanguage(NSString *_Nullable detected,
                                                            NSString *_Nullable keyboard,
                                                            NSString *_Nullable device,
                                                            NSString *target);

// The language a thread is written in, from its pieces (the post's title, its
// body, its comments), each read on its own: a name-heavy title read with its
// body can come out as a language nobody in the thread writes. Each sure piece
// votes for its language by confidence and, up to a sentence, by length; the
// title gets half a vote. Reading stops once one language is plainly the
// thread's. nil unless one language has most of the votes. `counted` is how
// many pieces had a sure language; `share` the winner's part.
NSString *_Nullable ApolloComposerTranslationThreadLanguage(NSString *_Nullable title,
                                                            NSArray<NSString *> *pieces,
                                                            NSUInteger *_Nullable counted,
                                                            double *_Nullable share);

__END_DECLS
NS_ASSUME_NONNULL_END
