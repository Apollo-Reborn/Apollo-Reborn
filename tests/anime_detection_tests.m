#import <Foundation/Foundation.h>

#import "ApolloAnimeDetection.h"

// Host-side checks for the anime lookup's post reader: which tracker links it
// recognises, which part of a post title it takes for the series name on the
// anime subreddits' naming habits, and how it ranks a tracker's entries
// against that name.

static NSUInteger sChecks;

static void Check(BOOL condition, NSString *message) {
    sChecks++;
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static ApolloAnimeDetection *Detect(NSString *title, NSString *subreddit) {
    return ApolloAnimeDetect(title, subreddit, nil, nil);
}

static void CheckFirst(NSString *title, NSString *subreddit, NSString *expected) {
    ApolloAnimeDetection *detection = Detect(title, subreddit);
    NSString *first = detection.titleCandidates.firstObject;
    Check([first isEqualToString:expected],
          [NSString stringWithFormat:@"r/%@ \"%@\": first candidate \"%@\" (got %@)", subreddit, title, expected,
           detection.titleCandidates]);
}

static void CheckReference(NSString *urlString, ApolloAnimeSite site, ApolloAnimeMediaKind kind, NSInteger numericID,
                           NSString *slugTitle) {
    ApolloAnimeReference *reference = ApolloAnimeReferenceFromURL([NSURL URLWithString:urlString]);
    Check(reference != nil, [@"is a series page: " stringByAppendingString:urlString]);
    Check(reference.site == site && reference.kind == kind && reference.numericID == numericID,
          [NSString stringWithFormat:@"%@: site/kind/id (got %@)", urlString, reference]);
    if (slugTitle) {
        Check([reference.slugTitle isEqualToString:slugTitle],
              [NSString stringWithFormat:@"%@: slug title \"%@\" (got %@)", urlString, slugTitle, reference.slugTitle]);
    }
}

static void TestReferences(void) {
    CheckReference(@"https://anilist.co/anime/154587/Sousou-no-Frieren/", ApolloAnimeSiteAniList,
                   ApolloAnimeMediaKindAnime, 154587, @"Sousou no Frieren");
    CheckReference(@"https://anilist.co/manga/105398", ApolloAnimeSiteAniList, ApolloAnimeMediaKindManga, 105398, nil);
    CheckReference(@"https://myanimelist.net/anime/52991/Sousou_no_Frieren", ApolloAnimeSiteMyAnimeList,
                   ApolloAnimeMediaKindAnime, 52991, @"Sousou no Frieren");
    CheckReference(@"http://www.myanimelist.net/manga/121496", ApolloAnimeSiteMyAnimeList,
                   ApolloAnimeMediaKindManga, 121496, nil);
    CheckReference(@"https://myanimelist.net/anime.php?id=52991", ApolloAnimeSiteMyAnimeList,
                   ApolloAnimeMediaKindAnime, 52991, nil);
    CheckReference(@"https://kitsu.app/anime/sousou-no-frieren", ApolloAnimeSiteKitsu, ApolloAnimeMediaKindAnime, 0,
                   @"sousou no frieren");
    CheckReference(@"https://kitsu.io/anime/46474", ApolloAnimeSiteKitsu, ApolloAnimeMediaKindAnime, 46474, nil);
    CheckReference(@"https://anidb.net/anime/17617", ApolloAnimeSiteAniDB, ApolloAnimeMediaKindAnime, 17617, nil);
    CheckReference(@"https://anidb.net/a17617", ApolloAnimeSiteAniDB, ApolloAnimeMediaKindAnime, 17617, nil);
    // A person's list is not a series, numeric username or not.
    Check(ApolloAnimeReferenceFromURL([NSURL URLWithString:@"https://myanimelist.net/animelist/12345"]) == nil &&
          ApolloAnimeReferenceFromURL([NSURL URLWithString:@"https://myanimelist.net/mangalist/12345"]) == nil,
          @"a MyAnimeList user's list is not a series page");

    // A TAPPED link is taken over only when it is a series' own page on one of
    // the four trackers the setting names.
    for (NSString *taken in @[@"https://anilist.co/anime/154587", @"https://anilist.co/anime/154587/Sousou-no-Frieren/",
                              @"https://myanimelist.net/anime/52991/Sousou_no_Frieren",
                              @"https://myanimelist.net/manga/126287", @"https://myanimelist.net/anime.php?id=52991",
                              @"https://kitsu.app/anime/sousou-no-frieren", @"https://kitsu.io/manga/56355",
                              @"https://anidb.net/anime/17617", @"https://anidb.net/a17617"]) {
        Check(ApolloAnimeReferenceForTappedURL([NSURL URLWithString:taken]) != nil,
              [@"a tapped series page is shown on the user's tracker: " stringByAppendingString:taken]);
    }
    for (NSString *left in @[@"https://anilist.co/anime/154587/Sousou-no-Frieren/characters",
                             @"https://anilist.co/anime/154587/reviews",
                             @"https://myanimelist.net/anime/52991/Sousou_no_Frieren/reviews",
                             @"https://myanimelist.net/anime/52991/Sousou_no_Frieren/episode/5",
                             @"https://kitsu.app/anime/sousou-no-frieren/episodes",
                             @"https://www.anime-planet.com/anime/frieren-beyond-journeys-end",
                             @"https://www.livechart.me/anime/11535",
                             @"https://mangadex.org/title/b0b721ff-c388-4486-aa0f-c2b0bb321512/sousou-no-frieren",
                             @"https://www.mangaupdates.com/series/8a2fnsp/sousou-no-frieren",
                             @"https://anilist.co/user/someone", @"https://myanimelist.net/profile/someone"]) {
        Check(ApolloAnimeReferenceForTappedURL([NSURL URLWithString:left]) == nil,
              [@"a tapped link that opens as the page it is: " stringByAppendingString:left]);
    }
    CheckReference(@"https://www.anime-planet.com/anime/frieren-beyond-journeys-end", ApolloAnimeSiteAnimePlanet,
                   ApolloAnimeMediaKindAnime, 0, @"frieren beyond journeys end");
    CheckReference(@"https://www.livechart.me/anime/11535", ApolloAnimeSiteLiveChart, ApolloAnimeMediaKindAnime, 11535, nil);
    CheckReference(@"https://shikimori.one/animes/z52991-sousou-no-frieren", ApolloAnimeSiteShikimori,
                   ApolloAnimeMediaKindAnime, 52991, nil);
    CheckReference(@"https://mangadex.org/title/b0b721ff-c388-4486-aa0f-c2b0bb321512/sousou-no-frieren",
                   ApolloAnimeSiteMangaDex, ApolloAnimeMediaKindManga, 0, @"sousou no frieren");

    for (NSString *other in @[
             @"https://anilist.co/user/someone/animelist", @"https://anilist.co/", @"https://anilist.co/search/anime",
             @"https://myanimelist.net/profile/someone", @"https://myanimelist.net/animelist/someone",
             @"https://myanimelist.net/forum/?topicid=1", @"https://www.anime-planet.com/anime/all",
             @"https://example.com/anime/1234", @"apollo://anilist.co/anime/1", @"https://reddit.com/r/anime",
         ]) {
        Check(ApolloAnimeReferenceFromURL([NSURL URLWithString:other]) == nil,
              [@"not a series page: " stringByAppendingString:other]);
    }

    // The episode threads list every database in their body.
    NSString *body = @"<div class=\"md\"><p><strong>Show information</strong></p><ul>"
                     @"<li><a href=\"https://myanimelist.net/anime/59978\">MyAnimeList</a></li>"
                     @"<li><a href=\"https://anilist.co/anime/182255\">AniList</a></li>"
                     @"<li><a href=\"https://anidb.net/anime/18523\">AniDB</a></li>"
                     @"<li><a href=\"https://www.reddit.com/r/Frieren\">/r/Frieren</a></li>"
                     @"<li><a href=\"https://myanimelist.net/anime/59978\">again</a></li></ul></div>";
    ApolloAnimeDetection *detection = ApolloAnimeDetect(@"x", @"anime", nil, body);
    Check(detection.references.count == 3, @"body links: three distinct series pages");
    Check(detection.references.firstObject.site == ApolloAnimeSiteMyAnimeList &&
          detection.references.firstObject.numericID == 59978, @"body links: in the order written");

    // A link post to a tracker page comes before anything in the body.
    detection = ApolloAnimeDetect(@"x", @"anime", [NSURL URLWithString:@"https://anilist.co/anime/1/Cowboy-Bebop"], body);
    Check(detection.references.count == 4 && detection.references.firstObject.numericID == 1,
          @"the post's own link leads");
    // &amp; in an href is decoded before it is parsed.
    detection = ApolloAnimeDetect(@"x", @"anime", nil,
                                  @"<a href=\"https://myanimelist.net/anime.php?x=1&amp;id=52991\">MAL</a>");
    Check(detection.references.count == 1 && detection.references.firstObject.numericID == 52991, @"entity in href");
}

static void TestTitles(void) {
    // r/anime: the source in square brackets.
    CheckFirst(@"Fern is not amused [Sousou no Frieren]", @"anime", @"Sousou no Frieren");
    CheckFirst(@"[Bocchi the Rock!] Kita being Kita", @"anime", @"Bocchi the Rock!");
    CheckFirst(@"[OC] I drew Frieren [Sousou no Frieren]", @"anime", @"Sousou no Frieren");
    CheckFirst(@"He really said that 【推しの子】", @"anime", @"推しの子");
    // A crossover tag is searched whole first ("Spy x Family" is one title,
    // and "Family" alone is another work), then as its halves.
    CheckFirst(@"Crossover art [Frieren x Bocchi the Rock]", @"anime", @"Frieren x Bocchi the Rock");
    NSArray<NSString *> *crossover = Detect(@"Crossover art [Frieren x Bocchi the Rock]", @"anime").titleCandidates;
    Check(crossover.count >= 3 && [crossover[1] isEqualToString:@"Frieren"] && [crossover[2] isEqualToString:@"Bocchi the Rock"],
          @"a crossover tag's halves follow the whole tag");
    CheckFirst(@"Anya's face says it all [Spy x Family]", @"anime", @"Spy x Family");

    // r/anime: the episode threads name the series in romaji and in English.
    ApolloAnimeDetection *thread = Detect(@"Sousou no Frieren 2nd Season • Frieren: Beyond Journey's End Season 2 - Episode 5 discussion", @"anime");
    Check(thread.titleCandidates.count == 2 &&
          [thread.titleCandidates[0] isEqualToString:@"Sousou no Frieren 2nd Season"] &&
          [thread.titleCandidates[1] isEqualToString:@"Frieren: Beyond Journey's End Season 2"],
          [NSString stringWithFormat:@"episode thread: both names (got %@)", thread.titleCandidates]);
    Check(thread.seasonHint == 2, @"episode thread: season 2");
    CheckFirst(@"Dandadan - Episode 12 discussion - FINAL", @"anime", @"Dandadan");
    CheckFirst(@"[Rewatch] Clannad Rewatch - Episode 5 Discussion", @"anime", @"Clannad");

    // Headlines.
    CheckFirst(@"\"Chainsaw Man\" Season 2 Announced", @"anime", @"Chainsaw Man");
    CheckFirst(@"Oshi no Ko Season 3 - Official Trailer", @"anime", @"Oshi no Ko Season 3");
    CheckFirst(@"Solo Leveling Gets a Third Season", @"anime", @"Solo Leveling");
    CheckFirst(@"Witch Hat Atelier | New Key Visual", @"anime", @"Witch Hat Atelier");
    CheckFirst(@"『薬屋のひとりごと』 第3期 PV", @"anime", @"薬屋のひとりごと");
    Check(Detect(@"Oshi no Ko Season 3 - Official Trailer", @"anime").seasonHint == 3, @"headline: season 3");

    // r/manga and r/manhwa.
    ApolloAnimeDetection *disc = Detect(@"[DISC] Chainsaw Man - Chapter 180", @"manga");
    Check([disc.titleCandidates.firstObject isEqualToString:@"Chainsaw Man"], @"[DISC]: series before the chapter");
    Check(disc.preferredKind == ApolloAnimeMediaKindManga, @"r/manga: manga");
    CheckFirst(@"[ART] Makima in a suit (Chainsaw Man)", @"manga", @"Chainsaw Man");
    CheckFirst(@"[DISC] Sousou no Frieren - Ch. 141 - Group Name", @"manga", @"Sousou no Frieren");
    CheckFirst(@"Omniscient Reader's Viewpoint - Chapter 250", @"manhwa", @"Omniscient Reader's Viewpoint");
    Check(Detect(@"[DISC] Some Series - Chapter 3", @"somewhere").preferredKind == ApolloAnimeMediaKindManga,
          @"[DISC] means manga anywhere");
    Check(Detect(@"Some Show - Episode 3 discussion", @"anime").preferredKind == ApolloAnimeMediaKindAnime,
          @"r/anime: anime");

    // A series' own subreddit.
    ApolloAnimeDetection *own = Detect(@"She is so cute here", @"OnePiece");
    Check([own.titleCandidates.firstObject isEqualToString:@"One Piece"],
          [NSString stringWithFormat:@"series subreddit: its name in words (got %@)", own.titleCandidates]);
    // …but not a general one, and not a question.
    Check(Detect(@"What anime made you cry the most?", @"anime").titleCandidates.count == 0,
          @"a question in a general subreddit names nothing");
    Check(Detect(@"anime_irl", @"anime_irl").titleCandidates.count == 0,
          @"a title that only repeats the subreddit's name names nothing");
    CheckFirst(@"Vinland Saga", @"anime", @"Vinland Saga");

    // Tags are never the series.
    for (NSString *tagged in @[@"[Spoilers] That ending", @"[OC] [Fanart] my drawing of her",
                               @"Wallpaper [1920x1080]", @"[Ep 5] that scene", @"Art [by @someone]"]) {
        for (NSString *candidate in Detect(tagged, @"anime").titleCandidates) {
            Check(![@[@"Spoilers", @"OC", @"Fanart", @"1920x1080", @"Ep 5", @"by @someone"] containsObject:candidate],
                  [NSString stringWithFormat:@"\"%@\": tag \"%@\" is not a candidate", tagged, candidate]);
        }
    }
    Check(Detect(nil, nil).titleCandidates.count == 0 && Detect(@"", @"").references.count == 0, @"empty post");
    Check(Detect(@"[A] [B] [C] [D] [E] [F]", @"anime").titleCandidates.count <= ApolloAnimeMaxTitleCandidates,
          @"candidates are capped");
}

static void TestScores(void) {
    NSArray<NSString *> *frieren = @[@"Sousou no Frieren", @"Frieren: Beyond Journey’s End", @"葬送のフリーレン",
                                     @"Frieren at the Funeral", @"장송의 프리렌"];
    NSArray<NSString *> *frieren2 = @[@"Sousou no Frieren 2nd Season", @"Frieren: Beyond Journey’s End Season 2",
                                      @"葬送のフリーレン 第2期", @"장송의 프리렌 2기"];
    NSArray<NSString *> *bleach = @[@"BLEACH", @"Bleach", @"ブリーチ"];

    Check(ApolloAnimeTitleMatchScore(@"Sousou no Frieren", 0, frieren) == 1.0, @"romaji: exact");
    Check(ApolloAnimeTitleMatchScore(@"frieren: beyond journey's end", 0, frieren) == 1.0, @"English: case and apostrophe");
    Check(ApolloAnimeTitleMatchScore(@"葬送のフリーレン", 0, frieren) == 1.0, @"Japanese: exact");
    Check(ApolloAnimeTitleMatchScore(@"장송의 프리렌", 0, frieren) == 1.0, @"Korean: exact");
    Check(ApolloAnimeTitleMatchScore(@"Ｆｒｉｅｒｅｎ at the Funeral", 0, frieren) == 1.0, @"full-width letters");

    double first = ApolloAnimeTitleMatchScore(@"Sousou no Frieren", 0, frieren);
    double second = ApolloAnimeTitleMatchScore(@"Sousou no Frieren", 0, frieren2);
    Check(second < first && second >= 0.8, @"no season named: the first season leads, the second is close");
    Check(ApolloAnimeTitleMatchScore(@"Sousou no Frieren", 2, frieren2) == 1.0, @"season hint picks the second season");
    Check(ApolloAnimeTitleMatchScore(@"Sousou no Frieren", 2, frieren) < 1.0, @"season hint demotes the first season");
    Check(ApolloAnimeTitleMatchScore(@"Frieren: Beyond Journey's End Season 2", 0, frieren2) == 1.0,
          @"season in the candidate itself");
    Check(ApolloAnimeTitleMatchScore(@"葬送のフリーレン 第2期", 0, frieren2) == 1.0, @"Japanese season marker");

    double partial = ApolloAnimeTitleMatchScore(@"Frieren", 0, frieren);
    Check(partial > 0.7 && partial < 1.0, @"a short name scores below the full one");
    Check(ApolloAnimeTitleMatchScore(@"Frieren", 0, bleach) < 0.3, @"an unrelated series scores low");
    Check(ApolloAnimeTitleMatchScore(@"", 0, frieren) == 0 && ApolloAnimeTitleMatchScore(@"Frieren", 0, @[]) == 0,
          @"nothing to compare");

    NSInteger season = -1;
    Check([ApolloAnimeStripSeason(@"Mushoku Tensei II", &season) isEqualToString:@"Mushoku Tensei"] && season == 2,
          @"roman numeral season");
    Check([ApolloAnimeStripSeason(@"Re:Zero Season 3", &season) isEqualToString:@"Re:Zero"] && season == 3, @"Season N");
    Check([ApolloAnimeStripSeason(@"Vinland Saga", &season) isEqualToString:@"Vinland Saga"] && season == 0, @"no season");
    Check([ApolloAnimeStripSeason(@"Kaguya-sama: Love is War", &season) isEqualToString:@"Kaguya-sama: Love is War"] &&
          season == 0, @"a subtitle is not a season");
    Check([ApolloAnimeNormalizeTitle(@"  Re:ZERO -Starting Life in Another World-  ")
              isEqualToString:@"re zero starting life in another world"], @"normalised form");
}

int main(void) {
    @autoreleasepool {
        TestReferences();
        TestTitles();
        TestScores();
        printf("anime detection tests: %lu checks passed\n", (unsigned long)sChecks);
    }
    return 0;
}
