// ApolloAnimeTracker — the model and network side of Anime Lookup: turn what
// ApolloAnimeDetection read off a post into entries on AniList (which also
// carries each entry's MyAnimeList id, so one lookup serves both of those; an
// entry's Kitsu page comes from Kitsu's own id map, asked for the one entry on
// the card), and add an entry to the signed-in user's list on any of the three.
//
// Looking a series up needs no key and no account: AniList's public GraphQL
// API answers title searches and id lookups anonymously. Only "add to my list"
// needs the user's own sign-in (ApolloAnimeTrackerAuth.h).
//
// Foundation only; the sheet (ApolloAnimeLookupViewController) is the UI.

#import <Foundation/Foundation.h>
#import "ApolloAnimeDetection.h"

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

// The user's tracker. Stored in UDKeyAnimeTrackerService by its raw value.
typedef NS_ENUM(NSInteger, ApolloAnimeTrackerService) {
    ApolloAnimeTrackerServiceAniList = 0,
    ApolloAnimeTrackerServiceMyAnimeList = 1,
    ApolloAnimeTrackerServiceKitsu = 2,
};
static const NSInteger ApolloAnimeTrackerServiceCount = 3;

// Which of an entry's names leads. Stored in UDKeyAnimeTrackerTitleLanguage.
typedef NS_ENUM(NSInteger, ApolloAnimeTitleLanguage) {
    ApolloAnimeTitleLanguageEnglish = 0,
    ApolloAnimeTitleLanguageRomaji = 1,
    ApolloAnimeTitleLanguageNative = 2,
};

// Where "Open in <tracker>" takes a series. Stored in UDKeyAnimeTrackerOpenIn;
// the raw values are the order the picker shows.
typedef NS_ENUM(NSInteger, ApolloAnimeOpenDestination) {
    // An app for the tracker that takes a link to a series (today only AniList
    // has any: MyAniList, AniHyou); the page in Apollo's browser when none is
    // installed.
    ApolloAnimeOpenDestinationTrackerApp = 0,
    // Always the tracker's page in Apollo's in-app browser.
    ApolloAnimeOpenDestinationApollo = 1,
    // The tracker's page in the phone's own browser, where the user may already
    // be signed in to the site.
    ApolloAnimeOpenDestinationBrowser = 2,
};
static const NSInteger ApolloAnimeOpenDestinationCount = 3;

// A list a series can be put on. The raw values are the order shown.
typedef NS_ENUM(NSInteger, ApolloAnimeListStatus) {
    ApolloAnimeListStatusNone = 0,
    ApolloAnimeListStatusPlanning,
    ApolloAnimeListStatusCurrent,
    ApolloAnimeListStatusCompleted,
    ApolloAnimeListStatusPaused,
    ApolloAnimeListStatusDropped,
};

extern NSErrorDomain const ApolloAnimeTrackerErrorDomain;
typedef NS_ERROR_ENUM(ApolloAnimeTrackerErrorDomain, ApolloAnimeTrackerError) {
    ApolloAnimeTrackerErrorNetwork = 1,     // no answer
    ApolloAnimeTrackerErrorBusy,            // it asked us to slow down, or is having trouble itself
    ApolloAnimeTrackerErrorBadResponse,     // an answer we can't read
    ApolloAnimeTrackerErrorNotSignedIn,     // adding to a list needs a sign-in
    ApolloAnimeTrackerErrorNotOnTracker,    // the entry has no page on that tracker
    ApolloAnimeTrackerErrorRejected,        // the tracker refused the change
};

ApolloAnimeTrackerService ApolloAnimeTrackerPreferredService(void);
ApolloAnimeTitleLanguage ApolloAnimeTrackerPreferredTitleLanguage(void);
ApolloAnimeOpenDestination ApolloAnimeTrackerPreferredOpenDestination(void);
NSString *ApolloAnimeOpenDestinationName(ApolloAnimeOpenDestination destination);
NSString *ApolloAnimeTrackerServiceName(ApolloAnimeTrackerService service);

// "Plan to Watch" / "Plan to Read", "Watching" / "Reading", … — the tracker's
// own word for the list, for that kind of series.
NSString *ApolloAnimeListStatusTitle(ApolloAnimeListStatus status, ApolloAnimeMediaKind kind,
                                     ApolloAnimeTrackerService service);

