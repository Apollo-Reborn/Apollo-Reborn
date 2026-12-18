// ApolloFindInCommentsGlass.xm
//
// Native Liquid Glass treatment for Apollo's in-thread "Find in Comments".
//
// Apollo's comments screen shares its search plumbing with the feed
// (ASTableViewController: an ApolloSearchToolbar resting inside the table with
// an ApolloSearchBarTextField, dismiss button, prev/next chevrons and an "n/m"
// label). What differs is the activation: with searchBarShouldStickToKeyboard
// the toolbar is torn out of the table when the field focuses and docked just
// above the keyboard as [Done] [Find] [^] [v] (sub_1002bea0c / sub_1002bc0b0,
// Apollo 1.15.11), then follows the keyboard down to the screen bottom when it
// hides. The match pipeline underneath is independent of that chrome: the
// text-change handler (Swift vtable slot the ObjC thunk
// textFieldEditingChangedWithSender: dispatches to — CommentsViewController's
// override) rebuilds `commentsSearch` = { Int currentIndex; [Match] matches }
// from the current field text, installs the highlight overlays and scrolls the
// first match into view; the chevron handlers move the index; a query shorter
// than two characters clears the whole state. None of it reads `isSearching`.
//
// On Liquid Glass the feed already replaced Apollo's toolbar with a real
// UISearchController in the navigation bar's palette (ApolloSearchNativeBar.xm:
// the glass pill under the title, in-place activation, scroll-away + pull-
// reveal, continuous collapse). This module gives the comments screen the same
// bar and the same resting behaviour by reusing that machinery — the attach,
// toolbar hide, inset ownership and reveal logic live in ApolloSearchNativeBar,
// gated there on "feed OR comments" — and adds the comments-specific half:
//
//   - a UISearchBar delegate that drives Apollo's find pipeline the way the
//     feed bridge does: mirror the text into Apollo's (hidden) field and call
//     textFieldEditingChangedWithSender: per keystroke. Apollo's field never
//     becomes first responder, so its dock-to-keyboard presentation never runs
//     (nor its refresh-control stash or the isSearching layout branch);
//   - a match navigator in the nav bar's trailing group while a search is
//     live: chevron.up / chevron.down as one custom bar button item, standing
//     in for the collapsible action pill (ApolloNavigationActions.xm: Apollo's
//     sort / more / globe fold into one More pill on Liquid Glass) for the
//     length of the search, with the pill's items restored after. The pill is
//     collapsed first so it neither lingers expanded under the stand-in nor
//     returns expanded. The chevrons call Apollo's own
//     previous/nextResultButtonTappedWithSender:, so the wrap-around, the
//     highlight move and the scroll stay native (and ApolloFindInComments.xm's
//     scroll watchdog + comma multi-term search keep wrapping those calls).
//     The "n/m" count lives in the search field, at its trailing end beside
//     the clear button, the way Safari's find shows its count; where the open
//     field covers the navigator (in the navigation bar, compact width) the
//     field shows its own chevrons beside the count. The title needs
//     no help: #1035's presentation centres it on the bar and only trims a
//     title that would collide with the trailing content, and two chevrons
//     stay well clear of any comments title;
//   - Apollo's own session side effects that still make sense: the floating
//     comment-jump button hides while a search is live, the keyboard dismisses
//     on drag (Apollo resigned its field once a drag reached 200pt/s), the
//     query survives a push and comes back with the bar text + navigator;
//   - Apollo's own ways into a search open the native bar: the hardware-
//     keyboard shortcut, and the ••• menu's Find in Comments row. The row also
//     runs Apollo's keyboard-docked presentation, which is kept out (see
//     "Apollo's own way in").
//
// Ending a search (the native round-glass cancel, or the field's clear button
// on a restored query) drives an empty query — the rebuild's own "< 2
// characters" path clears `commentsSearch` — and, because that path leaves the
// highlight overlays' rendering blocks on their text nodes, puts back the
// rendering block each of those nodes had before the search and redraws it
// (see "Highlight bookkeeping" below for why it is a restore, not a clear).
// That bookkeeping is per comments controller: a search only ever restores
// the nodes of its own thread.
//
// Non-glass is untouched: nothing here runs unless ApolloSearchNativeBar has
// attached a search controller to the comments controller, and it only does so
// on Liquid Glass.
//
// Diagnostics: `log show --predicate 'subsystem == "apollofix"'`, lines tagged
// [FindGlass].

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

#import "ApolloCommon.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloThemeRuntime.h"
#import "ApolloSearchNativeBar.h"
#import "ApolloNavigationActions.h"
#import "ApolloFindInCommentsGlass.h"

@interface _TtC6Apollo22CommentsViewController : UIViewController
- (void)textFieldEditingChangedWithSender:(id)sender;
- (void)nextResultButtonTappedWithSender:(id)sender;
- (void)previousResultButtonTappedWithSender:(id)sender;
- (void)searchCommentsKeyCommandSelected;
@end

// Minimal Texture declarations (resolved at runtime against Apollo's bundled
// AsyncDisplayKit; per-file copies on purpose, see ApolloTextureDecls.h).
@interface ASDisplayNode : NSObject
@property (nonatomic, readonly) BOOL isNodeLoaded;
- (void)setNeedsDisplay;
@end

@interface ASTextNode : ASDisplayNode
- (id)didDisplayNodeContentWithRenderingContext;
- (void)setDidDisplayNodeContentWithRenderingContext:(id)block;
@end

static UITextField *FGApolloField(UIViewController *vc) {
    id field = ApolloObjectIvar(vc, "searchTextField");
    return [field isKindOfClass:[UITextField class]] ? (UITextField *)field : nil;
}

// Apollo's match state, read straight from the Swift struct stored inline in
// ASTableViewController: { Int currentIndex; [CommentsSearchMatch] matches }.
// The array's storage pointer is NULL when no search is active (Apollo's own
// "n/m" renderer, sub_1002bbe18, tests exactly that word); a live array is a
// Swift ContiguousArrayStorage whose element count sits at +0x10.
static BOOL FGReadMatchState(UIViewController *vc, NSInteger *outIndex, NSInteger *outCount) {
    if (!vc) return NO;
    Ivar ivar = class_getInstanceVariable(object_getClass(vc), "commentsSearch");
    if (!ivar) return NO;
    const char *base = (const char *)(__bridge void *)vc + ivar_getOffset(ivar);
    intptr_t index = *(const intptr_t *)base;
    uintptr_t storage = *(const uintptr_t *)(base + sizeof(intptr_t));
    if (storage == 0) return NO;
    intptr_t count = *(const intptr_t *)(storage + 0x10);
    if (count < 0 || count > 1000000) return NO;   // not an array we understand
    if (outIndex) *outIndex = index;
    if (outCount) *outCount = count;
    return YES;
}

