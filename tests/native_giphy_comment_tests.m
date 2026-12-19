// Host tests for ApolloNativeGiphyComment.m: the `![gif](giphy|<id>)` token
// parser and the just-posted GIF comment repair.
// Run: tests/run_native_giphy_comment_tests.sh

#import <Foundation/Foundation.h>
#import "ApolloNativeGiphyComment.h"

static int sFailures = 0;
static int sChecks = 0;

#define CHECK(cond, ...) do { \
    sChecks++; \
    if (!(cond)) { \
        sFailures++; \
        fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, [[NSString stringWithFormat:__VA_ARGS__] UTF8String]); \
    } \
} while (0)

static NSDictionary *ValidGiphyEntry(NSString *key) {
    return @{ @"status": @"valid", @"e": @"AnimatedImage", @"t": @"giphy", @"id": key,
              @"s": @{ @"x": @200, @"y": @200, @"gif": @"https://example.invalid/a.gif" } };
}

static void TestTokenParsing(void) {
    CHECK(ApolloNativeGiphyIDsInText(nil).count == 0, @"nil text");
    CHECK(ApolloNativeGiphyIDsInText(@"").count == 0, @"empty text");
    CHECK(ApolloNativeGiphyIDsInText(@"no gif here").count == 0, @"plain text");

    NSArray *one = ApolloNativeGiphyIDsInText(@"caption\n\n![gif](giphy|f4mxMYqZj7xV6WDc8g)");
    CHECK([one isEqualToArray:@[ @"f4mxMYqZj7xV6WDc8g" ]], @"one token: %@", one);

    NSArray *order = ApolloNativeGiphyIDsInText(@"![gif](giphy|b-2_x) a ![GIF](GIPHY|a1) b ![gif](giphy|b-2_x)");
    CHECK([order isEqualToArray:(@[ @"b-2_x", @"a1" ])], @"order, case, duplicates: %@", order);

    // Not the native token: a Giphy URL, a bare id, an uploaded-image token.
    CHECK(ApolloNativeGiphyIDsInText(@"![GIF](https://media.giphy.com/media/abc/giphy.gif)").count == 0, @"giphy URL");
    CHECK(ApolloNativeGiphyIDsInText(@"giphy|abc").count == 0, @"bare id");
    CHECK(ApolloNativeGiphyIDsInText(@"![img](epdzqqp3exrh1)").count == 0, @"image token");
}

static void TestNoGIFIsNeverTouched(void) {
    CHECK(ApolloNativeGiphyRepairForPostedComment(nil, @"body", nil, nil) == nil, @"nil submitted text");
    CHECK(ApolloNativeGiphyRepairForPostedComment(@"just words", @"just words", nil, nil) == nil, @"text comment");
    CHECK(ApolloNativeGiphyRepairForPostedComment(@"![img](abc)", @"", nil, @{}) == nil, @"image comment");
}

// The rich-text answer (return_rtjson honoured): token in the body, entry in
// media_metadata. Nothing to do.
static void TestCompleteReplyNeedsNothing(void) {
    NSString *posted = @"This reminds me of VHS\n\n![gif](giphy|f4mxMYqZj7xV6WDc8g)";
    NSString *key = @"giphy|f4mxMYqZj7xV6WDc8g";
    ApolloNativeGiphyPostedCommentRepair *r = ApolloNativeGiphyRepairForPostedComment(
        posted, @"This reminds me of VHS\n\n![gif](giphy|f4mxMYqZj7xV6WDc8g)", nil, @{ key: ValidGiphyEntry(key) });
    CHECK(r != nil, @"GIF comment gets a verdict");
    CHECK(!r.needed, @"complete reply needs nothing");
    CHECK(r.body == nil, @"body kept");
    CHECK(r.missingMetadataKeys.count == 0, @"no missing keys");
    CHECK(r.gifCount == 1 && r.tokensInReply == 1 && r.entriesInReply == 1, @"counts %lu/%lu/%lu",
          (unsigned long)r.gifCount, (unsigned long)r.tokensInReply, (unsigned long)r.entriesInReply);
}

