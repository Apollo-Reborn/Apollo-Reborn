// ApolloProfileRolesBylines.xm
//
// The colored name and badge wherever a username is a byline: comments, posts in
// feeds, the post above its comments, and the inbox. Every byline is an
// ApolloButtonNode whose title is one text node, so the node is marked before its
// first measure and its text is restyled on the way in. That way the marks survive
// every later rewrite (inline pictures arriving, a theme change, a collapse) and
// the row is measured with them. Text that names no one with a role passes through
// untouched. See ApolloProfileRoles.h.

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "ApolloCommon.h"
#import "ApolloProfileRoles.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloTextureDecls.h"

static char kApolloRoleBylineKey;      // on the title node: restyle its text
static char kApolloRoleBylineTitleKey; // on the button: its marked title node

// Texture's ASControlNodeEventTouchUpInside.
static NSUInteger const kApolloControlNodeTouchUpInside = 1 << 4;

// The bylines showing a role right now, to repaint when the theme or list changes.
static NSHashTable *ApolloRoleLiveBylines(void) {
    static NSHashTable *nodes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ nodes = [NSHashTable weakObjectsHashTable]; });
    return nodes;
}

static NSAttributedString *ApolloRoleBylineText(id node, NSAttributedString *text) {
    NSAttributedString *styled = ApolloProfileRoleStyledByline(text);
    if (styled != text) {
        // Cut a name too long for its row in the middle, so its badge stays.
        ((ASTextNode *)node).truncationMode = NSLineBreakByTruncatingMiddle;
        NSHashTable *nodes = ApolloRoleLiveBylines();
        @synchronized (nodes) { [nodes addObject:node]; }
    }
    return styled;
}

// Runs on Texture's layout thread, before the row is measured.
static void ApolloRoleMarkByline(id button) {
    if (![button respondsToSelector:@selector(titleNode)]) return;
    ASTextNode *title = ((id (*)(id, SEL))objc_msgSend)(button, @selector(titleNode));
    if (!title || ![title respondsToSelector:@selector(setAttributedText:)]) return;
    if (!objc_getAssociatedObject(title, &kApolloRoleBylineKey)) {
        objc_setAssociatedObject(title, &kApolloRoleBylineKey, @YES, OBJC_ASSOCIATION_RETAIN);
        objc_setAssociatedObject(button, &kApolloRoleBylineTitleKey, title, OBJC_ASSOCIATION_RETAIN);
    }
    NSAttributedString *text = title.attributedText;
    if (text.length == 0 || ApolloProfileRoleBylineIsStyled(text)) return;
    if (ApolloProfileRoleStyledByline(text) != text) title.attributedText = text; // styled by the hook below
}

static void ApolloRoleRepaintBylines(void) {
    ApolloProfileRolesNoteAppearance();
    NSHashTable *nodes = ApolloRoleLiveBylines();
    NSArray *live;
    @synchronized (nodes) { live = nodes.allObjects; }
    for (ASTextNode *node in live) {
        node.attributedText = [node.attributedText copy];
        [node setNeedsDisplay];
    }
}

%hook ASTextNode

- (void)setAttributedText:(NSAttributedString *)text {
    if (!objc_getAssociatedObject(self, &kApolloRoleBylineKey)) {
        %orig;
        return;
    }
    %orig(ApolloRoleBylineText(self, text));
}

%end

%hook ASTextNode2

- (void)setAttributedText:(NSAttributedString *)text {
    if (!objc_getAssociatedObject(self, &kApolloRoleBylineKey)) {
        %orig;
        return;
    }
    %orig(ApolloRoleBylineText(self, text));
}

%end

%hook _TtC6Apollo15CommentCellNode

- (id)layoutSpecThatFits:(struct ApolloTextureSizeRange)constrainedSize {
    ApolloRoleMarkByline(ApolloObjectIvar(self, "authorNode"));
    return %orig;
}

%end

%hook _TtC6Apollo12PostInfoNode

- (id)layoutSpecThatFits:(struct ApolloTextureSizeRange)constrainedSize {
    ApolloRoleMarkByline(ApolloObjectIvar(self, "authorButtonNode"));
    return %orig;
}

%end

%hook _TtC6Apollo13InboxCellNode

- (id)layoutSpecThatFits:(struct ApolloTextureSizeRange)constrainedSize {
    ApolloRoleMarkByline(ApolloObjectIvar(self, "authorButtonNode"));
    ApolloRoleMarkByline(ApolloObjectIvar(self, "recipientButtonNode")); // "to someone", on a sent message
    return %orig;
}

%end

// The badge is part of the byline's button, which opens the profile. A tap that
// lands on the badge opens its note instead.
%hook _TtC6Apollo16ApolloButtonNode

- (void)sendActionsForControlEvents:(NSUInteger)events withEvent:(UIEvent *)event {
    ASTextNode *title = (events & kApolloControlNodeTouchUpInside) && event
        ? objc_getAssociatedObject(self, &kApolloRoleBylineTitleKey) : nil;
    NSString *username = nil;
    CGFloat x = 0, width = 0;
    if (!title || ![NSThread isMainThread] || !ApolloProfileRoleBylineBadge(title.attributedText, &username, &x, &width)) {
        %orig;
        return;
    }
    UIView *view = [(ASDisplayNode *)self view];
    CALayer *titleLayer = ((CALayer *(*)(id, SEL))objc_msgSend)(title, @selector(layer));
    CGRect text = [titleLayer convertRect:titleLayer.bounds toLayer:view.layer];
    x = MIN(x, CGRectGetWidth(text) - width); // cut short, it's at the end
    CGRect badge = CGRectMake(CGRectGetMinX(text) + x, CGRectGetMinY(text), width, CGRectGetHeight(text));
    CGPoint point = [event.allTouches.anyObject locationInView:view];
    if (point.x < CGRectGetMinX(badge) - 2) {
        %orig;
        return;
    }
    ApolloProfileRolePresentNote(username, view, badge);
}

%end

%ctor {
    %init;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    void (^repaint)(NSNotification *) = ^(__unused NSNotification *note) {
        // The window turns light or dark a moment after Apollo says the theme changed, and
        // Apollo sets the plain text again in between.
        for (NSNumber *delay in @[ @0.05, @0.6 ]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                ApolloRoleRepaintBylines();
            });
        }
    };
    [center addObserverForName:@"com.christianselig.ApolloSpecificThemeChanged" object:nil queue:NSOperationQueue.mainQueue usingBlock:repaint];
    [center addObserverForName:ApolloProfileRolesDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:repaint];
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
        // At launch rows can be built before this; later the phone may have changed in the background.
        ApolloProfileRolesNoteAppearance();
        repaint(note);
        ApolloProfileRolesRefreshIfNeeded();
    }];
    ApolloLog(@"[ProfileRoles] byline hooks installed");
}
