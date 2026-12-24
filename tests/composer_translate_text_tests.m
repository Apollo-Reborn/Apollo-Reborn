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
    NSString *back = ApolloComposerTranslationFinish(payload, payload.engineTexts, &error);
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
    NSMutableArray<NSString *> *answers = [NSMutableArray array];
    for (NSString *words in payload.engineTexts) [answers addObject:FakeEngine(words)];
    NSString *result = ApolloComposerTranslationFinish(payload, answers, &error);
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
    CHECK_EQ(EngineWords(p), @"he leaves \u2022 sadly", "a spoiler is one span");
    CHECK_EQ(p.engineTexts, (@[ p.engineText, @"in June" ]), "a spoiler's words go out on their own");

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
    CHECK(ApolloComposerTranslationFinish(payload, @[ @"veja agora" ], &error) == nil, "a lost link fails");
    CHECK(error.code == ApolloComposerTranslationErrorLostPlaceholder, "lost link is a placeholder error");

    error = nil;
    NSString *twice = [NSString stringWithFormat:@"veja %@ agora %@", placeholder, placeholder];
    CHECK(ApolloComposerTranslationFinish(payload, @[ twice ], &error) == nil, "a repeated link fails");

    error = nil;
    NSString *broken = [placeholder stringByReplacingOccurrencesOfString:@"TOKEN" withString:@" TOKEN"];
    CHECK_EQ(ApolloComposerTranslationFinish(payload, @[ [NSString stringWithFormat:@"veja %@ agora", broken] ], &error),
             @"veja https://example.com agora", "a placeholder split in two still counts");
    broken = [placeholder stringByReplacingOccurrencesOfString:@"TOKEN" withString:@" JETON"];
    CHECK(ApolloComposerTranslationFinish(payload, @[ [NSString stringWithFormat:@"veja %@ agora", broken] ], &error) == nil,
          "one with a piece that can't be told from the text fails");

    error = nil;
    CHECK(ApolloComposerTranslationFinish(payload, @[ @"  \n" ], &error) == nil, "an empty answer fails");
    CHECK(error.code == ApolloComposerTranslationErrorEmpty, "empty answer is its own error");

    error = nil;
    NSString *lower = [NSString stringWithFormat:@"veja %@ agora", placeholder.lowercaseString];
    CHECK_EQ(ApolloComposerTranslationFinish(payload, @[ lower ], &error), @"veja https://example.com agora",
             "a placeholder the engine lowercased still counts");
}

