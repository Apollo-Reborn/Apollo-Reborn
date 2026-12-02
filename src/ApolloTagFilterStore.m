#import "ApolloTagFilterStore.h"

#import "ApolloState.h"
#import "UserDefaultConstants.h"

NSString *const ApolloTagFiltersChangedNotification = @"ApolloTagFiltersChangedNotification";
NSString *const ApolloTagFilterOverrideNSFWKey = @"nsfw";
NSString *const ApolloTagFilterOverrideSpoilerKey = @"spoiler";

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
    if (![raw isKindOfClass:[NSString class]]) return @"";
    NSString *name = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([name hasPrefix:@"r/"] || [name hasPrefix:@"R/"]) name = [name substringFromIndex:2];
    if ([name hasPrefix:@"/"]) name = [name substringFromIndex:1];
    return name.lowercaseString;
}

// Swaps the snapshot the feed reads (always an immutable copy), persists it, and broadcasts.
+ (void)persistOverrides:(NSDictionary<NSString *, NSDictionary *> *)overrides {
    sTagFilterSubredditOverrides = [overrides copy] ?: @{};
    [[NSUserDefaults standardUserDefaults] setObject:sTagFilterSubredditOverrides forKey:UDKeyTagFilterSubredditOverrides];
    [self broadcast];
}

+ (NSArray<NSString *> *)overrideSubreddits {
    NSDictionary *all = sTagFilterSubredditOverrides ?: @{};
    return [all.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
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
    if (name.length == 0 || (sTagFilterSubredditOverrides ?: @{})[name]) return;
    NSMutableDictionary *all = [(sTagFilterSubredditOverrides ?: @{}) mutableCopy];
    all[name] = @{};
    [self persistOverrides:all];
}

+ (void)resetOverrideForSubreddit:(NSString *)subreddit {
    NSString *name = [self normalizeSubreddit:subreddit];
    if (name.length == 0 || [self overrideForSubreddit:name].count == 0) return;
    NSMutableDictionary *all = [(sTagFilterSubredditOverrides ?: @{}) mutableCopy];
    all[name] = @{};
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
