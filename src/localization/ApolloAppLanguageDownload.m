#import "localization/ApolloAppLanguageDownload.h"

#import "ApolloCommon.h"
#import "localization/ApolloAppLanguage.h"
#import "localization/ApolloUICatalog.h"

static const NSUInteger kBatchCharacters = 1800; // of English per request
static const NSUInteger kBatchStrings = 40;
static const NSUInteger kParallelRequests = 4;
static NSString *const kMissingKey = @"\uFFFFmissing"; // strings Google couldn't translate, so they aren't asked for again

// A word on its own is a coin toss ("Post" comes back as mail in Vietnamese), so
// these are asked with their meaning in brackets, which is cut off again.
static NSDictionary<NSString *, NSString *> *ApolloMeanings(void) {
    static NSDictionary<NSString *, NSString *> *meanings;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        meanings = @{
            @"Post": @"a forum entry", @"Posts": @"messages in a forum", @"post": @"a forum entry", @"posts": @"messages in a forum",
            @"Submit": @"button", @"Reply": @"button", @"Share": @"button", @"Save": @"button", @"Clear": @"button", @"Close": @"button",
            @"Open": @"button", @"Back": @"button", @"Done": @"button", @"Block": @"a user", @"Mute": @"sound", @"Unmute": @"sound",
            @"Home": @"start page", @"Hot": @"popular now", @"Top": @"best", @"Best": @"sort order", @"New": @"newest first", @"Old": @"oldest first",
            @"Rising": @"becoming popular", @"Controversial": @"sort order", @"Saved": @"list", @"Hidden": @"list", @"Upvoted": @"list", @"Downvoted": @"list",
            @"All": @"everything", @"Popular": @"list", @"Feed": @"of posts", @"Feeds": @"of posts", @"Thread": @"discussion", @"Threads": @"discussions",
            @"Off": @"setting", @"On": @"setting", @"Default": @"setting", @"Always": @"setting", @"Never": @"setting", @"Light": @"not dark", @"Dark": @"not light",
            @"Compact": @"layout", @"Large": @"size", @"Small": @"size", @"Medium": @"size", @"Left": @"side", @"Right": @"side", @"Center": @"position",
            @"Award": @"prize", @"Awards": @"prizes", @"Mod": @"moderator", @"Mods": @"moderators", @"Flair": @"label", @"Flairs": @"labels",
            @"Lock": @"make read-only", @"Pin": @"to the top", @"Sort": @"order", @"Cards": @"layout", @"Rows": @"layout", @"Overlay": @"on the screen",
            @"Bold": @"text style", @"Italic": @"text style",
        };
    });
    return meanings;
}

// Names Google would otherwise spell its own way ("Apol·lo"), sent as placeholders.
static NSArray<NSString *> *ApolloNames(void) {
    return @[ @"Apollo Reborn", @"APOLLO REBORN", @"Apollo", @"Face ID", @"Touch ID", @"Liquid Glass", @"Pixel Pals" ];
}

static NSString *ApolloQuestionForText(NSString *key) {
    NSString *meaning = ApolloMeanings()[key];
    if (meaning) return [NSString stringWithFormat:@"%@ (%@)", key, meaning];
    NSString *question = key;
    NSUInteger number = 90;
    for (NSString *name in ApolloNames()) {
        question = [question stringByReplacingOccurrencesOfString:name withString:[NSString stringWithFormat:@"{%lu}", (unsigned long)number++]];
    }
    return question;
}

// "about" for "About": a word on its own comes back the way a dictionary has it.
static NSString *ApolloMatchFirstLetter(NSString *text, NSString *key, NSString *language) {
    if (text.length == 0 || ![NSCharacterSet.uppercaseLetterCharacterSet characterIsMember:[key characterAtIndex:0]]) return text;
    NSRange first = [text rangeOfComposedCharacterSequenceAtIndex:0];
    NSString *upper = [[text substringWithRange:first] uppercaseStringWithLocale:[NSLocale localeWithLocaleIdentifier:language]];
    return [text stringByReplacingCharactersInRange:first withString:upper];
}

static NSString *ApolloTextFromAnswer(NSString *answer, NSString *key) {
    if (![answer isKindOfClass:NSString.class]) return nil;
    if (ApolloMeanings()[key]) {
        NSUInteger bracket = [answer rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"(（"]].location;
        if (bracket == NSNotFound || bracket == 0) return nil;
        return [[answer substringToIndex:bracket] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    }
    NSUInteger number = 90;
    for (NSString *name in ApolloNames()) {
        answer = [answer stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"{%lu}", (unsigned long)number++] withString:name];
    }
    return answer;
}

