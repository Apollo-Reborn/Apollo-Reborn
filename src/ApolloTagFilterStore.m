#import "ApolloTagFilterStore.h"

#import "ApolloFilterText.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"

NSString *const ApolloTagFiltersChangedNotification = @"ApolloTagFiltersChangedNotification";
NSString *const ApolloTagFilterOverrideNSFWKey = @"nsfw";
NSString *const ApolloTagFilterOverrideSpoilerKey = @"spoiler";

// In a subreddit's override dictionary next to its values: the subreddit as the
// user typed it, kept only when that has capitals the key does not. The feed
// reads the value keys by name and never sees this one.
static NSString *const kNameField = @"name";

@implementation ApolloTagFilterStore

+ (void)broadcast {
    [[NSNotificationCenter defaultCenter] postNotificationName:ApolloTagFiltersChangedNotification object:nil];
}

#pragma mark - Global switches

+ (void)setEnabled:(BOOL)enabled {
    sTagFilterEnabled = enabled;
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:UDKeyTagFilterEnabled];
    [self broadcast];
}

+ (void)setFiltersNSFW:(BOOL)on {
    sTagFilterNSFW = on;
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:UDKeyTagFilterNSFW];
    [self broadcast];
}

+ (void)setFiltersSpoilers:(BOOL)on {
    sTagFilterSpoiler = on;
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:UDKeyTagFilterSpoiler];
    [self broadcast];
}

#pragma mark - Per-subreddit overrides

+ (NSString *)normalizeSubreddit:(NSString *)raw {
    return ApolloFilterTypedSubreddit(raw).lowercaseString;
}

// `typed` as the name field of the subreddit stored under `key`: empty unless it
// is a spelling of that subreddit that says more than the key does.
+ (NSDictionary *)nameFieldForKey:(NSString *)key typed:(id)typed {
    NSString *name = ApolloFilterTypedSubreddit(typed);
    BOOL saysMore = ![name isEqualToString:key] && [name.lowercaseString isEqualToString:key];
    return saysMore ? @{ kNameField: name } : @{};
}

// Swaps the snapshot the feed reads (always an immutable copy), persists it, and broadcasts.
+ (void)persistOverrides:(NSDictionary<NSString *, NSDictionary *> *)overrides {
    sTagFilterSubredditOverrides = [overrides copy] ?: @{};
    [[NSUserDefaults standardUserDefaults] setObject:sTagFilterSubredditOverrides forKey:UDKeyTagFilterSubredditOverrides];
    [self broadcast];
}

+ (NSArray<NSString *> *)overrideSubreddits {
    // A key is its display name lowercased, so sorting the keys is sorting the names.
    return ApolloFilterListSorted((sTagFilterSubredditOverrides ?: @{}).allKeys);
}

+ (NSString *)displayNameForSubreddit:(NSString *)subreddit {
    NSString *key = [self normalizeSubreddit:subreddit];
    return [self nameFieldForKey:key typed:[self overrideForSubreddit:key][kNameField]][kNameField] ?: key;
}

+ (BOOL)hasOverrideValuesForSubreddit:(NSString *)subreddit {
    NSDictionary *override = [self overrideForSubreddit:subreddit];
    return override.count > (override[kNameField] ? 1u : 0u);
}

+ (NSDictionary *)overrideForSubreddit:(NSString *)subreddit {
    NSString *key = [self normalizeSubreddit:subreddit];
    NSDictionary *override = key.length > 0 ? (sTagFilterSubredditOverrides ?: @{})[key] : nil;
    return [override isKindOfClass:[NSDictionary class]] ? override : @{};
}

+ (BOOL)effectiveValueForKey:(NSString *)key inSubreddit:(NSString *)subreddit {
    id stored = [self overrideForSubreddit:subreddit][key];
    if ([stored isKindOfClass:[NSNumber class]]) return [(NSNumber *)stored boolValue];
    return [key isEqualToString:ApolloTagFilterOverrideNSFWKey] ? sTagFilterNSFW : sTagFilterSpoiler;
}

+ (void)setOverrideValue:(BOOL)value forKey:(NSString *)key inSubreddit:(NSString *)subreddit {
    NSString *name = [self normalizeSubreddit:subreddit];
    if (name.length == 0 || key.length == 0) return;
    NSMutableDictionary *all = [(sTagFilterSubredditOverrides ?: @{}) mutableCopy];
    NSMutableDictionary *override = [[self overrideForSubreddit:name] mutableCopy];
    override[key] = @(value);
    all[name] = [override copy];
    [self persistOverrides:all];
}

+ (void)ensureOverrideForSubreddit:(NSString *)subreddit {
    NSString *name = [self normalizeSubreddit:subreddit];
    if (name.length == 0) return;
    BOOL listed = (sTagFilterSubredditOverrides ?: @{})[name] != nil;
    // Listed already: its values stay, and the spelling just typed becomes its name.
    NSDictionary *current = [self overrideForSubreddit:name];
    NSMutableDictionary *updated = [current mutableCopy];
    [updated removeObjectForKey:kNameField];
    [updated addEntriesFromDictionary:[self nameFieldForKey:name typed:subreddit]];
    if (listed && [updated isEqualToDictionary:current]) return;
    NSMutableDictionary *all = [(sTagFilterSubredditOverrides ?: @{}) mutableCopy];
    all[name] = [updated copy];
    [self persistOverrides:all];
}

+ (void)resetOverrideForSubreddit:(NSString *)subreddit {
    NSString *name = [self normalizeSubreddit:subreddit];
    if (name.length == 0 || ![self hasOverrideValuesForSubreddit:name]) return;
    NSMutableDictionary *all = [(sTagFilterSubredditOverrides ?: @{}) mutableCopy];
    id typed = [self overrideForSubreddit:name][kNameField];
    all[name] = typed ? @{ kNameField: typed } : @{}; // still listed, under the same name
    [self persistOverrides:all];
}

+ (void)removeOverrideForSubreddit:(NSString *)subreddit {
    NSString *name = [self normalizeSubreddit:subreddit];
    if (name.length == 0 || !(sTagFilterSubredditOverrides ?: @{})[name]) return;
    NSMutableDictionary *all = [(sTagFilterSubredditOverrides ?: @{}) mutableCopy];
    [all removeObjectForKey:name];
    [self persistOverrides:all];
}

+ (NSString *)summaryForSubreddit:(NSString *)subreddit {
    NSDictionary *override = [self overrideForSubreddit:subreddit];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    id nsfw = override[ApolloTagFilterOverrideNSFWKey];
    id spoiler = override[ApolloTagFilterOverrideSpoilerKey];
    if ([nsfw isKindOfClass:[NSNumber class]]) [parts addObject:[nsfw boolValue] ? @"NSFW on" : @"NSFW off"];
    if ([spoiler isKindOfClass:[NSNumber class]]) [parts addObject:[spoiler boolValue] ? @"Spoilers on" : @"Spoilers off"];
    return parts.count > 0 ? [parts componentsJoinedByString:@" · "] : @"Same as global";
}

@end
