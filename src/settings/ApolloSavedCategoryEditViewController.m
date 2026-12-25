#import "settings/ApolloSavedCategoryEditViewController.h"

#import "ApolloCommon.h"
#import "ApolloSavedCategoryStore.h"

static const NSUInteger kGridColumns = 6;
static const CGFloat kGridItemHeight = 44;
static const CGFloat kSwatchSize = 32;

// A symbol the running iOS doesn't have is left out.
static NSArray<NSString *> *ApolloSavedCategorySymbols(void) {
    static NSArray<NSString *> *symbols;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray<NSString *> *all = @[
            @"bookmark.fill", @"star.fill", @"heart.fill", @"flag.fill", @"tag.fill", @"pin.fill",
            @"crown.fill", @"trophy.fill", @"medal.fill", @"bell.fill", @"exclamationmark.triangle.fill", @"hand.thumbsup.fill",
            @"folder.fill", @"tray.full.fill", @"archivebox.fill", @"clock.fill", @"calendar", @"checkmark.circle.fill",
            @"paperclip", @"envelope.fill", @"phone.fill", @"megaphone.fill", @"hourglass", @"key.fill",
            @"book.fill", @"books.vertical.fill", @"newspaper.fill", @"doc.text.fill", @"graduationcap.fill", @"pencil",
            @"lightbulb.fill", @"questionmark.circle.fill", @"quote.bubble.fill", @"face.smiling.fill", @"theatermasks.fill", @"flame.fill",
            @"atom", @"testtube.2", @"brain.head.profile", @"function", @"percent", @"ruler.fill",
            @"gamecontroller.fill", @"tv.fill", @"film.fill", @"music.note", @"headphones", @"camera.fill",
            @"puzzlepiece.fill", @"dice.fill", @"suit.spade.fill", @"ticket.fill", @"guitars.fill", @"mic.fill",
            @"play.rectangle.fill", @"video.fill", @"pianokeys", @"party.popper.fill", @"balloon.fill", @"wand.and.stars",
            @"photo.fill", @"paintbrush.fill", @"paintpalette.fill", @"scissors", @"hammer.fill", @"wrench.fill",
            @"desktopcomputer", @"iphone", @"keyboard", @"terminal.fill", @"cpu", @"gearshape.fill",
            @"chevron.left.forwardslash.chevron.right", @"server.rack", @"externaldrive.fill", @"wifi", @"printer.fill", @"cube.fill",
            @"house.fill", @"bed.double.fill", @"fork.knife", @"cup.and.saucer.fill", @"cart.fill", @"bag.fill",
            @"sofa.fill", @"lamp.desk.fill", @"carrot.fill", @"birthday.cake.fill", @"wineglass.fill", @"takeoutbag.and.cup.and.straw.fill",
            @"tshirt.fill", @"shoe.fill", @"eyeglasses", @"comb.fill", @"umbrella.fill", @"shippingbox.fill",
            @"gift.fill", @"creditcard.fill", @"dollarsign.circle.fill", @"chart.bar.fill", @"briefcase.fill", @"building.2.fill",
            @"banknote.fill", @"chart.pie.fill", @"chart.line.uptrend.xyaxis", @"building.columns.fill", @"shield.fill", @"binoculars.fill",
            @"car.fill", @"bicycle", @"airplane", @"map.fill", @"globe", @"leaf.fill",
            @"tram.fill", @"ferry.fill", @"fuelpump.fill", @"suitcase.fill", @"tent.fill", @"mountain.2.fill",
            @"pawprint.fill", @"sun.max.fill", @"moon.fill", @"bolt.fill", @"figure.walk", @"sportscourt.fill",
            @"dog.fill", @"cat.fill", @"bird.fill", @"fish.fill", @"tortoise.fill", @"ladybug.fill",
            @"tree.fill", @"drop.fill", @"cloud.fill", @"snowflake", @"dumbbell.fill", @"soccerball",
            @"cross.case.fill", @"person.2.fill", @"lock.fill", @"eye.fill", @"sparkles", @"link",
        ];
        symbols = [all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *name, __unused NSDictionary *bindings) {
            return [UIImage systemImageNamed:name] != nil;
        }]];
    });
    return symbols;
}

