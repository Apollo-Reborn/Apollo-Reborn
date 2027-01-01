// Which YouTube links play in a post, where they start, and how the setting is
// stored (src/ApolloYouTubeLinks.m). Run by run_youtube_links_tests.sh.
#import "ApolloYouTubeLinks.h"
#import "UserDefaultConstants.h"

static int sFailures = 0;

static void Check(BOOL ok, NSString *what) {
    if (ok) return;
    sFailures++;
    fprintf(stderr, "FAIL: %s\n", what.UTF8String);
}

static void CheckID(NSString *link, NSString *expected) {
    NSString *got = ApolloYouTubeVideoIDFromURL([NSURL URLWithString:link]);
    Check(got == expected || [got isEqualToString:expected], [NSString stringWithFormat:@"%@ -> %@, expected %@", link, got, expected]);
}

static void CheckStart(NSString *query, NSInteger expected) {
    NSString *link = [@"https://youtu.be/aqz-KE-bpKQ" stringByAppendingString:query];
    NSInteger got = ApolloYouTubeStartSecondsFromURL([NSURL URLWithString:link]);
    Check(got == expected, [NSString stringWithFormat:@"%@ -> %ld, expected %ld", link, (long)got, (long)expected]);
}

int main(void) {
    @autoreleasepool {
        NSString *video = @"aqz-KE-bpKQ";
        CheckID(@"https://www.youtube.com/watch?v=aqz-KE-bpKQ", video);
        CheckID(@"https://m.youtube.com/watch?feature=share&v=aqz-KE-bpKQ&t=9", video);
        CheckID(@"http://youtube.com/watch?v=aqz-KE-bpKQ#t=30", video);
        CheckID(@"https://music.youtube.com/watch?v=aqz-KE-bpKQ", video);
        CheckID(@"https://youtu.be/aqz-KE-bpKQ?si=abc", video);
        CheckID(@"https://www.youtube.com/shorts/aqz-KE-bpKQ", video);
        CheckID(@"https://www.youtube.com/live/aqz-KE-bpKQ?feature=share", video);
        CheckID(@"https://www.youtube.com/embed/aqz-KE-bpKQ", video);
        CheckID(@"https://www.youtube-nocookie.com/embed/aqz-KE-bpKQ", video);
        CheckID(@"https://www.youtube.com/v/aqz-KE-bpKQ", video);
        // Not a video.
        CheckID(@"https://www.youtube.com/@blender", nil);
        CheckID(@"https://www.youtube.com/channel/UCSMOQeBJ2RAnuFungnQOxLg", nil);
        CheckID(@"https://www.youtube.com/playlist?list=PLabc", nil);
        CheckID(@"https://www.youtube.com/clip/UgkxAbc", nil);
        CheckID(@"https://www.youtube.com/watch", nil);
        CheckID(@"https://www.youtube.com/", nil);
        CheckID(@"https://youtu.be/", nil);
        // Another site, or an id that could break out of the page's script.
        CheckID(@"https://notyoutube.com/watch?v=aqz-KE-bpKQ", nil);
        CheckID(@"https://youtube.com.example.org/watch?v=aqz-KE-bpKQ", nil);
        CheckID(@"https://www.youtube.com/watch?v=aqz-KE-bpK%27", nil);
        CheckID(@"https://www.youtube.com/watch?v=aqz-KE-bpKQ1", nil);
        CheckID(@"mailto:someone@youtube.com", nil);
        Check(ApolloYouTubeVideoIDFromURL(nil) == nil, @"nil URL");

        CheckStart(@"", 0);
        CheckStart(@"?t=90", 90);
        CheckStart(@"?t=90s", 90);
        CheckStart(@"?t=1h2m3s", 3723);
        CheckStart(@"?t=2m", 120);
        CheckStart(@"?si=x&start=15", 15);
        CheckStart(@"#t=30", 30);
        CheckStart(@"?t=", 0);
        CheckStart(@"?t=abc", 0);
        CheckStart(@"?t=s", 0);
        CheckStart(@"?t=-5", 0);
        CheckStart(@"?t=99999999999999999", 0);

        // Apollo's own switch wins, so an existing setting keeps its meaning.
        Check(ApolloYouTubeOpenModeFromStored(NO, 0) == ApolloYouTubeOpenModeClassic, @"nothing stored is the classic player");
        Check(ApolloYouTubeOpenModeFromStored(YES, 0) == ApolloYouTubeOpenModeYouTubeApp, @"switch on is the YouTube app");
        Check(ApolloYouTubeOpenModeFromStored(YES, ApolloYouTubeOpenModeInPost) == ApolloYouTubeOpenModeYouTubeApp, @"the switch wins over a stored player");
        Check(ApolloYouTubeOpenModeFromStored(NO, ApolloYouTubeOpenModeInPost) == ApolloYouTubeOpenModeInPost, @"stored in-post player");
        Check(ApolloYouTubeOpenModeFromStored(NO, ApolloYouTubeOpenModeOff) == ApolloYouTubeOpenModeOff, @"stored off");
        Check(ApolloYouTubeOpenModeFromStored(NO, 77) == ApolloYouTubeOpenModeClassic, @"an unknown value is the classic player");

        // Only a refusal goes to YouTube; anything else may still play in the classic player.
        for (NSNumber *code in @[ @100, @101, @150 ]) {
            Check(ApolloYouTubeErrorIsRefusal(code.integerValue), [NSString stringWithFormat:@"error %@ is a refusal", code]);
        }
        for (NSNumber *code in @[ @(-1), @0, @2, @5, @153 ]) { // script not loaded, none, bad id, player trouble, no address
            Check(!ApolloYouTubeErrorIsRefusal(code.integerValue), [NSString stringWithFormat:@"error %@ is no refusal", code]);
        }

        // Off keeps the link in the chosen browser.
        NSURL *watchURL = [NSURL URLWithString:@"https://www.youtube.com/watch?v=aqz-KE-bpKQ&t=9"];
        NSDictionary *browsers = @{
            @"external-safari": @"x-safari-https://www.youtube.com/watch?v=aqz-KE-bpKQ&t=9",
            @"chrome": @"googlechromes://www.youtube.com/watch?v=aqz-KE-bpKQ&t=9",
            @"edge": @"microsoft-edge-https://www.youtube.com/watch?v=aqz-KE-bpKQ&t=9",
            @"dolphin": @"dolphin://www.youtube.com/watch?v=aqz-KE-bpKQ&t=9",
            @"duckduckgo": @"ddgQuickLink://www.youtube.com/watch?v=aqz-KE-bpKQ&t=9",
            @"firefox": @"firefox://open-url?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3Daqz-KE-bpKQ%26t%3D9",
            @"firefox-focus": @"firefox-focus://open-url?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3Daqz-KE-bpKQ%26t%3D9",
            @"brave": @"brave://open-url?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3Daqz-KE-bpKQ%26t%3D9",
            @"icab": @"x-icabmobile://x-callback-url/open?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3Daqz-KE-bpKQ%26t%3D9",
        };
        for (NSString *token in browsers) {
            NSString *made = ApolloYouTubeURLForBrowser(watchURL, token).absoluteString;
            Check([made isEqualToString:browsers[token]], [NSString stringWithFormat:@"%@: %@", token, made]);
        }
        NSString *plain = ApolloYouTubeURLForBrowser([NSURL URLWithString:@"http://youtu.be/aqz-KE-bpKQ"], @"chrome").absoluteString;
        Check([plain isEqualToString:@"googlechrome://youtu.be/aqz-KE-bpKQ"], @"plain http");
        Check(ApolloYouTubeURLForBrowser(watchURL, @"in-app-safari") == nil, @"in-app Safari has no address of its own");
        Check(ApolloYouTubeURLForBrowser(watchURL, @"something-new") == nil, @"unknown browser");
        Check(ApolloYouTubeURLForBrowser([NSURL URLWithString:@"ftp://a.b/c"], @"chrome") == nil, @"not a web link");

        // Every choice reads back, through the switch and the player key.
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        for (NSNumber *mode in @[ @(ApolloYouTubeOpenModeOff), @(ApolloYouTubeOpenModeYouTubeApp), @(ApolloYouTubeOpenModeClassic), @(ApolloYouTubeOpenModeInPost) ]) {
            ApolloYouTubeSetOpenMode((ApolloYouTubeOpenMode)mode.integerValue);
            Check(ApolloYouTubeCurrentOpenMode() == mode.integerValue, [NSString stringWithFormat:@"mode %@ reads back", mode]);
        }
        ApolloYouTubeSetOpenMode(ApolloYouTubeOpenModeYouTubeApp);
        [defaults setBool:NO forKey:UDKeyOpenVideosInYouTubeApp]; // the switch turned off elsewhere
        Check(ApolloYouTubeCurrentOpenMode() == ApolloYouTubeOpenModeInPost, @"the earlier player comes back");
        [defaults removeObjectForKey:UDKeyOpenVideosInYouTubeApp];
        [defaults removeObjectForKey:UDKeyYouTubePlayer];
    }
    if (sFailures == 0) printf("youtube_links_tests: all passed\n");
    return sFailures == 0 ? 0 : 1;
}
