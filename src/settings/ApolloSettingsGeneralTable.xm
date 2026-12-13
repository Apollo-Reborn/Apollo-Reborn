// ApolloSettingsGeneralTable — the single owner of Apollo's native Settings >
// General table geometry. Feature modules register row hides / injections via
// the API in ApolloSettingsGeneralTable.h; this module turns the registry into
// a per-screen display<->native row map and interposes an NSProxy as the
// table's delegate + dataSource to apply it.
//
// WHY A PROXY, NOT %hook: the screen is a Eureka FormViewController whose
// delegate methods index straight into its form model
// (`form[indexPath.section][indexPath.row]`) with no bounds guard, so every
// index path crossing the display/native boundary must be translated — and with
// %hook stacks the boundary is smeared across every hooked method on the class
// (any second module hooking the same methods re-enters the chain in the wrong
// index space; PR #570). With the proxy the boundary is exactly one object:
//   - the VC's own methods are never swizzled, so Eureka-internal
//     `self.tableView(...)` calls (its height/estimated merged twin, form
//     lookups from row callbacks) run purely in native space;
//   - one generic forwardInvocation: translates EVERY NSIndexPath argument and
//     return value, covering delegate methods we never enumerated — the old
//     frozen `otool -oV` selector-dump completeness assumption is gone;
//   - a second module hooking the VC class can no longer enter the geometry
//     chain at all, so the single-remapper invariant is structural.
//
// THE MAP (display space -> native space), built once per screen instance from
// a full scan in viewDidLoad:
//   displayRows[section] = [0, 1, INJECTED(i), 2, 4]
// Hidden native rows are simply omitted (no zero-height rows, separators, or
// selection swallowing) and injected slots carry a marker. Sections with no
// changes aren't in the map and pass through untouched. Both directions are
// O(rows) on tiny arrays.
//
// VERIFIED ASSUMPTIONS (Hopper: Apollo.hop + the embedded Eureka binary, plus
// the Eureka 5.5 source):
//   - The General form is built exactly once, in viewDidLoad; its three hidden
//     conditions use empty tag arrays (evaluated once, no observers), the
//     subclass overrides no viewWillAppear, and re-entry creates a fresh VC —
//     so a single scan per instance is sound and the map never goes stale.
//   - Eureka touches the table's delegate/dataSource in exactly one place:
//     viewDidLoad's nil-guards (`if tableView.delegate == nil`). Nothing ever
//     reads them back for dispatch or casts them (its cells find their VC by
//     walking the RESPONDER chain — Cell.swift's formViewController() — which
//     still contains the real VC), so interposing after %orig is safe and
//     nothing needs to fight over the pointer afterward. A defensive re-assert
//     lives in viewDidLayoutSubviews anyway and logs loudly if it ever fires.
//   - Eureka APIs that pass MODEL-derived (native) paths straight to table
//     APIs (BaseRow.reload()/select()/deselect(), hidden-condition
//     insert/delete) would misroute under ANY remapping design, including the
//     previous +1 hook stack; none are reachable on this screen (static form,
//     no tag conditions). Re-check on a base-IPA bump.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <string.h>

#import "ApolloCommon.h"
#import "ApolloSettingsGeneralTable.h"
#import "ApolloNewSettings.h"
#import "ApolloSpelling.h"
#import "ApolloSettingsTableViewController.h"

@interface SettingsGeneralViewController : UIViewController
@end

// General > Mark Read / Hiding Posts (a direct Eureka FormViewController
// subclass; viewDidLoad = FUN_100178a60 in Ghidra). Its hidden conditions make
// the form dynamic, so it only gets an APPENDED row or section — see the header.
@interface SettingsMarkReadHidingPostsViewController : UIViewController
@end

static Class ApolloGTMarkReadScreenClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = objc_getClass("_TtC6Apollo41SettingsMarkReadHidingPostsViewController");
    });
    return cls;
}

static ApolloNativeSettingsScreen ApolloGTScreenForVC(UIViewController *vc) {
    Class markRead = ApolloGTMarkReadScreenClass();
    return (markRead && [vc isKindOfClass:markRead]) ? ApolloNativeSettingsScreenMarkReadHidingPosts
                                                     : ApolloNativeSettingsScreenGeneral;
}

// MARK: - registry (filled from feature %ctors, read at screen load)

typedef UITableViewCell *(^ApolloGTRowFactory)(UIViewController *vc, UITableViewCell *donor);

@interface ApolloGTInjection : NSObject
@property (nonatomic, copy) NSString *anchorTitle;
@property (nonatomic, copy) NSString *sectionMarkerTitle;
@property (nonatomic, copy) ApolloGTRowFactory factory;
@property (nonatomic, copy) void (^onSelect)(UIViewController *vc); // nil = inert row
@end
@implementation ApolloGTInjection
@end

static NSMutableArray<BOOL (^)(UITableViewCell *)> *sGTHideMatchers;
static NSMutableArray<ApolloGTInjection *> *sGTInjections;

@interface ApolloGTNativeRowConfiguration : NSObject
@property (nonatomic) ApolloNativeSettingsScreen screen;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) void (^configure)(UIViewController *vc, UITableViewCell *cell);
@end
@implementation ApolloGTNativeRowConfiguration
@end

static NSMutableArray<ApolloGTNativeRowConfiguration *> *sGTNativeRowConfigurations;

// A row appended after the last native row of a section (dynamic screens only).
@interface ApolloGTAppendedRow : NSObject
@property (nonatomic) ApolloNativeSettingsScreen screen;
@property (nonatomic, copy) NSString *sectionTitle;
@property (nonatomic, copy) BOOL (^visible)(void);
@property (nonatomic, copy) ApolloGTRowFactory factory;
@end
@implementation ApolloGTAppendedRow
@end

static NSMutableArray<ApolloGTAppendedRow *> *sGTAppendedRows;

// A section appended after the last native section (dynamic screens only).
@interface ApolloGTAppendedSection : NSObject
@property (nonatomic) ApolloNativeSettingsScreen screen;
@property (nonatomic, copy) NSString *header;
@property (nonatomic, copy) NSString *footer;
@property (nonatomic, copy) BOOL (^visible)(void);
@property (nonatomic, copy) NSInteger (^rowCount)(void);
@property (nonatomic, copy) UITableViewCell *(^factory)(UIViewController *vc, NSInteger row, UITableViewCell *donor);
@property (nonatomic, copy) void (^onSelect)(UIViewController *vc, NSInteger row);
@end
@implementation ApolloGTAppendedSection
@end

static NSMutableArray<ApolloGTAppendedSection *> *sGTAppendedSections;

// The row count the table should show now: 0 while hidden.
static NSInteger ApolloGTAppendedSectionWantedRows(ApolloGTAppendedSection *section) {
    if (section.visible && !section.visible()) return 0;
    return MAX((NSInteger)0, section.rowCount());
}

