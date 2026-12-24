#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// One row of a list whose items can be reordered and hidden (Customize Action
// Menus, Customize Editor Toolbar): its icon, its title, and at the trailing
// edge a checkmark (checked = shown; tap the row to flip it) with the drag grip
// to its right. Both sit in one accessory view so UIKit keeps their native
// trailing placement; a list that never reorders drops the grip from it. A
// hidden item dims its icon and title and loses its checkmark but stays in the
// list, so it can be dragged and checked again any time.
@interface ApolloReorderItemCell : UITableViewCell
@property (nonatomic, copy) NSString *itemID;
@property (nonatomic, strong, readonly) UIImageView *checkmark;
@property (nonatomic, strong, readonly) UIImageView *grip;
@property (nonatomic) BOOL showsGrip;
@property (nonatomic) BOOL reservesGripSpace;
// The checkmark, icon and title for either state. Animatable. The caller marks
// a shown row for the theme's primary text (apollo_applyPrimaryTextColorToCell:).
- (void)showItemHidden:(BOOL)hidden accent:(UIColor *)accent;
// The row's height with its current content, for a screen that hands UIKit exact heights.
- (CGFloat)fittedHeightForWidth:(CGFloat)width;
@end

NS_ASSUME_NONNULL_END