// Word order moves in many languages: what an engine puts outside a spoiler's
// marks is read by everyone.
static void TestSpoilers(void) {
    // "She finds out that >!he is her father!<" in German, where the verb goes last.
    ApolloComposerTranslationPayload *p = ApolloComposerTranslationPrepare(@"She finds out >!he is her father!<.");
    CHECK_EQ(p.engineTexts, (@[ @"She finds out APOLLOTRANSLATIONKEEP0TOKEN.", @"he is her father" ]), "two texts go out");
    NSError *error = nil;
    CHECK_EQ(ApolloComposerTranslationFinish(p, (@[ @"APOLLOTRANSLATIONKEEP0TOKEN, findet sie heraus.", @"er ist ihr Vater" ]), &error),
             @">!er ist ihr Vater!<, findet sie heraus.", "the spoiler moves as one, its words stay inside");
    CHECK(ApolloComposerTranslationFinish(p, @[ @"Sie findet APOLLOTRANSLATIONKEEP0TOKEN heraus." ], &error) == nil &&
          error.code == ApolloComposerTranslationErrorEmpty, "a spoiler with no answer fails");

    p = ApolloComposerTranslationPrepare(@">!he dies!<");
    CHECK_EQ(p.engineTexts, @[ @"he dies" ], "a comment that is all spoiler sends only its words");
    CHECK_EQ(ApolloComposerTranslationFinish(p, @[ @"er stirbt" ], &error), @">!er stirbt!<", "and comes back as one");

    p = ApolloComposerTranslationPrepare(@"a >!see **this** at https://x.com/a, u/me!< b >!goal!<");
    CHECK_EQ(p.engineTexts[1], @"see APOLLOTRANSLATIONKEEP0TOKEN this APOLLOTRANSLATIONKEEP1TOKEN at "
                                "APOLLOTRANSLATIONKEEP2TOKEN, APOLLOTRANSLATIONKEEP3TOKEN",
             "links, names and formatting inside a spoiler are kept too");
    CHECK_EQ(p.engineTexts.lastObject, @"goal", "each spoiler is its own text");
    CHECK_EQ(Translate(@"see >!this **goal**!< and >!for me!<\n\n>!spoiler!<"),
             @"veja >!isto **golo**!< e >!por mim!<\n\n>!spoiler!<", "several spoilers");

    p = ApolloComposerTranslationPrepare(@"`>!not one!<` but >!run `make`!<");
    CHECK_EQ(EngineWords(p), @"\u2022 but \u2022", "spoiler marks in code stay code; code in a spoiler goes with it");
    CHECK_EQ(p.engineTexts.lastObject, @"run APOLLOTRANSLATIONKEEP0TOKEN", "and isn't translated there");
    p = ApolloComposerTranslationPrepare(@"hi >!\U0001F602!<");
    CHECK_EQ(p.engineTexts, @[ @"hi APOLLOTRANSLATIONKEEP0TOKEN" ], "a spoiler without words isn't sent");
    CheckRoundTrip(@"a >!open spoiler\n\nb!< and !< c", "marks that don't pair up");
    CheckRoundTrip(@"> >!quoted **spoiler**!< then\n- >!item!<\n>!two\nlines!<", "spoilers in blocks");
    CheckRoundTrip(@">! padded !<", "spaces inside the marks");
    CHECK_EQ(ApolloComposerTranslationDetectLanguage(@">!Ela descobre que ele é o pai dela no último episódio!<", 0.5, NULL), @"pt",
             "a spoiler's words tell the language too");
}

static void TestBrokenFormatting(void) {
    ApolloComposerTranslationPayload *p = ApolloComposerTranslationPrepare(@"this is **really bold** ok");
    NSString *open = @"APOLLOTRANSLATIONKEEP0TOKEN", *close = @"APOLLOTRANSLATIONKEEP1TOKEN";
    // What comes back for each answer: bold where it still surrounds words on one
    // line, and the words without it anywhere else.
    NSDictionary<NSString *, NSString *> *answers = @{
        @"isto é <b> negrito </b> ok": @"isto é **negrito** ok",
        @"<b> negrito </b>": @"**negrito**",
        @"isto é negrito <b> </b> ok": @"isto é negrito ok",
        @"isto é negrito <b> </b>.": @"isto é negrito.",
        @"isto é </b> negrito <b> ok": @"isto é negrito ok",
        @"isto é <b> negrito\n</b> ok": @"isto é negrito\n ok",
        @"isto é <b> negrito ok": @"isto é negrito ok",
        @"isto é negrito ok": @"isto é negrito ok",
        @"<b> isto </b> é <b> negrito </b> ok": @"isto é negrito ok",
    };
    for (NSString *answer in answers) {
        NSString *output = [[answer stringByReplacingOccurrencesOfString:@"<b>" withString:open]
            stringByReplacingOccurrencesOfString:@"</b>" withString:close];
        CHECK_EQ(ApolloComposerTranslationFinish(p, @[ output ], NULL), answers[answer], "bold stays around words or goes");
    }
    p = ApolloComposerTranslationPrepare(@"this is **really _bold_ text** ok");
    NSString *nested = @"isto é negrito APOLLOTRANSLATIONKEEP0TOKEN APOLLOTRANSLATIONKEEP1TOKEN APOLLOTRANSLATIONKEEP2TOKEN APOLLOTRANSLATIONKEEP3TOKEN ok";
    CHECK_EQ(ApolloComposerTranslationFinish(p, @[ nested ], NULL), @"isto é negrito ok", "markers around nothing but markers go");

    // Apple Translate's German for "He dies, >!she survives!<".
    p = ApolloComposerTranslationPrepare(@"He dies, >!she survives!<");
    CHECK_EQ(ApolloComposerTranslationFinish(p, @[ @"Er stirbt, APOLLOTRANSLATIONBEHALTEN0TOKEN", @"Sie überlebt" ], NULL),
             @"Er stirbt, >!Sie überlebt!<", "a placeholder with a translated word in it is still that one");
    CHECK(ApolloComposerTranslationFinish(p, @[ @"Er stirbt, APOLLOTRANSLATIONBEHALTEN1TOKEN", @"Sie überlebt" ], NULL) == nil,
          "a number that was never sent fails");
    CheckRoundTrip(@"**\U0001F602** and **[a](https://x.com)** and **`x`** and ***both***", "bold around things that aren't words");

    p = ApolloComposerTranslationPrepare(@"see [this link](https://x.com) please");
    CHECK(ApolloComposerTranslationFinish(p, @[ @"veja [este link], APOLLOTRANSLATIONKEEP0TOKEN" ], NULL) == nil,
          "an address away from its link's words fails");
}

