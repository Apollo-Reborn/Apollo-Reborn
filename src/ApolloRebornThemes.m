#import "ApolloRebornThemes.h"

#import "ApolloCommon.h"

NSString *const ApolloRebornThemesChangedNotification = @"ApolloRebornThemesChangedNotification";
NSString *const ApolloRebornThemeSlotTabIcons = @"tabIcons";
NSString *const ApolloRebornThemeSlotListIcons = @"listIcons";
NSString *const ApolloRebornThemeSlotClaimedNotification = @"ApolloRebornThemeSlotClaimedNotification";
NSString *const ApolloRebornThemeSlotKey = @"slot";
NSString *const ApolloRebornThemeOwnerKey = @"owner";

@implementation ApolloRebornTheme
@end

static NSMutableArray<ApolloRebornTheme *> *ApolloRebornThemesList(void) {
    static NSMutableArray<ApolloRebornTheme *> *themes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ themes = [NSMutableArray array]; });
    return themes;
}

void ApolloRebornThemesRegister(ApolloRebornTheme *theme) {
    if (!theme.themeID.length || !theme.title.length || !theme.makePage) return;
    for (ApolloRebornTheme *listed in ApolloRebornThemesList()) {
        if ([listed.themeID isEqualToString:theme.themeID]) return;
    }
    [ApolloRebornThemesList() addObject:theme];
    ApolloLog(@"[RebornThemes] Registered %@", theme.themeID);
}

NSArray<ApolloRebornTheme *> *ApolloRebornThemesAll(void) {
    return [ApolloRebornThemesList() copy];
}

NSString *ApolloRebornThemeRouteID(ApolloRebornTheme *theme) {
    return [theme.themeID stringByAppendingString:@"-theme"];
}

void ApolloRebornThemesNoteChanged(void) {
    [NSNotificationCenter.defaultCenter postNotificationName:ApolloRebornThemesChangedNotification object:nil];
}

ApolloRebornTheme *ApolloRebornThemesSlotOwner(NSString *slot) {
    if (!slot.length) return nil;
    for (ApolloRebornTheme *theme in ApolloRebornThemesList()) {
        if (theme.fillsSlot && theme.fillsSlot(slot)) return theme;
    }
    return nil;
}

void ApolloRebornThemesClaimSlot(NSString *slot, NSString *ownerThemeID) {
    if (!slot.length) return;
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:slot forKey:ApolloRebornThemeSlotKey];
    if (ownerThemeID.length) info[ApolloRebornThemeOwnerKey] = ownerThemeID;
    ApolloLog(@"[RebornThemes] %@ taken by %@", slot, ownerThemeID ?: @"a setting");
    [NSNotificationCenter.defaultCenter postNotificationName:ApolloRebornThemeSlotClaimedNotification
                                                      object:nil
                                                    userInfo:info];
}
