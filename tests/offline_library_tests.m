// Host tests for src/ApolloOfflineLibrary.m
// (tests/run_offline_library_tests.sh). All Reddit JSON here is synthetic,
// shaped like real listing/comments responses with made-up ids and URLs.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "ApolloOfflineLibrary.h"

static int sFailures = 0;
#define CHECK(cond, ...) do { if (!(cond)) { sFailures++; fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__); fprintf(stderr, __VA_ARGS__); fprintf(stderr, "\n"); } } while (0)

static NSString *Key(NSString *url) {
    return ApolloOfflineKeyForURL([NSURL URLWithString:url]);
}

// Every batch belongs to an account; these tests run as account A unless they
// say otherwise.
static NSString *TestOwner(void) {
    return ApolloOfflineOwnerForUsername(@"TestAccountA");
}

static ApolloOfflineLibrary *OpenLibraryAs(NSURL *dir, NSString *activeOwner) {
    ApolloOfflineLibrary *library = [[ApolloOfflineLibrary alloc] initWithDirectory:dir];
    library.activeOwner = activeOwner;
    return library;
}

static ApolloOfflineLibrary *OpenLibrary(NSURL *dir) {
    return OpenLibraryAs(dir, TestOwner());
}

static ApolloOfflineLibraryWriter *OwnedWriter(NSURL *dir) {
    ApolloOfflineLibraryWriter *writer = [[ApolloOfflineLibraryWriter alloc] initWithLibraryDirectory:dir error:nil];
    writer.owner = TestOwner();
    return writer;
}

static void TestFeedKeys(void) {
    CHECK([ApolloOfflineFeedKeyForPath(@"") isEqualToString:@"home"], "empty path");
    CHECK([ApolloOfflineFeedKeyForPath(@"/") isEqualToString:@"home"], "root");
    CHECK([ApolloOfflineFeedKeyForPath(@"/best") isEqualToString:@"home"], "best");
    CHECK([ApolloOfflineFeedKeyForPath(@"/hot.json") isEqualToString:@"home"], "hot.json");
    CHECK([ApolloOfflineFeedKeyForPath(@"/r/Pics") isEqualToString:@"r/pics"], "sub lowercased");
    CHECK([ApolloOfflineFeedKeyForPath(@"/r/pics/top/") isEqualToString:@"r/pics"], "sub sort");
    CHECK([ApolloOfflineFeedKeyForPath(@"/r/popular/hot.json") isEqualToString:@"r/popular"], "popular");
    CHECK([ApolloOfflineFeedKeyForPath(@"/user/Bob/m/Cats/new") isEqualToString:@"m/bob/cats"], "multi");
    CHECK(ApolloOfflineFeedKeyForPath(@"/r/pics/about") == nil, "about isn't a feed");
    CHECK(ApolloOfflineFeedKeyForPath(@"/api/v1/me") == nil, "api isn't a feed");
    CHECK(ApolloOfflineFeedKeyForPath(@"/user/bob/submitted") == nil, "profile isn't a feed");
}

static void TestURLKeys(void) {
    // Apollo's own request and the downloader's land on the same key whatever
    // the host, sort, limit or raw_json.
    CHECK([Key(@"https://oauth.reddit.com/hot?limit=25&raw_json=1") isEqualToString:@"feed:home|"], "%s", Key(@"https://oauth.reddit.com/hot?limit=25").UTF8String);
    CHECK([Key(@"https://www.reddit.com/best.json?limit=50&raw_json=1") isEqualToString:@"feed:home|"], "www json");
    CHECK([Key(@"https://oauth.reddit.com/r/Pics/new?after=t3_ABC&count=25") isEqualToString:@"feed:r/pics|t3_abc"], "after");
    CHECK([Key(@"https://oauth.reddit.com/comments/abc12?sort=top&limit=200") isEqualToString:@"comments:abc12"], "comments");
    CHECK([Key(@"https://www.reddit.com/r/pics/comments/abc12/a_title/.json") isEqualToString:@"comments:abc12"], "sub comments");
    CHECK(Key(@"https://oauth.reddit.com/r/pics/comments") == nil, "comment stream isn't a post");
    CHECK([Key(@"https://oauth.reddit.com/api/v1/me") isEqualToString:@"api:api/v1/me|"], "account read");
    CHECK([Key(@"https://www.reddit.com/message/inbox.json?limit=25&after=t1_AB") isEqualToString:@"api:message/inbox|t1_ab"], "inbox page");
    CHECK([Key(@"https://www.reddit.com/subreddits/mine/subscriber.json?limit=100") isEqualToString:@"api:subreddits/mine/subscriber|"], "subscriptions");
    CHECK([Key(@"https://www.reddit.com/r/News/about.json") isEqualToString:@"about:news"], "subreddit about");
    CHECK(Key(@"https://oauth.reddit.com/api/info.json?id=t3_x") == nil, "lookups by id aren't saved");
    CHECK(Key(@"https://oauth.reddit.com/api/mod/conversations") == nil, "mod tools aren't saved");
    CHECK([Key(@"https://www.google.com/s2/favicons?sz=64&domain=www.BBC.com") isEqualToString:@"favicon:bbc.com"], "favicon by domain");
    CHECK([Key(@"https://www.google.com/s2/favicons?domain_url=https://bbc.com/news") isEqualToString:@"favicon:bbc.com"], "favicon by url");
    CHECK([Key(@"https://preview.redd.it/xyz98.jpg?width=640&format=pjpg&s=1") isEqualToString:@"reddimg:xyz98"], "preview");
    CHECK([Key(@"https://i.redd.it/xyz98.jpeg") isEqualToString:@"reddimg:xyz98"], "same image direct");
    CHECK([Key(@"https://external-preview.redd.it/Ab-Cd.png?auto=webp&s=2") isEqualToString:@"extimg:Ab-Cd"], "external preview");
    // A GIF's still, the GIF itself and its mp4 share one stem but are different files.
    CHECK([Key(@"https://preview.redd.it/ani1.gif?width=320&format=png8&s=1") isEqualToString:@"reddimg:ani1"], "GIF still");
    CHECK([Key(@"https://i.redd.it/ani1.gif") isEqualToString:@"redditgif:ani1"], "GIF direct");
    CHECK([Key(@"https://preview.redd.it/ani1.GIF?width=320&s=2") isEqualToString:@"redditgif:ani1"], "GIF variant, any resolution");
    CHECK([Key(@"https://preview.redd.it/ani1.gif?format=mp4&s=3") isEqualToString:@"redditmp4:ani1"], "GIF as mp4");
    CHECK([Key(@"https://external-preview.redd.it/Ab-Cd.gif?format=png8&s=1") isEqualToString:@"extimg:Ab-Cd"], "external GIF still");
    CHECK([Key(@"https://external-preview.redd.it/Ab-Cd.gif?s=2") isEqualToString:@"extgif:Ab-Cd"], "external GIF");
    CHECK([Key(@"https://external-preview.redd.it/Ab-Cd.gif?format=mp4&s=3") isEqualToString:@"extmp4:Ab-Cd"], "external GIF as mp4");
    CHECK([Key(@"https://i.imgur.com/qwe.jpg?1") isEqualToString:@"url:i.imgur.com/qwe.jpg"], "imgur");
    CHECK(Key(@"video-player://v.redd.it/x") == nil, "custom scheme");
}

static void TestPolicy(void) {
    CHECK(ApolloOfflineShouldServe(ApolloOfflineUseModeAutomatic, NO, YES, NO), "auto offline");
    CHECK(!ApolloOfflineShouldServe(ApolloOfflineUseModeAutomatic, YES, YES, NO), "auto online");
    CHECK(ApolloOfflineShouldServe(ApolloOfflineUseModeAlways, YES, YES, NO), "always");
    CHECK(!ApolloOfflineShouldServe(ApolloOfflineUseModeNever, NO, YES, NO), "never");
    CHECK(!ApolloOfflineShouldServe(ApolloOfflineUseModeAlways, NO, NO, NO), "no library");
    CHECK(!ApolloOfflineShouldServe(ApolloOfflineUseModeAlways, NO, YES, YES), "paused while downloading");
}

static NSDictionary *PostData(NSString *postID) {
    return @{
        @"id": postID,
        @"name": [@"t3_" stringByAppendingString:postID],
        @"url": [NSString stringWithFormat:@"https://i.redd.it/%@.jpg", postID],
        @"thumbnail": [NSString stringWithFormat:@"https://b.thumbs.redditmedia.com/%@.jpg", postID],
        @"preview": @{ @"images": @[ @{
            @"source": @{ @"url": [NSString stringWithFormat:@"https://preview.redd.it/%@.jpg?width=3000&amp;s=src", postID], @"width": @3000 },
            @"resolutions": @[
                @{ @"url": [NSString stringWithFormat:@"https://preview.redd.it/%@.jpg?width=640&s=a", postID], @"width": @640 },
                @{ @"url": [NSString stringWithFormat:@"https://preview.redd.it/%@.jpg?width=1080&s=b", postID], @"width": @1080 },
                @{ @"url": [NSString stringWithFormat:@"https://preview.redd.it/%@.jpg?width=2160&s=c", postID], @"width": @2160 },
            ],
        } ] },
    };
}

