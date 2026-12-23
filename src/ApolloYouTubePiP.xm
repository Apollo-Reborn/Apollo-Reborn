// ApolloYouTubePiP.xm
//
// System Picture in Picture for Apollo's fullscreen YouTube player, gated on the
// existing "Enable PiP When Leaving App" setting (sPiPNativeEnabled). With the
// setting off this module changes nothing.
//
// Apollo's YouTube player is a YouTubeWebView (WKWebView) driven by
// YouTubePlayerController. Three things stand between it and system PiP, all
// proven on a device by a spike:
//   1. Apollo builds the web view's configuration with
//      allowsPictureInPictureMediaPlayback = NO, which is why WebKit's native
//      fullscreen player has no PiP button. We flip it to YES. We leave
//      allowsInlineMediaPlayback alone (the video stays in WebKit's fullscreen
//      player) and leave YouTube's own disablePictureInPicture attribute alone.
//   2. When PiP starts, WebKit hides its fullscreen window. The controller
//      listens for that (windowBecameHidden) and tears the player down, which
//      ends PiP at once. We hold that handler while the video is in PiP and run
//      it when PiP closes back to inline.
//
// WebKit reports the video's presentation mode (inline / fullscreen /
// picture-in-picture) to a user script we inject into every frame (YouTube's
// player lives in an iframe); the script posts it to a message handler.
//
// Apollo's own audio session is left alone for YouTube: WebKit plays YouTube on
// its own MediaPlayback session in the GPU process (ApolloYTPiPYieldSession).
//
// The in-app PiP sound settings (ApolloPictureInPicture.xm) do not apply here:
// system PiP is the web view's own, not an AVPlayer we own. The two do share
// one process, though, so they meet at two seams:
//   - Apollo keeps its session in Ambient, which is audible with the ringer on,
//     so an Apollo AVPlayer that reads muted == NO but was never deliberately
//     unmuted (a fresh comments header player, a card that adopted one) would
//     sound beside the YouTube PiP. While YouTube plays in PiP with its sound
//     on, those are muted
//     (ApolloVideoUnmute_MuteSilentPlayersForYouTubePiP, the card's
//     ApolloPiP_MuteSilentCardForYouTubePiP, both run from the session yield),
//     and the inline visibility hooks mute players that attach meanwhile.
//   - An Apollo video that deliberately takes the sound (a card claim, a feed
//     or header auto-unmute, a mute-button tap) pauses the YouTube PiP through
//     ApolloYTPiP_PauseForAppAudio, which posts a pause to the page script.
// Playing and having the sound are tracked apart (the script's 'play' and 'snd'
// reports): a muted YouTube PiP takes nothing from Apollo's videos and is not
// paused for them (ApolloPiPYouTubeHoldsSound).
//
// The web view of a YouTube video playing in its post (ApolloYouTubeInPost.xm)
// goes through the same hook, so it has system PiP too, from its fullscreen player
// and when the app is left. It has no window-hidden teardown to hold: that player
// keeps its web view.
//
// Logs: os_log subsystem "apollofix", tag [YTPiP].

#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloState.h"
#import "ApolloPiPPolicy.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloYouTubeInPost.h"

static NSString *const kYTPiPMessageName = @"apolloYouTubePiP";

// How long after the window hides to decide whether the video went into PiP.
// WebKit's presentation-mode event can arrive after the window-hidden
// notification; on a device it landed within this window.
static const NSTimeInterval kYTPiPModeSettleDelay = 0.6;

// The video's last reported presentation mode. The message handler cannot see
// the controller, and there is only one fullscreen YouTube player at a time, so
// one global is enough. Reset to inline whenever a new YouTube player is built.
static NSString *sYTPiPMode = @"inline";

// The key (frame token + element counter, see kYTPiPScript) of the <video> that
// owns the PiP session: set when a video reports entering PiP, cleared when it
// leaves PiP for anything but fullscreen. While set, only that video's reports
// count; nil means no PiP session and every report counts. Reset with every new
// player. The owner is also cleared, as an exit to inline (ApolloYTPiPOwnerGone),
// when: the owner's frame reports `gone` (pagehide, or the script noticing the
// owning <video> was removed from the DOM); a new main-frame document starts in
// the current web view (`doc` report: navigation, reload, or the reload after a
// content-process crash); or WebKit terminates the web content process (no
// pagehide ever runs then; see ApolloYTPiPProcessWatcher).
static NSString *sYTPiPOwnerKey = nil;

// Apollo's window-hidden teardown for one controller. It goes into the map the
// moment the notification arrives (so a new player starting inside the settle
// window still sees and runs it) and is "decided" once the settle delay has
// confirmed the video is in PiP. The presentation-mode events only act on
// decided entries: a transient mode report while PiP is still starting must
// not run the teardown that PiP depends on being held.
@interface ApolloYTPiPHeldTeardown : NSObject
@property (nonatomic, copy) dispatch_block_t block;
@property (nonatomic, assign) BOOL decided;
@end

@implementation ApolloYTPiPHeldTeardown
@end

// Weak controller keys (a controller that goes away drops its entry) to strong
// entries. At most one per controller, the FIRST kept (the device-proven
// behaviour). Only touched on the main thread.
static NSMapTable<id, ApolloYTPiPHeldTeardown *> *sYTPiPHeld;

// The YouTube web view built most recently; presentation-mode reports from any
// other view are stale. Weak, so it clears when that view goes away.
static __weak WKWebView *sYTPiPCurrentWebView;

// YES while the current player's video is playing, from the page script's
// play/pause reports. While it plays in PiP with its sound on (sYTPiPAudible)
// it holds back Apollo's automatic unmutes the way an audible card does under
// PiP Keeps Sound (ApolloYTPiP_HoldsBackAutomaticUnmute); a pause, a mute or the
// end of PiP releases them. Reset with every new player.
static BOOL sYTPiPPlaying = NO;

// NO while the current player's video is muted or at volume 0, from the page
// script's 'snd' reports. Playing and audible are separate: a muted video in
// PiP keeps the session yield (it is still playing on WebKit's session) but has
// no sound to protect, so it holds nothing back, makes no card yield and is not
// paused for an Apollo video. Reset to YES with every new player; the script
// reports the real value as it wires the element and on every mode change.
static BOOL sYTPiPAudible = YES;

