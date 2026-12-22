#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

#import "ApolloCommon.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"
#import "ApolloClasses.h"
#import "ApolloPiPPolicy.h"
#import "ApolloDuoSplitView.h"
#import "ApolloGalleryImageViewer.h"

// =============================================================================
// MARK: - Overview
// =============================================================================
//
// Two settings live here, one per context — a video's sound is owned by exactly
// one of them, so they never fight over the same player:
//
// "Unmute Videos in Comments" (sUnmuteCommentsVideos) — header video.
//   Default (0):                    Native behavior (always muted).
//   Remember from Full Screen (1):  After fullscreen dismiss, match the
//                                   mute state the user had in fullscreen.
//   Always (2):                     Auto-unmute on comments entry +
//                                   always re-unmute after fullscreen.
//
// "Unmute Videos in Feed" (sUnmuteFeedVideos) — feed autoplay, see the section
// further down. Never (0) / Remember (1) / Always (2), gated on
// isShownInCommentsHeader == NO so it never reaches the header above.
//
// Architecture:
//   1. Hook RichMediaHeaderCellNode.cellNodeVisibilityEvent: — fires when the
//      comments header video cell becomes visible in the scroll view. This is
//      event-driven (no polling/delays) and the player is guaranteed to exist.
//   2. Get the AVPlayer via [[videoNode playerLayer] player] — the native code
//      (sub_10058b800) uses this exact path. For shareable v.redd.it videos,
//      the player lives on the AVPlayerLayer, NOT on [videoNode player].
//   3. Hook AVAudioSession to block Apollo's reversion to Ambient category.
//   4. Hook AVPlayer.setMuted: to detect user manual mute.
//
// =============================================================================

// =============================================================================
// MARK: - Picture-in-Picture coordination (ApolloPictureInPicture.xm)
// =============================================================================
//
// The PiP module owns the floating-player feature; this module consults it at
// the points where the two features' policies meet (see docs/pip-design.md):
//   - ApolloPiP_HandleCommentsVisibilityEvent: called BEFORE %orig in the
//     comments visibility hooks. Returns YES when PiP owns that cell's player,
//     in which case %orig must be skipped — Apollo's midpoint-test pause/play
//     runs synchronously inside %orig (sub_1002060bc) and must not touch a
//     PiP-owned player. The ASCellNode base implementation is a single ret,
//     so skipping loses nothing else.
//   - ApolloPiP_IsOwnedPlayer: exempts the PiP player from the post-pop
//     "prevent invisible background audio" kill below.
//   - ApolloPiP_ShouldBlockAudioSessionDowngrade: extends the AVAudioSession
//     blocking predicates while PiP plays audibly.
//   - ApolloPiP_ShouldBlockMuteOfPlayer: extends the AVPlayer.setMuted: block
//     to the inline-armed native-PiP player during background handoff.
//   - ApolloPiP_YieldAudioToPlayer: resolves an audible PiP card when a tweak
//     unmute path makes a different video audible (audio arbitration): allow,
//     hold back, mute, pause or close the card, per "When Another Video Gets
//     Sound". Callers pass the request kind and whether the card held the
//     sound, read before the request could change it.
//   - ApolloPiP_NoteInlineVideoAudible: lets the inline native-PiP controller
//     arm on unmutes, which produce no scroll/visibility event.
// Both files are Logos/ObjC++, so these declarations mangle identically.
extern BOOL ApolloPiP_HandleCommentsVisibilityEvent(id cellNode, id richMediaNode,
                                                    unsigned long long event);
extern BOOL ApolloPiP_IsOwnedPlayer(AVPlayer *player);
extern BOOL ApolloPiP_ShouldBlockAudioSessionDowngrade(void);
extern BOOL ApolloPiP_ShouldBlockMuteOfPlayer(AVPlayer *player);
extern void ApolloPiP_YieldAudioToPlayer(AVPlayer *newAudiblePlayer, ApolloPiPSoundRequest request,
                                         BOOL cardHeldSound);
extern void ApolloPiP_NoteInlineVideoAudible(id videoNode, AVPlayer *player);
extern void ApolloPiP_NoteInlinePlayerMuted(AVPlayer *player);
// YES while the PiP card is up and playing a video with sound (a volume press
// is then for it, not for an inline video). Paused or finished: NO.
extern BOOL ApolloPiP_CardIsPlayingWithSound(void);
// YES while a fullscreen→PiP button dismissal is in flight: the PiP side owns
// the post-dismissal mute/session state, so the "Remember/Always from Full
// Screen" re-unmute below must stand down for that one dismissal.
extern BOOL ApolloPiP_WillHandleFullscreenDismiss(void);
// The PiP card holds the sound (debounced; see -noteSoundHoldingChanged), and
// whether that means automatic unmutes are held back ("When Another Video Gets
// Sound" = PiP Keeps Sound). The card reports changes through
// ApolloVideoUnmute_PiPClaimedSound / ApolloVideoUnmute_PiPReleasedSound.
extern BOOL ApolloPiP_CardHoldsSound(void);
extern BOOL ApolloPiP_HoldsBackAutomaticUnmute(void);

// ApolloYouTubePiP.xm (YouTube system PiP shares our process; it plays on
// WebKit's own audio session and leaves Apollo's alone):
//   - ApolloYTPiP_PauseForAppAudio: an Apollo video deliberately took the
//     sound (auto-unmute, mute-button tap), so the YouTube PiP pauses.
extern void ApolloYTPiP_PauseForAppAudio(NSString *why);
//   - ApolloYTPiP_HoldsBackAutomaticUnmute: a YouTube video is playing in
//     system PiP, so automatic unmutes are held back the way an audible card
//     holds them back under PiP Keeps Sound: feed and header videos keep
//     playing muted until the user taps a speaker (which pauses YouTube). Its
//     pause or end calls ApolloVideoUnmute_PiPReleasedSound, so what it held
//     back is re-applied through the card's release path.
//     A YouTube video playing in its post (ApolloYouTubeInPost.xm) counts the
//     same way.
extern BOOL ApolloYTPiP_HoldsBackAutomaticUnmute(void);
//   - ApolloYTPiP_YouTubeIsHeard: that, or a YouTube video in the PiP card.
extern BOOL ApolloYTPiP_YouTubeIsHeard(void);

// Any PiP that holds back automatic unmutes right now: the card under PiP
// Keeps Sound, or a YouTube video playing in system PiP.
static BOOL AutomaticUnmuteHeldBack(void) {
    return ApolloPiP_HoldsBackAutomaticUnmute() || ApolloYTPiP_HoldsBackAutomaticUnmute();
}

// Any PiP holding the sound right now, whatever the card's mode: what a
// release's re-apply must wait out before giving the sound back.
static BOOL AnyPiPHoldsSound(void) {
    return ApolloPiP_CardHoldsSound() || ApolloYTPiP_HoldsBackAutomaticUnmute();
}

// ApolloVideoSwipeFix.xm: whether a layer is visible in a window right now (not
// hidden or transparent, inside the window's bounds).
extern BOOL ApolloVideoSwipeFix_LayerIsOnScreen(CALayer *layer);

// =============================================================================
// MARK: - State Variables
// =============================================================================

// Per-cell flag: prevents re-unmuting on subsequent visibility events or when
// returning from MediaViewerController. Set on the RichMediaHeaderCellNode
// instance via objc_setAssociatedObject.
static const void *kAutoUnmuteAppliedKey = &kAutoUnmuteAppliedKey;

// The AVPlayer we auto-unmuted. Used by AVAudioSession hooks to block
// reversion to Ambient. __weak so it auto-nils when player deallocates
// (e.g. when leaving the CommentsViewController).
static __weak AVPlayer *sAutoUnmutedPlayer = nil;

// Guard: YES only during our programmatic unmute. Lets the AVPlayer.setMuted:
// hook distinguish our unmute from user tapping the mute button.
static BOOL sIsAutoUnmuting = NO;

// Flag: YES when CommentsVC is being popped (back navigation via swipe or
// back button). Prevents the cellNodeVisibilityEvent event=2 handler from
// clearing sAutoUnmutedPlayer during the back transition animation.
// Without this, the mute dance (triggered by TouchHintVideoNode.didExitVisibleState
// → sub_10058cb30) would re-mute the player because our AVPlayer/AVAudioSession
// hooks only block muting when sAutoUnmutedPlayer is set.
static BOOL sIsNavigatingBack = NO;

// Saved references from the comments header video cell. Used for re-unmute
// after returning from fullscreen MediaViewer. Set in cellNodeVisibilityEvent:
// which fires before the user can open fullscreen, so always available.
static __weak id sCommentsRichMediaNode = nil;
static __weak id sCommentsVideoNode = nil;

// The comments header player the user unmuted with its own mute button (the
// native unmute, not ours, so sAutoUnmutedPlayer does not record it). A
// deliberate-unmute record for PlayerIsDeliberatelyAudible: cleared when the
// user mutes it again with the button; __weak so it drops with the player.
static __weak AVPlayer *sHeaderUserUnmutedPlayer = nil;

// Tracks which CommentsVC instance owns the saved refs above. When navigating
// CommentsVC #1 → CommentsVC #2 (via tapping a link), CommentsVC #2's
// cellNodeVisibilityEvent saves refs BEFORE CommentsVC #1's viewDidDisappear
// fires. Without this guard, CommentsVC #1's viewDidDisappear would clear
// refs that belong to CommentsVC #2, breaking re-unmute after fullscreen.
static __weak id sCommentsVCOwner = nil;

// The feed cell we last made audible ("Unmute Videos in Feed"). Kept alongside
// sAutoUnmutedPlayer so handing audio to the next video can mute this one and
// fix its mute-button icon without re-walking the table, and so scrolling it
// out of view can drop protection for exactly the right cell.
static __weak id sFeedAudibleRichMediaNode = nil;
static __weak id sFeedAudibleVideoNode = nil;

// Invalidates in-flight "player not playing yet" retries when a newer feed cell
// becomes visible, so a fast scroll can't have an older cell win the race and
// unmute a video that's already off-screen.
static NSUInteger sFeedUnmuteRetryGeneration = 0;

// The fullscreen pager (MediaPageViewController) currently on screen. Set in
// viewWillAppear: — which UIKit also re-sends when an interactive dismissal is
// cancelled — and cleared in viewDidDisappear:, so it is nil exactly when no
// fullscreen viewer is up. Fullscreen owns its player's audio: only its own
// mute button and its dismissal may change that player's mute state or the
// audio session while it is presented (see PlayerIsPresentedFullscreen).
static __weak id sPresentedMediaPageVC = nil;

// The inline video (feed or comments header) that went quiet because a
// DIFFERENT video took the fullscreen viewer, and the viewer it went quiet for
// (see SilenceInlineVideoForFullscreen). A tap silences it just before Apollo
// presents the viewer, so the record can start without a viewer; the next
// viewer's viewWillAppear: claims it. That viewer's dismissal gives the sound
// back (RestoreInlineVideoSilencedForViewer).
static __weak id sSilencedForViewerRichMediaNode = nil;
static __weak id sSilencedForViewer = nil;

// While the PiP card holds the sound (ApolloVideoUnmute_PiPClaimedSound →
// ApolloVideoUnmute_PiPReleasedSound):
//   - sPiPSilencedFeedPlayers: the feed players the claim muted (weak). Each
//     carries the Always-mode "muted by user" mark so its next tick doesn't
//     hand it the sound straight back; the release lifts that mark, since the
//     card muted them, not the user.
//   - sPiPHeldFeedTableView: the feed table whose videos were silenced or held
//     back, for the release to re-apply the feed's policy.
//   - sPiPHoldBackSession: bumped on every claim, so each held-back video logs
//     once per hold rather than on every scroll tick.
//   - sPiPBadgedNodes: every rich media node whose mute button carries the PiP
//     badge (weak, main thread only). The release clears all of them, so a
//     badge on a video that scrolled off screen, or that sits in another
//     table, goes too — not only the ones a visible-cell walk would find.
static NSHashTable<AVPlayer *> *sPiPSilencedFeedPlayers = nil;
static __weak UITableView *sPiPHeldFeedTableView = nil;
static NSUInteger sPiPHoldBackSession = 0;
static const void *kPiPHoldBackLoggedKey = &kPiPHoldBackLoggedKey;
static NSHashTable *sPiPBadgedNodes = nil;

// A comments header whose automatic sound the PiP card is sitting on: either
// the card's claim silenced it (it was the auto-unmuted header), or the
// hold-back declined its auto-unmute while the card held the sound. The card's
// release re-applies it on the next main-queue turn
// (ReapplyCommentsHeaderAfterPiPRelease), only if it is still the tracked
// header, the user has not muted it with its own button since (the button hook
// clears this), and "Unmute Videos in Comments" is Always. The owner is the
// header's visibility owner, which carries kAutoUnmuteAppliedKey.
// Like sHeaderUnmuteAfterPiPClose below, the record also keeps the post's
// link (strong) and the comments screen it was made on (weak), so a header
// rebuilt by scrolling back (a different node of the same post, on that same
// screen) still matches it (PiPPendingCommentsHeaderMatches); the first such
// event rebinds the record to the rebuilt node and its owner.
static __weak id sPiPPendingCommentsHeaderNode = nil;
static __weak id sPiPPendingCommentsHeaderOwner = nil;
static id sPiPPendingCommentsHeaderLink = nil;
static __weak id sPiPPendingCommentsHeaderScreen = nil;

// A comments header that should get the sound back from a card that closed
// while the header was off screen (ApolloVideoUnmute_CommentsHeaderAfterPiPClose).
// Consumed by HandleCommentsRichMediaVisibilityEvent on that node's next
// visible event that has a player.
// Scrolling back can rebuild the header cell, so the next visible event may
// come from a different node of the same post: the record also keeps the
// post's link (strong: the old node, and with it its link, may be gone by
// then) and the comments screen it was left on, and a header of the same link
// on that same screen consumes it (HeaderUnmuteAfterPiPCloseMatches).
static __weak id sHeaderUnmuteAfterPiPClose = nil;
static id sHeaderUnmuteAfterPiPCloseLink = nil;
static __weak id sHeaderUnmuteAfterPiPCloseOwner = nil;

// A comments header the PiP card handed its video back to muted
// (ApolloVideoUnmute_HeaderAdoptedPiPVideo). Its player has to read muted, not
// only its flag and icon: a fresh or swapped-in header player reads
// muted == NO, silent only while the session is Ambient, and would sound on
// the next Playback raise. The player can attach or be replaced any time after
// the hand-back, so the record stays for the life of the comments screen and
// is re-applied from the header's visibility events, its player retries, and
// every Playback raise (MuteSilentHandBackHeaderBeforePlaybackRaise). Keyed
// like the records above (node, post link, comments screen), so a rebuilt
// header of the same post on the same screen inherits it. Dropped when the
// screen goes, when the user unmutes that header with its button, when the
// tweak deliberately unmutes it (UnmuteRichMediaNode), or when its player is
// found deliberately audible or owned by a PiP card.
static __weak id sHeaderSilentHandBackNode = nil;
static id sHeaderSilentHandBackLink = nil;
static __weak id sHeaderSilentHandBackScreen = nil;
// YES from Set to Clear. The only part of the record read off the main thread
// (the Playback-raise hook, which can run on any thread): atomic loads and
// stores only. It can stay YES after the weak node dies with no link; the
// main-thread path re-checks the record itself.
static BOOL sHeaderSilentHandBackArmed = NO;

// =============================================================================
// MARK: - Helpers
// =============================================================================

static AVPlayer *GetPlayerFromVideoNode(id videoNode);
static void SyncMuteButtonIcon(id richMediaNode, BOOL isMuted);
static void SetPiPSoundBadge(id richMediaNode, BOOL shown);
static BOOL FeedVideoMutedByUser(AVPlayer *player);

// ApolloObjectIvar plus a diagnostic when the ivar is missing (an Apollo
// layout change). Use ApolloObjectIvar directly where absence is expected.
static APOLLO_IVAR_NAME id GetIvarObject(id obj, const char *ivarName) {
    if (!obj) return nil;
    Ivar ivar = class_getInstanceVariable(object_getClass(obj), ivarName);
    if (!ivar) {
        ApolloLog(@"[VideoUnmute] GetIvarObject: ivar '%s' not found on %@", ivarName, [obj class]);
        return nil;
    }
    return object_getIvar(obj, ivar);
}

static id GetVideoNodeFromRichMediaNode(id richMediaNode) {
    return ApolloObjectIvar(richMediaNode, "videoNode");
}

static id GetCrosspostRichMediaNodeFromOwner(id owner) {
    return ApolloObjectIvar(ApolloObjectIvar(owner, "crosspostNode"), "richMediaNode");
}

static BOOL ObjectsMatch(id lhs, id rhs) {
    return lhs && rhs && (lhs == rhs || [lhs isEqual:rhs]);
}

// `link` when the comments screen on record (sCommentsVCOwner) shows that
// very post, else nil: a pending header record keyed by post is only made for
// the post's own screen, so it can never match another post's header or a
// later visit to the post.
static id CommentsScreenPostLink(id link) {
    id screen = sCommentsVCOwner;
    return (screen && link && ObjectsMatch(ApolloObjectIvar(screen, "link"), link)) ? link : nil;
}

// The card-release pending record (sPiPPendingCommentsHeader*). Set records
// the node, its visibility owner (nil when its applied mark is already set),
// and, on the post's own comments screen, the post link and that screen.
static void SetPiPPendingCommentsHeader(id richMediaNode, id visibilityOwner) {
    sPiPPendingCommentsHeaderNode = richMediaNode;
    sPiPPendingCommentsHeaderOwner = visibilityOwner;
    sPiPPendingCommentsHeaderLink = CommentsScreenPostLink(ApolloObjectIvar(richMediaNode, "link"));
    sPiPPendingCommentsHeaderScreen = sPiPPendingCommentsHeaderLink ? sCommentsVCOwner : nil;
}

static void ClearPiPPendingCommentsHeader(void) {
    sPiPPendingCommentsHeaderNode = nil;
    sPiPPendingCommentsHeaderOwner = nil;
    sPiPPendingCommentsHeaderLink = nil;
    sPiPPendingCommentsHeaderScreen = nil;
}

static BOOL PiPPendingCommentsHeaderPending(void) {
    return sPiPPendingCommentsHeaderNode != nil || sPiPPendingCommentsHeaderLink != nil;
}

// The recorded node, or a rebuilt header of the same post on the same
// comments screen the record was made on.
static BOOL PiPPendingCommentsHeaderMatches(id richMediaNode) {
    if (!richMediaNode || !PiPPendingCommentsHeaderPending()) return NO;
    if (ObjectsMatch(sPiPPendingCommentsHeaderNode, richMediaNode)) return YES;
    id link = sPiPPendingCommentsHeaderLink;
    id screen = sPiPPendingCommentsHeaderScreen;
    if (!link || !screen || screen != sCommentsVCOwner) return NO;
    return ObjectsMatch(link, ApolloObjectIvar(richMediaNode, "link"));
}

// The silent hand-back record (sHeaderSilentHandBack*), same keying rules.
static void SetHeaderSilentHandBack(id richMediaNode) {
    sHeaderSilentHandBackNode = richMediaNode;
    sHeaderSilentHandBackLink = CommentsScreenPostLink(ApolloObjectIvar(richMediaNode, "link"));
    sHeaderSilentHandBackScreen = sHeaderSilentHandBackLink ? sCommentsVCOwner : nil;
    __atomic_store_n(&sHeaderSilentHandBackArmed, (BOOL)(richMediaNode != nil), __ATOMIC_RELEASE);
}

static void ClearHeaderSilentHandBack(void) {
    __atomic_store_n(&sHeaderSilentHandBackArmed, (BOOL)NO, __ATOMIC_RELEASE);
    sHeaderSilentHandBackNode = nil;
    sHeaderSilentHandBackLink = nil;
    sHeaderSilentHandBackScreen = nil;
}

static BOOL HeaderSilentHandBackPending(void) {
    return sHeaderSilentHandBackNode != nil || sHeaderSilentHandBackLink != nil;
}

static BOOL HeaderSilentHandBackMatches(id richMediaNode) {
    if (!richMediaNode || !HeaderSilentHandBackPending()) return NO;
    if (ObjectsMatch(sHeaderSilentHandBackNode, richMediaNode)) return YES;
    id link = sHeaderSilentHandBackLink;
    id screen = sHeaderSilentHandBackScreen;
    if (!link || !screen || screen != sCommentsVCOwner) return NO;
    return ObjectsMatch(link, ApolloObjectIvar(richMediaNode, "link"));
}

static UITableView *GetTableViewFromViewController(UIViewController *viewController) {
    UIView *rootView = [viewController view];
    if (!rootView) return nil;

    // PostsSearchResultsViewController's root view IS its ASTableView (the
    // VC's node is the table node); the feed VCs host theirs as a subview.
    if ([rootView isKindOfClass:[UITableView class]]) {
        return (UITableView *)rootView;
    }

    for (UIView *subview in [rootView subviews]) {
        if ([subview isKindOfClass:[UITableView class]]) {
            return (UITableView *)subview;
        }
    }

    return nil;
}

// Enumerate the rich media nodes (own + crosspost) of every visible cell.
static void EnumerateVisibleRichMediaNodes(UITableView *tableView, void (^block)(id richMediaNode)) {
    SEL nodeSelector = @selector(node);
    for (UITableViewCell *cell in [tableView visibleCells]) {
        if (![cell respondsToSelector:nodeSelector]) continue;

        id cellNode = ((id (*)(id, SEL))objc_msgSend)(cell, nodeSelector);
        if (!cellNode) continue;

        id richMediaNode = ApolloObjectIvar(cellNode, "richMediaNode");
        if (richMediaNode) block(richMediaNode);

        id crosspostRichMediaNode = GetCrosspostRichMediaNodeFromOwner(cellNode);
        if (crosspostRichMediaNode) block(crosspostRichMediaNode);
    }
}

// Single home for the version-fragile mangled Swift class names.

// YES when the node's loaded view sits inside a PostsSearchResultsViewController.
static BOOL NodeIsInSearchResultsController(id node) {
    Class searchVCClass = ApolloClassPostsSearchResultsViewController;
    if (!searchVCClass || ![node respondsToSelector:@selector(view)]) return NO;

    UIResponder *responder = ((UIView *(*)(id, SEL))objc_msgSend)(node, @selector(view));
    while (responder) {
        if ([responder isKindOfClass:searchVCClass]) return YES;
        responder = [responder nextResponder];
    }
    return NO;
}

static BOOL IsCommentsOwnerShowingSameLinkAsMediaPage(id mediaPageVC) {
    if (!mediaPageVC || !sCommentsVCOwner) return NO;

    id mediaPageLink = ApolloObjectIvar(mediaPageVC, "link");
    id commentsLink = ApolloObjectIvar(sCommentsVCOwner, "link");
    return ObjectsMatch(mediaPageLink, commentsLink);
}

// Saved nav controller reference for the 200ms dispatch_after in
// viewDidDisappear. Must be captured in viewWillDisappear (still non-nil
// during pop) — by viewDidDisappear the CommentsVC is already removed
// from the nav stack and self.navigationController returns nil.
static __weak UINavigationController *sSavedNavControllerForPop = nil;

static BOOL RichMediaNodeContainsPlayer(id richMediaNode, AVPlayer *targetPlayer) {
    if (!richMediaNode || !targetPlayer) return NO;

    id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
    if (!videoNode) return NO;

    AVPlayer *player = GetPlayerFromVideoNode(videoNode);
    return player && player == targetPlayer;
}

// Check if a specific AVPlayer is on any visible feed cell's playerLayer.
// Used after back navigation to determine if the player is visible on the
// feed (non-compact: feed has inline video cells) or orphaned (compact:
// no inline video on feed). Walks the feed VC's table view visible cells.
static BOOL IsPlayerOnVisibleFeedCell(UIViewController *feedVC, AVPlayer *targetPlayer) {
    if (!feedVC || !targetPlayer) return NO;

    __block BOOL found = NO;
    EnumerateVisibleRichMediaNodes(GetTableViewFromViewController(feedVC), ^(id richMediaNode) {
        if (!found && RichMediaNodeContainsPlayer(richMediaNode, targetPlayer)) found = YES;
    });
    return found;
}

// YES when layer's superlayer chain reaches ancestor.
static BOOL LayerIsInLayerTreeOf(CALayer *layer, CALayer *ancestor) {
    if (!layer || !ancestor) return NO;
    for (CALayer *walk = [layer superlayer]; walk; walk = [walk superlayer]) {
        if (walk == ancestor) return YES;
    }
    return NO;
}

// Move a stranded AVPlayerLayer into the videoNode's backing layer, sized to
// it and unhidden.
static void ReparentPlayerLayerIntoVideoNodeLayer(CALayer *pLayer, CALayer *vnLayer) {
    [pLayer removeFromSuperlayer];
    [vnLayer addSublayer:pLayer];
    [pLayer setFrame:[vnLayer bounds]];
    [pLayer setHidden:NO];
}

// Recursively search a view hierarchy for a subview of a given class.
// Used to find PlayerLayerContainerView in the transition container after
// animateTransition: (before the ivar on MediaViewerController is set).
static UIView *FindSubviewOfClass(UIView *root, Class cls) {
    if (!root || !cls) return nil;
    for (UIView *subview in [root subviews]) {
        if ([subview isKindOfClass:cls]) return subview;
        UIView *found = FindSubviewOfClass(subview, cls);
        if (found) return found;
    }
    return nil;
}

// The videoNode's AVPlayerLayer, without the [videoNode player] fallback —
// the reclaim passes need the layer itself, which a fallback player lacks.
static AVPlayerLayer *GetPlayerLayerFromVideoNode(id videoNode) {
    if (!videoNode) return nil;
    SEL playerLayerSel = @selector(playerLayer);
    if (![videoNode respondsToSelector:playerLayerSel]) return nil;
    CALayer *layer = ((CALayer *(*)(id, SEL))objc_msgSend)(videoNode, playerLayerSel);
    return [layer isKindOfClass:[AVPlayerLayer class]] ? (AVPlayerLayer *)layer : nil;
}

