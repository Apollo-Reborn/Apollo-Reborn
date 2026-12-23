#import "settings/ApolloEditorToolbarSettingsViewController.h"

#import <objc/runtime.h>

#import "ApolloCommon.h"
#import "ApolloComposerGlassToolbar.h"
#import "ApolloEditorToolbar.h"
#import "ApolloEditorToolbarLayout.h"
#import "ApolloReorderItemCell.h"
#import "ApolloSettingsPinnedPreview.h"
#import "ApolloThemeRuntime.h"
#import "UserDefaultConstants.h"

static NSString *const kApolloETRowPreview = @"preview";
static NSString *const kApolloETRowReset = @"reset";
static NSString *const kApolloETRowEmptyToolbar = @"empty.toolbar";
static NSString *const kApolloETRowEmptyMenu = @"empty.menu";
static NSString *const kApolloETItemRowPrefix = @"item.";

// ••• isn't in the catalogue: it can't be moved or hidden.
static NSString *const kApolloETMoreButton = @"more";

static BOOL ApolloETUsesStrip(void) {
    if (@available(iOS 26.0, *)) return IsLiquidGlass();
    return NO;
}

// The list's icons, all in one box, so the rows' separators line up.
static UIImage *ApolloETListIcon(NSString *itemID) {
    UIImage *icon = ApolloEditorToolbarIcon(itemID);
    CGSize box = CGSizeMake(28.0, 28.0);
    UIImage *boxed = [[[UIGraphicsImageRenderer alloc] initWithSize:box] imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        [icon drawAtPoint:CGPointMake((box.width - icon.size.width) / 2.0, (box.height - icon.size.height) / 2.0)];
    }];
    return [boxed imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

#pragma mark - Preview

static const CGFloat kApolloETPreviewHeight = 116.0;
static const CGFloat kApolloETPreviewTextInset = 16.0;
// The glass strip's own metrics (ApolloComposerGlassToolbar.xm).
static const CGFloat kApolloETStripHeight = 44.0;
static const CGFloat kApolloETStripStep = 50.0;
static const CGFloat kApolloETStripInset = 6.0;

// The toolbar under an empty text field, laid out like the real one. The glass
// strip scrolls like the real one too; the classic row is drawn as wide as the
// screen and scaled to the card.
@interface ApolloETPreviewView : UIView
@property (nonatomic, strong) UIColor *accentColor;
@property (nonatomic) CGFloat screenWidth;
// The glass strip, nil on classic.
@property (nonatomic, strong, readonly) UIScrollView *strip;
- (void)refreshAnimated:(BOOL)animated;
@end

@implementation ApolloETPreviewView {
    UIView *_caret;
    UILabel *_placeholder;
    UIView *_separator;
    UIVisualEffectView *_glass;
    UIView *_row;
    NSMutableDictionary<NSString *, UIImageView *> *_icons;
    NSArray<NSString *> *_shownIDs;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _icons = [NSMutableDictionary dictionary];
    _shownIDs = @[];
    _caret = [UIView new];
    _caret.layer.cornerRadius = 1.0;
    [self addSubview:_caret];
    _placeholder = [UILabel new];
    _placeholder.text = @"Your comment";
    _placeholder.font = [UIFont systemFontOfSize:16.0];
    _placeholder.textColor = UIColor.tertiaryLabelColor;
    [self addSubview:_placeholder];
    if (ApolloETUsesStrip()) {
        if (@available(iOS 26.0, *)) {
            _glass = [[UIVisualEffectView alloc] initWithEffect:[UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular]];
            _glass.cornerConfiguration = [UICornerConfiguration capsuleConfiguration];
        }
        _glass.clipsToBounds = YES;
        [self addSubview:_glass];
        _strip = [UIScrollView new];
        _strip.showsHorizontalScrollIndicator = NO;
        _strip.alwaysBounceHorizontal = YES;
        _strip.scrollsToTop = NO;
        _strip.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        _strip.contentInset = UIEdgeInsetsMake(0.0, kApolloETStripInset, 0.0, kApolloETStripInset);
        _strip.contentOffset = CGPointMake(-kApolloETStripInset, 0.0);
        // The glass clips its content to a plain rectangle; cut buttons that
        // slide out at the ends along its round ones.
        _strip.layer.cornerRadius = kApolloETStripHeight / 2.0;
        [_glass.contentView addSubview:_strip];
    } else {
        _separator = [UIView new];
        _separator.backgroundColor = UIColor.separatorColor;
        [self addSubview:_separator];
        _row = [UIView new];
        [self addSubview:_row];
    }
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitImage;
    return self;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window && _strip) ApolloComposerGlassToolbarKeepPreviewDrags(_strip);
}

