// ApolloComposerTranslate — a Translate button in the composer's own button row
// (comments, replies, posts, edits): pick a language and what you wrote is
// replaced by its translation, so a reply in an all-Portuguese thread can go
// out in Portuguese.
//
// The button joins Apollo's row right before ••• (ApolloMarkdownToolbarGif
// spaces it with the GIF chip; ApolloComposerGlassToolbar mirrors it into the
// Liquid Glass strip, menu included). Its menu, built each time it opens:
//   • the thread's language (from the comment or post being replied to),
//     recent picks and the Translation settings' language;
//   • every language under All Languages;
//   • Show Original, while the text is still the translation it put there.
// A selection translates just the selection; otherwise the whole text.
// A post's title has no button row, so its edit menu (tap the title's cursor,
// or select some of it) carries the same choices under Translate To….
//
// Engines (Translation settings → Composer → Engine):
//   auto   — Apple Intelligence (on-device model, iOS 26), then Apple Translate
//            when the language pair is already on the phone, then the
//            Translation provider (Google / Microsoft / LibreTranslate, with
//            its usual fallback). When the provider is Apple, it never goes
//            online, and Apple Translate may offer its download sheet instead.
//   ai / apple / online — only that one (online is the Translation provider,
//            which is Apple Translate when that's the one chosen).
// Links, u/ and r/ names, code, GIFs and Markdown markers never reach an engine
// (ApolloComposerTranslateText), and a spoiler's words go out on their own; an
// engine that loses one fails over to the next.
//
// The text is replaced through UITextInput, so the keyboard's Undo puts the
// original back too. Nothing is sent anywhere until a language is picked.

#import "ApolloComposerTranslate.h"
#import "ApolloComposerTranslateText.h"
#import "ApolloComposerGlassToolbar.h"
#import "ApolloMarkdownToolbarGif.h"
#import "ApolloTranslation.h"
#import "ApolloCommon.h"
#import "ApolloState.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloThemeRuntime.h"
#import "UserDefaultConstants.h"
#import "localization/ApolloAppLanguage.h"
#import "settings/TranslationSettingsViewController.h"

#import <objc/runtime.h>
#import <objc/message.h>

#if __has_include("ApolloReborn-Swift.h")
#import "ApolloReborn-Swift.h"
#define APOLLO_COMPOSER_TRANSLATE_HAS_SWIFT 1
#else
#define APOLLO_COMPOSER_TRANSLATE_HAS_SWIFT 0
#endif

static char kApolloComposerTranslateButtonKey;       // on the bar: its UIButton
static char kApolloComposerTranslateBarKey;          // on the button: its bar (ApolloComposerTranslateWeakBox)
static char kApolloComposerTranslateGenerationKey;   // on the text input: NSNumber of the latest request
static char kApolloComposerTranslateUndoKey;         // on the text input: @[original, translated]
static char kApolloComposerTranslatePillKey;         // on the pill's host view

static NSUInteger const kApolloComposerTranslateRecentCount = 4;
static NSUInteger const kApolloComposerTranslateSuggestionCount = 4;
// How sure a guess at the text's language has to be to act on it: to say it's
// already in the language picked, or to leave the thread's language off the menu.
static double const kApolloComposerTranslateSureConfidence = 0.8;

// A zeroing weak reference to keep in an associated object.
@interface ApolloComposerTranslateWeakBox : NSObject
@property (nonatomic, weak) id object;
@end

@implementation ApolloComposerTranslateWeakBox
@end

#pragma mark - Languages

static NSString *ApolloComposerTranslateLanguageName(NSString *code) {
    for (NSDictionary<NSString *, NSString *> *option in ApolloTranslationLanguageOptions()) {
        if ([option[@"code"] isEqualToString:code]) return option[@"name"];
    }
    NSString *name = [[NSLocale localeWithLocaleIdentifier:@"en"] localizedStringForLanguageCode:code];
    return name.length > 0 ? name : code;
}

static BOOL ApolloComposerTranslateLanguageOffered(NSString *code) {
    if (code.length == 0) return NO;
    for (NSDictionary<NSString *, NSString *> *option in ApolloTranslationLanguageOptions()) {
        if ([option[@"code"] isEqualToString:code]) return YES;
    }
    return NO;
}

static NSString *ApolloComposerTranslateDeviceLanguage(void) {
    // The iPhone's language, not the one picked for the app.
    return ApolloComposerTranslationBaseLanguageCode(ApolloAppLanguageDeviceLanguages().firstObject) ?: @"en";
}

static NSArray<NSString *> *ApolloComposerTranslateRecentLanguages(void) {
    NSArray *stored = [[NSUserDefaults standardUserDefaults] arrayForKey:UDKeyComposerTranslateRecentLanguages];
    NSMutableArray<NSString *> *codes = [NSMutableArray array];
    for (id code in stored) {
        if ([code isKindOfClass:[NSString class]] && ApolloComposerTranslateLanguageOffered(code)) [codes addObject:code];
    }
    return codes;
}

static void ApolloComposerTranslateRememberLanguage(NSString *code) {
    NSMutableArray<NSString *> *codes = [ApolloComposerTranslateRecentLanguages() mutableCopy];
    [codes removeObject:code];
    [codes insertObject:code atIndex:0];
    while (codes.count > kApolloComposerTranslateRecentCount) [codes removeLastObject];
    [[NSUserDefaults standardUserDefaults] setObject:codes forKey:UDKeyComposerTranslateRecentLanguages];
}

#pragma mark - The text being written

@interface UIResponder (ApolloComposerTranslate)
- (void)apollo_composerTranslateNoteFirstResponder:(id)sender;
@end

static __weak UIResponder *sApolloComposerTranslateFirstResponder;

@implementation UIResponder (ApolloComposerTranslate)
- (void)apollo_composerTranslateNoteFirstResponder:(__unused id)sender {
    sApolloComposerTranslateFirstResponder = self;
}
@end

// The field the keyboard (and so this bar) belongs to.
static UIView<UITextInput> *ApolloComposerTranslateFocusedInput(void) {
    sApolloComposerTranslateFirstResponder = nil;
    [UIApplication.sharedApplication sendAction:@selector(apollo_composerTranslateNoteFirstResponder:) to:nil from:nil forEvent:nil];
    UIResponder *responder = sApolloComposerTranslateFirstResponder;
    sApolloComposerTranslateFirstResponder = nil;
    if ([responder isKindOfClass:[UITextView class]] || [responder isKindOfClass:[UITextField class]]) {
        return (UIView<UITextInput> *)responder;
    }
    return nil;
}

static NSString *ApolloComposerTranslateInputText(UIView<UITextInput> *input) {
    if ([input isKindOfClass:[UITextView class]]) return ((UITextView *)input).text ?: @"";
    if ([input isKindOfClass:[UITextField class]]) return ((UITextField *)input).text ?: @"";
    return @"";
}

static NSRange ApolloComposerTranslateSelectedRange(UIView<UITextInput> *input) {
    UITextRange *selection = input.selectedTextRange;
    if (!selection) return NSMakeRange(NSNotFound, 0);
    NSInteger location = [input offsetFromPosition:input.beginningOfDocument toPosition:selection.start];
    NSInteger length = [input offsetFromPosition:selection.start toPosition:selection.end];
    if (location < 0 || length < 0) return NSMakeRange(NSNotFound, 0);
    return NSMakeRange((NSUInteger)location, (NSUInteger)length);
}

