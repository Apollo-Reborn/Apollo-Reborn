// Issue #1989: on Liquid Glass builds, a blurred preview of a half-downloaded image
// whose bitmap couldn't be allocated took the app down from a background operation.
// Runs the production -l_postProcessImage:withProgress: hook body with the original
// swapped for one that returns an image, returns nil, or raises like UIKit does.
#import <Foundation/Foundation.h>

typedef NSObject UIImage;

static int sLogLines = 0;
#define ApolloLog(...) do { sLogLines++; (void)[NSString stringWithFormat:__VA_ARGS__]; } while (0)
static BOOL ApolloDisplayGuardShouldLog(NSString *key) {
    static NSMutableSet<NSString *> *logged;
    if (!logged) logged = [NSMutableSet set];
    if ([logged containsObject:key]) return NO;
    [logged addObject:key];
    return YES;
}

static id (^sOriginal)(UIImage *, float);

@interface PreviewHook : NSObject
@end
@implementation PreviewHook
// PRODUCTION_PREVIEW_HOOK
@end

static int failures = 0;
static void Check(BOOL passed, NSString *what) {
    printf("%s: %s\n", passed ? "PASS" : "FAIL", what.UTF8String);
    if (!passed) failures++;
}

int main(void) {
    @autoreleasepool {
        PreviewHook *hook = [PreviewHook new];
        NSObject *partial = [NSObject new], *blurred = [NSObject new];

        __block BOOL sameArguments = NO;
        sOriginal = ^id(UIImage *image, float progress) { sameArguments = image == partial && progress == 0.35f; return blurred; };
        Check([hook l_postProcessImage:partial withProgress:0.35f] == blurred && sameArguments, @"a preview that draws is passed on unchanged");

        sOriginal = ^id(UIImage *image, float progress) { (void)image; (void)progress; return nil; };
        Check([hook l_postProcessImage:partial withProgress:0.35f] == nil && sLogLines == 0, @"no preview stays no preview, and isn't logged");

        sOriginal = ^id(UIImage *image, float progress) {
            (void)image; (void)progress;
            [NSException raise:NSInternalInconsistencyException format:@"UIGraphicsBeginImageContext() failed to allocate CGBitampContext"];
            return blurred;
        };
        NSLock *lock = [NSLock new];
        for (int i = 0; i < 2; i++) {
            BOOL escaped = NO;
            id result = blurred;
            // PINRemoteImage holds the image's lock around the call, without a @finally.
            @try {
                [lock lock];
                result = [hook l_postProcessImage:partial withProgress:0.35f];
                [lock unlock];
            } @catch (NSException *exception) { escaped = YES; }
            BOOL unlocked = [lock tryLock];
            if (unlocked) [lock unlock];
            Check(!escaped && result == nil && unlocked, i ? @"and so is the next one" : @"a preview that can't be drawn is skipped and leaves the image unlocked");
        }
        Check(sLogLines == 1, @"repeated failures are logged once");
    }
    if (failures) printf("%d progressive preview guard test(s) failed\n", failures);
    else printf("all progressive preview guard tests passed\n");
    return failures ? 1 : 0;
}
