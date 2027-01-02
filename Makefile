export ARCHS = arm64
export libFLEX_ARCHS = arm64

# SDK 26.0 preserves the supported iOS 14 device deployment floor. Merely
# pinning SDK 27.1 by name does not bypass its iOS 15 minimum deployment target.
# Alternate SDK pins are developer builds and require an explicit iOS 15+ floor.
# Simulator callers pass TARGET explicitly and bypass this device configuration.
APOLLO_DEVICE_SDK ?= 26.0
_APOLLO_XCODE_DEVELOPER := $(or $(DEVELOPER_DIR),$(shell xcode-select -p 2>/dev/null))

ifeq ($(filter command line,$(origin TARGET)),)
  ifneq ($(APOLLO_DEVICE_SDK),26.0)
    ifeq ($(origin APOLLO_DEVICE_DEPLOY),undefined)
      $(error An alternate APOLLO_DEVICE_SDK requires an explicit compatible APOLLO_DEVICE_DEPLOY; SDK 27.1 requires 15.0 or newer)
    endif
    ifneq ($(shell printf '%s\n' '$(APOLLO_DEVICE_DEPLOY)' | awk -F. '{ print ($$1 + 0 >= 15) }'),1)
      $(error Alternate device SDK builds require APOLLO_DEVICE_DEPLOY=15.0 or newer; use SDK 26.0 for iOS 14 support)
    endif
  endif
  APOLLO_DEVICE_DEPLOY ?= 14.0
  TARGET := iphone:clang:$(APOLLO_DEVICE_SDK):$(APOLLO_DEVICE_DEPLOY)
  $(info [ApolloReborn] Device Theos SDK pin $(APOLLO_DEVICE_SDK) (TARGET=$(TARGET)))
endif

INSTALL_TARGET_PROCESSES = Apollo
THEOS_LEAN_AND_MEAN = 1

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ApolloReborn

SRC_DIR := src
MODULES_DIR := modules
SSZIPARCHIVE_DIR := $(MODULES_DIR)/ZipArchive/SSZipArchive
FFMPEG_KIT_DIR := $(MODULES_DIR)/ffmpeg-kit
FLEXING_DIR := $(MODULES_DIR)/FLEXing
THEME_GALLERY_DIR := theme-gallery
THEME_GALLERY_GEN_H := $(THEOS_PROJECT_DIR)/$(THEME_GALLERY_DIR)/generated/ApolloThemeGalleryCatalog.gen.h
THEME_GALLERY_GEN_M := $(THEOS_PROJECT_DIR)/$(THEME_GALLERY_DIR)/generated/ApolloThemeGalleryCatalog.gen.m
WHATS_NEW_DIR := whats-new
WHATS_NEW_GEN_H := $(THEOS_PROJECT_DIR)/$(WHATS_NEW_DIR)/generated/ApolloWhatsNewCatalog.gen.h
WHATS_NEW_GEN_M := $(THEOS_PROJECT_DIR)/$(WHATS_NEW_DIR)/generated/ApolloWhatsNewCatalog.gen.m
BARK_ICON_NAMES_H := $(THEOS_PROJECT_DIR)/$(SRC_DIR)/generated/ApolloBarkIconNames.gen.h