- (void)setAccentColor:(UIColor *)accentColor {
    _accentColor = accentColor;
    _caret.backgroundColor = accentColor;
    for (UIImageView *icon in _icons.allValues) icon.tintColor = [self iconColor];
}

// The strip's icons are plain black or white, the classic row's the accent.
- (UIColor *)iconColor {
    return _strip ? UIColor.labelColor : self.accentColor;
}

- (UIImageView *)iconForID:(NSString *)itemID {
    UIImageView *icon = _icons[itemID];
    if (icon) return icon;
    UIImage *image = [itemID isEqualToString:kApolloETMoreButton]
        ? ApolloComposerGlassFittedIcon([UIImage imageNamed:@"option-more"]) : ApolloEditorToolbarIcon(itemID);
    icon = [[UIImageView alloc] initWithImage:image];
    icon.contentMode = UIViewContentModeCenter;
    icon.tintColor = [self iconColor];
    icon.alpha = 0.0;
    _icons[itemID] = icon;
    [(_strip ?: _row) addSubview:icon];
    return icon;
}

- (void)refreshAnimated:(BOOL)animated {
    NSArray<NSString *> *offered = ApolloEditorToolbarOfferedItemIDs();
    if (_strip) {
        _shownIDs = ApolloEditorToolbarArrange(offered);
    } else {
        NSArray<NSString *> *row = nil, *menu = nil;
        ApolloEditorToolbarSplit(offered, ApolloEditorToolbarSlotsForWidth(self.screenWidth), &row, &menu);
        _shownIDs = menu.count > 0 ? [row arrayByAddingObject:kApolloETMoreButton] : row;
    }
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (NSString *itemID in _shownIDs) {
        [titles addObject:ApolloEditorToolbarItemWithID(itemID).title ?: @"More actions"];
        // A button that comes in fades in where it belongs instead of flying there.
        if (!_icons[itemID]) [self iconForID:itemID].frame = [self frameForShownIndex:[_shownIDs indexOfObject:itemID]];
    }
    self.accessibilityLabel = titles.count > 0
        ? [@"Toolbar preview: " stringByAppendingString:[titles componentsJoinedByString:@", "]] : @"Toolbar preview: no buttons";

    void (^changes)(void) = ^{
        for (NSString *itemID in self->_icons) self->_icons[itemID].alpha = [self->_shownIDs containsObject:itemID] ? 1.0 : 0.0;
        [self setNeedsLayout];
        [self layoutIfNeeded];
    };
    if (animated && self.window && !UIAccessibilityIsReduceMotionEnabled()) {
        [UIView animateWithDuration:0.3 delay:0.0 usingSpringWithDamping:0.9 initialSpringVelocity:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:changes completion:nil];
    } else {
        changes();
    }
}

