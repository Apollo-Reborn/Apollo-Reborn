#import <Foundation/Foundation.h>
#import "ApolloEditorToolbarLayout.h"
#import "UserDefaultConstants.h"

static int sFailures = 0;

#define CHECK(cond, ...) do { \
    if (!(cond)) { sFailures++; fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, [NSString stringWithFormat:__VA_ARGS__].UTF8String); } \
} while (0)

static NSArray<NSString *> *IDs(NSString *joined) {
    return joined.length ? [joined componentsSeparatedByString:@" "] : @[];
}

static NSString *Join(NSArray<NSString *> *ids) {
    return [ids componentsJoinedByString:@" "];
}

static NSDictionary *Stored(void) {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:UDKeyEditorToolbarLayout];
}

static void Store(NSDictionary *layout) {
    [NSUserDefaults.standardUserDefaults setObject:layout forKey:UDKeyEditorToolbarLayout];
}

static NSString *const kRow = @"photo gif link bold italic subreddit user translate";
static NSString *const kMenu = @"preview superscript quote spoiler strikethrough header unordered-list ordered-list horizontal-line code text-faces spongetext";

static NSArray<NSString *> *All(void) {
    return IDs([NSString stringWithFormat:@"%@ %@", kRow, kMenu]);
}

static void CheckSplit(NSArray<NSString *> *offered, NSUInteger slots, NSString *row, NSString *menu, NSString *what) {
    NSArray *gotRow = nil, *gotMenu = nil;
    ApolloEditorToolbarSplit(offered, slots, &gotRow, &gotMenu);
    CHECK([Join(gotRow) isEqualToString:row], @"%@ row: %@", what, Join(gotRow));
    CHECK([Join(gotMenu) isEqualToString:menu], @"%@ menu: %@", what, Join(gotMenu));
}

static void TestDefaults(void) {
    ApolloEditorToolbarReset();
    CHECK(!Stored(), @"nothing saved by default");
    CHECK(!ApolloEditorToolbarIsCustomized(), @"default isn't customized");
    CHECK([ApolloEditorToolbarOrder() isEqualToArray:All()], @"default order: %@", Join(ApolloEditorToolbarOrder()));
    CHECK([ApolloEditorToolbarArrange(All()) isEqualToArray:All()], @"default arrange changes nothing");
    CheckSplit(All(), 9, kRow, kMenu, @"default");
    NSMutableSet *kinds = [NSMutableSet set];
    for (ApolloEditorToolbarItem *item in ApolloEditorToolbarCatalog()) {
        CHECK(ApolloEditorToolbarItemWithID(item.itemID) == item, @"%@ is unique", item.itemID);
        if (item.actionKind == NSNotFound) continue;
        CHECK(![kinds containsObject:@(item.actionKind)], @"kind %lu is unique", (unsigned long)item.actionKind);
        [kinds addObject:@(item.actionKind)];
        CHECK([ApolloEditorToolbarItemIDForActionKind(item.actionKind) isEqualToString:item.itemID], @"%@ by kind", item.itemID);
        CHECK(ApolloEditorToolbarItemIsInMenu(item.itemID), @"%@ starts in the menu", item.itemID);
    }
    CHECK(ApolloEditorToolbarItemIDForActionKind(NSNotFound) == nil, @"a row button has no kind");
}

static void TestHide(void) {
    ApolloEditorToolbarReset();
    ApolloEditorToolbarSetItemHidden(@"photo", YES);
    ApolloEditorToolbarSetItemHidden(@"quote", YES);
    CHECK(ApolloEditorToolbarIsCustomized() && ApolloEditorToolbarHasHiddenItems() && !ApolloEditorToolbarHasCustomOrder(), @"only hidden");
    CHECK(([Stored() isEqualToDictionary:@{ @"hidden": @[ @"photo", @"quote" ] }]), @"only the hidden list is saved: %@", Stored());
    CHECK([Join(ApolloEditorToolbarArrange(IDs(@"photo gif link quote code"))) isEqualToString:@"gif link code"], @"hidden ones drop out");
    // A freed slot isn't filled from the menu.
    CheckSplit(All(), 9, @"gif link bold italic subreddit user translate",
               [kMenu stringByReplacingOccurrencesOfString:@"quote " withString:@""], @"hidden");
    ApolloEditorToolbarSetItemHidden(@"photo", NO);
    ApolloEditorToolbarSetItemHidden(@"quote", NO);
    ApolloEditorToolbarSetItemHidden(@"nonsense", YES);
    CHECK(!Stored(), @"showing everything again saves nothing: %@", Stored());

    for (NSString *itemID in All()) ApolloEditorToolbarSetItemHidden(itemID, YES);
    CHECK(ApolloEditorToolbarArrange(All()).count == 0, @"everything can be hidden");
    CheckSplit(All(), 8, @"", @"", @"all hidden");
}