// YES while the current player is fullscreen after a restore from PiP; the
// hold-back continues through it, because that video is still the one the
// user is listening to.
static BOOL sYTPiPRestoredToFullscreen = NO;

// Provided by ApolloVideoUnmute.xm / ApolloPictureInPicture.xm (all three files
// are Logos/ObjC++, so these declarations mangle identically to the definitions).
// The session yield asks whether an Apollo video still needs Playback before it
// drops a non-mixable one to Ambient; while YouTube plays in PiP it first mutes
// the Apollo players that only Ambient kept silent.
extern BOOL ApolloVideoUnmute_ProtectsAudioSession(void);
extern void ApolloVideoUnmute_MuteSilentPlayersForYouTubePiP(void);
extern void ApolloPiP_MuteSilentCardForYouTubePiP(void);
extern BOOL ApolloPiP_ShouldBlockAudioSessionDowngrade(void);
// The hold-back release: the card's release path re-applies the feed and a
// pending comments header (ApolloVideoUnmute.xm), unless a card holds the sound.
extern void ApolloVideoUnmute_PiPReleasedSound(void);
extern void ApolloVideoUnmute_PiPClaimedSound(void);
extern void ApolloVideoUnmute_YouTubePiPTookSound(void);
extern BOOL ApolloPiP_CardHoldsSound(void);
extern void ApolloPiP_YieldAudioToPlayer(AVPlayer *newAudiblePlayer, ApolloPiPSoundRequest request,
                                         BOOL cardHeldSound);

// Present in kYTPiPScript's source; lets a reused content controller be checked
// for an existing copy. Keep the two in step.
static NSString *const kYTPiPScriptMarker = @"window.__apolloYTPiP = true;";

static NSString *const kYTPiPScript = @""
"(function () {"
"  if (window.__apolloYTPiP) { return; }"
"  window.__apolloYTPiP = true;"
// Every report carries the sender's identity as a trailing '@<frameToken>.<n>':
// one random token per frame plus a counter per wired <video>, so the native
// side can tell which element spoke when a page has more than one.
"  var frameToken = Math.random().toString(36).slice(2);"
"  var videoCount = 0;"
// The wired elements themselves, not just their keys: scan() drops the ones that
// left the DOM without a final presentation-mode event or a pagehide, except a
// detached video still in picture-in-picture (WebKit lets it keep playing), which
// stays wired and listening until it leaves PiP.
"  var wired = [];"
"  function post(m, key) { try { window.webkit.messageHandlers.apolloYouTubePiP.postMessage(m + '@' + key); } catch (e) {} }"
// Document-start report: lets the native side know every earlier document of
// this web view is gone (navigation, reload, reload after a process crash).
"  post('doc', frameToken + '.doc');"
"  function wire(v) {"
"    if (v.__apolloYTPiP) { return; }"
"    v.__apolloYTPiP = true;"
"    var key = frameToken + '.' + (videoCount++);"
"    v.__apolloYTPiPKey = key;"
"    wired.push({ v: v, key: key });"
// A listener reports only while its key is still the element's current one: an
// element dropped and later re-inserted is re-wired under a new key, and the old
// listeners (still attached) must not speak for it under the old key.
"    function live() { return v.__apolloYTPiPKey === key; }"
// Whether the element can be heard, apart from whether it plays: 'snd:0' while
// muted or at volume 0. Sent before each play report that goes with it, so the
// native side has the sound state when the play state changes.
"    function snd() { post('snd:' + ((v.muted || v.volume === 0) ? 0 : 1), key); }"
"    v.addEventListener('webkitpresentationmodechanged', function () { if (!live()) { return; } post('mode:' + v.webkitPresentationMode, key); snd(); post('play:' + (v.paused ? 0 : 1), key); if (!v.isConnected && v.webkitPresentationMode !== 'picture-in-picture') { scan(); } });"
"    v.addEventListener('volumechange', function () { if (live()) { snd(); } });"
"    v.addEventListener('playing', function () { if (live()) { snd(); post('play:1', key); } });"
"    v.addEventListener('pause', function () { if (live()) { post('play:0', key); } });"
"    v.addEventListener('ended', function () { if (live()) { post('play:0', key); } });"
"    snd();"
"    if (!v.paused) { post('play:1', key); }"
"  }"
// First drop the wired videos that are no longer in the document and not in
// picture-in-picture (the MutationObserver runs this on every childList change,
// removals included; a detached video still in PiP stays wired, and its own
// presentation-mode listener runs this again once it leaves PiP):
// report each as gone so a PiP owner removed or replaced without a final mode
// event stops filtering its replacement, clear its flag so the same element is
// re-wired with a new key if it is inserted again, then wire any new videos.
"  function scan() {"
"    for (var k = wired.length - 1; k >= 0; k--) {"
"      var entry = wired[k];"
"      if (!entry.v.isConnected && entry.v.webkitPresentationMode !== 'picture-in-picture') {"
"        post('gone', entry.key);"
"        wired.splice(k, 1);"
"        entry.v.__apolloYTPiP = false;"
"        entry.v.__apolloYTPiPKey = null;"
"      }"
"    }"
"    var vs = document.getElementsByTagName('video'); for (var i = 0; i < vs.length; i++) { wire(vs[i]); }"
"  }"
"  new MutationObserver(scan).observe(document, { childList: true, subtree: true });"
"  scan();"
// The frame is unloading or navigating: tell the native side each of its videos
// is gone, so a PiP owner that never posts a final mode report stops filtering.
"  window.addEventListener('pagehide', function () { for (var i = 0; i < wired.length; i++) { post('gone', wired[i].key); } });"
// Pause bridge (ApolloYTPiP_PauseForAppAudio): the native side calls
// window.__apolloYTPiPPause() in the main frame; each frame pauses its own
// <video> elements and forwards the request to its iframes (YouTube's player
// lives one iframe down). Pausing a PiP video keeps the PiP window up, paused.
// Conditional at execution time, not at request time: evaluateJavaScript is
// asynchronous, so a request made while the video was in PiP can land after
// PiP ended, when the same element (or a new video) plays inline or
// fullscreen again. Only a video still in picture-in-picture is paused; the
// mode read is the one the mode reports above use. A detached video still in
// picture-in-picture is paused too: the document walk can't see it, but scan()
// keeps it in `wired`, so that list is walked for the disconnected ones.
"  function pauseAll() {"
"    var n = 0; var vs = document.getElementsByTagName('video');"
"    for (var i = 0; i < vs.length; i++) {"
"      try { if (!vs[i].paused && vs[i].webkitPresentationMode === 'picture-in-picture') { vs[i].pause(); n++; } } catch (e) {}"
"    }"
"    for (var w = 0; w < wired.length; w++) {"
"      var dv = wired[w].v;"
"      try { if (!dv.isConnected && !dv.paused && dv.webkitPresentationMode === 'picture-in-picture') { dv.pause(); n++; } } catch (e) {}"
"    }"
"    var fs = document.getElementsByTagName('iframe');"
"    for (var j = 0; j < fs.length; j++) { try { fs[j].contentWindow.postMessage('apolloYTPiP:pause', '*'); } catch (e) {} }"
"    return n;"
"  }"
"  window.__apolloYTPiPPause = pauseAll;"
"  window.addEventListener('message', function (e) { if (e && e.data === 'apolloYTPiP:pause') { pauseAll(); } });"
"})();";

