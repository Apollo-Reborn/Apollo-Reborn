// MARK: - Saved triangle in the category's color, with its symbol, and spoken
//
// Apollo marks a saved post or comment with a green triangle in the cell's
// bottom-right corner (savedIndicatorNode). For an item filed in a saved
// category it takes that category's color and shows its symbol, unless that is
// turned off for the category; an item in several takes the first one's, A-Z.
// An item in none keeps Apollo's green, which a category can be given too.
//
// Apollo tints the triangle with an imageModificationBlock, which it sets again
// on every theme change (0x100303ed0 large posts, 0x1007df8e4 compact ones)
// without a layout pass. So a colored node carries its tint, and the setter
// hook below swaps it in for whatever Apollo sets. Compact posts get a new node
// each time the post changes (0x1007dc9cc), which is why -layout looks it up.
//
// VoiceOver can't see the color, so where Apollo's label for the cell says
// "saved", it names the categories too, all of them: "saved in Games and Recipes".

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "ApolloCommon.h"
#import "ApolloSavedCategoryStore.h"
#import "ApolloSwiftRuntime.h"

@interface ASImageNode : NSObject
@property (nonatomic, copy) id imageModificationBlock;
- (void)setNeedsDisplay;
@end

// Texture passes the node's traits as a struct too large for registers, so by
// address. Apollo's block copies them from there (0x100679604).
typedef UIImage *(^ApolloSavedTintBlock)(UIImage *image, const void *traits);

@interface ApolloSavedIndicatorTint : NSObject
@property (atomic, copy) NSString *colorHex;
@property (atomic, copy) NSString *symbolName; // nil when only the color shows
@property (atomic, copy) ApolloSavedTintBlock apolloBlock; // Apollo's latest tint, put back when the item leaves its category
- (ApolloSavedTintBlock)block; // the tint to use in its place
@end

static char kSavedIndicatorTintKey;
// Every image node in the app passes the setter hook; stays NO until one is colored.
static BOOL sAnyIndicatorTinted = NO;
// Cells that have laid out, to recolor the ones on screen after a change. Main thread.
static NSHashTable *sSavedIndicatorCells;

// Draws the symbol in the triangle's right-angled corner, as large as fits
// under the slanted edge: a square there can be half as wide as the triangle.
static void ApolloSavedIndicatorDrawSymbol(NSString *symbolName, UIColor *color, CGSize triangle) {
    CGFloat side = MIN(triangle.width, triangle.height);
    CGFloat inset = side * 0.07;
    CGFloat box = side / 2 - inset * 0.5; // symbols leave their own corners empty, so a little over is fine
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:box
                                                                                         weight:UIImageSymbolWeightBold
                                                                                          scale:UIImageSymbolScaleSmall];
    UIImage *symbol = [[UIImage systemImageNamed:symbolName withConfiguration:config]
        imageWithTintColor:color renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (!symbol) return;
    CGFloat fit = MIN(box / symbol.size.width, box / symbol.size.height);
    CGSize size = CGSizeMake(symbol.size.width * fit, symbol.size.height * fit);
    [symbol drawInRect:CGRectMake(triangle.width - inset - (box + size.width) / 2,
                                  triangle.height - inset - (box + size.height) / 2, size.width, size.height)];
}

@implementation ApolloSavedIndicatorTint

- (ApolloSavedTintBlock)block {
    UIColor *color = ApolloColorFromHexString(self.colorHex);
    UIColor *symbolColor = ApolloColorIsLight(color) ? UIColor.blackColor : UIColor.whiteColor;
    NSString *symbolName = self.symbolName;
    // For Apollo's green, Apollo's own tint does the coloring.
    ApolloSavedTintBlock green = [self.colorHex isEqualToString:ApolloSavedCategoryApolloGreenHex] ? self.apolloBlock : (ApolloSavedTintBlock)nil;
    if (green && !symbolName) return green;

    // Drawn, not -imageWithTintColor:, because Texture displays the result's CGImage.
    return ^UIImage *(UIImage *image, const void *traits) {
        if (green) image = green(image, traits);
        if (!image || image.size.width <= 0 || image.size.height <= 0) return image;
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.scale = image.scale;
        format.opaque = NO;
        CGRect bounds = {CGPointZero, image.size};
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format];
        return [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
            [image drawInRect:bounds];
            if (!green) {
                [color setFill];
                UIRectFillUsingBlendMode(bounds, kCGBlendModeSourceIn);
            }
            if (symbolName) ApolloSavedIndicatorDrawSymbol(symbolName, symbolColor, image.size);
        }];
    };
}

@end

