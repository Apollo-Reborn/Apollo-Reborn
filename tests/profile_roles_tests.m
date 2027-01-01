// The logic behind the profile roles: the list file, whose name counts, and what a
// byline looks like once marked. The file is included whole, to reach its statics.
#import "../src/ApolloProfileRoles.m"
#import <WebKit/WebKit.h>

UIColor *ApolloThemePageBackgroundColor(void) { return nil; }
UIColor *ApolloThemeCardBackgroundColor(void) { return nil; }
void ApolloLogEmit(__unused os_log_type_t type, __unused NSString *format, ...) {}
void ApolloSpellingSetExcluded(__unused id object, __unused BOOL excluded) {}
NSArray<UIWindow *> *ApolloAllWindows(void) { return @[]; }

static int sFailures;
#define CHECK(condition, ...) do { if (!(condition)) { sFailures++; fprintf(stderr, "FAIL line %d: %s\n", __LINE__, [[NSString stringWithFormat:__VA_ARGS__] UTF8String]); } } while (0)

static NSData *Data(NSString *json) { return [json dataUsingEncoding:NSUTF8StringEncoding]; }

static NSAttributedString *Byline(NSString *text) {
    return [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:14], NSForegroundColorAttributeName: UIColor.grayColor }];
}

static void TestList(void) {
    CHECK(ApolloSupportersFromData(nil) == nil, @"no data is not a list");
    CHECK(ApolloSupportersFromData(Data(@"<html>")) == nil, @"a web page is not a list");
    CHECK(ApolloSupportersFromData(Data(@"[]")) == nil, @"an array is not a list");
    CHECK(ApolloSupportersFromData(Data(@"{\"supporters\":[]}")).count == 0, @"an empty list is a list");
    NSDictionary<NSString *, ApolloProfileSupporter *> *list = ApolloSupportersFromData(Data(@"{\"supporters\":["
        "{\"name\":\"Plain_One\"},{\"name\":\"two\",\"level\":\"patron\",\"since\":\"2026-03\"},{\"name\":\"plain_one\",\"level\":\"patron\"},"
        "{\"name\":\"odd\",\"level\":\"emperor\"},{\"name\":\"no spaces\"},{\"name\":\"\"},{\"name\":7},\"text\",{\"level\":\"patron\"},"
        "{\"name\":\"twenty_one_characters\"},{\"name\":\"three\",\"since\":\"soon\"},{\"name\":\"four\",\"since\":\"2026-13\"}]}"));
    CHECK(list.count == 4, @"odd entries are skipped, %lu left", (unsigned long)list.count);
    CHECK(list[@"plain_one"].role == ApolloProfileRoleSupporter, @"no level means supporter, and the first entry wins");
    CHECK(list[@"two"].role == ApolloProfileRolePatron && list[@"two"].since, @"a patron with a month");
    CHECK(list[@"three"] && !list[@"three"].since && !list[@"four"].since, @"a month that isn't one is left out");
    for (NSString *zone in @[@"Pacific/Kiritimati", @"Pacific/Pago_Pago", @"UTC"]) {
        NSCalendar *calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
        calendar.timeZone = [NSTimeZone timeZoneWithName:zone];
        CHECK([calendar component:NSCalendarUnitMonth fromDate:list[@"two"].since] == 3, @"March in %@", zone);
    }
}

static void TestWho(void) {
    sApolloSupporters = ApolloSupportersFromData(Data(@"{\"supporters\":[{\"name\":\"a_patron\",\"level\":\"patron\"},{\"name\":\"ichoppryde\"}]}"));
    CHECK(ApolloProfileRoleForUsername(@"ReadingSteiner_v2") == ApolloProfileRoleCreator, @"creator");
    CHECK(ApolloProfileRoleForUsername(@"readingsteiner_V2") == ApolloProfileRoleCreator, @"any capitals");
    CHECK(ApolloProfileRoleForUsername(@"u/a_patron") == ApolloProfileRolePatron, @"with u/ in front");
    CHECK(ApolloProfileRoleForUsername(@"iChopPryde") == ApolloProfileRoleContributor, @"the team beats the list");
    CHECK(ApolloProfileRoleForUsername(@"a_patro") == ApolloProfileRoleNone && ApolloProfileRoleForUsername(nil) == ApolloProfileRoleNone, @"no one else");
    CHECK(ApolloProfileRoleHasRing(ApolloProfileRoleCreator) && ApolloProfileRoleHasRing(ApolloProfileRoleDeveloper)
          && !ApolloProfileRoleHasRing(ApolloProfileRoleContributor) && !ApolloProfileRoleHasRing(ApolloProfileRolePatron), @"who has a ring");
}

