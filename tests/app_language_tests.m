#import <Foundation/Foundation.h>
#import <time.h>
#import "localization/ApolloUICatalog.h"

static int sFailures = 0;

#define CHECK_TEXT(input, expected) do { \
    NSString *input_ = (input); \
    NSString *got_ = [catalog translationForText:input_]; \
    NSString *want_ = (expected); \
    if (!(got_ == want_ || [got_ isEqualToString:want_])) { \
        sFailures++; \
        fprintf(stderr, "FAIL %s:%d: \"%s\" -> \"%s\", wanted \"%s\"\n", __FILE__, __LINE__, input_.UTF8String, got_.UTF8String ?: "(nil)", want_.UTF8String ?: "(nil)"); \
    } \
} while (0)

#define CHECK(cond, ...) do { \
    if (!(cond)) { sFailures++; fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, [NSString stringWithFormat:__VA_ARGS__].UTF8String); } \
} while (0)

static ApolloUICatalog *Sample(void) {
    return [[ApolloUICatalog alloc] initWithLanguage:@"de" translations:@{
        @"Mark Read": @"Als gelesen markieren",
        @"General": @"Allgemein",
        @"·  Tap to summarize": @"·  Zum Zusammenfassen tippen",
        @"Hot": @"Angesagt",
        @"Posts": @"Beiträge",
        @"Settings": @"Einstellungen",
        @"Downloading": @"Wird geladen",
        @"Sort by {0}": @"Sortieren nach {0}",
        @"{0} ago": @"vor {0}",
        @"{#0} Comments": @{ @"one": @"{#0} Kommentar", @"other": @"{#0} Kommentare" },
        @"Block r/{0} Mods": @"Mods von r/{0} blockieren",
        @"Move {0} to {1}": @"Nach {1} verschieben: {0}",
        @"{0} by {1}": @"{0} von {1}",
        @"by {0}": @"von {0}",
        @"Turn this on.": @"Schalte das ein.",
        @"It takes effect after a restart.": @"Es gilt nach einem Neustart.",
        @"Applies to v. 2 only. Then restart.": @"Gilt nur für v. 2. Dann neu starten.",
        @"{0} (Current)": @"{0} (aktuell)",
        @"The {0} menu on a post.": @"Das Menü {0} an einem Beitrag.",
        @"Read the {0} first.": @"Lies zuerst: {0}",
        @"Help": @"Hilfe",
        @"QUICK SWITCH": @"SCHNELLWECHSEL",
        @"NSFW Media": @"NSFW-Medien",
        @"Tap here": @"Hier tippen",
        @"Filters": @"Filter",
        @"Filter": @"Filtern",
        @"Broken {0} one": @"Kaputt",
        @"Empty": @"",
    }];
}

static void TestExact(void) {
    ApolloUICatalog *catalog = Sample();
    CHECK_TEXT(@"Mark Read", @"Als gelesen markieren");
    CHECK_TEXT(@"MARK READ", @"ALS GELESEN MARKIEREN");
    CHECK_TEXT(@"mark read", nil);
    CHECK_TEXT(@"Nsfw Media", @"NSFW-Medien");
    CHECK_TEXT(@"Quick Switch", @"Schnellwechsel");
    CHECK_TEXT(@"QUICK SWITCH", @"SCHNELLWECHSEL");
    // iOS passes a translated title on to its label, where it is looked up again.
    CHECK_TEXT(@"Filters", @"Filter");
    CHECK_TEXT(@"Filter", nil);
    CHECK_TEXT(@"  General\n", @"  Allgemein\n");
    CHECK_TEXT(@"Downloading…", @"Wird geladen…");
    CHECK_TEXT(@"General:", @"Allgemein:");
    CHECK_TEXT(@"Generally speaking", nil);
    CHECK_TEXT(@"Broken x one", nil);
    CHECK_TEXT(@"Empty", nil);
    CHECK_TEXT(@"", nil);
    CHECK_TEXT(nil, nil);
    CHECK_TEXT(@"1234", nil);
    CHECK_TEXT(@"日本語", nil);
}

