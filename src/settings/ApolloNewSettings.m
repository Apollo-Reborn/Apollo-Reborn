#import "settings/ApolloNewSettings.h"

#import <objc/runtime.h>

#import "ApolloCommon.h"
#import "ApolloFloatingTabs.h"
#import "ApolloLiquidGlassIconPicker.h"
#import "ApolloSpelling.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"
#import "settings/ApolloSetupPreset.h"

// Rows added in recent updates. Only a brand-new row gets a dot, not a setting
// that changed or was fixed. List one under "Next release" in the same change
// as the row. Preparing a release labels that group with its version and drops
// the group from two releases before, so a dot nobody taps goes away. A path
// names the rows tapped from Settings, ending with the new row. Pass available:
// when the row only shows on some devices, builds or settings, so the trail
// never leads to a row that isn't there.
static NSArray<ApolloNewSetting *> *ApolloNewSettingsListed(void) {
    return @[
        // Next release

        // v4.3.0
        [ApolloNewSetting settingAtPath:@[ @"Apollo Reborn", @"Interface", @"Search Bars" ]
                              available:^BOOL {
                                  if (@available(iOS 26.0, *)) return IsLiquidGlass();
                                  return NO;
                              }],
        [ApolloNewSetting settingAtPath:@[ @"Apollo Reborn", @"Interface", @"Customize Editor Toolbar" ]],
        [ApolloNewSetting settingAtPath:@[ @"Apollo Reborn", @"Language" ]],
        [ApolloNewSetting settingAtPath:@[ @"Appearance", @"Theme Manager", @"Holiday" ]],
        [ApolloNewSetting settingAtPath:@[ @"General", @"Translation", @"Translate Button" ]],
        [ApolloNewSetting settingAtPath:@[ @"Apollo Reborn", @"Posts & Feeds", @"Show Outside Apollo" ]
                              available:^BOOL { return sFloatingPostTabs && ApolloFloatingTabsOutsideSupported(); }],
        [ApolloNewSetting settingAtPath:@[ @"Apollo Reborn", @"Anime Lookup" ]],

        // v4.2.1
        [ApolloNewSetting settingAtPath:@[ @"What's New" ]],
        [ApolloNewSetting settingAtPath:@[ @"Apollo Reborn", @"iPhone Duo", @"Landscape Layout" ]
                              available:^BOOL { return ApolloDeviceIsDuo() && IsLiquidGlass(); }],
        [ApolloNewSetting settingAtPath:@[ @"Apollo Reborn", @"iPhone Duo", @"Link Posts" ]
                              available:^BOOL { return ApolloDeviceIsDuo() && IsLiquidGlass() && sDuoLandscapeLayout == 1; }],
        // App icons: each one's pack screen lists it by name.
        [ApolloNewSetting settingAtPath:@[ @"App Icon", @"Classics", @"Fossil Noel" ]
                              available:^BOOL { return ApolloLiquidGlassIconListed(@"LG-fossil-noel"); }],
        [ApolloNewSetting settingAtPath:@[ @"App Icon", @"Classics", @"Sleigh Ride" ]
                              available:^BOOL { return ApolloLiquidGlassIconListed(@"LG-sleigh-ride"); }],
        [ApolloNewSetting settingAtPath:@[ @"App Icon", @"Classics", @"Polar Lights" ]
                              available:^BOOL { return ApolloLiquidGlassIconListed(@"LG-polar-lights"); }],
        [ApolloNewSetting settingAtPath:@[ @"App Icon", @"Classics", @"North Pole" ]
                              available:^BOOL { return ApolloLiquidGlassIconListed(@"LG-north-pole"); }],
        [ApolloNewSetting settingAtPath:@[ @"App Icon", @"Classics", @"Special Delivery" ]
                              available:^BOOL { return ApolloLiquidGlassIconListed(@"LG-special-delivery"); }],
        [ApolloNewSetting settingAtPath:@[ @"App Icon", @"Helios", @"8-Bit Noel" ]
                              available:^BOOL { return ApolloLiquidGlassIconListed(@"helios-8-bit-noel"); }],
        [ApolloNewSetting settingAtPath:@[ @"App Icon", @"Helios", @"Frostbite" ]
                              available:^BOOL { return ApolloLiquidGlassIconListed(@"helios-frostbite"); }],
        [ApolloNewSetting settingAtPath:@[ @"App Icon", @"Helios", @"Silent Night" ]
                              available:^BOOL { return ApolloLiquidGlassIconListed(@"helios-silent-night"); }],
    ];
}

