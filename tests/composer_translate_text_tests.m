#import <Foundation/Foundation.h>
#import "ApolloComposerTranslateText.h"

// Exercises src/ApolloComposerTranslateText.m as shipped: which parts of a
// comment an engine never sees, how its answer becomes the user's text again,
// what counts as a broken answer, and the language guesses the menu leans on.

static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { failures++; NSLog(@"FAIL: %s", msg); } } while (0)
#define CHECK_EQ(actual, expected, msg) do { \
    id a_ = (actual); id e_ = (expected); \
    if (!(a_ == e_ || [a_ isEqual:e_])) { failures++; NSLog(@"FAIL: %s\n  got      [%@]\n  expected [%@]", msg, a_, e_); } \
} while (0)

// What an engine got, with each placeholder shown as its span, so a test can
// say "the engine saw these words and nothing else".
static NSString *EngineWords(ApolloComposerTranslationPayload *payload) {
    NSMutableString *text = [payload.engineText mutableCopy];
    for (NSString *placeholder in payload.placeholders) {
        [text replaceOccurrencesOfString:placeholder withString:@"\u2022" options:0 range:NSMakeRange(0, text.length)];
    }
    return text;
}

// An engine that hands the text straight back must give back exactly what the
// user wrote.
static void CheckRoundTrip(NSString *text, const char *msg) {
    ApolloComposerTranslationPayload *payload = ApolloComposerTranslationPrepare(text);
    NSError *error = nil;
    NSString *back = ApolloComposerTranslationFinish(payload, payload.engineText, &error);
    CHECK_EQ(back, text, msg);
    CHECK(error == nil, msg);
}

// A stand-in engine: swaps whole English words for Portuguese ones and leaves
// everything else (placeholders included) as it found it.
static NSString *FakeEngine(NSString *text) {
    NSDictionary<NSString *, NSString *> *words = @{
        @"thanks": @"obrigado", @"Thanks": @"Obrigado", @"for": @"por", @"everything": @"tudo",
        @"see": @"veja", @"this": @"isto", @"link": @"link", @"great": @"grande", @"goal": @"golo",
        @"ask": @"pergunta", @"in": @"em", @"bold": @"negrito", @"and": @"e", @"spoiler": @"spoiler",
        @"he": @"ele", @"leaves": @"sai", @"first": @"primeiro", @"second": @"segundo", @"quote": @"citação",
        @"Look": @"Olha", @"at": @"para", @"me": @"mim", @"code": @"código", @"run": @"corre",
    };
    NSMutableString *out = [NSMutableString string];
    NSScanner *scanner = [NSScanner scannerWithString:text];
    scanner.charactersToBeSkipped = nil;
    NSCharacterSet *wordChars = NSCharacterSet.alphanumericCharacterSet;
    while (!scanner.isAtEnd) {
        NSString *chunk = nil;
        if ([scanner scanCharactersFromSet:wordChars intoString:&chunk]) {
            [out appendString:words[chunk] ?: chunk];
        } else if ([scanner scanUpToCharactersFromSet:wordChars intoString:&chunk]) {
            [out appendString:chunk];
        }
    }
    return out;
}

static NSString *Translate(NSString *text) {
    ApolloComposerTranslationPayload *payload = ApolloComposerTranslationPrepare(text);
    NSError *error = nil;
    NSString *result = ApolloComposerTranslationFinish(payload, FakeEngine(payload.engineText), &error);
    if (!result) NSLog(@"translate failed: %@", error);
    return result;
}