// Get the AVPlayer from an ASVideoNode. Handles both shareable (playerLayer)
// and non-shareable (direct player property) paths.
//
// For shareable v.redd.it videos: player is on [[videoNode playerLayer] player]
//   - The AVPlayerLayer is shared from the feed cell; the ASVideoNode's _player
//     ivar is nil. The native button tap handler (sub_10058b800) uses this path.
//
// For non-shareable GIFs/Streamable/etc: player is on [videoNode player]
//   - A new AVPlayer is created via prepareToPlayAsset:withKeys: → setPlayer:.
static AVPlayer *GetPlayerFromVideoNode(id videoNode) {
    if (!videoNode) return nil;

    // Primary path: shareable videos — player is on the AVPlayerLayer.
    // This mirrors the native code: [r21 playerLayer] → [playerLayer player]
    AVPlayer *player = [GetPlayerLayerFromVideoNode(videoNode) player];
    if (player) return player;

    // Fallback: non-shareable videos — player is directly on videoNode
    SEL playerSel = @selector(player);
    if (![videoNode respondsToSelector:playerSel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(videoNode, playerSel);
}

// Get the AVPlayer from a MediaPageViewController's currently-displayed child
// MediaViewerController. Returns nil if the child is showing an image (no player)
// or if the child VC isn't a MediaViewerController. Used to restrict our
// MediaPageVC hooks to video-only content.
static AVPlayer *GetPlayerFromMediaPageVC(id mediaPageVC) {
    Class mediaViewerClass = ApolloClassMediaViewerController;
    if (!mediaViewerClass) {
        ApolloLog(@"[VideoUnmute] GetPlayerFromMediaPageVC: MediaViewerController class not found");
        return nil;
    }

    NSArray *vcs = ((NSArray *(*)(id, SEL))objc_msgSend)(mediaPageVC, @selector(viewControllers));
    id mediaVC = [vcs firstObject];
    if (![mediaVC isMemberOfClass:mediaViewerClass]) return nil;

    // Direct player ivar (non-shareable videos)
    AVPlayer *player = GetIvarObject(mediaVC, "player");
    if (player) return player;

    // Shareable videos: player on playerLayerContainerView.playerLayer
    id container = GetIvarObject(mediaVC, "playerLayerContainerView");
    if (container) {
        id playerLayer = GetIvarObject(container, "playerLayer");
        if ([playerLayer isKindOfClass:[AVPlayerLayer class]]) {
            player = [(AVPlayerLayer *)playerLayer player];
            if (player) return player;
        }
    }

    return nil;
}

// The player the presented fullscreen viewer is showing right now — nil for an
// image page or when no viewer is up. Read live rather than cached: the pager
// can be swiped from a video page to an image page and back.
static AVPlayer *PresentedFullscreenPlayer(void) {
    id pageVC = sPresentedMediaPageVC;
    return pageVC ? GetPlayerFromMediaPageVC(pageVC) : nil;
}

// Rotating the phone while the fullscreen viewer is up re-lays the feed or
// comments table out underneath it (the viewer keeps its presenter in the
// hierarchy), and the shorter landscape viewport hands the cells fresh
// visibility events — including "invisible" for a cell that no longer fits.
// For a shareable v.redd.it video that cell holds the SAME AVPlayer the
// viewer is playing, so an inline-driven mute or protection change lands on
// the fullscreen video (issue #1072). Every inline visibility path below
// checks this before touching a player.
static BOOL PlayerIsPresentedFullscreen(AVPlayer *player) {
    return player != nil && player == PresentedFullscreenPlayer();
}

// Apollo keeps screens alive after they leave the window: every screen you go
// back from waits in the navigation controller's forward stack
// (poppedViewControllers), and feeds in other tabs or under a pushed screen stay
// loaded. Their tables still send visibility ticks. An account switch, for
// example, runs PostsViewController.redditAccountChangedWithNotification: on
// every live feed, and its scrollToRow(0) sends a VisibleRectChanged tick to
// every cell the table last displayed, including a video still playing muted
// in a feed you left minutes ago. Apollo's own midpoint autoplay ignores such a
// tick (sub_100307a14 does nothing when the cell's view has no window), but
// unmuting from it plays sound nobody can see, and nothing releases it
// afterwards: its invisible event (2) already fired when the screen left. So
// every tweak unmute that can run while its video is off screen (a feed tick,
// and the comments retries that fire after a delay) asks this first, the same
// window test Apollo uses. YES = skipped (logged).
static BOOL SkipUnmuteIfOffScreen(id richMediaNode, NSString *what) {
    UIView *view = nil;
    if (richMediaNode && [richMediaNode respondsToSelector:@selector(isNodeLoaded)]
        && ((BOOL (*)(id, SEL))objc_msgSend)(richMediaNode, @selector(isNodeLoaded))) {
        view = ((UIView *(*)(id, SEL))objc_msgSend)(richMediaNode, @selector(view));
    }
    if ([view window]) return NO;

    ApolloLog(@"[VideoUnmute] %@ skipped: the video is off screen (not in a window), leaving it muted", what);
    return YES;
}

// Update the MuteUnmuteVideoButtonNode's visual state to match actual mute state.
// Sets the `isMuted` ivar (Swift Bool) and updates the `icon` ASImageNode's image.
//
// Icon names decoded from the binary (sub_10058b800 assembly):
//   Muted:   "small-mute"   (0xea prefix, 10 chars)
//   Unmuted: "small-unmute" (0xec prefix, 12 chars)
static void SyncMuteButtonIcon(id richMediaNode, BOOL isMuted) {
    // The PiP badge only ever sits beside the muted icon: a video that is
    // audible again is not being held silent by the card.
    if (!isMuted) SetPiPSoundBadge(richMediaNode, NO);

    id muteButtonNode = GetIvarObject(richMediaNode, "muteUnmuteButtonNode");
    if (!muteButtonNode) return;

    // Skip if button state already matches — avoids redundant work during scroll
    BOOL currentIsMuted = ApolloReadBoolIvar(muteButtonNode, "isMuted", NO);
    if (currentIsMuted == isMuted) return;

    ApolloLog(@"[VideoUnmute] SyncMuteButtonIcon: %@ → %@",
              currentIsMuted ? @"muted" : @"unmuted",
              isMuted ? @"muted" : @"unmuted");

    // Write the isMuted ivar (Swift Bool = 1 byte at ivar offset)
    Ivar isMutedIvar = class_getInstanceVariable([muteButtonNode class], "isMuted");
    if (isMutedIvar) {
        ptrdiff_t offset = ivar_getOffset(isMutedIvar);
        *(BOOL *)((uint8_t *)(__bridge void *)muteButtonNode + offset) = isMuted;
    }

    // Update the icon ASImageNode's image to match
    id iconNode = GetIvarObject(muteButtonNode, "icon");
    if (iconNode && [iconNode respondsToSelector:@selector(setImage:)]) {
        NSString *imageName = isMuted ? @"small-mute" : @"small-unmute";
        UIImage *image = [UIImage imageNamed:imageName];
        if (image) {
            ((void (*)(id, SEL, id))objc_msgSend)(iconNode, @selector(setImage:), image);
        }
    }
}

static void SyncRichMediaNodeMuteButton(id richMediaNode) {
    id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
    if (!videoNode) return;

    AVPlayer *player = GetPlayerFromVideoNode(videoNode);
    if (!player) return;

    SyncMuteButtonIcon(richMediaNode, [player isMuted]);
}

static void SyncVisibleFeedMuteButtons(UIViewController *feedVC) {
    UITableView *tableView = GetTableViewFromViewController(feedVC);
    if (!tableView) {
        ApolloLog(@"[VideoUnmute] SyncVisibleFeedMuteButtons: no tableView found on %@", [feedVC class]);
        return;
    }

    EnumerateVisibleRichMediaNodes(tableView, ^(id richMediaNode) {
        SyncRichMediaNodeMuteButton(richMediaNode);
    });
}

static void SetVideoNodeMutedFlag(id videoNode, BOOL muted) {
    if ([videoNode respondsToSelector:@selector(setMuted:)]) [videoNode setMuted:muted];
}

// The one place that answers "did someone deliberately turn this player's
// sound on?" from this module's records, with no reference to the audio
// session's category (which says nothing about who unmuted what). YES for an
// unmuted player that is:
//   - the auto-unmuted player (sAutoUnmutedPlayer: feed/comments auto-unmute,
//     the re-unmute after fullscreen, the feed adopting the card's video),
//   - the feed's audible video (sFeedAudibleVideoNode: a feed player the user
//     unmuted with its mute button is recorded there but not as
//     sAutoUnmutedPlayer),
//   - the comments header player the user unmuted with its button
//     (sHeaderUserUnmutedPlayer),
//   - the player Apollo's fullscreen viewer presents (the viewer's own
//     controls set its sound; a shared player can also sit in a tracked
//     inline node, which must not mute it from under the viewer).
// A muted player is never deliberately audible, whatever its record. Exported
// as ApolloVideoUnmute_IsDeliberatelyAudiblePlayer for the PiP card's YouTube
// mute pass (ApolloPiP_MuteSilentCardForYouTubePiP).
//
// The records are enumerated by DeliberateAudioRecordPlayer, the one list both
// this read and ApolloVideoUnmute_ProtectsAudioSession walk, so "who holds the
// sound deliberately" and "who needs the Playback session kept" cannot drift
// apart. Each read is a stored pointer or a node/viewer ivar read — never a
// -visibleCells walk (the feed record reads its own node's player), so it is
// safe from a feed cell's visibility event.
typedef NS_ENUM(NSUInteger, DeliberateAudioRecord) {
    DeliberateAudioRecordAutoUnmuted,
    DeliberateAudioRecordFeedAudible,
    DeliberateAudioRecordHeaderUserUnmuted,
    DeliberateAudioRecordFullscreen,
    DeliberateAudioRecordCount
};

static NSString *DeliberateAudioRecordName(DeliberateAudioRecord record) {
    switch (record) {
        case DeliberateAudioRecordAutoUnmuted: return @"auto-unmuted";
        case DeliberateAudioRecordFeedAudible: return @"feed audible video";
        case DeliberateAudioRecordHeaderUserUnmuted: return @"header user-unmuted";
        case DeliberateAudioRecordFullscreen: return @"fullscreen viewer";
        default: return @"?";
    }
}

// The player a record names right now, or nil.
static AVPlayer *DeliberateAudioRecordPlayer(DeliberateAudioRecord record) {
    switch (record) {
        case DeliberateAudioRecordAutoUnmuted: return sAutoUnmutedPlayer;
        case DeliberateAudioRecordFeedAudible: {
            id feedAudibleVideoNode = sFeedAudibleVideoNode;
            return feedAudibleVideoNode ? GetPlayerFromVideoNode(feedAudibleVideoNode) : nil;
        }
        case DeliberateAudioRecordHeaderUserUnmuted: return sHeaderUserUnmutedPlayer;
        case DeliberateAudioRecordFullscreen: return PresentedFullscreenPlayer();
        default: return nil;
    }
}

static BOOL PlayerIsDeliberatelyAudible(AVPlayer *player) {
    if (!player || [player isMuted]) return NO;
    for (NSUInteger record = 0; record < DeliberateAudioRecordCount; record++) {
        if (DeliberateAudioRecordPlayer((DeliberateAudioRecord)record) == player) return YES;
    }
    return NO;
}

// While a YouTube video plays in system PiP (ApolloYTPiP_HoldsBackAutomaticUnmute),
// an Apollo player that reads muted == NO without a deliberate-unmute record is
// audible by accident: Apollo relies on its Ambient session to keep e.g. a fresh
// comments header player silent, but Ambient is audible with the ringer on, so
// that player would sound beside the YouTube PiP. Mute it, flag and icon
// included, so it reads the way it sounds. Players with a record
// (PlayerIsDeliberatelyAudible) keep their sound, and so does the PiP card's own
// player (the card decides for itself in ApolloPiP_MuteSilentCardForYouTubePiP).
// Cheap when YouTube PiP is not holding: one BOOL read. Returns YES when it muted.
static BOOL MuteSilentPlayerForYouTubePiP(id richMediaNode, id videoNode, NSString *label) {
    if (!ApolloYTPiP_YouTubeIsHeard()) return NO;
    AVPlayer *player = videoNode ? GetPlayerFromVideoNode(videoNode) : nil;
    if (!player || [player isMuted]) return NO;
    if (PlayerIsDeliberatelyAudible(player) || ApolloPiP_IsOwnedPlayer(player)) return NO;
    ApolloLog(@"[VideoUnmute] YouTube PiP is playing - muting %@ player %p that Ambient alone kept silent (audible with the ringer on)",
              label, player);
    [player setMuted:YES];
    SetVideoNodeMutedFlag(videoNode, YES);
    if (richMediaNode) SyncMuteButtonIcon(richMediaNode, YES);
    return YES;
}

static BOOL VideoNodeIsShareable(id videoNode) {
    SEL shareableSelector = @selector(allowPlayerLayerToBeShareable);
    return [videoNode respondsToSelector:shareableSelector]
        && ((BOOL (*)(id, SEL))objc_msgSend)(videoNode, shareableSelector);
}

// AVAudioSession → Playback, active. Apollo keeps the session in Ambient, which
// silences an unmuted player whenever the ringer switch is on silent, so a
// video the tweak makes audible needs Playback first.
static void ActivatePlaybackAudioSession(void) {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *error = nil;
    [session setCategory:AVAudioSessionCategoryPlayback
                    mode:AVAudioSessionModeDefault
                 options:0
                   error:&error];
    if (error) ApolloLogError(@"[VideoUnmute] setCategory:Playback error: %@", error);
    error = nil;
    [session setActive:YES withOptions:0 error:&error];
    if (error) ApolloLogError(@"[VideoUnmute] setActive:YES error: %@", error);
}

// Feed mute-button indicator: a small PiP badge on a feed video's mute button while it is
// silent because the card holds the sound (PiP Keeps Sound). It tells the user
// why the video is silent; tapping the speaker still takes the sound.
//
// The badge is a plain CALayer on the mute button node's layer, kept on the
// button node with an associated object so repeated calls are idempotent.
// Its frame is set when it is shown, never from a layout hook (layout-driving
// writes from layoutSubviews can loop during rotation): every show re-sets it,
// so a resized button is corrected on the next held-back tick.
static const void *kPiPSoundBadgeLayerKey = &kPiPSoundBadgeLayerKey;
static const CGFloat kPiPSoundBadgeDiameter = 16.0;
static const CGFloat kPiPSoundBadgeSymbolPointSize = 9.0;

static BOOL NodeIsLoaded(id node) {
    return [node respondsToSelector:@selector(isNodeLoaded)]
        && ((BOOL (*)(id, SEL))objc_msgSend)(node, @selector(isNodeLoaded));
}

// The badge artwork: SF Symbol pip.fill in white on a dark circle. Both colors
// are static (not dynamic providers), so it looks the same in light and dark
// mode and needs no trait resolution before its CGImage is taken. Rendered
// once, at the screen scale (main thread only, like every caller). nil when the
// symbol is unavailable.
static UIImage *PiPSoundBadgeImage(void) {
    static UIImage *sImage = nil;
    static BOOL sAttempted = NO;
    if (sAttempted) return sImage;
    sAttempted = YES;

    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:kPiPSoundBadgeSymbolPointSize
                                                        weight:UIImageSymbolWeightSemibold];
    UIImage *symbol = [[UIImage systemImageNamed:@"pip.fill" withConfiguration:config]
        imageWithTintColor:[UIColor whiteColor] renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (!symbol) {
        ApolloLog(@"[PiP] Sound badge: SF Symbol pip.fill is unavailable, the badge stays off");
        return nil;
    }

    CGFloat diameter = kPiPSoundBadgeDiameter;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(diameter, diameter) format:format];
    sImage = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[UIColor colorWithWhite:0.0 alpha:0.7] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0.0, 0.0, diameter, diameter)] fill];
        CGSize size = symbol.size;
        [symbol drawInRect:CGRectMake((diameter - size.width) / 2.0, (diameter - size.height) / 2.0,
                                      size.width, size.height)];
    }];
    return sImage;
}

// Where the badge goes in the button's layer: centred on the top trailing
// corner of the mute icon (the button's own bounds if the icon isn't loaded),
// pulled inside the button when the button clips its contents.
static CGRect PiPSoundBadgeFrame(id buttonNode, CALayer *hostLayer) {
    CGRect host = hostLayer.bounds;
    CGRect anchor = host;
    id iconNode = ApolloObjectIvar(buttonNode, "icon");
    if (iconNode && NodeIsLoaded(iconNode)) {
        CALayer *iconLayer = ((CALayer *(*)(id, SEL))objc_msgSend)(iconNode, @selector(layer));
        if (iconLayer) {
            CGRect iconRect = [hostLayer convertRect:iconLayer.bounds fromLayer:iconLayer];
            if (!CGRectIsEmpty(iconRect)) anchor = iconRect;
        }
    }
    BOOL rightToLeft = [UIApplication sharedApplication].userInterfaceLayoutDirection
        == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat diameter = kPiPSoundBadgeDiameter;
    CGFloat x = (rightToLeft ? CGRectGetMinX(anchor) : CGRectGetMaxX(anchor)) - diameter / 2.0;
    CGFloat y = CGRectGetMinY(anchor) - diameter / 2.0;
    if (hostLayer.masksToBounds) {
        x = MAX(CGRectGetMinX(host), MIN(x, CGRectGetMaxX(host) - diameter));
        y = MAX(CGRectGetMinY(host), MIN(y, CGRectGetMaxY(host) - diameter));
    }
    return CGRectMake(x, y, diameter, diameter);
}

// Shows or removes the badge on a rich media node's mute button. Main thread
// only; touches only this node's own button (never -visibleCells), so it is
// safe inside a feed visibility tick. Showing puts the muted icon up first.
// A button that isn't loaded or laid out yet is skipped: the next held-back
// tick tries again.
// The skip lines below can recur on every visibility tick of a held-back
// video: log each reason once per node per hold, keyed on sPiPHoldBackSession
// like the hold-back's own log line.
static const void *kPiPSoundBadgeNoButtonLoggedKey = &kPiPSoundBadgeNoButtonLoggedKey;
static const void *kPiPSoundBadgeNotLoadedLoggedKey = &kPiPSoundBadgeNotLoadedLoggedKey;
static const void *kPiPSoundBadgeNotLaidOutLoggedKey = &kPiPSoundBadgeNotLaidOutLoggedKey;

static BOOL PiPSoundBadgeSkipFirstThisHold(id richMediaNode, const void *key) {
    NSNumber *loggedFor = objc_getAssociatedObject(richMediaNode, key);
    if (loggedFor && loggedFor.unsignedIntegerValue == sPiPHoldBackSession) return NO;
    objc_setAssociatedObject(richMediaNode, key, @(sPiPHoldBackSession), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

static void SetPiPSoundBadge(id richMediaNode, BOOL shown) {
    if (!richMediaNode) return;
    if (![NSThread isMainThread]) {
        // Hides arrive off the main thread from SyncMuteButtonIcon(…, NO)
        // callers elsewhere (swipe fix, PiP module). A badge is only ever
        // added on main, so a show from here is logged and dropped. A hide
        // must not be dropped (the video now has sound, so a node badged on
        // main would keep a stale "card holds the sound" badge): it hops to
        // main, where the not-in-sPiPBadgedNodes check below makes the common
        // no-badge case cheap. The node is held weakly so a queued hide never
        // keeps a dead cell alive, and there is deliberately no generation
        // check: a hide landing after a fresh show is corrected by the next
        // held-back tick.
        if (shown) {
            ApolloLog(@"[PiP] Sound badge show skipped for %p: not on the main thread", richMediaNode);
        } else {
            __weak id weakNode = richMediaNode;
            dispatch_async(dispatch_get_main_queue(), ^{
                id node = weakNode;
                if (node) SetPiPSoundBadge(node, NO);
            });
        }
        return;
    }

    if (!shown) {
        // Every badged node is in the table, so this is the cheap common case
        // (every cell leaving the screen, every unmuted icon sync).
        if (![sPiPBadgedNodes containsObject:richMediaNode]) return;
        [sPiPBadgedNodes removeObject:richMediaNode];
        id buttonNode = ApolloObjectIvar(richMediaNode, "muteUnmuteButtonNode");
        CALayer *badge = buttonNode ? objc_getAssociatedObject(buttonNode, kPiPSoundBadgeLayerKey) : nil;
        if (!badge) return;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [badge removeFromSuperlayer];
        [CATransaction commit];
        objc_setAssociatedObject(buttonNode, kPiPSoundBadgeLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloLog(@"[PiP] Sound badge hidden on %p", richMediaNode);
        return;
    }

    // Silent lookup (GetIvarObject's own diagnostic would repeat every tick);
    // a missing button is reported once per hold below. No button, no icon to
    // sync either.
    id buttonNode = ApolloObjectIvar(richMediaNode, "muteUnmuteButtonNode");
    if (!buttonNode) {
        if (PiPSoundBadgeSkipFirstThisHold(richMediaNode, kPiPSoundBadgeNoButtonLoggedKey)) {
            ApolloLog(@"[PiP] Sound badge skipped for %p: no mute button", richMediaNode);
        }
        return;
    }

    SyncMuteButtonIcon(richMediaNode, YES);

    if (!NodeIsLoaded(buttonNode)) {
        if (PiPSoundBadgeSkipFirstThisHold(richMediaNode, kPiPSoundBadgeNotLoadedLoggedKey)) {
            ApolloLog(@"[PiP] Sound badge skipped for %p: mute button not loaded yet, next tick retries", richMediaNode);
        }
        return;
    }
    CALayer *hostLayer = ((CALayer *(*)(id, SEL))objc_msgSend)(buttonNode, @selector(layer));
    if (!hostLayer || CGRectIsEmpty(hostLayer.bounds)) {
        if (PiPSoundBadgeSkipFirstThisHold(richMediaNode, kPiPSoundBadgeNotLaidOutLoggedKey)) {
            ApolloLog(@"[PiP] Sound badge skipped for %p: mute button not laid out yet, next tick retries", richMediaNode);
        }
        return;
    }
    UIImage *image = PiPSoundBadgeImage();
    if (!image) return;

    CALayer *badge = objc_getAssociatedObject(buttonNode, kPiPSoundBadgeLayerKey);
    BOOL alreadyShown = badge && badge.superlayer == hostLayer;
    if (!badge) {
        badge = [CALayer layer];
        badge.contents = (__bridge id)image.CGImage;
        badge.contentsScale = image.scale;
        badge.contentsGravity = kCAGravityResizeAspect;
        badge.zPosition = 1000.0;  // above the icon subnode's layer
        objc_setAssociatedObject(buttonNode, kPiPSoundBadgeLayerKey, badge, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!sPiPBadgedNodes) sPiPBadgedNodes = [NSHashTable weakObjectsHashTable];
    [sPiPBadgedNodes addObject:richMediaNode];

    // Steady state on every held-back tick: already up, same place.
    CGRect frame = PiPSoundBadgeFrame(buttonNode, hostLayer);
    if (alreadyShown && CGRectEqualToRect(badge.frame, frame)) return;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!alreadyShown) [hostLayer addSublayer:badge];
    badge.frame = frame;
    [CATransaction commit];

    if (!alreadyShown) ApolloLog(@"[PiP] Sound badge shown on %p", richMediaNode);
}

// The card released the sound: remove every badge, on screen or not, in any
// table. Always on the next main-queue turn, because the release can run
// inside a feed visibility tick. Kept when, by then, a card holds the sound
// again and is holding the feed back (PiP Keeps Sound): those badges are
// right again, and its ticks keep them current.
static void ScheduleClearPiPSoundBadges(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSArray *badged = sPiPBadgedNodes.allObjects;
        if (badged.count == 0) return;
        if (AutomaticUnmuteHeldBack()) {
            ApolloLog(@"[PiP] Sound badges kept (%lu): a card holds the sound again and holds the feed back",
                      (unsigned long)badged.count);
            return;
        }
        for (id node in badged) SetPiPSoundBadge(node, NO);
        [sPiPBadgedNodes removeAllObjects];
        ApolloLog(@"[PiP] Sound badges cleared (%lu) - the card no longer holds the sound",
                  (unsigned long)badged.count);
    });
}

// The table view a node's loaded view sits in (ASTableView is a UITableView),
// or nil. Never loads the view.
static UITableView *TableViewContainingNode(id node) {
    if (![node respondsToSelector:@selector(isNodeLoaded)]
        || !((BOOL (*)(id, SEL))objc_msgSend)(node, @selector(isNodeLoaded))) {
        return nil;
    }
    UIView *view = ((UIView *(*)(id, SEL))objc_msgSend)(node, @selector(view));
    for (UIView *ancestor = view.superview; ancestor; ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:[UITableView class]]) return (UITableView *)ancestor;
    }
    return nil;
}

// A feed video that would have been made audible is held back because the
// card holds the sound (PiP Keeps Sound): remember its table for the release,
// badge its mute button, and log once per video per hold.
//
// The badge is for videos the card is holding silent. A video the user muted
// themselves (its button's mark, unless the card's claim set that mark) is
// silent by their choice, and one that is somehow audible isn't silent at all:
// neither gets it.
static void HoldBackFeedUnmuteForPiP(id richMediaNode, AVPlayer *player, NSString *reason) {
    UITableView *table = TableViewContainingNode(richMediaNode);
    if (table) sPiPHeldFeedTableView = table;
    BOOL mutedByUser = FeedVideoMutedByUser(player) && ![sPiPSilencedFeedPlayers containsObject:player];
    SetPiPSoundBadge(richMediaNode, [player isMuted] && !mutedByUser);
    NSNumber *loggedFor = objc_getAssociatedObject(richMediaNode, kPiPHoldBackLoggedKey);
    if (loggedFor && loggedFor.unsignedIntegerValue == sPiPHoldBackSession) return;
    objc_setAssociatedObject(richMediaNode, kPiPHoldBackLoggedKey, @(sPiPHoldBackSession),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloLog(@"[VideoUnmute] %@ holds the sound - holds back feed auto-unmute of %p (%@, mode=%ld)",
              ApolloPiP_HoldsBackAutomaticUnmute() ? @"PiP card" : @"YouTube PiP (playing)",
              player, reason, (long)sUnmuteFeedVideos);
}

// Core unmute logic. Replicates the native unmute flow from sub_100341894
// (PostCellActionTaker.muteUnmuteTapped(player:)) without depending on the
// weak actionDelegate which may be nil in the comments header context.
//
// Steps in strict order (matching the native flow):
//   1. Set AVAudioSession to Playback (MUST be before unmuting — Apollo
//      defaults to Ambient which silences AVPlayer audio)
//   2. Unmute the AVPlayer directly (for shareable videos, ASVideoNode's
//      _player ivar is nil, so [videoNode setMuted:NO] alone won't work)
//   3. Also update ASVideoNode's internal _muted flag for consistency
//   4. Track the player for AVAudioSession hook scoping
//   5. Sync the mute button icon
//
// Returns YES when the video was made audible (or already was, with protection
// now established), NO when nothing was applied: no player yet, or a PiP card
// holding the sound held the auto-unmute back. Callers that mark a node as
// "auto-unmute applied" (kAutoUnmuteAppliedKey) must only keep that mark on
// YES — a held-back unmute has to stay pending so the card's release can
// re-apply it (see ApolloVideoUnmute_PiPReleasedSound).
static BOOL UnmuteRichMediaNode(id richMediaNode, id videoNode) {
    AVPlayer *player = GetPlayerFromVideoNode(videoNode);
    if (!player) {
        ApolloLog(@"[VideoUnmute] UnmuteRichMediaNode: no player found, aborting");
        return NO;
    }

    // Every caller here is automatic (feed auto-unmute, the comments header's
    // auto-unmute on entry, the re-unmute after fullscreen). Under PiP Keeps
    // Sound an audible card holds them back. The card's own video is never
    // "another video": handing it back from the card must still go through.
    if (!ApolloPiP_IsOwnedPlayer(player) && AutomaticUnmuteHeldBack()) {
        ApolloLog(@"[VideoUnmute] PiP card holds the sound - holds back the auto-unmute of %p", player);
        return NO;
    }

    // A header a silent PiP hand-back left muted is being deliberately given
    // the sound: the record ends here, before the Playback raise below (whose
    // hook would otherwise mute this very player again).
    if (HeaderSilentHandBackMatches(richMediaNode)) {
        ApolloLog(@"[VideoUnmute] UnmuteRichMediaNode: header was left muted by a silent PiP hand-back - it gets the sound now, dropping that record");
        ClearHeaderSilentHandBack();
    }

    BOOL alreadyUnmuted = ![player isMuted];

    // This video is about to play audibly — if a PiP card is playing a
    // DIFFERENT video with sound, resolve it first per "When Another Video
    // Gets Sound" (the native activeAudioPlayer arbitration only covers
    // Apollo's own unmute path, not ours). Automatic, like every caller here;
    // the hold-back gate above already declined the PiP Keeps Sound case.
    ApolloPiP_YieldAudioToPlayer(player, ApolloPiPSoundRequestAutomatic, ApolloPiP_CardHoldsSound());
    // Same for a YouTube video in system PiP: it pauses when an Apollo video
    // deliberately takes the sound.
    ApolloYTPiP_PauseForAppAudio(@"an Apollo video is being auto-unmuted");

    // Even when the player is already unmuted (e.g. re-entry from feed where
    // audio was playing), we must establish protection (sAutoUnmutedPlayer +
    // Playback session). Without this, the mute dance from the feed cell
    // exiting visibility would kill audio ~350-500ms into the push animation.
    // Steps 2-3 (setMuted:NO) are skipped when redundant to avoid triggering
    // ASVideoNode internals (KVO, layout) unnecessarily.

    ApolloLog(@"[VideoUnmute] UnmuteRichMediaNode: %@",
              alreadyUnmuted ? @"player already unmuted, establishing protection"
                             : @"starting unmute sequence...");

    // Step 1: AVAudioSession → Playback (always — session may be Ambient)
    ActivatePlaybackAudioSession();

    if (!alreadyUnmuted) {
        // Step 2: Unmute the AVPlayer directly. For shareable videos, the
        // ASVideoNode's _player ivar is nil — only the playerLayer has the player.
        // We must unmute the player object directly.
        sIsAutoUnmuting = YES;
        [player setMuted:NO];

        // Step 3: Also update ASVideoNode's internal _muted ivar for consistency.
        // [videoNode setMuted:NO] sets _muted=NO and also [_player setMuted:NO]
        // if _player is non-nil. For shareable videos, _player is nil so only
        // _muted gets updated — but that's fine, we already unmuted the real
        // player above.
        SetVideoNodeMutedFlag(videoNode, NO);
        sIsAutoUnmuting = NO;
    }

    // Step 4: Track this player so AVAudioSession hooks block Ambient reversion
    // (always — the core of the re-entry fix)
    sAutoUnmutedPlayer = player;

    // Step 5: Sync the mute button icon to "unmuted" state (always)
    SyncMuteButtonIcon(richMediaNode, NO);

    // Now audible — let the inline native-PiP controller arm if enabled
    // (no scroll event fires for a programmatic unmute).
    ApolloPiP_NoteInlineVideoAudible(videoNode, player);

    ApolloLog(@"[VideoUnmute] Auto-unmute complete for player %p", player);
    return YES;
}

static void ReUnmuteAfterFullscreenWhenReady(id richMediaNode, id videoNode, NSUInteger attemptsRemaining) {
    id rmNode = richMediaNode;
    id vNode = videoNode;
    if (!rmNode || !vNode) {
        ApolloLog(@"[VideoUnmute] Re-unmute after fullscreen: nodes deallocated, aborting");
        return;
    }

    AVPlayer *player = GetPlayerFromVideoNode(vNode);
    if (!player) {
        if (attemptsRemaining > 0) {
            ApolloLog(@"[VideoUnmute] Re-unmute after fullscreen: player not ready, retrying (%lu left)",
                      (unsigned long)attemptsRemaining);
            __weak id weakRichMediaNode = rmNode;
            __weak id weakVideoNode = vNode;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                ReUnmuteAfterFullscreenWhenReady(weakRichMediaNode, weakVideoNode, attemptsRemaining - 1);
            });
        } else {
            ApolloLog(@"[VideoUnmute] Re-unmute after fullscreen: no player found, aborting");
        }
        return;
    }

    // Runs 200ms+ after the dismissal: the comments screen may have been
    // swiped away in the meantime (see SkipUnmuteIfOffScreen).
    if (SkipUnmuteIfOffScreen(rmNode, @"Re-unmute after fullscreen")) return;

    ApolloLog(@"[VideoUnmute] Re-unmuting after fullscreen dismiss");
    if (!UnmuteRichMediaNode(rmNode, vNode) && AutomaticUnmuteHeldBack()
        && ObjectsMatch(rmNode, sCommentsRichMediaNode)) {
        // The comments rule granted the header its sound but the card holds
        // it: the card's release gives it back instead of dropping it.
        SetPiPPendingCommentsHeader(rmNode, nil);
        ApolloLog(@"[VideoUnmute] Re-unmute after fullscreen held back by the PiP card - left pending for its release");
    }
}

