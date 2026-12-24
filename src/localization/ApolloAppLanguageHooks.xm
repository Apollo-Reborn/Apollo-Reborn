// The app in the reader's language: swaps Apollo's English UI text for its
// translation as it is drawn (see ApolloAppLanguage.h). Installed only when the
// app runs in another language; in English this file does nothing.
//
// Two rules keep the rest of the code base unaware of it:
//
// 1. Code that reads text back sees English. Apollo, Eureka and this tweak match
//    rows, menus and titles by their English text in more than a hundred places,
//    so a label answers its own app with the original and everybody else (UIKit,
//    Texture's layout, VoiceOver) with what is on screen.
// 2. Only the app's own text is looked up. Posts, comments, usernames and
//    subreddit names are skipped by where they are shown, not by what they say:
//    a post titled "Settings" stays as its author wrote it.
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <execinfo.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloSpelling.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloTextureDecls.h"
#import "localization/ApolloAppLanguage.h"
#import "localization/ApolloAppLanguageDownload.h"
#import "localization/ApolloUICatalog.h"

static ApolloUICatalog *sUICatalog;

#pragma mark - Who is asking

typedef struct { uintptr_t start, end; } ApolloCodeRange;
static ApolloCodeRange sAppCode[8];
static int sAppCodeCount;

static void ApolloAddAppCode(const struct mach_header *header) {
    if (!header || sAppCodeCount == (int)(sizeof(sAppCode) / sizeof(sAppCode[0]))) return;
    unsigned long size = 0;
    uint8_t *start = getsegmentdata((const struct mach_header_64 *)header, "__TEXT", &size);
    if (start) sAppCode[sAppCodeCount++] = (ApolloCodeRange){ (uintptr_t)start, (uintptr_t)start + size };
}

// Apollo, this tweak, and Eureka (Apollo's settings rows). Texture is not in the
// list: it lays text out and must see what is on screen.
static void ApolloFindAppCode(void) {
    Dl_info info;
    if (dladdr((const void *)&ApolloFindAppCode, &info)) ApolloAddAppCode((const struct mach_header *)info.dli_fbase);
    const char *classes[] = { "_TtC6Apollo19ApolloTableViewCell", "_TtC6Eureka18FormViewController" };
    for (size_t i = 0; i < sizeof(classes) / sizeof(classes[0]); i++) {
        Class cls = objc_getClass(classes[i]);
        if (cls && dladdr((__bridge const void *)cls, &info)) ApolloAddAppCode((const struct mach_header *)info.dli_fbase);
    }
}

static inline BOOL ApolloIsAppCode(const void *address) {
    uintptr_t pc = (uintptr_t)__builtin_extract_return_addr((void *)address);
    for (int i = 0; i < sAppCodeCount; i++) if (pc >= sAppCode[i].start && pc < sAppCode[i].end) return YES;
    return NO;
}

#define APOLLO_ASKED_BY_APP ApolloIsAppCode(__builtin_return_address(0))

#pragma mark - What was translated

@interface ApolloTranslatedText : NSObject {
@public
    id _source;             // NSString or NSAttributedString, as the app set it
    NSString *_translated;  // what went on screen
}
@end
@implementation ApolloTranslatedText
@end

static char kTranslatedTextKey, kUserContentKey; // kUserContentKey: @YES, or @NO for a name

static void ApolloRemember(id object, id source, NSString *translated) {
    if (!translated) {
        ApolloTranslatedText *entry = objc_getAssociatedObject(object, &kTranslatedTextKey);
        if (!entry) return;
        // UIKit sets a label's own text again when it restyles it.
        NSString *text = [source isKindOfClass:NSAttributedString.class] ? [source string] : source;
        if (![entry->_translated isEqualToString:text]) objc_setAssociatedObject(object, &kTranslatedTextKey, nil, OBJC_ASSOCIATION_RETAIN);
        return;
    }
    ApolloTranslatedText *entry = [ApolloTranslatedText new];
    entry->_source = [source copy];
    entry->_translated = [translated copy];
    objc_setAssociatedObject(object, &kTranslatedTextKey, entry, OBJC_ASSOCIATION_RETAIN);
}

// What the app set, if the object still shows its translation.
static id ApolloSourceShown(id object, NSString *shown) {
    ApolloTranslatedText *entry = objc_getAssociatedObject(object, &kTranslatedTextKey);
    return entry && [entry->_translated isEqualToString:shown] ? entry->_source : nil;
}

// iOS sizes a button by its title, not by its label, so buttons are translated
// as a whole and hand their label a finished translation. This is how such a
// label still knows what the app called it.
static NSCache<NSString *, NSString *> *sSourceByTranslation;

static char kNotedSourcesKey;

