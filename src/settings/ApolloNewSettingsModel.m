#import "ApolloNewSettingsModel.h"

NSString *const ApolloNewSettingsRootScreen = @"Settings";

@implementation ApolloNewSetting

+ (instancetype)settingAtPath:(NSArray<NSString *> *)path {
    return [self settingAtPath:path available:nil];
}

+ (instancetype)settingAtPath:(NSArray<NSString *> *)path available:(BOOL (^)(void))available {
    ApolloNewSetting *setting = [[self alloc] init];
    setting->_path = [path copy];
    setting->_identifier = [path componentsJoinedByString:@" > "];
    setting->_available = [available copy];
    return setting;
}

@end

// Drops an inline image, such as iPad Layout's BETA badge, and the spaces around it.
static NSString *ApolloNewSettingsComparableTitle(NSString *title) {
    NSString *text = [title stringByReplacingOccurrencesOfString:@"￼" withString:@""];
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static BOOL ApolloNewSettingsTitlesMatch(NSString *a, NSString *b) {
    NSString *left = ApolloNewSettingsComparableTitle(a);
    NSString *right = ApolloNewSettingsComparableTitle(b);
    return left.length > 0 && [left caseInsensitiveCompare:right] == NSOrderedSame;
}

static BOOL ApolloNewSettingsIsPending(ApolloNewSetting *setting, NSSet<NSString *> *seen) {
    if (setting.path.count == 0 || [seen containsObject:setting.identifier]) return NO;
    return !setting.available || setting.available();
}

// The index in setting's path of the row titled row on screen, or NSNotFound.
static NSUInteger ApolloNewSettingsHopIndex(ApolloNewSetting *setting, NSString *screen, NSString *row) {
    NSArray<NSString *> *path = setting.path;
    for (NSUInteger i = 0; i < path.count; i++) {
        NSString *hopScreen = i == 0 ? ApolloNewSettingsRootScreen : path[i - 1];
        if (ApolloNewSettingsTitlesMatch(hopScreen, screen) && ApolloNewSettingsTitlesMatch(path[i], row)) return i;
    }
    return NSNotFound;
}

ApolloNewSettingsRowMark ApolloNewSettingsMarkForRow(NSArray<ApolloNewSetting *> *settings,
                                                     NSSet<NSString *> *seen,
                                                     NSString *screen, NSString *row) {
    if (screen.length == 0 || row.length == 0) return ApolloNewSettingsRowMarkNone;
    ApolloNewSettingsRowMark mark = ApolloNewSettingsRowMarkNone;
    for (ApolloNewSetting *setting in settings) {
        if (!ApolloNewSettingsIsPending(setting, seen)) continue;
        NSUInteger hop = ApolloNewSettingsHopIndex(setting, screen, row);
        if (hop == NSNotFound) continue;
        if (hop == setting.path.count - 1) return ApolloNewSettingsRowMarkSetting;
        mark = ApolloNewSettingsRowMarkTrail;
    }
    return mark;
}

NSArray<NSString *> *ApolloNewSettingsIdentifiersAtRow(NSArray<ApolloNewSetting *> *settings,
                                                       NSSet<NSString *> *seen,
                                                       NSString *screen, NSString *row) {
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    if (screen.length == 0 || row.length == 0) return identifiers;
    for (ApolloNewSetting *setting in settings) {
        if (!ApolloNewSettingsIsPending(setting, seen)) continue;
        if (ApolloNewSettingsHopIndex(setting, screen, row) == setting.path.count - 1) {
            [identifiers addObject:setting.identifier];
        }
    }
    return identifiers;
}

NSArray<NSString *> *ApolloNewSettingsIdentifiersOnScreen(NSArray<ApolloNewSetting *> *settings,
                                                          NSSet<NSString *> *seen, NSString *screen) {
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    if (screen.length == 0) return identifiers;
    for (ApolloNewSetting *setting in settings) {
        if (!ApolloNewSettingsIsPending(setting, seen)) continue;
        NSArray<NSString *> *path = setting.path;
        NSString *ownScreen = path.count == 1 ? ApolloNewSettingsRootScreen : path[path.count - 2];
        if (ApolloNewSettingsTitlesMatch(ownScreen, screen)) [identifiers addObject:setting.identifier];
    }
    return identifiers;
}

BOOL ApolloNewSettingsHasUnseen(NSArray<ApolloNewSetting *> *settings, NSSet<NSString *> *seen) {
    for (ApolloNewSetting *setting in settings) {
        if (ApolloNewSettingsIsPending(setting, seen)) return YES;
    }
    return NO;
}

NSArray<NSString *> *ApolloNewSettingsSeenAtLaunch(NSArray<ApolloNewSetting *> *settings,
                                                   NSArray *stored, BOOL newInstall) {
    NSMutableArray<NSString *> *seen = [NSMutableArray array];
    for (ApolloNewSetting *setting in settings) {
        BOOL wasSeen = stored ? [stored containsObject:setting.identifier] : newInstall;
        if (wasSeen && ![seen containsObject:setting.identifier]) [seen addObject:setting.identifier];
    }
    return seen;
}