static void TestProtectedSpans(void) {
    ApolloComposerTranslationPayload *p;

    p = ApolloComposerTranslationPrepare(@"see [this link](https://example.com/a_b?c=1 \"Title\") please");
    CHECK_EQ(EngineWords(p), @"see [this link] \u2022 please", "a markdown link's words go out, its target doesn't");

    p = ApolloComposerTranslationPrepare(@"look at https://en.wikipedia.org/wiki/Foo_(bar). Thanks");
    CHECK([p.engineText rangeOfString:@"wikipedia"].location == NSNotFound, "a bare link is kept from the engine");
    CHECK([EngineWords(p) hasSuffix:@"\u2022. Thanks"], "the sentence's full stop after a bare link stays with the sentence");

    p = ApolloComposerTranslationPrepare(@"ask u/spez and /r/AskReddit or r/brasil");
    CHECK_EQ(EngineWords(p), @"ask \u2022 and \u2022 or \u2022", "u/ and r/ names are kept");

    p = ApolloComposerTranslationPrepare(@"user/name is not a mention");
    CHECK_EQ(EngineWords(p), @"user/name is not a mention", "a path that happens to contain r/ is left alone");

    p = ApolloComposerTranslationPrepare(@"run `make package` first");
    CHECK_EQ(EngineWords(p), @"run \u2022 first", "inline code is kept");

    p = ApolloComposerTranslationPrepare(@"code:\n\n```\nlet x = 1\n```\n\nafter");
    CHECK_EQ(EngineWords(p), @"code:\n\n\u2022\n\nafter", "a fenced code block is kept whole");

    p = ApolloComposerTranslationPrepare(@"code:\n\n    let x = 1\n    print(x)\n\nafter");
    CHECK_EQ(EngineWords(p), @"code:\n\n\u2022\n\nafter", "an indented code block is kept whole");

    p = ApolloComposerTranslationPrepare(@"great goal ![gif](giphy|abc123|downsized) wow");
    CHECK_EQ(EngineWords(p), @"great goal \u2022 wow", "a GIF token is kept");

    p = ApolloComposerTranslationPrepare(@"he leaves >!in June!< sadly");
    CHECK_EQ(EngineWords(p), @"he leaves \u2022 in June \u2022 sadly", "spoiler markers are kept, the words inside go out");

    p = ApolloComposerTranslationPrepare(@"this is **really bold** and ~~gone~~ and *soft*");
    CHECK_EQ(EngineWords(p), @"this is \u2022 really bold \u2022 and \u2022 gone \u2022 and \u2022 soft \u2022",
             "bold, strikethrough and italic markers are kept, the words go out");

    p = ApolloComposerTranslationPrepare(@"snake_case_name and 2*3*4 stay");
    CHECK_EQ(EngineWords(p), @"snake_case_name and 2*3*4 stay", "underscores and stars inside words aren't emphasis");

    p = ApolloComposerTranslationPrepare(@"> quote line\n\n- first\n- second\n1. one\n# Heading");
    CHECK_EQ(EngineWords(p), @"\u2022 quote line\n\n\u2022 first\n\u2022 second\n\u2022 one\n\u2022 Heading",
             "quote, list and heading markers are kept");

    p = ApolloComposerTranslationPrepare(@"above\n\n---\n\nbelow &amp; more");
    CHECK_EQ(EngineWords(p), @"above\n\n\u2022\n\nbelow \u2022 more", "a rule line and an entity are kept");

    p = ApolloComposerTranslationPrepare(@"`see https://x.com u/me`");
    CHECK_EQ((id)@(p.placeholders.count), (id)@1, "a link and a name inside code belong to the code");

    p = ApolloComposerTranslationPrepare(@"![gif](giphy|abc) https://example.com u/spez \U0001F602");
    CHECK(!p.hasTranslatableText, "only a GIF, a link, a name and an emoji: nothing to translate");
    p = ApolloComposerTranslationPrepare(@"  \n ");
    CHECK(!p.hasTranslatableText, "blank text: nothing to translate");
    p = ApolloComposerTranslationPrepare(@"ok https://example.com");
    CHECK(p.hasTranslatableText, "one word beside a link is still something to translate");
}

static void TestRoundTrips(void) {
    CheckRoundTrip(@"plain words", "plain text");
    CheckRoundTrip(@"\n\n  Thanks for everything  \n\n", "outer whitespace");
    CheckRoundTrip(@"    indented code first line\n\nThanks", "a first line indented as code keeps its indent");
    CheckRoundTrip(@"see [this link](https://example.com \"t\"), and https://x.com/a_(b). u/me r/brasil", "links and names");
    CheckRoundTrip(@"> quote\n> more\n\n- a\n  - nested\n1) one\n\n```swift\nlet x = 1\n```\n", "block markdown");
    CheckRoundTrip(@"**bold** __strong__ ~~struck~~ *it* _it_ >!spoiler!< `code` ![gif](giphy|x)", "inline markdown");
    CheckRoundTrip(@"Unclosed ```\ncode to the end", "an unclosed fence runs to the end");
    CheckRoundTrip(@"Emoji \U0001F44D\U0001F3FD and caf\u00E9 &gt; &#128512;", "emoji and entities");
}