static void TestImageURLs(void) {
    NSArray<NSURL *> *urls = ApolloOfflineImageURLsForPost(PostData(@"p1"), 1080);
    CHECK(urls.count == 2, "preview + thumbnail, direct link deduped: %lu", (unsigned long)urls.count);
    CHECK([urls.firstObject.absoluteString containsString:@"width=1080"], "largest within limit: %s", urls.firstObject.absoluteString.UTF8String);

    NSDictionary *small = PostData(@"p2");
    urls = ApolloOfflineImageURLsForPost(small, 320);
    CHECK([urls.firstObject.absoluteString containsString:@"width=3000"] && ![urls.firstObject.absoluteString containsString:@"&amp;"],
          "falls back to unescaped source: %s", urls.firstObject.absoluteString.UTF8String);

    NSDictionary *gallery = @{
        @"id": @"g1",
        @"thumbnail": @"self",
        @"gallery_data": @{ @"items": @[ @{ @"media_id": @"m2" }, @{ @"media_id": @"m1" } ] },
        @"media_metadata": @{
            @"m1": @{ @"status": @"valid", @"e": @"Image", @"s": @{ @"u": @"https://preview.redd.it/m1.jpg?width=2000" },
                      @"p": @[ @{ @"u": @"https://preview.redd.it/m1.jpg?width=960", @"x": @960 } ] },
            @"m2": @{ @"status": @"valid", @"e": @"Image", @"s": @{ @"u": @"https://preview.redd.it/m2.jpg?width=900" } },
            @"m3": @{ @"status": @"failed" },
        },
    };
    urls = ApolloOfflineImageURLsForPost(gallery, 1080);
    CHECK(urls.count == 2, "two valid gallery images, 'self' thumbnail skipped: %lu", (unsigned long)urls.count);
    CHECK([urls[0].absoluteString containsString:@"m2"] && [urls[1].absoluteString containsString:@"width=960"], "gallery order and resolution");

    NSDictionary *crosspost = @{ @"id": @"x1", @"crosspost_parent_list": @[ PostData(@"p9") ] };
    CHECK(ApolloOfflineImageURLsForPost(crosspost, 1080).count == 2, "crosspost parent images");
}

static NSArray<NSString *> *ImageKeys(NSDictionary *post, NSInteger maxWidth) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSURL *url in ApolloOfflineImageURLsForPost(post, maxWidth)) [keys addObject:ApolloOfflineKeyForURL(url)];
    return keys;
}

// An i.redd.it GIF post: every URL has the same stem and a .gif path, and only
// the query tells the still, the GIF and the mp4 apart.
static NSDictionary *GIFPostData(void) {
    return @{
        @"id": @"gif1",
        @"url": @"https://i.redd.it/ani1.gif",
        @"preview": @{ @"images": @[ @{
            @"source": @{ @"url": @"https://preview.redd.it/ani1.gif?format=png8&s=src", @"width": @1200 },
            @"resolutions": @[ @{ @"url": @"https://preview.redd.it/ani1.gif?width=640&format=png8&s=a", @"width": @640 } ],
            @"variants": @{
                @"gif": @{ @"source": @{ @"url": @"https://preview.redd.it/ani1.gif?s=b", @"width": @1200 }, @"resolutions": @[] },
                @"mp4": @{ @"source": @{ @"url": @"https://preview.redd.it/ani1.gif?format=mp4&amp;s=c", @"width": @1200 },
                           @"resolutions": @[ @{ @"url": @"https://preview.redd.it/ani1.gif?width=640&format=mp4&s=d", @"width": @640 } ] },
            },
        } ] },
    };
}

// The still must not stand in for the GIF or its mp4.
static void TestAnimatedImageURLs(void) {
    NSArray<NSString *> *expected = @[ @"reddimg:ani1", @"redditmp4:ani1", @"redditgif:ani1" ];
    NSArray<NSString *> *keys = ImageKeys(GIFPostData(), 1080);
    CHECK([keys isEqualToArray:expected], "GIF post saves still, mp4 and GIF: %s", keys.description.UTF8String);
    NSArray<NSURL *> *urls = ApolloOfflineImageURLsForPost(GIFPostData(), 1080);
    CHECK(urls.count == 3 && [urls[1].absoluteString isEqualToString:@"https://preview.redd.it/ani1.gif?width=640&format=mp4&s=d"],
          "mp4 follows the width limit");
    CHECK([urls.lastObject.absoluteString isEqualToString:@"https://i.redd.it/ani1.gif"], "the original GIF");
    urls = ApolloOfflineImageURLsForPost(GIFPostData(), 320);
    CHECK(urls.count == 3 && [urls[1].absoluteString isEqualToString:@"https://preview.redd.it/ani1.gif?format=mp4&s=c"],
          "mp4 falls back to its unescaped source");

    // Gallery GIFs: the stills are in `p`, and `s` has only `gif` and `mp4`.
    NSDictionary *gallery = @{
        @"id": @"g2",
        @"gallery_data": @{ @"items": @[ @{ @"media_id": @"ani2" }, @{ @"media_id": @"pic1" } ] },
        @"media_metadata": @{
            @"ani2": @{ @"status": @"valid", @"e": @"AnimatedImage", @"m": @"image/gif",
                        @"s": @{ @"x": @500, @"gif": @"https://i.redd.it/ani2.gif", @"mp4": @"https://preview.redd.it/ani2.gif?format=mp4&s=e" },
                        @"p": @[ @{ @"u": @"https://preview.redd.it/ani2.gif?width=320&format=png8&s=f", @"x": @320 } ] },
            @"pic1": @{ @"status": @"valid", @"e": @"Image", @"s": @{ @"u": @"https://preview.redd.it/pic1.jpg?width=900" } },
        },
    };
    expected = @[ @"reddimg:ani2", @"redditmp4:ani2", @"redditgif:ani2", @"reddimg:pic1" ];
    keys = ImageKeys(gallery, 1080);
    CHECK([keys isEqualToArray:expected], "gallery GIF saves still, mp4 and GIF: %s", keys.description.UTF8String);

    keys = ImageKeys(@{ @"id": @"x2", @"crosspost_parent_list": @[ GIFPostData() ] }, 1080);
    CHECK(keys.count == 3, "a crossposted GIF too: %s", keys.description.UTF8String);
}

static NSData *JSON(id object) {
    return [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
}

static NSData *ListingData(NSArray<NSString *> *ids, NSString *after) {
    NSMutableArray *children = [NSMutableArray array];
    for (NSString *postID in ids) [children addObject:@{ @"kind": @"t3", @"data": PostData(postID) }];
    return JSON(@{ @"kind": @"Listing", @"data": @{ @"after": after ?: [NSNull null], @"dist": @(ids.count), @"children": children } });
}

static void TestTruncate(void) {
    NSData *truncated = ApolloOfflineTruncatedListing(ListingData(@[ @"a", @"b", @"c" ], @"t3_c"), 2, YES);
    NSDictionary *root = [NSJSONSerialization JSONObjectWithData:truncated options:0 error:nil];
    CHECK([root[@"data"][@"children"] count] == 2, "kept two");
    CHECK(root[@"data"][@"after"] == [NSNull null], "after cleared");
    CHECK(ApolloOfflineTruncatedListing(JSON(@[ @1 ]), 1, YES) == nil, "not a listing");
}

static NSURL *TempDirectory(void) {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"apollo-offline-tests-%@", NSUUID.UUID.UUIDString]];
    return [[NSURL fileURLWithPath:path isDirectory:YES] URLByAppendingPathComponent:@"OfflineLibrary" isDirectory:YES];
}

static void TestWriterAndLibrary(void) {
    NSURL *dir = TempDirectory();
    ApolloOfflineLibraryWriter *writer = OwnedWriter(dir);
    CHECK([writer storeData:[@"one" dataUsingEncoding:NSUTF8StringEncoding] contentType:@"text/plain" forKey:@"k1"], "store");
    CHECK([writer storeData:[@"twotwo" dataUsingEncoding:NSUTF8StringEncoding] contentType:@"text/plain" forKey:@"k1"], "replace");
    CHECK(writer.bytesWritten == 6, "replace doesn't double count: %llu", writer.bytesWritten);
    [writer noteFeedTitle:@"Home" posts:3];
    [writer noteFeedTitle:@"r/empty" posts:0];
    CHECK([writer commit:nil], "commit");

    ApolloOfflineLibrary *library = OpenLibrary(dir);
    NSString *type = nil;
    NSData *data = [library dataForKey:@"k1" contentType:&type];
    CHECK([[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] isEqualToString:@"twotwo"] && [type isEqualToString:@"text/plain"], "read back");
    CHECK(library.postCount == 3 && [library.feedTitles isEqualToArray:@[ @"Home" ]] && library.downloadedAt, "index metadata");

    // A second batch replaces the first atomically; a discarded one changes nothing.
    ApolloOfflineLibraryWriter *second = OwnedWriter(dir);
    [second storeData:[@"x" dataUsingEncoding:NSUTF8StringEncoding] contentType:nil forKey:@"k2"];
    [second discard];
    [library reload];
    CHECK([library hasEntryForKey:@"k1"] && ![library hasEntryForKey:@"k2"], "discard keeps old batch");
    ApolloOfflineLibraryWriter *third = OwnedWriter(dir);
    [third storeData:[@"x" dataUsingEncoding:NSUTF8StringEncoding] contentType:nil forKey:@"k2"];
    [third noteFeedTitle:@"Home" posts:1];
    CHECK([third commit:nil], "second commit");
    [library reload];
    CHECK(![library hasEntryForKey:@"k1"] && [library hasEntryForKey:@"k2"], "commit swaps batch");
    CHECK([library removeAll:nil] && !library.hasContent, "remove");
    [NSFileManager.defaultManager removeItemAtURL:dir.URLByDeletingLastPathComponent error:nil];
}

