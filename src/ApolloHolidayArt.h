#import <UIKit/UIKit.h>

// The holiday art, drawn in code from the same SVG path data as the design
// board, so every size stays sharp. UIKit and CoreGraphics only, no hooks:
// safe from any thread (Texture draws its nodes off the main thread).

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// The Post Action Buttons.
typedef NS_ENUM(NSInteger, ApolloHolidayIcon) {
    ApolloHolidayIconUpvote,    // snow-capped tree
    ApolloHolidayIconDownvote,  // faceted ice arrow
    ApolloHolidayIconSave,      // star ribbon
    ApolloHolidayIconReply,     // Apollo's reply arrow, in candy cane stripes
    ApolloHolidayIconShare,     // arrow rising from a gift tray
    ApolloHolidayIconComments,  // snowy speech bubble with a sprig of holly
    ApolloHolidayIconCommentsNew,  // the bubble with a bite for Apollo's new comments dot
    ApolloHolidayIconMore,      // three snowballs, for •••
    ApolloHolidayIconClose,     // frosted white X
};

// Where the 24-unit art box goes so the icon's art fills a canvas of `canvas`
// (the size of the Apollo image it replaces), centered. The box can reach
// past the canvas where the art has empty margins.
CGRect ApolloHolidayIconBox(ApolloHolidayIcon icon, CGSize canvas);

// Apollo's arrows fill their image. The canvas that makes the art's fill
// (inside its outline) as tall as an Apollo image of `size`: a little taller
// than Apollo's image, and wider where the art is.
CGSize ApolloHolidayTallCanvas(ApolloHolidayIcon icon, CGSize size);

// The button drawn to fill a canvas of Apollo's image size, so a button sized
// to its image keeps its size. Cached.
UIImage *ApolloHolidayButtonImage(ApolloHolidayIcon icon, CGSize canvas);
// The same, turned upside down.
UIImage *ApolloHolidayButtonImageUpsideDown(ApolloHolidayIcon icon, CGSize canvas);
// A swipe action's icon on a canvas of Apollo's slide image size: faded until
// the swipe reaches the action (`active`), and crossed out when the action
// undoes a vote or a save. Cached.
UIImage *ApolloHolidaySwipeImage(ApolloHolidayIcon icon, CGSize canvas, BOOL undo, BOOL active);

// Three tap accents in the same 24-unit space as the button.
UIBezierPath *ApolloHolidayShineLinesPath(ApolloHolidayIcon icon);
CGPoint ApolloHolidayShineAnchor(ApolloHolidayIcon icon);

// The Crystal loader: a six-armed flake, ice blue, `side` points square.
UIImage *ApolloHolidayCrystalImage(CGFloat side);
// The flake with only its first `arms` arms (0 to 6), clockwise from the top,
// for pull to refresh. Cached.
UIImage *ApolloHolidayCrystalImageWithArms(CGFloat side, NSInteger arms);

// The Peppermint jump button, `side` points square; `newComments` adds NEW
// under the chevron.
UIImage *ApolloHolidayPeppermintImage(CGFloat side, BOOL newComments);

// An ornament in place of a favorite star, filling a canvas of the star's
// size. Lit: a glass ball with a gold cap, in one of the ornament colors (red,
// gold, green, blue and silver; `color` wraps around). Otherwise a template
// silhouette, for Apollo's tint. Cached.
NSUInteger ApolloHolidayOrnamentColorCount(void);
UIImage *ApolloHolidayOrnamentImage(CGSize canvas, BOOL lit, NSUInteger color);

// The holly sprig for a flair's top left corner, outlined in `edge` (the
// background the flair sits on) so it reads where it overlaps the pill.
// `width` is the sprig's width in points; its height is three quarters of it.
UIImage *ApolloHolidayHollyImage(CGFloat width, UIColor *_Nullable edge);

// Candy cane thread colors, by reply level (1 = first reply): red, green,
// gold, then around again.
UIColor *ApolloHolidayCaneColor(NSInteger level);
// The light stripe between the colored ones: white in Dark Mode, cream in
// Light Mode so it doesn't vanish on a white page.
UIColor *ApolloHolidayCaneCream(NSInteger level, BOOL dark);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