static void TestBylines(void) {
    for (NSString *text in @[@"someone_else", @"by someone_else", @"xiChopPryde", @"iChopPryde_", @"", @"ab"]) {
        NSAttributedString *plain = Byline(text);
        CHECK(ApolloProfileRoleStyledByline(plain) == plain, @"\"%@\" is handed back as it was", text);
    }
    for (NSString *text in @[@"iChopPryde", @"by iChopPryde", @"u/iChopPryde", @"by iChopPryde in r/test"]) {
        NSAttributedString *styled = ApolloProfileRoleStyledByline(Byline(text));
        NSRange name = [styled.string rangeOfString:@"iChopPryde"];
        CHECK(ApolloProfileRoleBylineIsStyled(styled) && styled.length == text.length + 2, @"\"%@\" is marked", text);
        CHECK(![[styled attribute:NSForegroundColorAttributeName atIndex:name.location effectiveRange:NULL] isEqual:UIColor.grayColor], @"the name is colored");
        if (name.location > 0) CHECK([[styled attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] isEqual:UIColor.grayColor], @"the rest isn't");
        CHECK([styled attribute:NSAttachmentAttributeName atIndex:NSMaxRange(name) + 1 effectiveRange:NULL], @"the badge follows the name");
        // Texts are set again and again (a picture arrives, the theme changes).
        NSAttributedString *again = ApolloProfileRoleStyledByline(styled);
        CHECK([again.string isEqualToString:styled.string], @"marking twice adds nothing");
        NSString *who = nil; CGFloat x = 0, width = 0;
        CHECK(ApolloProfileRoleBylineBadge(styled, &who, &x, &width) && [who isEqualToString:@"iChopPryde"] && x > 20 && width > 8, @"the badge can be found (x %.1f, width %.1f)", x, width);
    }
    CHECK(!ApolloProfileRoleBylineBadge(Byline(@"someone_else"), NULL, NULL, NULL), @"no badge on a plain name");
}

static void TestRing(void) {
    UIImage *picture = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(18, 18)] imageWithActions:^(UIGraphicsImageRendererContext *context) { [context fillRect:CGRectMake(0, 0, 18, 18)]; }];
    UIBezierPath *(^circle)(CGRect) = ^(CGRect rect) { return [UIBezierPath bezierPathWithOvalInRect:rect]; };
    CGFloat outset = 9;
    CHECK(ApolloProfileRoleRingedAvatar(picture, @"someone_else", circle, &outset) == picture && outset == 0, @"no ring for anyone else");
    CHECK(ApolloProfileRoleRingedAvatar(picture, @"iChopPryde", circle, &outset) == picture && outset == 0, @"no ring for a contributor");
    UIImage *ringed = ApolloProfileRoleRingedAvatar(picture, @"ReadingSteiner_v2", circle, &outset);
    CHECK(ringed != picture && outset > 0 && fabs(ringed.size.width - 18 - outset * 2) < 0.01, @"a creator's picture grows by its ring");
}

