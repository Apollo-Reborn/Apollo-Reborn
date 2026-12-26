// ApolloPostTitleWidth.h — the width a post title row has to report so that its
// pills are placed the way they were measured (#1983). Plain C, so the host
// test in tests/post_title_width_tests.c runs the shipped code.

#ifndef APOLLO_POST_TITLE_WIDTH_H
#define APOLLO_POST_TITLE_WIDTH_H

#include <math.h>

// measuredWidth/measuredHeight: what Apollo's own measuring returned.
// titleHeight: the title text alone. availableWidth: the width it measured in.
//
// Apollo adds a pill's height only when that pill starts a new line, so a row
// taller than its text is a row that wrapped. Placing wraps again, in whatever
// width was reported, so a wrapped row has to report the width it wrapped in.
// A row that didn't wrap already reports the sum of its parts and is left alone.
static inline double ApolloPostTitleReportedWidth(double measuredWidth, double measuredHeight,
                                                  double titleHeight, double availableWidth) {
    if (!isfinite(availableWidth) || availableWidth <= measuredWidth) return measuredWidth;
    // A new line adds at least its 3pt gap; half a point absorbs rounding.
    return measuredHeight > titleHeight + 0.5 ? availableWidth : measuredWidth;
}

#endif
