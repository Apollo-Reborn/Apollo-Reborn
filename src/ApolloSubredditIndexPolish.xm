#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <UIKit/UIGestureRecognizerSubclass.h>

#import "ApolloCommon.h"
#import "ApolloFavoriteConfirm.h"
#import "ApolloFollowingSection.h"
#import "ApolloDuoRail.h"
#import "ApolloDuoSplitView.h"
#import "ApolloMetaFeedRowRecovery.h"
#import "ApolloMultiredditEdit.h"
#import "ApolloFeedShortcutsAppearance.h"
#import "ApolloHolidayLights.h"
#import "ApolloState.h"
#import "ApolloThemeRuntime.h"
#import "UserDefaultConstants.h"
#import "ApolloClasses.h"
#import "ApolloSpelling.h"

static BOOL ApolloSubredditEnhancementsEnabled(void) {
    return sSubredditListEnhancements || ApolloDuoRequiresSubredditEnhancements();
}

static char kApolloSubredditIndexTableKey;
static char kApolloSubredditIndexNotSubredditsTableKey;
static char kApolloSubredditIndexOverlayKey;
static char kApolloSubredditNativeIndexInteractionKey;
static char kApolloSubredditIndexLoggedKey;
static char kApolloSubredditStarProxyKey;
static char kApolloSubredditStarProxyLoggedKey;
static char kApolloSubredditCellMarginsAppliedKey;
static char kApolloSubredditRowPolishAppliedKey;
static char kApolloSubredditOriginalSelectionStyleKey;
static char kApolloSubredditOriginalSelectedBackgroundKey;
static char kApolloSubredditOriginalMultipleSelectedBackgroundKey;
static char kApolloSubredditModernSelectionChromeAppliedKey;
static char kApolloSubredditModernPressOverlayKey;
// Flag-independent "this is the subreddit list" marker used only by the tap/selection highlight fix
// (#452). Distinct from kApolloSubredditIndexTableKey, which gates the enhancement styling suite.
static char kApolloSubredditSelectionTableKey;
static char kApolloSubredditHeaderSeparatorKey;
static char kApolloSubredditHeaderGradientLayerKey;
static char kApolloSubredditHeaderLoggedKey;
// Last background colour a real visible cell gave us for this table. Lets a header
// styled while the table has no attached cells reuse the row colour instead of
// falling through to the table's (darker) own background.
static char kApolloSubredditRowSurfaceColorKey;
// Section index this header is currently displayed for (stamped in willDisplayHeaderView)
// plus the last pinned verdict, so the setFrame: hook only repaints on transitions.
static char kApolloSubredditHeaderSectionKey;
static char kApolloSubredditVisibleHeadersKey;
static char kApolloSubredditHeaderPinnedStateKey;
// Live revert support: turning the Enhancements master OFF must restore the native
// look without a relaunch. Native values are captured once, right before the first
// enhancement mutation, and replayed by the restore pass.
static char kApolloSubredditTableNativeStateKey;   // NSDictionary: insets/style/index colors
static char kApolloSubredditCellNativeStateKey;    // NSDictionary: margins/spacing/backgrounds
static char kApolloSubredditHeaderNativeStateKey;  // NSDictionary: header/label chrome
static char kApolloSubredditHeaderStyledKey;       // we styled this header; restore needed
static char kApolloMetaFeedShortcutsViewKey;
static char kApolloMetaFeedShortcutsNativeStateKey;
static char kApolloMetaFeedValidationSignatureKey;
static char kApolloMetaFeedValidationSeenMaskKey;
static char kApolloMetaFeedValidationValidKey;
static char kApolloMetaFeedValidationInvalidKey;
static char kApolloMetaFeedValidationRefreshPendingKey;
static char kApolloMetaFeedModeratorAvailabilityMismatchKey;

// Weak registry of every table RedditListViewController vended cells for. Unlike a
// window walk this reaches a list sitting in a deselected tab's detached hierarchy,
// and it works with the enhancements master off.
static NSHashTable<UITableView *> *sApolloSubredditKnownTables = nil;

static void ApolloSubredditIndexRestoreCellNativeState(UITableViewCell *cell);
static void ApolloSubredditIndexStyleHeaderView(UIView *header, UITableView *tableView);
// Apollo returns plain RecreatedTableSectionHeaderView instances, not
// UITableViewHeaderFooterView. UIKit's headerViewForSection: returns nil for
// those views, even while they are onscreen. Track the actual headers so an
// index/column resize reaches every existing gradient without scrolling.
static NSArray<UIView *> *ApolloSubredditIndexHeadersForTable(UITableView *tableView) {
    NSHashTable<UIView *> *headers = objc_getAssociatedObject(tableView, &kApolloSubredditVisibleHeadersKey);
    NSMutableArray<UIView *> *attached = [NSMutableArray array];
    for (UIView *header in headers.allObjects) {
        if ([header isDescendantOfView:tableView]) [attached addObject:header];
    }
    return attached;
}

static void ApolloSubredditIndexTrackHeader(UIView *header, UITableView *tableView) {
    NSHashTable<UIView *> *headers = objc_getAssociatedObject(tableView, &kApolloSubredditVisibleHeadersKey);
    if (!headers) {
        headers = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(tableView, &kApolloSubredditVisibleHeadersKey, headers, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [headers addObject:header];
}

static char kApolloSubredditMultiredditChildStyledKey;

static NSString * const ApolloSubredditIndexFavoriteSubredditsKey = @"FavoriteSubreddits";

static void (*orig_ApolloRedditListWillDisplayHeader)(id self, SEL _cmd, UITableView *tableView, UIView *view, NSInteger section) = NULL;
static void (*orig_ApolloRedditListWillDisplayCell)(id self, SEL _cmd, UITableView *tableView, UITableViewCell *cell, NSIndexPath *indexPath) = NULL;
static CGFloat (*orig_ApolloRedditListHeightForRow)(id self, SEL _cmd, UITableView *tableView, NSIndexPath *indexPath) = NULL;
static CGFloat (*orig_ApolloRedditListHeightForHeader)(id self, SEL _cmd, UITableView *tableView, NSInteger section) = NULL;
static void (*orig_ApolloSubredditHeaderLayoutSubviews)(id self, SEL _cmd) = NULL;
static void (*orig_ApolloSubredditHeaderSetFrame)(id self, SEL _cmd, CGRect frame) = NULL;

static const CGFloat ApolloSubredditIndexSlotHeight = 14.0;
static const CGFloat ApolloSubredditIndexTouchWidth = 56.0;
static const CGFloat ApolloSubredditIndexGestureWidth = 34.0;
// The Duo rail puts the stars closer to the visible letter column.
static const CGFloat ApolloSubredditIndexDuoGestureWidth = 20.0;
static const CGFloat ApolloSubredditIndexGlyphWidth = 30.0;
static const CGFloat ApolloSubredditIndexGlyphRightInset = 10.0;
static const CGFloat ApolloSubredditIndexTrailingRailGap = 10.0;
static const CGFloat ApolloSubredditIndexRightInset = 38.0;
static const CGFloat ApolloSubredditStarHitWidth = 60.0;
static const CGFloat ApolloSubredditStarHitTrailingInset = 8.0;
static const CGFloat ApolloSubredditRowBalancedLeadingMargin = 18.0;
static const CGFloat ApolloSubredditRowIconTextGap = 12.0;
static const CGFloat ApolloSubredditRowStandardIconTextTrim = 2.0;
static ApolloSubredditFeedLayout ApolloMetaFeedEffectiveLayout(UITableView *tableView,
                                                               NSArray<NSNumber *> *visibleIndexes) {
    return ApolloFeedShortcutEffectiveLayout((ApolloSubredditFeedLayout)sSubredditFeedLayout,
                                             visibleIndexes.count,
                                             tableView.traitCollection);
}

static BOOL ApolloMetaFeedLayoutUsesShortcuts(ApolloSubredditFeedLayout layout) {
    return layout == ApolloSubredditFeedLayoutGrid ||
           layout == ApolloSubredditFeedLayoutSideBySide ||
           layout == ApolloSubredditFeedLayoutIconDock;
}

static BOOL ApolloMetaFeedUsesCompactFourUp(ApolloSubredditFeedLayout layout,
                                             NSUInteger itemCount,
                                             CGFloat availableWidth) {
    BOOL supportsCompactFourUp = layout == ApolloSubredditFeedLayoutGrid ||
        layout == ApolloSubredditFeedLayoutSideBySide;
    return supportsCompactFourUp && itemCount == 4 && availableWidth <= 376.0;
}

// A retained shortcut row moves between the full-width glass drawer and the
// cover display. Derive its edge from the current hierarchy, not the width or
// anchor chosen when the row was created. The drawer deliberately includes the
// alphabet strip; a standalone list must stop before the native side rail.
static CGFloat ApolloMetaFeedTrailingEdge(UITableView *tableView) {
    CGFloat edge = CGRectGetMaxX(tableView.bounds);
    if (ApolloDuoSplitIsSubredditOverlayView(tableView)) return edge;
    edge -= tableView.safeAreaInsets.right;
    UITabBarController *tabs = (UITabBarController *)ApolloMainTabBarController();
    UITabBar *bar = [tabs isKindOfClass:UITabBarController.class] ? tabs.tabBar : nil;
    if (bar.window == tableView.window && bar.window && !bar.hidden) {
        CGRect rail = [tableView convertRect:bar.bounds fromView:bar];
        if (CGRectGetWidth(rail) < 100.0 && CGRectGetHeight(rail) > 200.0
            && CGRectGetMidX(rail) > CGRectGetMidX(tableView.bounds)) {
            edge = MIN(edge, CGRectGetMinX(rail) - ApolloSubredditIndexTrailingRailGap);
        }
    }
    return MAX(CGRectGetMinX(tableView.bounds), edge);
}

static CGFloat ApolloMetaFeedWidthForCell(UITableView *tableView, UITableViewCell *cell) {
    CGFloat edge = ApolloMetaFeedTrailingEdge(tableView);
    if (!cell) return MAX(0.0, edge - CGRectGetMinX(tableView.bounds));
    CGFloat edgeInCell = [cell convertPoint:CGPointMake(edge, 0) fromView:tableView].x;
    if (!ApolloDuoSplitIsSubredditOverlayView(tableView)) {
        edgeInCell = MIN(edgeInCell, CGRectGetMaxX(cell.contentView.frame));
    }
    return MAX(0.0, edgeInCell - CGRectGetMinX(cell.contentView.frame));
}

static UIFont *ApolloMetaFeedCompactFourUpTitleFont(ApolloSubredditFeedLayout layout,
                                                     UITraitCollection *traitCollection) {
    CGFloat pointSize = layout == ApolloSubredditFeedLayoutGrid ? 15.0 : 16.0;
    UIFont *baseFont = [UIFont systemFontOfSize:pointSize];
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
        scaledFontForFont:baseFont
        compatibleWithTraitCollection:traitCollection];
}

static __unsafe_unretained UITableView *sApolloFavoriteMutationTable = nil;
static NSUInteger sApolloFavoriteMutationDepth = 0;
static NSInteger sApolloFavoriteMutationDeleteRow = NSNotFound;
static NSInteger sApolloFavoriteMutationOriginalLastRow = NSNotFound;

@class ApolloSubredditStarHitProxy;

@interface ApolloMetaFeedShortcutControl : UIControl <UIContextMenuInteractionDelegate>
@property (nonatomic, weak) UITableView *tableView;
@property (nonatomic, strong) UIView *iconBadgeView;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) NSLayoutConstraint *contentCenterXConstraint;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIStackView *contentStack;
@property (nonatomic, strong) UIButton *editDeleteButton;
@property (nonatomic, strong) UIView *editDeleteBadgeView;
@property (nonatomic, strong) UIColor *titleTextColor;
@property (nonatomic) NSInteger feedIconStyle;
@property (nonatomic) NSInteger feedIndex;
- (instancetype)initWithFeedIndex:(NSInteger)feedIndex
                            layout:(ApolloSubredditFeedLayout)layout
                         itemCount:(NSUInteger)itemCount
                 usesCompactFourUp:(BOOL)usesCompactFourUp
                   traitCollection:(UITraitCollection *)traitCollection;
- (void)apollo_applyColorsWithTextColor:(UIColor *)textColor;
- (void)apollo_useOriginalImage:(UIImage *)image;
@end

@interface ApolloMetaFeedShortcutsView : UIView
@property (nonatomic, weak) UITableView *tableView;
@property (nonatomic, strong) NSArray<ApolloMetaFeedShortcutControl *> *shortcuts;
@property (nonatomic, strong) NSArray<UIView *> *separators;
@property (nonatomic) ApolloSubredditFeedLayout layout;
@property (nonatomic) BOOL usesCompactFourUp;
@property (nonatomic) BOOL themeRefreshScheduled;
@property (nonatomic, strong) NSLayoutConstraint *trailingConstraint;
- (instancetype)initWithTableView:(UITableView *)tableView
                visibleFeedIndexes:(NSArray<NSNumber *> *)visibleFeedIndexes
                    availableWidth:(CGFloat)availableWidth;
- (void)apollo_applyTheme;
- (void)apollo_scheduleThemeRefresh;
- (void)apollo_updateClassicIcon:(UIImage *)image atIndex:(NSInteger)index;
- (void)apollo_updateEditingStateAnimated:(BOOL)animated;
@end

// Edit mode proper. A row's swipe-to-delete also makes the table report
// isEditing (see ApolloSubredditListIsSwipeEditing).
static BOOL ApolloMetaFeedTableIsInEditMode(UITableView *tableView) {
    return tableView.isEditing && !ApolloSubredditListIsSwipeEditing(tableView);
}

@interface ApolloSubredditIndexOverlayView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UITableView *tableView;
@property (nonatomic, copy) NSArray<NSString *> *titles;
@property (nonatomic, strong) NSArray<UILabel *> *labels;
@property (nonatomic, strong) UISelectionFeedbackGenerator *selectionFeedbackGenerator;
@property (nonatomic) NSInteger activeIndex;
@property (nonatomic) NSInteger lastScrolledIndex;
@property (nonatomic, strong) UIGestureRecognizer *scrubGesture;
- (void)apollo_applyThemeTintToLabels;
- (void)apollo_scheduleDeferredThemeTintRefresh;
- (void)updateWithTableView:(UITableView *)tableView titles:(NSArray<NSString *> *)titles;
@end

@interface ApolloSubredditStarHitProxy : UIControl
@property (nonatomic, weak) UITableView *tableView;
@property (nonatomic, weak) UITableViewCell *cell;
@property (nonatomic, weak) UIControl *nativeControl;
- (void)apollo_performStarTap;
@end

static void ApolloSubredditIndexScheduleFavoritesRefresh(UITableView *tableView, UITableViewCell *cell, NSString *subredditName, UIControl *nativeControl);
static CGPoint ApolloSubredditIndexClampedContentOffset(UITableView *tableView, CGPoint requestedOffset);
static CGRect ApolloSubredditIndexProxyFrameForCell(UITableViewCell *cell, UIControl *nativeControl);
static void ApolloSubredditIndexApplyRedditListCellPolishOnce(UITableViewCell *cell, BOOL skipLeadingMarginClamp);
static UIStackView *ApolloSubredditIndexRedditListMainStackView(UITableViewCell *cell);
static void ApolloSubredditIndexPrepareCellForDisplay(UITableView *tableView, UITableViewCell *cell, NSIndexPath *indexPath);
static void ApolloSubredditIndexApplyMultiredditChildStyleIfNeeded(UITableView *tableView, UITableViewCell *cell, NSIndexPath *indexPath);
static UILabel *ApolloSubredditIndexBestTitleLabelInView(UIView *view, UITableViewCell *cell);
static BOOL ApolloSubredditIndexIsMetaFeedRow(NSIndexPath *indexPath, NSUInteger visibleCount);
static NSArray<NSNumber *> *ApolloSubredditIndexVisibleMetaFeedIndexes(UITableView *tableView);
static BOOL ApolloSubredditIndexMetaFeedRowsValidated(UITableView *tableView,
                                                      NSArray<NSNumber *> *visibleIndexes);
static BOOL ApolloSubredditIndexRecordMetaFeedCell(UITableView *tableView,
                                                   UITableViewCell *cell,
                                                   NSIndexPath *indexPath,
                                                   NSArray<NSNumber *> *visibleIndexes);
static void ApolloSubredditIndexRestoreMetaFeedCell(UITableViewCell *cell);
static void ApolloSubredditIndexApplyMetaFeedShortcuts(UITableView *tableView, UITableViewCell *cell, NSIndexPath *indexPath);
static void ApolloSubredditIndexRefreshVisibleRowGeometry(UITableView *tableView);

static UIViewController *ApolloSubredditIndexOwningViewController(UIView *view) {
    UIResponder *responder = view;
    while (responder) {
        responder = responder.nextResponder;
        if ([responder isKindOfClass:[UIViewController class]]) {
            return (UIViewController *)responder;
        }
    }
    return nil;
}

static UIColor *ApolloSubredditIndexThemeAccentColor(UITableView *tableView, UIView *fallbackView) {
    return ApolloThemeAccentColor() ?: fallbackView.tintColor ?: tableView.tintColor ?: [UIColor systemBlueColor];
}

static UIImage *sApolloMetaFeedClassicIcons[3] = { nil, nil, nil };
static UIImage *sApolloModeratorClassicIcon = nil;
UIImage *ApolloSubredditClassicMetaFeedIcon(NSInteger index) {
    if (index < 0 || index > 3) return nil;
    UIImage *capturedImage = index == 3 ? sApolloModeratorClassicIcon : sApolloMetaFeedClassicIcons[index];
    if (capturedImage) return capturedImage;

    static NSString * const assetNames[] = { @"orb-home", @"orb-popular", @"orb-all", @"orb-moderator" };
    UIImage *assetImage = [UIImage imageNamed:assetNames[index]
                                  inBundle:NSBundle.mainBundle
             compatibleWithTraitCollection:nil];
    return [assetImage
        imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

@implementation ApolloMetaFeedShortcutControl

- (instancetype)initWithFeedIndex:(NSInteger)feedIndex
                            layout:(ApolloSubredditFeedLayout)layout
                         itemCount:(NSUInteger)itemCount
                 usesCompactFourUp:(BOOL)usesCompactFourUp
                   traitCollection:(UITraitCollection *)traitCollection {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;

    NSString *title = ApolloFeedShortcutShortTitle(feedIndex);
    BOOL sideBySide = layout == ApolloSubredditFeedLayoutSideBySide;
    BOOL compactSideBySide = usesCompactFourUp && sideBySide;
    BOOL compactGrid = usesCompactFourUp && layout == ApolloSubredditFeedLayoutGrid;
    BOOL iconDock = layout == ApolloSubredditFeedLayoutIconDock;
    _feedIndex = feedIndex;
    _feedIconStyle = ApolloFeedShortcutActiveIconStyle();
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.accessibilityLabel = title;
    self.layer.cornerRadius = sideBySide ? 12.0 : 16.0;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    [self addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:self]];

    _iconView = [[UIImageView alloc] initWithImage:ApolloFeedShortcutIconImage(feedIndex,
                                                                               ApolloFeedShortcutActiveIconStyle(),
                                                                               layout,
                                                                               itemCount)];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    _iconView.contentMode = UIViewContentModeScaleAspectFit;

    _iconBadgeView = [UIView new];
    _iconBadgeView.translatesAutoresizingMaskIntoConstraints = NO;
    _iconBadgeView.userInteractionEnabled = NO;
    ApolloFeedShortcutItemGeometry geometry =
        ApolloFeedShortcutItemGeometryForLayout(layout, itemCount, feedIndex);
    CGFloat iconSize = ApolloFeedShortcutDisplayIconSize(ApolloFeedShortcutActiveIconStyle(),
                                                         layout,
                                                         itemCount);
    if (compactSideBySide) iconSize = MIN(iconSize, 28.0);
    [_iconBadgeView addSubview:_iconView];
    [NSLayoutConstraint activateConstraints:@[
        [_iconBadgeView.widthAnchor constraintEqualToConstant:iconSize],
        [_iconBadgeView.heightAnchor constraintEqualToConstant:iconSize],
        [_iconView.centerXAnchor constraintEqualToAnchor:_iconBadgeView.centerXAnchor],
        [_iconView.centerYAnchor constraintEqualToAnchor:_iconBadgeView.centerYAnchor],
        [_iconView.widthAnchor constraintEqualToConstant:iconSize],
        [_iconView.heightAnchor constraintEqualToConstant:iconSize]
    ]];

    if (!iconDock) {
        _titleLabel = [UILabel new];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.text = title;
        _titleLabel.font = usesCompactFourUp
            ? ApolloMetaFeedCompactFourUpTitleFont(layout, traitCollection)
            : [UIFont preferredFontForTextStyle:UIFontTextStyleBody
                          compatibleWithTraitCollection:traitCollection];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.numberOfLines = 1;
        _titleLabel.adjustsFontSizeToFitWidth = YES;
        _titleLabel.minimumScaleFactor = 0.5;
        _titleLabel.lineBreakMode = NSLineBreakByClipping;
        [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                     forAxis:UILayoutConstraintAxisHorizontal];
    }
    NSArray<UIView *> *arrangedSubviews = iconDock ? @[ _iconBadgeView ] : @[ _iconBadgeView, _titleLabel ];
    UIStackView *contentStack = [[UIStackView alloc] initWithArrangedSubviews:arrangedSubviews];
    contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    contentStack.axis = sideBySide ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
    contentStack.alignment = UIStackViewAlignmentCenter;
    contentStack.distribution = UIStackViewDistributionFill;
    contentStack.spacing = compactSideBySide ? 2.5 : ApolloFeedShortcutContentSpacing(layout, itemCount);
    contentStack.userInteractionEnabled = NO;
    [self addSubview:contentStack];
    _contentStack = contentStack;

    _contentCenterXConstraint = [contentStack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor];
    _contentCenterXConstraint.constant = geometry.centerXOffset + (compactGrid && feedIndex == 3 ? 2.0 : 0.0);
    [NSLayoutConstraint activateConstraints:@[
        _contentCenterXConstraint,
        [contentStack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor]
    ]];
    if (!geometry.usesFlexibleSideBySideLayout) {
        CGFloat horizontalMargin = compactGrid ? 0.0 : geometry.horizontalMargin;
        [NSLayoutConstraint activateConstraints:@[
            [contentStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:horizontalMargin],
            [contentStack.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-horizontalMargin]
        ]];
    }
    if (!sideBySide && !iconDock) {
        [_titleLabel.widthAnchor constraintLessThanOrEqualToAnchor:self.widthAnchor constant:-8.0].active = YES;
    }

    _editDeleteButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _editDeleteButton.translatesAutoresizingMaskIntoConstraints = NO;
    _editDeleteButton.hidden = YES;
    _editDeleteButton.alpha = 0.0;
    _editDeleteButton.isAccessibilityElement = NO;
    _editDeleteButton.accessibilityHint = @"Removes this shortcut from the Subreddits screen.";

    _editDeleteBadgeView = [UIView new];
    _editDeleteBadgeView.translatesAutoresizingMaskIntoConstraints = NO;
    _editDeleteBadgeView.userInteractionEnabled = NO;
    _editDeleteBadgeView.backgroundColor = UIColor.systemRedColor;
    _editDeleteBadgeView.layer.cornerRadius = 11.0;
    _editDeleteBadgeView.layer.cornerCurve = kCACornerCurveContinuous;
    _editDeleteBadgeView.hidden = YES;
    _editDeleteBadgeView.alpha = 0.0;
    [self addSubview:_editDeleteBadgeView];
    UIImageSymbolConfiguration *minusConfiguration =
        [UIImageSymbolConfiguration configurationWithPointSize:11.0 weight:UIImageSymbolWeightBold];
    UIImageView *minusView = [[UIImageView alloc]
        initWithImage:[[UIImage systemImageNamed:@"minus" withConfiguration:minusConfiguration]
            imageWithTintColor:UIColor.whiteColor
            renderingMode:UIImageRenderingModeAlwaysOriginal]];
    minusView.translatesAutoresizingMaskIntoConstraints = NO;
    [_editDeleteBadgeView addSubview:minusView];
    [self addSubview:_editDeleteButton];
    CGFloat titleWidth = sideBySide
        ? ceil([title sizeWithAttributes:@{ NSFontAttributeName: _titleLabel.font }].width)
        : 0.0;
    CGFloat targetCenterOffset = sideBySide
        ? -(iconSize + contentStack.spacing + titleWidth) / 2.0 + 1.0
        : -iconSize / 2.0 + 1.0;
    NSLayoutConstraint *buttonCenterX =
        [_editDeleteButton.centerXAnchor constraintEqualToAnchor:self.centerXAnchor
                                                        constant:targetCenterOffset];
    buttonCenterX.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [_editDeleteButton.widthAnchor constraintEqualToConstant:44.0],
        [_editDeleteButton.heightAnchor constraintEqualToConstant:44.0],
        buttonCenterX,
        [_editDeleteButton.centerYAnchor constraintEqualToAnchor:self.topAnchor constant:22.0],
        [_editDeleteButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor],
        [_editDeleteButton.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor],
        [_editDeleteButton.topAnchor constraintGreaterThanOrEqualToAnchor:self.topAnchor],
        [_editDeleteButton.bottomAnchor constraintLessThanOrEqualToAnchor:self.bottomAnchor],
        [_editDeleteBadgeView.widthAnchor constraintEqualToConstant:22.0],
        [_editDeleteBadgeView.heightAnchor constraintEqualToConstant:22.0],
        [_editDeleteBadgeView.centerXAnchor constraintEqualToAnchor:_iconBadgeView.leadingAnchor constant:1.0],
        [_editDeleteBadgeView.centerYAnchor constraintEqualToAnchor:_iconBadgeView.topAnchor constant:1.0],
        [minusView.centerXAnchor constraintEqualToAnchor:_editDeleteBadgeView.centerXAnchor],
        [minusView.centerYAnchor constraintEqualToAnchor:_editDeleteBadgeView.centerYAnchor]
    ]];

    return self;
}

- (void)apollo_useOriginalImage:(UIImage *)image {
    if (!image) return;
    self.iconView.image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

- (void)apollo_applyColorsWithTextColor:(UIColor *)textColor {
    UIColor *interactionColor = ApolloFeedShortcutColor(self.feedIndex);
    self.titleTextColor = textColor;
    self.backgroundColor = self.highlighted
        ? [interactionColor colorWithAlphaComponent:0.10]
        : UIColor.clearColor;
    self.titleLabel.textColor = textColor;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.transform = highlighted ? CGAffineTransformMakeScale(0.97, 0.97) : CGAffineTransformIdentity;
        [self apollo_applyColorsWithTextColor:self.titleTextColor ?: UIColor.labelColor];
    } completion:nil];
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                         configurationForMenuAtLocation:(CGPoint)location {
    (void)interaction;
    UITableView *tableView = self.tableView;
    id<UITableViewDelegate> delegate = tableView.delegate;
    SEL selector = @selector(tableView:contextMenuConfigurationForRowAtIndexPath:point:);
    if (!tableView || ![delegate respondsToSelector:selector]) return nil;

    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:self.tag inSection:0];
    CGPoint point = [tableView convertPoint:location fromView:self];
    return ((id (*)(id, SEL, UITableView *, NSIndexPath *, CGPoint))objc_msgSend)(
        delegate, selector, tableView, indexPath, point);
}

@end

@implementation ApolloMetaFeedShortcutsView