// Text that opens with the name: a message bubble and a message thread's title.
static void TestHeaders(void) {
    for (NSString *text in @[@"someone_else  1h\niChopPryde says hi", @"iChopPryde_  1h\nhello", @"r/iChopPryde\nhello", @"[direct chat room]", @"", @"ab",
                             @"someone_else\nAbout iChopPryde", @"iChopPryde's post\nhello"]) {
        NSAttributedString *plain = Byline(text);
        CHECK(!ApolloProfileRoleHeaderUsername(plain) && ApolloProfileRoleStyledHeader(plain, NO) == plain, @"\"%@\" is handed back as it was", text);
    }
    NSString *text = @"iChopPryde  1h\nAsk iChopPryde about it";
    for (NSNumber *plain in @[@NO, @YES]) {
        NSAttributedString *styled = ApolloProfileRoleStyledHeader(Byline(text), plain.boolValue);
        UIColor *name = [styled attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL];
        CHECK([name isEqual:UIColor.grayColor] == plain.boolValue, @"plain keeps the name's own color, and only plain (%@)", plain);
        CHECK(styled.length == text.length + 2 && [styled.string hasSuffix:@"  1h\nAsk iChopPryde about it"], @"one badge, after the first name");
        NSUInteger later = [styled.string rangeOfString:@"iChopPryde" options:NSBackwardsSearch].location;
        CHECK([[styled attribute:NSForegroundColorAttributeName atIndex:later effectiveRange:NULL] isEqual:UIColor.grayColor], @"a name in the message is left alone");
        NSAttributedString *again = ApolloProfileRoleStyledHeader(styled, plain.boolValue);
        CHECK([again isEqualToAttributedString:styled], @"marking twice changes nothing");
        // The picture goes in front of the name.
        NSMutableAttributedString *pictured = [[NSMutableAttributedString alloc] initWithString:@"\uFFFC "];
        [pictured appendAttributedString:styled];
        CHECK([ApolloProfileRoleHeaderUsername(pictured) isEqualToString:@"iChopPryde"], @"found behind a picture");
    }
    // Navigation titles are painted in one color after they're set.
    NSMutableAttributedString *title = [ApolloProfileRoleStyledHeader(Byline(@"iChopPryde\nA subject"), NO) mutableCopy];
    NSAttributedString *before = [title copy];
    [title addAttribute:NSForegroundColorAttributeName value:UIColor.blackColor range:NSMakeRange(0, title.length)];
    ApolloProfileRoleRepaintName(title);
    CHECK([[title attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] isEqual:[before attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL]], @"the name has its colors back");
    CHECK([[title attribute:NSForegroundColorAttributeName atIndex:title.length - 1 effectiveRange:NULL] isEqual:UIColor.blackColor], @"the subject keeps the new color");
    UIButton *other = [UIButton buttonWithType:UIButtonTypeCustom], *thread = [UIButton buttonWithType:UIButtonTypeCustom];
    ApolloProfileRoleMarkTitleButton(thread);
    NSAttributedString *name = Byline(@"iChopPryde\nA subject");
    CHECK(ApolloProfileRoleButtonTitle(other, name) == name, @"another button's title is handed back as it was");
    CHECK(ApolloProfileRoleButtonTitle(thread, name).length == name.length + 2, @"a thread's title is marked");
}

// Reddit's chat page, cut down to where it shows names: shadow roots, a list row, a room's
// title, the card above the first message, and a message.
static NSString *const kPage =
    @"<html><body><script>const box=(tag,html,root=document.body)=>{const e=document.createElement(tag);root.appendChild(e);e.attachShadow({mode:'open'}).innerHTML=html;return e.shadowRoot;};"
     "const all=()=>{const out=[document],walk=r=>r.querySelectorAll('*').forEach(e=>{if(e.shadowRoot){out.push(e.shadowRoot);walk(e.shadowRoot);}});walk(document);return out;};"
     "const row=(name,last)=>box('rs-rooms-nav-room',`<a><rs-room-icon></rs-room-icon><span class=\"room-name\">${name}</span><span class=\"last-message\">${last}</span></a>`);"
     "const rows=['readingsteiner_v2','ReadingSteiner_v2_','constructor','__proto__','a_patron','A group of us'].map(n=>row(n,'ReadingSteiner_v2'));"
     "const room=box('rs-room',`<header><rs-room-icon></rs-room-icon><div class=\"text-14 font-semibold\">iChopPryde</div></header>`);"
     "const event=box('rs-timeline-event',`<div class=\"user-avatar\"><span avatar></span></div><rs-name><span class=\"user-name\">ReadingSteiner_v2</span></rs-name><div class=\"room-message-text\">ReadingSteiner_v2</div>`);"
     "const marks=()=>all().flatMap(r=>[...r.querySelectorAll('[data-apollo-role]')].map(e=>e.className+':'+e.textContent+':'+e.dataset.apolloRole)).sort().join('|');"
     "const rings=()=>all().flatMap(r=>[...r.querySelectorAll('[data-apollo-role-ring]')].map(e=>e.localName)).sort().join('|');"
     "</script></body></html>";

