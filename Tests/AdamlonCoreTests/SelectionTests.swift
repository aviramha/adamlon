import AppKit
import XCTest
@testable import AdamlonCore

/// Boxes drawn like a small child draws them, on pages with known words.
final class SelectionTests: XCTestCase {
    private static let plain = ["דני הלך לגן עם אמא שלו", "בדרך הם ראו חתול קטן", "הארנב קפץ מעל הגדר", "וכולם צחקו ושמחו מאוד"]
    private static let pointed = ["דָּנִי הָלַךְ לַגַּן עִם אִמָּא", "בַּדֶּרֶךְ הֵם רָאוּ חָתוּל קָטָן", "הָאַרְנָב קָפַץ מֵעַל הַגָּדֵר", "וְכֻלָּם צָחֲקוּ וְשָׂמְחוּ מְאוֹד"]
    private static let english = ["Danny went to the garden", "On the way they saw a cat", "The rabbit jumped over it", "And everybody was happy"]

    func testPlainHebrew() { check(Self.plain, size: 26) }
    func testSmallHebrew() { check(Self.plain, size: 14) }
    func testLightOnDark() { check(Self.plain, size: 20, dark: true) }
    func testVowelPoints() { check(Self.pointed, size: 30, mayMiss: 5) }
    func testVowelPointsOnColors() { check(Self.pointed, size: 34, colors: true, mayMiss: 5) }
    func testEnglish() { check(Self.english, size: 22, rightToLeft: false) }

    func testSearchAreaIsLimited() {
        let screen = CGRect(x: 0, y: 0, width: 1500, height: 900)
        let box = CGRect(x: 500, y: 300, width: 300, height: 200)
        let area = Selection.searchArea(around: box, in: screen)
        XCTAssertLessThanOrEqual(area.width * area.height, 3 * box.width * box.height)
        XCTAssertTrue(area.contains(box))
        XCTAssertTrue(screen.contains(Selection.searchArea(around: CGRect(x: 0, y: 0, width: 900, height: 700), in: screen)))
    }

    private static let reader = Result { try TextReader(resources: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Vendor/resources")) }

    private func check(_ lines: [String], size: CGFloat, dark: Bool = false, colors: Bool = false,
                       rightToLeft: Bool = true, mayMiss: Int = 1) {
        let words = lines.map { $0.split(separator: " ").map(String.init) }
        let (image, places) = draw(words, size, dark, colors, rightToLeft)
        let line = places[1].reduce(places[1][0]) { $0.union($1) }
        let both = places[2].reduce(line) { $0.union($1) }
        let ends = [places[1][1], places[1][3]].sorted { $0.minX < $1.minX }
        let (from, to) = (ends[0].minX + 0.4 * ends[0].width, ends[1].maxX - 0.4 * ends[1].width)
        let wide = line.insetBy(dx: -6, dy: 0)
        let cases: [(String, CGRect, [String])] = [
            ("neat", line.insetBy(dx: -8, dy: -0.25 * size), words[1]),
            ("cuts words at both ends", CGRect(x: from, y: line.minY - 4, width: to - from, height: line.height + 8), Array(words[1][1...3])),
            ("cuts the top", CGRect(x: wide.minX, y: line.minY + 0.4 * line.height, width: wide.width, height: 0.6 * line.height + 6), words[1]),
            ("cuts the bottom", CGRect(x: wide.minX, y: line.minY - 6, width: wide.width, height: 0.6 * line.height + 6), words[1]),
            ("a bit of the next line", CGRect(x: wide.minX, y: line.minY - 6, width: wide.width, height: 1.6 * size + 4), words[1]),
            ("two lines cut all around", both.insetBy(dx: 12, dy: 0.15 * size), words[1] + words[2]),
        ]
        for (name, box, wanted) in cases {
            let text = read(box, of: image)
            XCTAssertEqual(bare(text), bare(wanted.joined(separator: " ")), "\(name), size \(size)")
        }
        // A box inside each word. Short words with vowel points are hard to read alone, so not all have to be right.
        var wrong: [String] = []
        for (word, place) in zip(words.joined(), places.joined()) {
            let text = read(place.insetBy(dx: 0.2 * place.width, dy: 0.15 * place.height), of: image)
            if bare(text) != bare(word) { wrong.append("\(bare(word)): \(text)") }
        }
        print("Size \(Int(size)): \(wrong.count) of \(words.joined().count) single words wrong", wrong)
        XCTAssertLessThanOrEqual(wrong.count, mayMiss, "\(wrong)")
    }

    /// Reads a box in points the way the app does.
    private func read(_ box: CGRect, of image: CGImage) -> String {
        let pixels = CGAffineTransform(scaleX: 2, y: 2)
        let area = Selection.searchArea(around: box, in: CGRect(x: 0, y: 0, width: 800, height: 400)).integral
        guard let reader = try? Self.reader.get(), let picture = image.cropping(to: area.applying(pixels)) else { return "?" }
        return reader.read(picture, box: box.offsetBy(dx: -area.minX, dy: -area.minY).applying(pixels).integral, scale: 2)
    }

    private func bare(_ text: String) -> String {
        SpokenText.plainHebrew(text).replacingOccurrences(of: "\n", with: " ")
    }

    /// Two pixels per point. The places are those of the letters without the space around them, from the top left.
    private func draw(_ lines: [[String]], _ size: CGFloat, _ dark: Bool, _ colors: Bool,
                      _ rightToLeft: Bool) -> (CGImage, [[CGRect]]) {
        let page = NSRect(x: 0, y: 0, width: 800, height: 400)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 800, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = page.size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        if colors {
            NSGradient(starting: .systemYellow, ending: .white)!.draw(in: page, angle: 60)
        } else {
            NSColor(white: dark ? 0.12 : 1, alpha: 1).setFill()
            page.fill()
        }
        let style: [NSAttributedString.Key: Any] = [.font: NSFont(name: "Arial Hebrew", size: size)!,
                                                    .foregroundColor: dark ? NSColor.white : .black]
        let space = (" " as NSString).size(withAttributes: style).width
        var places: [[CGRect]] = []
        for (i, line) in lines.enumerated() {
            var x: CGFloat = rightToLeft ? 700 : 100
            let top = 60 + CGFloat(i) * size * 1.6
            places.append(line.map { word in
                let full = (word as NSString).size(withAttributes: style)
                if rightToLeft { x -= full.width }
                (word as NSString).draw(at: NSPoint(x: x, y: page.height - top - full.height), withAttributes: style)
                defer { x += rightToLeft ? -space : full.width + space }
                return CGRect(x: x, y: top + 0.2 * full.height, width: full.width, height: 0.6 * full.height)
            })
        }
        return (rep.cgImage!, places)
    }
}