// =============================================================================
// MARK: - "Unmute Videos in Feed" (sUnmuteFeedVideos)
// =============================================================================
//
// Never (0):    stock behaviour — feed videos autoplay muted. Tapping the mute
//               button still unmutes that one video, and the next video is
//               muted again, exactly as before.
// Remember (1): follow the last mute/unmute the user performed on a FEED video
//               with the mute button (persisted in UDKeyFeedVideosUnmutedMemory,
//               so it survives relaunch). Unmute one video and the rest of the
//               feed plays with sound as you scroll; mute one and they go quiet
//               again.
// Always (2):   every feed video that starts playing is unmuted.
//
// Only the FEED is governed here. The comments header has its own setting
// (sUnmuteCommentsVideos) and the fullscreen player has Apollo's own native
// "Unmute Videos When Opened", so each context keeps one owner.
//
// Exactly one feed video is audible at a time, and the sound only changes hands
// when something actually changes. Apollo's midpoint autoplay (sub_100307dd8,
// run from every cell's visibility tick) plays EVERY video whose midpoint sits
// between the nav bar and the tab bar, so two short videos can play at once,
// and both tick (event 1) on every frame of a scroll. Giving the sound to
// whichever playing video ticked last swapped it between the two every frame
// (bursts of ~180 handoffs a second on device). The rule instead:
//   - The video we made audible (the holder: sFeedAudibleRichMediaNode) keeps
//     the sound while it is still playing on screen (FeedAudibleVideoHoldingSound).
//     Handing the sound on mutes the holder, mirroring Apollo's own
//     activeAudioPlayer arbitration (which only covers its native unmute path).
//   - Another playing video takes over only once the holder stops (Apollo
//     paused it as its midpoint left the band), is muted (the user's mute
//     button, a fullscreen dismissal), moves into PiP, or leaves the screen
//     (event 2, ReleaseFeedAudioIfOwnedBy). Unmuting a video with its button
//     still hands it the sound at once (muteUnmuteButtonTappedWithSender:).
//   - A video that just arrived (event 0) waits like any other. It is rarely
//     playing yet at that point (Apollo starts it at its midpoint), and a feed
//     coming back on screen sends event 0 to all of its cells at once, in hash
//     table order, so letting the newest video win would pick an arbitrary one.
//   - Apollo stops the holder inside the holder's own tick, and the order of
//     the ticks within one scroll pass is arbitrary: the video that should take
//     over may already have ticked (and waited) in that pass, and if the scroll
//     ends there, no further tick comes. So the holder's tick hands the sound on
//     itself when that happens (HandFeedSoundToNextPlayingVideo).
//   - Always mode: a video the user muted with its button stays muted while it
//     is on screen, instead of being unmuted again on its next tick.

// Whether a feed video that just started playing should be audible, per mode.
// The Remember memory is read live from defaults rather than mirrored into a
// global: it changes only on a mute-button tap, and reading it at that moment
// keeps it correct across a backup restore without another re-sync entry.
static BOOL FeedVideosShouldBeAudible(void) {
    if (sUnmuteFeedVideos == 2) return YES;
    if (sUnmuteFeedVideos == 1) {
        return [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyFeedVideosUnmutedMemory];
    }
    return NO;
}

// Record what the user just did with a feed video's mute button, so Remember
// mode can mirror it onto the videos they scroll to next. Only genuine button
// taps reach here — an automatic unmute must never rewrite the user's choice.
static void NoteFeedMuteButtonChoice(BOOL nowAudible) {
    if (sUnmuteFeedVideos != 1) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:UDKeyFeedVideosUnmutedMemory] == nowAudible) return;
    [defaults setBool:nowAudible forKey:UDKeyFeedVideosUnmutedMemory];
    ApolloLog(@"[VideoUnmute] Feed Remember: user %@ a feed video, following videos will be %@",
              nowAudible ? @"unmuted" : @"muted",
              nowAudible ? @"audible" : @"silent");
}

// Silence whatever we last made audible before handing audio to `incoming`, so
// two feed videos never play sound at once. Protection is cleared first — our
// own AVPlayer.setMuted: hook would otherwise veto this very mute.
static void MutePreviouslyAudibleFeedVideo(AVPlayer *incoming) {
    id previousNode = sFeedAudibleRichMediaNode;
    AVPlayer *previous = sAutoUnmutedPlayer;
    if (!previous || previous == incoming) return;
    if (ApolloPiP_IsOwnedPlayer(previous)) return;   // PiP owns its card's audio

    sAutoUnmutedPlayer = nil;
    [previous setMuted:YES];
    SetVideoNodeMutedFlag(sFeedAudibleVideoNode, YES);
    if (previousNode) SyncMuteButtonIcon(previousNode, YES);
    ApolloLog(@"[VideoUnmute] Feed audio handed to the next video - muted the previous one");
}

// RichMediaNode.videoNodeStatus is a Swift struct of four Bools
// (Headers/Swift/VideoNodeStatus.swift: nodeCreated, assetIsBeingCreated,
// createdAsset, enteredVisibleRange). Byte 3, enteredVisibleRange, is Apollo's
// autoplay decision: the feed's midpoint check (sub_100307dd8) stores its result
// there and only acts when it changes (sub_10057b104: -[ASVideoNode play] /
// -pause), and -didExitPreloadState (sub_10057aff4) clears it. Unlike the
// player's rate, it stays set while a looping video restarts: ASVideoNode loops
// from -didPlayToEnd: (seek to 0, then play), and the player reads rate 0 from
// the end of the item until then. NO if the ivar is missing, which leaves the
// holder test below on the rate alone.
static BOOL FeedVideoInAutoplayRange(id richMediaNode) {
    static Class sRichMediaNodeClass = Nil;
    static ptrdiff_t sStatusOffset = -1;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sRichMediaNodeClass = ApolloClassRichMediaNode;
        Ivar ivar = sRichMediaNodeClass
            ? class_getInstanceVariable(sRichMediaNodeClass, "videoNodeStatus") : NULL;
        if (ivar) {
            sStatusOffset = ivar_getOffset(ivar);
        } else {
            ApolloLog(@"[VideoUnmute] RichMediaNode.videoNodeStatus not found - the feed audio holder only counts as playing while its rate is above 0");
        }
    });
    if (sStatusOffset < 0 || ![richMediaNode isKindOfClass:sRichMediaNodeClass]) return NO;
    const uint8_t *status = (const uint8_t *)(__bridge void *)richMediaNode + sStatusOffset;
    return status[3] != 0;   // enteredVisibleRange
}

// YES when the node's view is loaded and in a window. Never loads the view.
static BOOL NodeViewIsInWindow(id node) {
    if (![node respondsToSelector:@selector(isNodeLoaded)]
        || !((BOOL (*)(id, SEL))objc_msgSend)(node, @selector(isNodeLoaded))) {
        return NO;
    }
    UIView *view = ((UIView *(*)(id, SEL))objc_msgSend)(node, @selector(view));
    return [view window] != nil;
}

// The holder's player while it still has a claim on the sound, else nil. It
// loses the claim once it is muted (by the user's button, a fullscreen
// dismissal or a handoff), handed to PiP (the card arbitrates its own audio),
// off screen, or stopped — a rate of 0 only counts as stopped when Apollo's
// autoplay has let go of it too, so a loop restart is not a stop.
static AVPlayer *FeedAudibleVideoHoldingSound(void) {
    id node = sFeedAudibleRichMediaNode;
    AVPlayer *player = GetPlayerFromVideoNode(sFeedAudibleVideoNode);
    if (!node || !player || [player isMuted]) return nil;
    if (ApolloPiP_IsOwnedPlayer(player)) return nil;
    if (!NodeViewIsInWindow(node)) return nil;
    if ([player rate] <= 0.0f && !FeedVideoInAutoplayRange(node)) return nil;
    return player;
}

// Whether this feed cell (its own video or a crosspost's) is the holder and
// still has a claim on the sound.
static BOOL CellHasFeedSound(id cellNode) {
    id holder = sFeedAudibleRichMediaNode;
    if (!holder) return NO;
    if (!ObjectsMatch(ApolloObjectIvar(cellNode, "richMediaNode"), holder)
        && !ObjectsMatch(GetCrosspostRichMediaNodeFromOwner(cellNode), holder)) {
        return NO;
    }
    return FeedAudibleVideoHoldingSound() != nil;
}

// Always mode: set on a feed video's player when the user mutes it with its
// button, so its next tick doesn't unmute it straight back. Unmuting it with
// the button clears it, as does the video leaving the screen; it also dies
// with the player. Remember mode doesn't read it (its memory already covers it).
static const void *kFeedMutedByUserKey = &kFeedMutedByUserKey;

static void NoteFeedVideoMutedByUser(AVPlayer *player, BOOL mutedByUser) {
    if (!player) return;
    objc_setAssociatedObject(player, kFeedMutedByUserKey, mutedByUser ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL FeedVideoMutedByUser(AVPlayer *player) {
    return player && objc_getAssociatedObject(player, kFeedMutedByUserKey) != nil;
}

static void ForgetFeedVideoMutedByUser(id richMediaNode) {
    id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
    AVPlayer *player = videoNode ? GetPlayerFromVideoNode(videoNode) : nil;
    if (FeedVideoMutedByUser(player)) NoteFeedVideoMutedByUser(player, NO);
}

// A waiting video would otherwise log on every frame of the scroll that keeps
// it waiting: log it once per holder. Store the holder's address as inert bits,
// not an unretained Objective-C object. -nonretainedObjectValue reconstructs an
// object value and ARC may retain it during comparison after the holder has
// deallocated, which is a use-after-free on a fast feed scroll.
static const void *kFeedWaitLoggedForKey = &kFeedWaitLoggedForKey;

static void NoteFeedVideoWaiting(AVPlayer *player, AVPlayer *holder) {
    NSValue *loggedFor = objc_getAssociatedObject(player, kFeedWaitLoggedForKey);
    const void *holderAddress = (__bridge const void *)holder;
    if (loggedFor && [loggedFor pointerValue] == holderAddress) return;
    objc_setAssociatedObject(player, kFeedWaitLoggedForKey, [NSValue valueWithPointer:holderAddress],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloLog(@"[VideoUnmute] Feed video %p is playing too - %p keeps the sound until it stops or leaves", player, holder);
}

// Make a feed video audible when the mode calls for it. Returns YES once the
// unmute has been applied (or was already in force) and when the video has to
// stay muted for now (another video has the sound, or the user muted it); NO
// when it isn't eligible yet — the caller uses that to decide whether to
// schedule a retry.
static BOOL ApplyFeedUnmuteIfNeeded(id richMediaNode, NSString *reason) {
    if (sUnmuteFeedVideos == 0 || !richMediaNode) return NO;
    // The comments header runs on its own setting; the feed one must not reach it.
    if (ApolloReadBoolIvar(richMediaNode, "isShownInCommentsHeader", NO)) return NO;

    id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
    if (!videoNode) return NO;

    AVPlayer *player = GetPlayerFromVideoNode(videoNode);
    if (!player) return NO;
    if (ApolloPiP_IsOwnedPlayer(player)) return NO;

    // A fullscreen viewer is up: the feed is not the surface being watched.
    // Its ticks still arrive underneath the viewer (rotation re-lays the feed
    // out), and acting on them lands on the fullscreen video — re-arming
    // protection on the shared player makes our AVPlayer.setMuted: hook veto
    // the user's fullscreen mute, and unmuting a cell Apollo's midpoint
    // autoplay started under the viewer plays a second audio track beneath
    // it. Report the tick as handled so no retry chain is scheduled either;
    // the next tick after dismissal applies the policy as usual.
    if (sPresentedMediaPageVC != nil) return YES;

    // Steady state: already the audible one. Cheapest possible early-out, and
    // the reason this is safe to call from every visibility tick.
    if (player == sAutoUnmutedPlayer && ![player isMuted]) return YES;

    // Only the video Apollo actually chose to autoplay. Unmuting a paused
    // neighbour would produce no sound but a wrong "unmuted" button icon.
    if ([player rate] <= 0.0f) return NO;

    if (!FeedVideosShouldBeAudible()) return NO;

    // PiP Keeps Sound and the card holds the sound: feed videos keep
    // autoplaying silently. Handled, so no retry chain is scheduled; the
    // card's release re-applies this function to the visible videos.
    if (AutomaticUnmuteHeldBack()) {
        HoldBackFeedUnmuteForPiP(richMediaNode, player, reason);
        return YES;
    }

    // Always mode: the user muted this one with its button, so it stays muted
    // while it's on screen (see the rule above).
    if (sUnmuteFeedVideos == 2 && FeedVideoMutedByUser(player)) return YES;

    // The PiP card took the sound from this video (ApolloVideoUnmute_PiPClaimedSound):
    // it stays muted in every feed mode until the card releases the sound
    // (which empties the set before re-applying) or the user taps its button.
    // Remember mode doesn't read the user-muted mark, so without this its next
    // tick would take the sound straight back and close or mute the card. The
    // next newly focused video still follows the setting.
    if ([sPiPSilencedFeedPlayers containsObject:player]) return YES;

    // Another video still has the sound: this one waits instead of taking it.
    // Handled rather than ineligible, so no retry chain is scheduled — its own
    // later ticks, or the holder's handoff when it stops, give it the sound.
    // A video that is already audible does not wait (it would stay audible
    // next to the holder): it takes over below like before, which mutes the
    // protected previous one, and the losing side waits from its next tick.
    if ([player isMuted] && !ObjectsMatch(richMediaNode, sFeedAudibleRichMediaNode)) {
        AVPlayer *holder = FeedAudibleVideoHoldingSound();
        if (holder && holder != player) {
            NoteFeedVideoWaiting(player, holder);
            return YES;
        }
    }

    // Last, so it only logs for a video that is playing and would otherwise
    // become audible. Not eligible rather than handled: if a retry is running,
    // it re-checks, and a feed coming back on screen sends its cells a fresh
    // Visible event anyway.
    if (SkipUnmuteIfOffScreen(richMediaNode, @"Feed auto-unmute")) return NO;

    MutePreviouslyAudibleFeedVideo(player);

    sFeedAudibleRichMediaNode = richMediaNode;
    sFeedAudibleVideoNode = videoNode;
    ApolloLog(@"[VideoUnmute] Feed auto-unmute (%@, mode=%ld)", reason, (long)sUnmuteFeedVideos);
    // The player and the PiP hold-back were both checked above, so this
    // cannot decline today; if it ever does, the node must not stay recorded
    // as the audible feed video.
    if (!UnmuteRichMediaNode(richMediaNode, videoNode)) {
        ApolloLog(@"[VideoUnmute] Feed auto-unmute declined - not recording %p as the audible feed video", player);
        sFeedAudibleRichMediaNode = nil;
        sFeedAudibleVideoNode = nil;
    }
    return YES;
}

// A cell can become visible before Apollo has built or started its player, and
// if the scroll stops right then no further visibility event ever arrives. Poll
// briefly for the video to start. The generation counter means a newer cell's
// retry chain supersedes this one, so a fast scroll can't let a stale cell win.
static void ScheduleFeedUnmuteRetry(id richMediaNode, NSUInteger attemptsRemaining, NSUInteger generation) {
    if (attemptsRemaining == 0 || !richMediaNode) return;
    __weak id weakNode = richMediaNode;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (generation != sFeedUnmuteRetryGeneration) return;   // a newer cell took over
        id node = weakNode;
        if (!node) return;
        if (ApplyFeedUnmuteIfNeeded(node, @"retry")) return;
        ScheduleFeedUnmuteRetry(node, attemptsRemaining - 1, generation);
    });
}

// YES when the feed video left its cell but is still on screen: opening the
// post of a feed video moves the cell's player layer into the post's comments
// header (Apollo shares one AVPlayerLayer per video URL through
// VideoSharingManager), which goes on playing the same AVPlayer. Read from the
// layer the video node answers with: it has left the node's own layer tree and
// is visible in a window. A cell that scrolled away, or a feed left for a
// different post, still holds its layer, so it reads NO.
static BOOL FeedVideoMovedOnScreenElsewhere(id videoNode) {
    if (![videoNode respondsToSelector:@selector(isNodeLoaded)]
        || !((BOOL (*)(id, SEL))objc_msgSend)(videoNode, @selector(isNodeLoaded))) {
        return NO;
    }
    AVPlayerLayer *playerLayer = GetPlayerLayerFromVideoNode(videoNode);
    CALayer *nodeLayer = ((CALayer *(*)(id, SEL))objc_msgSend)(videoNode, @selector(layer));
    if (!playerLayer.player || !nodeLayer || LayerIsInLayerTreeOf(playerLayer, nodeLayer)) return NO;
    return ApolloVideoSwipeFix_LayerIsOnScreen(playerLayer);
}

// The audible cell scrolled out of view: drop protection and mute it, so audio
// stops with the video that owned it instead of following the user down the
// feed. Mirrors the comments-side event==2 handling. The player stays audible
// when the video itself is still on screen: in the fullscreen viewer, or in the
// post of that video.
static void ReleaseFeedAudioIfOwnedBy(id richMediaNode) {
    if (!richMediaNode || !ObjectsMatch(richMediaNode, sFeedAudibleRichMediaNode)) return;

    id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
    AVPlayer *player = videoNode ? GetPlayerFromVideoNode(videoNode) : nil;

    // Rotation under the fullscreen viewer recycled the cell (see
    // PlayerIsPresentedFullscreen): the viewer is still playing this player,
    // so it stays audible — the viewer's own dismissal mutes it and sets the
    // icon. The cell itself is off-screen now, so it is forgotten as usual and
    // the post-dismiss re-apply cannot reach for an invisible video.
    BOOL presentedFullscreen = PlayerIsPresentedFullscreen(player);

    // The cell left because its own post was opened: the post's comments
    // header is playing this player on screen now (FeedVideoMovedOnScreenElsewhere),
    // and this event only arrives once the push has finished. Muting here
    // would silence the post's video about half a second in, possibly after
    // the header has set its mute icon from the player (a one-shot sync 500ms
    // after the header appears), leaving the icon on the speaker over a muted
    // video. Apollo's mute button never recovers from that: it flips the icon
    // from the button's own state but mutes or unmutes from the player's
    // (sub_10058b800 → sub_100341894), so every tap would show the opposite of
    // what plays. The video keeps its sound into its post instead, as Apollo
    // keeps a video you unmuted yourself. The comments screen's handlers own it
    // from here: the header's mute button, the header scrolling away (its
    // event 2), fullscreen, and the pop back to the feed. The cell stays this
    // feed's audible video: Apollo's reclaim hands the same player back to it
    // when the post is popped, and opening the post again runs this again.
    if (!presentedFullscreen && player && !ApolloPiP_IsOwnedPlayer(player)
        && FeedVideoMovedOnScreenElsewhere(videoNode)) {
        ApolloLog(@"[VideoUnmute] Feed audible cell left the screen into its own post - the post keeps playing it (muted=%d)",
                  [player isMuted]);
        if (![player isMuted]) {
            // Apollo resets the session to Ambient as the post appears
            // (ASTableViewController.viewDidAppear: → sub_1002c11f0) unless
            // VideoSharingManager.activeAudioPlayer is unmuted, and a video the
            // tweak unmuted (rather than your own tap) never becomes Apollo's
            // active audio player. Protection blocks that reset and
            // Apollo's other mutes, and it can have lapsed since the feed
            // unmuted this video (a comments pop's expiry clears it; only the
            // next scroll tick takes it again), so take it here. Playback goes
            // back on too, in case the reset already landed.
            sAutoUnmutedPlayer = player;
            ActivatePlaybackAudioSession();
        }
        return;
    }
    ApolloLog(@"[VideoUnmute] Feed audible cell left the screen - releasing protection%@",
              presentedFullscreen ? @" (player stays unmuted: the fullscreen viewer is showing it)" : @"");

    if (player && player == sAutoUnmutedPlayer) sAutoUnmutedPlayer = nil;
    if (!presentedFullscreen) {
        [player setMuted:YES];
        SetVideoNodeMutedFlag(videoNode, YES);
        SyncMuteButtonIcon(richMediaNode, YES);
    }

    sFeedAudibleRichMediaNode = nil;
    sFeedAudibleVideoNode = nil;
}

// Returning from the fullscreen player leaves the feed video playing but
// re-muted by the dismiss mute dance, and with nothing scrolling there is no
// visibility event to notice it. Re-apply the feed policy once the dance has
// settled (its last step lands at T+100ms).
static void ScheduleFeedUnmuteAfterFullscreen(void) {
    if (sUnmuteFeedVideos == 0 || !sFeedAudibleRichMediaNode) return;
    __weak id weakNode = sFeedAudibleRichMediaNode;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id node = weakNode;
        if (!node) return;
        ApplyFeedUnmuteIfNeeded(node, @"after fullscreen dismiss");
    });
}

// Apollo's midpoint check just stopped the holder inside the holder's own tick.
// Offer the sound to the other playing videos in its table right after this
// scroll pass (ScheduleFeedSoundHandoff): the one that should take over may
// already have ticked (and waited) in the pass, and if the scroll ends here no
// further tick comes. Goes through
// ApplyFeedUnmuteIfNeeded, so every gate still applies; the first visible video
// that takes it wins (visibleCells is top to bottom). If none is playing, the
// stopped video stays the holder — it keeps its sound if it resumes, and the
// next video to start playing takes over from it as usual.
static void HandFeedSoundToNextPlayingVideo(id scrollView) {
    // Under the fullscreen viewer every feed tick is ignored (#1072).
    if (sPresentedMediaPageVC != nil) return;
    if (![scrollView isKindOfClass:[UITableView class]] || ![(UITableView *)scrollView window]) return;

    id stopped = sFeedAudibleRichMediaNode;
    // Settled since the tick that scheduled this: the holder resumed, another
    // video took the sound, or the holder left the screen.
    if (!stopped || FeedAudibleVideoHoldingSound()) return;
    __block id taker = nil;
    EnumerateVisibleRichMediaNodes((UITableView *)scrollView, ^(id richMediaNode) {
        if (taker || ObjectsMatch(richMediaNode, stopped)) return;
        ApplyFeedUnmuteIfNeeded(richMediaNode, @"holder stopped");
        if (sFeedAudibleRichMediaNode && !ObjectsMatch(sFeedAudibleRichMediaNode, stopped)) {
            taker = sFeedAudibleRichMediaNode;
        }
    });
    ApolloLog(@"[VideoUnmute] Feed video with the sound stopped playing - %@",
              taker ? @"handed the sound to the next playing video"
                    : @"no other video is playing, it keeps the sound in case it resumes");
}

// Never from inside the tick itself: ASTableView sends these ticks while it
// enumerates its visibility hash table (-scrollViewDidScroll:), and
// -visibleCells can lay cells out, which adds and removes cells from that same
// table ("Collection <NSConcreteHashTable> was mutated while being
// enumerated", SIGABRT). The next main-queue turn comes after that pass, so a
// scroll that ends right here still gets its handoff.
static void ScheduleFeedSoundHandoff(id scrollView) {
    __weak id weakScrollView = scrollView;
    dispatch_async(dispatch_get_main_queue(), ^{
        id strongScrollView = weakScrollView;
        if (strongScrollView) HandFeedSoundToNextPlayingVideo(strongScrollView);
    });
}

// Feed cell visibility → apply or release. Covers the cell's own media and a
// crosspost's, exactly like the mute-button icon sync does. heldSound: this
// cell had the sound going into the tick (snapshot taken before %orig, where
// Apollo's midpoint check runs).
static void HandleFeedCellVisibilityEvent(id cellNode, unsigned long long event,
                                          id scrollView, BOOL heldSound) {
    id richMediaNode = ApolloObjectIvar(cellNode, "richMediaNode");
    id crosspostNode = GetCrosspostRichMediaNodeFromOwner(cellNode);

    // ASCellNodeVisibilityEventInvisible
    if (event == 2) {
        ReleaseFeedAudioIfOwnedBy(richMediaNode);
        ReleaseFeedAudioIfOwnedBy(crosspostNode);
        // "Stays muted while on screen": coming back is a fresh start.
        ForgetFeedVideoMutedByUser(richMediaNode);
        ForgetFeedVideoMutedByUser(crosspostNode);
        // Same for the PiP badge: if the card still holds the sound when the
        // cell comes back, its first held-back tick puts the badge back.
        SetPiPSoundBadge(richMediaNode, NO);
        SetPiPSoundBadge(crosspostNode, NO);
        return;
    }

    // This tick's midpoint check stopped the video that has the sound.
    if (heldSound && !FeedAudibleVideoHoldingSound()) {
        ScheduleFeedSoundHandoff(scrollView);
    }

    // A feed player that attached while a YouTube PiP is playing and reads
    // muted == NO without a record: this cell's own nodes only (never
    // -visibleCells from a tick), one BOOL read when YouTube PiP is not playing.
    MuteSilentPlayerForYouTubePiP(richMediaNode, GetVideoNodeFromRichMediaNode(richMediaNode), @"feed");
    if (crosspostNode) {
        MuteSilentPlayerForYouTubePiP(crosspostNode, GetVideoNodeFromRichMediaNode(crosspostNode), @"feed crosspost");
    }

    BOOL applied = ApplyFeedUnmuteIfNeeded(richMediaNode, @"visible");
    if (!applied) applied = ApplyFeedUnmuteIfNeeded(crosspostNode, @"visible crosspost");

    // ASCellNodeVisibilityEventVisible: the cell just arrived, so this is the
    // one event worth waiting on when the player isn't up yet. Rect-change
    // ticks (1) keep arriving during a scroll and need no retry chain.
    if (!applied && event == 0 && (richMediaNode || crosspostNode)) {
        NSUInteger generation = ++sFeedUnmuteRetryGeneration;
        ScheduleFeedUnmuteRetry(richMediaNode ?: crosspostNode, 4, generation);
    }
}

