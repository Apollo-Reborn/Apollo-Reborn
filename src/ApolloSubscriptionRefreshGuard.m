#import "ApolloSubscriptionRefreshGuard.h"

// "<kind>|<lowercased username>" of each refresh whose failed page is being
// delivered on THIS thread, innermost last, kept in the thread's own dictionary.
// RedditKit calls a page's completion on the main queue and the walker and
// AccountManager's closure store the list synchronously from it, on the same
// thread. So a list set on any other thread meanwhile is a separate write (Mantle
// decoding a stored account, an unsubscribe on another queue) and must never see
// this delivery's mark, even for the same account. Per-thread storage also means
// no lock.
static NSString *const kApolloSubscriptionRefreshFailingKey = @"ApolloSubscriptionRefreshFailing";

static NSMutableArray<NSString *> *ApolloSubscriptionRefreshFailingOnThisThread(BOOL create) {
    NSMutableDictionary *threadDictionary = NSThread.currentThread.threadDictionary;
    NSMutableArray<NSString *> *stack = threadDictionary[kApolloSubscriptionRefreshFailingKey];
    if (!stack && create) {
        stack = [NSMutableArray array];
        threadDictionary[kApolloSubscriptionRefreshFailingKey] = stack;
    }
    return stack;
}

// nil when there's nothing to mark: no username, or not one of the two lists.
static NSString *ApolloSubscriptionRefreshMark(NSString *username, ApolloSubscriptionListKind kind) {
    if (username.length == 0 || kind == ApolloSubscriptionListKindNone) return nil;
    return [NSString stringWithFormat:@"%ld|%@", (long)kind, username.lowercaseString];
}

void ApolloSubscriptionRefreshDeliverFailedPage(NSString *username, ApolloSubscriptionListKind kind,
                                                void (NS_NOESCAPE ^deliver)(void)) {
    NSString *mark = ApolloSubscriptionRefreshMark(username, kind);
    if (!mark) {
        deliver();
        return;
    }
    NSMutableArray<NSString *> *stack = ApolloSubscriptionRefreshFailingOnThisThread(YES);
    [stack addObject:mark];
    @try {
        deliver();
    } @finally {
        NSUInteger index = [stack indexOfObjectWithOptions:NSEnumerationReverse
                                               passingTest:^BOOL(NSString *entry, __unused NSUInteger idx, __unused BOOL *stop) {
            return [entry isEqualToString:mark];
        }];
        if (index != NSNotFound) [stack removeObjectAtIndex:index];
        if (stack.count == 0) [NSThread.currentThread.threadDictionary removeObjectForKey:kApolloSubscriptionRefreshFailingKey];
    }
}

ApolloSubscriptionListDecision ApolloSubscriptionRefreshDecideList(NSString *username, ApolloSubscriptionListKind kind,
                                                                   NSArray *current, NSArray *incoming) {
    // Almost every call: nothing failing on this thread.
    NSArray<NSString *> *failing = ApolloSubscriptionRefreshFailingOnThisThread(NO);
    if (failing.count == 0) return ApolloSubscriptionListDecisionApply;
    NSString *mark = ApolloSubscriptionRefreshMark(username, kind);
    if (!mark || ![failing containsObject:mark]) return ApolloSubscriptionListDecisionApply;
    if (![current isKindOfClass:[NSArray class]] || current.count == 0) return ApolloSubscriptionListDecisionApplyNothingToKeep;
    if ([incoming isKindOfClass:[NSArray class]] && incoming.count >= current.count) return ApolloSubscriptionListDecisionApplyNotShorter;
    return ApolloSubscriptionListDecisionKeep;
}