// Two English texts can share a translation ("More" and "More…"), so what `owner`
// itself was given counts first. Code that sets a title only when it isn't the
// right one already would otherwise set it again and again.
static void ApolloNoteTranslation(id owner, NSString *translated, NSString *source) {
    if (!translated.length || !source.length) return;
    @synchronized (sSourceByTranslation) {
        NSMutableDictionary<NSString *, NSString *> *own = objc_getAssociatedObject(owner, &kNotedSourcesKey);
        if (!own) objc_setAssociatedObject(owner, &kNotedSourcesKey, own = [NSMutableDictionary dictionary], OBJC_ASSOCIATION_RETAIN);
        if (own.count >= 8 && !own[translated]) [own removeAllObjects];
        own[translated] = source;
    }
    if (source.length <= 60) [sSourceByTranslation setObject:source forKey:translated];
}

static void ApolloAdoptTranslation(UILabel *label, NSString *shown) {
    static Class plain, cell;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ plain = UILabel.class; cell = NSClassFromString(@"UITableViewLabel"); });
    Class cls = object_getClass(label);
    if (!shown.length || cls == plain || cls == cell || objc_getAssociatedObject(label, &kTranslatedTextKey)) return;
    NSString *source = [sSourceByTranslation objectForKey:shown];
    if (source) ApolloRemember(label, source, shown);
}

static NSAttributedString *ApolloSourceAttributed(id source, NSAttributedString *shown) {
    if ([source isKindOfClass:NSAttributedString.class]) return source;
    NSDictionary *attributes = shown.length ? [shown attributesAtIndex:0 effectiveRange:NULL] : nil;
    return [[NSAttributedString alloc] initWithString:source attributes:attributes];
}

#if APOLLO_SIM_BUILD
// APOLLO_LANGUAGE_MISSES=1 lists the text that reached the screen without a
// translation, which is how gaps in the catalog are found.
static void ApolloNoteMiss(id owner, NSString *text) {
    static NSMutableSet *seen;
    static NSFileHandle *file;
    static dispatch_once_t once;
    static BOOL enabled;
    dispatch_once(&once, ^{
        enabled = getenv("APOLLO_LANGUAGE_MISSES") != NULL;
        if (!enabled) return;
        seen = [NSMutableSet set];
        NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/language-misses.tsv"];
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) [NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:nil];
        file = [NSFileHandle fileHandleForWritingAtPath:path];
        [file seekToEndOfFile];
    });
    if (!enabled || text.length < 2) return;
    @synchronized (seen) {
        if ([seen containsObject:text]) return;
        [seen addObject:text];
        NSData *json = [NSJSONSerialization dataWithJSONObject:@[ NSStringFromClass([owner class]), text ] options:0 error:NULL];
        [file writeData:json];
        [file writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
    }
}
#else
#define ApolloNoteMiss(owner, text)
#endif

#pragma mark - Labels

// Apollo's own feeds share their label with subreddit names.
static BOOL ApolloIsBuiltInFeedName(NSString *text) {
    static NSSet<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[ @"Home", @"Popular Posts", @"All Posts", @"Popular", @"All", @"Moderator Posts",
                                       @"Saved", @"Hidden", @"Upvoted", @"Friends", @"Subreddits", @"Search" ]];
    });
    return [names containsObject:text];
}

// "someone", but not "by someone": names have no spaces.
static BOOL ApolloIsLoneName(NSString *text) {
    static NSCharacterSet *around;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        around = [NSCharacterSet characterSetWithCharactersInString:@" \u00A0\n\uFFFC"]; // U+FFFC: an avatar
    });
    NSString *name = [text stringByTrimmingCharactersInSet:around];
    return [name rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet].location == NSNotFound;
}

static BOOL ApolloShowsUserContent(id object, NSString *text) {
    NSNumber *marked = objc_getAssociatedObject(object, &kUserContentKey);
    if (marked) return marked.boolValue || (ApolloIsLoneName(text) && !([object isKindOfClass:UILabel.class] && ApolloIsBuiltInFeedName(text)));
    return ApolloSpellingIsExcluded(object) && !ApolloIsBuiltInFeedName(text);
}

static NSString *ApolloSourceOfTitle(id owner, NSString *title) {
    if (!title.length) return title;
    @synchronized (sSourceByTranslation) {
        NSDictionary<NSString *, NSString *> *own = objc_getAssociatedObject(owner, &kNotedSourcesKey);
        if (own[title]) return own[title];
    }
    return [sSourceByTranslation objectForKey:title] ?: title;
}

static NSString *ApolloTranslationFor(id owner, NSString *text) {
    if (![text isKindOfClass:NSString.class]) return nil;
    if (ApolloShowsUserContent(owner, text)) return nil;
    NSString *translated = [sUICatalog translationForText:text];
    if (!translated) ApolloNoteMiss(owner, text);
    return translated;
}

static NSAttributedString *ApolloAttributedTranslationFor(id owner, NSAttributedString *text) {
    if (![text isKindOfClass:NSAttributedString.class] || text.length == 0) return nil;
    if (ApolloShowsUserContent(owner, text.string)) return nil;
    NSAttributedString *translated = [sUICatalog translationForAttributedText:text];
    if (!translated) ApolloNoteMiss(owner, text.string);
    return translated;
}

