// ApolloEditorToolbar.xm — see ApolloEditorToolbar.h.
//
// Classic bar: Apollo's buttons keep their Auto Layout and move by a transform.
// A hidden one is parked outside the bar rather than set hidden, because the GIF
// button's insertion, the media gating and the tint pass all look for Apollo's
// buttons and skip hidden views. A ••• row the layout puts in the row gets a
// button here, and a row button the layout puts in the menu gets a row there.
//
// With nothing customized none of this runs and the bar is exactly Apollo's.

#import "ApolloEditorToolbar.h"

#import <objc/message.h>
#import <objc/runtime.h>

#import "ApolloActionMenu.h"
#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloComposerGlassToolbar.h"
#import "ApolloEditorToolbarLayout.h"
#import "ApolloNativeActionMenus.h"
#import "ApolloThemeRuntime.h"

// Identifiers ApolloMarkdownToolbarGif gives its GIF button and image gate.
static NSString *const kApolloEditorToolbarGifIdentifier = @"apollo-tweak-gif-button";
static NSString *const kApolloEditorToolbarImageGateIdentifier = @"apollo-tweak-image-gate";
static NSString *const kApolloEditorToolbarButtonIdentifierPrefix = @"apollo-editor-toolbar.";

// Where the row's first button starts and its last one ends, and the buttons'
// size (QuickBarKeyboardView.nib and the GIF button's spacing).
static const CGFloat kApolloEditorToolbarLeadingInset = 17.0;
static const CGFloat kApolloEditorToolbarTrailingInset = 4.0;
static const CGFloat kApolloEditorToolbarSlotWidth = 36.0;
// Apollo's six buttons, the GIF one and •••.
static const NSUInteger kApolloEditorToolbarUsualSlots = 8;
static const CGFloat kApolloEditorToolbarParkedOffset = -10000.0;

static char kApolloEditorToolbarRowKey;
static __weak UIView *sApolloEditorToolbarOpeningBar;
static BOOL sApolloEditorToolbarCapturing;

#pragma mark - Shared with the glass strip

NSString *ApolloEditorToolbarItemIDForControl(UIView *bar, UIControl *control) {
    if (control == ApolloSendObject(bar, @selector(cameraButton))) return ApolloEditorToolbarItemPhoto;
    if (control == ApolloSendObject(bar, @selector(linkButton))) return ApolloEditorToolbarItemLink;
    if (control == ApolloSendObject(bar, @selector(boldButton))) return ApolloEditorToolbarItemBold;
    if (control == ApolloSendObject(bar, @selector(italicsButton))) return ApolloEditorToolbarItemItalic;
    if (control == ApolloSendObject(bar, @selector(subredditButton))) return ApolloEditorToolbarItemSubreddit;
    if (control == ApolloSendObject(bar, @selector(userButton))) return ApolloEditorToolbarItemUser;
    if ([control.accessibilityIdentifier isEqualToString:kApolloEditorToolbarGifIdentifier]) return ApolloEditorToolbarItemGIF;
    return [NSString stringWithFormat:@"control.%@", control.accessibilityIdentifier ?: [NSString stringWithFormat:@"%p", control]];
}

UIImage *ApolloEditorToolbarIcon(NSString *itemID) {
    NSString *assetName = ApolloEditorToolbarItemWithID(itemID).assetName;
    if (assetName) return ApolloComposerGlassFittedIcon([UIImage imageNamed:assetName]);
    return [itemID isEqualToString:ApolloEditorToolbarItemGIF] ? ApolloComposerGlassGIFIcon() : nil;
}

void ApolloEditorToolbarPressControl(UIView *bar, UIControl *control) {
    UIControl *target = control;
    if (control == ApolloSendObject(bar, @selector(cameraButton))) {
        for (UIView *sibling in control.superview.subviews) {
            if ([sibling isKindOfClass:[UIControl class]] &&
                [sibling.accessibilityIdentifier isEqualToString:kApolloEditorToolbarImageGateIdentifier]) target = (UIControl *)sibling;
        }
    }
    [target sendActionsForControlEvents:UIControlEventTouchUpInside];
}

id ApolloEditorToolbarCaptureMoreSheet(UIView *bar, UIView *source) {
    SEL tapped = @selector(moreButtonTapped:);
    if (!bar.window || ![bar respondsToSelector:tapped]) return nil;
    id moreButton = ApolloSendObject(bar, @selector(moreButton)) ?: source;
    sApolloEditorToolbarCapturing = YES;
    @try {
        return ApolloNativeActionMenuCaptureController(source, ^{
            ((void (*)(id, SEL, id))objc_msgSend)(bar, tapped, moreButton);
        });
    } @finally {
        sApolloEditorToolbarCapturing = NO;
    }
}

