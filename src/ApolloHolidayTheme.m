#import "ApolloHolidayTheme.h"

#import "ApolloCommon.h"
#import "ApolloHolidayButtons.h"
#import "ApolloHolidayEffects.h"
#import "ApolloHolidayLights.h"
#import "ApolloHolidaySnow.h"
#import "ApolloHolidayTabIcons.h"
#import "ApolloRebornThemes.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"
#import "settings/ApolloHolidayThemeViewController.h"

NSString *const ApolloHolidayThemeID = @"holiday";

// An option's settings key: what the remembered set stores it under.
static NSString *ApolloHolidayOptionKey(ApolloHolidayOption option) {
    switch (option) {
        case ApolloHolidayOptionSnowfall:         return UDKeyHolidaySnowfallEnabled;
        case ApolloHolidayOptionSnowCap:          return UDKeyHolidaySnowCapEnabled;
        case ApolloHolidayOptionTabIcons:         return UDKeyHolidayTabIconsEnabled;
        case ApolloHolidayOptionListIcons:        return UDKeyHolidayFeedIconsEnabled;
        case ApolloHolidayOptionButtons:          return UDKeyHolidayButtonsEnabled;
        case ApolloHolidayOptionCrystalLoader:    return UDKeyHolidayCrystalLoaderEnabled;
        case ApolloHolidayOptionCandyCaneThreads: return UDKeyHolidayCandyCaneThreadsEnabled;
        case ApolloHolidayOptionPeppermintJump:   return UDKeyHolidayPeppermintJumpEnabled;
        case ApolloHolidayOptionHollyFlairs:      return UDKeyHolidayHollyFlairsEnabled;
        case ApolloHolidayOptionLights:           return UDKeyHolidayLightsEnabled;
        case ApolloHolidayOptionCount:            break;
    }
    return nil;
}

BOOL ApolloHolidayThemeOptionIsOn(ApolloHolidayOption option) {
    switch (option) {
        case ApolloHolidayOptionSnowfall:         return sHolidaySnowfallEnabled;
        case ApolloHolidayOptionSnowCap:          return sHolidaySnowCapEnabled;
        case ApolloHolidayOptionTabIcons:         return sHolidayTabIconsEnabled;
        case ApolloHolidayOptionListIcons:        return sHolidayFeedIconsEnabled;
        case ApolloHolidayOptionButtons:          return sHolidayButtonsEnabled;
        case ApolloHolidayOptionCrystalLoader:    return sHolidayCrystalLoaderEnabled;
        case ApolloHolidayOptionCandyCaneThreads: return sHolidayCandyCaneThreadsEnabled;
        case ApolloHolidayOptionPeppermintJump:   return sHolidayPeppermintJumpEnabled;
        case ApolloHolidayOptionHollyFlairs:      return sHolidayHollyFlairsEnabled;
        case ApolloHolidayOptionLights:           return sHolidayLightsEnabled;
        case ApolloHolidayOptionCount:            break;
    }
    return NO;
}

// Switches one option without telling anyone: the callers below post one
// change (and one claim) for everything they switched.
static void ApolloHolidayThemeApplyOption(ApolloHolidayOption option, BOOL on) {
    if (ApolloHolidayThemeOptionIsOn(option) == on) return;
    switch (option) {
        case ApolloHolidayOptionSnowfall:
            ApolloHolidaySnowSetSnowfallEnabled(on);
            break;
        case ApolloHolidayOptionSnowCap:
            ApolloHolidaySnowSetCapEnabled(on);
            break;
        case ApolloHolidayOptionTabIcons:
            ApolloHolidayTabIconsSetEnabled(on);
            break;
        case ApolloHolidayOptionListIcons:
            sHolidayFeedIconsEnabled = on;
            [NSUserDefaults.standardUserDefaults setBool:on forKey:UDKeyHolidayFeedIconsEnabled];
            // The Subreddits list and the Duo's feed rail redraw their
            // shortcuts on this, as they do for a picked Icon Style.
            [NSNotificationCenter.defaultCenter postNotificationName:ApolloFeedShortcutsChangedNotification
                                                              object:nil];
            break;
        case ApolloHolidayOptionButtons:
            ApolloHolidayButtonsSetEnabled(on);
            break;
        case ApolloHolidayOptionCrystalLoader:
            ApolloHolidaySetCrystalLoaderEnabled(on);
            break;
        case ApolloHolidayOptionCandyCaneThreads:
            ApolloHolidaySetCandyCaneThreadsEnabled(on);
            break;
        case ApolloHolidayOptionPeppermintJump:
            ApolloHolidaySetPeppermintJumpEnabled(on);
            break;
        case ApolloHolidayOptionHollyFlairs:
            ApolloHolidaySetHollyFlairsEnabled(on);
            break;
        case ApolloHolidayOptionLights:
            ApolloHolidaySetLightsEnabled(on);
            break;
        case ApolloHolidayOptionCount:
            break;
    }
}