// `owner` is the view or the element that carries the text; a Texture view answers for its node.
static NSString *ApolloSpokenText(id owner, NSString *text) {
    if (![text isKindOfClass:NSString.class]) return text;
    NSString *translated = [sUICatalog spokenTranslationForText:text];
    if (!translated) return text;
    id carrier = owner;
    for (NSString *name in @[ @"asyncdisplaykit_node", @"node" ]) {
        SEL selector = NSSelectorFromString(name);
        if (![owner respondsToSelector:selector]) continue;
        owner = ((id (*)(id, SEL))objc_msgSend)(owner, selector) ?: owner;
        break;
    }
    if (ApolloShowsUserContent(owner, text)) return text;
    if (carrier) ApolloNoteTranslation(carrier, translated, text);
    return translated;
}

static id ApolloSpoken(id owner, id text) {
    if (![text isKindOfClass:NSAttributedString.class]) return ApolloSpokenText(owner, text);
    NSString *source = [text string], *translated = ApolloSpokenText(owner, source);
    return translated == source || !source.length ? text
        : [[NSAttributedString alloc] initWithString:translated attributes:[text attributesAtIndex:0 effectiveRange:NULL]];
}

// Views and the elements Texture makes for its nodes. Where a class has no setter
// of its own, ours calls whatever NSObject has at that moment: VoiceOver swaps
// those when it starts, and a hook's %orig would keep the old ones.
static void ApolloHookSpokenTextSetters(void) {
    for (Class cls in @[ UIView.class, UIAccessibilityElement.class ]) {
        for (NSString *name in @[ @"setAccessibilityLabel:", @"setAccessibilityHint:", @"setAccessibilityValue:",
                                  @"setAccessibilityAttributedLabel:", @"setAccessibilityAttributedHint:", @"setAccessibilityAttributedValue:" ]) {
            SEL selector = NSSelectorFromString(name);
            IMP setter = imp_implementationWithBlock(^(id object, id text) {
                struct objc_super parent = { object, class_getSuperclass(cls) };
                ((void (*)(struct objc_super *, SEL, id))objc_msgSendSuper)(&parent, selector, ApolloSpoken(object, text));
            });
            if (class_addMethod(cls, selector, setter, "v@:@")) continue;
            imp_removeBlock(setter);
            Method method = class_getInstanceMethod(cls, selector);
            void (*original)(id, SEL, id) = (void (*)(id, SEL, id))method_getImplementation(method);
            method_setImplementation(method, imp_implementationWithBlock(^(id object, id text) {
                original(object, selector, ApolloSpoken(object, text));
            }));
        }
    }
}

// With VoiceOver on, iOS puts its own methods in front of ours, so a label the app
// asks for is asked for by iOS. This looks past those.
static BOOL ApolloIsSpeechAskedByApp(const void *caller) {
    if (ApolloIsAppCode(caller)) return YES;
    void *frames[16];
    int count = backtrace(frames, 16), i = 0;
    while (i < count && frames[i] != caller) i++;
    for (; i < count; i++) {
        if (ApolloIsAppCode(frames[i])) return YES;
        Dl_info info;
        if (!dladdr(frames[i], &info) || !info.dli_fname) return NO;
        if (!strstr(info.dli_fname, ".axbundle") && !strstr(info.dli_fname, "ccessibility")) return NO;
    }
    return NO;
}

// The app's own reads get the English back; VoiceOver gets what was set.
static NSString *ApolloReadSpokenText(id owner, const void *caller, NSString *(^read)(void)) {
    static __thread int depth; // one of these methods may call another
    BOOL app = depth == 0 && ApolloIsSpeechAskedByApp(caller);
    depth++;
    NSString *text = read();
    depth--;
    return app && [text isKindOfClass:NSString.class] ? ApolloSourceOfTitle(owner, text) : text;
}

static void ApolloHookSpokenTextGetters(void) {
    for (Class cls in @[ UIView.class, UIAccessibilityElement.class ]) {
        for (NSString *name in @[ @"accessibilityLabel", @"accessibilityValue" ]) {
            SEL selector = NSSelectorFromString(name);
            IMP getter = imp_implementationWithBlock(^NSString *(id object) {
                return ApolloReadSpokenText(object, __builtin_return_address(0), ^{
                    struct objc_super parent = { object, class_getSuperclass(cls) };
                    return ((NSString *(*)(struct objc_super *, SEL))objc_msgSendSuper)(&parent, selector);
                });
            });
            if (class_addMethod(cls, selector, getter, "@@:")) continue;
            imp_removeBlock(getter);
            Method method = class_getInstanceMethod(cls, selector);
            NSString *(*original)(id, SEL) = (NSString *(*)(id, SEL))method_getImplementation(method);
            method_setImplementation(method, imp_implementationWithBlock(^NSString *(id object) {
                return ApolloReadSpokenText(object, __builtin_return_address(0), ^{ return original(object, selector); });
            }));
        }
    }
}

