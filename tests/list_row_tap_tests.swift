import Foundation

// ListAdapter.objects around a row tap that shortens the list under itself: the
// tapped row has to stay readable while Apollo finishes the tap, and the real
// list has to come back afterwards (src/ApolloListRowTap.xm).

private var checks = 0
private var failures = 0

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !condition() {
        failures += 1
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
    }
}

// Comments compare by value in Apollo (Mantle's isEqual:), so the rows do here too.
private final class Comment: NSObject {
    let id: String
    init(_ id: String) { self.id = id }
    override var hash: Int { id.hashValue }
    override func isEqual(_ object: Any?) -> Bool { (object as? Comment)?.id == id }
}

private final class WeakComment {
    weak var value: Comment?
}

private func rows(_ count: Int) -> [AnyHashable] {
    (0..<count).map { AnyHashable(Comment("c\($0)")) }
}

private func token(_ objects: inout [AnyHashable], _ row: Int) -> AnyObject? {
    withUnsafePointer(to: &objects) { ApolloSwiftListAdapterModelIdentifier($0, 0, row) }
        .map { Unmanaged<AnyObject>.fromOpaque($0).takeRetainedValue() }
}

private func model(_ token: AnyObject) -> AnyObject? {
    ApolloSwiftListAdapterModelObject(Unmanaged.passUnretained(token).toOpaque())
        .map { Unmanaged<AnyObject>.fromOpaque($0).takeRetainedValue() }
}

private func models(_ objects: inout [AnyHashable]) -> [AnyObject]? {
    withUnsafePointer(to: &objects) { ApolloSwiftListAdapterCopyModels($0) }
        .map { Unmanaged<NSArray>.fromOpaque($0).takeRetainedValue() as [AnyObject] }
}

private func keepRow(_ objects: inout [AnyHashable], _ token: AnyObject, _ row: Int) -> AnyObject? {
    withUnsafeMutablePointer(to: &objects) {
        ApolloSwiftListAdapterKeepRow($0, Unmanaged.passUnretained(token).toOpaque(), row)
    }.map { Unmanaged<AnyObject>.fromOpaque($0).takeRetainedValue() }
}

private func restore(_ objects: inout [AnyHashable], _ padding: AnyObject) {
    withUnsafeMutablePointer(to: &objects) {
        ApolloSwiftListAdapterRestoreObjects($0, Unmanaged.passUnretained(padding).toOpaque())
    }
}

@main
private struct ListRowTapTests {
    static func main() {
        // The phone's crash: a tap near the bottom leaves far fewer rows than the tapped index.
        var objects = rows(18)
        let tapped = objects[17].base as AnyObject
        guard let row17 = token(&objects, 17) else {
            check(false, "a row in range has a token")
            exit(1)
        }
        check(model(row17) === tapped, "the token gives back the tapped model itself")
        check(token(&objects, 18) == nil, "one past the end has no token")

        let all = models(&objects)
        check(all?.count == 18, "every row's model is listed")
        check(zip(all ?? [], objects).allSatisfy { $0 === ($1.base as AnyObject) }, "in row order, as the same objects")

        let shorter = Array(rows(18).prefix(6))
        objects = shorter
        guard let padding = keepRow(&objects, row17, 17) else {
            check(false, "a row past the end gets padded")
            exit(1)
        }
        check(objects.count == 18, "padding ends exactly at the tapped row")
        check(objects[17].base as AnyObject === tapped, "the tapped row reads the tapped model")
        check(Array(objects.prefix(6)) == shorter, "the rows that are left are untouched")
        restore(&objects, padding)
        check(objects == shorter, "the real list is back after the tap")
        restore(&objects, padding)
        check(objects == shorter, "restoring twice changes nothing")

        // The first row past the end is the smallest case the trap catches.
        objects = Array(rows(18).prefix(17))
        if let one = keepRow(&objects, row17, 17) {
            check(objects.count == 18, "one missing row gets one entry")
            restore(&objects, one)
        } else {
            check(false, "a row right at the end gets padded")
        }
        check(objects.count == 17, "one missing row is taken out again")

        // An ordinary tap never touches the list.
        objects = rows(18)
        check(keepRow(&objects, row17, 17) == nil, "a row still in range is left alone")
        check(objects.count == 18, "an ordinary tap adds nothing")

        // An empty list, as when a filter hides everything.
        objects = []
        if let empty = keepRow(&objects, row17, 17) {
            check(objects.count == 18, "an empty list gets padded too")
            restore(&objects, empty)
        } else {
            check(false, "an empty list gets padded")
        }
        check(objects.isEmpty, "and is empty again afterwards")
        check(models(&objects)?.isEmpty == true, "an empty list lists no models")

        // Apollo put a newer list in before the tap ended: that one stays.
        objects = shorter
        if let stale = keepRow(&objects, row17, 17) {
            let newer = rows(9)
            objects = newer
            restore(&objects, stale)
            check(objects == newer, "a list Apollo has replaced since is not overwritten")
        } else {
            check(false, "the replaced-list case gets padded")
        }

        // Nothing is left holding the tapped comment once the tap is over.
        let released = WeakComment()
        autoreleasepool {
            var list: [AnyHashable] = [AnyHashable(Comment("gone"))]
            released.value = list[0].base as? Comment
            let gone = token(&list, 0)!
            list = []
            let held = keepRow(&list, gone, 0)!
            restore(&list, held)
        }
        check(released.value == nil, "the tapped comment is released after the tap")

        // Bad input from Objective-C is refused, not trapped on.
        check(ApolloSwiftListAdapterModelObject(nil) == nil, "no token, no model")
        check(ApolloSwiftListAdapterCopyModels(nil) == nil, "no storage, no models")
        check(model(NSObject()) == nil, "a foreign object is not a token")
        objects = shorter
        check(keepRow(&objects, NSObject(), 17) == nil, "a foreign token pads nothing")
        restore(&objects, NSObject())
        check(objects == shorter, "a foreign padding restores nothing")

        print("list_row_tap_tests: \(checks - failures)/\(checks) passed")
        exit(failures == 0 ? 0 : 1)
    }
}
