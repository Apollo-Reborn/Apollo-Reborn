#import "ApolloRedditTracking.h"

#import "ApolloCommon.h"
#import "ApolloScrapeWebView.h"
#import "ApolloState.h"
#import "ApolloWebSessionStore.h"
#import "UserDefaultConstants.h"

NSString *const ApolloRedditTrackingOptOutDeviceID = @"DO_NOT_TRACK_THIS_DEVICE";

static NSString *const kInstalledClientGrant = @"https://oauth.reddit.com/grants/installed_client";

id ApolloRedditTrackingTokenParameters(id parameters) {
    if (sSendRedditDeviceID) return parameters;
    if (![parameters isKindOfClass:[NSDictionary class]]) return parameters;
    NSDictionary *sent = parameters;
    id grant = sent[@"grant_type"];
    if (![grant isKindOfClass:[NSString class]] || ![grant isEqualToString:kInstalledClientGrant]) return parameters;

    NSMutableDictionary *withheld = [sent mutableCopy];
    withheld[@"device_id"] = ApolloRedditTrackingOptOutDeviceID;
    ApolloLog(@"[RedditTracking] Logged-out token request: sending Reddit's opt-out device ID instead of this phone's");
    return [withheld copy];
}

BOOL ApolloRedditTrackingHostIsReddit(NSString *host) {
    NSString *lower = host.lowercaseString;
    if ([lower hasPrefix:@"."]) lower = [lower substringFromIndex:1];
    return [lower isEqualToString:@"reddit.com"] || [lower hasSuffix:@".reddit.com"];
}

// One log line per kind of request (host + first path component), so a
// verification run shows which requests used the app-wide jar without a line
// for every call. Requests resume on whatever queue their session works on,
// hence the lock. The set only ever holds a handful of short strings.
static void ApolloRedditTrackingLogWithheldOnce(NSURL *url) {
    static NSMutableSet<NSString *> *logged;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ logged = [NSMutableSet set]; });
    NSArray<NSString *> *components = url.pathComponents;
    NSString *kind = [NSString stringWithFormat:@"%@/%@", url.host.lowercaseString ?: @"",
                      components.count > 1 ? components[1] : @""];
    @synchronized (logged) {
        if (logged.count >= 64 || [logged containsObject:kind]) return;
        [logged addObject:kind];
    }
    ApolloLog(@"[RedditTracking] Keeping the app-wide Reddit cookies off %@ requests (they carry an account's token)", kind);
}

// The rule itself: a Reddit request that names who is asking and would still
// use the app-wide jar.
static BOOL ApolloRedditTrackingRuleApplies(NSURLRequest *request) {
    if (sKeepRedditCookies || !request.HTTPShouldHandleCookies) return NO;
    if (!ApolloRedditTrackingHostIsReddit(request.URL.host)) return NO;
    return [request valueForHTTPHeaderField:@"Authorization"].length > 0;
}

NSURLRequest *ApolloRedditTrackingRequestWithoutSharedCookies(NSURLRequest *request) {
    if (!ApolloRedditTrackingRuleApplies(request)) return nil;
    NSMutableURLRequest *cookieFree = [request mutableCopy];
    ApolloRedditTrackingWithholdSharedCookies(cookieFree);
    return cookieFree;
}

BOOL ApolloRedditTrackingWithholdSharedCookies(NSMutableURLRequest *request) {
    if (!ApolloRedditTrackingRuleApplies(request)) return NO;
    request.HTTPShouldHandleCookies = NO;
    ApolloRedditTrackingLogWithheldOnce(request.URL);
    return YES;
}

void ApolloRedditTrackingForgetStoredCookies(void) {
    if (sKeepRedditCookies) return;
    // An account with a web sign-in keeps its live Reddit login in the default
    // WKWebView store (the silent session refresh and the one-tap Chat/Modmail
    // sign-in read it back). In the simulator that store has its own cookie
    // file, but nothing here can prove it does on every iOS version, so with a
    // web sign-in on this install the jar is left alone. The request rule in
    // ApolloRedditTrackingRequestWithoutSharedCookies needs no cleanup to work.
    // UDKeyWebJSONEnabled covers an install whose web sign-in predates the
    // per-account indexes that ApolloWebSessionAnyStored reads.
    if (ApolloWebSessionAnyStored()
        || [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyWebJSONEnabled]) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSHTTPCookieStorage *storage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
        NSUInteger removed = 0;
        for (NSHTTPCookie *cookie in storage.cookies) {
            if (!ApolloRedditTrackingHostIsReddit(cookie.domain)) continue;
            [storage deleteCookie:cookie];
            removed += 1;
        }
        if (removed > 0) {
            ApolloLog(@"[RedditTracking] Removed %lu Reddit cookies from the app-wide cookie jar", (unsigned long)removed);
        }
    });
}

void ApolloRedditTrackingChooseSafariUserAgent(BOOL safari) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    sUserAgent = safari ? [ApolloScrapeSafariUserAgent() copy] : @"";
    [defaults setObject:sUserAgent forKey:UDKeyUserAgent];
    if (safari) {
        [defaults setObject:sUserAgent forKey:UDKeyUserAgentSafariPreset];
    } else {
        [defaults removeObjectForKey:UDKeyUserAgentSafariPreset];
    }
    ApolloLog(@"[RedditTracking] User agent set to %@", safari ? @"Safari for this device" : @"the default");
}

void ApolloRedditTrackingRefreshSafariUserAgent(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *written = [defaults stringForKey:UDKeyUserAgentSafariPreset];
    if (written.length == 0) return;
    if (![written isEqual:sUserAgent]) {
        // The field holds something else now (typed over, cleared, or a
        // restored backup's): that is the user's, so the choice is over.
        [defaults removeObjectForKey:UDKeyUserAgentSafariPreset];
        ApolloLog(@"[RedditTracking] The user agent was changed after Safari was picked; leaving it as it is");
        return;
    }
    NSString *current = ApolloScrapeSafariUserAgent();
    if ([current isEqualToString:written]) return;
    sUserAgent = [current copy];
    [defaults setObject:sUserAgent forKey:UDKeyUserAgent];
    [defaults setObject:sUserAgent forKey:UDKeyUserAgentSafariPreset];
    ApolloLog(@"[RedditTracking] Safari user agent rewritten for this iOS version");
}