SSZIPARCHIVE_FILES = $(wildcard $(SSZIPARCHIVE_DIR)/*.m) \
    $(wildcard $(SSZIPARCHIVE_DIR)/minizip/*.c) \
    $(wildcard $(SSZIPARCHIVE_DIR)/minizip/compat/*.c)

# KSCrash local crash recording (src/crash/). Only the recording layer is
# compiled — Core, RecordingCore, Recording — never the Sinks/Installations/
# Filters/BootTime/DiscSpace modules, so the library has no reporting or
# transmission capability at all. Pinned via the modules/KSCrash submodule
# (2.5.1); the explicit per-module find below cannot pick up sources from
# modules an upstream bump might add.
KSCRASH_DIR := $(MODULES_DIR)/KSCrash
KSCRASH_CORE_DIR := $(KSCRASH_DIR)/Sources/KSCrashCore
KSCRASH_RECORDING_CORE_DIR := $(KSCRASH_DIR)/Sources/KSCrashRecordingCore
KSCRASH_RECORDING_DIR := $(KSCRASH_DIR)/Sources/KSCrashRecording

KSCRASH_FILES := \
    $(shell find $(KSCRASH_CORE_DIR) $(KSCRASH_RECORDING_CORE_DIR) $(KSCRASH_RECORDING_DIR) \
        -type f \( -name '*.c' -o -name '*.m' -o -name '*.mm' -o -name '*.cpp' \) | sort)

# ApolloFavoriteConfirm.xm must stay after ApolloSubredditIndexPolish.xm and
# ApolloFollowingSection.xm so its favoriteSubredditButtonTapped: hook is outermost.
# ApolloInboxCommentScroll.xm must stay after ApolloScrollToTop.xm so its
# scrollViewShouldScrollToTop: and tab-reselect hooks are outermost: ScrollToTop
# returns NO without %orig when it runs its own jump, which would skip ending
# the landing hold.
# ApolloInsetCardLists.xm must stay after ipad/ApolloPaneContent.xm so its ASTableView
# constrainedSizeForNodeAtIndexPath: hook is outermost: PaneContent subtracts the safe
# area from the width it gets, and a card's width already excludes it.
# ApolloHolidayButtons.xm and ApolloHolidayEffects.xm must stay before
# ApolloThemeRuntime.xm and ApolloFlairColors.xm: those modules' ASImageNode and
# flair hooks are outermost and step aside for the holiday art.
# ApolloAppLanguageReading.m must stay the last source with hooks (added below).
ApolloReborn_FILES = \
    $(SRC_DIR)/ApolloClasses.m \
    $(SRC_DIR)/localization/ApolloUICatalog.m \
    $(SRC_DIR)/localization/ApolloAppLanguage.m \
    $(SRC_DIR)/localization/ApolloAppLanguageHooks.xm \
    $(SRC_DIR)/localization/ApolloAppLanguageDownload.m \
    $(SRC_DIR)/settings/ApolloLanguageViewController.m \
    $(SRC_DIR)/ApolloFoundationModels.swift \
    $(SRC_DIR)/ApolloAISummary.xm \
    $(SRC_DIR)/ApolloAICloudBridge.m \
    $(SRC_DIR)/ApolloAutoHideMetaFeeds.xm \
    $(SRC_DIR)/ApolloDevvitPosts.xm \
    $(SRC_DIR)/ApolloWhatsNew.xm \
    $(SRC_DIR)/ApolloWhatsNewHalloween.m \
    $(SRC_DIR)/ApolloWhatsNewSnow.m \
    $(SRC_DIR)/ApolloWhatsNewChristmas.m \
    $(SRC_DIR)/ApolloWhatsNewNewYear.m \
    $(SRC_DIR)/ApolloSnow.m \
    $(SRC_DIR)/ApolloHolidaySnow.xm \
    $(SRC_DIR)/ApolloRebornThemes.m \
    $(SRC_DIR)/ApolloHolidayTheme.m \
    $(SRC_DIR)/settings/ApolloHolidayThemeViewController.m \
    $(SRC_DIR)/settings/ApolloSettingsSlider.m \
    $(WHATS_NEW_GEN_M) \
    $(SRC_DIR)/Tweak.xm \
    $(SRC_DIR)/ApolloCommon.m \
    $(SRC_DIR)/ApolloLogRedaction.m \
    $(SRC_DIR)/ApolloSessionState.m \
    $(SRC_DIR)/ApolloSavedSignInCheck.m \
    $(SRC_DIR)/ApolloSessionRestoration.xm \
    $(SRC_DIR)/ApolloInlineImageMetadata.m \
    $(SRC_DIR)/ApolloDeviceGeometry.m \
    $(SRC_DIR)/ApolloDeviceDisplay.m \
    $(SRC_DIR)/ApolloDeviceDisplayHooks.xm \
    $(SRC_DIR)/ApolloDuoSplitView.xm \
    $(SRC_DIR)/ApolloDuoAccount.m \
    $(SRC_DIR)/ApolloDuoRailCore.m \
    $(SRC_DIR)/ApolloDuoNavigationGestures.m \
    $(SRC_DIR)/ApolloDuoSplitDivider.m \
    $(SRC_DIR)/ApolloDuoFeedRail.m \
    $(SRC_DIR)/ApolloDuoPostContent.m \
    $(SRC_DIR)/ApolloDuoRail.xm \
    $(SRC_DIR)/ApolloDuoSubsChrome.m \
    $(SRC_DIR)/ApolloDuoSubsChromeHooks.xm \
    $(SRC_DIR)/ApolloProfilePagination.xm \
    $(SRC_DIR)/ApolloListEmptyState.xm \
    $(SRC_DIR)/ApolloSpinnerSafeArea.xm \
    $(SRC_DIR)/ApolloGatedSubreddit.m \
    $(SRC_DIR)/ApolloShowHiddenPosts.m \
    $(SRC_DIR)/ApolloShowHiddenPostsHooks.xm \
    $(SRC_DIR)/ApolloShowHiddenPostsSettings.xm \
    $(SRC_DIR)/ApolloEmptyFeedNextPage.xm \
    $(SRC_DIR)/ApolloPredictionsRegexReuse.xm \
    $(SRC_DIR)/ApolloPasscodeLockPrompt.xm \
    $(SRC_DIR)/ApolloWebTextDecoding.m \
    $(SRC_DIR)/ApolloNitterInstances.m \
    $(SRC_DIR)/ApolloMemoryDiagnostics.m \
    $(SRC_DIR)/settings/ApolloSettingsTableViewController.m \
    $(SRC_DIR)/settings/ApolloSettingsForm.m \
    $(SRC_DIR)/settings/ApolloSetupPreset.m \
    $(SRC_DIR)/settings/ApolloSetupAssistant.m \
    $(SRC_DIR)/settings/ApolloSettingsShortcutsViewController.m \
    $(SRC_DIR)/settings/ApolloSettingsPinnedPreview.m \
    $(SRC_DIR)/settings/ApolloProfilePicturesPreview.m \
    $(SRC_DIR)/settings/ApolloContributors.m \
    $(SRC_DIR)/settings/ApolloBackupRestore.m \
    $(SRC_DIR)/settings/ApolloBackupDocument.m \
    $(SRC_DIR)/settings/ApolloAutomaticBackup.m \
    $(SRC_DIR)/settings/ApolloAutomaticBackupViewController.m \
    $(SRC_DIR)/settings/ApolloKeylessRouteStatusViewController.m \
    $(SRC_DIR)/settings/ApolloHoustonSettingsViewController.m \
    $(SRC_DIR)/settings/ApolloLocalBackupsViewController.m \
    $(SRC_DIR)/settings/ApolloBackupActionsCell.m \
    $(SRC_DIR)/settings/ApolloThanksToViewController.m \
    $(SRC_DIR)/settings/ApolloBuyUsACoffeeViewController.m \
    $(SRC_DIR)/settings/ApolloRedditTrackingViewController.m \
    $(SRC_DIR)/settings/ApolloWallpaperViewerViewController.m \
    $(SRC_DIR)/settings/ApolloWallpapersViewController.m \
    $(SRC_DIR)/settings/ApolloReportViewController.m \
    $(SRC_DIR)/settings/ApolloSettingsRouter.m \
    $(SRC_DIR)/settings/ApolloSettingsSearch.m \
    $(SRC_DIR)/settings/ApolloNewSettingsModel.m \
    $(SRC_DIR)/settings/ApolloNewSettings.m \
    $(SRC_DIR)/ApolloToast.m \
    $(SRC_DIR)/ApolloRedditMediaUpload.m \
    $(SRC_DIR)/ApolloUploadOriginalGIF.m \
    $(SRC_DIR)/ApolloUploadAlbumCompatibility.m \
    $(SRC_DIR)/ApolloNotificationBackend.m \
    $(SRC_DIR)/ApolloBarkIconResolver.m \
    $(SRC_DIR)/ApolloUsageHeartbeat.m \
    $(SRC_DIR)/ApolloAppIcon.m \
    $(SRC_DIR)/ApolloUpdateManifest.m \
    $(SRC_DIR)/ApolloUpdateManifestCache.m \
    $(SRC_DIR)/ApolloUpdatePromptViewController.m \
    $(SRC_DIR)/ApolloUpdateChecker.m \
    $(SRC_DIR)/ApolloPushNotifications.m \
    $(SRC_DIR)/ApolloLiquidGlassIconIDs.m \
    $(SRC_DIR)/ApolloBarkNotifications.m \
    $(SRC_DIR)/ApolloChatUnreadPoller.m \
    $(SRC_DIR)/ApolloChatRoomDirectory.m \
    $(SRC_DIR)/ApolloUserProfileCache.m \
    $(SRC_DIR)/ApolloSubredditInfoCache.m \
    $(SRC_DIR)/ApolloNativeSubredditIcons.m \
    $(SRC_DIR)/ApolloSubredditCustomBannerCache.m \
    $(SRC_DIR)/ApolloSubredditCustomIconCache.m \
    $(SRC_DIR)/ApolloSubredditDefaultAssets.c \
    $(SRC_DIR)/ApolloSubredditLayout.m \
    $(SRC_DIR)/ApolloImmersiveHeaderBackground.m \
    $(SRC_DIR)/ApolloIdentityHeaderLayout.m \
    $(SRC_DIR)/ApolloUserAvatars.xm \
    $(SRC_DIR)/ApolloScrapeWebView.m \
    $(SRC_DIR)/ApolloProfileSocialLinks.m \
    $(SRC_DIR)/ApolloProfileRoles.m \
    $(SRC_DIR)/ApolloProfileRolesBylines.xm \
    $(SRC_DIR)/ApolloBadgeBookCatalog.m \
    $(SRC_DIR)/ApolloBadgeBookScraper.m \
    $(SRC_DIR)/ApolloBadgeBookViewController.m \
    $(SRC_DIR)/ApolloBadgeBookStrip.m \
    $(SRC_DIR)/ApolloModeratorAvatars.xm \
    $(SRC_DIR)/ApolloPublicStickyAsSubreddit.xm \
    $(SRC_DIR)/ApolloSubredditHeaders.xm \
    $(SRC_DIR)/ApolloSubredditHighlights.xm \
    $(SRC_DIR)/ApolloGalleryFeed.m \
    $(SRC_DIR)/ApolloGalleryFilters.xm \
    $(SRC_DIR)/ApolloGallerySource.xm \
    $(SRC_DIR)/ApolloGalleryImageLoader.m \
    $(SRC_DIR)/ApolloGalleryMediaActions.m \
    $(SRC_DIR)/ApolloGalleryImageViewer.m \
    $(SRC_DIR)/ApolloGalleryViewController.m \
    $(SRC_DIR)/ApolloGalleryPinchIntroduction.m \
    $(SRC_DIR)/ApolloGalleryVideoExport.xm \
    $(SRC_DIR)/ApolloSaveAllMediaItems.m \
    $(SRC_DIR)/ApolloSaveAllMedia.xm \
    $(SRC_DIR)/ApolloSaveAllMediaBridge.swift \
    $(SRC_DIR)/ApolloSaveAllMediaMenus.xm \
    $(SRC_DIR)/ApolloGIFSaveActivity.xm \
    $(SRC_DIR)/ApolloShareMediaHandoff.xm \
    $(SRC_DIR)/ApolloShareSheetPopoverAnchor.xm \
    $(SRC_DIR)/ApolloMediaDownloadActions.xm \
    $(SRC_DIR)/ApolloImageActions.m \
    $(SRC_DIR)/ApolloLinkedAlbumPostControls.xm \
    $(SRC_DIR)/ApolloFeedAlbumMenus.xm \
    $(SRC_DIR)/ApolloGalleryMenu.xm \
    $(SRC_DIR)/ApolloForYouFeedModel.m \
    $(SRC_DIR)/ApolloForYouFeed.xm \
    $(SRC_DIR)/ApolloGalleryOrientation.xm \
    $(SRC_DIR)/ApolloBannedProfile.xm \
    $(SRC_DIR)/ApolloImageUploadHost.xm \
    $(SRC_DIR)/ApolloNewVideoPost.xm \
    $(SRC_DIR)/ApolloPhotoPostComposerScrollFix.xm \
    $(SRC_DIR)/ApolloMarkdownToolbarGif.xm \
    $(SRC_DIR)/ApolloNativeGiphyComment.m \
    $(SRC_DIR)/ApolloComposerToolbarTint.xm \
    $(SRC_DIR)/ApolloComposerGlassToolbar.xm \
    $(SRC_DIR)/ApolloComposerTranslate.xm \
    $(SRC_DIR)/ApolloComposerTranslateText.m \
    $(SRC_DIR)/ApolloComposerTranslation.swift \
    $(SRC_DIR)/ApolloComposerLayout.xm \
    $(SRC_DIR)/ApolloComposerMentionGuard.xm \
    $(SRC_DIR)/ApolloPostComposerStyle.xm \
    $(SRC_DIR)/ApolloEditorToolbar.xm \
    $(SRC_DIR)/ApolloEditorToolbarLayout.m \
    $(SRC_DIR)/ApolloMarkdownBodyCleanup.xm \
    $(SRC_DIR)/ApolloSpoilerReveal.m \
    $(SRC_DIR)/ApolloSpoilerRevealCopies.xm \
    $(SRC_DIR)/ApolloGiphyClient.m \
    $(SRC_DIR)/GiphyPickerViewController.m \
    $(SRC_DIR)/ApolloCommentVoteInsights.m \
    $(SRC_DIR)/ApolloCreatedAtAlert.xm \
    $(SRC_DIR)/ApolloDeletedCommentsData.m \
    $(SRC_DIR)/ApolloDeletedCommentsUI.xm \
    $(SRC_DIR)/ApolloDeletedCommentsMenu.xm \
    $(SRC_DIR)/ApolloState.m \
    $(SRC_DIR)/ApolloShareLinks.xm \
    $(SRC_DIR)/ApolloSafariDarkLoading.xm \
    $(SRC_DIR)/ApolloMedia.xm \
    $(SRC_DIR)/ApolloAsyncDisplayGuard.xm \
    $(SRC_DIR)/ApolloTiledText.m \
    $(SRC_DIR)/ApolloFeedGalleryCarousel.xm \
    $(SRC_DIR)/ApolloSwipeUpComments.xm \
    $(SRC_DIR)/ApolloMediaMetadata.m \
    $(SRC_DIR)/ApolloMediaAutoplay.m \
    $(SRC_DIR)/ApolloVideoVisibility.m \
    $(SRC_DIR)/ApolloCommentsCollapse.xm \
    $(SRC_DIR)/ApolloListRowTap.xm \
    $(SRC_DIR)/ApolloCommentHeaderLayout.xm \
    $(SRC_DIR)/ApolloMaintainerTint.m \
    $(SRC_DIR)/ApolloFindInComments.xm \
    $(SRC_DIR)/ApolloFindInCommentsGlass.xm \
    $(SRC_DIR)/ApolloStatsRowTouch.xm \
    $(SRC_DIR)/ApolloCommentVoteFlicker.xm \
    $(SRC_DIR)/ApolloThreeStateVoting.xm \
    $(SRC_DIR)/ApolloFeedSubredditIcons.xm \
    $(SRC_DIR)/ApolloPostedCommentInsert.xm \
    $(SRC_DIR)/ApolloLoadMoreComments.xm \
    $(SRC_DIR)/ApolloCommentSubmitFailure.xm \
    $(SRC_DIR)/ApolloPostSubmitFailure.xm \
    $(SRC_DIR)/ApolloLiveCommentsFollow.xm \
    $(SRC_DIR)/ApolloCommentNavigationModel.m \
    $(SRC_DIR)/ApolloCommentNavigator.xm \
    $(SRC_DIR)/ApolloCommentNavigatorUI.xm \
    $(SRC_DIR)/settings/ApolloSettingsGeneralTable.xm \
    $(SRC_DIR)/settings/ApolloSettingsNativeInjections.xm \
    $(SRC_DIR)/ApolloPerPostCommentSort.xm \
    $(SRC_DIR)/ApolloStickiedMarkRead.xm \
    $(SRC_DIR)/ApolloURLOpenCommentSort.xm \
    $(SRC_DIR)/ApolloLiquidGlass.xm \
    $(SRC_DIR)/ApolloFrameRate.m \
    $(SRC_DIR)/ApolloNavigationActions.xm \
    $(SRC_DIR)/ApolloNavigationMenuHold.m \
    $(SRC_DIR)/ApolloNavigationTitlePresentation.xm \
    $(SRC_DIR)/ApolloTabBarTitles.xm \
    $(SRC_DIR)/ApolloTabBarStyle.xm \
    $(SRC_DIR)/ApolloHolidayTabIcons.xm \
    $(SRC_DIR)/ApolloHolidayArt.m \
    $(SRC_DIR)/ApolloHolidayButtons.xm \
    $(SRC_DIR)/ApolloHolidayEffects.xm \
    $(SRC_DIR)/ApolloHolidayLights.xm \
    $(SRC_DIR)/ApolloScrollEdgePopFix.xm \
    $(SRC_DIR)/ApolloInterruptibleNavTransition.xm \
    $(SRC_DIR)/ApolloSystemBackSwipeGuard.xm \
    $(SRC_DIR)/ApolloLiquidGlassIconPicker.xm \
    $(SRC_DIR)/ApolloLiquidGlassSpotlight.m \
    $(SRC_DIR)/ApolloModmailLayout.xm \
    $(SRC_DIR)/ApolloModmailSubjectCounter.xm \
    $(SRC_DIR)/ApolloCrosspostTitle.xm \
    $(SRC_DIR)/ApolloMessagesKeyboardInset.xm \
    $(SRC_DIR)/ApolloTrueBlackKeyboard.xm \
    $(SRC_DIR)/ApolloSpelling.xm \
    $(SRC_DIR)/ApolloAutoHideTabBar.xm \
    $(SRC_DIR)/ApolloTopBarScrollPresentation.m \
    $(SRC_DIR)/ApolloCompactTabBarView.m \
    $(SRC_DIR)/ApolloListBottomInsetGuard.xm \
    $(SRC_DIR)/ApolloTabBarHideStyle.xm \
    $(SRC_DIR)/ApolloIPadTabBarBottom.xm \
    $(SRC_DIR)/ipad/ApolloPaneLayout.m \
    $(SRC_DIR)/ipad/ApolloIPadLayoutWelcome.m \
    $(SRC_DIR)/ipad/ApolloPaneDiagnostics.m \
    $(SRC_DIR)/ipad/ApolloPaneGeometry.m \
    $(SRC_DIR)/ipad/ApolloPaneTransitionObserver.m \
    $(SRC_DIR)/ipad/ApolloPaneChrome.m \
    $(SRC_DIR)/ipad/ApolloPaneMessageBar.xm \
    $(SRC_DIR)/ipad/ApolloPaneSidebar.m \
    $(SRC_DIR)/ipad/ApolloPaneFocus.m \
    $(SRC_DIR)/ipad/ApolloPaneMenus.xm \
    $(SRC_DIR)/ipad/ApolloPaneContent.xm \
    $(SRC_DIR)/ApolloInsetCardLists.xm \
    $(SRC_DIR)/ipad/ApolloPaneColumnHostViewController.m \
    $(SRC_DIR)/ipad/ApolloPaneRouting.m \
    $(SRC_DIR)/ipad/ApolloPaneForwardHistory.m \
    $(SRC_DIR)/ipad/ApolloPaneSplitViewController.m \
    $(SRC_DIR)/ipad/ApolloPaneInstall.xm \
    $(SRC_DIR)/ipad/ApolloPaneEntryPoints.xm \
    $(SRC_DIR)/ipad/ApolloPaneRouter.xm \
    $(SRC_DIR)/ipad/ApolloPaneGallery.m \
    $(SRC_DIR)/ApolloScrollEdgeEffect.xm \
    $(SRC_DIR)/ApolloProgressiveBlur.xm \
    $(SRC_DIR)/settings/ApolloSettings.xm \
    $(SRC_DIR)/settings/ApolloSettingsTabMenu.xm \
    $(SRC_DIR)/settings/ApolloShortcutListEditing.xm \
    $(SRC_DIR)/ApolloUpvotedPostsFeed.m \
    $(SRC_DIR)/ApolloRecentlyRead.xm \
    $(SRC_DIR)/ApolloIntelligenceBridge.xm \
    $(SRC_DIR)/settings/ApolloSiriSettingsViewController.m \
    $(SRC_DIR)/ApolloProfileMoreMenu.xm \
    $(SRC_DIR)/ApolloHiddenContentData.m \
    $(SRC_DIR)/ApolloHiddenContentViewController.m \
    $(SRC_DIR)/ApolloHiddenContentMediaBridge.swift \
    $(SRC_DIR)/ApolloHiddenContentNative.xm \
    $(SRC_DIR)/ApolloHiddenContentMenu.xm \
    $(SRC_DIR)/ApolloProfileRowWrapper.xm \
    $(SRC_DIR)/ApolloHideLinksBatchFix.xm \
    $(SRC_DIR)/ApolloSavedItemsDeduplicator.m \
    $(SRC_DIR)/ApolloSavedCategories.xm \
    $(SRC_DIR)/ApolloSavedCategoryStore.m \
    $(SRC_DIR)/ApolloSavedCategoryIcon.m \
    $(SRC_DIR)/ApolloSavedCategoryIndicator.xm \
    $(SRC_DIR)/ApolloSavedCategoryPill.xm \
    $(SRC_DIR)/ApolloSavedCategoryButton.xm \
    $(SRC_DIR)/ApolloSavedCategoryMenu.xm \
    $(SRC_DIR)/ApolloSwiftIvarBridge.swift \
    $(SRC_DIR)/ApolloCommentSnapshots.swift \
    $(SRC_DIR)/ApolloUserFlair.xm \
    $(SRC_DIR)/ApolloOwnCommentFlair.xm \
    $(SRC_DIR)/ApolloFlairColors.xm \
    $(SRC_DIR)/ApolloBoldPostTitles.xm \
    $(SRC_DIR)/ApolloPostTitleWidth.xm \
    $(SRC_DIR)/ApolloNativeActionMenus.xm \
    $(SRC_DIR)/ApolloContextMenuPreviewTheme.xm \
    $(SRC_DIR)/ApolloPostPreviewWindowGuard.xm \
    $(SRC_DIR)/ApolloActionMenu.xm \
    $(SRC_DIR)/ApolloActionMenuLayout.m \
    $(SRC_DIR)/ApolloHostedVideo.m \
    $(SRC_DIR)/ApolloRedditVideoPlaylist.m \
    $(SRC_DIR)/ApolloRedditVideoPlaylistProtocol.xm \
    $(SRC_DIR)/ApolloHouston.xm \
    $(SRC_DIR)/ApolloOfflineLibrary.m \
    $(SRC_DIR)/ApolloRedgifsTokenRefresh.m \
    $(SRC_DIR)/ApolloSportsClipResolver.m \
    $(SRC_DIR)/ApolloSportsClips.xm \
    $(SRC_DIR)/ApolloRedgifsSubdomainFix.xm \
    $(SRC_DIR)/ApolloRedgifsQueuedFetchesLock.m \
    $(SRC_DIR)/ApolloSwiftSingletonCapture.m \
    $(SRC_DIR)/ApolloShareAsImageGallery.xm \
    $(SRC_DIR)/ApolloShareAsImageLinkMode.m \
    $(SRC_DIR)/ApolloShareAsImageLink.xm \
    $(SRC_DIR)/ApolloShareAsVideo.xm \
    $(SRC_DIR)/ApolloShareAsImagePreviewFix.xm \
    $(SRC_DIR)/ApolloTranslation.xm \
    $(SRC_DIR)/ApolloAppleTranslation.swift \
    $(SRC_DIR)/ApolloAppleTranslateSheet.swift \
    $(SRC_DIR)/ApolloAppleTranslateSheet.xm \
    $(SRC_DIR)/ApolloVideoUnmute.xm \
    $(SRC_DIR)/ApolloFeedVideoScrubber.xm \
    $(SRC_DIR)/ApolloFeedVideoScrolling.xm \
    $(SRC_DIR)/ApolloVideoStartBuffer.m \
    $(SRC_DIR)/ApolloVideoStartBufferHooks.xm \
    $(SRC_DIR)/ApolloForwardSwipeExpiry.xm \
    $(SRC_DIR)/ApolloForwardSwipeCancellation.xm \
    $(SRC_DIR)/ApolloVideoSwipeFix.xm \
    $(SRC_DIR)/ApolloVideoPlaybackSpeed.xm \
    $(SRC_DIR)/ApolloVideoHoldSpeed.xm \
    $(SRC_DIR)/ApolloYouTubePlayback.m \
    $(SRC_DIR)/ApolloYouTubeCaptions.xm \
    $(SRC_DIR)/ApolloYouTubePiP.xm \
    $(SRC_DIR)/ApolloYouTubeFullscreen.xm \
    $(SRC_DIR)/ApolloYouTubeInPost.xm \
    $(SRC_DIR)/ApolloYouTubeLinks.m \
    $(SRC_DIR)/ApolloPictureInPicture.xm \
    $(SRC_DIR)/ApolloPiPPolicy.m \
    $(SRC_DIR)/ApolloScrollToTop.xm \
    $(SRC_DIR)/ApolloInboxCommentScroll.xm \
    $(SRC_DIR)/ApolloFloatingTabs.xm \
    $(SRC_DIR)/ApolloAnimeDetection.m \
    $(SRC_DIR)/ApolloAnimeTracker.m \
    $(SRC_DIR)/ApolloAnimeTitleAssist.m \
    $(SRC_DIR)/ApolloAnimeTrackerAuth.m \
    $(SRC_DIR)/ApolloAnimeLookupViewController.m \
    $(SRC_DIR)/ApolloAnimeTrackerMenu.xm \
    $(SRC_DIR)/ApolloFloatingTabsCrests.m \
    $(SRC_DIR)/ApolloFloatingTabsCrestFace.m \
    $(SRC_DIR)/ApolloFloatingTabsActivity.swift \
    $(SRC_DIR)/ApolloFloatingTabsFaceStrip.swift \
    widgets/Sources/FloatingTabsActivity.swift \
    $(SRC_DIR)/ApolloMediaPreviewErrorFix.xm \
    $(SRC_DIR)/ApolloRedgifsMissingDuration.m \
    $(SRC_DIR)/ApolloRedgifsFailureReason.m \
    $(SRC_DIR)/ApolloRedgifsErrorCards.xm \
    $(SRC_DIR)/ApolloFeedShortcutsAppearance.m \
    $(SRC_DIR)/ApolloSubredditIndexPolish.xm \
    $(SRC_DIR)/ApolloSubredditListEditing.xm \
    $(SRC_DIR)/ApolloSubredditListLaunchSettle.xm \
    $(SRC_DIR)/ApolloQuickActions.xm \
    $(SRC_DIR)/ApolloHideModSubreddits.xm \
    $(SRC_DIR)/ApolloMultiredditEdit.xm \
    $(SRC_DIR)/ApolloFollowingSection.xm \
    $(SRC_DIR)/ApolloFavoriteConfirm.xm \
    $(SRC_DIR)/ApolloSubredditSidebar.xm \
    $(SRC_DIR)/ApolloTagFilters.xm \
    $(SRC_DIR)/ApolloThemeTokens.m \
    $(SRC_DIR)/ApolloThemeCompiler.m \
    $(SRC_DIR)/ApolloThemeStore.m \
    $(SRC_DIR)/ApolloThemeGalleryCatalog.m \
    $(THEME_GALLERY_GEN_M) \
    $(SRC_DIR)/ApolloThemeRuntime.xm \
    $(SRC_DIR)/ApolloThemeHCT.c \
    $(SRC_DIR)/ApolloThemePaletteEngine.m \
    $(SRC_DIR)/ApolloThemeAI.m \
    $(SRC_DIR)/ApolloThemeAISheets.m \
    $(SRC_DIR)/ApolloThemeAIOverlay.m \
    $(SRC_DIR)/ApolloThemeManagerViewController.m \
    $(SRC_DIR)/ApolloThemeGalleryViewController.m \
    $(SRC_DIR)/ApolloThemeManagerIntegration.xm \
    $(SRC_DIR)/ApolloThemeIntegrations.xm \
    $(SRC_DIR)/ApolloThemeShareImage.m \
    $(SRC_DIR)/ApolloThemeQRScanViewController.m \
    $(SRC_DIR)/ApolloSearchInPlace.xm \
    $(SRC_DIR)/ApolloSearchNativeBar.xm \
    $(SRC_DIR)/ApolloSearchObserverCleanup.xm \
    $(SRC_DIR)/ApolloJumpBarSuggestionTint.xm \
    $(SRC_DIR)/ApolloJumpBarTitle.xm \
    $(SRC_DIR)/ApolloSubredditSwitcherSheet.xm \
    $(SRC_DIR)/ApolloSubredditSwitcherHold.xm \
    $(SRC_DIR)/ApolloSearchHeaderOverlapFix.xm \
    $(SRC_DIR)/ApolloSearchTabFixes.xm \
    $(SRC_DIR)/ApolloSearchLandingViewController.m \
    $(SRC_DIR)/ApolloSearchRecents.m \
    $(SRC_DIR)/ApolloSearchLandingPreferences.m \
    $(SRC_DIR)/ApolloSearchVisitRecording.xm \
    $(SRC_DIR)/ApolloGoogleSearch.m \
    $(SRC_DIR)/ApolloGoogleSearchViewController.m \
    $(SRC_DIR)/ApolloGoogleSearchTab.m \
    $(SRC_DIR)/ApolloKagiSearch.m \
    $(SRC_DIR)/ApolloKagiSearchParsing.m \
    $(SRC_DIR)/ApolloImageChestResolver.m \
    $(SRC_DIR)/ApolloImgChestUpload.m \
    $(SRC_DIR)/ApolloLinkPreviewModel.m \
    $(SRC_DIR)/ApolloLinkPreviewCache.m \
    $(SRC_DIR)/ApolloLinkPreviewShapeMemory.m \
    $(SRC_DIR)/ApolloLinkPreviewFetcher.m \
    $(SRC_DIR)/ApolloInlineImages.xm \
    $(SRC_DIR)/ApolloInlineLinkPreviews.xm \
    $(SRC_DIR)/ApolloChatInlineImages.xm \
    $(SRC_DIR)/ApolloChatComposer.xm \
    $(SRC_DIR)/ApolloMessageDraftStore.m \
    $(SRC_DIR)/ApolloMessagesReplyBarRestore.xm \
    $(SRC_DIR)/ApolloUnreadBadges.xm \
    $(SRC_DIR)/ApolloChatsFilter.xm \
    $(SRC_DIR)/ApolloDirectChatWeb.xm \
    $(SRC_DIR)/ApolloLinkCardTitleFallback.xm \
    $(SRC_DIR)/ApolloFeedTextPostThumbnails.xm \
    $(SRC_DIR)/ApolloMediaHinge.xm \
    $(SRC_DIR)/ApolloDuoVideoLayout.xm \
    $(SRC_DIR)/ApolloTweetBuddy.xm \
	$(SRC_DIR)/ApolloVisionOSFix.xm \
    $(SRC_DIR)/ApolloVisionOSHover.xm \
    $(SRC_DIR)/ApolloVisionOSMultiwindow.xm \
    $(SRC_DIR)/ApolloWebAuthViewController.m \
    $(SRC_DIR)/ApolloWebAuthPopupViewController.m \
    $(SRC_DIR)/ApolloWebJSON.m \
    $(SRC_DIR)/ApolloRedditTokenMint.m \
    $(SRC_DIR)/ApolloReduceRateLimiting.m \
    $(SRC_DIR)/ApolloAccountSuspension.m \
    $(SRC_DIR)/ApolloSuspensionBanner.m \
    $(SRC_DIR)/ApolloWebJSONWriteRepair.m \
    $(SRC_DIR)/ApolloWebJSONFriends.m \
    $(SRC_DIR)/ApolloWebJSONRoutes.m \
    $(SRC_DIR)/ApolloWebJSONRouteUpdates.m \
    $(SRC_DIR)/ApolloWebJSONIdentity.xm \
    $(SRC_DIR)/ApolloSubscriptionRefreshGuard.m \
    $(SRC_DIR)/ApolloAllPlusMerge.m \
    $(SRC_DIR)/ApolloAllPlusNSFW.xm \
    $(SRC_DIR)/ApolloWebSessionLoginViewController.m \
    $(SRC_DIR)/ApolloWebSessionStore.m \
    $(SRC_DIR)/ApolloProfileEditorWebViewController.m \
    $(SRC_DIR)/ApolloPollVoting.xm \
    $(SRC_DIR)/ApolloPollCompose.xm \
    $(SRC_DIR)/settings/ApolloPollSettingsViewController.m \
    $(SRC_DIR)/ApolloSimDebugTap.xm \
    $(SRC_DIR)/ApolloManualSignInViewController.m \
    $(SRC_DIR)/ApolloAccountCredentials.m \
    $(SRC_DIR)/ApolloRedditTracking.m \
    $(SRC_DIR)/ApolloAccountSubscriptions.m \
    $(SRC_DIR)/ApolloPerAccountFavorites.m \
    $(SRC_DIR)/ApolloFavoritesSorting.m \
    $(SRC_DIR)/ApolloAccountSwitcherViewController.xm \
    $(SRC_DIR)/ApolloSignInSplash.xm \
    $(SRC_DIR)/ApolloHideSubscribePrompt.xm \
    $(SRC_DIR)/ApolloPixelPals.xm \
    $(SRC_DIR)/settings/CustomAPIViewController.m \
    $(SRC_DIR)/settings/ApolloSubredditLayoutPreview.m \
    $(SRC_DIR)/settings/ApolloSubredditLayoutViewController.m \
    $(SRC_DIR)/settings/ApolloSubredditSectionsViewController.m \
    $(SRC_DIR)/settings/ApolloActionMenuSettingsViewController.m \
    $(SRC_DIR)/settings/ApolloEditorToolbarSettingsViewController.m \
    $(SRC_DIR)/settings/ApolloReorderItemCell.m \
    $(SRC_DIR)/settings/ApolloAISettingsViewController.m \
    $(SRC_DIR)/settings/ApolloDeletedCommentsSettingsViewController.m \
    $(SRC_DIR)/settings/ApolloKagiSessionLinkViewController.m \
    $(SRC_DIR)/settings/ApolloProfileLayoutViewController.m \
    $(SRC_DIR)/settings/ApolloLayoutPreviewCard.m \
    $(SRC_DIR)/settings/ApolloLinkPreviewSettingsViewController.m \
    $(SRC_DIR)/settings/InlineMediaSettingsViewController.m \
    $(SRC_DIR)/settings/InfoRowSettingsViewController.m \
    $(SRC_DIR)/settings/ApolloOpenInAppViewController.m \
    $(SRC_DIR)/settings/ApolloAnimeLookupSettingsViewController.m \
    $(SRC_DIR)/settings/ApolloLinkCompanionViewController.m \
    $(SRC_DIR)/settings/ApolloLinkCompanionIconData.m \
    $(SRC_DIR)/settings/TranslationSettingsViewController.m \
    $(SRC_DIR)/settings/SavedCategoriesViewController.m \
    $(SRC_DIR)/settings/ApolloSavedCategoryEditViewController.m \
    $(SRC_DIR)/TagFiltersViewController.m \
    $(SRC_DIR)/ApolloTagFilterStore.m \
    $(SRC_DIR)/ApolloFilterAddPrompt.m \
    $(SRC_DIR)/ApolloFilterText.m \
    $(SRC_DIR)/ApolloPostFilterStore.m \
    $(SRC_DIR)/ApolloPostFilters.xm \
    $(SRC_DIR)/ApolloFiltersBlocksInject.xm \
    $(SRC_DIR)/ApolloSubredditFilterDetailViewController.m \
    $(SRC_DIR)/PictureInPictureViewController.m \
    $(SRC_DIR)/Defaults.m \
    $(SRC_DIR)/UIWindow+Apollo.m \
    $(SRC_DIR)/fishhook.c \
    $(SRC_DIR)/crash/ApolloCrashManager.m \
    $(SRC_DIR)/crash/ApolloCrashContext.m \
    $(SRC_DIR)/crash/ApolloCrashSanitizer.m \
    $(SRC_DIR)/crash/ApolloCrashAttachment.m \
    $(SRC_DIR)/crash/ApolloCrashPromptCoordinator.m \
    $(SRC_DIR)/crash/ApolloCrashReviewViewController.m \
    $(SRC_DIR)/crash/ApolloCrashReportsViewController.m \
    $(SRC_DIR)/crash/ApolloCrashBugsnagNeutralize.xm \
    $(KSCRASH_FILES) \
    $(SSZIPARCHIVE_FILES)
ApolloReborn_FRAMEWORKS = UIKit Security LocalAuthentication AVFoundation AVKit OSLog NaturalLanguage ImageIO StoreKit Photos PhotosUI SafariServices SystemConfiguration WebKit AuthenticationServices CoreImage Vision LinkPresentation SwiftUI UniformTypeIdentifiers Metal QuartzCore CoreMotion SpriteKit
# The YouTube caption guard reads the per-app subtitle setting (ApolloYouTubeCaptions.xm).
ApolloReborn_FRAMEWORKS += MediaAccessibility
ApolloReborn_WEAK_FRAMEWORKS += Symbols
ApolloReborn_LIBRARIES = z iconv
# FoundationModels (Apple on-device AI) only ships in the iOS 26+ SDK. Weak-link
# it so the dylib still loads on older OSes (the Swift bridge guards every call
# behind #available(iOS 26)), but ONLY when the build SDK actually contains the
# framework. Older toolchains — e.g. CI's Xcode 16 / iOS 18 SDK, which predates
# it — would otherwise fail at link with "framework 'FoundationModels' not
# found". On those SDKs `#if canImport(FoundationModels)` is already false, so
# the Swift bridge references no FM symbols and the flag isn't needed (the
# feature simply reports unavailable in that build).
ifneq ($(wildcard $(SYSROOT)/System/Library/Frameworks/FoundationModels.framework),)
ApolloReborn_LDFLAGS += -weak_framework FoundationModels
endif
# FoundationModels' @Generable / @Guide macros are implemented by the
# FoundationModelsMacros compiler plugin, which ships in the iPhoneOS
# *platform* plugin dir — NOT the toolchain's default host/plugins. Because we
# build against the copied SDK in $THEOS/sdks (outside the .platform), swiftc
# doesn't auto-add that path, so the macro can't resolve ("plugin for module
# 'FoundationModelsMacros' not found"). Point swiftc at the platform plugin
# dir explicitly, only when it's present. (Nothing uses the macros right now —
# theme generation moved off guided generation entirely — but the flag is
# harmless and any future @Generable use silently needs it.)
FM_PLUGIN_PATH := $(_APOLLO_XCODE_DEVELOPER)/Platforms/iPhoneOS.platform/Developer/usr/lib/swift/host/plugins
ifneq ($(shell test -f "$(FM_PLUGIN_PATH)/libFoundationModelsMacros.dylib" && echo yes),)
ApolloReborn_SWIFTFLAGS += -plugin-path "$(FM_PLUGIN_PATH)"
endif
# Apple's Translation framework (used by the on-device "apple" translation provider in
# ApolloAppleTranslation.swift) only exists on iOS 18.0+. Weak-link it so the tweak still
# loads on older iOS, where the Apple provider is gated off at runtime.
ApolloReborn_LDFLAGS += -weak_framework Translation
# widgets/Sources/FloatingTabsActivity.swift is compiled into the tweak and the
# widget extension; only the tweak has to weak-link what it imports.
ApolloReborn_SWIFTFLAGS += -DAPOLLO_TWEAK
ApolloReborn_CFLAGS = -fobjc-arc -Wno-error=unguarded-availability-new -Wno-error=deprecated-declarations -Wno-module-import-in-extern-c -I$(THEOS_PROJECT_DIR)/$(SRC_DIR) -I$(THEOS_PROJECT_DIR)/liquid-glass/generated -I$(THEOS_PROJECT_DIR)/$(THEME_GALLERY_DIR)/generated -I$(THEOS_PROJECT_DIR)/$(WHATS_NEW_DIR)/generated -I$(THEOS_PROJECT_DIR)/$(MODULES_DIR) -I$(THEOS_PROJECT_DIR)/$(SSZIPARCHIVE_DIR) -I$(THEOS_PROJECT_DIR)/$(SSZIPARCHIVE_DIR)/minizip -DHAVE_ARC4RANDOM_BUF -DHAVE_ICONV -DHAVE_INTTYPES_H -DHAVE_PKCRYPT -DHAVE_STDINT_H -DHAVE_WZAES -DHAVE_ZLIB -DZLIB_COMPAT

# KSCrash include paths (public `include/` dirs plus module roots for private
# headers and the Monitors subdir). KSCRASH_NAMESPACE suffixes every public
# KSCrash symbol AND ObjC class (KSCrash -> KSCrash_ApolloReborn, via
# KSCrashNamespace.h token pasting), so a second KSCrash copy in the process —
# Apollo's own Bugsnag vendors a fork — can never collide at the symbol level.
# The define is global so the src/crash/ consumers see the same renamed classes.
ApolloReborn_CFLAGS += \
    -I$(THEOS_PROJECT_DIR)/$(KSCRASH_CORE_DIR)/include \
    -I$(THEOS_PROJECT_DIR)/$(KSCRASH_RECORDING_CORE_DIR)/include \
    -I$(THEOS_PROJECT_DIR)/$(KSCRASH_RECORDING_CORE_DIR) \
    -I$(THEOS_PROJECT_DIR)/$(KSCRASH_RECORDING_DIR)/include \
    -I$(THEOS_PROJECT_DIR)/$(KSCRASH_RECORDING_DIR) \
    -I$(THEOS_PROJECT_DIR)/$(KSCRASH_RECORDING_DIR)/Monitors \
    -DKSCRASH_NAMESPACE=_ApolloReborn

# No explicit -std/-fexceptions for KSCrash's C++ sources: clang's defaults
# (gnu++17, exceptions on) already satisfy them, and Theos feeds CCFLAGS to
# the Swift module-interface build, where a C++ -std flag is a hard error.
ApolloReborn_LIBRARIES += c++

SETTINGS_ICON_RESOURCES = $(THEOS_PROJECT_DIR)/.theos/settings-icon-resources
ApolloReborn_BUNDLE_RESOURCE_DIRS = Resources $(SETTINGS_ICON_RESOURCES)
ApolloReborn_BUNDLE_RESOURCES = \
    assets/bark-icons/low-battery.png \
    assets/bark-icons/palette.png \
    widgets/Sources/Assets.xcassets/ApolloAvatar.imageset/apollo-avatar@3x.png

# Temporary theme-RE instrumentation (theme builder spike). Opt-in only:
#   APOLLO_THEME_RE=1 scripts/run-in-sim.sh
ifeq ($(APOLLO_THEME_RE),1)
ApolloReborn_FILES += $(SRC_DIR)/ApolloThemeRE.xm
ApolloReborn_CFLAGS += -DAPOLLO_THEME_RE=1
endif

# Houston (modules/Houston submodule): the Swift library src/ApolloHouston.xm
# uses to answer API-Key-Free accounts' /api/info.json from the GraphQL API.
# Its sources compile into the tweak. To build against another Houston
# checkout without bumping the submodule, set HOUSTON_DIR, e.g.
#   HOUSTON_DIR=../Houston scripts/run-in-sim.sh
HOUSTON_DIR ?= modules/Houston
HOUSTON_SOURCES := $(shell find $(HOUSTON_DIR)/Sources/Houston -name '*.swift' 2>/dev/null | sort)
ifeq ($(HOUSTON_SOURCES),)
$(error No Houston sources in $(HOUSTON_DIR)/Sources/Houston; run git submodule update --init --recursive)
endif
ApolloReborn_FILES += $(HOUSTON_SOURCES)
# Last, so its hooks are outermost: they tell the app's own reads of a text (the
# English original) from iOS's (what is on screen) by their direct caller.
ApolloReborn_FILES += $(SRC_DIR)/localization/ApolloAppLanguageReading.m

# Anime Lookup: MyAnimeList asks that an API Client ID isn't published, so the
# project's is not in the repo. A build with APOLLO_MAL_CLIENT_ID in its
# environment (the workflows pass the MAL_CLIENT_ID secret, a maintainer exports
# it) compiles it in, and MyAnimeList sign-in is one tap. A build without it
# asks for a pasted Client ID in Settings instead. The notice below says which
# one a build is, without printing the id. Theos keys object files on the
# flags, so setting or clearing the variable rebuilds on its own.
ifneq ($(strip $(APOLLO_MAL_CLIENT_ID)),)
ApolloReborn_CFLAGS += -DAPOLLO_MAL_CLIENT_ID=$(strip $(APOLLO_MAL_CLIENT_ID))
$(info [ApolloReborn] Anime Lookup: MyAnimeList client ID set, sign-in is one tap)
else
$(info [ApolloReborn] Anime Lookup: no APOLLO_MAL_CLIENT_ID, MyAnimeList sign-in asks for a pasted Client ID)
endif

# Simulator/dev builds (APOLLO_SIM_BUILD=1; see scripts/run-in-sim.sh) trim the
# device-only pieces so the tweak links and loads against the iOS simulator SDK:
#   - FFmpegKit's static libs are device-arm64 only and won't link for the
#     simulator slice, so we skip them. ApolloMedia.xm stubs the v.redd.it CMAF
#     audio fix under this macro (the only FFmpeg consumer).
#   - The FLEX + openin-extension subprojects are device-oriented and not needed
#     to exercise the tweak in the simulator.
# run-in-sim.sh additionally builds with LOGOS_DEFAULT_GENERATOR=internal so the
# dylib uses ObjC-runtime swizzling and has no CydiaSubstrate dependency.
ifeq ($(APOLLO_SIM_BUILD),1)
# The internal Logos generator does not auto-include <substrate.h> the way the
# MobileSubstrate generator does, so force-include it for the MSHookIvar template
# (a pure ObjC-runtime helper with no CydiaSubstrate link dependency).
ApolloReborn_CFLAGS += -DAPOLLO_SIM_BUILD=1 -include substrate.h
# Swift sources gate sim-only test plumbing (e.g. the host Apple-translation
# bridge in ApolloAppleTranslation.swift) on the same flag.
ApolloReborn_SWIFTFLAGS += -DAPOLLO_SIM_BUILD
# Xcode 27 sim builds raise DEPLOY_MIN to 15.0 (older targets fail libc++'s
# "no longer supported" check), which turns UIApplication.windows deprecation
# warnings into -Werror failures. Silence them rather than rewriting working
# device-targeted call sites just for the sim build.
ApolloReborn_CFLAGS += -Wno-deprecated-declarations
# Sim-only dev helper: env-gated (APOLLO_OPEN_ROUTE) route opener for hands-off
# screenshots. Only ever compiled into the simulator build, never the device/
# release build (this branch is under the APOLLO_SIM_BUILD ifeq).
ApolloReborn_FILES += $(SRC_DIR)/ApolloSimOpenRoute.m
# Sim-only: runs +[ASDisplayNode initialize] from +load, ahead of every Logos
# %init, so the internal generator can find the Texture lifecycle callbacks a
# node class inherits (didEnterVisibleState etc.) and those %hooks install.
# Device builds hook through Substrate, which runs +initialize on its own. See
# src/ApolloSimTextureInit.m.
ApolloReborn_FILES += $(SRC_DIR)/ApolloSimTextureInit.m
# Opt-in /api/comment write diagnostics + legacy-response-shape simulator
# (APOLLO_COMMENT_DEBUG=1 scripts/run-in-sim.sh). Used to reproduce Reddit's
# 2026-08 legacy write-response regression against the OAuth path on demand —
# see src/ApolloCommentDebug.xm.
ifeq ($(APOLLO_COMMENT_DEBUG),1)
ApolloReborn_FILES += $(SRC_DIR)/ApolloCommentDebug.xm
endif
else
ApolloReborn_OBJ_FILES = $(shell find $(FFMPEG_KIT_DIR) -name '*.a')

SUBPROJECTS += $(FLEXING_DIR)/libflex
# Standalone dylib for Apollo's "Open in Apollo" Action extension. Built as a
# LIBRARY (no Substrate/injection plist) into openin-extension/.theos/obj; staged
# into the appex at package time by scripts/fix-openin-extension.sh, NOT injected
# into the main app (see scripts/inject-deb-local.sh).
SUBPROJECTS += openin-extension
endif

CONTROL_FILE = $(THEOS_PROJECT_DIR)/control

# Generate Version.h and the checked-in catalogs/asset manifests.
before-all:: generate_version_h generate_theme_gallery_catalog generate_whats_new_catalog generate_bark_icon_names generate_settings_icon_resources

# Reuse picker artwork in builds that don't bundle the extended app catalog.
.PHONY: generate_settings_icon_resources
generate_settings_icon_resources:
	@mkdir -p "$(SETTINGS_ICON_RESOURCES)"
	@cp "$(THEOS_PROJECT_DIR)/liquid-glass/icons/helios/default.png" "$(SETTINGS_ICON_RESOURCES)/lg-preview-helios-default.png"
	@cp "$(THEOS_PROJECT_DIR)/liquid-glass/icons/helios/dark.png" "$(SETTINGS_ICON_RESOURCES)/lg-preview-helios-dark.png"

generate_version_h:
	@echo "Generating Version.h from control file"
	@version=$$(grep '^Version:' $(CONTROL_FILE) | cut -d' ' -f2); \
	commit=$$(git -C $(THEOS_PROJECT_DIR) rev-parse --short HEAD 2>/dev/null || echo unknown); \
	mkdir -p $(THEOS_PROJECT_DIR)/$(SRC_DIR); \
	{ echo "#define TWEAK_VERSION \"v$${version}\""; \
	  echo "#define APOLLO_GIT_COMMIT \"$${commit}\""; } > $(THEOS_PROJECT_DIR)/$(SRC_DIR)/Version.h

THEME_GALLERY_SOURCES := $(wildcard $(THEOS_PROJECT_DIR)/$(THEME_GALLERY_DIR)/themes/*.json)

generate_theme_gallery_catalog: $(THEME_GALLERY_GEN_H) $(THEME_GALLERY_GEN_M)

$(THEME_GALLERY_GEN_H) $(THEME_GALLERY_GEN_M): $(THEOS_PROJECT_DIR)/$(THEME_GALLERY_DIR)/scripts/generate_catalog.py $(THEME_GALLERY_SOURCES)
	@python3 $(THEOS_PROJECT_DIR)/$(THEME_GALLERY_DIR)/scripts/generate_catalog.py \
		$(THEOS_PROJECT_DIR)/$(THEME_GALLERY_DIR)/themes \
		$(THEME_GALLERY_GEN_H) \
		$(THEME_GALLERY_GEN_M)

WHATS_NEW_SOURCES := $(wildcard $(THEOS_PROJECT_DIR)/$(WHATS_NEW_DIR)/releases/*.json)

generate_whats_new_catalog: $(WHATS_NEW_GEN_H) $(WHATS_NEW_GEN_M)

$(WHATS_NEW_GEN_H) $(WHATS_NEW_GEN_M): $(THEOS_PROJECT_DIR)/$(WHATS_NEW_DIR)/scripts/generate_catalog.py $(WHATS_NEW_SOURCES)
	@python3 $(THEOS_PROJECT_DIR)/$(WHATS_NEW_DIR)/scripts/generate_catalog.py \
		$(THEOS_PROJECT_DIR)/$(WHATS_NEW_DIR)/releases \
		$(WHATS_NEW_GEN_H) \
		$(WHATS_NEW_GEN_M)

BARK_ICON_PNGS := $(wildcard $(THEOS_PROJECT_DIR)/assets/bark-icons/*.png)

generate_bark_icon_names: $(BARK_ICON_NAMES_H)

$(BARK_ICON_NAMES_H): $(THEOS_PROJECT_DIR)/scripts/generate-bark-icon-names.py $(BARK_ICON_PNGS)
	@python3 $(THEOS_PROJECT_DIR)/scripts/generate-bark-icon-names.py \
		$(THEOS_PROJECT_DIR)/assets/bark-icons \
		$(BARK_ICON_NAMES_H)

# Liquid Glass icon metadata header is generated explicitly by running 'make lg-previews'
LG_DIR = $(THEOS_PROJECT_DIR)/liquid-glass
LG_PREVIEW_HEADER = $(LG_DIR)/generated/LiquidGlassIconPreviews.gen.h

.PHONY: lg-previews
lg-previews:
	@echo "Regenerating $(notdir $(LG_PREVIEW_HEADER)) from liquid-glass/icons.json"
	@python3 $(LG_DIR)/scripts/generate_previews_header.py $(LG_PREVIEW_HEADER)

# Staged jailbreak resource bundle (holds libflex, PNGs, and the ARVariant
# marker). Space in "Application Support" — always reference it quoted in recipes.
STAGED_APOLLO_BUNDLE = $(THEOS_STAGING_DIR)/Library/Application Support/ApolloReborn/ApolloReborn.bundle

# before-package runs after the bundle is staged but before the .deb is built.
# Three things happen here:
#   - libflex.dylib is moved into the bundle for rootless (its DynamicLibraries
#     home doesn't exist rootless);
#   - libflex.plist is dropped for every scheme (unused);
#   - the usage-heartbeat build variant marker is stamped for jailbreak installs.
#     ApolloBuildVariant() reads ARVariant.txt for .deb installs (there's no
#     repackaged Info.plist to carry ARBuildVariant the way injected IPAs do).
#     Injected IPAs stamp Info.plist at packaging time and check it first, so
#     this file being copied into an IPA's bundle is harmless — the plist key wins.
before-package::
ifeq ($(THEOS_PACKAGE_SCHEME),rootless)
	@mv $(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/libflex.dylib "$(STAGED_APOLLO_BUNDLE)/libflex.dylib"
	@printf 'deb-rootless\n' > "$(STAGED_APOLLO_BUNDLE)/ARVariant.txt"
else
	@printf 'deb-rootful\n' > "$(STAGED_APOLLO_BUNDLE)/ARVariant.txt"
endif
	@rm $(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/libflex.plist

include $(THEOS_MAKE_PATH)/aggregate.mk
include $(THEOS_MAKE_PATH)/tweak.mk