- (CGRect)frameForShownIndex:(NSUInteger)index {
    if (_strip) return CGRectMake(kApolloETStripStep * (CGFloat)index, 0.0, kApolloETStripHeight, kApolloETStripHeight);
    BOOL more = [_shownIDs.lastObject isEqualToString:kApolloETMoreButton];
    CGFloat offset = ApolloEditorToolbarSlotOffsets(self.screenWidth, _shownIDs.count, more)[index].doubleValue;
    return CGRectMake(offset, 0.0, 36.0, kApolloETStripHeight);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat lineHeight = ceil(_placeholder.font.lineHeight);
    _caret.frame = CGRectMake(kApolloETPreviewTextInset, 18.0, 2.0, lineHeight);
    _placeholder.frame = CGRectMake(kApolloETPreviewTextInset + 5.0, 18.0, width - 2.0 * kApolloETPreviewTextInset - 28.0, lineHeight);

    for (NSUInteger i = 0; i < _shownIDs.count; i++) _icons[_shownIDs[i]].frame = [self frameForShownIndex:i];
    if (_strip) {
        CGFloat content = _shownIDs.count > 0 ? kApolloETStripStep * (CGFloat)_shownIDs.count - (kApolloETStripStep - kApolloETStripHeight) : 0.0;
        CGFloat available = width - 2.0 * 12.0;
        CGFloat capsule = MIN(available, content + 2.0 * kApolloETStripInset);
        _glass.frame = CGRectMake(floor((width - capsule) / 2.0), CGRectGetHeight(self.bounds) - 12.0 - kApolloETStripHeight, capsule, kApolloETStripHeight);
        _glass.alpha = _shownIDs.count > 0 ? 1.0 : 0.0;
        _strip.frame = _glass.contentView.bounds;
        _strip.contentSize = CGSizeMake(content, kApolloETStripHeight);
    } else {
        CGFloat scale = self.screenWidth > 0.0 ? MIN(1.0, width / self.screenWidth) : 1.0;
        CGFloat top = CGRectGetHeight(self.bounds) - 52.0;
        CGFloat hairline = 1.0 / MAX(1.0, self.traitCollection.displayScale);
        _separator.frame = CGRectMake(0.0, top, width, hairline);
        _row.bounds = CGRectMake(0.0, 0.0, self.screenWidth, kApolloETStripHeight);
        _row.center = CGPointMake(width / 2.0, top + 26.0);
        _row.transform = CGAffineTransformMakeScale(scale, scale);
    }
}

@end

#pragma mark - The screen

@interface ApolloEditorToolbarSettingsViewController () <UITableViewDragDelegate, UITableViewDropDelegate>
@property (nonatomic, strong) ApolloPinnedPreviewHost *previewHost;
@property (nonatomic, strong) ApolloReorderItemCell *measuringCell;
// Whether a section has no button and shows the line saying so. Worked out
// between drags only: UIKit counts the rows itself while it commits a drop.
@property (nonatomic) BOOL toolbarEmpty;
@property (nonatomic) BOOL menuEmpty;
@end

@implementation ApolloEditorToolbarSettingsViewController

- (void)viewDidLoad {
    [self updateEmptySections];
    [super viewDidLoad];
    self.title = @"Customize Editor Toolbar";
    // Touch and hold an item row to drag it (see "Reordering").
    self.tableView.dragInteractionEnabled = YES;
    self.tableView.dragDelegate = self;
    self.tableView.dropDelegate = self;

    if (![self.tableView isKindOfClass:[ApolloPinnedPreviewTableView class]]) {
        object_setClass(self.tableView, [ApolloPinnedPreviewTableView class]);
    }
    ApolloPinnedPreviewHost *host = [[ApolloPinnedPreviewHost alloc] initWithFrame:CGRectZero];
    ApolloETPreviewView *preview = [[ApolloETPreviewView alloc] initWithFrame:CGRectZero];
    host.contentView = preview;
    host.slidingView = preview.strip;
    __weak __typeof(self) weakSelf = self;
    host.spacerIndexPath = ^NSIndexPath * { return [weakSelf indexPathForRowID:kApolloETRowPreview]; };
    host.cardWidthDidChange = ^(__unused CGFloat width) {
        [weakSelf refreshPreviewAnimated:NO];
        // The table's first pass gives the section titles too little room; an
        // update settles them now rather than under the first tap.
        [weakSelf reloadRowWithID:kApolloETRowPreview];
    };
    host.pinned = [NSUserDefaults.standardUserDefaults boolForKey:UDKeyEditorToolbarPreviewPinned];
    host.pinDidChange = ^(BOOL isPinned) {
        [NSUserDefaults.standardUserDefaults setBool:isPinned forKey:UDKeyEditorToolbarPreviewPinned];
        // Slide the card into (or out of) its pinned spot.
        UITableView *table = weakSelf.tableView;
        [table setNeedsLayout];
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0
                            options:UIViewAnimationOptionBeginFromCurrentState
                         animations:^{ [table layoutIfNeeded]; }
                         completion:nil];
    };
    self.previewHost = host;
    ApolloPinnedPreviewAttachHost(self.tableView, host);
    [self applyThemeToPreview];
    [self refreshPreviewAnimated:NO];
}