static void ApolloTranslateActivityTitle(Class cls) {
    static NSMutableSet<Class> *wrapped;
    if (!wrapped) wrapped = [NSMutableSet set];
    SEL selector = @selector(activityTitle);
    // The class that has the method, so a shared parent isn't translated twice.
    Method method = class_getInstanceMethod(cls, selector);
    while (class_getInstanceMethod(class_getSuperclass(cls), selector) == method) cls = class_getSuperclass(cls);
    if (cls == UIActivity.class || [wrapped containsObject:cls]) return;
    [wrapped addObject:cls];
    NSString *(*original)(id, SEL) = (NSString *(*)(id, SEL))method_getImplementation(method);
    if (!ApolloIsAppCode((const void *)original)) return; // iOS translates its own
    method_setImplementation(method, imp_implementationWithBlock(^NSString *(id activity) {
        return ApolloLocalizedUIText(original(activity, selector));
    }));
}

%group AppLanguage

%hook UILabel
- (void)setText:(NSString *)text {
    NSString *translated = ApolloTranslationFor(self, text);
    if (translated) %orig(translated);
    else %orig;
    ApolloRemember(self, text, translated);
    if (!translated) ApolloAdoptTranslation(self, text);
}
- (void)setAttributedText:(NSAttributedString *)text {
    NSAttributedString *translated = ApolloAttributedTranslationFor(self, text);
    if (translated) %orig(translated);
    else %orig;
    ApolloRemember(self, text, translated.string);
    if (!translated) ApolloAdoptTranslation(self, text.string);
}
%end

%hook UIButton
- (void)setTitle:(NSString *)title forState:(UIControlState)state {
    NSString *translated = ApolloTranslationFor(self, title);
    ApolloNoteTranslation(self, translated, title);
    if (translated) %orig(translated, state);
    else %orig;
}
- (void)setAttributedTitle:(NSAttributedString *)title forState:(UIControlState)state {
    NSAttributedString *translated = ApolloAttributedTranslationFor(self, title);
    ApolloNoteTranslation(self, translated.string, title.string);
    if (translated) %orig(translated, state);
    else %orig;
}
- (void)setConfiguration:(UIButtonConfiguration *)configuration {
    if (!configuration) { %orig; return; }
    NSAttributedString *title = configuration.attributedTitle, *subtitle = configuration.attributedSubtitle;
    NSAttributedString *newTitle = ApolloAttributedTranslationFor(self, title), *newSubtitle = ApolloAttributedTranslationFor(self, subtitle);
    if (!newTitle && !newSubtitle) { %orig; return; }
    UIButtonConfiguration *translated = [configuration copy];
    if (newTitle) translated.attributedTitle = newTitle;
    if (newSubtitle) translated.attributedSubtitle = newSubtitle;
    ApolloNoteTranslation(self, newTitle.string, title.string);
    ApolloNoteTranslation(self, newSubtitle.string, subtitle.string);
    %orig(translated);
}
%end

%hook UIBarButtonItem
- (void)setTitle:(NSString *)title {
    NSString *translated = ApolloTranslationFor(self, title);
    ApolloNoteTranslation(self, translated, title);
    if (translated) %orig(translated);
    else %orig;
}
%end

%hook UISegmentedControl
- (void)setTitle:(NSString *)title forSegmentAtIndex:(NSUInteger)segment {
    NSString *translated = ApolloTranslationFor(self, title);
    ApolloNoteTranslation(self, translated, title);
    if (translated) %orig(translated, segment);
    else %orig;
}
- (void)insertSegmentWithTitle:(NSString *)title atIndex:(NSUInteger)segment animated:(BOOL)animated {
    NSString *translated = ApolloTranslationFor(self, title);
    ApolloNoteTranslation(self, translated, title);
    if (translated) %orig(translated, segment, animated);
    else %orig;
}
%end

// Read-only text views are footers and notices; an editable one holds what
// somebody is typing.
%hook UITextView
- (void)setText:(NSString *)text {
    NSString *translated = self.isEditable ? nil : ApolloTranslationFor(self, text);
    if (translated) %orig(translated);
    else %orig;
    ApolloRemember(self, text, translated);
}
- (void)setAttributedText:(NSAttributedString *)text {
    NSAttributedString *translated = self.isEditable ? nil : ApolloAttributedTranslationFor(self, text);
    if (translated) %orig(translated);
    else %orig;
    ApolloRemember(self, text, translated.string);
}
- (void)setEditable:(BOOL)editable {
    BOOL was = self.isEditable;
    %orig;
    if (was && !editable && self.attributedText.length) self.attributedText = self.attributedText;
}
%end

#pragma mark - Texture

%hook ASTextNode
- (void)setAttributedText:(NSAttributedString *)text {
    NSAttributedString *translated = ApolloAttributedTranslationFor(self, text);
    if (translated) %orig(translated);
    else %orig;
    ApolloRemember(self, text, translated.string);
}
%end

%hook ASTextNode2
- (void)setAttributedText:(NSAttributedString *)text {
    NSAttributedString *translated = ApolloAttributedTranslationFor(self, text);
    if (translated) %orig(translated);
    else %orig;
    ApolloRemember(self, text, translated.string);
}
%end

