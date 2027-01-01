// Host tests for ApolloPostTitleWidth.h (#1983: a picture covering the NSFW tag).
//
// Apollo's two wrapping passes are modelled from the binary, 1.15.11:
//   measureRow = sub_1004625c8 (-[PostTitleNode calculateSizeThatFits:])
//   placeRow   = sub_100461e94 (-[PostTitleNode layout])
// The width measureRow returns goes through the shipped helper, as the hook
// does, and placeRow must then put every pill inside the measured height.

#include "ApolloPostTitleWidth.h"

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

typedef struct { double w, h; } Size;
typedef struct { double x, y, w, h; } Rect;

static int failures = 0;

static void expectNear(const char *name, double actual, double expected) {
    if (fabs(actual - expected) < 0.01) return;
    fprintf(stderr, "FAIL %s: got %.2f, expected %.2f\n", name, actual, expected);
    failures++;
}

static void expectTrue(const char *name, bool ok) {
    if (ok) return;
    fprintf(stderr, "FAIL %s\n", name);
    failures++;
}

// sub_1004608bc: "pill <= room", with Swift's relative tolerance.
static bool fits(double room, double pill) {
    if (pill <= room) return true;
    double larger = fabs(pill) > fabs(room) ? fabs(pill) : fabs(room);
    return pill - room <= larger * 1.4901161193847656e-08;
}

// A pill never measures wider than the row it is offered.
static Size offered(Size pill, double row) {
    if (pill.w > row) pill.w = row;
    return pill;
}

static Size measureRow(double row, Size title, const Size *pills, int count) {
    Rect last = { 0, 0, title.w, title.h };
    Size total = title;
    for (int i = 0; i < count; i++) {
        Size pill = offered(pills[i], row);
        double endX = last.x + last.w, endY = last.y + last.h;
        if (fits(row - endX - 4, pill.w)) {
            total.w = total.w + 4 + pill.w < row ? total.w + 4 + pill.w : row;
            last = (Rect){ endX + 4, endY - pill.h, pill.w, pill.h };
        } else {
            total.h += pill.h + 3; // the width is not touched: Apollo's bug
            last = (Rect){ 0, endY, pill.w, pill.h };
        }
    }
    return total;
}

static double placeRow(double width, Size title, const Size *pills, int count, Rect *out) {
    Rect last = { 0, 0, title.w, title.h };
    double bottom = title.h;
    for (int i = 0; i < count; i++) {
        Size pill = offered(pills[i], width);
        double endX = last.x + last.w, endY = last.y + last.h;
        if (fits(width - endX - 4, pill.w)) last = (Rect){ endX + 4, endY - pill.h, pill.w, pill.h };
        else last = (Rect){ 0, endY + 3, pill.w, pill.h };
        out[i] = last;
        if (last.y + last.h > bottom) bottom = last.y + last.h;
    }
    return bottom;
}

static double reported(double row, Size title, Size measured) {
    return ApolloPostTitleReportedWidth(measured.w, measured.h, title.h, row);
}

int main(void) {
    Rect placed[4];

    // The reported post, with the sizes read off the running 4.3.0 build.
    Size title = { 284, 23 }, flair = { 289, 20.0 + 1.0 / 3 }, nsfw = { 53.0 + 2.0 / 3, 20 };
    Size pills[] = { flair, nsfw };
    Size measured = measureRow(408, title, pills, 2);
    expectNear("model matches the build: measured width", measured.w, 341.67);
    expectNear("model matches the build: measured height", measured.h, 46.33);
    expectNear("model matches the build: Apollo's own width overflows by a line",
               placeRow(measured.w, title, pills, 2, placed) - measured.h, 23);

    double width = reported(408, title, measured);
    expectNear("a wrapped row reports the width it wrapped in", width, 408);
    expectNear("nothing sticks out below the row", placeRow(width, title, pills, 2, placed), measured.h);
    expectNear("the NSFW tag sits beside the flair", placed[1].x, 293);

    // Nearest case that must not change: the pills all fit beside the title.
    Size shortTitle = { 90, 23 }, meme = { 48, 20 };
    Size oneLine[] = { meme, nsfw };
    measured = measureRow(408, shortTitle, oneLine, 2);
    expectNear("a one-line row keeps Apollo's width", reported(408, shortTitle, measured), measured.w);
    expectNear("a title with no pills keeps Apollo's width", reported(408, title, title), 284);

    // A flair alone on the second line was squeezed to the title's width.
    Size us = { 18, 23 }, longFlair = { 400, 20 };
    measured = measureRow(408, us, &longFlair, 1);
    placeRow(measured.w, us, &longFlair, 1, placed);
    expectNear("model: Apollo squeezes the flair to the title", placed[0].w, 18);
    placeRow(reported(408, us, measured), us, &longFlair, 1, placed);
    expectNear("the flair keeps its own width", placed[0].w, 400);

    // An unbounded offer never wraps and must not turn into an infinite width.
    expectNear("unbounded row", ApolloPostTitleReportedWidth(341, 46, 23, INFINITY), 341);

    // Every mix of row, title and up to four pills: the pills stay inside the
    // measured height, at the width they were measured with.
    uint32_t seed = 1983;
    int brokenBefore = 0;
    for (int n = 0; n < 200000; n++) {
        double r[7];
        for (int k = 0; k < 7; k++) {
            seed = seed * 1664525u + 1013904223u;
            r[k] = (seed >> 8) / 16777216.0;
        }
        double row = 200 + floor(r[0] * 700) / 3;
        Size t = { 5 + r[1] * (row - 5), 23 };
        int count = 1 + (int)(r[2] * 4);
        Size p[4];
        for (int k = 0; k < count; k++) p[k] = (Size){ 20 + r[3 + k] * (k == 1 ? row : 110), 20 };
        Size m = measureRow(row, t, p, count);
        double w = reported(row, t, m);
        if (placeRow(m.w, t, p, count, placed) > m.h + 0.01) brokenBefore++;
        bool ok = placeRow(w, t, p, count, placed) <= m.h + 0.01 && w <= row + 0.01;
        for (int k = 0; k < count; k++) ok = ok && fabs(placed[k].w - offered(p[k], row).w) < 0.01;
        if (!ok) { expectTrue("sweep: placed as measured", false); break; }
    }
    expectTrue("sweep reaches rows Apollo gets wrong", brokenBefore > 1000);

    if (failures) return 1;
    printf("post_title_width_tests passed (%d of 200000 rows overflowed with Apollo's own width)\n", brokenBefore);
    return 0;
}
