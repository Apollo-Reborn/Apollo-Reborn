#import "ApolloSettingsForm.h"

NS_ASSUME_NONNULL_BEGIN

// "Customize Editor Toolbar" (Apollo Reborn → Interface): which buttons the text
// editor's toolbar shows and in what order. Tap a button to show or hide it,
// touch and hold to drag it. On Liquid Glass the toolbar is one strip, so there
// is one list. The classic toolbar keeps the rest behind •••, so there the list
// has a section for each and buttons drag between them. The preview on top
// follows every change. Model and persistence: ApolloEditorToolbarLayout.h.
@interface ApolloEditorToolbarSettingsViewController : ApolloSettingsFormViewController
@end

NS_ASSUME_NONNULL_END
