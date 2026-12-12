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
// revealed spoiler right now, with the text each shows. When another markdown
// text node, or a text view, is given a rendering of the same comment body with
// that spoiler still hidden, the revealed text is copied in before it's set.
// Nothing is remembered past the node that shows it: when that comment cell
// goes away, or the reader taps the spoiler to hide it again, the copies go
// back to Apollo's own behaviour. A spoiler that was never revealed still
// renders as Apollo's pill everywhere.
//
// The node a spoiler was revealed in is never rewritten itself, so Apollo's own
// tap-to-hide keeps working there.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>

#import "ApolloCommon.h"
#import "ApolloClasses.h"
#import "ApolloSpoilerReveal.h"

// Markdown text node (weak) -> the text it shows, for nodes that show at least
// one revealed spoiler. Texture sets text on its own threads, so every access
// holds the lock.
static NSMapTable<id, NSAttributedString *> *sApolloSpoilerRevealedTexts;
static os_unfair_lock sApolloSpoilerRevealedLock = OS_UNFAIR_LOCK_INIT;
// How many nodes have been recorded and not forgotten, so the common case (no
// spoiler revealed anywhere) skips the lock. An upper bound: a node that is
// deallocated drops out of the weak table without lowering it.
static _Atomic NSUInteger sApolloSpoilerRevealedCount = 0;

static NSArray<NSAttributedString *> *ApolloSpoilerRevealedTextsExcluding(id node) {
    if (atomic_load_explicit(&sApolloSpoilerRevealedCount, memory_order_acquire) == 0) return @[];
    NSMutableArray<NSAttributedString *> *texts = [NSMutableArray array];
    os_unfair_lock_lock(&sApolloSpoilerRevealedLock);
    for (id key in sApolloSpoilerRevealedTexts) {
        if (key == node) continue;
        NSAttributedString *text = [sApolloSpoilerRevealedTexts objectForKey:key];
        if (text) [texts addObject:text];
    }
    os_unfair_lock_unlock(&sApolloSpoilerRevealedLock);
    return texts;
}

static void ApolloSpoilerRevealedRecord(id node, NSAttributedString *_Nullable text) {
    BOOL revealed = text && ApolloSpoilerTextHasRevealedRun(text);
    if (!revealed && atomic_load_explicit(&sApolloSpoilerRevealedCount, memory_order_acquire) == 0) return;
    os_unfair_lock_lock(&sApolloSpoilerRevealedLock);
    BOOL known = [sApolloSpoilerRevealedTexts objectForKey:node] != nil;
    if (revealed) {
        [sApolloSpoilerRevealedTexts setObject:[text copy] forKey:node];
        if (!known) atomic_fetch_add_explicit(&sApolloSpoilerRevealedCount, 1, memory_order_release);
    } else if (known) {
        [sApolloSpoilerRevealedTexts removeObjectForKey:node];
        atomic_fetch_sub_explicit(&sApolloSpoilerRevealedCount, 1, memory_order_release);
    }
    os_unfair_lock_unlock(&sApolloSpoilerRevealedLock);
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

    NSAttributedString *copied = ApolloSpoilerRevealCopy(attributedText, ApolloSpoilerRevealedTextsExcluding(self));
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

%hook UITextView

// Select Text puts the comment's rendered markdown, spoiler runs included, into
// a plain UITextView. Only Apollo's markdown renderer adds the Spoiler
// attribute, so any other text view is left alone: with no spoiler revealed
// there is nothing to look up, and with one, its text has no spoiler runs.
- (void)setAttributedText:(NSAttributedString *)attributedText {
    NSArray<NSAttributedString *> *revealedTexts = ApolloSpoilerRevealedTextsExcluding(nil);
    NSAttributedString *copied = revealedTexts.count > 0 ? ApolloSpoilerRevealCopy(attributedText, revealedTexts) : nil;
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
    sApolloSpoilerRevealedTexts = [NSMapTable weakToStrongObjectsMapTable];
    %init;
}
