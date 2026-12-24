// Reddit-native Giphy GIFs in comments: the `![gif](giphy|<id>)` markdown token
// (what the composer's GIF button inserts, and what Reddit's own copy of such a
// comment carries) and the check that keeps a just-posted GIF comment's GIF on
// screen. Foundation-only, so the .m builds into the host harness
// (tests/run_native_giphy_comment_tests.sh).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// Cached regex matching the `![gif](giphy|<id>)` tokens. One definition for
/// every site that reads or writes them (the composer's GIF button in
/// ApolloMarkdownToolbarGif.xm, the submit-form rewriter in
/// ApolloImageUploadHost.xm, the body-text renderer in ApolloMedia.xm and the
/// posted-comment check below), so they all agree on the token's shape.
/// Capture group 1 is the bare Giphy GIF ID.
NSRegularExpression *ApolloNativeGiphyMarkdownTokenRegex(void);

/// The Giphy IDs of the tokens in `text`, in order of first appearance, each
/// listed once. Empty for nil or token-free text.
NSArray<NSString *> *ApolloNativeGiphyIDsInText(NSString *_Nullable text);

/// YES when Apollo would draw a comment with this body HTML as plain text.
/// Apollo's comment cell (and inbox row) parses the markdown body only when
/// the comment has no HTML or its HTML matches `\\|\:\w+\:|<(?!/?(?:div|p|!))`
/// (a backslash, an :emoji:, or any tag but div / p / a comment; regex built in
/// CommentBodyHelper.swift, 1.15.11 FUN_1002084dc, used by FUN_1004280f8).
/// Otherwise it shows the body's text as is, and a GIF token shows up as the
/// literal `![gif](giphy|...)` instead of the GIF. nil HTML: NO.
BOOL ApolloNativeGiphyHTMLHidesMarkdown(NSString *_Nullable html);

/// What a just-posted GIF comment needs before Apollo inserts it.
///
/// The submit rewriter sends a GIF comment's GIFs as richtext_json, with the
/// tokens taken out of the plain `text` field, and asks for the richtext reply
/// (return_rtjson). Reddit doesn't always honour that: some replies are the
/// standard comment object, whose body is just that plain text and which has no
/// media_metadata for the GIF. Apollo then shows the comment without its GIF
/// until the thread is reloaded, when Reddit's stored copy (token in the body,
/// GIF in media_metadata) comes back. The repair puts back what the reply left
/// out. The reply's body HTML was built from that same plain text, so it holds
/// only paragraphs, which makes Apollo skip the markdown (see
/// ApolloNativeGiphyHTMLHidesMarkdown); the repair drops it so the restored
/// GIF token is drawn as a GIF.
@interface ApolloNativeGiphyPostedCommentRepair : NSObject
/// The body to give the comment: the submitted markdown, which holds every GIF
/// token. nil keeps the reply's body, which already holds them all.
@property (nonatomic, copy, nullable) NSString *body;
/// The `giphy|<id>` media_metadata keys the comment needs and the reply did not
/// carry. Empty when the reply had an entry for every GIF.
@property (nonatomic, copy) NSArray<NSString *> *missingMetadataKeys;
/// YES when the reply's body HTML would make Apollo draw the body as plain
/// text, GIF tokens included: the comment should have no HTML instead.
@property (nonatomic) BOOL dropBodyHTML;
/// GIFs in the submitted text, and how many of them the reply's body (a token)
/// and media_metadata (an entry) had. For the log line.
@property (nonatomic) NSUInteger gifCount;
@property (nonatomic) NSUInteger tokensInReply;
@property (nonatomic) NSUInteger entriesInReply;
/// YES when the body, the body HTML or the media_metadata needs changing.
@property (nonatomic, readonly) BOOL needed;
@end

/// The repair for a comment posted with `submittedText` (the composer's
/// markdown, GIF tokens included) that came back with `replyBody`,
/// `replyBodyHTML` and `replyMetadata`. nil when the submitted text has no GIF
/// token: such a comment is never touched.
ApolloNativeGiphyPostedCommentRepair *_Nullable ApolloNativeGiphyRepairForPostedComment(NSString *_Nullable submittedText,
                                                                                      NSString *_Nullable replyBody,
                                                                                      NSString *_Nullable replyBodyHTML,
                                                                                      NSDictionary *_Nullable replyMetadata);

/// Applies the repair above to the RDKComment a comment submit just returned,
/// before Apollo inserts it, and logs what it found. No-op for anything but an
/// RDKComment, and for text without a GIF token. Main thread. Defined in
/// ApolloMedia.xm, next to the RDKComment hooks and the Giphy media_metadata
/// entry builder it relies on.
void ApolloNativeGiphyRepairPostedComment(id _Nullable comment, NSString *_Nullable submittedText);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