#pragma mark - Audio session

// Apollo's own audio session is left alone for YouTube; this only gets out of
// WebKit's way. Device evidence (iPhone 17 Pro, iOS 27.2.1): WebKit sets its GPU
// process session to MediaPlayback itself, and raising Apollo's session to
// Playback (even mixable) on entering PiP blocked the main thread ~950 ms while
// WebKit's session posted Begin Interruption, so YouTube paused and the PiP
// window showed paused until the user pressed play. Apollo's session sitting in
// Ambient (its default, mixable) coexisted with WebKit's Playback session for
// 22 s of fullscreen play with no interruption.
//
// So there is no raise. Two things are worth doing:
//   1. While YouTube is playing in PiP, mute every Apollo player that reads
//      muted == NO without a deliberate-unmute record. Apollo relies on Ambient
//      to keep those silent, but Ambient is audible with the ringer on, so a
//      fresh comments header player would sound beside the YouTube PiP. Runs
//      whatever the session category, before any downgrade, so the protector
//      reads below see the players as they now sound. Players with a record
//      keep their sound (a deliberate unmute pauses YouTube instead).
//   2. If Apollo's session is non-mixable Playback (a card or a hand-unmuted
//      video had the sound, and the hold logic has just silenced it for the
//      YouTube PiP), a non-mixable Apollo session and WebKit's interrupt each
//      other (F3b: Apollo's muted videos froze when YouTube resumed), so drop it
//      to Ambient, category only. No setActive: activation is what blocked the
//      main thread. Not while an Apollo video still holds the sound: that video
//      needs its Playback, and its own hand-back paths return the session when
//      it lets go.
// A protector can still report in when the yield runs: YouTube was already
// playing when it entered PiP, or a card's release is asynchronous or
// debounced, so the Apollo player is not silent yet. Nothing else would retry,
// leaving Apollo non-mixable beside WebKit's session, so a yield blocked only by
// a protector retries twice on the main queue (kYTPiPYieldRetryDelays), each
// time only while YouTube is still playing in PiP. sYTPiPYieldGeneration cancels
// older retries when a newer yield starts, the mode changes, or a retry settles.

// YES while a YouTube video is playing in system PiP (not a PiP restored to
// fullscreen): the state the yield and its retries act in.
static BOOL ApolloYTPiPPlayingInPiP(void) {
    return sYTPiPPlaying && [sYTPiPMode isEqualToString:@"picture-in-picture"];
}

// The same for a video heard in its post or in the PiP card: the yield is about
// WebKit's audio session, wherever the video is drawn.
static BOOL ApolloYTPiPNeedsSession(void) {
    return ApolloYTPiPPlayingInPiP() || ApolloYouTubeInPostIsHeard();
}

static NSUInteger sYTPiPYieldGeneration = 0;
static const NSTimeInterval kYTPiPYieldRetryDelays[] = { 0.35, 1.0 };

// One yield pass. Returns YES when the downgrade was held off only because an
// Apollo video still protects the Playback session (worth retrying).
static BOOL ApolloYTPiPYieldNow(NSString *reason) {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    if (ApolloYTPiPNeedsSession() && sYTPiPAudible) {
        ApolloVideoUnmute_MuteSilentPlayersForYouTubePiP();
        ApolloPiP_MuteSilentCardForYouTubePiP();
    }
    NSString *before = session.category;
    BOOL mixable = (session.categoryOptions & AVAudioSessionCategoryOptionMixWithOthers) != 0;
    if (![before isEqualToString:AVAudioSessionCategoryPlayback]) {
        ApolloLog(@"[YTPiP] (%@) Apollo's audio session stays %@ (mixable=%d); WebKit plays YouTube on its own session",
                  reason, before, (int)mixable);
        return NO;
    }
    BOOL cardProtects = ApolloPiP_ShouldBlockAudioSessionDowngrade();
    BOOL unmuteProtects = ApolloVideoUnmute_ProtectsAudioSession();
    if (cardProtects || unmuteProtects) {
        ApolloLog(@"[YTPiP] (%@) Apollo's audio session stays %@ (mixable=%d) — an Apollo video still holds the sound (card=%d, unmute=%d)",
                  reason, before, (int)mixable, (int)cardProtects, (int)unmuteProtects);
        return YES;
    }
    NSError *error = nil;
    [session setCategory:AVAudioSessionCategoryAmbient error:&error];
    if ([session.category isEqualToString:AVAudioSessionCategoryPlayback]) {
        // Our own AVAudioSession hook vetoed the downgrade: not settled, so the
        // bounded retries still run.
        ApolloLog(@"[YTPiP] (%@) Apollo's audio session %@ (mixable=%d) stayed %@ — the downgrade did not take (setCategory error=%@)",
                  reason, before, (int)mixable, session.category, error);
        return YES;
    }
    ApolloLog(@"[YTPiP] (%@) Apollo's audio session %@ (mixable=%d) -> %@ so it cannot interrupt WebKit's (setCategory error=%@)",
              reason, before, (int)mixable, session.category, error);
    return NO;
}

