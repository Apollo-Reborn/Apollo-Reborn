#import "ApolloAnimeLookupViewController.h"

#import "ApolloAnimeTitleAssist.h"
#import "ApolloAnimeTrackerAuth.h"
#import "ApolloCommon.h"
#import "ApolloThemeRuntime.h"
#import "ApolloToast.h"
#import "settings/ApolloSettingsRouter.h"
#import "settings/ApolloSettingsTableViewController.h"

static const CGFloat kAnimeHeroCoverWidth = 92.0;
static const CGFloat kAnimeHeroCoverHeight = 130.0;   // the trackers' 23:32 poster
static const CGFloat kAnimeRowCoverWidth = 40.0;
static const CGFloat kAnimeRowCoverHeight = 56.0;
// A best match under this is offered as a guess, not as the answer.
static const double kAnimeConfidentScore = 0.85;
// Under this, nothing the lookup found really fits the post (the tracker
// client's own "good enough"): worth a second reading of the title.
static const double kAnimeSecondReadingBelowScore = 0.6;

#pragma mark - Colors

static UIColor *ApolloAnimeAccent(UIView *view) {
    return ApolloThemeAccentColor() ?: view.tintColor ?: UIColor.systemBlueColor;
}
static UIColor *ApolloAnimePageColor(void) {
    return ApolloThemePageBackgroundColor() ?: UIColor.systemGroupedBackgroundColor;
}
static UIColor *ApolloAnimeCardColor(void) {
    return ApolloThemeCardBackgroundColor() ?: UIColor.secondarySystemGroupedBackgroundColor;
}
static UIColor *ApolloAnimeTextColor(void) {
    return ApolloThemeSettingsTextColor() ?: UIColor.labelColor;
}
static UIColor *ApolloAnimeSecondaryTextColor(void) {
    return ApolloThemeSettingsSecondaryTextColor() ?: UIColor.secondaryLabelColor;
}

#pragma mark - Covers

static NSCache<NSURL *, UIImage *> *ApolloAnimeCoverCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.totalCostLimit = 24 * 1024 * 1024;
    });
    return cache;
}

// A tracker poster, decoded off the main thread. `completion` on main; nil when
// it can't be loaded.
static void ApolloAnimeLoadCover(NSURL *url, void (^completion)(UIImage *_Nullable image)) {
    if (!url) {
        completion(nil);
        return;
    }
    UIImage *cached = [ApolloAnimeCoverCache() objectForKey:url];
    if (cached) {
        completion(cached);
        return;
    }
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = 15;
        configuration.HTTPShouldSetCookies = NO;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    [[session dataTaskWithURL:url completionHandler:^(NSData *data, __unused NSURLResponse *response, __unused NSError *error) {
        UIImage *image = (data.length > 0 && data.length < 4 * 1024 * 1024) ? [UIImage imageWithData:data] : nil;
        if (image) {
            // Draw once at the size it is shown so scrolling never decodes.
            CGSize target = CGSizeMake(kAnimeHeroCoverWidth * 2, kAnimeHeroCoverHeight * 2);
            UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
            format.scale = 1;
            format.opaque = YES;
            UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:target format:format];
            UIImage *drawn = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
                CGFloat scale = MAX(target.width / image.size.width, target.height / image.size.height);
                CGSize size = CGSizeMake(image.size.width * scale, image.size.height * scale);
                [image drawInRect:CGRectMake((target.width - size.width) / 2, (target.height - size.height) / 2,
                                             size.width, size.height)];
            }];
            image = drawn ?: image;
            [ApolloAnimeCoverCache() setObject:image forKey:url cost:ApolloImageByteCost(image)];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(image); });
    }] resume];
}

// The poster well: the cover once it loads, a tinted placeholder until then,
// and "18+" in place of an adult entry's art.
@interface ApolloAnimeCoverView : UIView
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) UILabel *badge;
@property (nonatomic, copy, nullable) NSURL *shownURL;
- (void)showMedia:(nullable ApolloAnimeMedia *)media;
@end

@implementation ApolloAnimeCoverView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.layer.cornerRadius = 8;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        self.isAccessibilityElement = NO;
        _imageView = [[UIImageView alloc] initWithFrame:self.bounds];
        _imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _imageView.contentMode = UIViewContentModeScaleAspectFill;
        [self addSubview:_imageView];
        _badge = [[UILabel alloc] initWithFrame:self.bounds];
        _badge.autoresizingMask = _imageView.autoresizingMask;
        _badge.textAlignment = NSTextAlignmentCenter;
        _badge.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        _badge.adjustsFontSizeToFitWidth = YES;
        [self addSubview:_badge];
    }
    return self;
}

- (void)showMedia:(ApolloAnimeMedia *)media {
    UIColor *accent = ApolloAnimeAccent(self);
    self.backgroundColor = [accent colorWithAlphaComponent:0.14];
    self.badge.textColor = [accent colorWithAlphaComponent:0.9];
    self.imageView.image = nil;
    // Adult entries keep their art out of a feed-side sheet.
    NSURL *url = media.isAdult ? nil : media.coverURL;
    self.badge.text = media.isAdult ? @"18+" : nil;
    self.shownURL = url;
    if (!url) return;
    __weak typeof(self) weakSelf = self;
    ApolloAnimeLoadCover(url, ^(UIImage *image) {
        // The cell may be showing another entry by now.
        if (image && [weakSelf.shownURL isEqual:url]) weakSelf.imageView.image = image;
    });
}

@end

#pragma mark - Opening on a tracker

// Tries each URL in turn and stops at the first the system opens in an app;
// `fallback` (main queue) when none is.
static void ApolloAnimeOpenFirstAppURL(NSArray<NSURL *> *urls, NSUInteger index, dispatch_block_t fallback) {
    if (index >= urls.count) {
        dispatch_async(dispatch_get_main_queue(), fallback);
        return;
    }
    NSURL *url = urls[index];
    // A web link goes to an app only when one claims it; left to the system it
    // would open Safari. A custom scheme opens its app or reports NO at once.
    BOOL web = [url.scheme.lowercaseString hasPrefix:@"http"];
    [[UIApplication sharedApplication] openURL:url
                                       options:web ? @{UIApplicationOpenURLOptionUniversalLinksOnly: @YES} : @{}
                             completionHandler:^(BOOL opened) {
        if (opened) {
            ApolloLog(@"[AnimeTracker] opened in an app (%@ link)", url.scheme);
            return;
        }
        ApolloAnimeOpenFirstAppURL(urls, index + 1, fallback);
    }];
}

