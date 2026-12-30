import CNative
import CoreGraphics
import Foundation
import Vision

/// Finds the text in a picture of the screen. Apple's reader is the better one but has no Hebrew, so Tesseract reads
/// everything first and Apple's reader replaces the lines without Hebrew. Not thread safe: use it from one queue.
public final class TextReader {
    struct Line {
        var text: String
        var confidence: Float
        var box: CGRect          // in pixels of the picture, from the top left
        var startsParagraph: Bool
        var line = CGRect.zero   // when this is a single word: how high its whole line is
    }

    private let tesseract, onlyHebrew: OpaquePointer

    public init(resources: URL) throws {
        let data = resources.appendingPathComponent("tessdata").path
        guard let both = kt_reader_open(data, "heb+eng"), let hebrew = kt_reader_open(data, "heb")
        else { throw SpeechError("Could not load the text reader") }
        (tesseract, onlyHebrew) = (both, hebrew)
    }

    deinit {
        kt_reader_close(tesseract)
        kt_reader_close(onlyHebrew)
    }

    /// The text in a box drawn by hand. Words that the box cuts are completed.
    /// - Parameter image: the box with `Selection.searchArea` around it.
    /// - Parameter box: in pixels of the picture, from the top left.
    public func read(_ image: CGImage, box: CGRect, scale: CGFloat) -> String {
        if !Selection.cutsSomething(box, in: image) {
            let text = image.cropping(to: box).map { read($0, scale: scale) } ?? ""
            if !text.isEmpty { return text }
        }
        let words = words(image, scale: scale)
        let text = Selection.repaired(image, box: box, words: words).map { read($0, scale: scale) } ?? ""
        // A short word alone is hard to read. Its line may have made it clear.
        let wanted = Selection.sort(words, for: box).wanted
        if !Self.isHebrew(text), !wanted.isEmpty, wanted.allSatisfy({ $0.confidence > 80 && Self.isHebrew($0.text) }) {
            return Self.join(wanted.map { Line(text: $0.text, confidence: $0.confidence, box: $0.box, startsParagraph: false) })
        }
        return text
    }

    /// The text of the picture, one line per paragraph. Empty when there is none.
    /// - Parameter scale: pixels per point of the screen it came from.
    public func read(_ image: CGImage, scale: CGFloat) -> String {
        let hebrew = hebrewLines(image, scale: scale).filter { $0.confidence > 30 }
        // Should Apple's reader fail, what Tesseract read is still good.
        guard let latin = try? latinLines(image) else { return Self.join(hebrew) }
        guard hebrew.contains(where: { Self.isHebrew($0.text) }) else { return Self.join(latin) }
        var lines: [Line] = []
        for line in hebrew {
            if Self.isHebrew(line.text) {
                lines.append(line)
            } else {
                // Only what Apple's reader also sees there: Tesseract makes up letters for pictures and icons.
                var match = latin.filter { $0.box.insetBy(dx: 0, dy: $0.box.height / 4).intersects(line.box) }
                if !match.isEmpty { match[0].startsParagraph = line.startsParagraph }
                lines += match.filter { new in !lines.contains { $0.box == new.box } }
            }
        }
        return Self.join(lines)
    }

    static func isHebrew(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
        let hebrew = letters.filter(\.isHebrewLetter).count
        return hebrew >= 2 && hebrew * 4 >= letters.count
    }

    static func join(_ lines: [Line]) -> String {
        var out = ""
        let widest = lines.map(\.box.width).max() ?? 0
        var previous: Line?
        for line in lines {
            let text = line.text.filter { !$0.unicodeScalars.contains(where: \.isDirectionMark) }.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
                .joined(separator: " ")
            if text.isEmpty { continue }
            defer { previous = line }
            // A full line without an end to its sentence goes on in the next one, whatever the reader made of it.
            let goesOn = previous.map {
                $0.box.width > 0.8 * widest && line.box.minY > $0.box.minY
                    && line.box.minY - $0.box.maxY < 0.8 * $0.box.height && !(out.last.map { ".!?:\"”".contains($0) } ?? false)
            } ?? false
            if out.isEmpty {
                out = text
            } else if line.startsParagraph && !goesOn {
                out += "\n" + text
            } else if out.hasSuffix("-"), text.first?.isLowercase == true {
                out = out.dropLast() + text   // a word broken over two lines
            } else {
                out += " " + text
            }
        }
        return out
    }

    // MARK: Tesseract

    /// Dark text on a white margin, in the size Tesseract likes.
    private struct Page {
        var pixels: [UInt8]
        let width, height, margin: Int
        let zoom: CGFloat

        func inPicture(_ box: CGRect) -> CGRect {
            CGRect(x: (box.minX - CGFloat(margin)) / zoom, y: (box.minY - CGFloat(margin)) / zoom,
                   width: box.width / zoom, height: box.height / zoom)
        }
    }