static void TestTemplates(void) {
    ApolloUICatalog *catalog = Sample();
    CHECK_TEXT(@"Sort by Hot", @"Sortieren nach Angesagt");
    CHECK_TEXT(@"Sort by r/apple", @"Sortieren nach r/apple");
    CHECK_TEXT(@"Hot (Current)", @"Angesagt (aktuell)");
    CHECK_TEXT(@"MP4 (Current)", @"MP4 (aktuell)");
    CHECK_TEXT(@"1 Comments", @"1 Kommentar");
    CHECK_TEXT(@"1,204 Comments", @"1,204 Kommentare");
    CHECK_TEXT(@"2.1K Comments", @"2.1K Kommentare");
    CHECK_TEXT(@"Some Comments", nil);
    CHECK_TEXT(@"Block r/pics Mods", @"Mods von r/pics blockieren");
    CHECK_TEXT(@"Move Cats to Dogs", @"Nach Dogs verschieben: Cats");
    CHECK_TEXT(@"Track by Artist", nil);        // too few letters of its own
    CHECK_TEXT(@"by iChopPryde", @"von iChopPryde");
    CHECK_TEXT(@"by \uFFFC iChopPryde", @"von \uFFFC iChopPryde");
    CHECK_TEXT(@"by the sea", nil);             // only a name fits so short a template
    CHECK_TEXT(@"I left two years ago", nil);   // same: "ago" alone is anybody's sentence
    CHECK_TEXT(@"Move \n to x", nil);
    CHECK_TEXT(@"Sort by ", nil);
}

static void TestGluedText(void) {
    ApolloUICatalog *catalog = Sample();
    CHECK_TEXT(@"General → Posts → Hot", @"Allgemein → Beiträge → Angesagt");
    CHECK_TEXT(@"12 Comments · 3h", @"12 Kommentare · 3h");
    CHECK_TEXT(@"1’234 Comments", @"1’234 Kommentare"); // Swiss
    CHECK_TEXT(@"foo · bar", nil);
    CHECK_TEXT(@"General  ·  Tap to summarize", @"Allgemein  ·  Zum Zusammenfassen tippen");
    CHECK_TEXT(@"  ·  Tap to summarize", @"  ·  Zum Zusammenfassen tippen");
    CHECK_TEXT(@"Turn this on. It takes effect after a restart.", @"Schalte das ein. Es gilt nach einem Neustart.");
    CHECK_TEXT(@"Turn this on.\n\nIt takes effect after a restart.", @"Schalte das ein.\n\nEs gilt nach einem Neustart.");
    CHECK_TEXT(@"Turn this on. Applies to v. 2 only. Then restart.", @"Schalte das ein. Gilt nur für v. 2. Dann neu starten.");
    // Never half translated.
    CHECK_TEXT(@"Turn this on. Nobody wrote this sentence.", nil);
    CHECK_TEXT(@"Turn this on.\nNobody wrote this line.", nil);
}

