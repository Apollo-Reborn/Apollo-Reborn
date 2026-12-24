#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloDeviceGeometry.h"
#import "ApolloDuoSplitView.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloMediaAutoplay.h"
#import "ApolloPiPPolicy.h"
#import "ApolloYouTubeInPost.h"
#import "ApolloVideoVisibility.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"
#import "settings/ApolloSettingsRouter.h"
#import "ApolloVolumeButtonUnmutePolicy.h"

// =============================================================================
// MARK: - Overview
// =============================================================================
//
// In-app Picture-in-Picture for comments-page inline videos (see
// docs/pip-design.md for the full RE-backed design).
//
// When the user scrolls a playing video out of view on a post's comments page,
// Apollo pauses it via a midpoint test inside
// -[RichMediaHeaderCellNode cellNodeVisibilityEvent:inScrollView:withCellFrame:]
// (sub_1002060bc → sub_1002063d8): the moment the video's center crosses under
// the nav bar, [[videoNode playerLayer] player] is paused synchronously inside
// that method. We detect the same transition FIRST (our hook in
// ApolloVideoUnmute.xm consults ApolloPiP_HandleCommentsVisibilityEvent before
// %orig), take ownership of the AVPlayer, and skip %orig entirely so the pause
// never happens. The video keeps playing and a floating, draggable card —
// hosting a SECOND AVPlayerLayer attached to the same AVPlayer, in a
// tweak-owned passthrough UIWindow — takes over. Scrolling back restores the
// inline video seamlessly (Apollo's inline layer keeps rendering the whole
// time: AVFoundation vends frames to every attached layer).
//
// While PiP owns a player we must defend it from Apollo's machinery:
//   - TouchHintVideoNode.didExitVisibleState → mute dance (skip %orig; the
//     fork's super implementation is a no-op, so nothing is lost)
//   - RichMediaNode pauseAllAVPlayers notification handler (skip for owned)
//   - RichMediaNode.didExitPreloadState player teardown for non-shareable
//     videos (skip while owned — keeps compact-mode v.redd.it players alive)
//   - LargePostCellNode's feed visibility handler (suppress its pause; restore
//     PiP into the feed cell when it becomes visible after a back-pop)
//   - AVAudioSession Ambient/deactivate downgrades while PiP audio is playing
//     (predicate consumed by the hooks in ApolloVideoUnmute.xm)
//
// Scope: any inline video that carries an audio track — Reddit-hosted v.redd.it
// videos (shareable, plus compact-mode non-shareable fallback players) as well
// as Streamable and similar external hosts — gated by PiPIsEligibleVideo.
// Silent clips (also inline ASVideoNodes, but no audio track — GIFs, and the
// v.redd.it posts Apollo itself labels "GIF") and feed-initiated card takeover
// are intentionally out of scope (see docs/pip-design.md §3).
//
// Second entry point (issue #528): a PiP button in the fullscreen media
// viewer, available ONLY while the video can't be autoplaying inline (setting
// effectively off, or a spoiler/NSFW post) and the viewer owns its player —
// see the "Fullscreen → PiP entry point" section.
//
// =============================================================================

// Provided by ApolloVideoUnmute.xm (both files are Logos/ObjC++, so the
// declarations below mangle identically to the definitions there).
extern AVPlayer *ApolloVideoUnmute_GetPlayerFromVideoNode(id videoNode);
extern void ApolloVideoUnmute_SyncMuteButtonIcon(id richMediaNode, BOOL isMuted);
extern void ApolloVideoUnmute_ClearProtectionIfPlayer(AVPlayer *player);
extern void ApolloVideoUnmute_SilenceYieldedPlayerForPiPClaim(AVPlayer *player);
extern void ApolloVideoUnmute_MuteForOtherAppAudio(AVPlayer *player);
extern BOOL ApolloVideoUnmute_IsNavigatingBack(void);
extern BOOL ApolloVideoUnmute_IsPlayerPresentedFullscreen(AVPlayer *player);
extern void ApolloVideoUnmute_NotePlayerDeliberatelyStopped(AVPlayer *player);
extern void ApolloVideoUnmute_NoteFeedMuteButtonChoice(BOOL nowAudible);
// The card started / stopped holding the sound (see -noteSoundHoldingChanged):
// the feed silences its audible video on a claim and re-applies "Unmute Videos
// in Feed" on a release.
extern void ApolloVideoUnmute_PiPClaimedSound(void);
extern void ApolloVideoUnmute_PiPReleasedSound(void);
// Where the sound goes when the card hands its video back or closes (design
// doc, "Sound rules in detail"): a comments header or a feed cell adopting the
// card's video (called just before -restoreInline, while the player is still
// the card's), and a comments-origin card closing without a hand-back.
extern void ApolloVideoUnmute_HeaderAdoptedPiPVideo(id visibilityOwner, id richMediaNode, id videoNode, BOOL audible);
extern void ApolloVideoUnmute_FeedAdoptedPiPVideo(id richMediaNode, id videoNode, BOOL audible);
extern void ApolloVideoUnmute_CommentsHeaderAfterPiPClose(id richMediaNode, AVPlayer *player, id cardLink, BOOL cardMuted);
BOOL ApolloPiP_ShouldSuppressLoopForItem(AVPlayerItem *item); // below
extern BOOL ApolloVideoUnmute_CommentsHeaderIsOnScreen(id richMediaNode, AVPlayer *player, id cardLink);
// A pinned card closed over its still-visible feed home (keep-playing close):
// mute the video it hands back and let the release re-apply the feed setting.
extern void ApolloVideoUnmute_FeedVideoClosedOverFromPiP(id richMediaNode, id videoNode, AVPlayer *player);
// After that close's teardown: re-apply the feed setting to the recorded feed
// on the next turn when the card's release did not already (it never held the
// sound). No-op when the release consumed the record.
extern void ApolloVideoUnmute_ReapplyFeedAfterPiPClose(void);
// The user unmuted the card with its speaker button: their choice for this
// video, so a feed "muted by the user" mark on its player no longer applies.
extern void ApolloVideoUnmute_NoteCardUnmutedByUser(AVPlayer *player);
// Someone deliberately turned this player's sound on, by that module's records
// alone (auto-unmuted player, the feed's audible video, a header the user
// unmuted, the fullscreen viewer's player — none of it read from the audio
// session's category), read by the card's YouTube mute pass below.
extern BOOL ApolloVideoUnmute_IsDeliberatelyAudiblePlayer(AVPlayer *player);
// Whether that module still needs the Playback session at all (a live audible
// auto-unmuted, hand-unmuted or fullscreen player) — read before a hand-back
// releases the session.
extern BOOL ApolloVideoUnmute_ProtectsAudioSession(void);
// Exported from ApolloYouTubePiP.xm (YouTube's system PiP shares this process;
// it plays on WebKit's own audio session). PauseForAppAudio pauses the YouTube
// PiP when the card takes the sound; HoldsBackAutomaticUnmute is YES while a
// YouTube video plays in PiP, which gates the card's mute pass.
extern void ApolloYTPiP_PauseForAppAudio(NSString *why);
extern BOOL ApolloYTPiP_IsCardVideo(void);
extern BOOL ApolloYTPiP_HoldsBackAutomaticUnmute(void);
// Exported from ApolloSwipeUpComments.xm. A media pane leaves the fullscreen
// pager visible, so hidden comments-header lifecycle callbacks must not pause
// or tear down the exact player that page still owns.
extern BOOL ApolloSwipeCommentsProtectsFullscreenPlayer(AVPlayer *player);

// Defined in PictureInPictureViewController.m (plain global — not mangled).
extern NSString *const ApolloPictureInPictureChangedNotification;

// The card's player when it is a YouTube video from a post (ApolloYouTubeInPost.xm),
// else nil. It draws a web view instead of an AVPlayerLayer and plays on WebKit's
// own audio session, so Apollo's session is never claimed or handed back for it.
static ApolloYouTubePostPlayer *PiPYouTubePlayer(AVPlayer *player) {
    return [player isKindOfClass:ApolloYouTubePostPlayer.class] ? (ApolloYouTubePostPlayer *)player : nil;
}

// =============================================================================
// MARK: - Small helpers (per-TU statics; mirrors ApolloVideoUnmute.xm patterns)
// =============================================================================

static id PiPRichMediaNodeFromCell(id cellNode) {
    id richMediaNode = ApolloObjectIvar(cellNode, "richMediaNode");
    if (richMediaNode) return richMediaNode;
    return ApolloObjectIvar(ApolloObjectIvar(cellNode, "crosspostNode"), "richMediaNode");
}

static id PiPVideoNodeFromRichMedia(id richMediaNode) {
    return ApolloObjectIvar(richMediaNode, "videoNode");
}

// The inline AVPlayerLayer an ASVideoNode renders into (shareable videos keep
// the player ONLY here — the node's own _player ivar stays nil).
static AVPlayerLayer *PiPInlinePlayerLayerForVideoNode(id videoNode) {
    id layer = ApolloSendObject(videoNode, @selector(playerLayer));
    return [layer isKindOfClass:[AVPlayerLayer class]] ? layer : nil;
}

// A comments-header video node has no poster: lldb showed image=nil, URL=nil,
// placeholderEnabled=0, and its AVPlayerLayer is the only content. Hiding that
// layer under a card that holds over the header would leave an empty grey box
// (feed cells usually have a preview image, so there hiding the layer shows it).
// So while a hold/pin hides such a home's layers we give the node the post's
// preview image as its URL, and take it away when the layers come back. Only
// nodes the tweak set it on are tracked (associated object holding the URL we
// set); a node whose image or URL Apollo set is never touched. Main thread only.
static const void *kPiPHomePosterKey = &kPiPHomePosterKey;
static NSHashTable *sPiPHomePosterNodes; // weak; every node we set a poster on

// Apollo hands feed cells the link's Reddit preview image as their poster. The
// comments header's video node gets none, and neither does a feed cell rebuilt
// while its video plays, so we derive the same URL from the RDKLink (a RedditKit
// class in Apollo's binary, reached by selector only).
// Order: previewMedia.sourceImage, else the widest previewMedia.images item,
// else thumbnailURL. Reddit's "self"/"default"/"nsfw" thumbnail placeholders
// are not URLs, so only http(s) NSURLs are accepted. Preview URLs are sometimes
// HTML-escaped ("&amp;"), which Reddit's CDN rejects, so unescape them.
static NSURL *PiPHomePosterURLForLink(id link) {
    if (!link) return nil;
    NSURL *(^usable)(id) = ^NSURL *(id candidate) {
        if (![candidate isKindOfClass:[NSURL class]]) return nil;
        NSURL *url = candidate;
        NSString *scheme = url.scheme.lowercaseString;
        if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return nil;
        NSString *abs = url.absoluteString;
        if ([abs containsString:@"&amp;"]) {
            NSURL *fixed = [NSURL URLWithString:[abs stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"]];
            return fixed ?: url;
        }
        return url;
    };
    id media = ApolloSendObject(link, @selector(previewMedia));
    NSURL *url = usable(ApolloSendObject(ApolloSendObject(media, @selector(sourceImage)), @selector(URL)));
    if (!url) {
        id best = nil;
        CGFloat bestWidth = -1;
        id images = ApolloSendObject(media, @selector(images));
        if ([images isKindOfClass:[NSArray class]]) {
            for (id item in (NSArray *)images) {
                if (!usable(ApolloSendObject(item, @selector(URL)))) continue;
                // KVC: the scalar type of `width` is not known here, NSNumber covers any.
                CGFloat width = 0;
                if ([item respondsToSelector:@selector(width)]) {
                    width = [[item valueForKey:@"width"] doubleValue];
                }
                if (width > bestWidth) { bestWidth = width; best = item; }
            }
        }
        if (best) url = usable(ApolloSendObject(best, @selector(URL)));
    }
    if (!url) url = usable(ApolloSendObject(link, @selector(thumbnailURL)));
    return url;
}

static void PiPApplyHomePoster(id videoNode, id link) {
    if (!videoNode || objc_getAssociatedObject(videoNode, kPiPHomePosterKey)) return;
    SEL imageSel = @selector(image);
    SEL urlSel = @selector(URL);
    SEL setURLSel = @selector(setURL:);
    if (![videoNode respondsToSelector:imageSel] || ![videoNode respondsToSelector:urlSel]
        || ![videoNode respondsToSelector:setURLSel]) return;
    // Apollo's own poster (or an image already loaded) wins: setURL: after an
    // image was set is ignored by ASNetworkImageNode anyway.
    if (((id (*)(id, SEL))objc_msgSend)(videoNode, imageSel)
        || ((id (*)(id, SEL))objc_msgSend)(videoNode, urlSel)) return;
    NSURL *url = PiPHomePosterURLForLink(link);
    if (!url) {
        ApolloLog(@"[PiP] Video node %p has no poster and the post has no usable preview URL — leaving it", videoNode);
        return;
    }
    ((void (*)(id, SEL, NSURL *))objc_msgSend)(videoNode, setURLSel, url);
    objc_setAssociatedObject(videoNode, kPiPHomePosterKey, url, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!sPiPHomePosterNodes) sPiPHomePosterNodes = [NSHashTable weakObjectsHashTable];
    [sPiPHomePosterNodes addObject:videoNode];
    ApolloLog(@"[PiP] Gave video node %p a poster from the post preview (%@)", videoNode, url.host);
}

static void PiPClearHomePoster(id videoNode) {
    if (!videoNode) return;
    NSURL *ours = objc_getAssociatedObject(videoNode, kPiPHomePosterKey);
    if (!ours) return;
    objc_setAssociatedObject(videoNode, kPiPHomePosterKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [sPiPHomePosterNodes removeObject:videoNode];
    // Only take the URL away if it is still the one we set.
    SEL urlSel = @selector(URL);
    SEL setURLSel = @selector(setURL:);
    if ([videoNode respondsToSelector:urlSel] && [videoNode respondsToSelector:setURLSel]) {
        NSURL *current = ((NSURL * (*)(id, SEL))objc_msgSend)(videoNode, urlSel);
        if ([current isEqual:ours]) {
            ((void (*)(id, SEL, NSURL *))objc_msgSend)(videoNode, setURLSel, nil);
        }
    }
    ApolloLog(@"[PiP] Removed video node %p's poster", videoNode);
}

static void PiPClearAllHomePosters(void) {
    for (id node in sPiPHomePosterNodes.allObjects) PiPClearHomePoster(node);
}

// Suppress (or restore) an inline AVPlayerLayer while the pinned card shows
// its player. `hidden` alone is not enough: the layer reports hidden=1 yet its
// remote video sublayers (FigVideoContainerLayerForVideoReceiver) keep drawing
// the frames, so opacity is zeroed as well.
static void PiPSetPinnedLayerSuppressed(AVPlayerLayer *layer, BOOL suppressed) {
    if (!layer) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.hidden = suppressed;
    layer.opacity = suppressed ? 0.0f : 1.0f;
    [CATransaction commit];
}

// Every AVPlayerLayer bound to `player` in a layer subtree. The node's own
// playerLayer is not always the one drawing: the shared-player machinery can
// render the same player through a second layer elsewhere in the media node.
static void PiPCollectPlayerLayers(CALayer *root, AVPlayer *player,
                                   NSMutableArray<AVPlayerLayer *> *out, int depth) {
    if (!root || !player || depth < 0) return;
    if ([root isKindOfClass:[AVPlayerLayer class]] && ((AVPlayerLayer *)root).player == player) {
        [out addObject:(AVPlayerLayer *)root];
    }
    for (CALayer *sublayer in root.sublayers) {
        PiPCollectPlayerLayers(sublayer, player, out, depth - 1);
    }
}

static UIView *PiPViewForNode(id node) {
    if (![node respondsToSelector:@selector(view)]) return nil;
    return ((UIView *(*)(id, SEL))objc_msgSend)(node, @selector(view));
}

static BOOL PiPNodeIsShareable(id videoNode) {
    SEL sel = @selector(allowPlayerLayerToBeShareable);
    if (![videoNode respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(videoNode, sel);
}

// Process-wide weak registry of EVERY AVPictureInPictureController, including
// Apollo's own (fullscreen viewer) ones we never see a reference to. With feed
// autoplay on, the fullscreen viewer shares the inline AVPlayer, and Apollo's
// own controller is the one that starts system PiP on a home swipe. Without
// knowing about it, our inline controller would arm a SECOND controller on the
// same player during background churn, and its 0.7s failsafe — seeing only its
// own controller inactive — would pause the player, making iOS close Apollo's
// PiP window ~1s after the swipe. Filled by the AVPictureInPictureController
// init hooks below; guarded by @synchronized on the table since init can run off
// the main thread.
static NSHashTable<AVPictureInPictureController *> *PiPControllerRegistry(void) {
    static NSHashTable *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = [NSHashTable weakObjectsHashTable];
    });
    return table;
}

static void PiPRegisterController(AVPictureInPictureController *controller) {
    if (!controller) return;
    NSHashTable *table = PiPControllerRegistry();
    @synchronized (table) {
        [table addObject:controller];
    }
}

// Is some PiP controller NOT in `excluding` (compared by pointer) currently
// active for `player` (or for any player when `player` is nil)? Used to leave
// playback alone when Apollo's own controller already owns system PiP.
static BOOL PiPOtherControllerActiveForPlayer(AVPlayer *player, NSArray *excluding) {
    NSHashTable *table = PiPControllerRegistry();
    NSArray<AVPictureInPictureController *> *snapshot;
    @synchronized (table) {
        snapshot = table.allObjects;
    }
    for (AVPictureInPictureController *controller in snapshot) {
        BOOL excluded = NO;
        for (id other in excluding) {
            if (other == controller) { excluded = YES; break; }
        }
        if (excluded) continue;
        if (!controller.pictureInPictureActive) continue;
        if (!player) return YES;
        if (controller.playerLayer.player == player) return YES;
        if (@available(iOS 15.0, *)) {
            if (controller.contentSource.playerLayer.player == player) return YES;
        }
    }
    return NO;
}

// Does the currently-playing item carry an audio track? This is what separates
// a real video — which the user can unmute — from a silent autoplaying GIF (also
// an inline ASVideoNode) in the strict eligibility check below. (GIFs are still
// admitted to PiP, but separately, by URL in "All Videos & GIFs" mode.)
//
// Must stay non-blocking: this runs on the feed-scroll / unmute main thread, and
// callers only know rate != 0 (a play rate was REQUESTED), which does NOT imply
// the asset's keys are loaded. So we read only already-loaded state:
//   • item.tracks returns the loaded tracks (empty, never blocking, if unloaded)
//     — a progressive MP4 audio track shows up here.
//   • availableMediaCharacteristicsWithMediaSelectionOptions is a legacy
//     SYNCHRONOUS accessor that blocks on a network round-trip if the asset's
//     keys aren't loaded — HLS (Streamable et al.) exposes audio only here, not
//     as an item track. We gate it on status == ReadyToPlay, which guarantees the
//     keys are loaded so the read can't block. (By the time a user unmutes a
//     playing video the item is ReadyToPlay, so the unmute path still resolves.)
// An item that isn't ready yet returns NO; a later visibility/scroll re-evaluation
// (or the comments retry timer) re-checks once it loads.
static BOOL PiPVideoHasAudio(AVPlayer *player) {
    AVPlayerItem *item = player.currentItem;
    if (!item) return NO;
    for (AVPlayerItemTrack *track in item.tracks) {
        AVAssetTrack *assetTrack = track.assetTrack;
        if (assetTrack && [assetTrack.mediaType isEqualToString:AVMediaTypeAudio]) {
            return YES;
        }
    }
    if (item.status != AVPlayerItemStatusReadyToPlay) return NO;
    return [[item.asset availableMediaCharacteristicsWithMediaSelectionOptions]
            containsObject:AVMediaCharacteristicAudible];
}

// The source URL of the playing item — preferring the player's AVURLAsset, then
// the node's assetURL (works even when videoNode is gone, e.g. a weak inline ref
// cleared by the time a loop observer fires).
static NSURL *PiPAssetURLForNode(id videoNode, AVPlayer *player) {
    AVAsset *asset = player.currentItem.asset;
    if ([asset isKindOfClass:[AVURLAsset class]]) {
        return [(AVURLAsset *)asset URL];
    }
    SEL assetURLSelector = @selector(assetURL);
    if ([videoNode respondsToSelector:assetURLSelector]) {
        return ((id (*)(id, SEL))objc_msgSend)(videoNode, assetURLSelector);
    }
    return nil;
}

// Reddit-hosted playback: a shareable node, or a compact-mode non-shareable
// comments player that still points at a v.redd.it asset URL.
static BOOL PiPNodeIsRedditHosted(id videoNode, AVPlayer *player) {
    if (PiPNodeIsShareable(videoNode)) return YES;
    NSString *host = PiPAssetURLForNode(videoNode, player).host.lowercaseString;
    return host != nil && [host containsString:@"v.redd.it"];
}

// Strict eligibility: an inline video that carries audio — i.e. one the user can
// actually unmute. The audio requirement excludes silent GIFs here; GIFs are
// admitted separately, in "All Videos & GIFs" mode.
//
// Reddit-hosted playback gets the benefit of the doubt only until its item is
// ReadyToPlay: v.redd.it hosts silent clips too (`has_audio: false`, `is_gif:
// false` in the listing JSON), and Apollo itself calls those GIFs — its
// RedditVideoIdentifier fetches the HLS manifest and looks for
// "#EXT-X-MEDIA:TYPE=AUDIO", then RichMediaNode (sub_100584a6c) builds EITHER a
// MuteUnmuteVideoButtonNode (audio) OR the "GIF" SmallInfoOverlayNode pill (no
// audio), never both. With no mute button the player is never muted, so
// player.muted reads NO forever and "Unmuted Videos Only" can never be
// satisfied deliberately — treating such a clip as a real video let it slip
// through that mode on any lingering exclusive-Playback session (issue: PiP
// activating for a silent v.redd.it post in Unmuted-Only mode). Before
// ReadyToPlay the audio question is simply unanswerable, so keep the pre-load
// benefit of the doubt the compact-mode comments arm depends on.
static BOOL PiPIsEligibleVideo(id videoNode, AVPlayer *player) {
    if (PiPNodeIsRedditHosted(videoNode, player)) {
        AVPlayerItem *item = player.currentItem;
        if (!item || item.status != AVPlayerItemStatusReadyToPlay) return YES;
    }
    return PiPVideoHasAudio(player);
}

// Is this content a GIF by origin URL? Reddit serves GIFs from i.redd.it /
// preview.redd.it with a .gif path — and crucially the MP4 playback variant
// keeps ".gif?format=mp4", so the URL still says GIF even though the clip plays
// as an MP4 that can carry a SILENT audio track (which makes the audio heuristic
// wrongly call it a video). imgur uses .gifv; Giphy uses giphy.com. The ".gif"
// substring is safe against real videos: v.redd.it / Streamable / YouTube URLs
// never contain it, and Reddit signature query params are hex (no "gif").
static BOOL PiPNodeURLIsGif(id videoNode, AVPlayer *player) {
    NSString *s = PiPAssetURLForNode(videoNode, player).absoluteString.lowercaseString;
    if (!s) return NO;
    return [s containsString:@".gif"] || [s containsString:@"giphy.com"];
}

// GIF content for PiP purposes (always loops, no audio, no mute button): a GIF
// by origin URL, OR a non-strictly-eligible silent inline video — which now
// includes a silent v.redd.it clip, the same content Apollo labels with its
// "GIF" pill instead of a mute button. At takeover the eligibility gate has
// already required ReadyToPlay for the non-URL case, so a !PiPIsEligibleVideo
// result there is a genuinely silent clip, not a still-loading audio video.
static BOOL PiPNodeIsGifContent(id videoNode, AVPlayer *player) {
    return PiPNodeURLIsGif(videoNode, player) || !PiPIsEligibleVideo(videoNode, player);
}

// GIFs are admitted to PiP only in the most inclusive Activate For mode,
// "All Videos & GIFs".
static inline BOOL PiPGifsActivated(void) {
    return sPiPActivationMode == ApolloPiPActivationModeAllVideosAndGifs;
}

// Eligible to arm inline / feed System PiP (the swipe-home handoff, no floating
// card). Mirrors the card gate exactly: GIF content (a GIF by URL, or a silent
// clip whose item is already loaded — incl. a silent v.redd.it post) qualifies
// only in "All Videos & GIFs"; everything else is a real video and qualifies in
// every mode. The GIF-content test resolves the URL case first, which matters
// because a GIF has no audio and a compact-mode comments player isn't
// ReadyToPlay at arm time, so the audio check can't yet see the GIF-as-MP4's
// silent track.
static BOOL PiPIsEligibleForInlineNativePiP(id videoNode, AVPlayer *player) {
    if (PiPNodeIsGifContent(videoNode, player)) return PiPGifsActivated();
    return YES;
}

// Mixable, active Playback session for the System-PiP handoff. Callers must
// gate on "no other audio playing": ANY Ambient→Playback transition interrupts
// other apps' audio (device-confirmed, even mixable/category-only), and Apollo
// never hands the session back for a muted player — the interruption would be
// permanent (issue #560).
static void PiPClaimMixablePlaybackSession(void) {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback
                    mode:AVAudioSessionModeDefault
                 options:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    [session setActive:YES withOptions:0 error:nil];
}

// Music, a podcast or a call in another app.
static BOOL PiPOtherAppIsPlayingAudio(void) {
    return [AVAudioSession sharedInstance].isOtherAudioPlaying;
}

// Did the user turn this player's sound on? player.muted alone can't answer:
// Apollo's fresh comments/fullscreen players keep AVPlayer's default
// muted == NO (silenced by the Ambient session), so a muted-sounding video can
// read unmuted forever. But every real unmute path (native muteUnmuteTapped
// sub_100341894, fullscreen unmute, UnmuteRichMediaNode, card muteTapped)
// synchronously claims a NON-mixable Playback session, and that claim survives
// navigation (sub_10058cb30 skips the mute dance for the activeAudioPlayer) —
// so "unmuted + exclusively-held Playback session" is the reliable signal
// (issue #560).
//
static BOOL PiPPlayerIsDeliberatelyAudible(AVPlayer *player) {
    if (!player || player.muted) return NO;
    if (PiPYouTubePlayer(player)) return YES; // not on Apollo's session, so unmuted is audible
    AVAudioSession *session = [AVAudioSession sharedInstance];
    return [session.category isEqualToString:AVAudioSessionCategoryPlayback]
        && !(session.categoryOptions & AVAudioSessionCategoryOptionMixWithOthers);
}

// Midpoint visibility test mirroring Apollo's sub_1002063d8 (and the fork's
// -[ASVideoNode isVisibleInProperRect]): the video view's center, in window
// coordinates, must lie between the bottom of the nav bar and the top of the
// tab bar. We deliberately use the TRUE midpoint (convertRect:bounds) rather
// than Apollo's frame-vs-bounds quirk — while PiP owns the player only our
// threshold matters, and the true midpoint is the better UX trigger.
static BOOL PiPIsVideoMidpointVisible(id videoNode, id cellNode) {
    UIView *view = PiPViewForNode(videoNode) ?: PiPViewForNode(cellNode);
    UIWindow *window = view.window;
    if (!view || !window) return NO;

    CGRect rectInWindow = [view convertRect:view.bounds toView:nil];
    CGPoint mid = CGPointMake(CGRectGetMidX(rectInWindow), CGRectGetMidY(rectInWindow));

    return ApolloVideoPointIsVisibleInWindow(window, mid);
}

// Deceleration projection (WWDC18 formula) with a deliberately FAST rate.
// The scroll-view "normal" rate (0.998) multiplies velocity by ~0.5s of
// travel — far too floaty for free positioning: even a tiny residual flick at
// release would glide the card tens of points from where the finger left it.
// 0.99 gives ~0.1s of momentum: a real fling still tosses the card, a casual
// release stays put.
static CGFloat PiPProjectOffset(CGFloat velocity) {
    CGFloat rate = 0.99;
    return (velocity / 1000.0) * rate / (1.0 - rate);
}

// Tracks the last midpoint-visibility we observed per cell node, so we can
// detect the visible→hidden transition (the "about to pause" moment).
static const void *kPiPPrevVisibleKey = &kPiPPrevVisibleKey;

// Dedupe flag for the inline native-PiP arm retry chain (the player often
// does not exist yet at the cell's first visibility event).
static const void *kPiPArmRetryPendingKey = &kPiPArmRetryPendingKey;

// Dedupe marker for the same-link stale-card recheck (a compact comments header
// creates its fresh player asynchronously, with no visibility event when it
// attaches — the recheck closes the card once that player really plays). The
// value is an NSNumber of the card generation that scheduled it: a marker an
// older card left on a reused cell must not suppress the new card's recheck,
// so a marker from another generation reads as absent.
static const void *kPiPSameLinkRecheckKey = &kPiPSameLinkRecheckKey;
static const void *kPiPHeaderPlayerWaitKey = &kPiPHeaderPlayerWaitKey;

// =============================================================================
// MARK: Fullscreen → PiP entry point state (issue #528)
// =============================================================================
//
// A "PiP" button in the fullscreen media viewer dismisses it and hands the
// video to the in-app card. The button exists ONLY when both hold:
//   1. The video can't be autoplaying inline: Autoplay GIFs/Videos is
//      effectively off ("never", or wifi-only on cellular), OR the post is
//      spoiler/NSFW-tagged (obscured posts never autoplay regardless of the
//      setting). With inline autoplay, scroll-away takeover covers PiP entry.
//   2. The viewer OWNS its player (the `player` ivar — nil when a shared
//      layer was adopted). An owned player has no inline home, so the card
//      is always the sole renderer.

// Pending request captured at button-tap time, resolved after the dismissal
// completes (MediaPageViewController.viewDidDisappear). The player is held
// STRONGLY so a fullscreen-owned (non-shareable) player survives its view
// controller's dealloc until the card adopts it.
static BOOL sFSPiPPending = NO;
static AVPlayer *sFSPiPPlayer = nil;
static BOOL sFSPiPWasMuted = NO;
static BOOL sFSPiPWasPlaying = NO;
// YES from the PiP-button tap (or the dismissal's resolve) of an audible,
// playing fullscreen video until the card's first fullscreen fixup has claimed
// the sound; while YES, ApolloPiP_ShouldBlockAudioSessionDowngrade vetoes the
// dismissal mute dance's Ambient downgrade and deactivation (phone pass F2).
static BOOL sFSPiPAudibleHandoff = NO;
static id sFSPiPLink = nil;
static NSUInteger sFSPiPRequestToken = 0; // keys each request's expiry failsafe
// The request is for an ADOPTED shared player (autoplay on): its inline home
// is live, so it resolves as a pinned takeover that hides that layer.
static BOOL sFSPiPShared = NO;
static AVPlayerLayer *sFSPiPSharedLayer = nil;
// The viewer was presented over a comments screen (recorded at tap time, while
// the presenting chain is still intact). Decides a shared player's card
// origin: Comments when YES, else Feed. Owned players are Fullscreen-origin.
static BOOL sFSPiPFromComments = NO;

static NSString *PiPCardOriginName(ApolloPiPCardOrigin origin) {
    switch (origin) {
        case ApolloPiPCardOriginFeed: return @"feed";
        case ApolloPiPCardOriginComments: return @"comments";
        case ApolloPiPCardOriginFullscreen: return @"fullscreen";
    }
    return @"unknown";
}

// Log names for the "When Another Video Gets Sound" decision.
static NSString *PiPSoundConflictName(ApolloPiPSoundConflict mode) {
    switch (mode) {
        case ApolloPiPSoundConflictKeepSound: return @"PiP Keeps Sound";
        case ApolloPiPSoundConflictOtherTakesSound: return @"Other Video Takes Sound";
        case ApolloPiPSoundConflictClosePiP: return @"Close PiP";
    }
    return @"unknown";
}

static NSString *PiPSoundRequestName(ApolloPiPSoundRequest request) {
    switch (request) {
        case ApolloPiPSoundRequestAutomatic: return @"automatic";
        case ApolloPiPSoundRequestManualTap: return @"manual tap";
        case ApolloPiPSoundRequestFullscreen: return @"fullscreen";
    }
    return @"unknown";
}

static NSString *PiPConflictActionName(ApolloPiPConflictAction action) {
    switch (action) {
        case ApolloPiPConflictActionAllow: return @"allow";
        case ApolloPiPConflictActionHoldBack: return @"hold back";
        case ApolloPiPConflictActionMuteCard: return @"mute card";
        case ApolloPiPConflictActionPauseCard: return @"pause card";
        case ApolloPiPConflictActionCloseCard: return @"close card";
    }
    return @"unknown";
}

// YES when the fullscreen pager sits over a comments screen: presenting VC →
// tab bar's selected VC → navigation stack's top VC is a CommentsViewController.
static BOOL PiPViewerPresentedOverComments(UIViewController *pager) {
    Class commentsClass = ApolloClassCommentsViewController;
    if (!commentsClass || !pager) return NO;
    UIViewController *vc = pager.presentingViewController;
    if ([vc isKindOfClass:[UITabBarController class]]) {
        vc = ((UITabBarController *)vc).selectedViewController;
    }
    if ([vc isKindOfClass:[UINavigationController class]]) {
        vc = ((UINavigationController *)vc).topViewController;
    }
    return [vc isKindOfClass:commentsClass];
}

// Resolution timestamp — guards PiPHandleFeedViewControllerAppeared against
// closing a card that a fullscreen dismissal is creating at this very moment
// (a modal dismissal fires the presenting feed VC's viewDidAppear, whose
// ordering against MediaPageViewController.viewDidDisappear is undefined).
static CFAbsoluteTime sFSPiPResolvedAt = 0;

// Mirrors the native closeButton's alpha/hidden (the chrome fade toggles each
// chrome view individually inside a UIView animation — KVO fires within the
// animation block, so the mirrored writes inherit the same animation). Holds
// the observed button strongly: associated objects are released AFTER
// .cxx_destruct during dealloc, so a weak/unretained ref could dangle by the
// time this observer needs removing.
@interface ApolloPiPFullscreenButtonMirror : NSObject
@property (nonatomic, strong) UIButton *sourceButton;
@property (nonatomic, strong) UIButton *pipButton;
@end

@implementation ApolloPiPFullscreenButtonMirror

- (instancetype)initWithSource:(UIButton *)source pipButton:(UIButton *)pipButton {
    if ((self = [super init])) {
        _sourceButton = source;
        _pipButton = pipButton;
        [source addObserver:self forKeyPath:@"alpha" options:0 context:NULL];
        [source addObserver:self forKeyPath:@"hidden" options:0 context:NULL];
    }
    return self;
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    self.pipButton.alpha = self.sourceButton.alpha;
    if (self.sourceButton.hidden) self.pipButton.hidden = YES;
    // Un-hiding is owned by the visibility refresh (autoplay gate + owned-
    // player check), not mirrored — an image page (or a gated video page)
    // must keep the button hidden while the X shows.
}

- (void)dealloc {
    [_sourceButton removeObserver:self forKeyPath:@"alpha"];
    [_sourceButton removeObserver:self forKeyPath:@"hidden"];
}

@end

static const void *kPiPFullscreenButtonKey = &kPiPFullscreenButtonKey;
static const void *kPiPFullscreenMirrorKey = &kPiPFullscreenMirrorKey;

// A loop-suppressed video parks at its end (rate 0, currentTime == duration).
// Calling play() on an at-end item is a no-op and never re-fires the end
// notification, so without a rewind the video stays frozen on its last frame
// once PiP hands it back. Seek a stopped-at-end player to the start so the
// next play() resumes normal (looping) inline playback.
static BOOL PiPPlayerStoppedAtEnd(AVPlayer *player) {
    if (!player || player.rate != 0) return NO;
    AVPlayerItem *item = player.currentItem;
    if (!item || !CMTIME_IS_NUMERIC(item.duration)) return NO;
    CGFloat duration = CMTimeGetSeconds(item.duration);
    if (duration <= 0) return NO;
    return CMTimeGetSeconds(item.currentTime) >= duration - 0.25;
}

static void PiPRewindIfStoppedAtEnd(AVPlayer *player) {
    if (PiPPlayerStoppedAtEnd(player)) {
        [player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    }
}

// Tighter variant: paused with the playhead AT the end (not merely near it).
// This is the one spot where play() is a dead no-op even with Loop ON — the
// end notification only fires when playback REACHES the end, so a paused
// seek-to-end (system PiP's own skip controls can do this) parks the player
// where neither Apollo's loop nor our suppression path will ever run again.
static BOOL PiPPlayerParkedAtExactEnd(AVPlayer *player) {
    if (!player || player.rate != 0) return NO;
    AVPlayerItem *item = player.currentItem;
    if (!item || !CMTIME_IS_NUMERIC(item.duration)) return NO;
    CGFloat duration = CMTimeGetSeconds(item.duration);
    if (duration <= 0) return NO;
    return CMTimeGetSeconds(item.currentTime) >= duration - 0.05;
}

// AVPlayer's own "ended" signal, for deciding whether a paused video was
// finished or paused by the user. A time tolerance can't tell a pause in the
// last frames from a real end (and an end can park a frame short of duration),
// so the DidPlayToEndTime notification records the item's playhead on the item.
static const void *kPiPPlayedToEndTimeKey = &kPiPPlayedToEndTimeKey;

static void PiPNoteItemPlayedToEnd(AVPlayerItem *item) {
    if (!item) return;
    objc_setAssociatedObject(item, kPiPPlayedToEndTimeKey,
                             [NSValue valueWithCMTime:item.currentTime],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Drops the end mark. Called on any time jump (AVPlayerItemTimeJumpedNotification)
// so a replay, loop seek or scrub can't leave a stale mark behind that a later
// scrub back to the old end time would match.
static void PiPClearItemPlayedToEnd(AVPlayerItem *item) {
    if (!item) return;
    objc_setAssociatedObject(item, kPiPPlayedToEndTimeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// YES only while paused with the playhead exactly where the end notification
// left it. Any time jump drops the mark (see PiPClearItemPlayedToEnd), so only
// an item that reached its end by playing and hasn't been moved since keeps
// it; the time compare stays as a second guard and clears a stale mark here.
static BOOL PiPPlayerPlayedToEndAndParked(AVPlayer *player) {
    if (!player || player.rate != 0) return NO;
    AVPlayerItem *item = player.currentItem;
    NSValue *mark = item ? objc_getAssociatedObject(item, kPiPPlayedToEndTimeKey) : nil;
    if (!mark) return NO;
    if (CMTimeCompare(item.currentTime, mark.CMTimeValue) == 0) return YES;
    PiPClearItemPlayedToEnd(item);
    return NO;
}

// =============================================================================
// MARK: - Window / views
// =============================================================================

// Passthrough window: only touches inside the floating card are consumed;
// everything else falls through to Apollo's own windows. Returning consistent
// results also satisfies iOS 18's double hit-test per UIEvent.
@interface ApolloPiPWindow : UIWindow
@property (nonatomic, weak) UIView *interactiveView;
@end

@implementation ApolloPiPWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit) return nil;
    UIView *card = self.interactiveView;
    if (card && !card.hidden && (hit == card || [hit isDescendantOfView:card])) {
        return hit;
    }
    return nil;
}

// Never become the key window. The status-bar "scroll to top" tap searches
// ONLY the key window's registered scroll-to-top views (UIKit:
// _UIScrollsToTopInitiatorView.touchesEnded → -[UIApplication
// _keyWindowForScreen:] → -[UIWindow _scrollToTopViewsUnderScreenPointIfNecessary:]
// — it never falls through to other windows). UIKit promotes a window to key
// when the user touches it (gated on -canBecomeKeyWindow at UIWindow
// makeKeyWindow), so once the user tapped/dragged the floating card this
// full-screen overlay — which registers no scroll views — became key and
// Apollo's feed/comments silently stopped scrolling to top. Declining key
// keeps Apollo's window key; touch delivery, the overlay buttons, and the
// card gestures are all hit-test/tracking based and do not need key status
// (the card hosts no text input / first responder).
- (BOOL)canBecomeKeyWindow {
    return NO;
}
@end

@interface ApolloPiPRootViewController : UIViewController
@property (nonatomic, copy) void (^onTransitionToSize)(void);
@end

@implementation ApolloPiPRootViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
}
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    __weak __typeof(self) weakSelf = self;
    [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        if (weakSelf.onTransitionToSize) weakSelf.onTransitionToSize();
    }];
}
@end

@interface ApolloPiPPlayerView : UIView
@property (nonatomic, readonly) AVPlayerLayer *playerLayer;
@end

@implementation ApolloPiPPlayerView
+ (Class)layerClass { return [AVPlayerLayer class]; }
- (AVPlayerLayer *)playerLayer { return (AVPlayerLayer *)self.layer; }
@end

// Controls overlay that re-lays-out its buttons whenever its bounds change
// (pinch, double-tap resize, rotation — including mid-animation frames).
// Explicit layout rather than autoresizing masks: masks distribute size deltas
// by each view's creation-time margins, which would push the asymmetric skip
// buttons off-center into the corner buttons at other card sizes.
@interface ApolloPiPOverlayView : UIView
@property (nonatomic, copy) void (^onLayout)(void);
@end

@implementation ApolloPiPOverlayView
- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.onLayout) self.onLayout();
}
@end

// =============================================================================
// MARK: - Controller
// =============================================================================

static void *kPiPRateContext = &kPiPRateContext;
static void *kPiPMutedContext = &kPiPMutedContext;
static void *kPiPReadyContext = &kPiPReadyContext;
static void *kPiPTimeControlContext = &kPiPTimeControlContext;

static const CGFloat kPiPMinWidth = 150.0;
static const CGFloat kPiPEdgeMargin = 10.0;
// Default/large card footprints are defined by AREA, not width: a fixed width
// fraction makes a portrait video balloon to most of the screen (its height =
// width / aspect). We instead pick a target area calibrated so a 16:9 video
// lands at ~half the screen width, then preserve that area across any aspect
// ratio — landscape stays wide-and-short, portrait stays narrow-and-tall with
// the SAME on-screen footprint. These constants express the calibration as the
// landscape (16:9) width fraction the area corresponds to.
static const CGFloat kPiPDefaultLandscapeWidthFraction = 0.5; // spawn size
static const CGFloat kPiPLargeLandscapeWidthFraction = 0.82;  // double-tap "zoom"
static const CGFloat kPiPReferenceAspect = 16.0 / 9.0;        // calibration aspect
static const CGFloat kPiPStashVisibleWidth = 18.0; // sliver left on screen while stashed
// Below this release speed (pt/s) the card stays exactly where the finger
// left it — no momentum, no drift.
static const CGFloat kPiPFlingVelocityThreshold = 250.0;
// A stash requires a decisive horizontal fling at least this fast.
static const CGFloat kPiPStashVelocityThreshold = 300.0;
static const NSTimeInterval kPiPControlsAutoHideDelay = 3.0;

@interface ApolloPiPController : NSObject <UIGestureRecognizerDelegate>

// Ownership state
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) AVPlayerItem *playerItem;   // keeps item alive for non-shareable
@property (nonatomic, weak) id richMediaNode;
@property (nonatomic, weak) id videoNode;
@property (nonatomic, strong) id link;                    // RDKLink, for same-post detection
// YES when the taken-over video is NON-shareable (compact mode): its player is
// not shared with a feed cell, so it can never be reclaimed/restored into the
// feed. Captured at takeover because videoNode is weak and may be gone by the
// time we return to the feed.
@property (nonatomic, assign) BOOL ownedNonShareable;
@property (nonatomic, assign) BOOL active;
@property (nonatomic, assign) BOOL restoring;
@property (nonatomic, assign) NSUInteger generation;      // invalidates stale async blocks
// Record of the LATEST decision about the card's playback and sound, so the
// deferred repairs (the fullscreen hand-off fixup, the mute safety net) apply
// what was decided last instead of skipping when something changed.
// Bumped by every recorded decision (-recordPlayDecision: / -recordSoundDecision:).
@property (nonatomic, assign) NSUInteger decisionClock;
// Clock value of the latest play/pause decision (a play or pause tap, the
// conflict rule pausing the card); 0 = none. latestPlayDecisionIsPlay is its value.
@property (nonatomic, assign) NSUInteger playDecisionAt;
@property (nonatomic, assign) BOOL latestPlayDecisionIsPlay;
// Clock value of the latest sound decision (the speaker tap, a play that takes
// the sound back, the session-back mute, another video taking the sound); 0 =
// none. latestSoundDecisionIsAudible is its value.
@property (nonatomic, assign) NSUInteger soundDecisionAt;
@property (nonatomic, assign) BOOL latestSoundDecisionIsAudible;
// Bumped when the app backgrounds or the card loses its audio session: every
// pending repair ends (System PiP or the user owns playback from there).
@property (nonatomic, assign) NSUInteger handoffRepairEpoch;
@property (nonatomic, assign) BOOL resumeOnForeground;
// YES once this PiP session has played audibly (it claimed the Playback audio
// session at some point) — closing must hand the session back even if the
// user muted the card just before closing.
@property (nonatomic, assign) BOOL sessionClaimedAudibly;
// YES from -restoreInline until the teardown it leads to: the card is handing
// its video back to its inline home, not closing. The teardown reads and
// clears it — a comments-origin close gives the header its sound per
// "Unmute Videos in Comments", a hand-back has already settled it.
@property (nonatomic, assign) BOOL handingBack;
// YES for the teardown "When Another Video Gets Sound" → Close PiP performs
// (ApolloPiP_YieldAudioToPlayer): another video has the sound, so a
// comments-origin card's header must not get it too. Read and cleared there.
@property (nonatomic, assign) BOOL closingForOtherVideo;
// YES for a teardown that hands the card's video to another owner rather than
// closing it: the fullscreen viewer adopted the card's own player, or the
// viewer re-opened the card's post (fullscreen wins). The new owner decides
// the sound, so neither the comments-header close routing nor the feed
// re-apply runs. Read and cleared by the teardown.
@property (nonatomic, assign) BOOL handingToOtherOwner;
// YES for a close (X) over the card's still-visible feed home (closeTapped,
// keep-playing, not comments-origin): the teardown re-applies "Unmute Videos
// in Feed" to that feed on the next turn even when the card never held the
// sound (then no release would). Read and cleared by the teardown.
@property (nonatomic, assign) BOOL closedOverFeedHome;
// The card stopped making sound for a non-transient reason (the user muted or
// paused it, or the audio session was interrupted / lost): the next "stopped
// holding" report releases at once instead of waiting out the 0.3 s loop-end
// debounce. Cleared by every claim and by the release it triggers.
@property (nonatomic, assign) BOOL explicitSoundStop;
// Bumped by every -noteExplicitSoundStop:; its 1 s expiry clears the mark only
// while its token is still the newest, so a stale timer cannot clear a newer
// mark.
@property (nonatomic, assign) NSUInteger explicitStopToken;
// The card lost its audio session (an interruption began, or media services
// were lost). It does not hold the sound, whatever its player's rate and muted
// read at that instant (-cardHoldsSound). Cleared by the user's play or unmute
// on the card (which re-claims the session), by the interruption ending, and
// by teardown.
@property (nonatomic, assign) BOOL sessionLost;
// YES when this card holds GIF content — silent inline content with no audio
// track. Such a card must never claim the Playback session audibly (it would
// interrupt the user's music for a silent GIF) nor block Apollo's Ambient
// downgrade; the mute button is hidden for it too.
@property (nonatomic, assign) BOOL cardIsGifContent;
// Where the card's video came from: the comments scroll-away (Comments), the feed long-press (Feed), or the
// fullscreen button (Fullscreen for an owned player; a shared player takes
// the screen the viewer was presented over). Set at every takeover.
@property (nonatomic, assign) ApolloPiPCardOrigin cardOrigin;
// The last "holds the sound" state reported to ApolloVideoUnmute (claim /
// release). A release is debounced, so this lags -cardHoldsSound by up to
// 0.3 s when the card stops holding it — a looping card passes through rate 0
// at the end of every loop and must not hand the feed its sound for a moment.
@property (nonatomic, assign) BOOL lastReportedHoldsSound;
// Bumped by every debounced release that -noteSoundHoldingChanged schedules;
// a pending release acts only while its token is still the newest.
@property (nonatomic, assign) NSUInteger releaseToken;
// "When Another Video Gets Sound" = PiP Keeps Sound: a deliberate request
// (a speaker tap on another video, or another video opened fullscreen) paused
// the card and gave that video the sound. Play on the card takes it back
// (-playPauseTapped). Cleared by teardown and by the card's mute button.
@property (nonatomic, assign) BOOL pausedForOtherVideo;
// A fullscreen viewer of a DIFFERENT post is opening (MediaPageViewController
// viewWillAppear:). The conflict decision waits for the viewer's player
// (MediaViewerController viewDidLayoutSubviews): a viewer that adopts the
// card's own player is not "another video".
@property (nonatomic, assign) BOOL viewerDecisionPending;
// -cardHoldsSound when that viewer started opening, before Apollo's
// fullscreen unmute could mute the card through activeAudioPlayer.
@property (nonatomic, assign) BOOL soundHeldWhenViewerOpened;
// The video the card last gave the sound to without closing (MuteCard /
// PauseCard): a feed video, a comments header the user tapped, or a fullscreen
// viewer's player. When the card takes the sound back
// (-unmuteCardClaimingSession) it goes quiet, so only one video is ever
// audible. Weak: a closed viewer's player must not be kept alive for this.
@property (nonatomic, weak) AVPlayer *yieldedToPlayer;

// UI
@property (nonatomic, strong) ApolloPiPWindow *window;
@property (nonatomic, strong) ApolloPiPRootViewController *rootViewController;
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) ApolloPiPPlayerView *playerView;
@property (nonatomic, strong) ApolloPiPOverlayView *controlsOverlay;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UIButton *muteButton;
@property (nonatomic, strong) UIButton *closeButton;
// Contextual entry point (settings IA): gear beside the close button opening
// the Picture-in-Picture settings screen via the route registry.
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UIButton *youTubeButton; // YouTube videos only
// Optional overlay extras (settings-gated): skip back/ahead by sPiPSkipSeconds,
// plus a read-only progress strip along the bottom edge.
@property (nonatomic, strong) UIButton *skipBackButton;
@property (nonatomic, strong) UIButton *skipForwardButton;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, assign) CGFloat progressFraction;  // last computed fill fraction
@property (nonatomic, strong) NSTimer *controlsTimer;
@property (nonatomic, strong) UIViewPropertyAnimator *animator;
@property (nonatomic, assign) CGFloat aspectRatio;        // width / height
@property (nonatomic, assign) BOOL cardRevealed;
@property (nonatomic, assign) BOOL observingPlayer;
@property (nonatomic, strong) AVPlayer *observedPlayer;   // KVO removal safety
@property (nonatomic, strong) id timeObserverToken;       // periodic progress ticks

// Edge stash (native-PiP-style "swipe off the side to hide")
@property (nonatomic, assign) NSInteger stashedSide;      // 0 = docked, -1 = left edge, +1 = right edge
@property (nonatomic, strong) UIImageView *stashHandle;   // chevron tab shown while stashed

// Native (system) PiP — on the floating card's layer while PiP is active
@property (nonatomic, strong) AVPictureInPictureController *nativePiP;
// Native (system) PiP — armed on Apollo's INLINE player layer while an
// eligible video plays on screen (no floating card), so swiping to the home
// screen hands the inline video to system PiP too.
@property (nonatomic, strong) AVPictureInPictureController *inlineNativePiP;
@property (nonatomic, weak) AVPlayer *inlineNativePlayer;
@property (nonatomic, weak) id inlineNativeVideoNode;
// An inline player we paused on backgrounding because System PiP never
// started (avoids a background-audio leak); resumed on foreground.
@property (nonatomic, weak) AVPlayer *backgroundPausedInlinePlayer;
// Whether that player was DELIBERATELY audible when the failsafe paused it —
// captured before the handback resets the session (the live session read in
// PiPPlayerIsDeliberatelyAudible is meaningless afterwards). Gates the
// foreground re-claim: only a deliberately-audible video may retake exclusive
// (non-mixable) audio focus on resume; a silent fresh player reads muted == NO
// and must not (issue #560).
@property (nonatomic, assign) BOOL backgroundPausedInlineWasAudible;
// Set by claimHandoffSessionIfNeeded (resign-time claim); released — with the
// resume cue for any music it paused — once it no longer serves a handoff:
// PiP never started, X-closed from the home screen, or back in the foreground.
// Mutually exclusive with a deliberate-unmute claim (those leave the category
// at Playback, so the handoff claim is skipped).
@property (nonatomic, assign) BOOL handoffSessionClaimed;
// Did the app actually background since the last resign? A Control-Center/
// alert bounce never fires willEnterForeground, so didBecomeActive uses this
// to downgrade a stale handoff flag to an ordinary standing claim.
@property (nonatomic, assign) BOOL enteredBackground;
// Was the session category Playback at controller creation? AVKit latches
// auto-start eligibility at birth: Ambient-born controllers never auto-start
// and must be recreated under a claim (the heals); Playback-born ones stay
// viable even if the session later dips to Ambient, so the resign-time
// recreate must not destroy them (a resign-born replacement gets no warm-up
// time — possible=0).
@property (nonatomic, assign) BOOL nativePiPBornUnderPlayback;
@property (nonatomic, assign) BOOL inlineNativePiPBornUnderPlayback;
// YES between the inline controller's WillStart and DidStart/failed/stop
// callbacks. In that window the controller is STARTING but
// pictureInPictureActive is still NO. The fullscreen guard in
// armInlineNativePiPForVideoNode:player: reads it so it does not retire the
// controller mid-start (nil-ing its delegate / dropping the strong ref can fail
// the start or leave the PiP that does appear with no delegate); it defers the
// retire instead (inlineNativePiPDisarmWhenIdle). The shared disarm helper does
// not read it: its other callers keep their existing behaviour.
@property (nonatomic, assign) BOOL inlineNativePiPStarting;
// A disarm the fullscreen guard asked for while the inline controller was
// starting or active; carried out when that start fails or the PiP stops, and
// only if fullscreen still owns the player by then.
@property (nonatomic, assign) BOOL inlineNativePiPDisarmWhenIdle;

// YES for a card created from the fullscreen viewer's PiP button. Such a card
// has no inline video-node identity (owned players only) — it floats until
// closed, and the feed back-pop walk must not misread it as stranded.
@property (nonatomic, assign) BOOL cardFromFullscreen;

// Pinned takeover (explicit entry while the video's inline home is ON screen:
// the feed long-press "Picture in Picture" item, or the fullscreen button on
// an adopted shared player). The ordinary visibility handlers hand back the
// moment the home is visible, which would close such a card instantly, so a
// pinned card holds until its home has left the screen once
// (pinnedHomeLeftScreen) — after that, scrolling back restores normally.
// Meanwhile the inline AVPlayerLayer is hidden (Apollo's poster shows through)
// so the video never renders twice; every exit path (restoreInline /
// teardownKeepPlaying:) unpins and unhides it.
@property (nonatomic, assign) BOOL pinned;
@property (nonatomic, assign) BOOL pinnedHomeLeftScreen;
// The scene's size as the home was last judged, and YES while a new one settles
// (-notePinnedHomeOffscreen:).
@property (nonatomic, assign) CGSize pinnedSceneSize;
@property (nonatomic, assign) BOOL pinnedHomeSettling;
// Every inline layer hidden under the card, by a pinned takeover or by a hold
// over a visible home (-holdsVisibleHomeForVideoNode:...). Created on first
// use; -unpin unhides and empties it.
@property (nonatomic, strong) NSHashTable<AVPlayerLayer *> *pinnedHiddenLayers; // weak members
// The same layers grouped by the home video node they were hidden under (weak
// node keys by pointer, weak layer members). A hold or pin hides the node's own
// playerLayer plus any extra layer PiPCollectPlayerLayers finds drawing the
// card's player in that home; a reused cell or an ended hold restores every
// one of them that no longer draws the card's player, not only the node's own
// layer. Layers hidden with no known node (fullscreen shared path) live only in
// pinnedHiddenLayers and come back at -unpin.
@property (nonatomic, strong) NSMapTable<id, NSHashTable<AVPlayerLayer *> *> *hiddenLayersByHome;
// Hide the node's layers drawing the card's player (also called by the back-pop walk
// for a partly visible cell that gets no hold).
- (void)hidePinnedLayersOfVideoNode:(id)videoNode richMediaNode:(id)richMediaNode;
// Return Video to Post: YES while the card holds over a visible home (pinned, or the toggle is OFF), with that
// home's inline layers hidden so Apollo's poster shows. Set by each visible
// event that holds, cleared by the owning handler's offscreen branch, by a
// reused home cell, and by -unpin. A hold is not a hand-back: the card keeps
// the player and its sound state. -closeTapped reads it: closing over a held
// home hands the video back to it still playing.
@property (nonatomic, assign) BOOL homeVisibleUnderCard;
// A picture of the YouTube video in the card while it fades out.
@property (nonatomic, strong) UIView *youTubeStill;
// Where that hold is: the home's nodes (weak; a reused or freed cell must not
// be kept alive) and whether it is a comments header rather than a feed cell.
// Closing over a held feed home uses the feed's close routing whatever the
// card's origin (a comments-origin card held over its feed cell after a
// back-pop goes back to the feed, not to its popped header).
@property (nonatomic, weak) id heldHomeRichMediaNode;
@property (nonatomic, weak) id heldHomeVideoNode;
@property (nonatomic, assign) BOOL heldHomeIsCommentsHeader;

- (void)pinnedTakeOverFromCell:(id)cellNode richMediaNode:(id)richMediaNode
                     videoNode:(id)videoNode player:(AVPlayer *)player
                   inlineLayer:(AVPlayerLayer *)inlineLayer
                        origin:(ApolloPiPCardOrigin)origin;
// The YouTube video playing in a post, scrolled away: the card shows its web view.
- (void)takeOverYouTube:(ApolloYouTubePostPlayer *)player;
- (void)notePinnedHomeOffscreen:(id)videoNode;
// The held home (homeVisibleUnderCard) is no longer visible: clear the hold.
- (void)noteHeldHomeOffscreenForVideoNode:(id)videoNode;
// Active, unmuted, playing and not GIF content.
- (BOOL)cardHoldsSound;
// Report a change of -cardHoldsSound to ApolloVideoUnmute (claim at once,
// release debounced and re-checked; synchronous once the card is gone).
- (void)noteSoundHoldingChanged;
// The card went quiet for a non-transient reason (user mute or pause, session
// interruption or loss): the release skips the loop-end debounce.
- (void)noteExplicitSoundStop:(NSString *)why;
// The card lost its audio session: mark it (-sessionLost) and release the
// hold at once, independent of the player's rate/muted readings.
- (void)noteSessionLost:(NSString *)why;
// The session came back (interruption ended, media services reset): the card
// never takes the sound back on its own — the later owner wins, and only a
// user act (play or unmute on the card) creates a new claim — so a card still
// sounding goes quiet, the lost mark clears, and the real hold state is
// reported. afterMediaReset: a dead player (nil, failed, or a nil/failed item)
// closes the card instead of leaving a card nothing can play.
- (void)resolveSessionReturn:(NSString *)why afterMediaReset:(BOOL)afterMediaReset;
// Pure read: is the card's video deliberately audible right now (unmuted, not
// GIF content, not paused for another video, and either the card claimed the
// session audibly or the session is exclusive Playback)? No side effects.
- (BOOL)cardIsDeliberatelyAudible;
// The card's unmute: exclusive Playback session first, then unmute (shared by
// the mute button and play-takes-the-sound-back).
- (void)unmuteCardClaimingSession;
- (void)unmuteCardClaimingSessionAboutToPlay:(BOOL)aboutToPlay;
// "Unmute When Opened" right after a takeover (scroll-away: explicitEntry NO;
// long-press: YES). Automatic, so it never writes the feed's Remember memory.
// The fullscreen button applies the setting through its fixup instead.
- (void)unmuteOnOpenIfWantedForExplicitEntry:(BOOL)explicitEntry;
// Safety net after muting a playing card: if anything (an interruption, mute
// dance stragglers) pauses it ~150 ms later, resume it.
- (void)resumeIfPausedShortlyAfterMute;
- (void)recordPlayDecision:(BOOL)play;
- (void)recordSoundDecision:(BOOL)audible;
// YES when the card stays up over this visible home video (policy:
// ApolloPiPShouldHoldOverVisibleHome); hides the home's layers and records the
// hold. NO means the caller hands the video back.
- (BOOL)holdsVisibleHomeForVideoNode:(id)videoNode richMediaNode:(id)richMediaNode
                    inCommentsHeader:(BOOL)inCommentsHeader;
- (void)releasePinnedLayerOfVideoNode:(id)videoNode;
- (void)holdHomeShowingLayer:(__weak AVPlayerLayer *)weakLayer
                  generation:(NSUInteger)generation attempts:(NSUInteger)attempts;
// The card's clip reached its end: replay it when no cell is left to loop it.
- (void)replayEndedItemIfCellIsGone:(AVPlayerItem *)item;
// Hide a layer under the card, recorded under homeVideoNode when one is known.
- (void)hidePinnedInlineLayer:(AVPlayerLayer *)layer home:(id)homeVideoNode;
// Unhide every layer hidden under this home that no longer draws the card's
// player. Returns how many came back.
- (NSUInteger)restoreStaleLayersOfHome:(id)homeVideoNode includeDetached:(BOOL)includeDetached;

@end

@implementation ApolloPiPController

// Returns the singleton WITHOUT creating it — used by the hot-path predicates
// so an untouched feature costs one nil check.
static ApolloPiPController *sPiPSharedController = nil;

// A card that stopped another app's audio gave the sound to a fullscreen video
// without handing the session back. Apollo hands it back when the viewer closes,
// but only if the viewer's video had sound (its mute dance); after a muted one
// the user's music stayed off with nothing playing.
static BOOL sPiPSessionOwedAfterViewer = NO;

// The card gives the sound up to a fullscreen viewer: the session is the
// viewer's now, so this card's close must not take it down to Ambient.
static void PiPLeaveSessionToViewer(ApolloPiPController *controller) {
    if (controller.sessionClaimedAudibly) sPiPSessionOwedAfterViewer = YES;
    controller.sessionClaimedAudibly = NO;
}

// The fullscreen viewer closed (MediaPageViewController viewDidDisappear:).
// Waits for Apollo's mute dance (T+100ms) and the fullscreen button's hand-off
// (T+250ms), then hands the session back unless something has the sound.
static void PiPHandBackSessionAfterViewer(void) {
    if (!sPiPSessionOwedAfterViewer) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!sPiPSessionOwedAfterViewer) return;
        sPiPSessionOwedAfterViewer = NO;
        ApolloPiPController *controller = sPiPSharedController;
        // Sound again: whoever has it hands the session back when it ends.
        if ((controller.active && [controller cardIsDeliberatelyAudible])
            || ApolloVideoUnmute_ProtectsAudioSession()) return;
        ApolloLog(@"[PiP] Fullscreen closed and nothing has the sound — handing the audio session back (Ambient, inactive)");
        BOOL cardPlaying = controller.active && controller.player.rate != 0;
        AVAudioSession *session = [AVAudioSession sharedInstance];
        [session setCategory:AVAudioSessionCategoryAmbient error:nil];
        [session setActive:NO
               withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                     error:nil];
        // Deactivating can pause what still plays, as for the card's mute button.
        if (cardPlaying) [controller resumeIfPausedShortlyAfterMute];
    });
}

// Set while PiP itself hands the audio session back (Ambient + deactivate):
// ApolloPiP_ShouldBlockAudioSessionDowngrade consults this, and without the
// bypass the ApolloVideoUnmute blocking hooks would swallow our own downgrade
// — e.g. the card background failsafe hands back while the card is still
// active, which the predicate's first clause would otherwise block.
static BOOL sPiPSessionHandbackInProgress = NO;

+ (instancetype)sharedController {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sPiPSharedController = [[ApolloPiPController alloc] init];
    });
    return sPiPSharedController;
}

- (instancetype)init {
    if ((self = [super init])) {
        _aspectRatio = 16.0 / 9.0;

        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        __weak __typeof(self) weakSelf = self;
        [center addObserverForName:UIApplicationWillResignActiveNotification object:nil
                             queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            [weakSelf claimHandoffSessionIfNeeded];
        }];
        [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil
                             queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            [weakSelf handleDidEnterBackground];
        }];
        [center addObserverForName:UIApplicationWillEnterForegroundNotification object:nil
                             queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            [weakSelf handleWillEnterForeground];
        }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                             queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            [weakSelf handleDidBecomeActive];
        }];
        // Losing the audio session (an interruption beginning, or media
        // services lost) silences the card for real: its release must not
        // wait out the loop-end debounce. The release itself follows from the
        // player's rate/muted state (immediately if it is already quiet).
        [center addObserverForName:AVAudioSessionInterruptionNotification object:nil
                             queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            ApolloPiPController *strongSelf = weakSelf;
            if (!strongSelf) return;
            NSNumber *type = note.userInfo[AVAudioSessionInterruptionTypeKey];
            if (type.unsignedIntegerValue == AVAudioSessionInterruptionTypeBegan) {
                [strongSelf noteSessionLost:@"audio session interrupted"];
            } else {
                // Interruption over: a card still sounding goes quiet, so it
                // never resumes audible over a video that took the sound.
                [strongSelf resolveSessionReturn:@"interruption ended" afterMediaReset:NO];
            }
        }];
        [center addObserverForName:AVAudioSessionMediaServicesWereLostNotification object:nil
                             queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            [weakSelf noteSessionLost:@"media services lost"];
        }];
        // Media services came back: same resolution, or the lost mark would
        // stick for the card's lifetime. The player may be dead after a reset;
        // then the card closes (-resolveSessionReturn:afterMediaReset:).
        [center addObserverForName:AVAudioSessionMediaServicesWereResetNotification object:nil
                             queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            [weakSelf resolveSessionReturn:@"media services reset" afterMediaReset:YES];
        }];
        [center addObserverForName:ApolloPictureInPictureChangedNotification object:nil
                             queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            __typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            // The mini-player and native PiP are independently togglable.
            if (!sPiPEnabled && strongSelf.active) {
                ApolloLog(@"[PiP] Mini-player disabled in settings — closing active PiP");
                [strongSelf teardownKeepPlaying:NO];
            }
            if (!sPiPNativeEnabled) {
                [strongSelf destroyNativePiP];
                [strongSelf disarmInlineNativePiPIfIdle];
            } else if (strongSelf.active) {
                [strongSelf setupNativePiP];
            }
            // (Enabling native PiP with an inline video on screen re-arms on
            // the next scroll tick via the visibility handler.)

            // Re-evaluate an inline-armed (not-yet-handed-off) controller against
            // the possibly-changed activation mode — switching away from "All
            // Videos & GIFs" must disarm a GIF that armed inline System PiP, or
            // it would still hand off on background. No visibility event fires on
            // a settings change, so the visibility-handler disarm can't catch it.
            if (sPiPNativeEnabled && strongSelf.inlineNativePiP
                && !strongSelf.inlineNativePiP.pictureInPictureActive
                && strongSelf.inlineNativePlayer
                && !PiPIsEligibleForInlineNativePiP(strongSelf.inlineNativeVideoNode,
                                                    strongSelf.inlineNativePlayer)) {
                ApolloLog(@"[PiP] Activation mode change made the inline-armed video ineligible — disarming");
                [strongSelf disarmInlineNativePiPIfIdle];
            }

            // Overlay extras (skip buttons / progress bar) toggled while the
            // card's controls are showing: refresh them in place.
            if (strongSelf.active && !strongSelf.controlsOverlay.hidden) {
                [strongSelf syncControlIcons];
            }
        }];
    }
    return self;
}

// =============================================================================
// MARK: Visibility-event entry point
// =============================================================================

// Returns YES when the caller's %orig must be skipped (we own this cell's
// player and Apollo's synchronous play/pause must not run).
- (BOOL)handleVisibilityEventForCell:(id)cellNode
                       richMediaNode:(id)richMediaNode
                               event:(unsigned long long)event {
    if (!richMediaNode) return NO;
    id videoNode = PiPVideoNodeFromRichMedia(richMediaNode);
    if (!videoNode) return NO;

    if (self.active) {
        if (self.restoring) return NO;
        AVPlayer *player = ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode);
        BOOL owned = (player && player == self.player)
                  || (self.videoNode && videoNode == self.videoNode);
        if (!owned) {
            // Same post re-opened with a RECREATED player (compact-mode fresh
            // player, or the shared layer was released while we were away):
            // identity checks fail but the content is ours. Close the stale
            // PiP — otherwise the video displays (and can play audio) twice.
            // Only when the cell actually HAS a player: a home with no player
            // (autoplay off — the header shows a static poster) can't double-
            // display anything, and a fullscreen-initiated card legitimately
            // floats over exactly that cell.
            id cellLink = ApolloObjectIvar(richMediaNode, "link");
            BOOL sameLink = self.link && cellLink
                         && (cellLink == self.link || [cellLink isEqual:self.link]);
            // Fullscreen-origin cards legitimately float over their own post's
            // static poster (autoplay off) — for THEM a playerless same-link
            // cell is fine, and the deferred recheck below covers the fresh
            // player attaching asynchronously. Every other card waits briefly
            // for the header's player, which attaches up to ~500ms after the
            // event with no event of its own: usually it is the card's own
            // shared player (the user tapped into the post), and the video
            // moves into the header. Closing at once instead left that player
            // paused and muted in the post.
            // A header on its way out is not the post being opened again: Back
            // moves the shared player to the feed cell before this header goes
            // away, so a card opened from its fullscreen viewer (no node of its
            // own) sees a playerless header of its post. It floats on.
            if (sameLink && !player && (event == 2 || ApolloVideoUnmute_IsNavigatingBack())) {
                [self releasePinnedLayerOfVideoNode:videoNode];
                return NO;
            }
            if (sameLink && player) {
                [self moveIntoHeaderPlayer:player cell:cellNode richMediaNode:richMediaNode videoNode:videoNode];
            } else if (sameLink && !self.cardFromFullscreen) {
                [self awaitHeaderPlayerForCell:cellNode richMediaNode:richMediaNode];
            } else if (sameLink) {
                [self scheduleSameLinkRecheckForCell:cellNode
                                       richMediaNode:richMediaNode
                                           videoNode:videoNode];
            }
            [self releasePinnedLayerOfVideoNode:videoNode];
            return NO;
        }

        if (PiPIsVideoMidpointVisible(videoNode, cellNode)) {
            // Hold over the visible home: a pinned card until its home has left
            // the screen once (explicit entry — see `pinned`), or any card while
            // Return Video to Post is OFF — but only the card's own header. A
            // different header showing the card's player (the user tapped into
            // the post's comments) is not held: the video moves into it below.
            if ([self holdsVisibleHomeForVideoNode:videoNode richMediaNode:richMediaNode
                                  inCommentsHeader:YES]) {
                return YES;
            }
            // The video's inline home is back on screen — hand back. Apollo's
            // %orig runs after we return NO; its [player play] is harmless.
            // The header adopts the card's sound state first, while the player
            // is still ours (so the PiP hold-back can't decline it).
            BOOL audible = [self prepareHandBackSound];
            ApolloLog(@"[PiP] Handing back to the comments header (audible=%d)", (int)audible);
            ApolloVideoUnmute_HeaderAdoptedPiPVideo(cellNode, richMediaNode, videoNode, audible);
            [self restoreInline];
            return NO;
        }
        [self notePinnedHomeOffscreen:videoNode];
        [self noteHeldHomeOffscreenForVideoNode:videoNode];
        return YES; // still scrolled away: suppress Apollo's pause
    }

    // Either feature keeps this handler live: the in-app mini-player
    // (sPiPEnabled) takes over on scroll-away; System PiP (sPiPNativeEnabled)
    // arms a system-PiP controller on the inline player while it plays. They
    // are independent — only the takeover at the bottom requires sPiPEnabled.
    if (!sPiPEnabled && !sPiPNativeEnabled) return NO;
    if (event == 2) {
        // Cell fully gone: clear tracking — a takeover at this point would
        // pop the card in with no anchor.
        objc_setAssociatedObject(cellNode, kPiPPrevVisibleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (videoNode == self.inlineNativeVideoNode) {
            // Leaving the foreground fires a spurious Invisible event for
            // every visible cell (ASCellNode.didExitVisibleState →
            // handleVisibilityChange — the same churn the mute-dance shield
            // guards). Disarming HERE would destroy the controller at the
            // exact moment iOS evaluates auto-PiP for the home-swipe handoff
            // ("System PiP enabled but nothing happens"). Background churn is
            // distinguished from a REAL disappearance racing the home-swipe
            // (e.g. a flick still decelerating) by geometry: churn leaves the
            // cell where it was (midpoint still visible), a real scroll-away
            // moved it off. Disarm for a real in-comments scroll-away — BUT a
            // back-pop also fires this event while the SAME player is reclaimed
            // onto the feed (and keeps playing); disarming there kills the
            // controller mid-reclaim, so defer to the feed side (which re-arms,
            // and the controller survives the pop intact).
            BOOL backgroundChurn =
                [UIApplication sharedApplication].applicationState != UIApplicationStateActive
                && PiPIsVideoMidpointVisible(videoNode, cellNode);
            BOOL navigatingBack = ApolloVideoUnmute_IsNavigatingBack();
            if (!backgroundChurn && !navigatingBack) {
                [self disarmInlineNativePiPIfIdle];
            } else {
                ApolloLog(@"[PiP] Keeping inline native PiP armed through %@ invisible event",
                          navigatingBack ? @"back-pop" : @"background-churn");
            }
        }
        return NO;
    }
    if (event > 2) {
        // Drag bookkeeping (WillBeginDragging/DidEndDragging): keep the
        // baseline — clearing it here would blind the next real event.
        return NO;
    }

    BOOL visible = PiPIsVideoMidpointVisible(videoNode, cellNode);
    NSNumber *prev = objc_getAssociatedObject(cellNode, kPiPPrevVisibleKey);
    objc_setAssociatedObject(cellNode, kPiPPrevVisibleKey, @(visible), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    AVPlayer *player = ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode);

    // A visible GIF should be playing — GIFs autoplay and loop — but Apollo
    // pauses the comments-header GIF while it's off-screen and doesn't auto-resume
    // it on the way back, leaving it at rate==0 (which blocks both the inline arm
    // and a fresh takeover). Nudge a loaded, visible, paused GIF back to playing.
    // ReadyToPlay is already required here, so the GIF-content test can see a
    // silent v.redd.it clip (Apollo's "GIF" pill) as well as a URL-GIF.
    if (sPiPEnabled && PiPGifsActivated() && visible && !self.active
        && player && player.rate == 0
        && player.currentItem.status == AVPlayerItemStatusReadyToPlay
        && PiPNodeIsGifContent(videoNode, player)) {
        ApolloLog(@"[PiP] Resuming paused visible GIF for re-activation");
        PiPRewindIfStoppedAtEnd(player);
        [player play];
    }

    // System PiP also covers INLINE playback: while an eligible video plays on
    // screen, keep a system PiP controller armed on Apollo's own inline player
    // layer so backgrounding hands it off.
    if (sPiPNativeEnabled && visible) {
        // Unmuted-Only keys on a deliberate unmute, NOT raw player.muted — a
        // fresh comments player reads muted == NO while the user hears silence
        // (Ambient session), and gating on it armed (and session-claimed) videos
        // the user never unmuted (issue #560).
        if (player && player.rate != 0
            && !(sPiPActivationMode == ApolloPiPActivationModeUnmutedOnly
                 && !PiPPlayerIsDeliberatelyAudible(player))
            && PiPIsEligibleForInlineNativePiP(videoNode, player)) {
            [self armInlineNativePiPForVideoNode:videoNode player:player];
        } else if (!player || player.rate == 0) {
            // Fresh navigation: the shared layer/player is adopted (and starts
            // playing) AFTER the cell's first visibility event, and without
            // scrolling no further events arrive — the controller would never
            // arm and a home-swipe would not enter PiP. Retry off-event.
            if (!objc_getAssociatedObject(cellNode, kPiPArmRetryPendingKey)) {
                objc_setAssociatedObject(cellNode, kPiPArmRetryPendingKey, @YES,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                ApolloLog(@"[PiP] Inline arm: player not ready at visibility event — scheduling retries");
                [self retryInlineArmForCell:cellNode videoNode:videoNode attempts:4];
            }
        } else if (videoNode == self.inlineNativeVideoNode) {
            // Playing but no longer eligible (e.g. switched away from "All Videos
            // & GIFs" while this GIF stayed visible) — disarm, mirroring the feed
            // path's arm/disarm symmetry. Otherwise a stale GIF would still hand
            // off to System PiP on background in a mode that excludes GIFs.
            [self disarmInlineNativePiPIfIdle];
        }
    }

    if (!prev || prev.boolValue == visible || visible) return NO;

    // visible → hidden transition: the "about to pause" moment. From here down
    // is in-app mini-player takeover, which requires its own toggle.
    if (!sPiPEnabled) return NO;
    if (!player || player.rate == 0.0f) return NO;
    // "All Videos & GIFs" widens the in-app card to GIFs the strict audio guard
    // otherwise rejects. (The inline System-PiP arm admits GIFs in the same mode
    // via PiPIsEligibleForInlineNativePiP; the feed stays GIF-free because feed
    // GIFs autoplay muted.)
    BOOL gifByURL = PiPNodeURLIsGif(videoNode, player);
    BOOL strictlyEligible = PiPIsEligibleVideo(videoNode, player);
    if (gifByURL || !strictlyEligible) {
        // GIF content: a GIF by origin URL (e.g. a Reddit .gif served as MP4,
        // which is strictly eligible only because its MP4 carries a silent audio
        // track), or a non-strictly-eligible silent inline video — including a
        // v.redd.it post with no audio track, which Apollo itself renders with a
        // "GIF" pill and no mute button. Admit only in the "All Videos & GIFs"
        // activation mode. For the non-URL case require ReadyToPlay so a
        // still-loading audio video (transiently not strictly eligible)
        // re-evaluates on the strict path instead of slipping in here;
        // URL-identified GIFs are reliable pre-load. GIFs bypass Unmuted-Only —
        // no audio to unmute (and no mute button, so "unmuted" is unreachable).
        if (!PiPGifsActivated()) {
            ApolloLog(@"[PiP] Skipping takeover — GIF content (byURL=%d, silent=%d) needs \"All Videos & GIFs\"",
                      (int)gifByURL, (int)!strictlyEligible);
            return NO;
        }
        if (!gifByURL) {
            AVPlayerItem *item = player.currentItem;
            if (!item || item.status != AVPlayerItemStatusReadyToPlay) return NO;
        }
    } else if (sPiPActivationMode == ApolloPiPActivationModeUnmutedOnly
               && !PiPPlayerIsDeliberatelyAudible(player)) {
        // Unmuted-Only governs audio-bearing videos — keyed on a deliberate
        // unmute (see PiPPlayerIsDeliberatelyAudible), not raw player.muted.
        return NO;
    }
    if ([self isInlineNativePiPActive]) return NO; // system PiP owns rendering right now

    [self takeOverFromCell:cellNode richMediaNode:richMediaNode videoNode:videoNode player:player
                    origin:ApolloPiPCardOriginComments];
    // Scroll-away is automatic, not an explicit entry. The claim this may make
    // never enumerates visible cells, and Apollo's mute dance is suppressed
    // for the owned player (didExitVisibleState hook), so it sticks.
    if (self.active && self.player == player) [self unmuteOnOpenIfWantedForExplicitEntry:NO];
    return YES;
}

// The card's post was opened and its header has no player yet. Look for one
// every 0.1 s: the visibility handler then decides as if the event had come
// with the player (the card's own moves into the header, another one closes
// the card). A header still without a player after a second closes the card.
- (void)awaitHeaderPlayerForCell:(id)cellNode richMediaNode:(id)richMediaNode {
    if (!cellNode) return;
    NSNumber *marker = objc_getAssociatedObject(cellNode, kPiPHeaderPlayerWaitKey);
    if (marker && [marker unsignedIntegerValue] == self.generation) return; // already waiting
    objc_setAssociatedObject(cellNode, kPiPHeaderPlayerWaitKey, @(self.generation),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloLog(@"[PiP] The card's own post opened, header has no player yet — waiting for it");
    [self awaitHeaderPlayerForCell:cellNode richMediaNode:richMediaNode
                        generation:self.generation attempts:10];
}

- (void)awaitHeaderPlayerForCell:(__weak id)weakCell richMediaNode:(__weak id)weakRich
                      generation:(NSUInteger)generation attempts:(NSUInteger)attempts {
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __typeof(self) strongSelf = weakSelf;
        id cell = weakCell;
        id rich = weakRich;
        if (!strongSelf || !cell) return;
        BOOL current = strongSelf.active && !strongSelf.restoring && strongSelf.generation == generation;
        // Left again before the player came: the card stays with the user.
        if (current && rich && !ApolloVideoUnmute_IsNavigatingBack()) {
            id videoNode = PiPVideoNodeFromRichMedia(rich); // the node can be recreated
            if (videoNode && ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode)) {
                objc_setAssociatedObject(cell, kPiPHeaderPlayerWaitKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                [strongSelf handleVisibilityEventForCell:cell richMediaNode:rich event:1];
                return;
            }
            if (attempts > 1) {
                [strongSelf awaitHeaderPlayerForCell:cell richMediaNode:rich
                                          generation:generation attempts:attempts - 1];
                return;
            }
            ApolloLog(@"[PiP] The card's own post has no player of its own — closing the card");
            [strongSelf teardownKeepPlaying:NO];
        }
        // Only this generation's marker (see the same-link recheck below).
        NSNumber *marker = objc_getAssociatedObject(cell, kPiPHeaderPlayerWaitKey);
        if (marker && [marker unsignedIntegerValue] == generation) {
            objc_setAssociatedObject(cell, kPiPHeaderPlayerWaitKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    });
}

// The card's own post was opened and its header plays the video with a player
// of its own (always so in compact mode): the video would show twice, so the
// card closes. The new player goes on from the card's spot, with the card's
// sound, as when the card's own player moves into the header. A muted card
// leaves the sound to Unmute Videos in Comments.
- (void)moveIntoHeaderPlayer:(AVPlayer *)fresh cell:(id)cellNode
               richMediaNode:(id)richMediaNode videoNode:(id)videoNode {
    AVPlayer *cardPlayer = self.player;
    CMTime spot = cardPlayer.currentTime;
    BOOL keepsSpot = !self.cardIsGifContent && CMTIME_IS_NUMERIC(spot)
        && !PiPPlayerPlayedToEndAndParked(cardPlayer);
    BOOL audible = [self prepareHandBackSound];
    ApolloLog(@"[PiP] The card's own post opened with a player of its own — closing the card (at %.1fs, audible=%d)",
              keepsSpot ? CMTimeGetSeconds(spot) : 0.0, (int)audible);
    if (audible) self.handingBack = YES; // the header takes the sound just below
    [self teardownKeepPlaying:NO];
    if (keepsSpot) {
        CMTime slack = CMTimeMakeWithSeconds(0.25, NSEC_PER_SEC);
        [fresh seekToTime:spot toleranceBefore:slack toleranceAfter:slack];
    }
    if (audible) ApolloVideoUnmute_HeaderAdoptedPiPVideo(cellNode, richMediaNode, videoNode, YES);
}

// Deferred arm of the same-link stale-card guard above: the cell's fresh
// player attaches asynchronously (no visibility event fires for it), so poll
// a few times and close the card if a DIFFERENT live player starts rendering
// our post. The video node is re-derived from the rich media node at fire
// time — the node itself can be recreated rather than given a player.
- (void)sameLinkRecheckWithRichMediaNode:(__weak id)weakRich attempts:(NSUInteger)attempts
                              generation:(NSUInteger)generation cell:(__weak id)weakCell {
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __typeof(self) strongSelf = weakSelf;
        BOOL done = YES;
        if (strongSelf && strongSelf.active && strongSelf.generation == generation) {
            // Re-verify against CURRENT content — cell reuse can swap the post.
            id cellLink = ApolloObjectIvar(weakRich, "link");
            BOOL sameLink = strongSelf.link && cellLink
                         && (cellLink == strongSelf.link || [cellLink isEqual:strongSelf.link]);
            if (sameLink) {
                id videoNode = PiPVideoNodeFromRichMedia(weakRich);
                AVPlayer *fresh = videoNode ? ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode) : nil;
                // Not while a back-swipe is in flight (a fire mid-gesture must
                // not close a card a cancelled gesture would keep) — retry.
                if (fresh && fresh != strongSelf.player && fresh.rate != 0
                    && !ApolloVideoUnmute_IsNavigatingBack()) {
                    [strongSelf moveIntoHeaderPlayer:fresh cell:weakCell
                                       richMediaNode:weakRich videoNode:videoNode];
                } else if (attempts > 1) {
                    done = NO;
                    [strongSelf sameLinkRecheckWithRichMediaNode:weakRich attempts:attempts - 1
                                                      generation:generation cell:weakCell];
                }
            }
        }
        if (done) {
            id cell = weakCell;
            // Only this generation's marker: a newer card may have scheduled
            // its own recheck on this cell since, and that one owns the marker.
            NSNumber *marker = cell ? objc_getAssociatedObject(cell, kPiPSameLinkRecheckKey) : nil;
            if (marker && [marker unsignedIntegerValue] == generation) {
                objc_setAssociatedObject(cell, kPiPSameLinkRecheckKey, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    });
}

- (void)scheduleSameLinkRecheckForCell:(id)cellNode
                         richMediaNode:(id)richMediaNode
                             videoNode:(id)videoNode {
    if (!cellNode) return;
    // A marker from another card generation is stale (its recheck exited on
    // the generation check and may never have cleared it): schedule anew.
    NSNumber *marker = objc_getAssociatedObject(cellNode, kPiPSameLinkRecheckKey);
    if (marker && [marker unsignedIntegerValue] == self.generation) return;
    if (marker) {
        ApolloLog(@"[PiP] Same-link recheck marker from card generation %lu on this cell is stale (card is %lu) — scheduling anew",
                  (unsigned long)[marker unsignedIntegerValue], (unsigned long)self.generation);
    }
    objc_setAssociatedObject(cellNode, kPiPSameLinkRecheckKey, @(self.generation),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self sameLinkRecheckWithRichMediaNode:richMediaNode attempts:12
                                generation:self.generation cell:cellNode];
}

// =============================================================================
// MARK: Takeover / restore / teardown
// =============================================================================

- (void)takeOverFromCell:(id)cellNode richMediaNode:(id)richMediaNode
               videoNode:(id)videoNode player:(AVPlayer *)player
                  origin:(ApolloPiPCardOrigin)origin {
    if (self.active) {
        ApolloLog(@"[PiP] New takeover while active — closing previous PiP");
        [self teardownKeepPlaying:NO];
    }

    self.generation++;
    // After the previous card's teardown, which may still read its origin.
    self.cardOrigin = origin;
    self.player = player;
    self.playerItem = player.currentItem;
    self.richMediaNode = richMediaNode;
    self.videoNode = videoNode;
    self.link = ApolloObjectIvar(richMediaNode, "link");
    self.ownedNonShareable = !PiPNodeIsShareable(videoNode);
    // GIF content (always loops, no audio session, no mute button): a GIF by
    // origin URL — incl. a Reddit .gif served as MP4 that carries a silent audio
    // track and would otherwise read as a video — or a non-strictly-eligible
    // silent inline video, incl. a v.redd.it post with no audio track. Real
    // v.redd.it/Streamable videos (audio present) stay non-GIF.
    self.cardIsGifContent = PiPNodeIsGifContent(videoNode, player);
    self.cardFromFullscreen = NO; // fullscreen resolution flips it after takeover
    self.active = YES;
    self.restoring = NO;
    self.resumeOnForeground = NO;
    // Keyed on a deliberate unmute, not raw player.muted: a silent fresh player
    // reads muted == NO, and marking it "claimed audibly" would make teardown
    // downgrade a session the card never really owned.
    self.sessionClaimedAudibly = PiPPlayerIsDeliberatelyAudible(player) && !self.cardIsGifContent;
    // The card took over an already-audible player (e.g. fullscreen's PiP button),
    // so the cell's mute icon has to show unmuted. The Unmute When Opened path
    // returns early for an already-audible player and won't sync it.
    if (self.sessionClaimedAudibly && self.richMediaNode) {
        ApolloVideoUnmute_SyncMuteButtonIcon(self.richMediaNode, NO);
        ApolloLog(@"[PiP] Synced cell mute icon to unmuted for audible takeover (player=%p)", player);
    }

    UIView *videoView = PiPViewForNode(videoNode);
    CGSize videoViewSize = videoView ? videoView.bounds.size : CGSizeZero;

    CGSize presentation = player.currentItem.presentationSize;
    if (presentation.width > 1 && presentation.height > 1) {
        self.aspectRatio = presentation.width / presentation.height;
    } else if (videoViewSize.width > 1 && videoViewSize.height > 1) {
        // Inline view's aspect as fallback until presentationSize is known.
        self.aspectRatio = videoViewSize.width / videoViewSize.height;
    } else {
        self.aspectRatio = 16.0 / 9.0;
    }

    ApolloLog(@"[PiP] Taking over player %p (origin=%@, muted=%d, aspect=%.2f)",
              player, PiPCardOriginName(origin), player.muted, self.aspectRatio);

    [self ensureWindowForAnchorView:videoView];
    [self buildCardIfNeeded];

    self.cardRevealed = NO;
    self.stashedSide = 0;
    self.stashHandle.hidden = YES;
    self.card.hidden = YES;
    [self hideControlsOverlay]; // also cancels a previous video's fill animation
    self.progressFraction = 0;  // don't carry the previous video's fill into a layout pass
    self.playerView.playerLayer.player = player;

    [self installPlayerObservers];

    // Reveal happens on the new layer's readyForDisplay (KVO) so there is no
    // black flash — the inline layer keeps rendering until then because we
    // suppressed Apollo's pause. Safety net in case the KVO never fires.
    NSUInteger generation = self.generation;
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __typeof(self) strongSelf = weakSelf;
        if (strongSelf && strongSelf.active && strongSelf.generation == generation
            && !strongSelf.cardRevealed) {
            ApolloLog(@"[PiP] readyForDisplay timeout — revealing card anyway");
            [strongSelf revealCard];
        }
    });

    if (sPiPNativeEnabled) {
        // The floating card's controller takes over native-PiP duty from the
        // inline one (only one armed controller at a time).
        [self disarmInlineNativePiPIfIdle];
        [self setupNativePiP];
    }

    // A video that was already audible arrives holding the sound: no rate or
    // muted KVO fires for a state the player already had.
    [self noteSoundHoldingChanged];
}

- (void)takeOverYouTube:(ApolloYouTubePostPlayer *)player {
    if (self.active) {
        ApolloLog(@"[PiP] New takeover while active — closing previous PiP");
        [self teardownKeepPlaying:NO];
    }
    self.generation++;
    self.cardOrigin = ApolloPiPCardOriginComments;
    self.player = player;
    self.playerItem = player.currentItem;
    self.link = player.link;
    // No nodes: the post shows its thumbnail meanwhile, and the player itself
    // knows where its post is.
    self.richMediaNode = nil;
    self.videoNode = nil;
    self.ownedNonShareable = NO;
    self.cardIsGifContent = NO;
    self.cardFromFullscreen = NO;
    self.active = YES;
    self.restoring = NO;
    self.resumeOnForeground = NO;
    self.sessionClaimedAudibly = NO;
    self.aspectRatio = player.videoAspect;
    ApolloLog(@"[PiP] Taking over the YouTube video (muted=%d, aspect=%.2f)", player.muted, self.aspectRatio);

    [self ensureWindowForAnchorView:player.videoView];
    [self buildCardIfNeeded];
    self.cardRevealed = NO;
    self.stashedSide = 0;
    self.stashHandle.hidden = YES;
    self.card.hidden = YES;
    [self hideControlsOverlay];
    self.progressFraction = 0;
    self.playerView.playerLayer.player = nil;

    [player cardTookVideo];
    UIView *videoView = player.videoView;
    videoView.frame = self.playerView.bounds;
    videoView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.playerView addSubview:videoView];

    [self installPlayerObservers];
    // System PiP is WebKit's for this video, and it was only ever armed for an
    // inline Reddit video.
    [self disarmInlineNativePiPIfIdle];
    [self revealCard];
    [self noteSoundHoldingChanged];
}

// Explicit-entry takeover while the inline home may be on screen — see the
// `pinned` property. inlineLayer is the layer the player was rendering into
// when its node isn't known (fullscreen shared path); with a videoNode its
// own playerLayer is used.
- (void)pinnedTakeOverFromCell:(id)cellNode richMediaNode:(id)richMediaNode
                     videoNode:(id)videoNode player:(AVPlayer *)player
                   inlineLayer:(AVPlayerLayer *)inlineLayer
                        origin:(ApolloPiPCardOrigin)origin {
    [self takeOverFromCell:cellNode richMediaNode:richMediaNode videoNode:videoNode player:player
                    origin:origin];
    if (!self.active || self.player != player) return;
    self.pinned = YES;
    self.pinnedHomeLeftScreen = NO;
    self.pinnedHomeSettling = NO;
    self.pinnedSceneSize = [self sceneSize];
    if (!self.pinnedHiddenLayers) self.pinnedHiddenLayers = [NSHashTable weakObjectsHashTable];
    [self hidePinnedInlineLayer:inlineLayer home:videoNode];
    [self hidePinnedLayersOfVideoNode:videoNode richMediaNode:richMediaNode];
    PiPApplyHomePoster(videoNode, ApolloObjectIvar(richMediaNode, "link") ?: self.link);
    ApolloLog(@"[PiP] Pinned takeover of player %p (inline layers hidden: %lu)",
              player, (unsigned long)self.pinnedHiddenLayers.count);
    // Diagnostic: confirm nothing (Texture state sync, Apollo's layer sharing)
    // un-hid the layers right after we hid them.
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf.pinned) return;
        for (AVPlayerLayer *layer in strongSelf.pinnedHiddenLayers.allObjects) {
            ApolloLog(@"[PiP] Pinned check: layer %p hidden=%d opacity=%.1f player-match=%d inWindow=%d",
                      layer, layer.hidden, layer.opacity, layer.player == strongSelf.player,
                      layer.superlayer != nil);
        }
    });
}

// Hide the node's own playerLayer plus any other layer drawing our player
// inside the media node (or, without one, the video node's view). Every one is
// recorded under videoNode, so a reused cell gets all of them back.
- (void)hidePinnedLayersOfVideoNode:(id)videoNode richMediaNode:(id)richMediaNode {
    [self hidePinnedInlineLayer:PiPInlinePlayerLayerForVideoNode(videoNode) home:videoNode];
    UIView *root = PiPViewForNode(richMediaNode) ?: PiPViewForNode(videoNode);
    if (!root) return;
    NSMutableArray<AVPlayerLayer *> *found = [NSMutableArray array];
    PiPCollectPlayerLayers(root.layer, self.player, found, 12);
    for (AVPlayerLayer *layer in found) {
        if (![self.pinnedHiddenLayers containsObject:layer]) {
            ApolloLog(@"[PiP] Hiding extra player layer %p under the card (pinned=%d, holding=%d, super=%@, hidden=%d)",
                      layer, (int)self.pinned, (int)self.homeVisibleUnderCard,
                      NSStringFromClass([layer.superlayer class]), layer.hidden);
        }
        [self hidePinnedInlineLayer:layer home:videoNode];
    }
}

- (void)hidePinnedInlineLayer:(AVPlayerLayer *)layer home:(id)homeVideoNode {
    if (!layer || layer == self.playerView.playerLayer) return;
    if (layer.player != self.player) return; // reused for another video
    // A hold over a visible home (toggle OFF) hides layers on a card that was
    // never pinned, so the table may not exist yet.
    if (!self.pinnedHiddenLayers) self.pinnedHiddenLayers = [NSHashTable weakObjectsHashTable];
    if (!layer.hidden || layer.opacity != 0.0f) PiPSetPinnedLayerSuppressed(layer, YES);
    [self.pinnedHiddenLayers addObject:layer];
    if (!homeVideoNode) return;
    if (!self.hiddenLayersByHome) {
        self.hiddenLayersByHome = [[NSMapTable alloc]
            initWithKeyOptions:(NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality)
                  valueOptions:NSPointerFunctionsStrongMemory
                      capacity:4];
    }
    NSHashTable<AVPlayerLayer *> *homeLayers = [self.hiddenLayersByHome objectForKey:homeVideoNode];
    if (!homeLayers) {
        homeLayers = [NSHashTable weakObjectsHashTable];
        [self.hiddenLayersByHome setObject:homeLayers forKey:homeVideoNode];
    }
    [homeLayers addObject:layer];
}

// A layer that still draws the card's player stays hidden (unhiding it would
// show the video twice); the rest come back. includeDetached also restores a
// layer bound to no player: a reused cell does (its layers belong to the new
// video now), an ended hold does not (a detached layer of a home that still
// has the card's video can rebind to it when the cell comes back). Cheap when
// nothing was hidden under this home, so the per-tick callers can run it.
- (NSUInteger)restoreStaleLayersOfHome:(id)homeVideoNode includeDetached:(BOOL)includeDetached {
    if (!homeVideoNode) return 0;
    NSHashTable<AVPlayerLayer *> *homeLayers = [self.hiddenLayersByHome objectForKey:homeVideoNode];
    if (!homeLayers) return 0;
    NSUInteger restored = 0;
    for (AVPlayerLayer *layer in homeLayers.allObjects) {
        if (self.player && layer.player == self.player) continue;
        if (!layer.player && !includeDetached) continue;
        PiPSetPinnedLayerSuppressed(layer, NO);
        [homeLayers removeObject:layer];
        [self.pinnedHiddenLayers removeObject:layer];
        restored++;
    }
    if (homeLayers.allObjects.count == 0) {
        [self.hiddenLayersByHome removeObjectForKey:homeVideoNode];
        // Nothing hidden under this home any more: its poster (if we set one) goes too.
        PiPClearHomePoster(homeVideoNode);
    }
    return restored;
}

// Unhide every layer hidden under the card and drop the pin and the hold.
// Every exit path runs it (-restoreInline, -teardownKeepPlaying:).
- (void)unpin {
    BOOL wasPinned = self.pinned;
    BOOL wasHolding = self.homeVisibleUnderCard;
    self.pinned = NO;
    self.pinnedHomeLeftScreen = NO;
    self.homeVisibleUnderCard = NO;
    self.heldHomeRichMediaNode = nil;
    self.heldHomeVideoNode = nil;
    self.heldHomeIsCommentsHeader = NO;
    // Every per-home layer is also in pinnedHiddenLayers, unhidden below.
    [self.hiddenLayersByHome removeAllObjects];
    PiPClearAllHomePosters();
    // The table alone decides whether there is anything to unhide: a hold with
    // Return Video to Post OFF hides layers on a card that was never pinned.
    if (self.pinnedHiddenLayers.count == 0) return;
    for (AVPlayerLayer *layer in self.pinnedHiddenLayers.allObjects) PiPSetPinnedLayerSuppressed(layer, NO);
    [self.pinnedHiddenLayers removeAllObjects];
    ApolloLog(@"[PiP] Unpinned — inline layers visible again (pinned=%d holding=%d)",
              (int)wasPinned, (int)wasHolding);
}

// Apollo loops a video from its own cell (-[ASVideoNode didPlayToEnd:]). The card
// outlives that cell once the feed is left or rebuilt, and the clip would stop on
// its last frame. The cell's own loop seeks at once, which drops the end mark, so
// a clip still parked there a moment later is the card's to replay.
- (void)replayEndedItemIfCellIsGone:(AVPlayerItem *)item {
    if (!self.active || !item || self.player.currentItem != item
        || ApolloPiP_ShouldSuppressLoopForItem(item)) return;
    NSUInteger generation = self.generation;
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf.active || strongSelf.generation != generation || strongSelf.restoring) return;
        if (strongSelf.pausedForOtherVideo || strongSelf.sessionLost) return;
        if (!PiPPlayerPlayedToEndAndParked(strongSelf.player)) return;
        ApolloLog(@"[PiP] The card's clip ended and no cell looped it (left or rebuilt feed) — replaying it");
        PiPRewindIfStoppedAtEnd(strongSelf.player);
        [strongSelf.player play];
    });
}

// A card pinned from the fullscreen button adopted the shared player and knows
// no home. Hold over the cell or header showing it right away, as its next
// visible event would: until then a comments header is an empty box (no poster),
// the cell's mute icon is stale, and closing the card can't tell that its video
// is on screen. The dismissal may hand the layer back a moment later, hence the
// retries.
- (void)holdHomeShowingLayer:(__weak AVPlayerLayer *)weakLayer
                  generation:(NSUInteger)generation attempts:(NSUInteger)attempts {
    if (!self.active || self.restoring || self.generation != generation) return;
    if (!self.pinned || self.pinnedHomeLeftScreen || self.homeVisibleUnderCard) return; // an event got there first
    AVPlayerLayer *layer = weakLayer;
    id videoNode = ApolloSendObject(layer.superlayer, @selector(asyncdisplaykit_node));
    id richMediaNode = ApolloSendObject(videoNode, @selector(supernode));
    id cellNode = richMediaNode;
    while (cellNode && ![cellNode isKindOfClass:ApolloClassLargePostCellNode]
           && ![cellNode isKindOfClass:ApolloClassRichMediaHeaderCellNode]
           && ![cellNode isKindOfClass:ApolloClassCommentsHeaderCellNode]) {
        cellNode = ApolloSendObject(cellNode, @selector(supernode));
    }
    if (cellNode && PiPVideoNodeFromRichMedia(richMediaNode) == videoNode
        && PiPIsVideoMidpointVisible(videoNode, cellNode)) {
        [self holdsVisibleHomeForVideoNode:videoNode richMediaNode:richMediaNode
                          inCommentsHeader:![cellNode isKindOfClass:ApolloClassLargePostCellNode]];
        return;
    }
    if (attempts <= 1) return;
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf holdHomeShowingLayer:weakLayer generation:generation attempts:attempts - 1];
    });
}

// The scene's size, which changes with a rotation or an iPhone Duo fold.
- (CGSize)sceneSize {
    return self.window.windowScene.coordinateSpace.bounds.size;
}

// The pinned card's home scrolled off screen: from now on a visible home means
// the user scrolled BACK to it, so the ordinary hand-back applies. Ignores
// background churn and back-swipes (their spurious events aren't real scrolls).
- (void)notePinnedHomeOffscreen:(id)videoNode {
    if (!self.pinned || self.pinnedHomeLeftScreen) return;
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;
    if (ApolloVideoUnmute_IsNavigatingBack()) return;
    // Folding an iPhone Duo (or rotating) takes the home out of the window and
    // puts it back in the new layout: no scroll either. Judge it once the new
    // layout is in.
    CGSize size = [self sceneSize];
    if (!CGSizeEqualToSize(size, self.pinnedSceneSize)) {
        ApolloLog(@"[PiP] Pinned card's home left the screen as it changed size (%@ -> %@) — checking again once it settles",
                  NSStringFromCGSize(self.pinnedSceneSize), NSStringFromCGSize(size));
        self.pinnedSceneSize = size;
        self.pinnedHomeSettling = YES;
        NSUInteger generation = self.generation;
        __weak __typeof(self) weakSelf = self;
        __weak id weakVideoNode = videoNode;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            __typeof(self) strongSelf = weakSelf;
            if (!strongSelf.active || strongSelf.generation != generation) return;
            strongSelf.pinnedHomeSettling = NO;
            id settledNode = weakVideoNode;
            if (settledNode && !strongSelf.homeVisibleUnderCard && !PiPIsVideoMidpointVisible(settledNode, nil)) {
                [strongSelf notePinnedHomeOffscreen:settledNode];
            }
        });
        return;
    }
    if (self.pinnedHomeSettling) return;
    self.pinnedHomeLeftScreen = YES;
    ApolloLog(@"[PiP] Pinned card's home left the screen — scroll-back will restore inline");
}

// Return Video to Post. YES while the card must keep floating over this visible home video (a feed cell, or a
// comments header when inCommentsHeader): a pinned card until its home has
// left the screen once, and any card while the toggle is OFF — except a
// comments header that is not the card's own home node, which always takes
// the video (tapping into comments moves it into the header with either
// setting). On YES the home's inline layers are hidden (Apollo's poster shows,
// the video never draws twice) and the hold is recorded for -closeTapped.
// Re-hides on every visible event: ASVideoNode can build a fresh playerLayer
// when the cell re-enters the display range. NO: the caller hands back.
//
// No observer for the toggle: the policy reads sPiPReturnToPost on every
// visible event, so turning it ON mid-hold makes the next event for the held
// home hand the video back; turning it OFF makes the next one
// hold.
- (BOOL)holdsVisibleHomeForVideoNode:(id)videoNode richMediaNode:(id)richMediaNode
                    inCommentsHeader:(BOOL)inCommentsHeader {
    BOOL pinnedHomeStillOnScreen = self.pinned && !self.pinnedHomeLeftScreen;
    // The card's own home node. A shared player pinned from the fullscreen
    // button has no node of its own (it was adopted, not taken from a cell):
    // the comments header it was pinned over is its home, so for a
    // comments-origin card without a node any header showing its player
    // counts as its own. A feed-origin one without a node still gives the
    // video to a header (the user tapped into comments).
    BOOL isCardsOwnHomeNode = self.videoNode ? (videoNode == self.videoNode)
                                             : (self.cardOrigin == ApolloPiPCardOriginComments);
    if (!ApolloPiPShouldHoldOverVisibleHome(sPiPReturnToPost, pinnedHomeStillOnScreen,
                                            inCommentsHeader, isCardsOwnHomeNode)) {
        return NO;
    }
    // The hold moves to another home: the previous one is unheld, so whatever
    // was hidden there and no longer draws the card's player comes back.
    id previousHeld = self.heldHomeVideoNode;
    if (self.homeVisibleUnderCard && previousHeld && previousHeld != videoNode) {
        [self restoreStaleLayersOfHome:previousHeld includeDetached:NO];
        PiPClearHomePoster(previousHeld);
    }
    [self hidePinnedLayersOfVideoNode:videoNode richMediaNode:richMediaNode];
    PiPApplyHomePoster(videoNode, ApolloObjectIvar(richMediaNode, "link") ?: self.link);
    // Log on a new hold only: visibility events arrive on every scroll tick.
    BOOL newHold = !self.homeVisibleUnderCard || previousHeld != videoNode
                || self.heldHomeIsCommentsHeader != inCommentsHeader;
    self.homeVisibleUnderCard = YES;
    self.heldHomeRichMediaNode = richMediaNode;
    self.heldHomeVideoNode = videoNode;
    self.heldHomeIsCommentsHeader = inCommentsHeader;
    if (newHold) {
        ApolloLog(@"[PiP] holding over visible home (returnToPost=%d pinned=%d header=%d own=%d, layers hidden=%lu)",
                  (int)sPiPReturnToPost, (int)pinnedHomeStillOnScreen, (int)inCommentsHeader,
                  (int)isCardsOwnHomeNode, (unsigned long)self.pinnedHiddenLayers.count);
        // The fullscreen PiP path passes no node to the takeover, so the cell's
        // mute icon can only be synced once the card knows its home (here).
        if (richMediaNode && !self.cardIsGifContent && !inCommentsHeader) {
            BOOL cardMuted = !PiPPlayerIsDeliberatelyAudible(self.player);
            ApolloVideoUnmute_SyncMuteButtonIcon(richMediaNode, cardMuted);
            ApolloLog(@"[PiP] Synced held home mute icon to the card (muted=%d)", (int)cardMuted);
        }
    }
    return YES;
}

// The held home's owned video is no longer midpoint-visible (scrolled away, or
// the screen went away). Only the held node clears the hold: another view of
// the same player (a comments header leaving during a back-pop) must not clear
// a hold over the feed cell. Unholding restores every layer hidden under that
// home that now draws another player; one still drawing the card's player, or
// none, stays hidden (the cell may be half on screen, and the card still has
// the video) until a reused cell or -unpin brings it back.
- (void)noteHeldHomeOffscreenForVideoNode:(id)videoNode {
    if (!self.homeVisibleUnderCard) return;
    id held = self.heldHomeVideoNode;
    if (held && held != videoNode) return;
    self.homeVisibleUnderCard = NO;
    self.heldHomeRichMediaNode = nil;
    self.heldHomeVideoNode = nil;
    self.heldHomeIsCommentsHeader = NO;
    NSUInteger restored = [self restoreStaleLayersOfHome:videoNode includeDetached:NO];
    PiPClearHomePoster(videoNode); // the hold ended
    ApolloLog(@"[PiP] Held home left the screen — no longer holding over it (stale layers restored=%lu)",
              (unsigned long)restored);
}

// Hidden layers whose node now shows a different player (cell reuse) must not
// stay hidden for the new video: every layer hidden under that home comes
// back, the node's own playerLayer and any extra one alike. Runs from both
// handlers' not-owned branch, for pinned cards and holds alike, on every tick:
// it returns at once when nothing is hidden.
- (void)releasePinnedLayerOfVideoNode:(id)videoNode {
    if (!videoNode) return;
    if (self.pinnedHiddenLayers.count == 0) {
        // pinnedHiddenLayers holds its layers weakly, so Texture may have
        // discarded them while keeping and reusing this node for another post.
        // The poster we set on it would then outlive the hold and show the
        // previous post's preview. Cheap gate first: with no poster nodes this
        // still returns at once on every tick.
        if (sPiPHomePosterNodes.count == 0 || ![sPiPHomePosterNodes containsObject:videoNode]) return;
        AVPlayerLayer *posterLayer = PiPInlinePlayerLayerForVideoNode(videoNode);
        if (posterLayer && self.player && posterLayer.player == self.player) return; // still the card's video
        PiPClearHomePoster(videoNode);
        ApolloLog(@"[PiP] Reused node no longer shows the card's player and nothing is hidden — cleared its stale header poster");
        return;
    }
    AVPlayerLayer *ownLayer = PiPInlinePlayerLayerForVideoNode(videoNode);
    if (ownLayer && self.player && ownLayer.player == self.player) {
        // Still the card's home by its canonical layer, but an extra layer
        // hidden under it may have been rebound to another player since: that
        // one draws a different video now and must come back. Detached and
        // card-player layers stay hidden (the home still has the card's video).
        NSUInteger reboundRestored = [self restoreStaleLayersOfHome:videoNode includeDetached:NO];
        if (reboundRestored > 0) {
            ApolloLog(@"[PiP] Card's home still shows its player — unhiding %lu extra layer(s) rebound to another player",
                      (unsigned long)reboundRestored);
        }
        return;
    }
    NSUInteger restored = [self restoreStaleLayersOfHome:videoNode includeDetached:YES];
    PiPClearHomePoster(videoNode); // reused for another video
    // The node's own layer hidden without a recorded home (the fullscreen
    // shared path passes the layer alone).
    if (ownLayer && [self.pinnedHiddenLayers containsObject:ownLayer]) {
        PiPSetPinnedLayerSuppressed(ownLayer, NO);
        [self.pinnedHiddenLayers removeObject:ownLayer];
        restored++;
    }
    // That node was the held home: it shows another video now, so the card
    // no longer floats over its home.
    BOOL wasHeldHome = self.homeVisibleUnderCard && self.heldHomeVideoNode == videoNode;
    if (wasHeldHome) {
        self.homeVisibleUnderCard = NO;
        self.heldHomeRichMediaNode = nil;
        self.heldHomeVideoNode = nil;
        self.heldHomeIsCommentsHeader = NO;
    }
    if (restored == 0 && !wasHeldHome) return;
    ApolloLog(@"[PiP] Reused cell no longer shows the card's player — unhiding its layers (restored=%lu pinned=%d heldHome=%d)",
              (unsigned long)restored, (int)self.pinned, (int)wasHeldHome);
}

// Whether the card's video is deliberately audible right now — not raw
// player.muted, which reads NO for a fresh player Apollo's Ambient session
// keeps silent (see PiPPlayerIsDeliberatelyAudible). A GIF card never is, and
// neither is a card paused for another video (that video has the sound and
// the exclusive session, which would otherwise read as the card's). Pure:
// the hand-back and the close both read it; only the hand-back acts on it.
- (BOOL)cardIsDeliberatelyAudible {
    AVPlayer *player = self.player;
    return player && !player.muted && !self.cardIsGifContent && !self.pausedForOtherVideo
        && (self.sessionClaimedAudibly || PiPPlayerIsDeliberatelyAudible(player));
}

// Read just before a hand-back (-restoreInline from a scroll-back or the feed
// reappearing): -cardIsDeliberatelyAudible. When it is, the inline home that
// adopts it keeps the Playback session, so the card must not hand the session
// back to Ambient on the way out: sessionClaimedAudibly is cleared here.
// A card left paused while another app plays (-handleWillEnterForeground) goes
// back muted: scrolling to its post must not stop that app's audio.
- (BOOL)prepareHandBackSound {
    BOOL audible = [self cardIsDeliberatelyAudible];
    if (audible && self.player.rate == 0 && PiPOtherAppIsPlayingAudio()) {
        ApolloLog(@"[PiP] Hand-back of a paused card while another app plays audio — muted");
        return NO;
    }
    if (audible) self.sessionClaimedAudibly = NO;
    return audible;
}

- (void)restoreInline {
    if (!self.active || self.restoring) return;
    // Read and cleared by the teardown this leads to (directly or after the
    // fade): a hand-back, not a close.
    self.handingBack = YES;
    [self unpin];

    ApolloLog(@"[PiP] Restoring inline (fade out)");

    // If the clip ran out while the card presented it (Loop off), rewind now —
    // synchronously, before we return to Apollo's visibility handler, whose
    // [player play] would otherwise no-op on the at-end item and leave the
    // inline video frozen on its last frame.
    PiPRewindIfStoppedAtEnd(self.player);

    if (!self.cardRevealed) {
        [self teardownKeepPlaying:YES];
        return;
    }

    self.restoring = YES;
    [self cancelAnimator];
    [self hideControlsOverlay];
    // Touches must not reach the card while restoring: a gesture would cancel
    // this animator, its completion (the ONLY path to teardown) would be
    // skipped, and the state machine would wedge in active+restoring forever.
    // (Gesture handlers also early-out on restoring as a second line of
    // defense.)
    self.card.userInteractionEnabled = NO;

    // A YouTube video is one web view: it goes back to its post now, and the
    // card fades out over a still of it.
    ApolloYouTubePostPlayer *youTube = PiPYouTubePlayer(self.player);
    if (youTube) {
        UIView *still = [self.playerView snapshotViewAfterScreenUpdates:NO];
        still.frame = self.playerView.bounds;
        if (still) [self.playerView addSubview:still];
        self.youTubeStill = still;
        [youTube cardReleasedVideoReturningToPost:YES];
    }

    // Simple fade — the inline video has been rendering the same frames all
    // along, so the card just dissolves away.
    __weak __typeof(self) weakSelf = self;
    UIViewPropertyAnimator *animator =
        [[UIViewPropertyAnimator alloc] initWithDuration:0.2
                                                   curve:UIViewAnimationCurveEaseOut
                                              animations:^{
            weakSelf.card.alpha = 0.0;
        }];
    [animator addCompletion:^(UIViewAnimatingPosition finalPosition) {
        [weakSelf teardownKeepPlaying:YES];
    }];
    self.animator = animator;
    [animator startAnimation];
}

// Tear down the floating UI. keepPlaying=YES hands the (still playing) player
// back to Apollo's inline machinery untouched; keepPlaying=NO applies the
// state Apollo expects for a scrolled-away video: paused + muted + Ambient.
- (void)teardownKeepPlaying:(BOOL)keepPlaying {
    AVPlayer *player = self.player;
    // A card pinned from the fullscreen button over a comments header has no
    // node of its own; the header it is held over stands in, so its sound and
    // mute icon are settled too. Read before -unpin drops the hold.
    id richMediaNode = self.richMediaNode ?: (self.heldHomeIsCommentsHeader ? self.heldHomeRichMediaNode : nil);
    // The card's post, for the comments-origin close below: richMediaNode is
    // weak and can be gone by now, and self.link is cleared further down.
    id cardLink = self.link;
    BOOL sessionWasClaimed = self.sessionClaimedAudibly;
    BOOL wasGifContent = self.cardIsGifContent;
    // For the comments-origin close below: where the card came from, whether
    // this is a hand-back (-restoreInline) rather than a close, and the card's
    // mute state before this teardown mutes it.
    BOOL wasActive = self.active;
    ApolloPiPCardOrigin origin = self.cardOrigin;
    BOOL handingBack = self.handingBack;
    self.handingBack = NO;
    BOOL closingForOtherVideo = self.closingForOtherVideo;
    self.closingForOtherVideo = NO;
    BOOL handingToOtherOwner = self.handingToOtherOwner;
    self.handingToOtherOwner = NO;
    BOOL closedOverFeedHome = self.closedOverFeedHome;
    self.closedOverFeedHome = NO;
    // "Muted" for the header's Remember rule means "was not deliberately
    // audible": a fresh comments player reads muted == NO while Ambient keeps
    // it silent, and a silent card must not hand its header the sound. The
    // pure read, before anything below clears sessionClaimedAudibly.
    BOOL cardMutedBeforeTeardown = ![self cardIsDeliberatelyAudible];

    ApolloYouTubePostPlayer *youTube = PiPYouTubePlayer(player);

    // A player parked at its end (Loop off) must never be handed back as-is:
    // Apollo's next inline play() would no-op on the at-end item and freeze
    // the video on its last frame with no recovery (the card's rescue paths
    // are gone, and rate==0 blocks a fresh takeover). Covers the close (X)
    // path and a clip that runs out during restoreInline's fade — restore's
    // own entry rewind can't catch an end that arrives mid-animation.
    PiPRewindIfStoppedAtEnd(player);

    self.generation++;
    [self unpin];
    [self removePlayerObservers];
    [self destroyNativePiP];
    [self.controlsTimer invalidate];
    self.controlsTimer = nil;
    [self cancelAnimator];

    self.playerView.playerLayer.player = nil;
    [self.youTubeStill removeFromSuperview];
    self.youTubeStill = nil;
    [self.progressFill.layer removeAllAnimations]; // could otherwise run for the clip's remaining length
    self.card.hidden = YES;
    self.card.alpha = 1.0;
    self.card.transform = CGAffineTransformIdentity;
    self.card.userInteractionEnabled = YES; // restore-path disables it
    self.cardRevealed = NO;
    self.stashedSide = 0;
    self.stashHandle.hidden = YES;
    self.window.hidden = YES;

    self.active = NO;
    self.restoring = NO;
    self.resumeOnForeground = NO;
    self.sessionClaimedAudibly = NO;
    self.cardIsGifContent = NO;
    // Conflict state belongs to this card only.
    self.pausedForOtherVideo = NO;
    self.viewerDecisionPending = NO;
    self.soundHeldWhenViewerOpened = NO;
    self.explicitSoundStop = NO;
    ++self.explicitStopToken;
    self.sessionLost = NO;
    self.yieldedToPlayer = nil;
    self.player = nil;
    self.playerItem = nil;
    self.link = nil;
    self.richMediaNode = nil;
    self.videoNode = nil;

    if (youTube) {
        // Back in its post or over, and never on Apollo's audio session. None
        // of the inline hand-offs below apply: no node of Apollo's plays it.
        if (youTube.inCard) [youTube cardReleasedVideoReturningToPost:keepPlaying];
        [self noteSoundHoldingChanged];
        return;
    }

    if (!keepPlaying && wasGifContent && player) {
        // A GIF should keep looping inline, so leave it as-is rather than
        // pausing/muting — a pause would block the next takeover (rate==0) and
        // Apollo won't auto-resume it. It's silent, so off-screen playback is
        // harmless; scrolling back re-activates the card normally.
        ApolloLog(@"[PiP] Closing GIF — leaving it playing inline (loops)");
    } else if (!keepPlaying && player) {
        ApolloLog(@"[PiP] Closing — applying scrolled-away state (pause + mute)");
        [player pause];
        // Deliberate pause — tell the search reclaim so it never resurrects
        // this player.
        ApolloVideoUnmute_NotePlayerDeliberatelyStopped(player);
        // Our own AVPlayer.setMuted: hook blocks mutes on the protected player;
        // drop that protection first so this mute goes through.
        ApolloVideoUnmute_ClearProtectionIfPlayer(player);
        [player setMuted:YES];
        if (richMediaNode) {
            ApolloVideoUnmute_SyncMuteButtonIcon(richMediaNode, YES);
        }
        if (sessionWasClaimed) {
            // This PiP session claimed the Playback audio session at some
            // point (even if the card is muted right now) — hand it back,
            // mirroring the mute dance's T+50ms downgrade, so e.g. the user's
            // interrupted music gets its resume cue. self.active is already
            // NO so our own blocking predicate passes this; if ANOTHER
            // protected player exists, the ApolloVideoUnmute hooks block it,
            // which is the correct outcome. Those hooks know only the
            // auto-unmuted player, so ask first: a card the user muted keeps
            // its claim, and a feed or comments-header video the user then
            // unmuted by hand (Allow — the card did not hold the sound) owns
            // the session now; Ambient would silence it.
            if (ApolloVideoUnmute_ProtectsAudioSession()) {
                ApolloLog(@"[PiP] Closing a card that claimed the session — leaving Playback, another video deliberately holds the sound");
            } else {
                AVAudioSession *session = [AVAudioSession sharedInstance];
                [session setCategory:AVAudioSessionCategoryAmbient error:nil];
                [session setActive:NO
                       withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                             error:nil];
            }
        }
    } else if (keepPlaying && player && sessionWasClaimed && cardMutedBeforeTeardown) {
        // The hand-back twin of the release above. This card claimed the
        // Playback session at some point, but the inline home adopts its
        // player silent (the keep-playing close muted it, or the user muted
        // the card earlier): nobody else would hand the session back — the
        // home never claimed it, and a muted inline video playing on has no
        // mute dance of its own — so Playback would stay stuck and the user's
        // interrupted music never get its resume cue. An audible hand-back
        // never gets here: -prepareHandBackSound cleared the claim, and the
        // adopting home keeps Playback. Left alone while another protector is
        // live right now: a live audible player with a deliberate-unmute
        // record — auto-unmuted, a feed or comments-header video the user
        // unmuted by hand, or the fullscreen viewer's (the home's adoption may
        // just have made this very player audible). The ApolloVideoUnmute
        // hooks veto the auto-unmuted and inline-shield cases independently,
        // as for the release above.
        BOOL unmuteProtects = ApolloVideoUnmute_ProtectsAudioSession();
        if (unmuteProtects) {
            ApolloLog(@"[PiP] Hand-back of a silent video from a card that claimed the session — leaving Playback, another protector holds it (unmute=%d)",
                      (int)unmuteProtects);
        } else {
            ApolloLog(@"[PiP] Hand-back of a silent video from a card that claimed the session — handing the audio session back (Ambient, inactive)");
            AVAudioSession *session = [AVAudioSession sharedInstance];
            [session setCategory:AVAudioSessionCategoryAmbient error:nil];
            [session setActive:NO
                   withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                         error:nil];
        }
    }

    // The card is gone, so it no longer holds the sound: release it now, not
    // debounced (active is NO, and the generation bump above already voided
    // any pending debounced release).
    [self noteSoundHoldingChanged];

    // A comments-origin card closed (X, Close PiP on another video's sound, a
    // back-pop dismissal...) rather than handed back: "Unmute Videos in
    // Comments" decides whether its header gets the sound now (or when it is
    // next on screen). After the release above, so the card no longer reads
    // as holding the sound and the hold-back cannot decline the header. A
    // GIF card is silent, and a hand-back already settled the header's sound
    // (ApolloVideoUnmute_HeaderAdoptedPiPVideo).
    if (wasActive && handingToOtherOwner) {
        // The fullscreen viewer took the card's video (or re-opened its post):
        // not a close. The viewer owns the sound now, and routing the header's
        // or the feed's sound here would mute or re-protect the viewer's player.
        ApolloLog(@"[PiP] Card handed its video to another owner (origin=%@) — no close sound routing",
                  PiPCardOriginName(origin));
    } else if (wasActive && origin == ApolloPiPCardOriginComments && !handingBack && !wasGifContent
               && !closedOverFeedHome) {
        // (A comments-origin card closed over a held feed home — a back-pop
        // with Return Video to Post OFF — went back to the feed: the feed
        // branch below applies, not its popped header.)
        if (closingForOtherVideo) {
            ApolloLog(@"[PiP] Comments-origin card closed for another video's sound — its header stays muted");
        } else {
            ApolloLog(@"[PiP] Comments-origin card closed (keepPlaying=%d, cardMuted=%d) — header sound per Unmute Videos in Comments",
                      (int)keepPlaying, (int)cardMutedBeforeTeardown);
            ApolloVideoUnmute_CommentsHeaderAfterPiPClose(richMediaNode, player, cardLink, cardMutedBeforeTeardown);
        }
    } else if (wasActive && handingBack) {
        ApolloLog(@"[PiP] Card handed its video back (origin=%@) — the inline home already took its sound state",
                  PiPCardOriginName(origin));
    } else if (wasActive && closedOverFeedHome) {
        // Closed over its visible feed home: the video went back muted
        // (-closeTapped). The release above re-applies the feed only when the
        // card held the sound; this covers the card that did not, so the
        // visible feed follows "Unmute Videos in Feed" either way. Next turn,
        // no -visibleCells walk here.
        ApolloLog(@"[PiP] Card closed over its visible feed home (origin=%@) — re-applying the feed setting on the next turn",
                  PiPCardOriginName(origin));
        ApolloVideoUnmute_ReapplyFeedAfterPiPClose();
    }
}

// =============================================================================
// MARK: Holding the sound
// =============================================================================

// "Unmuted" means deliberately audible, not raw player.muted: a fresh comments
// or fullscreen player keeps muted == NO while Apollo's Ambient session
// silences it (see PiPPlayerIsDeliberatelyAudible), and a silent card must not
// hold the feed silent. Every genuinely audible card sets one of the two:
// sessionClaimedAudibly at takeover (an audible feed video or comments
// header), in -muteTapped, and in the fullscreen fixup; or the exclusive
// Playback session a native unmute claims (PiPPlayerIsDeliberatelyAudible).
- (BOOL)cardHoldsSound {
    AVPlayer *player = self.player;
    // A card that lost its session holds nothing, even if its player still
    // reads playing and unmuted (-noteSessionLost:).
    if (self.sessionLost) return NO;
    BOOL audible = player && !player.muted
        && (self.sessionClaimedAudibly || PiPPlayerIsDeliberatelyAudible(player));
    return ApolloPiPCardHoldsSound(self.active && !self.restoring,
                                   !audible,
                                   player.rate != 0,
                                   self.cardIsGifContent);
}

// Claim: report at once, so the feed goes quiet with the card's first sound.
// Release: debounced 0.3 s and re-checked, because a looping card passes
// through rate 0 at the end of every loop — reporting that would hand the
// feed its sound for a moment. Once the card is gone (teardown) the release
// is reported synchronously.
- (void)noteSoundHoldingChanged {
    BOOL holds = [self cardHoldsSound];
    if (holds == self.lastReportedHoldsSound) return;

    if (holds) {
        self.lastReportedHoldsSound = YES;
        self.explicitSoundStop = NO;
        ApolloLog(@"[PiP] Card holds the sound (origin=%@) — claiming it from the feed",
                  PiPCardOriginName(self.cardOrigin));
        ApolloVideoUnmute_PiPClaimedSound();
        // A YouTube video in system PiP pauses too: same process, same
        // session, and the card is deliberately audible now (every claim
        // path — the speaker button, play on an audible card, a fullscreen
        // handoff — reports through here). Unless it is the card's own video,
        // in system PiP since the user left the app.
        if (!ApolloYTPiP_IsCardVideo()) ApolloYTPiP_PauseForAppAudio(@"the PiP card took the sound");
        return;
    }

    if (!self.active) {
        self.lastReportedHoldsSound = NO;
        self.explicitSoundStop = NO;
        ApolloLog(@"[PiP] Card closed while holding the sound — releasing it");
        ApolloVideoUnmute_PiPReleasedSound();
        return;
    }

    // The user muted or paused the card, or the session was interrupted or
    // lost: not a loop-end blip, so the feed and the conflict rules must stop
    // treating the card as holding the sound right now.
    if (self.explicitSoundStop) {
        self.explicitSoundStop = NO;
        self.lastReportedHoldsSound = NO;
        ++self.releaseToken;  // voids any debounced release still pending
        ApolloLog(@"[PiP] Card stopped holding the sound deliberately (muted=%d, rate=%.1f) — releasing it now",
                  (int)self.player.muted, self.player.rate);
        ApolloVideoUnmute_PiPReleasedSound();
        return;
    }

    ApolloLog(@"[PiP] Card stopped holding the sound (muted=%d, rate=%.1f) — releasing in 0.3 s unless it resumes",
              (int)self.player.muted, self.player.rate);
    NSUInteger generation = self.generation;
    // Only the newest scheduled release may act: a later KVO change in the
    // window schedules a fresh one, which voids this.
    NSUInteger releaseToken = ++self.releaseToken;
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ApolloPiPController *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.generation != generation
            || strongSelf.releaseToken != releaseToken) {
            return;
        }
        if (!strongSelf.lastReportedHoldsSound) return;
        if ([strongSelf cardHoldsSound]) {
            ApolloLog(@"[PiP] Card holds the sound again (loop restart or resume) — keeping it");
            return;
        }
        strongSelf.lastReportedHoldsSound = NO;
        ApolloLog(@"[PiP] Card released the sound");
        ApolloVideoUnmute_PiPReleasedSound();
    });
}

- (void)noteExplicitSoundStop:(NSString *)why {
    if (!self.active || !self.lastReportedHoldsSound) return;
    ApolloLog(@"[PiP] Card going quiet (%@) — its release will not be debounced", why);
    self.explicitSoundStop = YES;
    // Already quiet (the mute or pause landed synchronously): release now.
    // Otherwise the muted/rate KVO that follows releases at once.
    [self noteSoundHoldingChanged];
    if (!self.explicitSoundStop) return;
    // Still sounding (its mute or pause has not landed yet): the mark must not
    // linger and turn a later loop-end blip into an instant release. Only the
    // newest mark's timer may clear it.
    NSUInteger generation = self.generation;
    NSUInteger stopToken = ++self.explicitStopToken;
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ApolloPiPController *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.generation != generation
            || strongSelf.explicitStopToken != stopToken) {
            return;
        }
        if (strongSelf.explicitSoundStop) {
            ApolloLog(@"[PiP] Card kept its sound after the deliberate stop — back to the debounced release");
            strongSelf.explicitSoundStop = NO;
        }
    });
}

- (void)noteSessionLost:(NSString *)why {
    if (!self.active || PiPYouTubePlayer(self.player)) return; // WebKit handles its own interruptions
    // An audible card owns its session claim (as on the user's pause), so the
    // user's play after the interruption re-raises Playback (-playPauseTapped).
    if ([self cardIsDeliberatelyAudible]) self.sessionClaimedAudibly = YES;
    self.sessionLost = YES;
    // A lost audio session ends every pending repair, as backgrounding does:
    // from here the card's interruption handling owns playback and sound (a
    // card left paused stays paused until the user plays it,
    // -resolveSessionReturn: branch d), so neither the fullscreen hand-off
    // fixup nor the mute safety net may resume or re-claim it afterwards.
    self.handoffRepairEpoch++;
    // -cardHoldsSound now reads NO regardless of the player's rate/muted at
    // this instant, so the explicit stop releases at once (no debounce, no
    // expiry timer needed: the hold is already gone).
    if (self.lastReportedHoldsSound) {
        ApolloLog(@"[PiP] Card lost its audio session (%@) — releasing the sound now", why);
        [self noteExplicitSoundStop:why];
    } else {
        ApolloLog(@"[PiP] Card lost its audio session (%@) — it was not holding the sound", why);
    }
}

- (void)resolveSessionReturn:(NSString *)why afterMediaReset:(BOOL)afterMediaReset {
    if (!self.active || PiPYouTubePlayer(self.player)) return;
    AVPlayer *player = self.player;
    AVPlayerItem *item = player.currentItem;
    // A media-services reset can kill the player: nil, failed, or left with no
    // item or a failed one. Nothing can play that again, so the card closes
    // rather than staying up dead. Checked before the lost mark: an
    // interruption end or the user's play may already have cleared it.
    BOOL playerDead = !player || player.status == AVPlayerStatusFailed
        || !item || item.status == AVPlayerItemStatusFailed;
    if (afterMediaReset && playerDead) {
        ApolloLog(@"[PiP] Session back (%@) — the card's player is dead (player=%p status=%ld item=%p status=%ld), closing the card",
                  why, player, (long)(player ? player.status : 0), item, (long)(item ? item.status : 0));
        // The reset rebuilt the audio session, so the card owns no claim on
        // it: the teardown must not hand Playback back to Ambient under
        // whichever video claimed the new session.
        self.sessionClaimedAudibly = NO;
        [self teardownKeepPlaying:NO];
        return;
    }
    // (a) The session was never lost: nothing to resolve.
    if (!self.sessionLost) return;
    // On interruption end a nil player or item is a paused card (branch d)
    // and nothing else is read.
    BOOL playerUsable = player && item;
    BOOL playing = playerUsable && player.rate != 0;
    BOOL unmuted = playerUsable && !player.muted;

    if (playing && unmuted && !self.cardIsGifContent) {
        // (b) The card never takes the sound back on its own: the later owner
        // wins (a feed video or header that took it during the interruption
        // keeps it, whether or not the card recorded it as yieldedToPlayer),
        // and only a user act creates a new claim. The card stays up, silent.
        // The user's unmute reclaims through -unmuteCardClaimingSession, which
        // silences whatever else is audible first. This is the programmatic
        // mute (as the MuteCard conflict action), not the speaker's: no
        // -noteExplicitSoundStop:, no user-muted mark on the player, so
        // Unmute When Opened and the feed policy never read it as the user's
        // choice.
        ApolloLog(@"[PiP] Session back (%@) — the card was still sounding, muting it; its unmute reclaims", why);
        self.sessionLost = NO;
        ApolloVideoUnmute_ClearProtectionIfPlayer(player);
        [player setMuted:YES];
        [self recordSoundDecision:NO]; // a pending fullscreen fixup must not unmute it
        if (self.richMediaNode) ApolloVideoUnmute_SyncMuteButtonIcon(self.richMediaNode, YES);
        // The card no longer owns the Playback session: a later close of this
        // card must not hand it back to Ambient under another video's sound.
        self.sessionClaimedAudibly = NO;
        // Same safety net as the other programmatic mute: a pause landing
        // right after the mute (interruption stragglers) is undone.
        [self resumeIfPausedShortlyAfterMute];
    } else {
        // (d) Paused, muted, GIF content, or (interruption end) no usable
        // player: nothing to resolve. Play or unmute claims through the
        // normal path.
        ApolloLog(@"[PiP] Session back (%@) — card is %@, clearing the lost mark only", why,
                  !playerUsable ? @"without a usable player" : (!playing ? @"paused" : @"not audible"));
        self.sessionLost = NO;
    }
    // Every branch: make lastReportedHoldsSound match the card's real state.
    [self noteSoundHoldingChanged];
}

- (void)cancelAnimator {
    if (self.animator.isRunning) {
        [self.animator stopAnimation:YES];
    }
    self.animator = nil;
}

// =============================================================================
// MARK: Window + card UI
// =============================================================================

- (void)ensureWindowForAnchorView:(UIView *)anchorView {
    UIWindowScene *scene = anchorView.window.windowScene ?: ApolloDevicePreferredWindowScene();

    if (self.window && (!scene || self.window.windowScene == scene)) {
        self.window.hidden = NO;
        return;
    }

    ApolloPiPWindow *window = nil;
    if (scene) {
        window = [[ApolloPiPWindow alloc] initWithWindowScene:scene];
    } else {
        // Last resort only: no connected scene yet. Prefer the geometry
        // helper's screen (still mainScreen if nothing else exists) so this
        // is not a second, ad-hoc mainScreen reader.
        window = [[ApolloPiPWindow alloc] initWithFrame:ApolloDevicePreferredScreen().bounds];
    }
    window.windowLevel = UIWindowLevelNormal + 50; // above app UI, below alerts/keyboard
    window.backgroundColor = [UIColor clearColor];

    ApolloPiPRootViewController *rootVC = [[ApolloPiPRootViewController alloc] init];
    __weak __typeof(self) weakSelf = self;
    rootVC.onTransitionToSize = ^{
        [weakSelf refitCardAnimated:NO];
    };
    window.rootViewController = rootVC;

    self.window = window;
    self.rootViewController = rootVC;
    window.hidden = NO;

    if (self.card) {
        [rootVC.view addSubview:self.card];
        window.interactiveView = self.card;
    }
}

- (void)buildCardIfNeeded {
    if (self.card) {
        if (self.card.superview != self.rootViewController.view) {
            [self.rootViewController.view addSubview:self.card];
            self.window.interactiveView = self.card;
        }
        return;
    }

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 200, 112)];
    card.backgroundColor = [UIColor blackColor];
    card.layer.cornerRadius = 12.0;
    card.layer.masksToBounds = YES;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor;

    ApolloPiPPlayerView *playerView = [[ApolloPiPPlayerView alloc] initWithFrame:card.bounds];
    playerView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    playerView.playerLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
    playerView.userInteractionEnabled = NO;
    [card addSubview:playerView];

    ApolloPiPOverlayView *overlay = [[ApolloPiPOverlayView alloc] initWithFrame:card.bounds];
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    overlay.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    overlay.hidden = YES;
    __weak __typeof(self) weakOverlaySelf = self;
    overlay.onLayout = ^{
        [weakOverlaySelf layoutOverlayControls];
    };
    [card addSubview:overlay];

    UIImageSymbolConfiguration *bigConfig =
        [UIImageSymbolConfiguration configurationWithPointSize:26 weight:UIImageSymbolWeightSemibold];
    UIImageSymbolConfiguration *smallConfig =
        [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold];

    UIButton *(^makeButton)(NSString *, UIImageSymbolConfiguration *, SEL) =
        ^UIButton *(NSString *symbol, UIImageSymbolConfiguration *config, SEL action) {
            UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
            [button setImage:[UIImage systemImageNamed:symbol withConfiguration:config]
                    forState:UIControlStateNormal];
            button.tintColor = [UIColor whiteColor];
            [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
            [overlay addSubview:button];
            return button;
        };

    // All control frames are owned by layoutOverlayControls (run from the
    // overlay's layoutSubviews) — no autoresizing masks on the controls.
    self.playPauseButton = makeButton(@"pause.fill", bigConfig, @selector(playPauseTapped));

    // Optional skip buttons flanking play/pause (hidden unless Skip Buttons is
    // on AND the card is big enough to host them collision-free — see
    // layoutOverlayControls; numbered glyphs are applied in syncControlIcons).
    UIImageSymbolConfiguration *mediumConfig =
        [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold];
    self.skipBackButton = makeButton(@"gobackward.10", mediumConfig, @selector(skipBackTapped));
    self.skipBackButton.hidden = YES;
    self.skipForwardButton = makeButton(@"goforward.10", mediumConfig, @selector(skipForwardTapped));
    self.skipForwardButton.hidden = YES;

    // Optional read-only progress strip along the bottom edge (hidden unless
    // Progress Bar is on). The fill is sized from progressFraction on every
    // layout pass, so resizes keep the filled FRACTION correct between ticks.
    // Inserted at the back so on short cards (where the strip's band can graze
    // the center row's bottom edge) it passes UNDER the button glyphs.
    UIView *progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
    progressTrack.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    progressTrack.layer.cornerRadius = 1.5;
    progressTrack.layer.masksToBounds = YES;
    progressTrack.userInteractionEnabled = NO;
    progressTrack.hidden = YES;
    [overlay insertSubview:progressTrack atIndex:0];
    self.progressTrack = progressTrack;

    UIView *progressFill = [[UIView alloc] initWithFrame:CGRectZero];
    progressFill.backgroundColor = [UIColor whiteColor];
    progressFill.userInteractionEnabled = NO;
    [progressTrack addSubview:progressFill];
    self.progressFill = progressFill;

    self.closeButton = makeButton(@"xmark", smallConfig, @selector(closeTapped));
    self.muteButton = makeButton(@"speaker.slash.fill", smallConfig, @selector(muteTapped));
    self.settingsButton = makeButton(@"gearshape.fill", smallConfig, @selector(settingsTapped));
    self.youTubeButton = makeButton(@"play.rectangle.fill", smallConfig, @selector(youTubeTapped));
    self.youTubeButton.accessibilityLabel = @"Open in YouTube";

    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    UITapGestureRecognizer *doubleTap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap:)];
    doubleTap.numberOfTapsRequired = 2;
    // Deliberately NO requireGestureRecognizerToFail: between them — that
    // would delay the controls overlay by the double-tap timeout (~350ms),
    // which reads as lag. Instead the first tap shows controls instantly and
    // a double-tap re-hides them before resizing (handleDoubleTap).
    //
    // delaysTouchesEnded (default YES) would buffer touch-ended delivery to
    // the overlay BUTTONS while the double-tap window decides, making ✕/mute/
    // play feel laggy. The delegate additionally routes control-originated
    // touches straight to the buttons (shouldReceiveTouch:).
    tap.delaysTouchesEnded = NO;
    tap.delegate = self;
    doubleTap.delaysTouchesEnded = NO;
    doubleTap.delegate = self;
    [card addGestureRecognizer:tap];
    [card addGestureRecognizer:doubleTap];

    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    pan.delegate = self;
    [card addGestureRecognizer:pan];

    UIPinchGestureRecognizer *pinch =
        [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(handlePinch:)];
    pinch.delegate = self;
    [card addGestureRecognizer:pinch];

    // Chevron tab shown on the exposed sliver while the card is stashed off
    // an edge (native-PiP-style). Frame is set by updateStashHandleForSide:.
    UIImageView *stashHandle = [[UIImageView alloc] initWithFrame:CGRectZero];
    stashHandle.contentMode = UIViewContentModeCenter;
    stashHandle.tintColor = [UIColor whiteColor];
    stashHandle.layer.shadowColor = [UIColor blackColor].CGColor;
    stashHandle.layer.shadowOpacity = 0.6;
    stashHandle.layer.shadowOffset = CGSizeZero;
    stashHandle.layer.shadowRadius = 2.0;
    stashHandle.hidden = YES;
    [card addSubview:stashHandle];
    self.stashHandle = stashHandle;

    self.card = card;
    self.playerView = playerView;
    self.controlsOverlay = overlay;

    [self.rootViewController.view addSubview:card];
    self.window.interactiveView = card;
}

- (void)revealCard {
    if (!self.active || self.cardRevealed) return;
    self.cardRevealed = YES;

    // Simple pop-in at the default position — the inline video keeps rendering,
    // so the card just materializes. It may start hidden (tucked off an edge)
    // per the Default Position / Hidden by Default settings.
    [self cancelAnimator];
    NSInteger startSide = 0;
    self.card.frame = [self startingFrameStashSide:&startSide];
    self.stashedSide = startSide;
    [self updateStashHandleForSide:startSide]; // hides the handle when shown
    self.card.hidden = NO;
    self.card.alpha = 0;
    // A hidden start fades the sliver in; a shown start adds the scale pop.
    self.card.transform = startSide != 0 ? CGAffineTransformIdentity
                                         : CGAffineTransformMakeScale(0.88, 0.88);
    if (startSide == 0) [self syncControlIcons];

    __weak __typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.35 delay:0
         usingSpringWithDamping:0.8 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        weakSelf.card.alpha = 1.0;
        weakSelf.card.transform = CGAffineTransformIdentity;
    } completion:nil];
}

// =============================================================================
// MARK: Geometry
// =============================================================================

// Clamp a desired card WIDTH to the on-screen limits, deriving height from the
// current aspect ratio (and re-clamping width if a tall video would exceed the
// height cap). The single sizing primitive everything else funnels through.
- (CGSize)cardSizeForWidth:(CGFloat)width {
    CGRect bounds = self.window.bounds;
    CGFloat aspect = MAX(self.aspectRatio, 0.1);
    CGFloat maxWidth = bounds.size.width - 2 * kPiPEdgeMargin;
    width = MAX(kPiPMinWidth, MIN(maxWidth, width));
    CGFloat height = width / aspect;
    CGFloat maxHeight = bounds.size.height * 0.5;
    if (height > maxHeight) {
        // Tall video: clamp height and re-clamp the recomputed width too —
        // AspectFill absorbs any residual mismatch for degenerate aspects.
        height = maxHeight;
        width = MAX(kPiPMinWidth, MIN(maxWidth, height * aspect));
    }
    return CGSizeMake(width, height);
}

// Card size for a target AREA, preserving the current aspect ratio:
// width = sqrt(area * aspect), height = sqrt(area / aspect) → width*height = area.
// Clamps absorb the limits (aspect kept, area approximate at the extremes).
- (CGSize)cardSizeForArea:(CGFloat)area {
    if (area <= 0) return [self cardSizeForWidth:kPiPMinWidth];
    return [self cardSizeForWidth:sqrt(area * MAX(self.aspectRatio, 0.1))];
}

// The on-screen area a 16:9 card of the given screen-width fraction would
// occupy — the calibration that turns a "landscape width fraction" into the
// aspect-independent area target used for every video.
- (CGFloat)areaForLandscapeWidthFraction:(CGFloat)fraction {
    CGFloat width = self.window.bounds.size.width * fraction;
    return width * (width / kPiPReferenceAspect);
}

// Default spawn size: the calibrated footprint, applied to THIS video's aspect.
- (CGSize)defaultCardSize {
    return [self cardSizeForArea:[self areaForLandscapeWidthFraction:kPiPDefaultLandscapeWidthFraction]];
}

// The size a freshly-revealed card should use. Only Last Position remembers a
// user-chosen size (as an area fraction, so a differently-shaped next video
// keeps the same footprint rather than the same width); every fixed-corner
// Default Position uses the sensible calibrated default each time.
- (CGSize)spawnCardSize {
    if (sPiPStartPosition == ApolloPiPStartPositionLastPosition) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        if ([defaults objectForKey:UDKeyPictureInPictureAreaFraction]) {
            CGFloat areaFraction = [defaults floatForKey:UDKeyPictureInPictureAreaFraction];
            CGFloat w = self.window.bounds.size.width;
            if (areaFraction > 0.0001 && !isnan(areaFraction) && w > 1) {
                return [self cardSizeForArea:areaFraction * w * w];
            }
        }
    }
    return [self defaultCardSize];
}

- (CGPoint)centerForCorner:(NSInteger)corner size:(CGSize)size {
    CGRect bounds = self.window.bounds;
    UIEdgeInsets insets = ApolloDeviceChromeInsetsForView(self.window);
    CGFloat leftX = insets.left + kPiPEdgeMargin + size.width / 2;
    CGFloat rightX = bounds.size.width - insets.right - kPiPEdgeMargin - size.width / 2;
    CGFloat topY = insets.top + kPiPEdgeMargin + size.height / 2;
    CGFloat bottomY = bounds.size.height - insets.bottom - kPiPEdgeMargin - size.height / 2;
    switch (corner) {
        case 0:  return CGPointMake(leftX, topY);
        case 1:  return CGPointMake(rightX, topY);
        case 2:  return CGPointMake(leftX, bottomY);
        default: return CGPointMake(rightX, bottomY);
    }
}

// Record the card's current size as an area fraction (card area / screenWidth²,
// resolution-independent). Only consumed by spawnCardSize in Last Position mode,
// but written on every resize so that mode always has the latest footprint.
- (void)persistCardArea {
    CGFloat w = self.window.bounds.size.width;
    if (w < 1) return;
    CGFloat areaFraction = (self.card.bounds.size.width * self.card.bounds.size.height) / (w * w);
    [[NSUserDefaults standardUserDefaults] setFloat:(float)areaFraction
                                             forKey:UDKeyPictureInPictureAreaFraction];
}

// Free docking: the card may rest anywhere, clamped fully on-screen within
// the safe area + margin.
- (CGPoint)clampedCenter:(CGPoint)center forSize:(CGSize)size {
    CGRect bounds = self.window.bounds;
    UIEdgeInsets insets = ApolloDeviceChromeInsetsForView(self.window);
    CGFloat minX = insets.left + kPiPEdgeMargin + size.width / 2;
    CGFloat maxX = bounds.size.width - insets.right - kPiPEdgeMargin - size.width / 2;
    CGFloat minY = insets.top + kPiPEdgeMargin + size.height / 2;
    CGFloat maxY = bounds.size.height - insets.bottom - kPiPEdgeMargin - size.height / 2;
    if (maxX < minX) maxX = minX;
    if (maxY < minY) maxY = minY;
    return CGPointMake(MAX(minX, MIN(maxX, center.x)), MAX(minY, MIN(maxY, center.y)));
}

// The resting position persists as a NORMALIZED center (fraction of window
// bounds), so it survives rotation and different card sizes: a new video with
// a different aspect ratio reuses the same screen-relative spot, re-clamped
// to fit its own dimensions.
// Records the resting position: normalized center (so it survives rotation and
// differing card sizes) plus the hidden side (0 shown, ±1 tucked off an edge),
// so a Last-Position start restores both. Call at every rest point.
- (void)persistCardCenter {
    CGRect bounds = self.window.bounds;
    if (bounds.size.width < 1 || bounds.size.height < 1) return;
    CGPoint center = self.card.center;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setFloat:(float)(center.x / bounds.size.width) forKey:UDKeyPictureInPictureLastCenterX];
    [defaults setFloat:(float)(center.y / bounds.size.height) forKey:UDKeyPictureInPictureLastCenterY];
    [defaults setInteger:self.stashedSide forKey:UDKeyPictureInPictureLastStashSide];
}

- (CGRect)frameForCenter:(CGPoint)center size:(CGSize)size {
    return CGRectMake(center.x - size.width / 2, center.y - size.height / 2,
                      size.width, size.height);
}

// Reads the persisted normalized resting center scaled to the current window
// bounds. NO when nothing has been persisted yet.
- (BOOL)readPersistedCenter:(CGPoint *)outCenter {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (![defaults objectForKey:UDKeyPictureInPictureLastCenterX]
        || ![defaults objectForKey:UDKeyPictureInPictureLastCenterY]) {
        return NO;
    }
    CGRect bounds = self.window.bounds;
    *outCenter = CGPointMake([defaults floatForKey:UDKeyPictureInPictureLastCenterX] * bounds.size.width,
                             [defaults floatForKey:UDKeyPictureInPictureLastCenterY] * bounds.size.height);
    return YES;
}

// Where a fresh card first appears and whether it starts hidden (tucked off an
// edge). Outputs the stash side (0 = shown, ±1 = hidden left/right) and returns
// the frame to place the card at:
//   - Last Position: remembered center + remembered hidden side.
//   - Corner + Hidden by Default off: docked at the corner.
//   - Corner + Hidden by Default on: tucked off the corner's edge at the corner's Y.
- (CGRect)startingFrameStashSide:(NSInteger *)outStashSide {
    CGSize size = [self spawnCardSize];

    if (sPiPStartPosition == ApolloPiPStartPositionLastPosition) {
        CGPoint center;
        BOOL haveCenter = [self readPersistedCenter:&center];
        NSInteger lastSide = [[NSUserDefaults standardUserDefaults]
                              integerForKey:UDKeyPictureInPictureLastStashSide];
        if (haveCenter && (lastSide == -1 || lastSide == 1)) {
            *outStashSide = lastSide;
            CGPoint clamped = [self clampedCenter:center forSize:size];
            return [self stashFrameForSide:lastSide size:size centerY:clamped.y];
        }
        *outStashSide = 0;
        if (!haveCenter) center = [self centerForCorner:ApolloPiPStartPositionTopRight size:size];
        return [self frameForCenter:[self clampedCenter:center forSize:size] size:size];
    }

    NSInteger corner = (sPiPStartPosition >= ApolloPiPStartPositionTopLeft
                        && sPiPStartPosition <= ApolloPiPStartPositionBottomRight)
        ? sPiPStartPosition : ApolloPiPStartPositionTopRight;
    CGPoint center = [self clampedCenter:[self centerForCorner:corner size:size] forSize:size];
    if (sPiPStartHidden) {
        *outStashSide = (corner == ApolloPiPStartPositionTopLeft
                         || corner == ApolloPiPStartPositionBottomLeft) ? -1 : 1;
        return [self stashFrameForSide:*outStashSide size:size centerY:center.y];
    }
    *outStashSide = 0;
    return [self frameForCenter:center size:size];
}

// Re-fit the card after bounds/size changes (rotation, resize): keep the
// persisted screen-relative position, re-clamped for the current size.
- (void)refitCardAnimated:(BOOL)animated {
    if (!self.active || !self.cardRevealed || self.restoring) return;
    if (self.stashedSide != 0) {
        // Rotation while stashed: recompute the stash position for the new bounds.
        self.card.frame = [self stashFrameForSide:self.stashedSide];
        [self updateStashHandleForSide:self.stashedSide];
        return;
    }
    // Preserve the card's CURRENT size across the bounds change (re-clamped),
    // not a persisted fraction — within a session the live card is the source
    // of truth, so a stale cross-session size can't snap it on rotation.
    CGSize size = [self cardSizeForWidth:self.card.bounds.size.width];
    CGPoint center;
    if (![self readPersistedCenter:&center]) {
        center = self.card.center;
    }
    CGRect frame = [self frameForCenter:[self clampedCenter:center forSize:size] size:size];
    if (!animated) {
        self.card.frame = frame;
        return;
    }
    [self cancelAnimator];
    __weak __typeof(self) weakSelf = self;
    UIViewPropertyAnimator *animator =
        [[UIViewPropertyAnimator alloc] initWithDuration:0.45 dampingRatio:0.8 animations:^{
            weakSelf.card.frame = frame;
        }];
    self.animator = animator;
    [animator startAnimation];
}

// =============================================================================
// MARK: Edge stash (native-PiP-style hide)
// =============================================================================

// Stash frame for a given card size, keeping the given on-screen center Y
// (clamped). Only kPiPStashVisibleWidth of the card stays on screen.
- (CGRect)stashFrameForSide:(NSInteger)side size:(CGSize)size centerY:(CGFloat)centerY {
    CGRect bounds = self.window.bounds;
    UIEdgeInsets insets = ApolloDeviceChromeInsetsForView(self.window);
    CGFloat y = centerY - size.height / 2;
    CGFloat minY = insets.top + kPiPEdgeMargin;
    CGFloat maxY = bounds.size.height - insets.bottom - kPiPEdgeMargin - size.height;
    y = MAX(minY, MIN(maxY, y));
    CGFloat x = (side < 0) ? (kPiPStashVisibleWidth - size.width)
                           : (bounds.size.width - kPiPStashVisibleWidth);
    return CGRectMake(x, y, size.width, size.height);
}

- (CGRect)stashFrameForSide:(NSInteger)side {
    return [self stashFrameForSide:side size:self.card.bounds.size centerY:self.card.center.y];
}

- (void)updateStashHandleForSide:(NSInteger)side {
    if (side == 0) {
        self.stashHandle.hidden = YES;
        return;
    }
    // Chevron points inward — the direction to pull the card back out.
    NSString *symbol = (side < 0) ? @"chevron.compact.right" : @"chevron.compact.left";
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightBold];
    self.stashHandle.image = [UIImage systemImageNamed:symbol withConfiguration:config];
    CGSize cardSize = self.card.bounds.size;
    CGFloat x = (side < 0) ? (cardSize.width - kPiPStashVisibleWidth) : 0;
    self.stashHandle.frame = CGRectMake(x, 0, kPiPStashVisibleWidth, cardSize.height);
    self.stashHandle.hidden = NO;
    [self.card bringSubviewToFront:self.stashHandle];
}

- (void)stashToSide:(NSInteger)side {
    ApolloLog(@"[PiP] Stashing card to %@ edge", side < 0 ? @"left" : @"right");
    self.stashedSide = side;
    [self hideControlsOverlay];
    [self updateStashHandleForSide:side];

    CGRect frame = [self stashFrameForSide:side];
    [self cancelAnimator];
    __weak __typeof(self) weakSelf = self;
    UIViewPropertyAnimator *animator =
        [[UIViewPropertyAnimator alloc] initWithDuration:0.45 dampingRatio:0.85 animations:^{
            weakSelf.card.frame = frame;
        }];
    self.animator = animator;
    [animator startAnimation];
    // Model frame is the stash frame now — record the hidden state + Y.
    [self persistCardCenter];
}

- (void)unstash {
    if (self.stashedSide == 0) return;
    ApolloLog(@"[PiP] Unstashing card");
    self.stashedSide = 0;
    [self updateStashHandleForSide:0];
    // Pull fully on-screen at the current height: clamping the mostly
    // offscreen center lands it flush against the stash-side edge.
    CGPoint center = [self clampedCenter:self.card.center forSize:self.card.bounds.size];
    CGRect frame = [self frameForCenter:center size:self.card.bounds.size];
    [self cancelAnimator];
    __weak __typeof(self) weakSelf = self;
    UIViewPropertyAnimator *animator =
        [[UIViewPropertyAnimator alloc] initWithDuration:0.45 dampingRatio:0.8 animations:^{
            weakSelf.card.frame = frame;
        }];
    self.animator = animator;
    [animator startAnimation];
    // The animator sets the model frame at start, so this records the
    // unstashed target position.
    [self persistCardCenter];
}

// =============================================================================
// MARK: Gestures
// =============================================================================

// Touches that start on a control (the overlay buttons) belong to that
// control alone: the buttons respond instantly and the card's tap gesture
// can't toggle the overlay underneath a button press.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch {
    return ![touch.view isKindOfClass:[UIControl class]];
}

// Pan + pinch may run together (system-PiP-like feel); taps stay exclusive.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    BOOL panOrPinch = [gestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]]
                   || [gestureRecognizer isKindOfClass:[UIPinchGestureRecognizer class]];
    BOOL otherPanOrPinch = [other isKindOfClass:[UIPanGestureRecognizer class]]
                        || [other isKindOfClass:[UIPinchGestureRecognizer class]];
    return panOrPinch && otherPanOrPinch;
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    if (self.restoring) return;
    UIView *container = self.rootViewController.view;
    switch (pan.state) {
        case UIGestureRecognizerStateBegan:
            [self cancelAnimator];
            break;
        case UIGestureRecognizerStateChanged: {
            CGPoint translation = [pan translationInView:container];
            CGPoint center = self.card.center;
            self.card.center = CGPointMake(center.x + translation.x, center.y + translation.y);
            [pan setTranslation:CGPointZero inView:container];
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled: {
            CGPoint velocity = [pan velocityInView:container];
            CGFloat speed = sqrt(velocity.x * velocity.x + velocity.y * velocity.y);
            CGPoint center = self.card.center;
            CGRect bounds = self.window.bounds;

            // Gentle release: the card stays EXACTLY where the finger left it
            // (clamped on-screen). Only a real fling earns momentum, and even
            // that is heavily damped (see PiPProjectOffset).
            CGPoint projected = center;
            if (speed >= kPiPFlingVelocityThreshold) {
                projected.x += PiPProjectOffset(velocity.x);
                projected.y += PiPProjectOffset(velocity.y);
            }

            NSInteger startSide = self.stashedSide;
            if (startSide != 0) {
                // Gesture began from a stash. It may push back into the SAME
                // edge or pull inward to unstash — never fly across to the
                // opposite edge.
                BOOL stillOffSameSide = (startSide < 0)
                    ? (projected.x < 0)
                    : (projected.x > bounds.size.width);
                if (stillOffSameSide) {
                    [self stashToSide:startSide];
                    break;
                }
                self.stashedSide = 0;
                [self updateStashHandleForSide:0];
                projected.x = MAX(kPiPEdgeMargin,
                                  MIN(bounds.size.width - kPiPEdgeMargin, projected.x));
            } else {
                // Stashing requires INTENT: the card physically dragged past
                // the edge (center offscreen), or a decisive horizontally-
                // dominant fling toward that edge. Vertical or casual flicks
                // near an edge never stash.
                BOOL horizontalFling = fabs(velocity.x) > kPiPStashVelocityThreshold
                                    && fabs(velocity.x) > fabs(velocity.y);
                if (center.x < 0 || (projected.x < 0 && horizontalFling && velocity.x < 0)) {
                    [self stashToSide:-1];
                    break;
                }
                if (center.x > bounds.size.width
                    || (projected.x > bounds.size.width && horizontalFling && velocity.x > 0)) {
                    [self stashToSide:1];
                    break;
                }
            }

            // Free positioning: settle where the (possibly projected) release
            // landed, clamped fully on-screen.
            CGPoint target = [self clampedCenter:projected forSize:self.card.bounds.size];
            CGFloat dx = target.x - center.x, dy = target.y - center.y;
            if (fabs(dx) < 1.0 && fabs(dy) < 1.0) {
                // Released in place — no settle animation, no drift.
                [self persistCardCenter];
                break;
            }
            CGFloat distance = MAX(1.0, sqrt(dx * dx + dy * dy));
            UISpringTimingParameters *spring =
                [[UISpringTimingParameters alloc] initWithDampingRatio:0.85
                                                       initialVelocity:CGVectorMake(speed / distance, speed / distance)];
            UIViewPropertyAnimator *animator =
                [[UIViewPropertyAnimator alloc] initWithDuration:0.4 timingParameters:spring];
            __weak __typeof(self) weakSelf = self;
            [animator addAnimations:^{ weakSelf.card.center = target; }];
            [self cancelAnimator];
            self.animator = animator;
            [animator startAnimation];
            // Model center is already at the target — record the new resting spot.
            [self persistCardCenter];
            break;
        }
        default:
            break;
    }
}

- (void)handlePinch:(UIPinchGestureRecognizer *)pinch {
    if (self.restoring || self.stashedSide != 0) return;
    static CGFloat startWidth = 0;
    switch (pinch.state) {
        case UIGestureRecognizerStateBegan:
            [self cancelAnimator];
            startWidth = self.card.bounds.size.width;
            break;
        case UIGestureRecognizerStateChanged: {
            CGRect bounds = self.window.bounds;
            CGFloat width = startWidth * pinch.scale;
            width = MAX(kPiPMinWidth, MIN(bounds.size.width - 2 * kPiPEdgeMargin, width));
            CGFloat height = width / MAX(self.aspectRatio, 0.1);
            CGPoint center = self.card.center;
            self.card.bounds = CGRectMake(0, 0, width, height);
            self.card.center = center;
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled: {
            // Remember the new footprint (Last Position size memory).
            [self persistCardArea];
            // Stay where pinched; just nudge back on-screen if the resize
            // pushed an edge out of bounds.
            [self persistCardCenter];
            [self refitCardAnimated:YES];
            break;
        }
        default:
            break;
    }
}

- (void)showControlsOverlay {
    self.controlsOverlay.hidden = NO;
    [self syncControlIcons];
    [self restartControlsTimer];
}

// Every hide goes through here: the progress fill's animation runs for the
// clip's entire remaining length, so leaving it active behind a hidden
// overlay would burn render-server work for minutes — and a stale previous-
// video animation could survive a teardown onto the reused fill view.
- (void)hideControlsOverlay {
    self.controlsOverlay.hidden = YES;
    [self.progressFill.layer removeAllAnimations];
}

- (void)handleTap:(UITapGestureRecognizer *)tap {
    if (self.restoring) return;
    if (self.stashedSide != 0) {
        [self unstash];
        return;
    }
    if (self.controlsOverlay.hidden) {
        [self showControlsOverlay];
    } else {
        [self hideControlsOverlay];
    }
}

- (void)handleDoubleTap:(UITapGestureRecognizer *)tap {
    if (self.restoring || self.stashedSide != 0) return;
    // The first tap of the double-tap already toggled the controls overlay
    // (no failure dependency between the recognizers, see buildCardIfNeeded) —
    // hide it again for a clean resize.
    [self hideControlsOverlay];
    [self.controlsTimer invalidate];
    self.controlsTimer = nil;

    // Toggle between the default and large FOOTPRINTS (area), so the zoom feels
    // the same for landscape and portrait. Pick whichever the current area is
    // farther from.
    CGFloat currentArea = self.card.bounds.size.width * self.card.bounds.size.height;
    CGFloat defaultArea = [self areaForLandscapeWidthFraction:kPiPDefaultLandscapeWidthFraction];
    CGFloat largeArea = [self areaForLandscapeWidthFraction:kPiPLargeLandscapeWidthFraction];
    CGFloat targetArea = (fabs(currentArea - defaultArea) < fabs(currentArea - largeArea))
        ? largeArea : defaultArea;

    // Resize anchored to the card's nearest screen corner — when the card
    // sits top-right, its top-right edges stay put and the size change grows
    // or shrinks inward (center-anchored resizing makes a docked card appear
    // to jump away from its corner).
    CGSize newSize = [self cardSizeForArea:targetArea];
    CGRect old = self.card.frame;
    CGRect bounds = self.window.bounds;
    BOOL anchorRight = CGRectGetMidX(old) > bounds.size.width / 2.0;
    BOOL anchorBottom = CGRectGetMidY(old) > bounds.size.height / 2.0;
    CGFloat x = anchorRight ? CGRectGetMaxX(old) - newSize.width : CGRectGetMinX(old);
    CGFloat y = anchorBottom ? CGRectGetMaxY(old) - newSize.height : CGRectGetMinY(old);
    CGPoint center = [self clampedCenter:CGPointMake(x + newSize.width / 2.0, y + newSize.height / 2.0)
                                 forSize:newSize];
    CGRect frame = [self frameForCenter:center size:newSize];

    [self cancelAnimator];
    __weak __typeof(self) weakSelf = self;
    UIViewPropertyAnimator *animator =
        [[UIViewPropertyAnimator alloc] initWithDuration:0.4 dampingRatio:0.85 animations:^{
            weakSelf.card.frame = frame;
        }];
    self.animator = animator;
    [animator startAnimation];
    // Model frame is the target now — record the new footprint + position.
    [self persistCardArea];
    [self persistCardCenter];
}

- (void)restartControlsTimer {
    [self.controlsTimer invalidate];
    __weak __typeof(self) weakSelf = self;
    self.controlsTimer = [NSTimer scheduledTimerWithTimeInterval:kPiPControlsAutoHideDelay
                                                         repeats:NO
                                                           block:^(NSTimer *timer) {
        [weakSelf hideControlsOverlay];
    }];
}

// =============================================================================
// MARK: Controls
// =============================================================================

// Single source of truth for control frames, run on every overlay layout pass
// (bounds changes from pinch/double-tap/rotation) and from syncControlIcons.
//
// Geometry: close/mute pin to the top corners (hit rects end at y=40). The
// center row (play/pause, optionally flanked by the skip buttons) is sized
// down on short cards and lowered just enough that the skip buttons' hit
// rects clear the corner buttons' — at the default ~165x93 card a centered
// 40pt row would reach y=26, deep into the corners' band. When even that
// can't fit collision-free (very short/narrow cards), the skip buttons hide
// and the layout reverts to the original lone centered play/pause.
- (void)layoutOverlayControls {
    UIView *overlay = self.controlsOverlay;
    if (!overlay) return;
    CGFloat w = overlay.bounds.size.width, h = overlay.bounds.size.height;
    if (w < 1 || h < 1) return;

    self.closeButton.frame = CGRectMake(6, 6, 34, 34);
    // The gear rides the same top band (y <= 40) the skip-row layout already
    // keeps the center controls clear of, so it needs no collision handling.
    self.settingsButton.frame = CGRectMake(44, 6, 34, 34);
    self.muteButton.frame = CGRectMake(w - 40, 6, 34, 34);
    // Open in YouTube sits beside the speaker on the same band, where the card is
    // wide enough for four (the smallest card, or a tall Short's, may not be).
    self.youTubeButton.frame = CGRectMake(w - 78, 6, 34, 34);
    self.youTubeButton.hidden = !PiPYouTubePlayer(self.player) || w - 78 < 44 + 34 + 2;
    // A silent GIF has no audio to toggle — hide the mute control for it (also
    // avoids an unmute tap spuriously claiming the Playback session).
    self.muteButton.hidden = self.cardIsGifContent;
    self.progressTrack.frame = CGRectMake(10, h - 9, w - 20, 3);
    [self syncProgressAnimation]; // re-fit the fill (and its animation) to the new track width

    BOOL compact = h < 120; // short card: shrink the row to make room
    CGFloat ppSize = (sPiPSkipButtons && compact) ? 44 : 52;
    CGFloat skipSize = compact ? 36 : 40;

    BOOL showSkips = sPiPSkipButtons;
    CGFloat rowCenterY = h / 2;
    CGFloat offset = ppSize / 2 + 8 + skipSize / 2; // skip-button center to card center
    if (showSkips) {
        CGFloat minRowCenterY = 42 + skipSize / 2;    // skips clear of close/mute (y <= 40)
        CGFloat maxRowCenterY = h - 4 - ppSize / 2;   // row fully on the card
        CGFloat maxOffset = w / 2 - 6 - skipSize / 2; // skips fully on the card
        if (rowCenterY < minRowCenterY) rowCenterY = minRowCenterY;
        if (offset > maxOffset) offset = maxOffset;
        if (rowCenterY > maxRowCenterY || offset < ppSize / 2 + 2 + skipSize / 2) {
            // No collision-free room — drop the skips, restore the lone
            // centered play/pause.
            showSkips = NO;
            ppSize = 52;
            rowCenterY = h / 2;
        }
    }

    if (!self.youTubeButton.hidden && !showSkips && rowCenterY - ppSize / 2 < 42) {
        // Four buttons on the band reach over the middle: play/pause goes below
        // it, smaller if it has to.
        ppSize = MAX(36, MIN(ppSize, h - 4 - 42));
        rowCenterY = 42 + ppSize / 2;
    }

    self.playPauseButton.frame = CGRectMake(w / 2 - ppSize / 2, rowCenterY - ppSize / 2,
                                            ppSize, ppSize);
    self.skipBackButton.hidden = !showSkips;
    self.skipForwardButton.hidden = !showSkips;
    if (showSkips) {
        self.skipBackButton.frame = CGRectMake(w / 2 - offset - skipSize / 2,
                                               rowCenterY - skipSize / 2, skipSize, skipSize);
        self.skipForwardButton.frame = CGRectMake(w / 2 + offset - skipSize / 2,
                                                  rowCenterY - skipSize / 2, skipSize, skipSize);
    }
}

- (void)applyProgressFraction {
    CGRect bounds = self.progressTrack.bounds;
    self.progressFill.frame = CGRectMake(0, 0, bounds.size.width * self.progressFraction,
                                         bounds.size.height);
}

// Continuous progress: rather than stepping the fill once per observer tick,
// park the model at the true position and run ONE linear animation to the
// track's end paced at the player's rate — Core Animation then advances the
// bar every frame. Re-synced (cheaply: cancel + restart from ground truth)
// on every tick, seek, rate change, and layout pass, so drift from stalls or
// resizes never exceeds one correction interval.
- (void)syncProgressAnimation {
    UIView *fill = self.progressFill;
    if (!fill) return;
    [fill.layer removeAllAnimations];
    [self applyProgressFraction]; // model at the true (player-time) position

    if (!sPiPProgressBar || self.progressTrack.hidden || self.controlsOverlay.hidden) return;

    AVPlayer *player = self.player;
    AVPlayerItem *item = player.currentItem;
    if (!player || player.rate <= 0 || !item || !CMTIME_IS_NUMERIC(item.duration)) return;
    // rate is the DESIRED rate — during a rebuffer it stays 1.0 while media
    // time is frozen (timeControlStatus == waiting), and neither the media-
    // time-paced observer nor the rate KVO fires. Animating then would march
    // the bar over a frozen video; stay static until actually playing (the
    // timeControlStatus KVO re-syncs on the stall/resume transitions).
    if (player.timeControlStatus != AVPlayerTimeControlStatusPlaying) return;
    CGFloat duration = CMTimeGetSeconds(item.duration);
    if (duration <= 0) return;
    CGFloat remaining = (duration - CMTimeGetSeconds(item.currentTime)) / player.rate;
    if (remaining <= 0.05) return; // the end notification re-syncs via the time-jump tick

    CGRect bounds = self.progressTrack.bounds;
    CGRect fullFrame = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
    [UIView animateWithDuration:remaining
                          delay:0
                        options:UIViewAnimationOptionCurveLinear
                     animations:^{
        fill.frame = fullFrame;
    } completion:nil];
}

- (void)syncControlIcons {
    UIImageSymbolConfiguration *bigConfig =
        [UIImageSymbolConfiguration configurationWithPointSize:26 weight:UIImageSymbolWeightSemibold];
    UIImageSymbolConfiguration *smallConfig =
        [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold];

    BOOL playing = self.player.rate != 0;
    [self.playPauseButton setImage:[UIImage systemImageNamed:(playing ? @"pause.fill" : @"play.fill")
                                           withConfiguration:bigConfig]
                          forState:UIControlStateNormal];

    BOOL muted = self.player.muted;
    [self.muteButton setImage:[UIImage systemImageNamed:(muted ? @"speaker.slash.fill" : @"speaker.wave.2.fill")
                                      withConfiguration:smallConfig]
                     forState:UIControlStateNormal];

    // Optional extras (settings-gated, re-read on every overlay reveal so
    // settings changes apply to a live card). Skip-button visibility and all
    // frames are owned by the layout pass.
    [self layoutOverlayControls];
    if (sPiPSkipButtons) {
        UIImageSymbolConfiguration *mediumConfig =
            [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightSemibold];
        // Numbered glyphs exist for every offered amount (5/10/15/30); plain
        // gobackward/goforward is a just-in-case fallback.
        UIImage *backImage = [UIImage systemImageNamed:[NSString stringWithFormat:@"gobackward.%ld", (long)sPiPSkipSeconds]
                                      withConfiguration:mediumConfig]
            ?: [UIImage systemImageNamed:@"gobackward" withConfiguration:mediumConfig];
        UIImage *forwardImage = [UIImage systemImageNamed:[NSString stringWithFormat:@"goforward.%ld", (long)sPiPSkipSeconds]
                                         withConfiguration:mediumConfig]
            ?: [UIImage systemImageNamed:@"goforward" withConfiguration:mediumConfig];
        [self.skipBackButton setImage:backImage forState:UIControlStateNormal];
        [self.skipForwardButton setImage:forwardImage forState:UIControlStateNormal];
    }

    self.progressTrack.hidden = !sPiPProgressBar;
    if (sPiPProgressBar) [self updateProgressBar];
}

// Read-only progress strip: filled fraction = currentTime / duration,
// animated continuously between corrections (see syncProgressAnimation).
// Called from the periodic time observer while the overlay is showing, plus
// one-shot refreshes on reveal, rate changes, and after seeks.
- (void)updateProgressBar {
    AVPlayerItem *item = self.player.currentItem;
    CGFloat fraction = 0;
    if (item && CMTIME_IS_NUMERIC(item.duration)) {
        CGFloat duration = CMTimeGetSeconds(item.duration);
        if (duration > 0) {
            fraction = CMTimeGetSeconds(item.currentTime) / duration;
            fraction = MAX(0.0, MIN(1.0, fraction));
        }
    }
    self.progressFraction = fraction;
    [self syncProgressAnimation];
}

- (void)skipBackTapped {
    [self seekBySeconds:-(NSTimeInterval)sPiPSkipSeconds];
}

- (void)skipForwardTapped {
    [self seekBySeconds:(NSTimeInterval)sPiPSkipSeconds];
}

// Relative seek for the skip buttons. Plain AVPlayer seek on the shared
// player — the same operation Apollo's fullscreen scrubber performs — so
// inline state stays consistent. Play/pause state is deliberately untouched
// (system PiP behaves the same way).
- (void)seekBySeconds:(NSTimeInterval)offset {
    AVPlayer *player = self.player;
    AVPlayerItem *item = player.currentItem;
    if (!player || !item) return;

    CGFloat target = CMTimeGetSeconds(item.currentTime) + offset;
    if (target < 0) target = 0;
    if (CMTIME_IS_NUMERIC(item.duration)) {
        CGFloat duration = CMTimeGetSeconds(item.duration);
        // Land forward skips just SHORT of the end, never exactly on it: a
        // seek-to-end on a PAUSED player posts no end notification, so with
        // Loop ON neither Apollo's loop nor anything else would ever move the
        // playhead again and play() would no-op — a dead play button. From
        // duration-0.1 a subsequent play() reaches the end normally and both
        // loop paths behave (loop on replays via didPlayToEnd, loop off parks
        // via the suppression hook + the play button's replay handling).
        if (duration > 0 && target > duration - 0.1) target = MAX(0, duration - 0.1);
    }
    // Zero tolerance: skips land exactly where the label promises (the
    // periodic time observer also fires on the jump, updating the bar).
    [player seekToTime:CMTimeMakeWithSeconds(target, 600)
       toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    [self restartControlsTimer];
}

- (void)playPauseTapped {
    AVPlayer *player = self.player;
    if (!player) return;
    if (player.rate != 0) {
        // Both taps are recorded: a deferred repair applies the latest
        // play/pause decision (a pause stays paused, a later play resumes).
        [self recordPlayDecision:NO];
        // An audible card owns its Playback session even when it got it
        // without the card's own claim (a player adopted already audible):
        // mark it claimed, so play re-raises Playback after Apollo has
        // downgraded the session meanwhile (see the play branch below).
        if ([self cardIsDeliberatelyAudible]) self.sessionClaimedAudibly = YES;
        [player pause];
        // A paused card does not hold the sound: release now, not after the loop-end debounce.
        [self noteExplicitSoundStop:@"paused by the user"];
    } else {
        // With looping off, a finished video is parked at the end; tapping play
        // should replay it from the start rather than no-op at the last frame.
        // Gated on Loop being off so a video the user merely paused near the
        // end (loop on) resumes from the pause point instead of rewinding.
        // Exception: parked at the EXACT end (a paused seek-to-end — system
        // PiP's own skip controls can do this), play() is a dead no-op with
        // either loop setting, so always rewind from there.
        if ((!sPiPLoop && PiPPlayerStoppedAtEnd(player)) || PiPPlayerParkedAtExactEnd(player)) {
            [player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
        }
        [self recordPlayDecision:YES];
        if (self.pausedForOtherVideo) {
            // PiP Keeps Sound: another video took the sound and paused the
            // card. Play takes it back — the card comes back audible, and the
            // rate/muted KVO then reports the claim, which silences the feed.
            self.pausedForOtherVideo = NO;
            [self recordSoundDecision:YES]; // the play takes the sound back
            ApolloLog(@"[PiP] Play on a card paused for another video — taking the sound back");
            [self unmuteCardClaimingSessionAboutToPlay:YES];
        } else if (!player.muted && !self.cardIsGifContent && self.sessionClaimedAudibly) {
            // An audible card the user paused released the sound, so Apollo
            // may have downgraded the session to Ambient meanwhile (which
            // silences AVPlayer even unmuted). Re-raise Playback through the
            // claim path before playing, so it resumes audible; the rate KVO
            // then reports the claim, which silences the feed.
            ApolloLog(@"[PiP] Play on an audible card the user paused — re-claiming the Playback session");
            [self recordSoundDecision:YES]; // the play takes the sound back
            [self unmuteCardClaimingSessionAboutToPlay:YES];
        }
        // The user's play is a fresh start after a lost session: the rate KVO
        // that follows may claim the sound again through -cardHoldsSound.
        if (self.sessionLost) {
            self.sessionLost = NO;
            ApolloLog(@"[PiP] Play after a lost audio session — the card can claim the sound again");
        }
        [player play];
    }
    [self restartControlsTimer];
}

// Decision records (see decisionClock). Everything runs on the main thread.
- (void)recordPlayDecision:(BOOL)play {
    self.decisionClock++;
    self.playDecisionAt = self.decisionClock;
    self.latestPlayDecisionIsPlay = play;
}

- (void)recordSoundDecision:(BOOL)audible {
    self.decisionClock++;
    self.soundDecisionAt = self.decisionClock;
    self.latestSoundDecisionIsAudible = audible;
}

- (void)unmuteCardClaimingSession {
    [self unmuteCardClaimingSessionAboutToPlay:NO];
}

// aboutToPlay: the caller plays the card right after (-playPauseTapped), so
// it sounds even though its rate still reads 0 here.
- (void)unmuteCardClaimingSessionAboutToPlay:(BOOL)aboutToPlay {
    AVPlayer *player = self.player;
    if (!player) return;
    // The video the card yielded to (a fullscreen viewer's player, a comments
    // header the user unmuted with its button, or the feed video that took
    // the sound) goes quiet FIRST, so the two are never audible together. The
    // claim the unmute below triggers arrives a main-queue turn later (the
    // muted/rate KVO is dispatched), which is too late for this one. A paused
    // card that is only being unmuted makes no sound yet and does not hold
    // the sound: the yielded-to video keeps it, and stays recorded so the
    // card's play takes it back (-playPauseTapped re-claims through here).
    AVPlayer *yielded = self.yieldedToPlayer;
    if (yielded && yielded != player && !yielded.muted && !self.cardIsGifContent) {
        if (player.rate != 0 || aboutToPlay) {
            self.yieldedToPlayer = nil;
            ApolloLog(@"[PiP] Card taking the sound back - silencing the video it had yielded to (%p) before unmuting", yielded);
            ApolloVideoUnmute_SilenceYieldedPlayerForPiPClaim(yielded);
        } else {
            ApolloLog(@"[PiP] Paused card unmuted - the video it yielded to (%p) keeps the sound until the card plays", yielded);
        }
    } else {
        self.yieldedToPlayer = nil;
    }
    if (PiPYouTubePlayer(player)) {
        BOOL wasMuted = player.muted;
        [player setMuted:NO];
        if (!wasMuted) [self noteSoundHoldingChanged];
        return;
    }
    // Session must be Playback + active first — Apollo's default Ambient
    // silences AVPlayer audio even with muted == NO (mirrors the native unmute
    // sub_100341894).
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback
                    mode:AVAudioSessionModeDefault options:0 error:nil];
    [session setActive:YES withOptions:0 error:nil];
    // Before the unmute, so the muted KVO's -noteSoundHoldingChanged already
    // sees a deliberately audible card (see -cardHoldsSound). The session was
    // just re-activated, so a lost-session mark no longer applies.
    self.sessionClaimedAudibly = YES;
    self.sessionLost = NO;
    BOOL wasMuted = player.muted;
    [player setMuted:NO];
    if (self.richMediaNode) ApolloVideoUnmute_SyncMuteButtonIcon(self.richMediaNode, NO);
    // An already-unmuted player sends no muted KVO; the claimed session alone
    // may have made it hold the sound. The claim
    // (ApolloVideoUnmute_PiPClaimedSound) silences the feed's audible video
    // and any auto-unmuted one.
    if (!wasMuted) [self noteSoundHoldingChanged];
}

- (void)unmuteOnOpenIfWantedForExplicitEntry:(BOOL)explicitEntry {
    AVPlayer *player = self.player;
    if (!self.active || !player) return;
    // "Muted" in the deliberate sense: a fresh comments player can read
    // muted == NO while Apollo's Ambient session keeps it silent, and that card
    // must open with sound too. An already audible card has nothing to do.
    if (PiPPlayerIsDeliberatelyAudible(player)) return;
    if (!ApolloPiPShouldUnmuteOnOpen((ApolloPiPUnmuteOnOpen)sPiPUnmuteOnOpen, explicitEntry,
                                     self.cardIsGifContent, PiPOtherAppIsPlayingAudio())) {
        return;
    }
    ApolloLog(@"[PiP] Unmute When Opened (mode=%ld, explicit=%d, origin=%@, muted=%d) - unmuting the card",
              (long)sPiPUnmuteOnOpen, (int)explicitEntry, PiPCardOriginName(self.cardOrigin),
              (int)player.muted);
    // Automatic: never NoteFeedMuteButtonChoice (Remember counts taps only).
    [self unmuteCardClaimingSession];
}

- (void)resumeIfPausedShortlyAfterMute {
    NSUInteger generation = self.generation;
    NSUInteger epoch = self.handoffRepairEpoch;
    NSUInteger clock = self.decisionClock;
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ApolloPiPController *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.active || strongSelf.generation != generation) return;
        // Backgrounding since then ends the net; a card paused for another
        // video stays paused; a pause decided since (a pause tap, PiP Keeps
        // Sound) must stick, while a play decided since resumes anyway.
        if (strongSelf.handoffRepairEpoch != epoch || strongSelf.pausedForOtherVideo) return;
        if (!ApolloPiPHandoffShouldPlay(YES, strongSelf.playDecisionAt > clock,
                                        strongSelf.latestPlayDecisionIsPlay)) return;
        AVPlayer *current = strongSelf.player;
        if (current && current.rate == 0) {
            ApolloLog(@"[PiP] Player got paused ~150ms after mute — resuming");
            [current play];
        }
    });
}

// Opens General → Media → Picture-in-Picture via the route registry. The card
// lives in its own window and stays up over the settings screen, so toggles
// (skip buttons, progress bar) can be watched take effect live.
- (void)settingsTapped {
    ApolloSettingsRouteOpen(@"picture-in-picture");
    [self restartControlsTimer];
}

- (void)youTubeTapped {
    [PiPYouTubePlayer(self.player) openInYouTube];
    [self restartControlsTimer];
}

- (void)muteTapped {
    AVPlayer *player = self.player;
    if (!player) return;
    // A sound decision, not a playback one: a pending fullscreen fixup applies
    // it (a mute keeps the card silent, an unmute makes it audible) while its
    // rate repair still resumes the card. A muted player is being unmuted, so
    // the decision is audible; read before the branch below changes it.
    [self recordSoundDecision:player.muted];
    // The user set the card's sound themselves: a pause for another video no
    // longer decides what play does.
    self.pausedForOtherVideo = NO;
    if (player.muted) {
        // The user's deliberate unmute: it overrides a feed "muted by the
        // user" mark on this video (the hand-back reads that mark).
        ApolloVideoUnmute_NoteCardUnmutedByUser(player);
        [self unmuteCardClaimingSession];
    } else {
        BOOL wasPlaying = player.rate != 0;
        ApolloVideoUnmute_ClearProtectionIfPlayer(player);
        [player setMuted:YES];
        if (self.richMediaNode) ApolloVideoUnmute_SyncMuteButtonIcon(self.richMediaNode, YES);
        // The user muted the card: it stops holding the sound now, not after
        // the loop-end debounce, so the feed and the conflict rules see it.
        [self noteExplicitSoundStop:@"muted by the user"];
        // Deliberately do NOT touch the audio session here. Deactivating it —
        // even after a synchronous pause — raises an ASYNC media-services
        // interruption that would re-pause the player a beat later. The session
        // is handed back when the PiP closes (after a real pause);
        // sessionClaimedAudibly stays set for that.
        if (wasPlaying) {
            // Safety net: if anything (interruption, dance stragglers) paused
            // the player right after the mute, resume it.
            [self resumeIfPausedShortlyAfterMute];
        }
    }
    // "Remember" follows the user's taps: a speaker tap on a feed-origin card is the user's choice, in both directions. NoteFeedMuteButtonChoice
    // is itself gated on Remember mode. Only this tap path writes it.
    if (ApolloPiPTapCountsTowardFeedRemember(self.cardOrigin)) {
        ApolloLog(@"[PiP] Card speaker tap (origin=feed, now %@) - noting it for feed Remember",
                  player.muted ? @"muted" : @"audible");
        ApolloVideoUnmute_NoteFeedMuteButtonChoice(!player.muted);
    }
    [self restartControlsTimer];
}

- (void)closeTapped {
    if (self.restoring) return;
    // A card closed over its visible home (a pinned card whose home never left
    // the screen, or a hold with Return Video to Post OFF) is closed over that
    // very home: hand the video back playing (as feed autoplay would) instead
    // of leaving a paused, muted video in a visible cell. The teardown's
    // -unpin unhides the home's layers.
    BOOL pinnedOverHome = self.pinned && !self.pinnedHomeLeftScreen;
    ApolloYouTubePostPlayer *youTube = PiPYouTubePlayer(self.player);
    // (A YouTube video has no layers to hold: its post is on screen or not.)
    BOOL keepPlaying = youTube ? [youTube postIsOnScreen] : (pinnedOverHome || self.homeVisibleUnderCard);
    // A comments header is only a home while it is on screen. Going back to the
    // feed leaves the pin and the hold set (the card floats on), and playing on
    // from there would be sound with no video anywhere.
    BOOL overCommentsHeader = self.homeVisibleUnderCard ? self.heldHomeIsCommentsHeader
                                                        : (self.cardOrigin == ApolloPiPCardOriginComments);
    if (keepPlaying && overCommentsHeader && !youTube) {
        id header = self.homeVisibleUnderCard ? self.heldHomeRichMediaNode : self.richMediaNode;
        if (!ApolloVideoUnmute_CommentsHeaderIsOnScreen(header, self.player, self.link)) {
            ApolloLog(@"[PiP] Closing a comments card whose header is no longer on screen - stopping its video");
            keepPlaying = NO;
        }
    }
    // Which home the video goes back to. A hold recorded it; a pinned card
    // with no visible event since its takeover is over the home it was pinned
    // from, which its origin names.
    BOOL heldOverFeed = self.homeVisibleUnderCard && !self.heldHomeIsCommentsHeader;
    BOOL overFeedHome = self.homeVisibleUnderCard ? heldOverFeed
                                                  : (self.cardOrigin != ApolloPiPCardOriginComments);
    // Closing over a still-visible feed home: the video goes back to its cell
    // playing, but muted — the card's sound does not carry over. The card's
    // release then re-applies "Unmute Videos in Feed" to the visible feed on
    // the next turn, which is what decides whether it (or another feed video)
    // gets the sound. Muted at the tap, so the sound stops with the close.
    // This holds for a comments-origin card held over its feed cell too (a
    // back-pop with the toggle OFF): the video goes back to the feed. A card
    // over its comments header is left as it is: its teardown applies
    // "Unmute Videos in Comments" to the header instead.
    if (keepPlaying && overFeedHome && self.player && !youTube) {
        // The held cell's nodes when a hold recorded them (nil once freed:
        // the unmute side falls back to the player's tracked inline node).
        id homeRichMediaNode = heldOverFeed ? self.heldHomeRichMediaNode : self.richMediaNode;
        id homeVideoNode = heldOverFeed ? self.heldHomeVideoNode : self.videoNode;
        ApolloLog(@"[PiP] Closing over the visible feed home (origin=%@, pinned=%d, held=%d) — muting the handed-back video, the feed's setting decides its sound",
                  PiPCardOriginName(self.cardOrigin), (int)pinnedOverHome, (int)self.homeVisibleUnderCard);
        ApolloVideoUnmute_FeedVideoClosedOverFromPiP(homeRichMediaNode, homeVideoNode, self.player);
        self.closedOverFeedHome = YES;
        // A card paused because another video took the sound ("When Another
        // Video Gets Sound") goes back playing, as feed autoplay would have
        // it: that pause was the conflict's, not the user's, and it ends with
        // the card. Muted just above, so it resumes silent. A pause the user
        // made stays a pause, and a playing card simply plays on.
        if (self.pausedForOtherVideo && self.player.rate == 0) {
            ApolloLog(@"[PiP] Closing over the visible feed home — the card was paused for another video's sound, resuming the handed-back video (muted)");
            PiPRewindIfStoppedAtEnd(self.player);
            [self.player play];
        }
    } else if (keepPlaying && !youTube) {
        ApolloLog(@"[PiP] Closing over the visible comments header (origin=%@, pinned=%d, held=%d) — header sound per Unmute Videos in Comments",
                  PiPCardOriginName(self.cardOrigin), (int)pinnedOverHome, (int)self.homeVisibleUnderCard);
    }
    if (!self.cardRevealed) {
        [self teardownKeepPlaying:keepPlaying];
        return;
    }
    // Quick shrink-and-fade before teardown — reuse the restoring guards so
    // gestures/visibility events can't interfere mid-animation.
    self.restoring = YES;
    self.card.userInteractionEnabled = NO;
    [self cancelAnimator];
    [self hideControlsOverlay];
    __weak __typeof(self) weakSelf = self;
    UIViewPropertyAnimator *animator =
        [[UIViewPropertyAnimator alloc] initWithDuration:0.2
                                                   curve:UIViewAnimationCurveEaseIn
                                              animations:^{
            weakSelf.card.alpha = 0.0;
            weakSelf.card.transform = CGAffineTransformMakeScale(0.85, 0.85);
        }];
    [animator addCompletion:^(UIViewAnimatingPosition finalPosition) {
        [weakSelf teardownKeepPlaying:keepPlaying];
    }];
    self.animator = animator;
    [animator startAnimation];
}

// =============================================================================
// MARK: Player observation
// =============================================================================

- (void)installPlayerObservers {
    [self removePlayerObservers];
    AVPlayer *player = self.player;
    if (!player) return;
    [player addObserver:self forKeyPath:@"rate"
                options:NSKeyValueObservingOptionNew context:kPiPRateContext];
    [player addObserver:self forKeyPath:@"muted"
                options:NSKeyValueObservingOptionNew context:kPiPMutedContext];
    // Stall/resume transitions (rebuffering keeps rate at 1.0 while media time
    // freezes) — re-sync the progress animation so it never animates a stall.
    [player addObserver:self forKeyPath:@"timeControlStatus"
                options:NSKeyValueObservingOptionNew context:kPiPTimeControlContext];
    [self.playerView.playerLayer addObserver:self forKeyPath:@"readyForDisplay"
                                     options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionInitial
                                     context:kPiPReadyContext];

    // Progress-bar ticks (4 Hz, also fired on seeks/time jumps). Installed
    // unconditionally while PiP is active so toggling the setting mid-session
    // just works; the block is a near-free early-out when not needed.
    __weak __typeof(self) weakSelf = self;
    self.timeObserverToken = [player addPeriodicTimeObserverForInterval:CMTimeMake(1, 4)
                                                                  queue:dispatch_get_main_queue()
                                                             usingBlock:^(CMTime time) {
        __typeof(self) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.active) return;
        if (!sPiPProgressBar || strongSelf.controlsOverlay.hidden) return;
        [strongSelf updateProgressBar];
    }];

    self.observedPlayer = player;
    self.observingPlayer = YES;
}

- (void)removePlayerObservers {
    if (!self.observingPlayer) return;
    if (self.timeObserverToken) {
        @try {
            [self.observedPlayer removeTimeObserver:self.timeObserverToken];
        } @catch (NSException *exception) {
            ApolloLogError(@"[PiP] removeTimeObserver exception: %@", exception);
        }
        self.timeObserverToken = nil;
    }
    @try {
        [self.observedPlayer removeObserver:self forKeyPath:@"rate" context:kPiPRateContext];
        [self.observedPlayer removeObserver:self forKeyPath:@"muted" context:kPiPMutedContext];
        [self.observedPlayer removeObserver:self forKeyPath:@"timeControlStatus" context:kPiPTimeControlContext];
        [self.playerView.playerLayer removeObserver:self forKeyPath:@"readyForDisplay" context:kPiPReadyContext];
    } @catch (NSException *exception) {
        ApolloLogError(@"[PiP] removeObserver exception: %@", exception);
    }
    self.observedPlayer = nil;
    self.observingPlayer = NO;
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    if (context == kPiPRateContext || context == kPiPMutedContext) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.active && !self.controlsOverlay.hidden) [self syncControlIcons];
            // Play/pause, loop end/restart, mute/unmute: re-evaluate whether
            // the card holds the sound (claim / debounced release).
            [self noteSoundHoldingChanged];
        });
        return;
    }
    if (context == kPiPTimeControlContext) {
        // Stall began or playback resumed: freeze the bar at ground truth /
        // restart the linear animation. Only matters while the bar is showing.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.active && sPiPProgressBar && !self.controlsOverlay.hidden) {
                [self updateProgressBar];
            }
        });
        return;
    }
    if (context == kPiPReadyContext) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.active && self.playerView.playerLayer.readyForDisplay) {
                [self revealCard];
            }
        });
        return;
    }
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

// =============================================================================
// MARK: Native (system) PiP — optional handoff on app exit
// =============================================================================

- (void)setupNativePiP {
    if (@available(iOS 15.0, *)) {
        if (self.nativePiP || PiPYouTubePlayer(self.player)) return;
        if (![AVPictureInPictureController isPictureInPictureSupported]) {
            ApolloLog(@"[PiP] Native PiP not supported on this device");
            return;
        }

        // Audible card (sessionClaimedAudibly, race-proof unlike raw
        // player.muted): re-assert the exclusive claim its unmute already
        // holds — a no-op re-set, never a fresh interruption. Muted/GIF cards:
        // mixable claim, only when no other audio is playing (music wins;
        // mirrors the inline arm). Must precede controller creation — AVKit
        // never auto-starts an Ambient-born controller.
        AVAudioSession *session = [AVAudioSession sharedInstance];
        if (self.sessionClaimedAudibly) {
            [session setCategory:AVAudioSessionCategoryPlayback
                            mode:AVAudioSessionModeDefault options:0 error:nil];
            [session setActive:YES withOptions:0 error:nil];
        } else if (![session.category isEqualToString:AVAudioSessionCategoryPlayback]
                   && !session.isOtherAudioPlaying) {
            PiPClaimMixablePlaybackSession();
        }

        AVPictureInPictureControllerContentSource *source =
            [[AVPictureInPictureControllerContentSource alloc] initWithPlayerLayer:self.playerView.playerLayer];
        AVPictureInPictureController *controller =
            [[AVPictureInPictureController alloc] initWithContentSource:source];
        controller.delegate = (id<AVPictureInPictureControllerDelegate>)self;
        controller.canStartPictureInPictureAutomaticallyFromInline = YES;
        self.nativePiP = controller;
        self.nativePiPBornUnderPlayback =
            [[AVAudioSession sharedInstance].category isEqualToString:AVAudioSessionCategoryPlayback];
        ApolloLog(@"[PiP] Native PiP controller armed (auto-start on background, playbackBorn=%d)",
                  (int)self.nativePiPBornUnderPlayback);
    }
}

- (void)destroyNativePiP {
    if (@available(iOS 15.0, *)) {
        AVPictureInPictureController *controller = self.nativePiP;
        if (!controller) return;
        if (controller.pictureInPictureActive) {
            [controller stopPictureInPicture];
        }
        controller.delegate = nil;
        self.nativePiP = nil;
    }
}

// ---------------------------------------------------------------------------
// Inline-playback native PiP: armed on Apollo's OWN inline AVPlayerLayer while
// an eligible comments video plays on screen (no floating card involved), so
// swiping to the home screen mid-watch hands the inline video to system PiP.
//
// Scope: a back-pop DISARMS (the comments cell's Invisible event fires while
// the app is still active), so the controller never carries into the feed on
// its own. Feed videos arm only through the mute-button unmute path
// (ApolloPiP_NoteInlineVideoAudible) — deliberate engagement with one video.
// Untouched muted feed autoplay can therefore never reach system PiP.
// ---------------------------------------------------------------------------

- (BOOL)isInlineNativePiPActive {
    if (@available(iOS 15.0, *)) {
        return self.inlineNativePiP != nil && self.inlineNativePiP.pictureInPictureActive;
    }
    return NO;
}

- (void)armInlineNativePiPForVideoNode:(id)videoNode player:(AVPlayer *)player {
    if (@available(iOS 15.0, *)) {
        if (self.active) return; // the floating card's controller owns native PiP
        // Apollo's fullscreen viewer shares this player (feed autoplay) and its
        // own controller starts system PiP for it; a second controller armed
        // here would be paired with a failsafe that pauses Apollo's PiP away.
        // A controller armed earlier for this same player (feed unmute) is
        // retired too, so it can't compete with the viewer's at a home swipe.
        // The disarm helper leaves an active PiP alone; one that is still
        // starting is not torn down mid-start, and an active one can't be
        // retired now — either way the retire is deferred until the start
        // settles or the PiP stops.
        if (ApolloVideoUnmute_IsPlayerPresentedFullscreen(player)) {
            BOOL retiringArmed = (self.inlineNativePlayer == player);
            if (retiringArmed && (self.inlineNativePiPStarting || self.inlineNativePiP.pictureInPictureActive)) {
                self.inlineNativePiPDisarmWhenIdle = YES;
                ApolloLog(@"[PiP] Inline native PiP is starting or active — fullscreen retire deferred until the start settles or the PiP stops");
            } else if (retiringArmed) {
                [self disarmInlineNativePiPIfIdle];
            }
            ApolloLog(@"[PiP] Not arming inline native PiP — player %p is presented fullscreen (Apollo's viewer owns PiP for it); retired armed inline controller: %@", player, retiringArmed ? @"yes" : @"no");
            return;
        }
        NSMutableArray *ownControllers = [NSMutableArray array];
        if (self.inlineNativePiP) [ownControllers addObject:self.inlineNativePiP];
        if (self.nativePiP) [ownControllers addObject:self.nativePiP];
        if (PiPOtherControllerActiveForPlayer(nil, ownControllers)) {
            ApolloLog(@"[PiP] Not arming inline native PiP — another PiP is already active");
            return;
        }
        if (self.inlineNativePiP) {
            if (self.inlineNativePlayer == player) {
                // Already armed on this player — but rebind the bookkeeping node
                // if it changed. On a back-pop the shared layer is reclaimed from
                // the comments cell into the FEED cell (same AVPlayer, different
                // videoNode); refreshing the node keeps disarm decisions keyed on
                // the current cell, so the comments cell's later Invisible event
                // (which compares against inlineNativeVideoNode) no longer
                // disarms it out from under the feed.
                self.inlineNativeVideoNode = videoNode;
                // Heal an Ambient-born controller (music was playing at arm
                // time, so the claim was skipped and AVKit will never
                // auto-start it): if the audio has gone idle since — this
                // re-runs on every visibility tick — fall through to recreate
                // it under a proper claim.
                AVAudioSession *session = [AVAudioSession sharedInstance];
                if ([session.category isEqualToString:AVAudioSessionCategoryPlayback]
                    || session.isOtherAudioPlaying
                    || self.inlineNativePiP.pictureInPictureActive) {
                    return;
                }
                ApolloLog(@"[PiP] Audio idle now — recreating Ambient-born inline controller");
                [self disarmInlineNativePiPIfIdle];
            } else {
                if (self.inlineNativePiP.pictureInPictureActive) return; // never retarget mid-PiP
                [self disarmInlineNativePiPIfIdle];
            }
        }
        if (![AVPictureInPictureController isPictureInPictureSupported]) return;

        SEL playerLayerSel = @selector(playerLayer);
        if (![videoNode respondsToSelector:playerLayerSel]) return;
        id layer = ((id (*)(id, SEL))objc_msgSend)(videoNode, playerLayerSel);
        if (![layer isKindOfClass:[AVPlayerLayer class]]) return;

        // Claim BEFORE creating the controller — AVKit never auto-starts an
        // Ambient-born controller (device-confirmed: deferring the claim to
        // willResignActive/didEnterBackground produced no PiP). Only when no
        // other audio is playing: with music on, the muted video's System PiP
        // yields (the heals and claimHandoffSessionIfNeeded re-check once the
        // music stops).
        AVAudioSession *session = [AVAudioSession sharedInstance];
        if (![session.category isEqualToString:AVAudioSessionCategoryPlayback]
            && !session.isOtherAudioPlaying) {
            ApolloLog(@"[PiP] Inline arm: claiming Playback+Mix session (idle audio, was=%@)",
                      session.category);
            PiPClaimMixablePlaybackSession();
        }

        AVPictureInPictureControllerContentSource *source =
            [[AVPictureInPictureControllerContentSource alloc] initWithPlayerLayer:(AVPlayerLayer *)layer];
        AVPictureInPictureController *controller =
            [[AVPictureInPictureController alloc] initWithContentSource:source];
        controller.delegate = (id<AVPictureInPictureControllerDelegate>)self;
        controller.canStartPictureInPictureAutomaticallyFromInline = YES;
        self.inlineNativePiP = controller;
        self.inlineNativePiPStarting = NO; // a fresh controller has not started anything
        self.inlineNativePiPDisarmWhenIdle = NO;
        self.inlineNativePlayer = player;
        self.inlineNativeVideoNode = videoNode;
        self.inlineNativePiPBornUnderPlayback =
            [[AVAudioSession sharedInstance].category isEqualToString:AVAudioSessionCategoryPlayback];
        ApolloLog(@"[PiP] Inline native PiP armed on player %p (playbackBorn=%d)",
                  player, (int)self.inlineNativePiPBornUnderPlayback);
    }
}

// Off-event retry for the fresh-navigation case: poll a few times until the
// player exists and is playing, then arm. Mirrors the unmute feature's 500ms
// player-not-ready retry (same underlying Apollo timing).
- (void)retryInlineArmForCell:(id)cellNode videoNode:(id)videoNode attempts:(NSUInteger)attempts {
    __weak id weakCell = cellNode;
    __weak id weakVideo = videoNode;
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __typeof(self) strongSelf = weakSelf;
        id cell = weakCell;
        id video = weakVideo;
        if (!strongSelf || !cell || !video) return;

        void (^finish)(void) = ^{
            objc_setAssociatedObject(cell, kPiPArmRetryPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        };

        if (!sPiPNativeEnabled || strongSelf.active) {
            finish();
            return;
        }
        AVPlayer *player = ApolloVideoUnmute_GetPlayerFromVideoNode(video);
        if (player && player.rate != 0) {
            // Deliberate-unmute gate, not raw player.muted — see the visibility
            // handler; the retry window (fresh player, +0.5–2s) is exactly when
            // muted reads NO for silent videos (issue #560).
            if (!(sPiPActivationMode == ApolloPiPActivationModeUnmutedOnly
                  && !PiPPlayerIsDeliberatelyAudible(player))
                && PiPIsEligibleForInlineNativePiP(video, player)
                && PiPIsVideoMidpointVisible(video, cell)) {
                ApolloLog(@"[PiP] Inline arm retry: player ready — arming");
                [strongSelf armInlineNativePiPForVideoNode:video player:player];
            }
            finish();
            return;
        }
        if (attempts > 1) {
            [strongSelf retryInlineArmForCell:cell videoNode:video attempts:attempts - 1];
        } else {
            ApolloLog(@"[PiP] Inline arm retry: player never became ready — giving up");
            finish();
        }
    });
}

- (void)disarmInlineNativePiPIfIdle {
    if (@available(iOS 15.0, *)) {
        AVPictureInPictureController *controller = self.inlineNativePiP;
        if (!controller) return;
        if (controller.pictureInPictureActive) return; // system PiP running — leave it
        controller.delegate = nil;
        self.inlineNativePiP = nil;
        self.inlineNativePiPStarting = NO;
        self.inlineNativePiPDisarmWhenIdle = NO;
        self.inlineNativePlayer = nil;
        self.inlineNativeVideoNode = nil;
        ApolloLog(@"[PiP] Inline native PiP disarmed");
    }
}

// Settles a retire the fullscreen guard deferred. Fullscreen may have been
// dismissed since, and the feed may have reclaimed the player — then this
// controller is the feed's legitimate one again, so only retire it while
// fullscreen still owns the player.
- (void)carryOutDeferredInlineNativePiPRetire {
    self.inlineNativePiPDisarmWhenIdle = NO;
    if (ApolloVideoUnmute_IsPlayerPresentedFullscreen(self.inlineNativePlayer)) {
        ApolloLog(@"[PiP] Carrying out the deferred fullscreen retire");
        [self disarmInlineNativePiPIfIdle];
    } else {
        ApolloLog(@"[PiP] Deferred fullscreen retire dropped — fullscreen no longer owns the player; keeping the inline controller");
    }
}

- (void)pictureInPictureControllerWillStartPictureInPicture:(AVPictureInPictureController *)controller {
    ApolloLog(@"[PiP] Native PiP starting — hiding in-app card");
    self.card.hidden = YES;
    if (controller == self.inlineNativePiP) self.inlineNativePiPStarting = YES;
}

- (void)pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController *)controller {
    if (controller == self.inlineNativePiP) {
        // pictureInPictureActive is YES from here, which guards the disarm on its own.
        self.inlineNativePiPStarting = NO;
        ApolloLog(@"[PiP] Inline native PiP started");
    }
}

- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)controller {
    ApolloLog(@"[PiP] Native PiP stopped");
    if (controller == self.inlineNativePiP) self.inlineNativePiPStarting = NO;
    // X-closed from the home screen (app still backgrounded): the handoff is
    // over and the player is stopped — release the handoff claim so music we
    // paused gets its resume cue now. A stop that restores into the app runs
    // after willEnterForeground already released it (no-op here).
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) {
        [self releaseHandoffSessionClaim];
    } else {
        // PiP collapsed back into the running app: the foreground release and
        // the didBecomeActive heal both ran while PiP was still active (the
        // heal skips then), leaving an armed controller on an Ambient session
        // — heal now that it's idle, or the next home-swipe gets no PiP.
        [self healAmbientBornControllersIfAudioIdle];
    }
    if (self.active && self.cardRevealed) self.card.hidden = NO;
    // Inline system PiP dismissed with the clip parked at its end (Loop off,
    // e.g. X-closed from the home screen — handleDidBecomeActive's rewind
    // only covers PiP still active at app activation): rewind so Apollo's
    // next inline play() isn't a dead no-op. No play() here — the app may
    // still be backgrounded.
    if (controller == self.inlineNativePiP) {
        PiPRewindIfStoppedAtEnd(self.inlineNativePlayer);
        // The fullscreen guard asked to retire this controller while it was
        // starting or active; the PiP has stopped now, so settle that (after
        // the rewind above, which needs inlineNativePlayer).
        if (self.inlineNativePiPDisarmWhenIdle) {
            ApolloLog(@"[PiP] Inline PiP stopped — settling the deferred fullscreen retire");
            [self carryOutDeferredInlineNativePiPRetire];
        }
    }
}

- (void)pictureInPictureController:(AVPictureInPictureController *)controller
restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:(void (^)(BOOL))completionHandler {
    ApolloLog(@"[PiP] Native PiP restore requested — showing in-app card");
    if (self.active && self.cardRevealed) self.card.hidden = NO;
    completionHandler(YES);
}

- (void)pictureInPictureController:(AVPictureInPictureController *)controller
    failedToStartPictureInPictureWithError:(NSError *)error {
    ApolloLogError(@"[PiP] Native PiP failed to start: %@", error);
    if (controller == self.inlineNativePiP) {
        self.inlineNativePiPStarting = NO;
        if (self.inlineNativePiPDisarmWhenIdle) {
            ApolloLog(@"[PiP] Inline start failed — settling the deferred fullscreen retire");
            [self carryOutDeferredInlineNativePiPRetire];
        }
    }
}

// =============================================================================
// MARK: App lifecycle
// =============================================================================

// Resign-time re-check of the handoff session (issue #560). Auto-start needs
// an ACTIVE Playback session when iOS evaluates the handoff (between
// willResignActive and didEnterBackground — the latter is too late,
// device-confirmed), but a claim must interrupt nobody:
//   • exclusive Playback held (deliberate unmute): already active — skip.
//   • mixable Playback standing (our earlier claim): re-activate — harmless
//     on an already-Playback session (device-confirmed).
//   • Ambient + no other audio: flip + activate — interrupts no one.
//   • Ambient + other audio: SKIP — the muted video's PiP yields to the
//     user's music (the OS won't allow both; unmuted videos still PiP via
//     their unmute's own claim).
- (void)claimHandoffSessionIfNeeded {
    if (@available(iOS 15.0, *)) {
        BOOL inlineCandidate = self.inlineNativePiP != nil
            && self.inlineNativePlayer != nil && self.inlineNativePlayer.rate != 0;
        BOOL cardCandidate = self.active && sPiPNativeEnabled && self.nativePiP != nil
            && self.player != nil && self.player.rate != 0;
        if (!inlineCandidate && !cardCandidate) return;

        AVAudioSession *session = [AVAudioSession sharedInstance];
        if ([session.category isEqualToString:AVAudioSessionCategoryPlayback]) {
            if (!(session.categoryOptions & AVAudioSessionCategoryOptionMixWithOthers)) {
                return; // exclusive claim held by a deliberate unmute — already active
            }
            ApolloLog(@"[PiP] Resign with %@ handoff candidate — re-activating standing Playback+Mix session",
                      inlineCandidate ? @"inline" : @"card");
            [session setActive:YES withOptions:0 error:nil];
            self.handoffSessionClaimed = YES;
            return;
        }
        if (session.isOtherAudioPlaying) {
            ApolloLog(@"[PiP] Resign with %@ handoff candidate — other audio playing, NOT claiming (muted-video PiP yields to the user's audio)",
                      inlineCandidate ? @"inline" : @"card");
            return;
        }
        ApolloLog(@"[PiP] Resign with %@ handoff candidate — claiming Playback+Mix session (no other audio, was=%@)",
                  inlineCandidate ? @"inline" : @"card", session.category);
        PiPClaimMixablePlaybackSession();
        self.handoffSessionClaimed = YES;

        // Recreate an AMBIENT-born controller under the fresh claim.
        // Best-effort only: AVKit needs runloop time after birth to allow
        // auto-start (a resign-time rebuild logged possible=0), so the heals
        // are the real fix — this catches audio that went idle in the final
        // moments. A PLAYBACK-born controller whose session merely dipped
        // (mute dance after a re-mute) stays viable: the claim above suffices,
        // and destroying it would swap a working controller for a doomed one.
        if (inlineCandidate && !self.inlineNativePiPBornUnderPlayback) {
            id videoNode = self.inlineNativeVideoNode;
            AVPlayer *player = self.inlineNativePlayer;
            [self disarmInlineNativePiPIfIdle];
            [self armInlineNativePiPForVideoNode:videoNode player:player];
            ApolloLog(@"[PiP] Recreated Ambient-born inline controller after late claim (possible=%d)",
                      (int)self.inlineNativePiP.isPictureInPicturePossible);
        } else if (cardCandidate && !self.nativePiPBornUnderPlayback) {
            [self destroyNativePiP];
            [self setupNativePiP];
            ApolloLog(@"[PiP] Recreated Ambient-born card controller after late claim (possible=%d)",
                      (int)self.nativePiP.isPictureInPicturePossible);
        }
    }
}

// Hand back a handoff claim that no longer serves anything (System PiP never
// started, or was closed from the home screen): the fresh activation can have
// paused the user's music (see claimHandoffSessionIfNeeded), and only a
// deactivation with NotifyOthersOnDeactivation gives it the resume cue.
- (void)releaseHandoffSessionClaim {
    if (!self.handoffSessionClaimed) return;
    self.handoffSessionClaimed = NO;
    // Only ours to release: a deliberate unmute may have claimed the session
    // exclusively since we activated (its lifecycle belongs to Apollo's mute
    // dance, not to us) — never downgrade a non-mixable Playback session.
    AVAudioSession *current = [AVAudioSession sharedInstance];
    if (![current.category isEqualToString:AVAudioSessionCategoryPlayback]
        || !(current.categoryOptions & AVAudioSessionCategoryOptionMixWithOthers)) {
        return;
    }
    sPiPSessionHandbackInProgress = YES;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryAmbient error:nil];
    [session setActive:NO
           withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                 error:nil];
    sPiPSessionHandbackInProgress = NO;
    ApolloLog(@"[PiP] Handoff session claim released");
}

- (void)handleDidEnterBackground {
    self.enteredBackground = YES;
    // Inline-only System PiP (no card): nothing pauses the inline player here —
    // we rely on iOS auto-starting system PiP. If it doesn't (the user's "Start
    // PiP Automatically" is off, low power, iOS declines, etc.) the inline
    // player would keep playing audible video in the background with no PiP
    // window and no UI to stop it (the shield suppresses the mute dance). Check
    // shortly after backgrounding and pause if PiP never actually started.
    if (@available(iOS 15.0, *)) {
        if (!self.active && self.inlineNativePiP && self.inlineNativePlayer
            && self.inlineNativePlayer.rate != 0) {
            __weak __typeof(self) weakSelf = self;
            __weak AVPlayer *weakInline = self.inlineNativePlayer;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                __typeof(self) strongSelf = weakSelf;
                AVPlayer *inlinePlayer = weakInline;
                if (!strongSelf || !inlinePlayer) return;
                if (strongSelf.inlineNativePiP.pictureInPictureActive) return; // PiP took over — fine
                // A controller we don't own (Apollo's fullscreen viewer) may
                // be the one presenting PiP for this shared player — pausing
                // here would make iOS close its PiP window.
                NSArray *inlineOwn = strongSelf.inlineNativePiP ? @[strongSelf.inlineNativePiP] : @[];
                if (PiPOtherControllerActiveForPlayer(inlinePlayer, inlineOwn)) {
                    ApolloLog(@"[PiP] Inline failsafe: another PiP controller is active for player %p — leaving playback alone", inlinePlayer);
                    return;
                }
                if ([UIApplication sharedApplication].applicationState != UIApplicationStateBackground) return; // user already returned — don't pause a foreground video
                if (inlinePlayer.rate == 0) return;
                ApolloLog(@"[PiP] Inline System PiP never started on background — pausing to avoid background audio");
                strongSelf.backgroundPausedInlinePlayer = inlinePlayer;
                strongSelf.backgroundPausedInlineWasAudible = PiPPlayerIsDeliberatelyAudible(inlinePlayer);
                [inlinePlayer pause];
                // The handoff has definitively failed: drop the shield and —
                // for an audible video — hand the Playback session back so
                // audio we interrupted (the user's music) gets its resume cue
                // now rather than whenever Apollo is next opened. Mirrors the
                // card-close handback in teardownKeepPlaying:. Foreground
                // resume re-claims the session (handleWillEnterForeground);
                // the controller re-arms on the next visibility tick/unmute.
                [strongSelf disarmInlineNativePiPIfIdle];
                // Keyed on the captured deliberate-audibility, not raw
                // player.muted — a silent fresh player reads muted == NO but
                // never held exclusive focus, so there is nothing to hand back
                // (its claim was mixable).
                if (strongSelf.backgroundPausedInlineWasAudible) {
                    ApolloVideoUnmute_ClearProtectionIfPlayer(inlinePlayer);
                    AVAudioSession *session = [AVAudioSession sharedInstance];
                    [session setCategory:AVAudioSessionCategoryAmbient error:nil];
                    [session setActive:NO
                           withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                 error:nil];
                }
                // Muted counterpart (mutually exclusive with the audible
                // handback above).
                [strongSelf releaseHandoffSessionClaim];
            });
        }
    }

    if (!self.active) return;
    // Any backgrounding ends every pending repair, in both branches below
    // (System PiP owns playback from here; a pause through its controls must
    // not be undone, and a fixup must not play the card in the background).
    self.handoffRepairEpoch++;
    BOOL nativeMayTakeOver = NO;
    if (@available(iOS 15.0, *)) {
        nativeMayTakeOver = sPiPNativeEnabled && self.nativePiP != nil;
    }
    if (nativeMayTakeOver) {
        // Don't pause synchronously — System PiP may be auto-starting (WWDC19
        // 503). But iOS can decline auto-start ("Start PiP Automatically" off,
        // low power), and then nothing stops the card's player — an unmuted card
        // keeps playing audibly in the background with no PiP window. Failsafe
        // (mirrors the inline path): pause shortly after if PiP never started.
        if (@available(iOS 15.0, *)) {
            __weak __typeof(self) weakSelf = self;
            __weak AVPlayer *weakCardPlayer = self.player;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                __typeof(self) strongSelf = weakSelf;
                AVPlayer *cardPlayer = weakCardPlayer;
                if (!strongSelf || !cardPlayer) return;
                // Card gone or took over a different player — nothing to pause.
                if (!strongSelf.active || strongSelf.player != cardPlayer) return;
                if ([UIApplication sharedApplication].applicationState != UIApplicationStateBackground) return;
                if (strongSelf.nativePiP.pictureInPictureActive) return; // PiP took over — fine
                NSArray *cardOwn = strongSelf.nativePiP ? @[strongSelf.nativePiP] : @[];
                if (PiPOtherControllerActiveForPlayer(cardPlayer, cardOwn)) {
                    ApolloLog(@"[PiP] Card failsafe: another PiP controller is active for player %p — leaving playback alone", cardPlayer);
                    return;
                }
                if (cardPlayer.rate == 0) return; // already paused
                ApolloLog(@"[PiP] Card System PiP never started on background — pausing to avoid background audio");
                strongSelf.resumeOnForeground = YES;
                [cardPlayer pause];
                // Handoff failed and the card just went silent: if it held
                // audio focus, hand the session back now so interrupted music
                // gets its resume cue (mirrors the inline failsafe).
                // sessionClaimedAudibly stays set — the foreground path
                // re-claims, and teardown's later handback is a no-op.
                if (strongSelf.sessionClaimedAudibly) {
                    ApolloVideoUnmute_ClearProtectionIfPlayer(cardPlayer);
                    // Bypass our own downgrade-blocking predicate (card still active).
                    sPiPSessionHandbackInProgress = YES;
                    AVAudioSession *session = [AVAudioSession sharedInstance];
                    [session setCategory:AVAudioSessionCategoryAmbient error:nil];
                    [session setActive:NO
                           withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                 error:nil];
                    sPiPSessionHandbackInProgress = NO;
                    ApolloLog(@"[PiP] Card handoff failed — audio session handed back");
                }
                // Muted/GIF card counterpart (mutually exclusive with the
                // audible handback above).
                [strongSelf releaseHandoffSessionClaim];
            });
        }
        return;
    }
    // A YouTube video may be on its way to system PiP. It pauses the card by
    // itself if not (ApolloPiP_PauseYouTubeCardInBackground).
    if (!PiPYouTubePlayer(self.player)) [self pauseInBackground];
}

- (void)pauseInBackground {
    if (self.player.rate == 0) return;
    ApolloLog(@"[PiP] App backgrounded without native PiP — pausing");
    self.resumeOnForeground = YES;
    [self.player pause];
}

- (void)handleWillEnterForeground {
    // Back in the app: a handoff claim no longer serves anything (whether PiP
    // ran and is collapsing back in, or the background trip was too brief for
    // the failsafe) — release it so paused music resumes. The deactivation can
    // raise an async media-services interruption that pauses the still-playing
    // inline player (same hazard muteTapped documents), so nudge it back.
    if (self.handoffSessionClaimed) {
        AVPlayer *armedPlayer = self.inlineNativePlayer ?: self.player;
        BOOL wasPlaying = armedPlayer.rate != 0;
        [self releaseHandoffSessionClaim];
        if (armedPlayer && wasPlaying) {
            __weak AVPlayer *weakArmed = armedPlayer;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                AVPlayer *p = weakArmed;
                if (p && p.rate == 0) {
                    ApolloLog(@"[PiP] Handoff release paused the inline player — resuming");
                    [p play];
                }
            });
        }
    }
    BOOL otherAppAudio = PiPOtherAppIsPlayingAudio();
    BOOL cardResumes = self.active && self.resumeOnForeground;
    BOOL cardHadSound = self.sessionClaimedAudibly && !self.player.muted;
    ApolloYouTubePostPlayer *youTube = PiPYouTubePlayer(self.player);
    BOOL cardMayResume = youTube ? [youTube mayPlayOnByItself]
                                 : ApolloPiPMayResumeWithSound(cardHadSound, otherAppAudio);
    if (cardResumes && !cardMayResume) {
        // Playing on would stop the music or podcast the user started meanwhile.
        // The card's play button takes the sound back (-playPauseTapped).
        ApolloLog(@"[PiP] App foregrounded, another app is playing audio — the card stays paused");
        self.resumeOnForeground = NO;
        if (self.stashedSide == 0) [self showControlsOverlay]; // with its play button
    } else if (cardResumes) {
        ApolloLog(@"[PiP] App foregrounded — resuming");
        self.resumeOnForeground = NO;
        // The background failsafe handed an audible card's session back —
        // re-claim before resuming or the card comes back silent (Ambient
        // silences AVPlayer audio even unmuted). !muted guards the re-muted
        // card: it keeps sessionClaimedAudibly by design, but an exclusive
        // re-claim for a silent card would re-pause the just-resumed music
        // (muted == YES is the reliable direction of that flag).
        if (self.sessionClaimedAudibly && !self.player.muted) {
            AVAudioSession *session = [AVAudioSession sharedInstance];
            [session setCategory:AVAudioSessionCategoryPlayback
                            mode:AVAudioSessionModeDefault options:0 error:nil];
            [session setActive:YES withOptions:0 error:nil];
        }
        [self.player play];
    }
    // Resume an inline player we paused because System PiP didn't start. The
    // failed-handoff cleanup handed the audio session back (Ambient, which
    // silences AVPlayer audio even unmuted) — re-claim Playback first so an
    // audible video comes back audible.
    AVPlayer *pausedInline = self.backgroundPausedInlinePlayer;
    if (pausedInline) {
        BOOL wasAudible = self.backgroundPausedInlineWasAudible;
        self.backgroundPausedInlinePlayer = nil;
        self.backgroundPausedInlineWasAudible = NO;
        if (pausedInline.rate == 0) {
            // Exclusive re-claim only if the video deliberately held audio
            // focus before the failed handoff (captured flag — a silent fresh
            // player reads muted == NO and must not interrupt the user's
            // music; issue #560). A video in a post has no play button, so with
            // another app playing it goes on muted.
            if (!ApolloPiPMayResumeWithSound(wasAudible, otherAppAudio)) {
                ApolloLog(@"[PiP] App foregrounded, another app is playing audio — the video goes on muted");
                ApolloVideoUnmute_MuteForOtherAppAudio(pausedInline);
            } else if (wasAudible) {
                AVAudioSession *session = [AVAudioSession sharedInstance];
                [session setCategory:AVAudioSessionCategoryPlayback
                                mode:AVAudioSessionModeDefault options:0 error:nil];
                [session setActive:YES withOptions:0 error:nil];
            }
            [pausedInline play];
        }
    }
}

// Returning to Apollo via the app icon or switcher (not the PiP restore
// button) leaves system PiP floating over the app — collapse it back into
// the app instead, the way native players do. The stop runs the normal
// restore/didStop delegate flow: the floating card un-hides, or the inline
// layer simply resumes rendering. (When the user DID use the restore button,
// PiP is already stopping by the time this fires and the extra stop is a
// no-op.)
// Recreate an Ambient-born controller (claim skipped because music was
// playing; AVKit will never auto-start it) once the audio goes idle.
// Visibility ticks cover scrolling; this covers the no-scroll paths — called
// from didBecomeActive (pausing music via Control Center bounces
// resign→active) and from a PiP stop while the app is active.
- (void)healAmbientBornControllersIfAudioIdle {
    if (@available(iOS 15.0, *)) {
        AVAudioSession *session = [AVAudioSession sharedInstance];
        if ([session.category isEqualToString:AVAudioSessionCategoryPlayback]) return;
        if (session.isOtherAudioPlaying) return;

        if (self.inlineNativePiP && !self.inlineNativePiP.pictureInPictureActive
            && self.inlineNativePlayer && self.inlineNativePlayer.rate != 0
            && self.inlineNativeVideoNode) {
            ApolloLog(@"[PiP] Audio idle on activate — recreating Ambient-born inline controller");
            id videoNode = self.inlineNativeVideoNode;
            AVPlayer *player = self.inlineNativePlayer;
            [self disarmInlineNativePiPIfIdle];
            [self armInlineNativePiPForVideoNode:videoNode player:player];
        } else if (self.active && sPiPNativeEnabled && self.nativePiP
                   && !self.nativePiP.pictureInPictureActive
                   && self.player && self.player.rate != 0) {
            ApolloLog(@"[PiP] Audio idle on activate — recreating Ambient-born card controller");
            [self destroyNativePiP];
            [self setupNativePiP];
        }
    }
}

- (void)handleDidBecomeActive {
    // A resign→active bounce (Control Center, alert) never fires
    // willEnterForeground, so its claim's flag would linger and make a LATER
    // real background cycle spuriously release the session. Downgrade to an
    // ordinary standing claim (mixable, harmless).
    if (self.handoffSessionClaimed && !self.enteredBackground) {
        ApolloLog(@"[PiP] Resign bounce without backgrounding — keeping session, clearing handoff flag");
        self.handoffSessionClaimed = NO;
    }
    self.enteredBackground = NO;
    [self healAmbientBornControllersIfAudioIdle];
    if (@available(iOS 15.0, *)) {
        if (self.nativePiP.pictureInPictureActive) {
            ApolloLog(@"[PiP] App active with card system PiP still running — dismissing into app");
            [self.nativePiP stopPictureInPicture];
        }
        if (self.inlineNativePiP.pictureInPictureActive) {
            ApolloLog(@"[PiP] App active with inline system PiP still running — dismissing into app");
            [self.inlineNativePiP stopPictureInPicture];
            // If the clip ended during system PiP (Loop off), the inline player
            // is parked at its last frame; rewind and resume so inline looping
            // continues instead of freezing. (Player rate/time are independent
            // of the PiP stop animation, so this is safe to check now.)
            AVPlayer *inlinePlayer = self.inlineNativePlayer;
            if (PiPPlayerStoppedAtEnd(inlinePlayer)) {
                [inlinePlayer seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
                [inlinePlayer play];
            }
        }
    }
}

@end

// =============================================================================
// MARK: - Exported C API (consumed by ApolloVideoUnmute.xm and hooks below)
// =============================================================================

BOOL ApolloPiP_HandleCommentsVisibilityEvent(id cellNode, id richMediaNode,
                                             unsigned long long event) {
    ApolloPiPController *controller = sPiPSharedController;
    // Don't spin up the singleton until at least one capability is enabled
    // (or one is already active).
    if (!controller && !sPiPEnabled && !sPiPNativeEnabled) return NO;
    return [[ApolloPiPController sharedController] handleVisibilityEventForCell:cellNode
                                                                  richMediaNode:richMediaNode
                                                                          event:event];
}

// ApolloYouTubeInPost.xm's side of the card.
BOOL ApolloPiP_TakeOverYouTube(ApolloYouTubePostPlayer *player) {
    ApolloPiPController *controller = [ApolloPiPController sharedController];
    [controller takeOverYouTube:player];
    if (!controller.active || controller.player != player) return NO;
    // A scroll-away is automatic, as for a Reddit video.
    [controller unmuteOnOpenIfWantedForExplicitEntry:NO];
    return YES;
}

void ApolloPiP_ReturnYouTubeToPost(void) {
    ApolloPiPController *controller = sPiPSharedController;
    if (controller.active && !controller.restoring && PiPYouTubePlayer(controller.player)) [controller restoreInline];
}

void ApolloPiP_CloseYouTubeCard(void) {
    ApolloPiPController *controller = sPiPSharedController;
    if (controller.active && PiPYouTubePlayer(controller.player)) [controller teardownKeepPlaying:NO];
}

void ApolloPiP_PauseYouTubeCardInBackground(void) {
    ApolloPiPController *controller = sPiPSharedController;
    if (controller.active && PiPYouTubePlayer(controller.player)) [controller pauseInBackground];
}

// The card's video goes to the phone's own PiP window, or comes back from it. As
// with a Reddit video, the card is out of sight meanwhile.
void ApolloPiP_SetYouTubeCardAway(BOOL away) {
    ApolloPiPController *controller = sPiPSharedController;
    if (controller.active && controller.cardRevealed && PiPYouTubePlayer(controller.player)) controller.card.hidden = away;
}

void ApolloPiP_YouTubeAspectChanged(void) {
    ApolloPiPController *controller = sPiPSharedController;
    ApolloYouTubePostPlayer *player = PiPYouTubePlayer(controller.player);
    if (!controller.active || !player) return;
    controller.aspectRatio = player.videoAspect;
    [controller refitCardAnimated:YES];
}

BOOL ApolloPiP_IsOwnedPlayer(AVPlayer *player) {
    ApolloPiPController *controller = sPiPSharedController;
    return controller && controller.active && player && controller.player == player;
}

// Whether the card holds the sound, as last reported to ApolloVideoUnmute
// (lastReportedHoldsSound): the debounced state, so a looping card's rate-0
// moment at the end of each loop never reads as "not holding".
BOOL ApolloPiP_CardHoldsSound(void) {
    ApolloPiPController *controller = sPiPSharedController;
    return controller && controller.active && controller.lastReportedHoldsSound;
}

// "When Another Video Gets Sound" = PiP Keeps Sound while the card holds the
// sound: automatic unmutes elsewhere (feed audio-follow-focus, the comments
// header auto-unmute, the re-unmute after fullscreen) are held back.
BOOL ApolloPiP_HoldsBackAutomaticUnmute(void) {
    BOOL holds = ApolloPiP_CardHoldsSound();
    if (!holds) return NO;
    ApolloPiPSoundConflict mode = ApolloPiPSoundConflictFromStored(sPiPSoundConflict);
    return ApolloPiPConflictActionFor(mode, ApolloPiPSoundRequestAutomatic, holds)
        == ApolloPiPConflictActionHoldBack;
}

// Loop kill-switch. The inline video's auto-repeat is driven solely by
// -[ASVideoNode didPlayToEnd:] (a per-item observer on the feed node that
// seeks to zero and replays). Returns YES when that handler should be
// suppressed for this item: when "Loop Videos" is off AND the item is the one
// a PiP mode is actively presenting (the floating card, or system PiP). The
// player then pauses at the end on its own (actionAtItemEnd defaults to Pause)
// and nothing restarts it. Only applies while ACTIVELY presenting — a video
// merely playing inline (even with System PiP armed) keeps looping normally.
BOOL ApolloPiP_ShouldSuppressLoopForItem(AVPlayerItem *item) {
    if (sPiPLoop || !item) return NO;
    ApolloPiPController *controller = sPiPSharedController;
    if (!controller) return NO;
    // In-app card presenting this player (covers the card and its system PiP).
    if (controller.active && controller.player && controller.player.currentItem == item) {
        // GIFs always loop in PiP regardless of the Loop Videos setting; other
        // content honors the (off) setting and stops at its end.
        return !controller.cardIsGifContent;
    }
    // Inline-armed system PiP actively showing this player. A Reddit .gif-as-MP4
    // is strictly eligible (silent audio track) so it can arm here too; keep it
    // looping — as with a silent v.redd.it clip, which arms in the same mode.
    if (@available(iOS 15.0, *)) {
        if (controller.inlineNativePiP.pictureInPictureActive
            && controller.inlineNativePlayer
            && controller.inlineNativePlayer.currentItem == item) {
            return !PiPNodeIsGifContent(controller.inlineNativeVideoNode,
                                        controller.inlineNativePlayer);
        }
    }
    return NO;
}

// Shield for the INLINE-armed native-PiP player. When the app backgrounds (or
// system PiP is already running), the window/hierarchy churn (privacy padlock
// etc.) can fire TouchHintVideoNode.didExitVisibleState and run the mute dance
// — pausing, muting, and downgrading the session out from under the system PiP
// handoff ("video continues, audio gone"). Engaged ONLY while the app is
// non-active or system PiP is active, so normal in-app behavior is untouched.
static BOOL PiPInlineShieldEngaged(AVPlayer *player) {
    ApolloPiPController *controller = sPiPSharedController;
    if (!controller || !player) return NO;
    if (!controller.inlineNativePiP || controller.inlineNativePlayer != player) return NO;
    if (controller.inlineNativePiP.pictureInPictureActive) return YES;
    return [UIApplication sharedApplication].applicationState != UIApplicationStateActive;
}

// Consulted by ApolloVideoUnmute.xm's volume-button unmute: YES while the card
// is up and playing a video with sound, so a volume press is for it. A card
// the user paused, or one stopped at its end, gives the press to the muted
// video playing inline (ApolloPiPCardHoldsVolumePress).
BOOL ApolloPiP_CardIsPlayingWithSound(void) {
    ApolloPiPController *controller = sPiPSharedController;
    AVPlayer *player = controller.player;
    return ApolloPiPCardHoldsVolumePress(controller && controller.active,
                                         player != nil,
                                         player.muted,
                                         controller.cardIsGifContent,
                                         player.rate,
                                         player.timeControlStatus == AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate);
}

BOOL ApolloPiP_ShouldBlockAudioSessionDowngrade(void) {
    if (sPiPSessionHandbackInProgress) return NO;
    // Phone pass F2: audible fullscreen → card handoff. Between the viewer's
    // dismissal mute dance (T+50ms Ambient + setActive:NO) and the card's first
    // fixup (+250ms) nothing else holds Playback — without this shield iOS ends
    // another app's interruption and Music blips before we reclaim the session.
    if (sFSPiPAudibleHandoff) return YES;
    ApolloPiPController *controller = sPiPSharedController;
    if (!controller) return NO;
    // The in-app card blocks the downgrade only while it actually holds the
    // sound: playing, deliberately audible, not GIF content. The live state first;
    // when it says no, the debounced report still counts until it settles
    // (0.3 s, -noteSoundHoldingChanged): a looping card's rate reads 0 for a
    // moment at the loop end, and another video's mute dance landing in that
    // moment would otherwise drop the audible card's session. An explicit
    // stop (the user muted or paused the card, a lost session) never waits:
    // -noteExplicitSoundStop: sets explicitSoundStop, so Playback is released
    // at once and play on an audible card re-claims it (-playPauseTapped). A
    // card paused for another video went through that explicit path, so it no
    // longer blocks either.
    if (controller.active && !PiPYouTubePlayer(controller.player)
        && ([controller cardHoldsSound]
            || (controller.lastReportedHoldsSound && !controller.explicitSoundStop))) {
        return YES;
    }
    // The card's own System PiP: while it runs, or through the background
    // handoff window, an unmuted card keeps its Playback session even if
    // something paused it for a moment (mirrors the inline shield below).
    if (controller.active && controller.player && controller.nativePiP
        && !controller.player.muted && !controller.cardIsGifContent
        && !controller.pausedForOtherVideo
        && (controller.nativePiP.pictureInPictureActive
            || [UIApplication sharedApplication].applicationState != UIApplicationStateActive)) {
        return YES;
    }
    // Protect the inline-armed player's session through the background handoff
    // window even when muted: System PiP still needs an active Playback session to
    // start, and in the "All Videos" modes a muted video is eligible.
    AVPlayer *inlinePlayer = controller.inlineNativePlayer;
    return inlinePlayer && PiPInlineShieldEngaged(inlinePlayer);
}

// Called by ApolloYouTubePiP.xm's session yield whenever a YouTube video is
// playing in PiP (entry and resume). A card whose player reads muted == NO
// without a claim (it adopted a fresh header player that Ambient alone kept
// silent) is audible beside the YouTube video, since Ambient is audible with the
// ringer on: mute it, icon included. A card that claimed the session is
// deliberately audible and keeps its sound (it yields to the YouTube PiP by its
// own sound setting, ApolloYTPiPNoteHoldChanged); a GIF card has none.
void ApolloPiP_MuteSilentCardForYouTubePiP(void) {
    if (!ApolloYTPiP_HoldsBackAutomaticUnmute()) return;
    ApolloPiPController *controller = sPiPSharedController;
    AVPlayer *player = controller.active ? controller.player : nil;
    if (!player || player.muted || controller.sessionClaimedAudibly || controller.cardIsGifContent
        || PiPYouTubePlayer(player)) return;
    // The card may share its player with a home that has a record of its own
    // (an auto-unmuted header, the fullscreen viewer): that record stands.
    if (ApolloVideoUnmute_IsDeliberatelyAudiblePlayer(player)) return;
    ApolloLog(@"[PiP] YouTube PiP is playing — muting the card's player %p, which Ambient alone kept silent (no claim; audible with the ringer on)",
              player);
    // The muted KVO re-syncs the card's own control icons and re-evaluates
    // whether the card holds the sound (it does not: muted).
    [player setMuted:YES];
    if (controller.richMediaNode) ApolloVideoUnmute_SyncMuteButtonIcon(controller.richMediaNode, YES);
}

// Consulted by ApolloVideoUnmute.xm's AVPlayer.setMuted: hook — blocks the
// mute dance's T+100ms setMuted:YES on the inline-armed player during the
// background handoff window.
BOOL ApolloPiP_ShouldBlockMuteOfPlayer(AVPlayer *player) {
    return PiPInlineShieldEngaged(player);
}

// A video just became audible inline (mute-button tap or auto-unmute) — no
// scroll event fires for that, so arm the inline native-PiP controller here
// (matters in "Unmuted Videos Only" mode, where the muted autoplay never
// armed it).
void ApolloPiP_NoteInlineVideoAudible(id videoNode, AVPlayer *player) {
    // Inline-arming only needs System PiP — the mini-player toggle is irrelevant.
    if (!sPiPNativeEnabled || !videoNode || !player) return;
    ApolloPiPController *controller = [ApolloPiPController sharedController];
    if (controller.active) return;
    if (player.rate == 0) return;
    if (!PiPIsEligibleForInlineNativePiP(videoNode, player)) return;
    if (!PiPIsVideoMidpointVisible(videoNode, nil)) return;
    [controller armInlineNativePiPForVideoNode:videoNode player:player];
}

// A player just got muted and the mute took effect (manual mute button, or the
// mute dance as a video scrolled off — both reach AVPlayer.setMuted:YES, which
// the ApolloVideoUnmute hook blocks only during the background handoff). Drop
// the inline system-PiP arm so a home-swipe can't hand off a muted video: for
// the feed this enforces requirement #4 (only deliberately-unmuted videos), and
// for comments it matches "Unmuted Videos Only". No-op while a card presents
// (it owns the player) or while system PiP is already running.
void ApolloPiP_NoteInlinePlayerMuted(AVPlayer *player) {
    ApolloPiPController *controller = sPiPSharedController;
    if (!controller || !player) return;
    if (controller.active) return;
    if (controller.inlineNativePlayer != player) return;

    // "Unmuted Videos Only": a muted video is no longer eligible, so a home-swipe
    // must not hand it off — disarm.
    if (sPiPActivationMode == ApolloPiPActivationModeUnmutedOnly) {
        ApolloLog(@"[PiP] Inline-armed player muted (Unmuted Only) — disarming system PiP");
        [controller disarmInlineNativePiPIfIdle];
        return;
    }

    // "All Videos" / "All Videos & GIFs": a muted PLAYING video stays eligible,
    // so keep the arm. Apollo's mute just ran the mute dance (session back to
    // Ambient + deactivated) — no synchronous re-assert HERE: with the user's
    // music playing a Playback claim would pause it (issue #560). The
    // visibility-tick / didBecomeActive heals reclaim and rebuild the arm once
    // the audio is idle; while music plays, the muted video's handoff yields.
    ApolloLog(@"[PiP] Inline-armed player muted (All Videos) — kept armed, session heal deferred");
}

// Audio arbitration: a DIFFERENT video is about to play audibly (the user
// unmuted a feed/comments video, auto-unmute fired on entering another post,
// or another video opened fullscreen). "When Another Video Gets Sound"
// (ApolloPiPConflictActionFor) decides what the card does:
//   - Allow: nothing to resolve (the card did not hold the sound).
//   - HoldBack: PiP Keeps Sound + an automatic unmute. The callers already
//     declined to unmute (UnmuteRichMediaNode's hold-back gate), so nothing
//     to do here.
//   - MuteCard: Other Video Takes Sound — the card keeps playing, muted.
//   - PauseCard: PiP Keeps Sound + a deliberate request — the card pauses and
//     stays; play on it takes the sound back (-playPauseTapped).
//   - CloseCard: Close PiP while the card holds the sound — dismiss the card
//     entirely. A card that does not hold it gets Allow in every mode.
//
// cardHeldSound is the caller's reading of "the card holds the sound", taken
// BEFORE the request could change it: Apollo's native unmute
// (VideoSharingManager.setActiveAudioPlayer, sub_1005e6124) has ALREADY muted
// our player by the time the mute-button hook calls this after %orig, so a
// reading taken here would say the card never had the sound.
// The close path likewise does not gate on owned.muted, for the same reason.
// Same content (the PiP's own video / its shared inline counterpart) is the
// same AVPlayer object and never matches.
void ApolloPiP_YieldAudioToPlayer(AVPlayer *newAudiblePlayer, ApolloPiPSoundRequest request, BOOL cardHeldSound) {
    ApolloPiPController *controller = sPiPSharedController;
    if (!controller || !controller.active || controller.restoring) return;
    AVPlayer *owned = controller.player;
    if (!owned || owned == newAudiblePlayer) return;

    ApolloPiPSoundConflict mode = ApolloPiPSoundConflictFromStored(sPiPSoundConflict);
    ApolloPiPConflictAction action = ApolloPiPConflictActionFor(mode, request, cardHeldSound);
    ApolloLog(@"[PiP] Another video gets sound (%p): mode=%@, request=%@, cardHeldSound=%d → %@",
              newAudiblePlayer, PiPSoundConflictName(mode), PiPSoundRequestName(request),
              (int)cardHeldSound, PiPConflictActionName(action));

    switch (action) {
        case ApolloPiPConflictActionAllow:
            // The card didn't hold the sound, so nothing to resolve now. Still
            // remember who has it: if the card takes the sound back later
            // (-unmuteCardClaimingSession), that video must go quiet too. E.g.
            // the card yielded to A, the user muted A, then unmuted comments
            // header B — the claim alone would leave B audible.
            if (!cardHeldSound && newAudiblePlayer) {
                controller.yieldedToPlayer = newAudiblePlayer;
                [controller recordSoundDecision:NO]; // another video has the sound
                ApolloLog(@"[PiP] Card didn't hold the sound - noting %p as the video it yielded to", newAudiblePlayer);
            }
            return;
        case ApolloPiPConflictActionHoldBack:
            return;

        case ApolloPiPConflictActionMuteCard: {
            // The card keeps playing, muted. Our own AVPlayer.setMuted: hook
            // blocks mutes on a protected player; drop that protection first.
            BOOL wasMuted = owned.muted;
            BOOL wasPlaying = owned.rate != 0;
            ApolloVideoUnmute_ClearProtectionIfPlayer(owned);
            [owned setMuted:YES];
            if (controller.richMediaNode) ApolloVideoUnmute_SyncMuteButtonIcon(controller.richMediaNode, YES);
            // The other video owns the Playback session now: never hand it
            // back to Ambient from here, and don't let a later close of this
            // (muted) card do it either — that would silence the other video.
            // The card's mute button re-claims it if the user unmutes.
            if (request == ApolloPiPSoundRequestFullscreen) PiPLeaveSessionToViewer(controller);
            controller.sessionClaimedAudibly = NO;
            controller.yieldedToPlayer = newAudiblePlayer;
            [controller recordSoundDecision:NO]; // another video has the sound
            // Same safety net as the card's mute button: a pause that lands
            // right after the mute (interruption, dance stragglers) is undone.
            if (wasPlaying) [controller resumeIfPausedShortlyAfterMute];
            // Already muted (the native unmute did it): no muted KVO will
            // fire, so report that the card no longer holds the sound here.
            if (wasMuted) [controller noteSoundHoldingChanged];
            ApolloLog(@"[PiP] Card keeps playing, muted — the other video has the sound");
            return;
        }

        case ApolloPiPConflictActionPauseCard: {
            BOOL wasPlaying = owned.rate != 0;
            [owned pause];
            controller.pausedForOtherVideo = YES;
            [controller recordPlayDecision:NO];
            // The other video owns the Playback session now; a later close of
            // this card must not hand it back to Ambient. Play on the card
            // re-claims it (-unmuteCardClaimingSession).
            if (request == ApolloPiPSoundRequestFullscreen) PiPLeaveSessionToViewer(controller);
            controller.sessionClaimedAudibly = NO;
            controller.yieldedToPlayer = newAudiblePlayer;
            [controller recordSoundDecision:NO]; // another video has the sound
            // Already paused: no rate KVO will fire, so report the change here.
            if (!wasPlaying) [controller noteSoundHoldingChanged];
            ApolloLog(@"[PiP] Card paused and stays up — the other video has the sound; play on the card takes it back");
            return;
        }

        case ApolloPiPConflictActionCloseCard:
            break;
    }

    ApolloLog(@"[PiP] Different video unmuted — dismissing PiP");
    // Clear sessionClaimedAudibly FIRST so the teardown does NOT downgrade the
    // audio session to Ambient: the newly-audible video owns the Playback
    // session now, and a downgrade would silence it.
    //
    // Tear down SYNCHRONOUSLY (not the animated closeTapped) so controller.active
    // flips to NO right now. The unmute path arms the NEW video for System PiP
    // on the very next line (ApolloPiP_NoteInlineVideoAudible), and that arm —
    // like armInlineNativePiPForVideoNode — early-returns while a card is still
    // active. An animated/deferred teardown keeps .active YES through its 0.2s
    // fade and blocks the arm, so a home-swipe right after unmuting would not
    // enter system PiP. teardownKeepPlaying:NO also pauses + mutes our player,
    // clears its protection, and syncs the mute-button icon.
    if (request == ApolloPiPSoundRequestFullscreen) PiPLeaveSessionToViewer(controller);
    controller.sessionClaimedAudibly = NO;
    // The other video has the sound: a comments-origin card's header stays
    // muted (one audible video at a time).
    controller.closingForOtherVideo = YES;
    [controller teardownKeepPlaying:NO];
}

static BOOL PiPShouldSuppressVideoNodeExit(id videoNode) {
    if (!videoNode) return NO;
    AVPlayer *player = ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode);
    if (player && ApolloSwipeCommentsProtectsFullscreenPlayer(player)) return YES;
    ApolloPiPController *controller = sPiPSharedController;
    if (!controller) return NO;
    if (controller.active) {
        if (videoNode == controller.videoNode) return YES;
        if (player && player == controller.player) return YES;
    }
    // Backgrounding/system-PiP handoff: don't let hierarchy churn fire the
    // mute dance for the inline-armed player.
    return player && PiPInlineShieldEngaged(player);
}

// System PiP on the feed (no card presenting): keep the inline system-PiP
// controller armed on an eligible UNMUTED, playing, on-screen feed video — one
// reclaimed after a comments back-pop, or unmuted directly in the feed — so a
// home-swipe hands it off. UNMUTED-ONLY by design: a feed can show many videos
// autoplaying muted, and only the one the user deliberately unmuted should
// trigger system PiP (so this gate is unmuted regardless of Activate For).
// Disarms the armed video once it's no longer eligible (muted/paused/off-screen).
static void PiPManageInlineNativeForFeedCell(id cellNode) {
    if (!sPiPNativeEnabled) return;
    ApolloPiPController *controller = sPiPSharedController;
    if (!controller || controller.active) return; // a card owns native PiP

    id richMediaNode = PiPRichMediaNodeFromCell(cellNode);
    id videoNode = PiPVideoNodeFromRichMedia(richMediaNode);
    if (!videoNode) return;

    AVPlayer *player = ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode);
    // Deliberate-unmute gate, not raw !player.muted: a freshly created feed
    // player can read muted == NO while silent (issue #560), and the feed must
    // only arm for a video the user actually turned on.
    BOOL eligible = player && player.rate != 0
                 && PiPPlayerIsDeliberatelyAudible(player)
                 && PiPIsEligibleForInlineNativePiP(videoNode, player)
                 && PiPIsVideoMidpointVisible(videoNode, cellNode);
    if (eligible) {
        [controller armInlineNativePiPForVideoNode:videoNode player:player];
    } else if (videoNode == controller.inlineNativeVideoNode) {
        [controller disarmInlineNativePiPIfIdle];
    }
}

static BOOL PiPHandleFeedVisibilityEvent(id cellNode, unsigned long long event) {
    ApolloPiPController *controller = sPiPSharedController;
    if (!controller) return NO;
    if (!controller.active) {
        // No card — manage inline system PiP for an eligible unmuted feed video.
        PiPManageInlineNativeForFeedCell(cellNode);
        return NO;
    }

    id richMediaNode = PiPRichMediaNodeFromCell(cellNode);
    id videoNode = PiPVideoNodeFromRichMedia(richMediaNode);
    if (!videoNode) return NO;

    AVPlayer *player = ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode);
    if (!player || player != controller.player) {
        // Same-post dedupe: a feed cell playing a DIFFERENT live player for the
        // post our card holds would double-render — close the card, the inline
        // cell wins. Scoped to fullscreen-origin cards (they float over feeds
        // with no identity home) and cards opened from the feed, whose cell
        // gets a fresh player when it is rebuilt (a refresh, or a long scroll
        // away and back); comments-origin cards defer to the appeared-walk on
        // back-pop. The immediate teardown defers through interactive
        // back-swipes — these events fire mid-gesture even when the gesture is
        // cancelled, mirroring the owned path's deferral below.
        // Return Video to Post OFF widens it to every card: the card stays up
        // over its post (feed- and comments-origin alike), so a recreated
        // player for that post in a feed cell would render (and could sound)
        // alongside it. OFF never leaves two players: the stale card closes,
        // as the ON back-pop closes it. No visibleCells walk: this tick only
        // reads the cell it was given.
        if ((controller.cardFromFullscreen || !sPiPReturnToPost
             || controller.cardOrigin == ApolloPiPCardOriginFeed)
            && !controller.restoring && controller.link) {
            id cellLink = ApolloObjectIvar(richMediaNode, "link");
            BOOL sameLink = cellLink
                && (cellLink == controller.link || [cellLink isEqual:controller.link]);
            if (sameLink && player && player.rate != 0
                && !ApolloVideoUnmute_IsNavigatingBack()) {
                ApolloLog(@"[PiP] Feed cell playing our post with a different player %p — closing card (fullscreen=%d returnToPost=%d)",
                          player, (int)controller.cardFromFullscreen, (int)sPiPReturnToPost);
                [controller teardownKeepPlaying:NO];
            } else if (sameLink) {
                // Playerless/paused at event time (async attach, or the mute
                // dance's pause window) — poll like the comments path does, or
                // the double-render lasts until the next scroll tick.
                [controller scheduleSameLinkRecheckForCell:cellNode
                                             richMediaNode:richMediaNode
                                                 videoNode:videoNode];
            }
        }
        [controller releasePinnedLayerOfVideoNode:videoNode];
        return NO;
    }

    if (PiPIsVideoMidpointVisible(videoNode, cellNode)) {
        // Hold over the visible home: pinned (explicit entry) until the home
        // has left the screen once, or any card while Return Video to Post is
        // OFF; suppress the feed's play/pause meanwhile. Before the back-swipe
        // check below, so a held card also holds mid-back-swipe.
        if ([controller holdsVisibleHomeForVideoNode:videoNode richMediaNode:richMediaNode
                                    inCommentsHeader:NO]) {
            return YES;
        }
        // The video's feed cell is on screen — never double-display; hand back.
        // EXCEPT mid back-swipe: the feed slides in behind comments and fires this
        // before the pop commits, so restoring here tears the card down early (and
        // even if the gesture is cancelled). Defer to PiPHandleFeedViewControllerAppeared
        // (viewDidAppear), which runs only on a committed pop; keep the card and
        // suppress the feed's pause meanwhile.
        if (ApolloVideoUnmute_IsNavigatingBack()) return YES;
        // Already handing back (the 0.2 s fade): the adoption ran on the tick
        // that started it. Every later tick would only re-run it and re-log.
        if (controller.restoring) return NO;
        // The feed cell adopts the card's sound state first, while the player
        // is still ours. Inside a feed visibility tick: the adopt never walks
        // -visibleCells (see ScheduleFeedSoundHandoff's SIGABRT note).
        BOOL audible = [controller prepareHandBackSound];
        ApolloLog(@"[PiP] Handing back to the feed cell on scroll-back (audible=%d)", (int)audible);
        ApolloVideoUnmute_FeedAdoptedPiPVideo(richMediaNode, videoNode, audible);
        [controller restoreInline];
        return NO; // %orig's [player play] is harmless
    }
    [controller notePinnedHomeOffscreen:videoNode];
    [controller noteHeldHomeOffscreenForVideoNode:videoNode];
    return YES; // suppress the feed handler's pause of our player
}

// Find the feed's UITableView. ASTableViewController feeds nest it as a direct
// subview; ASDKViewController<ASTableNode> feeds (search/lite) ARE the table; the
// friends feed buries an ASTableNode a couple levels down. Depth-limited DFS
// covers all three without matching unrelated deep tables.
static UITableView *PiPFindFeedTableView(UIView *view, int depth) {
    if (!view || depth < 0) return nil;
    if ([view isKindOfClass:[UITableView class]]) return (UITableView *)view;
    for (UIView *subview in view.subviews) {
        UITableView *found = PiPFindFeedTableView(subview, depth - 1);
        if (found) return found;
    }
    return nil;
}

// Associated on a feed VC by PiPNoteFeedViewControllerDisappeared: @YES when a
// push covered it as it left the screen, @NO when it stayed the top of its
// navigation stack (modal, tab switch), absent when unknown.
static const void *kPiPFeedCoveredByPushKey = &kPiPFeedCoveredByPushKey;

// After a back-pop the feed doesn't scroll, so no visibility events fire even
// though the reclaimed video's cell may be fully visible. Walk visible cells
// once on feed appear: hand a still-presenting card back, or (no card) re-arm
// inline system PiP for the reclaimed unmuted video — the comments cell's
// invisible event disarms it during the pop, and without this a home-swipe
// from the feed would not enter system PiP.
static void PiPHandleFeedViewControllerAppeared(UIViewController *feedVC) {
    ApolloPiPController *controller = sPiPSharedController;
    if (!controller || !feedVC) return;

    // An active card floats above forward navigation by design; only a back-pop
    // "returns to the feed" the video lives in, where the card hands back inline
    // or dismisses. Distinguish via THIS VC's own state: isMovingToParent is YES
    // only when it's being pushed (forward nav, e.g. a subreddit/user link in
    // comments), NO when revealed by a child pop (the back-pop we want). Using the
    // appearing VC's own flag avoids the cross-VC race an interactive swipe-pop has
    // with sIsNavigatingBack (CommentsVC.viewDidDisappear can clear it first).
    if (controller.active && [feedVC isMovingToParentViewController]) return;

    // Fullscreen-origin cards are homeless BY DESIGN (no inline identity —
    // autoplay off / compact feed / fullscreen-owned player): the dismiss
    // branches below would misread one as a stranded back-pop card. Also skip
    // while a fullscreen→PiP resolution from the same dismissal is in flight —
    // the modal dismissal fires this feed VC's viewDidAppear, whose ordering
    // against MediaPageViewController.viewDidDisappear is undefined.
    // Pinned cards (explicit entry) likewise float while their home has not
    // left the screen yet — the walk's dismiss branches would close one the
    // user just asked for. Once the home has left, a pinned card is ordinary:
    // the walk must still restore it after a back-pop (the mid-pop visibility
    // event deliberately deferred that restore to here).
    if (controller.active
        && (controller.cardFromFullscreen
            || (controller.pinned && !controller.pinnedHomeLeftScreen)
            || sFSPiPPending
            || CFAbsoluteTimeGetCurrent() - sFSPiPResolvedAt < 1.5)) {
        return;
    }

    // viewDidAppear: also fires when a modal over the feed goes away (a
    // fullscreen viewer of another video) and on a tab switch back. Neither is
    // a back-pop, and the dismiss branches below must not close the card for
    // them (a fullscreen viewer's dismissal closed a v.redd.it card through the
    // compact branch). PiPNoteFeedViewControllerDisappeared recorded whether
    // the feed went away under a push (covered by the comments screen) or
    // stayed the top of its navigation stack (modal, tab switch). Unknown (no
    // navigation controller found) keeps the old behaviour. The restore walk
    // still runs either way: handing back to a visible home is always right.
    NSNumber *coveredByPush = objc_getAssociatedObject(feedVC, kPiPFeedCoveredByPushKey);
    // Folding or turning a Duo can put the comments that covered the feed beside it.
    // The feed can appear a moment before they are in place, so the fold or turn
    // itself counts too.
    BOOL duoLayout = ApolloDuoSplitIsResizing(), beside = ApolloDuoSplitThreadBesideFeed(feedVC) != nil;
    BOOL backPop = ApolloPiPFeedAppearanceIsGoingBack(coveredByPush, duoLayout, beside);
    NSString *appearReason = duoLayout || beside ? @"a Duo fold, turn or layout change"
        : !coveredByPush ? @"unknown (treated as back-pop)"
        : backPop ? @"back-pop" : @"modal dismissal or tab switch";

    // A YouTube video finds its own post again (-[ApolloYouTubePostPlayer reconcile]).
    // Left here is the rule for a card opened from the comments, as each of its
    // cards is: back in the feed with its post not on screen, it closes.
    if (controller.active && PiPYouTubePlayer(controller.player)) {
        if (backPop && sPiPReturnToPost && !controller.restoring
            && ![PiPYouTubePlayer(controller.player) postIsOnScreen]) {
            ApolloLog(@"[PiP] Back-pop to feed, the YouTube video's post not on screen — closing card");
            [controller closeTapped];
        }
        return;
    }

    // Return Video to Post OFF: the walk never restores the video. With the card's cell visible the card holds over it
    // (poster inline, card keeps playing); without it the card stays up as it
    // is. The non-shareable dismissal and the not-on-screen dismissal below
    // are skipped too: with the toggle OFF only the user
    // closes the card. A pinned card whose home is still on screen returned
    // above. viewDidAppear:, not a visibility tick, so walking visibleCells is
    // safe here.
    //
    // One exception: OFF never leaves two players. A visible cell of the
    // card's post with a RECREATED player (compact fresh player, or the shared
    // layer released while comments were up) would render, and could sound,
    // alongside the card once Apollo starts it. The ON back-pop closes the
    // card in that case (its walk finds no cell with the card's player); OFF
    // closes it too. teardownKeepPlaying:NO, not -closeTapped: a hold still
    // recorded would make the close keep the stale player playing.
    if (controller.active && !sPiPReturnToPost) {
        if (controller.restoring) return;
        UITableView *holdTable = PiPFindFeedTableView(feedVC.view, 4);
        SEL holdNodeSelector = @selector(node);
        id holdRichMediaNode = nil;
        id holdVideoNode = nil;
        BOOL partialCellSeen = NO;
        NSInteger partialHiddenLayers = 0;
        for (UITableViewCell *cell in holdTable.visibleCells) {
            if (![cell respondsToSelector:holdNodeSelector]) continue;
            id cellNode = ((id (*)(id, SEL))objc_msgSend)(cell, holdNodeSelector);
            id richMediaNode = PiPRichMediaNodeFromCell(cellNode);
            if (!richMediaNode) continue;
            id videoNode = PiPVideoNodeFromRichMedia(richMediaNode);
            AVPlayer *player = videoNode ? ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode) : nil;
            if (!player) {
                // Our post's cell with no player yet: Apollo may attach and
                // start a fresh one after viewDidAppear:, with no visibility
                // event of its own, and the card would play alongside it.
                // Poll with the same-link recheck the visibility handlers use
                // (it reads only this rich media node, never visibleCells, and
                // re-derives the video node at fire time).
                id cellLink = controller.link ? ApolloObjectIvar(richMediaNode, "link") : nil;
                BOOL sameLink = cellLink
                    && (cellLink == controller.link || [cellLink isEqual:controller.link]);
                if (sameLink) {
                    ApolloLog(@"[PiP] Feed appeared (%@), return-to-post off, our post's cell has no player yet (videoNode=%p) — scheduling the same-link recheck",
                              appearReason, videoNode);
                    [controller scheduleSameLinkRecheckForCell:cellNode
                                                 richMediaNode:richMediaNode
                                                     videoNode:videoNode];
                }
                continue;
            }
            if (player != controller.player) {
                id cellLink = controller.link ? ApolloObjectIvar(richMediaNode, "link") : nil;
                BOOL sameLink = cellLink
                    && (cellLink == controller.link || [cellLink isEqual:controller.link]);
                if (sameLink) {
                    // The same gate as the visibility tick and the recheck:
                    // close only once the fresh player really plays. Apollo
                    // attaches a compact post's fresh player paused and the
                    // mute dance parks it at rate 0 for ~100 ms; a close on
                    // one still paused would leave the post with no playing
                    // video. And not while a back-swipe is still in flight (a
                    // cancelled gesture keeps the card). Otherwise poll with
                    // the recheck, which closes the card when it plays.
                    if (player.rate != 0 && !ApolloVideoUnmute_IsNavigatingBack()) {
                        ApolloLog(@"[PiP] Feed appeared (%@), return-to-post off, our post's cell has a new player %p (card's %p) playing — closing the stale card, never two players",
                                  appearReason, player, controller.player);
                        [controller teardownKeepPlaying:NO];
                        return;
                    }
                    ApolloLog(@"[PiP] Feed appeared (%@), return-to-post off, our post's cell has a new player %p (card's %p) but it is paused (rate=%.1f, navigatingBack=%d) — scheduling the same-link recheck",
                              appearReason, player, controller.player, player.rate,
                              (int)ApolloVideoUnmute_IsNavigatingBack());
                    [controller scheduleSameLinkRecheckForCell:cellNode
                                                 richMediaNode:richMediaNode
                                                     videoNode:videoNode];
                }
                continue;
            }
            // Keep scanning after the first match: a later cell may hold the
            // post's recreated player, which closes the card instead.
            if (!holdVideoNode && PiPIsVideoMidpointVisible(videoNode, cellNode)) {
                holdRichMediaNode = richMediaNode;
                holdVideoNode = videoNode;
            } else {
                // Partly on screen with the midpoint below the fold: no hold
                // (the midpoint rule is unchanged), but Apollo may have handed
                // this cell a fresh or reset AVPlayerLayer bound to the card's
                // player, which would draw live beside the card until a later
                // midpoint-visible event. Hide its layers now; no hold is
                // recorded, and the restore paths already bring back layers
                // that no longer draw the card's player.
                [controller hidePinnedLayersOfVideoNode:videoNode richMediaNode:richMediaNode];
                NSHashTable *hiddenHere = [controller.hiddenLayersByHome objectForKey:videoNode];
                partialHiddenLayers += (NSInteger)hiddenHere.count;
                partialCellSeen = YES;
            }
        }
        if (holdVideoNode) {
            // The policy always holds here: toggle OFF, a feed cell, and
            // inCommentsHeader:NO make ApolloPiPShouldHoldOverVisibleHome YES.
            [controller holdsVisibleHomeForVideoNode:holdVideoNode richMediaNode:holdRichMediaNode
                                    inCommentsHeader:NO];
            ApolloLog(@"[PiP] Feed appeared (%@) with our video visible, return-to-post off — card holds over it, restore and dismissals skipped",
                      appearReason);
            return;
        }
        ApolloLog(@"[PiP] Feed appeared (%@), return-to-post off, no midpoint-visible cell with our player (partly visible cell=%d, layers hidden there=%ld) — card stays, dismissals skipped (nonShareable=%d)",
                  appearReason, (int)partialCellSeen, (long)partialHiddenLayers,
                  (int)controller.ownedNonShareable);
        return;
    }

    // A non-shareable (compact-mode) card's video is never reclaimed into a feed
    // cell — the compact feed shows a thumbnail, not the shared player — so on a
    // back-pop there is no inline home to restore into; dismiss it (it would
    // otherwise float forever). Shareable (large-thumbnail) cards fall through to
    // the restore walk below.
    //
    // Neither dismissal below is for a card opened from the feed: opening some
    // other post and coming back doesn't end it. The walk still hands it back
    // when its cell is on screen.
    BOOL openedFromFeed = controller.cardOrigin == ApolloPiPCardOriginFeed;
    if (controller.active && controller.ownedNonShareable && !openedFromFeed) {
        // Diagnostics for the operator's device pass: the flag is set from the
        // takeover's node, so log the live node's shareability too (a v.redd.it
        // card reading ownedNonShareable=YES here is the misfire to chase).
        BOOL liveShareable = controller.videoNode ? PiPNodeIsShareable(controller.videoNode) : NO;
        if (!backPop) {
            ApolloLog(@"[PiP] Feed appeared (%@) with a non-shareable card (origin=%@, liveShareable=%d, hasNode=%d) — not a back-pop, card stays",
                      appearReason, PiPCardOriginName(controller.cardOrigin), (int)liveShareable,
                      (int)(controller.videoNode != nil));
            return;
        }
        ApolloLog(@"[PiP] Back-pop to feed with a non-shareable (compact) card — dismissing (reason=%@, origin=%@, liveShareable=%d, hasNode=%d)",
                  appearReason, PiPCardOriginName(controller.cardOrigin), (int)liveShareable,
                  (int)(controller.videoNode != nil));
        [controller closeTapped];
        return;
    }

    if (!controller.active && !sPiPNativeEnabled) return; // nothing to manage

    UITableView *tableView = PiPFindFeedTableView(feedVC.view, 4);
    // tableView may be nil (feed not laid out the usual way) — the loop simply
    // doesn't run, and we fall through to the dismiss below.
    SEL nodeSelector = @selector(node);
    for (UITableViewCell *cell in tableView.visibleCells) {
        if (![cell respondsToSelector:nodeSelector]) continue;
        id cellNode = ((id (*)(id, SEL))objc_msgSend)(cell, nodeSelector);

        if (!controller.active) {
            PiPManageInlineNativeForFeedCell(cellNode);
            continue;
        }

        id richMediaNode = PiPRichMediaNodeFromCell(cellNode);
        id videoNode = PiPVideoNodeFromRichMedia(richMediaNode);
        if (!videoNode) continue;

        AVPlayer *player = ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode);
        if (player && player == controller.player
            && PiPIsVideoMidpointVisible(videoNode, cellNode)) {
            // A hand-back already fading (a tick started it) adopted already.
            if (controller.restoring) return;
            // The feed cell adopts the card's sound state first, while the
            // player is still ours (viewDidAppear:, not a visibility tick).
            BOOL audible = [controller prepareHandBackSound];
            ApolloLog(@"[PiP] Feed appeared (%@) with our video visible — restoring inline (audible=%d)",
                      appearReason, (int)audible);
            ApolloVideoUnmute_FeedAdoptedPiPVideo(richMediaNode, videoNode, audible);
            [controller restoreInline];
            return;
        }
    }

    // Back-popped, still presenting after the restore walk: our video's feed cell
    // isn't on screen — scrolled below the autoplay threshold, or off-screen
    // entirely — so there is no visible inline home to hand back to. Without this a
    // shareable (large-thumbnail) card floats over the feed until the user happens
    // to scroll the cell into view. Dismiss it instead; the shared player returns
    // to its feed-cell paused/muted state and re-autoplays when the cell scrolls
    // back on screen, matching normal feed behavior.
    if (controller.active) {
        if (!backPop || openedFromFeed) {
            ApolloLog(@"[PiP] Feed appeared (%@), our video's cell not on screen — %@, card stays",
                      appearReason, openedFromFeed ? @"opened from the feed" : @"not a back-pop");
            return;
        }
        ApolloLog(@"[PiP] Back-pop to feed, our video's cell not on screen — dismissing card (reason=%@)",
                  appearReason);
        [controller closeTapped];
    }
}

// Paired with PiPHandleFeedViewControllerAppeared: record, as the feed leaves
// the screen, whether a push covered it (it is no longer the top of its
// navigation stack: the comments screen went on top) or it stayed on top (a
// modal such as the fullscreen viewer, or a tab switch). The next appearance
// reads it to tell a back-pop from the rest. Overwritten on every
// disappearance, never cleared, so a doubled hook (a feed class missing at
// %init maps onto PostsViewController) reads the same value twice. nil when
// no navigation controller holds the feed.
static void PiPNoteFeedViewControllerDisappeared(UIViewController *feedVC) {
    if (!feedVC) return;
    UIViewController *child = feedVC;
    UIViewController *parent = feedVC.parentViewController;
    while (parent && ![parent isKindOfClass:[UINavigationController class]]) {
        child = parent;
        parent = parent.parentViewController;
    }
    NSNumber *covered = nil;
    if (parent) {
        covered = @(((UINavigationController *)parent).topViewController != child);
    }
    objc_setAssociatedObject(feedVC, kPiPFeedCoveredByPushKey, covered, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// =============================================================================
// MARK: - Fullscreen → PiP entry point (issue #528)
// =============================================================================

// Set in %ctor. The fullscreen pager (MediaPageViewController) hosts one child
// viewer per media item; only MediaViewerController children can hold a player.
static Class sPiPMediaViewerClass = Nil;
static Class sPiPMediaPageVCClass = Nil;

// The fullscreen pager a child viewer belongs to, via the UIKit containment
// chain. (The parentMediaPageViewController ivar is a Swift weak box — reading
// it raw through object_getIvar would be unsafe.)
static UIViewController *PiPMediaPageVCForChild(UIViewController *child) {
    UIViewController *parent = child.parentViewController;
    while (parent && (!sPiPMediaPageVCClass || ![parent isMemberOfClass:sPiPMediaPageVCClass])) {
        parent = parent.parentViewController;
    }
    return parent;
}

// The current page's OWNED player: MediaViewerController's `player` ivar, set
// only when the viewer created the player itself (Apollo's togglePlayPause
// treats it and the adopted playerLayerContainerView layer as disjoint). nil
// for image pages AND adopted shared-layer pages — a shared player has a live
// inline home the card would double-render.
static AVPlayer *PiPOwnedPlayerFromMediaPageVC(id pageVC) {
    if (![pageVC respondsToSelector:@selector(viewControllers)]) return nil;
    id mediaVC = [[(UIPageViewController *)pageVC viewControllers] firstObject];
    if (!mediaVC || (sPiPMediaViewerClass && ![mediaVC isMemberOfClass:sPiPMediaViewerClass])) return nil;
    return ApolloObjectIvar(mediaVC, "player");
}

// Spoiler/NSFW-tagged posts never autoplay inline: RichMediaNode's video setup
// (sub_10057c93c) evaluates AutoplayGIFs only when obscuredType is nil, so
// obscured posts take the blurred-poster path unconditionally — their
// fullscreen is as PiP-safe as autoplay-off. If the user disabled blurring
// (the post then autoplays like any other), the owned-player check still
// hides the button for adopted shared layers.
static BOOL PiPPagerLinkNeverAutoplays(id pageVC) {
    id link = ApolloObjectIvar(pageVC, "link"); // RDKLink
    if (!link) return NO;
    // getter=isSpoiler / getter=isNSFW — the binary has no plain `spoiler`
    // getter (verified: only -[RDKLink isSpoiler] / -[RDKLink isNSFW] exist).
    SEL spoilerSel = @selector(isSpoiler);
    if ([link respondsToSelector:spoilerSel]
        && ((BOOL (*)(id, SEL))objc_msgSend)(link, spoilerSel)) return YES;
    SEL nsfwSel = @selector(isNSFW);
    return [link respondsToSelector:nsfwSel]
        && ((BOOL (*)(id, SEL))objc_msgSend)(link, nsfwSel);
}

// URL-opened viewers (markdown/inline-media links via the URL router
// sub_100078db0, plus tip jar/SPCA-album easter eggs) carry no RDKLink —
// every post-media entry passes one (verified across all pager-init call
// sites). No link means no inline player home, so an owned player is as
// PiP-safe as autoplay-off. Image-only nil-link viewers are filtered by the
// owned-player check.
static BOOL PiPPagerIsURLOpened(id pageVC) {
    return pageVC && ApolloObjectIvar(pageVC, "link") == nil;
}

// Opened from a compact row (Post Size: Compact). Those only show a thumbnail
// and never play inline, whatever the autoplay setting says, so the viewer
// always makes its own player and nothing in the feed shows the video twice.
// The pager keeps the cell it came from in a Swift weak ivar.
static BOOL PiPPagerOpenedFromCompactRow(id pageVC) {
    return ApolloClassCompactPostCellNode && pageVC
        && [ApolloReadSwiftWeakObjectIvar(pageVC, "originCellNode")
            isKindOfClass:ApolloClassCompactPostCellNode];
}

// The original (owned-player) entry gate: no inline autoplay can be running,
// and the page owns its player.
static BOOL PiPFullscreenOwnedPathAllowed(id pageVC) {
    return PiPOwnedPlayerFromMediaPageVC(pageVC) != nil
        && (ApolloNativeAutoplayEffectivelyOff() || PiPPagerIsURLOpened(pageVC)
            || PiPPagerLinkNeverAutoplays(pageVC) || PiPPagerOpenedFromCompactRow(pageVC));
}

// The current page's ADOPTED shared player (autoplay on: the viewer borrowed
// the inline AVPlayerLayer via playerLayerContainerView). Only when the page
// owns no player of its own — the two are disjoint in Apollo's viewer.
static AVPlayer *PiPSharedPlayerFromMediaPageVC(id pageVC, AVPlayerLayer **outLayer) {
    if (outLayer) *outLayer = nil;
    if (![pageVC respondsToSelector:@selector(viewControllers)]) return nil;
    id mediaVC = [[(UIPageViewController *)pageVC viewControllers] firstObject];
    if (!mediaVC || (sPiPMediaViewerClass && ![mediaVC isMemberOfClass:sPiPMediaViewerClass])) return nil;
    if (ApolloObjectIvar(mediaVC, "player")) return nil;
    id container = ApolloObjectIvar(mediaVC, "playerLayerContainerView");
    id layer = ApolloObjectIvar(container, "playerLayer");
    if (![layer isKindOfClass:[AVPlayerLayer class]]) return nil;
    AVPlayer *player = [(AVPlayerLayer *)layer player];
    if (!player.currentItem) return nil;
    if (outLayer) *outLayer = layer;
    return player;
}

// Shared-player entry (E1): any adopted player with a loaded item; GIF
// content still needs "All Videos & GIFs", like every other PiP entry. The
// explicit tap bypasses the Unmuted-Only activation mode for real videos.
static AVPlayer *PiPFullscreenSharedCandidate(id pageVC, AVPlayerLayer **outLayer) {
    AVPlayer *player = PiPSharedPlayerFromMediaPageVC(pageVC, outLayer);
    if (!player) return nil;
    if (PiPNodeIsGifContent(nil, player) && !PiPGifsActivated()) {
        if (outLayer) *outLayer = nil;
        return nil;
    }
    return player;
}

// Restore the user's fullscreen playback state on the card after the native
// dismissal's mute dance settles (T+0 force-mute, T+50ms Ambient downgrade,
// T+100ms setMuted:YES — relative to viewDidDisappear). The fixup restores the
// fullscreen state except where a decision made since scheduling says
// otherwise (a pause or play tap, a speaker tap, another video taking the
// sound); then the latest decision is applied. Backgrounding ends it.
static void PiPScheduleFullscreenFixup(AVPlayer *player, BOOL wasMuted, BOOL wasPlaying,
                                       ApolloPiPController *cardController) {
    __weak AVPlayer *weakPlayer = player;
    __weak ApolloPiPController *weakController = cardController;
    NSUInteger generation = cardController.generation;
    NSUInteger epoch = cardController.handoffRepairEpoch;
    NSUInteger clock = cardController.decisionClock;
    // Token for clearing sFSPiPAudibleHandoff after the first fixup: only this
    // request's shield drops (a newer tap bumps the token and keeps its own).
    NSUInteger handoffToken = sFSPiPRequestToken;
    // fullRestore = YES only on the first run (+250ms, dance settled): it
    // restores sound through the card's claim path (and may unmute the card).
    // The second run (+700ms) is a rate-only straggler net, as at the base (a
    // trailing unpause/interruption can re-pause a beat later): it never
    // touches the audio session and never resumes an unmuted card over
    // another audible video.
    void (^fixup)(BOOL) = ^(BOOL fullRestore) {
        AVPlayer *fixupPlayer = weakPlayer;
        if (!fixupPlayer) return;
        ApolloPiPController *card = weakController;
        if (!card || !card.active || card.generation != generation
            || card.player != fixupPlayer) {
            return; // the card this fixup was scheduled for is gone
        }
        NSString *run = fullRestore ? @"+250ms" : @"+700ms";
        if (card.handoffRepairEpoch != epoch) {
            ApolloLog(@"[PiP] Fullscreen fixup (%@) skipped: the app went to the background or the card lost its audio session since (System PiP or the user owns playback)", run);
            return;
        }
        if (card.pausedForOtherVideo) {
            ApolloLog(@"[PiP] Fullscreen fixup (%@) skipped: the card is paused for another video (its play takes the sound back)", run);
            return;
        }
        BOOL playDecided = card.playDecisionAt > clock;
        BOOL soundDecided = card.soundDecisionAt > clock;
        BOOL shouldPlay = ApolloPiPHandoffShouldPlay(wasPlaying, playDecided, card.latestPlayDecisionIsPlay);
        if (!shouldPlay) {
            // Nothing else is touched: a paused card must not claim the
            // exclusive Playback session (it would stop other apps' audio
            // behind a card playing nothing).
            ApolloLog(@"[PiP] Fullscreen fixup (%@): the card stays paused (fullscreen was paused, or the latest decision is a pause)", run);
            return;
        }
        BOOL shouldBeAudible = !card.cardIsGifContent
            && ApolloPiPHandoffShouldBeAudible(!wasMuted, soundDecided, card.latestSoundDecisionIsAudible);
        // A lost session (audio interruption) is resolved by the
        // interruption-end / session-back handling, and only a user act
        // re-claims it; the claim path below clears the mark even when the
        // activation fails, so the fixup must not run it while the mark is set.
        BOOL audibleSkippedForLostSession = fullRestore && shouldBeAudible && card.sessionLost;
        if (audibleSkippedForLostSession) {
            ApolloLog(@"[PiP] Fullscreen fixup (%@): audible restore skipped — the audio session is lost (interruption-end handling owns it)", run);
        }
        if (fullRestore && shouldBeAudible && !card.sessionLost) {
            // Make (or keep) the card audible through the card's own claim
            // path: it silences the video the card had yielded to first,
            // raises the Playback session, unmutes, syncs the card's icon and
            // reports the claim.
            [card unmuteCardClaimingSessionAboutToPlay:YES];
            // The claim path only syncs card.richMediaNode. The fullscreen PiP
            // path passes no node to the takeover, so the home cell's mute icon
            // can only be synced once the card knows its home; cover a hold
            // that began before this fixup made the card audible.
            id syncNode = card.heldHomeRichMediaNode ?: card.richMediaNode;
            if (syncNode && !card.heldHomeIsCommentsHeader) {
                ApolloVideoUnmute_SyncMuteButtonIcon(syncNode, NO);
                ApolloLog(@"[PiP] Fullscreen fixup (%@) made the card audible — synced home mute icon to unmuted", run);
            }
        } else if (!shouldBeAudible && soundDecided && !fixupPlayer.muted && !card.cardIsGifContent) {
            // The latest sound decision is silence (another video took the
            // sound, or the session-back mute) but the card is unmuted (a late
            // pause can leave it unmuted after its sound hold expired). Mute it
            // programmatically so it resumes silently, exactly like the
            // session-back mute: not the user's choice, so no
            // noteExplicitSoundStop:, no user-muted mark on the player.
            ApolloLog(@"[PiP] Fullscreen fixup (%@): the latest sound decision is silence but the card is unmuted — muting it so it resumes silently", run);
            ApolloVideoUnmute_ClearProtectionIfPlayer(fixupPlayer);
            [fixupPlayer setMuted:YES];
            if (card.richMediaNode) ApolloVideoUnmute_SyncMuteButtonIcon(card.richMediaNode, YES);
            card.sessionClaimedAudibly = NO;
        }
        if (!fullRestore && shouldBeAudible && !fixupPlayer.muted && fixupPlayer.rate == 0) {
            AVPlayer *yielded = card.yieldedToPlayer;
            if (yielded && yielded != card.player && !yielded.muted) {
                // The +700ms run never claims the session, so resuming this
                // unmuted card would sound over the video that has the sound.
                // The user's play takes it back through -playPauseTapped's
                // claim path.
                ApolloLog(@"[PiP] Fullscreen fixup (%@): the card is unmuted but paused while another video has the sound — leaving it paused", run);
                return;
            }
        }
        if (fixupPlayer.rate == 0) {
            if (playDecided) {
                // The user's play already ran, so this pause is a straggler (or
                // the video really finished). Don't rewind: play resumes a video
                // paused near its end, and a finished one stays at its end.
                ApolloLog(@"[PiP] Fullscreen fixup (%@): a play was decided and the card is paused — resuming without a rewind", run);
                [fixupPlayer play];
                return;
            }
            PiPRewindIfStoppedAtEnd(fixupPlayer);
            [fixupPlayer play];
        }
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        fixup(YES);
        // Drop the audible-handoff shield after the first fixup has had its chance to claim
        // Playback. Clear even when fixup returned early (card gone) — otherwise
        // a stale YES would keep blocking Ambient forever for this token.
        if (sFSPiPRequestToken == handoffToken) sFSPiPAudibleHandoff = NO;
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ fixup(NO); });
}

// "Unmute When Opened" for the fullscreen PiP button (an explicit entry). The
// card is not unmuted here: the fixup above restores the fullscreen mute state
// after the dismissal's mute dance, so an unmute now would race it. Instead the
// fixup is told the video was unmuted, and lands audible (when it was playing,
// as for any audible restore). Automatic: never NoteFeedMuteButtonChoice.
static BOOL PiPFullscreenWasMutedAfterUnmuteOnOpen(ApolloPiPController *controller,
                                                   AVPlayer *player, BOOL wasMuted, BOOL wasPlaying) {
    if (!wasMuted || !controller.active || controller.player != player) return wasMuted;
    if (!ApolloPiPShouldUnmuteOnOpen((ApolloPiPUnmuteOnOpen)sPiPUnmuteOnOpen, YES,
                                     controller.cardIsGifContent, PiPOtherAppIsPlayingAudio())) {
        return wasMuted;
    }
    // The fixup only lands an unmuted video audibly when it was playing; a
    // paused one is told "unmuted" but has nothing to sound yet.
    ApolloLog(@"[PiP] Unmute When Opened (mode=%ld, explicit=1, origin=%@, playing=%d) - fullscreen fixup told unmuted%@",
              (long)sPiPUnmuteOnOpen, PiPCardOriginName(controller.cardOrigin), (int)wasPlaying,
              wasPlaying ? @", lands audible" : @", but the video was paused so it lands silent until played");
    return NO;
}

// Runs after the dismissal completes (MediaPageViewController.viewDidDisappear).
// One landing shape: the button only offers fullscreen-OWNED players, which
// have no inline home — the card takes the captured player directly.
static void PiPResolveFullscreenPiPRequest(void) {
    if (!sFSPiPPending) return;
    AVPlayer *player = sFSPiPPlayer;
    BOOL wasMuted = sFSPiPWasMuted;
    BOOL wasPlaying = sFSPiPWasPlaying;
    id link = sFSPiPLink;
    BOOL shared = sFSPiPShared;
    AVPlayerLayer *sharedLayer = sFSPiPSharedLayer;
    BOOL fromComments = sFSPiPFromComments;
    // Consume on the next runloop turn: ApolloVideoUnmute's own
    // viewDidDisappear hook (order against ours is undefined) must still see
    // the pending flag and skip its "Remember from Full Screen" re-unmute.
    // Token-guarded so the deferred clear can never clobber a NEWER request.
    NSUInteger token = sFSPiPRequestToken;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (sFSPiPRequestToken != token) return;
        sFSPiPPending = NO;
        sFSPiPPlayer = nil;
        sFSPiPLink = nil;
        sFSPiPShared = NO;
        sFSPiPSharedLayer = nil;
    });
    if (!player) {
        sFSPiPAudibleHandoff = NO;
        return;
    }
    sFSPiPResolvedAt = CFAbsoluteTimeGetCurrent();

    ApolloPiPController *controller = [ApolloPiPController sharedController];
    if (shared) {
        // Adopted shared player: the dismissal hands the layer back to its
        // inline home (feed cell / comments header), so pin the card and hide
        // that layer — the user asked for PiP while looking at that home.
        ApolloPiPCardOrigin origin = fromComments ? ApolloPiPCardOriginComments : ApolloPiPCardOriginFeed;
        ApolloLog(@"[PiP] Fullscreen PiP: pinned card takeover on shared player %p (origin=%@)",
                  player, PiPCardOriginName(origin));
        [controller pinnedTakeOverFromCell:nil richMediaNode:nil videoNode:nil
                                    player:player inlineLayer:sharedLayer origin:origin];
        if (controller.active && controller.player == player) {
            controller.ownedNonShareable = NO; // nil node reads as non-shareable
            if (!controller.link && link) controller.link = link;
            [controller holdHomeShowingLayer:sharedLayer generation:controller.generation attempts:8];
        }
        wasMuted = PiPFullscreenWasMutedAfterUnmuteOnOpen(controller, player, wasMuted, wasPlaying);
        // "Unmute When Opened" can turn a muted tap into an audible card, or
        // the reverse — recompute the audible-handoff shield from the post-preference state.
        sFSPiPAudibleHandoff = !wasMuted && wasPlaying;
        if (sFSPiPAudibleHandoff) {
            ApolloLog(@"[PiP] Fullscreen PiP: audible handoff — holding the audio session through the dismissal until the card claims it");
        }
        PiPScheduleFullscreenFixup(player, wasMuted, wasPlaying, controller);
        return;
    }
    ApolloLog(@"[PiP] Fullscreen PiP: card takeover on owned player (origin=fullscreen)");
    [controller takeOverFromCell:nil richMediaNode:nil videoNode:nil player:player
                          origin:ApolloPiPCardOriginFullscreen];
    if (controller.active) {
        // No richMediaNode lent a link, so backfill it from the pager's — the
        // same-post dedupe guards key on controller.link, and without it
        // re-opening this post would double-render against the card.
        controller.cardFromFullscreen = YES;
        if (!controller.link && link) controller.link = link;
    }
    wasMuted = PiPFullscreenWasMutedAfterUnmuteOnOpen(controller, player, wasMuted, wasPlaying);
    // "Unmute When Opened" can turn a muted tap into an audible card, or
    // the reverse — recompute the audible-handoff shield from the post-preference state.
    sFSPiPAudibleHandoff = !wasMuted && wasPlaying;
    if (sFSPiPAudibleHandoff) {
        ApolloLog(@"[PiP] Fullscreen PiP: audible handoff — holding the audio session through the dismissal until the card claims it");
    }
    PiPScheduleFullscreenFixup(player, wasMuted, wasPlaying, controller);
}

// Build/refresh the fullscreen "enter PiP" button. Called from the pager's
// viewDidLayoutSubviews (page swipes, rotation) and the child viewer's (the
// player can materialize without a parent re-layout). Mirrors the native
// closeButton: frame reflected onto the trailing edge (native layout already
// resolves notch vs legacy insets) and alpha KVO-mirrored for the chrome fade.
static void PiPRefreshFullscreenPiPButton(id pageVC) {
    if (!pageVC) return;
    UIViewController *pageViewController = (UIViewController *)pageVC;
    UIButton *closeButton = ApolloObjectIvar(pageVC, "closeButton");
    UIButton *pipButton = objc_getAssociatedObject(pageVC, kPiPFullscreenButtonKey);
    if (!closeButton || !closeButton.superview || !pageViewController.isViewLoaded) {
        pipButton.hidden = YES;
        return;
    }
    if (!sPiPEnabled) {
        pipButton.hidden = YES;
        return;
    }
    if (!pipButton) {
        UIImageSymbolConfiguration *config =
            [UIImageSymbolConfiguration configurationWithPointSize:18
                                                            weight:UIImageSymbolWeightMedium];
        UIImage *icon = [UIImage systemImageNamed:@"pip.enter" withConfiguration:config];
        if (!icon) return;
        pipButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [pipButton setImage:icon forState:UIControlStateNormal];
        pipButton.tintColor = [UIColor whiteColor];
        pipButton.accessibilityLabel = @"Picture in Picture";
        [pipButton addTarget:pageVC action:@selector(apolloPiP_enterTapped:)
            forControlEvents:UIControlEventTouchUpInside];
        pipButton.pointerInteractionEnabled = YES;
        objc_setAssociatedObject(pageVC, kPiPFullscreenButtonKey, pipButton,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloPiPFullscreenButtonMirror *mirror =
            [[ApolloPiPFullscreenButtonMirror alloc] initWithSource:closeButton
                                                          pipButton:pipButton];
        objc_setAssociatedObject(pageVC, kPiPFullscreenMirrorKey, mirror,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (pipButton.superview != closeButton.superview) {
        [closeButton.superview addSubview:pipButton];
    }
    CGRect closeFrame = closeButton.frame;
    CGFloat width = closeButton.superview.bounds.size.width;
    pipButton.frame = CGRectMake(width - closeFrame.origin.x - closeFrame.size.width,
                                 closeFrame.origin.y,
                                 closeFrame.size.width, closeFrame.size.height);
    pipButton.alpha = closeButton.alpha;
    // Two paths. Owned: the video can't be autoplaying inline (setting off, a
    // spoiler/NSFW post — those never autoplay — a compact row, or a URL-opened
    // viewer, which has no inline home at all) AND the page has a
    // fullscreen-OWNED player.
    // Shared: the page adopted the inline player (autoplay on) — resolved as a
    // pinned takeover that hides the inline layer. Image pages keep the X
    // alone. Live checks — every layout/page-swipe pass re-evaluates.
    pipButton.hidden = closeButton.hidden
        || !(PiPFullscreenOwnedPathAllowed(pageVC)
             || PiPFullscreenSharedCandidate(pageVC, NULL) != nil);
}

// Consulted by ApolloVideoUnmute.xm's MediaPageViewController.viewDidDisappear
// hook: while a fullscreen→PiP request is in flight, the PiP side owns the
// post-dismissal mute state — "Remember/Always from Full Screen" must not
// fight it.
BOOL ApolloPiP_WillHandleFullscreenDismiss(void) {
    return sFSPiPPending;
}

// =============================================================================
// MARK: - Hooks
// =============================================================================

// ---------------------------------------------------------------------------
// AVPictureInPictureController init — feeds PiPControllerRegistry so we can see
// controllers Apollo's own fullscreen viewer creates (see the registry comment).
// -initWithContentSource: is iOS 15+ (release floor is iOS 14, and the internal
// Logos generator would add a missing method), so it lives in its own group the
// %ctor initializes only when the selector exists.
// ---------------------------------------------------------------------------
%hook AVPictureInPictureController

- (instancetype)initWithPlayerLayer:(AVPlayerLayer *)playerLayer {
    id result = %orig;
    if (result) PiPRegisterController(result);
    return result;
}

%end

%group PiPContentSourceInit

%hook AVPictureInPictureController

- (instancetype)initWithContentSource:(AVPictureInPictureControllerContentSource *)contentSource {
    id result = %orig;
    if (result) PiPRegisterController(result);
    return result;
}

%end

%end

// ---------------------------------------------------------------------------
// TouchHintVideoNode.didExitVisibleState fires when a video node fully leaves
// the screen and is THE trigger for Apollo's mute dance (sub_10058cb30 →
// sub_1003414cc: pause-all broadcast, Ambient downgrade, setMuted:YES).
// While PiP owns this node's player, skip it entirely — the fork's super
// implementation is an empty stub, so nothing else is lost. This also covers
// the FEED cell hosting the same shared player scrolling away.
// ---------------------------------------------------------------------------
%hook TouchHintVideoNode

- (void)didExitVisibleState {
    if (PiPShouldSuppressVideoNodeExit(self)) {
        ApolloLog(@"[PiP] Suppressing didExitVisibleState (mute dance) for owned video");
        return;
    }
    %orig;
}

%end

// ---------------------------------------------------------------------------
// ASVideoNode.didPlayToEnd: — the sole loop driver for inline v.redd.it video.
// It seeks to zero and replays when _shouldAutorepeat is set, ignoring the
// notification's item. Skip it for the item a PiP mode is actively presenting
// while "Loop Videos" is off; the player then pauses at the end on its own.
// (Hooks the base ASVideoNode class — TouchHintVideoNode doesn't override it.)
// ---------------------------------------------------------------------------
%hook ASVideoNode

- (void)didPlayToEnd:(NSNotification *)notification {
    id object = [notification object];
    if ([object isKindOfClass:[AVPlayerItem class]]
        && ApolloPiP_ShouldSuppressLoopForItem((AVPlayerItem *)object)) {
        ApolloLog(@"[PiP] Suppressing loop (didPlayToEnd) — video parked at end");
        return;
    }
    %orig;
}

%end

// ---------------------------------------------------------------------------
// RichMediaNode hooks:
//
// pauseAllAVPlayers...: posted at T+0 of ANY video's mute dance and pauses
// every registered player unconditionally (sub_1005823dc). Skip for the
// PiP-owned player so other videos' dances can't pause it.
//
// didExitPreloadState: destroys player/asset for NON-shareable videos
// (sub_10057aff4 → resetToPlaceholder + setPlayer:nil). Compact-mode comments
// players are non-shareable; skip the teardown while PiP owns one. (Skipping
// also leaves videoNodeStatus flags intact, which matches reality: the asset
// and player still exist.)
// ---------------------------------------------------------------------------
%hook RichMediaNode

- (void)pauseAllAVPlayersNotificationReceivedWithNotification:(id)notification {
    id videoNode = ApolloObjectIvar(self, "videoNode");
    if (videoNode) {
        AVPlayer *player = ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode);
        if (player && (ApolloPiP_IsOwnedPlayer(player) || PiPInlineShieldEngaged(player) ||
                       ApolloSwipeCommentsProtectsFullscreenPlayer(player))) {
            ApolloLog(@"[PiP] Suppressing pauseAllAVPlayers for owned/shielded/pane video");
            return;
        }
    }
    %orig;
}

- (void)didExitPreloadState {
    id videoNode = ApolloObjectIvar(self, "videoNode");
    if (videoNode && !PiPNodeIsShareable(videoNode)) {
        AVPlayer *player = ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode);
        if (player && (ApolloPiP_IsOwnedPlayer(player) ||
                       ApolloSwipeCommentsProtectsFullscreenPlayer(player))) {
            ApolloLog(@"[PiP] Suppressing didExitPreloadState teardown for owned/pane non-shareable video");
            return;
        }
    }
    %orig;
}

%end

// ---------------------------------------------------------------------------
// LargePostCellNode: the feed analog of the comments visibility handler (same
// midpoint test, directly play/pauses shareable players every ≥5pt scroll).
// While PiP owns a player that lands back on a feed cell (after back-pop
// reclaim), restore when visible and suppress the pause while hidden.
// Feed-initiated takeover is intentionally out of scope.
// ---------------------------------------------------------------------------
%hook LargePostCellNode

- (void)cellNodeVisibilityEvent:(unsigned long long)event
                   inScrollView:(id)scrollView
                  withCellFrame:(CGRect)frame {
    if (PiPHandleFeedVisibilityEvent(self, event)) {
        return;
    }
    %orig;
}

%end

// ---------------------------------------------------------------------------
// Fullscreen page swipes and "When Another Video Gets Sound". The pager's
// first appearance arms one decision (MediaPageViewController viewWillAppear:,
// below), which the first viewer to lay out with a player makes. Swiping to
// another video page of the same viewer is another video getting the sound
// too, so each newly current video page is decided the same way: same helper,
// same request, same conditions. The state lives on the pager and exists only
// for a pager whose opening armed the first decision (a different post, a card
// up, not the fullscreen→PiP round trip): a pager that made no first decision
// makes none on a swipe either.
// ---------------------------------------------------------------------------
static char kPiPPagerSoundStateKey;

@interface ApolloPiPPagerSoundState : NSObject
// The page player this pager last decided for (or found adopting the card's
// player). Repeat layout passes of the same page compare against it, so a
// page is decided once per time it becomes current. Weak: a closed page's
// player must not be kept alive for this; nil never matches a live player.
@property (nonatomic, weak) AVPlayer *decidedPlayer;
// The card's debounced sound reading taken when the current page change
// began (an interactive swipe or a keyboard next/previous), before the new
// page's player existed and Apollo's fullscreen unmute could mute the card —
// the swipe's counterpart of soundHeldWhenViewerOpened. Meaningful only while
// pageChangeReadingTaken; a page change with no reading uses the live value.
@property (nonatomic, assign) BOOL heldSoundAtPageChange;
@property (nonatomic, assign) BOOL pageChangeReadingTaken;
@end

@implementation ApolloPiPPagerSoundState
@end

static ApolloPiPPagerSoundState *PiPPagerSoundState(UIViewController *pager) {
    return pager ? objc_getAssociatedObject(pager, &kPiPPagerSoundStateKey) : nil;
}

// A fullscreen viewer's player: the owned `player` ivar, else the adopted
// shared layer's player (playerLayerContainerView.playerLayer). nil for an
// image page and for a video page whose player is not attached yet.
static AVPlayer *PiPFullscreenViewerPlayer(id viewer) {
    AVPlayer *player = ApolloObjectIvar(viewer, "player");
    if (!player) {
        id container = ApolloObjectIvar(viewer, "playerLayerContainerView");
        id playerLayer = ApolloObjectIvar(container, "playerLayer");
        if ([playerLayer isKindOfClass:[AVPlayerLayer class]]) {
            player = [(AVPlayerLayer *)playerLayer player];
        }
    }
    return player;
}

// A page change is starting on an armed pager: read whether the card holds the
// sound now, before the incoming page's player can take it.
static void PiPNotePagerPageChangeStarting(UIViewController *pager) {
    ApolloPiPPagerSoundState *state = PiPPagerSoundState(pager);
    if (!state) return;
    state.heldSoundAtPageChange = ApolloPiP_CardHoldsSound();
    state.pageChangeReadingTaken = YES;
}

// The fullscreen page on screen; nil when the pager can't say.
static UIViewController *PiPPagerCurrentViewer(UIViewController *pager) {
    if (![pager respondsToSelector:@selector(viewControllers)]) return nil;
    return [[(UIPageViewController *)pager viewControllers] firstObject];
}

// A GIF, or a clip known to have no audio: opening one fullscreen is not another
// video getting the sound. Until a clip has loaded the answer is NO (it may have
// audio), so PiPNodeIsGifContent, which answers YES then, does not fit here.
static BOOL PiPFullscreenPlayerIsSilentClip(AVPlayer *player) {
    if (PiPNodeURLIsGif(nil, player)) return YES;
    return player.currentItem.status == AVPlayerItemStatusReadyToPlay && !PiPVideoHasAudio(player);
}

// The sound decision for the pager's CURRENT page, the per-page counterpart of
// the first-appearance decision in MediaViewerController viewDidLayoutSubviews.
// Returns NO only when the current page has no player yet (an image page, or a
// video page still attaching one), so the caller may retry; YES when the page
// was decided or needs no decision.
static BOOL PiPDecideFullscreenPageSound(UIViewController *pager, UIViewController *viewer, AVPlayer *player) {
    ApolloPiPPagerSoundState *state = PiPPagerSoundState(pager);
    if (!state) return YES;
    // Only the page on screen: a neighbour laid out mid-swipe may never become
    // current (a cancelled swipe), and viewControllers updates on completion.
    if (PiPPagerCurrentViewer(pager) != viewer) return YES;
    if (!player) return NO;
    if (player == state.decidedPlayer) return YES;
    ApolloPiPController *controller = sPiPSharedController;
    if (!controller || !controller.active || controller.restoring) return YES;
    // The fullscreen→PiP button's own dismissal round trip, not a page change.
    if (sFSPiPPending) return YES;
    // Same conditions as the first appearance: the card's own post is not
    // another video (a card opened since then, e.g. from a comments pane over
    // this viewer, may be this pager's post).
    id pageLink = ApolloObjectIvar(pager, "link");
    id cardLink = controller.link;
    if (pageLink && cardLink && (pageLink == cardLink || [pageLink isEqual:cardLink])) {
        state.decidedPlayer = player;
        return YES;
    }
    state.decidedPlayer = player;
    // The first appearance's decision is still armed (the viewer opened on an
    // image page): this page makes it, with the reading from the opening.
    BOOL held;
    if (controller.viewerDecisionPending) {
        controller.viewerDecisionPending = NO;
        held = controller.soundHeldWhenViewerOpened;
    } else if (state.pageChangeReadingTaken) {
        held = state.heldSoundAtPageChange;
    } else {
        held = ApolloPiP_CardHoldsSound();
    }
    state.pageChangeReadingTaken = NO;
    if (player == controller.player) {
        ApolloLog(@"[PiP] Fullscreen page adopted the card's player — no sound decision");
        return YES;
    }
    if (PiPFullscreenPlayerIsSilentClip(player)) {
        ApolloLog(@"[PiP] Fullscreen viewer paged to a GIF or silent clip — no sound decision");
        return YES;
    }
    ApolloLog(@"[PiP] Fullscreen viewer paged to another video, player %p (card held the sound when the page changed: %d)",
              player, (int)held);
    ApolloPiP_YieldAudioToPlayer(player, ApolloPiPSoundRequestFullscreen, held);
    return YES;
}

// After a completed page change: the incoming viewer's layout passes ran while
// it was not yet current, and no reliable layout pass follows, so decide here.
// Its player may still be attaching: retry a few times (the viewer's own
// layout pass, when the player materializes, decides too; whichever is first
// wins and the other sees decidedPlayer).
static void PiPDecideCurrentFullscreenPage(UIViewController *pager, NSUInteger attempts) {
    if (!PiPPagerSoundState(pager)) return;
    UIViewController *viewer = PiPPagerCurrentViewer(pager);
    // Only MediaViewerController pages can hold a player.
    if (!viewer || (sPiPMediaViewerClass && ![viewer isMemberOfClass:sPiPMediaViewerClass])) return;
    if (PiPDecideFullscreenPageSound(pager, viewer, PiPFullscreenViewerPlayer(viewer))) return;
    if (attempts <= 1) {
        ApolloLog(@"[PiP] Fullscreen page has no player after the page change (image page, or still loading) — no sound decision yet");
        return;
    }
    __weak UIViewController *weakPager = pager;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIViewController *strongPager = weakPager;
        if (!strongPager) return;
        PiPDecideCurrentFullscreenPage(strongPager, attempts - 1);
    });
}

// ---------------------------------------------------------------------------
// MediaViewerController adopts the shared player layer in viewDidLayoutSubviews
// (sub_100366fa4) when fullscreen opens. If fullscreen takes the player we own,
// yield: close the card but keep playback running — fullscreen owns it now.
// When fullscreen dismisses, native scrolled-away behavior resumes (and a new
// PiP can engage on the next scroll).
// ---------------------------------------------------------------------------
%hook MediaViewerController

- (void)viewDidLayoutSubviews {
    %orig;

    // The child's layout pass is where the player materializes (shared-layer
    // adoption or own-player creation) without any parent re-layout — refresh
    // the parent's PiP button visibility from here too.
    if (sPiPEnabled) {
        UIViewController *pager = PiPMediaPageVCForChild((UIViewController *)self);
        if (pager) PiPRefreshFullscreenPiPButton(pager);
    }

    ApolloPiPController *controller = sPiPSharedController;
    if (!controller) return;
    if (!controller.active && !controller.inlineNativePiP) return;

    AVPlayer *fullscreenPlayer = PiPFullscreenViewerPlayer(self);
    if (!fullscreenPlayer) return;

    if (controller.active && fullscreenPlayer == controller.player
        && controller.pinned && !((UIViewController *)self).viewIfLoaded.window) {
        // A viewer that is already off screen (the dismissal that CREATED a
        // pinned card from the fullscreen button) lays out once more on its
        // way out — it isn't adopting anything.
    } else if (controller.active && fullscreenPlayer == controller.player) {
        ApolloLog(@"[PiP] Fullscreen viewer adopted our player — yielding");
        // The viewer owns the player and its sound now: not a close.
        controller.handingToOtherOwner = YES;
        [controller teardownKeepPlaying:YES];
    } else if (controller.active && controller.link) {
        // Same post re-opened in fullscreen with a DIFFERENT player (a
        // fullscreen-origin card's player was never adopted by an inline
        // node, so re-tapping the post media creates a fresh one). Two live
        // players of the same content — close the card, fullscreen wins.
        UIViewController *pager = PiPMediaPageVCForChild((UIViewController *)self);
        id pageLink = ApolloObjectIvar(pager, "link");
        if (pageLink && (pageLink == controller.link || [pageLink isEqual:controller.link])) {
            ApolloLog(@"[PiP] Fullscreen re-opened our post with a new player — closing card");
            // Clear sessionClaimedAudibly FIRST (mirrors
            // ApolloPiP_YieldAudioToPlayer): fullscreen owns the session now —
            // its native Unmute-When-Opened claim carries no sAutoUnmutedPlayer
            // protection, so the teardown's Ambient + setActive:NO handback
            // would land on top of it, interrupting the fresh player (opens
            // stopped) and leaving it muted==NO-but-silent (#560 signature).
            // The music resume cue is deferred to the viewer's close.
            PiPLeaveSessionToViewer(controller);
            // Fullscreen took over the post: its dismissal decides the
            // header's and the feed's sound, not this card's close.
            controller.handingToOtherOwner = YES;
            [controller teardownKeepPlaying:NO];
        }
    } else if (controller.active) {
        // Nil-link card (URL-opened inline video): no link to dedupe on, so
        // match the fresh fullscreen player's asset URL against the card's.
        // Same two-live-players situation and session-handback hazard as the
        // link-match branch above.
        NSURL *cardURL = PiPAssetURLForNode(nil, controller.player);
        if (cardURL && [cardURL isEqual:PiPAssetURLForNode(nil, fullscreenPlayer)]) {
            ApolloLog(@"[PiP] Fullscreen re-opened our video (asset URL match) — closing card");
            PiPLeaveSessionToViewer(controller);
            controller.handingToOtherOwner = YES;
            [controller teardownKeepPlaying:NO];
        }
    }
    // "When Another Video Gets Sound" for a fullscreen viewer of a different
    // post (armed by MediaPageViewController viewWillAppear:). Decided only now
    // that the viewer's player is known: a viewer that adopted the card's own
    // player (a nil-link card's own video) is not another video, and pausing
    // it here would open fullscreen stopped. The branches
    // above run first, so an adopted or same-content card is already gone
    // (teardown clears the flag) and never reaches the decision.
    UIViewController *soundPager = PiPMediaPageVCForChild((UIViewController *)self);
    // Only the page on screen decides: a neighbour laid out mid-swipe may never
    // become current (a cancelled swipe).
    if (controller.viewerDecisionPending && PiPPagerCurrentViewer(soundPager) == (UIViewController *)self) {
        controller.viewerDecisionPending = NO;
        // Later page swipes compare against this player and take their own
        // reading (PiPDecideFullscreenPageSound).
        ApolloPiPPagerSoundState *pagerSound = PiPPagerSoundState(soundPager);
        pagerSound.decidedPlayer = fullscreenPlayer;
        pagerSound.pageChangeReadingTaken = NO;
        if (controller.active && PiPFullscreenPlayerIsSilentClip(fullscreenPlayer)) {
            ApolloLog(@"[PiP] Fullscreen viewer opened a GIF or silent clip — no sound decision");
        } else if (controller.active && fullscreenPlayer != controller.player) {
            ApolloLog(@"[PiP] Fullscreen viewer of another video has its player %p (card held the sound when it opened: %d)",
                      fullscreenPlayer, (int)controller.soundHeldWhenViewerOpened);
            ApolloPiP_YieldAudioToPlayer(fullscreenPlayer, ApolloPiPSoundRequestFullscreen,
                                         controller.soundHeldWhenViewerOpened);
        } else {
            ApolloLog(@"[PiP] Fullscreen viewer adopted the card's player — no sound decision");
        }
    } else {
        // A page this viewer paged to after the first decision (no-op unless
        // this viewer is the armed pager's current page with a new player).
        PiPDecideFullscreenPageSound(soundPager, (UIViewController *)self, fullscreenPlayer);
    }
    // Fullscreen creates its own (dormant) AVPictureInPictureController on the
    // shared layer — retire our inline one to avoid two controllers on it.
    if (fullscreenPlayer == controller.inlineNativePlayer) {
        [controller disarmInlineNativePiPIfIdle];
    }
}

%end

// ---------------------------------------------------------------------------
// MediaPageViewController (the fullscreen pager, hosts the chrome): the "enter
// PiP" button + the dismissal that resolves a pending PiP request. See the
// "Fullscreen → PiP entry point" section above.
// ---------------------------------------------------------------------------
// Set on a pager after its first viewWillAppear: (one viewer, one sound decision).
static char kPiPPagerAppearedKey;

%hook MediaPageViewController

- (void)viewDidLayoutSubviews {
    %orig;
    PiPRefreshFullscreenPiPButton(self);
}

// "When Another Video Gets Sound": a fullscreen viewer of a DIFFERENT post is
// another video getting the sound. Record whether the card holds the sound
// now, before the viewer's player exists and Apollo's fullscreen unmute
// (VideoSharingManager.activeAudioPlayer) can mute the card; the decision
// itself waits for MediaViewerController viewDidLayoutSubviews, where the
// viewer's player is known. Apollo's fullscreen unmute is left alone.
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    // Arm the decision on the pager's first appearance only. It reappears
    // after a share sheet, an alert or a pushed screen it presented; that is
    // not another video getting the sound, and a re-arm would read the state
    // the first decision already produced.
    UIViewController *pager = (UIViewController *)self;
    if (objc_getAssociatedObject(pager, &kPiPPagerAppearedKey)) return;
    objc_setAssociatedObject(pager, &kPiPPagerAppearedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloPiPController *controller = sPiPSharedController;
    if (!controller || !controller.active || controller.restoring) return;
    // The fullscreen→PiP button's own dismissal round trip, not a new viewer.
    if (sFSPiPPending) return;
    // Missing ivar → nil, never a crash (ApolloObjectIvar, not MSHookIvar).
    id pageLink = ApolloObjectIvar(self, "link");
    if (!pageLink) {
        ApolloLog(@"[PiP] Fullscreen viewer opening, but its link can't be read — no sound decision");
        return;
    }
    id cardLink = controller.link;
    if (cardLink && (pageLink == cardLink || [pageLink isEqual:cardLink])) return;  // the card's own post
    // The debounced value: a looping card passing through rate 0 at this
    // instant must not read as "not holding".
    controller.soundHeldWhenViewerOpened = ApolloPiP_CardHoldsSound();
    controller.viewerDecisionPending = YES;
    // This pager also decides each video page it is swiped to.
    objc_setAssociatedObject(pager, &kPiPPagerSoundStateKey, [ApolloPiPPagerSoundState new],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloLog(@"[PiP] Fullscreen viewer of another post opening (card holds the sound: %d) — deciding once its player is known",
              (int)controller.soundHeldWhenViewerOpened);
}

// Interactive swipe starting: read the card's sound before the incoming
// page's player can take it.
- (void)pageViewController:(id)pageViewController willTransitionToViewControllers:(id)pendingViewControllers {
    %orig;
    PiPNotePagerPageChangeStarting((UIViewController *)self);
}

// Hardware-keyboard paging (keyCommands): same reading as a swipe.
- (void)nextPicture {
    PiPNotePagerPageChangeStarting((UIViewController *)self);
    %orig;
}

- (void)previousPicture {
    PiPNotePagerPageChangeStarting((UIViewController *)self);
    %orig;
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig; // native force-mute + mute dance scheduling happen in here
    // An image page never produces a player: drop an undecided fullscreen
    // decision with its viewer, so it can't act on a later one.
    ApolloPiPController *controller = sPiPSharedController;
    if (controller.viewerDecisionPending) {
        ApolloLog(@"[PiP] Fullscreen viewer closed before its player was known — dropping the sound decision");
        controller.viewerDecisionPending = NO;
    }
    // A closing viewer makes no more page decisions (its pages can lay out
    // once more on the way out). One that is only covered keeps its state.
    UIViewController *pager = (UIViewController *)self;
    if (pager.isBeingDismissed || pager.isMovingFromParentViewController) {
        objc_setAssociatedObject(pager, &kPiPPagerSoundStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        PiPHandBackSessionAfterViewer();
    }
    PiPResolveFullscreenPiPRequest();
}

// Album page swipes: viewControllers (and so the current page's player) only
// updates when the transition completes — no reliable layout pass follows, so
// refresh the button's visibility here too, and make the new page's sound
// decision (retrying while its player attaches). A cancelled swipe drops the
// reading it took: the page on screen did not change.
- (void)pageViewController:(id)pageViewController didFinishAnimating:(BOOL)finished
   previousViewControllers:(id)previousViewControllers transitionCompleted:(BOOL)completed {
    %orig;
    if (completed) PiPRefreshFullscreenPiPButton(self);
    UIViewController *pager = (UIViewController *)self;
    if (completed) {
        PiPDecideCurrentFullscreenPage(pager, 4);
    } else {
        PiPPagerSoundState(pager).pageChangeReadingTaken = NO;
    }
}

%new
- (void)apolloPiP_enterTapped:(id)sender {
    if (![self respondsToSelector:@selector(close)]) return;
    // Re-check the gate at tap time: visibility only re-evaluates on layout
    // passes, so a reachability flip while the viewer sits open can leave the
    // button stale-visible. Hide and stand down instead of acting.
    AVPlayer *player = nil;
    AVPlayerLayer *sharedLayer = nil;
    BOOL shared = NO;
    if (PiPFullscreenOwnedPathAllowed(self)) {
        player = PiPOwnedPlayerFromMediaPageVC(self);
    } else {
        player = PiPFullscreenSharedCandidate(self, &sharedLayer);
        shared = player != nil;
    }
    if (!player) {
        ApolloLog(@"[PiP] Fullscreen PiP tapped but the gate closed — hiding button");
        PiPRefreshFullscreenPiPButton(self);
        return;
    }
    sFSPiPPending = YES;
    sFSPiPPlayer = player; // strong — must outlive the viewer (it owns the player)
    sFSPiPShared = shared;
    sFSPiPSharedLayer = sharedLayer;
    // Read now: the presenting chain is gone by the time the dismissal resolves.
    // Split layouts (the open iPhone Duo) put their own container on top, so the
    // post's header being on screen counts too.
    sFSPiPFromComments = PiPViewerPresentedOverComments((UIViewController *)self)
        || ApolloVideoUnmute_CommentsHeaderIsOnScreen(nil, player, ApolloObjectIvar(self, "link"));
    // Deliberate audibility, NOT raw player.muted: a preference-muted
    // fullscreen player reads muted == NO under an Ambient session, and
    // restoring "unmuted" from that would claim the exclusive Playback session
    // for content the user never audibly played (issue #560).
    sFSPiPWasMuted = !PiPPlayerIsDeliberatelyAudible(player);
    // A video that played to its end was not paused by the user, so the card
    // keeps its sound and restarts it (PiPScheduleFullscreenFixup already
    // rewinds with PiPRewindIfStoppedAtEnd before play). An ended video is one
    // AVPlayer reported as played to its end (DidPlayToEndTime) and that has not
    // moved since; a time tolerance can't tell that from a pause in the last
    // frames. A pause just before the end, or a paused scrub to the end, is a
    // pause and opens the card paused and silent (phone pass F1).
    BOOL ended = PiPPlayerPlayedToEndAndParked(player);
    sFSPiPWasPlaying = player.rate != 0 || ended;
    sFSPiPAudibleHandoff = !sFSPiPWasMuted && sFSPiPWasPlaying;
    sFSPiPLink = ApolloObjectIvar(self, "link");
    NSUInteger token = ++sFSPiPRequestToken;
    ApolloLog(@"[PiP] Fullscreen PiP button tapped (muted=%d, playing=%d, ended=%d, shared=%d, overComments=%d) — dismissing viewer",
              sFSPiPWasMuted, sFSPiPWasPlaying, (int)ended, shared, (int)sFSPiPFromComments);
    // Failsafe: if the dismissal never completes, drop the request so stale
    // state can't hijack a later dismissal. Token-keyed — a second request can
    // legitimately start within this window, which the first request's expiry
    // must not clobber.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (sFSPiPPending && sFSPiPRequestToken == token) {
            ApolloLog(@"[PiP] Fullscreen PiP request expired unresolved — dropping");
            sFSPiPPending = NO;
            sFSPiPPlayer = nil;
            sFSPiPLink = nil;
            sFSPiPShared = NO;
            sFSPiPSharedLayer = nil;
            sFSPiPAudibleHandoff = NO;
        }
    });
    // The native X path: haptic + closeMethod=0 + dismissViewControllerAnimated.
    [(id)self close];
}

%end

// ---------------------------------------------------------------------------
// Feed long-press → "Picture in Picture" (explicit entry). A large feed
// cell's context menu (PostCellActionTaker) gains a first item when the press
// lands on a playing inline video; choosing it pins the card over the visible
// cell (see `pinned`). Comments headers keep their own media menu
// (ApolloFeedAlbumMenus replaces it wholesale), and compact cells have no
// inline player, so only LargePostCellNode qualifies. Same build-time static +
// provider wrap + run-after-dismiss pattern as ApolloMediaDownloadActions.xm.
// ---------------------------------------------------------------------------

@interface ApolloPiPLongPressContext : NSObject
@property (nonatomic, weak) id cellNode;
@property (nonatomic, weak) id richMediaNode;
@property (nonatomic, weak) id videoNode;
@property (nonatomic, weak) AVPlayer *player;
@property (nonatomic, strong) id link;
@property (nonatomic) BOOL ended;
@property (nonatomic, copy) dispatch_block_t pending;
@end
@implementation ApolloPiPLongPressContext
@end

static char kPiPLongPressContextKey;
static ApolloPiPLongPressContext *sPiPLongPressBuilding;

static ApolloPiPLongPressContext *PiPLongPressContextFor(UIContextMenuInteraction *interaction, CGPoint location) {
    if (!sPiPEnabled || !ApolloClassLargePostCellNode) return nil;
    UIView *source = interaction.view;
    id cell = ApolloSendObject(source, @selector(asyncdisplaykit_node)) ?: ApolloSendObject(source, @selector(node));
    if (![cell isKindOfClass:ApolloClassLargePostCellNode]) return nil;
    id richMediaNode = PiPRichMediaNodeFromCell(cell);
    id videoNode = PiPVideoNodeFromRichMedia(richMediaNode);
    UIView *videoView = PiPViewForNode(videoNode);
    if (!videoView.window || videoView.window != source.window) return nil;
    if (!CGRectContainsPoint(videoView.bounds, [videoView convertPoint:location fromView:source])) return nil;
    AVPlayer *player = ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode);
    if (!player.currentItem) return nil;
    if (PiPNodeIsGifContent(videoNode, player) && !PiPGifsActivated()) return nil;
    ApolloPiPController *controller = sPiPSharedController;
    if (controller.active && controller.player == player) return nil; // already in the card

    ApolloPiPLongPressContext *context = [ApolloPiPLongPressContext new];
    context.cellNode = cell;
    context.richMediaNode = richMediaNode;
    context.videoNode = videoNode;
    context.player = player;
    context.link = ApolloObjectIvar(richMediaNode, "link");
    return context;
}

static void PiPRunLongPressTakeover(ApolloPiPLongPressContext *context) {
    id videoNode = context.videoNode;
    AVPlayer *player = context.player;
    // The cell may have been reused or its player swapped while the menu was up.
    if (!videoNode || !player || ApolloVideoUnmute_GetPlayerFromVideoNode(videoNode) != player) {
        ApolloLog(@"[PiP] Long-press PiP: player changed under the menu — skipping");
        return;
    }
    id link = ApolloObjectIvar(context.richMediaNode, "link");
    if (context.link && link != context.link && ![link isEqual:context.link]) {
        ApolloLog(@"[PiP] Long-press PiP: cell reused for another post — skipping");
        return;
    }
    ApolloPiPController *controller = [ApolloPiPController sharedController];
    if (controller.active && controller.player == player) return;
    PiPRewindIfStoppedAtEnd(player);
    if (player.rate == 0) [player play];
    ApolloLog(@"[PiP] Long-press PiP: pinned takeover of feed player %p (origin=feed)", player);
    [controller pinnedTakeOverFromCell:context.cellNode richMediaNode:context.richMediaNode
                             videoNode:videoNode player:player inlineLayer:nil
                                origin:ApolloPiPCardOriginFeed];
    // The long-press item is an explicit entry. Runs from the menu action,
    // never from a feed visibility tick.
    if (controller.active && controller.player == player) {
        [controller unmuteOnOpenIfWantedForExplicitEntry:YES];
    }
}

static UIMenu *PiPLongPressAddItem(UIMenu *menu, ApolloPiPLongPressContext *context) {
    if (!menu) return menu;
    __weak ApolloPiPLongPressContext *weakContext = context;
    UIAction *action = [UIAction actionWithTitle:@"Picture in Picture"
                                           image:[UIImage systemImageNamed:@"pip.enter"]
                                      identifier:nil
                                         handler:^(__unused UIAction *a) {
        ApolloPiPLongPressContext *selection = weakContext;
        if (!selection) return;
        dispatch_block_t run = ^{ PiPRunLongPressTakeover(selection); };
        // Run once the menu has finished dismissing — the card's reveal and the
        // menu's dismissal animation would otherwise fight over the cell.
        if (selection.ended) dispatch_async(dispatch_get_main_queue(), run);
        else selection.pending = run;
    }];
    NSMutableArray *children = [menu.children mutableCopy] ?: [NSMutableArray array];
    [children insertObject:action atIndex:0];
    return [menu menuByReplacingChildren:children];
}

// ApolloFeedAlbumMenus swaps a feed video's whole menu for its media menu
// (Copy Link, Save Video, Share), dropping the provider wrapped in the
// configuration hook below. It asks for the press being built here, so its own
// menu gets the item too.
static ApolloPiPLongPressContext *sPiPLongPressWrapped;

id ApolloPiP_LongPressInFlight(void) {
    return sPiPLongPressWrapped;
}

UIMenu *ApolloPiP_MenuAddingLongPressItem(UIMenu *menu, id press) {
    return press ? PiPLongPressAddItem(menu, (ApolloPiPLongPressContext *)press) : menu;
}

%hook _TtC6Apollo19PostCellActionTaker

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction configurationForMenuAtLocation:(CGPoint)location {
    ApolloPiPLongPressContext *context = PiPLongPressContextFor(interaction, location);
    ApolloPiPLongPressContext *previous = sPiPLongPressBuilding;
    sPiPLongPressBuilding = context;
    UIContextMenuConfiguration *configuration = nil;
    @try {
        configuration = %orig;
    } @finally {
        sPiPLongPressBuilding = previous;
    }
    return configuration;
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction willEndForConfiguration:(UIContextMenuConfiguration *)configuration animator:(id<UIContextMenuInteractionAnimating>)animator {
    %orig;
    ApolloPiPLongPressContext *context = objc_getAssociatedObject(configuration, &kPiPLongPressContextKey);
    if (!context) return;
    // Read pending at completion, not willEnd: UIKit can select the action
    // after willEnd has started. The animator keeps this snapshot alive.
    dispatch_block_t finish = ^{
        context.ended = YES;
        dispatch_block_t pending = context.pending;
        context.pending = nil;
        if (pending) pending();
    };
    if (animator) [animator addCompletion:finish];
    else dispatch_async(dispatch_get_main_queue(), finish);
}

%end

%hook UIContextMenuConfiguration

+ (instancetype)configurationWithIdentifier:(id)identifier previewProvider:(id)previewProvider actionProvider:(UIMenu *(^)(NSArray<UIMenuElement *> *))actionProvider {
    ApolloPiPLongPressContext *context = sPiPLongPressBuilding;
    if (!context || !actionProvider) return %orig;
    sPiPLongPressBuilding = nil; // one configuration per press
    UIMenu *(^nativeProvider)(NSArray *) = [actionProvider copy];
    UIMenu *(^provider)(NSArray *) = ^UIMenu *(NSArray *suggested) {
        return PiPLongPressAddItem(nativeProvider(suggested), context);
    };
    ApolloPiPLongPressContext *previousWrapped = sPiPLongPressWrapped;
    sPiPLongPressWrapped = context;
    id configuration = nil;
    @try {
        configuration = %orig(identifier, previewProvider, provider);
    } @finally {
        sPiPLongPressWrapped = previousWrapped;
    }
    objc_setAssociatedObject(configuration, &kPiPLongPressContextKey, context, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return configuration;
}

%end

// ---------------------------------------------------------------------------
// Feed view controllers: restore PiP into a visible feed cell right after a
// back-pop (no scroll events fire on pop, so the visibility hook alone would
// leave the video double-displayed until the user scrolls). MUST cover every
// feed that hosts LargePostCellNode — the cell's visibility hook defers its
// restore here during a back-swipe, so a feed without this hook would strand the
// card: the main/subreddit feed, saved/profile feeds, the search-results and
// lite/peek feeds, and the friends feed. Each also records on viewDidDisappear:
// whether a push covered it, so the next appearance can tell a back-pop from a
// modal dismissal or tab switch (PiPNoteFeedViewControllerDisappeared).
// ---------------------------------------------------------------------------
%hook PostsViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    PiPHandleFeedViewControllerAppeared((UIViewController *)self);
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    PiPNoteFeedViewControllerDisappeared((UIViewController *)self);
}

%end

%hook SavedPostsCommentsViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    PiPHandleFeedViewControllerAppeared((UIViewController *)self);
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    PiPNoteFeedViewControllerDisappeared((UIViewController *)self);
}

%end

%hook ProfileViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    PiPHandleFeedViewControllerAppeared((UIViewController *)self);
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    PiPNoteFeedViewControllerDisappeared((UIViewController *)self);
}

%end

%hook PostsSearchResultsViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    PiPHandleFeedViewControllerAppeared((UIViewController *)self);
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    PiPNoteFeedViewControllerDisappeared((UIViewController *)self);
}

%end

%hook LitePostsViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    PiPHandleFeedViewControllerAppeared((UIViewController *)self);
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    PiPNoteFeedViewControllerDisappeared((UIViewController *)self);
}

%end

%hook FriendsViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    PiPHandleFeedViewControllerAppeared((UIViewController *)self);
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    PiPNoteFeedViewControllerDisappeared((UIViewController *)self);
}

%end

// =============================================================================
// MARK: - Constructor
// =============================================================================

%ctor {
    Class touchHintVideoNodeClass = objc_getClass("_TtC6Apollo18TouchHintVideoNode");
    Class richMediaNodeClass = objc_getClass("_TtC6Apollo13RichMediaNode");
    Class largePostCellClass = objc_getClass("_TtC6Apollo17LargePostCellNode");
    Class mediaViewerClass = objc_getClass("_TtC6Apollo21MediaViewerController");
    Class mediaPageVCClass = objc_getClass("_TtC6Apollo23MediaPageViewController");
    Class postsVCClass = objc_getClass("_TtC6Apollo19PostsViewController");
    Class savedPostsVCClass = objc_getClass("_TtC6Apollo32SavedPostsCommentsViewController");
    Class profileVCClass = objc_getClass("_TtC6Apollo21ProfileViewController");
    // Also LargePostCellNode-hosting feeds — see the feed VC hook comment above.
    Class searchResultsVCClass = objc_getClass("_TtC6Apollo32PostsSearchResultsViewController");
    Class litePostsVCClass = objc_getClass("_TtC6Apollo23LitePostsViewController");
    Class friendsVCClass = objc_getClass("_TtC6Apollo21FriendsViewController");
    Class asVideoNodeClass = objc_getClass("ASVideoNode"); // loop kill-switch

    ApolloLog(@"[PiP] ctor: TouchHintVideoNode=%p RichMediaNode=%p LargePostCellNode=%p MediaViewerController=%p PostsVC=%p SavedPostsVC=%p ProfileVC=%p ASVideoNode=%p",
              (__bridge void *)touchHintVideoNodeClass, (__bridge void *)richMediaNodeClass,
              (__bridge void *)largePostCellClass, (__bridge void *)mediaViewerClass,
              (__bridge void *)postsVCClass, (__bridge void *)savedPostsVCClass, (__bridge void *)profileVCClass,
              (__bridge void *)asVideoNodeClass);

    if (!touchHintVideoNodeClass || !richMediaNodeClass || !largePostCellClass
        || !mediaViewerClass || !mediaPageVCClass || !postsVCClass || !asVideoNodeClass) {
        ApolloLog(@"[PiP] ctor: FATAL — required classes not found, PiP disabled");
        return;
    }

    sPiPMediaViewerClass = mediaViewerClass;
    sPiPMediaPageVCClass = mediaPageVCClass;

    // Mark every item that plays to its end (see PiPPlayerPlayedToEndAndParked).
    // Fires for every video in the app, feed loops included, so it only records
    // the playhead and never logs. The mark is dropped again on any time jump
    // (see the TimeJumped observer below).
    [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        if (sPiPEnabled && [note.object isKindOfClass:[AVPlayerItem class]]) {
            PiPNoteItemPlayedToEnd((AVPlayerItem *)note.object);
            [sPiPSharedController replayEndedItemIfCellIsGone:(AVPlayerItem *)note.object];
        }
    }];

    // Any time jump (replay or loop seek to zero, a scrub, the card's own
    // rewind) drops the end mark, so only an item that reached its end by
    // playing and hasn't been moved since keeps it. Same rule: every video
    // fires this, so no logging.
    [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemTimeJumpedNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        if ([note.object isKindOfClass:[AVPlayerItem class]]) {
            PiPClearItemPlayedToEnd((AVPlayerItem *)note.object);
        }
    }];

    %init(
        TouchHintVideoNode = touchHintVideoNodeClass,
        RichMediaNode = richMediaNodeClass,
        LargePostCellNode = largePostCellClass,
        MediaViewerController = mediaViewerClass,
        MediaPageViewController = mediaPageVCClass,
        PostsViewController = postsVCClass,
        SavedPostsCommentsViewController = savedPostsVCClass ?: postsVCClass,
        ProfileViewController = profileVCClass ?: postsVCClass,
        PostsSearchResultsViewController = searchResultsVCClass ?: postsVCClass,
        LitePostsViewController = litePostsVCClass ?: postsVCClass,
        FriendsViewController = friendsVCClass ?: postsVCClass,
        ASVideoNode = asVideoNodeClass
    );

    if ([AVPictureInPictureController instancesRespondToSelector:@selector(initWithContentSource:)]) {
        %init(PiPContentSourceInit);
    }

    ApolloLog(@"[PiP] ctor: hooks initialized");
}
