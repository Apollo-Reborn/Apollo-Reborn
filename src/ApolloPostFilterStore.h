// ApolloPostFilterStore
//
// Single read/write surface for the Reborn post filters: the device-wide filters
// layered onto Apollo's native Filters & Blocks screen (rules for one subreddit,
// and words that hide every subreddit whose name contains them).
//
// Every entry has two forms:
//   SAVED   what the user typed, minus the noise around it. The settings screens
//           show this, and NSUserDefaults holds it.
//   MATCH   the saved text lowercased. The feed compares against this
//           (sPostFilterSubreddits / sPostFilterNameSubstrings in ApolloState,
//           read off-main), so a filter matches however it was capitalized.
// Two entries that differ only in capitals are the same filter. Adding one that
// is already there under another spelling just updates the spelling.
//
// Lists come back A-Z (ApolloFilterText). Main thread only for everything but
// the normalizers; every change posts ApolloPostFiltersChangedNotification.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const ApolloPostFiltersChangedNotification;

@interface ApolloPostFilterStore : NSObject

// Reads NSUserDefaults into both forms. Called once from the tweak's %ctor
// (defaults can carry hand-edited or restored values, so everything is cleaned
// on the way in); the getters below call it themselves if that has not happened.
+ (void)loadFromDefaults;

// MATCH forms. A subreddit: trimmed, a leading "r/" or "/" dropped, lowercased
// (also the key its rules are stored under). A keyword or name word: trimmed,
// lowercased. A flair: its ":emoji:" tokens dropped and runs of spaces collapsed
// first, so a typed label matches the post's raw flair text (":n_media: Media").
+ (NSString *)normalizeSubreddit:(nullable NSString *)raw;
+ (NSString *)normalizeTerm:(nullable NSString *)raw;
+ (NSString *)normalizeFlair:(nullable NSString *)raw;

// Per-subreddit rules. `subreddit` is taken in any spelling.
+ (NSArray<NSString *> *)allSubreddits;                                 // keys, A-Z by display name
+ (NSString *)displayNameForSubreddit:(NSString *)subreddit;            // as typed when added, no "r/"
+ (NSArray<NSString *> *)keywordsForSubreddit:(NSString *)subreddit;    // as typed, A-Z
+ (NSArray<NSString *> *)flairsForSubreddit:(NSString *)subreddit;      // as typed, A-Z
+ (NSInteger)ruleCountForSubreddit:(NSString *)subreddit;               // keywords + flairs
+ (void)addKeyword:(NSString *)keyword forSubreddit:(NSString *)subreddit;
+ (void)removeKeyword:(NSString *)keyword forSubreddit:(NSString *)subreddit;
+ (void)addFlair:(NSString *)flair forSubreddit:(NSString *)subreddit;
+ (void)removeFlair:(NSString *)flair forSubreddit:(NSString *)subreddit;
// Adds the subreddit with no rules yet (it stays listed until removed).
+ (void)ensureSubreddit:(NSString *)subreddit;
+ (void)removeSubreddit:(NSString *)subreddit;

// Subreddit-name words.
+ (NSArray<NSString *> *)nameSubstrings;                                // as typed, A-Z
+ (void)addNameSubstring:(NSString *)term;
+ (void)removeNameSubstring:(NSString *)term;

@end

NS_ASSUME_NONNULL_END
