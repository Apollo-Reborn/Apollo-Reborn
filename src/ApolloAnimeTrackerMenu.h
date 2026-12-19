// ApolloAnimeTrackerMenu — where Anime Lookup meets Apollo: the "Look Up Anime"
// row in a post's ••• and touch-and-hold menus, and the tap on a tracker link.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

// A tapped link to a series page on AniList, MyAnimeList or another anime
// database: with Anime Lookup and its Tracker Links switch on, shows the series
// on the user's own tracker instead of loading the page, and returns YES.
// NO for every other link (the caller opens it as usual).
BOOL ApolloAnimeTrackerHandleTappedURL(NSURL *_Nullable url);

__END_DECLS
NS_ASSUME_NONNULL_END
