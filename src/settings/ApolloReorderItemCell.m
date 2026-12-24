#import "ApolloReorderItemCell.h"

static const CGFloat kApolloReorderCellCheckmarkWidth = 22.0;
static const CGFloat kApolloReorderCellGripWidth = 24.0;
static const CGFloat kApolloReorderCellAccessoryGap = 14.0;
static const CGFloat kApolloReorderCellAccessoryHeight = 28.0;

@implementation ApolloReorderItemCell {
    UIView *_accessory;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    self.detailTextLabel.font = [UIFont systemFontOfSize:12.0];
    UIImageSymbolConfiguration *checkConfiguration =
        [UIImageSymbolConfiguration configurationWithPointSize:17.0 weight:UIImageSymbolWeightSemibold];
    _checkmark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark" withConfiguration:checkConfiguration]];
    _checkmark.contentMode = UIViewContentModeCenter;
    UIImageSymbolConfiguration *gripConfiguration =
        [UIImageSymbolConfiguration configurationWithPointSize:15.0 weight:UIImageSymbolWeightMedium];
    _grip = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"line.horizontal.3" withConfiguration:gripConfiguration]];
    _grip.tintColor = UIColor.tertiaryLabelColor;
    _grip.contentMode = UIViewContentModeCenter;
    _accessory = [[UIView alloc] initWithFrame:CGRectZero];
    [_accessory addSubview:_checkmark];
    [_accessory addSubview:_grip];
    self.accessoryView = _accessory;
    _showsGrip = YES;
    _reservesGripSpace = NO;
    [self layoutAccessory];
    self.imageView.contentMode = UIViewContentModeCenter;
    self.textLabel.numberOfLines = 1;
    self.textLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    return self;
}

- (void)setShowsGrip:(BOOL)showsGrip {
    if (_showsGrip == showsGrip) return;
    _showsGrip = showsGrip;
    [self layoutAccessory];
}

- (void)setReservesGripSpace:(BOOL)reservesGripSpace {
    if (_reservesGripSpace == reservesGripSpace) return;
    _reservesGripSpace = reservesGripSpace;
    [self layoutAccessory];
}

// The accessory view's bounds drive UIKit's trailing placement, so it is
// sized here (never from layoutSubviews) whenever the grip or its reserved
// space changes.
- (void)layoutAccessory {
    BOOL hasGripSlot = self.showsGrip || self.reservesGripSpace;
    CGFloat width = kApolloReorderCellCheckmarkWidth + (hasGripSlot ? kApolloReorderCellAccessoryGap + kApolloReorderCellGripWidth : 0.0);
    _accessory.bounds = CGRectMake(0.0, 0.0, width, kApolloReorderCellAccessoryHeight);
    self.checkmark.frame = CGRectMake(0.0, 0.0, kApolloReorderCellCheckmarkWidth, kApolloReorderCellAccessoryHeight);
    self.grip.frame = CGRectMake(width - kApolloReorderCellGripWidth, 0.0, kApolloReorderCellGripWidth, kApolloReorderCellAccessoryHeight);
    self.grip.hidden = !self.showsGrip;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect content = self.contentView.bounds;
    // Apollo's option-* art is a mixed bag of shapes; a fixed 28pt box keeps
    // every title on the same column.
    CGRect imageFrame = self.imageView.frame;
    imageFrame.size = CGSizeMake(28.0, 28.0);
    imageFrame.origin.y = round((CGRectGetHeight(content) - 28.0) / 2.0);
    self.imageView.frame = imageFrame;
    // UIKit already keeps the content area clear of the accessory view.
    CGRect textFrame = self.textLabel.frame;
    textFrame.origin.x = CGRectGetMaxX(imageFrame) + 12.0;
    textFrame.size.width = MAX(0.0, CGRectGetMaxX(content) - 8.0 - CGRectGetMinX(textFrame));
    self.textLabel.frame = textFrame;
    CGRect detailFrame = self.detailTextLabel.frame;
    detailFrame.origin.x = textFrame.origin.x;
    self.detailTextLabel.frame = detailFrame;
    // The theme pass tints every image view in the cell with the accent; the
    // grip is chrome, not content (the checkmark IS accent-coloured).
    self.grip.tintColor = UIColor.tertiaryLabelColor;
}

- (CGFloat)fittedHeightForWidth:(CGFloat)width {
    self.bounds = CGRectMake(0.0, 0.0, width, 100.0);
    [self setNeedsLayout];
    [self layoutIfNeeded];
    return ceil([self systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                    withHorizontalFittingPriority:UILayoutPriorityRequired
                          verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height);
}

- (void)showItemHidden:(BOOL)hidden accent:(UIColor *)accent {
    self.checkmark.tintColor = accent;
    self.checkmark.alpha = hidden ? 0.0 : 1.0;
    // Reuse pool: set BOTH states explicitly. A hidden row's label is disabled
    // (the theme pass leaves disabled labels alone, so the dim survives it);
    // a shown row is re-enabled and reset to the plain label colour.
    // The theme pass sets every icon's tint back to the accent, so a hidden
    // row's grey comes from the adjustment mode, not the tint.
    self.imageView.tintColor = accent;
    self.imageView.tintAdjustmentMode = hidden ? UIViewTintAdjustmentModeDimmed : UIViewTintAdjustmentModeAutomatic;
    self.imageView.alpha = hidden ? 0.5 : 1.0;
    self.textLabel.enabled = !hidden;
    self.textLabel.textColor = hidden ? UIColor.secondaryLabelColor : UIColor.labelColor;
    self.textLabel.alpha = 1.0;
}

@end
