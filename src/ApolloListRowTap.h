#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// YES while a tap on a comment row is being handled and `comment` is another comment that the
/// list shows expanded. The RDKComment -setCollapsed: hooks return early on YES, so the only
/// comment on the list that a tap collapses is the tapped one. Main thread only; NO on any other
/// thread and whenever no comment row is being tapped.
FOUNDATION_EXPORT BOOL ApolloListRowTapKeepsCommentExpanded(id comment);

NS_ASSUME_NONNULL_END
