// MARK: - Saved category's name on the Saved screen
//
// With All Items showing, each post and comment filed in a saved category gets a
// pill with the category's symbol and name. In several, it names the first one
// A-Z and counts the rest ("+1"). Showing one category, every pill would say
// the same, so there are none.
//
//   Large posts     on the stats line, after the age
//   Compact posts   at the right end of the stats line, or of the subreddit's
//                   line above the title when the stats leave no room
//   Comments        at the left of a line of its own under the rest, since the box
//                   above it describes the parent post, which isn't what's saved
//
// The pill is a plain view placed after Texture has laid the cell out. On posts
// it only takes room that is free, shortening the name, then leaving just the
// symbol. Comments have no free room, so their layout is made taller for it.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdatomic.h>

#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloSavedCategoryStore.h"
#import "ApolloSpelling.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloTextureDecls.h"

static const CGFloat kPillHeight = 18;
static const CGFloat kPillGap = 8;            // to whatever is beside it
static const CGFloat kPillMinNameWidth = 30;  // less than this and only the symbol shows
static const CGFloat kCommentPillRoom = 20;

// MARK: Which list a cell is in

// On the Saved screen's table node. Cells are measured off the main thread, so
// they read the filter from here instead of from the controller.
@interface ApolloSavedListState : NSObject {
@public
    atomic_bool showsAllItems;
}
@property (nonatomic, weak) id controller;
- (void)update; // main thread
@end

@implementation ApolloSavedListState
- (void)update {
    id controller = self.controller;
    atomic_store(&showsAllItems, controller && ApolloReadSwiftStringIvar(controller, "filteredSaveCategory").length == 0);
}
@end

static char kSavedListStateKey;
static char kPillViewKey;
static BOOL sSavedScreenOpened = NO;
static NSHashTable *sPillCells; // main thread

static ApolloSavedListState *ApolloSavedListStateForCell(id cell) {
    if (!sSavedScreenOpened) return nil;
    id table = ApolloSendObject(cell, @selector(owningNode));
    return table ? objc_getAssociatedObject(table, &kSavedListStateKey) : nil;
}

// The categories to name on this cell; empty when it gets no pill. Any thread.
static NSArray<NSString *> *ApolloSavedPillCategories(id cell) {
    ApolloSavedListState *state = ApolloSavedListStateForCell(cell);
    if (!state || !atomic_load(&state->showsAllItems)) return nil;
    id item = ApolloObjectIvar(cell, "link") ?: ApolloObjectIvar(cell, "comment");
    // Unsaving leaves an item listed in its category, so ask the item itself.
    if (![item respondsToSelector:@selector(saved)] ||
        !((BOOL (*)(id, SEL))objc_msgSend)(item, @selector(saved))) return nil;
    return [ApolloSavedCategoryStore categoriesForFullName:ApolloSendObject(item, @selector(fullName))];
}

// MARK: The pill

// The category's color, moved toward the text color where it would be too faint
// to read: light colors on a light background, dark ones on a dark one.
static UIColor *ApolloSavedPillTextColor(UIColor *color) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
        CGFloat r = 0, g = 0, b = 0, a = 0;
        if (![color getRed:&r green:&g blue:&b alpha:&a]) return color;
        CGFloat luminance = 0.299 * r + 0.587 * g + 0.114 * b;
        CGFloat mix = dark ? MAX(0, 0.55 - luminance) : MAX(0, luminance - 0.42);
        CGFloat end = dark ? 1 : 0;
        mix = MIN(mix, 0.5);
        return [UIColor colorWithRed:r + (end - r) * mix green:g + (end - g) * mix blue:b + (end - b) * mix alpha:1];
    }];
}

@interface ApolloSavedCategoryPillView : UIView
@property (nonatomic, copy) NSString *styleKey;
- (void)showCategories:(NSArray<NSString *> *)categories;
// The width it wants in `available`: with the whole name, a shortened one, only
// the symbol, or 0 when not even that fits.
- (CGFloat)widthFitting:(CGFloat)available;
- (BOOL)showsNameAtWidth:(CGFloat)width;
@end

@implementation ApolloSavedCategoryPillView {
    UIImageView *_icon;
    UILabel *_name;
    UILabel *_more; // "+1", kept whole when the name is shortened
}