void ApolloAnimeOpenMediaOnService(ApolloAnimeMedia *media, ApolloAnimeTrackerService service, UIViewController *presenter) {
    if (![media pageKnownForService:service]) {
        // Kitsu's page for it has not been asked for yet (or the ask failed).
        __weak UIViewController *weakPresenter = presenter;
        [ApolloAnimeTrackerClient resolvePageForMedia:media service:service completion:^(NSError *error) {
            if (error || ![media pageKnownForService:service]) {
                ApolloShowToastWithStyle([NSString stringWithFormat:@"Couldn’t Reach %@", ApolloAnimeTrackerServiceName(service)],
                                         error ? [ApolloAnimeTrackerClient messageForError:error] : nil,
                                         ApolloToastStyleError, nil);
                return;
            }
            ApolloAnimeOpenMediaOnService(media, service, weakPresenter);
        }];
        return;
    }
    NSURL *webURL = [media webURLForService:service];
    if (!webURL) {
        ApolloShowToastWithStyle([NSString stringWithFormat:@"Not on %@", ApolloAnimeTrackerServiceName(service)],
                                 nil, ApolloToastStyleError, nil);
        return;
    }
    __weak UIViewController *weakPresenter = presenter;
    dispatch_block_t openWeb = ^{
        UIViewController *host = weakPresenter;
        // The sheet itself is the natural host; it may have been closed since.
        if (!host.viewIfLoaded.window) host = ApolloKeyWindow().rootViewController;
        while (host.presentedViewController && !host.presentedViewController.isBeingDismissed) {
            host = host.presentedViewController;
        }
        ApolloLog(@"[AnimeTracker] opening the %@ page in the browser", ApolloAnimeTrackerServiceName(service));
        ApolloPresentWebURLFromViewController(host, webURL);
    };
    // Anime Lookup > Open Series In.
    ApolloAnimeOpenDestination destination = ApolloAnimeTrackerPreferredOpenDestination();
    if (destination == ApolloAnimeOpenDestinationApollo) {
        dispatch_async(dispatch_get_main_queue(), openWeb);
        return;
    }
    if (destination == ApolloAnimeOpenDestinationBrowser) {
        // The phone's own browser (the one set as default), where the user may
        // be signed in to the tracker's site. No tracker's website hands its
        // links to an app, so a plain open lands in the browser; if one ever
        // does, the system would pick that app, which is also fine here.
        // Should the system refuse, the page still opens in Apollo.
        [[UIApplication sharedApplication] openURL:webURL options:@{} completionHandler:^(BOOL opened) {
            if (opened) {
                ApolloLog(@"[AnimeTracker] opened the %@ page in the phone's browser", ApolloAnimeTrackerServiceName(service));
                return;
            }
            dispatch_async(dispatch_get_main_queue(), openWeb);
        }];
        return;
    }
    // Tracker App. None of the trackers' websites hands its links to an app
    // (no official AniList app exists, and MyAnimeList's and Kitsu's take
    // none), so an AniList entry is offered, in turn, to the AniList apps that
    // take a link of their own. An app that isn't installed reports NO at once
    // and the next is tried; with none, the page opens in Apollo's browser.
    //   - MyAniList: myanilist://anime/<id> or myanilist://manga/<id>. Both
    //     were opened on a phone and landed on the series' own page. It wants
    //     the kind in the path, so an entry of unknown kind skips it.
    //   - AniHyou: anihyou://media/<id>, no kind needed (anime and manga share
    //     one id space on AniList).
    NSMutableArray<NSURL *> *appURLs = [NSMutableArray array];
    if (service == ApolloAnimeTrackerServiceAniList && media.anilistID > 0) {
        if (media.kind != ApolloAnimeMediaKindUnknown) {
            NSURL *myAniList = [NSURL URLWithString:[NSString stringWithFormat:@"myanilist://%@/%ld",
                                                     media.kind == ApolloAnimeMediaKindManga ? @"manga" : @"anime",
                                                     (long)media.anilistID]];
            if (myAniList) [appURLs addObject:myAniList];
        }
        NSURL *aniHyou = [NSURL URLWithString:[NSString stringWithFormat:@"anihyou://media/%ld", (long)media.anilistID]];
        if (aniHyou) [appURLs addObject:aniHyou];
    }
    [appURLs addObject:webURL];
    ApolloAnimeOpenFirstAppURL(appURLs, 0, openWeb);
}

#pragma mark - Buttons

// A capsule button drawn by hand: UIButtonConfiguration needs iOS 15 and the
// tweak still runs on 14.
static UIButton *ApolloAnimeMakeButton(void) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.layer.cornerRadius = 10;
    button.layer.cornerCurve = kCACornerCurveContinuous;
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.8;
    button.contentEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 10);
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
    return button;
}

