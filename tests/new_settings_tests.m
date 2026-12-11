#import <Foundation/Foundation.h>
#import "settings/ApolloNewSettingsModel.h"

static int sFailures = 0;

#define CHECK(cond, ...) do { \
    if (!(cond)) { sFailures++; fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, [NSString stringWithFormat:__VA_ARGS__].UTF8String); } \
} while (0)

static NSArray<ApolloNewSetting *> *Sample(void) {
    return @[
        [ApolloNewSetting settingAtPath:@[ @"Apollo Reborn", @"Interface", @"Tab Bar Position" ]],
        [ApolloNewSetting settingAtPath:@[ @"Apollo Reborn", @"Media", @"Inline Media" ]],
        [ApolloNewSetting settingAtPath:@[ @"General", @"Mark Read / Hiding Posts", @"Show Hidden Posts" ]],
        [ApolloNewSetting settingAtPath:@[ @"Apollo Reborn", @"iPhone Duo", @"Sidebar" ] available:^BOOL { return NO; }],
    ];
}

static void TestTrail(void) {
    NSArray *settings = Sample();
    NSSet *none = [NSSet set];
    CHECK(ApolloNewSettingsMarkForRow(settings, none, ApolloNewSettingsRootScreen, @"Apollo Reborn") == ApolloNewSettingsRowMarkTrail, @"root row leads on");
    CHECK(ApolloNewSettingsMarkForRow(settings, none, ApolloNewSettingsRootScreen, @"General") == ApolloNewSettingsRowMarkTrail, @"native root row leads on");
    CHECK(ApolloNewSettingsMarkForRow(settings, none, ApolloNewSettingsRootScreen, @"Appearance") == ApolloNewSettingsRowMarkNone, @"unrelated root row");
    CHECK(ApolloNewSettingsMarkForRow(settings, none, @"Apollo Reborn", @"Interface") == ApolloNewSettingsRowMarkTrail, @"hub row");
    CHECK(ApolloNewSettingsMarkForRow(settings, none, @"Interface", @"Tab Bar Position") == ApolloNewSettingsRowMarkSetting, @"the setting");
    CHECK(ApolloNewSettingsMarkForRow(settings, none, @"interface", @"  tab bar position ") == ApolloNewSettingsRowMarkSetting, @"case and spaces ignored");
    CHECK(ApolloNewSettingsMarkForRow(settings, none, @"Media", @"Tab Bar Position") == ApolloNewSettingsRowMarkNone, @"same row title on another screen");
    CHECK(ApolloNewSettingsMarkForRow(settings, none, @"Apollo Reborn", @"Tab Bar Position") == ApolloNewSettingsRowMarkNone, @"row on the wrong level");
    CHECK(ApolloNewSettingsMarkForRow(settings, none, @"", @"Apollo Reborn") == ApolloNewSettingsRowMarkNone, @"untitled screen");
    CHECK(ApolloNewSettingsMarkForRow(settings, none, @"Interface", @"Tab Bar Position  ￼") == ApolloNewSettingsRowMarkSetting, @"inline badge ignored");
    CHECK(ApolloNewSettingsMarkForRow(settings, none, @"Interface", @"￼") == ApolloNewSettingsRowMarkNone, @"a badge alone is no title");
}

static void TestAvailability(void) {
    NSArray *settings = Sample();
    NSSet *none = [NSSet set];
    CHECK(ApolloNewSettingsMarkForRow(settings, none, @"Apollo Reborn", @"iPhone Duo") == ApolloNewSettingsRowMarkNone, @"unavailable setting leaves no trail");
    CHECK(ApolloNewSettingsMarkForRow(settings, none, @"iPhone Duo", @"Sidebar") == ApolloNewSettingsRowMarkNone, @"unavailable setting has no dot");
    NSSet *allAvailable = [NSSet setWithArray:@[ @"Apollo Reborn > Interface > Tab Bar Position", @"Apollo Reborn > Media > Inline Media",
                                                 @"General > Mark Read / Hiding Posts > Show Hidden Posts" ]];
    CHECK(!ApolloNewSettingsHasUnseen(settings, allAvailable), @"only an unavailable one left");
}

static void TestSeen(void) {
    NSArray *settings = Sample();
    NSSet *none = [NSSet set];
    NSArray *ids = ApolloNewSettingsIdentifiersAtRow(settings, none, @"Interface", @"Tab Bar Position");
    CHECK([ids isEqualToArray:@[ @"Apollo Reborn > Interface > Tab Bar Position" ]], @"tapped setting: %@", ids);
    CHECK(ApolloNewSettingsIdentifiersAtRow(settings, none, @"Apollo Reborn", @"Interface").count == 0, @"a trail row isn't the setting");

    NSSet *seen = [NSSet setWithArray:ids];
    CHECK(ApolloNewSettingsMarkForRow(settings, seen, @"Apollo Reborn", @"Interface") == ApolloNewSettingsRowMarkNone, @"trail clears once seen");
    CHECK(ApolloNewSettingsMarkForRow(settings, seen, ApolloNewSettingsRootScreen, @"Apollo Reborn") == ApolloNewSettingsRowMarkTrail, @"root keeps a dot for Media");
    CHECK(ApolloNewSettingsMarkForRow(settings, seen, @"Interface", @"Tab Bar Position") == ApolloNewSettingsRowMarkNone, @"setting clears");
    CHECK(ApolloNewSettingsHasUnseen(settings, seen), @"two left");
}

static void TestLaunch(void) {
    NSArray *settings = Sample();
    NSArray *fresh = ApolloNewSettingsSeenAtLaunch(settings, nil, YES);
    CHECK(fresh.count == settings.count, @"a new install has seen them all: %@", fresh);
    CHECK(!ApolloNewSettingsHasUnseen(settings, [NSSet setWithArray:fresh]), @"no dots on a new install");

    NSArray *updated = ApolloNewSettingsSeenAtLaunch(settings, nil, NO);
    CHECK(updated.count == 0, @"an update has seen none: %@", updated);

    NSArray *stored = @[ @"Apollo Reborn > Media > Inline Media", @"Removed > Setting" ];
    NSArray *kept = ApolloNewSettingsSeenAtLaunch(settings, stored, YES);
    CHECK([kept isEqualToArray:@[ @"Apollo Reborn > Media > Inline Media" ]], @"stored list wins and drops unlisted ids: %@", kept);
}

int main(void) {
    @autoreleasepool {
        TestTrail();
        TestAvailability();
        TestSeen();
        TestLaunch();
    }
    if (sFailures) {
        fprintf(stderr, "%d failure(s)\n", sFailures);
        return 1;
    }
    printf("new settings tests passed\n");
    return 0;
}
