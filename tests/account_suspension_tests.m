#import <Foundation/Foundation.h>
#import "ApolloAccountSuspension.h"

// Exercises src/ApolloAccountSuspension.m as shipped: which Reddit answers count as the account's
// own description, what they change, when a suspension runs out, and what survives a relaunch.
// The two account objects are the fields Reddit returned for two suspended accounts on 2026-11-22.

static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { failures++; NSLog(@"FAIL: %s", msg); } } while (0)

static const NSTimeInterval kNow = 1795305600.0 + 62400.0;   // 2026-11-22 17:20 UTC
static const NSTimeInterval kEnd = 1795937507.0;             // Reddit's suspension_expiration_utc

static NSDictionary *User(NSString *name, id suspended, id expiration) {
    NSMutableDictionary *user = [@{ @"name": name, @"has_verified_email": @YES } mutableCopy];
    if (suspended) user[@"is_suspended"] = suspended;
    if (expiration) user[@"suspension_expiration_utc"] = expiration;
    return user;
}

static void Reset(void) {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"AccountSuspensions"];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"AccountSuspensionReminders"];
    ApolloAccountSuspensionReloadForTesting();
    ApolloAccountSuspensionSetNowForTesting(kNow);
}

int main(void) {
    @autoreleasepool {
        Reset();
        // API-key account: GET api/v1/me is the account object itself.
        CHECK(!ApolloAccountIsSuspended(@"Rem"), "nothing stored: not suspended");
        CHECK(ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"api/v1/me", User(@"Rem", @YES, @(kEnd))), "api/v1/me suspended is a change");
        CHECK(ApolloAccountIsSuspended(@"REM"), "suspended, any casing");
        CHECK([ApolloAccountSuspensionEnd(@"rem") timeIntervalSince1970] == kEnd, "end date kept");
        CHECK([ApolloAccountSuspensionTimeLeftText(@"rem") isEqualToString:@"7 days left"], "6 days 7 hours rounds up to 7 days, like Reddit's bar");
        CHECK(!ApolloAccountSuspensionIsPermanent(@"rem"), "a suspension with an end date isn't permanent");
        CHECK(!ApolloAccountSuspensionIsPermanent(@"nobody") && !ApolloAccountSuspensionIsPermanent(nil), "an account that isn't suspended isn't permanently suspended");
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"api/v1/me", User(@"Rem", @YES, @(kEnd))), "same answer again is no change");

        // Answers that don't say.
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"api/v1/me", User(@"Rem", nil, nil)), "no is_suspended field changes nothing");
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"api/v1/me", @{ @"features": @{} }), "the web session's features-only api/v1/me changes nothing");
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"api/v1/me", User(@"Rem", [NSNull null], nil)), "null is_suspended changes nothing");
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"api/v1/me", @[ @"not", @"a", @"dictionary" ]), "a non-dictionary body changes nothing");
        CHECK(ApolloAccountIsSuspended(@"rem"), "still suspended after answers that don't say");

        // Reads that aren't the account's own description.
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"user/other/about.json", @{ @"data": User(@"other", @YES, nil) }), "another user's about.json isn't ours");
        CHECK(!ApolloAccountIsSuspended(@"other"), "another user's suspension isn't stored");
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"user/rem/about", @{ @"data": User(@"other", @NO, nil) }), "an object naming someone else is ignored");
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"api/v1/me", User(@"ichop", @YES, nil)), "a me answer for a different account than the client's is ignored");
        CHECK(!ApolloAccountIsSuspended(@"ichop"), "and stores nothing for that account");
        CHECK(!ApolloAccountSuspensionNoteResponse(nil, @"GET", @"user/gone/about", @{ @"data": User(@"gone", @YES, nil) }), "about.json with no known client is ignored");
        CHECK(!ApolloAccountIsSuspended(@"gone"), "and stores nothing");
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"POST", @"api/v1/me", User(@"Rem", @NO, nil)), "only reads");
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"api/v1/me/prefs", User(@"Rem", @NO, nil)), "api/v1/me/prefs is not the account object");
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"user/rem/about/extra", @{ @"data": User(@"rem", @NO, nil) }), "longer user paths are not about.json");
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"r/rem/about", @{ @"data": User(@"rem", @NO, nil) }), "a subreddit's about is not the account object");
        CHECK(ApolloAccountIsSuspended(@"rem"), "still suspended after reads that aren't ours");

        // The API-Key-Free forms: api/me.json and the account's own about.json wrap it in "data".
        CHECK(ApolloAccountSuspensionNoteResponse(nil, @"GET", @"/api/me.json", @{ @"kind": @"t2", @"data": User(@"iChop", @YES, @(kEnd)) }), "api/me.json before the client knows its user");
        CHECK(ApolloAccountIsSuspended(@"ichop"), "second account suspended on its own");
        CHECK(ApolloAccountSuspensionNoteResponse(@"ichop", @"GET", @"user/iChop/about.json?raw_json=1", @{ @"data": User(@"iChop", @YES, nil) }), "own about.json: end date gone is a change");
        CHECK(ApolloAccountSuspensionEnd(@"ichop") == nil, "no end date");
        CHECK(ApolloAccountSuspensionTimeLeftText(@"ichop") == nil, "no end date: no time-left text");
        CHECK(ApolloAccountIsSuspended(@"ichop"), "no end date is still suspended");
        CHECK(ApolloAccountSuspensionIsPermanent(@"IChop"), "no end date is a permanent suspension, any casing");

        // Survives a relaunch.
        ApolloAccountSuspensionReloadForTesting();
        CHECK(ApolloAccountIsSuspended(@"rem") && ApolloAccountIsSuspended(@"ichop"), "both stored across a relaunch");
        CHECK([ApolloAccountSuspensionEnd(@"rem") timeIntervalSince1970] == kEnd, "end date stored across a relaunch");
        CHECK(ApolloAccountSuspensionIsPermanent(@"ichop") && !ApolloAccountSuspensionIsPermanent(@"rem"), "permanent or not stored across a relaunch");

        // Time left, rounded up.
        ApolloAccountSuspensionSetNowForTesting(kEnd - 86400.0 - 1.0);
        CHECK([ApolloAccountSuspensionTimeLeftText(@"rem") isEqualToString:@"2 days left"], "a day and a second: 2 days");
        ApolloAccountSuspensionSetNowForTesting(kEnd - 86400.0);
        CHECK([ApolloAccountSuspensionTimeLeftText(@"rem") isEqualToString:@"1 day left"], "exactly a day");
        ApolloAccountSuspensionSetNowForTesting(kEnd - 86399.0);
        CHECK([ApolloAccountSuspensionTimeLeftText(@"rem") isEqualToString:@"1 day left"], "23:59:59 reads as a day, not 24 hours");
        ApolloAccountSuspensionSetNowForTesting(kEnd - 5.0 * 3600.0 + 60.0);
        CHECK([ApolloAccountSuspensionTimeLeftText(@"rem") isEqualToString:@"5 hours left"], "hours");
        ApolloAccountSuspensionSetNowForTesting(kEnd - 3600.0);
        CHECK([ApolloAccountSuspensionTimeLeftText(@"rem") isEqualToString:@"1 hour left"], "one hour");
        ApolloAccountSuspensionSetNowForTesting(kEnd - 600.0);
        CHECK([ApolloAccountSuspensionTimeLeftText(@"rem") isEqualToString:@"Less than an hour left"], "under an hour");

        // The end date passing ends it with no answer from Reddit, and that is stored too.
        ApolloAccountSuspensionSetNowForTesting(kEnd);
        CHECK(!ApolloAccountIsSuspended(@"rem"), "over at its end date");
        CHECK(ApolloAccountSuspensionTimeLeftText(@"rem") == nil && ApolloAccountSuspensionEnd(@"rem") == nil, "nothing left to say once over");
        ApolloAccountSuspensionSetNowForTesting(kNow);
        ApolloAccountSuspensionReloadForTesting();
        CHECK(!ApolloAccountIsSuspended(@"rem"), "an expired entry doesn't come back with an earlier clock");
        CHECK(!ApolloAccountSuspensionIsPermanent(@"rem"), "a suspension that ran out isn't a permanent one");
        CHECK(ApolloAccountIsSuspended(@"ichop"), "the other account is untouched");

        // A suspension that runs out and is followed by one with no end date.
        CHECK(ApolloAccountSuspensionNoteResponse(@"rem", @"GET", @"api/me.json", @{ @"data": User(@"Rem", @YES, [NSNull null]) }), "suspended again with a null end date is a change");
        CHECK(ApolloAccountIsSuspended(@"rem") && ApolloAccountSuspensionIsPermanent(@"rem"), "and it is permanent");
        CHECK(ApolloAccountSuspensionTimeLeftText(@"rem") == nil, "with no time left to count");
        CHECK(ApolloAccountSuspensionNoteUserData(@"rem", User(@"Rem", @NO, nil)), "lifted again for the checks below");

        // Reddit saying it's over.
        CHECK(ApolloAccountSuspensionNoteUserData(@"ichop", User(@"iChop", @NO, nil)), "is_suspended false is a change");
        CHECK(!ApolloAccountIsSuspended(@"ichop"), "lifted");
        CHECK(!ApolloAccountSuspensionNoteUserData(@"ichop", User(@"iChop", @NO, nil)), "false again is no change");
        CHECK([[NSUserDefaults standardUserDefaults] objectForKey:@"AccountSuspensions"] == nil, "nothing left stored");

        // Removed accounts.
        ApolloAccountSuspensionNoteUserData(@"rem", User(@"Rem", @YES, @(kEnd)));
        ApolloAccountSuspensionNoteUserData(@"gone", User(@"gone", @YES, nil));
        ApolloAccountSuspensionKeepOnly([NSSet setWithArray:@[ @"Rem", @"someoneelse" ]]);
        CHECK(ApolloAccountIsSuspended(@"rem") && !ApolloAccountIsSuspended(@"gone"), "only signed-in accounts are kept");

        // When the banner is due. Times in epoch seconds; 0 = never.
        const NSTimeInterval t = 1000000.0;   // later than a week, so "a week ago" is still a time
        const NSTimeInterval day = ApolloSuspensionBannerQuietPeriodTemporary, week = ApolloSuspensionBannerQuietPeriodPermanent;
        const NSTimeInterval gap = ApolloSuspensionBannerReminderGap;
        CHECK(day == 86400.0 && week == 7.0 * 86400.0 && gap == 60.0, "a day between reminders, a week when it's permanent, and a minute in which a banner counts as just shown");
        CHECK(ApolloSuspensionBannerSnoozeLength == 7.0 * 86400.0, "Remind Me in a Week is a week");
        // Unprompted (launch, return to the app, account switch): once per quiet period.
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionUnprompted, t, 0, day, 0, 0), "never shown: due");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionUnprompted, t, t - 30.0, day, 0, 0), "shown 30 s ago: not again");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionUnprompted, t, t - day + 1.0, day, 0, 0), "a second short of the quiet period: not yet");
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionUnprompted, t, t - day, day, 0, 0), "the quiet period over: due");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionUnprompted, t + 2.0 * day, t, week, 0, 0), "two days on with a week's quiet period: not yet");
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionUnprompted, t + week, t, week, 0, 0), "a week on with a week's quiet period: due");
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionUnprompted, t, t + 3600.0, day, 0, 0), "a showing dated after now (clock set back): due");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionUnprompted, t, t - 30.0, day, t + 300.0, 0), "a limit running doesn't make an unprompted banner due");
        // The limit starting. The banner names it when a reminder is due by the rule above,
        // or when it went up within the last minute (it is put up again with the limit in it).
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t, 0, day, t + 300.0, 0), "first limit, never shown: due");
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t, t - 5.0, day, t + 300.0, 0), "a banner seconds earlier that named no limit: put up again naming it");
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t, t - gap + 1.0, day, t + 300.0, 0), "still within the minute: the same");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t, t - gap, day, t + 300.0, 0), "a banner a minute old is not on screen any more: the ordinary notice");
        // The report: a suspended API-Key-Free account is limited in most sessions, and the banner came back on every launch.
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t, t - 3600.0, day, t + 300.0, 0), "a limit an hour after the banner, on a fresh launch: not again today");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t, t - 2.0 * day, week, t + 300.0, 0), "a limit two days after a permanent suspension's banner: not again this week");
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t, t - day, day, t + 300.0, 0), "a limit a day after the banner: due, naming the limit");
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t, t - week, week, t + 300.0, 0), "a limit a week after a permanent suspension's banner: due");
        // One limit is announced once.
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t + 51.0, t, day, t + 300.0, t + 300.0), "the same limit, 51 s on (the first report's repeat): not again");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t + 299.0, t, day, t + 330.0, t + 300.0), "a refusal that moved the limit's end doesn't make it new");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t + 5.0, t, day, t + 300.0, t + 300.0), "nor does the banner having just gone up for it");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t + 300.0, t, day, t + 900.0, t + 300.0), "the announced limit over and another started the same day: the ordinary notice");
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionLimitStarted, t + day, t, day, t + day + 600.0, t + 300.0), "a limit the next day: due");
        // Back in the app while it's still limited: only when a reminder is due.
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionBackDuringLimit, t + 120.0, t, day, t + 300.0, t + 300.0), "two minutes after the banner, still limited: the ordinary reminder, not the banner again");
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionBackDuringLimit, t + day, t, day, t + day + 300.0, 0), "a day after the banner and limited: due");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionBackDuringLimit, t + day + 301.0, t, day, t + day + 300.0, 0), "the limit over: nothing to remind of");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionBackDuringLimit, t + day, t, day, 0, 0), "not limited: nothing to remind of");
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionBackDuringLimit, t, 0, day, t + 300.0, 0), "limited and never shown: due");
        CHECK(!ApolloSuspensionBannerIsDue((ApolloSuspensionBannerOccasion)99, t, 0, day, t + 300.0, 0), "an unknown occasion is never due");

        // What is remembered about an account's banner, and for how long.
        Reset();
        ApolloAccountSuspensionNoteUserData(@"rem", User(@"Rem", @YES, @(kEnd)));
        ApolloAccountSuspensionNoteUserData(@"ichop", User(@"iChop", @YES, nil));
        CHECK(ApolloAccountSuspensionBannerQuietPeriod(@"Rem") == day, "an end date: a reminder a day");
        CHECK(ApolloAccountSuspensionBannerQuietPeriod(@"iChop") == week, "permanent: a reminder a week");
        CHECK(ApolloAccountSuspensionBannerLastShown(@"rem") == 0, "no banner yet");
        ApolloAccountSuspensionBannerNoteShown(@"Rem");
        CHECK(ApolloAccountSuspensionBannerLastShown(@"REM") == kNow, "when it went up is kept, any casing");
        CHECK(ApolloAccountSuspensionBannerLastShown(@"ichop") == 0, "per account");
        // The report: a fresh launch showed the banner again every time.
        ApolloAccountSuspensionReloadForTesting();
        CHECK(ApolloAccountSuspensionBannerLastShown(@"rem") == kNow, "and it is still known after a relaunch");
        CHECK(!ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionUnprompted, kNow + 3600.0, ApolloAccountSuspensionBannerLastShown(@"rem"),
                                           ApolloAccountSuspensionBannerQuietPeriod(@"rem"), 0, 0), "so a launch an hour later doesn't show it again");
        CHECK(ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasionUnprompted, kNow + day, ApolloAccountSuspensionBannerLastShown(@"rem"),
                                          ApolloAccountSuspensionBannerQuietPeriod(@"rem"), 0, 0), "and one a day later does");

        // Remind Me in a Week.
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"ichop"), "nothing chosen: not held back");
        ApolloAccountSuspensionBannerSnooze(@"iChop");
        CHECK(ApolloAccountSuspensionBannerIsSilenced(@"ichop"), "held back after Remind Me in a Week");
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"rem"), "only that account");
        ApolloAccountSuspensionReloadForTesting();
        ApolloAccountSuspensionSetNowForTesting(kNow + week - 1.0);
        CHECK(ApolloAccountSuspensionBannerIsSilenced(@"ichop"), "still held back a second short of the week, across a relaunch");
        ApolloAccountSuspensionSetNowForTesting(kNow + week);
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"ichop"), "back after the week");
        ApolloAccountSuspensionSetNowForTesting(kNow - 30.0 * 86400.0);
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"ichop"), "a clock set back a month doesn't hold it back for a month");
        ApolloAccountSuspensionSetNowForTesting(kNow);

        // Don't Remind Me Again.
        ApolloAccountSuspensionBannerSilence(@"Rem");
        CHECK(ApolloAccountSuspensionBannerIsSilenced(@"rem"), "stopped after Don't Remind Me Again");
        ApolloAccountSuspensionReloadForTesting();
        ApolloAccountSuspensionSetNowForTesting(kEnd - 60.0);
        CHECK(ApolloAccountSuspensionBannerIsSilenced(@"rem"), "and still stopped days later, across a relaunch");
        ApolloAccountSuspensionSetNowForTesting(kNow);
        CHECK(ApolloAccountSuspensionBannerLastShown(@"rem") == kNow, "a choice keeps when the banner was last up");

        // The Settings switch turned back on undoes both choices and nothing else.
        ApolloAccountSuspensionBannerForgetChoices();
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"rem") && !ApolloAccountSuspensionBannerIsSilenced(@"ichop"), "both choices undone");
        ApolloAccountSuspensionReloadForTesting();
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"rem") && !ApolloAccountSuspensionBannerIsSilenced(@"ichop"), "and they stay undone after a relaunch");
        CHECK(ApolloAccountSuspensionBannerLastShown(@"rem") == kNow, "when the banner was last up is kept, so they don't all come back at once");
        CHECK(ApolloAccountIsSuspended(@"rem") && ApolloAccountIsSuspended(@"ichop"), "and the suspensions themselves are untouched");
        ApolloAccountSuspensionBannerForgetChoices();
        CHECK(ApolloAccountSuspensionBannerLastShown(@"rem") == kNow, "undoing with nothing chosen changes nothing");

        // Reddit's answer changing is news: nothing chosen for the old one applies.
        ApolloAccountSuspensionBannerSilence(@"rem");
        ApolloAccountSuspensionBannerSnooze(@"rem");
        CHECK(!ApolloAccountSuspensionNoteUserData(@"rem", User(@"Rem", @YES, @(kEnd))), "the same answer again is no change");
        CHECK(ApolloAccountSuspensionBannerIsSilenced(@"rem") && ApolloAccountSuspensionBannerLastShown(@"rem") == kNow, "and keeps what was chosen");
        CHECK(ApolloAccountSuspensionNoteUserData(@"rem", User(@"Rem", @YES, nil)), "the suspension turning permanent is a change");
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"rem") && ApolloAccountSuspensionBannerLastShown(@"rem") == 0, "which is shown whatever was chosen before");
        CHECK(ApolloAccountSuspensionBannerQuietPeriod(@"rem") == week, "and is reminded of weekly from then on");
        ApolloAccountSuspensionBannerSilence(@"rem");
        CHECK(ApolloAccountSuspensionNoteUserData(@"rem", User(@"Rem", @NO, nil)), "lifted");
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"rem"), "a lifted suspension leaves no choice behind");
        CHECK(ApolloAccountSuspensionNoteUserData(@"rem", User(@"Rem", @YES, nil)), "suspended again");
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"rem") && ApolloAccountSuspensionBannerLastShown(@"rem") == 0, "a new suspension starts with nothing remembered");

        // A suspension that runs out takes what was remembered with it.
        ApolloAccountSuspensionNoteUserData(@"rem", User(@"Rem", @YES, @(kEnd)));
        ApolloAccountSuspensionBannerNoteShown(@"rem");
        ApolloAccountSuspensionBannerSilence(@"rem");
        ApolloAccountSuspensionSetNowForTesting(kEnd);
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"rem") && ApolloAccountSuspensionBannerLastShown(@"rem") == 0, "over at its end date: nothing remembered");
        CHECK([[NSUserDefaults standardUserDefaults] dictionaryForKey:@"AccountSuspensionReminders"][@"rem"] == nil, "or left stored");
        ApolloAccountSuspensionSetNowForTesting(kNow);
        ApolloAccountSuspensionReloadForTesting();
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"rem") && ApolloAccountSuspensionBannerLastShown(@"rem") == 0, "and it stays gone with an earlier clock");

        // Accounts that aren't suspended, and removed ones.
        ApolloAccountSuspensionBannerNoteShown(@"nobody");
        ApolloAccountSuspensionBannerSnooze(@"nobody");
        ApolloAccountSuspensionBannerSilence(@"nobody");
        ApolloAccountSuspensionBannerNoteShown(nil);
        ApolloAccountSuspensionBannerSnooze(nil);
        ApolloAccountSuspensionBannerSilence(nil);
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"nobody") && ApolloAccountSuspensionBannerLastShown(@"nobody") == 0, "nothing is remembered for an account that isn't suspended");
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(nil) && ApolloAccountSuspensionBannerLastShown(nil) == 0, "or for no account");
        CHECK([[NSUserDefaults standardUserDefaults] dictionaryForKey:@"AccountSuspensionReminders"][@"nobody"] == nil, "and nothing is stored for one");
        CHECK(ApolloAccountSuspensionBannerQuietPeriod(@"nobody") == day, "and its quiet period is the short one");
        ApolloAccountSuspensionBannerSilence(@"ichop");
        ApolloAccountSuspensionKeepOnly([NSSet setWithArray:@[ @"someoneelse" ]]);
        CHECK([[NSUserDefaults standardUserDefaults] objectForKey:@"AccountSuspensionReminders"] == nil, "a removed account leaves no reminder choice behind");
        CHECK([[NSUserDefaults standardUserDefaults] objectForKey:@"AccountSuspensions"] == nil, "or suspension");

        // Stored junk is ignored rather than trusted.
        ApolloAccountSuspensionNoteUserData(@"ichop", User(@"iChop", @YES, nil));
        ApolloAccountSuspensionNoteUserData(@"rem", User(@"Rem", @YES, nil));
        [[NSUserDefaults standardUserDefaults] setObject:@{ @"rem": @"yes", @"ichop": @{ @"silenced": @"true", @"shown": @(kNow) } } forKey:@"AccountSuspensionReminders"];
        ApolloAccountSuspensionReloadForTesting();
        CHECK(!ApolloAccountSuspensionBannerIsSilenced(@"rem") && !ApolloAccountSuspensionBannerIsSilenced(@"ichop"), "a stored value of the wrong type isn't a choice");
        CHECK(ApolloAccountSuspensionBannerLastShown(@"ichop") == kNow && ApolloAccountSuspensionBannerLastShown(@"rem") == 0, "and the fields that are numbers are still read");

        // Bad input.
        CHECK(!ApolloAccountIsSuspended(nil) && !ApolloAccountIsSuspended(@"  "), "no username: not suspended");
        CHECK(!ApolloAccountSuspensionNoteUserData(@"", User(@"x", @YES, nil)), "empty username stores nothing");
        CHECK(!ApolloAccountSuspensionNoteResponse(@"rem", @"GET", nil, User(@"Rem", @NO, nil)), "no path changes nothing");
        Reset();
        ApolloAccountSuspensionSetNowForTesting(0);
    }
    if (failures) { NSLog(@"%d check(s) failed", failures); return 1; }
    NSLog(@"account suspension tests passed");
    return 0;
}