static void ApolloAnimeStyleButton(UIButton *button, BOOL filled, UIView *themeSource) {
    UIColor *accent = ApolloAnimeAccent(themeSource);
    UIColor *ink = filled ? (ApolloColorIsLight(accent) ? UIColor.blackColor : UIColor.whiteColor) : accent;
    button.backgroundColor = filled ? accent : [accent colorWithAlphaComponent:0.14];
    button.tintColor = ink;
    [button setTitleColor:ink forState:UIControlStateNormal];
    [button setTitleColor:[ink colorWithAlphaComponent:0.45] forState:UIControlStateDisabled];
    button.titleLabel.font = ApolloSettingsFont(UIFontTextStyleSubheadline, themeSource.traitCollection)
        ? [UIFont systemFontOfSize:ApolloSettingsFont(UIFontTextStyleSubheadline, themeSource.traitCollection).pointSize
                            weight:UIFontWeightSemibold]
        : [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
}

#pragma mark - Cells

@class ApolloAnimeHeroCell;
@protocol ApolloAnimeHeroCellDelegate <NSObject>
- (void)heroCellDidTapPrimary:(ApolloAnimeHeroCell *)cell;
- (void)heroCellDidTapOpen:(ApolloAnimeHeroCell *)cell;
- (UIMenu *)heroCellListMenu:(ApolloAnimeHeroCell *)cell;
- (UIMenu *)heroCellMoreMenu:(ApolloAnimeHeroCell *)cell;
@end

@interface ApolloAnimeHeroCell : UITableViewCell
@property (nonatomic, weak) id<ApolloAnimeHeroCellDelegate> delegate;
@property (nonatomic, strong) ApolloAnimeCoverView *cover;
@property (nonatomic, strong) UILabel *captionLabel;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *secondaryLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UILabel *listLabel;
@property (nonatomic, strong) UIButton *primaryButton;
@property (nonatomic, strong) UIButton *listButton;   // the ▾ beside "Add to …"
@property (nonatomic, strong) UIButton *openButton;
@property (nonatomic, strong) UIButton *moreButton;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@end

@implementation ApolloAnimeHeroCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _cover = [[ApolloAnimeCoverView alloc] initWithFrame:CGRectZero];
        _cover.translatesAutoresizingMaskIntoConstraints = NO;

        UILabel *(^label)(NSInteger) = ^UILabel *(NSInteger lines) {
            UILabel *made = [UILabel new];
            made.numberOfLines = lines;
            made.adjustsFontForContentSizeCategory = YES;
            return made;
        };
        _captionLabel = label(1);
        _titleLabel = label(3);
        _secondaryLabel = label(2);
        _detailLabel = label(2);
        _listLabel = label(1);

        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_captionLabel, _titleLabel, _secondaryLabel,
                                                                           _detailLabel, _listLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 3;
        [text setCustomSpacing:6 afterView:_secondaryLabel];
        [text setCustomSpacing:6 afterView:_detailLabel];
        text.translatesAutoresizingMaskIntoConstraints = NO;

        _primaryButton = ApolloAnimeMakeButton();
        [_primaryButton addTarget:self action:@selector(primaryTapped) forControlEvents:UIControlEventTouchUpInside];
        _listButton = ApolloAnimeMakeButton();
        [_listButton setImage:[UIImage systemImageNamed:@"chevron.down"
                                      withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12
                                                                                                        weight:UIImageSymbolWeightBold]]
                     forState:UIControlStateNormal];
        _listButton.showsMenuAsPrimaryAction = YES;
        _listButton.accessibilityLabel = @"Choose a list";
        [_listButton.widthAnchor constraintEqualToConstant:40].active = YES;
        _openButton = ApolloAnimeMakeButton();
        [_openButton addTarget:self action:@selector(openTapped) forControlEvents:UIControlEventTouchUpInside];
        _moreButton = ApolloAnimeMakeButton();
        [_moreButton setImage:[UIImage systemImageNamed:@"ellipsis"] forState:UIControlStateNormal];
        _moreButton.showsMenuAsPrimaryAction = YES;
        _moreButton.accessibilityLabel = @"More";
        [_moreButton.widthAnchor constraintEqualToConstant:44].active = YES;

        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _spinner.translatesAutoresizingMaskIntoConstraints = NO;
        _spinner.hidesWhenStopped = YES;
        [_primaryButton addSubview:_spinner];

        // "Add to Planning" and its ▾ read as one split button on a row of
        // their own: beside "Open in MyAnimeList" the longer list names
        // ("Add to Plan to Watch") would not fit a phone's width.
        UIStackView *add = [[UIStackView alloc] initWithArrangedSubviews:@[_primaryButton, _listButton]];
        add.spacing = 2;
        UIStackView *open = [[UIStackView alloc] initWithArrangedSubviews:@[_openButton, _moreButton]];
        open.spacing = 8;
        UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[add, open]];
        buttons.axis = UILayoutConstraintAxisVertical;
        buttons.spacing = 8;
        buttons.translatesAutoresizingMaskIntoConstraints = NO;
        [_primaryButton setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_openButton setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        [self.contentView addSubview:_cover];
        [self.contentView addSubview:text];
        [self.contentView addSubview:buttons];
        UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
        NSLayoutConstraint *coverBottom = [buttons.topAnchor constraintGreaterThanOrEqualToAnchor:_cover.bottomAnchor constant:14];
        NSLayoutConstraint *textBottom = [buttons.topAnchor constraintGreaterThanOrEqualToAnchor:text.bottomAnchor constant:14];
        NSLayoutConstraint *snug = [buttons.topAnchor constraintEqualToAnchor:_cover.bottomAnchor constant:14];
        snug.priority = UILayoutPriorityDefaultLow;
        [NSLayoutConstraint activateConstraints:@[
            [_cover.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
            [_cover.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:14],
            [_cover.widthAnchor constraintEqualToConstant:kAnimeHeroCoverWidth],
            [_cover.heightAnchor constraintEqualToConstant:kAnimeHeroCoverHeight],
            [text.leadingAnchor constraintEqualToAnchor:_cover.trailingAnchor constant:14],
            [text.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
            [text.topAnchor constraintEqualToAnchor:_cover.topAnchor],
            coverBottom, textBottom, snug,
            [buttons.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
            [buttons.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
            [buttons.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-14],
            [_spinner.centerXAnchor constraintEqualToAnchor:_primaryButton.centerXAnchor],
            [_spinner.centerYAnchor constraintEqualToAnchor:_primaryButton.centerYAnchor],
        ]];
    }
    return self;
}

- (void)primaryTapped { [self.delegate heroCellDidTapPrimary:self]; }
- (void)openTapped { [self.delegate heroCellDidTapOpen:self]; }

- (void)applyTheme {
    UITraitCollection *traits = self.traitCollection;
    self.backgroundColor = ApolloAnimeCardColor();
    UIFont *headline = ApolloSettingsFont(UIFontTextStyleHeadline, traits);
    self.captionLabel.font = ApolloSettingsFont(UIFontTextStyleCaption1, traits);
    self.captionLabel.textColor = ApolloAnimeAccent(self);
    self.titleLabel.font = [UIFont systemFontOfSize:headline.pointSize + 1 weight:UIFontWeightSemibold];
    self.titleLabel.textColor = ApolloAnimeTextColor();
    self.secondaryLabel.font = ApolloSettingsFont(UIFontTextStyleSubheadline, traits);
    self.secondaryLabel.textColor = ApolloAnimeSecondaryTextColor();
    self.detailLabel.font = ApolloSettingsFont(UIFontTextStyleFootnote, traits);
    self.detailLabel.textColor = ApolloAnimeSecondaryTextColor();
    self.listLabel.font = [UIFont systemFontOfSize:ApolloSettingsFont(UIFontTextStyleFootnote, traits).pointSize
                                            weight:UIFontWeightSemibold];
    self.listLabel.textColor = ApolloAnimeAccent(self);
    ApolloAnimeStyleButton(self.openButton, NO, self);
    ApolloAnimeStyleButton(self.moreButton, NO, self);
}

@end

@interface ApolloAnimeResultCell : UITableViewCell
@property (nonatomic, strong) ApolloAnimeCoverView *cover;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@end

@implementation ApolloAnimeResultCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        _cover = [[ApolloAnimeCoverView alloc] initWithFrame:CGRectZero];
        _cover.translatesAutoresizingMaskIntoConstraints = NO;
        _cover.layer.cornerRadius = 5;
        _titleLabel = [UILabel new];
        _titleLabel.numberOfLines = 2;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel = [UILabel new];
        _detailLabel.numberOfLines = 1;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 2;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_cover];
        [self.contentView addSubview:text];
        UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
        NSLayoutConstraint *height = [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:kAnimeRowCoverHeight + 16];
        height.priority = UILayoutPriorityDefaultHigh;
        [NSLayoutConstraint activateConstraints:@[
            [_cover.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
            [_cover.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_cover.widthAnchor constraintEqualToConstant:kAnimeRowCoverWidth],
            [_cover.heightAnchor constraintEqualToConstant:kAnimeRowCoverHeight],
            [text.leadingAnchor constraintEqualToAnchor:_cover.trailingAnchor constant:12],
            [text.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
            [text.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [text.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:8],
            height,
        ]];
    }
    return self;
}

@end

#pragma mark - The sheet

typedef NS_ENUM(NSInteger, ApolloAnimeLookupState) {
    ApolloAnimeLookupStateIdle,       // nothing searched yet (the post named nothing)
    ApolloAnimeLookupStateLoading,
    ApolloAnimeLookupStateResults,
    ApolloAnimeLookupStateEmpty,
    ApolloAnimeLookupStateFailed,
};

@interface ApolloAnimeLookupViewController () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate,
                                               ApolloAnimeHeroCellDelegate>
@property (nonatomic, strong) ApolloAnimeDetection *detection;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, assign) BOOL searchEdited;   // the user has typed in it
@property (nonatomic, strong) UISegmentedControl *kindControl;
@property (nonatomic, assign) ApolloAnimeMediaKind kind;
@property (nonatomic, assign) ApolloAnimeLookupState state;
@property (nonatomic, copy) NSArray<ApolloAnimeMedia *> *results;
@property (nonatomic, strong, nullable) ApolloAnimeMedia *selected;
@property (nonatomic, copy, nullable) NSString *failureMessage;
// What the field holds when it was typed by the user; nil while the sheet is
// still showing what the post itself named.
@property (nonatomic, copy, nullable) NSString *typedQuery;
@property (nonatomic, assign) NSUInteger generation;   // drops answers to a superseded lookup
// The on-device model's reading of the post's title (ApolloAnimeTitleAssist),
// asked at most once a sheet: whether it has answered, the name it found (nil
// for none), and who is waiting on an answer still on its way.
@property (nonatomic, assign) BOOL assistAnswered;
@property (nonatomic, copy, nullable) NSString *assistName;
@property (nonatomic, strong, nullable) NSMutableArray<void (^)(NSString *_Nullable)> *assistWaiters;
@property (nonatomic, copy) NSString *assistRequestID;
@property (nonatomic, assign) BOOL savingList;
@property (nonatomic, assign) BOOL signingIn;
// Entries whose place on the user's list is being read, or couldn't be.
@property (nonatomic, strong) NSHashTable<ApolloAnimeMedia *> *statusLoading;
@property (nonatomic, strong) NSHashTable<ApolloAnimeMedia *> *statusFailed;
// Entries whose page on the tracker this sheet has already asked for (Kitsu).
@property (nonatomic, strong) NSHashTable<ApolloAnimeMedia *> *pageAsked;
// Something the sheet put up itself (the tracker's page in Apollo's browser)
// has taken its place on screen.
@property (nonatomic, assign) BOOL covered;
@end

@implementation ApolloAnimeLookupViewController

- (instancetype)initWithDetection:(ApolloAnimeDetection *)detection {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _detection = detection ?: [ApolloAnimeDetection new];
        _results = @[];
        _statusLoading = [NSHashTable weakObjectsHashTable];
        _statusFailed = [NSHashTable weakObjectsHashTable];
        _pageAsked = [NSHashTable weakObjectsHashTable];
        _assistRequestID = [NSString stringWithFormat:@"anime-title-%p", (void *)self];
        ApolloAnimeReference *reference = _detection.references.firstObject;
        _kind = reference.kind != ApolloAnimeMediaKindUnknown ? reference.kind : _detection.preferredKind;
        if (_kind == ApolloAnimeMediaKindUnknown) _kind = ApolloAnimeMediaKindAnime;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Anime Lookup";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];

    self.kindControl = [[UISegmentedControl alloc] initWithItems:@[@"Anime", @"Manga"]];
    self.kindControl.selectedSegmentIndex = self.kind == ApolloAnimeMediaKindManga ? 1 : 0;
    [self.kindControl addTarget:self action:@selector(kindChanged) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.kindControl;

    self.tableView = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    self.tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.tableView registerClass:ApolloAnimeHeroCell.class forCellReuseIdentifier:@"hero"];
    [self.tableView registerClass:ApolloAnimeResultCell.class forCellReuseIdentifier:@"result"];
    [self.view addSubview:self.tableView];

    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 56)];
    self.searchBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.placeholder = @"Title, or a tracker link";
    self.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    self.searchBar.autocapitalizationType = UITextAutocapitalizationTypeWords;
    self.searchBar.returnKeyType = UIReturnKeySearch;
    self.searchBar.delegate = self;
    self.searchBar.text = self.detection.titleCandidates.firstObject;
    self.tableView.tableHeaderView = self.searchBar;

    [self applyTheme];
    [self startLookup];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(applicationWillEnterForeground:)
                                                 name:UIApplicationWillEnterForegroundNotification object:nil];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // Nothing to look up: the sheet is a search box, so put the cursor in it.
    if (self.state == ApolloAnimeLookupStateIdle) [self.searchBar becomeFirstResponder];
    // Back from under a page of its own. (Here and not in viewWillAppear: a
    // swipe to close that page that is let go starts an appearance and takes
    // it back, and the page is still up.)
    if (self.covered) {
        self.covered = NO;
        [self listMayHaveChanged:@"the page over the sheet was closed"];
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    // Out of sight under a page of its own, as opposed to closing (or a fold,
    // or a pull-down that was let go: nothing is presented over it then).
    self.covered = self.presentedViewController != nil && !self.isBeingDismissed &&
        !self.navigationController.isBeingDismissed;
}

