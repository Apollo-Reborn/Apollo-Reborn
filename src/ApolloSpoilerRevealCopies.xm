// ApolloSpoilerRevealCopies.xm
//
// Revealed spoilers stay revealed in Share as Image and Select Text (#1804).
//
// Tapping a spoiler in a comment reveals it in that comment's text node only
// (see ApolloSpoilerReveal.h for how Apollo marks spoilers). Share as Image
// (SaveAsImagePreviewNode), the long-press preview and Select Text (a plain
// UITextView) each render the comment's markdown again, so a spoiler the reader
// just revealed came back as a SPOILER pill there, and Select Text had only the
// word SPOILER to copy.
//
// The fix keeps a weak table of the markdown text nodes that show at least one
// revealed spoiler right now, with the comment each belongs to and the text it
// shows. A revealed spoiler is only ever copied into another rendering of that
// same comment:
//   * Share as Image and the long-press preview build their own
//     CommentCellNode for the comment. Its body text is set before the text
//     node is in the cell, so the copy is made when that cell lays out, keyed
//     by the cell's own `comment`.
//   * Select Text (SelectModeViewController) holds the comment's raw markdown,
//     not the comment, so its text view is tied to the one revealed comment
//     with exactly that body.
// A revealed spoiler is only recorded when no other text node of the same
// comment looks like the one it's in (same spoiler count and text around the
// spoilers), so it can't land in the wrong paragraph either. When a rendering
// can't be tied to a comment that way, its spoilers stay hidden. Nothing is remembered past the node that shows it: when that comment
// cell goes away, or the reader taps the spoiler to hide it again, the copies
// go back to Apollo's own behaviour. A spoiler that was never revealed still
// renders as Apollo's pill everywhere.
//
// The node a spoiler was revealed in is never rewritten itself, so Apollo's own
// tap-to-hide keeps working there.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>

#import "ApolloCommon.h"
#import "ApolloClasses.h"
#import "ApolloSpoilerReveal.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloTextureDecls.h"

@interface ApolloSpoilerRevealedEntry : NSObject
@property (nonatomic, copy) NSString *comment;        // fullname, e.g. t1_abc
@property (nonatomic, copy) NSString *body;           // raw markdown, may be nil
@property (nonatomic, copy) NSAttributedString *text; // what the node shows
@end

@implementation ApolloSpoilerRevealedEntry
@end

// Markdown text node (weak) -> what it shows, for nodes that show at least one
// revealed spoiler. Texture sets text on its own threads, so every access holds
// the lock.
static NSMapTable<id, ApolloSpoilerRevealedEntry *> *sApolloSpoilerRevealedEntries;
static os_unfair_lock sApolloSpoilerRevealedLock = OS_UNFAIR_LOCK_INIT;
// How many nodes are recorded, so the common case (no spoiler revealed
// anywhere) skips the lock. A node that is deallocated drops out of the weak
// table without lowering it, so each snapshot stores the live count back.
static _Atomic NSUInteger sApolloSpoilerRevealedCount = 0;

// The comment a copy's text node renders, set by the CommentCellNode hook
// below on a cell's body text nodes before it lays them out.
static char kApolloSpoilerCopyCommentKey;

static Class sApolloSpoilerSelectModeClass;

static BOOL ApolloSpoilerAnyRevealed(void) {
    return atomic_load_explicit(&sApolloSpoilerRevealedCount, memory_order_acquire) > 0;
}

static NSString *ApolloSpoilerCommentFullName(id comment) {
    Class commentClass = ApolloClassRDKComment;
    if (!commentClass || ![comment isKindOfClass:commentClass]) return nil;
    if (![comment respondsToSelector:@selector(fullName)]) return nil;
    NSString *fullName = ((NSString *(*)(id, SEL))objc_msgSend)(comment, @selector(fullName));
    return [fullName isKindOfClass:[NSString class]] && fullName.length > 0 ? fullName : nil;
}

static NSString *ApolloSpoilerCommentBody(id comment) {
    if (![comment respondsToSelector:@selector(body)]) return nil;
    NSString *body = ((NSString *(*)(id, SEL))objc_msgSend)(comment, @selector(body));
    return [body isKindOfClass:[NSString class]] ? body : nil;
}