static NSDictionary<NSString *, NSString *> *sFirstAPIHeaders = nil;

static void TestAPISpacing(void) {
    CHECK(ApolloOfflineAPISpacing(-1, -1, -1, 0.2, 0.25, 0.75) == 0.75, "no headers: the fixed gap");
    CHECK(ApolloOfflineAPISpacing(900, 100, 400, 0.2, 0.25, 0.75) == 0.25, "plenty left: as fast as allowed");
    CHECK(ApolloOfflineAPISpacing(90, 10, 50, 0.2, 0.25, 0.75) == 0.25, "same rule on a 100-call window");
    // Into the reserve (150 of 1000 left): half of it over the 300 s still to go.
    CHECK(fabs(ApolloOfflineAPISpacing(150, 850, 300, 0.2, 0.25, 0.75) - 4.0) < 0.001, "into the reserve: 300 s / 75 calls");
    CHECK(ApolloOfflineAPISpacing(150, 850, 300, 0.4, 0.5, 1.5) > 0.5, "Keep Fresh keeps a bigger reserve");
    CHECK(ApolloOfflineAPISpacing(0, 1000, 42, 0.2, 0.25, 0.75) == 43, "spent: wait out the window");
    CHECK(ApolloOfflineAPISpacing(1, 999, 5000, 0.2, 0.25, 0.75) == 600, "never more than 10 minutes");
}

static NSDictionary *FakeComment(NSString *author, NSArray *replies) {
    NSMutableDictionary *data = [@{ @"author_fullname": author, @"body": @"x" } mutableCopy];
    data[@"replies"] = replies.count > 0 ? @{ @"kind": @"Listing", @"data": @{ @"children": replies } } : @"";
    return @{ @"kind": @"t1", @"data": data };
}

static NSData *CommentsData(NSArray *topLevel) {
    return JSON(@[ @{ @"kind": @"Listing", @"data": @{ @"children": @[] } },
                   @{ @"kind": @"Listing", @"data": @{ @"children": topLevel } } ]);
}

static void TestUserDataHelpers(void) {
    NSArray *ids = ApolloOfflineUserDataIDsForURL([NSURL URLWithString:@"https://oauth.reddit.com/api/user_data_by_account_ids.json?ids=t2_AA,%20t2_bb,junk,&raw_json=1"]);
    CHECK([ids isEqualToArray:(@[ @"t2_aa", @"t2_bb" ])], "ids parsed: %s", ids.description.UTF8String);
    CHECK(ApolloOfflineUserDataIDsForURL([NSURL URLWithString:@"https://www.reddit.com/api/user_data_by_account_ids?ids=t2_x"]).count == 1, "www, no .json");
    CHECK(ApolloOfflineUserDataIDsForURL([NSURL URLWithString:@"https://oauth.reddit.com/api/me"]) == nil, "other API paths aren't it");
    CHECK(ApolloOfflineUserDataIDsForURL([NSURL URLWithString:@"https://example.com/api/user_data_by_account_ids?ids=t2_x"]) == nil, "Reddit only");

    // Reading order: a1, its reply a2 (and a2's reply a3), then b1; the post's author first.
    NSData *comments = CommentsData(@[ FakeComment(@"t2_a1", @[ FakeComment(@"t2_a2", @[ FakeComment(@"t2_a3", nil) ]) ]),
                                       FakeComment(@"t2_b1", nil), FakeComment(@"t2_a1", nil) ]);
    NSArray *authors = ApolloOfflineAuthorFullNames(@{ @"author_fullname": @"t2_op" }, comments, 10);
    CHECK([authors isEqualToArray:(@[ @"t2_op", @"t2_a1", @"t2_a2", @"t2_a3", @"t2_b1" ])], "authors in reading order: %s", authors.description.UTF8String);
    authors = ApolloOfflineAuthorFullNames(@{ @"author_fullname": @"t2_op" }, comments, 2);
    CHECK([authors isEqualToArray:(@[ @"t2_op", @"t2_a1", @"t2_a2" ])], "first two commenters: %s", authors.description.UTF8String);
    CHECK(ApolloOfflineAuthorFullNames(@{}, nil, 5).count == 0, "nothing to look up");

    // Saved records answer any mix of ids; unknown ids are left out.
    NSURL *dir = TempDirectory();
    ApolloOfflineLibraryWriter *writer = OwnedWriter(dir);
    [writer storeData:JSON(@{ @"t2_aa": @{ @"name": @"alice", @"profile_img": @"https://styles.redditmedia.com/a.png" },
                             @"t2_bb": @{ @"name": @"bob", @"profile_img": @"https://www.redditstatic.com/avatars/b.png" } })
          contentType:@"application/json" forKey:@"users:0"];
    [writer storeData:JSON(@{ @"t2_cc": @{ @"name": @"carol", @"profile_img": @"https://styles.redditmedia.com/c.png" } })
          contentType:@"application/json" forKey:@"users:1"];
    [writer storeData:[NSMutableData dataWithLength:10] contentType:@"text/plain" forKey:@"comments:x"];
    [writer noteFeedTitle:@"Home" posts:1];
    CHECK([writer commit:nil], "committed");
    ApolloOfflineLibrary *library = OpenLibrary(dir);
    NSURL *ask = [NSURL URLWithString:@"https://oauth.reddit.com/api/user_data_by_account_ids.json?ids=t2_cc,t2_zz,t2_aa&raw_json=1"];
    CHECK([library hasUserDataForURL:ask], "has some of them");
    NSDictionary *answer = [NSJSONSerialization JSONObjectWithData:[library userDataResponseForURL:ask] options:0 error:nil];
    CHECK(answer.count == 2 && [answer[@"t2_cc"][@"name"] isEqual:@"carol"] && [answer[@"t2_aa"][@"name"] isEqual:@"alice"] && !answer[@"t2_zz"],
          "answers the saved ones: %s", answer.description.UTF8String);
    CHECK(![library hasUserDataForURL:[NSURL URLWithString:@"https://oauth.reddit.com/api/user_data_by_account_ids?ids=t2_zz"]], "none saved: not ours");

    // Reborn's per-user avatar lookup gets a small profile from the same records.
    CHECK([ApolloOfflineProfileUsernameForURL([NSURL URLWithString:@"https://www.reddit.com/user/Alice/about.json?raw_json=1"]) isEqual:@"alice"], "profile URL");
    CHECK([ApolloOfflineProfileUsernameForURL([NSURL URLWithString:@"https://oauth.reddit.com/u/bob/about"]) isEqual:@"bob"], "u/ form");
    CHECK(ApolloOfflineProfileUsernameForURL([NSURL URLWithString:@"https://oauth.reddit.com/user/bob/submitted"]) == nil, "only about");
    CHECK(ApolloOfflineProfileUsernameForURL([NSURL URLWithString:@"https://oauth.reddit.com/r/bob/about"]) == nil, "not a subreddit");
    NSURL *aliceURL = [NSURL URLWithString:@"https://www.reddit.com/user/ALICE/about.json?raw_json=1"];
    CHECK([library hasProfileForURL:aliceURL], "alice saved");
    NSDictionary *profile = [NSJSONSerialization JSONObjectWithData:[library profileResponseForURL:aliceURL] options:0 error:nil];
    CHECK([profile[@"kind"] isEqual:@"t2"] && [profile[@"data"][@"name"] isEqual:@"alice"] &&
          [profile[@"data"][@"icon_img"] isEqual:@"https://styles.redditmedia.com/a.png"] && [profile[@"data"][@"apollo_offline_lightweight"] boolValue],
          "small profile: %s", profile.description.UTF8String);
    CHECK(![library hasProfileForURL:[NSURL URLWithString:@"https://www.reddit.com/user/zed/about.json"]], "unknown user");
    [NSFileManager.defaultManager removeItemAtURL:dir.URLByDeletingLastPathComponent error:nil];
}

static void TestRemovingReadPosts(void) {
    NSUInteger removed = 0;
    NSData *filtered = ApolloOfflineListingRemovingPosts(ListingData(@[ @"a", @"b", @"c" ], @"t3_c"), [NSSet setWithArray:@[ @"b", @"zz" ]], &removed);
    NSDictionary *root = [NSJSONSerialization JSONObjectWithData:filtered options:0 error:nil];
    CHECK(removed == 1, "one removed: %lu", (unsigned long)removed);
    CHECK([[root[@"data"][@"children"] valueForKeyPath:@"data.id"] isEqualToArray:(@[ @"a", @"c" ])], "kept order");
    CHECK([root[@"data"][@"after"] isEqual:@"t3_c"] && [root[@"data"][@"dist"] integerValue] == 2, "after kept, dist updated");
    CHECK(ApolloOfflineListingRemovingPosts(JSON(@[ @1 ]), [NSSet setWithObject:@"a"], NULL) == nil, "not a listing");
}