    private func page(_ image: CGImage, scale: CGFloat) -> Page {
        // Tesseract wants letters about 30 pixels high. Text on screen has about 10 points.
        let zoom = max(1, min(3 / scale, 8000 / CGFloat(max(image.width, image.height))))
        let margin = 20
        let width = Int(CGFloat(image.width) * zoom), height = Int(CGFloat(image.height) * zoom)
        let (w, h) = (width + 2 * margin, height + 2 * margin)
        var pixels = [UInt8](repeating: 255, count: w * h)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: margin, y: margin, width: width, height: height))
        }
        // Light text on a dark background: turn it around. The margin is already white.
        var inside = 0
        for y in margin..<(margin + height) { for x in margin..<(margin + width) { inside += Int(pixels[y * w + x]) } }
        if inside < 110 * width * height {
            for y in margin..<(margin + height) { for x in margin..<(margin + width) { pixels[y * w + x] = 255 - pixels[y * w + x] } }
        }
        return Page(pixels: pixels, width: w, height: h, margin: margin, zoom: zoom)
    }

    private func words(_ image: CGImage, scale: CGFloat) -> [Selection.Word] {
        var page = page(image, scale: scale)
        // Vowel points lead to wrong places for the words, so they always go first.
        VowelPoints.erase(from: &page.pixels, width: page.width, height: page.height)
        let found = tesseractLines(page.pixels, page.width, page.height, oneBlock: false, words: true)
        return found.filter { $0.confidence > 20 }.flatMap { word in
            let parts = Self.split(word.box, height: word.line.height, page.pixels, page.width)
            return parts.map {
                Selection.Word(box: page.inPicture($0), line: page.inPicture(word.line),
                               text: parts.count == 1 ? word.text : "", confidence: word.confidence)
            }
        }
    }

    /// Tesseract sometimes takes two words for one, or leaves out the last letter. Cuts a box at the wide gaps in its
    /// ink, and makes it longer where the ink goes on.
    private static func split(_ box: CGRect, height: CGFloat, _ pixels: [UInt8], _ width: Int) -> [CGRect] {
        let gap = max(3, Int(height * 0.3))
        var runs: [ClosedRange<Int>] = []
        func hasInk(_ x: Int) -> Bool {
            (Int(box.minY)..<Int(box.maxY)).contains { pixels[$0 * width + x] < 140 }
        }
        /// The last column with ink from here on, without a wide gap or going further than the height of the line.
        func end(from x: Int, step: Int) -> Int {
            var (last, next) = (x, x + step)
            while (0..<width).contains(next), abs(next - last) <= gap, abs(next - x) <= Int(height) {
                if hasInk(next) { last = next }
                next += step
            }
            return last
        }
        for x in end(from: Int(box.minX), step: -1)...end(from: Int(box.maxX) - 1, step: 1) {
            guard hasInk(x) else { continue }
            if let last = runs.last, x - last.upperBound <= gap { runs[runs.count - 1] = last.lowerBound...x } else { runs.append(x...x) }
        }
        return runs.map { CGRect(x: CGFloat($0.lowerBound), y: box.minY, width: CGFloat($0.count), height: box.height) }
    }

    private func hebrewLines(_ image: CGImage, scale: CGFloat) -> [Line] {
        let page = page(image, scale: scale)
        var pixels = page.pixels
        let (w, h) = (page.width, page.height)
        let lines = tesseractLines(pixels, w, h, oneBlock: false)
        var best = lines.contains { Self.isHebrew($0.text) } ? lines : tesseractLines(pixels, w, h, oneBlock: true)
        if best.contains(where: { $0.text.unicodeScalars.contains(where: \.isVowelPoint) }) {
            // Tesseract stumbles over vowel points, which the voice does not need. Read again without them.
            VowelPoints.erase(from: &pixels, width: w, height: h)
            var clean = tesseractLines(pixels, w, h, oneBlock: false, reader: onlyHebrew)
            if !clean.contains(where: { Self.isHebrew($0.text) }) {
                clean = tesseractLines(pixels, w, h, oneBlock: true, reader: onlyHebrew)
            }
            if clean.contains(where: { Self.isHebrew($0.text) }) { best = clean }
        }
        if !best.contains(where: { Self.isHebrew($0.text) }), !best.contains(where: { $0.confidence > 70 }) {
            // A short word with vowel points can look like bad English.
            VowelPoints.erase(from: &pixels, width: w, height: h)
            let clean = tesseractLines(pixels, w, h, oneBlock: true, reader: onlyHebrew)
            if clean.contains(where: { Self.isHebrew($0.text) && $0.confidence > 70 }) { best = clean }
        }
        return best.map { line in
            var line = line
            line.box = page.inPicture(line.box)
            return line
        }
    }

    private func tesseractLines(_ pixels: [UInt8], _ width: Int, _ height: Int, oneBlock: Bool, words: Bool = false,
                                reader: OpaquePointer? = nil) -> [Line] {
        var count: Int32 = 0
        guard let lines = kt_reader_lines(reader ?? tesseract, pixels, Int32(width), Int32(height), Int32(width), 220,
                                          oneBlock, words, &count)
        else { return [] }
        defer { kt_lines_free(lines, count) }
        return (0..<Int(count)).map { i in
            let line = lines[i]
            return Line(text: line.text.map { String(cString: $0) } ?? "", confidence: line.confidence,
                        box: CGRect(x: Int(line.x), y: Int(line.y), width: Int(line.width), height: Int(line.height)),
                        startsParagraph: line.startsParagraph,
                        line: CGRect(x: Int(line.x), y: Int(line.lineY), width: Int(line.width), height: Int(line.lineHeight)))
        }
    }

    // MARK: Vision

    private func latinLines(_ image: CGImage) throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let size = CGSize(width: image.width, height: image.height)
        var lines: [Line] = []
        for found in request.results ?? [] {
            guard let best = found.topCandidates(1).first else { continue }
            let b = found.boundingBox
            let box = CGRect(x: b.minX * size.width, y: (1 - b.maxY) * size.height,
                             width: b.width * size.width, height: b.height * size.height)
            // Vision has no paragraphs. A gap, or a jump to another column, starts one.
            let starts = lines.last.map { box.minY - $0.box.maxY > 0.8 * box.height || box.midY < $0.box.minY } ?? true
            // It sometimes takes a closing quote for a Vietnamese letter.
            let text = String(best.string.unicodeScalars.filter { !(0x1EA0...0x1EF9).contains($0.value) }.map(Character.init))
            lines.append(Line(text: text, confidence: best.confidence * 100, box: box, startsParagraph: starts))
        }
        return lines
    }
}
