#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

extern NSString *const ApolloDeletedCommentsObservedThreadNotification;
extern NSString *const ApolloDeletedCommentsArcticCacheUpdatedNotification;

typedef void (^ApolloDeletedCommentsURLSessionCompletion)(NSData *data, NSURLResponse *response, NSError *error);

// Master gate: Show Deleted Comments has been tapped on at least one open post.
// Nothing is fetched for a post until then.
BOOL ApolloDeletedCommentsFeatureActive(void);
// Per-thread overrides (post fullName t3_xxx; bare ids accepted). In-memory
// only; managed by ApolloDeletedCommentsMenu.xm.
void ApolloDeletedCommentsSetThreadOverride(NSString *linkFullName, BOOL enabled);
BOOL ApolloDeletedCommentsHasThreadOverride(NSString *linkFullName);
// Drops every per-thread override.
void ApolloDeletedCommentsClearThreadOverrides(void);
// The setting was turned off: also reloads the threads that were showing them.
// In ApolloDeletedCommentsMenu.xm. Main thread only.
void ApolloDeletedCommentsTurnOffOpenThreads(void);
// Shown when Arctic Shift, the archive behind deleted comments and Hidden &
// Deleted, doesn't answer (issue #1951).
extern NSString *const ApolloArcticShiftUnavailableMessage;
// Asks the archive for a post's comments and says, on the main queue, whether
// it failed to answer. Shares the request the thread's own reload makes, so
// asking first costs nothing extra. NO when this device is offline: that isn't
// the archive's doing.
void ApolloDeletedCommentsCheckArchive(NSString *linkFullName, void (^completion)(BOOL unavailable));
void ApolloDeletedCommentsHandleRequestObservation(NSURLRequest *request, NSString *source);
// Collapse-animation window, stamped by the RDKComment setCollapsed: hook (UI.xm).
// Modules that re-measure list rows (deleted-comments height fixup, inline link
// previews) must defer table begin/endUpdates while this returns > 0: an empty
// update mid-collapse re-queries every row height and restarts the native row
// animations (the "comments collapse weirdly" glitches in #620/#630).
void ApolloDeletedCommentsNoteCollapseEvent(void);
NSTimeInterval ApolloDeletedCommentsCollapseSettleDelayRemaining(void);
ApolloDeletedCommentsURLSessionCompletion ApolloDeletedCommentsMaybeWrapCompletion(NSURLRequest *request, ApolloDeletedCommentsURLSessionCompletion completion);
void ApolloDeletedCommentsInstallDelegateTransformerIfNeeded(NSURLSession *session, NSURLRequest *request);
void ApolloDeletedCommentsRegisterRecoveredComment(NSString *fullName, NSString *reason);
BOOL ApolloDeletedCommentsIsRecoveredComment(NSString *fullName);
NSString *ApolloDeletedCommentsRecoveredReasonForComment(NSString *fullName);
void ApolloDeletedCommentsRegisterDeletedPlaceholder(NSString *fullName, NSString *reason);
BOOL ApolloDeletedCommentsIsDeletedPlaceholder(NSString *fullName);
NSString *ApolloDeletedCommentsDeletedPlaceholderReason(NSString *fullName);
// YES when the Arctic archive answered genuinely and definitively cannot
// restore this comment: it is absent from a coverage-complete tree (and old
// enough that ingestion lag can't explain it), or the archived copy is itself
// redacted. Never set from transient failures / rate limits. Drives the
// integrated UNRECOVERABLE chip state; self-heals if a later fetch finds the
// comment.
BOOL ApolloDeletedCommentsIsUnrecoverableComment(NSString *fullName);
NSDictionary *ApolloDeletedCommentsCachedArchivedComment(NSString *fullName);
BOOL ApolloDeletedCommentsApplyRecoveredArchivedCommentToObject(id comment, NSDictionary *archived, NSString *reason);
BOOL ApolloDeletedCommentsIsRecoveredCommentBody(NSString *author, NSString *body);
NSString *ApolloDeletedCommentsRecoveredReasonForCommentBody(NSString *author, NSString *body);
NSString *ApolloDeletedCommentsDisplayLabelForReason(NSString *reason);
// Markdown-aware Reddit body_html generator (renders links/bold). Shared so every
// recovered-body HTML path produces the same rendered output. Returns nil if empty.
NSString *ApolloDeletedCommentsRedditBodyHTML(NSString *body);
BOOL ApolloDeletedCommentsIsCommentRevealed(NSString *fullName);
BOOL ApolloDeletedCommentsIsCommentBodyRevealed(NSString *author, NSString *body);
void ApolloDeletedCommentsMarkCommentRevealed(NSString *fullName);
void ApolloDeletedCommentsMarkCommentBodyRevealed(NSString *author, NSString *body);
void ApolloDeletedCommentsUnmarkCommentRevealed(NSString *fullName);
void ApolloDeletedCommentsUnmarkCommentBodyRevealed(NSString *author, NSString *body);

#ifdef APOLLO_DELETED_COMMENTS_TESTING
NSString *ApolloDeletedCommentsTestLinkFullNameFromRedditURL(NSURL *url);
BOOL ApolloDeletedCommentsTestBodyLooksDeleted(NSString *body, NSString *bodyHTML);
NSUInteger ApolloDeletedCommentsTestPatchRedditJSONRoot(id root, NSDictionary<NSString *, NSDictionary *> *archivedComments);
BOOL ApolloDeletedCommentsTestArcticResponseShouldCooldown(NSInteger statusCode, NSInteger remaining);
NSString *ApolloDeletedCommentsTestDisplayLabelForReason(NSString *reason);
NSUInteger ApolloDeletedCommentsTestMarkDeletedPlaceholdersInRoot(id root);
NSData *ApolloDeletedCommentsTestPatchResponseImmediate(NSData *data, NSURLRequest *request);
#endif

#ifdef __cplusplus
}
#endif
