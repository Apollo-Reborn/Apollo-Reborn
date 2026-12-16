#ifndef APOLLO_TABLE_SNAPSHOT_H
#define APOLLO_TABLE_SNAPSHOT_H

// UIKit checks every UITableView batch against the section and row counts it
// cached at the table's last reload. That includes performBatchUpdates: and an
// empty beginUpdates/endUpdates height pass. If the data source changed since
// that reload without telling the table, the batch throws
// NSInternalInconsistencyException ("Invalid batch updates detected" or
// "invalid number of sections/rows") whatever it names. Use this before
// submitting a batch to a table whose model Apollo changes on its own.
// UITableView and Foundation must be declared by the caller (host tests
// provide a small table double).

// YES when the data source's counts are the cached ones plus rowDelta rows in
// changedSection (NSNotFound: no change at all), i.e. UIKit will accept a batch
// that registers exactly those rows.
static inline BOOL ApolloTableSnapshotMatchesChange(UITableView *table, NSInteger changedSection, NSInteger rowDelta) {
    id<UITableViewDataSource> source = table.dataSource;
    if (!source) return YES;
    NSInteger sections = [source respondsToSelector:@selector(numberOfSectionsInTableView:)]
        ? [source numberOfSectionsInTableView:table] : 1;
    if (sections != table.numberOfSections) return NO;
    for (NSInteger section = 0; section < sections; section++) {
        NSInteger expected = [table numberOfRowsInSection:section] + (section == changedSection ? rowDelta : 0);
        if ([source tableView:table numberOfRowsInSection:section] != expected) return NO;
    }
    return YES;
}

// The counts changed without the table being told.
static inline BOOL ApolloTableSnapshotIsStale(UITableView *table) {
    return !ApolloTableSnapshotMatchesChange(table, NSNotFound, 0);
}

#endif