- (void)applicationWillEnterForeground:(__unused NSNotification *)notification {
    [self listMayHaveChanged:@"Apollo came back to the front"];
}

// "Open in …" sends the user to the tracker (its app, the phone's browser, or
// its page in Apollo's browser) with this sheet still up, and that is where a
// series gets marked watched. Back here, what the card says about the list is
// from before: it reads it again, so Add is never offered for a series that
// has since been put on a list.
- (void)listMayHaveChanged:(NSString *)why {
    // (While a save is out, its own answer is the newest word.)
    if (self.state != ApolloAnimeLookupStateResults || self.savingList) return;
    if (![ApolloAnimeTrackerAuth isSignedInToService:[self service]]) return;
    ApolloLog(@"[AnimeTracker] reading the list again: %@", why);
    for (ApolloAnimeMedia *media in self.results) media.listStatusKnown = NO;
    self.selected.listStatusKnown = NO;
    [self.statusFailed removeAllObjects];
    [self reloadHero];
}

- (void)dealloc {
    if (_assistWaiters) ApolloAnimeTitleAssistCancel(_assistRequestID);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previous] ||
        ![self.traitCollection.preferredContentSizeCategory isEqualToString:previous.preferredContentSizeCategory]) {
        [self applyTheme];
        [self.tableView reloadData];
    }
}

- (void)applyTheme {
    UIColor *accent = ApolloAnimeAccent(self.view);
    UIColor *page = ApolloAnimePageColor();
    self.view.backgroundColor = page;
    self.view.tintColor = accent;
    self.tableView.backgroundColor = page;
    self.tableView.separatorColor = ApolloThemeSeparatorColor() ?: UIColor.separatorColor;
    self.searchBar.tintColor = accent;
    self.searchBar.searchTextField.textColor = ApolloAnimeTextColor();
    self.kindControl.selectedSegmentTintColor = accent;
    UIColor *onAccent = ApolloColorIsLight(accent) ? UIColor.blackColor : UIColor.whiteColor;
    [self.kindControl setTitleTextAttributes:@{NSForegroundColorAttributeName: onAccent} forState:UIControlStateSelected];
    [self.kindControl setTitleTextAttributes:@{NSForegroundColorAttributeName: ApolloAnimeTextColor()}
                                    forState:UIControlStateNormal];
    UINavigationController *navigation = self.navigationController;
    navigation.view.tintColor = accent;
    navigation.navigationBar.tintColor = accent;
    // Liquid Glass draws the bar itself; a fill would sit as a slab under it.
    if (!IsLiquidGlass()) {
        UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
        [appearance configureWithOpaqueBackground];
        appearance.backgroundColor = page;
        appearance.shadowColor = UIColor.clearColor;
        navigation.navigationBar.standardAppearance = appearance;
        navigation.navigationBar.scrollEdgeAppearance = appearance;
        navigation.navigationBar.compactAppearance = appearance;
    }
}

