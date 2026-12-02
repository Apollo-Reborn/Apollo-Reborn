// ApolloTagFilterStore
//
// Single write surface for the Tag Filters settings: the master switch, the
// global NSFW / Spoiler switches and the per-subreddit overrides. Every setter
// updates the ApolloState global the feed reads, persists the default, and posts
// ApolloTagFiltersChangedNotification once, so the settings screens that edit
// these (the Tag Filters section on Filters & Blocks, the standalone Tag Filters
// screen, the per-subreddit screens) cannot drift apart. Enforcement stays in
// ApolloTagFilters.xm, which reads the globals directly.
//
// Main thread only: the screens are its only writers.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Posted (main thread) after any Tag Filters setting changes.
extern NSString *const ApolloTagFiltersChangedNotification;

// Keys of one subreddit's override dictionary.
extern NSString *const ApolloTagFilterOverrideNSFWKey;     // @"nsfw"    -> NSNumber BOOL
extern NSString *const ApolloTagFilterOverrideSpoilerKey;  // @"spoiler" -> NSNumber BOOL

@interface ApolloTagFilterStore : NSObject

// Global switches.
+ (void)setEnabled:(BOOL)enabled;
+ (void)setFiltersNSFW:(BOOL)on;
+ (void)setFiltersSpoilers:(BOOL)on;

// A subreddit's key: trimmed, a leading "r/" or "/" dropped, lowercased (the
// feed looks overrides up lowercased). Every method below takes a subreddit in
// any spelling.
+ (NSString *)normalizeSubreddit:(nullable NSString *)raw;

// Per-subreddit overrides.
+ (NSArray<NSString *> *)overrideSubreddits;                           // keys, A-Z
+ (NSString *)displayNameForSubreddit:(NSString *)subreddit;           // as typed when added, no "r/"
+ (NSDictionary *)overrideForSubreddit:(NSString *)subreddit;          // as stored; @{} when none
+ (BOOL)hasOverrideValuesForSubreddit:(NSString *)subreddit;           // anything set that Reset would drop
// The value `key` has in `subreddit`: its override when one is stored, else the global switch.
+ (BOOL)effectiveValueForKey:(NSString *)key inSubreddit:(NSString *)subreddit;
+ (void)setOverrideValue:(BOOL)value forKey:(NSString *)key inSubreddit:(NSString *)subreddit;
// Adds the subreddit with no stored values (it follows the global switches until
// one is set). The spelling passed in is the one its row shows; for a subreddit
// that is already listed only that spelling changes.
+ (void)ensureOverrideForSubreddit:(NSString *)subreddit;
// Drops the stored values but keeps the subreddit in the list.
+ (void)resetOverrideForSubreddit:(NSString *)subreddit;
+ (void)removeOverrideForSubreddit:(NSString *)subreddit;
// One line for the subreddit's row, e.g. "NSFW on · Spoilers off" or "Same as global".
+ (NSString *)summaryForSubreddit:(NSString *)subreddit;

@end

NS_ASSUME_NONNULL_END