// The CommentCellNode `node` sits in, or nil when it isn't in one (yet).
static id ApolloSpoilerCellForAttachedNode(id node) {
    Class cellClass = ApolloClassCommentCellNode;
    if (!cellClass) return nil;
    id current = node;
    for (NSUInteger depth = 0; current && depth < 8; depth++) {
        if ([current isKindOfClass:cellClass]) return current;
        if (![current respondsToSelector:@selector(supernode)]) return nil;
        current = ((id (*)(id, SEL))objc_msgSend)(current, @selector(supernode));
    }
    return nil;
}

// The RDKComment of the CommentCellNode `node` sits in, or nil.
static id ApolloSpoilerCommentForAttachedNode(id node) {
    id cell = ApolloSpoilerCellForAttachedNode(node);
    return cell ? ApolloObjectIvar(cell, "comment") : nil;
}

static void ApolloSpoilerCollectBodyTextNodes(id bodyNode, NSMutableArray *out);

// YES unless another text node of `cell`'s comment body matches `text` (see
// ApolloSpoilerTextIsUniqueAmong), e.g. two paragraphs that are each just a
// spoiler. Such a spoiler can't be tied to its own node, so it isn't recorded.
static BOOL ApolloSpoilerTextIsUniqueInCell(id node, id cell, NSAttributedString *text) {
    NSMutableArray *textNodes = [NSMutableArray array];
    ApolloSpoilerCollectBodyTextNodes(ApolloObjectIvar(cell, "bodyNode"), textNodes);
    NSMutableArray<NSAttributedString *> *others = [NSMutableArray array];
    for (id textNode in textNodes) {
        if (textNode == node || ![textNode respondsToSelector:@selector(attributedText)]) continue;
        NSAttributedString *other = ((NSAttributedString *(*)(id, SEL))objc_msgSend)(textNode, @selector(attributedText));
        if (other) [others addObject:other];
    }
    return ApolloSpoilerTextIsUniqueAmong(text, others);
}

// Revealed texts by comment, leaving out `node`'s own, and (when `bodies` is
// given) each comment's raw markdown.
static NSDictionary<NSString *, NSArray<NSAttributedString *> *> *
ApolloSpoilerRevealedSnapshot(id node, NSDictionary<NSString *, NSString *> **bodies) {
    if (bodies) *bodies = @{};
    if (!ApolloSpoilerAnyRevealed()) return @{};
    NSMutableDictionary<NSString *, NSMutableArray<NSAttributedString *> *> *texts = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *bodyByComment = [NSMutableDictionary dictionary];
    NSUInteger live = 0;
    os_unfair_lock_lock(&sApolloSpoilerRevealedLock);
    for (id key in sApolloSpoilerRevealedEntries) {
        ApolloSpoilerRevealedEntry *entry = [sApolloSpoilerRevealedEntries objectForKey:key];
        if (!entry) continue;
        live++;
        if (key == node) continue;
        NSMutableArray *list = texts[entry.comment];
        if (!list) texts[entry.comment] = list = [NSMutableArray array];
        [list addObject:entry.text];
        if (entry.body) bodyByComment[entry.comment] = entry.body;
    }
    // Deallocated nodes are gone from the table by now; once none are left,
    // the hooks go back to skipping the lock.
    atomic_store_explicit(&sApolloSpoilerRevealedCount, live, memory_order_release);
    os_unfair_lock_unlock(&sApolloSpoilerRevealedLock);
    if (bodies) *bodies = bodyByComment;
    return texts;
}

static BOOL ApolloSpoilerNodeIsRecorded(id node) {
    if (!ApolloSpoilerAnyRevealed()) return NO;
    os_unfair_lock_lock(&sApolloSpoilerRevealedLock);
    BOOL known = [sApolloSpoilerRevealedEntries objectForKey:node] != nil;
    os_unfair_lock_unlock(&sApolloSpoilerRevealedLock);
    return known;
}