static BOOL ApolloComposerTranslateHasLetters(NSString *text) {
    return [text rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location != NSNotFound;
}

// The part a pick translates: the selection when it holds any words, else all of it.
static NSRange ApolloComposerTranslateTargetRange(UIView<UITextInput> *input, NSString *text, BOOL *outSelection) {
    NSRange selection = ApolloComposerTranslateSelectedRange(input);
    if (selection.location != NSNotFound && selection.length > 0 && NSMaxRange(selection) <= text.length &&
        ApolloComposerTranslateHasLetters([text substringWithRange:selection])) {
        if (outSelection) *outSelection = YES;
        return selection;
    }
    if (outSelection) *outSelection = NO;
    return NSMakeRange(0, text.length);
}

static UIViewController *ApolloComposerTranslateOwningController(UIView *view) {
    for (UIResponder *responder = view; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:[UIViewController class]]) return (UIViewController *)responder;
    }
    return nil;
}

// The thread screen a composer was opened from: the comments controller for
// the composer's post, found among the controllers of the screen it was
// presented over (a tab, a navigation stack, either side of a split view).
static UIViewController *ApolloComposerTranslateCommentsController(UIViewController *composer, id link) {
    Class commentsClass = objc_getClass("_TtC6Apollo22CommentsViewController");
    if (!commentsClass || !link || !composer) return nil;
    NSString *fullName = ApolloSendObject(link, @selector(fullName));
    UIViewController *container = composer;
    while (container.parentViewController) container = container.parentViewController;
    NSMutableArray<UIViewController *> *queue = [NSMutableArray array];
    if (container.presentingViewController) [queue addObject:container.presentingViewController];
    NSHashTable<UIViewController *> *seen = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    while (queue.count > 0 && seen.count < 256) {
        UIViewController *controller = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (controller == container || [seen containsObject:controller]) continue;
        [seen addObject:controller];
        if ([controller isKindOfClass:commentsClass]) {
            id threadLink = ApolloObjectIvar(controller, "link");
            NSString *threadName = ApolloSendObject(threadLink, @selector(fullName));
            if (threadLink == link || ([fullName isKindOfClass:[NSString class]] && [threadName isEqual:fullName])) {
                return controller;
            }
        }
        [queue addObjectsFromArray:controller.childViewControllers];
        if (controller.presentedViewController) [queue addObject:controller.presentedViewController];
    }
    return nil;
}

// Up to `limit` comment bodies from a thread screen, in the order it shows
// them. CommentTree keeps them in Swift [RDKThing] arrays: one word holding
// the array's storage, which Apollo only ever fills natively (no tag bits) and
// which is an NSArray subclass, so it is read through NSArray. Anything else
// reads as no comments.
static NSArray<NSString *> *ApolloComposerTranslateThreadComments(UIViewController *commentsController, NSUInteger limit) {
    Class treeClass = objc_getClass("_TtC6Apollo11CommentTree");
    id tree = ApolloObjectIvar(commentsController, "commentTree");
    if (!treeClass || ![tree isKindOfClass:treeClass]) return @[];
    uintptr_t words[2] = { (uintptr_t)ApolloReadRawIvar(tree, "flatCommentsCache"),
                           (uintptr_t)ApolloReadRawIvar(tree, "topLevelComments") };
    Class commentClass = objc_getClass("RDKComment");
    NSMutableArray<NSString *> *bodies = [NSMutableArray array];
    for (size_t i = 0; i < 2 && bodies.count == 0 && commentClass; i++) {
        if (!words[i] || (words[i] & 0xFF00000000000007ULL)) continue;
        id storage = (__bridge id)(void *)words[i];
        if (![storage isKindOfClass:[NSArray class]]) continue;
        NSArray *things = storage;
        for (NSUInteger index = 0; index < things.count && bodies.count < limit; index++) {
            id thing = things[index];
            if (![thing isKindOfClass:commentClass]) continue;
            NSString *body = ApolloSendObject(thing, @selector(body));
            if ([body isKindOfClass:[NSString class]] && body.length > 0) [bodies addObject:body];
        }
    }
    return bodies;
}

// The language of the thread being written in, for the menu's first pick.
// Replying to a comment: that comment's language, when it is clear. Otherwise
// a vote of the post's title, its body and the thread's comments, each read
// on its own (a name-heavy English title read with its body once came out
// Indonesian in a Portuguese thread). nil when nothing is clear.
static NSString *ApolloComposerTranslateThreadLanguageForInput(UIView *input) {
    NSString *replied = nil;
    id link = nil;
    UIViewController *composer = nil;
    for (UIViewController *controller = ApolloComposerTranslateOwningController(input); controller && !composer;
         controller = controller.parentViewController) {
        NSString *body = ApolloSendObject(ApolloObjectIvar(controller, "commentBeingRepliedTo"), @selector(body));
        if ([body isKindOfClass:[NSString class]] && body.length > 0) replied = body;
        link = ApolloObjectIvar(controller, "correspondingLink");
        if (replied || link) composer = controller;
    }
    if (!composer) return nil;
    if (replied.length >= 12) {
        NSString *code = ApolloComposerTranslationDetectLanguage(replied, 0.6, NULL);
        if (code) {
            ApolloLog(@"[ComposerTranslate] thread language %@ (the comment being replied to)", code);
            return code;
        }
    }

    NSMutableArray<NSString *> *pieces = [NSMutableArray array];
    if (replied) [pieces addObject:replied];
    NSString *title = ApolloSendObject(link, @selector(title));
    NSString *selfText = ApolloSendObject(link, @selector(selfText));
    if (![title isKindOfClass:[NSString class]]) title = nil;
    if ([selfText isKindOfClass:[NSString class]]) [pieces addObject:selfText];
    UIViewController *commentsController = ApolloComposerTranslateCommentsController(composer, link);
    NSArray<NSString *> *comments = commentsController ? ApolloComposerTranslateThreadComments(commentsController, 30) : @[];
    [pieces addObjectsFromArray:comments];

    NSUInteger counted = 0;
    double share = 0.0;
    NSString *code = ApolloComposerTranslationThreadLanguage(title, pieces, &counted, &share);
    // `counted` stops short of the total once the thread is plainly one language.
    ApolloLog(@"[ComposerTranslate] thread language %@ (%.0f%% of %lu sure pieces; %lu pieces available, %lu of them comments%@)",
              code ?: @"none", share * 100.0, (unsigned long)counted, (unsigned long)pieces.count + (title ? 1 : 0),
              (unsigned long)comments.count, commentsController ? @"" : @", thread screen not found");
    return code;
}

static NSString *ApolloComposerTranslateKeyboardLanguage(UIView<UITextInput> *input) {
    UITextInputMode *mode = input.textInputMode;
    return ApolloComposerTranslationBaseLanguageCode(mode.primaryLanguage);
}

#pragma mark - Progress and result note

// A small dark note right above the composer's button row: "Translating…" with
// a spinner, then the outcome. It lives in the composer's own view, so it goes
// away with the composer. Apollo's ApolloShowToast sits at the bottom of the
// window, behind the keyboard.
@interface ApolloComposerTranslatePill : UIView
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) NSLayoutConstraint *bottom;
@property (nonatomic) NSUInteger token;
@end

