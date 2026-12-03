#import "settings/ApolloHoustonSettingsViewController.h"

#import "ApolloCommon.h"
#import "ApolloHouston.h"
#import "ApolloState.h"
#import "ApolloToast.h"

static NSString *ApolloHoustonAgo(NSTimeInterval since1970) {
    if (since1970 <= 0) return nil;
    NSTimeInterval ago = MAX(0, [[NSDate date] timeIntervalSince1970] - since1970);
    if (ago < 60) return @"just now";
    if (ago < 3600) return [NSString stringWithFormat:@"%.0f min ago", floor(ago / 60.0)];
    return [NSString stringWithFormat:@"%.0f h ago", floor(ago / 3600.0)];
}

// What a decline code means, for the status lines (ApolloHouston.h lists them).
static NSString *ApolloHoustonDeclineLabel(NSString *code) {
    static NSDictionary<NSString *, NSString *> *labels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        labels = @{
            @"unsupported": @"not supported yet",
            @"failed": @"failed",
            @"rate-limited": @"rate limited",
            @"stale-hash": @"query out of date",
            @"not-found": @"not found",
            @"no-token": @"no GraphQL token",
            @"out-of-time": @"too slow",
            @"unexpected": @"unexpected answer",
        };
    });
    return labels[code] ?: code;
}

@implementation ApolloHoustonSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"GraphQL";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                      target:self action:@selector(refresh)];
    ApolloLog(@"[Houston] %@", ApolloHoustonStatusSummary());
}

- (void)refresh {
    [self rebuildForm];
}

// A read-only cell: a title and a wrapping secondary line.
- (ApolloSettingsRow *)infoRowWithID:(NSString *)rowID title:(NSString *)title detail:(nullable NSString *)detail {
    __weak typeof(self) weakSelf = self;
    return [ApolloSettingsRow customRowWithID:rowID
                                         cell:^UITableViewCell *(UITableView *tableView, __unused ApolloSettingsRow *row) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"Cell_Houston_Info"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"Cell_Houston_Info"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.numberOfLines = 0;
            cell.detailTextLabel.numberOfLines = 0;
            cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        }
        cell.textLabel.text = title;
        cell.detailTextLabel.text = detail;
        [weakSelf apollo_applyPrimaryTextColorToCell:cell];
        return cell;
    }
                                     onSelect:nil];
}

- (NSString *)stateDetail {
    switch (ApolloHoustonCurrentState()) {
        case ApolloHoustonStateOff:
            return ApolloHoustonAvailable() ? @"Off" : @"Not included in this build";
        case ApolloHoustonStateRunning:
            return @"On";
        case ApolloHoustonStatePaused:
            return [NSString stringWithFormat:@"Paused for %.0f more min: Reddit's GraphQL rate limit was reached",
                    ceil(ApolloHoustonPauseRemaining() / 60.0)];
        case ApolloHoustonStateStopped:
            return @"Stopped until Apollo restarts: Reddit no longer recognizes one of the queries in this version";
    }
    return @"Off";
}