static void TestAutoRefreshPolicy(void) {
    ApolloOfflineAutoRefreshState s = {
        .enabled = YES, .hasLibrary = YES, .libraryAge = 61 * 60, .readFraction = 0, .networkAvailable = YES, .onWiFi = YES,
        .lowPowerMode = NO, .serving = NO, .downloading = NO, .sinceLastAttempt = 3600,
    };
    CHECK(ApolloOfflineShouldAutoRefresh(s), "stale batch on Wi-Fi refreshes");
    ApolloOfflineAutoRefreshState t = s; t.enabled = NO;
    CHECK(!ApolloOfflineShouldAutoRefresh(t), "setting off");
    t = s; t.hasLibrary = NO;
    CHECK(!ApolloOfflineShouldAutoRefresh(t), "never before a first manual download");
    t = s; t.onWiFi = NO;
    CHECK(!ApolloOfflineShouldAutoRefresh(t), "not on cellular by default");
    t.allowCellular = YES;
    CHECK(ApolloOfflineShouldAutoRefresh(t), "on cellular once Use Cellular Data is on");
    t.lowDataMode = YES;
    CHECK(!ApolloOfflineShouldAutoRefresh(t), "never in Low Data Mode, even with cellular allowed");
    t = s; t.lowDataMode = YES;
    CHECK(!ApolloOfflineShouldAutoRefresh(t), "never on a Low Data Mode Wi-Fi network");
    t = s; t.networkAvailable = NO; t.onWiFi = NO; t.allowCellular = YES;
    CHECK(!ApolloOfflineShouldAutoRefresh(t), "cellular allowed but no connection");
    t = s; t.lowPowerMode = YES;
    CHECK(!ApolloOfflineShouldAutoRefresh(t), "never in Low Power Mode");
    t = s; t.serving = YES;
    CHECK(!ApolloOfflineShouldAutoRefresh(t), "not while the batch is being browsed");
    t = s; t.libraryAge = 30 * 60;
    CHECK(!ApolloOfflineShouldAutoRefresh(t), "half-hour-old, mostly unread batch kept");
    t.readFraction = 0.6;
    CHECK(ApolloOfflineShouldAutoRefresh(t), "mostly read batch topped up before the hour");
    t.libraryAge = 5 * 60;
    CHECK(!ApolloOfflineShouldAutoRefresh(t), "but not one that was just downloaded");
    t = s; t.sinceLastAttempt = 10 * 60;
    CHECK(!ApolloOfflineShouldAutoRefresh(t), "a failed try waits 15 minutes");
}

// MARK: - Video and Saved

static NSData *Manifest(void) {
    NSString *mpd = @"<?xml version=\"1.0\"?><MPD xmlns=\"urn:mpeg:dash:schema:mpd:2011\"><Period>"
        "<AdaptationSet contentType=\"video\">"
        "<Representation id=\"1\" bandwidth=\"300000\" height=\"240\"><BaseURL>CMAF_240.mp4</BaseURL><SegmentBase indexRange=\"0-9\"/></Representation>"
        "<Representation id=\"2\" bandwidth=\"900000\" height=\"480\"><BaseURL>CMAF_480.mp4</BaseURL></Representation>"
        "<Representation id=\"3\" bandwidth=\"1800000\" height=\"720\"><BaseURL>CMAF_720.mp4</BaseURL></Representation>"
        "<Representation id=\"4\" bandwidth=\"4000000\" height=\"1080\"><BaseURL>CMAF_1080.mp4</BaseURL></Representation>"
        "<Representation id=\"5\" bandwidth=\"9000000\" height=\"1440\"><SegmentTemplate media=\"seg_$Number$.m4s\"/></Representation>"
        "</AdaptationSet>"
        "<AdaptationSet mimeType=\"audio/mp4\">"
        "<Representation id=\"6\" bandwidth=\"64000\"><BaseURL>CMAF_AUDIO_64.mp4</BaseURL></Representation>"
        "<Representation id=\"7\" bandwidth=\"128000\"><BaseURL>CMAF_AUDIO_128.mp4</BaseURL></Representation>"
        "</AdaptationSet></Period></MPD>";
    return [mpd dataUsingEncoding:NSUTF8StringEncoding];
}

static NSDictionary *VideoPost(NSString *postID, NSString *videoID, BOOL hasAudio) {
    NSMutableDictionary *post = [PostData(postID) mutableCopy];
    post[@"is_video"] = @YES;
    post[@"secure_media"] = @{ @"reddit_video": @{
        @"fallback_url": [NSString stringWithFormat:@"https://v.redd.it/%@/CMAF_720.mp4?source=fallback", videoID],
        @"dash_url": [NSString stringWithFormat:@"https://v.redd.it/%@/DASHPlaylist.mpd?a=1&amp;v=1&amp;f=sd", videoID],
        @"hls_url": [NSString stringWithFormat:@"https://v.redd.it/%@/HLSPlaylist.m3u8?a=1&amp;v=1&amp;f=sd", videoID],
        @"duration": @12,
        @"has_audio": @(hasAudio),
    } };
    return post;
}

static void TestVideoKeys(void) {
    CHECK([ApolloOfflineRedditVideoIDForURL([NSURL URLWithString:@"https://v.redd.it/AbC123xy/HLSPlaylist.m3u8?a=1"]) isEqualToString:@"abc123xy"], "master");
    CHECK([ApolloOfflineRedditVideoIDForURL([NSURL URLWithString:@"video-player://v.redd.it/abc123xy/HLSPlaylist.m3u8"]) isEqualToString:@"abc123xy"], "player scheme");
    CHECK([ApolloOfflineRedditVideoIDForURL([NSURL URLWithString:@"https://v.redd.it/abc123xy/CMAF_720.mp4"]) isEqualToString:@"abc123xy"], "media file");
    CHECK(ApolloOfflineRedditVideoIDForURL([NSURL URLWithString:@"https://i.redd.it/abc123xy.gif"]) == nil, "image host");
    CHECK(ApolloOfflineRedditVideoIDForURL(nil) == nil, "nil");
    CHECK([ApolloOfflineVideoKey(@"ABC123xy") isEqualToString:@"video:abc123xy"], "video key");
    CHECK([Key(@"https://v.redd.it/abc123xy/HLSPlaylist.m3u8?a=9&f=sd") isEqualToString:@"url:v.redd.it/abc123xy/HLSPlaylist.m3u8"], "master key drops query");

    CHECK([ApolloOfflineFeedKeyForPath(@"/user/Bob/saved") isEqualToString:@"saved/bob"], "saved feed");
    CHECK([Key(@"https://oauth.reddit.com/user/bob/saved?type=links&after=t3_X1") isEqualToString:@"feed:saved/bob|t3_x1"], "saved page key");
    CHECK(ApolloOfflineFeedKeyForPath(@"/user/bob/saved/extra") == nil, "not the saved list");
}

static void TestVideoForPost(void) {
    NSDictionary *video = ApolloOfflineRedditVideoForPost(VideoPost(@"p1", @"vid111", YES));
    CHECK([video[@"id"] isEqualToString:@"vid111"] && [video[@"duration"] doubleValue] == 12 && [video[@"hasAudio"] boolValue], "own video");
    CHECK([[video[@"dash"] absoluteString] isEqualToString:@"https://v.redd.it/vid111/DASHPlaylist.mpd?a=1&v=1&f=sd"], "dash unescaped: %s", [[video[@"dash"] absoluteString] UTF8String]);
    NSDictionary *crosspost = @{ @"id": @"p2", @"crosspost_parent_list": @[ VideoPost(@"p0", @"vid222", NO) ] };
    NSDictionary *parent = ApolloOfflineRedditVideoForPost(crosspost);
    CHECK([parent[@"id"] isEqualToString:@"vid222"] && ![parent[@"hasAudio"] boolValue], "crosspost parent's video");
    CHECK(ApolloOfflineRedditVideoForPost(PostData(@"p3")) == nil, "image post has none");
}

static void TestRenditions(void) {
    NSURL *manifestURL = [NSURL URLWithString:@"https://v.redd.it/vid111/DASHPlaylist.mpd?a=1&f=sd"];
    NSDictionary *r = ApolloOfflineRedditVideoRenditions(Manifest(), manifestURL, 720);
    CHECK([[r[@"video"] absoluteString] isEqualToString:@"https://v.redd.it/vid111/CMAF_720.mp4"], "720 cap: %s", [[r[@"video"] absoluteString] UTF8String]);
    CHECK([[r[@"audio"] absoluteString] isEqualToString:@"https://v.redd.it/vid111/CMAF_AUDIO_128.mp4"], "best audio");
    CHECK([r[@"videoBandwidth"] longLongValue] == 1800000 && [r[@"audioBandwidth"] longLongValue] == 128000, "bandwidths");
    NSDictionary *tiny = ApolloOfflineRedditVideoRenditions(Manifest(), manifestURL, 100);
    CHECK([[tiny[@"video"] lastPathComponent] isEqualToString:@"CMAF_240.mp4"], "nothing fits: shortest");
    NSDictionary *huge = ApolloOfflineRedditVideoRenditions(Manifest(), manifestURL, 4000);
    CHECK([[huge[@"video"] lastPathComponent] isEqualToString:@"CMAF_1080.mp4"], "segmented 1440 skipped");
    CHECK(ApolloOfflineRedditVideoRenditions([@"not xml" dataUsingEncoding:NSUTF8StringEncoding], manifestURL, 720) == nil, "garbage");
    CHECK(ApolloOfflineEstimatedBrowseTime(10, 30) == 150, "browse time");
}