static BOOL ApolloGTAppendedRowWantsVisible(ApolloGTAppendedRow *row) {
    return row.visible ? row.visible() : YES;
}

void ApolloGeneralTableHideRows(BOOL (^cellMatcher)(UITableViewCell *cell)) {
    if (!cellMatcher) return;
    if (!sGTHideMatchers) sGTHideMatchers = [NSMutableArray array];
    [sGTHideMatchers addObject:[cellMatcher copy]];
}

void ApolloGeneralTableInjectRow(NSString *anchorTitle,
                                 NSString *sectionMarkerTitle,
                                 ApolloGTRowFactory factory) {
    ApolloGeneralTableInjectSelectableRow(anchorTitle, sectionMarkerTitle, factory, nil);
}

void ApolloGeneralTableInjectSelectableRow(NSString *anchorTitle,
                                           NSString *sectionMarkerTitle,
                                           ApolloGTRowFactory factory,
                                           void (^onSelect)(UIViewController *vc)) {
    if (!anchorTitle || !factory) return;
    ApolloGTInjection *inj = [ApolloGTInjection new];
    inj.anchorTitle = anchorTitle;
    inj.sectionMarkerTitle = sectionMarkerTitle;
    inj.factory = factory;
    inj.onSelect = onSelect;
    if (!sGTInjections) sGTInjections = [NSMutableArray array];
    [sGTInjections addObject:inj];
}

void ApolloGeneralTableConfigureNativeRow(NSString *title,
                                          void (^configure)(UIViewController *vc,
                                                            UITableViewCell *cell)) {
    ApolloNativeSettingsConfigureNativeRow(ApolloNativeSettingsScreenGeneral, title, configure);
}

void ApolloNativeSettingsAppendRow(ApolloNativeSettingsScreen screen,
                                   NSString *sectionTitle,
                                   BOOL (^visible)(void),
                                   ApolloGTRowFactory factory) {
    // General keeps its static splice map; appending is for the dynamic screens.
    if (screen == ApolloNativeSettingsScreenGeneral || !sectionTitle || !factory) return;
    ApolloGTAppendedRow *row = [ApolloGTAppendedRow new];
    row.screen = screen;
    row.sectionTitle = sectionTitle;
    row.visible = visible;
    row.factory = factory;
    if (!sGTAppendedRows) sGTAppendedRows = [NSMutableArray array];
    [sGTAppendedRows addObject:row];
}

void ApolloNativeSettingsAppendSection(ApolloNativeSettingsScreen screen,
                                       NSString *header,
                                       NSString *footer,
                                       BOOL (^visible)(void),
                                       NSInteger (^rowCount)(void),
                                       UITableViewCell *(^factory)(UIViewController *vc, NSInteger row,
                                                                   UITableViewCell *donor),
                                       void (^onSelect)(UIViewController *vc, NSInteger row)) {
    if (screen == ApolloNativeSettingsScreenGeneral || !rowCount || !factory) return;
    ApolloGTAppendedSection *section = [ApolloGTAppendedSection new];
    section.screen = screen;
    section.header = header;
    section.footer = footer;
    section.visible = visible;
    section.rowCount = rowCount;
    section.factory = factory;
    section.onSelect = onSelect;
    if (!sGTAppendedSections) sGTAppendedSections = [NSMutableArray array];
    [sGTAppendedSections addObject:section];
}

void ApolloNativeSettingsConfigureNativeRow(ApolloNativeSettingsScreen screen,
                                            NSString *title,
                                            void (^configure)(UIViewController *vc,
                                                              UITableViewCell *cell)) {
    if (!title || !configure) return;
    ApolloGTNativeRowConfiguration *configuration = [ApolloGTNativeRowConfiguration new];
    configuration.screen = screen;
    configuration.title = title;
    configuration.configure = configure;
    if (!sGTNativeRowConfigurations) sGTNativeRowConfigurations = [NSMutableArray array];
    [sGTNativeRowConfigurations addObject:configuration];
}

// MARK: - shared title matching

static BOOL ApolloGTStringMatchesTitle(NSString *text, NSString *title) {
    if (![text isKindOfClass:[NSString class]]) return NO;
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    return [trimmed isEqualToString:title] ||
        // Labels show British spelling when that style is picked; titles are written American.
        [trimmed isEqualToString:ApolloSpellingApply(title)];
}

static BOOL ApolloGTLabelTreeHasTitle(UIView *view, NSString *title, int depth) {
    if ([view isKindOfClass:[UILabel class]] && ApolloGTStringMatchesTitle(((UILabel *)view).text, title)) {
        return YES;
    }
    if (depth < 6) {
        for (UIView *sub in view.subviews) {
            if (ApolloGTLabelTreeHasTitle(sub, title, depth + 1)) return YES;
        }
    }
    return NO;
}

BOOL ApolloGeneralTableCellHasTitle(UITableViewCell *cell, NSString *title) {
    if (!cell || !title) return NO;
    if (ApolloGTStringMatchesTitle(cell.textLabel.text, title)) return YES;
    return ApolloGTLabelTreeHasTitle(cell.contentView, title, 0);
}

static void ApolloGTApplyNativeRowConfigurations(UIViewController *vc, UITableViewCell *cell) {
    if (!vc || !cell || sGTNativeRowConfigurations.count == 0) return;
    ApolloNativeSettingsScreen screen = ApolloGTScreenForVC(vc);
    for (ApolloGTNativeRowConfiguration *configuration in sGTNativeRowConfigurations) {
        if (configuration.screen != screen) continue;
        if (ApolloGeneralTableCellHasTitle(cell, configuration.title)) {
            configuration.configure(vc, cell);
        }
    }
}

// MARK: - map state

// Injected slots are encoded as -(injectionIndex + 1); values >= 0 are native rows.
@interface ApolloGTMapState : NSObject
@property (nonatomic, strong) NSDictionary<NSNumber *, NSArray<NSNumber *> *> *displayRowsBySection;
@property (nonatomic, strong) NSDictionary<NSNumber *, NSIndexPath *> *anchorsByInjection;
// Append mode (dynamic screens): no display map at all; native index paths pass
// through unchanged and the one extra slot is row == the section's CURRENT native
// row count, asked from the VC at call time, so Eureka's own hides/shows never
// leave it stale. appendedVisible only changes inside our own table update.
@property (nonatomic, strong) ApolloGTAppendedRow *appended;
@property (nonatomic) NSInteger appendedSection;
@property (nonatomic) BOOL appendedVisible;
// The appended section always sits after the CURRENT native section count, so
// Eureka's own section hides/shows never shift it into native space.
// appendedSectionRows (0 = section not shown) only changes inside our own table
// update, so UIKit's cached count never disagrees with it.
@property (nonatomic, strong) ApolloGTAppendedSection *appendedSectionSpec;
@property (nonatomic) NSInteger appendedSectionRows;
@end
@implementation ApolloGTMapState
@end