static id Ask(WKWebView *web, NSString *script) {
    __block id answer = nil; __block BOOL done = NO;
    [web evaluateJavaScript:script completionHandler:^(id result, NSError *error) { answer = error ? error.description : result; done = YES; }];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:20];
    while (!done && limit.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    return done ? answer : @"no answer";
}

static WKWebView *Page(NSString *address) {
    WKWebView *web = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 390, 700) configuration:[WKWebViewConfiguration new]];
    [web loadHTMLString:kPage baseURL:[NSURL URLWithString:address]];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:20];
    while ((web.loading || ![Ask(web, @"typeof marks") isEqual:@"function"]) && limit.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    Ask(web, [ApolloProfileRolesWebScript(NO) stringByAppendingString:@";0"]);
    return web;
}

static void TestChatPage(void) {
    WKWebView *web = Page(@"https://www.reddit.com/chat/room/1");
    NSNumber *count = Ask(web, @"__apolloChatMarkRoles(all())");
    NSString *names = Ask(web, @"marks()"), *rings = Ask(web, @"rings()");
    CHECK([count isEqual:@4], @"four names are marked, got %@", count);
    CHECK([names isEqual:@"room-name:a_patron:5|room-name:readingsteiner_v2:1|text-14 font-semibold:iChopPryde:3|user-name:ReadingSteiner_v2:1"], @"these names and no message text: %@", names);
    CHECK([rings isEqual:@"rs-room-icon|span"], @"a creator's row and message picture have a ring: %@", rings);
    CHECK([Ask(web, @"getComputedStyle(rows[0].querySelector('.room-name')).backgroundImage.startsWith('linear-gradient')&&getComputedStyle(rows[1].querySelector('.room-name')).backgroundImage==='none'") isEqual:@YES], @"the look reaches inside the page's own parts");
    CHECK([Ask(web, @"getComputedStyle(rows[0].querySelector('.room-name'),'::after').backgroundImage.startsWith('url(')") isEqual:@YES], @"the badge is drawn");
    // Rows are reused for other conversations.
    names = Ask(web, @"rows[0].querySelector('.room-name').textContent='someone_else';rows[1].querySelector('.room-name').textContent='u/ChrisHeliosDev';__apolloChatMarkRoles(all());marks()");
    CHECK([names isEqual:@"room-name:a_patron:5|room-name:u/ChrisHeliosDev:2|text-14 font-semibold:iChopPryde:3|user-name:ReadingSteiner_v2:1"], @"marks follow the names: %@", names);
    CHECK([Ask(web, @"rows[0].querySelector('[data-apollo-role-ring]')===null") isEqual:@YES], @"and so do rings");
    // Light or dark changed: the same page gets the other colors.
    NSString *color = @"getComputedStyle(room.querySelector('header div')).backgroundImage", *light = Ask(web, color);
    Ask(web, [ApolloProfileRolesWebScript(YES) stringByAppendingString:@";__apolloChatMarkRoles(all())"]);
    CHECK(![light isEqual:Ask(web, color)], @"dark has colors of its own");
    WKWebView *modmail = Page(@"https://www.reddit.com/mail/all");
    CHECK([Ask(modmail, @"__apolloChatMarkRoles(all())") isEqual:@0], @"modmail is left alone");
}

int main(void) {
    @autoreleasepool {
        TestList();
        TestWho();
        TestBylines();
        TestRing();
        TestHeaders();
        TestChatPage();
    }
    if (sFailures == 0) puts("profile roles: all checks passed");
    return sFailures > 0;
}
