// Whole drags over a fullscreen video, run through the scrub rules (#1785) against a
// model of Apollo's own handler (sub_10036055c), which asks on every callback whether
// the drag started on the visible control bar and does nothing if it did.
#import "ApolloVideoScrubPolicy.h"

static int failures = 0;
#define CHECK(cond, ...) do { if (!(cond)) { failures++; printf("FAIL line %d: ", __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

typedef struct { BOOL playing; double position, initialSeconds; int seeks; } Video;

// What Apollo does with one callback, given what it sees of the bar.
static void Apollo(Video *v, char phase, BOOL barUnderStart, double moved) {
    if (barUnderStart) return;
    if (phase == 'b') { v->initialSeconds = v->position; v->playing = NO; }
    else if (phase == 'c') { v->position = v->initialSeconds + moved; v->seeks++; }
    else v->playing = YES; // ended, cancelled and failed all resume
}

// bar: one letter per callback, 'B' = the visible bar is under the start point.
// The first callback is .began, the last one .ended.
static Video Drag(const char *bar, BOOL fixed) {
    Video v = { YES, 10, 0, 0 };
    ApolloVideoScrubOwner owner = ApolloVideoScrubOwnerNone;
    size_t n = strlen(bar);
    for (size_t i = 0; i < n; i++) {
        BOOL under = bar[i] == 'B';
        char phase = i == 0 ? 'b' : i == n - 1 ? 'e' : 'c';
        ApolloVideoScrubAction action = ApolloVideoScrubActionPassOn;
        if (fixed) {
            if (phase == 'b') owner = ApolloVideoScrubOwnerOnBegan(under);
            action = ApolloVideoScrubActionFor(owner, under);
        }
        if (action == ApolloVideoScrubActionKeepIgnoring) continue;
        Apollo(&v, phase, action == ApolloVideoScrubActionKeepScrubbing ? NO : under, (double)i);
    }
    return v;
}

int main(void) {
    @autoreleasepool {
        // The two reported ways it went wrong, first as Apollo does them alone.
        CHECK(!Drag("..BBB", NO).playing, "the model no longer shows the stuck pause");
        CHECK(Drag("BB..B", NO).position < 5, "the model no longer shows the jump to the start");

        // The bar appears under a scrub in flight (the video finished loading): it goes on
        // following the finger and plays again when the finger lifts.
        for (NSString *bar in @[@"..BBB", @"....B", @".BBBB", @"..B.B", @".B.B."]) {
            Video v = Drag(bar.UTF8String, YES);
            CHECK(v.playing, "%s: left paused", bar.UTF8String);
            CHECK(v.seeks == 3 && v.position == 13, "%s: stopped following the finger (%d seeks, at %.0f)", bar.UTF8String, v.seeks, v.position);
        }
        // The bar hides under a drag it owned: never a scrub.
        for (NSString *bar in @[@"BB..B", @"B....", @"BBBB.", @"B.B.B"]) {
            Video v = Drag(bar.UTF8String, YES);
            CHECK(v.playing && v.seeks == 0 && v.position == 10, "%s: the video was touched (%d seeks, at %.0f)", bar.UTF8String, v.seeks, v.position);
        }
        // A bar that stays put, or was never there: exactly what Apollo does alone.
        for (NSString *bar in @[@".....", @"BBBBB", @"..", @"BB"]) {
            Video with = Drag(bar.UTF8String, YES), without = Drag(bar.UTF8String, NO);
            CHECK(with.playing == without.playing && with.position == without.position && with.seeks == without.seeks, "%s: changed", bar.UTF8String);
        }
        // A callback with no .began before it is Apollo's to answer.
        CHECK(ApolloVideoScrubActionFor(ApolloVideoScrubOwnerNone, YES) == ApolloVideoScrubActionPassOn, "no .began, bar");
        CHECK(ApolloVideoScrubActionFor(ApolloVideoScrubOwnerNone, NO) == ApolloVideoScrubActionPassOn, "no .began, no bar");

        printf(failures ? "video scrub policy tests: %d FAILED\n" : "video scrub policy tests: all passed\n", failures);
        return failures ? 1 : 0;
    }
}