- (instancetype)initWithTableView:(UITableView *)tableView
                visibleFeedIndexes:(NSArray<NSNumber *> *)visibleFeedIndexes
                    availableWidth:(CGFloat)availableWidth {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;

    self.translatesAutoresizingMaskIntoConstraints = NO;
    ApolloSubredditFeedLayout layout = ApolloMetaFeedEffectiveLayout(tableView, visibleFeedIndexes);
    if (availableWidth <= 0.0) availableWidth = CGRectGetWidth(tableView.bounds);
    if (availableWidth <= 0.0) availableWidth = CGRectGetWidth(tableView.window.bounds);
    BOOL usesCompactFourUp = ApolloMetaFeedUsesCompactFourUp(layout,
                                                             visibleFeedIndexes.count,
                                                             availableWidth);
    self.layout = layout;
    self.usesCompactFourUp = usesCompactFourUp;
    NSMutableArray<ApolloMetaFeedShortcutControl *> *shortcuts = [NSMutableArray arrayWithCapacity:visibleFeedIndexes.count];
    for (NSUInteger nativeRow = 0; nativeRow < visibleFeedIndexes.count; nativeRow++) {
        NSInteger feedIndex = visibleFeedIndexes[nativeRow].integerValue;
        ApolloMetaFeedShortcutControl *shortcut = [[ApolloMetaFeedShortcutControl alloc] initWithFeedIndex:feedIndex
                                                                                                    layout:layout
                                                                                                 itemCount:visibleFeedIndexes.count
                                                                                         usesCompactFourUp:usesCompactFourUp
                                                                                           traitCollection:tableView.traitCollection];
        shortcut.tag = (NSInteger)nativeRow;
        [shortcut addTarget:self action:@selector(apollo_shortcutTapped:) forControlEvents:UIControlEventTouchUpInside];
        shortcut.editDeleteButton.tag = (NSInteger)nativeRow;
        shortcut.editDeleteButton.accessibilityLabel = [NSString stringWithFormat:@"Hide %@", ApolloFeedShortcutShortTitle(feedIndex)];
        [shortcut.editDeleteButton addTarget:self
                                      action:@selector(apollo_hideShortcutTapped:)
                            forControlEvents:UIControlEventTouchUpInside];
        [shortcuts addObject:shortcut];
    }
    self.shortcuts = shortcuts;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(apollo_themeDidChange:)
                                                 name:@"com.christianselig.ApolloSpecificThemeChanged"
                                               object:nil];

    NSMutableArray<UIView *> *contentViews = [NSMutableArray arrayWithCapacity:shortcuts.count];
    NSMutableArray<NSLayoutConstraint *> *centerConstraints = [NSMutableArray arrayWithCapacity:shortcuts.count];
    for (ApolloMetaFeedShortcutControl *shortcut in shortcuts) {
        [contentViews addObject:shortcut.contentStack];
        [centerConstraints addObject:shortcut.contentCenterXConstraint];
    }
    self.separators = ApolloFeedShortcutInstallLayout(self,
                                                      shortcuts,
                                                      contentViews,
                                                      centerConstraints,
                                                      layout,
                                                      UIColor.separatorColor,
                                                      0.0);
    self.tableView = tableView;
    return self;
}

- (void)apollo_updateClassicIcon:(UIImage *)image atIndex:(NSInteger)index {
    if (index < 0 || index > 3 || !image) return;
    for (ApolloMetaFeedShortcutControl *shortcut in self.shortcuts) {
        if (shortcut.feedIndex == index && shortcut.feedIconStyle == ApolloSubredditFeedIconStyleClassic) {
            [shortcut apollo_useOriginalImage:image];
            return;
        }
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)setTableView:(UITableView *)tableView {
    _tableView = tableView;
    for (ApolloMetaFeedShortcutControl *shortcut in self.shortcuts) {
        shortcut.tableView = tableView;
    }
    [self apollo_updateEditingStateAnimated:NO];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self apollo_scheduleThemeRefresh];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL appearanceChanged = !previousTraitCollection
        || [self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection];
    BOOL textSizeChanged = previousTraitCollection
        && ![self.traitCollection.preferredContentSizeCategory isEqualToString:previousTraitCollection.preferredContentSizeCategory];
    if (appearanceChanged || textSizeChanged) {
        [self apollo_scheduleThemeRefresh];
    }
}

- (void)apollo_themeDidChange:(NSNotification *)notification {
    (void)notification;
    [self apollo_scheduleThemeRefresh];
}

- (void)apollo_scheduleThemeRefresh {
    if (self.themeRefreshScheduled) return;
    self.themeRefreshScheduled = YES;
    __weak ApolloMetaFeedShortcutsView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloMetaFeedShortcutsView *strongSelf = weakSelf;
        strongSelf.themeRefreshScheduled = NO;
        [strongSelf apollo_applyTheme];
    });
}

- (void)apollo_applyTheme {
    UILabel *referenceLabel = nil;
    Class redditListCellClass = ApolloClassRedditListTableViewCell;
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        if (redditListCellClass && [cell isMemberOfClass:redditListCellClass]) {
            referenceLabel = ApolloSubredditIndexBestTitleLabelInView(cell.contentView ?: cell, cell);
            if (referenceLabel) break;
        }
    }

    UIFont *font = self.usesCompactFourUp
        ? ApolloMetaFeedCompactFourUpTitleFont(self.layout, self.traitCollection)
        : referenceLabel.font ?: [UIFont preferredFontForTextStyle:UIFontTextStyleBody
                                 compatibleWithTraitCollection:self.traitCollection];
    UIColor *textColor = referenceLabel.textColor
        ?: ApolloThemeRuntimeColor(ApolloThemeTokenLabel)
        ?: UIColor.labelColor;
    // Grid and side-by-side dividers are system chrome on the glass surface.
    // Keep the dynamic color so appearance changes resolve in this view's traits.
    UIColor *separatorColor = UIColor.separatorColor;
    for (ApolloMetaFeedShortcutControl *shortcut in self.shortcuts) {
        shortcut.titleLabel.font = font;
        [shortcut apollo_applyColorsWithTextColor:textColor];
    }
    for (UIView *separator in self.separators) {
        separator.backgroundColor = separatorColor;
    }
}

- (void)apollo_shortcutTapped:(ApolloMetaFeedShortcutControl *)sender {
    UITableView *tableView = self.tableView;
    if (tableView.isEditing) return;
    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:sender.tag inSection:0];
    id<UITableViewDelegate> delegate = tableView.delegate;
    if (!tableView || ![delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) return;

    [delegate tableView:tableView didSelectRowAtIndexPath:indexPath];
}

- (void)apollo_hideShortcutTapped:(UIButton *)sender {
    UITableView *tableView = self.tableView;
    id<UITableViewDataSource> dataSource = tableView.dataSource;
    SEL selector = @selector(tableView:commitEditingStyle:forRowAtIndexPath:);
    if (!tableView || ![dataSource respondsToSelector:selector]) return;

    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:sender.tag inSection:0];
    ((void (*)(id, SEL, UITableView *, UITableViewCellEditingStyle, NSIndexPath *))objc_msgSend)(
        dataSource, selector, tableView, UITableViewCellEditingStyleDelete, indexPath);
}

- (void)apollo_updateEditingStateAnimated:(BOOL)animated {
    // A row's swipe-to-delete also sets isEditing; the remove badges are for Edit mode only.
    BOOL editing = ApolloMetaFeedTableIsInEditMode(self.tableView);
    for (ApolloMetaFeedShortcutControl *shortcut in self.shortcuts) {
        UIButton *button = shortcut.editDeleteButton;
        BOOL shouldShow = editing && shortcut.feedIndex != 0;
        shortcut.isAccessibilityElement = !shouldShow;
        shortcut.accessibilityElements = shouldShow ? @[ button ] : nil;
        button.isAccessibilityElement = shouldShow;
        UIView *badge = shortcut.editDeleteBadgeView;
        if (shouldShow) {
            button.hidden = NO;
            badge.hidden = NO;
        }
        void (^changes)(void) = ^{
            button.alpha = shouldShow ? 1.0 : 0.0;
            badge.alpha = shouldShow ? 1.0 : 0.0;
            badge.transform = shouldShow ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.72, 0.72);
        };
        if (animated) {
            [UIView animateWithDuration:0.2
                                  delay:0.0
                                options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                             animations:changes
                             completion:^(__unused BOOL finished) {
                if (!shouldShow && !ApolloMetaFeedTableIsInEditMode(self.tableView)) {
                    button.hidden = YES;
                    badge.hidden = YES;
                }
            }];
        } else {
            changes();
            button.hidden = !shouldShow;
            badge.hidden = !shouldShow;
        }
    }
}

@end

static BOOL ApolloSubredditIndexColorIsVisible(UIColor *color) {
    if (![color isKindOfClass:[UIColor class]]) return NO;
    CGFloat alpha = CGColorGetAlpha(color.CGColor);
    return alpha > 0.01;
}

// Retained list cells move between the drawer and cover display without being
// recreated. Restore the native surface's role in the current theme, not the
// concrete light/dark color captured when that object was first encountered.
static UIColor *ApolloSubredditIndexRestoredSurfaceColor(id captured, BOOL header) {
    if (![captured isKindOfClass:[UIColor class]]) return nil;
    if (!ApolloSubredditIndexColorIsVisible(captured)) return captured;
    return (header ? ApolloThemeSubredditListHeaderBackgroundColor()
                   : ApolloThemeSubredditListBackgroundColor()) ?: captured;
}