typedef NS_ENUM(int, ApolloGTKind) {
    ApolloGTKindPass = 0,      // unmodified section, or a stale path outside the map: use unchanged
    ApolloGTKindNative = 1,    // *outNative is the translated native path
    ApolloGTKindInjected = 2,  // *outInjection is the injection registry index
};

static ApolloGTKind ApolloGTDisplayToNative(ApolloGTMapState *map, NSIndexPath *display,
                                            NSIndexPath *__strong *outNative, NSUInteger *outInjection) {
    NSArray<NSNumber *> *rows = map.displayRowsBySection[@(display.section)];
    if (!rows) return ApolloGTKindPass;
    if (display.row < 0 || (NSUInteger)display.row >= rows.count) return ApolloGTKindPass;
    NSInteger v = rows[(NSUInteger)display.row].integerValue;
    if (v < 0) {
        if (outInjection) *outInjection = (NSUInteger)(-v - 1);
        return ApolloGTKindInjected;
    }
    if (outNative) *outNative = [NSIndexPath indexPathForRow:v inSection:display.section];
    return ApolloGTKindNative;
}

// For delegate methods that RETURN an index path (Eureka echoes back the native
// path we passed in). Hidden rows have no display slot, but they also can't come
// back here: only paths this module fed in can be echoed.
static NSIndexPath *ApolloGTNativeToDisplay(ApolloGTMapState *map, NSIndexPath *native) {
    NSArray<NSNumber *> *rows = map.displayRowsBySection[@(native.section)];
    if (!rows) return native;
    for (NSUInteger i = 0; i < rows.count; i++) {
        if (rows[i].integerValue == native.row) {
            return [NSIndexPath indexPathForRow:(NSInteger)i inSection:native.section];
        }
    }
    return native;
}

// MARK: - the delegate/dataSource proxy

// Delegate/dataSource selectors whose last argument is a section index.
static BOOL ApolloGTSelectorTakesSection(SEL sel) {
    const char *name = sel_getName(sel);
    size_t len = strlen(name);
    static const char *const suffixes[] = { "InSection:", "forSection:" };
    for (size_t i = 0; i < sizeof(suffixes) / sizeof(suffixes[0]); i++) {
        size_t n = strlen(suffixes[i]);
        if (len >= n && strcmp(name + len - n, suffixes[i]) == 0) return YES;
    }
    return NO;
}

static void ApolloGTZeroReturn(NSInvocation *inv) {
    NSUInteger len = inv.methodSignature.methodReturnLength;
    if (len == 0) return;
    uint8_t zeros[256] = {0};
    if (len <= sizeof(zeros)) [inv setReturnValue:zeros];
}

@interface ApolloGTProxy : NSProxy {
    __weak UIViewController *_vc;
    __weak UITableView *_tableView;
    ApolloGTMapState *_map;
}
+ (instancetype)proxyForVC:(UIViewController *)vc tableView:(UITableView *)tv map:(ApolloGTMapState *)map;
- (void)reassertOnTable;
- (ApolloGTMapState *)gtMap;
- (UITableView *)gtTableView;
- (NSInteger)nativeRowCountInSection:(NSInteger)section vc:(UIViewController *)vc;
- (NSInteger)nativeSectionCountForVC:(UIViewController *)vc;
@end

@implementation ApolloGTProxy

+ (instancetype)proxyForVC:(UIViewController *)vc tableView:(UITableView *)tv map:(ApolloGTMapState *)map {
    ApolloGTProxy *proxy = [self alloc];   // NSProxy has no -init
    proxy->_vc = vc;
    proxy->_tableView = tv;
    proxy->_map = map;
    return proxy;
}

- (ApolloGTMapState *)gtMap {
    return _map;
}

- (UITableView *)gtTableView {
    return _tableView;
}

// MARK: append mode

- (NSInteger)nativeRowCountInSection:(NSInteger)section vc:(UIViewController *)vc {
    UITableView *tv = _tableView;
    if (!tv) return 0;
    return ((NSInteger (*)(id, SEL, UITableView *, NSInteger))objc_msgSend)(
        vc, @selector(tableView:numberOfRowsInSection:), tv, section);
}

// The appended slot never reaches Eureka (same policy as handleInjectedSlot:):
// the factory builds the cell with the section's first native cell as donor,
// height borrows that row's answer, selection is swallowed, anything else is a
// zeroed return. A path at or past the native count is only ever ours — UIKit
// can still name a just-deleted row's old path mid-update, and Eureka indexes
// with no bounds guard, so such a path must not be forwarded either.
- (void)handleAppendedSlot:(NSInvocation *)inv vc:(UIViewController *)vc displayPath:(NSIndexPath *)displayPath {
    SEL sel = inv.selector;
    NSInteger section = _map.appendedSection;
    BOOL hasDonor = [self nativeRowCountInSection:section vc:vc] > 0;
    NSIndexPath *donorPath = [NSIndexPath indexPathForRow:0 inSection:section];

    if (sel == @selector(tableView:cellForRowAtIndexPath:)) {
        UITableView *tv = _tableView;
        UITableViewCell *donor = nil;
        if (hasDonor && tv) {
            donor = ((UITableViewCell *(*)(id, SEL, UITableView *, NSIndexPath *))objc_msgSend)(
                vc, @selector(tableView:cellForRowAtIndexPath:), tv, donorPath);
        }
        UITableViewCell *cell = _map.appended.factory ? _map.appended.factory(vc, donor) : nil;
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        CFAutorelease(CFBridgingRetain(cell));   // setReturnValue: does not retain
        [inv setReturnValue:&cell];
        return;
    }
    if (hasDonor && (sel == @selector(tableView:heightForRowAtIndexPath:) ||
                     sel == @selector(tableView:estimatedHeightForRowAtIndexPath:))) {
        [inv setArgument:&donorPath atIndex:3];
        [inv invokeWithTarget:vc];
        return;
    }
    if (sel == @selector(tableView:didSelectRowAtIndexPath:)) {
        [_tableView deselectRowAtIndexPath:displayPath animated:YES];
        return;
    }
    ApolloGTZeroReturn(inv);   // willSelect -> nil (the switch is the control), etc.
}

- (NSInteger)nativeSectionCountForVC:(UIViewController *)vc {
    UITableView *tv = _tableView;
    if (!tv) return 0;
    return ((NSInteger (*)(id, SEL, UITableView *))objc_msgSend)(vc, @selector(numberOfSectionsInTableView:), tv);
}

- (BOOL)appendedSectionRowIsTappable:(NSIndexPath *)path {
    return _map.appendedSectionSpec.onSelect &&
        [_tableView cellForRowAtIndexPath:path].selectionStyle != UITableViewCellSelectionStyleNone;
}