static void ApolloYTPiPYieldSession(NSString *reason) {
    NSUInteger generation = ++sYTPiPYieldGeneration;
    if (!ApolloYTPiPYieldNow(reason)) return;
    for (NSUInteger i = 0; i < sizeof(kYTPiPYieldRetryDelays) / sizeof(kYTPiPYieldRetryDelays[0]); i++) {
        NSTimeInterval delay = kYTPiPYieldRetryDelays[i];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *retryReason = [NSString stringWithFormat:@"%@, retry %lu at %.2fs", reason, (unsigned long)(i + 1), delay];
            if (generation != sYTPiPYieldGeneration) {
                ApolloLog(@"[YTPiP] (%@) session yield retry cancelled — superseded by a newer yield, a mode change or an earlier retry", retryReason);
                return;
            }
            if (!ApolloYTPiPNeedsSession()) {
                ApolloLog(@"[YTPiP] (%@) session yield retry skipped — YouTube is no longer playing in PiP (mode %@, playing=%d)",
                          retryReason, sYTPiPMode, (int)sYTPiPPlaying);
                return;
            }
            if (ApolloYTPiPYieldNow(retryReason)) {
                ApolloLog(@"[YTPiP] (%@) session yield retry: an Apollo video still holds the sound", retryReason);
            } else {
                ApolloLog(@"[YTPiP] (%@) session yield retry: settled", retryReason);
                // Settled: the remaining retry has nothing left to do.
                sYTPiPYieldGeneration++;
            }
        });
    }
}

void ApolloYTPiP_YieldSessionToYouTube(NSString *reason) {
    ApolloYTPiPYieldSession(reason);
}

#pragma mark - Held teardown bookkeeping

// Apollo has one YouTubePlayerController. While its isCurrentlyActive is set,
// opening a YouTube video only shows the "YouTube Already Active" alert, and
// the teardown held here is the one thing that clears it. So the flag is cleared
// as soon as a teardown is held: opening another video then ends the PiP (the
// WKWebView hook below) instead of being refused.
static void ApolloYTPiPSetControllerActive(id controller, BOOL active) {
    ptrdiff_t offset = controller ? ApolloIvarOffset(object_getClass(controller), "isCurrentlyActive") : -1;
    if (offset < 0) return;
    *((uint8_t *)(__bridge void *)controller + offset) = active ? 1 : 0;
}

// Removes held teardowns, and runs them when `run` is YES. `decidedOnly` limits
// it to entries the settle delay confirmed as in PiP (what the inline event and
// a fullscreen entered from somewhere other than PiP act on); a PiP restored to
// fullscreen and a new player flush everything, pending entries included.
// Each entry is taken out of the map before any block runs, so a block runs at
// most once however the entry points interleave. Returns how many were flushed.
//
// A dropped teardown means its player is on screen again, so its controller
// counts as open again (ApolloYTPiPSetControllerActive).
static NSUInteger ApolloYTPiPFlushHeld(BOOL run, BOOL decidedOnly, NSString *reason) {
    NSMutableArray<id> *keys = [NSMutableArray array];
    NSMutableArray<dispatch_block_t> *blocks = [NSMutableArray array];
    for (id key in sYTPiPHeld.keyEnumerator.allObjects) {
        ApolloYTPiPHeldTeardown *entry = [sYTPiPHeld objectForKey:key];
        if (!entry || (decidedOnly && !entry.decided)) continue;
        [keys addObject:key];
        if (entry.block) [blocks addObject:entry.block];
    }
    for (id key in keys) [sYTPiPHeld removeObjectForKey:key];
    if (keys.count == 0) return 0;
    ApolloLog(@"[YTPiP] %@ — %@ %lu held teardown(s)", reason, run ? @"running" : @"dropping", (unsigned long)keys.count);
    if (run) {
        for (dispatch_block_t block in blocks) block();
    } else {
        for (id key in keys) ApolloYTPiPSetControllerActive(key, YES);
    }
    return keys.count;
}

// A YouTube video playing in system PiP with its sound on holds back Apollo's
// automatic unmutes (feed auto-unmute, a comments header's), the way an audible card does under
// PiP Keeps Sound: Apollo's videos keep playing muted beside it until the user
// taps a speaker, which pauses YouTube (ApolloYTPiP_PauseForAppAudio). A PiP
// restored to fullscreen keeps holding until it is paused or exits fullscreen.
// Paused or muted in PiP, it holds nothing back. No setting: the YouTube rules are fixed.
static BOOL ApolloYTPiPHoldsSound(void) {
    return ApolloPiPYouTubeHoldsSound(sYTPiPPlaying, sYTPiPAudible,
                                      [sYTPiPMode isEqualToString:@"picture-in-picture"],
                                      [sYTPiPMode isEqualToString:@"fullscreen"] && sYTPiPRestoredToFullscreen);
}

// What the rest of the tweak asks. A video playing in its post holds the sound
// the same way, on its own bookkeeping.
BOOL ApolloYTPiP_HoldsBackAutomaticUnmute(void) {
    return ApolloYTPiPHoldsSound() || ApolloYouTubeInPostHoldsSound();
}

BOOL ApolloYTPiP_YouTubeIsHeard(void) {
    return ApolloYTPiPHoldsSound() || ApolloYouTubeInPostIsHeard();
}

// The video followed here is the one in the PiP card (a YouTube video from its
// post), and not another player's.
BOOL ApolloYTPiP_IsCardVideo(void) {
    return ApolloYouTubePostPlayer.current.inCard && ApolloYouTubeInPostOwnsWebView(sYTPiPCurrentWebView);
}