// The answer seen on the reporter's device: the standard comment object, body =
// the plain `text` the rewriter sent (caption only), no media_metadata.
static void TestCaptionOnlyReply(void) {
    NSString *posted = @"This reminds me of VHS\n\n![gif](giphy|f4mxMYqZj7xV6WDc8g)";
    ApolloNativeGiphyPostedCommentRepair *r = ApolloNativeGiphyRepairForPostedComment(posted, @"This reminds me of VHS", nil, nil);
    CHECK(r.needed, @"caption-only reply needs the repair");
    CHECK([r.body isEqualToString:posted], @"body back to the posted text: %@", r.body);
    CHECK([r.missingMetadataKeys isEqualToArray:@[ @"giphy|f4mxMYqZj7xV6WDc8g" ]], @"missing key: %@", r.missingMetadataKeys);
    CHECK(r.tokensInReply == 0 && r.entriesInReply == 0, @"nothing in the reply");
}

// A GIF-only comment: the rewriter sent an empty `text`, so the body is empty.
static void TestGIFOnlyEmptyBody(void) {
    NSString *posted = @"![gif](giphy|MC6eSuC3yypCU)";
    ApolloNativeGiphyPostedCommentRepair *r = ApolloNativeGiphyRepairForPostedComment(posted, @"", nil, @{});
    CHECK([r.body isEqualToString:posted], @"empty body replaced: %@", r.body);
    CHECK(r.missingMetadataKeys.count == 1, @"one key missing");

    r = ApolloNativeGiphyRepairForPostedComment(posted, nil, nil, nil);
    CHECK([r.body isEqualToString:posted], @"nil body replaced");
}

// Token in the body but no entry (and the reverse): only the missing half changes.
static void TestHalfComplete(void) {
    NSString *posted = @"![gif](giphy|abc)";
    ApolloNativeGiphyPostedCommentRepair *r = ApolloNativeGiphyRepairForPostedComment(posted, @"![gif](giphy|abc)", nil, @{});
    CHECK(r.body == nil, @"body with the token is kept");
    CHECK([r.missingMetadataKeys isEqualToArray:@[ @"giphy|abc" ]], @"entry still added");

    r = ApolloNativeGiphyRepairForPostedComment(posted, @"", nil, @{ @"giphy|abc": ValidGiphyEntry(@"giphy|abc") });
    CHECK([r.body isEqualToString:posted], @"body restored");
    CHECK(r.missingMetadataKeys.count == 0, @"entry kept, nothing added");
    CHECK(r.entriesInReply == 1, @"entry counted");

    // A non-dictionary value under the key is not an entry Apollo can use.
    r = ApolloNativeGiphyRepairForPostedComment(posted, posted, nil, @{ @"giphy|abc": @"junk" });
    CHECK([r.missingMetadataKeys isEqualToArray:@[ @"giphy|abc" ]], @"junk entry replaced");
}

// Two GIFs, the reply has one of them: the whole posted text comes back (the
// reply lost where the other GIF went), and only the missing entry is added.
static void TestTwoGIFsOneMissing(void) {
    NSString *posted = @"first ![gif](giphy|one) then ![gif](giphy|two)";
    ApolloNativeGiphyPostedCommentRepair *r = ApolloNativeGiphyRepairForPostedComment(
        posted, @"first ![gif](giphy|one) then", nil, @{ @"giphy|one": ValidGiphyEntry(@"giphy|one") });
    CHECK([r.body isEqualToString:posted], @"body restored when one token is missing");
    CHECK([r.missingMetadataKeys isEqualToArray:@[ @"giphy|two" ]], @"only the second key: %@", r.missingMetadataKeys);
    CHECK(r.gifCount == 2 && r.tokensInReply == 1 && r.entriesInReply == 1, @"counts");
}

// Reddit's variant keys (`giphy|<id>|downsized`) don't stand in for the exact
// key the restored token is looked up by.
static void TestVariantKeyIsNotTheTokenKey(void) {
    NSString *posted = @"![gif](giphy|abc)";
    ApolloNativeGiphyPostedCommentRepair *r = ApolloNativeGiphyRepairForPostedComment(
        posted, @"", nil, @{ @"giphy|abc|downsized": ValidGiphyEntry(@"giphy|abc|downsized") });
    CHECK([r.missingMetadataKeys isEqualToArray:@[ @"giphy|abc" ]], @"exact key still needed");
}