static void ApolloSavedIndicatorSetStyle(ASImageNode *node, NSString *hex, NSString *symbolName) {
    ApolloSavedIndicatorTint *tint = objc_getAssociatedObject(node, &kSavedIndicatorTintKey);
    if ((tint.colorHex == hex || [tint.colorHex isEqualToString:hex]) &&
        (tint.symbolName == symbolName || [tint.symbolName isEqualToString:symbolName])) return;

    UIColor *color = hex ? ApolloColorFromHexString(hex) : nil;
    if (!color) {
        if (!tint) return;
        objc_setAssociatedObject(node, &kSavedIndicatorTintKey, nil, OBJC_ASSOCIATION_RETAIN);
        node.imageModificationBlock = tint.apolloBlock;
    } else {
        ApolloSavedIndicatorTint *next = [ApolloSavedIndicatorTint new];
        next.colorHex = hex;
        next.symbolName = symbolName;
        next.apolloBlock = tint ? tint.apolloBlock : (ApolloSavedTintBlock)node.imageModificationBlock;
        sAnyIndicatorTinted = YES;
        objc_setAssociatedObject(node, &kSavedIndicatorTintKey, next, OBJC_ASSOCIATION_RETAIN);
        node.imageModificationBlock = next.apolloBlock; // the hook puts -block in its place
    }
    [node setNeedsDisplay];
}

// nil for an item that isn't saved.
static NSString *ApolloSavedIndicatorFullName(id cell) {
    id item = ApolloObjectIvar(cell, "link") ?: ApolloObjectIvar(cell, "comment");
    // Unsaving leaves an item listed in its category, so ask the item itself.
    BOOL saved = [item respondsToSelector:@selector(saved)] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(item, @selector(saved));
    return saved ? ApolloSendObject(item, @selector(fullName)) : nil;
}

// Apollo ends a post's label with ", saved" (0x100304b40). In a comment's the
// comment's own text comes after it (0x100505c18), so there it's the first one.
static NSString *ApolloSavedIndicatorSpokenLabel(id cell, NSString *label, NSStringCompareOptions options) {
    NSRange said = label ? [label rangeOfString:@", saved" options:options] : NSMakeRange(NSNotFound, 0);
    if (said.location == NSNotFound) return label;
    NSString *names = [ApolloSavedCategoryStore spokenCategoriesForFullName:ApolloSavedIndicatorFullName(cell)];
    if (!names) return label;
    return [label stringByReplacingCharactersInRange:said withString:[@", saved in " stringByAppendingString:names]];
}

static void ApolloSavedIndicatorUpdateCell(id cell) {
    ASImageNode *node = ApolloObjectIvar(cell, "savedIndicatorNode");
    if (![node respondsToSelector:@selector(setImageModificationBlock:)]) return;
    NSString *category = [ApolloSavedCategoryStore categoriesForFullName:ApolloSavedIndicatorFullName(cell)].firstObject;
    BOOL showsSymbol = category && [ApolloSavedCategoryStore showsSymbolForCategory:category];
    ApolloSavedIndicatorSetStyle(node, category ? [ApolloSavedCategoryStore colorHexForCategory:category] : nil,
                                 showsSymbol ? [ApolloSavedCategoryStore symbolNameForCategory:category] : nil);
}

static void ApolloSavedIndicatorCellDidLayout(id cell) {
    if (![NSThread isMainThread]) return;
    [sSavedIndicatorCells addObject:cell];
    ApolloSavedIndicatorUpdateCell(cell);
}

%hook ASImageNode
- (void)setImageModificationBlock:(id)block {
    ApolloSavedIndicatorTint *tint = sAnyIndicatorTinted ? objc_getAssociatedObject(self, &kSavedIndicatorTintKey) : nil;
    if (!tint) {
        %orig;
        return;
    }
    tint.apolloBlock = block;
    %orig(tint.block);
}
%end

%hook _TtC6Apollo17LargePostCellNode
- (void)layout {
    %orig;
    ApolloSavedIndicatorCellDidLayout(self);
}
- (NSString *)accessibilityLabel {
    return ApolloSavedIndicatorSpokenLabel(self, %orig, NSBackwardsSearch | NSAnchoredSearch);
}
%end

%hook _TtC6Apollo19CompactPostCellNode
- (void)layout {
    %orig;
    ApolloSavedIndicatorCellDidLayout(self);
}
- (NSString *)accessibilityLabel {
    return ApolloSavedIndicatorSpokenLabel(self, %orig, NSBackwardsSearch | NSAnchoredSearch);
}
%end

%hook _TtC6Apollo15CommentCellNode
- (void)layout {
    %orig;
    ApolloSavedIndicatorCellDidLayout(self);
}
- (NSString *)accessibilityLabel {
    return ApolloSavedIndicatorSpokenLabel(self, %orig, NSLiteralSearch);
}
%end

%ctor {
    sSavedIndicatorCells = [NSHashTable weakObjectsHashTable];
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloSavedCategoriesChangedNotification
                                                      object:nil
                                                       queue:nil
                                                  usingBlock:^(__unused NSNotification *note) {
        NSArray *cells = sSavedIndicatorCells.allObjects;
        for (id cell in cells) ApolloSavedIndicatorUpdateCell(cell);
        ApolloLog(@"[SavedCategories] recolored for %lu loaded cell(s)", (unsigned long)cells.count);
    }];
    ApolloLog(@"[SavedCategories] triangle color hook installed");
}
