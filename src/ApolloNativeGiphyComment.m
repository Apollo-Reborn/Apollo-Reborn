#import "ApolloNativeGiphyComment.h"

NSRegularExpression *ApolloNativeGiphyMarkdownTokenRegex(void) {
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"!\\[gif\\]\\(giphy\\|([A-Za-z0-9_\\-]+)\\)"
                                                          options:NSRegularExpressionCaseInsensitive
                                                            error:nil];
    });
    return regex;
}

NSArray<NSString *> *ApolloNativeGiphyIDsInText(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return @[];
    // Cheap pre-check: nearly every comment has no GIF.
    if ([text rangeOfString:@"giphy|" options:NSCaseInsensitiveSearch].location == NSNotFound) return @[];
    NSRegularExpression *regex = ApolloNativeGiphyMarkdownTokenRegex();
    if (!regex) return @[];

    NSMutableOrderedSet<NSString *> *ids = [NSMutableOrderedSet orderedSet];
    for (NSTextCheckingResult *match in [regex matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        NSRange idRange = [match rangeAtIndex:1];
        if (idRange.location == NSNotFound || idRange.length == 0) continue;
        [ids addObject:[text substringWithRange:idRange]];
    }
    return ids.array;
}

BOOL ApolloNativeGiphyHTMLHidesMarkdown(NSString *html) {
    if (![html isKindOfClass:[NSString class]]) return NO; // no HTML: Apollo parses the markdown
    static NSRegularExpression *richHTML;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Apollo's own pattern, byte for byte (1.15.11, string at 0x100a47c30).
        richHTML = [NSRegularExpression regularExpressionWithPattern:@"\\\\|\\:\\w+\\:|<(?!/?(?:div|p|!))" options:0 error:nil];
    });
    if (!richHTML) return NO;
    return [richHTML firstMatchInString:html options:0 range:NSMakeRange(0, html.length)] == nil;
}

@implementation ApolloNativeGiphyPostedCommentRepair

- (instancetype)init {
    if ((self = [super init])) _missingMetadataKeys = @[];
    return self;
}

- (BOOL)needed {
    return self.body != nil || self.missingMetadataKeys.count > 0 || self.dropBodyHTML;
}

@end

ApolloNativeGiphyPostedCommentRepair *ApolloNativeGiphyRepairForPostedComment(NSString *submittedText,
                                                                              NSString *replyBody,
                                                                              NSString *replyBodyHTML,
                                                                              NSDictionary *replyMetadata) {
    NSArray<NSString *> *gifIDs = ApolloNativeGiphyIDsInText(submittedText);
    if (gifIDs.count == 0) return nil;

    // A GIF draws when the body has its token AND media_metadata has the entry
    // that token is looked up by: Apollo resolves `![gif](giphy|<id>)` through
    // media_metadata["giphy|<id>"] (-[RDKComment inlineGiphyIDsToURLs]).
    NSSet<NSString *> *idsInReplyBody = [NSSet setWithArray:ApolloNativeGiphyIDsInText(replyBody)];
    NSDictionary *metadata = [replyMetadata isKindOfClass:[NSDictionary class]] ? replyMetadata : nil;

    ApolloNativeGiphyPostedCommentRepair *repair = [ApolloNativeGiphyPostedCommentRepair new];
    repair.gifCount = gifIDs.count;
    NSMutableArray<NSString *> *missingKeys = [NSMutableArray array];
    BOOL bodyMissesAGIF = NO;
    for (NSString *gifID in gifIDs) {
        if ([idsInReplyBody containsObject:gifID]) {
            repair.tokensInReply++;
        } else {
            bodyMissesAGIF = YES;
        }
        NSString *key = [@"giphy|" stringByAppendingString:gifID];
        if ([metadata[key] isKindOfClass:[NSDictionary class]]) {
            repair.entriesInReply++;
        } else {
            [missingKeys addObject:key];
        }
    }

    // Put the submitted markdown back: Reddit built its copy of the comment from
    // the richtext document made out of this text, so a reload shows the same
    // words with the GIFs in the same places. The reply's own body can't be
    // patched instead: it has lost where in the text each GIF went.
    repair.body = bodyMissesAGIF ? [submittedText copy] : nil;
    repair.missingMetadataKeys = missingKeys;
    // The body now holds every GIF token either way; HTML with nothing but
    // paragraphs (the reply's, built from the caption) would make Apollo print
    // them as text.
    repair.dropBodyHTML = ApolloNativeGiphyHTMLHidesMarkdown(replyBodyHTML);
    return repair;
}