NSString *ApolloFindInCommentsGlassPlaceholder(void) {
    return @"Find in Comments";
}

// MARK: - Bridge
//
// One per comments controller (retained by it). Holds the navigator items and
// the session bookkeeping; every reference back to Apollo's objects is weak or
// re-read from the controller's ivars, so a popped screen just lets go.

static const void *kFGBridgeKey     = &kFGBridgeKey;      // VC -> bridge
static const void *kFGNavItemOwnerKey = &kFGNavItemOwnerKey; // UINavigationItem -> weak box of the owning bridge

@interface ApolloFindGlassWeakBox : NSObject
@property (nonatomic, weak) id object;
@end
@implementation ApolloFindGlassWeakBox
@end

// MARK: - Navigator capsule
//
// [^ v] as ONE custom bar button item. UIKit wraps a custom view in its own
// glass platter, so this reads as a capsule where the action pill sat. Two
// 34pt slots (Apollo's own icon slot width) with a little breathing room; the
// count is not in here (it lives in the search field), so the capsule never
// changes width during a search.

static const CGFloat kFGNavigatorHeight = 36.0;  // Apollo's trailing icon slot height
static const CGFloat kFGNavigatorSlot   = 34.0;  // Apollo's icon slot width
static const CGFloat kFGNavigatorInset  = 4.0;   // breathing room inside the capsule (UIKit's platter adds its own)

@interface ApolloFindGlassNavigatorView : UIView
@property (nonatomic, strong) UIButton *previousButton;
@property (nonatomic, strong) UIButton *nextButton;
- (instancetype)initWithSlot:(CGFloat)slot inset:(CGFloat)inset height:(CGFloat)height pointSize:(CGFloat)pointSize;
- (void)setStepEnabled:(BOOL)enabled tint:(UIColor *)tint;
@end

@implementation ApolloFindGlassNavigatorView {
    CGFloat _slot;
    CGFloat _inset;
    CGFloat _height;
}

- (instancetype)init {
    return [self initWithSlot:kFGNavigatorSlot inset:kFGNavigatorInset height:kFGNavigatorHeight pointSize:15.0];
}

- (instancetype)initWithSlot:(CGFloat)slot inset:(CGFloat)inset height:(CGFloat)height pointSize:(CGFloat)pointSize {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    _slot = slot;
    _inset = inset;
    _height = height;
    UIImageSymbolConfiguration *cfg =
        [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightSemibold];

    _previousButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_previousButton setImage:[UIImage systemImageNamed:@"chevron.up" withConfiguration:cfg]
                     forState:UIControlStateNormal];
    _previousButton.accessibilityLabel = @"Previous match";
    [self addSubview:_previousButton];

    _nextButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_nextButton setImage:[UIImage systemImageNamed:@"chevron.down" withConfiguration:cfg]
                 forState:UIControlStateNormal];
    _nextButton.accessibilityLabel = @"Next match";
    [self addSubview:_nextButton];
    CGSize size = [self intrinsicContentSize];
    self.frame = CGRectMake(0.0, 0.0, size.width, size.height);
    return self;
}

- (CGSize)intrinsicContentSize {
    return CGSizeMake(_inset * 2.0 + _slot * 2.0, _height);
}

- (CGSize)sizeThatFits:(CGSize)size {
    return [self intrinsicContentSize];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat height = CGRectGetHeight(self.bounds);
    self.previousButton.frame = CGRectMake(_inset, 0.0, _slot, height);
    self.nextButton.frame = CGRectMake(_inset + _slot, 0.0, _slot, height);
}

- (void)setStepEnabled:(BOOL)enabled tint:(UIColor *)tint {
    for (UIButton *button in @[ self.previousButton, self.nextButton ]) {
        if (button.enabled != enabled) button.enabled = enabled;
        button.tintColor = tint;
    }
}

@end

// MARK: - Count in the search field
//
// "n/m" sits inside the search field, at its trailing end just before the
// clear button (Safari's find puts its count there too). The label is a plain
// subview of the UISearchTextField; the hooks below make room for it in the
// text rect and place it against the clear button's rect, for tagged fields
// only — every other search field pays one associated-object lookup.

static const void *kFGCountLabelKey = &kFGCountLabelKey;   // UISearchTextField -> our count label
static const CGFloat kFGCountGap = 6.0;

static UILabel *FGCountLabelForField(UIView *field) {
    return objc_getAssociatedObject(field, kFGCountLabelKey);
}

