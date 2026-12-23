// Issue #217: on a Mac, a window gaining or losing focus must not look like a
// light/dark change to Apollo. Uses UIKit's real trait collections (the test
// builds for Mac Catalyst), so it also fails if UIKit's own rules change.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// Stand-in for Apollo's window with the same check as the app's
// -[ThemeableWindow traitCollectionDidChange:].
@interface _TtC6Apollo15ThemeableWindow : NSObject
@property (nonatomic, strong) UITraitCollection *traitCollection;
@property (nonatomic) NSInteger retheme;
@property (nonatomic) NSInteger calls;
@property (nonatomic, strong) UITraitCollection *received;
- (void)traitCollectionDidChange:(UITraitCollection *)previous;
@end
@implementation _TtC6Apollo15ThemeableWindow
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    self.calls++;
    self.received = previous;
    if (previous && [previous hasDifferentColorAppearanceComparedToTraitCollection:self.traitCollection]) self.retheme++;
}
@end

// PRODUCTION_MAC_FOCUS_THEME

%ctor { %init; }

static UITraitCollection *Traits(UIUserInterfaceStyle style, UIUserInterfaceActiveAppearance active) {
    return [UITraitCollection traitCollectionWithTraitsFromCollections:@[
        [UITraitCollection traitCollectionWithUserInterfaceStyle:style],
        [UITraitCollection traitCollectionWithActiveAppearance:active],
        [UITraitCollection traitCollectionWithDisplayScale:2],
        [UITraitCollection traitCollectionWithUserInterfaceIdiom:UIUserInterfaceIdiomPad],
        [UITraitCollection traitCollectionWithPreferredContentSizeCategory:UIContentSizeCategoryLarge],
    ]];
}

static int sFailures, sPasses;
static void Expect(BOOL ok, const char *what) {
    if (ok) { sPasses++; printf("PASS %s\n", what); }
    else { sFailures++; printf("FAIL %s\n", what); }
}

static _TtC6Apollo15ThemeableWindow *Change(UITraitCollection *from, UITraitCollection *to) {
    _TtC6Apollo15ThemeableWindow *window = [_TtC6Apollo15ThemeableWindow new];
    window.traitCollection = to;
    [window traitCollectionDidChange:from];
    return window;
}

int main(void) {
    @autoreleasepool {
        const UIUserInterfaceStyle dark = UIUserInterfaceStyleDark, light = UIUserInterfaceStyleLight;
        const UIUserInterfaceActiveAppearance on = UIUserInterfaceActiveAppearanceActive;
        const UIUserInterfaceActiveAppearance off = UIUserInterfaceActiveAppearanceInactive;
        const UIUserInterfaceActiveAppearance unset = UIUserInterfaceActiveAppearanceUnspecified;

        Expect([Traits(dark, on) hasDifferentColorAppearanceComparedToTraitCollection:Traits(dark, off)],
               "UIKit still counts window focus as a color change (the reason for the fix)");

        Expect(Change(Traits(dark, on), Traits(dark, off)).retheme == 0, "losing focus in dark does not re-theme");
        Expect(Change(Traits(dark, off), Traits(dark, on)).retheme == 0, "gaining focus in dark does not re-theme");
        Expect(Change(Traits(light, on), Traits(light, off)).retheme == 0, "losing focus in light does not re-theme");
        Expect(Change(Traits(light, off), Traits(light, on)).retheme == 0, "gaining focus in light does not re-theme");
        Expect(Change(Traits(dark, unset), Traits(dark, on)).retheme == 0, "first focus after launch does not re-theme");

        Expect(Change(Traits(light, on), Traits(dark, on)).retheme == 1, "light to dark re-themes");
        Expect(Change(Traits(dark, on), Traits(light, on)).retheme == 1, "dark to light re-themes");
        Expect(Change(Traits(dark, off), Traits(light, off)).retheme == 1, "a theme change while unfocused re-themes");
        Expect(Change(Traits(light, off), Traits(dark, on)).retheme == 1, "a theme change together with focus re-themes");

        UITraitCollection *previous = Traits(dark, on);
        Expect(Change(previous, Traits(light, on)).received == previous, "same focus passes the original traits through (iPhone path)");
        Expect(Change(nil, Traits(dark, on)).received == nil, "missing previous traits stay missing");

        _TtC6Apollo15ThemeableWindow *window = Change(Traits(dark, on), Traits(dark, off));
        Expect(window.calls == 1, "Apollo's own handler still runs on a focus change");
        Expect(window.received.userInterfaceStyle == dark && window.received.displayScale == 2 &&
               window.received.userInterfaceIdiom == UIUserInterfaceIdiomPad &&
               [window.received.preferredContentSizeCategory isEqualToString:UIContentSizeCategoryLarge],
               "only the focus trait is replaced");
    }
    printf("%d passed, %d failed\n", sPasses, sFailures);
    return sFailures ? 1 : 0;
}