%hook ASEditableTextNode
- (void)setAttributedPlaceholderText:(NSAttributedString *)text {
    NSAttributedString *translated = ApolloAttributedTranslationFor(self, text);
    if (translated) %orig(translated);
    else %orig;
}
%end

#pragma mark - Text handed to iOS

// Not NSBundle's localizedStringForKey: the app compares its rows with what that
// returns, and the labels translate it anyway.

%hook UIApplicationShortcutItem
- (instancetype)initWithType:(NSString *)type localizedTitle:(NSString *)title localizedSubtitle:(NSString *)subtitle icon:(UIApplicationShortcutIcon *)icon userInfo:(NSDictionary *)userInfo {
    return %orig(type, ApolloLocalizedUIText(title), ApolloLocalizedUIText(subtitle), icon, userInfo);
}
%end

// VoiceOver: these, ApolloHookSpokenTextSetters, and a row that is read as a whole.
%hook UIBarButtonItem
- (void)setAccessibilityLabel:(NSString *)label { %orig(ApolloSpokenText(self, label)); }
%end

%hook UITabBarItem
- (void)setAccessibilityLabel:(NSString *)label { %orig(ApolloSpokenText(self, label)); }
%end

%hook _ASTableViewCell
- (NSString *)accessibilityLabel { return ApolloSpokenText(nil, %orig); }
- (NSString *)accessibilityHint { return ApolloSpokenText(nil, %orig); }
%end

// The app's own buttons in the share sheet ("Copy Text"): each is a class with a
// title method, so the ones a sheet is given are wrapped the first time they appear.
%hook UIActivityViewController
- (instancetype)initWithActivityItems:(NSArray *)items applicationActivities:(NSArray *)activities {
    for (UIActivity *activity in activities) ApolloTranslateActivityTitle([activity class]);
    return %orig;
}
%end

%hook UNMutableNotificationContent
- (void)setTitle:(NSString *)title { %orig(ApolloLocalizedUIText(title)); }
- (void)setBody:(NSString *)body { %orig(ApolloLocalizedUIText(body)); }
%end

%end

#pragma mark - Reading text back

// Everything that depends on who is asking. Installed after every other hook in
// the tweak (ApolloAppLanguageReading.m): behind another hook, iOS's own call
// would arrive here from our code and get the English text.
%group AppLanguageReading

%hook UILabel
- (NSString *)text {
    BOOL app = APOLLO_ASKED_BY_APP;
    NSString *shown = %orig;
    id source = app ? ApolloSourceShown(self, shown) : nil;
    if (!source) return shown;
    return [source isKindOfClass:NSAttributedString.class] ? [source string] : source;
}
- (NSAttributedString *)attributedText {
    BOOL app = APOLLO_ASKED_BY_APP;
    NSAttributedString *shown = %orig;
    id source = app ? ApolloSourceShown(self, shown.string) : nil;
    return source ? ApolloSourceAttributed(source, shown) : shown;
}
%end

%hook ASTextNode
- (NSAttributedString *)attributedText {
    BOOL app = APOLLO_ASKED_BY_APP;
    NSAttributedString *shown = %orig;
    id source = app ? ApolloSourceShown(self, shown.string) : nil;
    return source ? ApolloSourceAttributed(source, shown) : shown;
}
%end

%hook ASTextNode2
- (NSAttributedString *)attributedText {
    BOOL app = APOLLO_ASKED_BY_APP;
    NSAttributedString *shown = %orig;
    id source = app ? ApolloSourceShown(self, shown.string) : nil;
    return source ? ApolloSourceAttributed(source, shown) : shown;
}
%end

%hook UIButton
- (NSString *)titleForState:(UIControlState)state {
    BOOL app = APOLLO_ASKED_BY_APP;
    NSString *title = %orig;
    return app ? ApolloSourceOfTitle(self, title) : title;
}
- (NSString *)currentTitle {
    BOOL app = APOLLO_ASKED_BY_APP;
    NSString *title = %orig;
    return app ? ApolloSourceOfTitle(self, title) : title;
}
%end

%hook UIBarButtonItem
- (NSString *)title {
    BOOL app = APOLLO_ASKED_BY_APP;
    NSString *title = %orig;
    return app ? ApolloSourceOfTitle(self, title) : title;
}
%end

%hook UISegmentedControl
- (NSString *)titleForSegmentAtIndex:(NSUInteger)segment {
    BOOL app = APOLLO_ASKED_BY_APP;
    NSString *title = %orig;
    return app ? ApolloSourceOfTitle(self, title) : title;
}
%end

#pragma mark - Text that is measured or drawn without a label

