// ApolloComposerMentionGuard.xm — keep the composer's u/ and r/ autocomplete
// state consistent so typing after a picked suggestion can't crash (#1770).
//
// Apollo's ComposeViewController tracks an in-progress mention search with two
// Swift stored properties:
//   searchType               UInt8 enum: 0 subreddit (r/), 1 user (u/), 2 none
//   beginningSearchPosition  Int? (8-byte value, then a 1-byte "is nil" tag)
// textViewDidChange: (FUN_1001b8c2c) force-unwraps beginningSearchPosition
// whenever searchType != none, and traps (brk at 0x1001b9548) if it is nil.
//
// Picking a suggestion in the quick bar (FUN_1001bf150, reached from
// -[QuickBarKeyboardView collectionView:didSelectItemAtIndexPath:]) replaces the
// typed name with replaceRange:withText: and then sets beginningSearchPosition to
// nil. It never resets searchType itself: it relies on UIKit calling
// textViewDidChange: from inside replaceRange:withText:, which notices the
// trailing space and ends the search (searchType = none, through its didSet).
// When that callback doesn't run inside the pick, searchType is left at
// subreddit or user with no start position, and the next keystroke crashes the app.
//
// Two guards, both no-ops while the state is consistent:
//  - After a pick, if the search is still marked active with no start position,
//    put the start position back and send the textViewDidChange: Apollo was
//    waiting for, so it ends the search through its own code (quick bar view,
//    keyboard traits and all).
//  - In textViewDidChange: itself, an active search with no start position is
//    ended (searchType = none) before Apollo's code runs, so it looks for a new
//    u/ or r/ instead of unwrapping nil.

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "ApolloCommon.h"

static const uint8_t kApolloComposerSearchTypeNone = 2;

typedef struct {
    ptrdiff_t searchType;
    ptrdiff_t beginning;
    BOOL valid;
} ApolloComposerMentionIvars;

static ApolloComposerMentionIvars ApolloComposerMentionIvarsForClass(Class cls) {
    static ApolloComposerMentionIvars ivars;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Ivar searchType = class_getInstanceVariable(cls, "searchType");
        Ivar beginning = class_getInstanceVariable(cls, "beginningSearchPosition");
        ivars.searchType = searchType ? ivar_getOffset(searchType) : 0;
        ivars.beginning = beginning ? ivar_getOffset(beginning) : 0;
        ivars.valid = ivars.searchType > 0 && ivars.beginning > 0;
        ApolloLog(@"[ComposerMention] ivars searchType=%td beginningSearchPosition=%td valid=%d",
                  ivars.searchType, ivars.beginning, ivars.valid);
    });
    return ivars;
}

typedef struct {
    uint8_t searchType;
    NSInteger beginning;
    BOOL beginningIsNil;
} ApolloComposerMentionState;

static BOOL ApolloComposerMentionReadState(id composer, ApolloComposerMentionState *state) {
    if (!composer || !state) return NO;
    ApolloComposerMentionIvars ivars = ApolloComposerMentionIvarsForClass(object_getClass(composer));
    if (!ivars.valid) return NO;
    uint8_t *base = (uint8_t *)(__bridge void *)composer;
    state->searchType = *(base + ivars.searchType);
    state->beginning = *(NSInteger *)(base + ivars.beginning);
    state->beginningIsNil = (*(base + ivars.beginning + sizeof(NSInteger)) & 1) != 0;
    return YES;
}

// A search marked active (user or subreddit) with no start position.
static BOOL ApolloComposerMentionStateIsStale(ApolloComposerMentionState state) {
    return state.searchType != kApolloComposerSearchTypeNone && state.beginningIsNil;
}

static void ApolloComposerMentionWriteSearchType(id composer, uint8_t searchType) {
    ApolloComposerMentionIvars ivars = ApolloComposerMentionIvarsForClass(object_getClass(composer));
    if (!ivars.valid) return;
    *((uint8_t *)(__bridge void *)composer + ivars.searchType) = searchType;
}

static void ApolloComposerMentionWriteBeginning(id composer, NSInteger beginning) {
    ApolloComposerMentionIvars ivars = ApolloComposerMentionIvarsForClass(object_getClass(composer));
    if (!ivars.valid) return;
    uint8_t *base = (uint8_t *)(__bridge void *)composer;
    *(NSInteger *)(base + ivars.beginning) = beginning;
    *(base + ivars.beginning + sizeof(NSInteger)) = 0;
}

static Class ApolloComposerMentionComposerClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = objc_getClass("_TtC6Apollo21ComposeViewController"); });
    return cls;
}

