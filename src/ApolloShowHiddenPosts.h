#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// The lowercased subreddit name when `path` is one subreddit's post listing
// ("r/<name>" or "r/<name>/<sort>", with or without a leading "/" and ".json"),
// else nil. Home, Popular, All, Mod, Friends, Random, "a+b" lists,
// multireddits, search and comment pages all return nil.
NSString *_Nullable ApolloShowHiddenSubredditForListingPath(NSString *_Nullable path);

// A copy of `parameters` with show=all, so the listing keeps hidden posts.
NSDictionary *ApolloShowHiddenListingParameters(NSDictionary *_Nullable parameters);

// The Show Hidden Posts setting (UDKeyShowHiddenPostsInSubreddits). Any thread.
BOOL ApolloShowHiddenShowsInSubreddits(void);
void ApolloShowHiddenSetShowsInSubreddits(BOOL show);

// Remember Per Subreddit (UDKeyShowHiddenPostsRememberPerSubreddit). Turning it
// on also saves this launch's choices. Any thread.
BOOL ApolloShowHiddenRemembersChoices(void);
void ApolloShowHiddenSetRemembersChoices(BOOL remember, NSUserDefaults *defaults);

// Whether `subreddit`'s listings get show=all: its ••• choice, else the
// setting, read under one lock. NO for nil. Any thread.
BOOL ApolloShowHiddenEnabledForSubreddit(NSString *_Nullable subreddit, NSUserDefaults *defaults);

// Choices made in a subreddit's ••• menu, keyed by lowercased subreddit name.
// A choice lasts until the app quits and wins over a saved one. While
// remembering is on it is also saved in `defaults`, and saved choices apply
// after a restart. A choice stays until the choices are cleared, also when it
// equals the setting. Any thread.
NSNumber *_Nullable ApolloShowHiddenChoiceForSubreddit(NSString *subreddit, NSUserDefaults *defaults);
void ApolloShowHiddenSetChoiceForSubreddit(NSString *subreddit, BOOL show, NSUserDefaults *defaults);
// Whether there is a choice from this launch or a saved one.
BOOL ApolloShowHiddenHasChoices(NSUserDefaults *defaults);
// Removes this launch's choices and the saved ones.
void ApolloShowHiddenClearChoices(NSUserDefaults *defaults);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