static NSString *const kApolloNewSettingsDidChange = @"ApolloNewSettingsDidChange";

static NSArray<ApolloNewSetting *> *ApolloNewSettingsAll(void) {
    static NSArray<ApolloNewSetting *> *settings;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<ApolloNewSetting *> *all = [ApolloNewSettingsListed() mutableCopy];
#if APOLLO_SIM_BUILD
        // For testing: APOLLO_NEW_SETTINGS="Apollo Reborn > Interface > Tab Bar Position; General > Translation"
        NSString *paths = NSProcessInfo.processInfo.environment[@"APOLLO_NEW_SETTINGS"];
        for (NSString *entry in [paths componentsSeparatedByString:@";"]) {
            NSMutableArray<NSString *> *path = [NSMutableArray array];
            for (NSString *title in [entry componentsSeparatedByString:@">"]) {
                NSString *trimmed = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if (trimmed.length) [path addObject:trimmed];
            }
            if (path.count) [all addObject:[ApolloNewSetting settingAtPath:path]];
        }
#endif
        settings = [all copy];
    });
    return settings;
}

static NSMutableSet<NSString *> *sApolloNewSettingsSeen;
// Whether any available setting is unseen; recounted after a setting is seen.
// Counted on first use rather than at launch, since `available` may ask UIKit.
static BOOL sApolloNewSettingsUnseenCounted;
static BOOL sApolloNewSettingsHasUnseen;

// Runs after the Setup Assistant's +load has stamped the install state.
__attribute__((constructor)) static void ApolloNewSettingsLoadSeen(void) {
    @autoreleasepool {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSArray *stored = [defaults arrayForKey:UDKeyNewSettingsSeen];
        // Pending only on a new install: an update keeps its earlier state.
        BOOL newInstall = [defaults integerForKey:UDKeySetupAssistantState] == ApolloSetupStatePending;
        NSArray<NSString *> *seen = ApolloNewSettingsSeenAtLaunch(ApolloNewSettingsAll(), stored, newInstall);
        if (!stored || ![stored isEqualToArray:seen]) [defaults setObject:seen forKey:UDKeyNewSettingsSeen];
        sApolloNewSettingsSeen = [NSMutableSet setWithArray:seen];
        ApolloLog(@"[NewSettings] %lu listed, %lu seen%@", (unsigned long)ApolloNewSettingsAll().count,
                  (unsigned long)seen.count, stored ? @"" : (newInstall ? @" (new install)" : @" (first run after an update)"));
    }
}

static BOOL ApolloNewSettingsAnyUnseen(void) {
    if (!sApolloNewSettingsUnseenCounted) {
        sApolloNewSettingsHasUnseen = ApolloNewSettingsHasUnseen(ApolloNewSettingsAll(), sApolloNewSettingsSeen ?: [NSSet set]);
        sApolloNewSettingsUnseenCounted = YES;
    }
    return sApolloNewSettingsHasUnseen;
}

// On the next main-queue turn: the caller may have changed its rows without
// telling its table yet, and visibleCells would then build cells for the new rows.
static void ApolloNewSettingsRedrawSoon(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:kApolloNewSettingsDidChange object:nil];
    });
}

