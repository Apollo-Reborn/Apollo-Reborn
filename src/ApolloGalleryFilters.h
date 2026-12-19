// ApolloGalleryFilters.h
//
// Filters & Blocks for Gallery View (#1866).
//
// Gallery View builds its grid from Reddit listing JSON: the posts the source
// feed already loaded (ApolloGallerySource) and the gallery's own later pages
// (ApolloGalleryFeed). Neither goes through the screens that apply filters, so
// a filtered post used to come back as a tile. This is a snapshot of what the
// source screen filters, taken when Gallery View is opened (or prepared from
// the "..." menu), and it decides which posts may become tiles:
//
//   Apollo's own filters, for a posts feed (PostsViewController: Home,
//   subreddits, multireddits, All/Popular/Mod). Ghidra, Apollo 1.15.11, the
//   feed's filter pass 0x1005b9d78:
//     keywords       "KeywordFilters" in the app group's defaults, else the
//                    app's (0x1000bca84). Lowercased "contains" on the title,
//                    the flair text and the post URL. Every posts feed.
//     subreddits     currentUser.filteredSubreddits + locallyFilteredSubreddits
//                    (0x10059bd14), case-insensitive name match (0x1005b9988).
//                    Only where Apollo applies them (0x10059c0a4): a subreddit
//                    feed named all, popular, friends or mod, one starting with
//                    "all-", or subreddits combined with "+".
//     subscriptions  "Exclude Subscriptions" on All/Popular/"all-": the feed's
//                    own cached choice (lazy filterOutSubscriptions, 0x1005956c8)
//                    or else the ExcludeSubsFromAllPopular default. Drops posts
//                    from currentUser.subscribedSubreddits (0x10060a34c).
//   Apollo filters nothing else client-side here (blocked users' posts are not
//   filtered by the feed either), so neither does the gallery.
//
//   The tweak's Post Filters (ApolloPostFilters.xm), in every gallery: they hide
//   post cells on every screen, Saved and profiles included.
//
// The account is the active one, which is the account the gallery binds to.
// Main thread.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// The subreddits on an account's filter list (Filters & Blocks > Subreddits),
// lowercased: the RDKUser's filteredSubreddits and locallyFilteredSubreddits,
// the two lists Apollo joins in 0x10059bd14.
NSSet<NSString *> *ApolloFilteredSubredditNames(id _Nullable user);

#ifdef __cplusplus
}
#endif

@interface ApolloGalleryFilters : NSObject

+ (instancetype)filtersForSourceViewController:(nullable UIViewController *)sourceViewController;
- (instancetype)init NS_UNAVAILABLE;

// YES when the source screen would hide this post. `post` is the `data` of a
// t3 listing child.
- (BOOL)hidesPost:(NSDictionary *)post;

// Short privacy-safe summary for logs: which filter kinds are on and how many
// entries each has, never the entries themselves.
@property (nonatomic, readonly) NSString *logDescription;

// Equal when every input is the same, so a gallery prepared from the "..."
// menu is not reused after the filters change.
- (BOOL)isEqual:(nullable id)object;
- (NSUInteger)hash;

@end

NS_ASSUME_NONNULL_END