#pragma mark - Preview

- (ApolloETPreviewView *)previewView {
    return (ApolloETPreviewView *)self.previewHost.contentView;
}

- (void)refreshPreviewAnimated:(BOOL)animated {
    // The editor is as wide as the screen; this screen can be a column of it.
    self.previewView.screenWidth = CGRectGetWidth((self.view.window ?: self.view).bounds);
    [self.previewView refreshAnimated:animated];
}

- (void)applyThemeToPreview {
    ApolloPinnedPreviewHost *host = self.previewHost;
    if (!host) return;
    host.card.backgroundColor = [self apollo_themeCellBackgroundColor];
    host.card.layer.cornerRadius = ApolloPinnedPreviewSectionCornerRadius(self.tableView);
    UIColor *tableBackground = self.tableView.backgroundColor;
    UIColor *resolved = [tableBackground resolvedColorWithTraitCollection:self.tableView.traitCollection];
    host.backdropColor = !resolved || CGColorGetAlpha(resolved.CGColor) < 0.99 ? UIColor.systemGroupedBackgroundColor : tableBackground;
    host.accentColor = [self accentColor];
    self.previewView.accentColor = [self accentColor];
}

- (UIColor *)accentColor {
    return [self apollo_themeAccentColor] ?: ApolloThemeAccentColor() ?: self.view.tintColor;
}

- (void)apollo_applyTheme {
    [super apollo_applyTheme];
    [self applyThemeToPreview];
}

- (void)apollo_applyThemeToCell:(UITableViewCell *)cell {
    if ([cell isKindOfClass:[ApolloPinnedPreviewSpacerCell class]]) {
        ApolloPinnedPreviewClearSpacerCell(cell);
        return;
    }
    [super apollo_applyThemeToCell:cell];
}

#pragma mark - Form

// The buttons of one section, in order. The strip has only the first.
- (NSArray<NSString *> *)itemIDsInMenu:(BOOL)menu {
    NSArray<NSString *> *offered = ApolloEditorToolbarOfferedItemIDs();
    NSMutableArray<NSString *> *itemIDs = [NSMutableArray array];
    for (NSString *itemID in ApolloEditorToolbarOrder()) {
        BOOL inMenu = !ApolloETUsesStrip() && ApolloEditorToolbarItemIsInMenu(itemID);
        if (inMenu == menu && [offered containsObject:itemID]) [itemIDs addObject:itemID];
    }
    return itemIDs;
}

- (void)updateEmptySections {
    self.toolbarEmpty = [self itemIDsInMenu:NO].count == 0;
    self.menuEmpty = [self itemIDsInMenu:YES].count == 0;
}