static void ApolloSpoilerRevealedRecord(id node, NSAttributedString *text) {
    BOOL revealed = text && ApolloSpoilerTextHasRevealedRun(text);
    if (!revealed && !ApolloSpoilerAnyRevealed()) return;
    ApolloSpoilerRevealedEntry *entry = nil;
    if (revealed) {
        // The reader taps a spoiler in a comment on screen, so its node is in
        // the comment's cell by then. With no comment there is nothing to tie
        // a copy to, and when another node of the comment looks the same a
        // copy can't be tied to this node, so in both cases it isn't recorded.
        id cell = ApolloSpoilerCellForAttachedNode(node);
        id comment = cell ? ApolloObjectIvar(cell, "comment") : nil;
        NSString *fullName = ApolloSpoilerCommentFullName(comment);
        if (fullName && !ApolloSpoilerTextIsUniqueInCell(node, cell, text)) {
            ApolloLog(@"[SpoilerReveal] revealed spoiler in text node %p looks like another node of %@, not recorded",
                      node, fullName);
        } else if (fullName) {
            entry = [ApolloSpoilerRevealedEntry new];
            entry.comment = fullName;
            entry.body = ApolloSpoilerCommentBody(comment);
            entry.text = text;
        } else {
            ApolloLog(@"[SpoilerReveal] revealed spoiler in text node %p has no comment, not recorded", node);
        }
    }
    os_unfair_lock_lock(&sApolloSpoilerRevealedLock);
    BOOL known = [sApolloSpoilerRevealedEntries objectForKey:node] != nil;
    if (entry) {
        [sApolloSpoilerRevealedEntries setObject:entry forKey:node];
        if (!known) atomic_fetch_add_explicit(&sApolloSpoilerRevealedCount, 1, memory_order_release);
    } else if (known) {
        [sApolloSpoilerRevealedEntries removeObjectForKey:node];
        atomic_fetch_sub_explicit(&sApolloSpoilerRevealedCount, 1, memory_order_release);
    }
    os_unfair_lock_unlock(&sApolloSpoilerRevealedLock);
}

// The comment a markdown text node renders: the one its cell was laid out
// for, else the cell it is in.
static NSString *ApolloSpoilerCommentForTextNode(id node) {
    NSString *assigned = objc_getAssociatedObject(node, &kApolloSpoilerCopyCommentKey);
    if (assigned) return assigned;
    return ApolloSpoilerCommentFullName(ApolloSpoilerCommentForAttachedNode(node));
}

%hook ASTextNode

- (void)setAttributedText:(NSAttributedString *)attributedText {
    Class markdownTextNodeClass = ApolloClassMarkdownTextNode;
    if (!markdownTextNodeClass || ![(id)self isKindOfClass:markdownTextNodeClass]) {
        %orig;
        return;
    }
    if (ApolloSpoilerRuns(attributedText).count == 0) {
        ApolloSpoilerRevealedRecord(self, nil);
        %orig;
        return;
    }

    NSAttributedString *copied = nil;
    if (ApolloSpoilerAnyRevealed()) {
        NSString *comment = ApolloSpoilerCommentForTextNode(self);
        if (comment) {
            copied = ApolloSpoilerRevealCopy(attributedText, comment, ApolloSpoilerRevealedSnapshot(self, NULL));
        }
    }
    if (copied) {
        ApolloLog(@"[SpoilerReveal] copied revealed spoiler text into text node %p (%lu -> %lu chars)",
                  self, (unsigned long)attributedText.length, (unsigned long)copied.length);
        %orig(copied);
        // Copied spoilers lose their Spoiler run, so this only records the
        // node if Apollo revealed some other spoiler in it itself.
        ApolloSpoilerRevealedRecord(self, copied);
        return;
    }
    ApolloSpoilerRevealedRecord(self, attributedText);
    %orig;
}

%end

static void ApolloSpoilerCollectMarkdownTextNodes(id node, NSUInteger depth, NSMutableArray *out) {
    if (!node || depth > 4 || [out containsObject:node]) return;
    Class markdownTextNodeClass = ApolloClassMarkdownTextNode;
    if (markdownTextNodeClass && [node isKindOfClass:markdownTextNodeClass]) {
        [out addObject:node];
        return;
    }
    if (![node respondsToSelector:@selector(subnodes)]) return;
    NSArray *subnodes = ((NSArray *(*)(id, SEL))objc_msgSend)(node, @selector(subnodes));
    for (id subnode in subnodes) ApolloSpoilerCollectMarkdownTextNodes(subnode, depth + 1, out);
}

// The markdown text nodes of a comment body (Apollo's MarkdownNode). A cell
// that was never on screen hasn't added them as subnodes yet, so they are read
// from MarkdownNode's `displayNodes`, a Swift [ASDisplayNode]: one buffer
// pointer, element count at +0x10, elements from +0x20, one pointer each.
static void ApolloSpoilerCollectBodyTextNodes(id bodyNode, NSMutableArray *out) {
    if (!bodyNode) return;
    void **slot = (void **)ApolloPointerIvarSlot(bodyNode, "_TtC6Apollo12MarkdownNode", "displayNodes", "delegate");
    void *buffer = slot ? *slot : NULL;
    int64_t count = ApolloSwiftArrayCount(buffer);
    for (int64_t index = 0; index < count && index < 512; index++) {
        id displayNode = (__bridge id)(*(void **)((uint8_t *)buffer + 0x20 + index * sizeof(void *)));
        ApolloSpoilerCollectMarkdownTextNodes(displayNode, 1, out);
    }
    ApolloSpoilerCollectMarkdownTextNodes(bodyNode, 0, out);
}