// Call after any change to sYTPiPPlaying, sYTPiPAudible or sYTPiPMode, with what
// ApolloYTPiPHoldsSound() returned before it.
//   - Starts holding: the YouTube PiP now has the sound, so an Apollo video
//     that had it goes quiet (muted and marked, as for a card's claim). If a
//     card holds the sound, it yields as for a deliberate request (starting or
//     resuming YouTube PiP is never automatic): the user's "When Another Video
//     Gets Sound" setting decides (pause / mute / close), so two videos are
//     never audible together. The card's claim had made the session
//     non-mixable Playback; the session yield (ApolloYTPiPYieldSession) drops
//     that to Ambient so it cannot interrupt WebKit's session. When the card stops
//     holding as a result (muted/rate KVO -> noteSoundHoldingChanged ->
//     ApolloVideoUnmute_PiPReleasedSound), no feed or header auto-unmute is
//     re-applied: sYTPiPPlaying/sYTPiPMode are already updated here, so
//     AutomaticUnmuteHeldBack() (which includes
//     ApolloYTPiP_HoldsBackAutomaticUnmute) is true, and the release path's
//     header and feed re-applies bail out and keep their records for the
//     YouTube PiP's own release.
//     With no card, every audible Apollo video goes quiet: the feed's audible
//     video, the tweak's auto-unmuted player, a comments header the user
//     unmuted by hand and the fullscreen viewer's player
//     (ApolloVideoUnmute_YouTubePiPTookSound). None of them is re-unmuted when
//     YouTube stops holding; the sound returns on a speaker tap.
//   - Stops holding (paused, muted, or PiP ended): what it held back is re-applied
//     through the card's release path, unless a card holds the sound (that
//     card's release re-applies it later).
static void ApolloYTPiPNoteHoldChanged(BOOL wasHolding, NSString *why) {
    BOOL holds = ApolloYTPiPHoldsSound();
    if (holds == wasHolding) return;
    // The card holds the sound for its own video, and must not give way to itself.
    if (ApolloYTPiP_IsCardVideo()) return;
    if (holds) {
        ApolloLog(@"[YTPiP] YouTube PiP playing (%@) — Apollo videos stay muted until a speaker tap", why);
        if (ApolloPiP_CardHoldsSound()) {
            ApolloLog(@"[YTPiP] a PiP card holds the sound — it yields to the YouTube PiP per the user's setting");
            // nil player: no Apollo video is taking the sound, the YouTube PiP is.
            ApolloPiP_YieldAudioToPlayer(nil, ApolloPiPSoundRequestManualTap, YES);
        } else {
            // No card: silence every Apollo video that is audible, not just
            // the feed's and the auto-unmuted one - also a comments header the
            // user unmuted by hand and the fullscreen viewer's player, so none
            // is audible next to the YouTube PiP.
            ApolloVideoUnmute_YouTubePiPTookSound();
        }
        return;
    }
    if (ApolloPiP_CardHoldsSound()) {
        ApolloLog(@"[YTPiP] YouTube PiP stopped holding the sound (%@) — a card holds it, its release re-applies the feed", why);
        return;
    }
    ApolloLog(@"[YTPiP] YouTube PiP stopped holding the sound (%@) — re-applying what it held back", why);
    ApolloVideoUnmute_PiPReleasedSound();
}

// An Apollo video deliberately took the sound (a card claim, a feed or header
// auto-unmute, a mute-button tap): pause the YouTube PiP so the two never play
// together — same process, same session, so iOS does not arbitrate for us.
// Only while the video is actually in PiP; a fullscreen or inline YouTube
// player is on screen, where the user is looking, and keeps its own controls.
// The page script's pause runs in the main frame and fans out to the iframes
// (see kYTPiPScript). The request is asynchronous, so the script itself checks
// at execution time that each video is still in picture-in-picture: a request
// that lands after PiP ended must not pause a video playing inline or
// fullscreen again. No setting: the ruling is fixed.
void ApolloYTPiP_PauseForAppAudio(NSString *why) {
    // In its post, a YouTube video goes quiet and plays on, like a Reddit one.
    ApolloYouTubeInPostYieldSound(why);
    if (![sYTPiPMode isEqualToString:@"picture-in-picture"]) return;
    if (!sYTPiPAudible) {
        ApolloLog(@"[YTPiP] %@ — the YouTube PiP is muted, so it keeps playing", why);
        return;
    }
    WKWebView *webView = sYTPiPCurrentWebView;
    if (!webView) {
        ApolloLog(@"[YTPiP] %@ — would pause the YouTube PiP, but its web view is gone", why);
        return;
    }
    ApolloLog(@"[YTPiP] %@ — pausing the YouTube PiP", why);
    NSString *script = @"(function(){ try { return window.__apolloYTPiPPause ? window.__apolloYTPiPPause() : -1; } catch (e) { return -2; } })();";
    // The mode at request time, for the log: a completion that reports no
    // paused video while the mode has moved on is the stale case the script
    // guards against, not a missing player.
    NSString *modeAtRequest = sYTPiPMode;
    [webView evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        ApolloLog(@"[YTPiP] pause for app audio: main-frame videos paused=%@ (error=%@; -1 = script missing; mode %@ -> %@)",
                  result, error, modeAtRequest, sYTPiPMode);
    }];
}

#pragma mark - Message handler

// The shared mode-change handling: a presentation-mode report, or the owner's
// `gone` (fromGone, run as mode:inline with the hold state captured before the
// playing flag was cleared).
static void ApolloYTPiPApplyMode(NSString *mode, BOOL fromGone, BOOL wasHoldingBeforeGone) {
    if ([mode isEqualToString:sYTPiPMode]) {
        // Already inline: only the playing flag may have changed on a `gone`.
        if (fromGone) ApolloYTPiPNoteHoldChanged(wasHoldingBeforeGone, @"PiP owner gone");
        return;
    }
    ApolloLog(@"[YTPiP] presentation mode %@ -> %@", sYTPiPMode, mode);
    // Captured before the update: the fullscreen branch must tell a PiP restore
    // from a plain inline -> fullscreen transition.
    NSString *previousMode = sYTPiPMode;
    BOOL wasHolding = fromGone ? wasHoldingBeforeGone : ApolloYTPiPHoldsSound();
    sYTPiPMode = [mode copy];
    // A mode change cancels any pending session yield retries.
    sYTPiPYieldGeneration++;

    if ([mode isEqualToString:@"picture-in-picture"]) {
        sYTPiPRestoredToFullscreen = NO;
        ApolloYTPiPYieldSession(@"entered PiP");
    } else if ([mode isEqualToString:@"inline"]) {
        sYTPiPRestoredToFullscreen = NO;
        // PiP closed straight back to inline: run the teardown Apollo wanted
        // when its fullscreen window hid.
        ApolloYTPiPFlushHeld(YES, YES, @"PiP ended inline");
    } else if ([mode isEqualToString:@"fullscreen"]) {
        // Fullscreen after PiP means the user restored PiP to the fullscreen
        // player: Apollo's window is showing again, so no held teardown
        // applies, decided or not. Drop every entry without running it
        // (decidedOnly NO): an undecided entry still inside its settle window
        // would otherwise run Apollo's teardown against the restored player;
        // its settle callback now finds the entry gone and skips. The later
        // exit from fullscreen hides the window again and takes Apollo's normal
        // path.
        // Fullscreen after anything else (a plain inline -> fullscreen
        // transition) is not a restore: a teardown that windowBecameHidden
        // registered inside its settle window is still Apollo's normal cleanup,
        // so only the entries already decided as PiP are dropped, as before.
        BOOL restoredFromPiP = [previousMode isEqualToString:@"picture-in-picture"];
        // Hold-back continues through a PiP restore to fullscreen (set before
        // NoteHoldChanged below).
        sYTPiPRestoredToFullscreen = restoredFromPiP;
        ApolloYTPiPFlushHeld(NO, !restoredFromPiP,
                             restoredFromPiP ? @"PiP restored to fullscreen" : @"fullscreen entered (not from PiP)");
    } else {
        sYTPiPRestoredToFullscreen = NO;
    }
    // Entering PiP while playing starts the hold-back; leaving PiP ends it.
    // After the session yield above, so a re-applied feed unmute sets its own
    // session on top.
    ApolloYTPiPNoteHoldChanged(wasHolding, [@"mode " stringByAppendingString:mode]);
}

