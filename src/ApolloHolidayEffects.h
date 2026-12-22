#import <UIKit/UIKit.h>

// Theme Manager > Reborn Themes > Holiday effects: the Crystal loader, Candy
// Cane threads, the Peppermint jump button and Holly flairs. See
// ApolloHolidayEffects.xm.

#ifdef __cplusplus
extern "C" {
#endif

// Each saves its setting and updates what's on screen.
void ApolloHolidaySetCrystalLoaderEnabled(BOOL enabled);
void ApolloHolidaySetCandyCaneThreadsEnabled(BOOL enabled);
void ApolloHolidaySetPeppermintJumpEnabled(BOOL enabled);
void ApolloHolidaySetHollyFlairsEnabled(BOOL enabled);

// Puts the peppermint on a comments screen's jump button, or takes it off
// while the setting is off. ApolloCommentNavigator calls this whenever it
// styles the button.
void ApolloHolidayPeppermintStyleJumpButton(UIButton *_Nullable button);
// YES while the peppermint shows; the navigator hides its NEW caption then.
BOOL ApolloHolidayPeppermintActive(void);

// YES while a flair holds a holly sprig, which needs the flair unclipped.
// ApolloFlairColors checks this before clipping its colored flairs.
BOOL ApolloHolidayHollyKeepsFlairUnclipped(id _Nullable flair);
// Apollo re-themes a flair for light or dark through its setBackgroundColor:,
// which ApolloFlairColors hooks and passes on here, so the sprig's outline
// follows the page behind it. Any thread.
void ApolloHolidayHollyFlairRethemed(id _Nullable flair);

// For a picture of a flair drawn elsewhere (the Duo's Post & Comments column
// copies the post's title with its flairs as pictures). The sprig hangs past
// the flair's edges, so it stays out of the picture and hangs on the copy.
// YES when `flair` (a FlairNode) is one that gets a sprig, whether or not
// Holly Flairs is on.
BOOL ApolloHolidayHollyFitsFlair(id _Nullable flair);
// Runs `draw` with the flair's sprig hidden.
void ApolloHolidayHollyDrawFlairWithoutSprig(id _Nullable flair, void (NS_NOESCAPE ^_Nonnull draw)(void));
// `textNode` (an ASTextNode) holds flair pictures at the character indexes
// `indexes`, on a background of `edge`. Call it when its text is set, and
// ApolloHolidayHollyHangOnText once it has laid out: a sprig hangs over each
// picture's top left corner while Holly Flairs is on.
void ApolloHolidayHollySetTextFlairs(id _Nullable textNode, NSArray<NSNumber *> *_Nullable indexes, UIColor *_Nullable edge);
void ApolloHolidayHollyHangOnText(id _Nullable textNode);

#ifdef __cplusplus
}
#endif
