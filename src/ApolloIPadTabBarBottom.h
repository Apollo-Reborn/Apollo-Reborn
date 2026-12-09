#import <UIKit/UIKit.h>

__BEGIN_DECLS

// YES when Liquid Glass on iPad shows its tabs at the top. UIKit's minimize
// can't move them, so Hide Bars on Scroll has to.
BOOL ApolloIPadTabsNeedScrollHiding(void);

// Tab Bar Position is Bottom and applies (iPad Layout keeps the tabs at the top).
BOOL ApolloIPadTabsAtBottom(void);

// Move the iPad top tabs with the header: hidden when the header is.
void ApolloIPadTopTabsSetHeaderHidden(UITabBarController *tabs, BOOL hidden, BOOL animated);

// What an iPad tab draws in place of its name: the account's avatar with
// Profile Picture Tab Icon, else the tab's icon with Icon-Only Tab Bar, else nil.
UIImage *ApolloIPadTabGlyph(UITabBarItem *item, BOOL *isAvatar);

// The image view host keeps for that glyph, added on first use and removed for
// nil. The caller positions it; the name stays laid out so the tab keeps its width.
UIImageView *ApolloIPadTabGlyphView(UIView *host, UIImage *glyph, BOOL isAvatar);

// The size a glyph view is drawn at.
CGSize ApolloIPadTabGlyphSize(UIImageView *glyphView);

// With Icon-Only every tab is as wide as the average tab name in font, so the
// icons sit evenly and the bar keeps its width. 0 when Icon-Only is off.
CGFloat ApolloIPadTabEvenTitleWidth(UIFont *font);

__END_DECLS
