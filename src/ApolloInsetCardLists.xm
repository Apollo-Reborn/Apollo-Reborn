// On iOS 26 and later, the lists Apollo left with edge-to-edge rows use rounded,
// inset cards like its other lists and the system's inset-grouped style:
// Profile > Friends, the flair picker, and a subreddit's Bans, Mutes, Approved
// Submitters and Removal Reasons.
//
// Apollo creates them as grouped tables in Swift initializers that Swift calls
// directly, so a table's style can't be changed where Apollo picks it, the way
// the post composer's nib table is. Each table instead gets its sections inset
// once it exists. Texture lists are then measured at the card's width, with the
// Bans, Mutes and Approved Submitters rows given a card color, and the UIKit
// lists (Friends, Removal Reasons) get side padding inside the card.

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloTextureDecls.h"
#import "ApolloThemeRuntime.h"

// Gap between the Friends/Posts/Comments strip and the first card.
static const CGFloat kApolloFriendsListTopGap = 12.0;
// Text inset inside a card, as Apollo's own rows use.
static const CGFloat kApolloInsetCardCellMargin = 16.0;
// Card inset from the screen edge: UIKit's inset-grouped tables (Settings,
// Friends, Removal Reasons) sit 20pt in on every iOS 26 iPhone.
static const CGFloat kApolloInsetCardSideMargin = 20.0;
static char kApolloInsetCardListKey;

static BOOL ApolloInsetCardListAdopt(UITableView *table, CGFloat topGap, NSString *screen) {
    // UIKit's inset-grouped style is a grouped table whose sections follow
    // the layout margins; the section corner radius then defaults to the
    // inset card's. Private: without it, the list keeps Apollo's rows.
    SEL follows = @selector(_setSectionContentInsetFollowsLayoutMargins:);
    if (![table isKindOfClass:UITableView.class] || table.style != UITableViewStyleGrouped
        || ![table respondsToSelector:follows]) {
        ApolloLog(@"[InsetCardLists] %@ kept its rows (table=%@ style=%ld)",
                  screen, NSStringFromClass(table.class), (long)table.style);
        return NO;
    }
    if ([objc_getAssociatedObject(table, &kApolloInsetCardListKey) boolValue]) return YES;
    ((void (*)(id, SEL, BOOL))objc_msgSend)(table, follows, YES);
    // The flair picker's table sits inside another view with a plain view's 8pt
    // margins, which put the cards nearly at the screen edge. Take the page's
    // margins, as UIKit's own inset-grouped table does in these screens.
    table.preservesSuperviewLayoutMargins = YES;
    // A Texture list is its screen's root view, so it otherwise gets the
    // screen's 16pt minimum. Ask for UIKit's 20pt; the larger margin wins.
    NSDirectionalEdgeInsets margins = table.directionalLayoutMargins;
    margins.leading = kApolloInsetCardSideMargin;
    margins.trailing = kApolloInsetCardSideMargin;
    table.directionalLayoutMargins = margins;
    objc_setAssociatedObject(table, &kApolloInsetCardListKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (topGap > 0.0 && !table.tableHeaderView) {
        table.tableHeaderView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 0, topGap)];
    }
    ApolloLog(@"[InsetCardLists] %@ uses inset cards", screen);
    return YES;
}

// Use the page color that grouped lists sit on, as Settings does. Apollo paints
// the Friends table itself, but the Texture node hosting it keeps no color, and
// re-applies that to the table's layer when a navigation transition hands it a
// new light/dark style: the window shows through and the page turns black. Set
// the color through the node so the node keeps it.
static void ApolloInsetCardListApplyPageColor(UITableView *table) {
    if (![objc_getAssociatedObject(table, &kApolloInsetCardListKey) boolValue]) return;
    UIColor *page = ApolloThemePageBackgroundColor() ?: UIColor.systemGroupedBackgroundColor;
    id node = ApolloSendObject(table, @selector(asyncdisplaykit_node));
    if ([node respondsToSelector:@selector(setBackgroundColor:)]) {
        [node setBackgroundColor:page];
    } else {
        table.backgroundColor = page;
    }
}