static void ApolloNewSettingsMarkIdentifiersSeen(NSArray<NSString *> *identifiers) {
    if (identifiers.count == 0) return;
    if (!sApolloNewSettingsSeen) sApolloNewSettingsSeen = [NSMutableSet set];
    [sApolloNewSettingsSeen addObjectsFromArray:identifiers];
    NSMutableArray<NSString *> *stored = [NSMutableArray array];
    for (ApolloNewSetting *setting in ApolloNewSettingsAll()) {
        if ([sApolloNewSettingsSeen containsObject:setting.identifier]) [stored addObject:setting.identifier];
    }
    [NSUserDefaults.standardUserDefaults setObject:stored forKey:UDKeyNewSettingsSeen];
    sApolloNewSettingsUnseenCounted = NO;
    ApolloLog(@"[NewSettings] seen: %@", [identifiers componentsJoinedByString:@", "]);
    ApolloNewSettingsRedrawSoon();
}

static void ApolloNewSettingsMarkSeen(NSString *screen, NSString *row) {
    ApolloNewSettingsMarkIdentifiersSeen(ApolloNewSettingsIdentifiersAtRow(ApolloNewSettingsAll(), sApolloNewSettingsSeen ?: [NSSet set],
                                                                           screen, row));
}

#pragma mark - Rows

// Screens titled differently from the row that opens them, by screen title. A
// path names rows, so these screens are matched by their row's title instead.
static NSDictionary<NSString *, NSString *> *ApolloNewSettingsScreenRows(void) {
    static NSDictionary<NSString *, NSString *> *rows;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rows = @{
            @"Marking Read / Hiding": @"Mark Read / Hiding Posts",
            @"Shortcuts": @"Settings Shortcuts",
        };
    });
    return rows;
}

NSString *ApolloNewSettingsScreenTitle(UIViewController *controller) {
    NSString *title = controller.navigationItem.title ?: controller.title;
    if (!title.length) return nil;
    title = ApolloSpellingCanonical(title);
    return ApolloNewSettingsScreenRows()[title] ?: title;
}

static UILabel *ApolloNewSettingsFirstLabel(UIView *view) {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:UILabel.class] && ((UILabel *)subview).text.length) return (UILabel *)subview;
        UILabel *nested = ApolloNewSettingsFirstLabel(subview);
        if (nested) return nested;
    }
    return nil;
}

// The label holding a row's title: UIKit's textLabel, or a custom cell's first label.
static UILabel *ApolloNewSettingsTitleLabel(UITableViewCell *cell) {
    return cell.textLabel.text.length ? cell.textLabel : ApolloNewSettingsFirstLabel(cell.contentView);
}

static UISwitch *ApolloNewSettingsSwitchInView(UIView *view, NSUInteger depth) {
    if ([view isKindOfClass:UISwitch.class]) return (UISwitch *)view;
    if (depth == 0) return nil;
    for (UIView *subview in view.subviews) {
        UISwitch *found = ApolloNewSettingsSwitchInView(subview, depth - 1);
        if (found) return found;
    }
    return nil;
}

#pragma mark - Dot

// Sized like the Home Screen's new-app dot (SpringBoard's SBIconDotLabelAccessoryView):
// circle.fill drawn in an 8 pt box, which leaves a 7 pt circle.
static const CGFloat kApolloNewSettingsDotSize = 8.0;

static UIImage *ApolloNewSettingsDotImage(void) {
    static UIImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        UIImage *symbol = [UIImage systemImageNamed:@"circle.fill"];
        CGRect box = CGRectMake(0.0, 0.0, kApolloNewSettingsDotSize, kApolloNewSettingsDotSize);
        image = [[[UIGraphicsImageRenderer alloc] initWithSize:box.size] imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [symbol drawInRect:box];
        }];
        image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    });
    return image;
}

// Fills the cell and places the dot when the cell lays out, after the cell has
// placed its labels: centered in the margin before the row's icon or title,
// level with the title's first line, so a wrapped title or a subtitle under it
// doesn't pull the dot down.
@interface ApolloNewSettingsDot : UIView
@property (nonatomic, strong) UIView *dot;
@property (nonatomic, weak) UILabel *titleLabel;
// The title of the row it was drawn for; its cell can move on to another row.
@property (nonatomic, copy) NSString *row;
@end