// A row of the appended section: built by its factory with the screen's first
// native cell as donor, never forwarded to Eureka (it has no such section).
- (void)handleAppendedSectionRow:(NSInteger)row invocation:(NSInvocation *)inv vc:(UIViewController *)vc
                            path:(NSIndexPath *)path {
    SEL sel = inv.selector;
    ApolloGTAppendedSection *spec = _map.appendedSectionSpec;
    BOOL hasDonor = [self nativeSectionCountForVC:vc] > 0 && [self nativeRowCountInSection:0 vc:vc] > 0;
    NSIndexPath *donorPath = [NSIndexPath indexPathForRow:0 inSection:0];

    if (sel == @selector(tableView:cellForRowAtIndexPath:)) {
        UITableView *tv = _tableView;
        UITableViewCell *donor = nil;
        if (hasDonor && tv) {
            donor = ((UITableViewCell *(*)(id, SEL, UITableView *, NSIndexPath *))objc_msgSend)(
                vc, @selector(tableView:cellForRowAtIndexPath:), tv, donorPath);
        }
        UITableViewCell *cell = spec.factory(vc, row, donor);
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        CFAutorelease(CFBridgingRetain(cell));   // setReturnValue: does not retain
        [inv setReturnValue:&cell];
        return;
    }
    if (hasDonor && (sel == @selector(tableView:heightForRowAtIndexPath:) ||
                     sel == @selector(tableView:estimatedHeightForRowAtIndexPath:))) {
        [inv setArgument:&donorPath atIndex:3];
        [inv invokeWithTarget:vc];
        return;
    }
    // Tappable = the factory's cell keeps a selection style (the Reset row);
    // switch rows set None and stay inert. Asked only on a touch: UIKit faults a
    // cell lookup made while it updates its visible cells.
    if (sel == @selector(tableView:shouldHighlightRowAtIndexPath:)) {
        BOOL tappable = [self appendedSectionRowIsTappable:path];
        [inv setReturnValue:&tappable];
        return;
    }
    if (sel == @selector(tableView:willSelectRowAtIndexPath:)) {
        id ret = [self appendedSectionRowIsTappable:path] ? path : nil;
        if (ret) CFAutorelease(CFBridgingRetain(ret));
        [inv setReturnValue:&ret];
        return;
    }
    if (sel == @selector(tableView:didSelectRowAtIndexPath:)) {
        [_tableView deselectRowAtIndexPath:path animated:YES];
        if (spec.onSelect) spec.onSelect(vc, row);
        return;
    }
    ApolloGTZeroReturn(inv);
}

// Handles every call that names the appended section (section index at or past
// the native count, also right after a delete, when UIKit can still name it).
// Returns NO for native calls.
- (BOOL)forwardAppendedSection:(NSInvocation *)inv vc:(UIViewController *)vc {
    SEL sel = inv.selector;
    NSInteger native = [self nativeSectionCountForVC:vc];

    if (sel == @selector(numberOfSectionsInTableView:)) {
        NSInteger n = native + (_map.appendedSectionRows > 0 ? 1 : 0);
        [inv setReturnValue:&n];
        return YES;
    }

    NSMethodSignature *sig = inv.methodSignature;
    NSUInteger nargs = sig.numberOfArguments;
    if (ApolloGTSelectorTakesSection(sel) && nargs > 2 &&
        strcmp([sig getArgumentTypeAtIndex:nargs - 1], @encode(NSInteger)) == 0) {
        NSInteger section = 0;
        [inv getArgument:&section atIndex:nargs - 1];
        if (section < native) return NO;
        ApolloGTAppendedSection *spec = _map.appendedSectionSpec;
        if (sel == @selector(tableView:numberOfRowsInSection:)) {
            NSInteger n = _map.appendedSectionRows;
            [inv setReturnValue:&n];
        } else if (sel == @selector(tableView:titleForHeaderInSection:) ||
                   sel == @selector(tableView:titleForFooterInSection:)) {
            NSString *title = (sel == @selector(tableView:titleForHeaderInSection:)) ? spec.header : spec.footer;
            [inv setReturnValue:&title];   // owned by the registered spec
        } else if (sel == @selector(tableView:heightForHeaderInSection:) ||
                   sel == @selector(tableView:heightForFooterInSection:) ||
                   sel == @selector(tableView:estimatedHeightForHeaderInSection:) ||
                   sel == @selector(tableView:estimatedHeightForFooterInSection:)) {
            CGFloat height = UITableViewAutomaticDimension;
            [inv setReturnValue:&height];
        } else if ((sel == @selector(tableView:willDisplayHeaderView:forSection:) ||
                    sel == @selector(tableView:willDisplayFooterView:forSection:)) && native > 0) {
            // Style it like the last native section.
            NSInteger last = native - 1;
            [inv setArgument:&last atIndex:nargs - 1];
            [inv invokeWithTarget:vc];
            if (sel == @selector(tableView:willDisplayHeaderView:forSection:)) {
                __unsafe_unretained UIView *header = nil;
                [inv getArgument:&header atIndex:3];
                ApolloSettingsApplySectionHeaderTypography(header);
            }
        } else {
            ApolloGTZeroReturn(inv);   // viewForHeader/Footer: nil, so UIKit uses the titles
        }
        return YES;
    }

    for (NSUInteger i = 2; i < nargs; i++) {
        if ([sig getArgumentTypeAtIndex:i][0] != '@') continue;
        __unsafe_unretained id arg = nil;
        [inv getArgument:&arg atIndex:i];
        if ([arg isKindOfClass:[NSIndexPath class]] && ((NSIndexPath *)arg).section >= native) {
            [self handleAppendedSectionRow:((NSIndexPath *)arg).row invocation:inv vc:vc path:(NSIndexPath *)arg];
            return YES;
        }
    }
    return NO;
}

- (void)forwardAppendMode:(NSInvocation *)inv vc:(UIViewController *)vc {
    SEL sel = inv.selector;
    NSInteger section = _map.appendedSection;

    if (sel == @selector(tableView:numberOfRowsInSection:)) {
        [inv invokeWithTarget:vc];
        NSInteger asked = 0;
        [inv getArgument:&asked atIndex:3];
        if (_map.appendedVisible && asked == section) {
            NSInteger n = 0;
            [inv getReturnValue:&n];
            n += 1;
            [inv setReturnValue:&n];
        }
        return;
    }

    // Visibility only decides the row COUNT above. Paths at or past the native
    // count are intercepted whether the row is shown or not: deleting the row
    // flips appendedVisible to NO inside the update, and UIKit can still name the
    // outgoing path (row == native count) afterwards, which Eureka has no row for.
    NSMethodSignature *sig = inv.methodSignature;
    for (NSUInteger i = 2; i < sig.numberOfArguments; i++) {
        if ([sig getArgumentTypeAtIndex:i][0] != '@') continue;
        __unsafe_unretained id arg = nil;
        [inv getArgument:&arg atIndex:i];
        if (![arg isKindOfClass:[NSIndexPath class]]) continue;
        NSIndexPath *path = (NSIndexPath *)arg;
        if (path.section == section && path.row >= [self nativeRowCountInSection:section vc:vc]) {
            [self handleAppendedSlot:inv vc:vc displayPath:path];
            return;
        }
    }

    [inv invokeWithTarget:vc];
    if (sel == @selector(tableView:cellForRowAtIndexPath:)) {
        __unsafe_unretained UITableViewCell *cell = nil;
        [inv getReturnValue:&cell];
        ApolloGTApplyNativeRowConfigurations(vc, cell);
    }
}

