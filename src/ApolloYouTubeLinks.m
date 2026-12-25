#import "ApolloYouTubeLinks.h"
#import "UserDefaultConstants.h"

ApolloYouTubeOpenMode ApolloYouTubeOpenModeFromStored(BOOL nativeSwitchOn, NSInteger storedPlayer) {
    if (nativeSwitchOn) return ApolloYouTubeOpenModeYouTubeApp;
    if (storedPlayer == ApolloYouTubeOpenModeInPost) return ApolloYouTubeOpenModeInPost;
    if (storedPlayer == ApolloYouTubeOpenModeOff) return ApolloYouTubeOpenModeOff;
    return ApolloYouTubeOpenModeClassic;
}

ApolloYouTubeOpenMode ApolloYouTubeCurrentOpenMode(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    return ApolloYouTubeOpenModeFromStored([defaults boolForKey:UDKeyOpenVideosInYouTubeApp],
                                           [defaults integerForKey:UDKeyYouTubePlayer]);
}

void ApolloYouTubeSetOpenMode(ApolloYouTubeOpenMode mode) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setBool:mode == ApolloYouTubeOpenModeYouTubeApp forKey:UDKeyOpenVideosInYouTubeApp];
    // Choosing the YouTube app keeps the stored player: Apollo's own switch
    // turned off again goes back to it.
    if (mode != ApolloYouTubeOpenModeYouTubeApp) [defaults setInteger:mode forKey:UDKeyYouTubePlayer];
}

static BOOL ApolloYouTubeHostIs(NSString *host, NSString *domain) {
    return [host isEqualToString:domain] || [host hasSuffix:[@"." stringByAppendingString:domain]];
}

static NSString *ApolloYouTubeQueryValue(NSURLComponents *components, NSString *name) {
    for (NSURLQueryItem *item in components.queryItems) {
        if ([item.name isEqualToString:name] && item.value.length > 0) return item.value;
    }
    return nil;
}

NSString *ApolloYouTubeVideoIDFromURL(NSURL *url) {
    if (![url isKindOfClass:NSURL.class]) return nil;
    NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    NSString *host = components.host.lowercaseString;
    if (host.length == 0) return nil;

    NSMutableArray<NSString *> *path = [NSMutableArray array];
    for (NSString *part in [components.path componentsSeparatedByString:@"/"]) {
        if (part.length > 0) [path addObject:part];
    }

    NSString *candidate = nil;
    if (ApolloYouTubeHostIs(host, @"youtu.be")) {
        candidate = path.firstObject;
    } else if (ApolloYouTubeHostIs(host, @"youtube.com") || ApolloYouTubeHostIs(host, @"youtube-nocookie.com")) {
        NSString *first = path.firstObject.lowercaseString;
        if ([first isEqualToString:@"watch"]) {
            candidate = ApolloYouTubeQueryValue(components, @"v");
        } else if (path.count >= 2 && [@[ @"shorts", @"live", @"embed", @"v" ] containsObject:first]) {
            candidate = path[1];
        }
    }
    if (candidate.length != 11) return nil;
    static NSCharacterSet *notInAnID;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        notInAnID = [NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"].invertedSet;
    });
    return [candidate rangeOfCharacterFromSet:notInAnID].location == NSNotFound ? candidate : nil;
}

NSInteger ApolloYouTubeStartSecondsFromURL(NSURL *url) {
    if (![url isKindOfClass:NSURL.class]) return 0;
    NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    NSString *value = ApolloYouTubeQueryValue(components, @"t") ?: ApolloYouTubeQueryValue(components, @"start")
        ?: ApolloYouTubeQueryValue(components, @"time_continue");
    if (value.length == 0 && [components.fragment hasPrefix:@"t="]) value = [components.fragment substringFromIndex:2];
    if (value.length == 0 || value.length > 16) return 0;

    NSInteger total = 0, number = 0;
    BOOL haveNumber = NO;
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if (c >= '0' && c <= '9') {
            number = number * 10 + (c - '0');
            haveNumber = YES;
            if (number > 1000000) return 0;
            continue;
        }
        NSInteger unit = (c == 'h' || c == 'H') ? 3600 : (c == 'm' || c == 'M') ? 60 : (c == 's' || c == 'S') ? 1 : 0;
        if (unit == 0 || !haveNumber) return 0;
        total += number * unit;
        number = 0;
        haveNumber = NO;
    }
    return total + (haveNumber ? number : 0); // a bare number, or a trailing one, is seconds
}

BOOL ApolloYouTubeErrorIsRefusal(NSInteger error) {
    return error == 100 || error == 101 || error == 150;
}

// The schemes are the ones Apollo itself uses for these browsers (FUN_100673ff0),
// except for Safari: Apollo opens plain https there, which iOS gives to the
// YouTube app.
NSURL *ApolloYouTubeURLForBrowser(NSURL *url, NSString *browserToken) {
    NSString *scheme = url.scheme.lowercaseString, *address = url.absoluteString;
    BOOL secure = [scheme isEqualToString:@"https"];
    if (!secure && ![scheme isEqualToString:@"http"]) return nil;
    NSString *rest = [address substringFromIndex:scheme.length + 3]; // after "://"
    NSString *encoded = [address stringByAddingPercentEncodingWithAllowedCharacters:
        [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"]];

    NSDictionary<NSString *, NSString *> *targets = @{
        @"external-safari": [(secure ? @"x-safari-https://" : @"x-safari-http://") stringByAppendingString:rest],
        @"chrome":          [(secure ? @"googlechromes://" : @"googlechrome://") stringByAppendingString:rest],
        @"edge":            [(secure ? @"microsoft-edge-https://" : @"microsoft-edge-http://") stringByAppendingString:rest],
        @"dolphin":         [@"dolphin://" stringByAppendingString:rest],
        @"duckduckgo":      [@"ddgQuickLink://" stringByAppendingString:rest],
        @"firefox":         [@"firefox://open-url?url=" stringByAppendingString:encoded],
        @"firefox-focus":   [@"firefox-focus://open-url?url=" stringByAppendingString:encoded],
        @"brave":           [@"brave://open-url?url=" stringByAppendingString:encoded],
        @"icab":            [@"x-icabmobile://x-callback-url/open?url=" stringByAppendingString:encoded],
    };
    NSString *target = browserToken ? targets[browserToken] : nil;
    return target ? [NSURL URLWithString:target] : nil;
}
