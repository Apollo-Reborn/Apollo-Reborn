#import "ApolloAnimeTitleAssist.h"

#import "ApolloAnimeDetection.h"
#import "ApolloClasses.h"
#import "ApolloCommon.h"

// The Swift bridge in ApolloFoundationModels.swift (see there for the codes).
@interface ApolloFoundationModels : NSObject
+ (instancetype)shared;
- (NSInteger)availabilityStatus;
- (void)cancelRequest:(NSString *)identifier;
- (void)summarize:(NSString *)text
       identifier:(NSString *)identifier
     instructions:(NSString *)instructions
maximumResponseTokens:(NSInteger)maximumResponseTokens
        onPartial:(void (^)(NSString *partial))onPartial
       onComplete:(void (^)(NSString *_Nullable text, NSError *_Nullable error))onComplete;
@end

// A name is a few words; a model that has not answered by now is not going to
// be worth the wait on a sheet the user is looking at.
static const NSTimeInterval kAnimeAssistTimeout = 8.0;
static const NSInteger kAnimeAssistMaximumTokens = 40;

// Worded against the real on-device model. Asked simply to "name the series"
// it answers from memory and swaps an unfamiliar name for a famous one; told
// to copy letter for letter it mostly copies, and ApolloAnimeNameWrittenInTitle
// throws out the times it does not. There is deliberately no example reply:
// the model repeats example text back.
static NSString *const kAnimeAssistInstructions =
    @"Find the name of the anime or manga series in a Reddit post title.\n"
    @"Rules:\n"
    @"- Reply with the series name only, nothing else.\n"
    @"- Copy the name letter for letter from the title. Never fix its spelling, never translate it, never swap it "
    @"for a name you know.\n"
    @"- Leave out words that are not part of the name: trailer, teaser, PV, official, anime, movie, season and "
    @"episode numbers, dates.\n"
    @"- If the title names no series, reply with the single word NONE.";

static ApolloFoundationModels *ApolloAnimeAssistBridge(void) {
    Class cls = ApolloClassApolloFoundationModels;
    return [cls respondsToSelector:@selector(shared)] ? [cls shared] : nil;
}

BOOL ApolloAnimeTitleAssistIsAvailable(void) {
    ApolloFoundationModels *bridge = ApolloAnimeAssistBridge();
    if (!bridge || ![bridge respondsToSelector:@selector(availabilityStatus)] ||
        ![bridge respondsToSelector:@selector(summarize:identifier:instructions:maximumResponseTokens:onPartial:onComplete:)]) {
        return NO;
    }
    // 1 ("not enabled") and 2 ("not ready") are worth the attempt: iOS 27
    // reports 1 to sideloaded apps on phones where the model answers. Only
    // hardware without it (3) and an iOS without the framework (4) are a no.
    NSInteger status = [bridge availabilityStatus];
    return status == 0 || status == 1 || status == 2;
}

void ApolloAnimeTitleAssistRead(NSString *postTitle, NSString *requestID, void (^completion)(NSString *_Nullable name)) {
    __block BOOL answered = NO;   // main queue only
    void (^finish)(NSString *, NSString *) = ^(NSString *name, NSString *why) {
        if (answered) return;
        answered = YES;
        ApolloLog(@"[AnimeTracker] on-device title reading: %@", why);
        if (completion) completion(name);
    };
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *title = [postTitle stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        ApolloFoundationModels *bridge = ApolloAnimeAssistBridge();
        if (title.length < 3 || requestID.length == 0 || !ApolloAnimeTitleAssistIsAvailable()) {
            finish(nil, @"not available here");
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kAnimeAssistTimeout * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (answered) return;
            [bridge cancelRequest:requestID];
            finish(nil, @"no answer in time");
        });
        CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
        [bridge summarize:title identifier:requestID instructions:kAnimeAssistInstructions
            maximumResponseTokens:kAnimeAssistMaximumTokens
                onPartial:^(__unused NSString *partial) {}
               onComplete:^(NSString *text, NSError *error) {
            NSString *name = error ? nil : ApolloAnimeNameWrittenInTitle(text, title);
            NSString *outcome = error ? [NSString stringWithFormat:@"failed (%ld)", (long)error.code]
                : name ? @"found a name in the title" : @"no name it could point to in the title";
            finish(name, [NSString stringWithFormat:@"%@ after %.1fs", outcome, CFAbsoluteTimeGetCurrent() - started]);
        }];
    });
}

void ApolloAnimeTitleAssistCancel(NSString *requestID) {
    if (requestID.length == 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [ApolloAnimeAssistBridge() cancelRequest:requestID];
    });
}
