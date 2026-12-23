#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

/// Accessibility identifier on the Liquid Glass formatting strip. Walkers that
/// look for Apollo's own toolbar controls (GIF injection, media gating, accent
/// tint) skip this subtree.
extern NSString *const ApolloComposerGlassToolbarIdentifier;

/// Re-mirror the native toolbar's state (enabled, gating dimming) onto the
/// glass strip after a control inside `view`'s QuickBarKeyboardView changed
/// outside a layout pass. No-op when `view` isn't in a composer toolbar.
void ApolloComposerGlassToolbarSetNeedsSync(UIView *_Nullable view);

/// The strip's icons, also used by the classic toolbar and the settings screen:
/// `image` fitted into the 24pt box the glass menus use, as a template, and the
/// GIF chip's bordered label as an icon.
UIImage *_Nullable ApolloComposerGlassFittedIcon(UIImage *_Nullable image);
UIImage *ApolloComposerGlassGIFIcon(void);

/// The settings preview slides like the strip, so a drag on it is its own too:
/// Apollo's Back and Forward swipes leave it alone, as they do the strip's.
/// Call when it joins a window; only a controller above it is told.
void ApolloComposerGlassToolbarKeepPreviewDrags(UIScrollView *previewStrip);

__END_DECLS
NS_ASSUME_NONNULL_END
