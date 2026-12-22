// Host-side tests for ApolloSubscriptionRefreshGuard (#1635, #1409, #1802): a list
// stored while a failed subscription-refresh page is being delivered for the same
// account is refused when it would shorten the account's list, and nothing else is.
#import <Foundation/Foundation.h>
#import "ApolloSubscriptionRefreshGuard.h"

static NSUInteger sChecks;
static void Check(BOOL condition, NSString *message) {
    sChecks++;
    if (!condition) {
        NSLog(@"FAIL: %@", message);
        abort();
    }
}

static NSArray<NSString *> *Subs(NSUInteger count) {
    NSMutableArray *subs = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) [subs addObject:[NSString stringWithFormat:@"sub%lu", (unsigned long)i]];
    return subs;
}

int main(void) {
    @autoreleasepool {
        NSArray *seventyEight = Subs(78);

        // Outside a failed page nothing is held back: refreshes, unsubscribes, a real empty list.
        Check(ApolloSubscriptionRefreshDecideList(@"alice", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionApply,
              @"no failed page: an empty list is stored");
        Check(ApolloSubscriptionRefreshDecideList(@"alice", ApolloSubscriptionListKindSubscribed, seventyEight, Subs(77)) == ApolloSubscriptionListDecisionApply,
              @"no failed page: an unsubscribe is stored");

        // #1635: the timer refresh's first page fails, its closure stores no subscriptions.
        __block BOOL ran = NO;
        ApolloSubscriptionRefreshDeliverFailedPage(@"Alice", ApolloSubscriptionListKindSubscribed, ^{
            ran = YES;
            Check(ApolloSubscriptionRefreshDecideList(@"alice", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionKeep,
                  @"failed first page: the empty list is refused");
            Check(ApolloSubscriptionRefreshDecideList(@"ALICE", ApolloSubscriptionListKindSubscribed, seventyEight, nil) == ApolloSubscriptionListDecisionKeep,
                  @"usernames compare case-insensitively; a nil list is refused too");
            // #1409: a later page fails, the pages it had are shorter than the account's list.
            Check(ApolloSubscriptionRefreshDecideList(@"alice", ApolloSubscriptionListKindSubscribed, seventyEight, Subs(40)) == ApolloSubscriptionListDecisionKeep,
                  @"cut-short walk: the partial list is refused");
            Check(ApolloSubscriptionRefreshDecideList(@"alice", ApolloSubscriptionListKindSubscribed, Subs(40), seventyEight) == ApolloSubscriptionListDecisionApplyNotShorter,
                  @"a list that isn't shorter is stored");
            Check(ApolloSubscriptionRefreshDecideList(@"alice", ApolloSubscriptionListKindSubscribed, @[], Subs(10)) == ApolloSubscriptionListDecisionApplyNothingToKeep,
                  @"an account with no list yet takes what arrived");
            Check(ApolloSubscriptionRefreshDecideList(@"alice", ApolloSubscriptionListKindSubscribed, nil, Subs(10)) == ApolloSubscriptionListDecisionApplyNothingToKeep,
                  @"an account with no list (nil) takes what arrived");
            // Two accounts: the timer refreshes every account; another account's store is untouched.
            Check(ApolloSubscriptionRefreshDecideList(@"bob", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionApply,
                  @"another account is not affected by alice's failed page");
            Check(ApolloSubscriptionRefreshDecideList(nil, ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionApply,
                  @"a user without a username is not matched");
            // Nested: bob's failed page delivered while alice's is still on the stack.
            ApolloSubscriptionRefreshDeliverFailedPage(@"bob", ApolloSubscriptionListKindSubscribed, ^{
                Check(ApolloSubscriptionRefreshDecideList(@"bob", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionKeep,
                      @"nested failed page for bob is guarded");
                Check(ApolloSubscriptionRefreshDecideList(@"alice", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionKeep,
                      @"alice stays guarded inside the nested delivery");
            });
            Check(ApolloSubscriptionRefreshDecideList(@"bob", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionApply,
                  @"bob's scope ends with its delivery");
        });
        Check(ran, @"the page is delivered");

        // The scope ends with the delivery: a later unsubscribe is never held back.
        Check(ApolloSubscriptionRefreshDecideList(@"alice", ApolloSubscriptionListKindSubscribed, seventyEight, Subs(77)) == ApolloSubscriptionListDecisionApply,
              @"after the failed page an unsubscribe is stored");
        Check(ApolloSubscriptionRefreshDecideList(@"alice", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionApply,
              @"after the failed page a real empty list is stored");

        // An empty username delivers unguarded.
        __block BOOL ranEmpty = NO;
        ApolloSubscriptionRefreshDeliverFailedPage(@"", ApolloSubscriptionListKindSubscribed, ^{
            ranEmpty = YES;
            Check(ApolloSubscriptionRefreshDecideList(@"", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionApply,
                  @"an empty username is never guarded");
        });
        Check(ranEmpty, @"an empty username still delivers");

        // The scope is removed even if the completion throws.
        @try {
            ApolloSubscriptionRefreshDeliverFailedPage(@"carol", ApolloSubscriptionListKindSubscribed, ^{
                [NSException raise:NSInternalInconsistencyException format:@"completion threw"];
            });
        } @catch (__unused NSException *e) {
        }
        Check(ApolloSubscriptionRefreshDecideList(@"carol", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionApply,
              @"a throwing completion does not leave carol guarded");

        // Same account, another queue (review on PR #1674): while frank's failed page is being
        // delivered on one thread, a legitimate two-to-one change for frank made on another queue
        // is a separate write and goes through. Only the delivering thread's own store is refused.
        NSArray *two = Subs(2), *one = Subs(1);
        dispatch_semaphore_t entered = dispatch_semaphore_create(0);
        dispatch_semaphore_t release = dispatch_semaphore_create(0);
        dispatch_semaphore_t finished = dispatch_semaphore_create(0);
        __block ApolloSubscriptionListDecision onDeliveringThread = ApolloSubscriptionListDecisionApply;
        dispatch_async(dispatch_queue_create("failed-delivery", DISPATCH_QUEUE_SERIAL), ^{
            ApolloSubscriptionRefreshDeliverFailedPage(@"frank", ApolloSubscriptionListKindSubscribed, ^{
                dispatch_semaphore_signal(entered);
                dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER);
                onDeliveringThread = ApolloSubscriptionRefreshDecideList(@"frank", ApolloSubscriptionListKindSubscribed, two, one);
            });
            dispatch_semaphore_signal(finished);
        });
        dispatch_semaphore_wait(entered, DISPATCH_TIME_FOREVER);
        Check(ApolloSubscriptionRefreshDecideList(@"frank", ApolloSubscriptionListKindSubscribed, two, one) == ApolloSubscriptionListDecisionApply,
              @"same account, this thread, during another thread's failed delivery: the unsubscribe is stored");
        __block ApolloSubscriptionListDecision onOtherQueue = ApolloSubscriptionListDecisionKeep;
        dispatch_sync(dispatch_queue_create("unsubscribe", DISPATCH_QUEUE_SERIAL), ^{
            onOtherQueue = ApolloSubscriptionRefreshDecideList(@"FRANK", ApolloSubscriptionListKindSubscribed, two, one);
        });
        Check(onOtherQueue == ApolloSubscriptionListDecisionApply,
              @"same account, a third queue, during the failed delivery: the unsubscribe is stored");
        dispatch_semaphore_signal(release);
        dispatch_semaphore_wait(finished, DISPATCH_TIME_FOREVER);
        Check(onDeliveringThread == ApolloSubscriptionListDecisionKeep,
              @"the delivering thread's own shorter list is still refused");

        // The same under load: setters for the SAME account on other threads while its failed
        // pages are delivered over and over on this one are never refused, and every delivery
        // still refuses its own shorter list.
        dispatch_group_t group = dispatch_group_create();
        __block NSUInteger keptElsewhere = 0;
        __block NSUInteger keptHere = 0;
        NSObject *countLock = [NSObject new];
        for (int i = 0; i < 8; i++) {
            dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
                for (int j = 0; j < 2000; j++) {
                    if (ApolloSubscriptionRefreshDecideList(@"erin", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionKeep) {
                        @synchronized (countLock) { keptElsewhere++; }
                    }
                }
            });
        }
        for (int j = 0; j < 2000; j++) {
            ApolloSubscriptionRefreshDeliverFailedPage(@"erin", ApolloSubscriptionListKindSubscribed, ^{
                if (ApolloSubscriptionRefreshDecideList(@"erin", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionKeep) keptHere++;
            });
        }
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        Check(keptElsewhere == 0, @"the same account on other threads is never refused during this thread's failed deliveries");
        Check(keptHere == 2000, @"every failed delivery refuses its own shorter list");
        Check(ApolloSubscriptionRefreshDecideList(@"erin", ApolloSubscriptionListKindSubscribed, seventyEight, @[]) == ApolloSubscriptionListDecisionApply,
              @"every scope was removed");

        // #1802: the moderated list, guarded the same way and apart from the subscriptions.
        const ApolloSubscriptionListKind subscribed = ApolloSubscriptionListKindSubscribed;
        const ApolloSubscriptionListKind moderated = ApolloSubscriptionListKindModerated;
        Check(ApolloSubscriptionRefreshDecideList(@"mod", moderated, two, @[]) == ApolloSubscriptionListDecisionApply,
              @"moderated: an answer saying the account moderates nothing any more is stored");
        ApolloSubscriptionRefreshDeliverFailedPage(@"Mod", moderated, ^{
            Check(ApolloSubscriptionRefreshDecideList(@"mod", moderated, two, @[]) == ApolloSubscriptionListDecisionKeep,
                  @"moderated: a failed refresh's empty list is refused");
            Check(ApolloSubscriptionRefreshDecideList(@"mod", moderated, seventyEight, two) == ApolloSubscriptionListDecisionKeep,
                  @"moderated: a cut-short list is refused");
            Check(ApolloSubscriptionRefreshDecideList(@"mod", moderated, nil, @[]) == ApolloSubscriptionListDecisionApplyNothingToKeep,
                  @"moderated: an account with no list yet takes what arrived");
            Check(ApolloSubscriptionRefreshDecideList(@"bob", moderated, two, @[]) == ApolloSubscriptionListDecisionApply,
                  @"moderated: another account is not affected");
            Check(ApolloSubscriptionRefreshDecideList(@"mod", subscribed, two, @[]) == ApolloSubscriptionListDecisionApply,
                  @"a failed moderated page doesn't hold back the subscriptions");
            ApolloSubscriptionRefreshDeliverFailedPage(@"mod", subscribed, ^{
                Check(ApolloSubscriptionRefreshDecideList(@"mod", subscribed, two, @[]) == ApolloSubscriptionListDecisionKeep,
                      @"both lists failing: the subscriptions are guarded");
                Check(ApolloSubscriptionRefreshDecideList(@"mod", moderated, two, @[]) == ApolloSubscriptionListDecisionKeep,
                      @"both lists failing: the moderated list stays guarded");
            });
            Check(ApolloSubscriptionRefreshDecideList(@"mod", subscribed, two, @[]) == ApolloSubscriptionListDecisionApply,
                  @"the subscriptions' scope ends with its own delivery");
            Check(ApolloSubscriptionRefreshDecideList(@"mod", moderated, two, @[]) == ApolloSubscriptionListDecisionKeep,
                  @"the moderated scope outlives the nested one");
        });
        ApolloSubscriptionRefreshDeliverFailedPage(@"mod", subscribed, ^{
            Check(ApolloSubscriptionRefreshDecideList(@"mod", moderated, two, @[]) == ApolloSubscriptionListDecisionApply,
                  @"a failed subscriptions page doesn't hold back the moderated list");
        });
        Check(ApolloSubscriptionRefreshDecideList(@"mod", moderated, two, @[]) == ApolloSubscriptionListDecisionApply,
              @"moderated: the scope ends with the delivery");
        __block BOOL ranNoKind = NO;
        ApolloSubscriptionRefreshDeliverFailedPage(@"mod", ApolloSubscriptionListKindNone, ^{
            ranNoKind = YES;
            Check(ApolloSubscriptionRefreshDecideList(@"mod", ApolloSubscriptionListKindNone, two, @[]) == ApolloSubscriptionListDecisionApply,
                  @"a request for neither list is never guarded");
        });
        Check(ranNoKind, @"a request for neither list still delivers");

        NSLog(@"subscription refresh guard: %lu checks passed", (unsigned long)sChecks);
    }
    return 0;
}