// The PiP owner's video can no longer be in PiP (its frame unloaded, it left the
// DOM, a new main-frame document replaced it, or the web content process died):
// end the session as an exit to inline. Clears the owner (later reports count
// again), stops treating the video as playing and runs the shared mode handling
// as if it had posted mode:inline. Main thread only (WebKit calls every caller there).
static void ApolloYTPiPOwnerGone(NSString *why) {
    sYTPiPOwnerKey = nil;
    ApolloLog(@"[YTPiP] PiP owner gone (%@); treating it as PiP exiting to inline", why);
    // Before sYTPiPPlaying changes, so the hold-change notification sees it.
    BOOL wasHolding = ApolloYTPiPHoldsSound();
    sYTPiPPlaying = NO;
    sYTPiPAudible = YES;
    ApolloYTPiPApplyMode(@"inline", YES, wasHolding);
}

// Apollo's teardown ran: the player and its web view are gone, so nothing can be
// in PiP or playing. Its last reports can be lost with the web view, and a PiP
// left recorded as playing would keep Apollo's videos silent.
static void ApolloYTPiPPlayerTornDown(void) {
    if (!sYTPiPOwnerKey && !sYTPiPPlaying && [sYTPiPMode isEqualToString:@"inline"]) return;
    ApolloYTPiPOwnerGone(@"Apollo closed the player");
}

// The video in a post ended: its web view is going away.
void ApolloYTPiP_InPostPlayerClosed(void) {
    if (ApolloYouTubeInPostOwnsWebView(sYTPiPCurrentWebView)) ApolloYTPiPPlayerTornDown();
}

// WebKit tells the navigation delegate when the web content process dies, and no
// pagehide runs then. YouTubePlayerController does not adopt WKNavigationDelegate,
// so the web view's delegate is free: the tweak installs this one, implementing
// ONLY the termination callback (every other WKNavigationDelegate method is
// optional and absent, so navigation behaves as before).
@interface ApolloYTPiPProcessWatcher : NSObject <WKNavigationDelegate>
@end

@implementation ApolloYTPiPProcessWatcher
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    if (ApolloYouTubeInPostOwnsWebView(webView)) {
        ApolloYouTubeInPostStop(@"YouTube's web page ended by itself"); // the post is a thumbnail again
        return;
    }
    if (webView != sYTPiPCurrentWebView) return;
    if (!sYTPiPOwnerKey && [sYTPiPMode isEqualToString:@"inline"]) return;
    ApolloYTPiPOwnerGone(@"web content process terminated");
}
@end

// navigationDelegate is weak: hold the watcher strongly.
static ApolloYTPiPProcessWatcher *sYTPiPProcessWatcher;


@interface ApolloYouTubePiPHandler : NSObject <WKScriptMessageHandler>
@end

@implementation ApolloYouTubePiPHandler