static void TestCode(void) {
    ApolloComposerTranslationPayload *p = ApolloComposerTranslationPrepare(@"```make``` is great\n\nThanks for everything");
    CHECK_EQ(EngineWords(p), @"\u2022 is great\n\nThanks for everything", "backticks closed on the same line are inline code");
    p = ApolloComposerTranslationPrepare(@"```\nlet x\n```\nThanks");
    CHECK_EQ(EngineWords(p), @"\u2022\nThanks", "a real fence is still one");

    p = ApolloComposerTranslationPrepare(@"- first\n\n    second paragraph\n    and more\n\nafter");
    CHECK_EQ(EngineWords(p), @"\u2022 first\n\n\u2022 second paragraph\n\u2022 and more\n\nafter", "a list item's second paragraph goes out");
    CHECK_EQ(Translate(@"1. first\n\n    see this\n\n    see me"), @"1. primeiro\n\n    veja isto\n\n    veja mim", "and keeps its indent");
    p = ApolloComposerTranslationPrepare(@"- first\n\n        let x = 1\n\nafter");
    CHECK_EQ(EngineWords(p), @"\u2022 first\n\n\u2022\n\nafter", "code under a list item is code");
    p = ApolloComposerTranslationPrepare(@"- first\n\nafter\n\n    let x = 1");
    CHECK_EQ(EngineWords(p), @"\u2022 first\n\nafter\n\n\u2022", "a paragraph at the margin ends the list");
    CheckRoundTrip(@"- a\n\n    - b\n\n        c\n\n    d", "nested items and their paragraphs");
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
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"Translation:\n\"Olá\"", @"Hello"), @"Olá",
             "quotes under a label line go too");

    // The prompt's marks come back in other shapes on a phone.
    NSString *phone = @"It's honestly incredible to see this team. even losing so early. You already know they're going to come back. ";
    NSString *phoneAnswer = @"É honestamente incrível ver este time. mesmo perdendo tão cedo. Você já sabe que eles vão voltar.";
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput([@"\"\"" stringByAppendingString:phoneAnswer], phone), phoneAnswer,
             "two marks stuck to the start go");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput([@"\"" stringByAppendingString:phoneAnswer], phone), phoneAnswer,
             "one mark stuck to the start goes");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput([@"\"\"\"\"\"" stringByAppendingString:phoneAnswer], phone), phoneAnswer,
             "five marks at the start go");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput([@"\"\"\"\n\"\"" stringByAppendingString:phoneAnswer], phone), phoneAnswer,
             "a block mark and two more go");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput([@"\"\"\n" stringByAppendingString:phoneAnswer], phone), phoneAnswer,
             "two marks on their own line go");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput([phoneAnswer stringByAppendingString:@"\"\""], phone), phoneAnswer,
             "two marks at the end go");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput([NSString stringWithFormat:@"\u201C\u201C%@\u201D", phoneAnswer], phone),
             phoneAnswer, "curly marks of uneven count go");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\u00AB Bonjour \u00BB", @"Hello"), @"Bonjour", "spaced guillemets go");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"\"\"\"", @"Hello"), @"", "nothing but marks is empty");

    // Marks a quotation in the translation needs stay.
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"Ele disse \"não\"\"\"\"", @"He said \"no\""),
             @"Ele disse \"não\"", "a closing quote stuck to the block mark stays");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"\n\"Nunca mais\" ele disse\n\"\"\"", @"\"Never again\" he said"),
             @"\"Nunca mais\" ele disse", "an opening quote the user wrote stays");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"\nEu gosto muito de \"Star Wars\"\n\"\"\"",
                                                       @"I like \"Star Wars\" a lot"),
             @"Eu gosto muito de \"Star Wars\"", "a quotation the translation moved to the end keeps its mark");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"Star Wars\" é ótimo", @"I think Star Wars is great"),
             @"\"Star Wars\" é ótimo", "a quotation the translation added at the start keeps its mark");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"\nMeu celular de 6\"\n\"\"\"", @"My 6\" phone"),
             @"Meu celular de 6\"", "an inch mark at the end stays");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\"\"\"\n\u300Cもう二度と\u300Dと彼は言った\n\"\"\"", @"\"Never again\" he said"),
             @"\u300Cもう二度と\u300Dと彼は言った", "corner brackets for the user's quote stay");
    CHECK_EQ(ApolloComposerTranslationCleanModelOutput(@"\u300Cもう二度と\u300Dと彼は言った", @"\"Never again\" he said"),
             @"\u300Cもう二度と\u300Dと彼は言った", "an answer without extra marks is left alone");
}

