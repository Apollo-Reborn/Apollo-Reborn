// Host test for the match-thread half of Floating Tabs: titles as subreddits
// write them, whose flair to look in, and which entry a side gets.
// Run: tests/run_floating_tabs_crest_tests.sh
#import <Foundation/Foundation.h>
#import "ApolloFloatingTabsCrests.h"

static int sFailures = 0;
static void Check(BOOL pass, NSString *what) {
    if (!pass) sFailures++;
    printf("%s  %s\n", pass ? "PASS" : "FAIL", what.UTF8String);
}

static void Title(NSString *title, NSString *home, NSString *away) {
    NSString *gotHome = nil, *gotAway = nil;
    BOOL parsed = ApolloFTCrestTeamsFromTitle(title, &gotHome, &gotAway);
    BOOL pass = home ? (parsed && [gotHome isEqualToString:home] && [gotAway isEqualToString:away]) : !parsed;
    Check(pass, [NSString stringWithFormat:@"%@ -> %@ | %@", title, gotHome ?: @"-", gotAway ?: @"-"]);
}

static void Subreddits(NSString *subreddit, NSString *home, NSString *away, BOOL football) {
    NSArray *got = ApolloFTCrestCatalogueSubreddits(subreddit, home, away);
    NSArray *want = football ? @[subreddit, @"soccer"] : @[subreddit];
    Check([got isEqualToArray:want], [NSString stringWithFormat:@"r/%@, %@ v %@ -> %@", subreddit, home, away, [got componentsJoinedByString:@", "]]);
}

static NSArray *Catalogue(NSArray<NSString *> *names) {
    NSMutableArray *list = [NSMutableArray array];
    for (NSString *name in names) [list addObject:@{ @"name": name, @"url": [@"https://emoji.test/" stringByAppendingString:name] }];
    return list;
}

// r/soccer's list, for a post in `subreddit`.
static void TeamIn(NSString *subreddit, NSArray *catalogue, NSString *team, NSString *want) {
    NSString *name = nil;
    NSString *url = ApolloFTCrestURLForTeam(team, @"soccer", subreddit, catalogue, &name);
    Check(want ? [name isEqualToString:want] : url == nil,
          [NSString stringWithFormat:@"r/%@: %@ -> %@", subreddit, team, name ?: @"none"]);
}

static void Team(NSArray *catalogue, NSString *team, NSString *want) { TeamIn(@"soccer", catalogue, team, want); }

// `runs` is @[ @[ @0xRRGGBB, @pixels ], … ]; the answer must be within 0.12 of `want`.
static void Colour(const char *label, NSArray<NSArray<NSNumber *> *> *runs, unsigned want) {
    NSMutableData *pixels = [NSMutableData data];
    for (NSArray<NSNumber *> *run in runs) {
        unsigned rgb = run[0].unsignedIntValue;
        uint8_t p[4] = { rgb >> 16, (rgb >> 8) & 255, rgb & 255, 255 };
        for (int i = 0; i < run[1].intValue; i++) [pixels appendBytes:p length:4];
    }
    [pixels increaseLengthBy:400]; // a clear margin
    CGFloat rgb[3];
    ApolloFTCrestColour(pixels.bytes, pixels.length / 4, rgb);
    CGFloat off = MAX(fabs(rgb[0] - (want >> 16) / 255.0),
                      MAX(fabs(rgb[1] - ((want >> 8) & 255) / 255.0), fabs(rgb[2] - (want & 255) / 255.0)));
    if (off > 0.12) { sFailures++; printf("FAIL colour %s: %.2f %.2f %.2f\n", label, rgb[0], rgb[1], rgb[2]); }
}