// VoiceOver: the app's words around someone's own.
static void TestSpoken(void) {
    ApolloUICatalog *catalog = [[ApolloUICatalog alloc] initWithLanguage:@"de" translations:@{
        @"Comment by {0}": @"Kommentar von {0}", @"Top level comment": @"Hauptkommentar", @"{#0} points": @"{#0} Punkte",
        @"commented {0} ago": @"Kommentar ist {0} alt", @"{#0} comments": @"{#0} Kommentare", @"posted {0} ago": @"{0} alt",
        @"1 hour": @"1 Stunde", @"Image post.": @"Bildbeitrag.", @"Spoiler": @"Spoiler!", @"Crosspost": @"Querbeitrag",
        @"upvoted": @"hochgewählt", @"Settings": @"Einstellungen", @"General": @"Allgemein", @"Discussion so far": @"Diskussion bisher",
        @", collapsed": @", eingeklappt", @"saved in {0}": @"gesichert in {0}", @"Post Karma": @"Beitrags-Karma",
        @"Toolbar preview": @"Vorschau der Leiste", @"Photo": @"Foto", @"GIF": @"GIF", @"Bold": @"Fett",
        @"Code": @"Code", @"Passcode": @"Code",
    }];
#define CHECK_SPOKEN(input, expected) CHECK([([catalog spokenTranslationForText:(input)] ?: @"(nil)") isEqualToString:(expected)], \
    @"spoken \"%@\" -> \"%@\"", (input), [catalog spokenTranslationForText:(input)])
    CHECK_SPOKEN(@"Comment by ann, Top level comment, 40 points, commented 50m ago, Settings, General, upvoted",
                 @"Kommentar von ann, Hauptkommentar, 40 Punkte, Kommentar ist 50m alt, Settings, General, upvoted");
    CHECK_SPOKEN(@"Settings, General.Image post.r/pics,103 points, 40 comments, posted 1 hour ago, upvoted",
                 @"Settings, General. Bildbeitrag. r/pics, 103 Punkte, 40 Kommentare, 1 Stunde alt, hochgewählt");
    CHECK_SPOKEN(@"Look.Image post.103 points, 40 comments, posted 1 hour ago, saved in Recipes and v. 2",
                 @"Look. Bildbeitrag. 103 Punkte, 40 Kommentare, 1 Stunde alt, gesichert in Recipes and v. 2");
    CHECK_SPOKEN(@"Look. At this.Spoiler Crosspost Image post.103 points, 40 comments, posted 1 hour ago",
                 @"Look. At this. Spoiler!, Querbeitrag, Bildbeitrag. 103 Punkte, 40 Kommentare, 1 Stunde alt");
    CHECK_SPOKEN(@"Settings. General.Odd post.r/pics,103 points, 40 comments, posted 1 hour ago",
                 @"Settings. General.Odd post. r/pics, 103 Punkte, 40 Kommentare, 1 Stunde alt");
    CHECK_SPOKEN(@"Discussion so far, collapsed", @"Diskussion bisher, eingeklappt");
    CHECK_SPOKEN(@"Post Karma: 2.3k", @"Beitrags-Karma: 2.3k");
    CHECK_SPOKEN(@"Toolbar preview: Photo, GIF, Bold, Code", @"Vorschau der Leiste: Foto, GIF, Fett, Code");
    CHECK_SPOKEN(@"Toolbar preview: Bold, someone", @"Vorschau der Leiste: Bold, someone"); // not all the app's
    CHECK_SPOKEN(@"someone, Settings", @"(nil)");
    CHECK_SPOKEN(@"", @"(nil)");
}