- (void)reassertOnTable {
    UITableView *tv = _tableView;
    if (!tv) return;
    if (tv.delegate != (id)self || tv.dataSource != (id)self) {
        // Should never fire (Eureka only nil-guards in viewDidLoad — see header);
        // loud log so a future binary change is diagnosable instead of silent.
        ApolloLog(@"[GeneralTable] table delegate was externally reassigned — re-installing proxy");
        tv.delegate = (id<UITableViewDelegate>)self;
        tv.dataSource = (id<UITableViewDataSource>)self;
        [tv reloadData];
    }
}

// Transparency: the proxy answers capability questions exactly as the VC would,
// so UIKit's delegate-flag caching sees the native response surface.
- (BOOL)respondsToSelector:(SEL)sel {
    UIViewController *vc = _vc;
    return vc ? [vc respondsToSelector:sel] : NO;
}

- (BOOL)conformsToProtocol:(Protocol *)protocol {
    UIViewController *vc = _vc;
    return vc ? [vc conformsToProtocol:protocol] : NO;
}

- (BOOL)isKindOfClass:(Class)cls {
    UIViewController *vc = _vc;
    return vc ? [vc isKindOfClass:cls] : NO;
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
    UIViewController *vc = _vc;
    NSMethodSignature *sig = vc ? [vc methodSignatureForSelector:sel] : nil;
    return sig ?: [NSMethodSignature signatureWithObjCTypes:"v@:"];
}

// The injected display slot never reaches Eureka. Policy:
//   - cellForRow: build via the registered factory (donor = the live anchor cell,
//     fetched through the VC's REAL — never swizzled — dataSource method);
//   - height / estimatedHeight: borrow the anchor's answer (same visual row class);
//   - willSelect: nil (the switch is the control; the row itself is inert);
//   - didSelect: deselect and swallow (unreachable given willSelect, defensive);
//   - anything else: a zeroed return (NO / 0 / nil) and no forward.
- (void)handleInjectedSlot:(NSInvocation *)inv vc:(UIViewController *)vc
                 injection:(NSUInteger)injectionIdx displayPath:(NSIndexPath *)displayPath {
    SEL sel = inv.selector;
    NSIndexPath *anchor = _map.anchorsByInjection[@(injectionIdx)];

    if (sel == @selector(tableView:cellForRowAtIndexPath:)) {
        UITableView *tv = _tableView;
        UITableViewCell *donor = nil;
        if (anchor && tv) {
            donor = ((UITableViewCell *(*)(id, SEL, UITableView *, NSIndexPath *))objc_msgSend)(
                vc, @selector(tableView:cellForRowAtIndexPath:), tv, anchor);
        }
        ApolloGTInjection *inj = (injectionIdx < sGTInjections.count) ? sGTInjections[injectionIdx] : nil;
        UITableViewCell *cell = inj ? inj.factory(vc, donor) : nil;
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        // setReturnValue: does not retain — pin the cell to the autorelease pool
        // (retain + autorelease, net neutral) so it outlives this scope even when
        // a factory returns an otherwise-unowned cell (review finding: the
        // fail-soft branch above would hand UIKit a dangling pointer without this).
        CFAutorelease(CFBridgingRetain(cell));
        [inv setReturnValue:&cell];
        return;
    }
    if (anchor && (sel == @selector(tableView:heightForRowAtIndexPath:) ||
                   sel == @selector(tableView:estimatedHeightForRowAtIndexPath:))) {
        [inv setArgument:&anchor atIndex:3];
        [inv invokeWithTarget:vc];
        return;
    }
    if (sel == @selector(tableView:willSelectRowAtIndexPath:)) {
        // Selectable injections keep the tap; inert (switch) rows return nil.
        ApolloGTInjection *inj = (injectionIdx < sGTInjections.count) ? sGTInjections[injectionIdx] : nil;
        id ret = inj.onSelect ? displayPath : nil;
        if (ret) CFAutorelease(CFBridgingRetain(ret));
        [inv setReturnValue:&ret];
        return;
    }
    if (sel == @selector(tableView:didSelectRowAtIndexPath:)) {
        [_tableView deselectRowAtIndexPath:displayPath animated:YES];
        ApolloGTInjection *inj = (injectionIdx < sGTInjections.count) ? sGTInjections[injectionIdx] : nil;
        if (inj.onSelect) inj.onSelect(vc);
        return;
    }
    ApolloGTZeroReturn(inv);
}

- (void)forwardInvocation:(NSInvocation *)inv {
    [self forwardToForm:inv];
    // Every cell path above (native, injected, appended) returns through here.
    if (inv.selector == @selector(tableView:cellForRowAtIndexPath:) && _vc) {
        __unsafe_unretained UITableViewCell *cell = nil;
        [inv getReturnValue:&cell];
        ApolloNewSettingsDecorateCell(_tableView, cell, ApolloNewSettingsScreenTitle(_vc));
    }
}