@implementation ApolloNewSettingsDot

+ (instancetype)dotInCell:(UITableViewCell *)cell {
    ApolloNewSettingsDot *host = [[self alloc] initWithFrame:cell.bounds];
    host.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    host.userInteractionEnabled = NO;
    host.isAccessibilityElement = NO;
    UIImageView *dot = [[UIImageView alloc] initWithImage:ApolloNewSettingsDotImage()];
    // iOS's own blue, whatever the theme.
    dot.tintColor = UIColor.systemBlueColor;
    host.dot = dot;
    [host addSubview:dot];
    [cell addSubview:host];
    return host;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UITableViewCell *cell = (UITableViewCell *)self.superview;
    if (![cell isKindOfClass:UITableViewCell.class]) return;
    UIView *content = cell.contentView;
    CGFloat leading = CGRectGetMinX(content.frame) + content.layoutMargins.left;
    CGFloat x = leading / 2.0;
    if (self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
        x = CGRectGetWidth(self.bounds) - (CGRectGetWidth(self.bounds) - CGRectGetMaxX(content.frame) + content.layoutMargins.right) / 2.0;
    }
    CGFloat y = CGRectGetMidY(self.bounds);
    UILabel *label = self.titleLabel;
    if ([label isDescendantOfView:cell] && label.font) {
        // UILabel centers its text vertically in its bounds.
        CGRect text = [label textRectForBounds:label.bounds limitedToNumberOfLines:label.numberOfLines];
        CGFloat firstLine = (CGRectGetHeight(label.bounds) - CGRectGetHeight(text)) / 2.0 + label.font.lineHeight / 2.0;
        y = [label convertPoint:CGPointMake(0.0, firstLine) toView:self].y;
    }
    self.dot.center = CGPointMake(x, y);
}

@end

#pragma mark - Tap

// Sees the first tap on a new setting's row, its switch included, without
// taking the touch from the row.
@interface ApolloNewSettingsTap : UITapGestureRecognizer <UIGestureRecognizerDelegate>
@property (nonatomic, copy) NSString *screen;
@property (nonatomic, copy) NSString *row;
@property (nonatomic, weak) UISwitch *control;
@end

@implementation ApolloNewSettingsTap

- (instancetype)init {
    self = [super initWithTarget:nil action:nil];
    if (!self) return nil;
    [self addTarget:self action:@selector(apollo_tapped)];
    self.delegate = self;
    self.cancelsTouchesInView = NO;
    self.delaysTouchesEnded = NO;
    return self;
}

- (void)watchSwitch:(UISwitch *)control {
    if (control == self.control) return;
    [self.control removeTarget:self action:@selector(apollo_tapped) forControlEvents:UIControlEventValueChanged];
    self.control = control;
    // VoiceOver and dragging the knob change the switch without a tap.
    [control addTarget:self action:@selector(apollo_tapped) forControlEvents:UIControlEventValueChanged];
}

- (void)detach {
    [self.control removeTarget:self action:@selector(apollo_tapped) forControlEvents:UIControlEventValueChanged];
    self.control = nil;
    [self.view removeGestureRecognizer:self];
}

- (void)apollo_tapped {
    if (self.screen && self.row) ApolloNewSettingsMarkSeen(self.screen, self.row);
}

// A touch that stops a scrolling list doesn't select the row, so it doesn't count.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    for (UIView *view = self.view.superview; view; view = view.superview) {
        if ([view isKindOfClass:UIScrollView.class]) {
            UIScrollView *scrollView = (UIScrollView *)view;
            return !scrollView.isDecelerating && !scrollView.isDragging;
        }
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

@end

#pragma mark - Table refresh

