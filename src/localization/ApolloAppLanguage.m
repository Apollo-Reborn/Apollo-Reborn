#import "localization/ApolloAppLanguage.h"

#import <dlfcn.h>

#import "ApolloCommon.h"
#import "UserDefaultConstants.h"
#import "localization/ApolloUICatalog.h"

static NSString *const kEnglish = @"en";

static NSString *sLanguage;
static ApolloUICatalog *sCatalog;

#pragma mark - Languages

NSArray<NSString *> *ApolloAppLanguagesIncluded(void) {
    // One Resources/AppLanguage-<code>.json each; tests/run_app_language_tests.sh
    // checks that the two agree. Not looked up here: see the bootstrap below.
    return @[ kEnglish, @"de", @"es", @"fr", @"it", @"nl", @"pl", @"pt-BR", @"ru", @"ja", @"ko", @"zh-Hans", @"zh-Hant" ];
}

NSArray<NSString *> *ApolloAppLanguagesOnDemand(void) {
    static NSArray<NSString *> *onDemand;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // iPhone languages Google translates. Right-to-left ones are left out:
        // Apollo's screens are laid out left to right.
        NSMutableArray<NSString *> *codes = [@[
            @"bg", @"ca", @"cs", @"da", @"el", @"et", @"fi", @"hi", @"hr", @"hu", @"id", @"kk", @"lt", @"lv",
            @"ms", @"nb", @"pt-PT", @"ro", @"sk", @"sl", @"sr", @"sv", @"th", @"tr", @"uk", @"vi",
            @"bn", @"gu", @"kn", @"ml", @"mr", @"pa", @"ta", @"te",
        ] mutableCopy];
        [codes removeObjectsInArray:ApolloAppLanguagesIncluded()];
        onDemand = [codes sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            return [ApolloAppLanguageNativeName(a) localizedStandardCompare:ApolloAppLanguageNativeName(b)];
        }];
    });
    return onDemand;
}

static NSString *ApolloCapitalized(NSString *name, NSLocale *locale) {
    if (name.length == 0) return name;
    return [[[name substringToIndex:1] uppercaseStringWithLocale:locale] stringByAppendingString:[name substringFromIndex:1]];
}

NSString *ApolloAppLanguageNativeName(NSString *code) {
    NSLocale *locale = [NSLocale localeWithLocaleIdentifier:code];
    return ApolloCapitalized([locale localizedStringForLocaleIdentifier:code], locale) ?: code;
}

NSString *ApolloAppLanguageName(NSString *code) {
    NSLocale *locale = [NSLocale localeWithLocaleIdentifier:ApolloAppLanguage()];
    return ApolloCapitalized([locale localizedStringForLocaleIdentifier:code], locale) ?: code;
}

#pragma mark - Catalog files

NSString *ApolloAppLanguageDownloadedPath(NSString *code) {
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [[support stringByAppendingPathComponent:@"ApolloReborn/Languages"] stringByAppendingPathComponent:[code stringByAppendingPathExtension:@"json"]];
}

static NSDictionary<NSString *, id> *ApolloReadCatalogFile(NSString *path) {
    NSData *data = path ? [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL] : nil;
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    return [json isKindOfClass:NSDictionary.class] ? json : nil;
}

static NSDictionary<NSString *, id> *ApolloIncludedCatalogFile(NSString *code) {
    return ApolloReadCatalogFile(ApolloBundledResourcePath([@"AppLanguage-" stringByAppendingString:code], @"json"));
}

NSArray<NSString *> *ApolloAppLanguageEnglishStrings(void) {
    return ApolloIncludedCatalogFile(kEnglish).allKeys ?: @[];
}

#if APOLLO_SIM_BUILD
// APOLLO_APP_LANGUAGE=pseudo brackets every string the catalog knows, which shows
// at a glance what is covered and what a longer language does to a screen.
static NSDictionary<NSString *, id> *ApolloPseudoCatalog(void) {
    NSMutableDictionary<NSString *, id> *pseudo = [NSMutableDictionary dictionary];
    for (NSString *key in ApolloAppLanguageEnglishStrings()) pseudo[key] = [NSString stringWithFormat:@"[%@]", key];
    return pseudo;
}
#endif

static ApolloUICatalog *ApolloLoadCatalog(NSString *code) {
#if APOLLO_SIM_BUILD
    if ([code isEqualToString:@"pseudo"]) return [[ApolloUICatalog alloc] initWithLanguage:@"de" translations:ApolloPseudoCatalog()];
#endif
    NSDictionary *translations = [ApolloAppLanguagesIncluded() containsObject:code]
        ? ApolloIncludedCatalogFile(code)
        : ApolloReadCatalogFile(ApolloAppLanguageDownloadedPath(code));
    return translations.count ? [[ApolloUICatalog alloc] initWithLanguage:code translations:translations] : nil;
}

#pragma mark - Choice

NSString *ApolloAppLanguageChoice(void) {
    NSString *choice = [NSUserDefaults.standardUserDefaults stringForKey:UDKeyAppLanguage];
    return choice.length ? choice : nil;
}

void ApolloAppLanguageSetChoice(NSString *code) {
    if (code.length) [NSUserDefaults.standardUserDefaults setObject:code forKey:UDKeyAppLanguage];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:UDKeyAppLanguage];
}

// The languages set on the iPhone (or for Apollo in iOS Settings), before the
// choice made here is put in front of them.
static NSArray<NSString *> *sDeviceLanguages;

NSArray<NSString *> *ApolloAppLanguageDeviceLanguages(void) {
    return sDeviceLanguages ?: NSLocale.preferredLanguages;
}