- (void)forwardToForm:(NSInvocation *)inv {
    UIViewController *vc = _vc;
    if (!vc) {
        ApolloGTZeroReturn(inv);
        return;
    }
    SEL sel = inv.selector;

    if (_map.appendedSectionSpec && [self forwardAppendedSection:inv vc:vc]) return;

    if (sel == @selector(tableView:willDisplayHeaderView:forSection:)) {
        [inv invokeWithTarget:vc];
        __unsafe_unretained UIView *header = nil;
        [inv getArgument:&header atIndex:3];
        ApolloSettingsApplySectionHeaderTypography(header);
        return;
    }

    if (_map.appended || _map.appendedSectionSpec) {   // dynamic screen: identity paths + appended slots
        [self forwardAppendMode:inv vc:vc];
        return;
    }

    // Row counts come straight from the map for modified sections.
    if (sel == @selector(tableView:numberOfRowsInSection:)) {
        NSInteger section = 0;
        [inv getArgument:&section atIndex:3];
        NSArray *rows = _map.displayRowsBySection[@(section)];
        if (rows) {
            NSInteger n = (NSInteger)rows.count;
            [inv setReturnValue:&n];
            return;
        }
        [inv invokeWithTarget:vc];
        return;
    }

    // Generic translation: every NSIndexPath argument goes display -> native.
    // Signatures can't distinguish NSIndexPath from other object args, so each
    // object arg is class-checked at runtime; the translated paths stay alive as
    // strong locals across the synchronous invoke.
    NSMethodSignature *sig = inv.methodSignature;
    NSUInteger nargs = sig.numberOfArguments;
    // Keeps translated paths alive across the invoke (setArgument: does not
    // retain); precise lifetime pins the array to end of scope so ARC can't
    // release it early.
    NS_VALID_UNTIL_END_OF_SCOPE NSMutableArray *pinned = nil;
    NSUInteger injectionIdx = NSNotFound;
    NSIndexPath *injectedDisplayPath = nil;
    for (NSUInteger i = 2; i < nargs; i++) {
        const char *type = [sig getArgumentTypeAtIndex:i];
        if (type[0] != '@') continue;
        __unsafe_unretained id arg = nil;
        [inv getArgument:&arg atIndex:i];
        if (![arg isKindOfClass:[NSIndexPath class]]) continue;
        NSIndexPath *native = nil;
        NSUInteger inj = NSNotFound;
        ApolloGTKind kind = ApolloGTDisplayToNative(_map, (NSIndexPath *)arg, &native, &inj);
        if (kind == ApolloGTKindNative) {
            if (!pinned) pinned = [NSMutableArray arrayWithCapacity:2];
            [pinned addObject:native];
            [inv setArgument:&native atIndex:i];
        } else if (kind == ApolloGTKindInjected) {
            injectionIdx = inj;
            injectedDisplayPath = (NSIndexPath *)arg;
        }
    }

    if (injectionIdx != NSNotFound) {
        [self handleInjectedSlot:inv vc:vc injection:injectionIdx displayPath:injectedDisplayPath];
        return;
    }

    [inv invokeWithTarget:vc];

    // Native rows pass through Eureka unchanged, then receive any registered
    // state-only configuration. Applying after every dequeue makes off-screen
    // rows agree as soon as they scroll into view without rebuilding the form.
    if (sel == @selector(tableView:cellForRowAtIndexPath:)) {
        __unsafe_unretained UITableViewCell *cell = nil;
        [inv getReturnValue:&cell];
        ApolloGTApplyNativeRowConfigurations(vc, cell);
    }

    // Echoed index paths (willSelect, targetIndexPathForMove, ...) go back
    // native -> display. Pin the replacement to the pool: setReturnValue: does
    // not retain, and "small NSIndexPaths are tagged (immortal) pointers" is a
    // Foundation implementation detail, not a contract (review finding).
    if (sig.methodReturnType[0] == '@') {
        __unsafe_unretained id ret = nil;
        [inv getReturnValue:&ret];
        if ([ret isKindOfClass:[NSIndexPath class]]) {
            NSIndexPath *display = ApolloGTNativeToDisplay(_map, (NSIndexPath *)ret);
            if (display != (id)ret) {
                CFAutorelease(CFBridgingRetain(display));
                [inv setReturnValue:&display];
            }
        }
    }
}

@end

// MARK: - scan + install

static const void *kApolloGTProxyKey = &kApolloGTProxyKey;
static __weak UIViewController *sApolloGTActiveVC = nil;

UIViewController *ApolloGeneralTableActiveVC(void) {
    return sApolloGTActiveVC;
}

static UITableView *ApolloGTFindTable(UIViewController *vc) {
    // Eureka stores the table in a `tableView` ivar; subview walk as fallback
    // (same pattern as ApolloSettings.xm's About injection).
    Class cls = object_getClass(vc);
    while (cls) {
        Ivar iv = class_getInstanceVariable(cls, "tableView");
        if (iv) {
            id tv = object_getIvar(vc, iv);
            if ([tv isKindOfClass:[UITableView class]]) return (UITableView *)tv;
            break;
        }
        cls = class_getSuperclass(cls);
    }
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:vc.view];
    while (stack.count) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        if ([v isKindOfClass:[UITableView class]]) return (UITableView *)v;
        for (UIView *sub in v.subviews) [stack addObject:sub];
    }
    return nil;
}

void ApolloGeneralTableRefreshNativeRowConfigurations(void) {
    UIViewController *vc = sApolloGTActiveVC;
    if (!vc || !vc.viewIfLoaded.window) return;
    UITableView *tv = ApolloGTFindTable(vc);
    if (!tv) return;
    for (NSIndexPath *indexPath in tv.indexPathsForVisibleRows) {
        ApolloGTApplyNativeRowConfigurations(vc, [tv cellForRowAtIndexPath:indexPath]);
    }
}

UITableViewCell *ApolloGeneralTableVisibleCellForTitle(UIViewController *vc, NSString *title) {
    if (!vc || !title || !vc.viewIfLoaded.window) return nil;
    UITableView *tv = ApolloGTFindTable(vc);
    if (!tv) return nil;
    // When the title is a registered injection's anchor, resolve through the
    // scan-time anchor — it was disambiguated by section there (e.g. "Remember
    // Subreddit Sort" exists in BOTH the Posts and Comments sections, and a
    // blind first-match visible scan can hit the wrong one — review finding).
    // For an anchor title, never fall through to the blind scan: a nil return
    // (row off-screen) is safer than confidently returning the wrong section's
    // row to a caller that will flip its switch.
    BOOL titleIsAnchor = NO;
    ApolloGTMapState *map = [(ApolloGTProxy *)objc_getAssociatedObject(vc, kApolloGTProxyKey) gtMap];
    for (NSUInteger i = 0; i < sGTInjections.count; i++) {
        if (![sGTInjections[i].anchorTitle isEqualToString:title]) continue;
        titleIsAnchor = YES;
        NSIndexPath *native = map.anchorsByInjection[@(i)];
        if (!native) continue;
        UITableViewCell *cell = [tv cellForRowAtIndexPath:ApolloGTNativeToDisplay(map, native)];
        if (cell) return cell;
    }
    if (titleIsAnchor) return nil;
    for (NSIndexPath *ip in tv.indexPathsForVisibleRows) {
        UITableViewCell *cell = [tv cellForRowAtIndexPath:ip];
        if (ApolloGeneralTableCellHasTitle(cell, title)) return cell;
    }
    return nil;
}