// The comments header's automatic unmute ("Unmute Videos in Comments" →
// Always, or a header handed its sound back by the PiP card). Marks the owner
// as applied first (so Apollo's ticks during the unmute don't re-enter), and
// takes the mark back when UnmuteRichMediaNode declined: no player yet, or the
// PiP card holds the sound under PiP Keeps Sound. A held-back header is
// recorded so the card's release re-applies it (carry-in: a held-back unmute
// must not be consumed). Returns UnmuteRichMediaNode's result.
static BOOL ApplyCommentsHeaderAutoUnmute(id visibilityOwner, id richMediaNode, id videoNode,
                                          NSString *contextLabel) {
    // Already recorded as held back and the card still holds the sound: every
    // Always-mode tick would otherwise re-mark, re-try and re-log the same
    // hold-back. The card's release re-applies it.
    if (PiPPendingCommentsHeaderMatches(richMediaNode) && AutomaticUnmuteHeldBack()) {
        return NO;
    }
    if (visibilityOwner) {
        objc_setAssociatedObject(visibilityOwner, kAutoUnmuteAppliedKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (UnmuteRichMediaNode(richMediaNode, videoNode)) return YES;

    if (visibilityOwner) {
        objc_setAssociatedObject(visibilityOwner, kAutoUnmuteAppliedKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (AutomaticUnmuteHeldBack()) {
        SetPiPPendingCommentsHeader(richMediaNode, visibilityOwner);
        ApolloLog(@"[VideoUnmute] %@ auto-unmute held back by the PiP card - left pending for its release",
                  contextLabel);
    } else {
        ApolloLog(@"[VideoUnmute] %@ auto-unmute not applied - left pending for the next visible event",
                  contextLabel);
    }
    return NO;
}

// The PiP card closed (not handed back) while this header was off screen, and
// "Unmute Videos in Comments" said the header gets the sound
// (ApolloVideoUnmute_CommentsHeaderAfterPiPClose). Apply it on the header's
// first visible event that has a player. YES = handled (consumed).
static BOOL HeaderUnmuteAfterPiPClosePending(void) {
    return sHeaderUnmuteAfterPiPClose != nil || sHeaderUnmuteAfterPiPCloseLink != nil;
}

static void ClearHeaderUnmuteAfterPiPClose(void) {
    sHeaderUnmuteAfterPiPClose = nil;
    sHeaderUnmuteAfterPiPCloseLink = nil;
    sHeaderUnmuteAfterPiPCloseOwner = nil;
}

// The node the closed card left the sound to, or a rebuilt header of the same
// post (same link) on the same comments screen it was left on. Another post's
// header, or the same post opened again on a new comments screen, never matches.
static BOOL HeaderUnmuteAfterPiPCloseMatches(id richMediaNode) {
    if (!richMediaNode || !HeaderUnmuteAfterPiPClosePending()) return NO;
    if (ObjectsMatch(sHeaderUnmuteAfterPiPClose, richMediaNode)) return YES;
    id link = sHeaderUnmuteAfterPiPCloseLink;
    id owner = sHeaderUnmuteAfterPiPCloseOwner;
    if (!link || !owner || owner != sCommentsVCOwner) return NO;
    return ObjectsMatch(link, ApolloObjectIvar(richMediaNode, "link"));
}

static BOOL ConsumeHeaderUnmuteAfterPiPClose(id visibilityOwner, id richMediaNode, id videoNode,
                                             NSString *contextLabel) {
    if (!HeaderUnmuteAfterPiPCloseMatches(richMediaNode)) return NO;
    // Under the fullscreen viewer the header holds the very player the viewer
    // shows: wait for a tick after dismissal.
    if (sPresentedMediaPageVC != nil) return NO;
    BOOL rebuilt = !ObjectsMatch(sHeaderUnmuteAfterPiPClose, richMediaNode);
    ClearHeaderUnmuteAfterPiPClose();
    ApolloLog(@"[VideoUnmute] %@ back on screen%@ - giving it the sound the closed PiP card left it", contextLabel,
              rebuilt ? @" (rebuilt header of the same post)" : @"");
    ApplyCommentsHeaderAutoUnmute(visibilityOwner, richMediaNode, videoNode, contextLabel);
    return YES;
}

// Give a header the sound the PiP card's release left it. The pending record
// is cleared first (so ApplyCommentsHeaderAutoUnmute's hold-back guard does not
// short-circuit) and put back when the unmute did not land for any reason other
// than a fresh hold-back (which records it itself): no player yet, for example.
// It stays pending until an unmute actually lands or the post is left.
static BOOL ApplyPendingPiPCommentsHeader(id visibilityOwner, id richMediaNode, id videoNode,
                                          NSString *contextLabel) {
    ClearPiPPendingCommentsHeader();
    if (ApplyCommentsHeaderAutoUnmute(visibilityOwner, richMediaNode, videoNode, contextLabel)) return YES;
    if (!PiPPendingCommentsHeaderPending()) {
        SetPiPPendingCommentsHeader(richMediaNode, visibilityOwner);
        ApolloLog(@"[VideoUnmute] %@ PiP hand-back unmute did not land - it stays pending", contextLabel);
    }
    return NO;
}

// The card released the sound while this header was off screen (scrolled away
// inside the post, or under another screen): the release left it pending, and
// this is its next visible event with a player. YES = handled.
static BOOL ConsumePiPPendingCommentsHeader(id visibilityOwner, id richMediaNode, id videoNode,
                                            NSString *contextLabel) {
    if (!PiPPendingCommentsHeaderMatches(richMediaNode)) return NO;
    // A header rebuilt by the scroll back (same post, new node): the record
    // follows it, so a release that comes while it is on screen re-applies to
    // this node and its owner, not to the old one.
    if (!ObjectsMatch(sPiPPendingCommentsHeaderNode, richMediaNode)) {
        ApolloLog(@"[VideoUnmute] %@ is a rebuilt header of the post the PiP card's release left pending - rebinding the record", contextLabel);
        SetPiPPendingCommentsHeader(richMediaNode, visibilityOwner);
    }
    // A card still holding the sound keeps it pending (the hold-back guard in
    // ApplyCommentsHeaderAutoUnmute keeps the Always path quiet meanwhile).
    if (AnyPiPHoldsSound()) return NO;
    // Under the fullscreen viewer the header holds the very player the viewer
    // shows: the viewer's dismissal decides, as on the release path.
    if (sPresentedMediaPageVC != nil) return NO;
    if (sUnmuteCommentsVideos < 1) {
        ClearPiPPendingCommentsHeader();
        ApolloLog(@"[VideoUnmute] %@ back on screen - Unmute Videos in Comments is Default, dropping the PiP hand-back", contextLabel);
        return NO;
    }
    ApolloLog(@"[VideoUnmute] %@ back on screen - giving it the sound the PiP card's release left pending", contextLabel);
    ApplyPendingPiPCommentsHeader(visibilityOwner, richMediaNode, videoNode, contextLabel);
    return YES;
}

// Re-apply a silent PiP hand-back (sHeaderSilentHandBack*) to this header: its
// player, whichever one it has now, must read muted. YES = this is that header
// and it stays muted (the caller skips the Always auto-unmute, as the
// hand-back's applied mark does for the original node). NO = not that header,
// or its player has since been made audible deliberately (the record ends).
// visibilityOwner may be nil (player retries).
static BOOL ReapplyHeaderSilentHandBack(id visibilityOwner, id richMediaNode, id videoNode,
                                        NSString *contextLabel) {
    if (!HeaderSilentHandBackMatches(richMediaNode)) return NO;
    // A header rebuilt by the scroll back (same post, new node): the record
    // follows it, and its owner gets the applied mark the hand-back gave the
    // original node's owner.
    if (!ObjectsMatch(sHeaderSilentHandBackNode, richMediaNode)) {
        ApolloLog(@"[VideoUnmute] %@ is a rebuilt header of the post a silent PiP hand-back left muted - rebinding the record", contextLabel);
        SetHeaderSilentHandBack(richMediaNode);
        if (visibilityOwner) {
            objc_setAssociatedObject(visibilityOwner, kAutoUnmuteAppliedKey, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    AVPlayer *player = videoNode ? GetPlayerFromVideoNode(videoNode) : nil;
    // No player yet: it stays pending for the next event or Playback raise.
    if (!player) return YES;
    // The fullscreen viewer is showing this very player (a shareable header
    // video opened fullscreen): the viewer's controls own its sound, and the
    // record waits. A viewer swiped to another video does not count: the
    // header's player is then an inline player like any other, and must not
    // sound next to the fullscreen video.
    if (PlayerIsPresentedFullscreen(player)) return YES;
    if ([player isMuted]) {
        SetVideoNodeMutedFlag(videoNode, YES);
        SyncMuteButtonIcon(richMediaNode, YES);
        return YES;
    }
    if (PlayerIsDeliberatelyAudible(player) || ApolloPiP_IsOwnedPlayer(player)) {
        ApolloLog(@"[VideoUnmute] %@ silent PiP hand-back - player %p was deliberately given the sound since, dropping the record",
                  contextLabel, player);
        ClearHeaderSilentHandBack();
        return NO;
    }
    ApolloLog(@"[VideoUnmute] %@ silent PiP hand-back - player %p reads unmuted (attached or replaced since), muting it",
              contextLabel, player);
    [player setMuted:YES];
    SetVideoNodeMutedFlag(videoNode, YES);
    SyncMuteButtonIcon(richMediaNode, YES);
    return YES;
}

// Something is raising the session to Playback, which would make a header
// player that only Ambient kept silent audible. Called from the AVAudioSession
// category hooks before the change. The record and the nodes are main-thread
// state: on the main thread the re-mute runs synchronously, before the raise;
// a raise from another thread only reads the atomic armed flag and queues the
// re-mute to the main queue (asynchronously: the main thread may itself be
// waiting on the calling thread). One atomic BOOL read when nothing is pending.
static void MuteSilentHandBackHeaderBeforePlaybackRaise(void) {
    if (!__atomic_load_n(&sHeaderSilentHandBackArmed, __ATOMIC_ACQUIRE)) return;
    if (![NSThread isMainThread]) {
        ApolloLog(@"[VideoUnmute] Playback raised off the main thread with a silent PiP hand-back pending - re-muting the header on the main queue");
        dispatch_async(dispatch_get_main_queue(), ^{
            MuteSilentHandBackHeaderBeforePlaybackRaise();
        });
        return;
    }
    if (!HeaderSilentHandBackPending()) return;
    id richMediaNode = sCommentsRichMediaNode;
    if (!HeaderSilentHandBackMatches(richMediaNode)) richMediaNode = sHeaderSilentHandBackNode;
    if (!richMediaNode) return;
    id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
    if (!videoNode) return;
    ReapplyHeaderSilentHandBack(nil, richMediaNode, videoNode, @"Comments header (Playback raise)");
}

static void HandleCommentsRichMediaVisibilityEvent(id visibilityOwner,
                                                   id richMediaNode,
                                                   unsigned long long event,
                                                   NSString *contextLabel) {
    if (!visibilityOwner || !richMediaNode) return;

    // ASCellNodeVisibilityEventInvisible (2): cell scrolled out of view.
    // Clear auto-unmute protection AND saved refs — the video is no longer
    // visible, so MediaPageVC dismiss should not re-unmute it.
    if (event == 2) {
        if (sIsNavigatingBack) {
            ApolloLog(@"[VideoUnmute] %@ cell invisible during back navigation — keeping protection", contextLabel);
            return;
        }
        id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
        AVPlayer *player = videoNode ? GetPlayerFromVideoNode(videoNode) : nil;

        // Rotation under the fullscreen viewer (see PlayerIsPresentedFullscreen):
        // the header cell fell off the shorter viewport, but the viewer is still
        // playing this player, so it stays unmuted — the viewer's own dismissal
        // mutes it. Refs are still dropped: the header is off-screen, and the
        // post-dismiss re-unmute must not sound an invisible video.
        BOOL presentedFullscreen = PlayerIsPresentedFullscreen(player);
        ApolloLog(@"[VideoUnmute] %@ cell invisible — clearing protection and refs%@", contextLabel,
                  presentedFullscreen ? @" (player stays unmuted: the fullscreen viewer is showing it)" : @"");

        sAutoUnmutedPlayer = nil;  // Clear first so our setMuted: hook doesn't block

        if (videoNode && !presentedFullscreen) {
            SetVideoNodeMutedFlag(videoNode, YES);
            [player setMuted:YES];
        }

        sCommentsRichMediaNode = nil;
        sCommentsVideoNode = nil;
        // The header left its surface: a button-unmute the user gave it no
        // longer describes anything on screen (under the fullscreen viewer the
        // viewer's own record covers the shared player).
        if (sHeaderUserUnmutedPlayer && sHeaderUserUnmutedPlayer == player) {
            ApolloLog(@"[VideoUnmute] %@ cell invisible — dropping the header's deliberate-unmute record", contextLabel);
            sHeaderUserUnmutedPlayer = nil;
        }
        return;
    }

    BOOL unmuteApplied = objc_getAssociatedObject(visibilityOwner, kAutoUnmuteAppliedKey) != nil;
    id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
    if (!videoNode) return;

    if (sUnmuteCommentsVideos >= 1) {
        sCommentsRichMediaNode = richMediaNode;
        sCommentsVideoNode = videoNode;
    }

    AVPlayer *player = GetPlayerFromVideoNode(videoNode);
    if (!player) {
        ApolloLog(@"[VideoUnmute] %@ player not ready (event=%llu), scheduling retry",
                  contextLabel, event);

        __weak id weakOwner = visibilityOwner;
        __weak id weakRichMediaNode = richMediaNode;
        __weak id weakVideoNode = videoNode;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            id strongOwner = weakOwner;
            id rmNode = weakRichMediaNode;
            id vNode = weakVideoNode;
            if (!strongOwner || !rmNode || !vNode) return;

            AVPlayer *retryPlayer = GetPlayerFromVideoNode(vNode);
            if (!retryPlayer) {
                ApolloLog(@"[VideoUnmute] %@ retry: player still not ready after 500ms", contextLabel);
                return;
            }

            SyncMuteButtonIcon(rmNode, [retryPlayer isMuted]);
            // A player that attached while a YouTube PiP is playing (see
            // MuteSilentPlayerForYouTubePiP).
            MuteSilentPlayerForYouTubePiP(rmNode, vNode, contextLabel);

            // A closed card's pending hand-back of the sound counts as this
            // node's first visible event with a player.
            if (HeaderUnmuteAfterPiPCloseMatches(rmNode)
                && !SkipUnmuteIfOffScreen(rmNode, [contextLabel stringByAppendingString:@" retry (PiP close)"])
                && ConsumeHeaderUnmuteAfterPiPClose(strongOwner, rmNode, vNode, contextLabel)) {
                return;
            }
            if (PiPPendingCommentsHeaderMatches(rmNode)
                && !SkipUnmuteIfOffScreen(rmNode, [contextLabel stringByAppendingString:@" retry (PiP release)"])
                && ConsumePiPPendingCommentsHeader(strongOwner, rmNode, vNode, contextLabel)) {
                return;
            }
            // A silent PiP hand-back: the player that just attached is muted too.
            if (ReapplyHeaderSilentHandBack(strongOwner, rmNode, vNode,
                                            [contextLabel stringByAppendingString:@" retry"])) {
                return;
            }

            if (sUnmuteCommentsVideos == 2 && sPresentedMediaPageVC == nil
                && !objc_getAssociatedObject(strongOwner, kAutoUnmuteAppliedKey)) {
                // The comments screen may have been swiped away during the
                // 500ms wait (see SkipUnmuteIfOffScreen). Leave the flag unset
                // so its next Visible event still unmutes if it comes back.
                if (SkipUnmuteIfOffScreen(rmNode, [contextLabel stringByAppendingString:@" retry unmute"])) return;
                ApolloLog(@"[VideoUnmute] %@ retry: unmuting after delay (muted=%d)",
                          contextLabel, [retryPlayer isMuted]);
                ApplyCommentsHeaderAutoUnmute(strongOwner, rmNode, vNode, contextLabel);
            }
        });
        return;
    }

    SyncMuteButtonIcon(richMediaNode, [player isMuted]);
    // A fresh header player reads muted == NO; while a YouTube PiP is playing
    // that would be audible with the ringer on (see MuteSilentPlayerForYouTubePiP).
    MuteSilentPlayerForYouTubePiP(richMediaNode, videoNode, contextLabel);

    // A PiP card that closed while this header was off screen left it the
    // sound (Step 3 of the sound-settings plan). Before the mode gate: Remember
    // from Full Screen can hand the header the sound too.
    if (ConsumeHeaderUnmuteAfterPiPClose(visibilityOwner, richMediaNode, videoNode, contextLabel)) return;
    // The card's release found this header off screen and left it pending.
    // Before the mode and applied gates for the same reason.
    if (ConsumePiPPendingCommentsHeader(visibilityOwner, richMediaNode, videoNode, contextLabel)) return;
    // The card handed this header its video back muted: whatever player it
    // has now stays muted, and Always does not unmute it.
    if (ReapplyHeaderSilentHandBack(visibilityOwner, richMediaNode, videoNode, contextLabel)) return;

    if (sUnmuteCommentsVideos != 2) return;
    if (unmuteApplied) return;
    // Never (re-)arm protection from a tick underneath the fullscreen viewer
    // (the header holds the very player it is showing).
    if (sPresentedMediaPageVC != nil) return;

    ApolloLog(@"[VideoUnmute] %@ auto-unmuting (event=%llu, muted=%d)",
              contextLabel, event, [player isMuted]);
    ApplyCommentsHeaderAutoUnmute(visibilityOwner, richMediaNode, videoNode, contextLabel);
}

// =============================================================================
// MARK: - A different video goes fullscreen
// =============================================================================
//
// The fullscreen viewer is the surface being watched. When it shows a DIFFERENT
// video than the one the tweak made audible inline (sAutoUnmutedPlayer: the feed
// video that has the sound, or the comments header), the inline one has to go
// quiet. Left alone it keeps playing with sound underneath the viewer, because
// our AVPlayer.setMuted: hook blocks every mute Apollo sends it, including the
// one Apollo sends for exactly this moment (see didTapVideoNode:).
//
// Three ways in, whichever sees the other video first:
//   - RichMediaNode.didTapVideoNode: — the tap on another video, just before
//     Apollo presents it and runs its own activeAudioPlayer arbitration.
//   - MediaViewerAnimationController.animateTransition: — the viewer took over a
//     shareable player (the cell's AVPlayer moves into the viewer).
//   - MediaViewerController.observeValueForKeyPath:… — a player of the viewer's
//     own (a comment's video link, an album page, a non-shareable source) only
//     exists once the viewer has laid itself out, after the transition started,
//     and Apollo starts observing it right then.
// Not for an image page, and not for the same video: the same player (the
// same-player path in animateTransition: owns it) or the same post in a player
// of the viewer's own (the same-link handling in viewDidDisappear: owns that).
//
// The viewer's dismissal gives the sound back, per the inline video's own
// setting — except when the fullscreen PiP button hands the video to PiP (PiP
// owns that dismissal's audio), or when the inline video left the screen while
// the viewer was up.

// The rich media node playing `player` with the sound the tweak gave it: the
// feed video that has the sound, or the comments header. nil when neither.
// The header goes first: while the post of the feed video that has the sound
// is open, that feed cell (off screen, still the feed's audible video) answers
// with the same shared player, and the header is the one on screen.
static id InlineRichMediaNodeForAudiblePlayer(AVPlayer *player) {
    if (RichMediaNodeContainsPlayer(sCommentsRichMediaNode, player)) return sCommentsRichMediaNode;
    if (RichMediaNodeContainsPlayer(sFeedAudibleRichMediaNode, player)) return sFeedAudibleRichMediaNode;
    return nil;
}

// The rich media node whose video node shows `richMediaNode`'s player layer
// right now, when that is another node: Apollo moves a feed video's layer into
// the comments header of its post while the post is open. nil otherwise.
static id RichMediaNodeShowingPlayerOf(id richMediaNode) {
    AVPlayerLayer *playerLayer = GetPlayerLayerFromVideoNode(GetVideoNodeFromRichMediaNode(richMediaNode));
    CALayer *host = playerLayer.superlayer;
    if (![host respondsToSelector:@selector(asyncdisplaykit_node)]) return nil;
    id hostVideoNode = ((id (*)(id, SEL))objc_msgSend)(host, @selector(asyncdisplaykit_node));
    id hostNode = [hostVideoNode respondsToSelector:@selector(supernode)]
        ? ((id (*)(id, SEL))objc_msgSend)(hostVideoNode, @selector(supernode)) : nil;
    Class richMediaNodeClass = ApolloClassRichMediaNode;
    if (!hostNode || ObjectsMatch(hostNode, richMediaNode)
        || !richMediaNodeClass || ![hostNode isKindOfClass:richMediaNodeClass]) {
        return nil;
    }
    return GetVideoNodeFromRichMediaNode(hostNode) == hostVideoNode ? hostNode : nil;
}

// Mute the inline video the tweak made audible, for the fullscreen viewer
// `viewer` — nil from the tap, where Apollo presents the viewer afterwards and
// its viewWillAppear: claims the record. Protection goes first, or our
// AVPlayer.setMuted: hook would veto this mute (and Apollo's own), and the mute
// icon follows the player.
static void SilenceInlineVideoForFullscreen(id viewer, NSString *reason) {
    AVPlayer *player = sAutoUnmutedPlayer;
    if (!player) return;
    // A PiP card arbitrates its own audio (ApolloPiP_YieldAudioToPlayer).
    if (ApolloPiP_IsOwnedPlayer(player)) return;

    id richMediaNode = InlineRichMediaNodeForAudiblePlayer(player);
    id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
    ApolloLog(@"[VideoUnmute] Another video is going fullscreen (%@) - muting inline video %p until the viewer closes%@",
              reason, player, richMediaNode ? @"" : @" (no longer the feed video or comments header, so it stays muted)");

    sAutoUnmutedPlayer = nil;
    [player setMuted:YES];
    SetVideoNodeMutedFlag(videoNode, YES);
    if (richMediaNode) SyncMuteButtonIcon(richMediaNode, YES);
    // The feed cell's video can be on screen in its post's header (comments
    // setting Default, where the header isn't tracked): that icon is the one
    // in view.
    id showingNode = richMediaNode ? RichMediaNodeShowingPlayerOf(richMediaNode) : nil;
    if (showingNode) SyncMuteButtonIcon(showingNode, YES);

    sSilencedForViewerRichMediaNode = richMediaNode;
    sSilencedForViewer = viewer;
}

// The viewer is up and shows `fullscreenPlayer` (nil for an image page, or a
// video whose player the viewer hasn't built yet): silence the inline video
// when that is a different video.
static void SilenceInlineVideoIfViewerShowsOtherVideo(id viewer, AVPlayer *fullscreenPlayer, NSString *reason) {
    AVPlayer *audible = sAutoUnmutedPlayer;
    if (!audible || !fullscreenPlayer || fullscreenPlayer == audible) return;
    // The inline video's own post, in a player of the viewer's own.
    id inlineNode = InlineRichMediaNodeForAudiblePlayer(audible);
    if (inlineNode && ObjectsMatch(ApolloObjectIvar(viewer, "link"), ApolloObjectIvar(inlineNode, "link"))) return;
    SilenceInlineVideoForFullscreen(viewer, reason);
}

// The viewer an inline video went quiet for is closing: give the sound back,
// per that video's own setting. Called from viewDidDisappear: BEFORE %orig. The
// dismissal in %orig mutes only the viewer's own player (a different one, or
// this video would not have been silenced) and then runs Apollo's mute dance,
// whose session downgrade lands a few milliseconds later; with protection
// already back, our AVAudioSession hooks block that downgrade exactly as they
// did before the viewer opened, so the restored video's session never drops.
static void RestoreInlineVideoSilencedForViewer(id viewer, BOOL handedToPiP) {
    id richMediaNode = sSilencedForViewerRichMediaNode;
    id silencedFor = sSilencedForViewer;
    if (!richMediaNode || (silencedFor && silencedFor != viewer)) return;
    sSilencedForViewerRichMediaNode = nil;
    sSilencedForViewer = nil;

    if (handedToPiP) {
        ApolloLog(@"[VideoUnmute] Fullscreen video handed to PiP - the inline video it muted stays muted");
        return;
    }

    if (ObjectsMatch(richMediaNode, sFeedAudibleRichMediaNode)) {
        ApolloLog(@"[VideoUnmute] Fullscreen viewer closed - restoring the feed video it muted");
        // Not eligible this instant (e.g. Apollo paused it under the viewer):
        // the usual after-fullscreen re-apply tries again once the dance settles.
        if (!ApplyFeedUnmuteIfNeeded(richMediaNode, @"after another video's fullscreen")) {
            ScheduleFeedUnmuteAfterFullscreen();
        }
    } else if (ObjectsMatch(richMediaNode, sCommentsRichMediaNode) && sUnmuteCommentsVideos >= 1) {
        ApolloLog(@"[VideoUnmute] Fullscreen viewer closed - restoring the comments header video it muted");
        ReUnmuteAfterFullscreenWhenReady(richMediaNode, sCommentsVideoNode, 3);
    } else {
        ApolloLog(@"[VideoUnmute] Fullscreen viewer closed - the inline video it muted left the screen meanwhile, leaving it muted");
    }
}

// =============================================================================
// MARK: - Volume buttons unmute the video playing inline (issue #1874)
// =============================================================================
//
// Apollo's fullscreen viewer unmutes its video when you press a volume button:
// MediaPageViewController registers for the system volume notification at init
// (FUN_10025adfc) and its handler (volumeButtonPressed(notification:) →
// FUN_1002685d8) unmutes the viewer's player when the change's reason is
// ExplicitVolumeChange and no other app is playing audio. Nothing else listens,
// so a video autoplaying muted in the feed or a post's header stays muted
// however far you turn the volume up.
//
// This listens app-wide for the same notification and, when the press is not
// the viewer's, unmutes the video playing inline on screen by sending the tap
// its own speaker button sends (muteUnmuteButtonTappedWithSender: →
// FUN_10058b800). A volume press then does exactly what a tap does: Apollo's
// unmute (FUN_100341894: Playback session, setMuted:NO, activeAudioPlayer) and
// the tweak's tap hook below ("Unmute Videos in Feed" Remember memory, the one
// audible feed video, resuming a force-paused video, PiP audio hand-off). No
// second unmute path with its own rules.
//
// Gallery View's viewer (and the Duo post column, which embeds it) plays its
// own AVPlayer with its own mute button, outside any table, so the walk below
// asks each viewer on screen for its page's video too, and unmutes it the way
// that button does (ApolloGalleryImageViewer -unmuteForVolumeButton). Like
// Apollo's viewer, a paused video there counts: the press turns its sound on
// and leaves it paused.
//
// It stays out of the way when:
//   - the change isn't a button press (Reason != ExplicitVolumeChange), the
//     app isn't active, or a fullscreen viewer is up (its listener owns it);
//   - another app is playing audio (secondaryAudioShouldBeSilencedHint, the
//     viewer's own test) or the PiP card is playing with sound (a paused or
//     finished card leaves the press to the inline video);
//   - a screen is presented over it (a sheet or an alert): the press is
//     about that, not the video behind it;
//   - a video on screen already has sound: the press is just a volume change.
// Only a playing video that shows a mute button counts. When several muted
// videos play at once (two short videos in the feed, or the feed and a post
// side by side on a wide screen), the one with most of its picture on screen
// gets the sound.

// Notification and reason key, per platform (the viewer's init and handler
// pick the same pair on isiOSAppOnMac).
static NSString *const kVolumeChangeNotificationName = @"SystemVolumeDidChange";
static NSString *const kVolumeChangeReasonKey = @"Reason";
static NSString *const kVolumeChangeNotificationNameMac = @"AVSystemController_SystemVolumeDidChangeNotification";
static NSString *const kVolumeChangeReasonKeyMac = @"AVSystemController_AudioVolumeChangeReasonNotificationParameter";
static NSString *const kVolumeChangeReasonButtonPress = @"ExplicitVolumeChange";
static NSString *sVolumeChangeReasonKey = nil;

// The viewer creates an MPVolumeView right before it registers. Keep one alive
// the same way, so whether presses are delivered never depends on a viewer
// having been opened. It is never put in a window, so the system volume HUD
// still shows.
static UIView *sVolumeNotificationView = nil;

// The app's own top screen in each foreground window: the presented chain
// followed to its end. A window whose top screen is presented over the app
// (a sheet, alert or the viewer) yields that screen, which holds no inline
// video, so presses made there are left alone.
static UIViewController *VolumeUnmuteTopViewController(UIWindow *window) {
    UIViewController *viewController = window.rootViewController;
    while (viewController.presentedViewController
           && !viewController.presentedViewController.isBeingDismissed) {
        viewController = viewController.presentedViewController;
    }
    return viewController;
}

// Every visible table under view (feed, comments, profile, search results, and
// both columns of a split screen), and every Gallery View viewer (presented
// from Gallery View, or embedded in the Duo's post column). Tab and navigation
// containers only keep their current child's view in the hierarchy, so a
// hidden tab or a screen under a push is not walked.
static void CollectVisibleVideoHosts(UIView *view, NSMutableArray<UITableView *> *tables,
                                     NSMutableArray<ApolloGalleryImageViewer *> *galleryViewers) {
    if (!view || view.hidden || view.alpha < 0.01) return;
    // A view controller's own view answers to it first.
    if ([view.nextResponder isKindOfClass:[ApolloGalleryImageViewer class]]) {
        [galleryViewers addObject:(ApolloGalleryImageViewer *)view.nextResponder];
        return;
    }
    if ([view isKindOfClass:[UITableView class]]) {
        [tables addObject:(UITableView *)view];
        return;
    }
    for (UIView *subview in view.subviews) CollectVisibleVideoHosts(subview, tables, galleryViewers);
}

// Area of the layer's picture inside its window (0 when off screen).
static CGFloat VisibleAreaOfLayerInWindow(CALayer *layer, UIWindow *window) {
    if (!layer || !window) return 0;
    CGRect inWindow = [layer convertRect:layer.bounds toLayer:window.layer];
    CGRect visible = CGRectIntersection(inWindow, window.layer.bounds);
    if (CGRectIsNull(visible)) return 0;
    return visible.size.width * visible.size.height;
}

// YES when the node's mute button is in a window and not hidden: the video has
// a sound control (Apollo shows none on a silent GIF).
static BOOL RichMediaNodeShowsMuteButton(id richMediaNode) {
    id muteButtonNode = ApolloObjectIvar(richMediaNode, "muteUnmuteButtonNode");
    if (!muteButtonNode || !NodeViewIsInWindow(muteButtonNode)) return NO;
    UIView *buttonView = ((UIView *(*)(id, SEL))objc_msgSend)(muteButtonNode, @selector(view));
    return !buttonView.hidden && buttonView.alpha > 0.01;
}

static void UnmuteInlineVideoForVolumeButton(void) {
    // Same test the viewer uses: music or a podcast from another app is
    // playing, so the press is for it.
    if ([[AVAudioSession sharedInstance] secondaryAudioShouldBeSilencedHint]) {
        ApolloLog(@"[VideoUnmute] Volume button: another app is playing audio - leaving videos muted");
        return;
    }
    if (ApolloPiP_CardIsPlayingWithSound()) {
        ApolloLog(@"[VideoUnmute] Volume button: the PiP card is playing with sound - leaving videos muted");
        return;
    }
    // A YouTube video in system PiP is the one being turned up: the tap sent
    // below would count as the user choosing a feed video, and pause it.
    if (ApolloYTPiP_HoldsBackAutomaticUnmute()) {
        ApolloLog(@"[VideoUnmute] Volume button: a YouTube video is playing in PiP - leaving videos muted");
        return;
    }

    __block id chosenNode = nil;
    __block ApolloGalleryImageViewer *chosenGalleryViewer = nil;
    __block AVPlayer *chosenPlayer = nil;
    __block CGFloat chosenArea = 0;
    __block BOOL videoAlreadyAudible = NO;

    for (UIWindow *window in ApolloAllWindows()) {
        if (window.hidden || window.windowLevel != UIWindowLevelNormal) continue;
        if (window.windowScene.activationState != UISceneActivationStateForegroundActive) continue;

        NSMutableArray<UITableView *> *tables = [NSMutableArray array];
        NSMutableArray<ApolloGalleryImageViewer *> *galleryViewers = [NSMutableArray array];
        CollectVisibleVideoHosts(VolumeUnmuteTopViewController(window).view, tables, galleryViewers);

        for (ApolloGalleryImageViewer *viewer in galleryViewers) {
            AVPlayerLayer *playerLayer = [viewer volumeButtonPlayerLayer];
            AVPlayer *player = playerLayer.player;
            if (!player || ApolloPiP_IsOwnedPlayer(player)) continue;
            if (!ApolloVideoSwipeFix_LayerIsOnScreen(playerLayer)) continue;
            if (![player isMuted]) {
                videoAlreadyAudible = YES;
                continue;
            }
            CGFloat area = VisibleAreaOfLayerInWindow(playerLayer, window);
            if (area > chosenArea) {
                chosenArea = area;
                chosenGalleryViewer = viewer;
                chosenNode = nil;
                chosenPlayer = player;
            }
        }

        for (UITableView *tableView in tables) {
            EnumerateVisibleRichMediaNodes(tableView, ^(id richMediaNode) {
                id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
                if (!NodeViewIsInWindow(videoNode)) return;

                // The tap handler reads the player off the node's player layer,
                // so that is the player that has to be there.
                AVPlayerLayer *playerLayer = GetPlayerLayerFromVideoNode(videoNode);
                AVPlayer *player = playerLayer.player;
                if (!player || ApolloPiP_IsOwnedPlayer(player)) return;

                // Only the node actually showing the picture: a feed cell whose
                // shared layer moved into the post beside it reads NO here, and
                // the post's header (the node holding the layer now) counts.
                CALayer *videoNodeLayer = ((CALayer *(*)(id, SEL))objc_msgSend)(videoNode, @selector(layer));
                if (!LayerIsInLayerTreeOf(playerLayer, videoNodeLayer)) return;
                if (!ApolloVideoSwipeFix_LayerIsOnScreen(playerLayer)) return;

                // Playing: rate, or Apollo's autoplay still holding it through a
                // loop restart (see FeedVideoInAutoplayRange).
                if ([player rate] <= 0.0f && !FeedVideoInAutoplayRange(richMediaNode)) return;

                if (![player isMuted]) {
                    videoAlreadyAudible = YES;
                    return;
                }
                if (!RichMediaNodeShowsMuteButton(richMediaNode)) return;

                CGFloat area = VisibleAreaOfLayerInWindow(playerLayer, window);
                if (area > chosenArea) {
                    chosenArea = area;
                    chosenNode = richMediaNode;
                    chosenGalleryViewer = nil;
                    chosenPlayer = player;
                }
            });
        }
    }

    if (videoAlreadyAudible) {
        ApolloLog(@"[VideoUnmute] Volume button: a video on screen already has sound - just a volume change");
        return;
    }
    if (chosenGalleryViewer) {
        ApolloLog(@"[VideoUnmute] Volume button: unmuting the gallery viewer's video on screen (player %p)", chosenPlayer);
        [chosenGalleryViewer unmuteForVolumeButton];
        return;
    }
    if (!chosenNode) {
        ApolloLog(@"[VideoUnmute] Volume button: no muted video is playing on screen");
        return;
    }

    BOOL inCommentsHeader = ApolloReadBoolIvar(chosenNode, "isShownInCommentsHeader", NO);
    id muteButtonNode = ApolloObjectIvar(chosenNode, "muteUnmuteButtonNode");
    ApolloLog(@"[VideoUnmute] Volume button: unmuting the %@ video playing on screen (player %p)",
              inCommentsHeader ? @"post header" : @"feed", chosenPlayer);
    ((void (*)(id, SEL, id))objc_msgSend)(chosenNode, @selector(muteUnmuteButtonTappedWithSender:),
                                          muteButtonNode);
    if (![chosenPlayer isMuted]) return;

    // Apollo's tap flips the icon first and only unmutes through the cell's
    // actionDelegate. A post header can lack one (that is why the comments
    // settings above unmute through UnmuteRichMediaNode): put the icon back and
    // unmute it the same way.
    SyncMuteButtonIcon(chosenNode, YES);
    if (inCommentsHeader) {
        ApolloLog(@"[VideoUnmute] Volume button: the header's tap did not unmute (no action delegate) - unmuting it directly");
        UnmuteRichMediaNode(chosenNode, GetVideoNodeFromRichMediaNode(chosenNode));
    } else {
        ApolloLog(@"[VideoUnmute] Volume button: the feed video's tap did not unmute (no action delegate) - left muted");
    }
}

static void HandleSystemVolumeChange(NSNotification *notification) {
    id reason = sVolumeChangeReasonKey ? notification.userInfo[sVolumeChangeReasonKey] : nil;
    if (![reason isKindOfClass:[NSString class]]
        || ![(NSString *)reason isEqualToString:kVolumeChangeReasonButtonPress]) {
        return;
    }
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;
    // The viewer is up: its own listener unmutes it.
    if (sPresentedMediaPageVC != nil) return;
    UnmuteInlineVideoForVolumeButton();
}

static void InstallVolumeButtonUnmute(void) {
    BOOL onMac = [[NSProcessInfo processInfo] isiOSAppOnMac];
    NSString *notificationName = onMac ? kVolumeChangeNotificationNameMac : kVolumeChangeNotificationName;
    sVolumeChangeReasonKey = onMac ? kVolumeChangeReasonKeyMac : kVolumeChangeReasonKey;

    // Posted off the main thread; everything above walks UIKit.
    [[NSNotificationCenter defaultCenter] addObserverForName:notificationName
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *notification) {
        HandleSystemVolumeChange(notification);
    }];

    dispatch_async(dispatch_get_main_queue(), ^{
        Class volumeViewClass = NSClassFromString(@"MPVolumeView");
        if (volumeViewClass && !sVolumeNotificationView) {
            sVolumeNotificationView = [[volumeViewClass alloc] initWithFrame:CGRectZero];
        }
        ApolloLog(@"[VideoUnmute] ctor: volume button unmute installed (%@, volume view %@)",
                  notificationName, sVolumeNotificationView ? @"created" : @"MISSING");
    });
}

// =============================================================================
// MARK: - Hooks
// =============================================================================

// ---------------------------------------------------------------------------
// RichMediaHeaderCellNode: the comments header video cell
// ---------------------------------------------------------------------------
// cellNodeVisibilityEvent: fires when the cell's visibility changes in the
// scroll view (visible, invisible, rect changed, etc). Two responsibilities
// (both skipped while PiP owns this cell's player, and on event=1 ticks):
//
// 1. Icon sync (native bug fix, runs on visible/invisible events):
//    For shareable videos, the button setup code (sub_100582a0c) checks
//    [videoNode player] to set the initial isMuted state. But for shareable
//    videos, [videoNode player] is nil (the player is on the playerLayer).
//    The code defaults to isMuted=false (unmuted icon) even though the player
//    is actually muted. We correct this on every visibility event so the icon
//    stays in sync — including after returning from MediaViewer, which
//    force-mutes the player via viewDidDisappear.
//
// 2. Auto-unmute (only if toggle enabled, one-shot per cell instance):
//    Unmutes the player and syncs the icon to "unmuted" state.
// ---------------------------------------------------------------------------
%hook RichMediaHeaderCellNode

- (void)cellNodeVisibilityEvent:(unsigned long long)event
                   inScrollView:(id)scrollView
                  withCellFrame:(CGRect)frame {
    // Post & Comments folds this row away while the left column plays the
    // post: its video sits out (no play, unmute or Picture in Picture).
    if (ApolloDuoPostSplitSilencesHeader(self)) return;
    id richMediaNode = GetIvarObject(self, "richMediaNode");
    // PiP first: it may take over (scroll-away) or restore (scroll-back) on
    // this event. YES = PiP owns this cell's player and %orig must be skipped
    // so Apollo's synchronous play/pause never touches it. The unmute handling
    // below is also skipped — protection state must not change under PiP.
    if (ApolloPiP_HandleCommentsVisibilityEvent(self, richMediaNode, event)) {
        return;
    }
    %orig;
    // event=1 (VisibleRectChanged) fires on every layout tick during scroll.
    // Skip the verbose path entirely — the icon-sync inside SyncMuteButtonIcon
    // is a no-op when state already matches, but the log line itself floods.
    if (event == 1) return;
    HandleCommentsRichMediaVisibilityEvent(self, richMediaNode, event,
                                           @"comments header video");
}

%end

%hook CommentsHeaderCellNode

- (void)cellNodeVisibilityEvent:(unsigned long long)event
                   inScrollView:(id)scrollView
                  withCellFrame:(CGRect)frame {
    id crosspostRichMediaNode = GetCrosspostRichMediaNodeFromOwner(self);
    // PiP first (see RichMediaHeaderCellNode above) — covers crosspost videos.
    if (ApolloPiP_HandleCommentsVisibilityEvent(self, crosspostRichMediaNode, event)) {
        return;
    }
    %orig;

    // event=1 (VisibleRectChanged) fires on every layout tick during scroll.
    // Skip entirely — nothing for us to do on rect-change ticks.
    if (event == 1) return;

    if (!crosspostRichMediaNode) return;

    ApolloLog(@"[VideoUnmute] CommentsHeaderCellNode visibility event=%llu for crosspost rich media",
              event);
    HandleCommentsRichMediaVisibilityEvent(self, crosspostRichMediaNode, event,
                                           @"comments crosspost video");
}

%end

// ---------------------------------------------------------------------------
// LargePostCellNode: the feed's video cell. Same visibility callback the
// comments header uses, and the point where Apollo starts/stops feed autoplay
// (inside %orig), so "Unmute Videos in Feed" applies right after it.
//
// PiP hooks this selector too (ApolloPictureInPicture.xm) — separate %hook in
// a separate file chains normally, and when PiP owns the player it skips %orig
// so neither this hook nor Apollo's own play/pause runs. That is the behaviour
// we want: a PiP-owned player keeps its own audio policy.
// ---------------------------------------------------------------------------
// Grouped so that a future binary without this class costs only the feed
// feature, not the comments/fullscreen unmute handling in the rest of the file.
%group FeedUnmute

%hook LargePostCellNode

- (void)cellNodeVisibilityEvent:(unsigned long long)event
                   inScrollView:(id)scrollView
                  withCellFrame:(CGRect)frame {
    if (sUnmuteFeedVideos == 0) {   // feature off: no extra work per tick
        %orig;
        return;
    }
    // Whether this cell has the sound BEFORE Apollo's midpoint check runs, so
    // the handler can tell when that check has just stopped it.
    BOOL heldSound = event != 2 && CellHasFeedSound(self);
    %orig;   // Apollo's midpoint autoplay decision runs here — check after it
    HandleFeedCellVisibilityEvent(self, event, scrollView, heldSound);
}

%end

%end

// =============================================================================
// MARK: - RichMediaNode Hooks
// =============================================================================

// Defined in the SearchResultsReclaim section below.
static BOOL PlayerWasDeliberatelyStopped(AVPlayer *player);

%hook RichMediaNode

// ---------------------------------------------------------------------------
// unpauseAllAVPlayersNotificationReceivedWithNotification: — native bug fix:
// shareable comments header videos are skipped by the native unpause handler
// (sub_10058249c). Resume them ourselves. Unconditional (not behind the
// unmute toggle) since it's a native bug fix.
// ---------------------------------------------------------------------------
- (void)unpauseAllAVPlayersNotificationReceivedWithNotification:(id)notification {
    // A folded comments media row (Post & Comments) stays paused, Apollo's own
    // resume included; Back or Split View off resumes it.
    if (ApolloDuoPostSplitSilencesHeader(self)) return;
    %orig;

    // Only fix for comments header videos
    if (!ApolloReadBoolIvar(self, "isShownInCommentsHeader", NO) && self != sCommentsRichMediaNode) return;

    id videoNode = GetIvarObject(self, "videoNode");
    if (!videoNode) return;

    // Only fix for shareable videos (non-shareable already handled by native code)
    if (!VideoNodeIsShareable(videoNode)) return;

    AVPlayer *player = GetPlayerFromVideoNode(videoNode);
    if (!player) return;

    ApolloLog(@"[VideoUnmute] unpauseAllAVPlayers: resuming shareable comments header video");
    [player play];
}

// ---------------------------------------------------------------------------
// didTapVideoNode: — a tap that opens this video fullscreen (sub_100589bd0).
// Apollo asks its delegate to present the viewer (UIKit runs the presentation
// after the current CA commit), then mutes VideoSharingManager.activeAudioPlayer
// if that is a different player, clears it and posts MutedOtherAudioPlayers,
// whose handler (sub_10057ab44) flips the mute icon of every RichMediaNode not
// playing the active player to "small-mute" without looking at its player. A
// video the tweak made audible is protected from that mute by our
// AVPlayer.setMuted: hook, so it went on playing with sound under the viewer
// while its icon said muted. Tapping a different video hands the sound over
// first (see "A different video goes fullscreen"), so Apollo's own mute goes
// through and its icon flip matches the player.
// ---------------------------------------------------------------------------
- (void)didTapVideoNode:(id)videoNode {
    AVPlayer *audible = sAutoUnmutedPlayer;
    if (audible && GetPlayerFromVideoNode(videoNode) != audible) {
        SilenceInlineVideoForFullscreen(nil, @"tapped");
    }
    %orig;
}

// ---------------------------------------------------------------------------
// muteUnmuteButtonTappedWithSender: — detect user manually tapping the mute
// button. Clears sAutoUnmutedPlayer BEFORE %orig so the mute dance that
// follows (triggered by the native handler) can proceed normally.
//
// This is the counterpart to the AVPlayer.setMuted: hook which BLOCKS mute
// on the auto-unmuted player. Without this, the user couldn't manually mute.
// ---------------------------------------------------------------------------
- (void)muteUnmuteButtonTappedWithSender:(id)sender {
    // The user set this video's sound themselves: a fullscreen viewer's
    // dismissal must not restore what it muted (see
    // RestoreInlineVideoSilencedForViewer).
    if (ObjectsMatch(self, sSilencedForViewerRichMediaNode)) {
        sSilencedForViewerRichMediaNode = nil;
        sSilencedForViewer = nil;
    }
    // Likewise for a header the PiP card was sitting on, or one a closed card
    // left the sound to: the user's tap wins over both re-applies.
    if (PiPPendingCommentsHeaderMatches(self)) {
        ApolloLog(@"[VideoUnmute] User tapped the mute button of the header the PiP card was holding - dropping its re-apply");
        ClearPiPPendingCommentsHeader();
    }
    if (HeaderUnmuteAfterPiPCloseMatches(self)) {
        ApolloLog(@"[VideoUnmute] User tapped the mute button of the header a closed PiP card left the sound to - dropping it");
        ClearHeaderUnmuteAfterPiPClose();
    }

    id videoNodeForResume = GetIvarObject(self, "videoNode");
    AVPlayer *playerForResume = GetPlayerFromVideoNode(videoNodeForResume);

    // Apollo's tap handler (sub_10058b800) flips the icon from the button's own
    // isMuted flag, then mutes or unmutes from the player's real state
    // (sub_100341894). An icon that disagrees with its player therefore stays
    // wrong after every tap: muted icon while it plays, speaker while it's
    // silent. Put the icon in step with the player first, so the flip shows
    // what the tap actually did.
    if (playerForResume) {
        id muteButtonNode = GetIvarObject(self, "muteUnmuteButtonNode");
        BOOL iconMuted = ApolloReadBoolIvar(muteButtonNode, "isMuted", [playerForResume isMuted]);
        if (muteButtonNode && iconMuted != [playerForResume isMuted]) {
            ApolloLog(@"[VideoUnmute] Mute button showed %@ but the video is %@ - matching the icon before the tap",
                      iconMuted ? @"muted" : @"unmuted", [playerForResume isMuted] ? @"muted" : @"unmuted");
            SyncMuteButtonIcon(self, [playerForResume isMuted]);
        }
    }

    // Clear auto-unmute protection if this cell's player matches the
    // protected player. No context check (isShownInCommentsHeader) — for
    // shareable videos the same AVPlayer is shared between feed and comments
    // cells, so the user must be able to mute from either context.
    if (playerForResume && playerForResume == sAutoUnmutedPlayer) {
        ApolloLog(@"[VideoUnmute] User tapped mute button — clearing auto-unmute protection");
        sAutoUnmutedPlayer = nil;
    }

    // Capture player state before the tap handler runs.
    // sub_10058cb30 (called from TouchHintVideoNode.didExitVisibleState) force-
    // mutes AND pauses unmuted videos when the feed VC leaves the view hierarchy
    // (e.g. navigating back to RedditListVC). When the user returns and taps the
    // mute button to unmute, the native handler (sub_100341894) unmutes the player
    // but does NOT call [player play], leaving the video frozen. Detect this state
    // so we can resume playback after %orig.
    // The tap toggles, so the pre-tap state names the direction unambiguously —
    // post-%orig state can't, because the mute dance only lands at T+100ms.
    BOOL wasMutedBeforeTap = playerForResume && [playerForResume isMuted];
    // The user unmutes a header a silent PiP hand-back left muted: their tap
    // ends that record (a mute tap keeps it; it says the same thing). Before
    // %orig, so the Playback raise inside Apollo's unmute is not re-muted.
    if (wasMutedBeforeTap && HeaderSilentHandBackMatches(self)) {
        ApolloLog(@"[VideoUnmute] User unmuted the header a silent PiP hand-back left muted - dropping that record");
        ClearHeaderSilentHandBack();
    }
    // Whether the PiP card held the sound, read BEFORE %orig: Apollo's native
    // unmute (VideoSharingManager.setActiveAudioPlayer) mutes the card's
    // player inside %orig, so a reading taken afterwards would say the card
    // never had it.
    BOOL pipHeldSound = ApolloPiP_CardHoldsSound();
    BOOL isFeedVideo = !ApolloReadBoolIvar(self, "isShownInCommentsHeader", NO);
    BOOL wasMutedAndPaused = playerForResume
        && [playerForResume isMuted]
        && [playerForResume rate] == 0.0f;
    // Mute-direction capture: the dance only mutes the player at T+100ms, so
    // post-%orig state can't tell the directions apart — record it here.
    BOOL wasUnmutedAndPlaying = playerForResume
        && ![playerForResume isMuted]
        && [playerForResume rate] > 0.0f;

    // A comments header the user mutes with its button loses its
    // deliberate-unmute record (sHeaderUserUnmutedPlayer) before %orig: the
    // direction comes from the pre-tap state, because Apollo's mute dance
    // applies the mute asynchronously (T+100ms) and a post-%orig read of
    // isMuted can still say "unmuted" for a mute tap. Dropping it first also
    // means nothing reads a stale record on a player whose mute is in flight.
    if (!isFeedVideo && playerForResume && !wasMutedBeforeTap
        && sHeaderUserUnmutedPlayer == playerForResume) {
        ApolloLog(@"[VideoUnmute] User muted the comments header video with its mute button - dropping its deliberate-unmute record (%p)",
                  playerForResume);
        sHeaderUserUnmutedPlayer = nil;
    }

    %orig;

    // "Unmute Videos in Feed" → Remember: this tap is the user telling us how
    // the rest of the feed should sound. Feed videos only — the comments header
    // and the fullscreen player answer to their own settings.
    if (isFeedVideo && playerForResume) {
        NoteFeedMuteButtonChoice(wasMutedBeforeTap);
        // Always mode keeps a video the user muted muted while it's on screen;
        // unmuting it again lifts that.
        NoteFeedVideoMutedByUser(playerForResume, !wasMutedBeforeTap);
        // The user's own choice now owns this player's mark: the PiP card's
        // release must not clear it (it only clears the marks the card set).
        [sPiPSilencedFeedPlayers removeObject:playerForResume];
        // Nor is the video's silence the card's doing any more: no badge.
        SetPiPSoundBadge(self, NO);
        if (wasMutedBeforeTap) {
            // They just unmuted this one: it becomes the single audible feed
            // video, so a previously auto-unmuted video must go quiet.
            MutePreviouslyAudibleFeedVideo(playerForResume);
            sFeedAudibleRichMediaNode = self;
            sFeedAudibleVideoNode = videoNodeForResume;
        } else if (ObjectsMatch(self, sFeedAudibleRichMediaNode)) {
            sFeedAudibleRichMediaNode = nil;
            sFeedAudibleVideoNode = nil;
        }
    }

    // A comments header the user unmutes with its button goes through Apollo's
    // native unmute, which this module never records as sAutoUnmutedPlayer:
    // keep the deliberate-unmute record here (PlayerIsDeliberatelyAudible).
    // Keyed on the pre-tap state (the tap toggles, so muted-before means an
    // unmute tap), not on isMuted after %orig, which the asynchronous mute
    // dance leaves unreliable; the mute tap's clear sits above %orig. The
    // record is dropped again when the header leaves its surface (the
    // comments cell going invisible, the CommentsVC disappearing).
    if (!isFeedVideo && playerForResume && wasMutedBeforeTap) {
        sHeaderUserUnmutedPlayer = playerForResume;
        ApolloLog(@"[VideoUnmute] User unmuted a comments header video with its mute button - recording %p as deliberately audible",
                  playerForResume);
    }

    // If the tap just unmuted a force-paused video, resume playback.
    if (wasMutedAndPaused && playerForResume && ![playerForResume isMuted]) {
        ApolloLog(@"[VideoUnmute] Mute button unmuted a force-paused video — resuming playback");
        [playerForResume play];
    }

    // If the tap unmuted this video, resolve an audible PiP card playing a
    // different video per "When Another Video Gets Sound" (native
    // activeAudioPlayer arbitration misses players that were unmuted by the
    // tweak rather than by Apollo), and give the inline native-PiP controller
    // a chance to arm (no scroll event fires for a mute-button tap).
    // Unmute taps only: a mute tap still reads unmuted here, because the mute
    // dance lands at T+100ms (phone pass F4: muting a feed video paused the
    // YouTube PiP and yielded the card's sound to a video going silent).
    if (playerForResume && wasMutedBeforeTap && ![playerForResume isMuted]) {
        ApolloPiP_YieldAudioToPlayer(playerForResume, ApolloPiPSoundRequestManualTap, pipHeldSound);
        ApolloPiP_NoteInlineVideoAudible(videoNodeForResume, playerForResume);
        // A YouTube video in system PiP pauses too: the user just chose this
        // video's sound.
        ApolloYTPiP_PauseForAppAudio(@"the user unmuted an inline video with its mute button");
    }

    // Mute direction on a search-results cell whose node is still shareable:
    // the dance pauses the shared player at T+0 but the native unpause
    // (sub_10058249c, T+100ms) only resumes non-shareable nodes — and the
    // search reclaim must leave the node shareable (see SearchResultsReclaim),
    // so muting freezes the video instead of continuing muted. Resume it once
    // the dance settles. Feed cells never reach this: the VC gate excludes
    // them, and their native reclaim clears the shareable flag anyway.
    if (wasUnmutedAndPlaying && NodeIsInSearchResultsController(self)) {
        if (VideoNodeIsShareable(videoNodeForResume)) {
            AVPlayer *player = playerForResume;
            id videoNode = videoNodeForResume;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                // Only the state the dance leaves behind: muted + paused with
                // a live item. Anything else means the user tapped again or
                // another path (native resume, PiP, teardown) took over.
                if ([player rate] != 0.0f || ![player isMuted] || ![player currentItem]) return;
                if (ApolloPiP_IsOwnedPlayer(player) || PlayerWasDeliberatelyStopped(player)) return;
                // Scrolled off within the window: the exit dance's pause must
                // stick — a stray playing player breaks Apollo's one-video
                // autoplay bookkeeping.
                UIView *nodeView = [videoNode respondsToSelector:@selector(view)]
                    ? ((UIView *(*)(id, SEL))objc_msgSend)(videoNode, @selector(view)) : nil;
                if (![nodeView window]) return;
                ApolloLog(@"[VideoUnmute] Search mute tap: dance paused still-shareable video — resuming muted");
                [player play];
            });
        }
    }
}

%end

// ---------------------------------------------------------------------------
// MediaPageViewController: manage auto-unmute around fullscreen transitions
// ---------------------------------------------------------------------------
// MediaPageViewController is used for ALL media types (images, videos, GIFs).
// Our hooks are guarded by GetPlayerFromMediaPageVC() to only fire for video
// content — opening/closing an image viewer must not disrupt the comments
// header video's audio protection.
//
// viewWillAppear: Marks the viewer presented (sPresentedMediaPageVC). The
//   protection itself is sorted out as the viewer takes its video: suspended
//   for the same video (animateTransition: below), muted until the viewer
//   closes for a different one ("A different video goes fullscreen"). Image
//   viewers leave sAutoUnmutedPlayer intact.
//
// viewDidDisappear: The native dismiss code (sub_10025ce28) unconditionally:
//   1. [player setMuted:YES] — force-mutes the shared player
//   2. Sets muteUnmuteButtonNode.isMuted = true + updates icon to "small-mute"
//   3. Triggers the "mute dance" (sub_10025d84c):
//      T+0ms:   isDancing=true, posts pauseAllAVPlayers
//      T+50ms:  AVAudioSession → Ambient, setActive:NO
//      T+100ms: [player setMuted:YES] again, posts unpauseAllAVPlayers
//
//   If the player was unmuted at dismiss time (user had sound on), we schedule
//   a re-unmute after the mute dance completes (200ms) to restore audio.
// ---------------------------------------------------------------------------
%hook MediaPageViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    // Fullscreen is (about to be) up: inline visibility paths must leave its
    // player alone from here until viewDidDisappear:. UIKit re-sends this when
    // an interactive dismissal is cancelled, which is why viewWillDisappear:
    // does not clear it.
    sPresentedMediaPageVC = self;
    // The tap that presented this viewer just muted the inline video that had
    // the sound (didTapVideoNode:): this viewer's dismissal gives it back.
    if (sSilencedForViewerRichMediaNode && !sSilencedForViewer) sSilencedForViewer = self;
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    // An Apollo fullscreen video opening with sound while YouTube plays in PiP
    // must pause YouTube, as a deliberate unmute does. The setMuted: hook only
    // catches a muted-to-unmuted transition, so a player that opens already
    // unmuted needs this check. An image page or a muted video leaves YouTube
    // alone.
    AVPlayer *player = PresentedFullscreenPlayer();
    if (player && ApolloYTPiP_HoldsBackAutomaticUnmute() && ![player isMuted] && [player rate] > 0.0f) {
        ApolloYTPiP_PauseForAppAudio(@"the fullscreen viewer opened with sound");
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    // Gone for good (a cancelled interactive dismissal never gets here): the
    // inline paths may act on this player again, starting with the feed
    // re-apply scheduled below.
    if (sPresentedMediaPageVC == self) sPresentedMediaPageVC = nil;

    // Give the inline video this viewer muted (a different video went
    // fullscreen) its sound back, ahead of the dismissal below and on every
    // path, including an album closed on an image page. Not when the fullscreen
    // PiP button is taking the video into PiP (PiP resolves that request inside
    // this same dismissal).
    RestoreInlineVideoSilencedForViewer(self, ApolloPiP_WillHandleFullscreenDismiss());

    // Only process re-unmute for video content. Image viewers have no player
    // and should not trigger any mute/unmute logic.
    AVPlayer *fullscreenPlayer = GetPlayerFromMediaPageVC(self);
    if (!fullscreenPlayer) {
        ApolloLog(@"[VideoUnmute] MediaPageVC disappearing — no video player (image viewer), skipping");
        %orig;
        return;
    }

    // The fullscreen PiP button owns this dismissal: it restores the user's
    // fullscreen mute state onto the card itself. Mode 2 ("Always") would
    // otherwise force-unmute a video the user muted before pressing PiP.
    if (ApolloPiP_WillHandleFullscreenDismiss()) {
        ApolloLog(@"[VideoUnmute] MediaPageVC disappearing — fullscreen PiP handoff owns mute state, skipping re-unmute");
        %orig;
        return;
    }

    // Normally we only process re-unmute when fullscreen is showing the SAME
    // player as the comments header. Compact-mode entry via the fullscreen
    // comments button is different: MediaPageVC.commentsButtonTapped pushes a
    // new CommentsVC using the SAME RDKLink object (sub_100270ab0 →
    // sub_100725044), but the comments header creates a fresh AVPlayer, so the
    // player identity check fails. Detect that same-link handoff explicitly.
    AVPlayer *headerPlayer = sCommentsVideoNode ? GetPlayerFromVideoNode(sCommentsVideoNode) : nil;
    BOOL sameLinkCommentsTransition = IsCommentsOwnerShowingSameLinkAsMediaPage(self);
    if (headerPlayer && fullscreenPlayer != headerPlayer && !sameLinkCommentsTransition) {
        ApolloLog(@"[VideoUnmute] MediaPageVC disappearing — different video than header, skipping re-unmute");
        %orig;
        ScheduleFeedUnmuteAfterFullscreen();   // a feed video can still be the one we made audible
        return;
    }

    if (sameLinkCommentsTransition && (!headerPlayer || fullscreenPlayer != headerPlayer)) {
        ApolloLog(@"[VideoUnmute] MediaPageVC disappearing — compact-mode same-link transition, allowing re-unmute with new player");
    }

    // BEFORE %orig: check if the player in the fullscreen viewer is unmuted.
    // Used by "Remember from Full Screen" mode (1) to decide whether to
    // re-unmute. "Always" mode (2) re-unmutes regardless.
    BOOL shouldReUnmute = NO;

    ApolloLog(@"[VideoUnmute] MediaPageVC disappearing — checking if re-unmute needed (mode=%ld)", (long)sUnmuteCommentsVideos);

    if (sUnmuteCommentsVideos >= 1 && sCommentsRichMediaNode && sCommentsVideoNode) {
        if (sUnmuteCommentsVideos == 2) {
            // Always mode: re-unmute regardless of fullscreen mute state
            shouldReUnmute = YES;
            ApolloLog(@"[VideoUnmute] MediaPageVC dismissing — Always mode, will re-unmute");
        } else {
            // Remember mode: check what the user did in fullscreen
            if (![fullscreenPlayer isMuted]) {
                shouldReUnmute = YES;
                ApolloLog(@"[VideoUnmute] MediaPageVC dismissing — player was unmuted, will re-unmute (Remember mode)");
            } else {
                ApolloLog(@"[VideoUnmute] MediaPageVC dismissing — player was muted (user choice), skipping re-unmute");
            }
        }
    } else {
        if (!sCommentsRichMediaNode) ApolloLog(@"[VideoUnmute] MediaPageVC disappearing — no saved richMediaNode, skipping re-unmute");
        if (!sCommentsVideoNode) ApolloLog(@"[VideoUnmute] MediaPageVC disappearing — no saved videoNode, skipping re-unmute");
    }

    %orig;  // Native: [player setMuted:YES] + mute dance (T+50ms, T+100ms)

    ScheduleFeedUnmuteAfterFullscreen();

    if (shouldReUnmute) {
        __weak id weakRichMediaNode = sCommentsRichMediaNode;
        __weak id weakVideoNode = sCommentsVideoNode;
        // Wait 200ms for the mute dance to finish (last step at T+100ms).
        // Then re-unmute the player and re-establish audio session protection.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            ReUnmuteAfterFullscreenWhenReady(weakRichMediaNode, weakVideoNode, 3);
        });
    }
}

