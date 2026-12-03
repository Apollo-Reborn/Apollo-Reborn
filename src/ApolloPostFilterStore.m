#import "ApolloPostFilterStore.h"

#import "ApolloFilterText.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"

NSString *const ApolloPostFiltersChangedNotification = @"ApolloPostFiltersChangedNotification";

// Fields of one subreddit's saved rules.
static NSString *const kNameField = @"name";          // the subreddit as typed; present only when that says more than its key
static NSString *const kKeywordsField = @"keywords";
static NSString *const kFlairsField = @"flairs";

// The SAVED forms (see the header), in the order things were added. Main thread only.
static NSDictionary<NSString *, NSDictionary *> *sSavedSubreddits;
static NSArray<NSString *> *sSavedNameSubstrings;

@implementation ApolloPostFilterStore

#pragma mark - Text

+ (NSString *)savedTerm:(id)raw {
    if (![raw isKindOfClass:[NSString class]]) return @"";
    return [(NSString *)raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

// Reddit post flairs often carry emoji tokens in their raw text (r/soccer's
// ":n_media: Media") and only the words render, so the tokens go and runs of
// whitespace collapse. Used on the typed filter and (lowercased, through
// +normalizeFlair:) on the post's flair, so the two line up.
+ (NSString *)savedFlair:(id)raw {
    if (![raw isKindOfClass:[NSString class]] || [(NSString *)raw length] == 0) return @"";
    static NSRegularExpression *emojiToken = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        emojiToken = [NSRegularExpression regularExpressionWithPattern:@":[^:\\s]+:" options:0 error:NULL];
    });
    NSString *text = (NSString *)raw;
    if (emojiToken) {
        text = [emojiToken stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@""];
    }
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *word in [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
        if (word.length > 0) [words addObject:word];
    }
    return [words componentsJoinedByString:@" "];
}

+ (NSString *)normalizeTerm:(NSString *)raw {
    return [self savedTerm:raw].lowercaseString;
}

+ (NSString *)normalizeFlair:(NSString *)raw {
    return [self savedFlair:raw].lowercaseString;
}

+ (NSString *)normalizeSubreddit:(NSString *)raw {
    return ApolloFilterTypedSubreddit(raw).lowercaseString;
}

#pragma mark - Lists of terms

// A list in its saved form: every entry cleaned, empties dropped, and of entries
// that are the same filter (equal once lowercased) only the first kept.
+ (NSArray<NSString *> *)savedTerms:(id)raw flairs:(BOOL)flairs {
    if (![raw isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<NSString *> *terms = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id entry in (NSArray *)raw) {
        NSString *term = flairs ? [self savedFlair:entry] : [self savedTerm:entry];
        NSString *match = term.lowercaseString;
        if (term.length == 0 || [seen containsObject:match]) continue;
        [seen addObject:match];
        [terms addObject:term];
    }
    return [terms copy];
}

+ (NSArray<NSString *> *)matchTerms:(NSArray<NSString *> *)saved {
    NSMutableArray<NSString *> *match = [NSMutableArray arrayWithCapacity:saved.count];
    for (NSString *term in saved) [match addObject:term.lowercaseString];
    return [match copy];
}

+ (NSUInteger)indexOfTerm:(NSString *)term inTerms:(NSArray<NSString *> *)terms {
    NSString *match = term.lowercaseString;
    return [terms indexOfObjectPassingTest:^BOOL(NSString *existing, __unused NSUInteger index, __unused BOOL *stop) {
        return [existing.lowercaseString isEqualToString:match];
    }];
}

// `terms` with `term` (in its saved form) added: appended when it is new, and
// when the same filter is already there under another spelling the new spelling
// takes its place. Nil when there is nothing to change.
+ (NSArray<NSString *> *)terms:(NSArray<NSString *> *)terms adding:(NSString *)term {
    if (term.length == 0) return nil;
    NSUInteger index = [self indexOfTerm:term inTerms:terms];
    if (index == NSNotFound) return [terms arrayByAddingObject:term];
    if ([terms[index] isEqualToString:term]) return nil;
    NSMutableArray<NSString *> *changed = [terms mutableCopy];
    changed[index] = term;
    return [changed copy];
}

+ (NSArray<NSString *> *)terms:(NSArray<NSString *> *)terms removing:(NSString *)term {
    NSUInteger index = term.length > 0 ? [self indexOfTerm:term inTerms:terms] : NSNotFound;
    if (index == NSNotFound) return nil;
    NSMutableArray<NSString *> *changed = [terms mutableCopy];
    [changed removeObjectAtIndex:index];
    return [changed copy];
}

#pragma mark - State

// One subreddit's rules in their saved form. `name` is kept only when it is a
// spelling of this very subreddit that says more than the key already does.
+ (NSDictionary *)rulesForKey:(NSString *)key name:(id)name keywords:(id)keywords flairs:(id)flairs {
    NSMutableDictionary *rules = [NSMutableDictionary dictionary];
    NSString *typed = ApolloFilterTypedSubreddit(name);
    if (![typed isEqualToString:key] && [typed.lowercaseString isEqualToString:key]) rules[kNameField] = typed;
    NSArray<NSString *> *savedKeywords = [self savedTerms:keywords flairs:NO];
    NSArray<NSString *> *savedFlairs = [self savedTerms:flairs flairs:YES];
    if (savedKeywords.count > 0) rules[kKeywordsField] = savedKeywords;
    if (savedFlairs.count > 0) rules[kFlairsField] = savedFlairs;
    return [rules copy];
}

// Takes `saved` as the state: the screens read it as it is, and the feed gets
// its lowercased counterpart swapped in as a fresh immutable snapshot (it reads
// off-main and retains whichever snapshot it started with).
+ (void)adoptSubreddits:(NSDictionary<NSString *, NSDictionary *> *)saved {
    NSMutableDictionary<NSString *, NSDictionary *> *match = [NSMutableDictionary dictionaryWithCapacity:saved.count];
    [saved enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSDictionary *rules, __unused BOOL *stop) {
        NSMutableDictionary *matchRules = [NSMutableDictionary dictionary];
        for (NSString *field in @[kKeywordsField, kFlairsField]) {
            NSArray<NSString *> *terms = rules[field];
            if (terms.count > 0) matchRules[field] = [self matchTerms:terms];
        }
        match[key] = [matchRules copy]; // kept even when empty: the subreddit is still listed
    }];
    sSavedSubreddits = [saved copy];
    sPostFilterSubreddits = [match copy];
}

