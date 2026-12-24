// Runs ApolloMarkTappedPostRead, cut out of ApolloShareLinks.xm by the script,
// against stand-ins for Apollo's nodes and for the taker that marks posts read.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "ApolloSwiftRuntime.h"

// Swift's loader for a weak reference, looked up by name; ObjC's weak slots here.
__attribute__((visibility("default"))) void *swift_unknownObjectWeakLoadStrong(void *slot) {
    return (__bridge_retained void *)objc_loadWeak((id __autoreleasing *)slot);
}

#import "post_tap_read_under_test.h"

static NSMutableArray *sMarked;

#define TAKER(name) \
    @interface name : NSObject @end \
    @implementation name \
    - (void)contextMenuInteraction:(id)a willDisplayMenuForConfiguration:(id)b animator:(id)c { [sMarked addObject:self]; } \
    @end
#define NODE(name) \
    @interface name : NSObject { @public __weak id actionDelegate; } @end \
    @implementation name @end

TAKER(_TtC6Apollo19PostCellActionTaker)
TAKER(_TtC6Apollo31CommentsHeaderSectionController)
NODE(_TtC6Apollo13RichMediaNode)
NODE(_TtC6Apollo19CompactPostCellNode)
NODE(_TtC6Apollo12MarkdownNode)

static int sFailures;
static void check(NSString *name, id node, id delegate, BOOL marks) {
    if (node) object_setIvarWithStrongDefault(node, class_getInstanceVariable([node class], "actionDelegate"), delegate);
    sMarked = [NSMutableArray new];
    ApolloMarkTappedPostRead(node);
    BOOL ok = marks ? sMarked.count == 1 && sMarked[0] == delegate : sMarked.count == 0;
    printf("%s: %s\n", ok ? "ok" : "FAIL", name.UTF8String);
    if (!ok) sFailures++;
}

int main(void) {
    @autoreleasepool {
        id taker = [_TtC6Apollo19PostCellActionTaker new];
        id header = [_TtC6Apollo31CommentsHeaderSectionController new];
        check(@"a large card marks its post", [_TtC6Apollo13RichMediaNode new], taker, YES);
        check(@"a compact row marks its post", [_TtC6Apollo19CompactPostCellNode new], taker, YES);
        check(@"the post at the top of its comments is left alone", [_TtC6Apollo13RichMediaNode new], header, NO);
        check(@"a link in a comment is left alone", [_TtC6Apollo12MarkdownNode new], taker, NO);
        check(@"a card whose list is gone is left alone", [_TtC6Apollo13RichMediaNode new], nil, NO);
        check(@"no node", nil, nil, NO);
    }
    return sFailures ? 1 : 0;
}
