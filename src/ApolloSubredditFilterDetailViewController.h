// ApolloSubredditFilterDetailViewController
//
// One subreddit's post filters: the keywords and the post flairs to exclude in
// it. Pushed from a row of the Subreddit-Specific Filters section on Apollo's
// Filters & Blocks screen (ApolloFiltersBlocksInject.xm). Reads and writes
// through ApolloPostFilterStore, whose change notification is what keeps the
// Filters & Blocks screen in step.

#import "settings/ApolloSettingsForm.h"

@interface ApolloSubredditFilterDetailViewController : ApolloSettingsFormViewController

- (instancetype)initWithSubreddit:(NSString *)subreddit;

@end