- (NSArray<ApolloSettingsRow *> *)itemRowsInMenu:(BOOL)menu {
    __weak __typeof(self) weakSelf = self;
    NSMutableArray<ApolloSettingsRow *> *rows = [NSMutableArray array];
    ApolloSettingsRow *empty =
        [ApolloSettingsRow customRowWithID:menu ? kApolloETRowEmptyMenu : kApolloETRowEmptyToolbar
                                      cell:^UITableViewCell *(UITableView *tableView, __unused ApolloSettingsRow *row) {
            static NSString *const reuseID = @"Cell_EditorToolbarEmpty";
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID]
                ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseID];
            cell.textLabel.text = @"Drag a button here";
            cell.textLabel.enabled = NO;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
                                  onSelect:nil];
    empty.visible = ^BOOL { return menu ? weakSelf.menuEmpty : weakSelf.toolbarEmpty; };
    [rows addObject:empty];
    for (NSString *itemID in [self itemIDsInMenu:menu]) {
        ApolloSettingsRow *row =
            [ApolloSettingsRow customRowWithID:[kApolloETItemRowPrefix stringByAppendingString:itemID]
                                          cell:^UITableViewCell *(UITableView *tableView, __unused ApolloSettingsRow *r) {
                static NSString *const reuseID = @"Cell_EditorToolbarItem";
                ApolloReorderItemCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID]
                    ?: [[ApolloReorderItemCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuseID];
                [weakSelf configureCell:cell forItemID:itemID];
                return cell;
            }
                                      onSelect:^{ [weakSelf toggleItemID:itemID]; }];
        // Exact, never UIKit's estimate: rows above the screen settling from
        // the estimate make the list jump during an update.
        row.height = ^CGFloat { return [weakSelf itemRowHeight]; };
        [rows addObject:row];
    }
    return rows;
}

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak __typeof(self) weakSelf = self;
    // The transparent slot the preview card sits on.
    ApolloSettingsRow *preview =
        [ApolloSettingsRow customRowWithID:kApolloETRowPreview
                                      cell:^UITableViewCell *(__unused UITableView *tableView, __unused ApolloSettingsRow *row) {
            ApolloPinnedPreviewSpacerCell *cell =
                [[ApolloPinnedPreviewSpacerCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            ApolloPinnedPreviewClearSpacerCell(cell);
            cell.isAccessibilityElement = NO;
            return cell;
        }
                                  onSelect:nil];
    preview.height = ^CGFloat { return kApolloETPreviewHeight; };

    ApolloSettingsRow *reset = [ApolloSettingsRow buttonRowWithID:kApolloETRowReset
                                                            title:@"Reset Toolbar…"
                                                           action:^{ [weakSelf presentResetSheet]; }];
    reset.enabled = ^BOOL { return ApolloEditorToolbarIsCustomized(); };

    NSMutableArray<ApolloSettingsSection *> *sections = [NSMutableArray array];
    [sections addObject:[ApolloSettingsSection sectionWithTitle:@"Preview" footer:nil rows:@[ preview ]]];
    if (ApolloETUsesStrip()) {
        [sections addObject:[ApolloSettingsSection sectionWithTitle:@"Buttons"
                                                             footer:@"Tap a button to show or hide it. Drag to reorder."
                                                               rows:[self itemRowsInMenu:NO]]];
    } else {
        [sections addObject:[ApolloSettingsSection sectionWithTitle:@"Toolbar"
                                                             footer:@"Tap a button to show or hide it. Drag to reorder, or to move it between the toolbar and the ••• menu."
                                                               rows:[self itemRowsInMenu:NO]]];
        [sections addObject:[ApolloSettingsSection sectionWithTitle:@"••• Menu"
                                                             footer:@"Buttons that don’t fit in the toolbar go to the top of this menu."
                                                               rows:[self itemRowsInMenu:YES]]];
    }
    [sections addObject:[ApolloSettingsSection sectionWithTitle:nil footer:nil rows:@[ reset ]]];
    return sections;
}

- (void)configureCell:(ApolloReorderItemCell *)cell forItemID:(NSString *)itemID {
    BOOL hidden = ApolloEditorToolbarItemIsHidden(itemID);
    cell.itemID = itemID;
    cell.textLabel.text = ApolloEditorToolbarItemWithID(itemID).title;
    cell.imageView.image = ApolloETListIcon(itemID);
    [cell showItemHidden:hidden accent:[self accentColor]];
    if (!hidden) [self apollo_applyPrimaryTextColorToCell:cell];
    cell.accessibilityTraits = UIAccessibilityTraitButton;
    cell.accessibilityValue = hidden ? @"Hidden" : @"Shown";
    cell.accessibilityHint = hidden ? @"Double tap to show it in the toolbar." : @"Double tap to hide it from the toolbar.";
}

// Every item row is one line, so they all share one height.
- (CGFloat)itemRowHeight {
    CGFloat width = CGRectGetWidth(self.tableView.bounds);
    if (width <= 0.0) return UITableViewAutomaticDimension;
    if (!self.measuringCell) {
        self.measuringCell = [[ApolloReorderItemCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        [self configureCell:self.measuringCell forItemID:ApolloEditorToolbarItemBold];
    }
    self.measuringCell.textLabel.font = [UIFont systemFontOfSize:17.0];
    ApolloSettingsApplyCellTypography(self.measuringCell);
    CGFloat height = [self.measuringCell fittedHeightForWidth:width];
    return height > 0.0 ? height : UITableViewAutomaticDimension;
}

#pragma mark - Actions

// Restyles the tapped cell in place, so nothing moves under the finger.
- (void)toggleItemID:(NSString *)itemID {
    ApolloEditorToolbarSetItemHidden(itemID, !ApolloEditorToolbarItemIsHidden(itemID));
    UITableViewCell *cell = [self cellForRowID:[kApolloETItemRowPrefix stringByAppendingString:itemID]];
    if ([cell isKindOfClass:[ApolloReorderItemCell class]]) {
        [UIView animateWithDuration:0.2 animations:^{ [self configureCell:(ApolloReorderItemCell *)cell forItemID:itemID]; }];
    }
    [self reloadRowWithID:kApolloETRowReset];
    [self refreshPreviewAnimated:YES];
}

- (void)presentResetSheet {
    if (self.presentedViewController) return;
    BOOL order = ApolloEditorToolbarHasCustomOrder();
    BOOL hidden = ApolloEditorToolbarHasHiddenItems();
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Reset Toolbar" message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak __typeof(self) weakSelf = self;
    if (order && hidden) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Reset Order Only" style:UIAlertActionStyleDestructive
                                                handler:^(__unused UIAlertAction *action) {
            ApolloEditorToolbarResetOrder();
            [weakSelf layoutWasReset];
        }]];
    }
    NSString *title = order && hidden ? @"Reset Order and Visibility" : (order ? @"Reset Order" : @"Show All Buttons");
    [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *action) {
        ApolloEditorToolbarReset();
        [weakSelf layoutWasReset];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    UITableViewCell *cell = [self cellForRowID:kApolloETRowReset];
    sheet.popoverPresentationController.sourceView = cell ?: self.view;
    sheet.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectZero;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)layoutWasReset {
    [self updateEmptySections];
    [self performUpdateKeepingVisibleRowsInPlace:^{ [self rebuildForm]; }];
    [self refreshPreviewAnimated:YES];
}

#pragma mark - Reordering (drag & drop)

- (NSInteger)toolbarSection {
    return [self indexPathForRowID:kApolloETRowPreview].section + 1;
}

- (NSInteger)lastItemSection {
    return self.toolbarSection + (ApolloETUsesStrip() ? 0 : 1);
}

- (BOOL)sectionShowsEmptyRow:(NSInteger)section {
    return section == self.toolbarSection ? self.toolbarEmpty : self.menuEmpty;
}

- (BOOL)tableView:(__unused UITableView *)tableView canMoveRowAtIndexPath:(NSIndexPath *)indexPath {
    return [[self rowAtIndexPath:indexPath].rowID hasPrefix:kApolloETItemRowPrefix];
}

- (NSIndexPath *)tableView:(UITableView *)tableView targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)sourceIndexPath toProposedIndexPath:(NSIndexPath *)proposedDestinationIndexPath {
    NSInteger section = MIN(MAX(proposedDestinationIndexPath.section, self.toolbarSection), self.lastItemSection);
    NSInteger last = [tableView numberOfRowsInSection:section] - (section == sourceIndexPath.section ? 1 : 0);
    NSInteger row = proposedDestinationIndexPath.section < section ? 0
        : (proposedDestinationIndexPath.section > section ? last : MIN(proposedDestinationIndexPath.row, last));
    // An empty section's line stays first until the drop is over.
    if ([self sectionShowsEmptyRow:section]) row = 1;
    return [NSIndexPath indexPathForRow:row inSection:section];
}

