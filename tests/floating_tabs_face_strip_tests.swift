// Host test for the picture of tab faces in the Floating Tabs Live Activity:
// it has to fit, be the sharpest that does, and not be found by encoding every
// size. Run: tests/run_floating_tabs_face_strip_tests.sh
import UIKit

@main
struct FloatingTabsFaceStripTests {
    static var failures = 0

    static func check(_ pass: Bool, _ what: String) {
        if !pass { failures += 1 }
        print("\(pass ? "PASS" : "FAIL")  \(what)")
    }

    /// A photo-like face (many small coloured blocks) or a plain letter-tile one.
    static func face(seed: UInt32, busy: Bool) -> UIImage {
        var state = seed &* 2_654_435_761 | 1
        func next() -> CGFloat {
            state ^= state << 13; state ^= state >> 17; state ^= state << 5
            return CGFloat(state % 1000) / 1000
        }
        return UIGraphicsImageRenderer(size: CGSize(width: 180, height: 180)).image { context in
            UIColor(red: next(), green: next(), blue: next(), alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 180, height: 180))
            guard busy else { return }
            for x in 0..<30 {
                for y in 0..<30 {
                    UIColor(red: next(), green: next(), blue: next(), alpha: 1).setFill()
                    context.fill(CGRect(x: x * 6, y: y * 6, width: 6, height: 6))
                }
            }
        }
    }

    /// What encoding every size from the top down would settle on.
    static func exhaustive(_ faces: [UIImage], limit: Int) -> Data? {
        for side in FloatingTabsFaceStrip.sides {
            for quality in FloatingTabsFaceStrip.qualities {
                if let data = FloatingTabsFaceStrip.strip(of: faces, side: side, quality: quality), data.count <= limit { return data }
            }
        }
        return nil
    }

    static func main() {
        for (count, busy, limit) in [(1, false, 2600), (1, true, 2600), (3, true, 2400), (8, false, 2000), (8, true, 2000)] {
            let faces = (0..<count).map { face(seed: UInt32($0 + 7), busy: busy) }
            var encodes = 0
            let strip = FloatingTabsFaceStrip.sharpest(of: faces) { encodes += 1; return $0.count <= limit }
            let name = "\(count) \(busy ? "busy" : "plain") face(s) in \(limit) bytes"
            let wanted = exhaustive(faces, limit: limit)
            check(strip?.count ?? 0 <= limit, "\(name): fits (\(strip?.count ?? 0))")
            check(strip?.count == wanted?.count, "\(name): the sharpest that fits (\(wanted?.count ?? 0))")
            check(encodes <= 5, "\(name): \(encodes) encodes")
        }
        let busy = (0..<8).map { face(seed: UInt32($0 + 7), busy: true) }
        check(FloatingTabsFaceStrip.sharpest(of: busy) { _ in false } == nil, "nothing fits: no picture")

        // Letter faces are drawn anew each time: same look, same fingerprint.
        let one = FloatingTabsFaceStrip.fingerprint(of: [face(seed: 1, busy: false), face(seed: 2, busy: true)])
        let again = FloatingTabsFaceStrip.fingerprint(of: [face(seed: 1, busy: false), face(seed: 2, busy: true)])
        let other = FloatingTabsFaceStrip.fingerprint(of: [face(seed: 1, busy: false), face(seed: 3, busy: true)])
        let swapped = FloatingTabsFaceStrip.fingerprint(of: [face(seed: 2, busy: true), face(seed: 1, busy: false)])
        check(!one.isEmpty && one == again, "the same faces drawn again count as unchanged")
        check(one != other && one != swapped, "another face, or another order, counts as changed")

        print(failures == 0 ? "all passed" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