static void TestAttributed(void) {
    ApolloUICatalog *catalog = Sample();
    NSString *key = @"style";
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:@"Block r/pics Mods" attributes:@{ key: @"plain" }];
    [text addAttribute:key value:@"bold" range:[text.string rangeOfString:@"pics"]];
    NSAttributedString *result = [catalog translationForAttributedText:text];
    CHECK([result.string isEqualToString:@"Mods von r/pics blockieren"], @"got %@", result.string);
    NSUInteger at = [result.string rangeOfString:@"pics"].location;
    CHECK(at != NSNotFound && [[result attribute:key atIndex:at effectiveRange:NULL] isEqual:@"bold"], @"the name keeps its styling");
    CHECK([[result attribute:key atIndex:0 effectiveRange:NULL] isEqual:@"plain"], @"the words around it keep theirs");

    // A picture splits the text into runs that are matched on their own.
    NSMutableAttributedString *icon = [[NSMutableAttributedString alloc] initWithString:@"\uFFFC General" attributes:@{ key: @"plain" }];
    [icon addAttribute:key value:@"icon" range:NSMakeRange(0, 1)];
    result = [catalog translationForAttributedText:icon];
    CHECK([result.string isEqualToString:@"\uFFFC Allgemein"], @"got %@", result.string);
    CHECK([[result attribute:key atIndex:0 effectiveRange:NULL] isEqual:@"icon"], @"the picture stays");

    // Unless the text has a place for it.
    NSMutableAttributedString *menu = [[NSMutableAttributedString alloc] initWithString:@"The \uFFFC menu on a post." attributes:@{ key: @"plain" }];
    [menu addAttribute:key value:@"icon" range:NSMakeRange(4, 1)];
    result = [catalog translationForAttributedText:menu];
    CHECK([result.string isEqualToString:@"Das Menü \uFFFC an einem Beitrag."], @"got %@", result.string);
    CHECK([[result attribute:key atIndex:9 effectiveRange:NULL] isEqual:@"icon"], @"the picture moves with its place");

    // A link stays on its words, or the sentence stays as it was.
    NSMutableAttributedString *help = [[NSMutableAttributedString alloc] initWithString:@"Read the Help first." attributes:@{ key: @"plain" }];
    [help addAttribute:@"NSLink" value:@"https://example.com" range:NSMakeRange(9, 4)];
    result = [catalog translationForAttributedText:help];
    CHECK([result.string isEqualToString:@"Lies zuerst: Hilfe"], @"got %@", result.string);
    CHECK([result attribute:@"NSLink" atIndex:13 effectiveRange:NULL] && ![result attribute:@"NSLink" atIndex:0 effectiveRange:NULL], @"the link is on its words");
    NSMutableAttributedString *here = [[NSMutableAttributedString alloc] initWithString:@"Tap here" attributes:@{ key: @"plain" }];
    [here addAttribute:@"NSLink" value:@"https://example.com" range:NSMakeRange(4, 4)];
    CHECK([catalog translationForAttributedText:here] == nil, @"a link that would be lost keeps the text as it was");

    CHECK([catalog translationForAttributedText:[[NSAttributedString alloc] initWithString:@"hello there"]] == nil, @"unknown text is left alone");
}

static void TestPlurals(void) {
    struct { __unsafe_unretained NSString *language, *number, *category; } cases[] = {
        { @"de", @"1", @"one" }, { @"de", @"2", @"other" }, { @"de", @"1.2K", @"other" }, { @"de", @"1,001", @"other" },
        { @"ru", @"1", @"one" }, { @"ru", @"3", @"few" }, { @"ru", @"5", @"many" }, { @"ru", @"11", @"many" }, { @"ru", @"21", @"one" }, { @"ru", @"2.1K", @"many" },
        { @"pl", @"1", @"one" }, { @"pl", @"22", @"few" }, { @"pl", @"21", @"many" },
        { @"fr", @"0", @"one" }, { @"fr", @"2", @"other" }, { @"pt-BR", @"1", @"one" },
        { @"zh-Hans", @"1", @"other" }, { @"ja", @"5", @"other" }, { @"ar", @"2", @"two" }, { @"ar", @"5", @"few" }, { @"ar", @"11", @"many" },
        { @"cs", @"3", @"few" }, { @"cs", @"5", @"other" },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        NSString *got = ApolloPluralCategory(cases[i].language, cases[i].number);
        CHECK([got isEqualToString:cases[i].category], @"%@ %@ -> %@, wanted %@", cases[i].language, cases[i].number, got, cases[i].category);
    }
}