// One pass over the freshly built form: build every cell once (Eureka caches
// them per row anyway), run the hide matchers, resolve injection anchors, and
// emit display arrays for the sections that changed. The VC's real methods are
// called directly — nothing is interposed yet — so there is no re-entrancy to
// guard (the old sPPCSScanning flag is gone by construction).
static void ApolloGTScanAndInstall(UIViewController *vc) {
    if (objc_getAssociatedObject(vc, kApolloGTProxyKey)) return;
    if (sGTHideMatchers.count == 0 && sGTInjections.count == 0 &&
        sGTNativeRowConfigurations.count == 0) return;
    UITableView *tv = ApolloGTFindTable(vc);
    if (!tv) {
        ApolloLog(@"[GeneralTable] no table view found; leaving the screen native");
        return;
    }

    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *displayBySection = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSIndexPath *> *anchors = [NSMutableDictionary dictionary];
    id<UITableViewDataSource> ds = (id<UITableViewDataSource>)vc;
    @try {
        @autoreleasepool {
            NSInteger sections = [ds numberOfSectionsInTableView:tv];
            for (NSInteger s = 0; s < sections; s++) {
                NSInteger rowCount = [ds tableView:tv numberOfRowsInSection:s];
                NSMutableArray<UITableViewCell *> *cells = [NSMutableArray arrayWithCapacity:(NSUInteger)rowCount];
                for (NSInteger r = 0; r < rowCount; r++) {
                    UITableViewCell *cell = [ds tableView:tv
                                    cellForRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:s]];
                    ApolloGTApplyNativeRowConfigurations(vc, cell);
                    [cells addObject:cell ?: [UITableViewCell new]];
                }

                // Resolve injection anchors in this section (first match wins per
                // injection; multiple injections may share one anchor row).
                NSMutableDictionary<NSNumber *, NSMutableArray<NSNumber *> *> *injectionsByRow = [NSMutableDictionary dictionary];
                for (NSUInteger i = 0; i < sGTInjections.count; i++) {
                    if (anchors[@(i)]) continue;   // already anchored in an earlier section
                    ApolloGTInjection *inj = sGTInjections[i];
                    NSInteger anchorRow = NSNotFound;
                    BOOL hasMarker = (inj.sectionMarkerTitle == nil);
                    for (NSInteger r = 0; r < rowCount; r++) {
                        if (anchorRow == NSNotFound &&
                            ApolloGeneralTableCellHasTitle(cells[(NSUInteger)r], inj.anchorTitle)) {
                            anchorRow = r;
                        }
                        if (!hasMarker &&
                            ApolloGeneralTableCellHasTitle(cells[(NSUInteger)r], inj.sectionMarkerTitle)) {
                            hasMarker = YES;
                        }
                    }
                    if (anchorRow != NSNotFound && hasMarker) {
                        anchors[@(i)] = [NSIndexPath indexPathForRow:anchorRow inSection:s];
                        NSMutableArray *list = injectionsByRow[@(anchorRow)];
                        if (!list) { list = [NSMutableArray array]; injectionsByRow[@(anchorRow)] = list; }
                        [list addObject:@(i)];
                    }
                }

                // Emit the display array: natives minus hidden, injected markers
                // spliced right after their anchors.
                NSMutableArray<NSNumber *> *display = [NSMutableArray arrayWithCapacity:(NSUInteger)rowCount + 1];
                NSUInteger hidden = 0;
                NSUInteger injected = 0;
                for (NSInteger r = 0; r < rowCount; r++) {
                    BOOL hide = NO;
                    for (BOOL (^matcher)(UITableViewCell *) in sGTHideMatchers) {
                        if (matcher(cells[(NSUInteger)r])) { hide = YES; break; }
                    }
                    if (!hide) [display addObject:@(r)];
                    else hidden++;
                    for (NSNumber *inj in injectionsByRow[@(r)]) {
                        [display addObject:@(-(inj.integerValue + 1))];
                        injected++;
                    }
                }
                if (hidden > 0 || injected > 0) {
                    displayBySection[@(s)] = display;
                    ApolloLog(@"[GeneralTable] section %ld: %ld native rows -> %lu displayed (%lu hidden, %lu injected)",
                              (long)s, (long)rowCount, (unsigned long)display.count,
                              (unsigned long)hidden, (unsigned long)injected);
                }
            }
        }
    } @catch (NSException *e) {
        ApolloLog(@"[GeneralTable] scan threw (%@); leaving the screen native", e);
        return;
    }

    if (displayBySection.count == 0 && sGTNativeRowConfigurations.count == 0) {
        ApolloLog(@"[GeneralTable] nothing matched (no hides, no anchors); screen left native");
        return;
    }

    ApolloGTMapState *map = [ApolloGTMapState new];
    map.displayRowsBySection = displayBySection;
    map.anchorsByInjection = anchors;
    ApolloGTProxy *proxy = [ApolloGTProxy proxyForVC:vc tableView:tv map:map];
    objc_setAssociatedObject(vc, kApolloGTProxyKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    tv.delegate = (id<UITableViewDelegate>)proxy;
    tv.dataSource = (id<UITableViewDataSource>)proxy;
    [tv reloadData];
}

// MARK: - append mode: scan + install, refresh

// Builds every native cell once (Eureka caches them per row anyway) to run the
// screen's configurators and find the section holding the appended row's
// section title, then installs the proxy in append mode. Rows Eureka has hidden
// at load (e.g. Disable Marking Posts Read on) aren't in the table, so the title
// should be one that is never hidden.
static void ApolloGTScanAndInstallAppended(UIViewController *vc, ApolloNativeSettingsScreen screen,
                                           const char *screenTag) {
    if (objc_getAssociatedObject(vc, kApolloGTProxyKey)) return;
    ApolloGTAppendedRow *appended = nil;
    for (ApolloGTAppendedRow *row in sGTAppendedRows) {
        if (row.screen == screen) { appended = row; break; }
    }
    ApolloGTAppendedSection *appendedSectionSpec = nil;
    for (ApolloGTAppendedSection *section in sGTAppendedSections) {
        if (section.screen == screen) { appendedSectionSpec = section; break; }
    }
    BOOL hasConfigurations = NO;
    for (ApolloGTNativeRowConfiguration *configuration in sGTNativeRowConfigurations) {
        if (configuration.screen == screen) { hasConfigurations = YES; break; }
    }
    if (!appended && !appendedSectionSpec && !hasConfigurations) return;
    UITableView *tv = ApolloGTFindTable(vc);
    if (!tv) {
        ApolloLog(@"[GeneralTable] %s: no table view found; leaving the screen native", screenTag);
        return;
    }

    NSInteger appendedSection = -1;
    id<UITableViewDataSource> ds = (id<UITableViewDataSource>)vc;
    @try {
        @autoreleasepool {
            NSInteger sections = [ds numberOfSectionsInTableView:tv];
            for (NSInteger s = 0; s < sections; s++) {
                NSInteger rowCount = [ds tableView:tv numberOfRowsInSection:s];
                for (NSInteger r = 0; r < rowCount; r++) {
                    UITableViewCell *cell = [ds tableView:tv
                                    cellForRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:s]];
                    ApolloGTApplyNativeRowConfigurations(vc, cell);
                    if (appendedSection < 0 && appended &&
                        ApolloGeneralTableCellHasTitle(cell, appended.sectionTitle)) {
                        appendedSection = s;
                    }
                }
            }
        }
    } @catch (NSException *e) {
        ApolloLog(@"[GeneralTable] %s: scan threw (%@); leaving the screen native", screenTag, e);
        return;
    }

    if (appended && appendedSection < 0) {
        ApolloLog(@"[GeneralTable] %s: no row titled '%@'; nothing appended", screenTag, appended.sectionTitle);
        appended = nil;
        if (!appendedSectionSpec && !hasConfigurations) return;
    }

    ApolloGTMapState *map = [ApolloGTMapState new];
    map.displayRowsBySection = @{};
    map.anchorsByInjection = @{};
    map.appended = appended;
    map.appendedSection = appendedSection;
    map.appendedVisible = appended ? ApolloGTAppendedRowWantsVisible(appended) : NO;
    map.appendedSectionSpec = appendedSectionSpec;
    map.appendedSectionRows = appendedSectionSpec ? ApolloGTAppendedSectionWantedRows(appendedSectionSpec) : 0;
    ApolloGTProxy *proxy = [ApolloGTProxy proxyForVC:vc tableView:tv map:map];
    objc_setAssociatedObject(vc, kApolloGTProxyKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    tv.delegate = (id<UITableViewDelegate>)proxy;
    tv.dataSource = (id<UITableViewDataSource>)proxy;
    [tv reloadData];
    ApolloLog(@"[GeneralTable] %s: proxy installed (appended row %@ in section %ld, appended section %@ with %ld rows)",
              screenTag, appended ? (map.appendedVisible ? @"shown" : @"hidden") : @"none", (long)appendedSection,
              appendedSectionSpec ? @"registered" : @"none", (long)map.appendedSectionRows);
}