+ (void)adoptNameSubstrings:(NSArray<NSString *> *)saved {
    sSavedNameSubstrings = [saved copy];
    sPostFilterNameSubstrings = [self matchTerms:saved];
}

+ (void)loadFromDefaults {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary<NSString *, NSDictionary *> *subreddits = [NSMutableDictionary dictionary];
    id rawSubreddits = [defaults objectForKey:UDKeyPostFilterSubreddits];
    if ([rawSubreddits isKindOfClass:[NSDictionary class]]) {
        for (id rawKey in (NSDictionary *)rawSubreddits) {
            NSString *key = [self normalizeSubreddit:rawKey];
            id rules = ((NSDictionary *)rawSubreddits)[rawKey];
            if (key.length == 0 || ![rules isKindOfClass:[NSDictionary class]]) continue;
            // A key written with capitals (a hand-edited plist) is itself a spelling.
            subreddits[key] = [self rulesForKey:key
                                           name:((NSDictionary *)rules)[kNameField] ?: rawKey
                                       keywords:((NSDictionary *)rules)[kKeywordsField]
                                         flairs:((NSDictionary *)rules)[kFlairsField]];
        }
    }
    [self adoptSubreddits:subreddits];
    [self adoptNameSubstrings:[self savedTerms:[defaults objectForKey:UDKeyPostFilterNameSubstrings] flairs:NO]];
}

+ (NSDictionary<NSString *, NSDictionary *> *)savedSubreddits {
    if (!sSavedSubreddits) [self loadFromDefaults];
    return sSavedSubreddits;
}

+ (NSArray<NSString *> *)savedNameSubstrings {
    if (!sSavedNameSubstrings) [self loadFromDefaults];
    return sSavedNameSubstrings;
}

+ (void)saveSubreddits:(NSDictionary<NSString *, NSDictionary *> *)saved {
    [self adoptSubreddits:saved];
    [[NSUserDefaults standardUserDefaults] setObject:sSavedSubreddits forKey:UDKeyPostFilterSubreddits];
    [self broadcast];
}

+ (void)saveNameSubstrings:(NSArray<NSString *> *)saved {
    [self adoptNameSubstrings:saved];
    [[NSUserDefaults standardUserDefaults] setObject:sSavedNameSubstrings forKey:UDKeyPostFilterNameSubstrings];
    [self broadcast];
}

+ (void)broadcast {
    if ([NSThread isMainThread]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:ApolloPostFiltersChangedNotification object:nil];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:ApolloPostFiltersChangedNotification object:nil];
        });
    }
}

#pragma mark - Per-subreddit rules

+ (NSDictionary *)savedRulesForSubreddit:(NSString *)subreddit {
    NSString *key = [self normalizeSubreddit:subreddit];
    return (key.length > 0 ? [self savedSubreddits][key] : nil) ?: @{};
}

+ (NSArray<NSString *> *)allSubreddits {
    // A key is its display name lowercased, so sorting the keys is sorting the names.
    return ApolloFilterListSorted([self savedSubreddits].allKeys);
}

+ (NSString *)displayNameForSubreddit:(NSString *)subreddit {
    return [self savedRulesForSubreddit:subreddit][kNameField] ?: [self normalizeSubreddit:subreddit];
}

