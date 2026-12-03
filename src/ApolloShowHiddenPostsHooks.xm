// Show Hidden Posts: subreddit feeds keep the posts the account has hidden.
//
// Reddit leaves hidden posts out of every listing unless the request carries
// show=all, which turns its per-account hide rules off for that listing (the
// same rule also covers the account's "hide posts I voted on" preferences).
// Every post listing Apollo loads goes through RDKClient's listing method, first
// pages and later pages alike, so the parameter is added there, for single
// subreddits only. Home, Popular, All and multireddits keep hiding.
//
// Settings > General > Mark Read / Hiding Posts sets the default
// (ApolloShowHiddenPostsSettings.xm). A subreddit's ••• menu flips it for that
// subreddit until the app quits, or for good with Remember Per Subreddit
// (choices are kept in ApolloShowHiddenPosts.m).

#import <UIKit/UIKit.h>
#import <objc/message.h>

#import "ApolloAccountCredentials.h"
#import "ApolloActionMenu.h"
#import "ApolloActionMenuLayout.h"
#import "ApolloCommon.h"
#import "ApolloShowHiddenPosts.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloWebJSON.h"
#import "ApolloWebSessionStore.h"

// Defined in ApolloSubredditHeaders.xm: the feed's PostsType case (0 is a
// single subreddit; -1 when unreadable) and the slug it shows.
extern NSInteger ApolloPostsTypeTagFromViewController(UIViewController *viewController);
extern NSString *ApolloSubredditNameFromViewController(UIViewController *viewController);

@interface RDKClient : NSObject
@end

// Reddit ignores show=all for API-key-free accounts on every route they use.
static BOOL ApolloShowHiddenListingEnabled(NSString *subreddit) {
    if (ApolloWebJSONHasUsableSession()) return NO;
    return ApolloShowHiddenEnabledForSubreddit(subreddit, [NSUserDefaults standardUserDefaults]);
}

// The same answer for the account `client` sends a listing as. During an
// account switch an open feed reloads on the new account's client before the
// active account changes, so the request goes by its own client's user. The
// active account stands in while RedditKit hasn't set that user (early in launch).
static BOOL ApolloShowHiddenListingEnabledForClient(id client, NSString *subreddit) {
    id user = [client respondsToSelector:@selector(currentUser)] ? ((id (*)(id, SEL))objc_msgSend)(client, @selector(currentUser)) : nil;
    NSString *username = [user respondsToSelector:@selector(username)] ? ((id (*)(id, SEL))objc_msgSend)(user, @selector(username)) : nil;
    if (![username isKindOfClass:NSString.class] || username.length == 0) return ApolloShowHiddenListingEnabled(subreddit);
    if (ApolloWebSessionFor(username) != nil) return NO;
    return ApolloShowHiddenEnabledForSubreddit(subreddit, [NSUserDefaults standardUserDefaults]);
}

// ApolloListEmptyState.xm hooks the same method and sends a Random feed's
// r/random to a subreddit it picks. Keep this file after it in the Makefile:
// this hook then runs first and sees r/random, which gets no show=all.
%hook RDKClient

- (id)listingTaskWithPath:(NSString *)path parameters:(id)parameters pagination:(id)pagination completion:(id)completion {
    NSString *subreddit = ApolloShowHiddenSubredditForListingPath(path);
    if (!ApolloShowHiddenListingEnabledForClient(self, subreddit)) return %orig;
    ApolloLog(@"[ShowHidden] r/%@: listing includes hidden posts", subreddit);
    return %orig(path, ApolloShowHiddenListingParameters(parameters), pagination, completion);
}

%end

#pragma mark - ••• menu

// The subreddit a feed's ••• sheet belongs to, when it is a single subreddit
// and an account with an API key is signed in. Nil otherwise: signed out,
// nothing is hidden, and API-key-free accounts can't use show=all.
static NSString *ApolloShowHiddenMenuSubreddit(id actionController) {
    if (![ApolloActionMenuContextForController(actionController) isEqualToString:ApolloActionMenuContextFeed]) return nil;
    if (ApolloActiveAccountUsername().length == 0 || ApolloWebJSONHasUsableSession()) return nil;
    UIViewController *feed = ApolloActionMenuOwnerForController(actionController);
    // A Random feed names the community it shows, but loads r/random, which
    // the request hook leaves alone.
    if (ApolloPostsTypeTagFromViewController(feed) != 0) return nil;
    NSString *name = ApolloSubredditNameFromViewController(feed);
    // Same exclusions as the request hook (Popular and All are subreddit-typed feeds).
    return name.length > 0 ? ApolloShowHiddenSubredditForListingPath([@"r/" stringByAppendingString:name]) : nil;
}

static void ApolloShowHiddenMenuToggle(id actionController) {
    NSString *subreddit = ApolloShowHiddenMenuSubreddit(actionController);
    UIViewController *feed = ApolloActionMenuOwnerForController(actionController);
    if (!subreddit || !feed) return;

    BOOL show = !ApolloShowHiddenListingEnabled(subreddit);
    ApolloShowHiddenSetChoiceForSubreddit(subreddit, show, [NSUserDefaults standardUserDefaults]);
    ApolloLog(@"[ShowHidden] r/%@: hidden posts %@ from the ••• menu%@", subreddit, show ? @"shown" : @"hidden",
              ApolloShowHiddenRemembersChoices() ? @" (saved)" : @"");

    SEL refresh = @selector(refreshControlActivatedWithSender:);
    if ([feed respondsToSelector:refresh]) {
        ((void (*)(id, SEL, id))objc_msgSend)(feed, refresh, ApolloReadObjectIvar(feed, "refreshControl"));
    }
}

%ctor {
    %init;

    ApolloActionMenuSpec *spec = [ApolloActionMenuSpec new];
    spec.identifier = @"ShowHiddenPosts";
    spec.legacyDismissesSheet = YES;
    spec.matches = ^BOOL(id actionController, NSString *menuTitle) {
        (void)menuTitle;
        return ApolloShowHiddenMenuSubreddit(actionController) != nil;
    };
    spec.title = ^NSString *(id actionController, UITableViewCell *donor) {
        (void)donor;
        return ApolloShowHiddenListingEnabled(ApolloShowHiddenMenuSubreddit(actionController))
            ? @"Stop Showing Hidden Posts" : @"Show Hidden Posts";
    };
    spec.image = ^UIImage *(id actionController, UITableViewCell *donor) {
        (void)donor;
        NSString *symbol = ApolloShowHiddenListingEnabled(ApolloShowHiddenMenuSubreddit(actionController))
            ? @"eye.slash" : @"eye";
        return ApolloActionMenuSymbolIcon(symbol) ?: [UIImage systemImageNamed:symbol];
    };
    spec.perform = ^(id actionController) {
        ApolloShowHiddenMenuToggle(actionController);
    };
    ApolloActionMenuRegister(spec);
}