static void TestTranslations(void) {
    CHECK_EQ(Translate(@"Thanks for everything, see [this link](https://example.com/x)!"),
             @"Obrigado por tudo, veja [isto link](https://example.com/x)!",
             "words change, the link's target doesn't");
    CHECK_EQ(Translate(@"this is **bold** and >!spoiler!<"), @"isto is **negrito** e >!spoiler!<",
             "markers hug their words again");
    CHECK_EQ(Translate(@"- first\n- second\n\n> quote"), @"- primeiro\n- segundo\n\n> citação", "list and quote markers stay put");
    CHECK_EQ(Translate(@"Look at me ![gif](giphy|abc|downsized)\n"), @"Olha para mim ![gif](giphy|abc|downsized)\n",
             "a GIF and the trailing line break come back");
    CHECK_EQ(Translate(@"run `make`\n\n    code block\n"), @"corre `make`\n\n    code block\n", "code is never translated");
}

static void TestBrokenEngineAnswers(void) {
    ApolloComposerTranslationPayload *payload = ApolloComposerTranslationPrepare(@"see https://example.com now");
    NSString *placeholder = payload.placeholders.allKeys.firstObject;
    NSError *error = nil;
    CHECK(ApolloComposerTranslationFinish(payload, @"veja agora", &error) == nil, "a lost link fails");
    CHECK(error.code == ApolloComposerTranslationErrorLostPlaceholder, "lost link is a placeholder error");

    error = nil;
    NSString *twice = [NSString stringWithFormat:@"veja %@ agora %@", placeholder, placeholder];
    CHECK(ApolloComposerTranslationFinish(payload, twice, &error) == nil, "a repeated link fails");

    error = nil;
    NSString *broken = [placeholder stringByReplacingOccurrencesOfString:@"TOKEN" withString:@" TOKEN"];
    CHECK(ApolloComposerTranslationFinish(payload, [NSString stringWithFormat:@"veja %@ agora", broken], &error) == nil,
          "a placeholder split in two fails");

    error = nil;
    CHECK(ApolloComposerTranslationFinish(payload, @"  \n", &error) == nil, "an empty answer fails");
    CHECK(error.code == ApolloComposerTranslationErrorEmpty, "empty answer is its own error");

    error = nil;
    NSString *lower = [NSString stringWithFormat:@"veja %@ agora", placeholder.lowercaseString];
    CHECK_EQ(ApolloComposerTranslationFinish(payload, lower, &error), @"veja https://example.com agora",
             "a placeholder the engine lowercased still counts");
}

static void TestModelCleanup(void) {
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"Olá a todos\"", @"Hello everyone"), @"Olá a todos", "quotes go");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\u201COlá\u201D", @"Hello"), @"Olá", "curly quotes go");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"Sim\", disse ele. \"Não\"", @"\"Yes\", he said. \"No\""),
             @"\"Sim\", disse ele. \"Não\"", "quotes the user wrote stay");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"Sim\" e \"Não\"", @"Yes and no"), @"\"Sim\" e \"Não\"",
             "two quotations aren't one wrapper");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"\nOlá\n\"\"\"", @"Hello"), @"Olá", "the prompt's block goes");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"\nOlá", @"Hello"), @"Olá", "an opening mark alone goes");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"Olá\n\"\"\"", @"Hello"), @"Olá", "a closing mark alone goes");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"\nEle disse \"não\"\n\"\"\"", @"He said \"no\""),
             @"Ele disse \"não\"", "a quotation next to the closing mark stays whole");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"\n\"\"\"oi\"\"\"\n\"\"\"", @"\"\"\"hi\"\"\""), @"\"\"\"oi\"\"\"",
             "triple quotes the user wrote stay, the prompt's go");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"oi\"\"\"", @"\"\"\"hi\"\"\""), @"\"\"\"oi\"\"\"",
             "triple quotes the user wrote stay without the prompt's");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"", @"Hello"), @"", "a mark with nothing in it is empty");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"```\nOlá\n```", @"Hello"), @"Olá", "a code fence goes");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"Olá\n```", @"Hello"), @"Olá", "a closing fence alone goes");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"Translation:\nOlá a todos", @"Hello everyone"), @"Olá a todos",
             "a label line goes");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"Notas:\nUm", @"Notes:\nOne"), @"Notas:\nUm",
             "a first line the user wrote with a colon stays");
}