NSString *ApolloAppLanguageMatchingDevice(void) {
    // Foundation's own matching: zh-TW is Traditional, es-MX is Spanish, and a
    // second language on the list is used before falling back to English.
    NSString *match = [NSBundle preferredLocalizationsFromArray:ApolloAppLanguagesIncluded()
                                                 forPreferences:ApolloAppLanguageDeviceLanguages()].firstObject;
    return match ?: kEnglish;
}

static NSString *ApolloResolveLanguage(NSString *choice) {
    if (!choice) return ApolloAppLanguageMatchingDevice();
    if ([ApolloAppLanguagesIncluded() containsObject:choice]) return choice;
    if ([NSFileManager.defaultManager fileExistsAtPath:ApolloAppLanguageDownloadedPath(choice)]) return choice;
    return ApolloAppLanguageMatchingDevice(); // a restored backup without its downloaded catalog
}

NSString *ApolloAppLanguageAfterRestart(void) {
    return ApolloResolveLanguage(ApolloAppLanguageChoice());
}

NSString *ApolloAppLanguage(void) { return sLanguage ?: kEnglish; }
BOOL ApolloAppLanguageIsEnglish(void) { return sCatalog == nil; }
ApolloUICatalog *ApolloAppLanguageCatalog(void) { return sCatalog; }

NSString *ApolloLocalizedUIText(NSString *english) {
    return [sCatalog translationForText:english] ?: english;
}

#pragma mark - Launch

// iOS picks the language of its own text (Cancel, Search, the share sheet), of
// dates and of numbers from the app's declared languages, and Apollo only
// declares English. Release IPAs declare the included ones in Info.plist; this
// covers every other install, and languages that only exist on this device.
static void ApolloDeclareLanguage(NSString *language) {
    CFBundleRef bundle = CFBundleGetMainBundle();
    CFDictionaryRef info = bundle ? CFBundleGetInfoDictionary(bundle) : NULL;
    if (!info) return;
    NSMutableDictionary *mutableInfo = (__bridge NSMutableDictionary *)info;
    NSArray *declared = mutableInfo[@"CFBundleLocalizations"];
    if ([declared isKindOfClass:NSArray.class] && [declared containsObject:language]) return;
    NSMutableArray *languages = [declared isKindOfClass:NSArray.class] ? [declared mutableCopy] : [@[ kEnglish ] mutableCopy];
    [languages addObject:language];
    @try {
        mutableInfo[@"CFBundleLocalizations"] = languages;
    } @catch (NSException *exception) {
        ApolloLog(@"[Language] Info dictionary can't be extended: %@", exception.name);
    }
}

// A language chosen here comes before the iPhone's. For this process only, so
// iOS's own setting for Apollo stays as it is.
static void ApolloPreferLanguage(NSString *language) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *arguments = [[defaults volatileDomainForName:NSArgumentDomain] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableArray *languages = [NSMutableArray arrayWithObject:language];
    for (NSString *device in sDeviceLanguages) if (![languages containsObject:device]) [languages addObject:device];
    arguments[@"AppleLanguages"] = languages;
    [defaults removeVolatileDomainForName:NSArgumentDomain];
    [defaults setVolatileDomain:arguments forName:NSArgumentDomain];
}

// Apollo's networking library looks a file up in the app while it loads, before any
// code of ours, and CoreFoundation remembers the languages it used. Drop that, so
// it asks again after they are declared. Without these calls only iOS's own words
// stay in English.
static void ApolloForgetCachedLanguages(void) {
    void (*forgetPreferred)(void) = dlsym(RTLD_DEFAULT, "_CFBundleFlushLanguageCachesAfterEUIDChange");
    void (*forgetBundle)(CFBundleRef) = dlsym(RTLD_DEFAULT, "_CFBundleFlushBundleCaches");
    CFBundleRef bundle = CFBundleGetMainBundle();
    if (forgetPreferred) forgetPreferred();
    if (forgetBundle && bundle) forgetBundle(bundle);
}

@interface ApolloAppLanguageBootstrap : NSObject
@end

@implementation ApolloAppLanguageBootstrap
// +load runs before any Logos constructor and before UIKit reads the language.
// The first file looked up in the main bundle fixes its language for good, so
// the language is decided and declared before the catalog is opened.
+ (void)load {
    @autoreleasepool {
        sDeviceLanguages = NSLocale.preferredLanguages;
        NSString *choice = ApolloAppLanguageChoice();
        NSString *language = ApolloResolveLanguage(choice);
#if APOLLO_SIM_BUILD
        NSString *forced = NSProcessInfo.processInfo.environment[@"APOLLO_APP_LANGUAGE"];
        if (forced.length) choice = language = forced;
#endif
        NSString *systemLanguage = [language isEqualToString:@"pseudo"] ? @"de" : language;
        if (choice) ApolloPreferLanguage(systemLanguage);
        if (choice || ![language isEqualToString:kEnglish]) ApolloForgetCachedLanguages();
        if (![language isEqualToString:kEnglish]) {
            ApolloDeclareLanguage(systemLanguage);
            NSDate *start = NSDate.date;
            sCatalog = ApolloLoadCatalog(language);
            if (sCatalog) {
                ApolloLog(@"[Language] %@: %lu strings in %.0f ms", language, (unsigned long)sCatalog.count, -start.timeIntervalSinceNow * 1000);
            } else {
                ApolloLog(@"[Language] %@: no catalog, staying in English", language);
                language = kEnglish;
            }
        }
        sLanguage = [language copy];
        ApolloLog(@"[Language] app=%@ choice=%@ device=%@ iOS text=%@", language, choice ?: @"(iPhone)",
                  [sDeviceLanguages componentsJoinedByString:@","], NSBundle.mainBundle.preferredLocalizations.firstObject);
    }
}
@end