static void TestOrder(void) {
    ApolloEditorToolbarReset();
    NSMutableArray *order = [All() mutableCopy];
    [order removeObject:@"quote"];
    [order insertObject:@"quote" atIndex:0];
    ApolloEditorToolbarSetOrder(order);
    CHECK(ApolloEditorToolbarHasCustomOrder() && !ApolloEditorToolbarHasHiddenItems(), @"only order");
    CHECK([Join(ApolloEditorToolbarArrange(IDs(@"photo bold quote code"))) isEqualToString:@"quote photo bold code"], @"saved order");
    CHECK(Stored()[@"menu"] == nil, @"reordering on glass moves nothing out of the menu");
    // Classic keeps Quote in the menu, now first there.
    CheckSplit(All(), 9, kRow, [@"quote " stringByAppendingString:[kMenu stringByReplacingOccurrencesOfString:@"quote " withString:@""]], @"glass order on classic");
    ApolloEditorToolbarSetOrder(All());
    CHECK(!Stored(), @"back to the default order saves nothing: %@", Stored());

    ApolloEditorToolbarSetOrder(IDs(@"code code nonsense bold"));
    CHECK([[NSSet setWithArray:ApolloEditorToolbarOrder()] isEqualToSet:[NSSet setWithArray:All()]] &&
          ApolloEditorToolbarOrder().count == All().count, @"a partial order still has every button once: %@", Join(ApolloEditorToolbarOrder()));
}

static void TestPlaces(void) {
    ApolloEditorToolbarReset();
    ApolloEditorToolbarSetRowAndMenu(IDs(@"quote bold"), IDs(@"photo gif link italic subreddit user translate preview superscript spoiler strikethrough header unordered-list ordered-list horizontal-line code text-faces spongetext"));
    CheckSplit(All(), 8, @"quote bold", @"photo gif link italic subreddit user translate preview superscript spoiler strikethrough header unordered-list ordered-list horizontal-line code text-faces spongetext", @"moved both ways");
    CHECK(!ApolloEditorToolbarItemIsInMenu(@"quote") && ApolloEditorToolbarItemIsInMenu(@"photo"), @"places");
    // Reordering on glass afterwards keeps the places.
    NSMutableArray *order = [ApolloEditorToolbarOrder() mutableCopy];
    [order removeObject:@"bold"];
    [order insertObject:@"bold" atIndex:0];
    ApolloEditorToolbarSetOrder(order);
    CheckSplit(IDs(@"photo bold quote"), 8, @"bold quote", @"photo", @"glass reorder keeps places");

    ApolloEditorToolbarSetItemHidden(@"photo", YES);
    ApolloEditorToolbarResetOrder();
    CHECK(([Stored() isEqualToDictionary:@{ @"hidden": @[ @"photo" ] }]), @"resetting the order keeps hidden buttons: %@", Stored());
    ApolloEditorToolbarSetRowAndMenu(IDs(kRow), IDs(kMenu));
    CHECK(!ApolloEditorToolbarHasCustomOrder(), @"dragging everything back is the default");

    // Everything in the row, nothing in the menu, and it all fits.
    ApolloEditorToolbarReset();
    ApolloEditorToolbarSetRowAndMenu(All(), @[]);
    CheckSplit(All(), 40, Join(All()), @"", @"all in the row");
}

static void TestOverflow(void) {
    ApolloEditorToolbarReset();
    ApolloEditorToolbarSetRowAndMenu(All(), @[]);
    // 10 slots: 9 buttons and •••.
    CheckSplit(All(), 10, Join([All() subarrayWithRange:NSMakeRange(0, 9)]), Join([All() subarrayWithRange:NSMakeRange(9, 11)]), @"overflow");
    // Exactly as many as fit needs no •••.
    CheckSplit(IDs(@"photo gif link"), 3, @"photo gif link", @"", @"exact fit");
    CheckSplit(IDs(@"photo gif link bold"), 3, @"photo gif", @"link bold", @"one too many costs a slot for •••");
    ApolloEditorToolbarReset();
    CheckSplit(All(), 6, @"photo gif link bold italic", [@"subreddit user translate " stringByAppendingString:kMenu], @"overflow leads the menu");
    CheckSplit(All(), 0, @"", Join(All()), @"no room at all");
}

static void TestUnknown(void) {
    // A button another feature adds to the row, offered after User.
    NSArray *offered = IDs(@"photo gif link bold italic subreddit user added preview quote");
    ApolloEditorToolbarReset();
    CHECK([ApolloEditorToolbarArrange(offered) isEqualToArray:offered], @"default keeps it in place");
    ApolloEditorToolbarSetRowAndMenu(IDs(@"user photo"), IDs(@"gif link bold italic subreddit preview quote"));
    CHECK([Join(ApolloEditorToolbarArrange(offered)) hasPrefix:@"user added photo"], @"it follows User: %@", Join(ApolloEditorToolbarArrange(offered)));
    CheckSplit(offered, 2, @"added", @"user photo gif link bold italic subreddit preview quote", @"it never leaves the row");
    ApolloEditorToolbarSetItemHidden(@"user", YES);
    CHECK([ApolloEditorToolbarArrange(offered) containsObject:@"added"], @"it can't be hidden with its neighbour");
}