- (void)userContentController:(WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message {
    NSString *rawBody = [message.body isKindOfClass:[NSString class]] ? message.body : nil;
    // Reports end in '@<key>', the sending <video>'s identity; split at the LAST
    // '@'. `body` is the plain "mode:..."/"play:..." string the logic below
    // already handles; a report without a key leaves it nil.
    NSString *body = rawBody;
    NSString *reportKey = nil;
    NSRange atRange = [rawBody rangeOfString:@"@" options:NSBackwardsSearch];
    if (atRange.location != NSNotFound) {
        body = [rawBody substringToIndex:atRange.location];
        reportKey = [rawBody substringFromIndex:atRange.location + 1];
        if (reportKey.length == 0 || reportKey.length > 64) reportKey = nil;
    }
    BOOL isPlayReport = [body hasPrefix:@"play:"];
    BOOL isSoundReport = [body hasPrefix:@"snd:"];
    BOOL isGoneReport = [body isEqualToString:@"gone"];
    BOOL isDocReport = [body isEqualToString:@"doc"];
    if (![body hasPrefix:@"mode:"] && !isPlayReport && !isSoundReport && !isGoneReport && !isDocReport) return;
    // Only the current YouTube web view speaks for the player: a stale report
    // from an older view must not run a later video's teardown.
    if (message.webView != sYTPiPCurrentWebView) {
        if (!isPlayReport && !isSoundReport && !isGoneReport && !isDocReport) ApolloLog(@"[YTPiP] ignoring %@ from a web view that is not the current YouTube player", body);
        return;
    }
    if (isDocReport) {
        // A new document started. From the MAIN frame, every earlier document of
        // this web view is gone (navigation, reload, or a reload after a
        // content-process crash), so an owner from one of them is dead. A
        // sub-frame's document start says nothing about the owner.
        if (!message.frameInfo.isMainFrame || !sYTPiPOwnerKey) return;
        ApolloYTPiPOwnerGone(@"new main-frame document");
        return;
    }
    if (isGoneReport) {
        // The owner's frame unloaded (or its video left the DOM) without a final
        // mode report, so it can no longer be in PiP. A `gone` from a non-owner,
        // or with no owner, is ignored.
        if (!(reportKey && sYTPiPOwnerKey && [reportKey isEqualToString:sYTPiPOwnerKey])) return;
        ApolloYTPiPOwnerGone(@"owner's frame or video went away");
        return;
    }
    if (isSoundReport) {
        // Same owner rule as play reports: only the PiP video's mute counts.
        if (!ApolloPiPYouTubeReportIsFromOwner(sYTPiPOwnerKey, reportKey)) return;
        BOOL audible = [body isEqualToString:@"snd:1"];
        if (audible == sYTPiPAudible) return;
        BOOL wasHolding = ApolloYTPiPHoldsSound();
        sYTPiPAudible = audible;
        ApolloLog(@"[YTPiP] YouTube video %@ (mode %@, playing=%d)", audible ? @"unmuted" : @"muted",
                  sYTPiPMode, (int)sYTPiPPlaying);
        ApolloYTPiPNoteHoldChanged(wasHolding, audible ? @"unmuted" : @"muted");
        // Unmuted while playing in PiP: as for a resume, the Apollo players that
        // only Ambient kept quiet are muted now that YouTube can be heard.
        if (audible && ApolloYTPiPPlayingInPiP()) ApolloYTPiPYieldSession(@"YouTube PiP unmuted");
        return;
    }
    NSString *mode = nil;
    if (isPlayReport) {
        // During a PiP session only the owner's play/pause counts: a second
        // <video> pausing must not release the hold while the PiP video plays.
        if (!ApolloPiPYouTubeReportIsFromOwner(sYTPiPOwnerKey, reportKey)) {
            ApolloLog(@"[YTPiP] ignoring %@ from %@: PiP owner is %@", body, reportKey, sYTPiPOwnerKey);
            return;
        }
        BOOL playing = [body isEqualToString:@"play:1"];
        if (playing == sYTPiPPlaying) return;
        BOOL wasHolding = ApolloYTPiPHoldsSound();
        sYTPiPPlaying = playing;
        ApolloLog(@"[YTPiP] YouTube video %@ (mode %@, audible=%d)", playing ? @"playing" : @"paused",
                  sYTPiPMode, (int)sYTPiPAudible);
        ApolloYTPiPNoteHoldChanged(wasHolding, playing ? @"play" : @"pause");
        // Resuming in PiP: an Apollo video may have taken the sound while
        // YouTube was paused, leaving the session non-mixable Playback
        // (ActivatePlaybackAudioSession uses options 0), which interrupts
        // WebKit's YouTube session. Order matters: NoteHoldChanged above has
        // silenced whatever Apollo video had the sound first.
        if (playing && [sYTPiPMode isEqualToString:@"picture-in-picture"]) {
            ApolloYTPiPYieldSession(@"YouTube PiP resumed");
        }
        return;
    }
    {
        mode = [body substringFromIndex:5];
        if (mode.length > 40) mode = [mode substringToIndex:40];
        // A non-owner may only report entering PiP (which takes ownership); any
        // other mode from it belongs to a different <video> than the PiP one.
        if (sYTPiPOwnerKey && !ApolloPiPYouTubeReportIsFromOwner(sYTPiPOwnerKey, reportKey)
            && ![mode isEqualToString:@"picture-in-picture"]) {
            ApolloLog(@"[YTPiP] ignoring mode %@ from %@: PiP owner is %@", mode, reportKey, sYTPiPOwnerKey);
            return;
        }
        sYTPiPOwnerKey = ApolloPiPYouTubeOwnerAfterModeReport(sYTPiPOwnerKey, reportKey, mode);
    }
    ApolloYTPiPApplyMode(mode, NO, NO);
}

@end

#pragma mark - Hooks

%hook WKWebView

// YouTubeWebView's Swift initializer reaches WKWebView through super, so this
// base implementation is the reliable entry point (ApolloYouTubeCaptions.xm
// hooks the same method; both call %orig).
- (id)initWithFrame:(CGRect)frame configuration:(WKWebViewConfiguration *)configuration {
    // Every WKWebView in the process comes through here; only the YouTube
    // players are ours to touch: Apollo's, and the one of a video in a post.
    BOOL inPost = ApolloYouTubeInPostOwnsWebView(self);
    if (!inPost && !(ApolloClassYouTubeWebView && [self isKindOfClass:ApolloClassYouTubeWebView])) return %orig;
    if (!inPost) ApolloYouTubeInPostStop(@"Apollo's YouTube player opened"); // one YouTube video at a time

    // A new player starts: a previous player still in PiP has to be torn down
    // first. Done regardless of the setting, since it only ever acts on a
    // teardown we held earlier.
    // Apollo has already marked the controller open for the new video, and the old
    // teardown clears that mark: put it back.
    NSArray *previousControllers = sYTPiPHeld.keyEnumerator.allObjects;
    if (ApolloYTPiPFlushHeld(YES, NO, @"new YouTube player — ending the previous PiP") > 0 && !inPost) {
        for (id controller in previousControllers) ApolloYTPiPSetControllerActive(controller, YES);
    }

    // A new player starts inline, whatever the setting: a stale mode from the
    // previous player must not survive turning the setting off.
    BOOL wasHolding = ApolloYTPiPHoldsSound();
    sYTPiPMode = @"inline";
    sYTPiPOwnerKey = nil;
    sYTPiPPlaying = NO;
    sYTPiPAudible = YES;
    sYTPiPRestoredToFullscreen = NO;
    sYTPiPYieldGeneration++;   // the previous player's session yield retries end with it
    ApolloYTPiPNoteHoldChanged(wasHolding, @"new YouTube player");

    if (!sPiPNativeEnabled) {
        WKWebView *plain = %orig;
        sYTPiPCurrentWebView = plain;
        if (inPost) {
            if (!sYTPiPProcessWatcher) sYTPiPProcessWatcher = [ApolloYTPiPProcessWatcher new];
            plain.navigationDelegate = sYTPiPProcessWatcher;
        }
        return plain;
    }

    ApolloLog(@"[YTPiP] YouTube web view: allowsPictureInPictureMediaPlayback was %d — forcing YES",
              configuration.allowsPictureInPictureMediaPlayback);
    configuration.allowsPictureInPictureMediaPlayback = YES;

    static ApolloYouTubePiPHandler *handler;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handler = [ApolloYouTubePiPHandler new];
    });
    WKUserContentController *controller = configuration.userContentController;
    // Apollo may reuse one content controller across videos: add the script
    // only if an earlier video's copy isn't already there.
    BOOL scriptPresent = NO;
    for (WKUserScript *script in controller.userScripts) {
        if ([script.source containsString:kYTPiPScriptMarker]) { scriptPresent = YES; break; }
    }
    if (!scriptPresent) {
        [controller addUserScript:[[WKUserScript alloc] initWithSource:kYTPiPScript
                                                         injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                                      forMainFrameOnly:NO]];
    }
    // Remove-then-add keeps the handler registration safe on a reused
    // controller: adding a name that already exists raises in WebKit, and
    // removing one that doesn't is a no-op.
    [controller removeScriptMessageHandlerForName:kYTPiPMessageName];
    [controller addScriptMessageHandler:handler name:kYTPiPMessageName];
    WKWebView *result = %orig;
    sYTPiPCurrentWebView = result;
    // Content-process termination: no pagehide runs, so only the navigation
    // delegate can tell us. Apollo's player does not set one; if it ever does,
    // we do not displace it and rely on the document-start report instead.
    if (result.navigationDelegate == nil) {
        if (!sYTPiPProcessWatcher) sYTPiPProcessWatcher = [ApolloYTPiPProcessWatcher new];
        result.navigationDelegate = sYTPiPProcessWatcher;
    } else {
        ApolloLog(@"[YTPiP] YouTube web view already has a navigation delegate; process-termination detection unavailable, relying on the document-start report");
    }
    return result;
}

