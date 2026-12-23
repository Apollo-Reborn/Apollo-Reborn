import ImageIO
import UIKit

/// The faces of the open tabs side by side in one picture, small enough for a
/// Live Activity (ApolloFloatingTabsActivity.swift). In a file of its own so
/// tests/run_floating_tabs_face_strip_tests.sh can run it on a Mac.
enum FloatingTabsFaceStrip {
    static let sides = [96, 72, 60, 48, 40, 32]
    static let qualities = [0.6, 0.3, 0.15]

    /// The sharpest strip `accept` takes: the largest side that fits at all, then
    /// the best quality it fits at. Eight tabs get about 48 pixels each, one or two
    /// all there is. This runs as the app leaves the screen, on the main thread, so
    /// it halves its way to the side instead of encoding every size on the way down.
    static func sharpest(of faces: [UIImage], accept: (Data) -> Bool) -> Data? {
        let poorest = qualities.count - 1
        var low = 0, high = sides.count // the answer's index; sides.count = nothing fits
        var best: Data?
        while low < high {
            let middle = (low + high) / 2
            if let data = strip(of: faces, side: sides[middle], quality: qualities[poorest]), accept(data) {
                best = data
                high = middle
            } else {
                low = middle + 1
            }
        }
        guard low < sides.count else { return nil }
        for quality in qualities.dropLast() {
            if let data = strip(of: faces, side: sides[low], quality: quality), accept(data) { return data }
        }
        return best
    }

    /// The faces as a few raw pixels each: equal when the strips would be.
    static func fingerprint(of faces: [UIImage]) -> Data {
        guard let pixels = draw(faces, side: 16)?.dataProvider?.data else { return Data() }
        return pixels as Data
    }

    /// HEIC: at these sizes a JPEG twice as big looks worse.
    static func strip(of faces: [UIImage], side: Int, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let image = draw(faces, side: side),
              let destination = CGImageDestinationCreateWithData(data, "public.heic" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func draw(_ faces: [UIImage], side: Int) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let edge = CGFloat(side)
        let size = CGSize(width: edge * CGFloat(faces.count), height: edge)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for (index, face) in faces.enumerated() {
                face.draw(in: CGRect(x: edge * CGFloat(index), y: 0, width: edge, height: edge))
            }
        }.cgImage
    }
}
