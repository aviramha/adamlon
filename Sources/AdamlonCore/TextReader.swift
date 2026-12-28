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

    private func hebrewLines(_ image: CGImage, scale: CGFloat) -> [Line] {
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
        let lines = tesseractLines(pixels, w, h, oneBlock: false)
        var best = lines.contains { Self.isHebrew($0.text) } ? lines : tesseractLines(pixels, w, h, oneBlock: true)
        if best.contains(where: { $0.text.unicodeScalars.contains(where: \.isVowelPoint) }) {
            // Tesseract stumbles over vowel points, which the voice does not need. Read again without them.
            VowelPoints.erase(from: &pixels, width: w, height: h)
            let clean = tesseractLines(pixels, w, h, oneBlock: false, reader: onlyHebrew)
            if clean.contains(where: { Self.isHebrew($0.text) }) { best = clean }
        }
        return best.map { line in
            var line = line
            line.box = CGRect(x: (line.box.minX - CGFloat(margin)) / zoom, y: (line.box.minY - CGFloat(margin)) / zoom,
                              width: line.box.width / zoom, height: line.box.height / zoom)
            return line
        }
    }

    private func tesseractLines(_ pixels: [UInt8], _ width: Int, _ height: Int, oneBlock: Bool,
                                reader: OpaquePointer? = nil) -> [Line] {
        var count: Int32 = 0
        guard let lines = kt_reader_lines(reader ?? tesseract, pixels, Int32(width), Int32(height), Int32(width), 220,
                                          oneBlock, &count)
        else { return [] }
        defer { kt_lines_free(lines, count) }
        return (0..<Int(count)).map { i in
            let line = lines[i]
            return Line(text: line.text.map { String(cString: $0) } ?? "", confidence: line.confidence,
                        box: CGRect(x: Int(line.x), y: Int(line.y), width: Int(line.width), height: Int(line.height)),
                        startsParagraph: line.startsParagraph)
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