- (void)close {
    [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark Lookup

- (ApolloAnimeTrackerService)service {
    return ApolloAnimeTrackerPreferredService();
}

- (void)kindChanged {
    self.kind = self.kindControl.selectedSegmentIndex == 1 ? ApolloAnimeMediaKindManga : ApolloAnimeMediaKindAnime;
    [self startLookup];
}

- (void)startLookup {
    [self startLookupKeepingMatch:0];
}

// `anilistID`: the match to show as the card again when the lookup still has it
// (0: the best one).
- (void)startLookupKeepingMatch:(NSInteger)anilistID {
    NSUInteger generation = ++self.generation;
    __weak typeof(self) weakSelf = self;
    ApolloAnimeLookupCompletion completion = ^(NSArray<ApolloAnimeMedia *> *results, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self || self.generation != generation) return;
        self.results = results ?: @[];
        self.selected = self.results.firstObject;
        for (ApolloAnimeMedia *media in self.results) {
            if (anilistID > 0 && media.anilistID == anilistID) self.selected = media;
        }
        // A link names one exact series. AniList numbers anime and manga from
        // one sequence, so an /anime/ link can turn out to be a manga: the
        // switch follows what the link really is.
        if (self.selected.exact && self.selected.kind != ApolloAnimeMediaKindUnknown && self.selected.kind != self.kind) {
            self.kind = self.selected.kind;
            self.kindControl.selectedSegmentIndex = self.kind == ApolloAnimeMediaKindManga ? 1 : 0;
        }
        if (error && self.results.count == 0) {
            self.state = ApolloAnimeLookupStateFailed;
            self.failureMessage = [ApolloAnimeTrackerClient messageForError:error];
        } else {
            self.state = self.results.count ? ApolloAnimeLookupStateResults : ApolloAnimeLookupStateEmpty;
        }
        ApolloLog(@"[AnimeTracker] lookup finished: %lu results, best score %.2f%@%@",
                  (unsigned long)self.results.count, self.selected.matchScore, self.selected.exact ? @" (by link)" : @"",
                  error ? [NSString stringWithFormat:@", error %ld (%@)", (long)error.code,
                           error.localizedFailureReason ?: @"-"] : @"");
        [self.tableView reloadData];
    };

    if (self.typedQuery) {
        if (self.typedQuery.length == 0) {
            self.state = ApolloAnimeLookupStateIdle;
            self.results = @[];
            self.selected = nil;
            [self.tableView reloadData];
            return;
        }
        self.state = ApolloAnimeLookupStateLoading;
        [self.tableView reloadData];
        [ApolloAnimeTrackerClient searchTitle:self.typedQuery kind:self.kind completion:completion];
        return;
    }
    if (self.detection.references.count == 0 && self.detection.titleCandidates.count == 0) {
        // The rules found no name in the title. Where the iPhone has Apple's
        // on-device model, it gets to read the title before the sheet gives up.
        if ([self canAskForSecondReading]) {
            self.state = ApolloAnimeLookupStateLoading;
            [self.tableView reloadData];
            [self lookUpSecondReadingForGeneration:generation insteadOf:@[] completion:completion];
            return;
        }
        self.state = ApolloAnimeLookupStateIdle;
        [self.tableView reloadData];
        return;
    }
    self.state = ApolloAnimeLookupStateLoading;
    [self.tableView reloadData];
    [ApolloAnimeTrackerClient lookUpDetection:self.detection kind:self.kind
                                   completion:^(NSArray<ApolloAnimeMedia *> *results, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self || self.generation != generation) return;
        // Nothing found, or nothing that fits what the rules took for the name.
        ApolloAnimeMedia *best = results.firstObject;
        BOOL poor = !error && (!best || (!best.exact && best.matchScore < kAnimeSecondReadingBelowScore));
        if (poor && [self canAskForSecondReading]) {
            [self lookUpSecondReadingForGeneration:generation insteadOf:results ?: @[] completion:completion];
            return;
        }
        completion(results, error);
    }];
}

#pragma mark A second reading of the title

// Only for the post's own title (a typed search is exactly what the user
// meant), and only on an iPhone with the model. Once it has answered, there
// is a point only if it found a name.
- (BOOL)canAskForSecondReading {
    if (self.typedQuery || self.detection.postTitle.length < 3) return NO;
    if (self.assistAnswered) return self.assistName.length > 0;
    return ApolloAnimeTitleAssistIsAvailable();
}

// Searches the name the on-device model reads in the post's title and shows
// what that finds when it beats `earlier` (what the rules' reading found,
// possibly nothing). Otherwise the sheet ends where it would have without the
// model: on `earlier`, or on the empty search box.
- (void)lookUpSecondReadingForGeneration:(NSUInteger)generation
                               insteadOf:(NSArray<ApolloAnimeMedia *> *)earlier
                              completion:(ApolloAnimeLookupCompletion)completion {
    __weak typeof(self) weakSelf = self;
    void (^giveUp)(void) = ^{
        typeof(self) self = weakSelf;
        if (!self || self.generation != generation) return;
        if (earlier.count || self.detection.references.count || self.detection.titleCandidates.count) {
            completion(earlier, nil);
            return;
        }
        self.state = ApolloAnimeLookupStateIdle;
        [self.tableView reloadData];
        if (self.viewIfLoaded.window) [self.searchBar becomeFirstResponder];
    };
    void (^search)(NSString *) = ^(NSString *name) {
        typeof(self) self = weakSelf;
        if (!self || self.generation != generation) return;
        // No name, or the one the rules already searched: nothing new to ask.
        NSString *key = ApolloAnimeNormalizeTitle(name);
        for (NSString *candidate in self.detection.titleCandidates) {
            if ([ApolloAnimeNormalizeTitle(candidate) isEqualToString:key]) key = @"";
        }
        if (key.length < 2) {
            giveUp();
            return;
        }
        [ApolloAnimeTrackerClient searchTitle:name kind:self.kind
                                   completion:^(NSArray<ApolloAnimeMedia *> *results, NSError *error) {
            typeof(self) self = weakSelf;
            if (!self || self.generation != generation) return;
            ApolloAnimeMedia *best = results.firstObject, *before = earlier.firstObject;
            if (best && (!before || best.matchScore > before.matchScore)) {
                [self showSearchedName:name];
                completion(results, nil);
            } else if (earlier.count) {
                completion(earlier, nil);
            } else {
                // Nothing either way: the box shows the name that was tried.
                [self showSearchedName:name];
                completion(results, error);
            }
        }];
    };
    if (self.assistAnswered) {
        search(self.assistName);
        return;
    }
    // One question a sheet: a lookup that starts while it is out (the Anime /
    // Manga switch) waits for the same answer.
    BOOL asking = self.assistWaiters != nil;
    if (!asking) self.assistWaiters = [NSMutableArray array];
    [self.assistWaiters addObject:[search copy]];
    if (asking) return;
    ApolloAnimeTitleAssistRead(self.detection.postTitle, self.assistRequestID, ^(NSString *name) {
        typeof(self) self = weakSelf;
        if (!self) return;
        self.assistAnswered = YES;
        self.assistName = name;
        NSArray<void (^)(NSString *)> *waiters = [self.assistWaiters copy];
        self.assistWaiters = nil;
        // (Each one drops out by itself when its lookup has been superseded.)
        for (void (^waiter)(NSString *) in waiters) waiter(name);
    });
}