- (void)tableView:(__unused UITableView *)tableView moveRowAtIndexPath:(NSIndexPath *)fromIndexPath toIndexPath:(NSIndexPath *)toIndexPath {
    NSString *rowID = [self rowAtIndexPath:fromIndexPath].rowID;
    if (![rowID hasPrefix:kApolloETItemRowPrefix]) return;
    NSString *itemID = [rowID substringFromIndex:kApolloETItemRowPrefix.length];
    NSMutableArray<NSString *> *toolbar = [[self itemIDsInMenu:NO] mutableCopy];
    NSMutableArray<NSString *> *menu = [[self itemIDsInMenu:YES] mutableCopy];
    [toolbar removeObject:itemID];
    [menu removeObject:itemID];
    NSMutableArray<NSString *> *destination = toIndexPath.section == self.toolbarSection ? toolbar : menu;
    NSInteger index = toIndexPath.row - ([self sectionShowsEmptyRow:toIndexPath.section] ? 1 : 0);
    [destination insertObject:itemID atIndex:(NSUInteger)MIN(MAX(index, 0), (NSInteger)destination.count)];
    if (ApolloETUsesStrip()) ApolloEditorToolbarSetOrder(toolbar);
    else ApolloEditorToolbarSetRowAndMenu(toolbar, menu);
    // UIKit has already moved the cell; a reload here would replace cells under
    // the settling drop. Reset and an emptied section's line follow after it.
    [self refreshFormAfterRowMove];
    [self refreshPreviewAnimated:YES];
}

