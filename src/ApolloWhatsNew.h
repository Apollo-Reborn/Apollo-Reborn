#import <Foundation/Foundation.h>

// Defined in ApolloWhatsNew.xm (Objective-C++) and wrapped in extern "C" so
// any caller, .m or .xm, links against the unmangled names, matching the note
// on ApolloSanitizedHoldSpeed in ApolloState.h.
#ifdef __cplusplus
extern "C" {
#endif

// Presents the "What's New" sheet over the current top view controller if the
// running TWEAK_VERSION has curated content (whats-new/releases/*.json) the
// user hasn't seen yet. An absent seen-marker counts as unseen — it is
// indistinguishable between a fresh install and an upgrade from a build that
// predates this feature, and the upgrade case is the target audience (see the
// gating doc in ApolloWhatsNew.xm). Safe to call from any thread; hops to
// main itself. Idempotent once a presentation commits for the current version.
void ApolloWhatsNewPresentIfNeeded(void);

// YES when this version (or its x.y.0 release) has What's New highlights to show.
BOOL ApolloWhatsNewAvailable(void);

// "4.2.0": the version the sheet's header shows.
NSString *ApolloWhatsNewVersion(void);

// Presents this version's What's New sheet on demand (the Settings row). Leaves the seen-marker
// alone. Safe to call from any thread.
void ApolloWhatsNewPresent(void);

#ifdef __cplusplus
}
#endif