+ (NSArray<NSString *> *)keywordsForSubreddit:(NSString *)subreddit {
    return ApolloFilterListSorted([self savedRulesForSubreddit:subreddit][kKeywordsField] ?: @[]);
}

+ (NSArray<NSString *> *)flairsForSubreddit:(NSString *)subreddit {
    return ApolloFilterListSorted([self savedRulesForSubreddit:subreddit][kFlairsField] ?: @[]);
}

+ (NSInteger)ruleCountForSubreddit:(NSString *)subreddit {
    NSDictionary *rules = [self savedRulesForSubreddit:subreddit];
    return (NSInteger)[rules[kKeywordsField] count] + (NSInteger)[rules[kFlairsField] count];
}

// Applies `change` to one of a subreddit's two lists (as saved) and saves the
// result. `change` answers nil when there is nothing to do. A subreddit that is
// not listed yet is added under the spelling it was passed in.
+ (void)changeField:(NSString *)field
        ofSubreddit:(NSString *)subreddit
               with:(NSArray<NSString *> *_Nullable (NS_NOESCAPE ^)(NSArray<NSString *> *terms))change {
    NSString *key = [self normalizeSubreddit:subreddit];
    if (key.length == 0) return;
    NSDictionary *rules = [self savedSubreddits][key];
    NSArray<NSString *> *changed = change(rules[field] ?: @[]);
    if (!changed) return;
    BOOL keywords = [field isEqualToString:kKeywordsField];
    NSMutableDictionary<NSString *, NSDictionary *> *all = [[self savedSubreddits] mutableCopy];
    all[key] = [self rulesForKey:key
                            name:rules ? rules[kNameField] : subreddit
                        keywords:keywords ? changed : rules[kKeywordsField]
                          flairs:keywords ? rules[kFlairsField] : changed];
    [self saveSubreddits:all];
}

+ (void)addKeyword:(NSString *)keyword forSubreddit:(NSString *)subreddit {
    [self changeField:kKeywordsField ofSubreddit:subreddit with:^NSArray<NSString *> *(NSArray<NSString *> *terms) {
        return [self terms:terms adding:[self savedTerm:keyword]];
    }];
}

+ (void)removeKeyword:(NSString *)keyword forSubreddit:(NSString *)subreddit {
    [self changeField:kKeywordsField ofSubreddit:subreddit with:^NSArray<NSString *> *(NSArray<NSString *> *terms) {
        return [self terms:terms removing:[self savedTerm:keyword]];
    }];
}

+ (void)addFlair:(NSString *)flair forSubreddit:(NSString *)subreddit {
    [self changeField:kFlairsField ofSubreddit:subreddit with:^NSArray<NSString *> *(NSArray<NSString *> *terms) {
        return [self terms:terms adding:[self savedFlair:flair]];
    }];
}

+ (void)removeFlair:(NSString *)flair forSubreddit:(NSString *)subreddit {
    [self changeField:kFlairsField ofSubreddit:subreddit with:^NSArray<NSString *> *(NSArray<NSString *> *terms) {
        return [self terms:terms removing:[self savedFlair:flair]];
    }];
}

+ (void)ensureSubreddit:(NSString *)subreddit {
    NSString *key = [self normalizeSubreddit:subreddit];
    if (key.length == 0) return;
    NSDictionary *rules = [self savedSubreddits][key];
    // Listed already: its rules stay, and the spelling just typed becomes its name.
    NSDictionary *updated = [self rulesForKey:key name:subreddit keywords:rules[kKeywordsField] flairs:rules[kFlairsField]];
    if (rules && [rules isEqualToDictionary:updated]) return;
    NSMutableDictionary<NSString *, NSDictionary *> *all = [[self savedSubreddits] mutableCopy];
    all[key] = updated;
    [self saveSubreddits:all];
}

+ (void)removeSubreddit:(NSString *)subreddit {
    NSString *key = [self normalizeSubreddit:subreddit];
    if (key.length == 0 || ![self savedSubreddits][key]) return;
    NSMutableDictionary<NSString *, NSDictionary *> *all = [[self savedSubreddits] mutableCopy];
    [all removeObjectForKey:key];
    [self saveSubreddits:all];
}

#pragma mark - Subreddit-name words

+ (NSArray<NSString *> *)nameSubstrings {
    return ApolloFilterListSorted([self savedNameSubstrings]);
}

+ (void)addNameSubstring:(NSString *)term {
    NSArray<NSString *> *changed = [self terms:[self savedNameSubstrings] adding:[self savedTerm:term]];
    if (changed) [self saveNameSubstrings:changed];
}

+ (void)removeNameSubstring:(NSString *)term {
    NSArray<NSString *> *changed = [self terms:[self savedNameSubstrings] removing:[self savedTerm:term]];
    if (changed) [self saveNameSubstrings:changed];
}

@end