// A grouped table's UIKit cells take their side margins from the table's, less
// the card's inset. That leaves the trailing side at 0, so text and separators
// run into the card's edge (the leading side keeps a 16pt minimum). The system's
// inset-grouped style pads both sides; give both Apollo's 16pt.
static void ApolloInsetCardListPadCell(UITableViewCell *cell, UITableView *table) {
    if (![cell isKindOfClass:UITableViewCell.class]
        || ![objc_getAssociatedObject(table, &kApolloInsetCardListKey) boolValue]) {
        return;
    }
    NSDirectionalEdgeInsets margins = cell.directionalLayoutMargins;
    margins.leading = kApolloInsetCardCellMargin;
    margins.trailing = kApolloInsetCardCellMargin;
    cell.preservesSuperviewLayoutMargins = NO;
    cell.directionalLayoutMargins = margins;
}

@protocol ApolloInsetCardListNode <NSObject>
@property (nonatomic, readonly, getter=isNodeLoaded) BOOL nodeLoaded;
@end

// The loaded table of a controller's `tableNode`, or nil.
static UITableView *ApolloInsetCardListTableOfNode(UIViewController *controller) {
    id<ApolloInsetCardListNode> node = ApolloObjectIvar(controller, "tableNode");
    if (![node respondsToSelector:@selector(isNodeLoaded)] || !node.nodeLoaded) return nil;
    id view = ApolloSendObject(node, @selector(view));
    return [view isKindOfClass:UITableView.class] ? view : nil;
}

