#import "settings/ApolloDeletedCommentsSettingsViewController.h"

#import "ApolloCommon.h"
#import "ApolloDeletedCommentsData.h"
#import "ApolloSettingsForm.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"

@implementation ApolloDeletedCommentsSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Deleted Comments";
}

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak __typeof(self) weakSelf = self;

    ApolloSettingsRow *show =
        [ApolloSettingsRow switchRowWithID:@"show"
                                     title:@"Show Deleted Comments"
                                      isOn:^BOOL { return sPassiveDeletedComments; }
                                  onToggle:^(UISwitch *sender) {
            sPassiveDeletedComments = sender.isOn;
            [[NSUserDefaults standardUserDefaults] setBool:sPassiveDeletedComments
                                                    forKey:UDKeyPassiveDeletedComments];
            if (!sPassiveDeletedComments) ApolloDeletedCommentsTurnOffOpenThreads();
            [weakSelf visibilityDidChange];   // Tap to Show goes with it
        }];

    ApolloSettingsRow *tapToShow =
        [ApolloSettingsRow switchRowWithID:@"tapToShow"
                                     title:@"Tap to Show Deleted Comments"
                                      isOn:^BOOL { return sTapToRevealDeletedComments; }
                                  onToggle:^(UISwitch *sender) {
            sTapToRevealDeletedComments = sender.isOn;
            [[NSUserDefaults standardUserDefaults] setBool:sTapToRevealDeletedComments
                                                    forKey:UDKeyTapToRevealDeletedComments];
        }];
    tapToShow.visible = ^BOOL { return sPassiveDeletedComments; };

    return @[
        [ApolloSettingsSection sectionWithTitle:nil
                                         footer:@"To see a post's removed and deleted comments, open it, tap ⋯ at the top, then Show Deleted Comments. They turn off again when you leave the post.\n\nTap to Show keeps each one hidden until you tap it."
                                           rows:@[ show, tapToShow ]],
    ];
}

@end
