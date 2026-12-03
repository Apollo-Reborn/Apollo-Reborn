// ApolloFilterAddPrompt
//
// The one "type a filter and add it" alert the Reborn filter screens share (a
// subreddit, a keyword, a post flair, a subreddit-name word): a text field,
// Cancel, and an Add button that is the default action and stays disabled until
// something other than whitespace is typed. Return on the keyboard adds.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// `onAdd` gets the text as typed (not trimmed or lowercased: the stores normalize
// on write), on the main thread, only for non-blank input.
void ApolloFilterPresentAddPrompt(UIViewController *presenter,
                                  NSString *title,
                                  NSString *_Nullable message,
                                  NSString *_Nullable placeholder,
                                  void (^onAdd)(NSString *text));

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