int main(void) { @autoreleasepool {
    // Titles that parsed before club subreddits were covered.
    Title(@"Match Thread: FC Porto vs Manchester City | UEFA Champions League", @"FC Porto", @"Manchester City");
    Title(@"Post Match Thread: Spain 1 - 0 Argentina | World Cup", @"Spain", @"Argentina");
    Title(@"GAME THREAD: Lakers (10-5) @ Celtics (12-3) - (December 5)", @"Lakers", @"Celtics");
    Title(@"[Match Thread] Arsenal vs Chelsea", @"Arsenal", @"Chelsea");
    // r/benfica, December 2026.
    Title(@"Match Thread: Rio Ave vs Benfica | Primeira Liga | Matchday 15 | 21 Dec 18:45 WET", @"Rio Ave", @"Benfica");
    Title(@"Post match: Rio Ave - Benfica", @"Rio Ave", @"Benfica");
    // Other club spellings.
    Title(@"[Match Thread] SL Benfica x FC Porto", @"SL Benfica", @"FC Porto");
    Title(@"Match Thread: Tottenham Hotspur vs. Chelsea [PL Matchday 10]", @"Tottenham Hotspur", @"Chelsea");
    Title(@"Match Thread: Arsenal vs Chelsea, Premier League", @"Arsenal", @"Chelsea");
    // Not fixtures.
    Title(@"Weekly Thread: Transfers - Rumours", nil, nil);
    Title(@"Messi vs Ronaldo: who was better?", nil, nil);
    Title(@"Benfica - Porto was a great game", nil, nil);
    Title(@"Match Thread: kick-off moved", nil, nil);

    Subreddits(@"benfica", @"Rio Ave", @"Benfica", YES);
    Subreddits(@"soccer", @"Rio Ave", @"Benfica", NO);          // its own catalogue is that one
    Subreddits(@"realmadrid", @"Real Madrid", @"Sevilla", YES);
    Subreddits(@"LiverpoolFC", @"Everton", @"Liverpool", YES);
    Subreddits(@"fcbayern", @"Bayern München", @"Mainz", YES);
    Subreddits(@"Gunners", @"Arsenal", @"Chelsea", YES);
    Subreddits(@"reddevils", @"Man Utd", @"Leeds", YES);
    Subreddits(@"PremierLeague", @"Fulham", @"Brentford", YES);
    Subreddits(@"rugbyunion", @"Toulouse", @"Bordeaux", NO);
    Subreddits(@"rugbyunion", @"Union Bordeaux", @"Toulouse", NO);
    Subreddits(@"Cricket", @"India", @"Australia", NO);
    Subreddits(@"nba", @"Miami Heat", @"Boston Celtics", NO);
    Subreddits(@"leagueoflegends", @"G2 Esports", @"Fnatic", NO);
    Subreddits(@"", @"A", @"B", NO);

    NSArray *soccer = Catalogue(@[ @"Benfica", @"FC_Porto", @"Rio_Ave_FC", @"SC_Braga", @"Sporting_CP", @"Sporting_FC",
        @"Vitoria_Guimaraes", @"Vitoria_FC", @"Arsenal", @"Arsenal_Sarandi", @"FC_Barcelona", @"Barcelona_SC",
        @"Chattanooga_Red_Wolves", @"Red_Bull_Bragantino" ]);
    Team(soccer, @"Rio Ave", @"Rio_Ave_FC");
    Team(soccer, @"Benfica", @"Benfica");
    Team(soccer, @"FC Porto", @"FC_Porto");
    Team(soccer, @"Braga", @"SC_Braga");
    Team(soccer, @"Sporting CP", @"Sporting_CP");
    Team(soccer, @"Sporting", @"Sporting_CP");
    Team(soccer, @"Vitória SC", @"Vitoria_Guimaraes");
    Team(soccer, @"FC Barcelona", @"FC_Barcelona");
    Team(soccer, @"Barcelona", @"FC_Barcelona");
    Team(soccer, @"Barcelona SC", @"Barcelona_SC");
    Team(soccer, @"Wolves", nil);
    Team(soccer, @"Alverca", nil);

    // A team's own subreddit in another sport is also "named after a side", so
    // r/soccer's list is read for it too. Sharing a city isn't being the club.
    NSArray *cities = Catalogue(@[ @"Toronto_FC", @"FC_Dallas", @"Rangers_FC", @"CF_Montreal", @"FC_Cincinnati",
                                   @"Brighton", @"Benfica", @"FC_Porto", @"Real_Madrid", @"Olympique_de_Marseille" ]);
    TeamIn(@"torontoraptors", cities, @"Toronto Raptors", nil);
    TeamIn(@"torontoraptors", cities, @"Dallas Mavericks", nil);
    TeamIn(@"rangers", cities, @"New York Rangers", nil);
    TeamIn(@"rangers", cities, @"Montreal Canadiens", nil);
    TeamIn(@"bengals", cities, @"Cincinnati Bengals", nil);
    TeamIn(@"leafs", cities, @"Toronto Maple Leafs", nil);
    // Football subreddits lose nothing they were sure of...
    TeamIn(@"benfica", cities, @"Benfica", @"Benfica");
    TeamIn(@"benfica", cities, @"SL Benfica", @"Benfica");
    TeamIn(@"benfica", cities, @"FC Porto", @"FC_Porto");
    TeamIn(@"realmadrid", cities, @"Real Madrid", @"Real_Madrid");
    TeamIn(@"OlympiqueDeMarseille", cities, @"Marseille", @"Olympique_de_Marseille");
    // ...and one that can only be about football keeps the looser match.
    TeamIn(@"PremierLeague", cities, @"Brighton & Hove Albion", @"Brighton");
    TeamIn(@"soccer", cities, @"Brighton & Hove Albion", @"Brighton");
    TeamIn(@"Gunners", cities, @"Brighton & Hove Albion", @"Brighton");

    Colour("red under a gold eagle", @[ @[ @0xE01B22, @200 ], @[ @0xF0C020, @350 ], @[ @0xFFFFFF, @300 ] ], 0xE01B22);
    Colour("yellow and black", @[ @[ @0xFDE100, @500 ], @[ @0x000000, @300 ] ], 0xFDE100);
    Colour("blue with a little red", @[ @[ @0x00428C, @500 ], @[ @0xD01C2A, @120 ] ], 0x00428C);
    Colour("white with a trace of gold", @[ @[ @0xFFFFFF, @900 ], @[ @0xD8A030, @40 ] ], 0xE5E5E5);
    Colour("black and white", @[ @[ @0x000000, @700 ], @[ @0xFFFFFF, @300 ] ], 0x1C1C1C);
    Colour("nothing", @[], 0x808080);

    printf("%s\n", sFailures ? [NSString stringWithFormat:@"%d FAILED", sFailures].UTF8String : "all passed");
    return sFailures ? 1 : 0;
} }
