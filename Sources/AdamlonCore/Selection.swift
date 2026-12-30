import CoreGraphics
import Foundation

/// Repairs a box that was not drawn exactly. Words that are mostly inside are completed, slivers of others removed.
public enum Selection {
    /// How far from the box words are looked for: three times its size, or a little more around a very small box.
    /// Any unit of about a point, any origin.
    public static func searchArea(around box: CGRect, in bounds: CGRect) -> CGRect {
        box.insetBy(dx: -min(max(box.width / 2, 40), 250), dy: -min(max(box.height / 4, 24), 80)).intersection(bounds)
    }

    struct Word {
        var box: CGRect
        var line: CGRect         // the whole line it stands in
        var text = ""
        var confidence: Float = 0
    }

    /// Whether something crosses the edge of the box, or the edge runs through a picture.
    static func cutsSomething(_ box: CGRect, in image: CGImage) -> Bool {
        let (w, h) = (image.width, image.height)
        guard let pixels = grey(image) else { return false }
        let left = max(0, Int(box.minX)), right = min(w, Int(box.maxX)) - 1
        let top = max(0, Int(box.minY)), bottom = min(h, Int(box.maxY)) - 1
        guard left < right, top < bottom else { return false }
        func varies(_ values: [UInt8]) -> Bool { Int(values.max()!) - Int(values.min()!) > 40 }
        return [top, bottom].contains { y in varies((left...right).map { pixels[y * w + $0] }) }
            || [left, right].contains { x in varies((top...bottom).map { pixels[$0 * w + x] }) }
    }

    /// Splits the words into those that belong to the box and those that only reach into it.
    static func sort(_ words: [Word], for box: CGRect) -> (wanted: [Word], others: [Word]) {
        func share(_ word: Word) -> CGFloat {
            let across = min(word.box.maxX, box.maxX) - max(word.box.minX, box.minX)
            let down = min(word.line.maxY, box.maxY) - max(word.line.minY, box.minY)
            guard across > 0, down > 0 else { return 0 }
            return min(across / max(word.box.width, 1), down / max(word.line.height, 1))
        }
        // When nothing is a third inside, the box was drawn on part of a big word. Then what is most inside counts.
        let least = min(1 / 3, (words.map(share).max() ?? 0) * 0.8)
        guard least > 0 else { return ([], words) }
        return (words.filter { share($0) >= least }, words.filter { share($0) < least })
    }

    /// The part of the picture to read. `image` is the search area, `box` the drawn box in its pixels.
    static func repaired(_ image: CGImage, box: CGRect, words: [Word]) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let (wanted, others) = sort(words, for: box)
        /// With room for vowel points and soft edges.
        func roomy(_ word: Word) -> CGRect {
            word.box.insetBy(dx: -0.1 * word.line.height, dy: -0.25 * word.line.height).intersection(bounds)
        }
        // The words tell where to read. Without any, the box does.
        let area = wanted.map(roomy).reduce(box) { $0.union($1) }.integral.intersection(bounds)
        guard !area.isEmpty, let pixels = grey(image), let color = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(area.width), height: Int(area.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: color, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        func inContext(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX - area.minX, y: area.maxY - r.maxY, width: r.width, height: r.height)
        }
        context.draw(image, in: inContext(bounds))
        for word in others where word.box.intersects(area) {
            let place = roomy(word).integral.intersection(bounds)
            // The most common grey around the word is its background. The color comes from a pixel that has it.
            var counts = [Int](repeating: 0, count: 256), example = [CGPoint](repeating: .zero, count: 256)
            for y in Int(place.minY)..<Int(place.maxY) {
                for x in Int(place.minX)..<Int(place.maxX) {
                    let grey = Int(pixels[y * image.width + x])
                    counts[grey] += 1
                    example[grey] = CGPoint(x: x, y: y)
                }
            }
            let pixel = example[counts.indices.max { counts[$0] < counts[$1] }!]
            guard let background = image.cropping(to: CGRect(origin: pixel, size: CGSize(width: 1, height: 1))) else { continue }
            context.draw(background, in: inContext(place))
        }
        // Lines stand close together, so painting may have touched a wanted word.
        for word in wanted {
            context.saveGState()
            context.clip(to: inContext(word.box.insetBy(dx: -2, dy: -2)))
            context.draw(image, in: inContext(bounds))
            context.restoreGState()
        }
        return context.makeImage()
    }

    /// Rows from the top.
    private static func grey(_ image: CGImage) -> [UInt8]? {
        let (w, h) = (image.width, image.height)
        var pixels = [UInt8](repeating: 255, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? pixels : nil
    }
}
