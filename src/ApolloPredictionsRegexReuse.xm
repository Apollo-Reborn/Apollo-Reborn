// ApolloPredictionsRegexReuse.xm
//
// The feed froze for a moment on every page load, longer the further you had
// scrolled (#1701). A tap meant to stop the coasting feed could land in that
// freeze and be handled late.
//
// Apollo leaves Reddit Predictions posts out of a feed by matching each post's
// URL against the pattern below. PostsViewController rebuilds its whole list of
// rows on the main thread at least twice per page load (ListAdapter asks for it
// to diff, and again to count rows), and that rebuild (0x1005b9d78) creates a
// new NSRegularExpression for EVERY post already loaded. Compiling the pattern
// was most of the freeze: 106,575 compiles in one scroll through 1,000 posts.
//
// NSRegularExpression is immutable and documented as safe to use from several
// threads at once, so one compiled copy can serve every caller. Apollo uses the
// pattern in three places (both loops of the rebuild, and the link check at
// 0x1003a786c); each passes options 0 and only calls firstMatchInString:.
//
// Only this one pattern is reused. It was nine in ten of everything compiled in
// that scroll; the rest run about once per post. A cache for all patterns would
// also have to stay out of the way of the hooks that rewrite patterns
// (ApolloMedia, ApolloRedgifsSubdomainFix, ApolloSportsClips). None of those
// rewrites this one, so the order the hooks stack in doesn't matter.

#import <Foundation/Foundation.h>
#import <os/lock.h>

#import "ApolloCommon.h"

// Copied from the app binary (0x100a5c6e0). If an app update changes it, this
// hook stops matching and Apollo goes back to compiling its own.
static NSString *const kApolloPredictionsPattern =
    @"^(?:(?:https?://)?(?:www\\.)?(?:\\w+\\.)?reddit.com)?/r/([\\w-]+)/predictions/?(?:\\z|\\?)";

static os_unfair_lock sPredictionsRegexLock = OS_UNFAIR_LOCK_INIT;
static NSRegularExpression *sPredictionsRegex; // guarded by sPredictionsRegexLock

%hook NSRegularExpression

- (instancetype)initWithPattern:(NSString *)pattern
                        options:(NSRegularExpressionOptions)options
                          error:(NSError **)error {
    if (options != 0 || ![pattern isEqualToString:kApolloPredictionsPattern]) return %orig;

    os_unfair_lock_lock(&sPredictionsRegexLock);
    NSRegularExpression *shared = sPredictionsRegex;
    os_unfair_lock_unlock(&sPredictionsRegexLock);
    if (shared) return shared;

    // Compiled outside the lock, because %orig runs the other modules' hooks.
    // Two threads racing here each get a working regex and the first is kept.
    NSRegularExpression *compiled = %orig;
    if (!compiled) return nil;
    os_unfair_lock_lock(&sPredictionsRegexLock);
    BOOL kept = (sPredictionsRegex == nil);
    if (kept) sPredictionsRegex = compiled;
    os_unfair_lock_unlock(&sPredictionsRegexLock);
    if (kept) ApolloLog(@"[PredictionsRegex] compiled once, reusing it from here on");
    return compiled;
}

%end

%ctor {
    %init;
    ApolloLog(@"[PredictionsRegex] hook installed");
}
