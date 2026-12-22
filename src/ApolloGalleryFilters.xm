// ApolloGalleryFilters.xm — see ApolloGalleryFilters.h. No hooks: .xm only so
// it can call the ObjC++ helpers in ApolloSubredditHeaders.xm.

#import "ApolloGalleryFilters.h"
#import "ApolloAccountCredentials.h"
#import "ApolloClasses.h"
#import "ApolloPostFilters.h"
#import "ApolloState.h"
#import "ApolloSwiftRuntime.h"

#import <objc/message.h>
#import <objc/runtime.h>

extern NSInteger ApolloPostsTypeTagFromViewController(UIViewController *viewController);

// PostsType's `.subreddit(name)` case; its name is the enum's leading String
// (ApolloSubredditHeaders.xm reads the tag the same way).
static const NSInteger kApolloGalleryFiltersSubredditPostsType = 0;
// Swift `Bool?` storage of the feed's lazy filterOutSubscriptions: 0 or 1 once
// read, 2 until then.
static const uint8_t kApolloGalleryFiltersLazyUnset = 2;

static NSString *ApolloGalleryFiltersString(id value) {
    return [value isKindOfClass:NSString.class] ? (NSString *)value : nil;
}

// Apollo lowercases both sides of every comparison and an empty keyword never
// matches (Foundation's contains), so empty entries are dropped here.
static NSArray<NSString *> *ApolloGalleryFiltersLowercased(id list) {
    if (![list isKindOfClass:NSArray.class]) return @[];
    NSMutableArray<NSString *> *terms = [NSMutableArray array];
    for (id entry in (NSArray *)list) {
        NSString *term = ApolloGalleryFiltersString(entry).lowercaseString;
        if (term.length > 0) [terms addObject:term];
    }
    return terms;
}

