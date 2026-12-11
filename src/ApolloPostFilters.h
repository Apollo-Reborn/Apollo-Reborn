// ApolloPostFilters.h — the Reborn Post Filters (see ApolloPostFilters.xm) for
// code that holds a post as Reddit listing JSON instead of a feed cell.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// YES when the Post Filters hide this post in a feed: a subreddit's keyword or
// flair rule, or a word in the subreddit's name. `post` is the `data` of a t3
// listing child; a crosspost's parent (crosspost_parent_list) is tested too,
// as the feed tests link.crosspostParent. Safe off the main thread.
BOOL ApolloPostFiltersHidePostJSON(NSDictionary *post);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
