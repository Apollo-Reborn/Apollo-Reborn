#import <UIKit/UIKit.h>

/// Sets a message thread's inset from where its reply bar is on screen. For the
/// end of a fold on iPhone Duo with the keyboard up: UIKit then reports a frame
/// with only the bar at the bottom of the screen, while the bar sits above the
/// whole keyboard, and the newest messages ended up behind it.
void ApolloMessagesMeasureReplyBar(UIViewController *controller);
