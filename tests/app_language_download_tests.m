// Runs the language choice and the on-demand download as shipped
// (ApolloAppLanguage.m, ApolloAppLanguageDownload.m) against a made-up Google:
// every request is answered in this process. "resolve" prints the language Apollo
// starts in, for a phone set with -AppleLanguages. "device" prints the first language
// iOS gives the app, then the phone's own.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <os/log.h>

#import "localization/ApolloAppLanguage.h"
#import "localization/ApolloAppLanguageDownload.h"
#import "localization/ApolloUICatalog.h"

static NSString *ResourceDirectory(void) { return NSProcessInfo.processInfo.environment[@"APOLLO_TEST_RESOURCES"]; }

NSString *ApolloBundledResourcePath(NSString *name, NSString *extension) {
    return [[ResourceDirectory() stringByAppendingPathComponent:name] stringByAppendingPathExtension:extension];
}
void ApolloLogEmit(__unused os_log_type_t type, __unused NSString *format, ...) {}

static int sFailures = 0;
static void Check(BOOL condition, NSString *message) {
    if (condition) return;
    sFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

// The Application Support folder of the test, not the Mac's.
static NSString *sSupport;
NSArray<NSString *> *TestSearchPath(__unused NSSearchPathDirectory directory, __unused NSSearchPathDomainMask mask, __unused BOOL expand) {
    return @[ sSupport ];
}

typedef NSString *(^Responder)(NSArray<NSString *> *questions, NSUInteger request); // nil: no connection
static Responder sResponder;
static NSUInteger sRequests;

@interface FakeGoogle : NSURLProtocol
@end
@implementation FakeGoogle
+ (BOOL)canInitWithRequest:(__unused NSURLRequest *)request { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    NSMutableData *body = [NSMutableData data];
    NSInputStream *stream = self.request.HTTPBodyStream;
    [stream open];
    uint8_t bytes[4096];
    NSInteger read;
    while ((read = [stream read:bytes maxLength:sizeof(bytes)]) > 0) [body appendBytes:bytes length:(NSUInteger)read];
    NSURLComponents *form = [NSURLComponents new];
    form.percentEncodedQuery = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
    NSMutableArray<NSString *> *questions = [NSMutableArray array];
    for (NSURLQueryItem *item in form.queryItems) [questions addObject:item.value ?: @""];
    NSString *answer;
    @synchronized (FakeGoogle.class) { answer = sResponder(questions, sRequests++); }
    if (!answer) {
        [self.client URLProtocol:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet userInfo:nil]];
        return;
    }
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{}];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:[answer dataUsingEncoding:NSUTF8StringEncoding]];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end

static NSURLSessionConfiguration *(*sOriginalConfiguration)(id, SEL);
static NSURLSessionConfiguration *FakeConfiguration(id self, SEL _cmd) {
    NSURLSessionConfiguration *configuration = sOriginalConfiguration(self, _cmd);
    configuration.protocolClasses = @[ FakeGoogle.class ];
    return configuration;
}

static NSString *JSON(id object) {
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:object options:0 error:NULL] encoding:NSUTF8StringEncoding];
}

// "x " in front of every word of the question, the way a translation keeps {0} and the brackets.
static NSArray *Translated(NSArray<NSString *> *questions) {
    NSMutableArray *answers = [NSMutableArray array];
    for (NSString *question in questions) [answers addObject:[@"ž" stringByAppendingString:question]];
    return answers;
}

static NSError *Download(NSString *code) {
    __block BOOL done = NO;
    __block NSError *result = nil;
    __block double last = 0;
    sRequests = 0;
    ApolloAppLanguageDownload *download = [ApolloAppLanguageDownload startWithLanguage:code progress:^(double fraction) {
        Check(fraction >= last && fraction <= 1, @"progress only goes up");
        last = fraction;
    } completion:^(NSError *error) { result = error; done = YES; }];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:20];
    while (!done && end.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Check(done, @"the download ended");
    (void)download;
    return result;
}

static NSDictionary *Saved(NSString *code, NSString *extension) {
    NSString *path = [[ApolloAppLanguageDownloadedPath(code) stringByDeletingPathExtension] stringByAppendingPathExtension:extension];
    NSData *data = [NSData dataWithContentsOfFile:path];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
}

static void TestDownload(void) {
    NSArray<NSString *> *english = ApolloAppLanguageEnglishStrings();
    NSMutableSet<NSString *> *asked = [NSMutableSet set];
    // Every third answer comes as [text, language], as it does for some languages.
    sResponder = ^NSString *(NSArray<NSString *> *questions, NSUInteger request) {
        [asked addObjectsFromArray:questions];
        NSMutableArray *answers = [Translated(questions) mutableCopy];
        if (request % 3 == 0) for (NSUInteger i = 0; i < answers.count; i++) answers[i] = @[ answers[i], @"en" ];
        return JSON(answers);
    };
    Check(Download(@"sk") == nil, @"a whole download succeeds");
    NSDictionary *saved = Saved(@"sk", @"json");
    Check(saved.count * 10 > english.count * 9, [NSString stringWithFormat:@"nearly everything was usable: %lu of %lu", (unsigned long)saved.count, (unsigned long)english.count]);
    Check([asked containsObject:@"Post (a forum entry)"], @"a lone word is asked with its meaning");
    Check([saved[@"Post"] isEqualToString:@"ŽPost"], [NSString stringWithFormat:@"and the meaning is cut off again: %@", saved[@"Post"]]);
    for (NSString *question in asked) {
        if ([question containsString:@"Apollo"] || [question containsString:@"Face ID"]) Check(NO, [@"a name was sent: " stringByAppendingString:question]);
    }
    __block NSUInteger named = 0;
    [saved enumerateKeysAndObjectsUsingBlock:^(NSString *key, id text, __unused BOOL *stop) {
        if (![text isKindOfClass:NSString.class] || ![key containsString:@"Apollo"]) return;
        named++;
        if ([text rangeOfString:@"Apollo"].location == NSNotFound || [text containsString:@"{9"]) Check(NO, [@"a name didn't come back: " stringByAppendingString:text]);
    }];
    Check(named > 10, @"texts with a name in them were translated");
    Check(Saved(@"sk", @"partial") == nil, @"nothing half done is left");

    // Everything is there: nothing is asked.
    sResponder = ^NSString *(__unused NSArray<NSString *> *questions, __unused NSUInteger request) { return nil; };
    Check(Download(@"sk") == nil && sRequests == 0, @"a finished language asks for nothing");
}