// Redraws a table's dots once a setting is seen or the rows shown change, so a
// trail clears or appears on the screens under the open one. Lives as long as
// its table.
@interface ApolloNewSettingsTableWatcher : NSObject
@property (nonatomic, weak) UITableView *table;
@property (nonatomic, copy) NSString *screen;
@property (nonatomic, strong) id observer;
@end

@implementation ApolloNewSettingsTableWatcher

- (void)dealloc {
    if (self.observer) [NSNotificationCenter.defaultCenter removeObserver:self.observer];
}

@end

static char kApolloNewSettingsDotKey;
static char kApolloNewSettingsTapKey;
static char kApolloNewSettingsWatcherKey;

static void ApolloNewSettingsWatchTable(UITableView *table, NSString *screen) {
    ApolloNewSettingsTableWatcher *watcher = objc_getAssociatedObject(table, &kApolloNewSettingsWatcherKey);
    if (watcher) {
        watcher.screen = screen;
        return;
    }
    watcher = [[ApolloNewSettingsTableWatcher alloc] init];
    watcher.table = table;
    watcher.screen = screen;
    __weak ApolloNewSettingsTableWatcher *weakWatcher = watcher;
    watcher.observer = [NSNotificationCenter.defaultCenter addObserverForName:kApolloNewSettingsDidChange object:nil
                                                                        queue:NSOperationQueue.mainQueue
                                                                   usingBlock:^(__unused NSNotification *note) {
        ApolloNewSettingsTableWatcher *strongWatcher = weakWatcher;
        UITableView *watched = strongWatcher.table;
        for (UITableViewCell *cell in watched.visibleCells) {
            ApolloNewSettingsDecorateCell(watched, cell, strongWatcher.screen);
        }
    }];
    objc_setAssociatedObject(table, &kApolloNewSettingsWatcherKey, watcher, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void ApolloNewSettingsDecorateCell(UITableView *table, UITableViewCell *cell, NSString *screen) {
    if (!cell) return;
    // Watched even with no dots yet: a setting whose row follows another
    // setting can become available while the screen is open.
    if (table && screen.length && ApolloNewSettingsAll().count) ApolloNewSettingsWatchTable(table, screen);
    ApolloNewSettingsDot *dot = objc_getAssociatedObject(cell, &kApolloNewSettingsDotKey);
    ApolloNewSettingsTap *tap = objc_getAssociatedObject(cell, &kApolloNewSettingsTapKey);
    ApolloNewSettingsRowMark mark = ApolloNewSettingsRowMarkNone;
    UILabel *titleLabel = nil;
    NSString *row = nil;
    // A cell with a dot needs its title even with nothing unseen, to tell whose dot it is.
    if (screen.length && (dot || ApolloNewSettingsAnyUnseen())) {
        titleLabel = ApolloNewSettingsTitleLabel(cell);
        row = titleLabel.text.length ? ApolloSpellingCanonical(titleLabel.text) : nil;
        if (row) mark = ApolloNewSettingsMarkForRow(ApolloNewSettingsAll(), sApolloNewSettingsSeen ?: [NSSet set], screen, row);
    }

    if (mark == ApolloNewSettingsRowMarkSetting) {
        if (!tap) {
            tap = [[ApolloNewSettingsTap alloc] init];
            objc_setAssociatedObject(cell, &kApolloNewSettingsTapKey, tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (tap.view != cell) [cell addGestureRecognizer:tap];
        tap.screen = screen;
        tap.row = row;
        [tap watchSwitch:ApolloNewSettingsSwitchInView(cell.accessoryView ?: cell.contentView, 3)];
    } else if (tap) {
        [tap detach];
        objc_setAssociatedObject(cell, &kApolloNewSettingsTapKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (mark == ApolloNewSettingsRowMarkNone) {
        if (!dot) return;
        // Only the row the dot was drawn for fades it out. Settings reloads its
        // rows on every return to it, and a reload hands the cells to other rows
        // while they're still in the window: a fade there, or one already
        // running, would show a dot on a row that was never new.
        if (cell.window && row && [row isEqualToString:dot.row]) {
            if (dot.alpha > 0.0) [UIView animateWithDuration:0.25 animations:^{ dot.alpha = 0.0; }];
        } else {
            [dot.layer removeAllAnimations];
            [UIView performWithoutAnimation:^{ dot.alpha = 0.0; }];
        }
        return;
    }

    if (!dot) {
        dot = [ApolloNewSettingsDot dotInCell:cell];
        objc_setAssociatedObject(cell, &kApolloNewSettingsDotKey, dot, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [cell bringSubviewToFront:dot];
    dot.titleLabel = titleLabel;
    dot.row = row;
    [dot setNeedsLayout];
    // A reused cell may still be fading out its previous row's dot.
    [dot.layer removeAllAnimations];
    dot.alpha = 1.0;
}

void ApolloNewSettingsRowsShownChanged(void) {
    sApolloNewSettingsUnseenCounted = NO;
    if (ApolloNewSettingsAll().count == 0) return;
    ApolloNewSettingsRedrawSoon();
}

void ApolloNewSettingsRowSelected(UITableViewCell *cell, NSString *screen) {
    if (!cell || !screen.length || !ApolloNewSettingsAnyUnseen()) return;
    UILabel *titleLabel = ApolloNewSettingsTitleLabel(cell);
    if (titleLabel.text.length) ApolloNewSettingsMarkSeen(screen, ApolloSpellingCanonical(titleLabel.text));
}

#pragma mark - Choices outside tables

// Gap between the dot and the text it marks.
static const CGFloat kApolloNewSettingsLabelDotGap = 3.0;

// A dot just before a label's text, the way the Home Screen marks a new app's
// name. Covers its view and watches for seen settings, since the screens it
// sits in (collection views, card grids) have no table to redraw it.
@interface ApolloNewSettingsLabelDot : UIView
@property (nonatomic, strong) UIImageView *dot;
@property (nonatomic, weak) UILabel *label;
@property (nonatomic, copy) NSString *screen;
@property (nonatomic, copy) NSString *row;
@property (nonatomic, strong) id observer;
@end

@implementation ApolloNewSettingsLabelDot

- (instancetype)initWithView:(UIView *)view {
    self = [super initWithFrame:view.bounds];
    if (!self) return nil;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = NO;
    _dot = [[UIImageView alloc] initWithImage:ApolloNewSettingsDotImage()];
    _dot.tintColor = UIColor.systemBlueColor;
    [self addSubview:_dot];
    __weak ApolloNewSettingsLabelDot *weakSelf = self;
    _observer = [NSNotificationCenter.defaultCenter addObserverForName:kApolloNewSettingsDidChange object:nil
                                                                 queue:NSOperationQueue.mainQueue
                                                            usingBlock:^(__unused NSNotification *note) {
        [weakSelf apollo_update];
    }];
    return self;
}

- (void)dealloc {
    if (_observer) [NSNotificationCenter.defaultCenter removeObserver:_observer];
}

- (BOOL)apollo_marked {
    if (!self.screen.length || !self.row.length || !ApolloNewSettingsAnyUnseen()) return NO;
    return ApolloNewSettingsMarkForRow(ApolloNewSettingsAll(), sApolloNewSettingsSeen ?: [NSSet set],
                                       self.screen, self.row) != ApolloNewSettingsRowMarkNone;
}

- (void)apollo_update {
    if ([self apollo_marked]) {
        [self.layer removeAllAnimations];
        self.alpha = 1.0;
        [self setNeedsLayout];
    } else if (self.alpha > 0.0) {
        if (self.window) {
            [UIView animateWithDuration:0.25 animations:^{ self.alpha = 0.0; }];
        } else {
            self.alpha = 0.0;
        }
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UILabel *label = self.label;
    if (!label.text.length || !label.font || ![label isDescendantOfView:self.superview]) return;
    // The text's span inside the label, from its alignment.
    CGFloat labelWidth = CGRectGetWidth(label.bounds);
    CGFloat textWidth = MIN(ceil([label.text sizeWithAttributes:@{ NSFontAttributeName: label.font }].width), labelWidth);
    BOOL rtl = label.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    NSTextAlignment alignment = label.textAlignment;
    CGFloat start = 0.0;
    if (alignment == NSTextAlignmentCenter) {
        start = (labelWidth - textWidth) / 2.0;
    } else if (alignment == NSTextAlignmentRight || (alignment == NSTextAlignmentNatural && rtl)) {
        start = labelWidth - textWidth;
    }
    CGFloat offset = kApolloNewSettingsLabelDotGap + kApolloNewSettingsDotSize / 2.0;
    CGFloat x = rtl ? start + textWidth + offset : start - offset;
    // Level with the first line; UILabel centers its text vertically.
    CGRect text = [label textRectForBounds:label.bounds limitedToNumberOfLines:label.numberOfLines];
    CGFloat y = (CGRectGetHeight(label.bounds) - CGRectGetHeight(text)) / 2.0 + label.font.lineHeight / 2.0;
    CGPoint center = [label convertPoint:CGPointMake(x, y) toView:self];
    // Kept inside the view: a tile's name can start close to its edge.
    CGFloat half = kApolloNewSettingsDotSize / 2.0 + 1.0;
    center.x = MAX(half, MIN(CGRectGetWidth(self.bounds) - half, center.x));
    self.dot.center = center;
}

@end

static char kApolloNewSettingsLabelDotKey;

void ApolloNewSettingsDecorateLabel(UIView *view, UILabel *label, NSString *screen) {
    if (!view || !label) return;
    ApolloNewSettingsLabelDot *dot = objc_getAssociatedObject(view, &kApolloNewSettingsLabelDotKey);
    NSString *row = label.text.length ? ApolloSpellingCanonical(label.text) : nil;
    if (!dot) {
        // Most views never show one; build it only for a marked choice.
        if (!screen.length || !row || !ApolloNewSettingsAnyUnseen()) return;
        if (ApolloNewSettingsMarkForRow(ApolloNewSettingsAll(), sApolloNewSettingsSeen ?: [NSSet set], screen, row) ==
            ApolloNewSettingsRowMarkNone) return;
        dot = [[ApolloNewSettingsLabelDot alloc] initWithView:view];
        dot.alpha = 0.0;
        [view addSubview:dot];
        objc_setAssociatedObject(view, &kApolloNewSettingsLabelDotKey, dot, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    dot.label = label;
    dot.screen = screen;
    dot.row = row;
    [view bringSubviewToFront:dot];
    // A reused view takes its new choice's state at once, without a fade.
    [dot.layer removeAllAnimations];
    dot.alpha = [dot apollo_marked] ? 1.0 : 0.0;
    [dot setNeedsLayout];
}

void ApolloNewSettingsTitleSelected(NSString *screen, NSString *row) {
    if (!screen.length || !row.length || !ApolloNewSettingsAnyUnseen()) return;
    ApolloNewSettingsMarkSeen(screen, ApolloSpellingCanonical(row));
}

BOOL ApolloNewSettingsTitleIsNew(NSString *screen, NSString *row) {
    if (!screen.length || !row.length || !ApolloNewSettingsAnyUnseen()) return NO;
    return ApolloNewSettingsMarkForRow(ApolloNewSettingsAll(), sApolloNewSettingsSeen ?: [NSSet set],
                                       screen, ApolloSpellingCanonical(row)) == ApolloNewSettingsRowMarkSetting;
}

void ApolloNewSettingsScreenSeen(NSString *screen) {
    if (!screen.length || !ApolloNewSettingsAnyUnseen()) return;
    ApolloNewSettingsMarkIdentifiersSeen(ApolloNewSettingsIdentifiersOnScreen(ApolloNewSettingsAll(), sApolloNewSettingsSeen ?: [NSSet set],
                                                                              screen));
}