- (void)tableView:(__unused UITableView *)tableView dropSessionDidEnd:(__unused id<UIDropSession>)session {
    __weak __typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf updateEmptySections];
        [weakSelf visibilityDidChange];
        [weakSelf reloadRowWithID:kApolloETRowReset];
    });
}

- (NSArray<UIDragItem *> *)tableView:(UITableView *)tableView itemsForBeginningDragSession:(__unused id<UIDragSession>)session atIndexPath:(NSIndexPath *)indexPath {
    if (![self tableView:tableView canMoveRowAtIndexPath:indexPath]) return @[];
    UIDragItem *item = [[UIDragItem alloc] initWithItemProvider:[NSItemProvider new]];
    item.localObject = indexPath;
    return @[ item ];
}

- (UITableViewDropProposal *)tableView:(__unused UITableView *)tableView dropSessionDidUpdate:(id<UIDropSession>)session withDestinationIndexPath:(__unused NSIndexPath *)destinationIndexPath {
    // Only item rows lift, so a local session is always ours; wherever the
    // finger is, targetIndexPathForMove… keeps the row among the buttons.
    if (session.localDragSession) {
        return [[UITableViewDropProposal alloc] initWithDropOperation:UIDropOperationMove
                                                               intent:UITableViewDropIntentInsertAtDestinationIndexPath];
    }
    return [[UITableViewDropProposal alloc] initWithDropOperation:UIDropOperationCancel];
}

- (void)tableView:(__unused UITableView *)tableView performDropWithCoordinator:(__unused id<UITableViewDropCoordinator>)coordinator {
    // UIKit commits a reorder through tableView:moveRowAtIndexPath:toIndexPath:
    // before this is called; nothing else can be dropped here.
}

@end
