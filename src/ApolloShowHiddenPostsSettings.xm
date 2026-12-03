// Show Hidden Posts settings: a "Subreddit Feeds" section below Auto Hide on
// Apollo's Mark Read / Hiding Posts screen. ApolloSettingsGeneralTable owns that
// table; this file only registers the section and builds its cells.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#import "ApolloCommon.h"
#import "ApolloShowHiddenPosts.h"
#import "ApolloThemeRuntime.h"
#import "ApolloWebJSON.h"
#import "UserDefaultConstants.h"
#import "settings/ApolloSettingsGeneralTable.h"

enum {
    ApolloSHPRowShow = 0,
    ApolloSHPRowRemember,
    ApolloSHPRowReset,
    ApolloSHPRowCount,
};

static NSString *const kApolloSHPFooter =
    @"Posts you hid show up again in subreddit feeds. That includes posts hidden by Hide Read Posts, Auto Hide Read Posts and Reddit's \"hide posts I voted on\" options. Home, Popular, All and multireddits still hide them.\n\nA subreddit's ••• menu changes this for that subreddit. Remember Per Subreddit keeps that choice after Apollo quits.";

static const void *kApolloSHPCellsKey = &kApolloSHPCellsKey;

static UISwitch *ApolloSHPFirstSwitch(UIView *view) {
    if ([view isKindOfClass:[UISwitch class]]) return (UISwitch *)view;
    for (UIView *sub in view.subviews) {
        UISwitch *found = ApolloSHPFirstSwitch(sub);
        if (found) return found;
    }
    return nil;
}

// Built once per screen instance, kept on the screen, re-read from defaults and
// restyled from the live donor on every dequeue.
static UITableViewCell *ApolloSHPCell(UIViewController *vc, NSInteger row, UITableViewCell *donor) {
    if (row < 0 || row >= ApolloSHPRowCount) return nil;
    NSMutableArray<UITableViewCell *> *cells = objc_getAssociatedObject(vc, kApolloSHPCellsKey);
    if (!cells) {
        cells = [NSMutableArray arrayWithCapacity:ApolloSHPRowCount];
        for (NSInteger i = 0; i < ApolloSHPRowCount; i++) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.textLabel.numberOfLines = 0;
            if (i == ApolloSHPRowReset) {
                cell.textLabel.text = @"Reset Subreddit Choices";
            } else {
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
                UISwitch *toggle = [[UISwitch alloc] init];
                if (i == ApolloSHPRowShow) {
                    cell.textLabel.text = @"Show Hidden Posts";
                    [toggle addAction:[UIAction actionWithHandler:^(UIAction *action) {
                        BOOL on = ((UISwitch *)action.sender).isOn;
                        ApolloShowHiddenSetShowsInSubreddits(on);
                        [[NSUserDefaults standardUserDefaults] setBool:on forKey:UDKeyShowHiddenPostsInSubreddits];
                    }] forControlEvents:UIControlEventValueChanged];
                } else {
                    cell.textLabel.text = @"Remember Per Subreddit";
                    [toggle addAction:[UIAction actionWithHandler:^(UIAction *action) {
                        BOOL on = ((UISwitch *)action.sender).isOn;
                        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
                        [defaults setBool:on forKey:UDKeyShowHiddenPostsRememberPerSubreddit];
                        ApolloShowHiddenSetRemembersChoices(on, defaults);
                    }] forControlEvents:UIControlEventValueChanged];
                }
                toggle.accessibilityLabel = cell.textLabel.text;
                cell.accessoryView = toggle;
            }
            [cells addObject:cell];
        }
        objc_setAssociatedObject(vc, kApolloSHPCellsKey, cells, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    UITableViewCell *cell = cells[row];
    UISwitch *toggle = [cell.accessoryView isKindOfClass:[UISwitch class]] ? (UISwitch *)cell.accessoryView : nil;
    if (row == ApolloSHPRowShow) toggle.on = ApolloShowHiddenShowsInSubreddits();
    if (row == ApolloSHPRowRemember) toggle.on = ApolloShowHiddenRemembersChoices();

    // Borrow the live theming of the screen's first native switch row.
    if (donor) {
        cell.backgroundColor = donor.backgroundColor;
        cell.textLabel.font = donor.textLabel.font;
        cell.textLabel.textColor = donor.textLabel.textColor;
        UISwitch *donorSwitch = ApolloSHPFirstSwitch(donor);
        if (donorSwitch && toggle) toggle.onTintColor = donorSwitch.onTintColor;
    }
    if (row == ApolloSHPRowReset) {
        cell.textLabel.textColor = ApolloThemeAccentColor() ?: vc.view.tintColor ?: [UIColor systemBlueColor];
    }
    return cell;
}

static void ApolloSHPPromptReset(UIViewController *vc) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Reset Subreddit Choices?"
                                                                   message:@"Every subreddit goes back to the Show Hidden Posts setting."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIViewController *weakVC = vc;
    [alert addAction:[UIAlertAction actionWithTitle:@"Reset" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        ApolloShowHiddenClearChoices([NSUserDefaults standardUserDefaults]);
        ApolloNativeSettingsRefreshAppendedSection(weakVC);
    }]];
    [vc presentViewController:alert animated:YES completion:nil];
}

%ctor {
    ApolloNativeSettingsAppendSection(ApolloNativeSettingsScreenMarkReadHidingPosts,
        @"Subreddit Feeds", kApolloSHPFooter,
        ^BOOL {
            // Reddit ignores show=all for API-key-free accounts.
            return !ApolloWebJSONHasUsableSession();
        },
        ^NSInteger {
            // Also this launch's choices: they win over the setting until Apollo quits.
            return ApolloShowHiddenHasChoices([NSUserDefaults standardUserDefaults]) ? ApolloSHPRowCount
                                                                                     : ApolloSHPRowReset;
        },
        ^UITableViewCell *(UIViewController *vc, NSInteger row, UITableViewCell *donor) {
            return ApolloSHPCell(vc, row, donor);
        },
        ^(UIViewController *vc, NSInteger row) {
            if (row == ApolloSHPRowReset) ApolloSHPPromptReset(vc);
        });
}