%hook _TtC6Apollo15CommentCellNode

// Share as Image and the long-press preview make their own cell for the
// comment, and its body text is set before the text node is in the cell. When
// the cell lays out, the text is in its bodyNode, so this is where a copy
// learns which comment it renders. Only cells of a comment with a revealed
// spoiler do anything here.
- (id)layoutSpecThatFits:(struct ApolloTextureSizeRange)constrainedSize {
    if (ApolloSpoilerAnyRevealed()) {
        NSString *comment = ApolloSpoilerCommentFullName(ApolloObjectIvar(self, "comment"));
        NSDictionary<NSString *, NSArray<NSAttributedString *> *> *revealed =
            comment ? ApolloSpoilerRevealedSnapshot(nil, NULL) : nil;
        if (comment && revealed[comment]) {
            NSMutableArray *textNodes = [NSMutableArray array];
            ApolloSpoilerCollectBodyTextNodes(ApolloObjectIvar(self, "bodyNode"), textNodes);
            for (id textNode in textNodes) {
                if (ApolloSpoilerNodeIsRecorded(textNode)) continue; // the comment the reader tapped
                objc_setAssociatedObject(textNode, &kApolloSpoilerCopyCommentKey, comment,
                                         OBJC_ASSOCIATION_COPY_NONATOMIC);
                NSAttributedString *text = ((NSAttributedString *(*)(id, SEL))objc_msgSend)(textNode, @selector(attributedText));
                if (ApolloSpoilerRevealCopy(text, comment, revealed)) {
                    // Through the hook above, which now knows the comment.
                    ((void (*)(id, SEL, id))objc_msgSend)(textNode, @selector(setAttributedText:), text);
                }
            }
        }
    }
    return %orig;
}

%end

// The SelectModeViewController a Select Text view belongs to: the view sits in
// the controller's root view, which may not be in a window yet.
static id ApolloSpoilerSelectModeControllerForView(UIView *view) {
    Class selectModeClass = sApolloSpoilerSelectModeClass;
    if (!selectModeClass) return nil;
    UIResponder *responder = view;
    for (NSUInteger depth = 0; responder && depth < 6; depth++) {
        if ([responder isKindOfClass:selectModeClass]) return responder;
        responder = responder.nextResponder;
    }
    return nil;
}

%hook UITextView

// Select Text puts the comment's rendered markdown, spoiler runs included, into
// a plain UITextView in a SelectModeViewController. Any other text view is left
// alone: only Apollo's markdown renderer adds the Spoiler attribute, and only
// SelectModeViewController carries the markdown that ties the text to a comment.
- (void)setAttributedText:(NSAttributedString *)attributedText {
    NSAttributedString *copied = nil;
    if (ApolloSpoilerAnyRevealed() && ApolloSpoilerRuns(attributedText).count > 0) {
        id controller = ApolloSpoilerSelectModeControllerForView(self.superview);
        NSString *markdown = controller ? ApolloReadSwiftStringIvar(controller, "markdown") : nil;
        NSDictionary<NSString *, NSString *> *bodies = nil;
        NSDictionary<NSString *, NSArray<NSAttributedString *> *> *revealed = ApolloSpoilerRevealedSnapshot(nil, &bodies);
        NSString *comment = ApolloSpoilerCommentForMarkdown(markdown, bodies);
        copied = ApolloSpoilerRevealCopy(attributedText, comment, revealed);
        if (!comment) {
            ApolloLog(@"[SpoilerReveal] text view %p not tied to a revealed comment (controller=%d, markdown %lu chars)",
                      self, controller != nil, (unsigned long)markdown.length);
        }
    }
    if (copied) {
        ApolloLog(@"[SpoilerReveal] copied revealed spoiler text into text view %p (%lu -> %lu chars)",
                  self, (unsigned long)attributedText.length, (unsigned long)copied.length);
        %orig(copied);
        return;
    }
    %orig;
}

%end

%ctor {
    sApolloSpoilerRevealedEntries = [NSMapTable weakToStrongObjectsMapTable];
    sApolloSpoilerSelectModeClass = objc_getClass("_TtC6Apollo24SelectModeViewController");
    %init;
}
