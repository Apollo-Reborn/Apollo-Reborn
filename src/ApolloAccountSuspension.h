#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Reddit's site-wide account suspension ("Your account has been temporarily
// banned"), per signed-in account.
//
// Reddit's website shows a suspended account a red bar on every page. Apollo
// shows nothing: reads keep working, a comment or post comes back as a bare
// HTTP 403 ("Authentication Error"), and an API-Key-Free account gets a much
// smaller request budget from Reddit while it lasts (measured 2026-11-22 on two
// suspended accounts: 100 units per ten minutes at 4 units a request, where the
// same session was unmetered before), which shows up as "Reddit Rate Limit
// Reached" a minute after opening the app. None of that says why.
//
// Reddit reports the suspension on the account's own user object:
//   is_suspended                true / false
//   suspension_expiration_utc   epoch seconds, or null when it has no end date
// No end date is a permanent suspension: for an account that answers
// is_suspended true with a null end, Reddit's website bar reads "This account
// has been permanently banned".
// That object comes back from GET api/v1/me (API-key accounts), from
// api/me.json (the API-Key-Free session check) and from the account's own
// user/<name>/about, all of which Apollo or the tweak already request. This
// module only reads those answers; it never sends a request of its own.
//
// Foundation-only, so the .m compiles straight into a host-side test
// (tests/run_account_suspension_tests.sh). Thread-safe.

#ifdef __cplusplus
extern "C" {
#endif

// Posted on the main queue when an account's suspension starts, ends or gets a
// different end date. userInfo: @"username" (lowercased).
extern NSString *const ApolloAccountSuspensionDidChangeNotification;

// Reads a response RedditKit just delivered. `clientUsername` is the account
// the request was sent for (nil when its client hasn't loaded its user yet);
// `path` is RedditKit's relative path ("api/v1/me", "user/name/about.json").
// Only the three account-object reads above are looked at, and only when the
// object describes that same account: another user's about.json also carries
// is_suspended, and says nothing about ours. Returns YES when stored state
// changed.
BOOL ApolloAccountSuspensionNoteResponse(NSString *_Nullable clientUsername, NSString *_Nullable method,
                                         NSString *_Nullable path, id _Nullable responseObject);

// Reads Reddit's own description of `username` (the "data" of api/me.json or
// about.json, or the whole api/v1/me object). An object with no is_suspended
// boolean changes nothing: an answer that doesn't say is not an answer of
// "not suspended". Returns YES when stored state changed.
BOOL ApolloAccountSuspensionNoteUserData(NSString *username, NSDictionary *_Nullable userData);

// Whether Reddit last reported `username` suspended and that suspension hasn't
// run out since. An end date in the past ends it without another answer.
BOOL ApolloAccountIsSuspended(NSString *_Nullable username);

// When the suspension ends, or nil when the account isn't suspended or Reddit
// gave no end date.
NSDate *_Nullable ApolloAccountSuspensionEnd(NSString *_Nullable username);

// Whether Reddit reports `username` suspended with no end date, which is how
// it reports a permanent suspension.
BOOL ApolloAccountSuspensionIsPermanent(NSString *_Nullable username);

// "7 days left", "1 day left", "5 hours left", "Less than an hour left"; nil
// when the account isn't suspended or Reddit gave no end date. Rounded up, the
// way Reddit's own bar counts ("7 days left" for 6 days 23 hours).
NSString *_Nullable ApolloAccountSuspensionTimeLeftText(NSString *_Nullable username);

// Drops what's stored for accounts that aren't in `usernames` any more (the
// signed-in accounts), so a removed account leaves nothing behind.
void ApolloAccountSuspensionKeepOnly(NSSet<NSString *> *usernames);

// Why the banner (ApolloSuspensionBanner.h) is being asked for.
typedef NS_ENUM(NSInteger, ApolloSuspensionBannerOccasion) {
    // Launch, a return to the app, an account switch: nothing just happened.
    ApolloSuspensionBannerOccasionUnprompted = 0,
    // Reddit has just started refusing the account's requests.
    ApolloSuspensionBannerOccasionLimitStarted,
    // Back in the app after a while away, and Reddit is still refusing them.
    ApolloSuspensionBannerOccasionBackDuringLimit,
};

// An unprompted banner is a reminder, and it is kept to once per account in
// this long: a day while the suspension has an end date (the days left on it
// change daily), a week once it is permanent (nothing about it changes).
extern const NSTimeInterval ApolloSuspensionBannerQuietPeriodTemporary;
extern const NSTimeInterval ApolloSuspensionBannerQuietPeriodPermanent;
// A banner that went up within this long is still the notice on screen, or
// just was: a limit starting then is added to it.
extern const NSTimeInterval ApolloSuspensionBannerReminderGap;
// How long "Remind Me in a Week" on the banner holds it back.
extern const NSTimeInterval ApolloSuspensionBannerSnoozeLength;

// Whether one account's banner is due. Every time is in epoch seconds; 0 means
// "never": `lastShownAt` is when its banner last went up, `quietPeriod` how
// long an unprompted one waits after that, `limitEndsAt` when Reddit's limit
// on it resets (0 or a past time: it isn't limited), and `announcedLimitEndsAt`
// the reset time of the limit its banner last named.
//   Unprompted          once per `quietPeriod`. A `lastShownAt` later than
//                       `now` (the clock was set back) counts as never.
//   LimitStarted        when a reminder is due by that same rule, or the
//                       banner went up within ApolloSuspensionBannerReminderGap
//                       (it is then put up again naming the limit, in place of
//                       a second notice), and never for a limit whose banner
//                       has already been up, however often a request is
//                       refused or the app comes forward. A suspended
//                       API-Key-Free account is limited in most sessions, so a
//                       banner for every limit was a banner on every launch.
//   BackDuringLimit     only while the limit lasts, and only when a reminder
//                       is due.
// A limit the banner isn't due for gets the ordinary rate-limit notice
// (ApolloSuspensionBannerShowForRateLimit returns NO).
BOOL ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasion occasion, NSTimeInterval now, NSTimeInterval lastShownAt,
                                 NSTimeInterval quietPeriod, NSTimeInterval limitEndsAt, NSTimeInterval announcedLimitEndsAt);