// The name the model read, in the search box, unless the user is writing there.
- (void)showSearchedName:(NSString *)name {
    if (!self.searchEdited) self.searchBar.text = name;
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    self.searchEdited = YES;
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    self.typedQuery = [searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    [self startLookup];
}

#pragma mark Table

- (NSArray<ApolloAnimeMedia *> *)otherResults {
    if (!self.selected) return self.results;
    NSMutableArray<ApolloAnimeMedia *> *others = [self.results mutableCopy];
    [others removeObjectIdenticalTo:self.selected];
    return others;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    if (self.state != ApolloAnimeLookupStateResults) return 1;
    return [self otherResults].count ? 2 : 1;
}

// Signed out, the card gets a row under it that signs in (or leads to the
// one-time setup when no API client is set yet).
- (BOOL)showsSignInRow {
    return self.state == ApolloAnimeLookupStateResults && ![ApolloAnimeTrackerAuth isSignedInToService:[self service]];
}

- (BOOL)canSignInFromHere {
    return [ApolloAnimeTrackerAuth canStartSignInForService:[self service]];
}

// A tapped link that found nothing (or could not be looked up) still has to
// lead somewhere: the tap was taken from the browser, so the page it pointed
// at gets a row of its own.
- (BOOL)showsOriginalLinkRow {
    return self.sourceURL != nil &&
           (self.state == ApolloAnimeLookupStateEmpty || self.state == ApolloAnimeLookupStateFailed);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.state != ApolloAnimeLookupStateResults) return [self showsOriginalLinkRow] ? 2 : 1;
    if (section == 0) return [self showsSignInRow] ? 2 : 1;
    return (NSInteger)[self otherResults].count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return (self.state == ApolloAnimeLookupStateResults && section == 1) ? @"Other Matches" : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section != 0 || ![self showsSignInRow]) return nil;
    return [self canSignInFromHere] ? @"Sign in to add a series to your list from here."
                                    : @"Adding to your list from here needs a one-time setup in Settings.";
}

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    ApolloSettingsApplySectionHeaderTypography(view);
}

- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    // A sentence, not a title: the header styling would capitalize every word.
    if (![view isKindOfClass:[UITableViewHeaderFooterView class]]) return;
    UILabel *label = ((UITableViewHeaderFooterView *)view).textLabel;
    label.font = ApolloSettingsFont(UIFontTextStyleFootnote, self.traitCollection);
    label.textColor = ApolloAnimeSecondaryTextColor();
}

- (UITableViewCell *)messageCellWithText:(NSString *)text spinner:(BOOL)spinner retry:(BOOL)retry {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.backgroundColor = ApolloAnimeCardColor();
    cell.selectionStyle = retry ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    cell.textLabel.text = text;
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    cell.textLabel.font = ApolloSettingsFont(UIFontTextStyleSubheadline, self.traitCollection);
    cell.textLabel.textColor = retry ? ApolloAnimeAccent(self.view) : ApolloAnimeSecondaryTextColor();
    if (spinner) {
        UIActivityIndicatorView *indicator =
            [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        indicator.color = ApolloAnimeAccent(self.view);
        [indicator startAnimating];
        cell.accessoryView = indicator;
    }
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.state != ApolloAnimeLookupStateResults && indexPath.row == 1) {
        return [self messageCellWithText:@"Open Original Link" spinner:NO retry:YES];
    }
    switch (self.state) {
        case ApolloAnimeLookupStateIdle:
            return [self messageCellWithText:@"Type a title to look it up." spinner:NO retry:NO];
        case ApolloAnimeLookupStateLoading:
            return [self messageCellWithText:@"Looking it up…" spinner:YES retry:NO];
        case ApolloAnimeLookupStateEmpty:
            return [self messageCellWithText:[NSString stringWithFormat:@"No %@ found. Try another spelling.",
                                              self.kind == ApolloAnimeMediaKindManga ? @"manga" : @"anime"]
                                     spinner:NO retry:NO];
        case ApolloAnimeLookupStateFailed:
            return [self messageCellWithText:[NSString stringWithFormat:@"%@\nTap to try again.",
                                              self.failureMessage ?: @"Something went wrong."]
                                     spinner:NO retry:YES];
        case ApolloAnimeLookupStateResults:
            break;
    }
    if (indexPath.section == 0 && indexPath.row == 1) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        NSString *name = ApolloAnimeTrackerServiceName([self service]);
        cell.backgroundColor = ApolloAnimeCardColor();
        cell.textLabel.text = [self canSignInFromHere] ? [@"Sign In to " stringByAppendingString:name]
                                                       : [NSString stringWithFormat:@"Set Up %@ Sign-In", name];
        cell.textLabel.font = ApolloSettingsFont(UIFontTextStyleBody, self.traitCollection);
        cell.textLabel.textColor = self.signingIn ? ApolloAnimeSecondaryTextColor() : ApolloAnimeAccent(self.view);
        cell.selectionStyle = self.signingIn ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
        return cell;
    }
    if (indexPath.section == 0) {
        ApolloAnimeHeroCell *cell = [tableView dequeueReusableCellWithIdentifier:@"hero" forIndexPath:indexPath];
        cell.delegate = self;
        [self configureHeroCell:cell];
        return cell;
    }
    ApolloAnimeResultCell *cell = [tableView dequeueReusableCellWithIdentifier:@"result" forIndexPath:indexPath];
    NSArray<ApolloAnimeMedia *> *others = [self otherResults];
    ApolloAnimeMedia *media = indexPath.row < (NSInteger)others.count ? others[indexPath.row] : nil;
    cell.backgroundColor = ApolloAnimeCardColor();
    cell.titleLabel.font = ApolloSettingsFont(UIFontTextStyleBody, self.traitCollection);
    cell.titleLabel.textColor = ApolloAnimeTextColor();
    cell.detailLabel.font = ApolloSettingsFont(UIFontTextStyleFootnote, self.traitCollection);
    cell.detailLabel.textColor = ApolloAnimeSecondaryTextColor();
    cell.titleLabel.text = media.displayTitle;
    cell.detailLabel.text = media.detailLine;
    [cell.cover showMedia:media];
    return cell;
}