%end

// ---------------------------------------------------------------------------
// MediaViewerAnimationController: suspend protection during fullscreen
// ---------------------------------------------------------------------------
// For shareable videos, the playerLayerContainerView on MediaViewerController
// is created in animateTransition: (by the transition animation controller),
// NOT during viewDidLoad/viewWillAppear/viewDidAppear. So we can't use VC
// lifecycle hooks to find the fullscreen player reliably.
//
// Instead, hook animateTransition: directly. After %orig, the player layer
// has been transferred from the comments header to the fullscreen container.
// We check if the comments header's player matches our protected player —
// if so, the fullscreen viewer is showing the same video, and we suspend
// protection so the user can freely mute/unmute in fullscreen. A different
// player means a different video: the protected one is muted until the viewer
// closes ("A different video goes fullscreen").
//
// This only fires for PRESENT transitions (the "to" VC is a MediaPageVC).
// Dismiss transitions have a different "to" VC and are handled by
// MediaPageViewController.viewDidDisappear.
// ---------------------------------------------------------------------------
%hook MediaViewerAnimationController

- (void)animateTransition:(id)transitionContext {
    %orig;

    if (!sAutoUnmutedPlayer) return;

    // Get the "to" VC to confirm this is a present (not dismiss) transition.
    SEL vcForKeySel = @selector(viewControllerForKey:);
    if (![transitionContext respondsToSelector:vcForKeySel]) return;

    id toVC = ((id (*)(id, SEL, id))objc_msgSend)(
        transitionContext, vcForKeySel, UITransitionContextToViewControllerKey);

    Class mediaPageVCClass = ApolloClassMediaPageViewController;
    if (!toVC || !mediaPageVCClass || ![toVC isMemberOfClass:mediaPageVCClass]) return;

    // After %orig, the transition has created a PlayerLayerContainerView for
    // shareable videos and added it to the view hierarchy with its playerLayer
    // ivar set. However, the MediaViewerController's playerLayerContainerView
    // ivar is only set in the animation COMPLETION block, so
    // GetPlayerFromMediaPageVC can't find it via the ivar yet.
    //
    // Walk the transition container's view hierarchy to find the
    // PlayerLayerContainerView by class, then check its playerLayer's player
    // against our protected player.
    Class playerLayerContainerClass = ApolloClassPlayerLayerContainerView;

    // First try GetPlayerFromMediaPageVC (works for non-shareable videos
    // where the player ivar is set directly). Fall back to hierarchy walk
    // for shareable videos.
    AVPlayer *fullscreenPlayer = GetPlayerFromMediaPageVC(toVC);

    if (!fullscreenPlayer && playerLayerContainerClass) {
        // Walk the transition container view to find the PlayerLayerContainerView
        // that animateTransition: just created and added to the hierarchy.
        UIView *containerView = ((id (*)(id, SEL))objc_msgSend)(transitionContext, @selector(containerView));
        UIView *found = FindSubviewOfClass(containerView, playerLayerContainerClass);
        if (found) {
            id playerLayer = GetIvarObject(found, "playerLayer");
            if ([playerLayer isKindOfClass:[AVPlayerLayer class]]) {
                fullscreenPlayer = [(AVPlayerLayer *)playerLayer player];
            }
        }
    }

    ApolloLog(@"[VideoUnmute] animateTransition: fullscreenPlayer=%p, sAutoUnmutedPlayer=%p",
              fullscreenPlayer, sAutoUnmutedPlayer);

    if (fullscreenPlayer && fullscreenPlayer == sAutoUnmutedPlayer) {
        ApolloLog(@"[VideoUnmute] animateTransition: same player — suspending protection for fullscreen");
        sAutoUnmutedPlayer = nil;
    } else if (!fullscreenPlayer) {
        // An image, or a video whose player the viewer builds once it has laid
        // itself out — the viewer's player callbacks catch that one
        // (MediaViewerController.observeValueForKeyPath:…).
        ApolloLog(@"[VideoUnmute] animateTransition: no player yet (image, or a video still loading) — keeping protection");
    } else {
        SilenceInlineVideoIfViewerShowsOtherVideo(toVC, fullscreenPlayer, @"viewer took another player");
    }
}