// The places only one theme's art fits: tell the others this one took it.
static void ApolloHolidayThemeClaimFor(ApolloHolidayOption option) {
    if (option == ApolloHolidayOptionTabIcons) {
        ApolloRebornThemesClaimSlot(ApolloRebornThemeSlotTabIcons, ApolloHolidayThemeID);
    } else if (option == ApolloHolidayOptionListIcons) {
        ApolloRebornThemesClaimSlot(ApolloRebornThemeSlotListIcons, ApolloHolidayThemeID);
    }
}

void ApolloHolidayThemeSetOption(ApolloHolidayOption option, BOOL on) {
    if (ApolloHolidayThemeOptionIsOn(option) == on) return;
    ApolloHolidayThemeApplyOption(option, on);
    if (on) ApolloHolidayThemeClaimFor(option);
    ApolloLog(@"[HolidayTheme] %@ %@", ApolloHolidayOptionKey(option), on ? @"on" : @"off");
    ApolloRebornThemesNoteChanged();
}

BOOL ApolloHolidayThemeIsOn(void) {
    for (NSInteger option = 0; option < ApolloHolidayOptionCount; option++) {
        if (ApolloHolidayThemeOptionIsOn((ApolloHolidayOption)option)) return YES;
    }
    return NO;
}

void ApolloHolidayThemeSetOn(BOOL on) {
    if (ApolloHolidayThemeIsOn() == on) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (!on) {
        NSMutableArray<NSString *> *remembered = [NSMutableArray array];
        for (NSInteger option = 0; option < ApolloHolidayOptionCount; option++) {
            if (!ApolloHolidayThemeOptionIsOn((ApolloHolidayOption)option)) continue;
            [remembered addObject:ApolloHolidayOptionKey((ApolloHolidayOption)option)];
            ApolloHolidayThemeApplyOption((ApolloHolidayOption)option, NO);
        }
        [defaults setObject:remembered forKey:UDKeyHolidayThemeRememberedOptions];
        ApolloLog(@"[HolidayTheme] Off (remembering %lu option(s))", (unsigned long)remembered.count);
    } else {
        // Nothing remembered (never switched off as a whole, or a damaged
        // value): everything, so the switch always shows something.
        NSMutableSet<NSString *> *wanted = [NSMutableSet set];
        for (id key in [defaults arrayForKey:UDKeyHolidayThemeRememberedOptions] ?: @[]) {
            if ([key isKindOfClass:NSString.class]) [wanted addObject:key];
        }
        NSUInteger switched = 0;
        for (NSInteger pass = 0; pass < 2 && switched == 0; pass++) {
            for (NSInteger option = 0; option < ApolloHolidayOptionCount; option++) {
                if (pass == 0 && ![wanted containsObject:ApolloHolidayOptionKey((ApolloHolidayOption)option)]) continue;
                ApolloHolidayThemeApplyOption((ApolloHolidayOption)option, YES);
                ApolloHolidayThemeClaimFor((ApolloHolidayOption)option);
                switched++;
            }
        }
        ApolloLog(@"[HolidayTheme] On (%lu option(s))", (unsigned long)switched);
    }
    ApolloRebornThemesNoteChanged();
}