static const CGFloat kPillPadding = 6;
static const CGFloat kPillIconSide = 11;
static const CGFloat kPillIconGap = 4;

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO; // taps belong to the cell
        self.isAccessibilityElement = NO;
        self.layer.cornerRadius = kPillHeight / 2;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _icon = [UIImageView new];
        _icon.contentMode = UIViewContentModeScaleAspectFit;
        _name = [UILabel new];
        _more = [UILabel new];
        for (UILabel *label in @[_name, _more]) {
            label.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
            label.isAccessibilityElement = NO;
        }
        _name.lineBreakMode = NSLineBreakByTruncatingTail;
        ApolloSpellingSetExcluded(_name, YES); // the user's own words
        [self addSubview:_icon];
        [self addSubview:_name];
        [self addSubview:_more];
    }
    return self;
}

- (void)showCategories:(NSArray<NSString *> *)categories {
    NSString *category = categories.firstObject;
    NSString *hex = [ApolloSavedCategoryStore colorHexForCategory:category] ?: ApolloSavedCategoryApolloGreenHex;
    NSString *symbolName = [ApolloSavedCategoryStore symbolNameForCategory:category];
    NSString *styleKey = [NSString stringWithFormat:@"%@|%@|%@|%lu", hex, symbolName, category, (unsigned long)categories.count];
    if ([styleKey isEqualToString:self.styleKey]) return;
    self.styleKey = styleKey;

    UIColor *color = ApolloColorFromHexString(hex) ?: UIColor.systemGreenColor;
    UIColor *textColor = ApolloSavedPillTextColor(color);
    self.backgroundColor = [color colorWithAlphaComponent:0.16];
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:kPillIconSide weight:UIImageSymbolWeightSemibold];
    _icon.image = [UIImage systemImageNamed:symbolName withConfiguration:config]
        ?: [UIImage systemImageNamed:ApolloSavedCategoryDefaultSymbol withConfiguration:config];
    _icon.tintColor = textColor;
    _name.text = category;
    _name.textColor = textColor;
    _more.text = categories.count > 1 ? [NSString stringWithFormat:@"+%lu", (unsigned long)categories.count - 1] : nil;
    _more.textColor = textColor;
    [self setNeedsLayout];
}

- (CGFloat)moreWidth {
    return _more.text.length > 0 ? ceil(_more.intrinsicContentSize.width) + kPillIconGap : 0;
}

- (CGFloat)widthFitting:(CGFloat)available {
    CGFloat symbolOnly = kPillPadding * 2 + kPillIconSide;
    CGFloat besidesName = symbolOnly + kPillIconGap + [self moreWidth];
    CGFloat nameWidth = ceil(_name.intrinsicContentSize.width);
    if (besidesName + nameWidth <= available) return besidesName + nameWidth;
    if (besidesName + kPillMinNameWidth <= available) return floor(available);
    return symbolOnly <= available ? symbolOnly : 0;
}

- (BOOL)showsNameAtWidth:(CGFloat)width {
    return width > kPillPadding * 2 + kPillIconSide;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    _icon.frame = CGRectMake(kPillPadding, (height - kPillIconSide) / 2, kPillIconSide, kPillIconSide);
    CGFloat nameX = kPillPadding + kPillIconSide + kPillIconGap;
    CGFloat nameWidth = width - nameX - kPillPadding - [self moreWidth];
    BOOL named = [self showsNameAtWidth:width];
    _name.hidden = !named;
    _more.hidden = !named;
    if (!named) return;
    _name.frame = CGRectMake(nameX, 0, nameWidth, height);
    _more.frame = CGRectMake(nameX + nameWidth + kPillIconGap, 0, MAX(0, [self moreWidth] - kPillIconGap), height);
}

@end

// MARK: Placing it

static CALayer *ApolloSavedPillLayer(id node) {
    if (![node respondsToSelector:@selector(isNodeLoaded)] || ![(ASDisplayNode *)node isNodeLoaded]) return nil;
    CALayer *layer = ((CALayer *(*)(id, SEL))objc_msgSend)(node, @selector(layer));
    return layer.hidden || !layer.superlayer ? nil : layer;
}