void ApolloNativeSettingsRefreshAppendedRow(UIViewController *vc) {
    if (!vc) return;
    ApolloGTProxy *proxy = objc_getAssociatedObject(vc, kApolloGTProxyKey);
    ApolloGTMapState *map = [proxy gtMap];
    if (!map.appended) return;
    BOOL want = ApolloGTAppendedRowWantsVisible(map.appended);
    if (want == map.appendedVisible) return;
    UITableView *tv = [proxy gtTableView];
    if (!tv || tv.dataSource != (id)proxy) {
        map.appendedVisible = want;   // no live table to animate; the next load reads it
        return;
    }
    // Our own update, after the native one has finished: the slot sits at the
    // section's current native count either way.
    NSIndexPath *slot = [NSIndexPath indexPathForRow:[proxy nativeRowCountInSection:map.appendedSection vc:vc]
                                           inSection:map.appendedSection];
    [tv beginUpdates];
    map.appendedVisible = want;
    if (want) [tv insertRowsAtIndexPaths:@[ slot ] withRowAnimation:UITableViewRowAnimationFade];
    else [tv deleteRowsAtIndexPaths:@[ slot ] withRowAnimation:UITableViewRowAnimationFade];
    [tv endUpdates];
    ApolloLog(@"[GeneralTable] appended row %@ at row %ld", want ? @"inserted" : @"deleted", (long)slot.row);
}

void ApolloNativeSettingsRefreshAppendedSection(UIViewController *vc) {
    if (!vc) return;
    ApolloGTProxy *proxy = objc_getAssociatedObject(vc, kApolloGTProxyKey);
    ApolloGTMapState *map = [proxy gtMap];
    if (!map.appendedSectionSpec) return;
    NSInteger want = ApolloGTAppendedSectionWantedRows(map.appendedSectionSpec);
    NSInteger shown = map.appendedSectionRows;
    if (want == shown) return;
    UITableView *tv = [proxy gtTableView];
    if (!tv || tv.dataSource != (id)proxy) {
        map.appendedSectionRows = want;   // no live table to animate; the next load reads it
        return;
    }
    NSInteger section = [proxy nativeSectionCountForVC:vc];
    [tv beginUpdates];
    map.appendedSectionRows = want;
    if (shown == 0) {
        [tv insertSections:[NSIndexSet indexSetWithIndex:section] withRowAnimation:UITableViewRowAnimationFade];
    } else if (want == 0) {
        [tv deleteSections:[NSIndexSet indexSetWithIndex:section] withRowAnimation:UITableViewRowAnimationFade];
    } else {
        // Only trailing rows come and go (e.g. a Reset row).
        NSMutableArray<NSIndexPath *> *paths = [NSMutableArray array];
        for (NSInteger r = MIN(shown, want); r < MAX(shown, want); r++) {
            [paths addObject:[NSIndexPath indexPathForRow:r inSection:section]];
        }
        if (want > shown) [tv insertRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationFade];
        else [tv deleteRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationFade];
    }
    [tv endUpdates];
    ApolloLog(@"[GeneralTable] appended section rows %ld -> %ld", (long)shown, (long)want);
}

// MARK: - hooks

%hook SettingsGeneralViewController

- (void)viewDidLoad {
    %orig;   // Eureka builds the form and claims the table's delegate/dataSource here
    sApolloGTActiveVC = self;
    ApolloGTScanAndInstall(self);
}

// The subclass implements viewDidLayoutSubviews (no viewWillAppear override
// exists to hook), so the defensive delegate re-assert lives here. A pointer
// compare per layout pass; the reinstall branch never runs in practice (see the
// file header) and this writes no layout inputs, so no layout-loop risk.
- (void)viewDidLayoutSubviews {
    %orig;
    ApolloGTProxy *proxy = objc_getAssociatedObject(self, kApolloGTProxyKey);
    [proxy reassertOnTable];
}

%end

%group ApolloGTMarkReadScreen
%hook SettingsMarkReadHidingPostsViewController

- (void)viewDidLoad {
    %orig;   // Eureka builds the form (hidden conditions applied) and claims the table here
    ApolloGTScanAndInstallAppended(self, ApolloNativeSettingsScreenMarkReadHidingPosts, "MarkReadHidingPosts");
}

// Choices or the account can change while the screen is covered (another tab).
// After the transition, not in viewWillAppear: (src/settings/README.md: an
// update there can move the list through UIKit's scroll restore).
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    ApolloNativeSettingsRefreshAppendedSection(self);
}

// Not implemented by this subclass, so this is added as an override whose %orig
// is the inherited implementation. Same defensive re-assert as General's.
- (void)viewDidLayoutSubviews {
    %orig;
    ApolloGTProxy *proxy = objc_getAssociatedObject(self, kApolloGTProxyKey);
    [proxy reassertOnTable];
}

%end
%end

%ctor {
    %init(SettingsGeneralViewController = objc_getClass("_TtC6Apollo29SettingsGeneralViewController"));
    Class markRead = ApolloGTMarkReadScreenClass();
    if (markRead) {
        %init(ApolloGTMarkReadScreen, SettingsMarkReadHidingPostsViewController = markRead);
    } else {
        // Tripwire: a renamed class leaves Mark Read / Hiding Posts native (fail-soft).
        ApolloLog(@"[GeneralTable] Mark Read / Hiding Posts hooks NOT installed (class missing)");
    }
}