%end

%hook _TtC6Apollo23YouTubePlayerController

- (void)windowBecameHiddenNotificationWithNotification:(NSNotification *)notification {
    // Apollo's own player isn't open: this is a video in a post leaving
    // fullscreen (or a keyboard), and there is nothing of Apollo's to tear down.
    if (ApolloYouTubePostPlayer.current && !ApolloReadObjectIvar(self, "webView")) return;
    // The setting off: Apollo's own path. Unless a teardown is already held: the
    // video is still in PiP, so turning the setting off lets it finish there.
    if (!sPiPNativeEnabled && ![sYTPiPHeld objectForKey:self]) {
        %orig;
        ApolloYTPiPPlayerTornDown();
        return;
    }
    id notificationObject = notification.object;
    ApolloLog(@"[YTPiP] windowBecameHidden (mode=%@, object=%@ %p)", sYTPiPMode,
              NSStringFromClass([notificationObject class]), notificationObject);

    // The controller is only ever held weakly: a controller that goes away
    // while we wait or hold is simply not torn down (it already is). `self` in
    // a hook is __unsafe_unretained, so the blocks below capture a __weak copy
    // and re-strongify. The inner `self` shadows the hook's so %orig(...) calls
    // Apollo's handler on the strong reference.
    __weak id weakController = self;
    NSNotification *capturedNotification = notification;

    dispatch_block_t teardown = ^{
        __strong id strongController = weakController;
        if (!strongController) {
            ApolloLog(@"[YTPiP] held teardown skipped: controller already gone");
            return;
        }
        id self = strongController;
        ApolloLog(@"[YTPiP] running Apollo's window-hidden handler");
        %orig(capturedNotification);
        ApolloYTPiPPlayerTornDown();
    };

    // Register the teardown right away so a new player starting inside the
    // settle window below still finds and runs it. The notification can fire
    // more than once per PiP session: the FIRST entry per controller is kept
    // (the device-proven behaviour) and later ones are dropped, so the
    // teardown runs exactly once.
    ApolloYTPiPHeldTeardown *registeredEntry = nil;
    {
        __strong id controllerNow = weakController;
        if (!controllerNow) {
            ApolloLog(@"[YTPiP] windowBecameHidden ignored: controller already gone");
            return;
        }
        if ([sYTPiPHeld objectForKey:controllerNow]) {
            // A dropped duplicate schedules no settle decision of its own: the
            // first entry's settle covers it, and a stale one could otherwise
            // act on a later entry for the same controller.
            ApolloLog(@"[YTPiP] duplicate windowBecameHidden dropped; keeping the first teardown (object=%@ %p)",
                      NSStringFromClass([notificationObject class]), notificationObject);
            return;
        }
        registeredEntry = [ApolloYTPiPHeldTeardown new];
        registeredEntry.block = teardown;
        [sYTPiPHeld setObject:registeredEntry forKey:controllerNow];
        ApolloYTPiPSetControllerActive(controllerNow, NO);
        ApolloLog(@"[YTPiP] teardown registered, deciding in %.1fs (object=%@ %p)", kYTPiPModeSettleDelay,
                  NSStringFromClass([notificationObject class]), notificationObject);
    }

    // WebKit's presentation-mode event may arrive after the window hides, so
    // decide a beat later. In PiP the entry stays held (and is marked decided so
    // the mode events may act on it); otherwise the teardown runs now.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kYTPiPModeSettleDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong id controller = weakController;
        if (!controller) {
            ApolloLog(@"[YTPiP] settle decision skipped: controller already gone");
            return;
        }
        // Act only on the entry this notification registered. If it was flushed
        // meanwhile (new player, PiP ended or restored) and the controller has
        // since registered a different one, that one belongs to its own settle.
        ApolloYTPiPHeldTeardown *entry = registeredEntry;
        if ([sYTPiPHeld objectForKey:controller] != entry) {
            ApolloLog(@"[YTPiP] settle decision skipped: its teardown was already flushed or replaced");
            return;
        }
        if ([sYTPiPMode isEqualToString:@"picture-in-picture"]) {
            entry.decided = YES;
            ApolloLog(@"[YTPiP] video is in PiP — holding Apollo's teardown until PiP closes");
        } else {
            [sYTPiPHeld removeObjectForKey:controller];
            entry.block();
        }
    });
}

// windowBecameVisible is deliberately left unhooked.

%end

%ctor {
    if (!ApolloClassYouTubeWebView || !ApolloClassYouTubePlayerController) {
        ApolloLog(@"[YTPiP] YouTube classes missing; not installed");
        return;
    }
    sYTPiPHeld = [NSMapTable weakToStrongObjectsMapTable];
    %init;
    ApolloLog(@"[YTPiP] installed (AVPiP supported=%d)", [AVPictureInPictureController isPictureInPictureSupported]);
}
