#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// Match-thread crest lookup for Floating Tabs (Foundation only, so it compiles
// into a host-side harness). Four pure steps:
//
//   1. ApolloFTCrestTeamsFromTitle — pulls the two sides out of a match-thread
//      style title ("Match Thread: FC Porto vs Manchester City | UEFA Champions
//      League", "Post Match Thread: Spain 1 - 0 Argentina | …", "GAME THREAD:
//      Lakers (10-5) @ Celtics (12-3) - (…)", r/benfica's "Post match: Rio Ave
//      - Benfica"). Gated on a "… Thread:" / "[… Thread]" / "GDT:"-style
//      prefix so ordinary posts never get parsed.
//   2. ApolloFTCrestCatalogueSubreddits — whose flair emoji to look the sides
//      up in: the post's own subreddit, then r/soccer's for a football club's
//      own subreddit, whose flair seldom has the opponents.
//   3. ApolloFTCrestURLForTeam — matches one side against the subreddit's
//      user-flair emoji catalogue (r/soccer's is the club crests: "FC_Porto",
//      "Manchester_City", …), returning the crest PNG URL, or nil when nothing
//      matches unambiguously. Never guesses: a tie between different crests is
//      a miss, so the caller falls back to the letter badge.
//   4. ApolloFTCrestColour — the club's colour, read off its crest.

// Returns YES and the two trimmed side names when `title` reads as a match
// thread with two identifiable sides.
BOOL ApolloFTCrestTeamsFromTitle(NSString *title,
                                 NSString *_Nullable *_Nullable outHome,
                                 NSString *_Nullable *_Nullable outAway);

// The subreddits whose flair emoji to try, in order; `subreddit` itself is always
// first. r/soccer follows only where the post is known to be about football: a
// league's subreddit, or one named after either side. Anywhere else a namesake
// from another sport (r/rugbyunion's "Toulouse v Bordeaux", r/Cricket's "India v
// Australia") would get a football crest.
NSArray<NSString *> *ApolloFTCrestCatalogueSubreddits(NSString *subreddit, NSString *home, NSString *away);

// `catalogue` is the subreddit's emoji list as @[ @{ @"name": token, @"url":
// png } ] (ApolloUserFlairCachedEmojisForSubreddit). The normalised index is
// cached per `subreddit` (bounded), so repeated lookups don't re-tokenise ~2k
// names. `outName` receives the matched catalogue token (for logs).
//
// `postSubreddit` is where the post is. A subreddit named after one of the sides
// may be about another sport (r/torontoraptors, r/rangers), so r/soccer's list is
// read more strictly for those: an entry that is only part of the side's name
// ("FC_Dallas" for the Dallas Mavericks) shares its city, not its club.
NSString *_Nullable ApolloFTCrestURLForTeam(NSString *team, NSString *subreddit, NSString *postSubreddit,
                                            NSArray<NSDictionary<NSString *, NSString *> *> *catalogue,
                                            NSString *_Nullable *_Nullable outName);

// The colour a crest reads as, from its RGBA8 premultiplied pixels: the hue
// covering most of it, else near-black or near-white. Gold counts for less than
// it covers, being trim (eagles, crowns, stars) on far more crests than it is
// the club's colour.
void ApolloFTCrestColour(const uint8_t *rgba, size_t pixelCount, CGFloat outRGB[_Nonnull 3]);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
