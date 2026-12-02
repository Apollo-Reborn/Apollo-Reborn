// TagFiltersViewController
//
// The Tag Filters settings on a screen of their own: the master switch, the
// global NSFW / Spoiler switches, and the subreddits with settings of their own.
// Opened from the Apollo Reborn hub, a settings shortcut, settings search and the
// `tag-filters` route. All state goes through ApolloTagFilterStore.

#import "ApolloTagFilterStore.h"
#import "settings/ApolloSettingsForm.h"

@interface TagFiltersViewController : ApolloSettingsFormViewController

// YES shows only the per-subreddit list, titled "Customize by Subreddit". Used
// by the Tag Filters section on Filters & Blocks, which carries the switches itself.
@property (nonatomic, assign) BOOL overridesOnly;

@end