- (void)configureHeroCell:(ApolloAnimeHeroCell *)cell {
    ApolloAnimeMedia *media = self.selected;
    ApolloAnimeTrackerService service = [self service];
    [cell applyTheme];
    [cell.cover showMedia:media];

    // Say how sure the pick is, in the user's terms.
    BOOL picked = media != self.results.firstObject;
    NSString *caption = nil;
    if (!picked) {
        if (media.exact) caption = self.sourceURL ? @"FROM THE LINK" : @"LINKED IN THIS POST";
        else if (media.matchScore >= kAnimeConfidentScore) caption = self.typedQuery ? @"BEST MATCH" : @"IN THIS POST";
        else caption = @"CLOSEST MATCH";
    }
    cell.captionLabel.text = caption;
    cell.captionLabel.hidden = caption == nil;
    cell.titleLabel.text = media.displayTitle;
    NSString *secondary = media.secondaryTitle;
    cell.secondaryLabel.text = secondary;
    cell.secondaryLabel.hidden = secondary.length == 0;
    // Two short lines instead of one that wraps mid-list: what it is, then how it stands.
    NSMutableArray<NSString *> *standing = [NSMutableArray array];
    if (media.statusLine.length) [standing addObject:media.statusLine];
    if (media.averageScore > 0) [standing addObject:[NSString stringWithFormat:@"Score %ld%%", (long)media.averageScore]];
    NSString *detail = media.formatLine;
    if (standing.count) detail = [detail stringByAppendingFormat:@"\n%@", [standing componentsJoinedByString:@" · "]];
    cell.detailLabel.text = detail;

    BOOL signedIn = [ApolloAnimeTrackerAuth isSignedInToService:service];
    // Adding waits until the tracker has said where the entry already sits:
    // "Add to Planning" on a finished series would move it back.
    BOOL checkFailed = NO, checking = NO;
    if (signedIn && media && !media.listStatusKnown) {
        checkFailed = [self.statusFailed containsObject:media];
        checking = !checkFailed;
        if (checking) [self loadListStatusForMedia:media];
    }
    // Signed out there is no list to read, but the tracker's page for the
    // entry may still be unknown (Kitsu): ask, so the button can say when it
    // has none. A failed ask leaves the button to try again on its tap.
    BOOL pageKnown = [media pageKnownForService:service];
    if (!signedIn && media && !pageKnown) [self resolvePageForMedia:media];
    BOOL hasPage = [media webURLForService:service] != nil;
    BOOL busy = self.savingList || checking;
    BOOL onList = media.listStatus != ApolloAnimeListStatusNone;
    cell.listLabel.hidden = !onList;
    cell.listLabel.text = onList ? [NSString stringWithFormat:@"✓ On your list: %@",
                                    ApolloAnimeListStatusTitle(media.listStatus, media.kind, service)] : nil;

    // Signed in: the wide button adds; the tracker button sits beside it.
    // Not signed in: opening the tracker is the one thing the card can do.
    NSString *openTitle = [(pageKnown && !hasPage) ? @"Not on " : @"Open in "
                           stringByAppendingString:ApolloAnimeTrackerServiceName(service)];
    cell.primaryButton.superview.hidden = !signedIn;
    if (signedIn) {
        NSString *planning = ApolloAnimeListStatusTitle(ApolloAnimeListStatusPlanning, media.kind, service);
        NSString *title = onList ? @"Change List" : [@"Add to " stringByAppendingString:planning];
        if (checkFailed) title = @"Try Again";
        // No page on this tracker: nothing to add it to.
        BOOL addable = hasPage;
        [cell.primaryButton setTitle:busy ? @"" : title forState:UIControlStateNormal];
        cell.primaryButton.enabled = !busy && addable;
        cell.listButton.enabled = !busy && !checkFailed && addable;
        ApolloAnimeStyleButton(cell.primaryButton, !onList, cell);
        ApolloAnimeStyleButton(cell.listButton, !onList, cell);
        cell.spinner.color = [cell.primaryButton titleColorForState:UIControlStateNormal];
        if (busy) [cell.spinner startAnimating];
        else [cell.spinner stopAnimating];
        // "Change List" has nothing to do on its own tap: both halves open the menu.
        cell.primaryButton.showsMenuAsPrimaryAction = onList && !checkFailed;
        cell.primaryButton.menu = (onList && !checkFailed) ? [self heroCellListMenu:cell] : nil;
        cell.listButton.menu = [self heroCellListMenu:cell];
        // Two rounded halves that meet with square corners.
        cell.primaryButton.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMinXMaxYCorner;
        cell.listButton.layer.maskedCorners = kCALayerMaxXMinYCorner | kCALayerMaxXMaxYCorner;
    }
    [cell.openButton setTitle:openTitle forState:UIControlStateNormal];
    ApolloAnimeStyleButton(cell.openButton, !signedIn, cell);
    cell.openButton.enabled = hasPage || !pageKnown;
    cell.moreButton.menu = [self heroCellMoreMenu:cell];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.state != ApolloAnimeLookupStateResults && indexPath.row == 1) {
        if (self.sourceURL) ApolloPresentWebURLFromViewController(self, self.sourceURL);
        return;
    }
    if (self.state == ApolloAnimeLookupStateFailed) {
        [self startLookup];
        return;
    }
    if (self.state == ApolloAnimeLookupStateResults && indexPath.section == 0 && indexPath.row == 1) {
        [self signInTapped];
        return;
    }
    if (self.state != ApolloAnimeLookupStateResults || indexPath.section != 1) return;
    NSArray<ApolloAnimeMedia *> *others = [self otherResults];
    if (indexPath.row >= (NSInteger)others.count) return;
    // The tapped match becomes the card.
    self.selected = others[indexPath.row];
    [tableView reloadData];
    [tableView setContentOffset:CGPointMake(0, -tableView.adjustedContentInset.top) animated:YES];
}

#pragma mark Card actions

