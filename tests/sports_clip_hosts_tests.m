// Host-side tests for the "Sports Clip Links Play Inline" host list and the
// clip probe (src/ApolloSportsClipResolver.m). Run with
// tests/run_sports_clip_hosts_tests.sh, which also starts the local server the
// probe cases talk to.
//
// The resolver's recipes are file-static, so the source is included directly.
#include "../src/ApolloSportsClipResolver.m"

void ApolloLogEmit(os_log_type_t type, NSString *format, ...) { (void)type; (void)format; }

static int sFailures = 0;

static void Check(BOOL condition, NSString *message) {
    if (!condition) {
        sFailures++;
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
    }
}

// Group 1 of the widened recognizer for `url`, or nil when it doesn't match.
static NSString *RecognizedID(NSString *url) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:kSCWidenedStreamablePattern
                                                                        options:0
                                                                          error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:url options:0 range:NSMakeRange(0, url.length)];
    if (!m || [m rangeAtIndex:1].location == NSNotFound) return nil;
    return [url substringWithRange:[m rangeAtIndex:1]];
}

static void CheckRecognized(NSString *url, NSString *expectedID) {
    NSString *got = RecognizedID(url);
    Check([got isEqualToString:expectedID],
          [NSString stringWithFormat:@"recognizer: %@ -> %@ (want %@)", url, got, expectedID]);
    NSString *derived = nil;
    SCHostKind kind = SCKindAndIDForURL([NSURL URLWithString:url], &derived);
    BOOL streamable = [url rangeOfString:@"streamable.com"].location != NSNotFound;
    if (streamable) {
        Check(kind == SCHostNone, [NSString stringWithFormat:@"%@ stays on the native Streamable path", url]);
    } else {
        Check(kind != SCHostNone && [derived isEqualToString:expectedID],
              [NSString stringWithFormat:@"page-URL id: %@ -> %@ (want %@)", url, derived, expectedID]);
    }
}

static void CheckNotRecognized(NSString *url) {
    Check(RecognizedID(url) == nil, [NSString stringWithFormat:@"recognizer must not match %@", url]);
    Check(!ApolloSportsClipsIsSportsHostURL([NSURL URLWithString:url]),
          [NSString stringWithFormat:@"not a sports host: %@", url]);
}

static BOOL ProbeSync(NSURL *url, NSTimeInterval *elapsed) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block BOOL result = NO;
    NSDate *start = [NSDate date];
    SCProbeVideoURL(url, ^(BOOL ok) {
        result = ok;
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
    if (elapsed) *elapsed = -[start timeIntervalSinceNow];
    return result;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:UDKeySportsClipsInlineVideo];

        // The widened recognizer replaces both Streamable patterns Apollo can hand us.
        Check([ApolloSportsClipsWidenPatternIfNeeded(kSCStreamablePatternOriginal) isEqualToString:kSCWidenedStreamablePattern],
              @"widens Apollo's own Streamable pattern");
        Check([ApolloSportsClipsWidenPatternIfNeeded(kSCStreamablePatternWithQuery) isEqualToString:kSCWidenedStreamablePattern],
              @"widens the query-string Streamable pattern");
        Check([ApolloSportsClipsWidenPatternIfNeeded(@"^foo$") isEqualToString:@"^foo$"],
              @"leaves other patterns alone");

        // Link shapes seen on live sports subs 2026-12-22, plus the older aliases.
        CheckRecognized(@"https://streama.in/yR5irLLMtaG8I3M/watch", @"yR5irLLMtaG8I3M");
        CheckRecognized(@"https://streama.in/yR5irLLMtaG8I3M", @"yR5irLLMtaG8I3M");
        CheckRecognized(@"https://streamain.com/en/GXPBgKqjtReyEI8/watch", @"GXPBgKqjtReyEI8");
        CheckRecognized(@"https://streamin.link/v/c814e164", @"c814e164");
        CheckRecognized(@"https://streamin.me/v/c814e164", @"c814e164");
        CheckRecognized(@"https://streamff.pro/v/0e374f88", @"0e374f88");
        CheckRecognized(@"https://streamff.link/v/2ca7a36d", @"2ca7a36d");
        CheckRecognized(@"https://streamff.top/v/70ee9f7c", @"70ee9f7c");
        CheckRecognized(@"https://streamff.top/c/70ee9f7c", @"70ee9f7c");
        CheckRecognized(@"https://dubz.link/c/AbC123", @"AbC123");
        CheckRecognized(@"https://dubz.co/v/AbC123", @"AbC123");
        CheckRecognized(@"https://dropr.co/v/xyz789", @"xyz789");
        CheckRecognized(@"https://bdata-producedclips.mlb.com/1b2c3d4e-0000-4a4a-9b9b-0123456789ab.mp4",
                        @"1b2c3d4e-0000-4a4a-9b9b-0123456789ab");
        CheckRecognized(@"https://streamable.com/miudoq", @"miudoq");

        // bangr.im is gone (410 since 2026-07): an ordinary link again.
        CheckNotRecognized(@"https://bangr.im/v/abc123");
        Check(RecognizedID(@"https://streamff.top/70ee9f7c") == nil, @"streamff needs its /v/ or /c/ segment");
        CheckNotRecognized(@"https://bdata-producedclips.mlb.com/abc.m3u8");
        CheckNotRecognized(@"https://www.bbc.co.uk/sport/football/articles/cmx2240r5p43o");

        // Probe cases against the runner's local server (base URL in argv[1]).
        if (argc > 1) {
            NSString *base = [NSString stringWithUTF8String:argv[1]];
            NSURL *(^at)(NSString *) = ^NSURL *(NSString *path) {
                return [NSURL URLWithString:[base stringByAppendingString:path]];
            };
            NSTimeInterval t = 0;
            // streamain's presigned link: 403 to HEAD, 206 to a ranged GET.
            Check(ProbeSync(at(@"/signed.mp4"), &t), @"a GET-only (presigned) clip passes the probe");
            // squeelab-style CDN: ignores Range and sends a big, slow body.
            // The probe must settle on the headers instead of reading it.
            Check(ProbeSync(at(@"/norange.mp4"), &t), @"a Range-ignoring CDN passes the probe");
            Check(t < 3.0, [NSString stringWithFormat:@"the probe stops at the headers (took %.1fs)", t]);
            Check(!ProbeSync(at(@"/missing.mp4"), NULL), @"a 404 clip fails the probe");
            Check(!ProbeSync(at(@"/forbidden.mp4"), NULL), @"a 403 clip fails the probe");
        } else {
            fprintf(stderr, "note: no server URL given, probe cases skipped\n");
        }

        if (sFailures) {
            fprintf(stderr, "sports_clip_hosts_tests: %d failure(s)\n", sFailures);
            return 1;
        }
        printf("sports_clip_hosts_tests passed\n");
    }
    return 0;
}