@implementation ApolloComposerTranslatePill

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.85];
    self.layer.cornerRadius = 12.0;
    self.userInteractionEnabled = NO;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.alpha = 0.0;

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.color = UIColor.whiteColor;
    _spinner.hidesWhenStopped = YES;

    _titleLabel = [UILabel new];
    _titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    _titleLabel.textColor = UIColor.whiteColor;
    _titleLabel.numberOfLines = 2;
    _titleLabel.textAlignment = NSTextAlignmentCenter;

    _detailLabel = [UILabel new];
    _detailLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
    _detailLabel.textColor = [UIColor.whiteColor colorWithAlphaComponent:0.75];
    _detailLabel.numberOfLines = 2;
    _detailLabel.textAlignment = NSTextAlignmentCenter;

    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[ _titleLabel, _detailLabel ]];
    text.axis = UILayoutConstraintAxisVertical;
    text.alignment = UIStackViewAlignmentCenter;
    text.spacing = 1.0;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ _spinner, text ]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8.0;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:self.topAnchor constant:9.0],
        [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-9.0],
        [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14.0],
        [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14.0],
    ]];
    return self;
}

@end

static UIView *ApolloComposerTranslatePillHost(UIView *input) {
    UIViewController *controller = ApolloComposerTranslateOwningController(input);
    return controller.navigationController.view ?: controller.view;
}

// The top of the button row (or the glass strip floating over it), in `host`.
static CGFloat ApolloComposerTranslateBarTopInHost(UIView *bar, UIView *host) {
    UIWindow *hostWindow = host.window;
    UIWindow *barWindow = bar.window;
    if (!hostWindow || !barWindow) return -1.0;
    CGFloat top = CGRectGetMinY([bar convertRect:bar.bounds toView:nil]);
    for (UIView *subview in bar.subviews) {
        if ([subview.accessibilityIdentifier isEqualToString:ApolloComposerGlassToolbarIdentifier] && !subview.hidden) {
            top = MIN(top, CGRectGetMinY([subview convertRect:subview.bounds toView:nil]));
        }
    }
    CGPoint inHostWindow = [hostWindow convertPoint:CGPointMake(0.0, top) fromWindow:barWindow];
    return [host convertPoint:inHostWindow fromView:nil].y;
}

static void ApolloComposerTranslateFillNote(ApolloComposerTranslatePill *pill, NSString *title, NSString *detail,
                                            BOOL busy, BOOL error) {
    pill.titleLabel.text = title;
    pill.detailLabel.text = detail;
    pill.detailLabel.hidden = detail.length == 0;
    pill.titleLabel.textColor = error ? [UIColor colorWithRed:1.0 green:0.55 blue:0.52 alpha:1.0] : UIColor.whiteColor;
    if (busy) [pill.spinner startAnimating];
    else [pill.spinner stopAnimating];

    NSUInteger token = ++pill.token;
    [UIView animateWithDuration:0.2 animations:^{ pill.alpha = 1.0; }];
    if (!busy) {
        NSString *spoken = detail.length > 0 ? [NSString stringWithFormat:@"%@. %@", title, detail] : title;
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, spoken);
    }
    // A request that never answers still clears its spinner.
    NSTimeInterval visible = busy ? 60.0 : (error ? 3.5 : 2.2);
    __weak ApolloComposerTranslatePill *weakPill = pill;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(visible * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloComposerTranslatePill *strong = weakPill;
        if (!strong || strong.token != token) return;
        [UIView animateWithDuration:0.3 animations:^{ strong.alpha = 0.0; } completion:^(__unused BOOL done) {
            if (strong.token == token) [strong.spinner stopAnimating];
        }];
    });
}