void ApolloEditorToolbarPerformMoreAction(UIView *bar, UIView *source, NSUInteger actionKind) {
    if (actionKind == NSNotFound) return;
    uint16_t kind = (uint16_t)actionKind;
    id controller = ApolloEditorToolbarCaptureMoreSheet(bar, source);
    if (controller && ApolloNativeActionMenuHasAction(controller, kind)) {
        ApolloNativeActionMenuInvokeAction(controller, kind);
        return;
    }
    // Apollo stopped offering the row in this state: open its whole sheet.
    ApolloLog(@"[EditorToolbar] ••• row %u unavailable, opening the sheet", kind);
    if ([bar respondsToSelector:@selector(moreButtonTapped:)]) {
        ((void (*)(id, SEL, id))objc_msgSend)(bar, @selector(moreButtonTapped:), ApolloSendObject(bar, @selector(moreButton)));
    }
}

#pragma mark - Classic row

// What a customized classic bar carries. The layout can't change under it:
// opening Settings closes the composer first.
@interface ApolloEditorToolbarRow : NSObject
@property (nonatomic, weak) UIView *bar;
// The ••• menu's buttons, as last laid out.
@property (nonatomic, copy) NSArray<NSString *> *menuIDs;
// Buttons for ••• rows the layout puts in the row, by ID.
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIButton *> *addedButtons;
@property (nonatomic, copy) NSString *lastDescription;
- (void)addedButtonTapped:(UIButton *)button;
@end

@implementation ApolloEditorToolbarRow

- (void)addedButtonTapped:(UIButton *)button {
    NSString *itemID = [self.addedButtons allKeysForObject:button].firstObject;
    ApolloEditorToolbarItem *item = itemID ? ApolloEditorToolbarItemWithID(itemID) : nil;
    if (item && self.bar) ApolloEditorToolbarPerformMoreAction(self.bar, button, item.actionKind);
}

@end

static ApolloEditorToolbarRow *ApolloEditorToolbarRowOfBar(UIView *bar) {
    return bar ? objc_getAssociatedObject(bar, &kApolloEditorToolbarRowKey) : nil;
}

static UIView *ApolloEditorToolbarBarContaining(UIView *view) {
    if (!ApolloClassQuickBarKeyboardView) return nil;
    for (UIView *ancestor = view; ancestor; ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:ApolloClassQuickBarKeyboardView]) return ancestor;
    }
    return nil;
}

NSUInteger ApolloEditorToolbarSlotsForWidth(CGFloat width) {
    CGFloat available = width - kApolloEditorToolbarLeadingInset - kApolloEditorToolbarTrailingInset;
    return available > 0.0 ? (NSUInteger)floor(available / kApolloEditorToolbarSlotWidth) : 0;
}

NSArray<NSNumber *> *ApolloEditorToolbarSlotOffsets(CGFloat width, NSUInteger count, BOOL endsWithMore) {
    CGFloat span = width - kApolloEditorToolbarLeadingInset - kApolloEditorToolbarTrailingInset - kApolloEditorToolbarSlotWidth;
    CGFloat usualStep = span / (CGFloat)(kApolloEditorToolbarUsualSlots - 1);
    CGFloat step = count > 1 ? MIN(span / (CGFloat)(count - 1), usualStep) : 0.0;
    NSMutableArray<NSNumber *> *offsets = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) {
        BOOL last = endsWithMore && i + 1 == count;
        [offsets addObject:@(kApolloEditorToolbarLeadingInset + (last ? span : step * (CGFloat)i))];
    }
    return offsets;
}

BOOL ApolloEditorToolbarOwnsRow(UIView *view) {
    return !IsLiquidGlass() && ApolloEditorToolbarIsCustomized() && ApolloEditorToolbarBarContaining(view);
}

void ApolloEditorToolbarSetNeedsLayout(UIView *view) {
    if (ApolloEditorToolbarOwnsRow(view)) [ApolloEditorToolbarBarContaining(view) setNeedsLayout];
}

// A transform leaves center alone, so this always measures from where Auto
// Layout put the button and a second pass changes nothing.
static void ApolloEditorToolbarMoveControl(UIView *control, CGFloat centerX) {
    CGAffineTransform transform = CGAffineTransformMakeTranslation(centerX - control.center.x, 0.0);
    if (!CGAffineTransformEqualToTransform(control.transform, transform)) control.transform = transform;
}