// An answer from an iPhone: the opening mark came back, the closing one didn't,
// and the comment was left with """ on its own line above the translation.
static void TestModelAnswerEndToEnd(void) {
    ApolloComposerTranslationPayload *payload =
        ApolloComposerTranslationPrepare(@"Yeah I see what you're doing and I won't tolerate it ");
    NSString *cleaned = ApolloComposerTranslationCleanModelOutput(
        @"\"\"\"\nSim, eu vejo o que você está fazendo e não vou tolerar isso", payload.engineText);
    NSError *error = nil;
    CHECK_EQ(ApolloComposerTranslationFinish(payload, cleaned, &error),
             @"Sim, eu vejo o que você está fazendo e não vou tolerar isso ", "only the translation is left");

    error = nil;
    CHECK(ApolloComposerTranslationFinish(payload, @"APOLLOTRANSLATIONKEEP0TOKEN, sim", &error) == nil,
          "a placeholder the text never had fails");
    CHECK(error.code == ApolloComposerTranslationErrorLostPlaceholder, "an invented placeholder is a placeholder error");
}

static void TestLanguages(void) {
    CHECK_EQ(ApolloComposerTranslationBaseLanguageCode(@"pt-BR"), @"pt", "region dropped");
    CHECK_EQ(ApolloComposerTranslationBaseLanguageCode(@"zh-Hans"), @"zh", "script dropped");
    CHECK_EQ(ApolloComposerTranslationBaseLanguageCode(@"nb"), @"no", "Bokmål is Norwegian");
    CHECK_EQ(ApolloComposerTranslationBaseLanguageCode(@"iw"), @"he", "old Hebrew code");
    CHECK_EQ(ApolloComposerTranslationBaseLanguageCode(@"en_US"), @"en", "underscore form");
    CHECK(ApolloComposerTranslationBaseLanguageCode(@"und") == nil, "undetermined is nothing");
    CHECK(ApolloComposerTranslationBaseLanguageCode(@"") == nil, "empty is nothing");
    CHECK(ApolloComposerTranslationBaseLanguageCode(@"12") == nil, "digits are nothing");

    double confidence = 0;
    CHECK_EQ(ApolloComposerTranslationDetectLanguage(@"Obrigado por tudo, campeão. Foi uma época inesquecível e vamos sentir a tua falta.", 0.5, &confidence),
             @"pt", "Portuguese reads as Portuguese");
    CHECK(confidence >= 0.5, "with some confidence");
    CHECK_EQ(ApolloComposerTranslationDetectLanguage(@"Thanks for everything, see you next season at the stadium!", 0.5, NULL),
             @"en", "English reads as English");
    CHECK(ApolloComposerTranslationDetectLanguage(@"https://example.com u/spez \U0001F602", 0.5, NULL) == nil,
          "links, names and emoji have no language");
    CHECK(ApolloComposerTranslationDetectLanguage(@"ok", 0.5, NULL) == nil, "two letters is too little");
}

int main(void) {
    @autoreleasepool {
        TestProtectedSpans();
        TestRoundTrips();
        TestTranslations();
        TestBrokenEngineAnswers();
        TestModelCleanup();
        TestModelAnswerEndToEnd();
        TestLanguages();
        if (failures) {
            NSLog(@"%d composer translate text check(s) failed", failures);
            return 1;
        }
        NSLog(@"composer translate text: all checks passed");
    }
    return 0;
}