static void SetTranslateSwitch(BOOL on) {
    if (on) [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"ComposerTranslateButton"];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:@"ComposerTranslateButton"];
}

// Translate is only listed while the editor has the button.
static void TestTranslate(void) {
    ApolloEditorToolbarReset();
    SetTranslateSwitch(YES);
    CHECK([ApolloEditorToolbarOfferedItemIDs() isEqualToArray:All()], @"offered with its switch on");
    NSMutableArray *order = [All() mutableCopy];
    [order removeObject:@"translate"];
    NSArray *others = [order copy];
    [order insertObject:@"translate" atIndex:3];
    ApolloEditorToolbarSetRowAndMenu([order subarrayWithRange:NSMakeRange(0, 8)], [order subarrayWithRange:NSMakeRange(8, 12)]);
    ApolloEditorToolbarSetItemHidden(@"translate", YES);

    SetTranslateSwitch(NO);
    CHECK([ApolloEditorToolbarOfferedItemIDs() isEqualToArray:others], @"not offered with it off");
    CheckSplit(ApolloEditorToolbarOfferedItemIDs(), 9, Join([others subarrayWithRange:NSMakeRange(0, 7)]), kMenu, @"without it");
    // The settings screen moves what it lists; Translate keeps its place.
    NSMutableArray *row = [[others subarrayWithRange:NSMakeRange(0, 7)] mutableCopy];
    [row removeObject:@"photo"];
    [row addObject:@"photo"];
    ApolloEditorToolbarSetRowAndMenu(row, IDs(kMenu));
    CHECK([Join(ApolloEditorToolbarOrder()) hasPrefix:@"gif link translate bold"], @"still after Link: %@", Join(ApolloEditorToolbarOrder()));
    ApolloEditorToolbarSetOrder(others);
    CHECK([Join(ApolloEditorToolbarOrder()) hasPrefix:@"photo gif link translate bold"], @"on glass too: %@", Join(ApolloEditorToolbarOrder()));
    CHECK(ApolloEditorToolbarItemIsHidden(@"translate"), @"and stays hidden");
    ApolloEditorToolbarSetItemHidden(@"translate", NO);

    // One dragged to the menu comes back there.
    ApolloEditorToolbarReset();
    NSArray *menu = [@[ @"translate" ] arrayByAddingObjectsFromArray:IDs(kMenu)];
    ApolloEditorToolbarSetRowAndMenu([others subarrayWithRange:NSMakeRange(0, 7)], menu);
    ApolloEditorToolbarSetRowAndMenu(row, IDs(kMenu));
    CHECK(ApolloEditorToolbarItemIsInMenu(@"translate"), @"still in the menu");
    ApolloEditorToolbarReset();
}

static void TestStoredOddities(void) {
    Store(@{ @"order": @[ @"bold", @"gone", @7, @"bold", @"photo" ], @"hidden": @[ @"gone", @"link" ], @"menu": @[ @"bold", @"gone" ] });
    CHECK(ApolloEditorToolbarOrder().count == All().count && [ApolloEditorToolbarOrder() indexOfObject:@"bold"] < [ApolloEditorToolbarOrder() indexOfObject:@"photo"],
          @"unknown and repeated IDs are ignored: %@", Join(ApolloEditorToolbarOrder()));
    CHECK(ApolloEditorToolbarItemIsHidden(@"link") && !ApolloEditorToolbarItemIsHidden(@"gone"), @"hidden list cleaned");
    // Buttons the saved order never knew take their default place.
    CHECK(ApolloEditorToolbarItemIsInMenu(@"bold") && !ApolloEditorToolbarItemIsInMenu(@"photo") &&
          !ApolloEditorToolbarItemIsInMenu(@"link") && ApolloEditorToolbarItemIsInMenu(@"quote"), @"places of unknown ones");
    [NSUserDefaults.standardUserDefaults setObject:@"broken" forKey:UDKeyEditorToolbarLayout];
    CHECK(!ApolloEditorToolbarIsCustomized() && [ApolloEditorToolbarOrder() isEqualToArray:All()], @"a broken value reads as the default");
    Store(@{ @"order": @5, @"hidden": @{}, @"menu": @"x" });
    CHECK(!ApolloEditorToolbarIsCustomized(), @"broken lists read as the default");
}

int main(void) {
    @autoreleasepool {
        TestDefaults();
        TestHide();
        TestOrder();
        TestPlaces();
        TestOverflow();
        TestUnknown();
        TestTranslate();
        TestStoredOddities();
        [NSUserDefaults.standardUserDefaults removeObjectForKey:UDKeyEditorToolbarLayout];
    }
    if (sFailures) {
        fprintf(stderr, "%d failure(s)\n", sFailures);
        return 1;
    }
    printf("editor toolbar layout tests passed\n");
    return 0;
}
