#import "ApolloSettingsForm.h"

// "Open in App" settings sub-screen, reached from the disclosure row injected
// into Apollo's native Settings → General → Open Links section (see
// ApolloSettingsNativeInjections.xm).
//
// Holds the "open this kind of link in a dedicated app" toggles Apollo has no
// native setting for — Bluesky / GitHub / Steam (UDKeyOpenLinksIn*App) — plus
// where YouTube videos open (ApolloYouTubeLinks.h) and a mirror of Apollo's own
// "Open Links in" browser picker. Both use Apollo's native defaults keys; the
// native General → Other rows are hidden (ApolloSettingsNativeInjections.xm).
// Declarative form — see -buildForm.
@interface ApolloOpenInAppViewController : ApolloSettingsFormViewController
@end
