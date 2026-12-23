// Row taps on Apollo's ListAdapter lists.
//
// Apollo's row-tap code (FUN_1001763c8, behind -[ListAdapter tableNode:didSelectRowAtIndexPath:])
// runs the tapped row's own handler FIRST and only then reads objects[row] for its delegate, with a
// trap (brk 0x10017659c) when the row is past the end. Two things put the row past the end:
//
//  1. The list was already shorter when the tap arrived: rows were removed between the touch and
//     UIKit's deferred selection (#630 round 4, #1846). Dropped before Apollo sees it.
//
//  2. The tap itself left the list shorter than the tapped row. Tapping a comment toggles it, and to
//     do that Apollo rebuilds the whole thread (FUN_100521be0), collapsing every comment its app-wide
//     CollapsedCommentsTracker has for that post. The tracker only changes when the user collapses or
//     expands something, so it agrees with the screen, except when the same post is open twice (the
//     feed's copy under one opened from a link or the inbox, say): what's collapsed in one copy stays
//     expanded in the other until that one is rebuilt, usually by the next tap there. That tap folded
//     all of it at once, and trapped if it was near the bottom.
//     So a tap leaves the other comments on the list the way they are
//     (ApolloListRowTapKeepsCommentExpanded), and whatever else may shorten the list mid-tap, the
//     tapped row stays readable until Apollo is done with the tap (ApolloListRowTapKeepRowReadable).

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloListRowTap.h"
#import "ApolloSwiftRuntime.h"

extern "C" {
void *ApolloSwiftListAdapterModelIdentifier(const void *objectsStorage, NSInteger section, NSInteger row);
void *ApolloSwiftListAdapterModelObject(const void *tokenObject);
void *ApolloSwiftListAdapterCopyModels(const void *objectsStorage);
void *ApolloSwiftListAdapterKeepRow(void *objectsStorage, const void *tokenObject, NSInteger row);
void ApolloSwiftListAdapterRestoreObjects(void *objectsStorage, const void *paddingObject);
}

@interface RDKComment : NSObject
@property (nonatomic, readonly) NSString *identifier;
@property (nonatomic) BOOL collapsed;
@end

@interface ASTableNode : NSObject
@property (nonatomic, readonly) UITableView *view;
@property (nonatomic, readonly) BOOL isNodeLoaded;
@end

// The row tap Apollo is handling right now. Lives only for the length of Apollo's own (synchronous)
// tap code. Main thread only.
@interface ApolloListRowTap : NSObject
@property (nonatomic, strong) id adapter;
@property (nonatomic, strong) id tableNode;
@property (nonatomic, assign) NSInteger row;
@property (nonatomic, strong) id rowToken;          // the tapped model, as ListAdapter stores it
@property (nonatomic, copy) NSString *commentID;    // set only for a comment row in a comments thread
@property (nonatomic, copy) NSSet<NSString *> *listedCommentIDs;   // comments with a row of their own; built on first use
@property (nonatomic, assign) NSUInteger keptExpanded;
@property (nonatomic, strong) id padding;           // set while `objects` is padded for this tap
@end

@implementation ApolloListRowTap
@end

static ApolloListRowTap *sApolloListRowTap = nil;

static void *ApolloListRowTapObjectsStorage(id adapter) {
    ptrdiff_t offset = ApolloIvarOffset(object_getClass(adapter), "objects");
    return offset > 0 ? (uint8_t *)(__bridge void *)adapter + offset : NULL;
}

// `objects` is a native Swift array: its count is at buffer+0x10, the same load Apollo's own code
// performs right before its trap. -1 when it can't be read.
static NSInteger ApolloListRowTapObjectCount(id adapter) {
    void *storage = ApolloListRowTapObjectsStorage(adapter);
    uintptr_t buffer = storage ? *(uintptr_t *)storage : 0;
    if (!buffer) return -1;
    NSInteger count = *(NSInteger *)(buffer + 0x10);
    return count >= 0 && count < 1000000 ? count : -1;
}

static BOOL ApolloListRowTapIsInCommentsThread(ASTableNode *tableNode) {
    Class commentsClass = ApolloClassCommentsViewController;
    if (!commentsClass || ![tableNode isNodeLoaded]) return NO;
    for (UIResponder *responder = [tableNode view]; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:commentsClass]) return YES;
    }
    return NO;
}

static ApolloListRowTap *ApolloListRowTapBegin(id adapter, id tableNode, NSInteger row) {
    void *storage = ApolloListRowTapObjectsStorage(adapter);
    void *token = storage ? ApolloSwiftListAdapterModelIdentifier(storage, 0, row) : NULL;
    if (!token) return nil;
    ApolloListRowTap *tap = [ApolloListRowTap new];
    tap.adapter = adapter;
    tap.tableNode = tableNode;
    tap.row = row;
    tap.rowToken = CFBridgingRelease(token);
    void *model = ApolloSwiftListAdapterModelObject((__bridge const void *)tap.rowToken);
    id object = model ? CFBridgingRelease(model) : nil;
    if ([object isMemberOfClass:ApolloClassRDKComment] && ApolloListRowTapIsInCommentsThread(tableNode)) {
        tap.commentID = [(RDKComment *)object identifier];
    }
    return tap;
}