// Apollo's green first, then the automatic colors.
static NSArray<NSString *> *ApolloSavedCategorySwatches(void) {
    return [@[ ApolloSavedCategoryApolloGreenHex ] arrayByAddingObjectsFromArray:ApolloSavedCategoryStore.paletteColorHexes];
}

@interface ApolloSavedCategoryEditViewController () <UITextFieldDelegate>
@end

@implementation ApolloSavedCategoryEditViewController {
    NSString *_category; // nil while adding
    NSString *_name;
    NSString *_colorHex;
    NSString *_symbolName;
    BOOL _showsSymbol;

    // Built once and kept, so a pick restyles them in place and the keyboard stays up.
    UITableViewCell *_nameCell;
    UITableViewCell *_colorCell;
    UITableViewCell *_symbolCell;
    UIImageView *_iconView;
    UITextField *_nameField;
    NSArray<UIButton *> *_colorButtons;
    UIColorWell *_colorWell;
    NSArray<UIButton *> *_symbolButtons;
}

- (instancetype)initWithCategory:(NSString *)category {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _category = [category copy];
        _name = _category ?: @"";
        _colorHex = (category ? [ApolloSavedCategoryStore colorHexForCategory:category] : nil)
            ?: [ApolloSavedCategoryStore suggestedColorHex];
        _symbolName = category ? [ApolloSavedCategoryStore symbolNameForCategory:category]
                               : ApolloSavedCategoryDefaultSymbol;
        _showsSymbol = !category || [ApolloSavedCategoryStore showsSymbolForCategory:category];
    }
    return self;
}

- (void)viewDidLoad {
    [self buildCells];
    [super viewDidLoad];
    self.title = _category ? @"Edit Category" : @"New Saved Category";
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancelTapped)];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:@selector(saveTapped)];
    [self refresh];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!_category && _name.length == 0) [_nameField becomeFirstResponder];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self refresh]; // the icon tile is drawn for light or dark
}

#pragma mark - Form

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak __typeof(self) weakSelf = self;
    ApolloSettingsRow *(^row)(NSString *, UITableViewCell *) = ^(NSString *rowID, UITableViewCell *cell) {
        return [ApolloSettingsRow customRowWithID:rowID cell:^UITableViewCell *(__unused UITableView *table, __unused ApolloSettingsRow *r) {
            return cell;
        } onSelect:nil];
    };
    ApolloSettingsRow *showsSymbolRow = [ApolloSettingsRow switchRowWithID:@"shows-symbol" title:@"Show on Saved Items" isOn:^BOOL{
        __typeof(self) self = weakSelf;
        return self && self->_showsSymbol;
    } onToggle:^(UISwitch *sender) {
        __typeof(self) self = weakSelf;
        if (!self) return;
        self->_showsSymbol = sender.isOn;
        [self refreshSaveButton];
    }];
    NSMutableArray<ApolloSettingsSection *> *sections = [@[
        [ApolloSettingsSection sectionWithTitle:nil footer:nil rows:@[ row(@"name", _nameCell) ]],
        [ApolloSettingsSection sectionWithTitle:@"Color" footer:nil rows:@[ row(@"color", _colorCell) ]],
        [ApolloSettingsSection sectionWithTitle:@"Symbol" footer:nil rows:@[ showsSymbolRow, row(@"symbol", _symbolCell) ]],
    ] mutableCopy];
    if (_category) {
        ApolloSettingsRow *deleteRow = [ApolloSettingsRow customRowWithID:@"delete" cell:^UITableViewCell *(__unused UITableView *table, __unused ApolloSettingsRow *r) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.textLabel.text = @"Delete Category";
            cell.textLabel.textColor = UIColor.systemRedColor;
            cell.accessibilityTraits |= UIAccessibilityTraitButton;
            return cell;
        } onSelect:^{
            [weakSelf confirmDelete];
        }];
        [sections addObject:[ApolloSettingsSection sectionWithTitle:nil footer:nil rows:@[ deleteRow ]]];
    }
    return sections;
}

#pragma mark - Cells

static UITableViewCell *ApolloSavedCategoryCell(UIView *content) {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:content];
    // Just under required: the table first measures a cell at a placeholder height.
    NSLayoutConstraint *bottom = [content.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10];
    bottom.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
        [content.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:12],
        [content.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-12],
        bottom,
    ]];
    return cell;
}