@interface ApolloAppLanguageDownload ()
@property (nonatomic, copy) NSString *code;
@property (nonatomic, copy) void (^progress)(double);
@property (nonatomic, copy) void (^completion)(NSError *);
@property (nonatomic, strong) NSMutableDictionary<NSString *, id> *translations;
@property (nonatomic, strong) NSMutableArray<NSArray<NSString *> *> *batches;
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic) NSUInteger total;
@property (nonatomic) NSUInteger remaining;
@property (nonatomic) BOOL finished;
@end

// Everything below runs on the main queue; a batch is a few milliseconds of work.
@implementation ApolloAppLanguageDownload

+ (NSString *)partialPathForLanguage:(NSString *)code {
    return [[ApolloAppLanguageDownloadedPath(code) stringByDeletingPathExtension] stringByAppendingPathExtension:@"partial"];
}

+ (NSMutableDictionary<NSString *, id> *)readFile:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path];
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL] : nil;
    return [json isKindOfClass:NSMutableDictionary.class] ? json : [NSMutableDictionary dictionary];
}

- (BOOL)writeToPath:(NSString *)path {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    NSData *data = [NSJSONSerialization dataWithJSONObject:self.translations options:0 error:NULL];
    return [data writeToFile:path options:NSDataWritingAtomic error:NULL];
}

+ (instancetype)startWithLanguage:(NSString *)code progress:(void (^)(double))progress completion:(void (^)(NSError *))completion {
    ApolloAppLanguageDownload *download = [self new];
    download.code = code;
    download.progress = progress;
    download.completion = completion;
    [download start];
    return download;
}

- (void)start {
    // What an earlier try or an earlier version already translated is kept.
    self.translations = [ApolloAppLanguageDownload readFile:ApolloAppLanguageDownloadedPath(self.code)];
    [self.translations addEntriesFromDictionary:[ApolloAppLanguageDownload readFile:[ApolloAppLanguageDownload partialPathForLanguage:self.code]]];

    NSSet<NSString *> *missing = [NSSet setWithArray:self.translations[kMissingKey] ?: @[]];
    self.batches = [NSMutableArray array];
    NSMutableArray<NSString *> *batch = [NSMutableArray array];
    NSUInteger characters = 0;
    for (NSString *key in [ApolloAppLanguageEnglishStrings() sortedArrayUsingSelector:@selector(compare:)]) {
        self.total++;
        if (self.translations[key] || [missing containsObject:key]) continue;
        self.remaining++;
        if (batch.count == kBatchStrings || (batch.count && characters + key.length > kBatchCharacters)) {
            [self.batches addObject:[batch copy]];
            [batch removeAllObjects];
            characters = 0;
        }
        [batch addObject:key];
        characters += key.length;
    }
    if (batch.count) [self.batches addObject:[batch copy]];

    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.timeoutIntervalForRequest = 20;
    configuration.HTTPMaximumConnectionsPerHost = kParallelRequests;
    self.session = [NSURLSession sessionWithConfiguration:configuration delegate:nil delegateQueue:NSOperationQueue.mainQueue];
    if (self.batches.count == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self finishWithError:nil]; });
        return;
    }
    for (NSUInteger i = 0; i < kParallelRequests; i++) [self requestNextBatchAfterFailures:0];
}