// What is remembered about one account's banner, for the suspension the
// account has now. Stored with the suspension itself, so it survives a
// relaunch: iOS ends the app in the background all the time, and a banner that
// only remembered its last showing in memory came back on every fresh launch.
// All of it is dropped when Reddit's answer about the account changes (the
// suspension ends, starts again, or gets another end date, such as a 7-day one
// turning permanent): that is news, and it is shown once whatever was chosen
// for the suspension before it. Each call is a no-op (or 0 / NO) for an
// account that isn't suspended.

// When the account's banner last went up, in epoch seconds; 0 for never.
NSTimeInterval ApolloAccountSuspensionBannerLastShown(NSString *_Nullable username);
// The banner has just gone up.
void ApolloAccountSuspensionBannerNoteShown(NSString *_Nullable username);
// ApolloSuspensionBannerQuietPeriodPermanent or ...Temporary, by the
// suspension the account has now.
NSTimeInterval ApolloAccountSuspensionBannerQuietPeriod(NSString *_Nullable username);
// "Remind Me in a Week" on the banner: no banner for the account for
// ApolloSuspensionBannerSnoozeLength.
void ApolloAccountSuspensionBannerSnooze(NSString *_Nullable username);
// "Don't Remind Me Again" on the banner: no banner for this suspension again.
void ApolloAccountSuspensionBannerSilence(NSString *_Nullable username);
// Whether one of those two choices is holding the account's banner back now.
BOOL ApolloAccountSuspensionBannerIsSilenced(NSString *_Nullable username);
// Undoes both choices for every account, keeping when each banner was last up
// (the Settings switch turned back on: the way to get the reminders back).
void ApolloAccountSuspensionBannerForgetChoices(void);

// Tests only: a fixed clock (epoch seconds; 0 restores the real one), and a
// reload of the stored state.
void ApolloAccountSuspensionSetNowForTesting(NSTimeInterval now);
void ApolloAccountSuspensionReloadForTesting(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