- (NSString *)detailForEndpoint:(NSDictionary *)endpoint {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSInteger answered = [endpoint[@"answered"] integerValue];
    [lines addObject:answered
        ? [NSString stringWithFormat:@"%ld answered from GraphQL, %.0f ms on average", (long)answered, [endpoint[@"averageMs"] doubleValue]]
        : @"None answered from GraphQL"];

    NSDictionary<NSString *, NSNumber *> *declines = endpoint[@"declines"];
    NSInteger declined = 0;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *code in [declines keysSortedByValueUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) { return [b compare:a]; }]) {
        declined += declines[code].integerValue;
        [parts addObject:[NSString stringWithFormat:@"%@ %@", declines[code], ApolloHoustonDeclineLabel(code)]];
    }
    NSInteger noRoute = [endpoint[@"noRoute"] integerValue];
    if (declined > 0 && noRoute >= declined) {
        // "Load more" rows GraphQL made: Reddit's usual routes don't know them.
        [lines addObject:[NSString stringWithFormat:@"%ld not answered: %@", (long)declined, [parts componentsJoinedByString:@", "]]];
        [lines addObject:@"These have no usual route. The row stays until the thread is refreshed"];
    } else if (declined > 0) {
        [lines addObject:[NSString stringWithFormat:@"%ld took the usual route: %@", (long)declined, [parts componentsJoinedByString:@", "]]];
        NSInteger failed = [endpoint[@"fallbackFailed"] integerValue];
        [lines addObject:failed
            ? [NSString stringWithFormat:@"The usual route answered %@ and failed %ld", endpoint[@"fallbackOK"], (long)failed]
            : [NSString stringWithFormat:@"The usual route answered %@", endpoint[@"fallbackOK"]]];
    }
    NSInteger joined = [endpoint[@"joined"] integerValue];
    if (joined > 0) [lines addObject:[NSString stringWithFormat:@"%ld shared another request's GraphQL calls", (long)joined]];
    NSInteger cancelled = [endpoint[@"cancelled"] integerValue];
    if (cancelled > 0) [lines addObject:[NSString stringWithFormat:@"%ld cancelled by Apollo before an answer", (long)cancelled]];

    NSString *lastAgo = ApolloHoustonAgo([endpoint[@"lastDeclineAt"] doubleValue]);
    if (lastAgo && endpoint[@"lastDeclineCode"]) {
        NSString *reason = [endpoint[@"lastDeclineReason"] length] ? [@": " stringByAppendingString:endpoint[@"lastDeclineReason"]] : @"";
        [lines addObject:[NSString stringWithFormat:@"Last one %@, %@%@", lastAgo, ApolloHoustonDeclineLabel(endpoint[@"lastDeclineCode"]), reason]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

- (NSArray<ApolloSettingsSection *> *)buildForm {
    __weak typeof(self) weakSelf = self;
    NSMutableArray<ApolloSettingsSection *> *sections = [NSMutableArray array];

    ApolloSettingsRow *enabled =
        [ApolloSettingsRow switchRowWithID:@"graphql.enabled"
                                     title:@"Use GraphQL"
                                      isOn:^BOOL { return sHoustonEnabled; }
                                  onToggle:^(UISwitch *sender) {
            ApolloHoustonSetEnabled(sender.isOn);
            [weakSelf rebuildForm];
        }];
    enabled.enabled = ^BOOL { return ApolloHoustonAvailable(); };
    [sections addObject:
        [ApolloSettingsSection sectionWithTitle:nil
                                         footer:@"Answers some of Apollo's requests from Reddit's GraphQL API, the one Reddit's own apps use, instead of the reddit.com addresses on the Routes screen. For now that's a subreddit's posts and details, a post's comments and \"more replies\", and looking up posts and subreddits by ID. Anything it can't answer, or that fails, takes the usual route. Takes effect from the next request."
                                           rows:@[ enabled ]]];

    ApolloSettingsRow *state = [self infoRowWithID:@"graphql.state" title:@"Status" detail:[self stateDetail]];
    ApolloSettingsRow *resume = [ApolloSettingsRow buttonRowWithID:@"graphql.resume" title:@"Resume Now" action:^{
        ApolloHoustonResume();
        [weakSelf rebuildForm];
    }];
    resume.visible = ^BOOL {
        ApolloHoustonState current = ApolloHoustonCurrentState();
        return current == ApolloHoustonStatePaused || current == ApolloHoustonStateStopped;
    };
    NSMutableArray<ApolloSettingsRow *> *statusRows = [NSMutableArray arrayWithObjects:state, resume, nil];
    for (NSDictionary *endpoint in ApolloHoustonStatusEndpoints()) {
        [statusRows addObject:[self infoRowWithID:[@"graphql.endpoint." stringByAppendingString:endpoint[@"path"]]
                                            title:endpoint[@"path"]
                                           detail:[self detailForEndpoint:endpoint]]];
    }
    if (statusRows.count == 2) {
        [statusRows addObject:[self infoRowWithID:@"graphql.endpoint.none" title:@"No requests since Apollo opened" detail:nil]];
    }
    [sections addObject:
        [ApolloSettingsSection sectionWithTitle:@"Since Apollo Opened"
                                         footer:@"After Reddit's GraphQL rate limit, GraphQL pauses for 2 minutes. If Reddit stops recognizing a query this version sends, it stops until Apollo restarts. Either way, requests take the usual route meanwhile."
                                           rows:statusRows]];

    ApolloSettingsRow *copy = [ApolloSettingsRow buttonRowWithID:@"graphql.copy" title:@"Copy Summary" action:^{
        [weakSelf copySummary];
    }];
    [sections addObject:
        [ApolloSettingsSection sectionWithTitle:nil
                                         footer:@"Copies this screen as text to paste into a bug report. Nothing here is sent anywhere unless you send it."
                                           rows:@[ copy ]]];
    return sections;
}

- (void)copySummary {
    NSString *summary = ApolloHoustonStatusSummary();
    UIPasteboard.generalPasteboard.string = summary;
    ApolloLog(@"[Houston] %@", summary);
    ApolloShowToastWithStyle(@"Summary Copied", @"Paste it into a bug report", ApolloToastStyleSuccess, nil);
}

@end