%end

// ---------------------------------------------------------------------------
// TouchHintVideoNode.didExitVisibleState: inline exits under the fullscreen
// viewer. This is Apollo's inline exit handler (sub_10058cb30): for an UNMUTED
// inline player it flips the cell's mute icon and runs the mute dance
// (sub_1003414cc — pause-all, Ambient + setActive:NO at T+50ms, setMuted:YES
// + unpause-all at T+100ms). Rotation under the viewer fires it for the cells
// the shorter viewport dropped. Apollo itself skips the dance for a shareable
// node whose layer the viewer has adopted, but any other unmuted inline
// player (non-shareable hosts keep their own AVPlayer) still downgrades the
// ONE audio session to Ambient — which silences the fullscreen video even
// though its player reads muted == NO. While a fullscreen video is up, keep
// inline exits away from the session: run the ASDK part (super), mute the
// exiting player quietly the way Apollo would have, and leave the dance to
// the viewer's own dismissal.
// ---------------------------------------------------------------------------
%group FullscreenExitGuard

// The class the hook below is installed on, captured at %init time so the
// super dispatch inside it never depends on the instance's runtime class.
static Class sTouchHintVideoNodeClass = nil;

%hook TouchHintVideoNode

- (void)didExitVisibleState {
    AVPlayer *fullscreenPlayer = PresentedFullscreenPlayer();
    if (!fullscreenPlayer) {
        %orig;
        return;
    }

    // Apollo's override is [super didExitVisibleState] + the exit handler;
    // keep the ASDK half so node bookkeeping is untouched. Dispatch from the
    // hooked class, not object_getClass(self): for a KVO / isa-swizzled
    // subclass "super" would otherwise resolve back to this very method.
    struct objc_super superInfo;
    superInfo.receiver = self;
    superInfo.super_class = class_getSuperclass(sTouchHintVideoNodeClass ?: object_getClass(self));
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&superInfo, @selector(didExitVisibleState));

    AVPlayer *player = GetPlayerFromVideoNode(self);
    // The viewer's own player (shared layer) is the video being watched; a
    // tweak-protected player is released by ReleaseFeedAudioIfOwnedBy / the
    // comments handler on this same event. Neither is ours to mute here.
    if (!player || player == fullscreenPlayer || player == sAutoUnmutedPlayer
        || [player isMuted] || ApolloPiP_IsOwnedPlayer(player)) {
        ApolloLog(@"[VideoUnmute] Inline video exited under the fullscreen viewer — skipping its mute dance");
        return;
    }

    ApolloLog(@"[VideoUnmute] Inline video exited under the fullscreen viewer — muting it without the session dance");
    [player setMuted:YES];
    SetVideoNodeMutedFlag(self, YES);
    // The node's ASVideoNodeDelegate is its RichMediaNode, which owns the
    // mute button whose icon the skipped handler would have flipped.
    Class richMediaNodeClass = ApolloClassRichMediaNode;
    id delegate = [self respondsToSelector:@selector(delegate)]
        ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(delegate)) : nil;
    if (richMediaNodeClass && [delegate isKindOfClass:richMediaNodeClass]) {
        SyncMuteButtonIcon(delegate, YES);
    }
}

%end

%end

// ---------------------------------------------------------------------------
// MediaViewerController.observeValueForKeyPath:ofObject:change:context: — the
// viewer's own player. A comment's video link, an album page or a
// non-shareable source plays in an AVPlayer the viewer builds once it has laid
// itself out, after animateTransition: has already looked (and found nothing),
// and Apollo starts observing it right away (the player's timeControlStatus,
// its item's status and tracks). That is the first point where the viewer's
// video is known; swiping an album onto a video page lands here too. Bails in
// line one unless a viewer is up while an inline video has the sound.
// ---------------------------------------------------------------------------
%group FullscreenPlayerWatch

%hook MediaViewerController

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary *)change
                       context:(void *)context {
    %orig;
    if (!sAutoUnmutedPlayer || !sPresentedMediaPageVC || ![NSThread isMainThread]) return;
    SilenceInlineVideoIfViewerShowsOtherVideo(sPresentedMediaPageVC, PresentedFullscreenPlayer(),
                                              @"the viewer's own player is ready");
}

%end

%end

// ---------------------------------------------------------------------------
// AVPlayer: block mute-dance re-muting after auto-unmute
// ---------------------------------------------------------------------------
// After our auto-unmute, the mute dance from MediaPageViewController's
// viewDidDisappear (or TouchHintVideoNode.didExitVisibleState) fires and calls
// [player setMuted:YES]. Without blocking this, the player gets re-muted
// ~50-100ms after we unmuted it.
//
// We BLOCK setMuted:YES on the auto-unmuted player entirely. User manual mute
// is handled by the muteUnmuteButtonTappedWithSender: hook on RichMediaNode,
// which clears sAutoUnmutedPlayer BEFORE the mute dance runs, allowing it
// through.
//
// Safety: sAutoUnmutedPlayer is __weak — auto-nils on player dealloc.
// ---------------------------------------------------------------------------
%hook AVPlayer

- (void)setMuted:(BOOL)muted {
    // Block mute-dance re-muting on our auto-unmuted player.
    // User manual mute clears sAutoUnmutedPlayer via the button tap hook first.
    if (muted && !sIsAutoUnmuting && self == sAutoUnmutedPlayer) {
        ApolloLog(@"[VideoUnmute] AVPlayer.setMuted:YES — BLOCKED (protecting auto-unmuted player)");
        return;
    }
    // Same for the inline-armed native-PiP player during the background
    // handoff window (the dance's T+100ms setMuted:YES would silence the
    // system PiP that just took the video).
    if (muted && !sIsAutoUnmuting && ApolloPiP_ShouldBlockMuteOfPlayer(self)) {
        ApolloLog(@"[VideoUnmute] AVPlayer.setMuted:YES — BLOCKED (PiP background handoff shield)");
        return;
    }
    // The fullscreen viewer's own speaker has no hook of ours: read it here.
    // Only while a viewer is up, so the common path stays one BOOL test.
    BOOL viewerUnmuting = !muted && sPresentedMediaPageVC != nil && [self isMuted]
        && PlayerIsPresentedFullscreen(self);
    %orig;
    // The user unmuted the fullscreen viewer's video: a YouTube PiP pauses, as
    // for every other deliberate unmute (phone pass F7). It used to pause only
    // because Apollo's non-mixable session interrupted WebKit's.
    if (viewerUnmuting && ![self isMuted]) {
        ApolloYTPiP_PauseForAppAudio(@"the user unmuted the fullscreen viewer's video");
    }
    // The mute took effect (not blocked): if this is the inline-armed system-PiP
    // player, drop the arm so a home-swipe can't hand off a now-muted video.
    if (muted && !sIsAutoUnmuting) {
        ApolloPiP_NoteInlinePlayerMuted(self);
    }
}

%end

// ---------------------------------------------------------------------------
// AVAudioSession: block Apollo's reversion to Ambient
// ---------------------------------------------------------------------------
// Apollo's video setup code resets the audio session to Ambient after player
// creation, which silences audio even when player.muted == NO. We block this
// while our auto-unmuted player is active.
//
// Safety: sAutoUnmutedPlayer is __weak — auto-nils when the player deallocates,
// making these hooks transparent pass-throughs automatically.
// ---------------------------------------------------------------------------
// A PiP video playing audibly needs the same session protection as an
// auto-unmuted one: other videos' mute dances (T+50ms) downgrade the session
// to Ambient + inactive GLOBALLY, which would silence PiP audio. The same goes
static BOOL ShouldProtectAudioSession(void) {
    return sAutoUnmutedPlayer != nil || ApolloPiP_ShouldBlockAudioSessionDowngrade();
}

%hook AVAudioSession

- (BOOL)setCategory:(AVAudioSessionCategory)category
                mode:(AVAudioSessionMode)mode
             options:(AVAudioSessionCategoryOptions)options
               error:(NSError **)error {
    if (ShouldProtectAudioSession() && [category isEqualToString:AVAudioSessionCategoryAmbient]) {
        ApolloLog(@"[VideoUnmute] Blocking setCategory:Ambient (mode:options: variant)");
        return YES;
    }
    // A header a silent PiP hand-back left muted must not sound when the
    // session is raised (see MuteSilentHandBackHeaderBeforePlaybackRaise).
    if ([category isEqualToString:AVAudioSessionCategoryPlayback]) MuteSilentHandBackHeaderBeforePlaybackRaise();
    return %orig;
}

- (BOOL)setCategory:(AVAudioSessionCategory)category error:(NSError **)error {
    if (ShouldProtectAudioSession() && [category isEqualToString:AVAudioSessionCategoryAmbient]) {
        ApolloLog(@"[VideoUnmute] Blocking setCategory:Ambient (short variant)");
        return YES;
    }
    if ([category isEqualToString:AVAudioSessionCategoryPlayback]) MuteSilentHandBackHeaderBeforePlaybackRaise();
    return %orig;
}

- (BOOL)setActive:(BOOL)active
      withOptions:(AVAudioSessionSetActiveOptions)options
            error:(NSError **)error {
    if (!active && ShouldProtectAudioSession()) {
        ApolloLog(@"[VideoUnmute] Blocking setActive:NO while protected player active");
        return YES;
    }
    return %orig;
}

%end

// ---------------------------------------------------------------------------
// _TtC6Apollo22CommentsViewController: manage auto-unmute through transitions
// ---------------------------------------------------------------------------
// Key insight: when swiping back from comments to feed, the mute dance
// (sub_1003414cc, triggered by TouchHintVideoNode.didExitVisibleState →
// sub_10058cb30) fires DURING the transition and asynchronously:
//   T+0ms:   isDancing=true, pauseAllAVPlayers
//   T+50ms:  setCategory:Ambient, setActive:NO
//   T+100ms: [player setMuted:YES], unpauseAllAVPlayers
//
// If sAutoUnmutedPlayer is cleared before the mute dance completes, our
// AVPlayer.setMuted: and AVAudioSession hooks can't block it, and the
// player gets re-muted. This matches the user-observed bug: audio mutes
// on swipe-back but persists when using native unmute (which registers
// with VideoSharingManager.activeAudioPlayer instead).
//
// Fix: during back navigation, keep sAutoUnmutedPlayer alive so the hooks
// block the mute dance. The player protection persists into the feed,
// matching native unmute behavior.
// ---------------------------------------------------------------------------
%hook _TtC6Apollo22CommentsViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig;

    BOOL isSameVC = (sCommentsVCOwner == self);

    if (sIsNavigatingBack && isSameVC) {
        // Same CommentsVC reappearing while sIsNavigatingBack is set means
        // an interactive back gesture was cancelled — we're still in comments.
        // Reset so a subsequent scroll-out-of-view (event=2) can clear
        // sAutoUnmutedPlayer normally instead of keeping stale protection.
        ApolloLog(@"[VideoUnmute] CommentsVC viewWillAppear — back gesture cancelled, resetting navigation flag");
        sIsNavigatingBack = NO;
    }
    // Note: when a DIFFERENT CommentsVC appears (isSameVC=NO), do NOT reset
    // sIsNavigatingBack. The popping CommentsVC's mute dance may still be
    // in-flight, and sIsNavigatingBack must survive until its viewDidDisappear
    // to protect sAutoUnmutedPlayer from the event=2 handler.

    if (!isSameVC) {
        // Different CommentsVC is appearing (forward push or back to a
        // previous CommentsVC). Clear stale refs from the old CommentsVC —
        // they belong to an invisible video and would cause ghost audio if
        // MediaPageVC dismiss tried to re-unmute them.
        ApolloLog(@"[VideoUnmute] CommentsVC viewWillAppear — new CommentsVC, clearing stale refs from previous");
        sCommentsRichMediaNode = nil;
        sCommentsVideoNode = nil;
        // A PiP hand-back the old post's header was still waiting for (closed
        // card, or a release that found it off screen) dies with the post.
        if (HeaderUnmuteAfterPiPClosePending() || PiPPendingCommentsHeaderPending()) {
            ApolloLog(@"[VideoUnmute] CommentsVC viewWillAppear — dropping the previous post's pending PiP header hand-back");
        }
        ClearHeaderUnmuteAfterPiPClose();
        ClearPiPPendingCommentsHeader();
        if (HeaderSilentHandBackPending()) {
            ApolloLog(@"[VideoUnmute] CommentsVC viewWillAppear — dropping the previous post's silent PiP hand-back");
        }
        ClearHeaderSilentHandBack();
    }
    // When isSameVC=YES (returning from MediaPageVC or gesture cancel),
    // refs are preserved so MediaPageVC.viewDidDisappear's dispatch_after
    // can still use them for re-unmute.

    sCommentsVCOwner = self;
}

- (void)viewWillDisappear:(BOOL)animated {
    BOOL isPopping = [(UIViewController *)self isMovingFromParentViewController];
    ApolloLog(@"[VideoUnmute] CommentsVC viewWillDisappear (isPopping=%d)", isPopping);
    %orig;

    if (isPopping) {
        // Back navigation (swipe or back button tap). Keep sAutoUnmutedPlayer
        // set so our hooks block the mute dance through the transition.
        sIsNavigatingBack = YES;
        // Save nav controller now — by viewDidDisappear, self.navigationController is nil.
        sSavedNavControllerForPop = [(UIViewController *)self navigationController];
        ApolloLog(@"[VideoUnmute] CommentsVC popping — keeping auto-unmute protection for back transition");
    }
    // Note: sAutoUnmutedPlayer is NOT cleared here anymore.
    // - Back navigation: protection persists so audio survives the mute dance.
    // - MediaPageVC push: MediaPageVC.viewWillAppear clears it separately.
    // - Scroll out of view: cellNodeVisibilityEvent event=2 clears it.
}

- (void)viewDidDisappear:(BOOL)animated {
    BOOL wasNavigatingBack = sIsNavigatingBack;
    UINavigationController *navForPop = sSavedNavControllerForPop;
    ApolloLog(@"[VideoUnmute] CommentsVC viewDidDisappear (isOwner=%d, wasBack=%d)", self == sCommentsVCOwner, wasNavigatingBack);
    %orig;
    sIsNavigatingBack = NO;
    sSavedNavControllerForPop = nil;
    // Only clear saved refs if THIS CommentsVC owns them. When navigating
    // CommentsVC #1 → CommentsVC #2 (via link), CommentsVC #2's
    // cellNodeVisibilityEvent saves refs and viewWillAppear claims ownership
    // BEFORE CommentsVC #1's viewDidDisappear fires. Without this guard,
    // CommentsVC #1 would wipe CommentsVC #2's refs, breaking re-unmute
    // after fullscreen.
    if (self == sCommentsVCOwner) {
        sCommentsRichMediaNode = nil;
        sCommentsVideoNode = nil;
        sCommentsVCOwner = nil;
        // Leaving the post takes its header's button-unmute record with it.
        if (sHeaderUserUnmutedPlayer) {
            ApolloLog(@"[VideoUnmute] CommentsVC viewDidDisappear — dropping the header's deliberate-unmute record (%p)",
                      sHeaderUserUnmutedPlayer);
            sHeaderUserUnmutedPlayer = nil;
        }
        // Leaving the post: a PiP hand-back its header was still waiting for
        // (closed card, or a release that found it off screen) must not fire
        // if this screen is ever shown again with the same header.
        if (HeaderUnmuteAfterPiPClosePending() || PiPPendingCommentsHeaderPending()) {
            ApolloLog(@"[VideoUnmute] CommentsVC viewDidDisappear — dropping the pending PiP header hand-back");
        }
        ClearHeaderUnmuteAfterPiPClose();
        ClearPiPPendingCommentsHeader();
        if (HeaderSilentHandBackPending()) {
            ApolloLog(@"[VideoUnmute] CommentsVC viewDidDisappear — dropping the silent PiP hand-back");
        }
        ClearHeaderSilentHandBack();

        if (wasNavigatingBack && sAutoUnmutedPlayer) {
            // Back navigation: keep sAutoUnmutedPlayer alive briefly so
            // our hooks block the post-pop setCategory:Ambient (from
            // player setup after the playerLayer reclaim) and any mute
            // dance steps that might still be in-flight.
            //
            // Expire after 200ms — the mute dance window is T+0..T+100ms,
            // so 200ms covers the worst case with margin.
            //
            // After expiry, check if a visible feed cell has our player on
            // its playerLayer. If yes (non-compact: feed has inline video),
            // audio continues. If no (compact: no inline video on feed),
            // mute + pause to prevent invisible background audio.
            ApolloLog(@"[VideoUnmute] CommentsVC popped — keeping auto-unmute protection, will expire after mute dance window");

            __weak AVPlayer *weakPlayer = sAutoUnmutedPlayer;
            __weak UINavigationController *weakNav = navForPop;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                // Only clear if the protected player hasn't changed
                // (e.g. a new CommentsVC might have set a new player)
                if (sAutoUnmutedPlayer && sAutoUnmutedPlayer == weakPlayer) {
                    sAutoUnmutedPlayer = nil;

                    // Walk visible feed cells to check if the player is
                    // displayed on an inline video cell.
                    UINavigationController *nav = weakNav;
                    UIViewController *feedVC = [nav topViewController];
                    AVPlayer *p = weakPlayer;
                    BOOL visibleOnFeed = p ? IsPlayerOnVisibleFeedCell(feedVC, p) : NO;

                    ApolloLog(@"[VideoUnmute] Mute dance window expired — clearing protection (visibleOnFeed=%d)", visibleOnFeed);

                    if (p && ApolloPiP_IsOwnedPlayer(p)) {
                        // The player lives on in the floating PiP card — it is
                        // intentionally audible/visible off-feed. Don't kill it.
                        ApolloLog(@"[VideoUnmute] Player is PiP-owned — skipping post-pop mute/pause");
                    } else if (!visibleOnFeed && p) {
                        // Player is not on any visible feed cell (compact mode
                        // or no matching cell). Mute + pause + reset audio
                        // session to prevent invisible background audio.
                        ApolloLog(@"[VideoUnmute] Player not on feed — muting to prevent background audio");
                        [p setMuted:YES];
                        [p pause];
                        AVAudioSession *session = [AVAudioSession sharedInstance];
                        [session setCategory:AVAudioSessionCategoryAmbient error:nil];
                        [session setActive:NO
                               withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                     error:nil];
                    }

                    if (feedVC) {
                        ApolloLog(@"[VideoUnmute] Syncing visible feed mute buttons after comments pop");
                        SyncVisibleFeedMuteButtons(feedVC);
                    }
                }
            });
        } else if (wasNavigatingBack) {
            __weak UINavigationController *weakNav = navForPop;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                UIViewController *feedVC = [weakNav topViewController];
                if (!feedVC) return;

                ApolloLog(@"[VideoUnmute] CommentsVC popped without protected player — syncing visible feed mute buttons");
                SyncVisibleFeedMuteButtons(feedVC);
            });
        } else if (sAutoUnmutedPlayer) {
            // Non-back transition (e.g. pushing MediaPageVC or another VC).
            // Drop protection so the native mute dance can proceed.
            ApolloLog(@"[VideoUnmute] CommentsVC disappeared (not back nav) — clearing auto-unmute protection");
            sAutoUnmutedPlayer = nil;
        }
    }
}

%end

// =============================================================================
// MARK: - Exported: Fix Disconnected PlayerLayer
// =============================================================================
//
// Called from ApolloVideoSwipeFix after the committed pop's reclaim.
// After fullscreen MediaPageVC transitions, the reclaim (sub_100561a40) puts
// the shared AVPlayerLayer into playerLayerSuperlayer — a container CALayer
// saved by PostCellActionTaker that can become DISCONNECTED from the window's
// layer tree. The reclaim's async block (sub_100562a80) also doesn't run
// because the sharing state was already cleared. This leaves the playerLayer
// invisible and the shareable flag stale.
//
// This function walks visible cells, finds the disconnected playerLayer, and
// replicates what the async block would have done:
//   1. Re-parent playerLayer into the videoNode's live layer tree
//   2. Set allowPlayerLayerToBeShareable:NO (enables native unpause handler)
//   3. Sync the mute button icon to the player's actual state
//
// See docs/frozen-video-root-cause.md for the full analysis.
// =============================================================================

void ApolloVideoUnmute_FixDisconnectedPlayerLayer(id postsViewController) {
    UITableView *tableView = GetTableViewFromViewController((UIViewController *)postsViewController);
    if (!tableView) {
        ApolloLog(@"[VideoUnmute] FixDisconnectedPlayerLayer: no tableView found");
        return;
    }

    __block BOOL foundDisconnected = NO;

    EnumerateVisibleRichMediaNodes(tableView, ^(id richMediaNode) {
        id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
        if (!videoNode) return;

        AVPlayerLayer *pLayer = GetPlayerLayerFromVideoNode(videoNode);
        CALayer *vnLayer = ((CALayer *(*)(id, SEL))objc_msgSend)(videoNode, @selector(layer));
        if (!pLayer || !vnLayer) return;

        AVPlayer *player = [pLayer player];
        if (!player || [player rate] == 0.0f) return;

        if (!LayerIsInLayerTreeOf(pLayer, vnLayer)) {
            ApolloLog(@"[VideoUnmute] FixDisconnectedPlayerLayer: re-parenting playerLayer %p to videoNode %p",
                      pLayer, videoNode);
            [pLayer removeFromSuperlayer];
            [vnLayer addSublayer:pLayer];

            SEL setShareableSelector = @selector(setAllowPlayerLayerToBeShareable:);
            if ([videoNode respondsToSelector:setShareableSelector]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(videoNode, setShareableSelector, NO);
            }

            foundDisconnected = YES;
        }

        SyncMuteButtonIcon(richMediaNode, [player isMuted]);
    });

    if (!foundDisconnected) {
        ApolloLog(@"[VideoUnmute] FixDisconnectedPlayerLayer: no disconnected playerLayer found");
    }
}

// =============================================================================
// MARK: - Exported helpers for ApolloPictureInPicture.xm
// =============================================================================

AVPlayer *ApolloVideoUnmute_GetPlayerFromVideoNode(id videoNode) {
    return GetPlayerFromVideoNode(videoNode);
}

void ApolloVideoUnmute_SyncMuteButtonIcon(id richMediaNode, BOOL isMuted) {
    SyncMuteButtonIcon(richMediaNode, isMuted);
}

// Drops auto-unmute protection for a specific player so a deliberate mute
// (e.g. the PiP card's mute button / close) can pass the AVPlayer.setMuted:
// block above.
void ApolloVideoUnmute_ClearProtectionIfPlayer(AVPlayer *player) {
    if (player && sAutoUnmutedPlayer == player) {
        ApolloLog(@"[VideoUnmute] Clearing auto-unmute protection at PiP's request");
        sAutoUnmutedPlayer = nil;
    }
}

// YES when someone deliberately turned this player's sound on, by this
// module's records alone (see PlayerIsDeliberatelyAudible): the auto-unmuted
// player, the feed's audible video, a header the user unmuted, or the
// fullscreen viewer's player. ApolloPictureInPicture.xm's YouTube mute pass for
// the card uses it to leave a player with its own record alone.
BOOL ApolloVideoUnmute_IsDeliberatelyAudiblePlayer(AVPlayer *player) {
    return PlayerIsDeliberatelyAudible(player);
}

// A player that is making sound right now: has an item, unmuted, playing.
static BOOL PlayerIsLiveAudible(AVPlayer *player) {
    return player && player.currentItem && ![player isMuted] && [player rate] != 0.0f;
}

