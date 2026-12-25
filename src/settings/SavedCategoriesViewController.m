#import "settings/SavedCategoriesViewController.h"

#import "ApolloCommon.h"
#import "ApolloSavedCategoryStore.h"
#import "ApolloSpelling.h"
#import "settings/ApolloSavedCategoryEditViewController.h"
#import "settings/ApolloSettingsForm.h"

@implementation SavedCategoriesViewController

#pragma mark - View Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Saved Categories";
    _categoryNames = [ApolloSavedCategoryStore allCategories];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadCategories)
                                                 name:ApolloSavedCategoriesChangedNotification object:nil];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(addCategory)];
}

- (void)reloadCategories {
    _categoryNames = [ApolloSavedCategoryStore allCategories];
    [self.tableView reloadData];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _categoryNames.count > 0 ? (NSInteger)_categoryNames.count : 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_categoryNames.count == 0) {
        UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:@"Cell_Cat_Empty"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"Cell_Cat_Empty"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        cell.textLabel.text = @"No saved categories";
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        return cell;
    }

    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:@"Cell_Cat_Item"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"Cell_Cat_Item"];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        ApolloSpellingSetExcluded(cell.textLabel, YES); // the user's own words
    }
    NSString *name = _categoryNames[indexPath.row];
    cell.textLabel.text = name;
    NSString *hex = [ApolloSavedCategoryStore colorHexForCategory:name];
    cell.imageView.image = ApolloSettingsIconTileImage([ApolloSavedCategoryStore symbolNameForCategory:name],
                                                       hex ? ApolloColorFromHexString(hex) : nil, self.traitCollection);
    [self apollo_applyPrimaryTextColorToCell:cell];
    return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (_categoryNames.count == 0) return;

    [self editCategory:_categoryNames[indexPath.row]];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_categoryNames.count == 0) return nil;

    NSString *name = _categoryNames[indexPath.row];

    UIContextualAction *deleteAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
        title:@"Delete"
        handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
            [self deleteCategoryWithName:name];
            completionHandler(YES);
        }];

    return [UISwipeActionsConfiguration configurationWithActions:@[deleteAction]];
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath {
    return _categoryNames.count > 0;
}

#pragma mark - Editing

- (void)addCategory {
    [self editCategory:nil];
}

- (void)editCategory:(NSString *)name {
    ApolloSavedCategoryEditViewController *editor = [[ApolloSavedCategoryEditViewController alloc] initWithCategory:name];
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:editor] animated:YES completion:nil];
}

- (void)deleteCategoryWithName:(NSString *)name {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Delete Category"
        message:[NSString stringWithFormat:@"Are you sure you want to delete \"%@\"? Items saved to this category will not be deleted.", name]
        preferredStyle:UIAlertControllerStyleAlert];

    UIAlertAction *cancelAction = [UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil];
    UIAlertAction *deleteAction = [UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [ApolloSavedCategoryStore deleteCategory:name];
    }];

    [alert addAction:cancelAction];
    [alert addAction:deleteAction];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
