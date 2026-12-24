// ApolloAnimeDetection — works out which anime or manga a Reddit post is about,
// from what the post itself carries (no network): tracker links in the post's
// URL or body, and the naming habits of the anime subreddits in its title.
//
// Two kinds of evidence come out of it:
//   - REFERENCES: an exact page on a tracker or database site (AniList,
//     MyAnimeList, Kitsu, AniDB, …). A numeric id needs no guessing; the client
//     turns it into the entry on the user's own tracker.
//   - TITLE CANDIDATES: strings that are probably the series name, best first
//     ("[Sousou no Frieren]" at the end of an r/anime clip title, the part
//     before "- Episode 5 discussion", a quoted name in a news headline, …).
//     The client searches them and ranks what comes back with
//     ApolloAnimeTitleMatchScore, so a wrong guess costs a search, not a wrong
//     answer.
//
// Foundation only (no UIKit, no Logos) so tests/anime_detection_tests.m can
// compile it on the host.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

typedef NS_ENUM(NSInteger, ApolloAnimeMediaKind) {
    ApolloAnimeMediaKindUnknown = 0,
    ApolloAnimeMediaKindAnime,
    // Everything read rather than watched: manga, manhwa, manhua, light novels
    // (the trackers file all of them under "manga").
    ApolloAnimeMediaKindManga,
};

typedef NS_ENUM(NSInteger, ApolloAnimeSite) {
    ApolloAnimeSiteUnknown = 0,
    ApolloAnimeSiteAniList,
    ApolloAnimeSiteMyAnimeList,
    ApolloAnimeSiteKitsu,
    ApolloAnimeSiteAniDB,
    ApolloAnimeSiteAnimePlanet,
    ApolloAnimeSiteLiveChart,
    ApolloAnimeSiteShikimori,
    ApolloAnimeSiteMangaDex,
    ApolloAnimeSiteMangaUpdates,
};

// One series page on a tracker or database site.
@interface ApolloAnimeReference : NSObject
@property (nonatomic, assign) ApolloAnimeSite site;
@property (nonatomic, assign) ApolloAnimeMediaKind kind;
// The site's numeric id for the series, 0 when its URLs only carry a slug.
@property (nonatomic, assign) NSInteger numericID;
// The readable part of the URL turned back into words ("sousou-no-frieren" ->
// "sousou no frieren"), for sites whose id can't be mapped; nil when the URL
// has none.
@property (nonatomic, copy, nullable) NSString *slugTitle;
@property (nonatomic, copy) NSURL *URL;
@end

@interface ApolloAnimeDetection : NSObject
// In the order found: the post's own link first, then links in its body.
@property (nonatomic, copy) NSArray<ApolloAnimeReference *> *references;
// Best first, already de-duplicated, at most ApolloAnimeMaxTitleCandidates.
@property (nonatomic, copy) NSArray<NSString *> *titleCandidates;
// The same candidates grouped by how sure the reading is, surest group first
// (a "[Series]" source tag, then the name in a discussion thread or headline,
// then shorter readings of that name, then a guess from the subreddit or a
// short title). A tracker charges for every name searched, so the client asks
// a later group only when the one before it found nothing that fits. Empty
// groups are left out, and no group is longer than one request can search.
@property (nonatomic, copy) NSArray<NSArray<NSString *> *> *candidateTiers;
// What the subreddit and title say the post is about; Unknown when neither does.
@property (nonatomic, assign) ApolloAnimeMediaKind preferredKind;
// "Season 2" / "2nd Season" / "S2" in the title; 0 when it names none.
@property (nonatomic, assign) NSInteger seasonHint;
// The title says "movie" or "film": between a series and its film, the film.
@property (nonatomic, assign) BOOL prefersMovie;
// The post's title as written (entities decoded), for a reader that wants
// another go at it; nil for a detection that came from typed text.
@property (nonatomic, copy, nullable) NSString *postTitle;
@end

extern const NSUInteger ApolloAnimeMaxTitleCandidates;

// A tracker/database series page, or nil for any other URL (a user's profile
// or list on one of these sites is not a series page).
ApolloAnimeReference *_Nullable ApolloAnimeReferenceFromURL(NSURL *_Nullable url);

// The narrower test for a link the user TAPPED (Tracker Links): only a series'
// own page on AniList, MyAnimeList, Kitsu or AniDB. Its tabs (reviews,
// characters, episodes, forum) and the other sites a post is read for open as
// the pages they are.
ApolloAnimeReference *_Nullable ApolloAnimeReferenceForTappedURL(NSURL *_Nullable url);

// Everything the post says about its series. Every argument may be nil.
// `bodyHTML` is the post's self text (or a comment's body) as Reddit's HTML;
// only its links are read.
ApolloAnimeDetection *ApolloAnimeDetect(NSString *_Nullable title,
                                        NSString *_Nullable subreddit,
                                        NSURL *_Nullable linkURL,
                                        NSString *_Nullable bodyHTML);

// Case-, width-, accent- and punctuation-insensitive form used for comparing
// titles; keeps letters and digits of every script.
NSString *ApolloAnimeNormalizeTitle(NSString *_Nullable title);

// Splits a trailing season marker off a title: "Sousou no Frieren 2nd Season"
// -> "Sousou no Frieren", *season = 2. Returns the title unchanged (and 0) when
// it has none. `season` may be NULL.
NSString *ApolloAnimeStripSeason(NSString *title, NSInteger *_Nullable season);

// How well a candidate names an entry, 0…1, against every title the entry goes
// by (romaji, English, native, synonyms). 1 is the same title; `seasonHint`
// (0 for none) prefers the entry of that season among a franchise's.
double ApolloAnimeTitleMatchScore(NSString *candidate, NSInteger seasonHint,
                                  NSArray<NSString *> *entryTitles);

// Checks a series name that something else read out of a post title (the
// on-device model, see ApolloAnimeTitleAssist) against that title. Returns the
// name as the title spells it, or nil when any of it is not in the title: an
// answer made up of other words is a guess, and is not searched.
NSString *_Nullable ApolloAnimeNameWrittenInTitle(NSString *_Nullable answer, NSString *_Nullable postTitle);

__END_DECLS
NS_ASSUME_NONNULL_END
