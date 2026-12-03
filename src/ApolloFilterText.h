// ApolloFilterText
//
// The two things every filter list (Filters & Blocks and the screens under it)
// does with text, in one place so the lists cannot disagree:
//
//   - a subreddit the user typed keeps the capitals they typed and loses only the
//     noise around it (spaces, a leading "r/"); lowercased, it is the key the
//     stores and the feed look it up by;
//   - lists are shown A-Z with one comparison.
//
// Foundation only, so it compiles straight into a host-side test.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// " r/AskReddit " -> "AskReddit". Not a string -> "".
NSString *ApolloFilterTypedSubreddit(id _Nullable raw);

// A-Z the way Finder sorts names: capitals and accents do not split a list and
// "user2" comes before "user10". Two different strings never compare as equal
// (a tie falls back to a plain comparison), so a sorted list has one order.
NSComparisonResult ApolloFilterListCompare(NSString *a, NSString *b);

NSArray<NSString *> *ApolloFilterListSorted(NSArray<NSString *> *items);

// For a list whose storage is not ours to reorder (Apollo's own lists): the
// order to SHOW its items in. Entry i is the index in `titles` of the item shown
// i-th; items with the same title keep the order they have in `titles`.
NSArray<NSNumber *> *ApolloFilterListSortedOrder(NSArray<NSString *> *titles);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