// Every shipped catalog: parses, covers the English list, keeps the placeholders.
static void TestShippedCatalogs(NSString *directory) {
    NSData *data = [NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:@"AppLanguage-en.json"]];
    NSDictionary *english = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    CHECK(english.count > 1000, @"the English list has %lu strings", (unsigned long)english.count);
    NSUInteger languages = 0;
    for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:NULL]) {
        if (![file hasPrefix:@"AppLanguage-"] || ![file hasSuffix:@".json"] || [file isEqualToString:@"AppLanguage-en.json"]) continue;
        languages++;
        NSError *error = nil;
        NSDictionary *translations = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:file]] options:0 error:&error];
        CHECK([translations isKindOfClass:NSDictionary.class], @"%@: %@", file, error);
        // Russian and Polish need four forms, the others that count two.
        NSString *code = [file substringWithRange:NSMakeRange(12, file.length - 17)];
        NSSet *forms = [@[ @"ru", @"pl" ] containsObject:code] ? [NSSet setWithArray:@[ @"one", @"few", @"many", @"other" ]] : [NSSet setWithArray:@[ @"one", @"other" ]];
        ApolloUICatalog *catalog = [[ApolloUICatalog alloc] initWithLanguage:code translations:translations];
        NSUInteger missing = 0, broken = 0, unknown = 0;
        for (NSString *key in english) {
            if (!translations[key]) {
                missing++;
                // It stays in English, unless a line like "Show {0}" takes it and translates half of it.
                NSString *half = [key containsString:@"{"] ? nil : [catalog translationForText:key];
                CHECK(half == nil, @"%@: \"%@\" needs its own line, it comes out as \"%@\"", file, key, half);
                continue;
            }
            if (!ApolloUITranslationIsUsable(key, translations[key])) { broken++; fprintf(stderr, "  %s: placeholders differ in \"%s\"\n", file.UTF8String, key.UTF8String); }
        }
        for (NSString *key in translations) {
            unknown += english[key] == nil;
            NSDictionary *plurals = [translations[key] isKindOfClass:NSDictionary.class] ? translations[key] : nil;
            CHECK(!plurals || [[NSSet setWithArray:plurals.allKeys] isEqualToSet:forms], @"%@: \"%@\" has the forms %@", file, key, [plurals.allKeys componentsJoinedByString:@", "]);
        }
        CHECK(broken == 0, @"%@: %lu translations with the wrong placeholders", file, (unsigned long)broken);
        CHECK(unknown == 0, @"%@: %lu strings that aren't in the English list", file, (unsigned long)unknown);
        printf("%s: %lu of %lu strings\n", file.UTF8String, (unsigned long)(english.count - missing), (unsigned long)english.count);
    }
    CHECK(languages > 0, @"no catalogs in %@", directory);
}

static void TestSpeed(void) {
    NSMutableDictionary *many = [NSMutableDictionary dictionary];
    for (int i = 0; i < 4000; i++) many[[NSString stringWithFormat:@"Setting number %c%d", 'a' + i % 26, i]] = @"x";
    for (int i = 0; i < 700; i++) many[[NSString stringWithFormat:@"Remove {0} from word%c%c list", 'a' + i % 26, 'a' + i / 26]] = @"{0} x";
    ApolloUICatalog *catalog = [[ApolloUICatalog alloc] initWithLanguage:@"de" translations:many];
    // Processor time: a Mac busy with other work doesn't make the matching slow.
    uint64_t start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
    for (int i = 0; i < 5000; i++) {
        [catalog translationForText:[NSString stringWithFormat:@"Remove everything I said about %d things from my list, please, and thanks for reading all of this", i]];
    }
    double each = (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 5000.0 / 1000.0;
    printf("a new unknown sentence: %.0f us\n", each);
    CHECK(each < 400, @"matching is slow: %.0f us", each);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        TestExact();
        TestTemplates();
        TestGluedText();
        TestSpoken();
        TestAttributed();
        TestPlurals();
        TestSpeed();
        if (argc > 1) TestShippedCatalogs(@(argv[1]));
        if (sFailures) { fprintf(stderr, "%d failure(s)\n", sFailures); return 1; }
        printf("app language tests passed\n");
    }
    return 0;
}