- (void)requestNextBatchAfterFailures:(NSUInteger)failures {
    if (self.finished || self.batches.count == 0) return;
    NSArray<NSString *> *batch = self.batches.firstObject;
    [self.batches removeObjectAtIndex:0];

    NSURLComponents *body = [NSURLComponents new];
    NSMutableArray<NSURLQueryItem *> *items = [NSMutableArray array];
    for (NSString *key in batch) [items addObject:[NSURLQueryItem queryItemWithName:@"q" value:ApolloQuestionForText(key)]];
    body.queryItems = items;
    NSString *form = [body.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];

    NSString *address = [@"https://clients5.google.com/translate_a/t?client=dict-chrome-ex&sl=en&tl=" stringByAppendingString:self.code];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:address]];
    request.HTTPMethod = @"POST";
    request.HTTPBody = [form dataUsingEncoding:NSUTF8StringEncoding];
    [request setValue:@"application/x-www-form-urlencoded; charset=utf-8" forHTTPHeaderField:@"Content-Type"];

    __weak typeof(self) weakSelf = self;
    [[self.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self || self.finished) return;
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        NSDictionary<NSString *, NSString *> *answers = [self answersIn:json forBatch:batch];
        // Now and then a whole batch comes back with nothing in it. Asked again, it's fine.
        BOOL hollow = answers && answers.count * 2 < batch.count && failures < 2;
        if (!answers || hollow) {
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
            ApolloLog(@"[Language] %@: a batch failed (status %ld, %@)", self.code, (long)status, error.localizedDescription ?: @"unreadable answer");
            if (failures >= 2) {
                [self finishWithError:error ?: [NSError errorWithDomain:@"ApolloAppLanguage" code:status userInfo:nil]];
                return;
            }
            [self.batches addObject:batch];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((failures + 1) * 2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf requestNextBatchAfterFailures:failures + 1];
            });
            return;
        }
        [self takeAnswers:answers forBatch:batch];
        if (self.remaining == 0) [self finishWithError:nil];
        else [self requestNextBatchAfterFailures:0];
    }] resume];
}

// The usable ones, by their English text. nil when it isn't an answer to this batch.
- (NSDictionary<NSString *, NSString *> *)answersIn:(id)json forBatch:(NSArray<NSString *> *)batch {
    if (![json isKindOfClass:NSArray.class] || [json count] != batch.count) return nil;
    NSMutableDictionary<NSString *, NSString *> *answers = [NSMutableDictionary dictionary];
    [batch enumerateObjectsUsingBlock:^(NSString *key, NSUInteger index, __unused BOOL *stop) {
        id text = json[index];
        // Some languages answer [text, detected language].
        if ([text isKindOfClass:NSArray.class]) text = [text firstObject];
        text = ApolloTextFromAnswer(text, key);
        if (ApolloUITranslationIsUsable(key, text)) answers[key] = ApolloMatchFirstLetter(text, key, self.code);
    }];
    return answers;
}

- (void)takeAnswers:(NSDictionary<NSString *, NSString *> *)answers forBatch:(NSArray<NSString *> *)batch {
    NSMutableArray<NSString *> *missing = self.translations[kMissingKey] ?: [NSMutableArray array];
    [self.translations addEntriesFromDictionary:answers];
    for (NSString *key in batch) if (!answers[key]) [missing addObject:key];
    if (missing.count) self.translations[kMissingKey] = missing;
    self.remaining -= batch.count;
    if (self.progress) self.progress(self.total ? 1.0 - (double)self.remaining / self.total : 1.0);
}

- (void)finishWithError:(NSError *)error {
    if (self.finished) return;
    self.finished = YES;
    [self.session invalidateAndCancel];
    NSString *partial = [ApolloAppLanguageDownload partialPathForLanguage:self.code];
    if (error) {
        [self writeToPath:partial];
    } else {
        if (![self writeToPath:ApolloAppLanguageDownloadedPath(self.code)]) {
            error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError userInfo:nil];
        }
        [NSFileManager.defaultManager removeItemAtPath:partial error:NULL];
    }
    ApolloLog(@"[Language] %@: %lu of %lu strings, %lu untranslatable%@", self.code, (unsigned long)(self.total - self.remaining),
              (unsigned long)self.total, (unsigned long)[self.translations[kMissingKey] count], error ? @", stopped" : @"");
    if (self.completion) self.completion(error);
}

- (void)cancel {
    if (self.finished) return;
    self.finished = YES;
    [self.session invalidateAndCancel];
    [self writeToPath:[ApolloAppLanguageDownload partialPathForLanguage:self.code]];
}

+ (void)completeCurrentLanguageIfNeeded {
    NSString *code = ApolloAppLanguage();
    if (ApolloAppLanguageIsEnglish() || [ApolloAppLanguagesIncluded() containsObject:code]) return;
    if (![NSFileManager.defaultManager fileExistsAtPath:ApolloAppLanguageDownloadedPath(code)]) return;
    // Shown from the next launch on. Without new text this only reads the file.
    __attribute__((unused)) static ApolloAppLanguageDownload *update;
    update = [self startWithLanguage:code progress:nil completion:^(__unused NSError *error) { update = nil; }];
}

@end