static UIButton *ApolloEditorToolbarAddedButton(ApolloEditorToolbarRow *row, NSString *itemID, UIView *container, UIColor *tint) {
    UIButton *button = row.addedButtons[itemID];
    if (!button) {
        button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.accessibilityIdentifier = [kApolloEditorToolbarButtonIdentifierPrefix stringByAppendingString:itemID];
        button.accessibilityLabel = ApolloEditorToolbarItemWithID(itemID).title;
        button.tintColor = tint;
        [button setImage:ApolloEditorToolbarIcon(itemID) forState:UIControlStateNormal];
        [button addTarget:row action:@selector(addedButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        row.addedButtons[itemID] = button;
    }
    if (button.superview != container) [container addSubview:button];
    return button;
}

// Lays the row out and works out what the ••• menu holds.
static void ApolloEditorToolbarLayOutRow(UIView *bar, ApolloEditorToolbarRow *row) {
    UIView *container = ApolloSendObject(bar, @selector(mainActionButtonsView));
    UIControl *photo = ApolloSendObject(bar, @selector(cameraButton));
    UIControl *more = ApolloSendObject(bar, @selector(moreButton));
    // Every button sits straight in the container; leave any other shape alone.
    if (!container || photo.superview != container || more.superview != container) return;
    // The buttons get their frames in the container's own pass, after the bar's.
    [container layoutIfNeeded];
    CGFloat width = CGRectGetWidth(container.bounds);
    if (width <= 0.0 || CGRectGetWidth(photo.bounds) <= 0.0) return;

    // Apollo's buttons and the GIF one, in Apollo's order, then any other button
    // added to the row, then the ••• rows.
    NSMutableDictionary<NSString *, UIControl *> *controls = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *others = [NSMutableArray array];
    UIControl *gate = nil;
    for (UIView *subview in container.subviews) {
        if (![subview isKindOfClass:[UIControl class]] || subview == more || subview.hidden) continue;
        NSString *identifier = subview.accessibilityIdentifier;
        if ([identifier hasPrefix:kApolloEditorToolbarButtonIdentifierPrefix]) continue;
        if ([identifier isEqualToString:kApolloEditorToolbarImageGateIdentifier]) {
            gate = (UIControl *)subview;
            continue;
        }
        NSString *itemID = ApolloEditorToolbarItemIDForControl(bar, (UIControl *)subview);
        controls[itemID] = (UIControl *)subview;
        if (!ApolloEditorToolbarItemWithID(itemID)) [others addObject:itemID];
    }
    NSMutableArray<NSString *> *offered = [NSMutableArray array];
    NSMutableArray<NSString *> *moreRows = [NSMutableArray array];
    for (ApolloEditorToolbarItem *item in ApolloEditorToolbarCatalog()) {
        if (item.actionKind != NSNotFound) [moreRows addObject:item.itemID];
        else if (controls[item.itemID]) [offered addObject:item.itemID];
    }
    [offered addObjectsFromArray:others];
    [offered addObjectsFromArray:moreRows];

    NSArray<NSString *> *rowIDs = nil, *menuIDs = nil;
    ApolloEditorToolbarSplit(offered, ApolloEditorToolbarSlotsForWidth(width), &rowIDs, &menuIDs);
    row.menuIDs = menuIDs;

    NSMutableArray<UIView *> *slots = [NSMutableArray array];
    UIColor *tint = ApolloThemeAccentColor() ?: photo.tintColor;
    for (NSString *itemID in rowIDs) {
        [slots addObject:controls[itemID] ?: ApolloEditorToolbarAddedButton(row, itemID, container, tint)];
    }
    if (menuIDs.count > 0) [slots addObject:more];

    CGFloat slotWidth = kApolloEditorToolbarSlotWidth;
    NSArray<NSNumber *> *offsets = ApolloEditorToolbarSlotOffsets(width, slots.count, menuIDs.count > 0);
    for (NSUInteger i = 0; i < slots.count; i++) {
        UIView *slot = slots[i];
        CGFloat centerX = offsets[i].doubleValue + slotWidth / 2.0;
        if ([slot.accessibilityIdentifier hasPrefix:kApolloEditorToolbarButtonIdentifierPrefix]) {
            CGRect bounds = CGRectMake(0.0, 0.0, slotWidth, slotWidth);
            CGPoint center = CGPointMake(centerX, photo.center.y);
            if (!CGRectEqualToRect(slot.bounds, bounds)) slot.bounds = bounds;
            if (!CGPointEqualToPoint(slot.center, center)) slot.center = center;
        } else {
            ApolloEditorToolbarMoveControl(slot, centerX);
        }
        slot.isAccessibilityElement = YES;
    }

    for (UIControl *control in [controls.allValues arrayByAddingObject:more]) {
        if ([slots containsObject:control]) continue;
        ApolloEditorToolbarMoveControl(control, kApolloEditorToolbarParkedOffset);
        control.isAccessibilityElement = NO;
    }
    for (NSString *itemID in row.addedButtons.allKeys) {
        if ([rowIDs containsObject:itemID]) continue;
        [row.addedButtons[itemID] removeFromSuperview];
        [row.addedButtons removeObjectForKey:itemID];
    }
    // The gate is pinned to the photo button's own spot, so it moves along.
    if (gate) {
        gate.transform = photo.transform;
        [container bringSubviewToFront:gate];
    }

    NSString *description = [NSString stringWithFormat:@"row: %@; menu: %@", [rowIDs componentsJoinedByString:@", "],
                             [menuIDs componentsJoinedByString:@", "]];
    if (![description isEqualToString:row.lastDescription]) {
        row.lastDescription = description;
        ApolloLog(@"[EditorToolbar] %.0fpt %@", width, description);
    }
}

static void ApolloEditorToolbarSyncClassicBar(UIView *bar) {
    if (!ApolloEditorToolbarIsCustomized()) return;
    ApolloEditorToolbarRow *row = ApolloEditorToolbarRowOfBar(bar);
    if (!row) {
        row = [ApolloEditorToolbarRow new];
        row.bar = bar;
        row.addedButtons = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(bar, &kApolloEditorToolbarRowKey, row, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ApolloEditorToolbarLayOutRow(bar, row);
}

#pragma mark - Classic ••• menu

static NSArray<ApolloActionMenuSpec *> *ApolloEditorToolbarSheetRows(UIView *bar, NSArray<NSString *> *itemIDs) {
    NSMutableArray<ApolloActionMenuSpec *> *rows = [NSMutableArray array];
    __weak UIView *weakBar = bar;
    for (NSString *itemID in itemIDs) {
        ApolloEditorToolbarItem *item = ApolloEditorToolbarItemWithID(itemID);
        if (!item) continue;
        ApolloActionMenuSpec *row = [ApolloActionMenuSpec new];
        row.identifier = [@"editor-toolbar-" stringByAppendingString:itemID];
        row.title = ^NSString *(__unused id controller, __unused UITableViewCell *donor) { return item.title; };
        row.image = ^UIImage *(__unused id controller, __unused UITableViewCell *donor) { return ApolloEditorToolbarIcon(itemID); };
        row.legacyDismissesSheet = YES;
        row.perform = ^(__unused id controller) {
            UIView *strongBar = weakBar;
            if (!strongBar.window) return;
            if (item.actionKind != NSNotFound) {
                ApolloEditorToolbarPerformMoreAction(strongBar, strongBar, item.actionKind);
                return;
            }
            UIView *container = ApolloSendObject(strongBar, @selector(mainActionButtonsView));
            for (UIView *subview in container.subviews) {
                if (![subview isKindOfClass:[UIControl class]] ||
                    ![ApolloEditorToolbarItemIDForControl(strongBar, (UIControl *)subview) isEqualToString:itemID]) continue;
                ApolloEditorToolbarPressControl(strongBar, (UIControl *)subview);
                return;
            }
        };
        [rows addObject:row];
    }
    return rows;
}

void ApolloEditorToolbarPrepareMoreSheet(UIViewController *controller) {
    UIView *bar = sApolloEditorToolbarOpeningBar;
    // A captured sheet runs one of Apollo's rows and is never shown.
    if (!bar || sApolloEditorToolbarCapturing || IsLiquidGlass() || !ApolloEditorToolbarIsCustomized() ||
        ![controller isKindOfClass:ApolloClassActionController]) return;
    sApolloEditorToolbarOpeningBar = nil;
    NSArray<NSString *> *itemIDs = ApolloEditorToolbarRowOfBar(bar).menuIDs;
    if (itemIDs.count == 0) return;
    if (!ApolloActionMenuSetLegacyReplacementRows(controller, ApolloEditorToolbarSheetRows(bar, itemIDs))) {
        ApolloLogError(@"[EditorToolbar] could not prepare the ••• menu; showing Apollo's");
    }
}

%hook _TtC6Apollo20QuickBarKeyboardView

- (void)layoutSubviews {
    %orig;
    if (!IsLiquidGlass()) ApolloEditorToolbarSyncClassicBar((UIView *)self);
}

- (void)moreButtonTapped:(id)sender {
    sApolloEditorToolbarOpeningBar = (UIView *)self;
    @try {
        %orig;
    } @finally {
        sApolloEditorToolbarOpeningBar = nil;
    }
}

%end

%ctor {
    %init;
    ApolloLog(@"[EditorToolbar] hook installed (customized=%d)", ApolloEditorToolbarIsCustomized());
}