%hook NSString
- (CGSize)sizeWithAttributes:(NSDictionary *)attributes {
    NSString *translated = APOLLO_ASKED_BY_APP ? [sUICatalog translationForText:self] : nil;
    return translated ? [translated sizeWithAttributes:attributes] : %orig;
}
- (CGRect)boundingRectWithSize:(CGSize)size options:(NSStringDrawingOptions)options attributes:(NSDictionary *)attributes context:(NSStringDrawingContext *)context {
    NSString *translated = APOLLO_ASKED_BY_APP ? [sUICatalog translationForText:self] : nil;
    return translated ? [translated boundingRectWithSize:size options:options attributes:attributes context:context] : %orig;
}
- (void)drawAtPoint:(CGPoint)point withAttributes:(NSDictionary *)attributes {
    NSString *translated = APOLLO_ASKED_BY_APP ? [sUICatalog translationForText:self] : nil;
    if (translated) [translated drawAtPoint:point withAttributes:attributes];
    else %orig;
}
- (void)drawInRect:(CGRect)rect withAttributes:(NSDictionary *)attributes {
    NSString *translated = APOLLO_ASKED_BY_APP ? [sUICatalog translationForText:self] : nil;
    if (translated) [translated drawInRect:rect withAttributes:attributes];
    else %orig;
}
%end

%hook NSAttributedString
- (CGRect)boundingRectWithSize:(CGSize)size options:(NSStringDrawingOptions)options context:(NSStringDrawingContext *)context {
    NSAttributedString *translated = APOLLO_ASKED_BY_APP ? [sUICatalog translationForAttributedText:self] : nil;
    return translated ? [translated boundingRectWithSize:size options:options context:context] : %orig;
}
- (CGSize)size {
    NSAttributedString *translated = APOLLO_ASKED_BY_APP ? [sUICatalog translationForAttributedText:self] : nil;
    return translated ? [translated size] : %orig;
}
%end

#pragma mark - VoiceOver

%hook ASDisplayNode
- (NSString *)accessibilityLabel { return ApolloReadSpokenText(self, __builtin_return_address(0), ^{ return %orig; }); }
%end

%hook UIBarItem
- (NSString *)accessibilityLabel { return ApolloReadSpokenText(self, __builtin_return_address(0), ^{ return %orig; }); }
%end

%hook UIBarButtonItem
- (NSString *)accessibilityLabel { return ApolloReadSpokenText(self, __builtin_return_address(0), ^{ return %orig; }); }
%end

%hook UIAccessibilityCustomAction
- (NSString *)name {
    BOOL app = APOLLO_ASKED_BY_APP;
    NSString *name = %orig;
    return app ? name : ([sUICatalog translationForText:name] ?: name);
}
%end

%end

void ApolloInstallAppLanguageReadingHooks(void) {
    if (!sUICatalog) return;
    %init(AppLanguageReading);
    ApolloHookSpokenTextGetters();
}

// Puts the original back on something that turned out to show Reddit's text. As
// plain text where it was plain: the theme keeps a label's styled text and
// brings it back after a cell is reused, under another row's name.
static void ApolloShowSource(id object) {
    ApolloTranslatedText *entry = objc_getAssociatedObject(object, &kTranslatedTextKey);
    if (!entry) return;
    if ([entry->_source isKindOfClass:NSString.class] && [object isKindOfClass:UILabel.class]) [(UILabel *)object setText:entry->_source];
    else if ([object respondsToSelector:@selector(setAttributedText:)]) [(UILabel *)object setAttributedText:ApolloSourceAttributed(entry->_source, [object attributedText])];
}

void ApolloAppLanguageUserContentMarked(id object) {
    if (!sUICatalog || ![object isKindOfClass:UILabel.class]) return;
    ApolloShowSource(object);
}

#pragma mark - Reddit's text in Texture nodes

static void ApolloMarkUserContent(id object, BOOL name) {
    static Class button;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ button = objc_getClass("ASButtonNode"); });
    if (button && [object isKindOfClass:button]) object = [object valueForKey:@"titleNode"];
    if (!object || objc_getAssociatedObject(object, &kUserContentKey)) return;
    objc_setAssociatedObject(object, &kUserContentKey, @(!name), OBJC_ASSOCIATION_RETAIN);
    ApolloShowSource(object);
}

