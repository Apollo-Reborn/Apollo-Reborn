// ApolloProfileRoles.h
//
// Special marks for a short list of people: their name in the role's colors, a
// small badge that says what it means when tapped, a ring around their picture
// (creators and developers) and a pill under their name on their profile.
// Everyone else is drawn exactly as before.
//
// This module owns all of it: who has a role, how each role looks, and the views.
// The rest of the app only touches it in these places, so the profile screen and
// the bylines can be reworked freely as long as these calls stay:
//
//   Profile header (ApolloUserAvatars.xm, ApolloProfileHeaderView)
//     - applyProfileInfo:      roleDecoration.username = ...
//     - every height measure   + roleDecoration.rowHeight
//     - layoutSubviews         [roleDecoration layout], after the header's own layout
//     - traitCollectionDidChange: [roleDecoration refreshAppearance]
//   Stock profile ("Show Detailed Profiles" off)
//     - ApolloProfileRoleUpdatePlainHeader
//   Byline pictures (ApolloUserAvatars.xm)
//     - ApolloProfileRoleRingedAvatar
//   Byline names and badges: ApolloProfileRolesBylines.xm, self-contained.
//   Message threads
//     - ApolloChatInlineImages.xm: each bubble's name and picture, and room for them
//     - ApolloChatComposer.xm: the name and picture in the title
//     - ApolloThemeRuntime.xm: UIButton's setAttributedTitle: hook and NavigationTitleAttributedText
//   Reddit's chat page (ApolloDirectChatWeb.xm)
//     - ApolloProfileRolesWebScript
//
// tests/run_profile_roles_tests.sh fails if one of these calls goes missing.

#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef NS_ENUM(NSInteger, ApolloProfileRole) {
    ApolloProfileRoleNone = 0,
    ApolloProfileRoleCreator,
    ApolloProfileRoleDeveloper,
    ApolloProfileRoleContributor,
    ApolloProfileRoleSupporter,
    ApolloProfileRolePatron,
};

// Safe on any thread. `username` may carry a u/ prefix; case doesn't matter.
ApolloProfileRole ApolloProfileRoleForUsername(NSString *username);
// The creators' and developers' pictures get a ring.
BOOL ApolloProfileRoleHasRing(ApolloProfileRole role);

// Posted on the main queue when the supporter list changed.
extern NSNotificationName const ApolloProfileRolesDidChangeNotification;
// Downloads the supporter list when the kept copy is over six hours old.
void ApolloProfileRolesRefreshIfNeeded(void);

#pragma mark - Bylines

// `text` with the first role holder's name colored and their badge after it, or
// `text` itself when it names no one with a role. Safe on any thread; doing it
// twice only refreshes the colors.
NSAttributedString *ApolloProfileRoleStyledByline(NSAttributedString *text);
BOOL ApolloProfileRoleBylineIsStyled(NSAttributedString *text);
// Puts a marked name's colors back after something painted the whole text, and follows light
// and dark. The same text gives an equal result every time.
void ApolloProfileRoleRepaintName(NSMutableAttributedString *text);
// Main thread: reads whether Apollo is showing a dark theme, for the bylines that are built on
// other threads. Until it has run once they'd get the light colors.
void ApolloProfileRolesNoteAppearance(void);
// The name and badge for text that opens with the name: a message bubble ("someone  1h", then
// the message) and a message thread's title. Only that first word counts, so a name inside the
// message is left alone. The username is nil when it has no role. `plain` keeps the name's own
// color and matches the badge to it, for your own bubbles.
NSString *ApolloProfileRoleHeaderUsername(NSAttributedString *text);
NSAttributedString *ApolloProfileRoleStyledHeader(NSAttributedString *text, BOOL plain);
// From now on `button`'s title opens with a username: a message thread's title. Apollo sets it
// again when the messages arrive, so ApolloThemeRuntime.xm passes every new title through
// ApolloProfileRoleButtonTitle, which hands back `title` itself for any other button.
void ApolloProfileRoleMarkTitleButton(UIButton *button);
NSAttributedString *ApolloProfileRoleButtonTitle(UIButton *button, NSAttributedString *title);
// Where the badge sits in a one-line styled byline: x and width from the text's
// left edge. NO when there is no badge.
BOOL ApolloProfileRoleBylineBadge(NSAttributedString *text, NSString **username, CGFloat *x, CGFloat *width);

// How much a ring adds on each side of a picture in text.
#define kApolloProfileRoleRingOutset ((CGFloat)2.0)
// `avatar` with the role's ring drawn around it, and how much larger the result is
// on each side. `clipPath` gives the picture's own outline for a rect. Returns
// `avatar` and an outset of 0 for anyone without a ring. Safe on any thread.
UIImage *ApolloProfileRoleRingedAvatar(UIImage *avatar, NSString *username, UIBezierPath *(^clipPath)(CGRect rect), CGFloat *outset);
// The same ring as a view, around a picture that is a view of its own (the inbox's).
// Call it whenever that picture moves, hides or changes hands; nil takes the ring away.
void ApolloProfileRoleRingPicture(UIView *picture, NSString *username);

// For Reddit's own chat page: a script that gives it window.__apolloChatMarkRoles(roots),
// which marks the names and pictures of role holders in those shadow roots.
NSString *ApolloProfileRolesWebScript(BOOL dark);

// The small note a badge opens.
void ApolloProfileRolePresentNote(NSString *username, UIView *sourceView, CGRect sourceRect);

#pragma mark - Profile

// The marks on a profile header. Holds the header's views weakly and adds its own
// to them; with no role it adds nothing and `rowHeight` is 0.
@interface ApolloProfileRoleDecoration : NSObject
- (instancetype)initWithHeader:(UIView *)header
                     nameLabel:(UILabel *)nameLabel
                   handleLabel:(UILabel *)handleLabel
                    avatarView:(UIView *)avatarView
                 snoovatarView:(UIView *)snoovatarView;
@property(nonatomic, copy) NSString *username;
// What the pill needs under the name, gap included.
@property(nonatomic, readonly) CGFloat rowHeight;
// Called on the main queue when the role changed on its own (a new supporter list).
@property(nonatomic, copy) void (^changedBlock)(void);
- (void)layout;
- (void)refreshAppearance;
@end

// Apollo's stock profile has no picture or name to decorate, so a role holder's
// page gets the pill on its own above the stats. A nil `username` takes it away.
void ApolloProfileRoleUpdatePlainHeader(UITableView *tableView, NSString *username);

#ifdef __cplusplus
}
#endif
