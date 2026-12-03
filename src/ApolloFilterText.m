#import "ApolloFilterText.h"

NSString *ApolloFilterTypedSubreddit(id raw) {
    if (![raw isKindOfClass:[NSString class]]) return @"";
    NSString *name = [(NSString *)raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([name hasPrefix:@"r/"] || [name hasPrefix:@"R/"]) name = [name substringFromIndex:2];
    if ([name hasPrefix:@"/"]) name = [name substringFromIndex:1];
    return name;
}

NSComparisonResult ApolloFilterListCompare(NSString *a, NSString *b) {
    NSComparisonResult result = [a localizedStandardCompare:b];
    return result != NSOrderedSame ? result : [a compare:b];
}

NSArray<NSString *> *ApolloFilterListSorted(NSArray<NSString *> *items) {
    return [items sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return ApolloFilterListCompare(a, b);
    }];
}

NSArray<NSNumber *> *ApolloFilterListSortedOrder(NSArray<NSString *> *titles) {
    NSMutableArray<NSNumber *> *order = [NSMutableArray arrayWithCapacity:titles.count];
    for (NSUInteger index = 0; index < titles.count; index++) [order addObject:@(index)];
    // Stable, and the comparison is NSOrderedSame only for identical titles, so
    // those keep their original order.
    [order sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        return ApolloFilterListCompare(titles[a.unsignedIntegerValue], titles[b.unsignedIntegerValue]);
    }];
    return [order copy];
}
