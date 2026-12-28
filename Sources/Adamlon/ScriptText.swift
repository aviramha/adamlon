import CoreText
import AdamlonCore
import SwiftUI

/// A sentence in large letters. The word being heard is marked, and in Hebrew the syllable in it more strongly.
///
/// Drawn with Core Text, because the backgrounds of SwiftUI's own text are off by some points where letters have vowel
/// points.
struct ScriptText: NSViewRepresentable {
    let script: Script
    let part: Int?

    func makeNSView(context: Context) -> ScriptTextView { ScriptTextView(script) }

    func updateNSView(_ view: ScriptTextView, context: Context) {
        if view.script != script { view.script = script }
        if view.part != part { view.part = part }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ScriptTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: nsView.height(for: width))
    }
}

final class ScriptTextView: NSView {
    var script: Script { didSet { prepare(); needsDisplay = true } }
    var part: Int? { didSet { needsDisplay = true } }

    private var text = NSAttributedString()
    private var offsets: [Int] = []   // where each character starts in UTF-16, and the end

    init(_ script: Script) {
        self.script = script
        super.init(frame: .zero)
        prepare()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Clicks are for the sentence as a whole, and for moving the window.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func prepare() {
        let style = NSMutableParagraphStyle()
        let rightToLeft = script.language == .hebrew
        style.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
        style.alignment = rightToLeft ? .right : .left
        style.lineSpacing = 8
        text = NSAttributedString(string: script.text, attributes: [
            .font: NSFont.systemFont(ofSize: 30, weight: .medium), .paragraphStyle: style,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
        offsets = script.text.reduce(into: [0]) { $0.append($0.last! + $1.utf16.count) }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(script.text)
    }

    func height(for width: CGFloat) -> CGFloat {
        let setter = CTFramesetterCreateWithAttributedString(text)
        let limit = CGSize(width: width, height: .greatestFiniteMagnitude)
        return ceil(CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, limit, nil).height) + 4
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(),
                                             CGPath(rect: bounds, transform: nil), nil)
        context.textMatrix = .identity
        var syllable: [CGRect] = []
        if let part, script.parts.indices.contains(part) {
            let now = script.parts[part]
            fill(boxes(now.word, frame), .systemOrange.withAlphaComponent(0.35), context)
            syllable = boxes(now.letters, frame)
            fill(syllable, .systemOrange, context)
        }
        context.setFillColor(NSColor.labelColor.cgColor)
        CTFrameDraw(frame, context)
        if !syllable.isEmpty {   // the same letters again, dark on the box
            context.clip(to: syllable)
            context.setFillColor(.black)
            CTFrameDraw(frame, context)
        }
    }

    private func fill(_ boxes: [CGRect], _ color: NSColor, _ context: CGContext) {
        context.setFillColor(color.cgColor)
        for box in boxes {
            context.addPath(CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil))
        }
        context.fillPath()
    }

    /// Boxes around the ink of some characters, one for each line they are on.
    private func boxes(_ characters: Range<Int>, _ frame: CTFrame) -> [CGRect] {
        guard characters.upperBound < offsets.count else { return [] }
        let wanted = offsets[characters.lowerBound]..<offsets[characters.upperBound]
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(), &origins)
        return zip(lines, origins).compactMap { line, origin in
            var ink = CGRect.null
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let count = CTRunGetGlyphCount(run)
                var places = [CFIndex](repeating: 0, count: count), glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count), shapes = [CGRect](repeating: .zero, count: count)
                CTRunGetStringIndices(run, CFRange(), &places)
                CTRunGetGlyphs(run, CFRange(), &glyphs)
                CTRunGetPositions(run, CFRange(), &positions)
                let attributes = CTRunGetAttributes(run) as NSDictionary
                CTFontGetBoundingRectsForGlyphs(attributes[kCTFontAttributeName] as! CTFont, .default, glyphs, &shapes, count)
                for i in 0..<count where wanted.contains(places[i]) && !shapes[i].isEmpty {
                    ink = ink.union(shapes[i].offsetBy(dx: positions[i].x, dy: 0))
                }
            }
            guard !ink.isNull else { return nil }
            // As high as the line, so that the boxes do not jump up and down.
            return CGRect(x: origin.x + ink.minX - 1.5, y: origin.y - 12, width: ink.width + 3, height: 42)
        }
    }
}