// The nodes that show what people wrote, and which of their text nodes hold it.
// "@": a username or a subreddit, which is also seen inside the app's own words
// ("by someone"). "*": every text node of its layout.
static NSDictionary<NSString *, NSArray<NSString *> *> *ApolloUserContentNodes(void) {
    return @{
        @"_TtC6Apollo12MarkdownNode": @[ @"*" ],
        @"_TtC6Apollo21MarkdownTableCellNode": @[ @"textNode" ],
        @"_TtC6Apollo9FlairNode": @[ @"*" ],
        @"_TtC6Apollo18FlairSelectionNode": @[ @"*" ],
        @"_TtC6Apollo13PostTitleNode": @[ @"titleNode" ],
        @"_TtC6Apollo16PostTitleURLNode": @[ @"textNode" ],
        @"_TtC6Apollo12PostInfoNode": @[ @"@subredditButtonNode", @"@authorButtonNode" ],
        @"_TtC6Apollo17LargePostCellNode": @[ @"@upperSubredditNode" ],
        @"_TtC6Apollo19CompactPostCellNode": @[ @"@upperSubredditNode" ],
        @"_TtC6Apollo15CommentCellNode": @[ @"@authorNode" ],
        @"_TtC6Apollo22CommentPostContextNode": @[ @"postTitleNode", @"subredditNode" ],
        @"_TtC6Apollo13CrosspostNode": @[ @"subredditNode" ],
        @"_TtC6Apollo13InboxCellNode": @[ @"overviewTextNode", @"bodyTextNode", @"@subredditButtonNode", @"@authorButtonNode", @"@recipientButtonNode" ],
        @"_TtC6Apollo21SubredditSelectorNode": @[ @"@titleNode" ],
        @"_TtC6Apollo14LinkButtonNode": @[ @"titleTextNode", @"urlTextNode", @"wikipediaDescriptionTextNode" ],
        @"_TtC6Apollo23LinkButtonTweetInfoNode": @[ @"fullNameNode", @"usernameNode", @"bodyNode" ],
        @"_TtC6Apollo13RichMediaNode": @[ @"selfPostPreviewNode" ],
        @"_TtC6Apollo14PollOptionNode": @[ @"textNode" ],
        @"_TtC6Apollo14PollResultNode": @[ @"textNode" ],
        @"_TtC6Apollo14TrophyCellNode": @[ @"titleNode", @"subtitleNode" ],
        @"_TtC6Apollo20ModeratorLogCellNode": @[ @"moderatorNameAgeNode", @"descriptionNode", @"subredditNode" ],
    };
}

static void ApolloMarkUserContentIvars(id node, NSArray<NSString *> *ivars) {
    for (NSString *ivar in ivars) {
        BOOL name = [ivar hasPrefix:@"@"];
        if (![ivar isEqualToString:@"*"]) ApolloMarkUserContent(ApolloObjectIvar(node, (name ? [ivar substringFromIndex:1] : ivar).UTF8String), name);
    }
}

// The text nodes a layout is made of. Other nodes in it answer for themselves.
static void ApolloMarkUserContentInLayout(id element, int depth) {
    static Class textNode, layoutSpec;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ textNode = objc_getClass("ASTextNode"); layoutSpec = objc_getClass("ASLayoutSpec"); });
    if ([element isKindOfClass:textNode]) ApolloMarkUserContent(element, NO);
    else if (depth < 8 && [element isKindOfClass:layoutSpec]) {
        for (id child in [element valueForKey:@"children"]) ApolloMarkUserContentInLayout(child, depth + 1);
    }
}

// Apollo's own tables whose rows are subreddits, usernames, multireddits, or
// what moderators wrote. r/videos and r/help are rows here and words elsewhere.
static NSArray<NSString *> *ApolloNameTables(void) {
    return @[
        @"_TtC6Apollo24RedditListViewController", @"_TtC6Apollo18DropDownDataSource", @"_TtC6Apollo20SearchViewController",
        @"_TtC6Apollo36SubredditSearchResultsViewController", @"_TtC6Apollo31SubredditSelectorViewController",
        @"_TtC6Apollo38ModmailSubredditSelectorViewController", @"_TtC6Apollo25MultiredditViewController",
        @"_TtC6Apollo30UserMultiredditsViewController", @"_TtC6Apollo29SettingsFiltersViewController",
        @"_TtC6Apollo28AccountManagerViewController", @"_TtC6Apollo21FriendsViewController",
        @"_TtC6Apollo36SubredditModeratorListViewController", @"_TtC6Apollo28SubredditRulesViewController",
        @"_TtC6Apollo37ModeratorRemovalReasonsViewController", @"_TtC6Apollo36ModeratorReportsControllerDataSource",
    ];
}

static void ApolloMarkNamesInCell(UITableViewCell *cell) {
    static Class listCell; // the subreddit list's own cell, which has labels of its own
    static dispatch_once_t once;
    dispatch_once(&once, ^{ listCell = objc_getClass("_TtC6Apollo23RedditListTableViewCell"); });
    if (![cell isKindOfClass:UITableViewCell.class]) return;
    if (!listCell || ![cell isKindOfClass:listCell]) { ApolloMarkUserContent(cell.textLabel, YES); return; }
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:cell.contentView];
    for (NSUInteger i = 0; i < views.count && i < 40; i++) {
        if ([views[i] isKindOfClass:UILabel.class]) ApolloMarkUserContent(views[i], YES);
        else [views addObjectsFromArray:views[i].subviews];
    }
}

static int ApolloHookNameTables(void) {
    SEL cellForRow = @selector(tableView:cellForRowAtIndexPath:);
    int hooked = 0;
    for (NSString *name in ApolloNameTables()) {
        Class cls = NSClassFromString(name);
        Method method = cls ? class_getInstanceMethod(cls, cellForRow) : NULL;
        if (!method || method == class_getInstanceMethod(class_getSuperclass(cls), cellForRow)) { ApolloLog(@"[Language] no rows in %@", name); continue; }
        typedef UITableViewCell *(*CellIMP)(id, SEL, UITableView *, NSIndexPath *);
        CellIMP original = (CellIMP)method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^UITableViewCell *(id owner, UITableView *table, NSIndexPath *path) {
            UITableViewCell *cell = original(owner, cellForRow, table, path);
            ApolloMarkNamesInCell(cell);
            return cell;
        }));
        hooked++;
    }
    return hooked;
}