static NSMutableDictionary *LinkPost(NSString *postID, NSString *link) {
    NSMutableDictionary *post = [PostData(postID) mutableCopy];
    post[@"url"] = link;
    post[@"post_hint"] = @"link";
    post[@"title"] = [@"Title of " stringByAppendingString:postID];
    return post;
}

static void TestHostedAndArticles(void) {
    NSDictionary *imgur = ApolloOfflineHostedVideoForPost(LinkPost(@"h1", @"https://i.imgur.com/AbC12dE.gifv"));
    CHECK([imgur[@"host"] isEqualToString:@"imgur"] && [imgur[@"id"] isEqualToString:@"AbC12dE"], "imgur gifv");
    CHECK(ApolloOfflineHostedVideoForPost(LinkPost(@"h2", @"https://i.imgur.com/AbC12dE.jpg")) == nil, "imgur image isn't video");
    CHECK([ApolloOfflineHostedVideoForPost(LinkPost(@"h3", @"https://streamable.com/xyz98"))[@"id"] isEqualToString:@"xyz98"], "streamable");
    NSDictionary *red = ApolloOfflineHostedVideoForPost(LinkPost(@"h4", @"https://www.redgifs.com/watch/SomeFunnyName"));
    CHECK([red[@"host"] isEqualToString:@"redgifs"] && [red[@"id"] isEqualToString:@"somefunnyname"], "redgifs watch");
    CHECK([ApolloOfflineHostedVideoForPost(@{ @"crosspost_parent_list": @[ LinkPost(@"h5", @"https://streamable.com/e/qq11") ] })[@"id"] isEqualToString:@"qq11"], "crosspost");

    CHECK([[ApolloOfflineArticleURLForPost(LinkPost(@"a1", @"https://www.example.com/news/story-1?ref=rss")) host] isEqualToString:@"www.example.com"], "article");
    CHECK(ApolloOfflineArticleURLForPost(LinkPost(@"a2", @"https://www.youtube.com/watch?v=abc")) == nil, "youtube isn't an article");
    CHECK(ApolloOfflineArticleURLForPost(LinkPost(@"a3", @"https://i.redd.it/x.jpg")) == nil, "image isn't an article");
    NSMutableDictionary *selfPost = LinkPost(@"a4", @"https://www.reddit.com/r/x/comments/a4/t/");
    selfPost[@"is_self"] = @YES;
    CHECK(ApolloOfflineArticleURLForPost(selfPost) == nil, "self post");
    CHECK(ApolloOfflineArticleURLForPost(LinkPost(@"a5", @"https://example.com/report.pdf")) == nil, "pdf skipped");

    CHECK([ApolloOfflinePageKey([NSURL URLWithString:@"https://WWW.Example.com/news/story-1/?ref=rss#top"]) isEqualToString:@"page:example.com/news/story-1?ref=rss"], "page key: %s",
          ApolloOfflinePageKey([NSURL URLWithString:@"https://WWW.Example.com/news/story-1/?ref=rss#top"]).UTF8String);
    CHECK([ApolloOfflinePageKey([NSURL URLWithString:@"https://example.com"]) isEqualToString:@"page:example.com/"], "bare host");
}

static NSData *Bytes(NSUInteger n) { return [NSMutableData dataWithLength:n]; }

