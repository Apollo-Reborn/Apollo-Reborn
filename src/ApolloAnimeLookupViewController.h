// ApolloAnimeLookupViewController — the Anime Lookup sheet: the series a post
// is about (or the one behind a tapped tracker link) as a card with its cover,
// names and details, a button that adds it to the signed-in user's list, and
// one that opens it on their tracker. Other matches sit under the card, and a
// search field corrects a wrong guess.

#import <UIKit/UIKit.h>
#import "ApolloAnimeTracker.h"

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

@interface ApolloAnimeLookupViewController : UIViewController
- (instancetype)initWithDetection:(ApolloAnimeDetection *)detection NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
// The tracker link that was tapped to get here, offered as "Open Original Link".
@property (nonatomic, copy, nullable) NSURL *sourceURL;
@end

// Present the sheet over `presenter` (over whatever it is already presenting).
void ApolloAnimeLookupPresent(ApolloAnimeDetection *detection, UIViewController *_Nullable presenter);

// The same sheet for a tapped tracker link: `sourceURL` is the page the link
// pointed at.
void ApolloAnimeLookupPresentForLink(ApolloAnimeDetection *detection, NSURL *_Nullable sourceURL,
                                     UIViewController *_Nullable presenter);

// Open an entry on a tracker: in an installed app that takes it (AniHyou for
// AniList), else its web page in Apollo's browser.
void ApolloAnimeOpenMediaOnService(ApolloAnimeMedia *media, ApolloAnimeTrackerService service,
                                   UIViewController *_Nullable presenter);

__END_DECLS
NS_ASSUME_NONNULL_END