static void TestTrouble(void) {
    // The connection drops after ten batches: what came is kept, and the next try asks for the rest.
    sResponder = ^NSString *(NSArray<NSString *> *questions, NSUInteger request) { return request < 10 ? JSON(Translated(questions)) : nil; };
    Check(Download(@"hr") != nil, @"no connection is an error");
    NSUInteger kept = Saved(@"hr", @"partial").count;
    Check(kept > 0 && !Saved(@"hr", @"json"), @"what came before it is kept, and the language isn't ready");
    sResponder = ^NSString *(NSArray<NSString *> *questions, NSUInteger request) {
        if (request == 1) return JSON(@[ @"too", @"few" ]);                       // not an answer to this batch
        if (request == 2) return @"<html>Sorry</html>";
        NSMutableArray *answers = [Translated(questions) mutableCopy];
        if (request == 3) for (NSUInteger i = 0; i < answers.count; i++) answers[i] = @""; // hollow
        return JSON(answers);
    };
    Check(Download(@"hr") == nil, @"bad answers are asked again");
    Check(Saved(@"hr", @"json").count > kept && !Saved(@"hr", @"partial"), @"and the language is whole");

    // Broken placeholders are never shown, and not asked for again.
    NSString *key = @"Remove {0}";
    __block NSUInteger times = 0;
    sResponder = ^NSString *(NSArray<NSString *> *questions, __unused NSUInteger request) {
        NSMutableArray *answers = [Translated(questions) mutableCopy];
        for (NSUInteger i = 0; i < questions.count; i++) {
            if (![questions[i] containsString:@"{0}"]) continue;
            answers[i] = @"ž {1}";
            times++;
        }
        return JSON(answers);
    };
    Check(Download(@"lt") == nil && times > 0, @"a download with unusable answers still ends");
    NSDictionary *saved = Saved(@"lt", @"json");
    Check(!saved[key], @"an unusable answer isn't kept");
    Check(Download(@"lt") == nil && sRequests == 0, @"nor asked for again");
}

static void TestCancel(void) {
    __block BOOL called = NO;
    __block NSUInteger batches = 0;
    sRequests = 0;
    sResponder = ^NSString *(NSArray<NSString *> *questions, __unused NSUInteger request) { return JSON(Translated(questions)); };
    __block ApolloAppLanguageDownload *download = nil;
    download = [ApolloAppLanguageDownload startWithLanguage:@"et" progress:^(__unused double fraction) {
        if (++batches == 3) [download cancel];
    } completion:^(__unused NSError *error) { called = YES; }];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:1];
    while (end.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Check(!called && batches == 3, @"a cancelled download stops");
    Check(Saved(@"et", @"partial").count > 0, @"and keeps what it has");
}

static void TestAfterRestart(void) {
    NSString *device = ApolloAppLanguageMatchingDevice();
    ApolloAppLanguageSetChoice(@"sk");
    Check([ApolloAppLanguageAfterRestart() isEqualToString:@"sk"], @"a downloaded language can be used");
    ApolloAppLanguageSetChoice(@"fi");
    Check([ApolloAppLanguageAfterRestart() isEqualToString:device], @"one that isn't here (a restored backup) follows the phone");
    ApolloAppLanguageSetChoice(@"ja");
    Check([ApolloAppLanguageAfterRestart() isEqualToString:@"ja"], @"an included one always works");
    ApolloAppLanguageSetChoice(nil);
    Check([ApolloAppLanguageAfterRestart() isEqualToString:device], @"no choice follows the phone");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 1 && strcmp(argv[1], "resolve") == 0) {
            printf("%s\n", ApolloAppLanguageMatchingDevice().UTF8String);
            return 0;
        }
        if (argc > 1 && strcmp(argv[1], "device") == 0) {
            printf("%s %s\n", NSLocale.preferredLanguages.firstObject.UTF8String, ApolloAppLanguageDeviceLanguages().firstObject.UTF8String);
            return 0;
        }
        sSupport = NSProcessInfo.processInfo.environment[@"APOLLO_TEST_SUPPORT"];
        Method configuration = class_getClassMethod(NSURLSessionConfiguration.class, @selector(ephemeralSessionConfiguration));
        sOriginalConfiguration = (void *)method_getImplementation(configuration);
        method_setImplementation(configuration, (IMP)FakeConfiguration);
        TestDownload();
        TestTrouble();
        TestCancel();
        TestAfterRestart();
    }
    if (sFailures) { fprintf(stderr, "%d failed\n", sFailures); return 1; }
    printf("app language download tests passed\n");
    return 0;
}