// Each item is centered in one of kGridColumns equal columns.
static UIView *ApolloSavedCategoryGrid(NSArray<UIView *> *items) {
    UIStackView *grid = [[UIStackView alloc] init];
    grid.axis = UILayoutConstraintAxisVertical;
    for (NSUInteger start = 0; start < items.count; start += kGridColumns) {
        UIStackView *line = [[UIStackView alloc] init];
        line.distribution = UIStackViewDistributionFillEqually;
        for (NSUInteger i = start; i < start + kGridColumns; i++) {
            UIView *slot = [[UIView alloc] init];
            [slot.heightAnchor constraintEqualToConstant:kGridItemHeight].active = YES;
            if (i < items.count) {
                UIView *item = items[i];
                item.translatesAutoresizingMaskIntoConstraints = NO;
                [slot addSubview:item];
                [NSLayoutConstraint activateConstraints:@[
                    [item.centerXAnchor constraintEqualToAnchor:slot.centerXAnchor],
                    [item.centerYAnchor constraintEqualToAnchor:slot.centerYAnchor],
                ]];
            }
            [line addArrangedSubview:slot];
        }
        [grid addArrangedSubview:line];
    }
    return grid;
}

- (UIButton *)gridButtonOfSize:(CGFloat)size cornerRadius:(CGFloat)radius action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.layer.cornerRadius = radius;
    button.layer.cornerCurve = kCACornerCurveContinuous;
    [button.widthAnchor constraintEqualToConstant:size].active = YES;
    [button.heightAnchor constraintEqualToConstant:size].active = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)buildCells {
    _iconView = [[UIImageView alloc] init];
    [_iconView setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _nameField = [[UITextField alloc] init];
    _nameField.text = _name;
    _nameField.placeholder = @"Category Name";
    _nameField.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _nameField.adjustsFontForContentSizeCategory = YES;
    _nameField.autocapitalizationType = UITextAutocapitalizationTypeWords;
    _nameField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _nameField.returnKeyType = UIReturnKeyDone;
    _nameField.delegate = self;
    [_nameField addTarget:self action:@selector(nameChanged) forControlEvents:UIControlEventEditingChanged];
    [_nameField.heightAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
    UIStackView *nameLine = [[UIStackView alloc] initWithArrangedSubviews:@[ _iconView, _nameField ]];
    nameLine.alignment = UIStackViewAlignmentCenter;
    nameLine.spacing = 12;
    _nameCell = ApolloSavedCategoryCell(nameLine);

    NSMutableArray<UIButton *> *colorButtons = [NSMutableArray array];
    for (NSString *hex in ApolloSavedCategorySwatches()) {
        UIColor *color = ApolloColorFromHexString(hex);
        UIButton *button = [self gridButtonOfSize:kSwatchSize cornerRadius:kSwatchSize / 2 action:@selector(colorTapped:)];
        button.backgroundColor = color;
        button.tintColor = ApolloColorIsLight(color) ? UIColor.blackColor : UIColor.whiteColor;
        button.accessibilityLabel = color.accessibilityName;
        [colorButtons addObject:button];
    }
    _colorButtons = colorButtons;
    _colorWell = [[UIColorWell alloc] init];
    _colorWell.supportsAlpha = NO;
    _colorWell.title = @"Custom Color";
    _colorWell.accessibilityLabel = @"Custom Color";
    [_colorWell addTarget:self action:@selector(customColorChanged) forControlEvents:UIControlEventValueChanged];
    _colorCell = ApolloSavedCategoryCell(ApolloSavedCategoryGrid([colorButtons arrayByAddingObject:(id)_colorWell]));

    NSMutableArray<UIButton *> *symbolButtons = [NSMutableArray array];
    UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithPointSize:19];
    for (NSString *name in ApolloSavedCategorySymbols()) {
        UIImage *image = [UIImage systemImageNamed:name withConfiguration:size];
        UIButton *button = [self gridButtonOfSize:40 cornerRadius:10 action:@selector(symbolTapped:)];
        [button setImage:image forState:UIControlStateNormal];
        button.accessibilityLabel = image.accessibilityLabel ?: [name stringByReplacingOccurrencesOfString:@"." withString:@" "];
        [symbolButtons addObject:button];
    }
    _symbolButtons = symbolButtons;
    _symbolCell = ApolloSavedCategoryCell(ApolloSavedCategoryGrid(symbolButtons));
}

static void ApolloSavedCategorySetSelected(UIButton *button, BOOL selected) {
    button.accessibilityTraits = UIAccessibilityTraitButton | (selected ? UIAccessibilityTraitSelected : 0);
}

- (void)refresh {
    UIColor *color = ApolloColorFromHexString(_colorHex) ?: UIColor.systemGrayColor;
    _iconView.image = ApolloSettingsIconTileImage(_symbolName, color, self.traitCollection);

    NSArray<NSString *> *palette = ApolloSavedCategorySwatches();
    UIImage *check = [UIImage systemImageNamed:@"checkmark"
                             withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightBold]];
    [_colorButtons enumerateObjectsUsingBlock:^(UIButton *button, NSUInteger i, __unused BOOL *stop) {
        BOOL selected = [palette[i] isEqualToString:self->_colorHex];
        [button setImage:selected ? check : nil forState:UIControlStateNormal];
        ApolloSavedCategorySetSelected(button, selected);
    }];
    // The well shows a color only when it isn't one of the swatches.
    _colorWell.selectedColor = [palette containsObject:_colorHex] ? nil : color;

    NSArray<NSString *> *symbols = ApolloSavedCategorySymbols();
    UIColor *onColor = ApolloColorIsLight(color) ? UIColor.blackColor : UIColor.whiteColor;
    [_symbolButtons enumerateObjectsUsingBlock:^(UIButton *button, NSUInteger i, __unused BOOL *stop) {
        BOOL selected = [symbols[i] isEqualToString:self->_symbolName];
        button.backgroundColor = selected ? color : UIColor.clearColor;
        button.tintColor = selected ? onColor : UIColor.secondaryLabelColor;
        ApolloSavedCategorySetSelected(button, selected);
    }];
    [self refreshSaveButton];
}