// Apollo's own gate (CommentBodyHelper.swift): it parses the markdown only
// when the HTML has a backslash, an :emoji: or a tag other than div / p / a
// comment. Otherwise it prints the body's text.
static void TestHTMLGate(void) {
    CHECK(!ApolloNativeGiphyHTMLHidesMarkdown(nil), @"no HTML: markdown parsed");
    CHECK(ApolloNativeGiphyHTMLHidesMarkdown(@""), @"empty HTML: plain text");
    CHECK(ApolloNativeGiphyHTMLHidesMarkdown(@"<div class=\"md\"><p>This reminds me of VHS</p>\n</div>"), @"paragraphs only");
    CHECK(ApolloNativeGiphyHTMLHidesMarkdown(@"<!-- SC_OFF --><div class=\"md\"><p>a</p>\n\n<p>b</p>\n</div><!-- SC_ON -->"), @"comments + paragraphs");
    CHECK(!ApolloNativeGiphyHTMLHidesMarkdown(@"<div class=\"md\"><p><a href=\"https://giphy.com/gifs/x\">x</a></p></div>"), @"a link");
    CHECK(!ApolloNativeGiphyHTMLHidesMarkdown(@"<div class=\"md\"><p><img src=\"https://i.giphy.com/x.gif\"/></p></div>"), @"an image");
    CHECK(!ApolloNativeGiphyHTMLHidesMarkdown(@"<div class=\"md\"><p><em>hi</em></p></div>"), @"emphasis");
    CHECK(!ApolloNativeGiphyHTMLHidesMarkdown(@"<div class=\"md\"><p>:snoo_hug:</p></div>"), @"an emoji");
    CHECK(!ApolloNativeGiphyHTMLHidesMarkdown(@"<div class=\"md\"><p>a\\b</p></div>"), @"a backslash");
}

// The reporter's failing answer carries body_html built from the caption: only
// paragraphs, so Apollo would print the restored token as text. It goes.
static void TestCaptionOnlyReplyDropsItsHTML(void) {
    NSString *posted = @"This reminds me of VHS\n\n![gif](giphy|f4mxMYqZj7xV6WDc8g)";
    ApolloNativeGiphyPostedCommentRepair *r = ApolloNativeGiphyRepairForPostedComment(
        posted, @"This reminds me of VHS", @"<div class=\"md\"><p>This reminds me of VHS</p>\n</div>", nil);
    CHECK(r.needed && [r.body isEqualToString:posted], @"body restored");
    CHECK(r.dropBodyHTML, @"paragraph-only HTML dropped");

    // A GIF-only post: empty caption, empty HTML.
    r = ApolloNativeGiphyRepairForPostedComment(@"![gif](giphy|abc)", @"", @"", nil);
    CHECK(r.dropBodyHTML, @"empty HTML dropped");
}

// Reddit's own copy (and a reply that kept the GIF): HTML with the GIF's link
// or image, which Apollo parses. Nothing changes.
static void TestRichHTMLIsKept(void) {
    NSString *posted = @"caption\n\n![gif](giphy|abc)";
    NSDictionary *metadata = @{ @"giphy|abc": ValidGiphyEntry(@"giphy|abc") };
    ApolloNativeGiphyPostedCommentRepair *r = ApolloNativeGiphyRepairForPostedComment(
        posted, posted, @"<div class=\"md\"><p>caption</p>\n\n<p><a href=\"https://giphy.com/gifs/abc\"><img src=\"x\"/></a></p></div>", metadata);
    CHECK(!r.needed && !r.dropBodyHTML, @"complete reply with rich HTML untouched");

    // Complete body and metadata but paragraph-only HTML would still print the
    // token as text: the HTML goes, nothing else changes.
    r = ApolloNativeGiphyRepairForPostedComment(posted, posted, @"<div class=\"md\"><p>caption</p></div>", metadata);
    CHECK(r.needed && r.dropBodyHTML && r.body == nil && r.missingMetadataKeys.count == 0, @"only the HTML changes");
}

int main(void) {
    @autoreleasepool {
        TestTokenParsing();
        TestNoGIFIsNeverTouched();
        TestCompleteReplyNeedsNothing();
        TestCaptionOnlyReply();
        TestGIFOnlyEmptyBody();
        TestHalfComplete();
        TestTwoGIFsOneMissing();
        TestVariantKeyIsNotTheTokenKey();
        TestHTMLGate();
        TestCaptionOnlyReplyDropsItsHTML();
        TestRichHTMLIsKept();
    }
    if (sFailures > 0) {
        fprintf(stderr, "native_giphy_comment_tests: %d of %d checks failed\n", sFailures, sChecks);
        return 1;
    }
    printf("native_giphy_comment_tests: all %d checks passed\n", sChecks);
    return 0;
}