// The comments that had a row when the tap began. Only asked for while Apollo rebuilds the thread,
// which is before it replaces `objects`, so this is still the list the user tapped on.
static NSSet<NSString *> *ApolloListRowTapListedCommentIDs(ApolloListRowTap *tap) {
    if (tap.listedCommentIDs) return tap.listedCommentIDs;
    void *copied = ApolloSwiftListAdapterCopyModels(ApolloListRowTapObjectsStorage(tap.adapter));
    NSArray *models = copied ? CFBridgingRelease(copied) : nil;
    NSMutableSet<NSString *> *identifiers = [NSMutableSet setWithCapacity:models.count];
    for (id model in models) {
        NSString *identifier = [model isMemberOfClass:ApolloClassRDKComment] ? [(RDKComment *)model identifier] : nil;
        if (identifier.length > 0) [identifiers addObject:identifier];
    }
    tap.listedCommentIDs = identifiers;
    return tap.listedCommentIDs;
}

BOOL ApolloListRowTapKeepsCommentExpanded(id comment) {
    // Model parsing also calls -setCollapsed:, on background threads: check the thread first.
    if (![NSThread isMainThread]) return NO;
    ApolloListRowTap *tap = sApolloListRowTap;
    if (tap.commentID.length == 0 || [(RDKComment *)comment collapsed]) return NO;
    // The toggle works on a fresh copy of the tapped comment, so match by id, not by pointer. A copy
    // that has no id yet is still being filled in; leave it alone.
    NSString *identifier = [(RDKComment *)comment identifier];
    if (identifier.length == 0 || [identifier isEqualToString:tap.commentID]) return NO;
    // No row of its own: it's inside a collapsed thread, maybe the one this tap is opening. Apollo's
    // record is right there. It's how a reply collapsed before its parent is still collapsed when the
    // parent is opened again after a refresh or a second visit.
    if (![ApolloListRowTapListedCommentIDs(tap) containsObject:identifier]) return NO;
    tap.keptExpanded++;
    return YES;
}

// Apollo has just swapped in the shorter list and the table has taken it. If the tapped row is past
// its end, repeat the tapped model up to that row so Apollo's read right after finds the model that
// was tapped. The table never sees these entries: they're gone again before the tap returns.
static void ApolloListRowTapKeepRowReadable(ApolloListRowTap *tap) {
    NSInteger count = ApolloListRowTapObjectCount(tap.adapter);
    if (tap.padding || count < 0 || tap.row < count) return;
    void *padding = ApolloSwiftListAdapterKeepRow(ApolloListRowTapObjectsStorage(tap.adapter),
                                                  (__bridge const void *)tap.rowToken, tap.row);
    if (!padding) return;
    tap.padding = CFBridgingRelease(padding);
    ApolloLog(@"[StaleRowSelection] The tap on row %ld left %ld rows; keeping the tapped row readable until the tap is done",
              (long)tap.row, (long)count);
}

static void ApolloListRowTapEnd(ApolloListRowTap *tap) {
    if (tap.padding) {
        ApolloSwiftListAdapterRestoreObjects(ApolloListRowTapObjectsStorage(tap.adapter),
                                             (__bridge const void *)tap.padding);
        tap.padding = nil;
    }
    if (tap.keptExpanded > 0) {
        ApolloLog(@"[StaleRowSelection] Kept %lu comment(s) expanded that another open copy of this post had collapsed",
                  (unsigned long)tap.keptExpanded);
    }
}

// ListAdapter only implements the Texture selector. Texture's ASTableView calls
// tableNode:didSelectRowAtIndexPath: whenever the delegate has it, so a hook on
// tableView:didSelectRowAtIndexPath: (what this guarded before #1846) never ran.
%hook _TtC6Apollo11ListAdapter

- (void)tableNode:(id)tableNode didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (![indexPath isKindOfClass:[NSIndexPath class]]) {
        %orig;
        return;
    }
    NSInteger row = indexPath.row;
    NSInteger count = ApolloListRowTapObjectCount((id)self);
    if (row < 0 || (count >= 0 && row >= count)) {
        // A dropped tap on a list that just got shorter is a no-op the user re-taps, not a crash.
        ApolloLog(@"[StaleRowSelection] Dropping stale row selection %ld (objects=%ld) — table shrank under the tap", (long)row, (long)count);
        return;
    }
    ApolloListRowTap *previous = sApolloListRowTap;
    ApolloListRowTap *tap = ApolloListRowTapBegin((id)self, tableNode, row);
    sApolloListRowTap = tap;
    @try {
        %orig;
    } @finally {
        sApolloListRowTap = previous;
        if (tap) ApolloListRowTapEnd(tap);
    }
}

%end

// Every ListAdapter update ends in this call, after it has replaced `objects`
// (FUN_100173230), so it's the last point before Apollo reads the tapped row back.
%hook ASTableNode

- (void)performBatchAnimated:(BOOL)animated updates:(void (^)(void))updates completion:(void (^)(BOOL))completion {
    %orig;
    ApolloListRowTap *tap = sApolloListRowTap;
    if (tap && tap.tableNode == (id)self) ApolloListRowTapKeepRowReadable(tap);
}

%end

%ctor {
    %init;
    ApolloLog(@"[StaleRowSelection] hook installed (ListAdapter row taps)");
}
