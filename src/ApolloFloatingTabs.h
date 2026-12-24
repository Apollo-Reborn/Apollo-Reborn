// ApolloFloatingTabs — cross-module entry points for the Floating Tabs feature
// (chat-heads-style bubbles that keep up to 8 posts and subreddits open; see
// ApolloFloatingTabs.xm for the full feature doc).
//
// These functions are safe to call any time on the main thread, including when
// the feature was never used this launch (they no-op without side effects).

#import <Foundation/Foundation.h>

__BEGIN_DECLS

// Close every floating tab and tear the overlay window down. Called by the
// settings master toggle when Floating Tabs is switched OFF (bubbles must
// not survive the feature being disabled), and usable as a general panic
// teardown.
void ApolloFloatingTabsCloseAll(void);

// Re-evaluate magnet state after the Magnetic Stacking toggle changes: turning
// it OFF fans every existing pile apart (bubbles must never be stuck in a
// stack the user can no longer form), turning it ON does nothing retroactive.
void ApolloFloatingTabsMagnetSettingChanged(void);

// Show Outside Apollo: whether this device and build can show the tabs in the
// Dynamic Island and on the Lock Screen, whether iOS Settings lets Apollo, and
// the toggle's change (off takes them down at once, on starts at the next exit).
BOOL ApolloFloatingTabsOutsideSupported(void);
BOOL ApolloFloatingTabsOutsideAllowed(void);
void ApolloFloatingTabsOutsideSettingChanged(void);

// Opens the tab an apollo://reborn/tab?key=… link names. NO = the app isn't up
// yet, try again; a key no open tab has counts as done.
BOOL ApolloFloatingTabsOpenTabWithKey(NSString *key);

// The comment sort (RDKCommentSortingMethod raw, 1-8, Live Update included)
// a floating tab remembers for the post it is reopening cold through Apollo's
// URL router, published for the few seconds that open takes; 0 when no tab is
// reopening that post. ApolloURLOpenCommentSort.xm puts it at the top of its
// sort chain so the thread comes back on the sort the user left it on.
// `postID` may be a bare id or a t3_ fullname, any case.
int64_t ApolloFloatingTabsPendingCommentSortForPost(NSString *postID);

#if APOLLO_SIM_BUILD
// Headless sim driver for the "floattab ..." debug-bridge command
// (ApolloSimDebugTap.xm): keep / tap N / close N / release N cx cy vx vy /
// preview N commit|cancel / state. Never compiled into device builds.
void ApolloFloatingTabsDebugCommand(NSString *payload);
#endif

__END_DECLS