#pragma mark - Editing

- (NSString *)trimmedName {
    return [_name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

- (BOOL)hasChanges {
    if (!_category) return self.trimmedName.length > 0;
    return ![self.trimmedName isEqualToString:_category] ||
        ![_colorHex isEqualToString:[ApolloSavedCategoryStore colorHexForCategory:_category]] ||
        ![_symbolName isEqualToString:[ApolloSavedCategoryStore symbolNameForCategory:_category]] ||
        _showsSymbol != [ApolloSavedCategoryStore showsSymbolForCategory:_category];
}

- (void)refreshSaveButton {
    NSString *name = self.trimmedName;
    BOOL changed = [self hasChanges];
    self.navigationItem.rightBarButtonItem.enabled = changed && (name.length >= 3 || [name isEqualToString:_category]);
    self.modalInPresentation = changed; // a swipe down shouldn't throw edits away
}

- (void)nameChanged {
    _name = _nameField.text ?: @"";
    [self refreshSaveButton];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)colorTapped:(UIButton *)button {
    _colorHex = ApolloSavedCategorySwatches()[[_colorButtons indexOfObjectIdenticalTo:button]];
    [self refresh];
}

- (void)customColorChanged {
    NSString *hex = _colorWell.selectedColor ? ApolloHexStringFromColor(_colorWell.selectedColor) : nil;
    if (!hex) return;
    _colorHex = hex;
    [self refresh];
}

- (void)symbolTapped:(UIButton *)button {
    _symbolName = ApolloSavedCategorySymbols()[[_symbolButtons indexOfObjectIdenticalTo:button]];
    [self refresh];
}

- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)saveTapped {
    NSString *name = self.trimmedName;
    if ([ApolloSavedCategoryStore isNameTaken:name exceptByCategory:_category]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Name Already Used"
            message:@"A saved category already exists with that name, please choose a unique name."
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    [ApolloSavedCategoryStore saveCategory:_category asName:name colorHex:_colorHex symbolName:_symbolName
                             showsSymbol:_showsSymbol addingItem:self.itemFullName];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)confirmDelete {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Delete Category"
        message:[NSString stringWithFormat:@"Are you sure you want to delete \"%@\"? Items saved to this category will not be deleted.", _category]
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        [ApolloSavedCategoryStore deleteCategory:self->_category];
        [self dismissViewControllerAnimated:YES completion:nil];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