static NSDictionary<Class, NSArray<NSString *> *> *sUserContentClasses;
static Class sMarkdownTextNode;

%group UserContent
%hook ASDisplayNode
// A Swift class creates its text nodes before it calls this, and sets their text
// after: the one moment to mark them before anything is looked up.
- (instancetype)init {
    id node = %orig;
    Class cls = object_getClass(node);
    ApolloMarkUserContentIvars(node, sUserContentClasses[cls]);
    if (cls == sMarkdownTextNode) ApolloMarkUserContent(node, NO);
    return node;
}
%end

// The title of a feed.
%hook _TtC6Apollo7JumpBar
- (void)didMoveToWindow {
    %orig;
    ApolloMarkUserContent(ApolloObjectIvar(self, "nameLabel"), YES);
    ApolloMarkUserContent(ApolloObjectIvar(self, "suggestionLabel"), YES);
}
%end

// Select Text on a post or a comment, which Quote and Copy take their text from.
// Its text is in place before this, and making it read-only here is when a text
// view is translated.
%hook _TtC6Apollo24SelectModeViewController
- (void)viewDidLoad {
    ApolloMarkUserContent(ApolloObjectIvar(self, "textView"), NO);
    %orig;
}
%end

// The title and caption over an album's picture are made, filled and measured in here.
%hook _TtC6Apollo21MediaViewerController
- (void)viewDidLayoutSubviews {
    %orig;
    BOOL translated = NO;
    for (NSString *name in @[ @"titleLabel", @"captionTextNode" ]) {
        id text = ApolloObjectIvar(self, name.UTF8String);
        if (!text) continue;
        translated = translated || objc_getAssociatedObject(text, &kTranslatedTextKey);
        ApolloMarkUserContent(text, NO);
    }
    if (translated) [((UIViewController *)self).view setNeedsLayout];
}
%end
%end

static void ApolloInstallUserContentHooks(void) {
    NSMutableDictionary *classes = [NSMutableDictionary dictionary];
    SEL layout = NSSelectorFromString(@"layoutSpecThatFits:");
    __block int late = 0;
    [ApolloUserContentNodes() enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSArray<NSString *> *ivars, __unused BOOL *stop) {
        Class cls = NSClassFromString(name);
        if (!cls) { ApolloLog(@"[Language] no class %@", name); return; }
        classes[(id<NSCopying>)cls] = ivars;
        // Text nodes that are made later are caught when they are laid out. Only
        // where the class has its own layout: Texture asks a class that gains this
        // method for a layout it can't give, and its height becomes zero.
        Method method = class_getInstanceMethod(cls, layout);
        if (!method || method == class_getInstanceMethod(class_getSuperclass(cls), layout)) return;
        typedef id (*LayoutIMP)(id, SEL, ApolloTextureSizeRange);
        LayoutIMP original = (LayoutIMP)method_getImplementation(method);
        BOOL everyText = [ivars containsObject:@"*"];
        method_setImplementation(method, imp_implementationWithBlock(^id(id node, ApolloTextureSizeRange range) {
            ApolloMarkUserContentIvars(node, ivars);
            id spec = original(node, layout, range);
            // Before Texture measures them. A status message ("[deleted]") is Apollo's own.
            if (everyText && !ApolloReadBoolIvar(node, "isStatusMessage", NO)) ApolloMarkUserContentInLayout(spec, 0);
            return spec;
        }));
        late++;
    }];
    sUserContentClasses = [classes copy];
    sMarkdownTextNode = objc_getClass("_TtC6Apollo16MarkdownTextNode");
    %init(UserContent);
    int tables = ApolloHookNameTables();
    ApolloLog(@"[Language] user content: %lu of %lu nodes (%d also at layout), bodies=%d, %d of %lu tables", (unsigned long)classes.count,
              (unsigned long)ApolloUserContentNodes().count, late, sMarkdownTextNode != Nil, tables, (unsigned long)ApolloNameTables().count);
}

%ctor {
    @autoreleasepool {
        sUICatalog = ApolloAppLanguageCatalog();
        if (!sUICatalog) return;
        sSourceByTranslation = [NSCache new];
        sSourceByTranslation.countLimit = 4000;
        ApolloFindAppCode();
        %init(AppLanguage);
        ApolloHookSpokenTextSetters();
        ApolloInstallUserContentHooks();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [ApolloAppLanguageDownload completeCurrentLanguageIfNeeded];
        });
        ApolloLog(@"[Language] hooks installed for %@ (%d app images)", ApolloAppLanguage(), sAppCodeCount);
    }
}