// An answer from an iPhone: the opening mark came back, the closing one didn't,
// and the comment was left with """ on its own line above the translation.
static void TestModelAnswerEndToEnd(void) {
    ApolloComposerTranslationPayload *payload =
        ApolloComposerTranslationPrepare(@"Yeah I see what you're doing and I won't tolerate it ");
    NSString *cleaned = ApolloComposerTranslationCleanModelOutput(
        @"\"\"\"\nSim, eu vejo o que você está fazendo e não vou tolerar isso", payload.engineText);
    NSError *error = nil;
    CHECK_EQ(ApolloComposerTranslationFinish(payload, @[ cleaned ], &error),
             @"Sim, eu vejo o que você está fazendo e não vou tolerar isso ", "only the translation is left");

    // The second one: two marks stuck to the start, the closing ones gone.
    ApolloComposerTranslationPayload *second = ApolloComposerTranslationPrepare(
        @"It's honestly incredible to see this team. even losing so early. You already know they're going to come back. ");
    error = nil;
    CHECK_EQ(ApolloComposerTranslationFinish(second, @[ ApolloComposerTranslationCleanModelOutput(
                 @"\"\"É honestamente incrível ver este time. mesmo perdendo tão cedo. Você já sabe que eles vão voltar.",
                 second.engineText) ], &error),
             @"É honestamente incrível ver este time. mesmo perdendo tão cedo. Você já sabe que eles vão voltar. ",
             "no marks are left above or before the translation");

    error = nil;
    CHECK(ApolloComposerTranslationFinish(payload, @[ @"APOLLOTRANSLATIONKEEP0TOKEN, sim" ], &error) == nil,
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

// A match thread: an English, name-heavy title and report over a thread of
// Portuguese comments. Title and body read together came out Indonesian.
static void TestThreadLanguage(void) {
    NSString *title = @"Match Thread: Rio Ave vs Benfica | Primeira Liga | Matchday 15 | 21 Dec 18:45 WET";
    NSString *body = @"**Rio Ave 1–2 Benfica** · Live · updated 19:22 UTC\n\nPrimeira Liga · Matchday 15\n\n"
                     @"Estádio dos Arcos · Vila do Conde\n\nGoals — Rio Ave: Tamble Ulisses Folgado Monteiro 11′ · "
                     @"Benfica: Alexander Bah 19′, Vangelis Pavlidis 32′ (P)\n\n**Timeline**\n\n"
                     @"Rio Ave XI: Cezary Miszta, Marios Vrousai, Jonathan Panzo, Francisco Petrasso, Nikolaos Athanasiou, "
                     @"Brandon Aguilera, Andreas Ntoi, Tamble Monteiro, Diogo Bezerra, Andre Luiz, Clayton\n\n"
                     @"Benfica XI: Anatoliy Trubin, Alexander Bah, Antonio Silva, Nicolas Otamendi, Samuel Dahl, "
                     @"Enzo Barrenechea, Richard Rios, Leandro Barreiro, Fredrik Aursnes, Andreas Schjelderup, Vangelis Pavlidis";
    CHECK(![ApolloComposerTranslationDetectLanguage([NSString stringWithFormat:@"%@\n%@", title, body], 0.6, NULL)
              isEqualToString:@"pt"], "title and body together don't read as Portuguese (the old guess)");

    NSArray<NSString *> *comments = @[
        @"Que jogo, vamos embora Benfica!", @"Golo!!!", @"Penalti claro, bem marcado",
        @"O Pavlidis está noutro nível esta época, que finalização.",
        @"Mais uma vez a defesa a dormir no lance do golo do Rio Ave.", @"What a goal by Bah",
        @"Bah a fazer o jogo da vida dele, impressionante.", @"Trubin salvou-nos outra vez",
    ];
    NSUInteger counted = 0;
    double share = 0;
    NSMutableArray<NSString *> *thread = [NSMutableArray arrayWithObject:body];
    [thread addObjectsFromArray:comments];
    CHECK_EQ(ApolloComposerTranslationThreadLanguage(title, thread, &counted, &share), @"pt",
             "a match thread full of Portuguese comments is Portuguese");
    CHECK(counted >= 5 && share >= 0.6, "enough pieces counted, and Portuguese has most of them");
    NSMutableArray<NSString *> *many = [NSMutableArray arrayWithObject:body];
    for (int i = 0; i < 4; i++) [many addObjectsFromArray:comments];
    CHECK_EQ(ApolloComposerTranslationThreadLanguage(title, many, &counted, &share), @"pt", "a long Portuguese thread");
    CHECK(counted < many.count, "stops reading once the thread is plainly Portuguese");
    NSMutableArray<NSString *> *mixed = [NSMutableArray array];
    for (int i = 0; i < 6; i++) {
        [mixed addObject:@"Que jogo incrível, a equipa esteve fantástica do princípio ao fim."];
        [mixed addObject:@"What a game, the team was fantastic from start to finish tonight."];
    }
    CHECK(ApolloComposerTranslationThreadLanguage(nil, mixed, &counted, NULL) == nil && counted == mixed.count,
          "a thread split down the middle is read to the end and names neither");
    NSString *postOnly = ApolloComposerTranslationThreadLanguage(title, @[ body ], NULL, NULL);
    CHECK(postOnly == nil || [postOnly isEqualToString:@"pt"], "the post alone is Portuguese or nothing, never Indonesian");
    // The simulator's made-up match thread: its title alone reads as Indonesian.
    NSString *testTitle = [title stringByAppendingString:@" (test data)"];
    CHECK_EQ(ApolloComposerTranslationDetectLanguage(testTitle, 0.6, NULL), @"id", "that title on its own reads as Indonesian");
    CHECK_EQ(ApolloComposerTranslationThreadLanguage(testTitle, @[ body ], NULL, NULL), @"pt",
             "half a vote for the title still leaves the post Portuguese");
    CHECK_EQ(ApolloComposerTranslationThreadLanguage(testTitle, thread, NULL, NULL), @"pt", "and the whole thread too");
    CHECK_EQ(ApolloComposerTranslationThreadLanguage(testTitle, @[], NULL, NULL) ?: @"none", @"none",
             "a title alone is never enough");
    CHECK(ApolloComposerTranslationThreadLanguage(nil, @[], &counted, &share) == nil && counted == 0, "nothing read, no language");
    CHECK(ApolloComposerTranslationThreadLanguage(nil, @[ @"Golo!!!", @"Boa" ], NULL, NULL) == nil,
          "a word or two isn't a sentence of it");
    CHECK(ApolloComposerTranslationThreadLanguage(nil, @[ @"Thanks for everything, see you next season at the stadium!",
                                                     @"Obrigado por tudo, campeão. Foi uma época inesquecível." ],
                                                  NULL, NULL) == nil,
          "half English, half Portuguese names neither");
    CHECK_EQ(ApolloComposerTranslationThreadLanguage(nil, @[ @"Obrigado por tudo, campeão. Foi uma época inesquecível e vamos sentir a tua falta." ],
                                                     NULL, NULL), @"pt",
             "one sure sentence is enough on its own");
}

static void TestSourceLanguage(void) {
    CHECK_EQ(ApolloComposerTranslationSourceLanguage(@"en", @"fr", @"de", @"pt"), @"en", "the text's own language first");
    CHECK_EQ(ApolloComposerTranslationSourceLanguage(nil, @"fr", @"de", @"pt"), @"fr", "then the keyboard's");
    CHECK_EQ(ApolloComposerTranslationSourceLanguage(nil, nil, @"de", @"pt"), @"de", "then the device's (emoji keyboard)");
    CHECK_EQ(ApolloComposerTranslationSourceLanguage(@"pt", @"en", @"de", @"pt"), @"en", "a guess that is the target is skipped");
    CHECK_EQ(ApolloComposerTranslationSourceLanguage(@"pt", @"pt", @"en", @"pt"), @"en", "and so is a keyboard that is the target");
    CHECK(ApolloComposerTranslationSourceLanguage(@"pt", @"pt", @"pt", @"pt") == nil, "never the target itself");
    CHECK(ApolloComposerTranslationSourceLanguage(nil, nil, nil, @"pt") == nil, "nothing to go on");

    // English that the recognizer takes for the target, too weakly for
    // "Already in ...": it used to go out as Portuguese to Portuguese.
    NSDictionary<NSString *, NSString *> *misread = @{ @"Vamos Benfica, what a game": @"pt", @"die hard fan": @"de" };
    for (NSString *text in misread) {
        double confidence = 0.0;
        NSString *guess = ApolloComposerTranslationDetectLanguage(text, 0.3, &confidence);
        CHECK_EQ(guess, misread[text], "misread as the target");
        CHECK(confidence < 0.8, "and not surely enough to say it's already in it");
        CHECK_EQ(ApolloComposerTranslationSourceLanguage(guess, @"en", @"en", misread[text]), @"en", "goes out as English");
    }
}

int main(void) {
    @autoreleasepool {
        TestProtectedSpans();
        TestRoundTrips();
        TestTranslations();
        TestBrokenEngineAnswers();
        TestSpoilers();
        TestBrokenFormatting();
        TestCode();
        TestModelCleanup();
        TestModelAnswerEndToEnd();
        TestLanguages();
        TestThreadLanguage();
        TestSourceLanguage();
        if (failures) {
            NSLog(@"%d composer translate text check(s) failed", failures);
            return 1;
        }
        NSLog(@"composer translate text: all checks passed");
    }
    return 0;
}
