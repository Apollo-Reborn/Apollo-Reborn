#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Makes the catalog of a language this build doesn't include: Apollo's own
// English text (never anything the reader sees or types) goes to Google once,
// and the result is kept on this device. Interrupted, it continues where it was.
@interface ApolloAppLanguageDownload : NSObject

// Blocks run on the main queue. completion gets nil when the language is ready to use.
+ (instancetype)startWithLanguage:(NSString *)code
                         progress:(nullable void (^)(double fraction))progress
                       completion:(void (^)(NSError *_Nullable error))completion;
- (void)cancel;

// Translates text an update added to a language made here. Called once per launch.
+ (void)completeCurrentLanguageIfNeeded;

@end

NS_ASSUME_NONNULL_END