// The room on the line `node` is on, from the end of what is there to the next
// thing beside it. `row` is the node laying that line out, or nil for the cell.
static CGRect ApolloSavedPillRoomBeside(id node, id row, UIView *cellView, UIView *pill) {
    CALayer *layer = ApolloSavedPillLayer(node);
    CALayer *rowLayer = row ? ApolloSavedPillLayer(row) : nil;
    if (!layer || (row && !rowLayer) || layer.bounds.size.width <= 0) return CGRectNull;
    CGRect frame = [layer convertRect:layer.bounds toLayer:cellView.layer];
    CGFloat midY = CGRectGetMidY(frame);
    CGRect line = CGRectMake(0, midY - kPillHeight / 2, cellView.bounds.size.width, kPillHeight);

    CGFloat left = CGRectGetMaxX(frame);
    for (CALayer *part in rowLayer.sublayers) {
        if (part.hidden || part.bounds.size.width <= 0) continue;
        CGRect partFrame = [part convertRect:part.bounds toLayer:cellView.layer];
        if (midY > CGRectGetMinY(partFrame) && midY < CGRectGetMaxY(partFrame)) left = MAX(left, CGRectGetMaxX(partFrame));
    }
    CGFloat right = CGRectGetWidth(line) - 15 + kPillGap;
    for (CALayer *part in cellView.layer.sublayers) {
        if (part == rowLayer || part == layer || part == pill.layer || part.hidden || part.bounds.size.width <= 0) continue;
        if (CGRectGetMinX(part.frame) >= left && CGRectIntersectsRect(part.frame, line)) right = MIN(right, CGRectGetMinX(part.frame));
    }
    return CGRectMake(left + kPillGap, CGRectGetMinY(line), MAX(0, right - left - 2 * kPillGap), kPillHeight);
}

static CGRect ApolloSavedPillFrameForPost(id cell, UIView *cellView, ApolloSavedCategoryPillView *pill, BOOL compact) {
    id info = ApolloObjectIvar(cell, "postInfoNode");
    CGRect room = ApolloSavedPillRoomBeside(ApolloObjectIvar(info, "ageButtonNode"), info, cellView, pill);
    CGFloat width = CGRectIsNull(room) ? 0 : [pill widthFitting:room.size.width];
    if (compact && ![pill showsNameAtWidth:width]) {
        // A compact post can have its author on the stats line too, and be full.
        // The subreddit's line above the title then has the room.
        CGRect upperRoom = ApolloSavedPillRoomBeside(ApolloObjectIvar(cell, "upperSubredditNode"), nil, cellView, pill);
        CGFloat upperWidth = CGRectIsNull(upperRoom) ? 0 : [pill widthFitting:upperRoom.size.width];
        if ([pill showsNameAtWidth:upperWidth]) {
            room = upperRoom;
            width = upperWidth;
        }
    }
    if (width <= 0) return CGRectNull;
    return CGRectMake(compact ? CGRectGetMaxX(room) - width : CGRectGetMinX(room), CGRectGetMinY(room), width, kPillHeight);
}

static CGRect ApolloSavedPillFrameForComment(id cell, UIView *cellView, ApolloSavedCategoryPillView *pill) {
    CALayer *triangle = ApolloSavedPillLayer(ApolloObjectIvar(cell, "savedIndicatorNode"));
    if (!triangle) return CGRectNull;
    // Lined up with the parent post's box, or the comment's text without one.
    CALayer *above = ApolloSavedPillLayer(ApolloObjectIvar(cell, "postContextNode"))
        ?: ApolloSavedPillLayer(ApolloObjectIvar(cell, "bodyNode"));
    CGFloat left = above ? CGRectGetMinX(above.frame) : 15;
    CGFloat width = [pill widthFitting:CGRectGetMinX(triangle.frame) - kPillGap - left];
    if (width <= 0) return CGRectNull;
    return CGRectMake(left, CGRectGetMaxY(triangle.frame) - 7 - kPillHeight, width, kPillHeight);
}