// YES while this module still needs the Playback session: a player with a
// deliberate-unmute record (the same records PlayerIsDeliberatelyAudible
// reads: the auto-unmuted player, the feed video the user unmuted, the
// comments header the user unmuted with its button, the fullscreen viewer's
// player) is live and audible. A manual feed or header unmute is the sound's
// holder as much as an auto-unmute: handing the session back to Ambient under
// it silences it on the ring/silent switch. A record alone is not enough — a
// video that ran to its end, or sits paused, protects nothing, and treating it
// as a protector would leave Playback stuck and the user's interrupted audio
// without its resume cue. Read by the PiP card's close and keep-playing
// hand-back and by YouTube PiP's session yield before any of them hands the
// session back to Ambient.
BOOL ApolloVideoUnmute_ProtectsAudioSession(void) {
    for (NSUInteger record = 0; record < DeliberateAudioRecordCount; record++) {
        AVPlayer *player = DeliberateAudioRecordPlayer((DeliberateAudioRecord)record);
        if (PlayerIsLiveAudible(player)) {
            ApolloLog(@"[VideoUnmute] Audio session protected by the %@ player %p (live and audible)",
                      DeliberateAudioRecordName((DeliberateAudioRecord)record), player);
            return YES;
        }
    }
    return NO;
}

// A YouTube video is playing in system PiP (entry or resume; also from the
// session yield's retries): mute the tracked inline player that reads
// muted == NO without a deliberate-unmute record (see
// MuteSilentPlayerForYouTubePiP). The tracked comments header only — not a
// -visibleCells walk: feed autoplay players are muted == YES by default (this
// module unmutes them explicitly, and the feed's audible video is deliberately
// audible by definition), so the header's fresh muted == NO player is the real
// case, and any other player that attaches while YouTube plays is muted by its
// own visibility event. Apollo's fullscreen viewer's player is deliberately
// audible (its own controls set its sound) and is left alone, including when a
// tracked inline node shares it.
void ApolloVideoUnmute_MuteSilentPlayersForYouTubePiP(void) {
    NSUInteger muted = 0;
    if (sCommentsRichMediaNode && sCommentsVideoNode
        && MuteSilentPlayerForYouTubePiP(sCommentsRichMediaNode, sCommentsVideoNode, @"comments header")) {
        muted++;
    }
    ApolloLog(@"[VideoUnmute] YouTube PiP is playing - muted %lu tracked inline player(s) that had no deliberate-unmute record (auto-unmuted player=%p, header user-unmuted=%p)",
              (unsigned long)muted, sAutoUnmutedPlayer, sHeaderUserUnmutedPlayer);
}

// YES while a CommentsVC is being popped back to its feed (set in
// viewWillDisappear when isMovingFromParentViewController, cleared in
// viewDidDisappear). The comments cell fires its Invisible event during the
// pop; PiP consults this so it does not disarm the inline system-PiP
// controller mid-reclaim — the same player keeps playing on the feed.
BOOL ApolloVideoUnmute_IsNavigatingBack(void) {
    return sIsNavigatingBack;
}

// Apollo's media viewer (images, GIFs, videos) is over the app.
BOOL ApolloVideoUnmute_MediaViewerIsOpen(void) {
    return sPresentedMediaPageVC != nil;
}

// YES while Apollo's fullscreen media viewer is presented AND showing exactly
// this player. With feed autoplay on, the viewer shares the inline AVPlayer, and
// Apollo's OWN fullscreen AVPictureInPictureController is the one that starts
// system PiP for it on a home swipe. The PiP module uses this to leave such a
// player alone (no second inline controller, no failsafe pause) so it doesn't
// fight the viewer's PiP.
BOOL ApolloVideoUnmute_IsPlayerPresentedFullscreen(AVPlayer *player) {
    if (!player || !sPresentedMediaPageVC) return NO;
    return GetPlayerFromMediaPageVC(sPresentedMediaPageVC) == player;
}

// Mutes a video in a post, its node's flag and its speaker icon. Protection goes
// first: our setMuted: hook would veto the mute.
static void MuteInlinePlayer(AVPlayer *player, id richMediaNode) {
    if (sAutoUnmutedPlayer == player) sAutoUnmutedPlayer = nil;
    [player setMuted:YES];
    if (!richMediaNode) return;
    SetVideoNodeMutedFlag(GetVideoNodeFromRichMediaNode(richMediaNode), YES);
    SyncMuteButtonIcon(richMediaNode, YES);
}

// Back in the app with another app playing audio: the video goes on silently
// instead of stopping it. Not the user's choice, so nothing is remembered.
void ApolloVideoUnmute_MuteForOtherAppAudio(AVPlayer *player) {
    if (!player || [player isMuted]) return;
    MuteInlinePlayer(player, InlineRichMediaNodeForAudiblePlayer(player));
}

// The PiP card started holding the sound (audible and playing; a GIF card
// never does). Silence the feed's audible video so the card is the only sound.
// Mode-independent: whatever "When Another Video Gets Sound" says, the card
// taking the sound always silences the feed once; the setting only decides
// what later requests do. Never writes the Remember memory: the card muted
// this video, not the user.
//
// The holder is read from sFeedAudibleRichMediaNode/VideoNode rather than
// sAutoUnmutedPlayer: a video the user unmuted with its button is the holder
// too, but carries no auto-unmute protection.
// The other half of the claim: a video the tweak auto-unmuted that is NOT the
// feed holder — the comments header's auto-unmute, say (a muted card over
// post Y, Y's header auto-unmuted, then the user taps the card's speaker).
// Only one video may ever be audible, so it goes quiet too. Protection is
// dropped first (our AVPlayer.setMuted: hook would veto the mute). It is not
// the user's choice: no Remember memory, no user-muted mark. Never enumerates
// visible cells (the claim can run inside a takeover from a visibility tick).
//
// `who` names the claimant for the log ("Card" or "YouTube PiP"); the silencing
// is identical for both.
static void SilencePlayerForPiPClaim(AVPlayer *player, NSString *what, NSString *who) {
    if (!player || ApolloPiP_IsOwnedPlayer(player) || [player isMuted]) return;
    id richMediaNode = InlineRichMediaNodeForAudiblePlayer(player);
    BOOL wasTweakAudible = (sAutoUnmutedPlayer == player);
    // A comments header that had its sound from the comments rules (the
    // tweak's protected player: Always on entry, or Remember's re-unmute after
    // fullscreen), or any audible header under Always: the card's release gives
    // it back (ReapplyCommentsHeaderAfterPiPRelease). A header the user
    // unmuted by hand under Default/Remember is not re-applied — no rule says
    // it plays audibly.
    if (richMediaNode && ObjectsMatch(richMediaNode, sCommentsRichMediaNode)
        && (wasTweakAudible || sUnmuteCommentsVideos == 2)) {
        SetPiPPendingCommentsHeader(richMediaNode, nil);  // its applied mark is already set
        ApolloLog(@"[PiP] Comments header %p recorded for re-apply when the card releases the sound", player);
    }
    MuteInlinePlayer(player, richMediaNode);
    ApolloLog(@"[PiP] %@ took the sound - silenced the %@ %p (%@)", who, what, player,
              richMediaNode == nil ? @"no tracked node"
              : ObjectsMatch(richMediaNode, sCommentsRichMediaNode) ? @"comments header" : @"feed video");
}

static void SilenceAutoUnmutedPlayerForPiPClaim(void) {
    SilencePlayerForPiPClaim(sAutoUnmutedPlayer, @"auto-unmuted video", @"Card");
}

// A speaker tap on a feed-origin PiP card (ApolloPiPController -muteTapped):
// the user's choice, so it counts toward Remember like a feed mute-button tap.
// Gated on Remember mode inside NoteFeedMuteButtonChoice. Only user taps may
// call this; the card's automatic "Unmute When Opened" never does.
void ApolloVideoUnmute_NoteFeedMuteButtonChoice(BOOL nowAudible) {
    NoteFeedMuteButtonChoice(nowAudible);
}

// The user unmuted the PiP card with its speaker button (never the automatic
// Unmute When Opened): like unmuting it with its feed button, that lifts the
// Always-mode "muted by the user" mark, so the hand-back keeps it audible.
void ApolloVideoUnmute_NoteCardUnmutedByUser(AVPlayer *player) {
    if (!FeedVideoMutedByUser(player)) return;
    ApolloLog(@"[VideoUnmute] User unmuted the PiP card - lifting the feed's user-muted mark on %p", player);
    NoteFeedVideoMutedByUser(player, NO);
}

// The card took the sound back (play on a card paused for another video, or
// unmuting a card muted for one) from the video it had yielded to: a
// fullscreen viewer's player or a comments header the user unmuted. Neither
// is necessarily the feed holder or the auto-unmuted player, so the claim
// alone may leave it audible. The feed holder itself is left to
// ApolloVideoUnmute_PiPClaimedSound, which also marks it for restore on
// release. Not the user's choice: no Remember memory, no user-muted mark.
// Never enumerates visible cells.
static void SilenceFeedHolderForPiPClaim(void);

// Called by the card BEFORE it unmutes itself (-unmuteCardClaimingSession),
// so the yielded-to video and the card are never audible together. The feed
// holder is silenced here too, the same way the claim would (marked for the
// release to restore), because the claim only arrives a main-queue turn later.
void ApolloVideoUnmute_SilenceYieldedPlayerForPiPClaim(AVPlayer *player) {
    if (!player) return;
    id feedVideoNode = sFeedAudibleVideoNode;
    if (feedVideoNode && GetPlayerFromVideoNode(feedVideoNode) == player) {
        ApolloLog(@"[PiP] Yielded-to video %p is the feed holder - silencing it as the claim would, before the card unmutes", player);
        SilenceFeedHolderForPiPClaim();
        return;
    }
    SilencePlayerForPiPClaim(player, @"video it had yielded to", @"Card");
}

void ApolloVideoUnmute_PiPClaimedSound(void) {
    sPiPHoldBackSession++;
    SilenceFeedHolderForPiPClaim();
    // After the feed holder, which already dropped protection if it was the
    // protected player, so only a different protected video is left here.
    SilenceAutoUnmutedPlayerForPiPClaim();
}

// A YouTube video started or resumed playing in system PiP while no card holds
// the sound. Beyond the card-claim silencing (feed holder + auto-unmuted
// player, same hold-back bookkeeping), also silence the two deliberately
// audible players the card claim does not reach: a comments header the user
// unmuted by hand (sHeaderUserUnmutedPlayer) and the fullscreen viewer's player.
// The caller makes the session mixable again afterwards, so without this such
// a player and YouTube would be audible together.
//
// The fullscreen player is muted only: the tweak has no way to sync the
// viewer's own mute button (it is Apollo's UI; the only icon sync here is the
// inline RichMediaNode's, which SilencePlayerForPiPClaim does when the player
// is also an inline node's), and none is invented here. Neither player is
// re-unmuted when YouTube stops holding: ApolloVideoUnmute_PiPReleasedSound
// only re-applies the feed and the comments rules' pending header record, so
// the sound returns on a speaker tap ("stay muted until a speaker tap").
void ApolloVideoUnmute_YouTubePiPTookSound(void) {
    ApolloVideoUnmute_PiPClaimedSound();
    SilencePlayerForPiPClaim(sHeaderUserUnmutedPlayer, @"hand-unmuted comments header", @"YouTube PiP");
    SilencePlayerForPiPClaim(PresentedFullscreenPlayer(), @"fullscreen viewer's video", @"YouTube PiP");
}

// The feed holder goes quiet for the card's claim: muted, marked so Always
// mode does not hand it straight back, and its table recorded for the release
// to re-apply. Never enumerates visible cells.
static void SilenceFeedHolderForPiPClaim(void) {
    id node = sFeedAudibleRichMediaNode;
    id videoNode = sFeedAudibleVideoNode;
    AVPlayer *player = videoNode ? GetPlayerFromVideoNode(videoNode) : nil;
    if (!node || !player) {
        ApolloLog(@"[VideoUnmute] PiP card took the sound - no feed video had it");
        return;
    }
    if (ApolloPiP_IsOwnedPlayer(player)) {
        // The card is the feed holder's own video (long-press of the audible
        // one): it keeps playing, with its sound, in the card.
        ApolloLog(@"[VideoUnmute] PiP card took the sound - it is the feed video that had it, nothing to silence");
        return;
    }
    UITableView *table = TableViewContainingNode(node);
    if (table) sPiPHeldFeedTableView = table;
    if ([player isMuted]) {
        ApolloLog(@"[VideoUnmute] PiP card took the sound - the feed video that had it is already muted");
    } else {
        if (sAutoUnmutedPlayer == player) sAutoUnmutedPlayer = nil;  // our setMuted: hook would veto this
        [player setMuted:YES];
        SetVideoNodeMutedFlag(videoNode, YES);
        SyncMuteButtonIcon(node, YES);
        // Always mode would otherwise hand it straight back on its next tick
        // while it stays on screen. Cleared again on release.
        NoteFeedVideoMutedByUser(player, YES);
        if (!sPiPSilencedFeedPlayers) sPiPSilencedFeedPlayers = [NSHashTable weakObjectsHashTable];
        [sPiPSilencedFeedPlayers addObject:player];
        ApolloLog(@"[VideoUnmute] PiP card took the sound - feed silenced (muted %p)", player);
        // Under PiP Keeps Sound the card now holds this video silent: badge it
        // straight away rather than on its next tick (a still feed sends none).
        // One node, no visible-cell walk, so safe even inside a tick.
        if (AutomaticUnmuteHeldBack()) SetPiPSoundBadge(node, YES);
    }
    sFeedAudibleRichMediaNode = nil;
    sFeedAudibleVideoNode = nil;
}

// The card released the sound: give a comments header it was sitting on
// (sPiPPendingCommentsHeaderNode: silenced by the claim, or its auto-unmute
// held back) its sound back, through the comments rules. Next main-queue turn,
// never inside a visibility tick or the card's teardown. Only when:
//   - it is still the tracked comments header (sCommentsRichMediaNode; the
//     header's invisible event and leaving the post clear that),
//   - the user has not muted it with its own button since (the button hook
//     clears the record),
//   - "Unmute Videos in Comments" is not Default (the record only exists when
//     a rule gave it the sound; Default gives none),
//   - no fullscreen viewer is up (its dismissal re-applies) and no card holds
//     the sound again (the record stays for that card's release).
// A header that is off screen keeps the record: its next visible event with a
// player applies it (ConsumePiPPendingCommentsHeader). The record is cleared
// only once an unmute lands, the rules say no, or the post is left.
static void ReapplyCommentsHeaderAfterPiPRelease(void) {
    if (!PiPPendingCommentsHeaderPending()) return;
    id pendingNode = sPiPPendingCommentsHeaderNode;
    id pendingOwner = sPiPPendingCommentsHeaderOwner;
    // The recorded node is gone or off screen while a rebuilt header of the
    // same post is the tracked one (not yet rebound by a visible event with a
    // player): the tracked header stands in. Otherwise the post-keyed record
    // stays for the rebuilt header's next visible event.
    id tracked = sCommentsRichMediaNode;
    if ((!pendingNode || !NodeViewIsInWindow(pendingNode)) && tracked
        && !ObjectsMatch(tracked, pendingNode) && PiPPendingCommentsHeaderMatches(tracked)) {
        pendingNode = tracked;
        pendingOwner = nil;
        ApolloLog(@"[VideoUnmute] PiP released the sound - the tracked header of the same post stands in for the recorded node");
    }
    if (!pendingNode) {
        ApolloLog(@"[VideoUnmute] PiP released the sound - the pending header node is gone, the record stays for the same post's next visible header");
        return;
    }
    __weak id weakNode = pendingNode;
    __weak id weakOwner = pendingOwner;
    dispatch_async(dispatch_get_main_queue(), ^{
        id node = weakNode;
        id owner = weakOwner;
        if (!node || !PiPPendingCommentsHeaderMatches(node)) {
            ApolloLog(@"[VideoUnmute] PiP released the sound - the pending comments header was muted by the user or is gone, not re-applying");
            return;
        }
        if (AnyPiPHoldsSound()) {
            ApolloLog(@"[VideoUnmute] PiP released the sound - a card or a playing YouTube PiP holds it, the comments header stays pending");
            return;
        }
        if (sUnmuteCommentsVideos < 1) {
            ClearPiPPendingCommentsHeader();
            ApolloLog(@"[VideoUnmute] PiP released the sound - Unmute Videos in Comments is Default, the header stays muted");
            return;
        }
        if (sPresentedMediaPageVC != nil) {
            ClearPiPPendingCommentsHeader();
            ApolloLog(@"[VideoUnmute] PiP released the sound - fullscreen viewer is up, its dismissal decides the header's sound");
            return;
        }
        // Off screen (scrolled away inside the post, or covered): keep it
        // pending until an unmute actually lands. Its next visible event
        // consumes it (ConsumePiPPendingCommentsHeader) — its applied mark
        // would otherwise stop that event from unmuting it. Leaving the post
        // clears the record.
        // So does a header the open iPhone Duo folded away (still in a window,
        // but paused and silent).
        if (!NodeViewIsInWindow(node) || ApolloDuoPostSplitSilencesHeader(node)) {
            ApolloLog(@"[VideoUnmute] PiP released the sound - the comments header is off screen, it stays pending for its next visible event");
            return;
        }
        if (!ObjectsMatch(node, sCommentsRichMediaNode)) {
            ClearPiPPendingCommentsHeader();
            ApolloLog(@"[VideoUnmute] PiP released the sound - the pending comments header is no longer the tracked one, not re-applying");
            return;
        }
        id videoNode = GetVideoNodeFromRichMediaNode(node);
        ApolloLog(@"[VideoUnmute] PiP released the sound - giving the comments header its sound back (mode=%ld)",
                  (long)sUnmuteCommentsVideos);
        ApplyPendingPiPCommentsHeader(owner, node, videoNode, @"comments header (PiP released)");
    });
}

// The PiP card stopped holding the sound (muted, paused past the loop-restart
// debounce, or closed). Clear what the hold left behind, then give the sound
// back to the feed through ApplyFeedUnmuteIfNeeded, so every gate applies:
// Never stays silent, Remember follows the memory, and a video the user muted
// stays muted. Closing a card never unmutes a feed the user muted.
static void ScheduleFeedReapplyAfterPiP(UITableView *table);
void ApolloVideoUnmute_PiPReleasedSound(void) {
    // A comments header the card was sitting on (schedules its own next turn).
    ReapplyCommentsHeaderAfterPiPRelease();

    // Synchronous part: state only, never -visibleCells. This can run inside a
    // feed visibility tick (tick → ApplyFeedUnmuteIfNeeded → UnmuteRichMediaNode
    // → ApolloPiP_YieldAudioToPlayer → card teardown → release), where touching
    // the table's visible cells mutates ASTableView's visibility hash table
    // mid-enumeration (see ScheduleFeedSoundHandoff).
    UITableView *table = sPiPHeldFeedTableView;
    sPiPHeldFeedTableView = nil;
    // The card muted these, not the user: lift the Always-mode mark. A player
    // the user muted with its own button since the claim was removed from the
    // set by the button hook, so its mark stays.
    NSUInteger cleared = 0;
    for (AVPlayer *silenced in sPiPSilencedFeedPlayers.allObjects) {
        NoteFeedVideoMutedByUser(silenced, NO);
        cleared++;
    }
    [sPiPSilencedFeedPlayers removeAllObjects];
    // Badges come off on the next turn, held table or not: they are tracked
    // per node, including nodes off screen or in another table.
    ScheduleClearPiPSoundBadges();

    if (!table) {
        ApolloLog(@"[VideoUnmute] PiP released the sound - no feed table was held back, nothing to re-apply (cleared %lu mark(s))",
                  (unsigned long)cleared);
        return;
    }
    ApolloLog(@"[VideoUnmute] PiP released the sound - cleared %lu mark(s), re-applying the feed on the next turn",
              (unsigned long)cleared);
    ScheduleFeedReapplyAfterPiP(table);
}

// A pinned card closed over its visible feed home: FeedVideoClosedOverFromPiP
// muted the video and recorded the feed table. When the card held the sound,
// its release already took that record and scheduled the re-apply; when it
// did not, no release came, so the feed is re-applied from here. Synchronous
// part touches statics only; the re-apply runs on the next turn.
void ApolloVideoUnmute_ReapplyFeedAfterPiPClose(void) {
    UITableView *table = sPiPHeldFeedTableView;
    if (!table) {
        ApolloLog(@"[VideoUnmute] PiP closed over the feed - the release already re-applies it");
        return;
    }
    sPiPHeldFeedTableView = nil;
    ApolloLog(@"[VideoUnmute] PiP closed over the feed without holding the sound - re-applying the feed on the next turn");
    ScheduleFeedReapplyAfterPiP(table);
}

// Re-apply "Unmute Videos in Feed" to `table`'s visible videos on the next
// main-queue turn (never inside a visibility tick), unless a viewer is up, the
// feed is off screen, a card holds the sound again, or a feed video already
// has it.
static void ScheduleFeedReapplyAfterPiP(UITableView *table) {
    __weak UITableView *weakTable = table;
    dispatch_async(dispatch_get_main_queue(), ^{
        UITableView *strongTable = weakTable;
        if (!strongTable) {
            ApolloLog(@"[VideoUnmute] PiP released the sound - the held feed is gone");
            return;
        }
        // Badges were cleared by ScheduleClearPiPSoundBadges, queued ahead of
        // this block.
        if (sPresentedMediaPageVC != nil) {
            ApolloLog(@"[VideoUnmute] PiP released the sound - fullscreen viewer is up, the feed re-applies after dismissal");
            return;
        }
        if (!strongTable.window) {
            ApolloLog(@"[VideoUnmute] PiP released the sound - the held feed is off screen, its next tick re-applies");
            return;
        }
        // Any card holding the sound, whatever the mode: under Close PiP or
        // Other Video Takes Sound, re-applying would close or mute a card that
        // claimed the sound in the meantime.
        if (ApolloPiP_CardHoldsSound()) {
            ApolloLog(@"[VideoUnmute] PiP released the sound - a card holds it again, nothing to re-apply");
            return;
        }
        // A YouTube video still playing in system PiP holds the feed back too:
        // keep the table for its own release (pause or end) to re-apply.
        if (ApolloYTPiP_HoldsBackAutomaticUnmute()) {
            if (!sPiPHeldFeedTableView) sPiPHeldFeedTableView = strongTable;
            ApolloLog(@"[VideoUnmute] PiP released the sound - the YouTube PiP is still playing, the feed stays held back for its release");
            return;
        }
        // The card let go because the user gave another feed video the sound
        // (its speaker button), or a feed video took it meanwhile: re-applying
        // must not take the sound off that video.
        if (FeedAudibleVideoHoldingSound()) {
            ApolloLog(@"[VideoUnmute] PiP released the sound - a feed video already has it, nothing to re-apply");
            return;
        }
        __block id taker = nil;
        EnumerateVisibleRichMediaNodes(strongTable, ^(id richMediaNode) {
            if (taker) return;
            ApplyFeedUnmuteIfNeeded(richMediaNode, @"PiP released the sound");
            if (sFeedAudibleRichMediaNode && ObjectsMatch(sFeedAudibleRichMediaNode, richMediaNode)) {
                taker = richMediaNode;
            }
        });
        ApolloLog(@"[VideoUnmute] PiP released the sound - %@",
                  taker ? @"gave it back to the first eligible feed video"
                        : @"no feed video is eligible (mode, memory or user mute keep them silent)");
    });
}

// =============================================================================
// MARK: - Where the sound goes when the PiP card hands its video back
// =============================================================================
//
// Called by ApolloPictureInPicture.xm just BEFORE -restoreInline (so the
// player is still the card's: the PiP hold-back never applies to it, and the
// release that follows the teardown sees the adopted video as the holder).
// `audible` is the card's deliberately audible state, read before any of this.

// A comments header takes its video back from the card (scroll-back restore).
// The header becomes the tracked comments video and is marked as auto-unmute
// applied, so "Unmute Videos in Comments" → Always does not re-unmute a card
// the user had muted on the header's next tick. Audible: the header keeps the
// sound, with protection and the Playback session (UnmuteRichMediaNode).
// Muted: the player itself is muted, not only the node flag and icon: a fresh
// player that is silent only because the session is Ambient reads muted == NO,
// and would sound as soon as something raises Playback (another video's
// unmute).

// The silent hand-back found no player on the header yet, or a fresh one may
// replace the card's: either attaches asynchronously after the hand-back, with
// no visibility event of its own. Re-check on the header's 500ms player-retry
// beat for about 2 seconds (ReapplyHeaderSilentHandBack: mute whatever player
// it has unless something deliberate gave it the sound). This is only the
// quick path: the record (sHeaderSilentHandBack*) outlives these retries, so a
// player that attaches or is swapped in later is still muted by the header's
// next visibility event or the next Playback raise.
static void MuteHeaderHandedBackSilentWhenPlayerAttaches(id richMediaNode, id videoNode,
                                                         NSUInteger attemptsRemaining) {
    if (attemptsRemaining == 0 || !richMediaNode || !videoNode) return;
    __weak id weakRichMediaNode = richMediaNode;
    __weak id weakVideoNode = videoNode;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id rmNode = weakRichMediaNode;
        id vNode = weakVideoNode;
        if (!rmNode || !vNode) return;
        if (!HeaderSilentHandBackMatches(rmNode)) {
            ApolloLog(@"[VideoUnmute] Comments header silent hand-back retry - record gone (post left, or the header was given the sound), stopping");
            return;
        }
        if (!ObjectsMatch(rmNode, sCommentsRichMediaNode)) {
            ApolloLog(@"[VideoUnmute] Comments header silent hand-back retry - no longer the tracked header, its next visible event re-applies");
            return;
        }
        if (!ReapplyHeaderSilentHandBack(nil, rmNode, vNode, @"Comments header silent hand-back retry")) return;
        if (attemptsRemaining > 1) {
            MuteHeaderHandedBackSilentWhenPlayerAttaches(rmNode, vNode, attemptsRemaining - 1);
        } else {
            ApolloLog(@"[VideoUnmute] Comments header silent hand-back retry - done; the record stays for later players (player=%p)",
                      GetPlayerFromVideoNode(vNode));
        }
    });
}

