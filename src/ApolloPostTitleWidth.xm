// ApolloPostTitleWidth.xm — keeps a post title's pills (link host, flair, NSFW,
// spoiler) in the room their row was given (#1983).
//
// PostTitleNode wraps its pills by hand, twice, with two separate functions:
//   measuring  -calculateSizeThatFits: -> sub_1004625c8, in the row's full width
//   placing    -layout                 -> sub_100461e94, in the node's own width
// The width measuring reports is the title's, plus each pill that fits beside
// what came before it. A pill that starts a new line adds to the height but not
// to the width. So with a flair wider than the title, the reported width is too
// narrow for the flair's own line: a tag measured beside the flair no longer fits
// there when placed, drops to a line nobody made room for, and the picture under
// the title covers it. In the reported post: title 284pt, flair 289pt, NSFW 54pt
// in a 408pt row reports 284 + 4 + 54 = 342, which leaves 49pt beside the flair.
//
// Reporting the width measuring wrapped in makes placing repeat the same
// decisions. A title that fills its line already reports about that width, so
// every layout holding this node (large and compact posts, crossposts, the
// comments header) already takes it.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "ApolloCommon.h"
#import "ApolloPostTitleWidth.h"
#import "ApolloTextureDecls.h"

@interface ASDisplayNode (ApolloPostTitleWidth)
- (CGRect)bounds;
@end

static Ivar sTitleNodeIvar;

%group ApolloPostTitleWidthHooks
%hook _TtC6Apollo13PostTitleNode

// Runs on Texture's layout threads. %orig starts its height from this same
// titleNode.bounds (read at 100462924) and adds 3pt plus the pill's height for
// each new line, so what is left after subtracting it is only the new lines,
// even if the bounds are still the previous layout's.
- (CGSize)calculateSizeThatFits:(CGSize)constrainedSize {
    CGSize size = %orig;
    ASDisplayNode *titleNode = object_getIvar(self, sTitleNodeIvar);
    if (!titleNode) return size;
    size.width = ApolloPostTitleReportedWidth(size.width, size.height,
                                              CGRectGetHeight(titleNode.bounds), constrainedSize.width);
    return size;
}

%end
%end

%ctor {
    Class titleClass = objc_getClass("_TtC6Apollo13PostTitleNode");
    sTitleNodeIvar = titleClass ? class_getInstanceVariable(titleClass, "titleNode") : NULL;
    if (!sTitleNodeIvar) {
        ApolloLog(@"[PostTitleWidth] NOT installed: PostTitleNode layout not recognised (class=%d)", titleClass != Nil);
        return;
    }
    %init(ApolloPostTitleWidthHooks);
    ApolloLog(@"[PostTitleWidth] hook installed");
}
