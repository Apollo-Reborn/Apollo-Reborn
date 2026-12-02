#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// The red bar Reddit's website shows a suspended account ("This account has 7
// days left on its ban", "This account has been permanently banned"), as a
// drop-down banner over the top of the app. Shown
// for the ACTIVE account while ApolloAccountIsSuspended says so: once when the
// suspension is first learned or Reddit's answer about it changes, then as a
// reminder on launch, on a return to the app or on switching to that account,
// at most once a day (once a week for a permanent suspension, which has no
// days left to count). When Reddit's limit on the suspended account starts and
// that reminder is due, the banner names the limit; a limit that starts in
// between gets the ordinary rate-limit notice, since a suspended API-Key-Free
// account is limited in most sessions and a banner for each limit came back on
// every launch. One limit is announced once: it lasts up to ten minutes, and
// every refused request and every return to the app during it used to bring
// the banner down again (ApolloSuspensionBannerIsDue has the rules). While
// something is presented over the app's screens it waits for that to close.
// It leaves on its own, on a swipe up, or on a tap, which opens Reddit's
// notifications page in Apollo, where Reddit's notice about it is (it isn't a
// message, so Apollo's Inbox doesn't have it).
//
// Seeing it less: the ••• button on the banner offers "Remind Me in a Week"
// and "Don't Remind Me Again" for that account's suspension, and the
// Suspension Banner switch in Accounts & API Keys (UDKeySuspensionBannerEnabled)
// turns it off for every account. While it is off or held back for an account,
// that account's rate limits get the ordinary rate-limit notice.

#ifdef __cplusplus
extern "C" {
#endif

// Registers the observers (suspension changes, app becoming active, account
// switches). Call once, from %ctor.
void ApolloSuspensionBannerInstall(void);

// Reddit is refusing the active API-Key-Free account's requests
// (ApolloWebJSONOptionalReadBackoff). When that account is suspended and its
// banner is due, this shows the banner with the wait in it and returns YES,
// and the caller skips its own rate-limit notice: Reddit gives a suspended
// account a far smaller budget, so the suspension is the reason. NO (and
// nothing shown) for any other account, for a suspended one whose banner is
// off or held back, and for one whose banner has been up recently enough
// (today, or this week when the suspension is permanent): the caller's
// ordinary notice announces that limit. YES doesn't mean a banner went up: a
// limit it has already announced isn't announced again. `backAfterAway` is NO
// when the limit has just started and YES when the user has come back to the
// app after a while away and it still holds, which is worth one reminder.
// Main thread.
BOOL ApolloSuspensionBannerShowForRateLimit(BOOL backAfterAway);

// The Suspension Banner switch changed (sSuspensionBannerEnabled is already
// set). Off takes down a banner that is up or waiting; on undoes every "Remind
// Me in a Week" and "Don't Remind Me Again", so the switch is also the way to
// get those reminders back. Main thread.
void ApolloSuspensionBannerSettingDidChange(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