static void ApolloInsetCardListModerationDidLoad(UIViewController *controller) {
    BOOL cards = ApolloInsetCardListAdopt(ApolloInsetCardListTableOfNode(controller), 0.0,
                                          NSStringFromClass(controller.class));
    if (cards) {
        objc_setAssociatedObject(controller, &kApolloInsetCardListKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// Texture copies a row node's background color onto its cell, and Apollo's
// Bans, Mutes and Approved Submitters rows have none, so the cell drops UIKit's
// card fill. Give the row the card color. Node blocks run off the main thread;
// resolve the color here, on the main thread, and only set it on the new node.
// Their pages need no color from here: Apollo repaints them on every theme change.
static id ApolloInsetCardListModerationNodeBlock(UIViewController *controller, id originalBlock) {
    if (!originalBlock || ![objc_getAssociatedObject(controller, &kApolloInsetCardListKey) boolValue]) {
        return originalBlock;
    }
    UIColor *card = ApolloThemeCardBackgroundColor() ?: UIColor.secondarySystemGroupedBackgroundColor;
    id (^block)(void) = originalBlock;
    return ^id {
        id node = block();
        if ([node respondsToSelector:@selector(setBackgroundColor:)]) [node setBackgroundColor:card];
        return node;
    };
}

%group ApolloInsetCardFriends
%hook ApolloFriendsPage

- (void)viewDidLoad {
    %orig;
    ApolloInsetCardListAdopt(ApolloObjectIvar(self, "friendsListTableView"),
                             kApolloFriendsListTopGap, @"friends list");
}

- (void)viewWillAppear:(BOOL)animated {
    %orig(animated);
    ApolloInsetCardListApplyPageColor(ApolloObjectIvar(self, "friendsListTableView"));
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = %orig;
    ApolloInsetCardListPadCell(cell, tableView);
    return cell;
}

%end
%end

%group ApolloInsetCardFlair
%hook ApolloFlairPicker

- (void)viewDidLoad {
    %orig;
    UITableView *table = ApolloInsetCardListTableOfNode((UIViewController *)self);
    if (ApolloInsetCardListAdopt(table, 0.0, @"flair picker")) {
        ApolloInsetCardListApplyPageColor(table);
    }
}

%end
%end

%group ApolloInsetCardBans
%hook ApolloBannedUsersPage

- (void)viewDidLoad {
    %orig;
    ApolloInsetCardListModerationDidLoad((UIViewController *)self);
}

- (id)tableNode:(id)tableNode nodeBlockForRowAtIndexPath:(NSIndexPath *)indexPath {
    return ApolloInsetCardListModerationNodeBlock((UIViewController *)self, %orig);
}

%end
%end

%group ApolloInsetCardMutes
%hook ApolloMutedUsersPage

- (void)viewDidLoad {
    %orig;
    ApolloInsetCardListModerationDidLoad((UIViewController *)self);
}

- (id)tableNode:(id)tableNode nodeBlockForRowAtIndexPath:(NSIndexPath *)indexPath {
    return ApolloInsetCardListModerationNodeBlock((UIViewController *)self, %orig);
}

%end
%end

%group ApolloInsetCardApproved
%hook ApolloApprovedSubmittersPage

- (void)viewDidLoad {
    %orig;
    ApolloInsetCardListModerationDidLoad((UIViewController *)self);
}

- (id)tableNode:(id)tableNode nodeBlockForRowAtIndexPath:(NSIndexPath *)indexPath {
    return ApolloInsetCardListModerationNodeBlock((UIViewController *)self, %orig);
}

%end
%end

%group ApolloInsetCardRemovalReasons
%hook ApolloRemovalReasonsPage

- (void)viewDidLoad {
    %orig;
    ApolloInsetCardListAdopt(ApolloObjectIvar(self, "tableView"), 0.0, @"removal reasons");
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = %orig;
    ApolloInsetCardListPadCell(cell, tableView);
    return cell;
}

%end
%end

// Texture measures a row at the table's width less its content inset, but a
// card is narrower by its section inset. Measure at the card's width; otherwise
// Texture measures each row again on the main thread once its cell is laid out,
// and animates the height of any row whose text then wraps differently. This hook
// must wrap the iPad pane's on the same method (see the Makefile).
%group ApolloInsetCardTextureWidth
%hook ASTableView

- (struct ApolloTextureSizeRange)dataController:(id)dataController
             constrainedSizeForNodeAtIndexPath:(NSIndexPath *)indexPath {
    struct ApolloTextureSizeRange range = %orig;
    UITableView *table = (UITableView *)self;
    if (![objc_getAssociatedObject(table, &kApolloInsetCardListKey) boolValue] || !isfinite(range.max.width)) {
        return range;
    }
    // The sections follow the layout margins, so they set the card's inset.
    UIEdgeInsets margins = table.layoutMargins;
    CGFloat width = CGRectGetWidth(table.bounds) - margins.left - margins.right;
    if (width <= 0.0) return range;
    range.max.width = MIN(range.max.width, width);
    range.min.width = MIN(range.min.width, range.max.width);
    return range;
}

%end
%end

%ctor {
    // An OS-version change, including the standard build on iOS 26.
    if (@available(iOS 26.0, *)) {
        Class friends = objc_getClass("_TtC6Apollo21FriendsViewController");
        Class flair = objc_getClass("_TtC6Apollo27FlairSelectorViewController");
        Class bans = ApolloClassModeratorBannedUsersViewController;
        Class mutes = ApolloClassModeratorMutedUsersViewController;
        Class approved = ApolloClassModeratorApprovedSubmittersViewController;
        Class removalReasons = ApolloClassModeratorRemovalReasonsViewController;
        if (friends) %init(ApolloInsetCardFriends, ApolloFriendsPage = friends);
        if (flair) %init(ApolloInsetCardFlair, ApolloFlairPicker = flair);
        if (bans) %init(ApolloInsetCardBans, ApolloBannedUsersPage = bans);
        if (mutes) %init(ApolloInsetCardMutes, ApolloMutedUsersPage = mutes);
        if (approved) %init(ApolloInsetCardApproved, ApolloApprovedSubmittersPage = approved);
        if (removalReasons) %init(ApolloInsetCardRemovalReasons, ApolloRemovalReasonsPage = removalReasons);
        if (ApolloClassASTableView) %init(ApolloInsetCardTextureWidth, ASTableView = ApolloClassASTableView);
        ApolloLog(@"[InsetCardLists] hooks installed: friends=%d flair=%d bans=%d mutes=%d approved=%d removalReasons=%d texture=%d",
                  friends != Nil, flair != Nil, bans != Nil, mutes != Nil, approved != Nil, removalReasons != Nil,
                  ApolloClassASTableView != Nil);
    }
}