static UILabel *FGEnsureCountLabel(UITextField *field) {
    if (!field) return nil;
    UILabel *label = FGCountLabelForField(field);
    if (!label) {
        label = [[UILabel alloc] init];
        label.font = [UIFont monospacedDigitSystemFontOfSize:15.0 weight:UIFontWeightRegular];
        label.textColor = UIColor.secondaryLabelColor;
        label.textAlignment = NSTextAlignmentRight;
        label.userInteractionEnabled = NO;
        label.hidden = YES;
        label.accessibilityTraits = UIAccessibilityTraitStaticText;
        objc_setAssociatedObject(field, kFGCountLabelKey, label, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (label.superview != field) [field addSubview:label];
    return label;
}

static void FGRemoveCountLabel(UITextField *field) {
    UILabel *label = FGCountLabelForField(field);
    if (!label) return;
    [label removeFromSuperview];
    objc_setAssociatedObject(field, kFGCountLabelKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [field setNeedsLayout];
}

static void FGSetCountText(UITextField *field, NSString *text) {
    UILabel *label = FGEnsureCountLabel(field);
    if (!label) return;
    BOOL hide = text.length == 0;
    BOOL changed = label.hidden != hide || ![label.text ?: @"" isEqualToString:text ?: @""];
    if (!changed) return;
    label.text = text;
    [label sizeToFit];
    label.hidden = hide;
    [field setNeedsLayout];
}

// MARK: - Arrows in the search field
//
// With the field in the navigation bar in a compact width (a collapsed iPad
// pane), UIKit stretches the open field across the bar and hides the bar's
// other items, the navigator with them. The field then shows its own [^ v]
// between the count and the clear button.

static const void *kFGFieldArrowsKey = &kFGFieldArrowsKey;   // UISearchTextField -> our arrows
static const CGFloat kFGFieldArrowSlot = 30.0;
static const CGFloat kFGFieldArrowHeight = 30.0;

@interface ApolloFindGlassFieldArrows : ApolloFindGlassNavigatorView
@property (nonatomic, weak) UIViewController *commentsVC;
@end

@implementation ApolloFindGlassFieldArrows
@end

static ApolloFindGlassFieldArrows *FGFieldArrowsForField(UIView *field) {
    return objc_getAssociatedObject(field, kFGFieldArrowsKey);
}

static void FGRemoveFieldArrows(UITextField *field) {
    ApolloFindGlassFieldArrows *arrows = FGFieldArrowsForField(field);
    if (!arrows) return;
    [arrows removeFromSuperview];
    objc_setAssociatedObject(field, kFGFieldArrowsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [field setNeedsLayout];
}

// The open field covers the navigator: it is in the navigation bar, in a
// compact width.
static BOOL FGFieldCoversNavigator(UIViewController *vc) {
    if (!vc) return NO;
    if (@available(iOS 16.0, *)) {
        if (vc.navigationItem.searchBarPlacement == UINavigationItemSearchBarPlacementStacked) return NO;
        return vc.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassCompact;
    }
    return NO;
}

// Shown with the count, while the navigator is out of sight.
static BOOL FGFieldArrowsShown(UIView *field) {
    ApolloFindGlassFieldArrows *arrows = FGFieldArrowsForField(field);
    if (!arrows || arrows.superview != field) return NO;
    UILabel *label = FGCountLabelForField(field);
    if (!label || label.hidden || label.superview != field) return NO;
    return FGFieldCoversNavigator(arrows.commentsVC);
}

// On iOS 26.5 the bar can hand an arrow a tap on the clear button: a point
// the bar's platter misses goes to its subviews unconverted, and a morph
// transform the platter keeps moves it ~30pt left. A touch's own location
// goes through the real transforms, so the arrows check it at touch-down. A
// tap with no touch-down (VoiceOver) still counts.
static const void *kFGArrowTouchMissedKey = &kFGArrowTouchMissedKey;   // arrow button -> @YES

static BOOL FGArrowTouchMissed(UIButton *button) {
    BOOL missed = objc_getAssociatedObject(button, kFGArrowTouchMissedKey) != nil;
    objc_setAssociatedObject(button, kFGArrowTouchMissedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return missed;
}

// Width the count (and the arrows beside it) take out of the text rect, 0 when
// nothing is shown.
static CGFloat FGCountReservedWidth(UIView *field) {
    UILabel *label = FGCountLabelForField(field);
    if (!label || label.hidden || label.superview != field) return 0.0;
    CGFloat width = CGRectGetWidth(label.bounds) + kFGCountGap;
    if (FGFieldArrowsShown(field)) width += CGRectGetWidth(FGFieldArrowsForField(field).bounds) + kFGCountGap;
    return width;
}

%hook UISearchTextField

- (CGRect)textRectForBounds:(CGRect)bounds {
    CGRect rect = %orig;
    CGFloat reserved = FGCountReservedWidth(self);
    if (reserved > 0.0 && reserved < CGRectGetWidth(rect)) rect.size.width -= reserved;
    return rect;
}

- (CGRect)editingRectForBounds:(CGRect)bounds {
    CGRect rect = %orig;
    CGFloat reserved = FGCountReservedWidth(self);
    if (reserved > 0.0 && reserved < CGRectGetWidth(rect)) rect.size.width -= reserved;
    return rect;
}

- (void)layoutSubviews {
    %orig;
    UILabel *label = FGCountLabelForField(self);
    if (!label) return;
    ApolloFindGlassFieldArrows *arrows = FGFieldArrowsForField(self);
    BOOL showArrows = FGFieldArrowsShown(self);
    if (arrows && arrows.hidden == showArrows) {
        arrows.hidden = !showArrows;
        ApolloLog(@"[FindGlass] field arrows %@", showArrows ? @"shown (navigator covered)" : @"hidden");
    }
    if (label.hidden || label.superview != self) return;
    // Against the clear button's slot (present whenever the field has text,
    // which it always does while a count shows), vertically on the text line.
    CGRect clear = [self clearButtonRectForBounds:self.bounds];
    CGFloat right = CGRectGetWidth(clear) > 0.0 ? CGRectGetMinX(clear) - kFGCountGap
                                                : CGRectGetWidth(self.bounds) - 12.0;
    if (showArrows) {
        CGSize arrowsSize = arrows.bounds.size;
        arrows.frame = CGRectMake(round(right - arrowsSize.width),
                                  round((CGRectGetHeight(self.bounds) - arrowsSize.height) / 2.0),
                                  arrowsSize.width, arrowsSize.height);
        right = CGRectGetMinX(arrows.frame) - kFGCountGap;
    }
    CGSize size = label.bounds.size;
    label.frame = CGRectMake(round(right - size.width),
                             round((CGRectGetHeight(self.bounds) - size.height) / 2.0),
                             size.width, size.height);
    // UIKit fades the field's own views as the bar scrolls away, but not the
    // count. Follow the text, not the magnifier: at accessibility text sizes
    // UIKit hides the magnifier whenever the field has text.
    UIView *text = self.textInputView;
    CGFloat alpha = text ? text.alpha : 1.0;
    if (label.alpha != alpha) label.alpha = alpha;
    if (showArrows && arrows.alpha != alpha) arrows.alpha = alpha;
}

%end

@interface ApolloFindInCommentsGlassBridge : NSObject <UISearchBarDelegate, UISearchControllerDelegate>
@property (nonatomic, weak) UIViewController *commentsVC;
// This search's highlight bookkeeping (see "Highlight bookkeeping" below):
// weak text node -> the rendering block it had before Apollo's first
// replacement (NSNull for none). Per bridge, so a search only ever restores
// nodes of its own thread — a searched thread left on the navigation stack
// keeps its map while another thread searches and ends.
@property (nonatomic, strong) NSMapTable<ASTextNode *, id> *originalBlocks;
- (void)runApolloSelection:(dispatch_block_t)call;
- (void)noteHighlightedNode:(ASTextNode *)node;
- (void)restoreHighlights;
@property (nonatomic, strong) UIBarButtonItem *navigatorItem;          // the one trailing item: [^ v]
@property (nonatomic, strong) ApolloFindGlassNavigatorView *navigatorView;
@property (nonatomic, copy) NSArray<UIBarButtonItem *> *savedRightItems; // Apollo's items, restored after the search
@property (nonatomic, assign) BOOL navigatorInstalled;
@property (nonatomic, assign) BOOL applyingItems;   // our own rightBarButtonItems writes pass the hook below
@property (nonatomic, assign) BOOL transitioning;   // between viewWillDisappear and viewDidAppear
@property (nonatomic, strong) NSNumber *savedKeyboardDismissMode;
@property (nonatomic, strong) NSNumber *savedJumpButtonAlpha;
- (void)beginSearch;
@end

// The bridge whose Apollo call is running: the node setter hook hands the
// highlighted nodes to it, and only it (see "Highlight bookkeeping").
static __weak ApolloFindInCommentsGlassBridge *sFGTrackingBridge = nil;

static ApolloFindInCommentsGlassBridge *FGBridge(UIViewController *vc, BOOL create) {
    if (!vc) return nil;
    ApolloFindInCommentsGlassBridge *bridge = objc_getAssociatedObject(vc, kFGBridgeKey);
    if (!bridge && create) {
        bridge = [[ApolloFindInCommentsGlassBridge alloc] init];
        bridge.commentsVC = vc;
        objc_setAssociatedObject(vc, kFGBridgeKey, bridge, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return bridge;
}

static ApolloFindInCommentsGlassBridge *FGBridgeOwningNavItem(UINavigationItem *navItem) {
    ApolloFindGlassWeakBox *box = objc_getAssociatedObject(navItem, kFGNavItemOwnerKey);
    return box.object;
}

void ApolloFindInCommentsTrackSelection(UIViewController *vc, dispatch_block_t selection) {
    [FGBridge(vc, YES) runApolloSelection:selection];
}

void ApolloFindInCommentsRestoreHighlights(UIViewController *vc) {
    [FGBridge(vc, NO) restoreHighlights];
}

id ApolloFindInCommentsGlassBridgeForController(UIViewController *vc) {
    return FGBridge(vc, YES);
}

BOOL ApolloFindInCommentsGlassOwnsRightItems(UINavigationItem *navItem) {
    if (!navItem) return NO;
    ApolloFindInCommentsGlassBridge *bridge = FGBridgeOwningNavItem(navItem);
    return bridge != nil && bridge.navigatorInstalled;
}

// UIKit's platter wraps a custom view with about 9pt a side (a 94pt platter around the
// 76pt navigator, iOS 26.5 and 27.0); used only until the real platter exists.
static const CGFloat kFGPlatterInset = 9.0;

CGRect ApolloFindInCommentsGlassTrailingFrame(UINavigationItem *navItem, UIView *view) {
    ApolloFindInCommentsGlassBridge *bridge = FGBridgeOwningNavItem(navItem);
    if (!bridge || !bridge.navigatorInstalled || !view) return CGRectNull;
    UIView *navigator = bridge.navigatorView;
    CGFloat width = navigator.intrinsicContentSize.width + 2.0 * kFGPlatterInset;
    if (navigator.window && navigator.window == view.window) {
        UIView *platter = navigator.superview;
        while (platter && ![NSStringFromClass(platter.class) containsString:@"NavigationBarPlatterView"]) {
            platter = platter.superview;
        }
        UIView *edge = platter ?: navigator;
        CGRect frame = [edge.superview convertRect:edge.frame toView:view];
        // iOS 26.5 hands the navigator the outgoing pill's platter and animates it down
        // to the navigator's size (120 → 84pt over ~0.3s), its model frame following at
        // the end; until it has the navigator's width it is still the outgoing edge.
        if (CGRectGetWidth(frame) >= 1.0 && CGRectGetWidth(frame) <= width + 1.0) return frame;
    }
    // Not laid out at the navigator's size yet: the slot it takes, from the trailing
    // margin in.
    CGFloat margin = MAX(16.0, view.layoutMargins.right);
    return CGRectMake(CGRectGetMaxX(view.bounds) - margin - width, CGRectGetMinY(view.bounds),
                      width, CGRectGetHeight(view.bounds));
}

static UIScrollView *FGTableForVC(UIViewController *vc) {
    id tableNode = ApolloObjectIvar(vc, "tableNode");
    UIView *tv = ApolloNodeView(tableNode);
    return [tv isKindOfClass:[UIScrollView class]] ? (UIScrollView *)tv : nil;
}

static UIView *FGJumpButton(UIViewController *vc) {
    id button = ApolloObjectIvar(vc, "commentJumpButton");
    return [button isKindOfClass:[UIView class]] ? (UIView *)button : nil;
}

static UIColor *FGAccent(UIViewController *vc) {
    return ApolloThemeAccentColor() ?: vc.navigationController.navigationBar.tintColor ?: UIColor.systemBlueColor;
}

@implementation ApolloFindInCommentsGlassBridge

// MARK: navigator items

- (void)buildItemsIfNeeded {
    if (self.navigatorItem) return;
    ApolloFindGlassNavigatorView *view = [[ApolloFindGlassNavigatorView alloc] init];
    [view.previousButton addTarget:self action:@selector(previousTapped:) forControlEvents:UIControlEventTouchUpInside];
    [view.nextButton addTarget:self action:@selector(nextTapped:) forControlEvents:UIControlEventTouchUpInside];
    self.navigatorView = view;
    self.navigatorItem = [[UIBarButtonItem alloc] initWithCustomView:view];
}

// The field's own arrows ("Arrows in the search field"); the field shows them
// only while the navigator is covered.
- (void)attachFieldArrows {
    UIViewController *vc = self.commentsVC;
    UITextField *field = vc.navigationItem.searchController.searchBar.searchTextField;
    if (!field) return;
    ApolloFindGlassFieldArrows *arrows = FGFieldArrowsForField(field);
    if (!arrows) {
        arrows = [[ApolloFindGlassFieldArrows alloc] initWithSlot:kFGFieldArrowSlot inset:0.0
                                                           height:kFGFieldArrowHeight pointSize:14.0];
        for (UIButton *button in @[ arrows.previousButton, arrows.nextButton ]) {
            [button addTarget:self action:@selector(fieldArrowTouchDown:forEvent:) forControlEvents:UIControlEventTouchDown];
        }
        [arrows.previousButton addTarget:self action:@selector(fieldPreviousTapped:) forControlEvents:UIControlEventTouchUpInside];
        [arrows.nextButton addTarget:self action:@selector(fieldNextTapped:) forControlEvents:UIControlEventTouchUpInside];
        arrows.hidden = YES;
        objc_setAssociatedObject(field, kFGFieldArrowsKey, arrows, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    arrows.commentsVC = vc;
    if (arrows.superview != field) {
        [field addSubview:arrows];
        [field setNeedsLayout];
    }
}

// Only a touch that starts on the arrow counts (FGArrowTouchMissed).
- (void)fieldArrowTouchDown:(UIButton *)sender forEvent:(UIEvent *)event {
    UITouch *touch = [event touchesForView:sender].anyObject ?: event.allTouches.anyObject;
    BOOL missed = touch && !CGRectContainsPoint(CGRectInset(sender.bounds, -1.0, -1.0), [touch locationInView:sender]);
    objc_setAssociatedObject(sender, kFGArrowTouchMissedKey, missed ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (missed) {
        ApolloLog(@"[FindGlass] field arrow: ignoring a touch outside it at %@",
                  NSStringFromCGPoint([touch locationInView:sender]));
    }
}

- (void)fieldPreviousTapped:(UIButton *)sender {
    if (!FGArrowTouchMissed(sender)) [self previousTapped:sender];
}

- (void)fieldNextTapped:(UIButton *)sender {
    if (!FGArrowTouchMissed(sender)) [self nextTapped:sender];
}

- (NSArray<UIBarButtonItem *> *)navigatorItems {
    [self buildItemsIfNeeded];
    return @[self.navigatorItem];
}

// Only the bridge places the navigator, so any write that keeps it is ours.
// Other setter hooks may add their own items beside it (the Duo's layout
// control); refusing those writes leaves the bar out of step with what they
// expect, and they write again from inside the setter until the stack runs out.
- (BOOL)itemsAreOurs:(NSArray<UIBarButtonItem *> *)items {
    return self.navigatorItem && [items indexOfObjectIdenticalTo:self.navigatorItem] != NSNotFound;
}

// Reflect Apollo's match state into the navigator: "n/m" (Apollo's own label
// format, "0/0" for a query with no hits, an empty slot while no search is
// active) and chevrons enabled only when there is something to step through.
- (void)updateNavigator {
    UIViewController *vc = self.commentsVC;
    if (!vc || !self.navigatorView) return;
    NSInteger index = 0, count = 0;
    BOOL active = FGReadMatchState(vc, &index, &count);
    NSString *text = @"";
    if (active) text = count > 0 ? [NSString stringWithFormat:@"%ld/%ld", (long)(index + 1), (long)count] : @"0/0";
    UITextField *searchField = vc.navigationItem.searchController.searchBar.searchTextField;
    FGSetCountText(searchField, text);
    if (self.navigatorInstalled) [self attachFieldArrows];
    BOOL enable = active && count > 0;
    UIColor *accent = FGAccent(vc);
    [self.navigatorView setStepEnabled:enable tint:accent];
    [FGFieldArrowsForField(searchField) setStepEnabled:enable tint:accent];
}

// The modern bar cross-fades an animated trailing-item change on iOS 26, but
// on iOS 27 an animated change made while the search presentation (or its
// dismissal) is running is deferred until well after it — measured at over a
// second before the chevrons, the cancel button and, on cancel, Apollo's items
// showed up. The non-animated swap lands at once there; the navigator's own
// fades below run either way.
static BOOL FGAnimatedItemSwap(void) {
    if (@available(iOS 27.0, *)) return NO;
    return YES;
}

// Where the swap cannot animate, the outgoing views are cross-faded by hand:
// snapshots of them are laid over the navigation bar at their current frames
// before the swap, then faded out and removed. The swap itself still lands at
// once — an item change made while the bar's search transition is in flight
// is only applied when that transition ends, so it cannot wait for a fade.
static NSArray<UIView *> *FGSnapshotsOverBar(NSArray<UIView *> *views) {
    NSMutableArray<UIView *> *snapshots = [NSMutableArray array];
    for (UIView *view in views) {
        UIView *host = view.superview;
        while (host && ![host isKindOfClass:UINavigationBar.class]) host = host.superview;
        if (!host || !view.window || view.alpha < 0.01) continue;
        UIView *snapshot = [view snapshotViewAfterScreenUpdates:NO];
        if (!snapshot) continue;
        snapshot.frame = [view.superview convertRect:view.frame toView:host];
        snapshot.userInteractionEnabled = NO;
        [host addSubview:snapshot];
        [snapshots addObject:snapshot];
    }
    return snapshots;
}

static void FGFadeOutAndRemove(NSArray<UIView *> *snapshots) {
    if (snapshots.count == 0) return;
    [UIView animateWithDuration:0.15 delay:0 options:UIViewAnimationOptionCurveEaseIn
                     animations:^{ for (UIView *view in snapshots) view.alpha = 0.0; }
                     completion:^(BOOL finished) { for (UIView *view in snapshots) [view removeFromSuperview]; }];
}

static NSArray<UIView *> *FGCustomViews(NSArray<UIBarButtonItem *> *items) {
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    for (UIBarButtonItem *item in items) if (item.customView) [views addObject:item.customView];
    return views;
}

- (void)installNavigator {
    UIViewController *vc = self.commentsVC;
    UINavigationItem *navItem = vc.navigationItem;
    if (!vc || !navItem || self.navigatorInstalled) return;
    [self buildItemsIfNeeded];

    // Fold the action pill before taking its place, so it is not left expanded
    // behind the navigator and does not come back expanded with its items.
    ApolloNavigationActionsCollapse(navItem);
    NSArray<UIBarButtonItem *> *current = navItem.rightBarButtonItems;
    if (![self itemsAreOurs:current]) self.savedRightItems = current;

    ApolloFindGlassWeakBox *box = objc_getAssociatedObject(navItem, kFGNavItemOwnerKey);
    if (!box) {
        box = [ApolloFindGlassWeakBox new];
        objc_setAssociatedObject(navItem, kFGNavItemOwnerKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    box.object = self;
    // Ownership is flagged BEFORE the write so the globe merge in
    // ApolloTranslation.xm (which runs from the setter hook) stands down.
    self.navigatorInstalled = YES;
    FGEnsureCountLabel(vc.navigationItem.searchController.searchBar.searchTextField);
    // The modern bar fades Apollo's outgoing items (where the swap animates)
    // but drops a custom view in without a transition, so the navigator fades
    // itself in behind the swap.
    ApolloFindGlassNavigatorView *navigator = self.navigatorView;
    [UIView performWithoutAnimation:^{ navigator.alpha = 0.0; }];
    BOOL animated = FGAnimatedItemSwap();
    NSArray<UIView *> *outgoing = animated ? @[] : FGSnapshotsOverBar(FGCustomViews(current));
    self.applyingItems = YES;
    [navItem setRightBarButtonItems:[self navigatorItems] animated:animated];
    self.applyingItems = NO;
    FGFadeOutAndRemove(outgoing);
    [UIView animateWithDuration:0.25 delay:0.05 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ navigator.alpha = 1.0; } completion:nil];

    // Apollo hides its floating comment-jump button for the length of a search
    // (its presentation sets alpha 0, the dismiss restores it); it would
    // otherwise compete with the navigator for "go to the next thing".
    UIView *jump = FGJumpButton(vc);
    if (jump && !self.savedJumpButtonAlpha) {
        self.savedJumpButtonAlpha = @(jump.alpha);
        jump.alpha = 0.0;
    }
    // Apollo resigned its own field once a drag got going; with the field in
    // the palette the table's dismiss mode does the same job.
    UIScrollView *table = FGTableForVC(vc);
    if (table && !self.savedKeyboardDismissMode) {
        self.savedKeyboardDismissMode = @(table.keyboardDismissMode);
        table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    }
    [self updateNavigator];
    ApolloLog(@"[FindGlass] navigator installed (saved %lu trailing items)", (unsigned long)self.savedRightItems.count);
}

- (void)removeNavigator {
    UIViewController *vc = self.commentsVC;
    UINavigationItem *navItem = vc.navigationItem;
    if (!self.navigatorInstalled) return;
    self.navigatorInstalled = NO;
    if (navItem) {
        // The reverse of the install: a custom view is removed without a
        // transition, so fade the navigator out first, then let the bar fade
        // Apollo's items back in. The restore is skipped if something else has
        // replaced the trailing items meanwhile.
        NSArray<UIBarButtonItem *> *restore = self.savedRightItems;
        ApolloFindGlassNavigatorView *navigator = self.navigatorView;
        BOOL animated = FGAnimatedItemSwap();
        if (animated) {
            // The bar cross-fades the standard items back; the navigator, a
            // custom view it would drop without a transition, fades out first.
            // The restore is skipped if the search was re-entered during the
            // fade or something else replaced the trailing items meanwhile.
            __weak typeof(self) weakSelf = self;
            void (^swap)(void) = ^{
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf || strongSelf.navigatorInstalled || ![strongSelf itemsAreOurs:navItem.rightBarButtonItems]) return;
                strongSelf.applyingItems = YES;
                [navItem setRightBarButtonItems:restore animated:YES];
                strongSelf.applyingItems = NO;
                [UIView performWithoutAnimation:^{ navigator.alpha = 1.0; }];
            };
            if (navigator.window) {
                [UIView animateWithDuration:0.15 delay:0 options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState
                                 animations:^{ navigator.alpha = 0.0; }
                                 completion:^(BOOL finished) { swap(); }];
            } else {
                swap();
            }
        } else {
            // Immediate swap, cross-faded by hand: a snapshot of the navigator
            // fades out over the returning items, which fade in themselves.
            NSArray<UIView *> *outgoing = FGSnapshotsOverBar(@[navigator]);
            NSArray<UIView *> *incoming = FGCustomViews(restore);
            for (UIView *view in incoming) view.alpha = 0.0;
            self.applyingItems = YES;
            [navItem setRightBarButtonItems:restore animated:NO];
            self.applyingItems = NO;
            FGFadeOutAndRemove(outgoing);
            [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseOut
                             animations:^{ for (UIView *view in incoming) view.alpha = 1.0; } completion:nil];
        }
    }
    self.savedRightItems = nil;
    FGRemoveCountLabel(vc.navigationItem.searchController.searchBar.searchTextField);
    FGRemoveFieldArrows(vc.navigationItem.searchController.searchBar.searchTextField);
    UIView *jump = FGJumpButton(vc);
    if (jump && self.savedJumpButtonAlpha) jump.alpha = self.savedJumpButtonAlpha.doubleValue;
    self.savedJumpButtonAlpha = nil;
    UIScrollView *table = FGTableForVC(vc);
    if (table && self.savedKeyboardDismissMode) {
        table.keyboardDismissMode = (UIScrollViewKeyboardDismissMode)self.savedKeyboardDismissMode.integerValue;
    }
    self.savedKeyboardDismissMode = nil;
    ApolloLog(@"[FindGlass] navigator removed");
}

// MARK: driving Apollo

// Mirror the text into Apollo's hidden field and run its text-change handler:
// the CommentsViewController override rebuilds the match list from the field's
// text, installs the highlights and scrolls the first match into view (the
// scroll watchdog and the comma multi-term search in ApolloFindInComments.xm
// wrap that same call).
- (void)driveQuery:(NSString *)text {
    UIViewController *vc = self.commentsVC;
    UITextField *field = FGApolloField(vc);
    if (!vc || !field) return;
    NSString *query = text ?: @"";
    if (![field.text isEqualToString:query]) field.text = query;
    if ([vc respondsToSelector:@selector(textFieldEditingChangedWithSender:)]) {
        [self runApolloSelection:^{
            ((void (*)(id, SEL, id))objc_msgSend)(vc, @selector(textFieldEditingChangedWithSender:), field);
        }];
    }
    [self updateNavigator];
}

// End the search: Apollo's rebuild clears its match state for a query under
// two characters, then the leftover highlight blocks go, then Apollo's items
// come back.
- (void)endSearch {
    UIViewController *vc = self.commentsVC;
    if (!vc) return;
    UITextField *field = FGApolloField(vc);
    BOOL hadQuery = field.text.length > 0;
    if (hadQuery || FGReadMatchState(vc, NULL, NULL)) [self driveQuery:@""];
    [self restoreHighlights];
    [self removeNavigator];
    ApolloLog(@"[FindGlass] search ended (hadQuery=%d)", (int)hadQuery);
}

// Open the native search and put the cursor in it, as a tap on the bar does:
// Apollo's own ways into Find in Comments (the menu row, Cmd-F) land here.
// Activation shows the bar wherever the thread is scrolled; the delegate's
// begin-editing installs the navigator.
- (void)beginSearch {
    UISearchController *sc = self.commentsVC.navigationItem.searchController;
    if (!sc) return;
    if (!sc.active) sc.active = YES;
    [sc.searchBar becomeFirstResponder];
}

- (void)previousTapped:(id)sender {
    UIViewController *vc = self.commentsVC;
    if (!vc) return;
    if ([vc respondsToSelector:@selector(previousResultButtonTappedWithSender:)]) {
        [self runApolloSelection:^{
            ((void (*)(id, SEL, id))objc_msgSend)(vc, @selector(previousResultButtonTappedWithSender:), sender);
        }];
    }
    [self updateNavigator];
}

- (void)nextTapped:(id)sender {
    UIViewController *vc = self.commentsVC;
    if (!vc) return;
    if ([vc respondsToSelector:@selector(nextResultButtonTappedWithSender:)]) {
        [self runApolloSelection:^{
            ((void (*)(id, SEL, id))objc_msgSend)(vc, @selector(nextResultButtonTappedWithSender:), sender);
        }];
    }
    [self updateNavigator];
}

// MARK: UISearchBarDelegate

- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar {
    if (!self.commentsVC) return;
    [self installNavigator];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    if (!self.commentsVC) return;
    // An empty change with the field unfocused is one of two things (same
    // split the feed bridge makes). During a push it is UIKit clearing the bar
    // as it deactivates the search UI — ignore it, the query lives on Apollo's
    // field and comes back with the screen. At rest it is the clear button on a
    // restored query: that ends the search.
    if (searchText.length == 0 && !searchBar.isFirstResponder) {
        if (!self.transitioning) [self endSearch];
        return;
    }
    if (!self.navigatorInstalled) [self installNavigator];
    [self driveQuery:searchText];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    // Apollo's return key drops the keyboard and keeps the search up; the
    // matches, highlights and navigator all stay for stepping through.
    [searchBar resignFirstResponder];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    if (searchBar.text.length > 0) searchBar.text = @"";
    [self endSearch];
}

// MARK: UISearchControllerDelegate

- (void)didDismissSearchController:(UISearchController *)searchController {
    // A push deactivates the search UI too; the search comes back with the screen.
    if (self.transitioning || !self.commentsVC) return;
    ApolloNativeFeedSearchEndIdleFindSearch(self.commentsVC);
}

// MARK: - Highlight bookkeeping
//
// Apollo installs each match's highlight as a rendering block on the match's
// text node (setDidDisplayNodeContentWithRenderingContext:) and never removes
// it — a node that drops out of the match list keeps redrawing its stale range
// until the cell is recycled, and clearing the search leaves the current
// match's highlight behind the same way. That setter is not the search's
// alone: MarkdownNode gives every comment body's text node a rendering block
// of its own when it builds it (and MarkdownTableCellNode its cells), so the
// highlight block REPLACES drawing the comment relies on. Two rules keep this
// safe: the tracking window is opened only around Apollo's rebuild / selection
// calls (-runApolloSelection:), where the blocks are installed synchronously,
// and never while merely scrolling a live search; and what we remember per
// node is the block that was there BEFORE Apollo's first replacement, so
// ending the search puts that original back (nil for a node that had none)
// and redraws — rather than blanking the node.
//
// The map lives on the bridge, i.e. per comments controller: only the bridge
// whose Apollo call is running is handed the nodes (sFGTrackingBridge is set
// for exactly that synchronous window), and ending a search restores only that
// thread's nodes. A searched thread further down the navigation stack keeps
// its own map untouched while the thread on top searches and ends. The hook
// is a static-pointer test outside the window.

// Run one of Apollo's match-changing calls with this bridge receiving the
// nodes Apollo installs highlight blocks on. Re-entrant: the previous tracker
// (normally nil) is put back afterwards.
- (void)runApolloSelection:(dispatch_block_t)call {
    ApolloFindInCommentsGlassBridge *previous = sFGTrackingBridge;
    sFGTrackingBridge = self;
    call();
    sFGTrackingBridge = previous;
}

// Called from the setter hook BEFORE the replacement lands: the node's current
// block is still the original. First sight wins — a later re-selection of the
// same node sees Apollo's highlight block as "current", which is not it.
- (void)noteHighlightedNode:(ASTextNode *)node {
    if (!node) return;
    if (!self.originalBlocks) self.originalBlocks = [NSMapTable weakToStrongObjectsMapTable];
    if ([self.originalBlocks objectForKey:node]) return;
    id original = nil;
    if ([node respondsToSelector:@selector(didDisplayNodeContentWithRenderingContext)]) {
        original = [node didDisplayNodeContentWithRenderingContext];
    }
    [self.originalBlocks setObject:(original ?: (id)NSNull.null) forKey:node];
}

// Put every tracked node's pre-search rendering block back and redraw it.
- (void)restoreHighlights {
    NSMapTable<ASTextNode *, id> *map = self.originalBlocks;
    self.originalBlocks = nil;
    if (map.count == 0) return;
    NSUInteger restored = 0;
    for (ASTextNode *node in map.keyEnumerator) {
        id original = [map objectForKey:node];
        if (original == (id)NSNull.null) original = nil;
        if ([node respondsToSelector:@selector(setDidDisplayNodeContentWithRenderingContext:)]) {
            [node setDidDisplayNodeContentWithRenderingContext:original];
        }
        if ([node isNodeLoaded]) [node setNeedsDisplay];
        restored++;
    }
    ApolloLog(@"[FindGlass] restored %lu text nodes' pre-search rendering", (unsigned long)restored);
}

@end

%hook ASTextNode
- (void)setDidDisplayNodeContentWithRenderingContext:(id)block {
    ApolloFindInCommentsGlassBridge *tracker = sFGTrackingBridge;
    if (tracker && block) [tracker noteHighlightedNode:(ASTextNode *)self];
    %orig;
}
%end

%hook ASTextNode2
- (void)setDidDisplayNodeContentWithRenderingContext:(id)block {
    ApolloFindInCommentsGlassBridge *tracker = sFGTrackingBridge;
    if (tracker && block) [tracker noteHighlightedNode:(ASTextNode *)self];
    %orig;
}
%end

// MARK: - Appearance hooks (called from ApolloSearchNativeBar.xm)

void ApolloFindInCommentsGlassViewWillAppear(UIViewController *vc) {
    ApolloFindInCommentsGlassBridge *bridge = FGBridge(vc, NO);
    if (!bridge) return;
    // Returning to a live search (back from a link or a profile opened out of a
    // comment): UIKit cleared the bar when the search UI deactivated for the
    // push, Apollo's field still holds the query. Put the text back and keep the
    // navigator up so the matches can still be stepped through or the search
    // ended.
    UITextField *field = FGApolloField(vc);
    UISearchBar *bar = vc.navigationItem.searchController.searchBar;
    if (field.text.length > 0) {
        if (bar && ![bar.text isEqualToString:field.text]) bar.text = field.text;
        [bridge installNavigator];
        [bridge updateNavigator];
    } else if (bridge.navigatorInstalled && !FGReadMatchState(vc, NULL, NULL) && !vc.navigationItem.searchController.active) {
        // A cancelled forward swipe leaves an empty search open: keep its navigator.
        [bridge removeNavigator];
    }
}

void ApolloFindInCommentsGlassViewDidAppear(UIViewController *vc) {
    ApolloFindInCommentsGlassBridge *bridge = FGBridge(vc, NO);
    bridge.transitioning = NO;
}

void ApolloFindInCommentsGlassViewWillDisappear(UIViewController *vc) {
    ApolloFindInCommentsGlassBridge *bridge = FGBridge(vc, NO);
    bridge.transitioning = YES;
}

// MARK: - Apollo's own way in (the Find in Comments row)
//
// The ••• menu's Find in Comments row (Action kind 57, built in sub_100727984)
// runs a single closure, sub_100716960 in Apollo 1.15.11: focus the search
// field, run the keyboard-docked presentation (sub_1002bea0c), hide the
// comment-jump button. The field refuses focus while the native bar is
// attached (ApolloSearchNativeBar.xm), so the row did nothing visible (#1444),
// yet the presentation still ran and left the thread half in Apollo's search
// mode:
//   - isSearching set, which switches Apollo's layout to its search-active
//     shape: scrolling back to the top then parks the native bar part way
//     collapsed (37 of 54pt, an empty capsule) until it is tapped;
//   - the list's refresh control detached into priorRefreshControl, for a
//     dismiss that never comes;
//   - the jump button hidden for good, the hidden toolbar re-framed.
//
// The closure's first step is the field's focus request, so the native bar
// opens from there, as a tap on it would. The presentation runs next. Its
// guard reads five toolbar ivars, then asks the controller for its
// navigationController before it writes anything; answering exactly that
// message with nil returns it untouched. The answer is armed only when the
// rest of that guard holds, so the next navigationController message to this
// controller IS the guard's: nothing between the field hook's return and it
// sends one (the closure releases the field and reloads its weak self). An
// unused answer is dropped on the next main-queue turn.

// The controller whose next navigationController message is the docked
// presentation's guard. Compared, never messaged.
static void *sFGSkipDockedPresentationFor = NULL;

// sub_1002bea0c's guard, in its order.
static BOOL FGDockedPresentationWouldRun(UIViewController *vc) {
    return ApolloObjectIvar(vc, "upperToolbar") && ApolloObjectIvar(vc, "searchTextField") &&
           ApolloObjectIvar(vc, "dismissSearchBarButton") && ApolloObjectIvar(vc, "nextResultButton") &&
           ApolloObjectIvar(vc, "previousResultButton") && vc.navigationController.navigationBar != nil;
}

void ApolloFindInCommentsGlassApolloFieldFocusRequested(UIViewController *vc) {
    ApolloFindInCommentsGlassBridge *bridge = FGBridge(vc, NO);
    if (!bridge || !vc.navigationItem.searchController) return;
    // Apollo re-focusing a search of its own (its return-to-screen restore)
    // presents nothing after the focus; it only runs while isSearching is set,
    // which nothing on this screen sets once the row is handled here.
    if (ApolloReadBoolIvar(vc, "isSearching", NO)) return;
    UIView *jump = FGJumpButton(vc);
    CGFloat jumpAlpha = jump.alpha;
    [bridge beginSearch];
    BOOL skip = FGDockedPresentationWouldRun(vc);
    ApolloLog(@"[FindGlass] Find in Comments row: opened the native bar (editing=%d, docked presentation %@)",
              (int)bridge.navigatorInstalled, skip ? @"skipped" : @"not running");
    // The row hides the jump button next. A search that started hides and
    // restores it itself (begin-editing above saved its alpha first); if the
    // bar could not take focus, nothing else would bring the button back.
    void *armed = (__bridge void *)vc;
    __weak UIView *weakJump = jump;
    __weak ApolloFindInCommentsGlassBridge *weakBridge = bridge;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (sFGSkipDockedPresentationFor == armed) {
            // Tripwire: the presentation never asked (Apollo's closure changed?).
            sFGSkipDockedPresentationFor = NULL;
            ApolloLog(@"[FindGlass] docked presentation never ran its guard; dropped the skip");
        }
        ApolloFindInCommentsGlassBridge *strongBridge = weakBridge;
        UIView *button = weakJump;
        if (button && strongBridge && !strongBridge.navigatorInstalled &&
            !strongBridge.savedJumpButtonAlpha && button.alpha < 0.01) {
            button.alpha = jumpAlpha;
        }
    });
    // Last: from here on, nothing may message the controller before the
    // presentation's guard does.
    if (skip) sFGSkipDockedPresentationFor = armed;
}

// MARK: - Hooks

// Apollo rebuilds its trailing items on various events (the moderator button
// after the mod-status load, sort changes) and re-sets them wholesale. While the
// navigator owns the trailing group, take those writes as the new "restore"
// set instead of letting them replace the chevrons mid-search.
%hook UINavigationItem

- (void)setRightBarButtonItems:(NSArray<UIBarButtonItem *> *)items animated:(BOOL)animated {
    ApolloFindInCommentsGlassBridge *bridge = FGBridgeOwningNavItem(self);
    if (bridge && bridge.navigatorInstalled && !bridge.applyingItems && ![bridge itemsAreOurs:items]) {
        bridge.savedRightItems = items;
        return;
    }
    %orig;
}

- (void)setRightBarButtonItem:(UIBarButtonItem *)item animated:(BOOL)animated {
    ApolloFindInCommentsGlassBridge *bridge = FGBridgeOwningNavItem(self);
    if (bridge && bridge.navigatorInstalled && !bridge.applyingItems) {
        bridge.savedRightItems = item ? @[item] : @[];
        return;
    }
    %orig;
}

%end

%hook _TtC6Apollo22CommentsViewController

// The hardware-keyboard shortcut (Cmd-F) focuses Apollo's field directly and
// runs its dock-to-keyboard presentation without going through the delegate.
// With the native bar attached, route it to the palette instead.
- (void)searchCommentsKeyCommandSelected {
    // Search Bars Off: the shortcut gets a Find search, as the menu row does.
    ApolloNativeFeedSearchAttachFindSearch(self);
    ApolloFindInCommentsGlassBridge *bridge = FGBridge(self, NO);
    if (bridge && self.navigationItem.searchController) {
        [bridge beginSearch];
        ApolloNativeFeedSearchEndIdleFindSearch(self);
        return;
    }
    %orig;
}

// The docked presentation's guard (see "Apollo's own way in"): one nil answer,
// armed by the field hook for exactly this message.
- (UINavigationController *)navigationController {
    if (sFGSkipDockedPresentationFor && sFGSkipDockedPresentationFor == (__bridge void *)self &&
        NSThread.isMainThread) {
        sFGSkipDockedPresentationFor = NULL;
        ApolloLog(@"[FindGlass] kept Apollo's keyboard-docked find bar out");
        return nil;
    }
    return %orig;
}

%end

%ctor {
    %init;
    ApolloLog(@"[FindGlass] hooks installed (native glass Find in Comments)");
}