void ApolloVideoUnmute_HeaderAdoptedPiPVideo(id visibilityOwner, id richMediaNode, id videoNode, BOOL audible) {
    if (!richMediaNode || !videoNode) {
        ApolloLog(@"[VideoUnmute] Comments header adopting the PiP video - no header nodes, nothing to do");
        return;
    }
    if (visibilityOwner) {
        objc_setAssociatedObject(visibilityOwner, kAutoUnmuteAppliedKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    sCommentsRichMediaNode = richMediaNode;
    sCommentsVideoNode = videoNode;
    // The header has its own video back: neither earlier re-apply applies now.
    if (HeaderUnmuteAfterPiPCloseMatches(richMediaNode)) ClearHeaderUnmuteAfterPiPClose();
    if (PiPPendingCommentsHeaderMatches(richMediaNode)) {
        ClearPiPPendingCommentsHeader();
    }
    // Nor does an earlier silent hand-back: the muted branch below records a
    // fresh one, an audible hand-back ends it.
    if (HeaderSilentHandBackMatches(richMediaNode)) ClearHeaderSilentHandBack();

    AVPlayer *player = GetPlayerFromVideoNode(videoNode);
    if (audible) {
        ApolloLog(@"[VideoUnmute] Comments header takes the PiP video back audible - it keeps the sound (%p)", player);
        UnmuteRichMediaNode(richMediaNode, videoNode);
    } else {
        ApolloLog(@"[VideoUnmute] Comments header takes the PiP video back muted - muting its player too (%p%@)",
                  player, player ? @"" : @", none yet: muting it when it attaches");
        // Protection first, or our AVPlayer.setMuted: hook would veto the mute.
        if (player && sAutoUnmutedPlayer == player) sAutoUnmutedPlayer = nil;
        if (player && ![player isMuted]) [player setMuted:YES];
        SetVideoNodeMutedFlag(videoNode, YES);
        SyncMuteButtonIcon(richMediaNode, YES);
        // Recorded for the life of the comments screen: whatever player the
        // header has later (none yet, or a fresh one swapped in after
        // -restoreInline in compact mode) is muted too.
        SetHeaderSilentHandBack(richMediaNode);
        MuteHeaderHandedBackSilentWhenPlayerAttaches(richMediaNode, videoNode, 4);
    }
}

// Mute a feed video the card is handing back (protection dropped first, or our
// AVPlayer.setMuted: hook would veto it), and, when asked, record its table so
// the card's release re-applies the feed setting there. No -visibleCells.
static void MuteFeedVideoHandedBackFromPiP(id richMediaNode, id videoNode, AVPlayer *player, BOOL recordTable) {
    if (player && sAutoUnmutedPlayer == player) sAutoUnmutedPlayer = nil;
    if (richMediaNode && ObjectsMatch(richMediaNode, sFeedAudibleRichMediaNode)) {
        sFeedAudibleRichMediaNode = nil;
        sFeedAudibleVideoNode = nil;
    }
    if (player && ![player isMuted]) [player setMuted:YES];
    if (videoNode) SetVideoNodeMutedFlag(videoNode, YES);
    if (richMediaNode) SyncMuteButtonIcon(richMediaNode, YES);
    if (recordTable && richMediaNode) {
        // Superview walk only (no -visibleCells): safe from a feed tick.
        UITableView *table = TableViewContainingNode(richMediaNode);
        if (table) sPiPHeldFeedTableView = table;
    }
}

// A feed cell takes its video back from the card (scroll-back restore, or the
// feed reappearing with the video on screen). Never walks -visibleCells: the
// scroll-back restore runs inside a feed visibility tick.
//   - Audible and "Unmute Videos in Feed" wants feed videos audible: it
//     becomes the feed's audible video (sFeedAudible*, sAutoUnmutedPlayer),
//     muting whichever feed video the tweak had made audible before.
//   - Otherwise: muted, and the card's release re-applies the feed's policy
//     to the visible feed on the next turn (its table is recorded for that).
void ApolloVideoUnmute_FeedAdoptedPiPVideo(id richMediaNode, id videoNode, BOOL audible) {
    if (!richMediaNode || !videoNode) {
        ApolloLog(@"[VideoUnmute] Feed adopting the PiP video - no feed nodes, nothing to do");
        return;
    }
    AVPlayer *player = GetPlayerFromVideoNode(videoNode);
    if (!player) {
        ApolloLog(@"[VideoUnmute] Feed adopting the PiP video - no player, nothing to do");
        return;
    }

    // The normal user-muted gate (ApplyFeedUnmuteIfNeeded): under Always, a
    // video the user muted with its feed button stays muted, even when the
    // card's sound was automatic (Unmute When Opened). Only the user's own
    // unmute on the card clears the mark (ApolloVideoUnmute_NoteCardUnmutedByUser).
    // A mark the card's claim set (sPiPSilencedFeedPlayers) is not the user's.
    BOOL userMuted = sUnmuteFeedVideos == 2 && FeedVideoMutedByUser(player)
        && ![sPiPSilencedFeedPlayers containsObject:player];
    if (audible && FeedVideosShouldBeAudible() && userMuted) {
        ApolloLog(@"[VideoUnmute] Feed takes the PiP video back audible, but the user muted it in the feed - it stays muted (%p)",
                  player);
        MuteFeedVideoHandedBackFromPiP(richMediaNode, videoNode, player, YES);
        return;
    }

    if (audible && FeedVideosShouldBeAudible()) {
        ApolloLog(@"[VideoUnmute] Feed takes the PiP video back audible - it becomes the feed's audible video (%p, mode=%ld)",
                  player, (long)sUnmuteFeedVideos);
        MutePreviouslyAudibleFeedVideo(player);
        // Not one the card silenced. A user-muted mark is left alone: it is
        // either absent, or (Remember mode) not read.
        [sPiPSilencedFeedPlayers removeObject:player];
        sFeedAudibleRichMediaNode = richMediaNode;
        sFeedAudibleVideoNode = videoNode;
        // Sets sAutoUnmutedPlayer, Playback and the icon. The player is still
        // the card's, so the PiP hold-back does not apply to it.
        UnmuteRichMediaNode(richMediaNode, videoNode);
        return;
    }

    ApolloLog(@"[VideoUnmute] Feed takes the PiP video back %@ - muting it, the feed's policy re-applies on release (mode=%ld)",
              audible ? @"audible but the feed setting keeps feed videos muted" : @"muted", (long)sUnmuteFeedVideos);
    MuteFeedVideoHandedBackFromPiP(richMediaNode, videoNode, player, audible);
}

// A pinned card closed over its still-visible feed home (the keep-playing
// close, "Fix B"): the video goes back to its cell playing but muted, and the
// card's release re-applies "Unmute Videos in Feed" to the visible feed on
// the next turn. The feed table is recorded for that release whether or not
// the card was audible (a card that never held the sound sends no release;
// the feed's next tick applies the setting then). A shared-player card may
// have no home node: the player's tracked inline node stands in for the icon.
void ApolloVideoUnmute_FeedVideoClosedOverFromPiP(id richMediaNode, id videoNode, AVPlayer *player) {
    if (!player) return;
    id node = richMediaNode ?: InlineRichMediaNodeForAudiblePlayer(player);
    id vNode = videoNode ?: (node ? GetVideoNodeFromRichMediaNode(node) : nil);
    ApolloLog(@"[VideoUnmute] PiP card closed over its visible feed home - muting %p (%@), the feed's setting decides on release",
              player, node ? @"home node known" : @"no home node");
    MuteFeedVideoHandedBackFromPiP(node, vNode, player, YES);
}

// YES while a card's comments header is on screen: `richMediaNode` when the card
// has one, else the tracked header showing its player or its post (a card opened
// from the fullscreen button adopted the player and has no node of its own).
// A header the open iPhone Duo folded away keeps its row in the window, but it is
// silenced there, so it doesn't count.
BOOL ApolloVideoUnmute_CommentsHeaderIsOnScreen(id richMediaNode, AVPlayer *player, id cardLink) {
    id node = richMediaNode;
    if (!node && (RichMediaNodeContainsPlayer(sCommentsRichMediaNode, player)
                  || (cardLink && ObjectsMatch(ApolloObjectIvar(sCommentsRichMediaNode, "link"), cardLink)))) {
        node = sCommentsRichMediaNode;
    }
    return node && NodeViewIsInWindow(node) && !ApolloDuoPostSplitSilencesHeader(node);
}

// A comments-origin card closed (not handed back): "Unmute Videos in Comments"
// decides whether its header gets the sound (ApolloPiPHeaderMutedAfterCardClose:
// Always → yes; Remember from Full Screen → follows the card; Default → no).
// `cardMuted` is the card's mute state read before its teardown muted it.
// The header on screen now gets it at once; one off screen gets it on its
// next visible event with a player (sHeaderUnmuteAfterPiPClose). Called after
// the card is inactive, so the PiP hold-back can no longer decline it.
//
// `player` is the card's player: a card pinned from the fullscreen button over
// a comments header has no header node of its own (it adopted the shared
// player), so the tracked comments header stands in when it shows that player.
//
// `cardLink` is the card's post (RDKLink, captured before its teardown cleared
// it). The card holds its header node weakly, so the node can be gone by the
// close (the header was rebuilt or released while the card floated): the
// tracked header of that post stands in, and with none the off-screen record
// is made from the post alone, on that post's own comments screen.
void ApolloVideoUnmute_CommentsHeaderAfterPiPClose(id richMediaNode, AVPlayer *player, id cardLink, BOOL cardMuted) {
    BOOL headerMuted = ApolloPiPHeaderMutedAfterCardClose(sUnmuteCommentsVideos, cardMuted);
    if (!richMediaNode && RichMediaNodeContainsPlayer(sCommentsRichMediaNode, player)) {
        richMediaNode = sCommentsRichMediaNode;
        ApolloLog(@"[PiP] Comments card closed - no header node on the card, using the tracked header showing its player");
    }
    if (!richMediaNode && cardLink && ObjectsMatch(ApolloObjectIvar(sCommentsRichMediaNode, "link"), cardLink)) {
        richMediaNode = sCommentsRichMediaNode;
        ApolloLog(@"[PiP] Comments card closed - no header node on the card, using the tracked header of its post");
    }
    if (!richMediaNode) {
        id postLink = CommentsScreenPostLink(cardLink);
        if (headerMuted || !postLink) {
            // Muted: a record by post an earlier close left must not fire.
            if (headerMuted && sHeaderUnmuteAfterPiPCloseLink && ObjectsMatch(sHeaderUnmuteAfterPiPCloseLink, cardLink)) {
                ClearHeaderUnmuteAfterPiPClose();
            }
            ApolloLog(@"[PiP] Comments card closed - no header node to hand the sound to (headerMuted=%d, link=%d, onPostScreen=%d)",
                      (int)headerMuted, cardLink != nil, postLink != nil);
            return;
        }
        // Off screen by definition (no node of the post is tracked on
        // screen): the post's next header with a player consumes it.
        ApolloLog(@"[PiP] Comments card closed - header node gone, its post's next visible header gets the sound (mode=%ld, cardMuted=%d)",
                  (long)sUnmuteCommentsVideos, (int)cardMuted);
        sHeaderUnmuteAfterPiPClose = nil;
        sHeaderUnmuteAfterPiPCloseLink = postLink;
        sHeaderUnmuteAfterPiPCloseOwner = sCommentsVCOwner;
        return;
    }
    id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
    AVPlayer *headerPlayer = videoNode ? GetPlayerFromVideoNode(videoNode) : nil;

    if (headerMuted) {
        if (HeaderUnmuteAfterPiPCloseMatches(richMediaNode)) ClearHeaderUnmuteAfterPiPClose();
        // The usual close already muted it. A keep-playing close (a pinned
        // card over its still-visible header) hands the player back as it
        // was, so the header has to be muted here.
        if (headerPlayer && ![headerPlayer isMuted]) {
            if (sAutoUnmutedPlayer == headerPlayer) sAutoUnmutedPlayer = nil;  // our setMuted: hook would veto the mute
            [headerPlayer setMuted:YES];
            SetVideoNodeMutedFlag(videoNode, YES);
            ApolloLog(@"[PiP] Comments card closed - header muted (mode=%ld, cardMuted=%d)",
                      (long)sUnmuteCommentsVideos, (int)cardMuted);
        } else {
            ApolloLog(@"[PiP] Comments card closed - header stays muted (mode=%ld, cardMuted=%d)",
                      (long)sUnmuteCommentsVideos, (int)cardMuted);
        }
        SyncMuteButtonIcon(richMediaNode, YES);
        return;
    }

    if (headerPlayer && sPresentedMediaPageVC == nil
        && ApolloVideoUnmute_CommentsHeaderIsOnScreen(richMediaNode, headerPlayer, cardLink)) {
        ApolloLog(@"[PiP] Comments card closed - header is on screen, it gets the sound now (mode=%ld, cardMuted=%d)",
                  (long)sUnmuteCommentsVideos, (int)cardMuted);
        ClearHeaderUnmuteAfterPiPClose();
        sCommentsRichMediaNode = richMediaNode;
        sCommentsVideoNode = videoNode;
        UnmuteRichMediaNode(richMediaNode, videoNode);
        return;
    }
    // Keyed on the node AND its post: a header rebuilt by the scroll back
    // (a different node, same link) on this comments screen consumes it too.
    // Only when the comments screen on record is this post's own: with none
    // (the post was already left) or another post's on screen, the link match
    // stays off, so it can never fire on another post or a later visit.
    id postLink = CommentsScreenPostLink(ApolloObjectIvar(richMediaNode, "link") ?: cardLink);
    ApolloLog(@"[PiP] Comments card closed - header is off screen, it gets the sound on its next visible event (mode=%ld, cardMuted=%d, matchByPost=%d)",
              (long)sUnmuteCommentsVideos, (int)cardMuted, (int)(postLink != nil));
    sHeaderUnmuteAfterPiPClose = richMediaNode;
    sHeaderUnmuteAfterPiPCloseLink = postLink;
    sHeaderUnmuteAfterPiPCloseOwner = postLink ? sCommentsVCOwner : nil;
}

// =============================================================================
// MARK: - PostsSearchResultsViewController playerLayer reclaim (native bug fix)
// =============================================================================
//
// Apollo's shared-playerLayer reclaim (sub_100561a40) runs from viewWillAppear:
// AND viewDidAppear: of the feed/saved/profile VCs, but the search results VC
// overrides neither — a layer stolen by the comments header or the fullscreen
// viewer never returns, leaving the cell frozen (poster) or grey. The native
// reclaim is Swift-only, so it is replicated here by re-parenting the stranded
// layer into the videoNode's backing layer.
//
// Timing mirrors the native gates (OPPOSITE between the two callbacks):
//   - viewWillAppear: non-interactive pops, only with nothing presented.
//   - Interactive pop: deferred to the gesture-commit callback — a cancelled
//     swipe must not steal the layer from the still-visible comments header.
//   - viewDidAppear: fullscreen dismissal, only while presentedViewController
//     is STILL the dismissing MediaPageViewController (never nil on this path).
//
// Full RE notes: docs/search-results-video-reclaim.md
// =============================================================================

// Last-known playback refs per RichMediaNode, written only by the
// viewWillDisappear capture. A non-shared fullscreen entry tears down the
// videoNode's own refs while offscreen; these are what the restore path
// re-grafts.
static const void *kSearchSavedPlayerLayerKey = &kSearchSavedPlayerLayerKey;
static const void *kSearchSavedPlayerKey = &kSearchSavedPlayerKey;
// NSNumber(BOOL): was this video playing when the search VC left the window?
// Only such videos may be force-resumed — Apollo autoplays one video at a
// time, and stray resumed players break its midpoint bookkeeping. Transition-
// scoped: the trailing re-check clears it.
static const void *kSearchWasPlayingKey = &kSearchWasPlayingKey;
// Set on the AVPlayer when another module pauses it on purpose (e.g. PiP card
// close). Resume gates must never restart it; the mark lifts once a pass sees
// the player playing again.
static const void *kSearchDeliberatelyStoppedKey = &kSearchDeliberatelyStoppedKey;

static BOOL PlayerWasDeliberatelyStopped(AVPlayer *player) {
    return player && objc_getAssociatedObject(player, kSearchDeliberatelyStoppedKey) != nil;
}

static void ClearDeliberatelyStoppedMarkIfPlaying(AVPlayer *player) {
    if (player && [player rate] != 0.0f
        && objc_getAssociatedObject(player, kSearchDeliberatelyStoppedKey)) {
        objc_setAssociatedObject(player, kSearchDeliberatelyStoppedKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// Exported for ApolloPictureInPicture.xm: called when a PiP teardown pauses
// the player on purpose, so the search reclaim never resurrects it.
void ApolloVideoUnmute_NotePlayerDeliberatelyStopped(AVPlayer *player) {
    if (!player) return;
    ApolloLog(@"[VideoUnmute] SearchReclaim: player %p marked deliberately stopped", player);
    objc_setAssociatedObject(player, kSearchDeliberatelyStoppedKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ClearSearchSavedRefs(id richMediaNode) {
    objc_setAssociatedObject(richMediaNode, kSearchSavedPlayerLayerKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(richMediaNode, kSearchSavedPlayerKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Arm inline system PiP after an audible resume (no visibility event fires
// for a programmatic play). Muted players must NOT arm —
// ApolloPiP_NoteInlineVideoAudible itself doesn't check muted.
static void NoteSearchResumeMaybeAudible(id videoNode, AVPlayer *player) {
    if (player && ![player isMuted]) {
        ApolloPiP_NoteInlineVideoAudible(videoNode, player);
    }
}

// Returns YES when the cell hosts a video node (drives re-check scheduling).
static BOOL FixupSearchCellRichMediaNode(id richMediaNode, NSString *reason) {
    id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
    if (!videoNode) return NO;

    AVPlayerLayer *pLayer = GetPlayerLayerFromVideoNode(videoNode);
    AVPlayer *player = [pLayer player];

    CALayer *vnLayer = ((CALayer *(*)(id, SEL))objc_msgSend)(videoNode, @selector(layer));
    if (!vnLayer) return YES;

    NSNumber *wasPlaying = objc_getAssociatedObject(richMediaNode, kSearchWasPlayingKey);

    if (!pLayer || !player) {
        // Node refs torn down while offscreen — restore from the captured refs.
        CALayer *savedLayer = objc_getAssociatedObject(richMediaNode, kSearchSavedPlayerLayerKey);
        AVPlayer *savedPlayer = objc_getAssociatedObject(richMediaNode, kSearchSavedPlayerKey);
        if (!savedLayer || !savedPlayer || ApolloPiP_IsOwnedPlayer(savedPlayer)) {
            ApolloLog(@"[VideoUnmute] SearchReclaim(%@): videoNode=%p has playerLayer=%p player=%p, no saved refs — skipping",
                      reason, videoNode, pLayer, player);
            return YES;
        }
        if (![savedPlayer currentItem]) {
            // Dead pipeline — re-grafting its layer would draw a black rect.
            ApolloLog(@"[VideoUnmute] SearchReclaim(%@): videoNode=%p saved player %p has no item — clearing dead refs",
                      reason, videoNode, savedPlayer);
            ClearSearchSavedRefs(richMediaNode);
            return YES;
        }

        BOOL savedInTree = LayerIsInLayerTreeOf(savedLayer, vnLayer);

        ApolloLog(@"[VideoUnmute] SearchReclaim(%@): videoNode=%p refs torn down — restoring saved layer=%p player=%p (rate=%.2f wasPlaying=%@ inTree=%d)",
                  reason, videoNode, savedLayer, savedPlayer,
                  [savedPlayer rate], wasPlaying, savedInTree);

        if (!savedInTree) {
            ReparentPlayerLayerIntoVideoNodeLayer(savedLayer, vnLayer);
        }

        // Same resume gate as the normal path — teardown is not proof this
        // cell was the transitioned video, and deliberately stopped players
        // stay stopped.
        if ([savedPlayer rate] == 0.0f && [wasPlaying boolValue]
            && !PlayerWasDeliberatelyStopped(savedPlayer)) {
            ApolloLog(@"[VideoUnmute] SearchReclaim(%@): resuming restored player", reason);
            [savedPlayer play];
            // Keep the flag truthful for the trailing re-check (the dance may
            // re-pause once more).
            objc_setAssociatedObject(richMediaNode, kSearchWasPlayingKey, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            NoteSearchResumeMaybeAudible(videoNode, savedPlayer);
        }

        // One-shot: the node re-adopts the grafted layer synchronously (the
        // ASDK fork's playerLayer getter scans sublayers), so the next capture
        // re-saves fresh refs; stale ones must not linger.
        ClearSearchSavedRefs(richMediaNode);
        return YES;
    }

    ClearDeliberatelyStoppedMarkIfPlaying(player);

    // A PiP-owned player lives off-cell in the card — don't rip it out.
    if (ApolloPiP_IsOwnedPlayer(player)) return YES;

    BOOL inTree = LayerIsInLayerTreeOf(pLayer, vnLayer);

    BOOL shareable = VideoNodeIsShareable(videoNode);

    ApolloLog(@"[VideoUnmute] SearchReclaim(%@): videoNode=%p player=%p rate=%.2f muted=%d inTree=%d shareable=%d",
              reason, videoNode, player, [player rate], [player isMuted], inTree, shareable);

    BOOL didReparent = !inTree;
    if (!inTree) {
        ReparentPlayerLayerIntoVideoNodeLayer(pLayer, vnLayer);

        SyncMuteButtonIcon(richMediaNode, [player isMuted]);

        // Deliberately NOT calling setAllowPlayerLayerToBeShareable:NO here:
        // the native reclaim pairs it with clearing the VideoSharingManager
        // registration (Swift-only, unreachable). The flag alone poisons the
        // next fullscreen tap into tearing down the inline player — see
        // docs/search-results-video-reclaim.md.
    }

    // The transition's mute dance force-pauses the player and its unpause
    // skips shareable nodes. Resume ONLY the transitioned cell (didReparent)
    // or one that was playing at capture — an off-midpoint video Apollo
    // paused must stay paused, as must deliberately stopped players.
    if ([player rate] == 0.0f) {
        if ((didReparent || [wasPlaying boolValue]) && !PlayerWasDeliberatelyStopped(player)) {
            ApolloLog(@"[VideoUnmute] SearchReclaim(%@): resuming force-paused player (didReparent=%d wasPlaying=%@)",
                      reason, didReparent, wasPlaying);
            [player play];
            // Keep the flag truthful for the trailing re-check.
            objc_setAssociatedObject(richMediaNode, kSearchWasPlayingKey, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            NoteSearchResumeMaybeAudible(videoNode, player);
        } else {
            ApolloLog(@"[VideoUnmute] SearchReclaim(%@): leaving paused player alone (wasPlaying=%@ stopped=%d)",
                      reason, wasPlaying, PlayerWasDeliberatelyStopped(player));
        }
    }
    return YES;
}

// Snapshot every visible video cell's playback refs + playing state at
// viewWillDisappear — the single writer, always ahead of offscreen teardown.
static void CaptureSearchResultsPlayerRefs(UIViewController *searchVC) {
    UITableView *tableView = GetTableViewFromViewController(searchVC);
    if (!tableView) return;

    EnumerateVisibleRichMediaNodes(tableView, ^(id richMediaNode) {
        id videoNode = GetVideoNodeFromRichMediaNode(richMediaNode);
        if (!videoNode) return;

        AVPlayerLayer *pLayer = GetPlayerLayerFromVideoNode(videoNode);
        AVPlayer *player = [pLayer player];
        if (!pLayer || !player) return;

        // PiP-owned players are the card's business — never capture them.
        if (ApolloPiP_IsOwnedPlayer(player)) return;

        ClearDeliberatelyStoppedMarkIfPlaying(player);

        objc_setAssociatedObject(richMediaNode, kSearchSavedPlayerLayerKey, pLayer,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(richMediaNode, kSearchSavedPlayerKey, player,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        BOOL isPlaying = [player rate] != 0.0f;
        objc_setAssociatedObject(richMediaNode, kSearchWasPlayingKey, @(isPlaying),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloLog(@"[VideoUnmute] SearchReclaim(capture): saved layer=%p player=%p playing=%d for videoNode=%p",
                  pLayer, player, isPlaying, videoNode);
    });
}

// One pass over the visible cells; YES when any hosts a video node.
static BOOL ReclaimSearchResultsPlayerLayersOnce(UIViewController *searchVC, NSString *reason) {
    UITableView *tableView = GetTableViewFromViewController(searchVC);
    if (!tableView) {
        ApolloLog(@"[VideoUnmute] SearchReclaim(%@): no tableView found on %@", reason, [searchVC class]);
        return NO;
    }

    // Disable actions or CA animates the re-parent mid-transition (zoom
    // artifact — same reason ApolloVideoSwipeFix wraps its deferred reclaim).
    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    __block BOOL sawVideoCell = NO;
    EnumerateVisibleRichMediaNodes(tableView, ^(id richMediaNode) {
        if (FixupSearchCellRichMediaNode(richMediaNode, reason)) {
            sawVideoCell = YES;
        }
    });

    [CATransaction commit];
    return sawVideoCell;
}

// A newer scheduled re-check supersedes any pending one: a pop's two
// lifecycle callbacks yield ONE trailing pass, anchored at the later time.
static NSUInteger sSearchReclaimRecheckGeneration = 0;

static void ClearSearchWasPlayingFlags(UIViewController *searchVC) {
    UITableView *tableView = GetTableViewFromViewController(searchVC);
    if (!tableView) return;
    EnumerateVisibleRichMediaNodes(tableView, ^(id richMediaNode) {
        objc_setAssociatedObject(richMediaNode, kSearchWasPlayingKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    });
}

// The transition's async mute dance can pause the video AFTER the immediate
// pass (its trigger can fire as late as pop completion). One idempotent
// re-check after the dance window settles wins that race.
static void ScheduleSearchReclaimRecheck(UIViewController *searchVC, NSString *reason) {
    NSUInteger generation = ++sSearchReclaimRecheckGeneration;
    __weak UIViewController *weakVC = searchVC;
    NSString *recheckReason = [reason stringByAppendingString:@" post-dance"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (generation != sSearchReclaimRecheckGeneration) return;  // superseded
        UIViewController *strongVC = weakVC;
        if (!strongVC || ![[strongVC viewIfLoaded] window]) return;
        ReclaimSearchResultsPlayerLayersOnce(strongVC, recheckReason);
        // Transition over: drop the wasPlaying flags so no later pass acts
        // on stale data.
        ClearSearchWasPlayingFlags(strongVC);
    });
}

static void ReclaimSearchResultsPlayerLayers(UIViewController *searchVC, NSString *reason) {
    if (ReclaimSearchResultsPlayerLayersOnce(searchVC, reason)) {
        ScheduleSearchReclaimRecheck(searchVC, reason);
    }
}

// PostsSearchResultsViewController implements neither viewWillAppear: nor
// viewDidAppear: (that is the bug) — these hooks land on the class itself and
// %orig dispatches to the inherited superclass implementation.
%group SearchResultsReclaim

%hook PostsSearchResultsViewController

- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    // Snapshot playback refs before the view leaves the window — a non-shared
    // fullscreen entry tears down the node's own refs while offscreen.
    CaptureSearchResultsPlayerRefs((UIViewController *)self);
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;

    UINavigationController *nav = [(UIViewController *)self navigationController];
    id<UIViewControllerTransitionCoordinator> coordinator = nav ? [nav transitionCoordinator] : nil;

    // Interactive pop: defer to the commit callback — reclaiming now would
    // steal the layer from the still-visible comments header on a gesture
    // that may cancel (the ApolloVideoSwipeFix lesson).
    if (coordinator && [coordinator isInteractive]) {
        __weak UIViewController *weakSelf = (UIViewController *)self;
        [coordinator notifyWhenInteractionChangesUsingBlock:
            ^(id<UIViewControllerTransitionCoordinatorContext> context) {
                if ([context isCancelled]) return;
                UIViewController *strongSelf = weakSelf;
                if (!strongSelf) return;
                ReclaimSearchResultsPlayerLayers(strongSelf, @"interactive pop commit");
            }];
        return;
    }

    // Mid-fullscreen-dismissal: the layer is still animating in the
    // transition container — viewDidAppear handles it (native gate).
    if ([nav presentedViewController]) return;

    ReclaimSearchResultsPlayerLayers((UIViewController *)self, @"viewWillAppear");
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;

    // Native gate (sub_100599fe4): reclaim only while presentedViewController
    // is STILL the dismissing MediaPageViewController — UIKit tears the
    // presentation down after this callback, so it is never nil here. Any
    // other modal means no media dismissal; leave the layer alone.
    UINavigationController *nav = [(UIViewController *)self navigationController];
    UIViewController *presented = [nav presentedViewController];
    if (presented) {
        Class mediaPageVCClass = ApolloClassMediaPageViewController;
        if (!mediaPageVCClass || ![presented isKindOfClass:mediaPageVCClass]) return;
        ReclaimSearchResultsPlayerLayers((UIViewController *)self, @"fullscreen dismissal");
        return;
    }

    // Plain pop: the immediate pass already ran (viewWillAppear / commit
    // callback). Only reschedule the trailing re-check — this completion-
    // anchored one is what outlasts a dance fired at pop completion.
    ScheduleSearchReclaimRecheck((UIViewController *)self, @"viewDidAppear");
}

%end

%end

// =============================================================================
// MARK: - Constructor
// =============================================================================

%ctor {
    Class richMediaHeaderCellClass = objc_getClass("_TtC6Apollo23RichMediaHeaderCellNode");
    Class commentsHeaderCellClass = objc_getClass("_TtC6Apollo22CommentsHeaderCellNode");
    Class richMediaNodeClass = objc_getClass("_TtC6Apollo13RichMediaNode");
    Class mediaPageVCClass = ApolloClassMediaPageViewController;
    Class mediaViewerAnimClass = objc_getClass("_TtC6Apollo30MediaViewerAnimationController");
    Class largePostCellClass = objc_getClass("_TtC6Apollo17LargePostCellNode");

    ApolloLog(@"[VideoUnmute] ctor: RichMediaHeaderCellNode=%p, CommentsHeaderCellNode=%p, RichMediaNode=%p, MediaPageVC=%p, MediaViewerAnimCtrl=%p",
              (__bridge void *)richMediaHeaderCellClass, (__bridge void *)commentsHeaderCellClass, (__bridge void *)richMediaNodeClass,
              (__bridge void *)mediaPageVCClass, (__bridge void *)mediaViewerAnimClass);

    if (!richMediaHeaderCellClass || !commentsHeaderCellClass || !richMediaNodeClass
        || !mediaPageVCClass || !mediaViewerAnimClass) {
        ApolloLog(@"[VideoUnmute] ctor: FATAL - required classes not found!");
        return;
    }

    %init(
        RichMediaHeaderCellNode = richMediaHeaderCellClass,
        CommentsHeaderCellNode = commentsHeaderCellClass,
        RichMediaNode = richMediaNodeClass,
        MediaPageViewController = mediaPageVCClass,
        MediaViewerAnimationController = mediaViewerAnimClass
    );

    if (largePostCellClass) {
        %init(FeedUnmute, LargePostCellNode = largePostCellClass);
        ApolloLog(@"[VideoUnmute] ctor: feed unmute installed (mode=%ld)", (long)sUnmuteFeedVideos);
    } else {
        ApolloLog(@"[VideoUnmute] ctor: LargePostCellNode missing - feed unmute unavailable");
    }

    Class touchHintVideoNodeClass = objc_getClass("_TtC6Apollo18TouchHintVideoNode");
    if (touchHintVideoNodeClass) {
        sTouchHintVideoNodeClass = touchHintVideoNodeClass;
        %init(FullscreenExitGuard, TouchHintVideoNode = touchHintVideoNodeClass);
        ApolloLog(@"[VideoUnmute] ctor: fullscreen exit guard installed");
    } else {
        ApolloLog(@"[VideoUnmute] ctor: TouchHintVideoNode missing - fullscreen exit guard unavailable");
    }

    Class mediaViewerClass = objc_getClass("_TtC6Apollo21MediaViewerController");
    if (mediaViewerClass) {
        %init(FullscreenPlayerWatch, MediaViewerController = mediaViewerClass);
        ApolloLog(@"[VideoUnmute] ctor: fullscreen player watch installed");
    } else {
        ApolloLog(@"[VideoUnmute] ctor: MediaViewerController missing - a viewer's own player cannot mute the inline video");
    }

    Class searchResultsVCClass = ApolloClassPostsSearchResultsViewController;
    if (searchResultsVCClass) {
        %init(SearchResultsReclaim, PostsSearchResultsViewController = searchResultsVCClass);
        ApolloLog(@"[VideoUnmute] ctor: search results playerLayer reclaim installed");
    }

    InstallVolumeButtonUnmute();

    ApolloLog(@"[VideoUnmute] ctor: hooks initialized");
}