@interface ApolloAnimeMedia : NSObject
@property (nonatomic, assign) NSInteger anilistID;
// 0 when AniList has no MyAnimeList id for the entry.
@property (nonatomic, assign) NSInteger malID;
// Its Kitsu id and the readable name in its Kitsu address. Meaningful once
// kitsuResolved is YES (Kitsu's id map was asked); 0 then means Kitsu has no
// page for it.
@property (nonatomic, assign) NSInteger kitsuID;
@property (nonatomic, copy, nullable) NSString *kitsuSlug;
@property (nonatomic, assign) BOOL kitsuResolved;
// The signed-in user's Kitsu library entry for it, when it is on their list
// (Kitsu changes a list through the entry, not the series).
@property (nonatomic, copy, nullable) NSString *kitsuEntryID;
@property (nonatomic, assign) ApolloAnimeMediaKind kind;
@property (nonatomic, copy, nullable) NSString *titleRomaji;
@property (nonatomic, copy, nullable) NSString *titleEnglish;
@property (nonatomic, copy, nullable) NSString *titleNative;
@property (nonatomic, copy) NSArray<NSString *> *synonyms;
// AniList's raw enums: TV, MOVIE, ONA, MANGA, NOVEL, … and FINISHED, RELEASING, …
@property (nonatomic, copy, nullable) NSString *format;
@property (nonatomic, copy, nullable) NSString *status;
@property (nonatomic, assign) NSInteger year;
@property (nonatomic, assign) NSInteger episodes;
@property (nonatomic, assign) NSInteger chapters;
@property (nonatomic, assign) NSInteger popularity;
@property (nonatomic, assign) NSInteger averageScore;   // 0…100, 0 = none yet
@property (nonatomic, copy, nullable) NSString *countryOfOrigin;
@property (nonatomic, assign) BOOL isAdult;
@property (nonatomic, copy, nullable) NSURL *coverURL;
// Where the signed-in user already has it; None when it is on none of their
// lists, and whenever listStatusKnown is NO.
@property (nonatomic, assign) ApolloAnimeListStatus listStatus;
// The tracker has said where the entry sits on the user's list. A signed-in
// AniList lookup says so itself; MyAnimeList is asked per entry
// (+loadListStatusForMedia:…). Adding is only offered once this is YES, so a
// tap never moves a series the user already finished back to "planning".
// It is an answer about now, not a fact about the entry: a lookup answered
// from the cache hands its entries back with this NO, and the lookup sheet
// sets it back to NO when the user returns to it from somewhere the list
// could have been changed.
@property (nonatomic, assign) BOOL listStatusKnown;
// 0…1: how well it answers what the post named; 1 for an entry reached by id.
@property (nonatomic, assign) double matchScore;
// Reached through a tracker link, not a guess from the title.
@property (nonatomic, assign) BOOL exact;

// The name in the user's title language, falling back to whichever exists.
- (NSString *)displayTitle;
// Another of its names worth showing under the first; nil when it has one name.
- (nullable NSString *)secondaryTitle;
// "TV · 2023 · 28 episodes · Finished"
- (NSString *)detailLine;
// Its two halves: "TV · 2023 · 28 episodes", and "Finished" (nil when the
// tracker gives no status).
- (NSString *)formatLine;
- (nullable NSString *)statusLine;
// Every name it goes by.
- (NSArray<NSString *> *)allTitles;
// Its page on the tracker's website; nil when it has none there (or, for
// Kitsu, while that is not known yet: see -pageKnownForService:).
- (nullable NSURL *)webURLForService:(ApolloAnimeTrackerService)service;
// Whether it is settled if the entry has a page on `service`. Always YES for
// AniList and MyAnimeList (the lookup says); Kitsu's is asked per entry with
// +resolvePageForMedia:service:completion:.
- (BOOL)pageKnownForService:(ApolloAnimeTrackerService)service;
@end

typedef void (^ApolloAnimeLookupCompletion)(NSArray<ApolloAnimeMedia *> *results, NSError *_Nullable error);

@interface ApolloAnimeTrackerClient : NSObject

// Everything a detection points at, best first: the entry behind the first
// tracker link (exact), then the title candidates' search results ranked by
// how well they match. `kind` picks anime or manga; Unknown uses the
// detection's own, else anime. Completion on the main queue.
+ (void)lookUpDetection:(ApolloAnimeDetection *)detection
                   kind:(ApolloAnimeMediaKind)kind
             completion:(ApolloAnimeLookupCompletion)completion;

// A typed search.
+ (void)searchTitle:(NSString *)title
               kind:(ApolloAnimeMediaKind)kind
         completion:(ApolloAnimeLookupCompletion)completion;

// Put an entry on one of the signed-in user's lists on `service`.
+ (void)setListStatus:(ApolloAnimeListStatus)status
             forMedia:(ApolloAnimeMedia *)media
              service:(ApolloAnimeTrackerService)service
           completion:(void (^)(NSError *_Nullable error))completion;

// Reads where `media` sits on the signed-in user's list on `service` into its
// listStatus / listStatusKnown. A no-op when already known. Completion on the
// main queue.
+ (void)loadListStatusForMedia:(ApolloAnimeMedia *)media
                       service:(ApolloAnimeTrackerService)service
                    completion:(void (^)(NSError *_Nullable error))completion;

// Finds the entry's page on `service` when the lookup did not say (Kitsu). A
// no-op when already known. Completion on the main queue.
+ (void)resolvePageForMedia:(ApolloAnimeMedia *)media
                    service:(ApolloAnimeTrackerService)service
                 completion:(void (^)(NSError *_Nullable error))completion;

// Drops remembered lookups: their entries carry one account's list.
+ (void)forgetCachedLookups;

// One short sentence for an error from this class.
+ (NSString *)messageForError:(NSError *)error;

@end

// Pure ranking step of a lookup, exposed for the host test: orders `media` by
// how well each answers the candidates (earlier candidates count a little
// more), sets every matchScore, and drops duplicates. `prefersMovie` puts a
// film ahead of a series with a similar name (the post said "movie").
NSArray<ApolloAnimeMedia *> *ApolloAnimeRankMedia(NSArray<ApolloAnimeMedia *> *media,
                                                 NSArray<NSString *> *candidates,
                                                 NSInteger seasonHint,
                                                 BOOL prefersMovie);
// One AniList `Media` JSON object as a model; nil when it has no id.
ApolloAnimeMedia *_Nullable ApolloAnimeMediaFromAniListJSON(NSDictionary *_Nullable json);

__END_DECLS
NS_ASSUME_NONNULL_END