static UIColor *ApolloSubredditIndexThemeListBackgroundColor(UITableView *tableView, UIView *fallbackView) {
    UIViewController *viewController = ApolloSubredditIndexOwningViewController(tableView ?: fallbackView);
    NSMutableArray<UIColor *> *candidates = [NSMutableArray array];

    // Section headers stay transparent in modern mode; UITableView reveals its own
    // background in section gaps unless the table surface matches row cells.
    NSUInteger restingCellCount = 0;
    for (UITableViewCell *cell in tableView.visibleCells) {
        // Apollo changes the Home/Popular/All cell background while selected.
        // Sampling that transient colour makes the Favorites header keep a grey
        // band after a sidebar tap. Only resting rows describe the list surface.
        if (cell.selected || cell.highlighted) continue;
        restingCellCount++;
        if (cell.contentView.backgroundColor) [candidates addObject:cell.contentView.backgroundColor];
        if (cell.backgroundColor) [candidates addObject:cell.backgroundColor];
    }

    // A row colour is the ONLY correct answer for a resting header: in most themes the
    // table's own background is deliberately darker than the cells, so falling through
    // to it paints a near-black band instead of a header that blends into the rows.
    //
    // UIKit re-lays out headers at moments when the table has no attached cells yet —
    // during a fast fling, and right after reloadData — and this ran with
    // visibleCells.count == 0, so every candidate above was missing and the chain fell
    // through to tableView.backgroundColor. The wrong colour is opaque, so it isn't
    // corrected by a later repaint, and it sticks until that header is restyled: the
    // "black section header bands that show up now and then while scrolling".
    //
    // Remember the last resting row colour when no unselected rows are available.
    // Genuinely clear resting cells still use the original fallback chain, and the
    // next pass with resting rows refreshes the cache after a theme change.
    for (UIColor *color in candidates) {
        if (ApolloSubredditIndexColorIsVisible(color)) {
            objc_setAssociatedObject(tableView, &kApolloSubredditRowSurfaceColorKey, color,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return color;
        }
    }
    if (restingCellCount == 0) {
        UIColor *remembered = objc_getAssociatedObject(tableView, &kApolloSubredditRowSurfaceColorKey);
        if (ApolloSubredditIndexColorIsVisible(remembered)) return remembered;
    }

    if (fallbackView.superview.backgroundColor) [candidates addObject:fallbackView.superview.backgroundColor];
    if (viewController.view.backgroundColor) [candidates addObject:viewController.view.backgroundColor];
    if (tableView.superview.backgroundColor) [candidates addObject:tableView.superview.backgroundColor];
    if (tableView.backgroundColor) [candidates addObject:tableView.backgroundColor];

    for (UIColor *color in candidates) {
        if (ApolloSubredditIndexColorIsVisible(color)) return color;
    }

    return [UIColor clearColor];
}

static BOOL ApolloSubredditIndexOwningTitleLooksLikeSubreddits(UITableView *tableView) {
    UIViewController *vc = ApolloSubredditIndexOwningViewController(tableView);
    NSString *title = vc.navigationItem.title ?: vc.title;
    return [vc isKindOfClass:ApolloClassRedditListViewController] || [title isEqualToString:@"Subreddits"];
}

static BOOL ApolloSubredditIndexShouldInspectTable(UITableView *tableView) {
    if (!tableView) return NO;
    if ([objc_getAssociatedObject(tableView, &kApolloSubredditIndexTableKey) boolValue]) return YES;

    id owner = (id)tableView.dataSource;
    if (!owner) owner = (id)tableView.delegate;
    Class redditListClass = ApolloClassRedditListViewController;
    // The controller's title can disappear while UIKit reparents it into the
    // Duo sidebar. Its data source identity remains stable through that move.
    if (redditListClass && [owner isKindOfClass:redditListClass]) return YES;
    if ([objc_getAssociatedObject(tableView, &kApolloSubredditIndexNotSubredditsTableKey) boolValue]) return NO;
    if (owner && redditListClass && ![owner isMemberOfClass:redditListClass]) {
        objc_setAssociatedObject(tableView, &kApolloSubredditIndexNotSubredditsTableKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return NO;
    }

    UIViewController *vc = ApolloSubredditIndexOwningViewController(tableView);
    NSString *title = vc.navigationItem.title ?: vc.title;
    if ([title isEqualToString:@"Subreddits"]) return YES;
    // Do not cache the early detached/no-title state: Apollo can install the
    // title after the first table layout. Once an owning controller has a
    // different non-empty title, this table will never become the subreddit
    // index, so every later scroll-time layout becomes one association read.
    if (vc && title.length > 0) {
        objc_setAssociatedObject(tableView, &kApolloSubredditIndexNotSubredditsTableKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return NO;
}

static NSArray<NSString *> *ApolloSubredditIndexTitlesForTable(UITableView *tableView) {
    id<UITableViewDataSource> dataSource = tableView.dataSource;
    if (!dataSource || ![dataSource respondsToSelector:@selector(sectionIndexTitlesForTableView:)]) return nil;

    NSArray *rawTitles = [dataSource sectionIndexTitlesForTableView:tableView];
    if (![rawTitles isKindOfClass:[NSArray class]] || rawTitles.count == 0) return nil;

    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:rawTitles.count];
    for (id title in rawTitles) {
        if ([title isKindOfClass:[NSString class]] && [(NSString *)title length] > 0) {
            [titles addObject:title];
        }
    }
    return titles.count > 0 ? titles : nil;
}

static BOOL ApolloSubredditIndexLooksLikeSubredditsTable(UITableView *tableView, NSArray<NSString *> *titles) {
    if (!ApolloSubredditIndexOwningTitleLooksLikeSubreddits(tableView)) return NO;
    if (titles.count < 10) return NO;

    BOOL hasA = [titles containsObject:@"A"];
    BOOL hasZ = [titles containsObject:@"Z"];
    BOOL hasHash = [titles containsObject:@"#"];
    return hasA && (hasZ || hasHash);
}

// layoutMargins includes safe-area and inherited padding, and UIKit adds the
// safe area on top of whatever is written back. Writing the effective value
// back therefore counts the inset twice: near a scroll edge the bar's inset
// became permanent row padding, and beside the iPad Layout's floating sidebar
// (a 280pt left safe area) rows got a 576pt leading margin that crushed the
// names into the index strip. Read and write only the authored margins, with
// inheritance temporarily disabled, and let UIKit add its own contributions.
static UIEdgeInsets ApolloSubredditIndexAuthoredMargins(UIView *view) {
    BOOL safeMargins = view.insetsLayoutMarginsFromSafeArea;
    BOOL preservesMargins = view.preservesSuperviewLayoutMargins;
    if (safeMargins) view.insetsLayoutMarginsFromSafeArea = NO;
    if (preservesMargins) view.preservesSuperviewLayoutMargins = NO;
    UIEdgeInsets authoredMargins = view.layoutMargins;
    if (preservesMargins) view.preservesSuperviewLayoutMargins = YES;
    if (safeMargins) view.insetsLayoutMarginsFromSafeArea = YES;
    return authoredMargins;
}

// Capture the table's native separator/margin/index chrome exactly once, before the
// enhancement suite first mutates it, so the master toggle can revert live.
static void ApolloSubredditIndexCaptureTableNativeState(UITableView *tableView) {
    if (!tableView) return;
    if (objc_getAssociatedObject(tableView, &kApolloSubredditTableNativeStateKey)) return;
    NSMutableDictionary *state = [NSMutableDictionary dictionary];
    state[@"separatorInset"] = [NSValue valueWithUIEdgeInsets:tableView.separatorInset];
    state[@"separatorStyle"] = @(tableView.separatorStyle);
    state[@"layoutMargins"] = [NSValue valueWithUIEdgeInsets:ApolloSubredditIndexAuthoredMargins(tableView)];
    state[@"sectionIndexColor"] = tableView.sectionIndexColor ?: (id)[NSNull null];
    state[@"sectionIndexBackgroundColor"] = tableView.sectionIndexBackgroundColor ?: (id)[NSNull null];
    state[@"sectionIndexTrackingBackgroundColor"] = tableView.sectionIndexTrackingBackgroundColor ?: (id)[NSNull null];
    objc_setAssociatedObject(tableView, &kApolloSubredditTableNativeStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ApolloSubredditIndexApplySeparatorInsets(UITableView *tableView) {
    ApolloSubredditIndexCaptureTableNativeState(tableView);
    UIEdgeInsets inset = tableView.separatorInset;
    if (inset.right < ApolloSubredditIndexRightInset) {
        inset.right = ApolloSubredditIndexRightInset;
        tableView.separatorInset = inset;
    }

    UITableViewCellSeparatorStyle separatorStyle = sModernSubredditDividers ? UITableViewCellSeparatorStyleNone : UITableViewCellSeparatorStyleSingleLine;
    if (tableView.separatorStyle != separatorStyle) {
        tableView.separatorStyle = separatorStyle;
    }

    if (tableView.layoutMargins.right < ApolloSubredditIndexRightInset) {
        UIEdgeInsets margins = ApolloSubredditIndexAuthoredMargins(tableView);
        margins.right = ApolloSubredditIndexRightInset;
        tableView.layoutMargins = margins;
    }
}

static void ApolloSubredditIndexSetNativeIndexReplaced(UITableView *tableView, BOOL replaced) {
    for (UIView *view in tableView.subviews) {
        if (![NSStringFromClass(view.class) containsString:@"TableViewIndex"]) continue;
        NSNumber *original = objc_getAssociatedObject(view, &kApolloSubredditNativeIndexInteractionKey);
        if (replaced) {
            if (!original) objc_setAssociatedObject(view, &kApolloSubredditNativeIndexInteractionKey,
                @(view.userInteractionEnabled), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            // Clear colors leave UIKit's wide native index hit target active.
            if (view.userInteractionEnabled) view.userInteractionEnabled = NO;
        } else if (original) {
            view.userInteractionEnabled = original.boolValue;
            objc_setAssociatedObject(view, &kApolloSubredditNativeIndexInteractionKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void ApolloSubredditIndexHideNativeIndex(UITableView *tableView) {
    ApolloSubredditIndexCaptureTableNativeState(tableView);
    UIColor *clear = UIColor.clearColor;
    if (![tableView.sectionIndexColor isEqual:clear]) tableView.sectionIndexColor = clear;
    if (![tableView.sectionIndexBackgroundColor isEqual:clear]) tableView.sectionIndexBackgroundColor = clear;
    if (![tableView.sectionIndexTrackingBackgroundColor isEqual:clear]) tableView.sectionIndexTrackingBackgroundColor = clear;
    ApolloSubredditIndexSetNativeIndexReplaced(tableView, YES);
}

static UIColor *ApolloSubredditIndexResolvedColor(UIColor *color, UITraitCollection *traitCollection) {
    // Callers must supply the traits of the view the color is drawn into.
    return [color resolvedColorWithTraitCollection:traitCollection];
}

static void ApolloSubredditIndexScrollToTitle(UITableView *tableView, NSString *title, NSInteger titleIndex) {
    if (!tableView || title.length == 0) return;

    NSInteger section = titleIndex;
    id<UITableViewDataSource> dataSource = tableView.dataSource;
    SEL sectionForTitle = @selector(tableView:sectionForSectionIndexTitle:atIndex:);
    if (dataSource && [dataSource respondsToSelector:sectionForTitle]) {
        section = ((NSInteger (*)(id, SEL, UITableView *, NSString *, NSInteger))objc_msgSend)(dataSource, sectionForTitle, tableView, title, titleIndex);
    }

    NSInteger sectionCount = [tableView numberOfSections];
    if (sectionCount <= 0) return;
    section = MIN(MAX(section, 0), sectionCount - 1);

    NSInteger rowCount = [tableView numberOfRowsInSection:section];
    if (rowCount > 0) {
        NSIndexPath *indexPath = [NSIndexPath indexPathForRow:0 inSection:section];
        [tableView scrollToRowAtIndexPath:indexPath atScrollPosition:UITableViewScrollPositionTop animated:NO];
    } else {
        CGRect sectionRect = [tableView rectForSection:section];
        if (!CGRectIsEmpty(sectionRect)) {
            [tableView scrollRectToVisible:sectionRect animated:NO];
        }
    }
    ApolloLog(@"[SubredditIndex] selected title=%@ section=%ld", title, (long)section);
}

static UITableView *ApolloSubredditIndexTableForCell(UITableViewCell *cell) {
    UIView *view = cell;
    while (view) {
        if ([view isKindOfClass:[UITableView class]]) return (UITableView *)view;
        view = view.superview;
    }
    return nil;
}

static UITableViewCell *ApolloSubredditIndexCellForView(UIView *view) {
    while (view) {
        if ([view isKindOfClass:[UITableViewCell class]]) return (UITableViewCell *)view;
        view = view.superview;
    }
    return nil;
}

static UIControl *ApolloSubredditIndexRedditListAccessoryButton(UITableViewCell *cell) {
    static Ivar accessoryButtonIvar = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = ApolloClassRedditListTableViewCell;
        if (cls) accessoryButtonIvar = class_getInstanceVariable(cls, "accessoryButton");
    });

    Class cellClass = ApolloClassRedditListTableViewCell;
    if (!accessoryButtonIvar || !cellClass || ![cell isMemberOfClass:cellClass]) return nil;

    id value = object_getIvar(cell, accessoryButtonIvar);
    return [value isKindOfClass:[UIControl class]] ? (UIControl *)value : nil;
}

static NSArray<NSString *> *ApolloSubredditIndexFavoriteSubreddits(void) {
    NSArray *favorites = [[NSUserDefaults standardUserDefaults] stringArrayForKey:ApolloSubredditIndexFavoriteSubredditsKey];
    return [favorites isKindOfClass:[NSArray class]] ? favorites : @[];
}

static NSInteger ApolloSubredditIndexFavoriteRowForSubreddit(NSString *subredditName, NSArray<NSString *> *favorites) {
    if (subredditName.length == 0) return NSNotFound;

    NSUInteger exactIndex = [favorites indexOfObject:subredditName];
    if (exactIndex != NSNotFound) return (NSInteger)exactIndex;

    for (NSUInteger idx = 0; idx < favorites.count; idx++) {
        if ([favorites[idx] caseInsensitiveCompare:subredditName] == NSOrderedSame) {
            return (NSInteger)idx;
        }
    }
    return NSNotFound;
}

static void ApolloSubredditIndexBeginFavoriteMutation(UITableView *tableView, NSString *subredditName) {
    if (sApolloFavoriteMutationDepth > 0) {
        sApolloFavoriteMutationDepth++;
        return;
    }

    sApolloFavoriteMutationDepth = 1;
    sApolloFavoriteMutationTable = tableView;
    sApolloFavoriteMutationDeleteRow = NSNotFound;
    sApolloFavoriteMutationOriginalLastRow = NSNotFound;

    NSArray<NSString *> *favorites = ApolloSubredditIndexFavoriteSubreddits();
    NSInteger favoriteRow = ApolloSubredditIndexFavoriteRowForSubreddit(subredditName, favorites);
    if (favoriteRow == NSNotFound) return;

    sApolloFavoriteMutationDeleteRow = favoriteRow;
    sApolloFavoriteMutationOriginalLastRow = favorites.count > 0 ? (NSInteger)favorites.count - 1 : NSNotFound;
    ApolloLog(@"[SubredditIndex] favorite-mutation begin subreddit=%@ row=%ld nativeDeleteRow=%ld",
              subredditName ?: @"(unknown)",
              (long)sApolloFavoriteMutationDeleteRow,
              (long)sApolloFavoriteMutationOriginalLastRow);
}

static void ApolloSubredditIndexEndFavoriteMutation(void) {
    if (sApolloFavoriteMutationDepth == 0) return;

    sApolloFavoriteMutationDepth--;
    if (sApolloFavoriteMutationDepth > 0) return;

    sApolloFavoriteMutationTable = nil;
    sApolloFavoriteMutationDeleteRow = NSNotFound;
    sApolloFavoriteMutationOriginalLastRow = NSNotFound;
}

static NSArray<NSIndexPath *> *ApolloSubredditIndexCorrectedFavoriteDeleteIndexPaths(UITableView *tableView, NSArray<NSIndexPath *> *indexPaths) {
    if (sApolloFavoriteMutationDepth == 0 ||
        tableView != sApolloFavoriteMutationTable ||
        sApolloFavoriteMutationDeleteRow == NSNotFound ||
        indexPaths.count != 1) {
        return indexPaths;
    }

    NSIndexPath *indexPath = indexPaths.firstObject;
    if (indexPath.section != 1 || indexPath.row == sApolloFavoriteMutationDeleteRow) return indexPaths;

    NSIndexPath *corrected = [NSIndexPath indexPathForRow:sApolloFavoriteMutationDeleteRow inSection:indexPath.section];
    ApolloLog(@"[SubredditIndex] corrected favorite delete row native=%ld expectedLast=%ld corrected=%ld",
              (long)indexPath.row,
              (long)sApolloFavoriteMutationOriginalLastRow,
              (long)sApolloFavoriteMutationDeleteRow);
    return @[corrected];
}

static BOOL ApolloSubredditIndexStarControlFrameIsPlausible(UIControl *control, UITableViewCell *cell, CGRect *frameOut) {
    if (!control || !cell) return NO;

    CGRect frameInCell = [cell convertRect:control.bounds fromView:control];
    if (frameOut) *frameOut = frameInCell;
    if (CGRectIsEmpty(frameInCell) || CGRectIsNull(frameInCell) || !isfinite(CGRectGetMidX(frameInCell))) return NO;

    CGFloat cellWidth = CGRectGetWidth(cell.bounds);
    CGFloat searchMinX = MAX(cellWidth - 140.0, cellWidth * 0.62);
    BOOL plausibleSize = CGRectGetWidth(frameInCell) <= 96.0 && CGRectGetHeight(frameInCell) <= 96.0;
    BOOL rightSide = CGRectGetMidX(frameInCell) >= searchMinX;
    return plausibleSize && rightSide;
}

// Capture the cell's native chrome exactly once, before the enhancement suite first
// mutates it (margins here, stack spacing in the row polish, backgrounds in the
// multireddit child styling — all of which stash into this same dictionary).
static NSMutableDictionary *ApolloSubredditIndexCaptureCellNativeState(UITableViewCell *cell) {
    if (!cell) return nil;
    NSMutableDictionary *state = objc_getAssociatedObject(cell, &kApolloSubredditCellNativeStateKey);
    if (state) return state;
    state = [NSMutableDictionary dictionary];
    UIEdgeInsets separatorInset = cell.separatorInset;
    UIEdgeInsets layoutMargins = ApolloSubredditIndexAuthoredMargins(cell);
    // Apollo's list cells preserve their superview's layout margins and
    // inherit the table's separator inset, and the suite widens both on the
    // TABLE (ApplySeparatorInsets, before any cell displays). So a cell first
    // seen with the suite on reports the 38pt enhancement inset on its right
    // edge — reading it back here would snapshot the enhanced value as
    // "native", and the master-off restore would write it straight back,
    // leaving the favourite stars inset on exactly the cells that had been
    // on screen (#1010). Substitute the table's captured native right edge,
    // which is what the cell would have shown with the suite off.
    UIEdgeInsets contentMargins = ApolloSubredditIndexAuthoredMargins(cell.contentView);
    UITableView *tableView = ApolloSubredditIndexTableForCell(cell);
    NSDictionary *tableState = tableView ? objc_getAssociatedObject(tableView, &kApolloSubredditTableNativeStateKey) : nil;
    if (tableState) {
        UIEdgeInsets nativeTableMargins = [tableState[@"layoutMargins"] UIEdgeInsetsValue];
        UIEdgeInsets nativeTableSeparatorInset = [tableState[@"separatorInset"] UIEdgeInsetsValue];
        if (layoutMargins.right >= ApolloSubredditIndexRightInset &&
            layoutMargins.right == tableView.layoutMargins.right) {
            layoutMargins.right = nativeTableMargins.right;
            // The content view inherits the cell's right margin through the
            // same chain (less the strip UIKit reserves for the section
            // index), and that inherited value is what positions the star.
            // Natively the cell's right edge is too small to win, so the
            // content view shows its own margin — UIKit's default, the same
            // value its untouched left edge carries.
            CGFloat indexStrip = MAX(CGRectGetWidth(cell.bounds) - CGRectGetMaxX(cell.contentView.frame), 0.0);
            if (contentMargins.right > contentMargins.left + 0.5) {
                contentMargins.right = MAX(contentMargins.left, nativeTableMargins.right - indexStrip);
            }
        }
        if (separatorInset.right >= ApolloSubredditIndexRightInset &&
            separatorInset.right == tableView.separatorInset.right) {
            separatorInset.right = nativeTableSeparatorInset.right;
        }
    }
    state[@"separatorInset"] = [NSValue valueWithUIEdgeInsets:separatorInset];
    state[@"layoutMargins"] = [NSValue valueWithUIEdgeInsets:layoutMargins];
    state[@"contentMargins"] = [NSValue valueWithUIEdgeInsets:contentMargins];
    state[@"cellBackgroundColor"] = cell.backgroundColor ?: (id)[NSNull null];
    state[@"contentBackgroundColor"] = cell.contentView.backgroundColor ?: (id)[NSNull null];
    state[@"cellOpaque"] = @(cell.opaque);
    state[@"cellSafeMargins"] = @(cell.insetsLayoutMarginsFromSafeArea);
    state[@"contentSafeMargins"] = @(cell.contentView.insetsLayoutMarginsFromSafeArea);
    state[@"cellPreservesMargins"] = @(cell.preservesSuperviewLayoutMargins);
    state[@"contentPreservesMargins"] = @(cell.contentView.preservesSuperviewLayoutMargins);
    objc_setAssociatedObject(cell, &kApolloSubredditCellNativeStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return state;
}

static CGFloat ApolloSubredditIndexContentRightMargin(UITableViewCell *cell, BOOL drawer) {
    if (![cell isMemberOfClass:ApolloClassRedditListTableViewCell]) return drawer ? 16.0 : 0.0;
    UITableView *table = ApolloSubredditIndexTableForCell(cell);
    ApolloSubredditIndexOverlayView *index = objc_getAssociatedObject(table, &kApolloSubredditIndexOverlayKey);
    UIStackView *stack = ApolloSubredditIndexRedditListMainStackView(cell);
    if (index.window && stack) {
        // UIKit changes its native index reservation when rotating and moving
        // this retained table between displays. Keep the native star's trailing
        // edge a constant distance from our visible letters instead of adding a
        // second orientation-dependent inset. This also applies while editing:
        // UIKit changes contentView's origin/width for the delete and reorder
        // controls, but dropping this margin moves the star into the index/rail.
        // Read Apollo's native stack padding in that current editing geometry;
        // its accessory button and constraints continue to own the actual star.
        for (NSLayoutConstraint *constraint in cell.contentView.constraints) {
            if (!constraint.active || constraint.firstItem != stack || constraint.firstAttribute != NSLayoutAttributeTrailing
                || constraint.secondItem != cell.contentView.layoutMarginsGuide
                || constraint.secondAttribute != NSLayoutAttributeTrailing) continue;
            CGPoint glyphCenter = [cell convertPoint:CGPointMake(CGRectGetMaxX(index.bounds)
                - ApolloSubredditIndexGlyphRightInset, 0) fromView:index];
            return MAX(0.0, CGRectGetMaxX(cell.contentView.frame) - glyphCenter.x + 18.0 + constraint.constant);
        }
    }
    return drawer ? 16.0 : 0.0;
}

static void ApolloSubredditIndexApplyCellMarginsOnce(UITableViewCell *cell) {
    BOOL drawer = ApolloDuoSplitIsSubredditOverlayView(cell);
    BOOL isolatedMargins = drawer || ApolloDuoRailHasVisibleSideBar();
    CGFloat contentRightMargin = ApolloSubredditIndexContentRightMargin(cell, drawer);
    NSMutableDictionary *native = ApolloSubredditIndexCaptureCellNativeState(cell);
    BOOL wasIsolated = [native[@"isolatedMarginsApplied"] boolValue];
    BOOL isolationStillApplied = !isolatedMargins ||
        (!cell.insetsLayoutMarginsFromSafeArea && !cell.contentView.insetsLayoutMarginsFromSafeArea
         && !cell.preservesSuperviewLayoutMargins && !cell.contentView.preservesSuperviewLayoutMargins
         && fabs(cell.contentView.layoutMargins.right - contentRightMargin) < 0.5
         && fabs(cell.layoutMargins.right - ApolloSubredditIndexRightInset) < 0.5);
    if ([objc_getAssociatedObject(cell, &kApolloSubredditCellMarginsAppliedKey) boolValue]
        && isolatedMargins == wasIsolated && isolationStillApplied) return;
    // The same native list survives folding. Restore its margin inheritance
    // before it returns to the ordinary phone navigation stack.
    if (wasIsolated && !isolatedMargins) ApolloSubredditIndexRestoreCellNativeState(cell);
    native[@"isolatedMarginsApplied"] = @(isolatedMargins);
    if (isolatedMargins) {
        // UIKit already shortens contentView for the index and side rail.
        // Inheriting the table's safe-area margin adds that rail a second
        // time (168pt on the cover), pushing stars away from the index.
        // The drawer likewise owns its edge independently of window chrome.
        cell.insetsLayoutMarginsFromSafeArea = NO;
        cell.contentView.insetsLayoutMarginsFromSafeArea = NO;
        cell.preservesSuperviewLayoutMargins = NO;
        cell.contentView.preservesSuperviewLayoutMargins = NO;
        UIEdgeInsets contentMargins = cell.contentView.layoutMargins;
        contentMargins.top = cell.layoutMargins.top;
        contentMargins.bottom = cell.layoutMargins.bottom;
        contentMargins.right = contentRightMargin;
        cell.contentView.layoutMargins = contentMargins;
        UIEdgeInsets drawerMargins = cell.layoutMargins;
        drawerMargins.right = ApolloSubredditIndexRightInset;
        cell.layoutMargins = drawerMargins;
    }

    UIEdgeInsets inset = cell.separatorInset;
    if (inset.right < ApolloSubredditIndexRightInset) {
        inset.right = ApolloSubredditIndexRightInset;
        cell.separatorInset = inset;
    }

    if (cell.layoutMargins.right < ApolloSubredditIndexRightInset) {
        UIEdgeInsets margins = ApolloSubredditIndexAuthoredMargins(cell);
        margins.right = ApolloSubredditIndexRightInset;
        cell.layoutMargins = margins;
    }

    objc_setAssociatedObject(cell, &kApolloSubredditCellMarginsAppliedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL ApolloSubredditIndexStringLooksLikeSubredditName(NSString *string) {
    NSString *trimmed = [ApolloSpellingCanonical(string) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return NO;

    static NSSet<NSString *> *blocked;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        blocked = [NSSet setWithArray:@[
            @"Home",
            @"Popular Posts",
            @"All Posts",
            @"Moderator Posts",
            @"Posts from subscriptions",
            @"Most popular posts across Reddit",
            @"Posts across all subreddits",
            @"Posts from moderated subreddits",
            @"FAVORITES",
            @"MODERATOR",
            @"MULTIREDDITS",
            @"FOLLOWING" // ApolloFollowingSection's synthetic section
        ]];
    });
    if ([blocked containsObject:trimmed]) return NO;

    if (trimmed.length == 1) {
        unichar ch = [trimmed characterAtIndex:0];
        if ([[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:ch]) return NO;
    }

    if ([trimmed rangeOfString:@"\n"].location != NSNotFound) return NO;
    if ([trimmed containsString:@"Posts from"] || [trimmed containsString:@"Posts across"] || [trimmed containsString:@"Most popular"]) return NO;
    return YES;
}

static BOOL ApolloSubredditIndexStringLooksLikeHeaderTitle(NSString *string) {
    NSString *trimmed = [ApolloSpellingCanonical(string) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return NO;
    if ([trimmed isEqualToString:@"FAVORITES"] || [trimmed isEqualToString:@"MODERATOR"] || [trimmed isEqualToString:@"MULTIREDDITS"]) return YES;
    if ([trimmed isEqualToString:@"FOLLOWING"]) return YES; // ApolloFollowingSection's synthetic section
    if (trimmed.length == 1) {
        unichar ch = [trimmed characterAtIndex:0];
        if ([[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:ch]) return YES;
        if ([[NSCharacterSet decimalDigitCharacterSet] characterIsMember:ch]) return YES;
        if (ch == '#') return YES;
    }
    return NO;
}

static UILabel *ApolloSubredditIndexHeaderLabelInView(UIView *view) {
    if (!view) return nil;

    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:view];
    while (stack.count > 0) {
        UIView *candidate = stack.lastObject;
        [stack removeLastObject];

        if ([candidate isKindOfClass:[UILabel class]] && !candidate.hidden && candidate.alpha > 0.05) {
            UILabel *label = (UILabel *)candidate;
            if (ApolloSubredditIndexStringLooksLikeHeaderTitle(label.text)) return label;
        }

        for (UIView *subview in candidate.subviews) {
            [stack addObject:subview];
        }
    }
    return nil;
}

static BOOL ApolloSubredditIndexViewContainsView(UIView *container, UIView *target) {
    if (!container || !target) return NO;
    if (container == target) return YES;
    for (UIView *subview in container.subviews) {
        if (ApolloSubredditIndexViewContainsView(subview, target)) return YES;
    }
    return NO;
}

static void ApolloSubredditIndexClearHeaderBackgrounds(UIView *view, UILabel *labelToKeep) {
    if (view != labelToKeep) {
        view.backgroundColor = [UIColor clearColor];
        view.layer.backgroundColor = UIColor.clearColor.CGColor;
        view.opaque = NO;
        if ([view isKindOfClass:[UIVisualEffectView class]] && !ApolloSubredditIndexViewContainsView(view, labelToKeep)) {
            view.hidden = YES;
        }
    }
    for (UIView *subview in view.subviews) {
        ApolloSubredditIndexClearHeaderBackgrounds(subview, labelToKeep);
    }
}

static Class ApolloSubredditIndexTableHeaderFooterViewClass(void) {
    return [UITableViewHeaderFooterView class];
}

static void ApolloSubredditIndexClearHeaderChrome(UIView *header, UILabel *labelToKeep) {
    if (!header) return;

    ApolloSubredditIndexClearHeaderBackgrounds(header, labelToKeep);

    Class headerFooterClass = ApolloSubredditIndexTableHeaderFooterViewClass();
    if (headerFooterClass && [header isKindOfClass:headerFooterClass]) {
        UITableViewHeaderFooterView *headerFooter = (UITableViewHeaderFooterView *)header;
        if (!headerFooter.backgroundView) {
            UIView *clearBackground = [[UIView alloc] initWithFrame:CGRectZero];
            clearBackground.backgroundColor = [UIColor clearColor];
            clearBackground.opaque = NO;
            headerFooter.backgroundView = clearBackground;
        } else {
            headerFooter.backgroundView.backgroundColor = [UIColor clearColor];
            headerFooter.backgroundView.layer.backgroundColor = UIColor.clearColor.CGColor;
            headerFooter.backgroundView.opaque = NO;
        }
        headerFooter.contentView.backgroundColor = [UIColor clearColor];
        headerFooter.contentView.layer.backgroundColor = UIColor.clearColor.CGColor;
        headerFooter.contentView.opaque = NO;
        ApolloSubredditIndexClearHeaderBackgrounds(headerFooter.contentView, labelToKeep);
    }

    header.backgroundColor = [UIColor clearColor];
    header.layer.backgroundColor = UIColor.clearColor.CGColor;
    header.opaque = NO;
}

static UITableView *ApolloSubredditIndexTableForView(UIView *view) {
    while (view) {
        if ([view isKindOfClass:[UITableView class]]) return (UITableView *)view;
        view = view.superview;
    }
    return nil;
}

static UILabel *ApolloSubredditIndexBestTitleLabelInView(UIView *view, UITableViewCell *cell) {
    if (!view || !cell) return nil;

    UILabel *bestLabel = nil;
    CGFloat bestScore = -CGFLOAT_MAX;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:view];
    while (stack.count > 0) {
        UIView *candidate = stack.lastObject;
        [stack removeLastObject];

        if ([candidate isKindOfClass:[UILabel class]] && !candidate.hidden && candidate.alpha > 0.05) {
            UILabel *label = (UILabel *)candidate;
            NSString *text = label.text;
            if (ApolloSubredditIndexStringLooksLikeSubredditName(text)) {
                CGRect frameInCell = [cell convertRect:label.bounds fromView:label];
                CGFloat fontSize = label.font.pointSize;
                CGFloat width = CGRectGetWidth(frameInCell);
                CGFloat leftBonus = MAX(0.0, 180.0 - CGRectGetMinX(frameInCell)) / 18.0;
                CGFloat score = (fontSize * 4.0) + MIN(width, 220.0) / 20.0 + leftBonus;
                if (score > bestScore) {
                    bestScore = score;
                    bestLabel = label;
                }
            }
        }

        for (UIView *subview in candidate.subviews) {
            [stack addObject:subview];
        }
    }
    return bestLabel;
}

static NSString *ApolloSubredditIndexCellTitle(UITableViewCell *cell) {
    if (!cell) return nil;

    NSString *title = cell.textLabel.text;
    title = [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (ApolloSubredditIndexStringLooksLikeSubredditName(title)) return title;

    UILabel *label = ApolloSubredditIndexBestTitleLabelInView(cell.contentView ?: cell, cell);
    title = [label.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return title.length > 0 ? title : nil;
}

static BOOL ApolloSubredditIndexControlHasFavoriteAction(UIControl *control) {
    if (!control) return NO;

    // Apollo reuses RedditListTableViewCell's accessory button for both a
    // subreddit star and a multireddit expand chevron. Their frames look the
    // same, so identify the control by the action it actually sends instead
    // of treating every right-side button as a favorite toggle.
    NSString *favoriteAction = NSStringFromSelector(@selector(favoriteSubredditButtonTapped:));
    for (id target in control.allTargets) {
        NSArray<NSString *> *actions =
            [control actionsForTarget:target forControlEvent:UIControlEventTouchUpInside];
        if ([actions containsObject:favoriteAction]) return YES;
    }
    return NO;
}

static UIControl *ApolloSubredditIndexFindStarControlInView(UIView *view, UITableViewCell *cell) {
    if (!view || !cell) return nil;

    UIControl *accessoryButton = ApolloSubredditIndexRedditListAccessoryButton(cell);
    if (ApolloSubredditIndexControlHasFavoriteAction(accessoryButton) &&
        !accessoryButton.hidden &&
        accessoryButton.alpha > 0.05 &&
        ApolloSubredditIndexStarControlFrameIsPlausible(accessoryButton, cell, NULL)) {
        return accessoryButton;
    }

    UIControl *best = nil;
    CGFloat bestX = -CGFLOAT_MAX;
    CGFloat cellWidth = CGRectGetWidth(cell.bounds);
    CGFloat searchMinX = MAX(cellWidth - 118.0, cellWidth * 0.68);

    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:view];
    while (stack.count > 0) {
        UIView *candidate = stack.lastObject;
        [stack removeLastObject];

        if ([candidate isKindOfClass:[UIControl class]] &&
            ![candidate isMemberOfClass:[ApolloSubredditStarHitProxy class]] &&
            !candidate.hidden && candidate.alpha > 0.05 &&
            ApolloSubredditIndexControlHasFavoriteAction((UIControl *)candidate)) {
            CGRect frameInCell = CGRectZero;
            BOOL plausibleSize = ApolloSubredditIndexStarControlFrameIsPlausible((UIControl *)candidate, cell, &frameInCell);
            CGFloat midX = CGRectGetMidX(frameInCell);
            BOOL rightSide = midX >= searchMinX;
            if (plausibleSize && rightSide && midX > bestX) {
                best = (UIControl *)candidate;
                bestX = midX;
            }
        }

        for (UIView *subview in candidate.subviews) {
            [stack addObject:subview];
        }
    }

    return best;
}

static void ApolloSubredditIndexClearStarChrome(UIControl *control) {
    if (!control) return;

    control.highlighted = NO;
    control.backgroundColor = [UIColor clearColor];
    control.layer.backgroundColor = UIColor.clearColor.CGColor;
    [control cancelTrackingWithEvent:nil];

    if ([control isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)control;
        button.highlighted = NO;
        // Prevent auto-dimming on a button we don't own (no clean non-deprecated API for this).
        button.adjustsImageWhenHighlighted = NO;
        button.adjustsImageWhenDisabled = NO;

        UIControlState states[] = {
            UIControlStateNormal,
            UIControlStateHighlighted,
            UIControlStateSelected,
            UIControlStateDisabled,
            (UIControlStateSelected | UIControlStateHighlighted),
            (UIControlStateSelected | UIControlStateDisabled)
        };

        for (NSUInteger idx = 0; idx < sizeof(states) / sizeof(states[0]); idx++) {
            [button setBackgroundImage:nil forState:states[idx]];
        }
    }

    for (UIView *subview in control.subviews) {
        if (![subview isKindOfClass:[UIImageView class]]) {
            subview.backgroundColor = [UIColor clearColor];
            subview.layer.backgroundColor = UIColor.clearColor.CGColor;
        }
    }

    [control setNeedsLayout];
    [control setNeedsDisplay];
}

static CGRect ApolloSubredditIndexProxyFrameForCell(UITableViewCell *cell, UIControl *nativeControl) {
    CGFloat cellWidth = CGRectGetWidth(cell.bounds);
    CGFloat cellHeight = CGRectGetHeight(cell.bounds);
    CGFloat width = MIN(ApolloSubredditStarHitWidth, MAX(cellWidth, 0.0));
    CGFloat visibleWidth = MAX(width - MIN(ApolloSubredditStarHitTrailingInset, width), 0.0);

    if (!nativeControl) {
        return CGRectMake(MAX(cellWidth - width, 0.0), 0.0, visibleWidth, cellHeight);
    }

    CGRect nativeFrame = [cell convertRect:nativeControl.bounds fromView:nativeControl];
    CGFloat minX = CGRectGetMidX(nativeFrame) - (width / 2.0);
    minX = MIN(MAX(minX, 0.0), MAX(cellWidth - width, 0.0));
    return CGRectMake(minX, 0.0, visibleWidth, cellHeight);
}

static void ApolloSubredditIndexRemoveStarProxyFromCell(UITableViewCell *cell) {
    ApolloSubredditStarHitProxy *proxy = objc_getAssociatedObject(cell, &kApolloSubredditStarProxyKey);
    [proxy removeFromSuperview];
    objc_setAssociatedObject(cell, &kApolloSubredditStarProxyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@implementation ApolloSubredditStarHitProxy

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.exclusiveTouch = YES;
        [self addTarget:self action:@selector(apollo_starTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return self;
}

- (void)apollo_starTapped {
    // Resolve only for an actual tap. The proxy is positioned from cell
    // layoutSubviews, where walking Apollo's sectioned model is too costly.
    if ([self apollo_currentSubredditName].length == 0) return;

    // When Confirm Favorite Changes is on, defer the mutation (and its
    // scroll-anchor compensation) until the user confirms — otherwise the
    // anchor restore would run against an unchanged table and the later
    // confirmed mutation would shift rows with no compensation.
    if (!ApolloFavoriteConfirmShouldPrompt()) {
        [self apollo_performStarTap];
        return;
    }
    __weak typeof(self) weakSelf = self;
    ApolloFavoriteConfirmRun(self, ^NSString * {
        return [weakSelf apollo_currentSubredditName];
    }, ^{
        [weakSelf apollo_performStarTap];
    });
}

- (NSString *)apollo_currentSubredditName {
    UITableView *tableView = self.tableView;
    UITableViewCell *cell = self.cell;
    if (!tableView || !cell || ![cell isDescendantOfView:tableView]) return nil;
    NSIndexPath *path = [tableView indexPathForCell:cell];
    return ApolloSubredditListNameAtIndexPath(tableView, path);
}

- (void)apollo_performStarTap {
    UIControl *nativeControl = self.nativeControl;
    UITableView *tableView = self.tableView;
    NSString *subredditName = [self apollo_currentSubredditName];
    if (!nativeControl || !tableView || subredditName.length == 0) return;

    ApolloLog(@"[SubredditIndex] star-tap subreddit=%@", subredditName ?: @"(unknown)");

    // Capture the topmost-visible row's content + y-offset so we can
    // compensate for Apollo's synchronous favorites row insert/delete,
    // which otherwise shifts everything below the insertion point.
    NSString *anchorTitle = nil;
    NSInteger anchorSection = NSNotFound;
    CGFloat anchorDeltaY = 0.0;
    {
        CGFloat topY = tableView.contentOffset.y + tableView.adjustedContentInset.top;
        CGFloat bestMinY = CGFLOAT_MAX;
        for (UITableViewCell *visibleCell in tableView.visibleCells) {
            NSIndexPath *ip = [tableView indexPathForCell:visibleCell];
            if (!ip) continue;
            NSString *title = ApolloSubredditIndexCellTitle(visibleCell);
            if (title.length == 0) continue;
            CGRect rect = [tableView rectForRowAtIndexPath:ip];
            if (CGRectGetMaxY(rect) <= topY + 0.5) continue;
            if (CGRectGetMinY(rect) < bestMinY) {
                bestMinY = CGRectGetMinY(rect);
                anchorTitle = title;
                anchorSection = ip.section;
                anchorDeltaY = CGRectGetMinY(rect) - tableView.contentOffset.y;
            }
        }
    }

    [nativeControl sendActionsForControlEvents:UIControlEventTouchUpInside];

    if (anchorTitle.length > 0) {
        UITableViewCell *bestMatch = nil;
        UITableViewCell *sectionMatch = nil;
        for (UITableViewCell *visibleCell in tableView.visibleCells) {
            NSString *title = ApolloSubredditIndexCellTitle(visibleCell);
            if (![title isEqualToString:anchorTitle]) continue;
            if (!bestMatch) bestMatch = visibleCell;
            NSIndexPath *ip = [tableView indexPathForCell:visibleCell];
            if (ip && ip.section == anchorSection) {
                sectionMatch = visibleCell;
                break;
            }
        }
        UITableViewCell *match = sectionMatch ?: bestMatch;
        NSIndexPath *matchPath = match ? [tableView indexPathForCell:match] : nil;
        if (matchPath) {
            CGRect rect = [tableView rectForRowAtIndexPath:matchPath];
            CGPoint newOffset = CGPointMake(tableView.contentOffset.x, CGRectGetMinY(rect) - anchorDeltaY);
            [tableView setContentOffset:ApolloSubredditIndexClampedContentOffset(tableView, newOffset) animated:NO];
        }
    }

    ApolloSubredditIndexClearStarChrome(nativeControl);
}

@end

// The index's scrub recognizer. It claims every touch that lands on the index
// (ancestor navigation pans are required to wait for it, see
// -gestureRecognizer:shouldBeRequiredToFailByGestureRecognizer:) but stays
// Possible until the finger has moved past the slop, then decides once:
//   - a drag that is mostly leftward (Apollo's right-edge forward swipe
//     starting on the index) fails it, so the waiting navigation pan takes
//     over and the list is never scrolled;
//   - any other movement past the slop begins the scrub;
//   - a touch lifted without moving ends it as a tap (jump to that letter).
// A UILongPressGestureRecognizer with minimumPressDuration 0 began at
// touch-down instead, so a forward swipe from the index scrubbed the list
// (issue #1695).
static const CGFloat ApolloSubredditIndexScrubSlop = 6.0;

@interface ApolloSubredditIndexScrubGestureRecognizer : UIGestureRecognizer
@property (nonatomic) CGPoint apollo_startPoint;
@end

@implementation ApolloSubredditIndexScrubGestureRecognizer

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    if (touches.count != 1 || self.numberOfTouches > 1) {
        // A second finger ends the index gesture. Failed is only valid while
        // it is still undecided; a scrub that already began must cancel.
        if (self.state == UIGestureRecognizerStatePossible) {
            self.state = UIGestureRecognizerStateFailed;
        } else if (self.state == UIGestureRecognizerStateBegan ||
                   self.state == UIGestureRecognizerStateChanged) {
            ApolloLog(@"[SubredditIndex] scrub cancelled by a second touch");
            self.state = UIGestureRecognizerStateCancelled;
        }
        return;
    }
    self.apollo_startPoint = [touches.anyObject locationInView:self.view];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    if (self.state == UIGestureRecognizerStatePossible) {
        CGPoint point = [touches.anyObject locationInView:self.view];
        CGFloat dx = point.x - self.apollo_startPoint.x;
        CGFloat dy = point.y - self.apollo_startPoint.y;
        if (hypot(dx, dy) < ApolloSubredditIndexScrubSlop) return;
        // Decide once, at the slop: mostly leftward means a navigation swipe.
        if (dx < 0.0 && fabs(dx) > fabs(dy) * 1.5) {
            ApolloLog(@"[SubredditIndex] scrub yields to a horizontal swipe (dx %.0f, dy %.0f)", dx, dy);
            self.state = UIGestureRecognizerStateFailed;
        } else {
            self.state = UIGestureRecognizerStateBegan;
        }
    } else if (self.state == UIGestureRecognizerStateBegan ||
               self.state == UIGestureRecognizerStateChanged) {
        self.state = UIGestureRecognizerStateChanged;
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    // From Possible this is a tap; the action sees Ended with nothing scrolled.
    if (self.state == UIGestureRecognizerStatePossible ||
        self.state == UIGestureRecognizerStateBegan ||
        self.state == UIGestureRecognizerStateChanged) {
        self.state = UIGestureRecognizerStateEnded;
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    if (self.state == UIGestureRecognizerStatePossible) {
        self.state = UIGestureRecognizerStateFailed;
    } else if (self.state == UIGestureRecognizerStateBegan ||
               self.state == UIGestureRecognizerStateChanged) {
        self.state = UIGestureRecognizerStateCancelled;
    }
}

@end

// YES while the list's navigation controller is in an interactive push/pop
// (e.g. a forward swipe already revealing the next page). The index must not
// scroll the list underneath that transition.
static BOOL ApolloSubredditIndexNavigationTransitionIsInteractive(UIView *view) {
    UINavigationController *nav = ApolloSubredditIndexOwningViewController(view).navigationController;
    id<UIViewControllerTransitionCoordinator> coordinator = nav.transitionCoordinator;
    return coordinator && coordinator.isInteractive;
}

@implementation ApolloSubredditIndexOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.activeIndex = NSNotFound;
        self.lastScrolledIndex = NSNotFound;
        self.selectionFeedbackGenerator = [[UISelectionFeedbackGenerator alloc] init];
        self.userInteractionEnabled = YES;
        self.clipsToBounds = NO;
        // Claim the index touch at touch-down. Raw touches can be delayed or
        // cancelled by the extra navigation/split ancestors in the Duo sidebar.
        self.scrubGesture = [[ApolloSubredditIndexScrubGestureRecognizer alloc]
            initWithTarget:self action:@selector(apollo_scrub:)];
        self.scrubGesture.delegate = self;
        [self addGestureRecognizer:self.scrubGesture];
    }
    return self;
}

- (void)apollo_applyThemeTintToLabels {
    UIColor *accentColor = ApolloSubredditIndexThemeAccentColor(self.tableView, self);
    for (UILabel *label in self.labels) {
        label.textColor = accentColor;
    }
}

- (void)tintColorDidChange {
    [super tintColorDidChange];
    [self apollo_applyThemeTintToLabels];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self apollo_applyThemeTintToLabels];
    [self apollo_scheduleDeferredThemeTintRefresh];
}

- (void)apollo_scheduleDeferredThemeTintRefresh {
    __weak ApolloSubredditIndexOverlayView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloSubredditIndexOverlayView *strongSelf = weakSelf;
        [strongSelf apollo_applyThemeTintToLabels];
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.20 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloSubredditIndexOverlayView *strongSelf = weakSelf;
        [strongSelf apollo_applyThemeTintToLabels];
    });
}

- (void)updateWithTableView:(UITableView *)tableView titles:(NSArray<NSString *> *)titles {
    self.tableView = tableView;
    self.titles = titles ?: @[];
    self.backgroundColor = [UIColor clearColor];

    if (self.labels.count != self.titles.count) {
        for (UILabel *label in self.labels) {
            [label removeFromSuperview];
        }
        NSMutableArray<UILabel *> *labels = [NSMutableArray arrayWithCapacity:self.titles.count];
        for (NSString *title in self.titles) {
            UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
            label.text = title;
            label.textAlignment = NSTextAlignmentCenter;
            label.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
            label.adjustsFontSizeToFitWidth = YES;
            label.minimumScaleFactor = 0.65;
            label.layer.anchorPoint = CGPointMake(0.5, 0.5);
            [self addSubview:label];
            [labels addObject:label];
        }
        self.labels = labels;
    } else {
        [self.labels enumerateObjectsUsingBlock:^(UILabel *label, NSUInteger idx, BOOL *stop) {
            label.text = self.titles[idx];
        }];
    }

    [self apollo_applyThemeTintToLabels];
    [self apollo_scheduleDeferredThemeTintRefresh];
    [self setNeedsLayout];
    [self applyMagnificationForIndex:self.activeIndex animated:NO];
}

- (void)layoutSubviews {
    [super layoutSubviews];

    NSUInteger count = self.labels.count;
    if (count == 0) return;

    CGFloat topInset = 4.0;
    CGFloat bottomInset = 4.0;
    CGFloat availableHeight = MAX(self.bounds.size.height - topInset - bottomInset, 1.0);
    CGFloat slotHeight = availableHeight / count;
    CGFloat labelHeight = MIN(MAX(slotHeight, 10.0), 16.0);

    [self.labels enumerateObjectsUsingBlock:^(UILabel *label, NSUInteger idx, BOOL *stop) {
        CGFloat centerY = topInset + (slotHeight * idx) + (slotHeight / 2.0);
        label.bounds = CGRectMake(0.0, 0.0, ApolloSubredditIndexGlyphWidth, labelHeight);
        label.center = CGPointMake(CGRectGetMaxX(self.bounds) - ApolloSubredditIndexGlyphRightInset, centerY);
    }];
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (![super pointInside:point withEvent:event]) return NO;
    CGFloat width = ApolloDeviceIsDuo() ? ApolloSubredditIndexDuoGestureWidth : ApolloSubredditIndexGestureWidth;
    return point.x >= CGRectGetWidth(self.bounds) - width;
}

- (NSInteger)indexForPoint:(CGPoint)point {
    if (self.titles.count == 0) return NSNotFound;
    CGFloat topInset = 4.0;
    CGFloat bottomInset = 4.0;
    CGFloat availableHeight = MAX(self.bounds.size.height - topInset - bottomInset, 1.0);
    CGFloat clampedY = MIN(MAX(point.y - topInset, 0.0), availableHeight - 0.01);
    NSInteger index = (NSInteger)floor((clampedY / availableHeight) * self.titles.count);
    return MIN(MAX(index, 0), (NSInteger)self.titles.count - 1);
}

- (void)applyMagnificationForIndex:(NSInteger)index animated:(BOOL)animated {
    void (^changes)(void) = ^{
        [self.labels enumerateObjectsUsingBlock:^(UILabel *label, NSUInteger idx, BOOL *stop) {
            CGFloat distance = index == NSNotFound ? CGFLOAT_MAX : fabs((CGFloat)((NSInteger)idx - index));
            CGFloat scale = 1.0;
            CGFloat translateX = 0.0;
            if (distance == 0.0) {
                scale = sModernSubredditDividers ? 3.75 : 2.90;
                translateX = sModernSubredditDividers ? -38.0 : -27.0;
            } else if (distance == 1.0) {
                scale = sModernSubredditDividers ? 2.35 : 1.85;
                translateX = sModernSubredditDividers ? -23.0 : -16.0;
            } else if (distance == 2.0) {
                scale = sModernSubredditDividers ? 1.60 : 1.38;
                translateX = sModernSubredditDividers ? -10.0 : -7.0;
            }
            CGAffineTransform transform = CGAffineTransformMakeTranslation(translateX, 0.0);
            label.transform = CGAffineTransformScale(transform, scale, scale);
            label.alpha = index == NSNotFound ? 1.0 : (distance <= 2.0 ? 1.0 : 0.72);
        }];
    };

    if (animated) {
        [UIView animateWithDuration:0.08
                              delay:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                         animations:changes
                         completion:nil];
    } else {
        changes();
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture
        shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    // A touch that begins on the index is an index scrub, including a slightly
    // diagonal drag. The ancestor navigation pans remain available elsewhere.
    return gesture == self.scrubGesture && other.view &&
        [self isDescendantOfView:other.view] &&
        [other isKindOfClass:UIPanGestureRecognizer.class];
}

- (void)apollo_scrub:(UIGestureRecognizer *)gesture {
    BOOL tapped = gesture.state == UIGestureRecognizerStateEnded &&
        self.lastScrolledIndex == NSNotFound;
    if (gesture.state == UIGestureRecognizerStateBegan ||
        gesture.state == UIGestureRecognizerStateChanged || tapped) {
        if (ApolloSubredditIndexNavigationTransitionIsInteractive(self)) {
            // A navigation swipe already owns this touch: leave the list alone.
            self.activeIndex = NSNotFound;
            [self applyMagnificationForIndex:NSNotFound animated:YES];
            return;
        }
        NSInteger index = [self indexForPoint:[gesture locationInView:self]];
        if (index == NSNotFound || index >= (NSInteger)self.titles.count) return;
        self.activeIndex = index;
        [self applyMagnificationForIndex:index animated:YES];
        if (self.lastScrolledIndex == index) return;
        self.lastScrolledIndex = index;
        [self.selectionFeedbackGenerator selectionChanged];
        [self.selectionFeedbackGenerator prepare];
        ApolloSubredditIndexScrollToTitle(self.tableView, self.titles[index], index);
        if (tapped) {
            self.activeIndex = NSNotFound;
            self.lastScrolledIndex = NSNotFound;
            [self applyMagnificationForIndex:NSNotFound animated:YES];
        }
    } else if (gesture.state == UIGestureRecognizerStateEnded ||
               gesture.state == UIGestureRecognizerStateCancelled ||
               gesture.state == UIGestureRecognizerStateFailed) {
        self.activeIndex = NSNotFound;
        self.lastScrolledIndex = NSNotFound;
        [self applyMagnificationForIndex:NSNotFound animated:YES];
    }
}

@end

static CGPoint ApolloSubredditIndexClampedContentOffset(UITableView *tableView, CGPoint requestedOffset) {
    CGFloat minY = -tableView.adjustedContentInset.top;
    CGFloat maxY = MAX(minY, tableView.contentSize.height - CGRectGetHeight(tableView.bounds) + tableView.adjustedContentInset.bottom);
    requestedOffset.y = MIN(MAX(requestedOffset.y, minY), maxY);
    return requestedOffset;
}

static NSInteger ApolloSubredditIndexSectionForIndexTitle(UITableView *tableView, NSString *title) {
    NSArray<NSString *> *titles = ApolloSubredditIndexTitlesForTable(tableView);
    NSInteger titleIndex = [titles indexOfObject:title];
    if (titleIndex == NSNotFound) return NSNotFound;

    NSInteger section = titleIndex;
    id<UITableViewDataSource> dataSource = tableView.dataSource;
    SEL sectionForTitle = @selector(tableView:sectionForSectionIndexTitle:atIndex:);
    if (dataSource && [dataSource respondsToSelector:sectionForTitle]) {
        section = ((NSInteger (*)(id, SEL, UITableView *, NSString *, NSInteger))objc_msgSend)(dataSource, sectionForTitle, tableView, title, titleIndex);
    }
    return section;
}

// The section of one of the index's leading glyphs (★ favorites, ○
// multireddits), read from its position: Apollo's index handler (and
// FollowingSection's, under its remap) maps those slots to the section at the
// same position. Layout callbacks can't ask the handler: once Apollo's own
// index has taken a touch that wasn't a vertical scrub, it answers NSNotFound
// for every title and scrolls the list 100 ms later.
static NSInteger ApolloSubredditIndexGlyphSection(UITableView *tableView, NSString *glyph) {
    NSArray<NSString *> *titles = ApolloSubredditIndexTitlesForTable(tableView);
    NSUInteger position = titles ? [titles indexOfObject:glyph] : NSNotFound;
    return position == NSNotFound ? NSNotFound : (NSInteger)position;
}

static BOOL ApolloSubredditIndexCellIsInFavoritesSection(UITableViewCell *cell, UITableView *tableView) {
    if (!cell || !tableView) return NO;
    NSIndexPath *indexPath = [tableView indexPathForCell:cell];
    if (!indexPath) return NO;
    NSInteger favoritesSection = ApolloSubredditIndexSectionForIndexTitle(tableView, @"★");
    return favoritesSection != NSNotFound && indexPath.section == favoritesSection;
}

static NSDictionary *ApolloSubredditIndexCaptureScrollAnchor(UITableView *tableView) {
    NSIndexPath *indexPath = tableView.indexPathsForVisibleRows.firstObject;
    if (!indexPath) return @{@"offset": [NSValue valueWithCGPoint:tableView.contentOffset]};

    CGRect rect = [tableView rectForRowAtIndexPath:indexPath];
    CGFloat delta = tableView.contentOffset.y - CGRectGetMinY(rect);
    return @{
        @"indexPath": indexPath,
        @"delta": @(delta),
        @"offset": [NSValue valueWithCGPoint:tableView.contentOffset]
    };
}

static void ApolloSubredditIndexRestoreScrollAnchor(UITableView *tableView, NSDictionary *anchor) {
    NSIndexPath *indexPath = anchor[@"indexPath"];
    NSNumber *deltaNumber = anchor[@"delta"];
    if (indexPath &&
        indexPath.section < [tableView numberOfSections] &&
        indexPath.row < [tableView numberOfRowsInSection:indexPath.section]) {
        CGRect rect = [tableView rectForRowAtIndexPath:indexPath];
        CGPoint offset = CGPointMake(tableView.contentOffset.x, CGRectGetMinY(rect) + deltaNumber.doubleValue);
        [tableView setContentOffset:ApolloSubredditIndexClampedContentOffset(tableView, offset) animated:NO];
        return;
    }

    NSValue *offsetValue = anchor[@"offset"];
    if (offsetValue) {
        [tableView setContentOffset:ApolloSubredditIndexClampedContentOffset(tableView, offsetValue.CGPointValue) animated:NO];
    }
}

static void ApolloSubredditIndexCleanVisibleStarChrome(UITableView *tableView, NSString *subredditName) {
    if (!tableView) return;
    if (tableView.editing) return;

    for (UITableViewCell *cell in tableView.visibleCells) {
        if (subredditName.length > 0) {
            NSString *cellTitle = ApolloSubredditIndexCellTitle(cell);
            if (![cellTitle isEqualToString:subredditName]) continue;
        }

        UIControl *control = ApolloSubredditIndexFindStarControlInView(cell, cell);
        ApolloSubredditIndexClearStarChrome(control);
    }
}

static BOOL ApolloSubredditIndexVisibleContainsSubredditName(UITableView *tableView, NSString *subredditName) {
    if (!tableView || subredditName.length == 0) return NO;
    for (UITableViewCell *cell in tableView.visibleCells) {
        if ([ApolloSubredditIndexCellTitle(cell) isEqualToString:subredditName]) return YES;
    }
    return NO;
}

static NSArray<NSIndexPath *> *ApolloSubredditIndexVisibleIndexPathsForSubredditName(UITableView *tableView, NSString *subredditName) {
    if (!tableView || subredditName.length == 0) return @[];

    NSMutableArray<NSIndexPath *> *indexPaths = [NSMutableArray array];
    for (UITableViewCell *cell in tableView.visibleCells) {
        if (![ApolloSubredditIndexCellTitle(cell) isEqualToString:subredditName]) continue;

        NSIndexPath *indexPath = [tableView indexPathForCell:cell];
        if (!indexPath) continue;
        if (indexPath.section >= [tableView numberOfSections]) continue;
        if (indexPath.row >= [tableView numberOfRowsInSection:indexPath.section]) continue;

        [indexPaths addObject:indexPath];
    }
    return indexPaths;
}

static void ApolloSubredditIndexRefreshFavorites(UITableView *tableView, NSString *subredditName, NSString *reason, BOOL shouldReload) {
    if (!tableView) return;

    NSArray<NSIndexPath *> *matchingVisibleRows = ApolloSubredditIndexVisibleIndexPathsForSubredditName(tableView, subredditName);
    BOOL reloadNeeded = shouldReload || !ApolloSubredditIndexVisibleContainsSubredditName(tableView, subredditName);
    BOOL rowReloaded = !reloadNeeded && matchingVisibleRows.count > 0;
    NSDictionary *anchor = (rowReloaded || reloadNeeded) ? ApolloSubredditIndexCaptureScrollAnchor(tableView) : nil;

    if (rowReloaded) {
        [UIView performWithoutAnimation:^{
            [tableView reloadRowsAtIndexPaths:matchingVisibleRows withRowAnimation:UITableViewRowAnimationNone];
            [tableView layoutIfNeeded];
            ApolloSubredditIndexRestoreScrollAnchor(tableView, anchor);
        }];
    } else if (reloadNeeded) {
        [UIView performWithoutAnimation:^{
            [tableView reloadData];
            [tableView layoutIfNeeded];
            ApolloSubredditIndexRestoreScrollAnchor(tableView, anchor);
        }];
    } else {
        for (UITableViewCell *cell in tableView.visibleCells) {
            [cell setNeedsLayout];
        }
    }

    ApolloSubredditIndexCleanVisibleStarChrome(tableView, nil);

    ApolloLog(@"[SubredditIndex] favorites-refresh reason=%@ subreddit=%@ rowReload=%lu fullReload=%d",
              reason ?: @"unknown",
              subredditName ?: @"(unknown)",
              (unsigned long)matchingVisibleRows.count,
              reloadNeeded);
}

static void ApolloSubredditIndexScheduleFavoritesRefresh(UITableView *tableView, UITableViewCell *cell, NSString *subredditName, UIControl *nativeControl) {
    NSTimeInterval delay = 0.30;
    if (!ApolloSubredditEnhancementsEnabled()) {
        if (!sConfirmFavoriteToggle) return;
        // Apollo can leave the native favorites row visible after a confirmed
        // tap is re-sent following the sheet's dismissal. Refresh from its
        // already-mutated model without applying any enhanced star chrome.
        __weak UITableView *weakTable = tableView;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UITableView *strongTable = weakTable;
            if (!strongTable || !strongTable.window) return;
            NSDictionary *anchor = ApolloSubredditIndexCaptureScrollAnchor(strongTable);
            [UIView performWithoutAnimation:^{
                [strongTable reloadData];
                [strongTable layoutIfNeeded];
                ApolloSubredditIndexRestoreScrollAnchor(strongTable, anchor);
            }];
            ApolloLog(@"[SubredditIndex] confirmed native favorite refresh subreddit=%@",
                      subredditName ?: @"(unknown)");
        });
        return;
    }
    __weak UITableView *weakTable = tableView;
    __weak UIControl *weakControl = nativeControl;
    NSString *name = [subredditName copy];
    BOOL tappedFavoritesRow = ApolloSubredditIndexCellIsInFavoritesSection(cell, tableView);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UITableView *strongTable = weakTable;
        if (!strongTable) return;

        UIControl *strongControl = weakControl;
        if (strongControl && strongControl.superview) {
            ApolloSubredditIndexClearStarChrome(strongControl);
        }
        ApolloSubredditIndexRefreshFavorites(strongTable, name, [NSString stringWithFormat:@"star-delay-%.2f", delay], tappedFavoritesRow);
    });
}

static void ApolloSubredditIndexInstallStarProxyForCell(UITableViewCell *cell, UITableView *tableView) {
    if (!cell || !tableView) return;

    if (tableView.editing || cell.editing) {
        // In edit mode Apollo's reorder grip lives in the same right-side area.
        // Let the native reorder gesture win instead of covering it with our
        // larger transparent star hit target.
        ApolloSubredditIndexRemoveStarProxyFromCell(cell);
        return;
    }

    UIControl *nativeControl = ApolloSubredditIndexFindStarControlInView(cell, cell);
    ApolloSubredditStarHitProxy *proxy = objc_getAssociatedObject(cell, &kApolloSubredditStarProxyKey);
    if (!nativeControl) {
        ApolloSubredditIndexRemoveStarProxyFromCell(cell);
        return;
    }

    if (!proxy) {
        proxy = [[ApolloSubredditStarHitProxy alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(cell, &kApolloSubredditStarProxyKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [cell addSubview:proxy];
    }

    proxy.tableView = tableView;
    proxy.cell = cell;
    proxy.nativeControl = nativeControl;
    proxy.frame = ApolloSubredditIndexProxyFrameForCell(cell, nativeControl);
    ApolloSubredditIndexClearStarChrome(nativeControl);
    [cell bringSubviewToFront:proxy];

    if (![objc_getAssociatedObject(cell, &kApolloSubredditStarProxyLoggedKey) boolValue]) {
        objc_setAssociatedObject(cell, &kApolloSubredditStarProxyLoggedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        os_log_debug(ApolloFixLog(), "[ApolloFix] [SubredditIndex] star-proxy-installed subreddit=%{public}@ frame=%{public}@ native=%{public}@",
                       ApolloSubredditIndexCellTitle(cell) ?: @"(unknown)",
                       NSStringFromCGRect(proxy.frame),
                       NSStringFromClass([nativeControl class]));
    }
}

static void ApolloSubredditIndexInstallOrUpdate(UITableView *tableView) {
    if (!ApolloSubredditEnhancementsEnabled()) return;
    if (!ApolloSubredditIndexShouldInspectTable(tableView) || !tableView.window) return;

    NSArray<NSString *> *titles = ApolloSubredditIndexTitlesForTable(tableView);
    if (!ApolloSubredditIndexLooksLikeSubredditsTable(tableView, titles)) return;

    objc_setAssociatedObject(tableView, &kApolloSubredditIndexTableKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // Register the table the moment the suite first touches it. The
    // cellForRow hook registers too, but only once a cell is produced — and
    // Apollo reloads the list model at launch while the list sits under the
    // restored feed, so reloadData reached here (hiding the native index)
    // before any cell existed. A table hidden that way never entered the
    // known set, and the master-off revert never reached it: the letters
    // stayed painted clear until the app was relaunched.
    if (!sApolloSubredditKnownTables) sApolloSubredditKnownTables = [NSHashTable weakObjectsHashTable];
    [sApolloSubredditKnownTables addObject:tableView];
    ApolloSubredditIndexApplySeparatorInsets(tableView);
    // NB: deliberately do NOT colour the table's scroll-view background here. On iOS 26 any opaque
    // UIScrollView background flips the nav bar to its glass / content-reflecting appearance, which
    // mirrors the selected Home row across the whole header (#450). The gaps that transparent modern
    // section headers would leave are instead filled by each header's own opaque backgroundColor in
    // ApolloSubredditIndexStyleHeaderView, so the scroll view stays transparent.
    ApolloSubredditIndexHideNativeIndex(tableView);

    UIView *container = tableView.superview ?: tableView;
    ApolloSubredditIndexOverlayView *overlay = objc_getAssociatedObject(tableView, &kApolloSubredditIndexOverlayKey);
    if (!overlay) {
        overlay = [[ApolloSubredditIndexOverlayView alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(tableView, &kApolloSubredditIndexOverlayKey, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [container addSubview:overlay];
    } else if (overlay.superview != container) {
        [overlay removeFromSuperview];
        [container addSubview:overlay];
    }

    CGRect tableFrame = [container convertRect:tableView.bounds fromView:tableView];
    UIViewController *owner = ApolloSubredditIndexOwningViewController(tableView);
    // A reparented table can still have its pre-split width during this pass.
    // The overlay belongs to the visible list column, never the full window.
    if (owner.isViewLoaded && owner.view != tableView) {
        UIView *column = ApolloDuoSplitIsSidebarController(owner) ? owner.navigationController.view : owner.view;
        CGRect viewport = [container convertRect:column.bounds fromView:column];
        CGRect visible = CGRectIntersection(tableFrame, viewport);
        if (!CGRectIsNull(visible) && !CGRectIsEmpty(visible)) tableFrame = visible;
    }
    CGFloat width = ApolloSubredditIndexTouchWidth;
    CGFloat rightPadding = 1.0;
    // Keep A–Z on the list's trailing edge. When a vertical tab bar shares
    // that edge, place the touch strip immediately to the left of its glass.
    CGFloat trailingEdge = CGRectGetMaxX(tableFrame) - rightPadding;
    UITabBarController *tabs = (UITabBarController *)ApolloMainTabBarController();
    UITabBar *bar = [tabs isKindOfClass:[UITabBarController class]] ? tabs.tabBar : nil;
    if (bar && !bar.hidden && bar.window) {
        CGRect railFrame = [container convertRect:bar.bounds fromView:bar];
        if (CGRectGetWidth(railFrame) < 100.0 && CGRectGetHeight(railFrame) > 200.0
            && CGRectGetMidX(railFrame) > CGRectGetMidX(tableFrame)
            && CGRectGetMinX(railFrame) > CGRectGetMinX(tableFrame)) {
            trailingEdge = MIN(trailingEdge,
                               CGRectGetMinX(railFrame) - ApolloSubredditIndexTrailingRailGap);
        }
    }

    // adjustedContentInset changes by a few points while UIKit transitions the
    // navigation bar between its scroll-edge and compact appearances. Anchoring
    // the overlay to it makes A-Z visibly bob during a normal scroll. The bar
    // frame and window safe area describe the same fixed visible band without
    // inheriting that transient content-inset animation.
    CGFloat visibleTop = CGRectGetMinY(tableFrame) + 4.0;
    CGFloat visibleBottom = CGRectGetMaxY(tableFrame) - 4.0;
    UINavigationBar *navigationBar = owner.navigationController.navigationBar;
    if (navigationBar && !navigationBar.hidden && navigationBar.window) {
        CGRect barFrame = [container convertRect:navigationBar.bounds fromView:navigationBar];
        visibleTop = MAX(visibleTop, CGRectGetMaxY(barFrame) + 4.0);
    } else {
        visibleTop = MAX(visibleTop,
                         CGRectGetMinY(tableFrame) + tableView.adjustedContentInset.top + 4.0);
    }
    UIWindow *window = tableView.window;
    if (window) {
        CGRect safeFrame = UIEdgeInsetsInsetRect(window.bounds, window.safeAreaInsets);
        CGRect safeInContainer = [container convertRect:safeFrame fromView:window];
        visibleBottom = MIN(visibleBottom, CGRectGetMaxY(safeInContainer) - 4.0);
    }
    if (CGRectGetWidth(tableFrame) < width || visibleBottom <= visibleTop) return;
    CGFloat visibleHeight = MAX(visibleBottom - visibleTop, 44.0);
    CGFloat desiredHeight = MIN(MAX(titles.count * ApolloSubredditIndexSlotHeight + 8.0, 240.0), visibleHeight);
    CGFloat originY = visibleTop + ((visibleHeight - desiredHeight) / 2.0);
    CGRect overlayFrame = CGRectMake(trailingEdge - width,
                                     originY,
                                     width,
                                     desiredHeight);
    if (!CGRectEqualToRect(overlay.frame, overlayFrame)) {
        overlay.frame = overlayFrame;
    }
    [container bringSubviewToFront:overlay];
    if (overlay.tableView != tableView || ![overlay.titles isEqualToArray:titles] || overlay.labels.count != titles.count) {
        [overlay updateWithTableView:tableView titles:titles];
    } else {
        [overlay apollo_applyThemeTintToLabels];
    }

    // Feed Shortcut layout changes replace and resize the rows above these
    // headers. Refresh the decorative subviews after the index has its final
    // frame so a reused header cannot retain the previous full-width line.
    [overlay layoutIfNeeded];
    for (UIView *header in ApolloSubredditIndexHeadersForTable(tableView)) {
        ApolloSubredditIndexStyleHeaderView(header, tableView);
    }

    if (![objc_getAssociatedObject(tableView, &kApolloSubredditIndexLoggedKey) boolValue]) {
        objc_setAssociatedObject(tableView, &kApolloSubredditIndexLoggedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        os_log_debug(ApolloFixLog(), "[ApolloFix] [SubredditIndex] installed titles=%lu table=%{public}@ vc=%{public}@",
                       (unsigned long)titles.count,
                       tableView,
                       NSStringFromClass([ApolloSubredditIndexOwningViewController(tableView) class]));
    }
}

// Master off: the native section index is the one on screen, and Apollo never
// colors it — the captured native sectionIndexColor is nil, so UIKit falls back
// to the table's tintColor, which is Apollo's stock blue regardless of the
// active theme (custom themes included). Tint it with the same theme accent the
// enhancement overlay uses so the letters follow the theme in both modes.
// Cheap enough for layoutSubviews: a hash lookup plus an isEqual guard, so the
// color is written once per theme/appearance change, not per frame.
static void ApolloSubredditIndexApplyNativeIndexAccent(UITableView *tableView) {
    if (ApolloSubredditEnhancementsEnabled() || !tableView) return;
    if (![sApolloSubredditKnownTables containsObject:tableView]) return;
    ApolloSubredditIndexSetNativeIndexReplaced(tableView, NO);
    UIColor *accent = ApolloSubredditIndexResolvedColor(ApolloThemeAccentColor(), tableView.traitCollection);
    if (!accent) return;
    if ([tableView.sectionIndexColor isEqual:accent]) return;
    tableView.sectionIndexColor = accent;
    os_log_debug(ApolloFixLog(), "[ApolloFix] [SubredditIndex] native index tinted with theme accent table=%p", tableView);
}

static BOOL ApolloSubredditIndexEnsureSubredditTable(UITableView *tableView) {
    if (!ApolloSubredditEnhancementsEnabled()) return NO;
    if (!tableView) return NO;
    if ([objc_getAssociatedObject(tableView, &kApolloSubredditIndexTableKey) boolValue]) return YES;
    if (!ApolloSubredditIndexShouldInspectTable(tableView)) return NO;

    NSArray<NSString *> *titles = ApolloSubredditIndexTitlesForTable(tableView);
    if (!ApolloSubredditIndexLooksLikeSubredditsTable(tableView, titles)) return NO;

    objc_setAssociatedObject(tableView, &kApolloSubredditIndexTableKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

// Identifies the subreddit list purely by structure (owning title + a large A–Z section index),
// independent of ApolloSubredditEnhancementsEnabled() / sModernSubredditDividers. This lets the tap/selection
// highlight (#452) run in every mode — including "classic" (enhancements off) — while the rest of the
// enhancement styling stays gated on kApolloSubredditIndexTableKey. Deliberately does NOT set that
// enhancement key; it only caches its own kApolloSubredditSelectionTableKey.
static BOOL ApolloSubredditIndexEnsureSelectionTable(UITableView *tableView) {
    if (!tableView) return NO;
    if ([objc_getAssociatedObject(tableView, &kApolloSubredditSelectionTableKey) boolValue]) return YES;
    // If the enhancement suite already recognised this table, inherit that verdict.
    if ([objc_getAssociatedObject(tableView, &kApolloSubredditIndexTableKey) boolValue]) {
        objc_setAssociatedObject(tableView, &kApolloSubredditSelectionTableKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return YES;
    }
    if (!ApolloSubredditIndexShouldInspectTable(tableView)) return NO;
    NSArray<NSString *> *titles = ApolloSubredditIndexTitlesForTable(tableView);
    if (!ApolloSubredditIndexLooksLikeSubredditsTable(tableView, titles)) return NO;
    objc_setAssociatedObject(tableView, &kApolloSubredditSelectionTableKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

// Cheap O(1) gate for the app-wide -[UITableViewCell setHighlighted:]/setSelected: hooks: only act on
// tables we've ALREADY recognised as the subreddit list. The recognition (and the one-time structural
// detection it needs) happens in the scoped willDisplayCell / layoutSubviews passes, which always run
// before a row can be tapped — so by press time a subreddit table already carries one of these keys.
// This keeps every cell tap elsewhere in the app from triggering a responder-chain walk + title compare.
static BOOL ApolloSubredditIndexTableAlreadyRecognised(UITableView *tableView) {
    if (!tableView) return NO;
    return [objc_getAssociatedObject(tableView, &kApolloSubredditSelectionTableKey) boolValue] ||
           [objc_getAssociatedObject(tableView, &kApolloSubredditIndexTableKey) boolValue];
}

static UIView *ApolloSubredditIndexModernSelectionBackground(UITableView *tableView, UITableViewCell *cell) {
    // Deliberately TRANSPARENT: its only job is to suppress UIKit's default
    // grey selection chrome so the in-contentView press overlay is the single
    // source of highlight tint. It used to carry its own accent fill (0.10),
    // but that layer is masked by the opaque cell background on regular rows
    // and only ever showed on the Home/Popular/All meta rows (which have no
    // opaque backdrop) — stacking with the 0.16 press overlay and making those
    // rows visibly brighter than the rest of the list (issue #714).
    UIView *view = [[UIView alloc] initWithFrame:CGRectZero];
    view.userInteractionEnabled = NO;
    view.opaque = NO;
    view.backgroundColor = UIColor.clearColor;
    view.layer.borderWidth = 0.0;
    view.layer.shadowOpacity = 0.0;
    view.layer.sublayers = nil;
    return view;
}

static void ApolloSubredditIndexRemoveModernPressOverlay(UITableViewCell *cell) {
    UIView *overlay = objc_getAssociatedObject(cell, &kApolloSubredditModernPressOverlayKey);
    [overlay removeFromSuperview];
    objc_setAssociatedObject(cell, &kApolloSubredditModernPressOverlayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static UIView *ApolloSubredditIndexModernPressOverlay(UITableView *tableView, UITableViewCell *cell) {
    UIView *container = cell.contentView ?: (UIView *)cell;
    UIView *overlay = objc_getAssociatedObject(cell, &kApolloSubredditModernPressOverlayKey);
    BOOL glass = NO;
    if (@available(iOS 26.0, *)) glass = ApolloDuoSplitIsGlassSubredditOverlayView(cell);
    if (!overlay || overlay.superview != container || glass != [overlay isKindOfClass:UIVisualEffectView.class]) {
        [overlay removeFromSuperview];
        overlay = glass ? [[UIVisualEffectView alloc] initWithEffect:nil] : [[UIView alloc] initWithFrame:container.bounds];
        if (@available(iOS 26.0, *)) {
            if (glass) overlay.cornerConfiguration = [UICornerConfiguration capsuleConfigurationWithMaximumRadius:12];
        }
        overlay.userInteractionEnabled = NO;
        overlay.opaque = NO;
        overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        overlay.alpha = 0.0;
        overlay.layer.borderWidth = 0.0;
        overlay.layer.shadowOpacity = 0.0;
        objc_setAssociatedObject(cell, &kApolloSubredditModernPressOverlayKey, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [container insertSubview:overlay atIndex:0];
    }

    if (glass) {
        // The drawer already provides the background material. Only the
        // pressed row adds native glass; idle rows remain fully transparent.
        overlay.frame = CGRectInset(container.bounds, 4, 3);
        overlay.alpha = 1;
        overlay.backgroundColor = UIColor.clearColor;
        [container sendSubviewToBack:overlay];
        return overlay;
    }

    // Share the independent row-highlight color with the theme editor and
    // native custom-theme rows. Stock colors must not depend on the accent
    // or UIKit's systemGray4, which differs from Apollo's original feedback.
    UIColor *overlayColor = ApolloThemeRowHighlightColor();
    // Resolve against the cell before writing CGColor (window appearance can
    // differ from the ambient trait collection).
    overlayColor = [overlayColor resolvedColorWithTraitCollection:container.traitCollection];
    overlay.frame = container.bounds;
    overlay.backgroundColor = overlayColor;
    overlay.layer.backgroundColor = overlayColor.CGColor;
    overlay.layer.borderWidth = 0.0;
    [container sendSubviewToBack:overlay];
    return overlay;
}

static void ApolloSubredditIndexSetModernPressOverlayVisible(UITableViewCell *cell, UITableView *tableView, BOOL visible, BOOL animated) {
    if (!cell) return;
    if (!tableView || !ApolloSubredditIndexEnsureSelectionTable(tableView)) {
        ApolloSubredditIndexRemoveModernPressOverlay(cell);
        return;
    }

    // Apollo keeps the current destination selected in its sidebar. The
    // overlay is a transient drawer: only a held press should light the glass.
    if (ApolloDuoSplitIsSubredditOverlayView(cell)) visible = cell.highlighted;
    UIView *overlay = ApolloSubredditIndexModernPressOverlay(tableView, cell);
    void (^changes)(void) = nil;
    if (@available(iOS 26.0, *)) {
        if ([overlay isKindOfClass:UIVisualEffectView.class]) {
            UIVisualEffectView *glassView = (id)overlay;
            if ((glassView.effect != nil) == visible) return;
            UIGlassEffect *effect = visible ? [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular] : nil;
            effect.interactive = YES;
            changes = ^{ glassView.effect = effect; };
        }
    }
    if (!changes) changes = ^{ overlay.alpha = visible ? 1.0 : 0.0; };
    if (animated) {
        [UIView animateWithDuration:(visible ? 0.06 : 0.16)
                              delay:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:changes
                         completion:nil];
    } else {
        changes();
    }
}

static void ApolloSubredditIndexRestoreCellSelectionChrome(UITableViewCell *cell) {
    ApolloSubredditIndexRemoveModernPressOverlay(cell);
    if (![objc_getAssociatedObject(cell, &kApolloSubredditModernSelectionChromeAppliedKey) boolValue]) return;

    NSNumber *originalStyle = objc_getAssociatedObject(cell, &kApolloSubredditOriginalSelectionStyleKey);
    UIView *originalSelectedBackground = objc_getAssociatedObject(cell, &kApolloSubredditOriginalSelectedBackgroundKey);
    UIView *originalMultipleSelectedBackground = objc_getAssociatedObject(cell, &kApolloSubredditOriginalMultipleSelectedBackgroundKey);
    if ([originalStyle respondsToSelector:@selector(integerValue)]) {
        cell.selectionStyle = (UITableViewCellSelectionStyle)originalStyle.integerValue;
    }
    cell.selectedBackgroundView = originalSelectedBackground;
    cell.multipleSelectionBackgroundView = originalMultipleSelectedBackground;

    objc_setAssociatedObject(cell, &kApolloSubredditOriginalSelectionStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kApolloSubredditOriginalSelectedBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kApolloSubredditOriginalMultipleSelectedBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kApolloSubredditModernSelectionChromeAppliedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ApolloSubredditIndexApplyCellSelectionChrome(UITableViewCell *cell, UITableView *tableView) {
    if (!cell || !tableView || !ApolloSubredditIndexEnsureSelectionTable(tableView)) return;

    // Separator style belongs to the enhancement/divider suite — only touch it when that suite owns
    // this table. In classic mode we leave Apollo's native separators untouched.
    if (ApolloSubredditIndexEnsureSubredditTable(tableView)) {
        ApolloSubredditIndexCaptureTableNativeState(tableView);
        UITableViewCellSeparatorStyle separatorStyle = sModernSubredditDividers ? UITableViewCellSeparatorStyleNone : UITableViewCellSeparatorStyleSingleLine;
        if (tableView.separatorStyle != separatorStyle) {
            tableView.separatorStyle = separatorStyle;
        }
    }

    // Tap/selection highlight (#452). Apollo's native subreddit rows don't paint a visible selected
    // background under Liquid Glass — their opaque cell background covers it — so we install our own
    // selected background plus an in-contentView press overlay. This is a bug fix, so it runs in every
    // mode, not just when Modern Subreddit Dividers is on. The enhancement toggles only govern the
    // surrounding styling (separators, headers, custom index), handled elsewhere.
    BOOL appliedModernChrome = [objc_getAssociatedObject(cell, &kApolloSubredditModernSelectionChromeAppliedKey) boolValue];
    if (!appliedModernChrome) {
        objc_setAssociatedObject(cell, &kApolloSubredditOriginalSelectionStyleKey, @(cell.selectionStyle), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(cell, &kApolloSubredditOriginalSelectedBackgroundKey, cell.selectedBackgroundView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(cell, &kApolloSubredditOriginalMultipleSelectedBackgroundKey, cell.multipleSelectionBackgroundView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(cell, &kApolloSubredditModernSelectionChromeAppliedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.selectedBackgroundView = ApolloSubredditIndexModernSelectionBackground(tableView, cell);
    cell.multipleSelectionBackgroundView = ApolloSubredditIndexModernSelectionBackground(tableView, cell);
    cell.backgroundView.layer.borderWidth = 0.0;
    cell.selectedBackgroundView.layer.borderWidth = 0.0;
    cell.multipleSelectionBackgroundView.layer.borderWidth = 0.0;
    ApolloSubredditIndexSetModernPressOverlayVisible(cell, tableView, cell.highlighted || cell.selected, NO);
}

static void ApolloSubredditIndexApplyModernPressedCellSelectionChrome(UITableViewCell *cell) {
    if (!cell) return;
    UITableView *tableView = ApolloSubredditIndexTableForCell(cell);
    if (!ApolloSubredditIndexEnsureSelectionTable(tableView)) return;

    ApolloSubredditIndexApplyCellSelectionChrome(cell, tableView);
    ApolloSubredditIndexSetModernPressOverlayVisible(cell, tableView, cell.highlighted || cell.selected, NO);
}

static BOOL ApolloSubredditIndexViewLooksLikeMultiredditChildLine(UIView *view) {
    if (!view || view.hidden || view.alpha < 0.05) return NO;
    if ([view isKindOfClass:[UILabel class]] || [view isKindOfClass:[UIImageView class]] || [view isKindOfClass:[UIControl class]]) {
        return NO;
    }

    CGRect frame = view.bounds;
    if (frame.size.width <= 0.0 || frame.size.height <= 0.0) return NO;
    if (CGRectGetWidth(frame) > 4.0 || CGRectGetHeight(frame) < 20.0) return NO;
    return YES;
}

static BOOL ApolloSubredditIndexViewIsMultiredditChildLine(UIView *candidate, UIView *contentView) {
    if (!ApolloSubredditIndexViewLooksLikeMultiredditChildLine(candidate)) return NO;

    CGRect frameInContent = [contentView convertRect:candidate.bounds fromView:candidate];
    if (CGRectGetMinX(frameInContent) > 36.0) return NO;
    return YES;
}

static UIView *ApolloSubredditIndexMultiredditChildLineView(UITableViewCell *cell) {
    if (!cell) return nil;

    UIView *contentView = cell.contentView;
    if (!contentView) return nil;

    UIView *bestLine = nil;
    CGFloat bestHeight = 0.0;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:contentView];
    while (stack.count > 0) {
        UIView *candidate = stack.lastObject;
        [stack removeLastObject];

        if (ApolloSubredditIndexViewIsMultiredditChildLine(candidate, contentView)) {
            CGFloat height = CGRectGetHeight([contentView convertRect:candidate.bounds fromView:candidate]);
            if (height > bestHeight) {
                bestLine = candidate;
                bestHeight = height;
            }
        }

        for (UIView *subview in candidate.subviews) {
            [stack addObject:subview];
        }
    }

    return bestLine;
}

static BOOL ApolloSubredditIndexCellIsMultiredditChild(UITableView *tableView, UITableViewCell *cell, NSIndexPath *indexPath) {
    if (!sModernSubredditDividers || !tableView || !cell || !indexPath) return NO;
    Class subItemClass = ApolloClassSubItemTableViewCell;
    if (!subItemClass || ![cell isMemberOfClass:subItemClass]) return NO;
    // Apollo inserts these cells when a multireddit expands. Their class and
    // leading guide line identify them even before a section header displays
    // or when the user reorders the multireddit section.
    return ApolloSubredditIndexMultiredditChildLineView(cell) != nil;
}

static void ApolloSubredditIndexClearMultiredditChildBackgroundInView(UIView *view, UIView *lineView, UILabel *labelToKeep) {
    if (!view) return;
    if (view == lineView) return;
    if ([view isKindOfClass:[UIImageView class]]) return;
    if ([view isKindOfClass:[UILabel class]] && view != labelToKeep) return;

    view.backgroundColor = [UIColor clearColor];
    view.layer.backgroundColor = UIColor.clearColor.CGColor;
    view.opaque = NO;

    for (UIView *subview in view.subviews) {
        if (subview == lineView) continue;
        ApolloSubredditIndexClearMultiredditChildBackgroundInView(subview, lineView, labelToKeep);
    }
}

static void ApolloSubredditIndexApplyMultiredditChildStyle(UITableView *tableView, UITableViewCell *cell, NSIndexPath *indexPath) {
    if (!ApolloSubredditIndexCellIsMultiredditChild(tableView, cell, indexPath)) return;

    UIView *lineView = ApolloSubredditIndexMultiredditChildLineView(cell);
    if (!lineView) return;

    NSMutableDictionary *nativeState = ApolloSubredditIndexCaptureCellNativeState(cell);
    if (nativeState && !nativeState[@"multiredditLineColor"]) {
        nativeState[@"multiredditLineColor"] = lineView.backgroundColor ?: (id)[NSNull null];
    }

    cell.backgroundColor = [UIColor clearColor];
    cell.contentView.backgroundColor = [UIColor clearColor];
    cell.opaque = NO;
    if (cell.backgroundView) {
        cell.backgroundView.backgroundColor = [UIColor clearColor];
        cell.backgroundView.opaque = NO;
    }

    ApolloSubredditIndexClearMultiredditChildBackgroundInView(cell.contentView, lineView, nil);

    UIColor *accentColor = ApolloSubredditIndexThemeAccentColor(tableView, cell);
    UIColor *resolvedAccent = ApolloSubredditIndexResolvedColor(accentColor, cell.traitCollection);
    UIColor *lineColor = [resolvedAccent colorWithAlphaComponent:0.82];
    lineView.backgroundColor = lineColor;
    lineView.layer.backgroundColor = lineColor.CGColor;
    lineView.opaque = YES;

    objc_setAssociatedObject(cell, &kApolloSubredditMultiredditChildStyledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ApolloSubredditIndexApplyMultiredditChildStyleIfNeeded(UITableView *tableView, UITableViewCell *cell, NSIndexPath *indexPath) {
    if (!tableView || !cell) return;
    if (!indexPath) indexPath = [tableView indexPathForCell:cell];
    if (!indexPath) return;
    ApolloSubredditIndexApplyMultiredditChildStyle(tableView, cell, indexPath);
}

static void ApolloSubredditIndexPrepareCellForDisplay(UITableView *tableView, UITableViewCell *cell, NSIndexPath *indexPath) {
    if (!cell || !ApolloSubredditIndexEnsureSubredditTable(tableView)) return;

    ApolloSubredditIndexApplySeparatorInsets(tableView);
    ApolloSubredditIndexApplyCellMarginsOnce(cell);
    Class redditListCellClass = ApolloClassRedditListTableViewCell;
    BOOL isMultiredditChild = ApolloSubredditIndexCellIsMultiredditChild(tableView, cell, indexPath);
    if (redditListCellClass && [cell isMemberOfClass:redditListCellClass]) {
        ApolloSubredditIndexApplyRedditListCellPolishOnce(cell, isMultiredditChild);
    }
    ApolloSubredditIndexApplyCellSelectionChrome(cell, tableView);
    ApolloSubredditIndexApplyMultiredditChildStyleIfNeeded(tableView, cell, indexPath);
}

static void ApolloSubredditIndexUnhideVisualEffectViews(UIView *view) {
    if (!view) return;
    if ([view isKindOfClass:[UIVisualEffectView class]]) view.hidden = NO;
    for (UIView *subview in view.subviews) {
        ApolloSubredditIndexUnhideVisualEffectViews(subview);
    }
}

// Undo everything the modern header styling did to this instance: injected gradient
// separator, hidden effect views, background fills and label chrome (from the state
// captured before the first styling pass). Apollo re-sets the title text and layout
// on the next configure/layout pass. No-op unless we actually styled this header.
static void ApolloSubredditIndexRestoreHeaderNativeChrome(UIView *header) {
    if (!header) return;
    if (![objc_getAssociatedObject(header, &kApolloSubredditHeaderStyledKey) boolValue]) return;
    objc_setAssociatedObject(header, &kApolloSubredditHeaderStyledKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(header, &kApolloSubredditHeaderPinnedStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIView *separator = objc_getAssociatedObject(header, &kApolloSubredditHeaderSeparatorKey);
    [separator removeFromSuperview];
    objc_setAssociatedObject(header, &kApolloSubredditHeaderSeparatorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    ApolloSubredditIndexUnhideVisualEffectViews(header);

    NSDictionary *state = objc_getAssociatedObject(header, &kApolloSubredditHeaderNativeStateKey);
    if (state) {
        id headerBg = state[@"headerBackgroundColor"];
        header.backgroundColor = ApolloSubredditIndexRestoredSurfaceColor(headerBg, YES);
        header.opaque = [state[@"headerOpaque"] boolValue];

        UILabel *label = ApolloSubredditIndexHeaderLabelInView(header);
        if (label) {
            UIFont *font = [state[@"labelFont"] isKindOfClass:[UIFont class]] ? state[@"labelFont"] : nil;
            if (font) label.font = font;
            UIColor *textColor = [state[@"labelTextColor"] isKindOfClass:[UIColor class]] ? state[@"labelTextColor"] : nil;
            if (textColor) label.textColor = ApolloThemeSubredditListSecondaryTextColor() ?: textColor;
            NSNumber *alpha = state[@"labelAlpha"];
            if (alpha) label.alpha = alpha.doubleValue;
        }

        Class headerFooterClass = ApolloSubredditIndexTableHeaderFooterViewClass();
        if (headerFooterClass && [header isKindOfClass:headerFooterClass]) {
            UITableViewHeaderFooterView *headerFooter = (UITableViewHeaderFooterView *)header;
            if ([state[@"hadBackgroundView"] boolValue]) {
                id backgroundViewColor = state[@"backgroundViewColor"];
                headerFooter.backgroundView.backgroundColor = ApolloSubredditIndexRestoredSurfaceColor(backgroundViewColor, YES);
            } else {
                // ClearHeaderChrome installed this stand-in; the native header had none.
                headerFooter.backgroundView = nil;
            }
            id contentBg = state[@"contentBackgroundColor"];
            headerFooter.contentView.backgroundColor = ApolloSubredditIndexRestoredSurfaceColor(contentBg, YES);
            headerFooter.contentView.opaque = [state[@"contentOpaque"] boolValue];
        }
    }

    [header setNeedsLayout];
    ApolloDuoSplitPrepareOverlaySurface(header);
    [header setNeedsDisplay];
}

// A plain-style section header is "pinned" (floating over rows under the nav bar) whenever the
// table has lifted it above its resting slot — the top of its own section's rect. While pinned,
// the modern header must stay transparent so only the title + accent line float over the rows
// scrolling beneath; the opaque surface fill (see below) is only for headers at rest.
static BOOL ApolloSubredditIndexHeaderIsPinned(UIView *header, UITableView *tableView) {
    if (!header || !tableView) return NO;
    NSNumber *sectionNumber = objc_getAssociatedObject(header, &kApolloSubredditHeaderSectionKey);
    if (!sectionNumber) return NO;
    NSInteger section = sectionNumber.integerValue;
    if (section < 0 || section >= tableView.numberOfSections) return NO;
    CGFloat restingY = CGRectGetMinY([tableView rectForSection:section]);
    return CGRectGetMinY(header.frame) - restingY > 0.5;
}

// A Feed Shortcuts reload can replace the RedditList table while UIKit is still
// presenting the previous table's section headers. During that handoff the new
// table has not received its overlay association yet, although the visible A-Z
// overlay is already installed beside it in the shared container. Find that
// sibling so header lines always use the visible index as their boundary.
static ApolloSubredditIndexOverlayView *ApolloSubredditIndexVisibleOverlayForTable(UITableView *tableView) {
    ApolloSubredditIndexOverlayView *overlay =
        objc_getAssociatedObject(tableView, &kApolloSubredditIndexOverlayKey);
    if (overlay.window && !overlay.hidden) return overlay;

    UIView *container = tableView.superview;
    for (UIView *sibling in container.subviews) {
        if ([sibling isKindOfClass:ApolloSubredditIndexOverlayView.class]
            && sibling.window
            && !sibling.hidden) {
            return (ApolloSubredditIndexOverlayView *)sibling;
        }
    }
    return overlay;
}

// Resting modern headers get an opaque surface colour matching the rows: it fills the gap a
// transparent header would leave over a mismatched table background (#450), and at rest it is
// visually indistinguishable from a transparent header. Pinned headers must NOT keep it — an
// opaque band floating over the rows reads as a solid stripe (the pinned-FAVORITES regression).
static void ApolloSubredditIndexApplyHeaderSurfaceForPinnedState(UIView *header, UITableView *tableView, BOOL pinned) {
    objc_setAssociatedObject(header, &kApolloSubredditHeaderPinnedStateKey, @(pinned), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (pinned) {
        header.backgroundColor = [UIColor clearColor];
        return;
    }
    // Use a dynamic theme color; cached row colors can belong to the previous appearance.
    UIColor *surfaceColor = ApolloThemeSubredditListBackgroundColor()
        ?: ApolloSubredditIndexThemeListBackgroundColor(tableView, header);
    header.backgroundColor = ApolloDuoSplitIsGlassSubredditOverlayView(tableView) ? UIColor.clearColor
        : (ApolloSubredditIndexColorIsVisible(surfaceColor) ? surfaceColor : tableView.backgroundColor);
}

static void ApolloSubredditIndexStyleHeaderView(UIView *header, UITableView *tableView) {
    if (!ApolloSubredditEnhancementsEnabled()) {
        // Master off: instead of leaving stale modern chrome on a reused header,
        // put the instance back to its native look (no-op unless we styled it).
        ApolloSubredditIndexRestoreHeaderNativeChrome(header);
        return;
    }
    if (!header || !tableView) return;
    if (![objc_getAssociatedObject(tableView, &kApolloSubredditIndexTableKey) boolValue]) {
        if (!ApolloSubredditIndexShouldInspectTable(tableView)) return;
        NSArray<NSString *> *titles = ApolloSubredditIndexTitlesForTable(tableView);
        if (!ApolloSubredditIndexLooksLikeSubredditsTable(tableView, titles)) return;
        objc_setAssociatedObject(tableView, &kApolloSubredditIndexTableKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    UILabel *label = ApolloSubredditIndexHeaderLabelInView(header);
    if (!label) return;

    NSString *text = [[label.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] uppercaseString];
    if (!ApolloSubredditIndexStringLooksLikeHeaderTitle(text)) return;

    if (!sModernSubredditDividers) {
        // Dividers off means native headers; also strips stale modern chrome from a
        // header that was styled while dividers were on.
        ApolloSubredditIndexRestoreHeaderNativeChrome(header);
        ApolloDuoSplitPrepareOverlaySurface(header);
        return;
    }

    // Capture the native chrome once before the first styling pass, so the master
    // (or dividers) toggle can put this instance back without a relaunch.
    if (!objc_getAssociatedObject(header, &kApolloSubredditHeaderNativeStateKey)) {
        NSMutableDictionary *nativeState = [NSMutableDictionary dictionary];
        nativeState[@"headerBackgroundColor"] = header.backgroundColor ?: (id)[NSNull null];
        nativeState[@"headerOpaque"] = @(header.opaque);
        nativeState[@"labelFont"] = label.font ?: (id)[NSNull null];
        nativeState[@"labelTextColor"] = label.textColor ?: (id)[NSNull null];
        nativeState[@"labelAlpha"] = @(label.alpha);
        Class headerFooterClass = ApolloSubredditIndexTableHeaderFooterViewClass();
        if (headerFooterClass && [header isKindOfClass:headerFooterClass]) {
            UITableViewHeaderFooterView *headerFooter = (UITableViewHeaderFooterView *)header;
            nativeState[@"hadBackgroundView"] = @(headerFooter.backgroundView != nil);
            nativeState[@"backgroundViewColor"] = headerFooter.backgroundView.backgroundColor ?: (id)[NSNull null];
            nativeState[@"contentBackgroundColor"] = headerFooter.contentView.backgroundColor ?: (id)[NSNull null];
            nativeState[@"contentOpaque"] = @(headerFooter.contentView.opaque);
        }
        objc_setAssociatedObject(header, &kApolloSubredditHeaderNativeStateKey, nativeState, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ApolloSubredditIndexTrackHeader(header, tableView);
    objc_setAssociatedObject(header, &kApolloSubredditHeaderStyledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIView *separator = objc_getAssociatedObject(header, &kApolloSubredditHeaderSeparatorKey);

    ApolloSubredditIndexClearHeaderChrome(header, label);

    label.text = text;
    label.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
    label.textColor = ApolloSubredditIndexThemeAccentColor(tableView, header);
    label.alpha = 0.9;
    label.backgroundColor = [UIColor clearColor];
    label.layer.backgroundColor = UIColor.clearColor.CGColor;
    // Headers span the table's full width, which beside the iPad Layout's
    // floating sidebar includes the 280pt the sidebar covers.
    CGFloat headerX = 18.0 + header.safeAreaInsets.left;
    label.frame = CGRectMake(headerX, 0.0, MAX(CGRectGetWidth(header.bounds) - headerX - 54.0, 0.0), CGRectGetHeight(header.bounds));

    if (!separator) {
        separator = [[UIView alloc] initWithFrame:CGRectZero];
        separator.userInteractionEnabled = NO;
        objc_setAssociatedObject(header, &kApolloSubredditHeaderSeparatorKey, separator, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [header addSubview:separator];
    }
    separator.hidden = NO;
    separator.backgroundColor = [UIColor clearColor];
    separator.layer.backgroundColor = UIColor.clearColor.CGColor;

    CGFloat lineHeight = 2.0;
    CGSize labelSize = [text sizeWithAttributes:@{ NSFontAttributeName: label.font }];
    CGFloat lineX = CGRectGetMinX(label.frame) + ceil(labelSize.width) + 12.0;
    CGFloat lineMaxX = CGRectGetWidth(header.bounds) - 8.0;
    ApolloSubredditIndexOverlayView *indexOverlay =
        ApolloSubredditIndexVisibleOverlayForTable(tableView);
    UITabBarController *tabs = (UITabBarController *)ApolloMainTabBarController();
    UITabBar *tabBar = [tabs isKindOfClass:UITabBarController.class] ? tabs.tabBar : nil;
    CGRect tabFrame = tabBar.window && header.window
        ? [header convertRect:tabBar.bounds fromView:tabBar]
        : CGRectZero;
    BOOL usesDuoTrailingRail = tabBar
        && !tabBar.hidden
        && CGRectGetWidth(tabFrame) < 100.0
        && CGRectGetMidX(tabFrame) > CGRectGetMidX(header.bounds);
    CGFloat indexMinX = CGFLOAT_MAX;
    if (header.window && indexOverlay.window) {
        // Scrubbing scales and translates the active glyphs to the left. A
        // jump to the first index entry lays out newly visible headers while
        // that transform is active, so measuring the glyph itself leaves a
        // shortened line until another scroll. Use the fixed resting slot.
        CGRect overlayFrame = [header convertRect:indexOverlay.bounds fromView:indexOverlay];
        indexMinX = CGRectGetMaxX(overlayFrame)
            - ApolloSubredditIndexGlyphRightInset
            - (ApolloSubredditIndexGlyphWidth * 0.5);
    }
    if (indexMinX != CGFLOAT_MAX) {
        lineMaxX = MIN(lineMaxX, indexMinX - 1.0);
    }

    // The live index is authoritative. In particular, a Rows shortcut layout
    // may already give this header a width excluding the rail. Subtracting a
    // cover-sized allowance from that width again shortens the gradient.
    // While the overlay is detached during reload, convert the rail boundary
    // into the header's coordinates instead of subtracting it from its width.
    if (indexMinX == CGFLOAT_MAX && usesDuoTrailingRail) {
        CGFloat glyphMinX = CGRectGetMinX(tabFrame)
            - ApolloSubredditIndexTrailingRailGap
            - ApolloSubredditIndexGlyphRightInset
            - (ApolloSubredditIndexGlyphWidth * 0.5);
        lineMaxX = MIN(lineMaxX, glyphMinX - 1.0);
    }
    CGFloat lineWidth = MAX(lineMaxX - lineX, 0.0);
    CGFloat lineY = floor(CGRectGetMidY(header.bounds) - (lineHeight / 2.0));
    separator.frame = CGRectMake(lineX, lineY, lineWidth, lineHeight);

    CAGradientLayer *gradientLayer = objc_getAssociatedObject(separator, &kApolloSubredditHeaderGradientLayerKey);
    if (!gradientLayer) {
        gradientLayer = [CAGradientLayer layer];
        gradientLayer.startPoint = CGPointMake(0.0, 0.5);
        gradientLayer.endPoint = CGPointMake(1.0, 0.5);
        objc_setAssociatedObject(separator, &kApolloSubredditHeaderGradientLayerKey, gradientLayer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [separator.layer addSublayer:gradientLayer];
    }
    UIColor *accentColor = ApolloSubredditIndexThemeAccentColor(tableView, header);
    UIColor *resolvedAccentColor = ApolloSubredditIndexResolvedColor(accentColor, header.traitCollection);
    UIColor *visibleColor = [resolvedAccentColor colorWithAlphaComponent:0.76];
    UIColor *midColor = [resolvedAccentColor colorWithAlphaComponent:0.38];
    UIColor *clearColor = [resolvedAccentColor colorWithAlphaComponent:0.0];
    gradientLayer.frame = separator.bounds;
    gradientLayer.colors = @[(__bridge id)visibleColor.CGColor, (__bridge id)midColor.CGColor, (__bridge id)clearColor.CGColor];
    gradientLayer.locations = usesDuoTrailingRail
        ? @[@0.0, @0.62, @1.0]
        : @[@0.0, @0.93, @1.0];
    // Holiday > Lights & Ornaments hangs its lights on the line.
    ApolloHolidayLightsStyleHeaderLine(separator, gradientLayer, usesDuoTrailingRail ? 0.62 : 0.93);

    [header bringSubviewToFront:separator];
    [header bringSubviewToFront:label];
    ApolloDuoSplitPrepareOverlaySurface(header);
    [header setNeedsDisplay];

    if (![objc_getAssociatedObject(tableView, &kApolloSubredditHeaderLoggedKey) boolValue]) {
        objc_setAssociatedObject(tableView, &kApolloSubredditHeaderLoggedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        os_log_debug(ApolloFixLog(), "[ApolloFix] [SubredditIndex] styled-header class=%{public}@ title=%{public}@", NSStringFromClass([header class]), text);
    }

    // Fill the gap a transparent modern header would otherwise leave by giving the header its
    // own opaque surface colour (matching the rows) — but only while it rests in its section
    // slot. This replaces the old approach of colouring the whole scroll view, which tripped the
    // iOS 26 nav-bar glass reflection (#450). The header is a subview below the first row, so it
    // never reaches the nav bar's reflected band. While pinned it goes transparent instead (the
    // setFrame: hook handles the transitions mid-scroll); see
    // ApolloSubredditIndexApplyHeaderSurfaceForPinnedState.
    ApolloSubredditIndexApplyHeaderSurfaceForPinnedState(header, tableView, ApolloSubredditIndexHeaderIsPinned(header, tableView));
}

// The table repositions a pinning/unpinning header exclusively through setFrame:, so this is
// the one reliable per-scroll entry point for the rest-vs-pinned background swap. Cheap: bails
// unless the header is one we styled, and only repaints when the pinned verdict flips.
static void ApolloSubredditIndexHeaderSetFrameHook(id self, SEL _cmd, CGRect frame) {
    if (orig_ApolloSubredditHeaderSetFrame) {
        orig_ApolloSubredditHeaderSetFrame(self, _cmd, frame);
    }

    if (!ApolloSubredditEnhancementsEnabled() || !sModernSubredditDividers) return;
    if (![self isKindOfClass:[UIView class]]) return;
    UIView *header = (UIView *)self;
    if (!objc_getAssociatedObject(header, &kApolloSubredditHeaderSectionKey)) return;

    UITableView *tableView = ApolloSubredditIndexTableForView(header);
    if (![objc_getAssociatedObject(tableView, &kApolloSubredditIndexTableKey) boolValue]) return;

    BOOL pinned = ApolloSubredditIndexHeaderIsPinned(header, tableView);
    NSNumber *lastPinned = objc_getAssociatedObject(header, &kApolloSubredditHeaderPinnedStateKey);
    if (lastPinned && lastPinned.boolValue == pinned) return;
    ApolloSubredditIndexApplyHeaderSurfaceForPinnedState(header, tableView, pinned);
}

static void ApolloSubredditIndexHeaderLayoutSubviewsHook(id self, SEL _cmd) {
    if (orig_ApolloSubredditHeaderLayoutSubviews) {
        orig_ApolloSubredditHeaderLayoutSubviews(self, _cmd);
    }

    if (![self isKindOfClass:[UIView class]]) return;
    UIView *header = (UIView *)self;
    UITableView *tableView = ApolloSubredditIndexTableForView(header);
    if (!tableView) return;

    ApolloSubredditIndexStyleHeaderView(header, tableView);
}

// --- The drawer beside the Duo's feed rail --------------------------------
// It opens beside the Duo's feed rail, which already holds the feed shortcuts
// and the favorites (ApolloDuoSplitListOmitsRailRows). Those rows and the
// Favorites header collapse there; the rest of the list is unchanged.
static char kApolloSubredditRailSectionsKey;
static char kApolloSubredditHiddenOnRailKey;
static char kApolloSubredditRailEditingKey;
// The list whose cell Apollo is building (main thread); see the row height hook.
static __unsafe_unretained UITableView *sApolloSubredditCellForRowTable;

// Edit brings the favorites back, to reorder or remove them. The list's own
// editing, which a swipe to delete doesn't set.
static BOOL ApolloSubredditIndexListIsEditing(UITableView *tableView) {
    id list = tableView.delegate;
    return [list isKindOfClass:UIViewController.class] && [(UIViewController *)list isEditing];
}

// Whether `section` is one the rail lists: Favorites, Multireddits or both,
// as Show in Sidebar picks. The sections are found by their index glyphs
// (★ favorites, ○ multireddits; ApolloSubredditIndexGlyphSection) and kept
// until the sections change in number or the list reloads (the reloadData
// hook drops them). Multireddits count only while the rail has some: it lists
// the ones the last working fetch captured, but Apollo fills this section from
// the account, so after a failed fetch (offline, a 429, or at launch before it
// lands) they stay here. A capture that changes that reloads the list (%ctor).
static BOOL ApolloSubredditIndexSectionIsOnRail(UITableView *tableView, NSInteger section) {
    id<UITableViewDataSource> dataSource = tableView.dataSource;
    NSInteger sections = [dataSource respondsToSelector:@selector(numberOfSectionsInTableView:)]
        ? [dataSource numberOfSectionsInTableView:tableView] : 1;
    NSArray<NSNumber *> *cached = objc_getAssociatedObject(tableView, &kApolloSubredditRailSectionsKey);
    if (cached.count != 4 || cached[0].integerValue != sections) {
        cached = @[@(sections), @(ApolloSubredditIndexGlyphSection(tableView, @"★")),
                   @(ApolloSubredditIndexGlyphSection(tableView, @"○")),
                   @(ApolloActiveAccountMultiredditCount() > 0)];
        objc_setAssociatedObject(tableView, &kApolloSubredditRailSectionsKey, cached, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSInteger favorites = cached[1].integerValue, multireddits = cached[2].integerValue;
    BOOL showsFavorites = sDuoFeedSidebarContent != ApolloDuoFeedSidebarContentMultireddits;
    BOOL showsMultireddits = sDuoFeedSidebarContent != ApolloDuoFeedSidebarContentFavorites && cached[3].boolValue;
    return (showsFavorites && section == favorites) || (showsMultireddits && section == multireddits);
}

static BOOL ApolloSubredditIndexRowIsOnDuoRail(UITableView *tableView, NSIndexPath *indexPath) {
    if (!ApolloDuoSplitListOmitsRailRows(tableView)) return NO;
    if (indexPath.section == 0) {
        // Every feed shortcut the list shows is on the rail (Moderator too,
        // when the list has its row), so all of them collapse, tiles included;
        // only once the native rows matched the feeds they should be.
        NSArray<NSNumber *> *visible = ApolloSubredditIndexVisibleMetaFeedIndexes(tableView);
        return ApolloSubredditIndexIsMetaFeedRow(indexPath, visible.count) &&
               ApolloSubredditIndexMetaFeedRowsValidated(tableView, visible);
    }
    if (ApolloSubredditIndexListIsEditing(tableView)) return NO;
    return ApolloSubredditIndexSectionIsOnRail(tableView, indexPath.section);
}

static BOOL ApolloSubredditIndexHeaderIsOnDuoRail(UITableView *tableView, NSInteger section) {
    if (!ApolloDuoSplitListOmitsRailRows(tableView) || ApolloSubredditIndexListIsEditing(tableView)) return NO;
    return ApolloSubredditIndexSectionIsOnRail(tableView, section);
}

// Hides (or shows again) a view the drawer leaves out, showing only views it
// hid. The table unhides a cell it dequeues, so hiding is applied every time.
static void ApolloSubredditIndexSetHiddenOnRail(UIView *view, BOOL hide) {
    BOOL ours = [objc_getAssociatedObject(view, &kApolloSubredditHiddenOnRailKey) boolValue];
    if (hide) {
        if (!view.hidden) view.hidden = YES;
        if (!ours) objc_setAssociatedObject(view, &kApolloSubredditHiddenOnRailKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (ours) {
        view.hidden = NO;
        objc_setAssociatedObject(view, &kApolloSubredditHiddenOnRailKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// Edit and Done open and close the rail's sections in place, once per change.
static void ApolloSubredditIndexRefreshRailFavorites(UITableView *tableView, BOOL animated) {
    BOOL editing = ApolloSubredditIndexListIsEditing(tableView);
    if ([objc_getAssociatedObject(tableView, &kApolloSubredditRailEditingKey) boolValue] == editing) return;
    objc_setAssociatedObject(tableView, &kApolloSubredditRailEditingKey, editing ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!ApolloDuoSplitListOmitsRailRows(tableView)) return;
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    for (UITableViewCell *cell in tableView.visibleCells) {
        NSIndexPath *indexPath = [tableView indexPathForCell:cell];
        if (indexPath && ApolloSubredditIndexSectionIsOnRail(tableView, indexPath.section)) [views addObject:cell];
    }
    // Apollo's headers are plain views, which headerViewForSection: doesn't
    // return; the display hook stamps each with its section.
    NSHashTable<UIView *> *headers = objc_getAssociatedObject(tableView, &kApolloSubredditVisibleHeadersKey);
    for (UIView *header in headers) {
        NSNumber *section = objc_getAssociatedObject(header, &kApolloSubredditHeaderSectionKey);
        if (header.superview == tableView && section && ApolloSubredditIndexSectionIsOnRail(tableView, section.integerValue)) {
            [views addObject:header];
        }
    }
    // Rows that open fade in as they grow, so their content never overlaps.
    for (UIView *view in views) {
        if (editing) view.alpha = 0;
        ApolloSubredditIndexSetHiddenOnRail(view, !editing);
    }
    void (^update)(void) = ^{ [tableView performBatchUpdates:nil completion:nil]; };
    if (!animated) {
        [UIView performWithoutAnimation:update];
        for (UIView *view in views) view.alpha = 1;
        return;
    }
    update();
    [UIView animateWithDuration:0.25 delay:0.08 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        for (UIView *view in views) view.alpha = 1;
    } completion:nil];
}

static CGFloat ApolloSubredditIndexHeightForHeaderHook(id self, SEL _cmd, UITableView *tableView, NSInteger section) {
    // Under a custom section order the remap may call in here with Apollo's
    // native section; the rail sections are visible ones.
    if (ApolloSubredditIndexHeaderIsOnDuoRail(tableView, ApolloFollowingVisibleSectionForCallout(tableView, section))) return 0.01;
    if (orig_ApolloRedditListHeightForHeader) return orig_ApolloRedditListHeightForHeader(self, _cmd, tableView, section);
    return tableView.sectionHeaderHeight;
}

static void ApolloSubredditIndexWillDisplayHeaderHook(id self, SEL _cmd, UITableView *tableView, UIView *view, NSInteger section) {
    if (orig_ApolloRedditListWillDisplayHeader) {
        orig_ApolloRedditListWillDisplayHeader(self, _cmd, tableView, view, section);
    }
    ApolloSubredditIndexSetHiddenOnRail(view, ApolloSubredditIndexHeaderIsOnDuoRail(tableView, section));
    // Stamp the section (headers are reused) and drop the cached pinned verdict so the
    // setFrame: hook re-evaluates for the new slot.
    ApolloSubredditIndexTrackHeader(view, tableView);
    objc_setAssociatedObject(view, &kApolloSubredditHeaderSectionKey, @(section), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kApolloSubredditHeaderPinnedStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloSubredditIndexStyleHeaderView(view, tableView);
}

static void ApolloSubredditIndexWillDisplayCellHook(id self, SEL _cmd, UITableView *tableView, UITableViewCell *cell, NSIndexPath *indexPath) {
    if (orig_ApolloRedditListWillDisplayCell) {
        orig_ApolloRedditListWillDisplayCell(self, _cmd, tableView, cell, indexPath);
    }
    ApolloSubredditIndexPrepareCellForDisplay(tableView, cell, indexPath);
    ApolloDuoSplitPrepareOverlaySurface(cell);
    ApolloSubredditIndexSetHiddenOnRail(cell, ApolloSubredditIndexRowIsOnDuoRail(tableView, indexPath));
}

static CGFloat ApolloSubredditIndexHeightForRowHook(id self, SEL _cmd, UITableView *tableView, NSIndexPath *indexPath) {
    // While Apollo builds a cell, UIKit asks only to decide whether to track it
    // from the dequeue, which it does for any height but automatic, and a row
    // that dequeues twice then throws. Apollo does under an expanded
    // multireddit (RedditCell, then SubItemCell), so answer as without the
    // rail there. Layout asks outside it and still gets 0.01. Section 0
    // dequeues once and keeps its answer, which UIKit also sizes the cell by.
    if ((indexPath.section == 0 || tableView != sApolloSubredditCellForRowTable) &&
        ApolloSubredditIndexRowIsOnDuoRail(tableView, indexPath)) return 0.01;
    if (indexPath.section == 0 && indexPath.row < 4) {
        NSArray<NSNumber *> *visibleIndexes = ApolloSubredditIndexVisibleMetaFeedIndexes(tableView);
        if (ApolloSubredditIndexIsMetaFeedRow(indexPath, visibleIndexes.count) &&
            ApolloSubredditIndexEnsureSelectionTable(tableView)) {
            ApolloSubredditFeedLayout layout = ApolloMetaFeedEffectiveLayout(tableView, visibleIndexes);

            // Preserve the two-line Rows height when descriptions are hidden.
            if (layout == ApolloSubredditFeedLayoutRows) {
                return ApolloFeedShortcutRowHeight(tableView.traitCollection);
            }

            // Collapse custom layouts only after validating the native feed prefix.
            if (ApolloMetaFeedLayoutUsesShortcuts(layout) &&
                ApolloSubredditIndexMetaFeedRowsValidated(tableView, visibleIndexes)) {
                return indexPath.row == 0
                    ? ApolloFeedShortcutLayoutHeight(layout, tableView.traitCollection)
                    : 0.01;
            }
        }
    }
    if (orig_ApolloRedditListHeightForRow) {
        return orig_ApolloRedditListHeightForRow(self, _cmd, tableView, indexPath);
    }
    return UITableViewAutomaticDimension;
}

static void ApolloSubredditIndexInstallHeaderHook(void) {
    Class cls = ApolloClassRedditListViewController;
    if (!cls) {
        ApolloLog(@"[SubredditIndex] header hook skipped: RedditListViewController missing");
        return;
    }

    SEL selector = @selector(tableView:willDisplayHeaderView:forSection:);
    Method method = class_getInstanceMethod(cls, selector);
    IMP hook = (IMP)ApolloSubredditIndexWillDisplayHeaderHook;
    if (method) {
        orig_ApolloRedditListWillDisplayHeader = (void (*)(id, SEL, UITableView *, UIView *, NSInteger))method_getImplementation(method);
        ApolloSetMethodImplementation(cls, method, hook);
        ApolloLog(@"[SubredditIndex] header hook installed via replace on %@", NSStringFromClass(cls));
    } else {
        BOOL added = class_addMethod(cls, selector, hook, "v@:@@q");
        ApolloLog(@"[SubredditIndex] header hook installed via add=%d on %@", added, NSStringFromClass(cls));
    }
}

static void ApolloSubredditIndexInstallCellDisplayHook(void) {
    Class cls = ApolloClassRedditListViewController;
    if (!cls) {
        ApolloLog(@"[SubredditIndex] cell display hook skipped: RedditListViewController missing");
        return;
    }

    SEL selector = @selector(tableView:willDisplayCell:forRowAtIndexPath:);
    Method method = class_getInstanceMethod(cls, selector);
    IMP hook = (IMP)ApolloSubredditIndexWillDisplayCellHook;
    if (method) {
        orig_ApolloRedditListWillDisplayCell = (void (*)(id, SEL, UITableView *, UITableViewCell *, NSIndexPath *))method_getImplementation(method);
        ApolloSetMethodImplementation(cls, method, hook);
        ApolloLog(@"[SubredditIndex] cell display hook installed via replace on %@", NSStringFromClass(cls));
    } else {
        BOOL added = class_addMethod(cls, selector, hook, "v@:@@@");
        ApolloLog(@"[SubredditIndex] cell display hook installed via add=%d on %@", added, NSStringFromClass(cls));
    }
}

static void ApolloSubredditIndexInstallRowHeightHook(void) {
    Class cls = ApolloClassRedditListViewController;
    if (!cls) {
        ApolloLog(@"[SubredditIndex] meta-feed shortcut row-height hook skipped: RedditListViewController missing");
        return;
    }

    SEL selector = @selector(tableView:heightForRowAtIndexPath:);
    Method inheritedOrOwnMethod = class_getInstanceMethod(cls, selector);
    if (inheritedOrOwnMethod) {
        orig_ApolloRedditListHeightForRow = (CGFloat (*)(id, SEL, UITableView *, NSIndexPath *))method_getImplementation(inheritedOrOwnMethod);
    }
    const char *types = inheritedOrOwnMethod ? method_getTypeEncoding(inheritedOrOwnMethod) : "d@:@@";
    BOOL added = class_addMethod(cls, selector, (IMP)ApolloSubredditIndexHeightForRowHook, types);
    if (!added && inheritedOrOwnMethod) {
        ApolloSetMethodImplementation(cls, inheritedOrOwnMethod, (IMP)ApolloSubredditIndexHeightForRowHook);
    }
    ApolloLog(@"[SubredditIndex] meta-feed shortcut row-height hook installed added=%d", added);
}

static void ApolloSubredditIndexInstallHeaderHeightHook(void) {
    Class cls = ApolloClassRedditListViewController;
    if (!cls) {
        ApolloLog(@"[SubredditIndex] header height hook skipped: RedditListViewController missing");
        return;
    }
    SEL selector = @selector(tableView:heightForHeaderInSection:);
    Method method = class_getInstanceMethod(cls, selector);
    if (method) orig_ApolloRedditListHeightForHeader = (CGFloat (*)(id, SEL, UITableView *, NSInteger))method_getImplementation(method);
    const char *types = method ? method_getTypeEncoding(method) : "d@:@q";
    BOOL added = class_addMethod(cls, selector, (IMP)ApolloSubredditIndexHeightForHeaderHook, types);
    if (!added && method) ApolloSetMethodImplementation(cls, method, (IMP)ApolloSubredditIndexHeightForHeaderHook);
    ApolloLog(@"[SubredditIndex] header height hook installed added=%d", added);
}

static void ApolloSubredditIndexInstallHeaderLayoutHook(void) {
    Class cls = ApolloClassRecreatedTableSectionHeaderView;
    if (!cls) {
        ApolloLog(@"[SubredditIndex] header layout hook skipped: RecreatedTableSectionHeaderView missing");
        return;
    }

    SEL selector = @selector(layoutSubviews);
    Method ownMethod = NULL;
    unsigned int methodCount = 0;
    Method *methods = class_copyMethodList(cls, &methodCount);
    for (unsigned int idx = 0; idx < methodCount; idx++) {
        if (method_getName(methods[idx]) == selector) {
            ownMethod = methods[idx];
            break;
        }
    }
    free(methods);

    if (ownMethod) {
        orig_ApolloSubredditHeaderLayoutSubviews = (void (*)(id, SEL))method_getImplementation(ownMethod);
        ApolloSetMethodImplementation(cls, ownMethod, (IMP)ApolloSubredditIndexHeaderLayoutSubviewsHook);
        ApolloLog(@"[SubredditIndex] header layout hook installed via replace on %@", NSStringFromClass(cls));
        return;
    }

    Method inheritedMethod = class_getInstanceMethod(cls, selector);
    if (!inheritedMethod) {
        ApolloLog(@"[SubredditIndex] header layout hook skipped: inherited layoutSubviews missing on %@", NSStringFromClass(cls));
        return;
    }

    orig_ApolloSubredditHeaderLayoutSubviews = (void (*)(id, SEL))method_getImplementation(inheritedMethod);
    const char *types = method_getTypeEncoding(inheritedMethod) ?: "v@:";
    BOOL added = class_addMethod(cls, selector, (IMP)ApolloSubredditIndexHeaderLayoutSubviewsHook, types);
    ApolloLog(@"[SubredditIndex] header layout hook installed via add=%d on %@", added, NSStringFromClass(cls));
}

static void ApolloSubredditIndexInstallHeaderSetFrameHook(void) {
    Class cls = ApolloClassRecreatedTableSectionHeaderView;
    if (!cls) {
        ApolloLog(@"[SubredditIndex] header setFrame hook skipped: RecreatedTableSectionHeaderView missing");
        return;
    }

    SEL selector = @selector(setFrame:);
    Method ownMethod = NULL;
    unsigned int methodCount = 0;
    Method *methods = class_copyMethodList(cls, &methodCount);
    for (unsigned int idx = 0; idx < methodCount; idx++) {
        if (method_getName(methods[idx]) == selector) {
            ownMethod = methods[idx];
            break;
        }
    }
    free(methods);

    if (ownMethod) {
        orig_ApolloSubredditHeaderSetFrame = (void (*)(id, SEL, CGRect))method_getImplementation(ownMethod);
        ApolloSetMethodImplementation(cls, ownMethod, (IMP)ApolloSubredditIndexHeaderSetFrameHook);
        ApolloLog(@"[SubredditIndex] header setFrame hook installed via replace on %@", NSStringFromClass(cls));
        return;
    }

    Method inheritedMethod = class_getInstanceMethod(cls, selector);
    if (!inheritedMethod) {
        ApolloLog(@"[SubredditIndex] header setFrame hook skipped: inherited setFrame: missing on %@", NSStringFromClass(cls));
        return;
    }

    orig_ApolloSubredditHeaderSetFrame = (void (*)(id, SEL, CGRect))method_getImplementation(inheritedMethod);
    const char *types = method_getTypeEncoding(inheritedMethod) ?: "v@:{CGRect={CGPoint=dd}{CGSize=dd}}";
    BOOL added = class_addMethod(cls, selector, (IMP)ApolloSubredditIndexHeaderSetFrameHook, types);
    ApolloLog(@"[SubredditIndex] header setFrame hook installed via add=%d on %@", added, NSStringFromClass(cls));
}

// Classic mode draws the NATIVE A–Z index (the modern custom overlay lives on the
// table's superview, above everything). UIKit adds each floating section header to
// the table's subviews as it scrolls in — after the index view — so the opaque
// header bands cover the letters as they pass. Keep the letters on top by re-raising
// the index whenever a header sits above it. Scoped to the subreddit list; a no-op
// pass is a cheap subview scan, and reordering doesn't invalidate layout.
static void ApolloSubredditIndexRaiseNativeIndexAboveHeaders(UITableView *tableView) {
    if (!tableView) return;
    if (![sApolloSubredditKnownTables containsObject:tableView] &&
        !ApolloSubredditIndexTableAlreadyRecognised(tableView)) return;

    NSArray<UIView *> *subviews = tableView.subviews;
    UIView *indexView = nil;
    NSUInteger indexPosition = NSNotFound;
    for (NSUInteger position = 0; position < subviews.count; position++) {
        UIView *subview = subviews[position];
        if ([NSStringFromClass(subview.class) rangeOfString:@"TableViewIndex"].location != NSNotFound) {
            indexView = subview;
            indexPosition = position;
            break;
        }
    }
    if (!indexView) return;

    Class recreatedHeaderClass = ApolloClassRecreatedTableSectionHeaderView;
    Class headerFooterClass = ApolloSubredditIndexTableHeaderFooterViewClass();
    for (NSUInteger position = indexPosition + 1; position < subviews.count; position++) {
        UIView *subview = subviews[position];
        if ((recreatedHeaderClass && [subview isMemberOfClass:recreatedHeaderClass]) ||
            (headerFooterClass && [subview isKindOfClass:headerFooterClass])) {
            [tableView bringSubviewToFront:indexView];
            return;
        }
    }
}

static char kApolloSubredditIndexLayoutPendingKey;
static char kApolloSubredditIndexEditingLayoutPendingKey;

static void ApolloSubredditIndexScheduleGeometryRefresh(UITableView *tableView, BOOL settleEditingLayout) {
    if (!tableView.window) return;
    // An Edit/Done request can join a refresh already queued by table layout.
    // Preserve its need to settle native reorder geometry in that same pass.
    if (settleEditingLayout) {
        objc_setAssociatedObject(tableView, &kApolloSubredditIndexEditingLayoutPendingKey,
                                 @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (objc_getAssociatedObject(tableView, &kApolloSubredditIndexLayoutPendingKey)) return;
    objc_setAssociatedObject(tableView, &kApolloSubredditIndexLayoutPendingKey,
                             @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UITableView *weakTable = tableView;
    dispatch_async(dispatch_get_main_queue(), ^{
        UITableView *table = weakTable;
        if (!table) return;
        if (table.window) {
            // Keep the pending flag through layout and refresh. Otherwise the
            // forced editing layout queues a duplicate index/row refresh.
            if ([objc_getAssociatedObject(table, &kApolloSubredditIndexEditingLayoutPendingKey) boolValue]) {
                [table layoutIfNeeded];
            }
            ApolloSubredditIndexInstallOrUpdate(table);
            ApolloSubredditIndexRefreshVisibleRowGeometry(table);
        }
        objc_setAssociatedObject(table, &kApolloSubredditIndexEditingLayoutPendingKey,
                                 nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(table, &kApolloSubredditIndexLayoutPendingKey,
                                 nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    });
}

#pragma mark - Native index (Subreddit List Enhancements off)

// With Subreddit List Enhancements off the Subreddits list keeps UIKit's own
// section index (UITableViewIndex). It picks a section, and scrolls the list,
// from touch-down on, so a right-edge forward swipe that starts on it scrolls
// the list as the finger moves (issue #1695: the swipe can even be revealing
// the next page while the list keeps jumping between letters).
//
// Same rule as the enhanced index's recognizer: hold the section change until
// the finger has moved past the slop, then decide once. Mostly leftward means a
// navigation swipe, so the index never moves the list for that touch; anything
// else scrubs exactly as before; a touch lifted without moving still jumps to
// its letter. While the navigation controller is in an interactive transition
// the index never moves the list either. Scoped to the Subreddits list table.
@interface UITableViewIndex : UIControl
- (BOOL)_updateSectionForTouch:(UITouch *)touch withEvent:(UIEvent *)event;
@end

@interface ApolloNativeIndexTouchState : NSObject
@property (nonatomic) CGPoint startPoint;
@property (nonatomic) BOOL deciding;
@property (nonatomic) BOOL yielded;
@end

@implementation ApolloNativeIndexTouchState
@end

static char kApolloNativeIndexTouchStateKey;

static UITableView *ApolloNativeIndexSubredditTable(UIView *index) {
    for (UIView *view = index.superview; view; view = view.superview) {
        if ([view isKindOfClass:[UITableView class]]) {
            UITableView *table = (UITableView *)view;
            return ApolloSubredditIndexEnsureSelectionTable(table) ? table : nil;
        }
    }
    return nil;
}

// The hooks below defer the index's section change and replay a tap through
// the private -_updateSectionForTouch:withEvent:. That selector and signature
// are confirmed in the iOS 26 runtime headers, not on every supported OS, so
// the group is installed only when this runtime has UITableViewIndex as a
// UIControl that implements it as -(BOOL)(UITouch *, UIEvent *). Otherwise the
// native index keeps UIKit's behaviour untouched.
static BOOL ApolloNativeIndexHooksAreCompatible(Class indexClass) {
    if (!indexClass || ![indexClass isSubclassOfClass:[UIControl class]]) return NO;
    Method method = class_getInstanceMethod(indexClass, @selector(_updateSectionForTouch:withEvent:));
    if (!method || method_getNumberOfArguments(method) != 4) return NO;
    char returnType[8] = {0}, touchType[8] = {0}, eventType[8] = {0};
    method_getReturnType(method, returnType, sizeof(returnType));
    method_getArgumentType(method, 2, touchType, sizeof(touchType));
    method_getArgumentType(method, 3, eventType, sizeof(eventType));
    BOOL returnsBool = strcmp(returnType, "B") == 0 || strcmp(returnType, "c") == 0;
    return returnsBool && strcmp(touchType, "@") == 0 && strcmp(eventType, "@") == 0;
}

%group ApolloNativeIndexHooks

%hook UITableViewIndex

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    ApolloNativeIndexTouchState *state = nil;
    if (touches.count == 1 && ApolloNativeIndexSubredditTable((UIView *)self)) {
        state = [ApolloNativeIndexTouchState new];
        state.startPoint = [touches.anyObject locationInView:(UIView *)self];
        state.deciding = YES;
    }
    objc_setAssociatedObject(self, &kApolloNativeIndexTouchStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    ApolloNativeIndexTouchState *state = objc_getAssociatedObject(self, &kApolloNativeIndexTouchStateKey);
    if (state && state.deciding) {
        CGPoint point = [touches.anyObject locationInView:(UIView *)self];
        CGFloat dx = point.x - state.startPoint.x;
        CGFloat dy = point.y - state.startPoint.y;
        if (hypot(dx, dy) >= ApolloSubredditIndexScrubSlop) {
            state.deciding = NO;
            if (dx < 0.0 && fabs(dx) > fabs(dy) * 1.5) {
                state.yielded = YES;
                ApolloLog(@"[SubredditIndex] native index yields to a horizontal swipe (dx %.0f, dy %.0f)", dx, dy);
            }
        }
    }
    if (state && !state.yielded && ApolloSubredditIndexNavigationTransitionIsInteractive((UIView *)self)) {
        state.deciding = NO;
        state.yielded = YES;
        ApolloLog(@"[SubredditIndex] native index stops: navigation transition is interactive");
    }
    %orig;
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    ApolloNativeIndexTouchState *state = objc_getAssociatedObject(self, &kApolloNativeIndexTouchStateKey);
    if (state && state.deciding && !state.yielded) {
        // A touch that never moved past the slop is a tap: jump to its letter.
        // _updateSectionForTouch: only moves the index's selection; its caller
        // sends the value-changed action the table scrolls on.
        state.deciding = NO;
        if ([(UITableViewIndex *)self _updateSectionForTouch:touches.anyObject withEvent:event]) {
            [(UIControl *)self sendActionsForControlEvents:UIControlEventValueChanged];
        }
    }
    %orig;
    objc_setAssociatedObject(self, &kApolloNativeIndexTouchStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    objc_setAssociatedObject(self, &kApolloNativeIndexTouchStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig;
}

- (BOOL)_updateSectionForTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    ApolloNativeIndexTouchState *state = objc_getAssociatedObject(self, &kApolloNativeIndexTouchStateKey);
    if (state && (state.deciding || state.yielded)) return NO;
    return %orig;
}

%end

%end

%hook UITableView

- (void)setEditing:(BOOL)editing animated:(BOOL)animated {
    %orig;
    if (![sApolloSubredditKnownTables containsObject:(UITableView *)self]) return;
    ApolloSubredditIndexRefreshRailFavorites((UITableView *)self, animated);
    UITableViewCell *firstCell = [(UITableView *)self cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
    ApolloMetaFeedShortcutsView *shortcutsView = objc_getAssociatedObject(firstCell, &kApolloMetaFeedShortcutsViewKey);
    [shortcutsView apollo_updateEditingStateAnimated:animated];
    // Editing does not always re-vend visible cells. Recompute the margin using
    // UIKit's final content/reorder geometry, rather than waiting for scrolling.
    ApolloSubredditIndexScheduleGeometryRefresh((UITableView *)self, YES);
}

- (void)layoutSubviews {
    %orig;
    // Wait for the enclosing split column's layout to finish before placing
    // the sibling overlay; the table's own callback can precede that resize.
    // This hook runs for every table, so reject unrelated/offscreen tables
    // before allocating a block for the main queue.
    if (self.window && ApolloSubredditIndexShouldInspectTable((UITableView *)self)) {
        ApolloSubredditIndexScheduleGeometryRefresh((UITableView *)self, NO);
    }
    ApolloSubredditIndexApplyNativeIndexAccent((UITableView *)self);
    ApolloSubredditIndexRaiseNativeIndexAboveHeaders((UITableView *)self);
    ApolloDuoRailPinSectionIndex((UITableView *)self);
    UITableView *table = (UITableView *)self;
    if (ApolloSubredditEnhancementsEnabled() && sModernSubredditDividers &&
        [sApolloSubredditKnownTables containsObject:table]) {
        // Refresh the actual Apollo headers; UIKit's headerViewForSection:
        // does not return its plain RecreatedTableSectionHeaderView instances.
        for (UIView *header in ApolloSubredditIndexHeadersForTable(table)) {
            // A hidden header shows nothing; it is styled again when displayed.
            // Beside the Duo's feed rail the list keeps UIKit's own spare
            // headers around hidden, and UIKit asserts when their color is set.
            if (header.hidden) continue;
            if (objc_getAssociatedObject(header, &kApolloSubredditHeaderSectionKey)) {
                ApolloSubredditIndexApplyHeaderSurfaceForPinnedState(header, table,
                    ApolloSubredditIndexHeaderIsPinned(header, table));
            }
        }
    }
}

- (void)reloadData {
    // Sections may have changed without changing in number.
    if (objc_getAssociatedObject(self, &kApolloSubredditRailSectionsKey)) {
        objc_setAssociatedObject(self, &kApolloSubredditRailSectionsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
    ApolloSubredditIndexInstallOrUpdate((UITableView *)self);
    ApolloSubredditIndexApplyNativeIndexAccent((UITableView *)self);
    if ([sApolloSubredditKnownTables containsObject:(UITableView *)self]) {
        ApolloDuoSplitSubredditListDidReload((UITableView *)self);
    }
}

- (void)deleteRowsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths withRowAnimation:(UITableViewRowAnimation)animation {
    NSArray<NSIndexPath *> *correctedIndexPaths = ApolloSubredditIndexCorrectedFavoriteDeleteIndexPaths((UITableView *)self, indexPaths);
    %orig(correctedIndexPaths, animation);
}

// Apollo darkens its section index while a row is swiped and puts a 20% dark
// background back 0.6s after the swipe ends. The overlay replaces that index,
// so keep it clear (ApolloSubredditIndexHideNativeIndex), or it shows as a
// dark strip down the list until the next layout.
- (void)setSectionIndexBackgroundColor:(UIColor *)color {
    if (color && ApolloSubredditEnhancementsEnabled()
        && [objc_getAssociatedObject(self, &kApolloSubredditIndexTableKey) boolValue]) {
        color = UIColor.clearColor;
    }
    %orig(color);
}

%end

// --- Hide Feed Descriptions ------------------------------------------------
// ApolloSubtitleTableViewCell uniquely identifies the built-in feed rows here.
// Clear configured detail text, stash it for restoration, and retain the fixed
// Rows height so hiding descriptions never compresses the row.

static char kApolloSubredditDescriptionStashKey;

static void ApolloSubredditIndexApplyDescriptionPreference(UITableView *tableView, UITableViewCell *cell) {
    Class subtitleCellClass = ApolloClassApolloSubtitleTableViewCell;
    if (!subtitleCellClass || ![cell isMemberOfClass:subtitleCellClass]) return;

    UILabel *detailLabel = cell.detailTextLabel;
    if (!detailLabel) return;

    if (sHideSubredditListDescriptions) {
        if (detailLabel.text.length > 0) {
            objc_setAssociatedObject(cell, &kApolloSubredditDescriptionStashKey, detailLabel.text, OBJC_ASSOCIATION_COPY_NONATOMIC);
            detailLabel.text = nil;
        }
    } else if (detailLabel.text.length == 0) {
        // Apollo didn't repopulate the subtitle on this configure pass (cached
        // per-row cell), so bring back the string we cleared earlier.
        NSString *stashed = objc_getAssociatedObject(cell, &kApolloSubredditDescriptionStashKey);
        if (stashed.length > 0) detailLabel.text = stashed;
    }
}

static void ApolloSubredditIndexReloadTablePreservingAnchor(UITableView *tableView) {
    if (!tableView) return;
    NSDictionary *anchor = ApolloSubredditIndexCaptureScrollAnchor(tableView);
    [UIView performWithoutAnimation:^{
        [tableView reloadData];
        [tableView layoutIfNeeded];
        ApolloSubredditIndexRestoreScrollAnchor(tableView, anchor);
    }];
}

static void ApolloSubredditIndexReloadKnownTables(void) {
    for (UITableView *tableView in sApolloSubredditKnownTables.allObjects) {
        ApolloSubredditIndexReloadTablePreservingAnchor(tableView);
    }
}

// --- Home / Popular / All / Moderator shortcuts -----------------------------

static BOOL ApolloSubredditIndexIsMetaFeedRow(NSIndexPath *indexPath, NSUInteger visibleCount) {
    return indexPath.section == 0 && indexPath.row < (NSInteger)visibleCount;
}

static NSArray<NSNumber *> *ApolloSubredditIndexVisibleMetaFeedIndexes(UITableView *tableView) {
    NSArray<NSNumber *> *visibleIndexes = ApolloFeedShortcutVisibleIndexes();
    if (!tableView || visibleIndexes.lastObject.integerValue != 3 || tableView.numberOfSections == 0) {
        return visibleIndexes;
    }

    NSInteger nativeRowCount = [tableView numberOfRowsInSection:0];
    if (nativeRowCount != (NSInteger)visibleIndexes.count - 1) {
        objc_setAssociatedObject(tableView,
                                 &kApolloMetaFeedModeratorAvailabilityMismatchKey,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return visibleIndexes;
    }

    if (![objc_getAssociatedObject(tableView, &kApolloMetaFeedModeratorAvailabilityMismatchKey) boolValue]) {
        objc_setAssociatedObject(tableView,
                                 &kApolloMetaFeedModeratorAvailabilityMismatchKey,
                                 @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloLog(@"[SubredditIndex] native Moderator row absent; initializing shortcuts with %ld rows",
                  (long)nativeRowCount);
    }
    return [visibleIndexes subarrayWithRange:NSMakeRange(0, visibleIndexes.count - 1)];
}

// Heights are requested before cells exist, so observe one native configure pass,
// validate the complete feed prefix, then reload once before collapsing any rows.
static NSUInteger ApolloSubredditIndexMetaFeedSignature(NSArray<NSNumber *> *visibleIndexes) {
    NSUInteger signature = 0;
    for (NSNumber *index in visibleIndexes) {
        NSInteger feedIndex = index.integerValue;
        if (feedIndex >= 0 && feedIndex < 4) signature |= (1UL << (NSUInteger)feedIndex);
    }
    return signature;
}

static void ApolloSubredditIndexSyncMetaFeedValidation(UITableView *tableView,
                                                       NSArray<NSNumber *> *visibleIndexes) {
    NSUInteger signature = ApolloSubredditIndexMetaFeedSignature(visibleIndexes);
    NSNumber *storedSignature = objc_getAssociatedObject(tableView, &kApolloMetaFeedValidationSignatureKey);
    if (storedSignature && storedSignature.unsignedIntegerValue == signature) return;

    objc_setAssociatedObject(tableView, &kApolloMetaFeedValidationSignatureKey, @(signature), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(tableView, &kApolloMetaFeedValidationSeenMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(tableView, &kApolloMetaFeedValidationValidKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(tableView, &kApolloMetaFeedValidationInvalidKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(tableView, &kApolloMetaFeedValidationRefreshPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL ApolloSubredditIndexMetaFeedRowsValidated(UITableView *tableView,
                                                      NSArray<NSNumber *> *visibleIndexes) {
    ApolloSubredditIndexSyncMetaFeedValidation(tableView, visibleIndexes);
    return [objc_getAssociatedObject(tableView, &kApolloMetaFeedValidationValidKey) boolValue];
}

static void ApolloSubredditIndexScheduleValidatedMetaFeedReload(UITableView *tableView,
                                                                NSArray<NSNumber *> *visibleIndexes) {
    if ([objc_getAssociatedObject(tableView, &kApolloMetaFeedValidationRefreshPendingKey) boolValue]) return;
    objc_setAssociatedObject(tableView, &kApolloMetaFeedValidationRefreshPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    NSUInteger signature = ApolloSubredditIndexMetaFeedSignature(visibleIndexes);
    __weak UITableView *weakTableView = tableView;
    dispatch_async(dispatch_get_main_queue(), ^{
        UITableView *strongTableView = weakTableView;
        if (!strongTableView) return;
        objc_setAssociatedObject(strongTableView, &kApolloMetaFeedValidationRefreshPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSArray<NSNumber *> *currentIndexes = ApolloSubredditIndexVisibleMetaFeedIndexes(strongTableView);
        if (ApolloSubredditIndexMetaFeedSignature(currentIndexes) != signature ||
            !ApolloSubredditIndexMetaFeedRowsValidated(strongTableView, currentIndexes)) {
            return;
        }
        ApolloSubredditIndexReloadTablePreservingAnchor(strongTableView);
    });
}

static BOOL ApolloSubredditIndexRecordMetaFeedCell(UITableView *tableView,
                                                   UITableViewCell *cell,
                                                   NSIndexPath *indexPath,
                                                   NSArray<NSNumber *> *visibleIndexes) {
    ApolloSubredditIndexSyncMetaFeedValidation(tableView, visibleIndexes);
    if ([objc_getAssociatedObject(tableView, &kApolloMetaFeedValidationValidKey) boolValue]) return YES;
    if ([objc_getAssociatedObject(tableView, &kApolloMetaFeedValidationInvalidKey) boolValue] ||
        !ApolloSubredditIndexIsMetaFeedRow(indexPath, visibleIndexes.count)) {
        return NO;
    }

    NSInteger feedIndex = visibleIndexes[(NSUInteger)indexPath.row].integerValue;
    Class subtitleCellClass = ApolloClassApolloSubtitleTableViewCell;
    BOOL matchesExpectedRow = subtitleCellClass &&
                              [cell isMemberOfClass:subtitleCellClass] &&
                              [cell.textLabel.text isEqualToString:ApolloFeedShortcutRowTitle(feedIndex)];
    if (!matchesExpectedRow) {
        objc_setAssociatedObject(tableView, &kApolloMetaFeedValidationInvalidKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloLog(@"[SubredditIndex] meta-feed validation failed row=%ld expected=%@ actual=%@ class=%@",
                  (long)indexPath.row,
                  ApolloFeedShortcutRowTitle(feedIndex),
                  cell.textLabel.text,
                  NSStringFromClass(cell.class));
        return NO;
    }

    NSUInteger seenMask = [objc_getAssociatedObject(tableView, &kApolloMetaFeedValidationSeenMaskKey) unsignedIntegerValue];
    seenMask |= (1UL << (NSUInteger)indexPath.row);
    objc_setAssociatedObject(tableView, &kApolloMetaFeedValidationSeenMaskKey, @(seenMask), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSUInteger requiredMask = (1UL << visibleIndexes.count) - 1UL;
    if ((seenMask & requiredMask) == requiredMask) {
        objc_setAssociatedObject(tableView, &kApolloMetaFeedValidationValidKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloLog(@"[SubredditIndex] meta-feed validation succeeded rows=%lu signature=%lu",
                  (unsigned long)visibleIndexes.count,
                  (unsigned long)ApolloSubredditIndexMetaFeedSignature(visibleIndexes));
        ApolloSubredditIndexScheduleValidatedMetaFeedReload(tableView, visibleIndexes);
    }
    return NO;
}

static void ApolloSubredditIndexRestoreMetaFeedCell(UITableViewCell *cell) {
    if (!cell) return;
    cell.hidden = NO;
    // Every hide is applied again from here (the docks below, the Duo drawer
    // on display), so an earlier drawer mark must not unhide a docked row.
    objc_setAssociatedObject(cell, &kApolloSubredditHiddenOnRailKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    ApolloMetaFeedShortcutsView *shortcutsView = objc_getAssociatedObject(cell, &kApolloMetaFeedShortcutsViewKey);
    [shortcutsView removeFromSuperview];
    objc_setAssociatedObject(cell, &kApolloMetaFeedShortcutsViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    NSDictionary *state = objc_getAssociatedObject(cell, &kApolloMetaFeedShortcutsNativeStateKey);
    if (!state) return;
    cell.textLabel.hidden = [state[@"textHidden"] boolValue];
    cell.detailTextLabel.hidden = [state[@"detailHidden"] boolValue];
    cell.imageView.hidden = [state[@"imageHidden"] boolValue];
    cell.accessoryView.hidden = [state[@"accessoryHidden"] boolValue];
    cell.isAccessibilityElement = [state[@"isAccessibilityElement"] boolValue];
    cell.selectionStyle = (UITableViewCellSelectionStyle)[state[@"selectionStyle"] integerValue];
    NSValue *separatorInset = state[@"separatorInset"];
    if ([separatorInset isKindOfClass:[NSValue class]]) {
        cell.separatorInset = separatorInset.UIEdgeInsetsValue;
    }
    id background = state[@"background"];
    cell.backgroundColor = ApolloSubredditIndexRestoredSurfaceColor(background, NO);
    id contentBackground = state[@"contentBackground"];
    cell.contentView.backgroundColor = ApolloSubredditIndexRestoredSurfaceColor(contentBackground, NO);
    objc_setAssociatedObject(cell, &kApolloMetaFeedShortcutsNativeStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ApolloSubredditIndexApplyMetaFeedShortcuts(UITableView *tableView, UITableViewCell *cell, NSIndexPath *indexPath) {
    ApolloSubredditIndexRestoreMetaFeedCell(cell);

    NSArray<NSNumber *> *visibleFeedIndexes = ApolloSubredditIndexVisibleMetaFeedIndexes(tableView);
    if (!ApolloSubredditIndexIsMetaFeedRow(indexPath, visibleFeedIndexes.count)) return;
    NSInteger feedIndex = visibleFeedIndexes[(NSUInteger)indexPath.row].integerValue;
    UIImage *nativeIcon = cell.imageView.image;
    UIImage *capturedIcon = feedIndex == 3 ? sApolloModeratorClassicIcon : sApolloMetaFeedClassicIcons[feedIndex];
    if (!capturedIcon && nativeIcon) {
        if (feedIndex == 3) {
            sApolloModeratorClassicIcon = nativeIcon;
        } else {
            sApolloMetaFeedClassicIcons[feedIndex] = nativeIcon;
        }
        UITableViewCell *firstCell = [tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
        ApolloMetaFeedShortcutsView *visibleShortcuts = objc_getAssociatedObject(firstCell, &kApolloMetaFeedShortcutsViewKey);
        [visibleShortcuts apollo_updateClassicIcon:nativeIcon atIndex:feedIndex];
    }
    if (!ApolloSubredditIndexRecordMetaFeedCell(tableView, cell, indexPath, visibleFeedIndexes)) return;

    ApolloSubredditFeedLayout layout = ApolloMetaFeedEffectiveLayout(tableView, visibleFeedIndexes);
    if (layout == ApolloSubredditFeedLayoutRows) {
        if (ApolloFeedShortcutActiveIconStyle() == ApolloSubredditFeedIconStyleClassic) {
            UIImage *classicIcon = ApolloSubredditClassicMetaFeedIcon(feedIndex);
            if (classicIcon) cell.imageView.image = classicIcon;
            return;
        }
        UIImage *icon = ApolloFeedShortcutIconImage(feedIndex,
                                                    ApolloFeedShortcutActiveIconStyle(),
                                                    ApolloSubredditFeedLayoutRows,
                                                    visibleFeedIndexes.count);
        if (icon) cell.imageView.image = icon;
        return;
    }
    if (!ApolloMetaFeedLayoutUsesShortcuts(layout)) return;

    ApolloSubredditIndexCaptureCellNativeState(cell);
    NSDictionary *state = @{
        @"textHidden": @(cell.textLabel.hidden),
        @"detailHidden": @(cell.detailTextLabel.hidden),
        @"imageHidden": @(cell.imageView.hidden),
        @"accessoryHidden": @(cell.accessoryView.hidden),
        @"isAccessibilityElement": @(cell.isAccessibilityElement),
        @"selectionStyle": @(cell.selectionStyle),
        @"separatorInset": [NSValue valueWithUIEdgeInsets:cell.separatorInset],
        @"background": cell.backgroundColor ?: (id)[NSNull null],
        @"contentBackground": cell.contentView.backgroundColor ?: (id)[NSNull null]
    };
    objc_setAssociatedObject(cell, &kApolloMetaFeedShortcutsNativeStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // The remaining native rows stay in Apollo's data source so selection, previews,
    // and edit actions keep using its original routing. Their heights collapse while
    // the custom controls forward interactions to those same index paths.
    if (indexPath.row > 0) {
        cell.hidden = YES;
        cell.isAccessibilityElement = NO;
        return;
    }

    cell.textLabel.hidden = YES;
    cell.detailTextLabel.hidden = YES;
    cell.imageView.hidden = YES;
    cell.accessoryView.hidden = YES;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.separatorInset = UIEdgeInsetsMake(0.0, CGFLOAT_MAX, 0.0, 0.0);
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;

    ApolloMetaFeedShortcutsView *shortcutsView =
        [[ApolloMetaFeedShortcutsView alloc] initWithTableView:tableView
                                            visibleFeedIndexes:visibleFeedIndexes
                                                availableWidth:ApolloMetaFeedWidthForCell(tableView, cell)];
    [cell.contentView addSubview:shortcutsView];
    shortcutsView.trailingConstraint = [shortcutsView.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor];
    [NSLayoutConstraint activateConstraints:@[
        [shortcutsView.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor],
        shortcutsView.trailingConstraint,
        [shortcutsView.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
        [shortcutsView.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor]
    ]];
    objc_setAssociatedObject(cell, &kApolloMetaFeedShortcutsViewKey, shortcutsView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ApolloSubredditIndexRefreshVisibleRowGeometry(UITableView *tableView) {
    if (!tableView.window || !ApolloSubredditIndexEnsureSelectionTable(tableView)) return;
    BOOL enhanced = ApolloSubredditIndexEnsureSubredditTable(tableView);
    BOOL drawer = ApolloDuoSplitIsSubredditOverlayView(tableView);
    for (UITableViewCell *cell in tableView.visibleCells) {
        // Width and safe-area changes do not necessarily re-vend a cell. Invalidate
        // one-shot preparation only when its geometry/context actually changes,
        // outside layoutSubviews, so UIKit can settle without a layout loop.
        NSMutableDictionary *state = enhanced ? ApolloSubredditIndexCaptureCellNativeState(cell) : nil;
        // Vertical safe areas change while scrolling, and row height is an
        // output of self-sizing. Neither should re-arm horizontal preparation.
        NSArray *geometry = @[@(CGRectGetWidth(cell.bounds)),
                              @(CGRectGetMinX(cell.contentView.frame)),
                              @(CGRectGetWidth(cell.contentView.frame)),
                              @(cell.safeAreaInsets.left), @(cell.safeAreaInsets.right),
                              @(drawer), @(ApolloDuoRailHasVisibleSideBar()),
                              @(tableView.editing), @(cell.editing)];
        if (state && ![state[@"rowGeometry"] isEqual:geometry]) {
            state[@"rowGeometry"] = geometry;
            objc_setAssociatedObject(cell, &kApolloSubredditCellMarginsAppliedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(cell, &kApolloSubredditRowPolishAppliedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (enhanced) ApolloSubredditIndexApplyCellMarginsOnce(cell);
        if (enhanced && [cell isMemberOfClass:ApolloClassRedditListTableViewCell]) {
            ApolloSubredditIndexApplyRedditListCellPolishOnce(cell,
                ApolloSubredditIndexCellIsMultiredditChild(tableView, cell, [tableView indexPathForCell:cell]));
            ApolloSubredditIndexInstallStarProxyForCell(cell, tableView);
        }
        ApolloMetaFeedShortcutsView *shortcuts = objc_getAssociatedObject(cell, &kApolloMetaFeedShortcutsViewKey);
        if (!shortcuts) continue;
        CGFloat width = ApolloMetaFeedWidthForCell(tableView, cell);
        BOOL compact = ApolloMetaFeedUsesCompactFourUp(shortcuts.layout, shortcuts.shortcuts.count, width);
        if (compact != shortcuts.usesCompactFourUp) {
            ApolloSubredditIndexApplyMetaFeedShortcuts(tableView, cell, [tableView indexPathForCell:cell]);
            shortcuts = objc_getAssociatedObject(cell, &kApolloMetaFeedShortcutsViewKey);
        }
        CGFloat edgeInCell = CGRectGetMinX(cell.contentView.frame) + width;
        CGFloat constant = MIN(0.0, edgeInCell - CGRectGetMaxX(cell.bounds));
        if (fabs(shortcuts.trailingConstraint.constant - constant) > 0.5) {
            shortcuts.trailingConstraint.constant = constant;
        }
    }
}

// --- Live enhancement master revert -----------------------------------------
// Turning Subreddit List Enhancements OFF used to leave stale modern chrome (accent
// headers, hidden separators, the custom A–Z overlay, star proxies, widened margins)
// until the app relaunched: the refresh path was gated on the now-off master, and the
// persistent table tag kept the cell layoutSubviews hooks re-applying styling. This
// pass puts a known table back to its captured native state and drops the tag so the
// styling hooks disengage — while keeping the #452 tap-highlight fix, which is meant
// to work in classic mode too.
static void ApolloSubredditIndexRevertTableToNative(UITableView *tableView) {
    if (!tableView) return;
    ApolloSubredditIndexSetNativeIndexReplaced(tableView, NO);

    if ([objc_getAssociatedObject(tableView, &kApolloSubredditIndexTableKey) boolValue]) {
        objc_setAssociatedObject(tableView, &kApolloSubredditSelectionTableKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(tableView, &kApolloSubredditIndexTableKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    ApolloSubredditIndexOverlayView *overlay = objc_getAssociatedObject(tableView, &kApolloSubredditIndexOverlayKey);
    [overlay removeFromSuperview];
    objc_setAssociatedObject(tableView, &kApolloSubredditIndexOverlayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    NSDictionary *state = objc_getAssociatedObject(tableView, &kApolloSubredditTableNativeStateKey);
    if (state) {
        tableView.separatorInset = [state[@"separatorInset"] UIEdgeInsetsValue];
        tableView.separatorStyle = (UITableViewCellSeparatorStyle)[state[@"separatorStyle"] integerValue];
        tableView.layoutMargins = [state[@"layoutMargins"] UIEdgeInsetsValue];
        id indexColor = state[@"sectionIndexColor"];
        tableView.sectionIndexColor = [indexColor isKindOfClass:[UIColor class]] ? indexColor : nil;
        id indexBackground = state[@"sectionIndexBackgroundColor"];
        tableView.sectionIndexBackgroundColor = [indexBackground isKindOfClass:[UIColor class]] ? indexBackground : nil;
        id indexTracking = state[@"sectionIndexTrackingBackgroundColor"];
        tableView.sectionIndexTrackingBackgroundColor = [indexTracking isKindOfClass:[UIColor class]] ? indexTracking : nil;
    }

    for (UITableViewCell *cell in tableView.visibleCells) {
        ApolloSubredditIndexRestoreCellNativeState(cell);
    }
    for (UIView *header in ApolloSubredditIndexHeadersForTable(tableView)) {
        ApolloSubredditIndexRestoreHeaderNativeChrome(header);
    }

    // The native index is back on screen: give it the theme accent rather
    // than the nil (= Apollo-blue tint) it was captured with.
    ApolloSubredditIndexApplyNativeIndexAccent(tableView);
    ApolloSubredditIndexReloadTablePreservingAnchor(tableView);
}

// Master/dividers changed: re-style or revert every known list, including ones in a
// deselected tab's detached hierarchy (which a window walk would miss). The registry
// holds every RedditListViewController table, recognised or not — a list too short for
// LooksLikeSubredditsTable (under 10 index titles, or no "A" entry) must not take the
// apply branch, or ApplySeparatorInsets strips its separators while InstallOrUpdate
// bails on the structural check and never draws the modern chrome in their place.
// Unrecognised tables fall through to the revert branch, a no-op when nothing was
// ever captured on them.
static void ApolloSubredditIndexApplyEnhancementStateToKnownTables(void) {
    for (UITableView *tableView in sApolloSubredditKnownTables.allObjects) {
        if (ApolloSubredditEnhancementsEnabled() && ApolloSubredditIndexEnsureSubredditTable(tableView)) {
            NSDictionary *anchor = ApolloSubredditIndexCaptureScrollAnchor(tableView);
            ApolloSubredditIndexApplySeparatorInsets(tableView);
            [UIView performWithoutAnimation:^{
                [tableView reloadData];
                [tableView layoutIfNeeded];
                ApolloSubredditIndexInstallOrUpdate(tableView);
                ApolloSubredditIndexRestoreScrollAnchor(tableView, anchor);
            }];
        } else {
            ApolloSubredditIndexRevertTableToNative(tableView);
        }
    }
}

static void ApolloSubredditIndexRefreshHeadersForController(UIViewController *controller) {
    UIView *controllerView = controller.view;
    for (UITableView *tableView in sApolloSubredditKnownTables.allObjects) {
        if (![tableView isDescendantOfView:controllerView]) continue;
        [tableView setNeedsLayout];
        [tableView layoutIfNeeded];
        ApolloSubredditIndexInstallOrUpdate(tableView);
        ApolloSubredditIndexRefreshVisibleRowGeometry(tableView);
        for (UITableViewCell *cell in tableView.visibleCells) {
            ApolloSubredditIndexPrepareCellForDisplay(tableView, cell, [tableView indexPathForCell:cell]);
        }
        for (UIView *header in ApolloSubredditIndexHeadersForTable(tableView)) {
            ApolloSubredditIndexStyleHeaderView(header, tableView);
        }
    }
}

%hook _TtC6Apollo24RedditListViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    ApolloSubredditIndexRefreshHeadersForController((UIViewController *)self);
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    ApolloSubredditIndexRefreshHeadersForController((UIViewController *)self);
    __weak UIViewController *weakController = (UIViewController *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloSubredditIndexRefreshHeadersForController(weakController);
    });
}

- (void)viewWillTransitionToSize:(CGSize)size
       withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    %orig;

    UITableView *ownedTable = nil;
    UIView *controllerView = ((UIViewController *)self).view;
    for (UITableView *tableView in sApolloSubredditKnownTables.allObjects) {
        if ([tableView isDescendantOfView:controllerView]) {
            ownedTable = tableView;
            break;
        }
    }
    if (!ownedTable) return;

    UITableViewCell *firstCell = [ownedTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
    ApolloMetaFeedShortcutsView *shortcuts = objc_getAssociatedObject(firstCell, &kApolloMetaFeedShortcutsViewKey);
    BOOL wasCompact = shortcuts.usesCompactFourUp;
    __weak UITableView *weakTable = ownedTable;
    [coordinator animateAlongsideTransition:nil
                                 completion:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
        UITableView *table = weakTable;
        if (!table) return;
        NSArray<NSNumber *> *indexes = ApolloSubredditIndexVisibleMetaFeedIndexes(table);
        BOOL isCompact = ApolloMetaFeedUsesCompactFourUp(ApolloMetaFeedEffectiveLayout(table, indexes),
            indexes.count, ApolloMetaFeedWidthForCell(table,
                [table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]]));
        if (wasCompact != isCompact) ApolloSubredditIndexReloadTablePreservingAnchor(table);
        ApolloSubredditIndexRefreshHeadersForController(ApolloSubredditIndexOwningViewController(table));
    }];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *recovery = ApolloMetaFeedRecoverStaleRow((id<UITableViewDataSource>)self,
                                                            tableView, indexPath);
    if (recovery) return recovery;
    __unsafe_unretained UITableView *outerTable = sApolloSubredditCellForRowTable;
    sApolloSubredditCellForRowTable = tableView;
    __block UITableViewCell *cell = nil;
    @try {
        // Hide Bars on Scroll lays this table out inside UIKit's bar animation,
        // and Apollo gives each row a new star with an explicit frame at (0, 0).
        // Animated, that frame becomes the animation's target. The row's own
        // (unanimated) layout then puts the star on the right, but UIKit restores
        // the target once the hide commits, and the star stays on top of the name
        // (#1897). Build the row unanimated, the way UIKit lays it out.
        [UIView performWithoutAnimation:^{
            cell = %orig;
        }];
    } @finally {
        sApolloSubredditCellForRowTable = outerTable;
    }
    if (tableView) {
        if (!sApolloSubredditKnownTables) sApolloSubredditKnownTables = [NSHashTable weakObjectsHashTable];
        [sApolloSubredditKnownTables addObject:tableView];
    }
    if (!ApolloSubredditEnhancementsEnabled()) {
        // Master off: strip any enhancement residue from a reused cell before display.
        ApolloSubredditIndexRestoreCellNativeState(cell);
    }
    ApolloSubredditIndexApplyDescriptionPreference(tableView, cell);
    ApolloSubredditIndexApplyMetaFeedShortcuts(tableView, cell, indexPath);
    return cell;
}

- (void)favoriteSubredditButtonTapped:(id)sender {
    UIView *senderView = [sender isKindOfClass:[UIView class]] ? (UIView *)sender : nil;
    UITableViewCell *cell = ApolloSubredditIndexCellForView(senderView);
    UITableView *tableView = ApolloSubredditIndexTableForCell(cell);
    NSString *subredditName = ApolloSubredditIndexCellTitle(cell);
    UIControl *control = [sender isKindOfClass:[UIControl class]] ? (UIControl *)sender : nil;

    ApolloSubredditIndexBeginFavoriteMutation(tableView, subredditName);
    %orig;
    ApolloSubredditIndexEndFavoriteMutation();

    ApolloSubredditIndexScheduleFavoritesRefresh(tableView, cell, subredditName, control);
}

%end

%hook UITableViewCell

- (void)prepareForReuse {
    // Restore only before Apollo's reuse/configuration pass. Replaying the old
    // snapshot afterwards can replace newly themed colors with those from the
    // other display/appearance. Forget it so the next row gets a fresh baseline.
    ApolloSubredditIndexRestoreMetaFeedCell((UITableViewCell *)self);
    ApolloSubredditIndexRestoreCellSelectionChrome((UITableViewCell *)self);
    if (objc_getAssociatedObject(self, &kApolloSubredditCellNativeStateKey)) {
        ApolloSubredditIndexRestoreCellNativeState((UITableViewCell *)self);
        objc_setAssociatedObject(self, &kApolloSubredditCellNativeStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
    objc_setAssociatedObject((UITableViewCell *)self, &kApolloSubredditCellMarginsAppliedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject((UITableViewCell *)self, &kApolloSubredditRowPolishAppliedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject((UITableViewCell *)self, &kApolloSubredditMultiredditChildStyledKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)layoutSubviews {
    %orig;
    Class redditListCellClass = ApolloClassRedditListTableViewCell;
    if (!redditListCellClass || ![(UITableViewCell *)self isMemberOfClass:redditListCellClass]) return;

    UITableView *tableView = ApolloSubredditIndexTableForCell((UITableViewCell *)self);
    // Selection highlight is a bug fix that applies on the subreddit list in every mode (#452).
    if (ApolloSubredditIndexEnsureSelectionTable(tableView)) {
        ApolloSubredditIndexApplyCellSelectionChrome((UITableViewCell *)self, tableView);
    }
    // Star proxy + multireddit child styling are enhancement-only.
    if ([objc_getAssociatedObject(tableView, &kApolloSubredditIndexTableKey) boolValue]) {
        ApolloSubredditIndexInstallStarProxyForCell((UITableViewCell *)self, tableView);
        ApolloSubredditIndexApplyMultiredditChildStyleIfNeeded(tableView, (UITableViewCell *)self, [tableView indexPathForCell:(UITableViewCell *)self]);
    }
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated {
    %orig;
    UITableView *tableView = ApolloSubredditIndexTableForCell((UITableViewCell *)self);
    if (!ApolloSubredditIndexTableAlreadyRecognised(tableView)) return;
    ApolloSubredditIndexApplyModernPressedCellSelectionChrome((UITableViewCell *)self);
    ApolloSubredditIndexSetModernPressOverlayVisible((UITableViewCell *)self, tableView, highlighted || ((UITableViewCell *)self).selected, animated);
    if (highlighted) {
        __weak UITableViewCell *weakCell = (UITableViewCell *)self;
        dispatch_async(dispatch_get_main_queue(), ^{
            UITableView *strongTable = ApolloSubredditIndexTableForCell(weakCell);
            ApolloSubredditIndexApplyModernPressedCellSelectionChrome(weakCell);
            ApolloSubredditIndexSetModernPressOverlayVisible(weakCell, strongTable, weakCell.highlighted || weakCell.selected, NO);
        });
    }
}

- (void)setSelected:(BOOL)selected animated:(BOOL)animated {
    %orig;
    UITableView *tableView = ApolloSubredditIndexTableForCell((UITableViewCell *)self);
    if (!ApolloSubredditIndexTableAlreadyRecognised(tableView)) return;
    ApolloSubredditIndexApplyModernPressedCellSelectionChrome((UITableViewCell *)self);
    ApolloSubredditIndexSetModernPressOverlayVisible((UITableViewCell *)self, tableView, selected || ((UITableViewCell *)self).highlighted, animated);
    if (selected) {
        __weak UITableViewCell *weakCell = (UITableViewCell *)self;
        dispatch_async(dispatch_get_main_queue(), ^{
            UITableView *strongTable = ApolloSubredditIndexTableForCell(weakCell);
            ApolloSubredditIndexApplyModernPressedCellSelectionChrome(weakCell);
            ApolloSubredditIndexSetModernPressOverlayVisible(weakCell, strongTable, weakCell.highlighted || weakCell.selected, NO);
        });
    }
}

- (void)setEditing:(BOOL)editing animated:(BOOL)animated {
    %orig;
    Class redditListCellClass = ApolloClassRedditListTableViewCell;
    if (!redditListCellClass || ![(UITableViewCell *)self isMemberOfClass:redditListCellClass]) return;

    UITableView *tableView = ApolloSubredditIndexTableForCell((UITableViewCell *)self);
    if (ApolloSubredditIndexEnsureSelectionTable(tableView)) {
        ApolloSubredditIndexApplyCellSelectionChrome((UITableViewCell *)self, tableView);
    }
    if ([objc_getAssociatedObject(tableView, &kApolloSubredditIndexTableKey) boolValue]) {
        ApolloSubredditIndexInstallStarProxyForCell((UITableViewCell *)self, tableView);
    }
}

%end

static UIStackView *ApolloSubredditIndexRedditListMainStackView(UITableViewCell *cell) {
    if (![cell isMemberOfClass:ApolloClassRedditListTableViewCell]) return nil;
    static Ivar mainStackIvar = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = ApolloClassRedditListTableViewCell;
        if (cls) mainStackIvar = class_getInstanceVariable(cls, "mainStackView");
    });
    if (!mainStackIvar) return nil;
    id value = object_getIvar(cell, mainStackIvar);
    return [value isKindOfClass:[UIStackView class]] ? (UIStackView *)value : nil;
}

// Undo every master-gated cell mutation from the captured native state: star proxy,
// widened margins/insets, stack spacing, and the multireddit child recolor. The #452
// selection chrome is deliberately left alone — it applies in classic mode too.
// Idempotent, so it can run on every classic-mode display pass of a reused cell.
static void ApolloSubredditIndexRestoreCellNativeState(UITableViewCell *cell) {
    if (!cell) return;
    ApolloSubredditIndexRemoveStarProxyFromCell(cell);

    NSDictionary *state = objc_getAssociatedObject(cell, &kApolloSubredditCellNativeStateKey);
    if (state) {
        cell.separatorInset = [state[@"separatorInset"] UIEdgeInsetsValue];
        cell.layoutMargins = [state[@"layoutMargins"] UIEdgeInsetsValue];
        cell.contentView.layoutMargins = [state[@"contentMargins"] UIEdgeInsetsValue];
        id cellBackground = state[@"cellBackgroundColor"];
        cell.backgroundColor = ApolloSubredditIndexRestoredSurfaceColor(cellBackground, NO);
        id contentBackground = state[@"contentBackgroundColor"];
        cell.contentView.backgroundColor = ApolloSubredditIndexRestoredSurfaceColor(contentBackground, NO);
        cell.opaque = [state[@"cellOpaque"] boolValue];
        cell.insetsLayoutMarginsFromSafeArea = [state[@"cellSafeMargins"] boolValue];
        cell.contentView.insetsLayoutMarginsFromSafeArea = [state[@"contentSafeMargins"] boolValue];
        cell.preservesSuperviewLayoutMargins = [state[@"cellPreservesMargins"] boolValue];
        cell.contentView.preservesSuperviewLayoutMargins = [state[@"contentPreservesMargins"] boolValue];

        NSNumber *stackSpacing = state[@"stackSpacing"];
        if (stackSpacing) {
            UIStackView *mainStack = ApolloSubredditIndexRedditListMainStackView(cell);
            if (mainStack) mainStack.spacing = stackSpacing.doubleValue;
        }

        id lineColor = state[@"multiredditLineColor"];
        if ([lineColor isKindOfClass:[UIColor class]]) {
            UIView *lineView = ApolloSubredditIndexMultiredditChildLineView(cell);
            lineView.backgroundColor = lineColor;
            lineView.layer.backgroundColor = ((UIColor *)lineColor).CGColor;
        }
    }

    // Restoration is one-shot; a later enable must capture fresh native state.
    objc_setAssociatedObject(cell, &kApolloSubredditCellNativeStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kApolloSubredditCellMarginsAppliedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kApolloSubredditRowPolishAppliedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kApolloSubredditMultiredditChildStyledKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [cell setNeedsLayout];
}

static void ApolloSubredditIndexApplyRedditListCellPolishOnce(UITableViewCell *cell, BOOL skipLeadingMarginClamp) {
    if ([objc_getAssociatedObject(cell, &kApolloSubredditRowPolishAppliedKey) boolValue]) return;
    NSMutableDictionary *nativeState = ApolloSubredditIndexCaptureCellNativeState(cell);

    if (!skipLeadingMarginClamp) {
        UIEdgeInsets margins = cell.contentView.layoutMargins;
        if (margins.left < ApolloSubredditRowBalancedLeadingMargin) {
            // Only an inheriting content view reports inherited/safe-area
            // padding in its vertical margins; replace those with the authored
            // values. Once the drawer or closed rail isolates the content view,
            // its current margins ARE the authored ones (copied from the
            // cell). Writing the inheritance-free 0pt back there let a theme
            // reload measure rows at 28pt and then squeeze their content to
            // nothing when the 15pt margins returned.
            if (cell.contentView.preservesSuperviewLayoutMargins
                || cell.contentView.insetsLayoutMarginsFromSafeArea) {
                UIEdgeInsets nativeMargins = [nativeState[@"contentMargins"] UIEdgeInsetsValue];
                margins.top = nativeMargins.top;
                margins.bottom = nativeMargins.bottom;
            }
            margins.left = ApolloSubredditRowBalancedLeadingMargin;
            cell.contentView.layoutMargins = margins;
        }
    }

    UIStackView *mainStack = ApolloSubredditIndexRedditListMainStackView(cell);
    if (mainStack && mainStack.spacing < ApolloSubredditRowIconTextGap) {
        if (nativeState && !nativeState[@"stackSpacing"]) nativeState[@"stackSpacing"] = @(mainStack.spacing);
        mainStack.spacing = ApolloSubredditRowIconTextGap;
    }

    objc_setAssociatedObject(cell, &kApolloSubredditRowPolishAppliedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

%hook _TtC6Apollo27ApolloSubtitleTableViewCell

- (void)layoutSubviews {
    %orig;

    UITableViewCell *cell = (UITableViewCell *)self;
    // Only adjust within the subreddits list — this cell is shared with other screens.
    UITableView *tableView = ApolloSubredditIndexTableForCell(cell);
    if (![objc_getAssociatedObject(tableView, &kApolloSubredditIndexTableKey) boolValue]) return;

    UIImageView *iconView = cell.imageView;
    if (!iconView || !iconView.image) return;

    CGFloat deltaX = ApolloSubredditRowBalancedLeadingMargin - CGRectGetMinX(iconView.frame);
    if (deltaX <= 0.5) return;

    CGRect frame = iconView.frame;
    frame.origin.x += deltaX;
    iconView.frame = frame;

    // Pull labels left by the trim amount so the icon→text gap shrinks
    // to match the tightened gap on custom subreddit rows.
    CGFloat labelDeltaX = deltaX - ApolloSubredditRowStandardIconTextTrim;

    UILabel *textLabel = cell.textLabel;
    if (textLabel) {
        CGRect f = textLabel.frame;
        f.origin.x += labelDeltaX;
        textLabel.frame = f;
    }
    UILabel *detailLabel = cell.detailTextLabel;
    if (detailLabel) {
        CGRect f = detailLabel.frame;
        f.origin.x += labelDeltaX;
        detailLabel.frame = f;
    }
}

%end

%hook UIAlertController

+ (instancetype)alertControllerWithTitle:(NSString *)title
                                  message:(NSString *)message
                           preferredStyle:(UIAlertControllerStyle)preferredStyle {
    BOOL isMetaFeedHideAlert = ([title hasPrefix:@"Hide r/"] ||
                                [title isEqualToString:@"Hide Moderator Row?"]) &&
                               [title hasSuffix:@" Row?"];
    if (isMetaFeedHideAlert &&
        [message containsString:@"Settings tab > General > Hide Subreddits Row"]) {
        message = @"Can be re-enabled at any time in Settings tab > Apollo Reborn > Subreddits > Feed Shortcuts";
    }
    return %orig(title, message, preferredStyle);
}

%end

#if APOLLO_SIM_BUILD
// Sim debug bridge ("indexdiag"): log the section-index state of every known
// subreddit table — what the native index is colored, what we captured, whether
// the overlay is installed — for chasing invisible / mis-colored index letters.
static NSString *ApolloSubredditIndexDebugColor(UIColor *color, UITraitCollection *traits) {
    if (!color) return @"nil";
    UIColor *resolved = ApolloSubredditIndexResolvedColor(color, traits);
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if ([resolved getRed:&r green:&g blue:&b alpha:&a]) {
        return [NSString stringWithFormat:@"rgba(%.2f,%.2f,%.2f,%.2f)", r, g, b, a];
    }
    return resolved.description;
}

void ApolloSubredditIndexDebugDescribeTables(void);
void ApolloSubredditIndexDebugDescribeTables(void) {
    NSArray<UITableView *> *tables = sApolloSubredditKnownTables.allObjects;
    ApolloLog(@"[SubredditIndex][diag] enhancements=%d modern=%d knownTables=%lu accent=%@",
              ApolloSubredditEnhancementsEnabled(), sModernSubredditDividers, (unsigned long)tables.count,
              // TODO: Modernization - no view is in scope for the global accent line; resolve
              // against the first known table (nil when none are tracked yet).
              ApolloSubredditIndexDebugColor(ApolloThemeAccentColor(), tables.firstObject.traitCollection));
    for (UITableView *tableView in tables) {
        UITraitCollection *traits = tableView.traitCollection;
        UIView *indexView = nil;
        for (UIView *subview in tableView.subviews) {
            if ([NSStringFromClass(subview.class) rangeOfString:@"TableViewIndex"].location != NSNotFound) {
                indexView = subview;
                break;
            }
        }
        ApolloSubredditIndexOverlayView *overlay = objc_getAssociatedObject(tableView, &kApolloSubredditIndexOverlayKey);
        UIViewController *owner = ApolloSubredditIndexOwningViewController(tableView);
        ApolloLog(@"[SubredditIndex][geometry] table=%@ container=%@ owner=%@ view=%@ nav=%@", NSStringFromCGRect(tableView.frame), NSStringFromCGRect(tableView.superview.frame), NSStringFromClass(owner.class), NSStringFromCGRect(owner.view.frame), NSStringFromCGRect(owner.navigationController.view.frame));
        NSDictionary *state = objc_getAssociatedObject(tableView, &kApolloSubredditTableNativeStateKey);
        id capturedIndexColor = state[@"sectionIndexColor"];
        ApolloLog(@"[SubredditIndex][diag] table=%p window=%d recognised=%d titles=%lu tint=%@ indexColor=%@ indexBg=%@ indexTracking=%@ captured=%@ capturedIndexColor=%@ indexView=%@ overlay=%@",
                  tableView, tableView.window != nil,
                  [objc_getAssociatedObject(tableView, &kApolloSubredditIndexTableKey) boolValue],
                  (unsigned long)ApolloSubredditIndexTitlesForTable(tableView).count,
                  ApolloSubredditIndexDebugColor(tableView.tintColor, traits),
                  ApolloSubredditIndexDebugColor(tableView.sectionIndexColor, traits),
                  ApolloSubredditIndexDebugColor(tableView.sectionIndexBackgroundColor, traits),
                  ApolloSubredditIndexDebugColor(tableView.sectionIndexTrackingBackgroundColor, traits),
                  state ? @"yes" : @"no",
                  [capturedIndexColor isKindOfClass:[UIColor class]] ? ApolloSubredditIndexDebugColor(capturedIndexColor, traits) : (capturedIndexColor ? @"null" : @"absent"),
                  indexView ? [NSString stringWithFormat:@"%@ frame=%@ hidden=%d alpha=%.2f", NSStringFromClass(indexView.class), NSStringFromCGRect(indexView.frame), indexView.hidden, indexView.alpha] : @"none",
                  overlay ? [NSString stringWithFormat:@"frame=%@ superview=%@ labels=%lu", NSStringFromCGRect(overlay.frame), NSStringFromClass(overlay.superview.class), (unsigned long)overlay.labels.count] : @"none");
        ApolloLog(@"[SubredditIndex][diag]   table margins=%@ separatorInset=%@ capturedMargins=%@ capturedSeparatorInset=%@",
                  NSStringFromUIEdgeInsets(tableView.layoutMargins), NSStringFromUIEdgeInsets(tableView.separatorInset),
                  state[@"layoutMargins"] ? NSStringFromUIEdgeInsets([state[@"layoutMargins"] UIEdgeInsetsValue]) : @"-",
                  state[@"separatorInset"] ? NSStringFromUIEdgeInsets([state[@"separatorInset"] UIEdgeInsetsValue]) : @"-");
        NSUInteger logged = 0;
        for (UITableViewCell *cell in tableView.visibleCells) {
            UIControl *star = ApolloSubredditIndexFindStarControlInView(cell, cell);
            if (!star) continue;
            NSDictionary *cellState = objc_getAssociatedObject(cell, &kApolloSubredditCellNativeStateKey);
            CGRect starFrame = [cell convertRect:star.bounds fromView:star];
            ApolloLog(@"[SubredditIndex][diag]   cell=%@ preserves=%d margins=%@ separatorInset=%@ contentMargins=%@ capturedMargins=%@ capturedSeparatorInset=%@ marginsApplied=%d starX=%.1f cellW=%.1f",
                      ApolloSubredditIndexCellTitle(cell), cell.preservesSuperviewLayoutMargins,
                      NSStringFromUIEdgeInsets(cell.layoutMargins), NSStringFromUIEdgeInsets(cell.separatorInset),
                      NSStringFromUIEdgeInsets(cell.contentView.layoutMargins),
                      cellState[@"layoutMargins"] ? NSStringFromUIEdgeInsets([cellState[@"layoutMargins"] UIEdgeInsetsValue]) : @"-",
                      cellState[@"separatorInset"] ? NSStringFromUIEdgeInsets([cellState[@"separatorInset"] UIEdgeInsetsValue]) : @"-",
                      [objc_getAssociatedObject(cell, &kApolloSubredditCellMarginsAppliedKey) boolValue],
                      CGRectGetMinX(starFrame), CGRectGetWidth(cell.bounds));
            if (++logged >= 3) break;
        }
    }
}
#endif

%ctor {
    ApolloSubredditIndexInstallHeaderHook();
    ApolloSubredditIndexInstallCellDisplayHook();
    ApolloSubredditIndexInstallRowHeightHook();
    ApolloSubredditIndexInstallHeaderHeightHook();
    ApolloSubredditIndexInstallHeaderLayoutHook();
    ApolloSubredditIndexInstallHeaderSetFrameHook();
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloModernSubredditDividersChangedNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *notification) {
        ApolloSubredditIndexApplyEnhancementStateToKnownTables();
        ApolloLog(@"[SubredditIndex] enhancement-state-changed enhancements=%d modern=%d tables=%lu",
                  ApolloSubredditEnhancementsEnabled(),
                  sModernSubredditDividers,
                  (unsigned long)sApolloSubredditKnownTables.allObjects.count);
    }];
    // The rail's multireddits arrived or went: the drawer beside it shows its
    // Multireddits section again, or hides it (ApolloSubredditIndexSectionIsOnRail).
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloMultiredditsCapturedNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *notification) {
        BOOL listed = ApolloActiveAccountMultiredditCount() > 0;
        for (UITableView *tableView in sApolloSubredditKnownTables.allObjects) {
            NSArray<NSNumber *> *cached = objc_getAssociatedObject(tableView, &kApolloSubredditRailSectionsKey);
            if (cached.count == 4 && cached[3].boolValue != listed) [tableView reloadData];
        }
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloHideSubredditListDescriptionsChangedNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *notification) {
        ApolloSubredditIndexReloadKnownTables();
        ApolloLog(@"[SubredditIndex] feed-descriptions-changed hide=%d tables=%lu",
                  sHideSubredditListDescriptions,
                  (unsigned long)sApolloSubredditKnownTables.allObjects.count);
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloFeedShortcutsChangedNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *notification) {
        ApolloSubredditIndexReloadKnownTables();
        dispatch_async(dispatch_get_main_queue(), ^{
            for (UITableView *tableView in sApolloSubredditKnownTables.allObjects) {
                if (!tableView.window) continue;
                ApolloSubredditIndexInstallOrUpdate(tableView);
            }
        });
        ApolloLog(@"[SubredditIndex] feed-shortcuts-changed tables=%lu",
                  (unsigned long)sApolloSubredditKnownTables.allObjects.count);
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIContentSizeCategoryDidChangeNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *notification) {
        ApolloSubredditIndexApplyEnhancementStateToKnownTables();
        ApolloLog(@"[SubredditIndex] content-size-category-changed category=%@",
                  UIApplication.sharedApplication.preferredContentSizeCategory);
    }];
    ApolloLog(@"[SubredditIndex] polish active modernDividers=%d", sModernSubredditDividers);

    // Hooks install after the setup above, as the generated ungrouped
    // initializer did before the native-index hooks became a guarded group.
    %init;
    Class nativeIndexClass = objc_getClass("UITableViewIndex");
    if (ApolloNativeIndexHooksAreCompatible(nativeIndexClass)) {
        %init(ApolloNativeIndexHooks, UITableViewIndex = nativeIndexClass);
    } else {
        ApolloLog(@"[SubredditIndex] native index hooks skipped: UITableViewIndex or "
                  @"-_updateSectionForTouch:withEvent: missing or incompatible");
    }
}