// A web archive like WebKit's: the page HTML (with a share image) as the main resource.
static NSData *Archive(NSURL *url) {
    NSMutableString *html = [NSMutableString stringWithString:@"<html><head><title>Story</title>"
        "<meta property=\"og:image\" content=\"https://cdn.example.com/share.jpg?w=1200&amp;h=630\"></head><body>"];
    while (html.length < 20000) [html appendString:@"<p>Paragraph of the story.</p>"];
    [html appendString:@"</body></html>"];
    NSDictionary *plist = @{ @"WebMainResource": @{
        @"WebResourceData": [html dataUsingEncoding:NSUTF8StringEncoding], @"WebResourceMIMEType": @"text/html",
        @"WebResourceTextEncodingName": @"UTF-8", @"WebResourceURL": url.absoluteString } };
    return [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
}

static void TestWebArchiveHelpers(void) {
    NSURL *page = [NSURL URLWithString:@"https://www.example.com/news/story-1"];
    NSData *archive = Archive(page);
    NSString *mime = nil;
    NSData *html = ApolloOfflineWebArchiveMainResource(archive, &mime, NULL);
    CHECK(html.length > 20000 && [mime isEqualToString:@"text/html"], "main resource");
    CHECK([[ApolloOfflineWebArchiveShareImageURL(archive, page) absoluteString] isEqualToString:@"https://cdn.example.com/share.jpg?w=1200&h=630"], "og:image");
    CHECK(ApolloOfflineWebArchiveMainResource([@"junk" dataUsingEncoding:NSUTF8StringEncoding], NULL, NULL) == nil, "not an archive");
    CHECK([Key(ApolloOfflineFaviconURL(page).absoluteString) isEqualToString:@"favicon:example.com"], "favicon key");
}

// MARK: - Account isolation (review on PR #1745)

// The inbox, profile records, a page and a video of a batch account A
// downloaded, each carrying a synthetic marker so a leak is unmistakable.
static NSString *const kInboxMarker = @"SYNTHETIC-INBOX-MARKER-ACCOUNT-A";

// What any lookup a person could reach offline returns for `library`.
static BOOL ServesAnything(ApolloOfflineLibrary *library) {
    NSURL *oauthInbox = [NSURL URLWithString:@"https://oauth.reddit.com/message/inbox?limit=25&raw_json=1"];
    NSURL *webInbox = [NSURL URLWithString:@"https://www.reddit.com/message/inbox.json?limit=25"];
    NSURL *users = [NSURL URLWithString:@"https://oauth.reddit.com/api/user_data_by_account_ids?ids=t2_secretfriend"];
    NSURL *profile = [NSURL URLWithString:@"https://www.reddit.com/user/secretfriend/about.json"];
    return [library hasEntryForKey:ApolloOfflineKeyForURL(oauthInbox)] ||
           [library dataForKey:ApolloOfflineKeyForURL(webInbox) contentType:NULL] != nil ||
           [library hasEntryForKey:Key(@"https://oauth.reddit.com/best")] ||
           [library hasEntryForKey:Key(@"https://oauth.reddit.com/api/v1/me")] ||
           [library hasUserDataForURL:users] || [library userDataResponseForURL:users] != nil ||
           [library hasProfileForURL:profile] || [library profileResponseForURL:profile] != nil ||
           library.hasContentForActiveOwner;
}

// Account A's batch: its inbox, its own profile read, a feed page and a
// commenter's profile record, written the way a download saves them.
static void WriteAccountBatch(NSURL *dir, NSString *owner, NSString *inboxBody) {
    ApolloOfflineLibraryWriter *writer = [[ApolloOfflineLibraryWriter alloc] initWithLibraryDirectory:dir error:nil];
    writer.owner = owner;
    NSArray *inbox = inboxBody ? @[ @{ @"kind": @"t4", @"data": @{ @"id": @"m1", @"body": inboxBody } } ] : @[];
    NSURL *oauthInbox = [NSURL URLWithString:@"https://oauth.reddit.com/message/inbox?limit=25&raw_json=1"];
    CHECK([writer storeData:JSON(@{ @"kind": @"Listing", @"data": @{ @"after": [NSNull null], @"children": inbox } })
                contentType:@"application/json" forKey:ApolloOfflineKeyForURL(oauthInbox)], "inbox stored");
    CHECK([writer storeData:JSON(@{ @"name": @"TestAccount", @"marker": inboxBody ?: @"" }) contentType:@"application/json"
                     forKey:Key(@"https://oauth.reddit.com/api/v1/me")], "me stored");
    CHECK([writer storeFeedPage:ListingData(@[ @"a1" ], nil) forKey:Key(@"https://oauth.reddit.com/best") postNames:@[ @"t3_a1" ]],
          "feed stored");
    CHECK([writer storeData:JSON(@{ @"t2_secretfriend": @{ @"name": @"secretfriend",
                                    @"profile_img": @"https://www.redditstatic.com/avatars/defaults/v2/avatar_default_1.png" } })
                contentType:@"application/json" forKey:@"users:0"], "profile records stored");
    [writer noteFeedTitle:@"Home" posts:1];
    CHECK([writer commit:nil], "batch committed");
}

// The reviewer's repro: account A's OAuth inbox must not answer a lookup
// (OAuth or web-session URL) for any other account, for a signed-out app, or
// while Apollo can't tell who is signed in.
static void TestLibraryServesOnlyItsAccount(void) {
    NSURL *dir = TempDirectory();
    WriteAccountBatch(dir, TestOwner(), kInboxMarker);

    ApolloOfflineLibrary *asA = OpenLibrary(dir);
    NSURL *webInbox = [NSURL URLWithString:@"https://www.reddit.com/message/inbox.json?limit=25"];
    NSData *inbox = [asA dataForKey:ApolloOfflineKeyForURL(webInbox) contentType:NULL];
    NSString *inboxText = inbox ? [[NSString alloc] initWithData:inbox encoding:NSUTF8StringEncoding] : @"";
    CHECK([inboxText containsString:kInboxMarker], "account A still reads its own inbox offline");
    CHECK(ServesAnything(asA), "account A is served");
    NSURL *users = [NSURL URLWithString:@"https://oauth.reddit.com/api/user_data_by_account_ids?ids=t2_secretfriend"];
    NSURL *profile = [NSURL URLWithString:@"https://www.reddit.com/user/secretfriend/about.json"];
    CHECK([asA hasUserDataForURL:users] && [asA userDataResponseForURL:users] &&
          [asA hasProfileForURL:profile] && [asA profileResponseForURL:profile], "A has its profile records");
    CHECK([asA.owner isEqualToString:TestOwner()], "batch is stamped with A");

    NSString *index = [NSString stringWithContentsOfURL:[dir URLByAppendingPathComponent:@"index.json"] encoding:NSUTF8StringEncoding error:nil];
    CHECK(index.length > 0 && ![index.lowercaseString containsString:@"testaccounta"], "index has no username");

    // Switch from A to B.
    ApolloOfflineLibrary *asB = OpenLibraryAs(dir, ApolloOfflineOwnerForUsername(@"TestAccountB"));
    CHECK(asB.hasContent && !ServesAnything(asB), "account B gets nothing from A's batch");
    // Signed out.
    CHECK(!ServesAnything(OpenLibraryAs(dir, ApolloOfflineSignedOutOwner)), "signed out gets nothing");
    // Identity not known yet (launch, unreadable account archive).
    CHECK(!ServesAnything(OpenLibraryAs(dir, nil)), "unknown account gets nothing");
    // The same library object follows the active account both ways.
    asA.activeOwner = ApolloOfflineOwnerForUsername(@"TestAccountB");
    CHECK(!ServesAnything(asA), "switching the live library to B hides A's batch");
    asA.activeOwner = TestOwner();
    CHECK(ServesAnything(asA), "switching back to A serves it again");

    // B saves its own batch: it replaces A's and A can't read it.
    WriteAccountBatch(dir, ApolloOfflineOwnerForUsername(@"TestAccountB"), nil);
    [asA reload];
    CHECK(!ServesAnything(asA), "A can't read B's batch");
    [asB reload];
    CHECK(ServesAnything(asB), "B reads its own batch");
    NSData *inboxB = [asB dataForKey:ApolloOfflineKeyForURL(webInbox) contentType:NULL];
    CHECK(inboxB && ![[[NSString alloc] initWithData:inboxB encoding:NSUTF8StringEncoding] containsString:kInboxMarker],
          "B's inbox has none of A's");
    [NSFileManager.defaultManager removeItemAtURL:dir.URLByDeletingLastPathComponent error:nil];
}

static NSString *const kInboxMarkerB = @"SYNTHETIC-INBOX-MARKER-ACCOUNT-B";

static NSString *Text(NSData *data) {
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
}

// Review repro 1: A's index is loaded, then B commits a batch into the same
// directory. Until A's library reloads, its index still names A's files; none
// of those names may now point at B's bytes.
static void TestStaleIndexAfterAnotherCommit(void) {
    NSURL *dir = TempDirectory();
    WriteAccountBatch(dir, TestOwner(), kInboxMarker);
    ApolloOfflineLibrary *asA = OpenLibrary(dir);
    NSURL *webInbox = [NSURL URLWithString:@"https://www.reddit.com/message/inbox.json?limit=25"];
    NSString *inboxKey = ApolloOfflineKeyForURL(webInbox);
    CHECK([Text([asA dataForKey:inboxKey contentType:NULL]) containsString:kInboxMarker], "A reads its inbox before B commits");

    // B commits; A has not reloaded yet.
    WriteAccountBatch(dir, ApolloOfflineOwnerForUsername(@"TestAccountB"), kInboxMarkerB);
    CHECK(![Text([asA dataForKey:inboxKey contentType:NULL]) containsString:kInboxMarkerB],
          "A's stale index never returns B's inbox");
    CHECK(![Text([asA dataForKey:Key(@"https://oauth.reddit.com/api/v1/me") contentType:NULL]) containsString:kInboxMarkerB],
          "A's stale index never returns B's account read");
    // A cursor into a saved page goes through the same reader.
    CHECK([asA dataForKey:@"feed:home|t3_a1" contentType:NULL] == nil, "A's stale cursor returns nothing from B's page");
    CHECK([asA fileURLForKey:inboxKey] == nil, "A's stale index has no file for the key");

    // After reloading, A sees B's batch as another account's: still nothing.
    [asA reload];
    CHECK(!ServesAnything(asA), "after reload A gets nothing from B's batch");
    [NSFileManager.defaultManager removeItemAtURL:dir.URLByDeletingLastPathComponent error:nil];
}

// Review repro 2: what a batch holds (its posts, feeds, videos, pages) is
// account data too, so those getters answer only for the batch's account.
static void TestMetadataOnlyForItsAccount(void) {
    NSURL *dir = TempDirectory();
    WriteAccountBatch(dir, TestOwner(), kInboxMarker);

    ApolloOfflineLibrary *asA = OpenLibrary(dir);
    CHECK([asA.savedPostIDs isEqualToArray:@[ @"a1" ]], "A sees its saved post ids");
    CHECK([asA.feedTitles isEqualToArray:@[ @"Home" ]] && asA.postCount == 1 && asA.downloadedAt != nil,
          "A sees its batch metadata");

    NSArray<NSString *> *others = @[ ApolloOfflineOwnerForUsername(@"TestAccountB"), ApolloOfflineSignedOutOwner ];
    for (NSString *owner in others) {
        ApolloOfflineLibrary *other = OpenLibraryAs(dir, owner);
        CHECK(other.savedPostIDs.count == 0, "another account sees no saved post ids");
        CHECK(other.feedTitles.count == 0 && other.postCount == 0, "another account sees no feeds or posts");
        CHECK(other.videoCount == 0 && other.videoSeconds == 0 && other.pageCount == 0 && other.downloadedAt == nil,
              "another account sees no videos, pages or date");
    }
    ApolloOfflineLibrary *unknown = OpenLibraryAs(dir, nil);
    CHECK(unknown.savedPostIDs.count == 0 && unknown.feedTitles.count == 0 && unknown.postCount == 0,
          "a nil active owner sees no batch metadata");
    // Storage facts stay visible, so Settings can still show and delete the batch.
    CHECK(unknown.hasContent && unknown.totalBytes > 0, "a nil active owner still sees a batch is on disk");

    // The same object follows a switch away and back.
    asA.activeOwner = ApolloOfflineOwnerForUsername(@"TestAccountB");
    CHECK(asA.savedPostIDs.count == 0 && asA.feedTitles.count == 0 && asA.postCount == 0, "switching to B hides A's metadata");
    asA.activeOwner = TestOwner();
    CHECK(asA.savedPostIDs.count == 1 && asA.postCount == 1, "switching back to A shows it again");
    [NSFileManager.defaultManager removeItemAtURL:dir.URLByDeletingLastPathComponent error:nil];
}

// Review repro 3: an alias shares its key's file, so overwriting the key must
// not leave the alias pointing at a deleted file.
static void TestAliasFollowsOverwrittenKey(void) {
    NSURL *dir = TempDirectory();
    ApolloOfflineLibraryWriter *writer = OwnedWriter(dir);
    NSData *one = [@"one" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *two = [@"twotwo" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK([writer storeData:one contentType:@"text/plain" forKey:@"k"], "store key");
    CHECK([writer storeAlias:@"k-alias" forKey:@"k"], "alias");
    CHECK([writer storeAlias:@"k-alias-2" forKey:@"k-alias"], "alias of an alias");
    CHECK(![writer storeAlias:@"nothing-alias" forKey:@"missing"], "no alias for a missing key");
    CHECK([writer storeData:two contentType:@"text/plain" forKey:@"k"], "overwrite key");
    CHECK(writer.bytesWritten == two.length, "aliases add no bytes: %llu", writer.bytesWritten);

    // Videos share files the same way (redgifs and Streamable HD + mobile URLs).
    NSURL *firstVideo = [writer scratchFileURLWithExtension:@"mp4"];
    [Bytes(4) writeToURL:firstVideo atomically:YES];
    CHECK([writer storeVideoFile:firstVideo forKey:@"v" pathExtension:@"mp4" duration:3], "store video");
    CHECK([writer storeAlias:@"v-alias" forKey:@"v"], "video alias");
    NSURL *secondVideo = [writer scratchFileURLWithExtension:@"mp4"];
    [Bytes(9) writeToURL:secondVideo atomically:YES];
    CHECK([writer storeVideoFile:secondVideo forKey:@"v" pathExtension:@"mp4" duration:3], "overwrite video");

    // Storing under an alias key gives the alias its own file and leaves the key alone.
    CHECK([writer storeData:one contentType:@"text/plain" forKey:@"k-alias-2"], "replace an alias with its own data");
    [writer noteFeedTitle:@"Home" posts:1];
    CHECK([writer commit:nil], "commit");

    ApolloOfflineLibrary *library = OpenLibrary(dir);
    NSString *type = nil;
    CHECK([library hasEntryForKey:@"k-alias"], "alias still listed");
    CHECK([Text([library dataForKey:@"k-alias" contentType:&type]) isEqualToString:@"twotwo"] && [type isEqualToString:@"text/plain"],
          "alias reads the key's current data");
    CHECK([Text([library dataForKey:@"k" contentType:NULL]) isEqualToString:@"twotwo"], "key reads its current data");
    CHECK([Text([library dataForKey:@"k-alias-2" contentType:NULL]) isEqualToString:@"one"], "replaced alias reads its own data");
    CHECK(![library hasEntryForKey:@"nothing-alias"], "no entry for a refused alias");
    NSURL *aliasFile = [library fileURLForKey:@"v-alias"];
    CHECK(aliasFile && [[NSData dataWithContentsOfURL:aliasFile] length] == 9, "video alias plays the current file");
    CHECK([[library fileURLForKey:@"v"] isEqual:aliasFile], "video alias and key share one file");
    CHECK(library.videoCount == 1, "an overwritten video counts once: %lu", (unsigned long)library.videoCount);

    // An alias answers only for the batch's account, like its key.
    library.activeOwner = ApolloOfflineOwnerForUsername(@"TestAccountB");
    CHECK(![library hasEntryForKey:@"k-alias"] && [library dataForKey:@"k-alias" contentType:NULL] == nil &&
          [library fileURLForKey:@"v-alias"] == nil, "another account gets nothing through an alias");
    [NSFileManager.defaultManager removeItemAtURL:dir.URLByDeletingLastPathComponent error:nil];
}

// Runs `block` once, just before the next +[NSData dataWithContentsOfURL:]:
// the point where another thread can switch accounts during a build.
static void BeforeNextFileRead(void (^block)(void)) {
    Method method = class_getClassMethod([NSData class], @selector(dataWithContentsOfURL:));
    __block IMP original = NULL;
    IMP hook = imp_implementationWithBlock(^NSData *(id cls, NSURL *url) {
        method_setImplementation(method, original);
        block();
        return ((NSData *(*)(id, SEL, NSURL *))original)(cls, @selector(dataWithContentsOfURL:), url);
    });
    original = method_setImplementation(method, hook);
}

// Switching accounts while the profile records are being read must not answer
// the new account, or leave the old one with an empty or partial cache.
static void TestAccountSwitchWhileReadingUserRecords(void) {
    NSURL *dir = TempDirectory();
    ApolloOfflineLibraryWriter *writer = OwnedWriter(dir);
    [writer storeData:JSON(@{ @"t2_aa": @{ @"name": @"Alice" } }) contentType:@"application/json" forKey:@"users:1"];
    [writer storeData:JSON(@{ @"t2_bb": @{ @"name": @"Bob" } }) contentType:@"application/json" forKey:@"users:2"];
    [writer noteFeedTitle:@"Home" posts:1];
    CHECK([writer commit:nil], "commit");

    NSURL *lookup = [NSURL URLWithString:@"https://oauth.reddit.com/api/user_data_by_account_ids?ids=t2_aa,t2_bb"];
    NSURL *alice = [NSURL URLWithString:@"https://oauth.reddit.com/user/alice/about"];
    NSURL *bob = [NSURL URLWithString:@"https://oauth.reddit.com/user/bob/about"];
    for (NSString *other in @[ ApolloOfflineOwnerForUsername(@"TestAccountB"), ApolloOfflineSignedOutOwner ]) {
        ApolloOfflineLibrary *library = OpenLibrary(dir);
        __block BOOL switched = NO;
        BeforeNextFileRead(^{ switched = YES; library.activeOwner = other; });
        CHECK([library userDataResponseForURL:lookup] == nil && switched, "a switch mid-build answers nothing");
        CHECK(![library hasUserDataForURL:lookup] && ![library hasProfileForURL:alice], "nor does the other account later");

        // No reload: the records must be complete as soon as A is back.
        library.activeOwner = TestOwner();
        NSData *answer = [library userDataResponseForURL:lookup];
        NSDictionary *records = answer ? [NSJSONSerialization JSONObjectWithData:answer options:0 error:nil] : nil;
        CHECK(records.count == 2, "switching back finds every record: %lu", (unsigned long)records.count);
        CHECK([library hasProfileForURL:alice] && [library hasProfileForURL:bob], "and every profile");
    }
    [NSFileManager.defaultManager removeItemAtURL:dir.URLByDeletingLastPathComponent error:nil];
}

static void TestUnownedBatches(void) {
    NSURL *dir = TempDirectory();
    // A writer with no account can't replace anything.
    ApolloOfflineLibraryWriter *unowned = [[ApolloOfflineLibraryWriter alloc] initWithLibraryDirectory:dir error:nil];
    [unowned storeData:Bytes(10) contentType:nil forKey:@"k"];
    [unowned noteFeedTitle:@"Home" posts:1];
    CHECK(![unowned commit:nil], "unowned batch isn't committed");
    CHECK(!OpenLibrary(dir).hasContent, "nothing on disk");
    // A batch from before account isolation (index version 1, no owner) reads as empty.
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [Bytes(5) writeToURL:[dir URLByAppendingPathComponent:@"e1"] atomically:YES];
    [JSON(@{ @"version": @1, @"posts": @1, @"entries": @{ @"api:/message/inbox|": @{ @"file": @"e1", @"type": @"application/json" } } })
        writeToURL:[dir URLByAppendingPathComponent:@"index.json"] atomically:YES];
    ApolloOfflineLibrary *old = OpenLibrary(dir);
    CHECK(!old.hasContent && ![old hasEntryForKey:@"api:/message/inbox|"], "old unowned batch is never served");
    [NSFileManager.defaultManager removeItemAtURL:dir.URLByDeletingLastPathComponent error:nil];
}

// Videos, files and saved pages, under the same rule (a batch with one of each).
static void TestLibraryGatesMediaAndPages(void) {
    NSURL *dir = TempDirectory();
    ApolloOfflineLibraryWriter *writer = OwnedWriter(dir);
    NSURL *scratch = [writer scratchFileURLWithExtension:@"mp4"];
    [Bytes(500) writeToURL:scratch atomically:YES];
    CHECK([writer storeVideoFile:scratch forKey:ApolloOfflineVideoKey(@"vid123") pathExtension:@"mp4" duration:10], "video stored");
    NSURL *article = [NSURL URLWithString:@"https://example.com/private-story"];
    CHECK([writer storePageArchive:Bytes(300) forURL:article], "page stored");
    NSURL *cardPage = [NSURL URLWithString:@"https://example.org/card-only"];
    CHECK([writer storeLinkCard:[@"<html>card</html>" dataUsingEncoding:NSUTF8StringEncoding] forURL:cardPage], "card stored");
    [writer noteFeedTitle:@"Home" posts:1];
    CHECK([writer commit:nil], "commit");
    NSURL *player = [NSURL URLWithString:@"https://v.redd.it/vid123/HLSPlaylist.m3u8"];
    NSString *videoKey = ApolloOfflineVideoKey(@"vid123");
    ApolloOfflineLibrary *asA = OpenLibrary(dir);
    CHECK([asA videoFileURLForURL:player] && [asA fileURLForKey:videoKey], "A plays its video");
    CHECK([asA hasPageForURL:article] && [asA pageArchiveForURL:article] && [asA hasPageForURL:cardPage] &&
          [asA pageDocumentForURL:cardPage contentType:NULL], "A opens its pages");
    for (NSString *other in @[ ApolloOfflineOwnerForUsername(@"TestAccountB"), ApolloOfflineSignedOutOwner ]) {
        ApolloOfflineLibrary *library = OpenLibraryAs(dir, other);
        CHECK(![library videoFileURLForURL:player] && ![library fileURLForKey:videoKey], "no video for another account");
        CHECK(![library hasPageForURL:article] && ![library pageArchiveForURL:article] &&
              ![library pageDocumentForURL:article contentType:NULL] && ![library hasPageForURL:cardPage] &&
              ![library pageDocumentForURL:cardPage contentType:NULL], "no pages for another account");
    }
    ApolloOfflineLibrary *unknown = OpenLibraryAs(dir, nil);
    CHECK(![unknown videoFileURLForURL:player] && ![unknown hasPageForURL:article], "nothing while unknown");
    [NSFileManager.defaultManager removeItemAtURL:dir.URLByDeletingLastPathComponent error:nil];
}

// The active-account policy, as a truth table (ApolloOfflineMode.xm feeds it
// AccountManager's live selection and the persisted mirror).
static void TestResolveActiveAccount(void) {
    const ApolloOfflineAccountState U = ApolloOfflineAccountUnknown, O = ApolloOfflineAccountSignedOut, I = ApolloOfflineAccountSignedIn;
    NSString *a = ApolloOfflineOwnerForUsername(@"TestAccountA"), *b = ApolloOfflineOwnerForUsername(@"TestAccountB");
    NSString *out = ApolloOfflineSignedOutOwner;
    struct { ApolloOfflineAccountState live; NSString *liveName; ApolloOfflineAccountState persisted; NSString *persistedName;
             BOOL seen; NSString *owner; NSString *name; const char *why; } rows[] = {
        { I, @"TestAccountA", I, @"TestAccountB", NO,  a,   @"TestAccountA", "live signed-in wins over the mirror" },
        { I, @"TestAccountA", O, nil,             YES, a,   @"TestAccountA", "live signed-in wins after launch too" },
        { O, nil, O, nil,                         NO,  out, nil,             "signed out when both agree" },
        { O, nil, O, nil,                         YES, out, nil,             "and later" },
        { O, nil, I, @"TestAccountA",             NO,  a,   @"TestAccountA", "launch: accounts not loaded yet, use the mirror" },
        { O, nil, I, @"TestAccountA",             YES, nil, nil,             "later: a sign-out still being written is unknown" },
        { O, nil, U, nil,                         NO,  nil, nil,             "live signed-out without the mirror is unknown" },
        { U, nil, I, @"TestAccountB",             NO,  b,   @"TestAccountB", "launch: unreadable live, use the mirror" },
        { U, nil, I, @"TestAccountB",             YES, nil, nil,             "later: the mirror may be stale" },
        { U, nil, O, nil,                         NO,  out, nil,             "launch: mirror says signed out" },
        { U, nil, O, nil,                         YES, out, nil,             "a confirmed-empty mirror with unreadable live" },
        { U, nil, U, nil,                         NO,  nil, nil,             "nothing known" },
        { I, @"", I, @"TestAccountA",             NO,  a,   @"TestAccountA", "a nameless live account isn't trusted" },
    };
    for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++) {
        NSString *name = @"unset";
        NSString *owner = ApolloOfflineResolveOwner(rows[i].live, rows[i].liveName, rows[i].persisted, rows[i].persistedName,
                                                    rows[i].seen, &name);
        BOOL ownerOK = rows[i].owner ? [owner isEqualToString:rows[i].owner] : owner == nil;
        BOOL nameOK = rows[i].name ? [name isEqualToString:rows[i].name] : name == nil;
        CHECK(ownerOK && nameOK, "resolver row %zu: %s (got %s / %s)", i, rows[i].why, owner.UTF8String ?: "nil", name.UTF8String ?: "nil");
    }
}

// Who signed a sent request, against the credential the batch pinned.
static void TestSignerCheck(void) {
    NSString *token = @"real-oauth-token";
    // OAuth: the pinned bearer on oauth.reddit.com, untouched by the web rewrite.
    CHECK(ApolloOfflineReplySignedByPin(token, nil, @"oauth.reddit.com", @"Bearer real-oauth-token", nil, nil), "OAuth: own bearer");
    CHECK(!ApolloOfflineReplySignedByPin(token, nil, @"oauth.reddit.com", @"Bearer someone-else", nil, nil), "OAuth: another bearer");
    CHECK(!ApolloOfflineReplySignedByPin(token, nil, @"www.reddit.com", nil, @"reddit_session=x", @"testaccountb"), "OAuth: rewritten to a cookie");
    CHECK(!ApolloOfflineReplySignedByPin(token, nil, @"oauth.reddit.com", nil, nil, nil), "OAuth: bearer stripped");
    // Web session: the rewrite signed it with the pinned account's cookie.
    CHECK(ApolloOfflineReplySignedByPin(@"synthetic", @"TestAccountA", @"www.reddit.com", nil, @"reddit_session=x", @"testaccounta"), "web: own cookie");
    CHECK(!ApolloOfflineReplySignedByPin(@"synthetic", @"TestAccountA", @"www.reddit.com", nil, @"reddit_session=y", @"testaccountb"), "web: B's cookie");
    CHECK(!ApolloOfflineReplySignedByPin(@"synthetic", @"TestAccountA", @"oauth.reddit.com", @"Bearer synthetic", nil, nil), "web: never rewritten");
    // Signed out: nothing at all.
    CHECK(ApolloOfflineReplySignedByPin(nil, nil, @"www.reddit.com", nil, nil, nil), "signed out: no credential");
    CHECK(!ApolloOfflineReplySignedByPin(nil, nil, @"www.reddit.com", nil, @"reddit_session=x", @"testaccountb"), "signed out: a cookie got on");
    CHECK(!ApolloOfflineReplySignedByPin(nil, nil, @"www.reddit.com", @"Bearer t", nil, nil), "signed out: a bearer got on");
    CHECK(!ApolloOfflineReplySignedByPin(nil, nil, @"www.reddit.com", nil, @"", @"testaccountb"), "signed out: a marker means a session signed it");
}

static void TestRemoveUnownedBatch(void) {
    NSURL *dir = TempDirectory();
    ApolloOfflineLibrary *library = OpenLibrary(dir);
    CHECK(![library removeUnownedBatch], "nothing to remove");
    ApolloOfflineLibraryWriter *writer = OwnedWriter(dir);
    [writer storeData:Bytes(5) contentType:nil forKey:@"k"];
    [writer noteFeedTitle:@"Home" posts:1];
    [writer commit:nil];
    [library reload];
    CHECK(![library removeUnownedBatch] && library.hasContent, "an owned batch stays");

    // An index that's there but can't be read (a launch before first unlock)
    // says nothing about the batch. A folder in its place fails the same read,
    // for root too, where file permissions wouldn't.
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *index = [dir URLByAppendingPathComponent:@"index.json"], *aside = [dir URLByAppendingPathComponent:@"index.aside"];
    CHECK([fm moveItemAtURL:index toURL:aside error:nil] &&
          [fm createDirectoryAtURL:index withIntermediateDirectories:NO attributes:nil error:nil], "make the index unreadable");
    CHECK(![library removeUnownedBatch], "an unreadable index isn't a reason to delete");
    CHECK([fm fileExistsAtPath:aside.path], "the batch is still on disk");
    [fm removeItemAtURL:index error:nil];
    [fm moveItemAtURL:aside toURL:index error:nil];
    [library reload];
    CHECK([library dataForKey:@"k" contentType:NULL].length == 5, "and is served once the index can be read");
    CHECK(![library removeUnownedBatch], "still owned");

    [JSON(@{ @"version": @1, @"posts": @1, @"entries": @{ @"k": @{ @"file": @"e1" } } })
        writeToURL:[dir URLByAppendingPathComponent:@"index.json"] atomically:YES];
    CHECK([library removeUnownedBatch], "a pre-isolation batch is removed");
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:dir.path], "its files are gone");
    [NSFileManager.defaultManager removeItemAtURL:dir.URLByDeletingLastPathComponent error:nil];
}