static id ApolloGalleryFiltersCurrentUser(void) {
    id client = ApolloActiveAccountClient();
    if (![client respondsToSelector:@selector(currentUser)]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(client, @selector(currentUser));
}

static NSArray<NSString *> *ApolloGalleryFiltersUserList(id user, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (![user respondsToSelector:selector]) return @[];
    return ApolloGalleryFiltersLowercased(((id (*)(id, SEL))objc_msgSend)(user, selector));
}

NSSet<NSString *> *ApolloFilteredSubredditNames(id user) {
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    [names addObjectsFromArray:ApolloGalleryFiltersUserList(user, @"filteredSubreddits")];
    [names addObjectsFromArray:ApolloGalleryFiltersUserList(user, @"locallyFilteredSubreddits")];
    return names;
}

static NSArray<NSString *> *ApolloGalleryFiltersKeywords(void) {
    static NSString *const kKeywordsKey = @"KeywordFilters";
    NSUserDefaults *group = [[NSUserDefaults alloc] initWithSuiteName:@"group.com.christianselig.apollo"];
    NSArray *keywords = [group arrayForKey:kKeywordsKey];
    if (keywords.count == 0) keywords = [NSUserDefaults.standardUserDefaults arrayForKey:kKeywordsKey];
    return ApolloGalleryFiltersLowercased(keywords);
}

// The feed's own Exclude Subscriptions choice, which the "..." menu toggles.
// Before the feed has read it, Apollo would read the saved default.
static BOOL ApolloGalleryFiltersExcludesSubscriptions(UIViewController *feed) {
    Class cls = object_getClass(feed);
    ptrdiff_t offset = ApolloIvarOffset(cls, "$__lazy_storage_$_filterOutSubscriptions");
    if (offset >= 0 && (size_t)offset < class_getInstanceSize(cls)) {
        uint8_t value = *((const uint8_t *)(__bridge const void *)feed + offset);
        if (value != kApolloGalleryFiltersLazyUnset) return (value & 1) != 0;
    }
    return [NSUserDefaults.standardUserDefaults boolForKey:@"ExcludeSubsFromAllPopular"];
}

@implementation ApolloGalleryFilters {
    NSArray<NSString *> *_keywords;
    NSSet<NSString *> *_subreddits;
    NSSet<NSString *> *_subscriptions;
    BOOL _excludesSubscriptions;
    // The tweak's Post Filters are matched live from their immutable globals;
    // their identity here only tells a prepared gallery that they changed.
    NSDictionary *_postFilterSubreddits;
    NSArray *_postFilterNames;
}

+ (instancetype)filtersForSourceViewController:(UIViewController *)sourceViewController {
    return [[self alloc] initWithSourceViewController:sourceViewController];
}

- (instancetype)initWithSourceViewController:(UIViewController *)source {
    self = [super init];
    if (!self) return nil;
    _keywords = @[];
    _subreddits = [NSSet set];
    _subscriptions = [NSSet set];
    _postFilterSubreddits = sPostFilterSubreddits;
    _postFilterNames = sPostFilterNameSubstrings;

    // Saved, profiles and anything else that is not a posts feed: Apollo's own
    // filters never run there.
    if (!source || !ApolloClassPostsViewController || ![source isKindOfClass:ApolloClassPostsViewController]) {
        return self;
    }
    _keywords = ApolloGalleryFiltersKeywords();

    NSString *name = nil;
    if (ApolloPostsTypeTagFromViewController(source) == kApolloGalleryFiltersSubredditPostsType) {
        name = ApolloReadSwiftStringIvar(source, "currentPostsType");
    }
    if (name.length == 0) return self;
    NSString *lower = name.lowercaseString;
    BOOL allOrPopular = [lower isEqualToString:@"all"] || [lower isEqualToString:@"popular"] ||
        [lower hasPrefix:@"all-"];
    BOOL filtersSubreddits = allOrPopular || [name containsString:@"+"] ||
        [lower isEqualToString:@"friends"] || [lower isEqualToString:@"mod"];
    _excludesSubscriptions = allOrPopular && ApolloGalleryFiltersExcludesSubscriptions(source);
    if (!filtersSubreddits && !_excludesSubscriptions) return self;

    id user = ApolloGalleryFiltersCurrentUser();
    if (filtersSubreddits) _subreddits = ApolloFilteredSubredditNames(user);
    if (_excludesSubscriptions) {
        _subscriptions = [NSSet setWithArray:ApolloGalleryFiltersUserList(user, @"subscribedSubreddits")];
    }
    return self;
}

- (BOOL)hidesPost:(NSDictionary *)post {
    if (![post isKindOfClass:NSDictionary.class]) return NO;
    if (_keywords.count > 0) {
        // The fields Apollo tests: link.title, link.linkFlairText, link.URL.
        for (NSString *field in @[@"title", @"link_flair_text", @"url"]) {
            NSString *value = ApolloGalleryFiltersString(post[field]).lowercaseString;
            if (value.length == 0) continue;
            for (NSString *keyword in _keywords) {
                if ([value containsString:keyword]) return YES;
            }
        }
    }
    if (_subreddits.count > 0 || _subscriptions.count > 0) {
        NSString *subreddit = ApolloGalleryFiltersString(post[@"subreddit"]).lowercaseString;
        if (subreddit.length > 0 &&
            ([_subreddits containsObject:subreddit] || [_subscriptions containsObject:subreddit])) return YES;
    }
    return ApolloPostFiltersHidePostJSON(post);
}

- (NSString *)logDescription {
    return [NSString stringWithFormat:@"keywords=%lu subreddits=%lu excludeSubscriptions=%@(%lu) postFilters=%lu+%lu",
            (unsigned long)_keywords.count, (unsigned long)_subreddits.count,
            _excludesSubscriptions ? @"on" : @"off", (unsigned long)_subscriptions.count,
            (unsigned long)_postFilterSubreddits.count, (unsigned long)_postFilterNames.count];
}

- (BOOL)isEqual:(id)object {
    if (object == self) return YES;
    if (![object isKindOfClass:ApolloGalleryFilters.class]) return NO;
    ApolloGalleryFilters *other = object;
    return _excludesSubscriptions == other->_excludesSubscriptions &&
        [_keywords isEqualToArray:other->_keywords] &&
        [_subreddits isEqualToSet:other->_subreddits] &&
        [_subscriptions isEqualToSet:other->_subscriptions] &&
        _postFilterSubreddits == other->_postFilterSubreddits &&
        _postFilterNames == other->_postFilterNames;
}

- (NSUInteger)hash {
    return _keywords.hash ^ (_subreddits.count << 8) ^ (_subscriptions.count << 16) ^ (NSUInteger)_excludesSubscriptions;
}

@end