static void ApolloSavedPillUpdateCell(id cell) {
    if (![NSThread isMainThread] || ![(ASDisplayNode *)cell isNodeLoaded]) return;
    ApolloSavedCategoryPillView *pill = objc_getAssociatedObject(cell, &kPillViewKey);
    NSArray<NSString *> *categories = ApolloSavedPillCategories(cell);
    if (categories.count == 0) {
        pill.hidden = YES;
        return;
    }
    UIView *cellView = ((ASDisplayNode *)cell).view;
    if (!pill) {
        pill = [ApolloSavedCategoryPillView new];
        objc_setAssociatedObject(cell, &kPillViewKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (pill.superview != cellView) [cellView addSubview:pill];
    [pill showCategories:categories];

    CGRect frame = ApolloObjectIvar(cell, "comment")
        ? ApolloSavedPillFrameForComment(cell, cellView, pill)
        : ApolloSavedPillFrameForPost(cell, cellView, pill, ApolloClassCompactPostCellNode && [cell isKindOfClass:ApolloClassCompactPostCellNode]);
    pill.hidden = CGRectIsNull(frame);
    if (!pill.hidden && !CGRectEqualToRect(pill.frame, frame)) pill.frame = frame;
}

static void ApolloSavedPillCellDidLayout(id cell) {
    if (![NSThread isMainThread] || !ApolloSavedListStateForCell(cell)) return;
    [sPillCells addObject:cell];
    ApolloSavedPillUpdateCell(cell);
}

// Adds the pill's line to a comment's layout, inside the overlay Apollo puts the
// saved triangle in (0x10050644c), so the triangle stays in the cell's corner.
static void ApolloSavedPillMakeRoomInComment(id spec) {
    if (!ApolloClassASOverlayLayoutSpec || !ApolloClassASInsetLayoutSpec) return;
    for (int depth = 0; depth < 8 && [spec respondsToSelector:@selector(children)]; depth++) {
        id child = [(ASLayoutSpec *)spec children].firstObject;
        if ([spec isKindOfClass:ApolloClassASOverlayLayoutSpec]) {
            if (![child isKindOfClass:ApolloClassASInsetLayoutSpec]) return;
            UIEdgeInsets insets = ((ASInsetLayoutSpec *)child).insets;
            insets.bottom += kCommentPillRoom;
            ((ASInsetLayoutSpec *)child).insets = insets;
            return;
        }
        spec = child;
    }
}

// MARK: Hooks

%hook _TtC6Apollo17LargePostCellNode
- (void)layout {
    %orig;
    ApolloSavedPillCellDidLayout(self);
}
%end

%hook _TtC6Apollo19CompactPostCellNode
- (void)layout {
    %orig;
    ApolloSavedPillCellDidLayout(self);
}
%end

// The stats are placed after the cell's own layout, and again when they change.
// Don't force them from there with -layoutIfNeeded: it starts from the topmost
// layer waiting for layout, the table, which then loses rows it is adding.
%hook _TtC6Apollo12PostInfoNode
- (void)layout {
    %orig;
    if (!sSavedScreenOpened) return;
    id cell = [(ASDisplayNode *)self supernode];
    if ([cell respondsToSelector:@selector(owningNode)]) ApolloSavedPillCellDidLayout(cell);
}
%end

%hook _TtC6Apollo15CommentCellNode
- (id)layoutSpecThatFits:(struct ApolloTextureSizeRange)range {
    id spec = %orig;
    if (ApolloSavedPillCategories(self).count > 0) ApolloSavedPillMakeRoomInComment(spec);
    return spec;
}

- (void)layout {
    %orig;
    ApolloSavedPillCellDidLayout(self);
}
%end

%hook _TtC6Apollo32SavedPostsCommentsViewController
- (void)viewDidLoad {
    id table = ApolloObjectIvar(self, "tableNode");
    if (table) {
        ApolloSavedListState *state = [ApolloSavedListState new];
        state.controller = self;
        [state update];
        objc_setAssociatedObject(table, &kSavedListStateKey, state, OBJC_ASSOCIATION_RETAIN);
        sSavedScreenOpened = YES;
    }
    %orig;
}
%end

// Picking a category sets the filter, then reloads the table (0x100658b80).
%hook ASTableNode
- (void)reloadData {
    if (sSavedScreenOpened) [(ApolloSavedListState *)objc_getAssociatedObject(self, &kSavedListStateKey) update];
    %orig;
}
%end

%ctor {
    sPillCells = [NSHashTable weakObjectsHashTable];
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloSavedCategoriesChangedNotification
                                                      object:nil
                                                       queue:nil
                                                  usingBlock:^(__unused NSNotification *note) {
        for (id cell in sPillCells.allObjects) {
            // A comment's height depends on having a pill, so measure it again.
            if (ApolloObjectIvar(cell, "comment")) [(ASDisplayNode *)cell setNeedsLayout];
            ApolloSavedPillUpdateCell(cell);
        }
    }];
    ApolloLog(@"[SavedCategories] name pill hooks installed");
}