static void TestOwnerStamps(void) {
    NSString *a = ApolloOfflineOwnerForUsername(@"TestAccountA");
    CHECK([a hasPrefix:@"user:"] && a.length == 5 + 64, "owner is a hash: %s", a.UTF8String);
    CHECK([a isEqualToString:ApolloOfflineOwnerForUsername(@" testaccounta ")], "owner ignores case and spaces");
    CHECK(![a containsString:@"testaccounta"], "owner never stores the username");
    CHECK(![a isEqualToString:ApolloOfflineOwnerForUsername(@"TestAccountB")], "accounts differ");
    CHECK(ApolloOfflineOwnerForUsername(@"") == nil && ApolloOfflineOwnerForUsername(nil) == nil, "no name, no owner");
    CHECK(ApolloOfflineOwnerMatches(a, a) && !ApolloOfflineOwnerMatches(a, nil) && !ApolloOfflineOwnerMatches(nil, nil) &&
          !ApolloOfflineOwnerMatches(a, ApolloOfflineSignedOutOwner), "matching");
}

int main(void) {
    @autoreleasepool {
        TestFeedKeys();
        TestURLKeys();
        TestPolicy();
        TestImageURLs();
        TestAnimatedImageURLs();
        TestTruncate();
        TestWriterAndLibrary();
        TestAPISpacing();
        TestUserDataHelpers();
        TestRemovingReadPosts();
        TestAutoRefreshPolicy();
        TestVideoKeys();
        TestVideoForPost();
        TestRenditions();
        TestHostedAndArticles();
        TestWebArchiveHelpers();
        TestLibraryGatesMediaAndPages();
        TestResolveActiveAccount();
        TestSignerCheck();
        TestRemoveUnownedBatch();
        TestOwnerStamps();
        TestLibraryServesOnlyItsAccount();
        TestUnownedBatches();
        TestStaleIndexAfterAnotherCommit();
        TestMetadataOnlyForItsAccount();
        TestAliasFollowsOverwrittenKey();
        TestAccountSwitchWhileReadingUserRecords();
    }
    if (sFailures) {
        fprintf(stderr, "%d failure(s)\n", sFailures);
        return 1;
    }
    printf("offline library tests passed\n");
    return 0;
}