- (void)reloadHero {
    if (self.state != ApolloAnimeLookupStateResults) return;
    // The sign-in row comes and goes with the sign-in, and a tracker that
    // refuses a token renewal signs out in the middle of a list read or save.
    // The height-only update below may not change the row count, so a changed
    // count is a full reload.
    if (self.tableView.numberOfSections > 0 &&
        [self.tableView numberOfRowsInSection:0] != ([self showsSignInRow] ? 2 : 1)) {
        [self.tableView reloadData];
        return;
    }
    ApolloAnimeHeroCell *cell = (ApolloAnimeHeroCell *)[self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
    if ([cell isKindOfClass:ApolloAnimeHeroCell.class]) {
        [self configureHeroCell:cell];
        // The "on your list" line changes the card's height.
        [self.tableView beginUpdates];
        [self.tableView endUpdates];
    }
}

- (void)saveToList:(ApolloAnimeListStatus)status {
    ApolloAnimeMedia *media = self.selected;
    if (!media || self.savingList) return;
    ApolloAnimeTrackerService service = [self service];
    // Already on a list: this moves it.
    BOOL moving = media.listStatus != ApolloAnimeListStatusNone;
    if (media.listStatus == status) return;
    self.savingList = YES;
    [self reloadHero];
    __weak typeof(self) weakSelf = self;
    [ApolloAnimeTrackerClient setListStatus:status forMedia:media service:service completion:^(NSError *error) {
        // (The toasts don't need the sheet: it may have been closed by now.)
        typeof(self) self = weakSelf;
        self.savingList = NO;
        [self reloadHero];
        NSString *list = ApolloAnimeListStatusTitle(status, media.kind, service);
        if (!error) {
            ApolloLog(@"[AnimeTracker] list updated on %@", ApolloAnimeTrackerServiceName(service));
            ApolloShowToastWithStyle([moving ? @"Moved to " : @"Added to " stringByAppendingString:list], media.displayTitle,
                                     ApolloToastStyleSuccess, nil);
            return;
        }
        ApolloLog(@"[AnimeTracker] list update failed: code %ld", (long)error.code);
        ApolloShowToastWithStyle(moving ? @"Couldn’t Move" : @"Couldn’t Add", [ApolloAnimeTrackerClient messageForError:error],
                                 ApolloToastStyleError, nil);
        // A sign-in the tracker no longer takes: show the sign-in row again.
        if (![ApolloAnimeTrackerAuth isSignedInToService:service]) [self.tableView reloadData];
    }];
}

- (void)heroCellDidTapPrimary:(ApolloAnimeHeroCell *)cell {
    ApolloAnimeMedia *media = self.selected;
    if (!media) return;
    if (!media.listStatusKnown) {
        // "Try Again": read the list once more (the card restarts the check).
        [self.statusFailed removeObject:media];
        [self reloadHero];
        return;
    }
    if (media.listStatus == ApolloAnimeListStatusNone) [self saveToList:ApolloAnimeListStatusPlanning];
}

- (void)loadListStatusForMedia:(ApolloAnimeMedia *)media {
    if ([self.statusLoading containsObject:media]) return;
    [self.statusLoading addObject:media];
    __weak typeof(self) weakSelf = self;
    [ApolloAnimeTrackerClient loadListStatusForMedia:media service:[self service] completion:^(NSError *error) {
        typeof(self) self = weakSelf;
        if (!self) return;
        [self.statusLoading removeObject:media];
        if (error) {
            ApolloLog(@"[AnimeTracker] couldn't read the list entry: code %ld", (long)error.code);
            [self.statusFailed addObject:media];
        }
        if (self.selected == media) [self reloadHero];
    }];
}

- (void)resolvePageForMedia:(ApolloAnimeMedia *)media {
    // One ask per entry; the Open button asks again itself.
    if ([self.pageAsked containsObject:media]) return;
    [self.pageAsked addObject:media];
    __weak typeof(self) weakSelf = self;
    [ApolloAnimeTrackerClient resolvePageForMedia:media service:[self service] completion:^(NSError *error) {
        typeof(self) self = weakSelf;
        if (!self) return;
        if (error) ApolloLog(@"[AnimeTracker] couldn't find the tracker's page: code %ld", (long)error.code);
        else if (self.selected == media) [self reloadHero];
    }];
}

- (void)signInTapped {
    if (self.signingIn) return;
    ApolloAnimeTrackerService service = [self service];
    if (![self canSignInFromHere]) {
        // The API client's id is entered in Settings; go there.
        [self.presentingViewController dismissViewControllerAnimated:YES completion:^{
            ApolloSettingsRouteOpen(@"anime-lookup");
        }];
        return;
    }
    self.signingIn = YES;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [ApolloAnimeTrackerAuth signInToService:service fromViewController:self completion:^(BOOL signedIn, NSString *message) {
        typeof(self) self = weakSelf;
        if (!self) return;
        self.signingIn = NO;
        if (signedIn) {
            ApolloShowToast([@"Signed in to " stringByAppendingString:ApolloAnimeTrackerServiceName(service)]);
            // Ask again as the signed-in user: the answer now says what is on their list.
            [self startLookupKeepingMatch:self.selected.anilistID];
            return;
        }
        [self.tableView reloadData];
        if (message.length) ApolloShowToastWithStyle(@"Couldn’t Sign In", message, ApolloToastStyleError, nil);
    }];
}

- (void)heroCellDidTapOpen:(ApolloAnimeHeroCell *)cell {
    if (self.selected) ApolloAnimeOpenMediaOnService(self.selected, [self service], self);
}

- (UIMenu *)heroCellListMenu:(ApolloAnimeHeroCell *)cell {
    ApolloAnimeMedia *media = self.selected;
    ApolloAnimeTrackerService service = [self service];
    NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    for (NSNumber *value in @[@(ApolloAnimeListStatusPlanning), @(ApolloAnimeListStatusCurrent),
                              @(ApolloAnimeListStatusCompleted), @(ApolloAnimeListStatusPaused),
                              @(ApolloAnimeListStatusDropped)]) {
        ApolloAnimeListStatus status = value.integerValue;
        UIAction *action = [UIAction actionWithTitle:ApolloAnimeListStatusTitle(status, media.kind, service)
                                               image:nil identifier:nil
                                             handler:^(__unused UIAction *a) { [weakSelf saveToList:status]; }];
        if (media.listStatus == status) action.state = UIMenuElementStateOn;
        [actions addObject:action];
    }
    return [UIMenu menuWithTitle:ApolloAnimeTrackerServiceName(service) children:actions];
}

- (UIMenu *)heroCellMoreMenu:(ApolloAnimeHeroCell *)cell {
    ApolloAnimeMedia *media = self.selected;
    __weak typeof(self) weakSelf = self;
    __weak UIView *anchor = cell.moreButton;
    NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
    // The trackers the user did not choose are one tap further away, not
    // gone. One whose page for the entry is not known yet (Kitsu) is listed:
    // opening it asks.
    NSURL *otherURL = nil;
    for (NSInteger raw = 0; raw < ApolloAnimeTrackerServiceCount; raw++) {
        ApolloAnimeTrackerService other = (ApolloAnimeTrackerService)raw;
        if (other == [self service]) continue;
        NSURL *url = [media webURLForService:other];
        if (!url && [media pageKnownForService:other]) continue;
        if (!otherURL) otherURL = url;
        [actions addObject:[UIAction actionWithTitle:ApolloAnimeTrackerServiceName(other)
                                               image:[UIImage systemImageNamed:@"arrow.up.forward.app"]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            ApolloAnimeOpenMediaOnService(media, other, weakSelf);
        }]];
    }
    [actions addObject:[UIAction actionWithTitle:@"Copy Title" image:[UIImage systemImageNamed:@"doc.on.doc"]
                                      identifier:nil
                                         handler:^(__unused UIAction *a) {
        UIPasteboard.generalPasteboard.string = media.displayTitle;
        ApolloShowToast(@"Copied");
    }]];
    NSURL *shareURL = [media webURLForService:[self service]] ?: otherURL;
    if (shareURL) {
        [actions addObject:[UIAction actionWithTitle:@"Share Link" image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            typeof(self) self = weakSelf;
            if (!self) return;
            UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[shareURL]
                                                                                applicationActivities:nil];
            share.popoverPresentationController.sourceView = anchor ?: self.view;
            [self presentViewController:share animated:YES completion:nil];
        }]];
    }
    NSURL *sourceURL = self.sourceURL;
    if (sourceURL) {
        // The page the tapped link pointed at, for when that is what was wanted.
        [actions addObject:[UIAction actionWithTitle:@"Original Link" image:[UIImage systemImageNamed:@"safari"]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            typeof(self) self = weakSelf;
            if (self) ApolloPresentWebURLFromViewController(self, sourceURL);
        }]];
    }
    [actions addObject:[UIAction actionWithTitle:@"Settings" image:[UIImage systemImageNamed:@"gear"]
                                      identifier:nil
                                         handler:^(__unused UIAction *a) {
        [weakSelf.presentingViewController dismissViewControllerAnimated:YES completion:^{
            ApolloSettingsRouteOpen(@"anime-lookup");
        }];
    }]];
    return [UIMenu menuWithTitle:@"" children:actions];
}

@end

#pragma mark - Presentation

void ApolloAnimeLookupPresent(ApolloAnimeDetection *detection, UIViewController *presenter) {
    ApolloAnimeLookupPresentForLink(detection, nil, presenter);
}

void ApolloAnimeLookupPresentForLink(ApolloAnimeDetection *detection, NSURL *sourceURL, UIViewController *presenter) {
    UIViewController *host = presenter;
    if (!host.viewIfLoaded.window) host = ApolloKeyWindow().rootViewController;
    while (host.presentedViewController && !host.presentedViewController.isBeingDismissed) {
        host = host.presentedViewController;
    }
    if (!host) {
        ApolloLog(@"[AnimeTracker] no view controller to present the lookup from");
        return;
    }
    ApolloAnimeLookupViewController *lookup = [[ApolloAnimeLookupViewController alloc] initWithDetection:detection];
    lookup.sourceURL = sourceURL;
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:lookup];
    navigation.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = navigation.sheetPresentationController;
        sheet.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
        sheet.prefersGrabberVisible = YES;
        sheet.prefersScrollingExpandsWhenScrolledToEdge = YES;
    }
    ApolloLog(@"[AnimeTracker] presenting lookup: %lu link(s), %lu title candidate(s)",
              (unsigned long)detection.references.count, (unsigned long)detection.titleCandidates.count);
    [host presentViewController:navigation animated:YES completion:nil];
}