CGFloat ApolloHolidayThemeSnowfallAmount(void) {
    return sHolidaySnowfallEnabled ? sHolidaySnowfallAmount : 0.0;
}

// The saved amount: what Snowfall comes back at after the slider's 0.
static CGFloat ApolloHolidayThemeSavedSnowfallAmount(void) {
    CGFloat saved = [NSUserDefaults.standardUserDefaults doubleForKey:UDKeyHolidaySnowfallAmount];
    return (saved > 0.0 && saved <= 1.0) ? saved : 0.5;
}

void ApolloHolidayThemeSetSnowfallAmount(CGFloat amount, BOOL settled) {
    amount = MIN(1.0, MAX(0.0, amount));
    if (amount > 0.0) {
        // Dragging up from the bottom starts the snow right away, so the
        // slider is its own preview.
        ApolloHolidaySnowSetSnowfallAmount(amount, settled);
        if (!sHolidaySnowfallEnabled) ApolloHolidayThemeSetOption(ApolloHolidayOptionSnowfall, YES);
        return;
    }
    if (!settled) {
        // Passing through 0 on the way: no new flakes, nothing saved yet.
        ApolloHolidaySnowSetSnowfallAmount(0.0, NO);
        return;
    }
    // Left at 0: that is Snowfall off. The amount goes back to the saved one
    // so the Snowfall switch brings back what was there before.
    ApolloHolidaySnowSetSnowfallAmount(ApolloHolidayThemeSavedSnowfallAmount(), NO);
    ApolloHolidayThemeSetOption(ApolloHolidayOptionSnowfall, NO);
}

// Another theme, or an ordinary setting, took a place this theme's art was in.
static void ApolloHolidayThemeSlotClaimed(NSNotification *note) {
    if ([note.userInfo[ApolloRebornThemeOwnerKey] isEqual:ApolloHolidayThemeID]) return;
    NSString *slot = note.userInfo[ApolloRebornThemeSlotKey];
    ApolloHolidayOption option;
    if ([slot isEqual:ApolloRebornThemeSlotTabIcons]) {
        option = ApolloHolidayOptionTabIcons;
    } else if ([slot isEqual:ApolloRebornThemeSlotListIcons]) {
        option = ApolloHolidayOptionListIcons;
    } else {
        return;
    }
    if (!ApolloHolidayThemeOptionIsOn(option)) return;
    ApolloHolidayThemeApplyOption(option, NO);
    ApolloLog(@"[HolidayTheme] %@ off: %@ took its place", ApolloHolidayOptionKey(option),
              note.userInfo[ApolloRebornThemeOwnerKey] ?: @"a setting");
    ApolloRebornThemesNoteChanged();
}

__attribute__((constructor)) static void ApolloHolidayThemeRegister(void) {
    ApolloRebornTheme *theme = [ApolloRebornTheme new];
    theme.themeID = ApolloHolidayThemeID;
    theme.title = @"Holiday";
    theme.symbolName = @"snowflake";
    theme.isOn = ^BOOL { return ApolloHolidayThemeIsOn(); };
    theme.fillsSlot = ^BOOL(NSString *slot) {
        if ([slot isEqualToString:ApolloRebornThemeSlotTabIcons]) return ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionTabIcons);
        if ([slot isEqualToString:ApolloRebornThemeSlotListIcons]) return ApolloHolidayThemeOptionIsOn(ApolloHolidayOptionListIcons);
        return NO;
    };
    theme.makePage = ^UIViewController * {
        return [[ApolloHolidayThemeViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    };
    ApolloRebornThemesRegister(theme);
    [NSNotificationCenter.defaultCenter addObserverForName:ApolloRebornThemeSlotClaimedNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(NSNotification *note) {
        ApolloHolidayThemeSlotClaimed(note);
    }];
}