// The composer that last saw a text change. Typing the name that a suggestion
// then replaces always goes through textViewDidChange: first.
static __weak id sApolloComposerMentionLastComposer;

// The quick bar's `delegate` is a Swift weak reference (not readable through
// the ObjC runtime) and the bar sits in the keyboard's window, outside the
// composer's responder chain. Match it against the composer's own `quickBar`.
static id ApolloComposerMentionComposerForQuickBar(id quickBar) {
    id composer = sApolloComposerMentionLastComposer;
    if (!composer) return nil;
    Ivar ivar = class_getInstanceVariable(object_getClass(composer), "quickBar");
    return ivar && object_getIvar(composer, ivar) == quickBar ? composer : nil;
}

static UITextView *ApolloComposerMentionTextView(id composer) {
    Ivar ivar = class_getInstanceVariable(object_getClass(composer), "composeTextView");
    id textView = ivar ? object_getIvar(composer, ivar) : nil;
    return [textView isKindOfClass:UITextView.class] ? textView : nil;
}

%hook _TtC6Apollo21ComposeViewController

- (void)textViewDidChange:(UITextView *)textView {
    sApolloComposerMentionLastComposer = self;
    ApolloComposerMentionState state;
    if (ApolloComposerMentionReadState(self, &state) && ApolloComposerMentionStateIsStale(state)) {
        ApolloLog(@"[ComposerMention] textViewDidChange: search %u active with no start position; ending it before Apollo unwraps it",
                  (unsigned)state.searchType);
        ApolloComposerMentionWriteSearchType(self, kApolloComposerSearchTypeNone);
    }
    %orig(textView);
}

%end

%hook _TtC6Apollo20QuickBarKeyboardView

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    id composer = ApolloComposerMentionComposerForQuickBar(self);
    ApolloComposerMentionState before;
    BOOL haveBefore = composer && ApolloComposerMentionReadState(composer, &before);
    %orig(collectionView, indexPath);
    if (!haveBefore) return;

    ApolloComposerMentionState after;
    if (!ApolloComposerMentionReadState(composer, &after)) return;
    ApolloLog(@"[ComposerMention] suggestion picked: searchType %u -> %u, start %@ -> %@",
              (unsigned)before.searchType, (unsigned)after.searchType,
              before.beginningIsNil ? @"nil" : @(before.beginning),
              after.beginningIsNil ? @"nil" : @(after.beginning));
    if (!ApolloComposerMentionStateIsStale(after) || before.beginningIsNil) return;

    // The pick replaced the name but the textViewDidChange: Apollo counts on to
    // end the search never arrived. Restore the start position it just cleared
    // and send that callback now; Apollo sees the inserted trailing space and
    // ends the search itself.
    UITextView *textView = ApolloComposerMentionTextView(composer);
    if (!textView || ![composer respondsToSelector:@selector(textViewDidChange:)]) {
        ApolloComposerMentionWriteSearchType(composer, kApolloComposerSearchTypeNone);
        ApolloLog(@"[ComposerMention] no text view to finish the pick; ended the search directly");
        return;
    }
    ApolloComposerMentionWriteBeginning(composer, before.beginning);
    ((void (*)(id, SEL, id))objc_msgSend)(composer, @selector(textViewDidChange:), textView);

    // Apollo's pick clears the start position after that callback returns;
    // do the same, and never leave a search open without one.
    ApolloComposerMentionState settled;
    if (!ApolloComposerMentionReadState(composer, &settled)) return;
    ApolloComposerMentionIvars ivars = ApolloComposerMentionIvarsForClass(object_getClass(composer));
    *((uint8_t *)(__bridge void *)composer + ivars.beginning + sizeof(NSInteger)) = 1;
    if (settled.searchType != kApolloComposerSearchTypeNone) {
        ApolloComposerMentionWriteSearchType(composer, kApolloComposerSearchTypeNone);
    }
    ApolloLog(@"[ComposerMention] finished the pick: Apollo left searchType %u; now none, start nil",
              (unsigned)settled.searchType);
}

%end

%ctor {
    Class composer = ApolloComposerMentionComposerClass();
    Class quickBar = objc_getClass("_TtC6Apollo20QuickBarKeyboardView");
    if (!composer || !quickBar) {
        ApolloLog(@"[ComposerMention] ComposeViewController or QuickBarKeyboardView missing; guard NOT installed");
        return;
    }
    if (!ApolloComposerMentionIvarsForClass(composer).valid) {
        ApolloLog(@"[ComposerMention] searchType/beginningSearchPosition ivars missing; guard NOT installed");
        return;
    }
    %init;
    ApolloLog(@"[ComposerMention] mention search guard hook installed");
}