static ApolloComposerTranslatePill *ApolloComposerTranslateShowNote(UIView *input, UIView *bar, NSString *title,
                                                                    NSString *detail, BOOL busy, BOOL error) {
    UIView *host = ApolloComposerTranslatePillHost(input);
    if (!host || !host.window) return nil;
    ApolloComposerTranslatePill *pill = objc_getAssociatedObject(host, &kApolloComposerTranslatePillKey);
    if (!pill || pill.superview != host) {
        [pill removeFromSuperview];
        pill = [ApolloComposerTranslatePill new];
        [host addSubview:pill];
        pill.bottom = [pill.bottomAnchor constraintEqualToAnchor:host.topAnchor constant:host.bounds.size.height - 80.0];
        [NSLayoutConstraint activateConstraints:@[
            pill.bottom,
            [pill.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
            [pill.leadingAnchor constraintGreaterThanOrEqualToAnchor:host.safeAreaLayoutGuide.leadingAnchor constant:24.0],
            [pill.trailingAnchor constraintLessThanOrEqualToAnchor:host.safeAreaLayoutGuide.trailingAnchor constant:-24.0],
        ]];
        objc_setAssociatedObject(host, &kApolloComposerTranslatePillKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [host bringSubviewToFront:pill];

    ApolloComposerTranslateFillNote(pill, title, detail, busy, error);

    // Above the button row; with no row (a post's title), just under the
    // text, where the keyboard can't cover it.
    CGFloat barTop = bar ? ApolloComposerTranslateBarTopInHost(bar, host) : -1.0;
    if (barTop > 0.0) {
        pill.bottom.constant = barTop - 10.0;
    } else if (!bar && input.window == host.window) {
        CGFloat inputBottom = CGRectGetMaxY([input convertRect:input.bounds toView:host]);
        CGFloat height = [pill systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].height;
        pill.bottom.constant = inputBottom + 10.0 + height;
    } else {
        pill.bottom.constant = host.bounds.size.height - host.safeAreaInsets.bottom - 12.0;
    }
    [host layoutIfNeeded];
    return pill;
}

#pragma mark - Engines

typedef NS_ENUM(NSInteger, ApolloComposerTranslateEngine) {
    ApolloComposerTranslateEngineModel,    // Apple Intelligence
    ApolloComposerTranslateEngineApple,    // Apple Translate
    ApolloComposerTranslateEngineOnline,   // the Translation provider
};

@interface ApolloComposerTranslateRequest : NSObject
@property (nonatomic, weak) UIView<UITextInput> *input;
@property (nonatomic, weak) UIView *bar;
@property (nonatomic, weak) UIButton *button;
@property (nonatomic, copy) NSString *fullText;
@property (nonatomic) NSRange range;
@property (nonatomic, strong) ApolloComposerTranslationPayload *payload;
@property (nonatomic, copy) NSString *sourceCode;   // nil when unknown
@property (nonatomic, copy) NSString *targetCode;
@property (nonatomic) NSUInteger generation;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *engines;
// The current engine's answers so far, one for each of the payload's engineTexts.
@property (nonatomic, strong) NSMutableArray<NSString *> *answers;
@property (nonatomic, weak) ApolloComposerTranslatePill *note;   // "Translating…"
@property (nonatomic) NSUInteger noteToken;
@property (nonatomic, strong) NSError *lastError;
@property (nonatomic) ApolloComposerTranslateEngine lastEngine;
@end

@implementation ApolloComposerTranslateRequest
@end

static NSString *ApolloComposerTranslateProviderName(NSString *provider) {
    if ([provider isEqualToString:@"microsoft"]) return @"Microsoft Translator";
    if ([provider isEqualToString:@"libre"]) return @"LibreTranslate";
    return @"Google Translate";
}

static BOOL ApolloComposerTranslateModelWorthTrying(NSString *targetCode) {
#if APOLLO_COMPOSER_TRANSLATE_HAS_SWIFT
    // 1 ("not enabled") is misreported to sideloaded apps on iOS 27 while the
    // model works, so it's worth an attempt; 2 (downloading), 3 and 4 are not.
    NSInteger status = [ApolloComposerTranslator modelStatus];
    return (status == 0 || status == 1) && [ApolloComposerTranslator modelWritesLanguage:targetCode];
#else
    (void)targetCode;
    return NO;
#endif
}

static BOOL ApolloComposerTranslateAppleSupported(void) {
#if APOLLO_COMPOSER_TRANSLATE_HAS_SWIFT
    return [ApolloComposerTranslator appleTranslateSupported];
#else
    return NO;
#endif
}

static NSString *ApolloComposerTranslateEngineSetting(void) {
    NSString *engine = sComposerTranslateEngine;
    if ([engine isEqualToString:@"ai"] || [engine isEqualToString:@"apple"] || [engine isEqualToString:@"online"]) return engine;
    return @"auto";
}

static NSError *ApolloComposerTranslateError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"ApolloComposerTranslate" code:code userInfo:@{NSLocalizedDescriptionKey: message}];
}

// A short reason for the note when every engine failed.
static NSString *ApolloComposerTranslateFailureDetail(ApolloComposerTranslateRequest *request) {
    NSError *error = request.lastError;
    NSString *target = ApolloComposerTranslateLanguageName(request.targetCode);
    if ([error.domain isEqualToString:ApolloComposerTranslationErrorDomain]) {
        return error.code == ApolloComposerTranslationErrorEmpty ? @"No translation came back"
                                                                 : @"The translation lost a link or some formatting";
    }
    if (request.lastEngine == ApolloComposerTranslateEngineModel) {
        switch (error.code) {
            case 7:  return @"Apple Intelligence wouldn't translate this";
            case 8:  return @"Too long for Apple Intelligence";
            case 10: return [NSString stringWithFormat:@"Apple Intelligence can't write %@", target];
            case 1: case 2: case 3: case 4: return @"Apple Intelligence isn't available";
            default: break;
        }
    }
    // kApolloTranslationQuotaErrorKey (ApolloTranslation.xm).
    if ([error.userInfo[@"ApolloTranslationQuotaError"] boolValue]) return @"Translation limit reached, try again later";
    return error.localizedDescription.length > 0 ? error.localizedDescription : @"Something went wrong";
}

static void ApolloComposerTranslateRunNextEngine(ApolloComposerTranslateRequest *request);

// Whether `input` is on screen, or on a screen that another one covers for now:
// a post's title while its body is being written, or any field under the photo
// picker. NO once its screen was left or closed.
static BOOL ApolloComposerTranslateInputIsOpen(UIView *input) {
    if (!input) return NO;
    if (input.window) return YES;
    UIViewController *controller = ApolloComposerTranslateOwningController(input);
    UINavigationController *navigation = controller.navigationController;
    if (!navigation || !(navigation.viewIfLoaded.window || navigation.presentedViewController)) return NO;
    while (controller && controller.parentViewController != navigation) controller = controller.parentViewController;
    return controller != nil;
}

static BOOL ApolloComposerTranslateIsCurrent(ApolloComposerTranslateRequest *request) {
    UIView<UITextInput> *input = request.input;
    if (!ApolloComposerTranslateInputIsOpen(input)) return NO;
    NSNumber *generation = objc_getAssociatedObject(input, &kApolloComposerTranslateGenerationKey);
    return generation.unsignedIntegerValue == request.generation;
}

static void ApolloComposerTranslateSetButtonBusy(UIButton *button, BOOL busy) {
    if (!button) return;
    button.alpha = busy ? 0.4 : 1.0;
    ApolloComposerGlassToolbarSetNeedsSync(button);
}

// An answer nobody waits for: the user picked again or put the original back
// (the note has moved on), or left the editor, which its note then says.
static void ApolloComposerTranslateDrop(ApolloComposerTranslateRequest *request) {
    ApolloLog(@"[ComposerTranslate] dropped a translation: a newer request, or the editor closed");
    ApolloComposerTranslatePill *note = request.note;
    if (!note.window || note.token != request.noteToken) return;
    ApolloComposerTranslateSetButtonBusy(request.button, NO);
    ApolloComposerTranslateFillNote(note, @"Translation Not Applied", @"The editor closed before it was ready", NO, YES);
}

static void ApolloComposerTranslateFinish(ApolloComposerTranslateRequest *request, NSString *translatedPart, NSString *engineName) {
    UIView<UITextInput> *input = request.input;
    ApolloComposerTranslateSetButtonBusy(request.button, NO);
    NSString *target = ApolloComposerTranslateLanguageName(request.targetCode);
    NSString *current = ApolloComposerTranslateInputText(input);
    if (![current isEqualToString:request.fullText]) {
        ApolloLog(@"[ComposerTranslate] not applied: the text changed while translating");
        ApolloComposerTranslateShowNote(input, request.bar, @"Translation Not Applied", @"The text changed while it was translating", NO, YES);
        return;
    }
    NSString *original = [request.fullText substringWithRange:request.range];
    if ([translatedPart isEqualToString:original]) {
        ApolloComposerTranslateShowNote(input, request.bar, [NSString stringWithFormat:@"Already in %@", target], nil, NO, NO);
        return;
    }

    UITextPosition *start = [input positionFromPosition:input.beginningOfDocument offset:(NSInteger)request.range.location];
    UITextPosition *end = start ? [input positionFromPosition:start offset:(NSInteger)request.range.length] : nil;
    UITextRange *range = (start && end) ? [input textRangeFromPosition:start toPosition:end] : nil;
    if (!range) {
        ApolloComposerTranslateShowNote(input, request.bar, @"Translation Not Applied", nil, NO, YES);
        return;
    }
    // Through the text system, so the keyboard's Undo restores the original
    // and the composer hears about the change like it does for typing.
    [input replaceRange:range withText:translatedPart];
    if ([input isKindOfClass:[UITextField class]]) {
        [(UITextField *)input sendActionsForControlEvents:UIControlEventEditingChanged];
    }
    NSString *translatedFull = ApolloComposerTranslateInputText(input);
    // Translating a translation: Show Original still means what the user wrote.
    NSArray<NSString *> *undo = objc_getAssociatedObject(input, &kApolloComposerTranslateUndoKey);
    NSString *written = undo.count == 2 && [undo[1] isEqualToString:request.fullText] ? undo[0] : request.fullText;
    objc_setAssociatedObject(input, &kApolloComposerTranslateUndoKey, @[ written, translatedFull ],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloComposerTranslateRememberLanguage(request.targetCode);
    ApolloLog(@"[ComposerTranslate] applied %lu -> %lu chars, %@ -> %@ via %@",
              (unsigned long)original.length, (unsigned long)translatedPart.length,
              request.sourceCode ?: @"?", request.targetCode, engineName);
    ApolloComposerTranslateShowNote(input, request.bar, [NSString stringWithFormat:@"Translated to %@", target], engineName, NO, NO);
}

static void ApolloComposerTranslateFail(ApolloComposerTranslateRequest *request) {
    ApolloComposerTranslateSetButtonBusy(request.button, NO);
    NSString *detail = request.lastError ? ApolloComposerTranslateFailureDetail(request) : @"No translation engine is available";
    ApolloLog(@"[ComposerTranslate] failed %@ -> %@: %@ (%@ #%ld)", request.sourceCode ?: @"?", request.targetCode,
              detail, request.lastError.domain ?: @"-", (long)request.lastError.code);
    ApolloComposerTranslateShowNote(request.input, request.bar, @"Couldn't Translate", detail, NO, YES);
}

static void ApolloComposerTranslateRunEngine(ApolloComposerTranslateRequest *request, ApolloComposerTranslateEngine engine);

// One engine's answer: on to its next text, placeholders back in after the last
// one, or on to the next engine.
static void ApolloComposerTranslateEngineAnswered(ApolloComposerTranslateRequest *request, ApolloComposerTranslateEngine engine,
                                                  NSString *output, NSString *engineName, NSError *error) {
    if (!ApolloComposerTranslateIsCurrent(request)) {
        ApolloComposerTranslateDrop(request);
        return;
    }
    request.lastEngine = engine;
    if (output.length > 0) {
        NSArray<NSString *> *texts = request.payload.engineTexts;
        [request.answers addObject:engine == ApolloComposerTranslateEngineModel
            ? ApolloComposerTranslationCleanModelOutput(output, texts[request.answers.count]) : output];
        if (request.answers.count < texts.count) {
            ApolloComposerTranslateRunEngine(request, engine);
            return;
        }
        NSError *finishError = nil;
        NSString *restored = ApolloComposerTranslationFinish(request.payload, request.answers, &finishError);
        if (restored) {
            ApolloComposerTranslateFinish(request, restored, engineName);
            return;
        }
        error = finishError;
    }
    request.lastError = error ?: ApolloComposerTranslateError(1, @"No translation came back");
    ApolloLog(@"[ComposerTranslate] %@ failed (%@ #%ld), trying the next engine", engineName,
              request.lastError.domain, (long)request.lastError.code);
    ApolloComposerTranslateRunNextEngine(request);
}

static void ApolloComposerTranslateRunNextEngine(ApolloComposerTranslateRequest *request) {
    if (request.engines.count == 0) {
        ApolloComposerTranslateFail(request);
        return;
    }
    ApolloComposerTranslateEngine engine = (ApolloComposerTranslateEngine)request.engines.firstObject.integerValue;
    [request.engines removeObjectAtIndex:0];
    request.answers = [NSMutableArray array];
    ApolloComposerTranslateRunEngine(request, engine);
}

// Asks `engine` for the payload's next text.
static void ApolloComposerTranslateRunEngine(ApolloComposerTranslateRequest *request, ApolloComposerTranslateEngine engine) {
    NSString *text = request.payload.engineTexts[request.answers.count];
    NSString *target = request.targetCode;

    switch (engine) {
        case ApolloComposerTranslateEngineModel: {
#if APOLLO_COMPOSER_TRANSLATE_HAS_SWIFT
            NSString *sourceName = request.sourceCode ? ApolloComposerTranslateLanguageName(request.sourceCode) : @"";
            [ApolloComposerTranslator modelTranslate:text sourceName:sourceName
                                          targetName:ApolloComposerTranslateLanguageName(target)
                                          completion:^(NSString *translated, NSError *error) {
                ApolloComposerTranslateEngineAnswered(request, engine, translated, @"Apple Intelligence", error);
            }];
#else
            ApolloComposerTranslateEngineAnswered(request, engine, nil, @"Apple Intelligence",
                                                  ApolloComposerTranslateError(4, @"Apple Intelligence isn't in this build"));
#endif
            break;
        }
        case ApolloComposerTranslateEngineApple: {
#if APOLLO_COMPOSER_TRANSLATE_HAS_SWIFT
            NSString *source = request.sourceCode;
            if (source.length == 0) {
                ApolloComposerTranslateEngineAnswered(request, engine, nil, @"Apple Translate",
                    ApolloComposerTranslateError(2, @"Couldn't tell which language the text is in"));
                break;
            }
            // Only the explicit Apple choice, or Apple as the Translation
            // provider, may download a language; Automatic otherwise moves on.
            BOOL mayDownload = [ApolloComposerTranslateEngineSetting() isEqualToString:@"apple"] ||
                               [sTranslationProvider isEqualToString:@"apple"];
            [ApolloComposerTranslator appleStatusFrom:source to:target completion:^(NSInteger status) {
                if (!ApolloComposerTranslateIsCurrent(request)) {
                    ApolloComposerTranslateDrop(request);
                    return;
                }
                if (status == 0 || (status == 1 && !mayDownload)) {
                    NSString *message = status == 0
                        ? [NSString stringWithFormat:@"Apple Translate can't translate %@ to %@",
                           ApolloComposerTranslateLanguageName(source), ApolloComposerTranslateLanguageName(target)]
                        : @"Language not downloaded";
                    ApolloComposerTranslateEngineAnswered(request, engine, nil, @"Apple Translate",
                                                          ApolloComposerTranslateError(3, message));
                    return;
                }
                UIViewController *host = ApolloComposerTranslateOwningController(request.input);
                [ApolloComposerTranslator appleTranslate:text from:source to:target host:host
                                              completion:^(NSString *translated, NSError *error) {
                    ApolloComposerTranslateEngineAnswered(request, engine, translated, @"Apple Translate", error);
                }];
            }];
#else
            ApolloComposerTranslateEngineAnswered(request, engine, nil, @"Apple Translate",
                                                  ApolloComposerTranslateError(4, @"Apple Translate isn't in this build"));
#endif
            break;
        }
        case ApolloComposerTranslateEngineOnline: {
            ApolloTranslationTranslateUserText(text, target, ^(NSString *translated, NSString *provider, NSError *error) {
                ApolloComposerTranslateEngineAnswered(request, engine, translated,
                                                      ApolloComposerTranslateProviderName(provider ?: sTranslationProvider), error);
            });
            break;
        }
    }
}

static NSMutableArray<NSNumber *> *ApolloComposerTranslateEngineOrder(NSString *targetCode) {
    NSString *setting = ApolloComposerTranslateEngineSetting();
    NSMutableArray<NSNumber *> *engines = [NSMutableArray array];
    BOOL providerIsApple = [sTranslationProvider isEqualToString:@"apple"];
    if ([setting isEqualToString:@"ai"]) {
        [engines addObject:@(ApolloComposerTranslateEngineModel)];
    } else if ([setting isEqualToString:@"apple"] || ([setting isEqualToString:@"online"] && providerIsApple)) {
        // Apple as the Primary Provider means "keep it on the phone".
        [engines addObject:@(ApolloComposerTranslateEngineApple)];
    } else if ([setting isEqualToString:@"online"]) {
        [engines addObject:@(ApolloComposerTranslateEngineOnline)];
    } else {
        if (ApolloComposerTranslateModelWorthTrying(targetCode)) [engines addObject:@(ApolloComposerTranslateEngineModel)];
        if (ApolloComposerTranslateAppleSupported()) [engines addObject:@(ApolloComposerTranslateEngineApple)];
        if (!providerIsApple) [engines addObject:@(ApolloComposerTranslateEngineOnline)];
    }
    return engines;
}

// A word or two is too little to tell the language (a selected Portuguese
// word read as Spanish at 0.49), and Apple Translate needs the right source.
// For a weakly read selection, use the whole message's language instead,
// unless the message is in the target language: then the selection is the odd
// one out, so its own guess stands.
static NSString *ApolloComposerTranslateSelectionLanguage(NSString *detected, double *confidence, NSString *fullText,
                                                          NSString *targetCode) {
    double own = confidence ? *confidence : 0.0;
    if (detected && own >= 0.7) return detected;
    double fullConfidence = 0.0;
    NSString *fullDetected = ApolloComposerTranslationDetectLanguage(fullText, 0.5, &fullConfidence);
    if (!fullDetected || fullConfidence <= own || [fullDetected isEqualToString:targetCode]) return detected;
    ApolloLog(@"[ComposerTranslate] short selection read as %@(%.2f), using the message's %@(%.2f)",
              detected ?: @"?", own, fullDetected, fullConfidence);
    if (confidence) *confidence = fullConfidence;
    return fullDetected;
}

static void ApolloComposerTranslateStart(UIView *bar, UIButton *button, UIView<UITextInput> *input, NSString *targetCode) {
    if (!input || targetCode.length == 0) return;
    NSString *fullText = ApolloComposerTranslateInputText(input);
    BOOL selectionOnly = NO;
    NSRange range = ApolloComposerTranslateTargetRange(input, fullText, &selectionOnly);
    NSString *part = [fullText substringWithRange:range];
    ApolloComposerTranslationPayload *payload = ApolloComposerTranslationPrepare(part);
    NSString *targetName = ApolloComposerTranslateLanguageName(targetCode);
    if (!payload.hasTranslatableText) {
        ApolloComposerTranslateShowNote(input, bar, @"Nothing to Translate", @"Only links, names or emoji", NO, NO);
        return;
    }

    double confidence = 0.0;
    NSString *detected = ApolloComposerTranslationDetectLanguage(part, 0.3, &confidence);
    if (detected && confidence >= kApolloComposerTranslateSureConfidence && [detected isEqualToString:targetCode]) {
        ApolloComposerTranslateShowNote(input, bar, [NSString stringWithFormat:@"Already in %@", targetName], nil, NO, NO);
        return;
    }
    if ([detected isEqualToString:targetCode]) {
        // A short or mixed text can read as the language it's going into.
        // That guess is no use as a source, so look further.
        ApolloLog(@"[ComposerTranslate] weak guess %@(%.2f) is the target, not using it", detected, confidence);
        detected = nil;
        confidence = 0.0;
    }
    if (selectionOnly) detected = ApolloComposerTranslateSelectionLanguage(detected, &confidence, fullText, targetCode);

    ApolloComposerTranslateRequest *request = [ApolloComposerTranslateRequest new];
    request.input = input;
    request.bar = bar;
    request.button = button;
    request.fullText = fullText;
    request.range = range;
    request.payload = payload;
    request.targetCode = targetCode;
    request.sourceCode = ApolloComposerTranslationSourceLanguage(detected, ApolloComposerTranslateKeyboardLanguage(input),
                                                                 ApolloComposerTranslateDeviceLanguage(), targetCode);
    request.engines = ApolloComposerTranslateEngineOrder(targetCode);
    NSNumber *previous = objc_getAssociatedObject(input, &kApolloComposerTranslateGenerationKey);
    request.generation = previous.unsignedIntegerValue + 1;
    objc_setAssociatedObject(input, &kApolloComposerTranslateGenerationKey, @(request.generation), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    ApolloLog(@"[ComposerTranslate] start %@ %lu chars (%lu kept aside) %@(%.2f) -> %@, engine setting %@, order %@",
              selectionOnly ? @"selection" : @"text", (unsigned long)part.length, (unsigned long)payload.placeholders.count,
              request.sourceCode ?: @"?", confidence, targetCode, ApolloComposerTranslateEngineSetting(),
              [request.engines componentsJoinedByString:@","]);
    ApolloComposerTranslateSetButtonBusy(button, YES);
    request.note = ApolloComposerTranslateShowNote(input, bar, [NSString stringWithFormat:@"Translating to %@…", targetName],
                                                   nil, YES, NO);
    request.noteToken = request.note.token;
    ApolloComposerTranslateRunNextEngine(request);
}

static void ApolloComposerTranslateShowOriginal(UIView *bar, UIView<UITextInput> *input) {
    NSArray<NSString *> *undo = objc_getAssociatedObject(input, &kApolloComposerTranslateUndoKey);
    NSString *current = ApolloComposerTranslateInputText(input);
    if (undo.count != 2 || ![current isEqualToString:undo[1]]) return;
    UITextRange *all = [input textRangeFromPosition:input.beginningOfDocument toPosition:input.endOfDocument];
    if (!all) return;
    // A request still running must not land on top of the restored text.
    ApolloComposerTranslateSetButtonBusy(objc_getAssociatedObject(bar, &kApolloComposerTranslateButtonKey), NO);
    NSNumber *previous = objc_getAssociatedObject(input, &kApolloComposerTranslateGenerationKey);
    objc_setAssociatedObject(input, &kApolloComposerTranslateGenerationKey, @(previous.unsignedIntegerValue + 1),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [input replaceRange:all withText:undo[0]];
    if ([input isKindOfClass:[UITextField class]]) {
        [(UITextField *)input sendActionsForControlEvents:UIControlEventEditingChanged];
    }
    objc_setAssociatedObject(input, &kApolloComposerTranslateUndoKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloLog(@"[ComposerTranslate] restored the original text");
    ApolloComposerTranslateShowNote(input, bar, @"Original Restored", nil, NO, NO);
}

#pragma mark - Menu

// Quick picks, best first: the thread's language, recent picks, then the
// Translation settings' language (or the device's). Never the language the
// text is already in.
static NSArray<NSString *> *ApolloComposerTranslateSuggestions(NSString *source, NSString *thread) {
    NSMutableArray<NSString *> *codes = [NSMutableArray array];
    void (^add)(NSString *) = ^(NSString *code) {
        if (!ApolloComposerTranslateLanguageOffered(code) || [code isEqualToString:source] || [codes containsObject:code]) return;
        if (codes.count < kApolloComposerTranslateSuggestionCount) [codes addObject:code];
    };
    add(thread);
    for (NSString *code in ApolloComposerTranslateRecentLanguages()) add(code);
    add(ApolloComposerTranslationBaseLanguageCode(sTranslationTargetLanguage));
    add(ApolloComposerTranslateDeviceLanguage());
    return codes;
}

// The menu's items for `input`. For the button: Show Original, then the
// languages under a "Translate To" heading (or a note to write something
// first). For an edit menu (`editMenu`): the same, but no heading (the
// submenu it goes in is the heading) and nothing at all when there is no text.
static NSArray<UIMenuElement *> *ApolloComposerTranslateMenuElementsForInput(UIView<UITextInput> *input, UIView *bar,
                                                                           UIButton *button, BOOL editMenu)
    API_AVAILABLE(ios(14.0)) {
    NSString *text = input ? ApolloComposerTranslateInputText(input) : @"";
    BOOL selectionOnly = NO;
    NSRange range = input ? ApolloComposerTranslateTargetRange(input, text, &selectionOnly) : NSMakeRange(0, 0);
    NSString *part = [text substringWithRange:range];
    __weak UIView<UITextInput> *weakInput = input;
    __weak UIView *weakBar = bar;
    __weak UIButton *weakButton = button;

    NSMutableArray<UIMenuElement *> *elements = [NSMutableArray array];
    NSArray<NSString *> *undo = input ? objc_getAssociatedObject(input, &kApolloComposerTranslateUndoKey) : nil;
    if (undo.count == 2 && [text isEqualToString:undo[1]]) {
        [elements addObject:[UIAction actionWithTitle:@"Show Original"
                                                image:[UIImage systemImageNamed:@"arrow.uturn.backward"]
                                           identifier:nil
                                              handler:^(__unused __kindof UIAction *action) {
            if (weakInput) ApolloComposerTranslateShowOriginal(weakBar, weakInput);
        }]];
    }

    // An edit menu offers nothing for words-free text, or for a field that is
    // only a link (the post composer's URL row uses the same cell as the title).
    if (editMenu && (!input || !ApolloComposerTranslationPrepare(part).hasTranslatableText)) return elements;
    if (!input || !ApolloComposerTranslateHasLetters(part)) {
        UIAction *empty = [UIAction actionWithTitle:@"Write something to translate first" image:nil identifier:nil
                                            handler:^(__unused __kindof UIAction *action) {}];
        empty.attributes = UIMenuElementAttributesDisabled;
        [elements addObject:empty];
        return elements;
    }

    double sourceConfidence = 0.0;
    NSString *source = ApolloComposerTranslationDetectLanguage(part, 0.5, &sourceConfidence);
    if (selectionOnly) source = ApolloComposerTranslateSelectionLanguage(source, &sourceConfidence, text, nil);
    NSString *thread = ApolloComposerTranslateThreadLanguageForInput(input);
    // A shaky guess must not hide the likeliest pick: "Vamos Benfica, what a
    // game" reads as Portuguese, and in a Portuguese thread that's the target.
    if (sourceConfidence < kApolloComposerTranslateSureConfidence && [source isEqualToString:thread]) source = nil;
    UIAction *(^languageAction)(NSString *) = ^UIAction *(NSString *code) {
        return [UIAction actionWithTitle:ApolloComposerTranslateLanguageName(code) image:nil identifier:nil
                                 handler:^(__unused __kindof UIAction *action) {
            UIView<UITextInput> *strongInput = weakInput;
            if (strongInput) ApolloComposerTranslateStart(weakBar, weakButton, strongInput, code);
        }];
    };

    NSMutableArray<UIMenuElement *> *quick = [NSMutableArray array];
    for (NSString *code in ApolloComposerTranslateSuggestions(source, thread)) {
        UIAction *action = languageAction(code);
        if ([code isEqualToString:thread]) {
            if (@available(iOS 15.0, *)) action.subtitle = @"Language of this thread";
            action.image = [UIImage systemImageNamed:@"bubble.left.and.bubble.right"];
        }
        [quick addObject:action];
    }

    NSMutableArray<NSDictionary<NSString *, NSString *> *> *options = [NSMutableArray array];
    for (NSDictionary<NSString *, NSString *> *option in ApolloTranslationLanguageOptions()) {
        // Every one, the text's own included: that guess is only right most of the time.
        if ([option[@"code"] length] > 0) [options addObject:option];
    }
    [options sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
    NSMutableArray<UIMenuElement *> *all = [NSMutableArray array];
    for (NSDictionary<NSString *, NSString *> *option in options) [all addObject:languageAction(option[@"code"])];
    UIMenu *allMenu = [UIMenu menuWithTitle:@"All Languages" image:[UIImage systemImageNamed:@"globe"]
                                 identifier:nil options:0 children:all];

    NSString *title = editMenu ? @"" : (selectionOnly ? @"Translate Selection To" : @"Translate To");
    [quick addObject:allMenu];
    [elements addObject:[UIMenu menuWithTitle:title image:nil identifier:nil
                                      options:UIMenuOptionsDisplayInline children:quick]];
    return elements;
}

static NSArray<UIMenuElement *> *ApolloComposerTranslateMenuElements(UIView *bar, UIButton *button) API_AVAILABLE(ios(14.0)) {
    return ApolloComposerTranslateMenuElementsForInput(ApolloComposerTranslateFocusedInput(), bar, button, NO);
}

// iOS 14 has no uncached deferred menus: the button opens an action sheet instead.
@interface ApolloComposerTranslateTapTarget : NSObject
+ (instancetype)shared;
- (void)buttonTapped:(UIButton *)button;
@end

@implementation ApolloComposerTranslateTapTarget

+ (instancetype)shared {
    static ApolloComposerTranslateTapTarget *target;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ target = [ApolloComposerTranslateTapTarget new]; });
    return target;
}

- (void)buttonTapped:(UIButton *)button {
    ApolloComposerTranslateWeakBox *box = objc_getAssociatedObject(button, &kApolloComposerTranslateBarKey);
    UIView *bar = box.object;
    UIView<UITextInput> *input = ApolloComposerTranslateFocusedInput();
    UIViewController *presenter = ApolloComposerTranslateOwningController(input);
    if (!input || !presenter) return;
    if (!ApolloComposerTranslateHasLetters(ApolloComposerTranslateInputText(input))) {
        ApolloComposerTranslateShowNote(input, bar, @"Write something to translate first", nil, NO, NO);
        return;
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Translate To" message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak UIView<UITextInput> *weakInput = input;
    __weak UIView *weakBar = bar;
    __weak UIButton *weakButton = button;
    for (NSDictionary<NSString *, NSString *> *option in ApolloTranslationLanguageOptions()) {
        NSString *code = option[@"code"];
        if (code.length == 0) continue;
        [sheet addAction:[UIAlertAction actionWithTitle:option[@"name"] style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            if (weakInput) ApolloComposerTranslateStart(weakBar, weakButton, weakInput, code);
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = button;
    sheet.popoverPresentationController.sourceRect = button.bounds;
    [presenter presentViewController:sheet animated:YES completion:nil];
}

@end

#pragma mark - Button

static UIButton *ApolloComposerTranslateMakeButton(UIView *bar) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.accessibilityIdentifier = ApolloComposerTranslateButtonIdentifier;
    button.accessibilityLabel = @"Translate";
    button.accessibilityHint = @"Translates what you wrote into another language";
    // The translate symbol is much wider than it is tall, so it's sized by
    // height: at 14pt it stands as tall as the B (20pt) and 27pt wide, next to
    // Apollo's 24pt icons. The globe (iOS without that symbol) is square.
    UIImage *image = [UIImage systemImageNamed:@"translate" withConfiguration:
                      [UIImageSymbolConfiguration configurationWithPointSize:14.0 weight:UIImageSymbolWeightRegular]]
        ?: [UIImage systemImageNamed:@"globe" withConfiguration:
            [UIImageSymbolConfiguration configurationWithPointSize:17.0 weight:UIImageSymbolWeightRegular]];
    [button setImage:image forState:UIControlStateNormal];
    UIView *camera = ApolloSendObject(bar, @selector(cameraButton));
    button.tintColor = ApolloThemeAccentColor() ?: camera.tintColor;
    ApolloComposerTranslateWeakBox *box = [ApolloComposerTranslateWeakBox new];
    box.object = bar;
    objc_setAssociatedObject(button, &kApolloComposerTranslateBarKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if (@available(iOS 15.0, *)) {
        __weak UIView *weakBar = bar;
        __weak UIButton *weakButton = button;
        UIDeferredMenuElement *deferred = [UIDeferredMenuElement elementWithUncachedProvider:
            ^(void (^completion)(NSArray<UIMenuElement *> *)) {
                completion(ApolloComposerTranslateMenuElements(weakBar, weakButton));
            }];
        button.menu = [UIMenu menuWithChildren:@[ deferred ]];
        button.showsMenuAsPrimaryAction = YES;
    } else {
        [button addTarget:[ApolloComposerTranslateTapTarget shared] action:@selector(buttonTapped:)
         forControlEvents:UIControlEventTouchUpInside];
    }
    return button;
}

// Puts the button in Apollo's row (or takes it out when the setting is off).
// Constraints only pin its size and height; its place in the row is the row
// fit's job (ApolloMarkdownToolbarRefitRow).
static void ApolloComposerTranslateInstallButton(UIView *bar) {
    UIView *row = ApolloSendObject(bar, @selector(mainActionButtonsView));
    UIButton *button = objc_getAssociatedObject(bar, &kApolloComposerTranslateButtonKey);
    if (!sComposerTranslateButton || ![row isKindOfClass:[UIView class]]) {
        if (button.superview) {
            [button removeFromSuperview];
            ApolloComposerGlassToolbarSetNeedsSync(row);
        }
        return;
    }
    if (button && button.superview == row) return;

    UIView *reference = ApolloSendObject(bar, @selector(moreButton));
    if (![reference isKindOfClass:[UIView class]] || ![reference isDescendantOfView:row]) {
        reference = ApolloSendObject(bar, @selector(cameraButton));
    }
    if (![reference isKindOfClass:[UIView class]] || ![reference isDescendantOfView:row]) return;

    if (!button) {
        button = ApolloComposerTranslateMakeButton(bar);
        objc_setAssociatedObject(bar, &kApolloComposerTranslateButtonKey, button, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [button removeFromSuperview];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    if ([row isKindOfClass:[UIStackView class]]) {
        UIStackView *stack = (UIStackView *)row;
        NSUInteger index = [stack.arrangedSubviews indexOfObject:reference];
        [stack insertArrangedSubview:button atIndex:index == NSNotFound ? stack.arrangedSubviews.count : index];
        [NSLayoutConstraint activateConstraints:@[
            [button.widthAnchor constraintEqualToAnchor:reference.widthAnchor],
            [button.heightAnchor constraintEqualToAnchor:reference.heightAnchor],
        ]];
    } else {
        [row addSubview:button];
        [NSLayoutConstraint activateConstraints:@[
            [button.widthAnchor constraintEqualToAnchor:reference.widthAnchor],
            [button.heightAnchor constraintEqualToAnchor:reference.heightAnchor],
            [button.centerYAnchor constraintEqualToAnchor:reference.centerYAnchor],
            [button.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        ]];
    }
    ApolloLog(@"[ComposerTranslate] button added to %@ next to %@", NSStringFromClass(row.class),
              reference.accessibilityLabel ?: NSStringFromClass(reference.class));
    ApolloComposerGlassToolbarSetNeedsSync(button);
}

%hook _TtC6Apollo20QuickBarKeyboardView

- (void)didMoveToWindow {
    %orig;
    if (((UIView *)self).window) ApolloComposerTranslateInstallButton((UIView *)self);
}

- (void)layoutSubviews {
    %orig;
    UIView *bar = (UIView *)self;
    UIView *row = ApolloSendObject(bar, @selector(mainActionButtonsView));
    UIButton *button = objc_getAssociatedObject(bar, &kApolloComposerTranslateButtonKey);
    BOOL wanted = sComposerTranslateButton && row != nil;
    if (wanted != (button.superview != nil)) {
        // Not from inside this layout pass: installing adds constraints.
        __weak UIView *weakBar = bar;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIView *strongBar = weakBar;
            if (strongBar.window) ApolloComposerTranslateInstallButton(strongBar);
        });
    }
    if (![row isKindOfClass:[UIView class]] || [row isKindOfClass:[UIStackView class]]) return;
    // The row's own pass places Apollo's buttons; fit after it, so a width
    // change (rotation, the iPhone Duo folding) re-spaces from fresh frames.
    [row layoutIfNeeded];
    ApolloMarkdownToolbarRefitRow(row);
}

%end

#pragma mark - Post title

// The post composer's title is a text view (Apollo.PlaceHolderTextView) in a
// TextViewTableViewCell, with no button row (only the body editor has one), so
// its edit menu gets the same choices: Show Original and a Translate To…
// submenu, after the first group of the system's items. An empty title (its
// "Title" placeholder is drawn, not text) gets nothing. nil keeps the system
// menu as it is.
static UIMenu *ApolloComposerTranslateTitleMenu(UITextView *textView, NSArray<UIMenuElement *> *suggested)
    API_AVAILABLE(ios(16.0)) {
    if (!sComposerTranslateButton || ![textView isKindOfClass:[UITextView class]] || !textView.isEditable ||
        textView.keyboardType == UIKeyboardTypeURL) {
        return nil;
    }
    static Class cellClass;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cellClass = objc_getClass("_TtC6Apollo21TextViewTableViewCell"); });
    BOOL inTitleCell = NO;
    for (UIView *view = textView.superview; view; view = view.superview) {
        if (cellClass && [view isKindOfClass:cellClass]) {
            inTitleCell = YES;
            break;
        }
    }
    if (!inTitleCell) return nil;

    NSArray<UIMenuElement *> *elements = ApolloComposerTranslateMenuElementsForInput((UIView<UITextInput> *)textView,
                                                                                    nil, nil, YES);
    NSMutableArray<UIMenuElement *> *ours = [NSMutableArray array];
    NSMutableArray<UIMenuElement *> *languages = [NSMutableArray array];
    for (UIMenuElement *element in elements) {
        if ([element isKindOfClass:[UIMenu class]]) [languages addObject:element];
        else [ours addObject:element];
    }
    if (languages.count > 0) {
        [ours addObject:[UIMenu menuWithTitle:@"Translate To…" image:[UIImage systemImageNamed:@"translate"]
                                   identifier:nil options:0 children:languages]];
    }
    if (ours.count == 0) return nil;
    ApolloLog(@"[ComposerTranslate] title edit menu: %lu chars, %lu item(s) added",
              (unsigned long)textView.text.length, (unsigned long)ours.count);
    NSMutableArray<UIMenuElement *> *children = [suggested ?: @[] mutableCopy];
    NSUInteger index = MIN((NSUInteger)1, children.count);
    [children insertObjects:ours atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(index, ours.count)]];
    return [UIMenu menuWithChildren:children];
}

// ComposePostViewController is the title's text view delegate and has no
// edit-menu method of its own (only textViewDidChange: and friends). iOS 26
// asks the ranges variant instead when the app is built against its SDK (the
// Liquid Glass builds); older builds and systems ask the single-range one.
%hook _TtC6Apollo25ComposePostViewController

%new
- (UIMenu *)textView:(UITextView *)textView editMenuForTextInRange:(NSRange)range
    suggestedActions:(NSArray<UIMenuElement *> *)suggestedActions {
    if (@available(iOS 16.0, *)) {
        return ApolloComposerTranslateTitleMenu(textView, suggestedActions);
    }
    return nil;
}

%new
- (UIMenu *)textView:(UITextView *)textView editMenuForTextInRanges:(NSArray<NSValue *> *)ranges
    suggestedActions:(NSArray<UIMenuElement *> *)suggestedActions {
    if (@available(iOS 16.0, *)) {
        return ApolloComposerTranslateTitleMenu(textView, suggestedActions);
    }
    return nil;
}

%end

%ctor {
    %init;
    ApolloLog(@"[ComposerTranslate] hook installed: QuickBarKeyboardView didMoveToWindow / layoutSubviews (Translate button), "
              @"ComposePostViewController textView:editMenuForTextInRange(s):suggestedActions: (title menu)");
}
