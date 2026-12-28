import Foundation
import NaturalLanguage

public enum Language: String, Sendable {
    case hebrew = "he", english = "en"

    init(of text: some StringProtocol) {
        self = text.unicodeScalars.contains(where: \.isHebrewLetter) ? .hebrew : .english
    }
}

extension Unicode.Scalar {
    var isHebrewLetter: Bool { (0x05D0...0x05EA).contains(value) }
    var isVowelPoint: Bool { (0x05B0...0x05BC).contains(value) || value == 0x05C1 || value == 0x05C2 }
    var isDirectionMark: Bool {
        (0x200B...0x200F).contains(value) || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value)
    }
}

/// A stretch of text that is spoken in one go, about a sentence.
public struct Passage: Equatable, Sendable {
    public let text: String
    public let language: Language

    public init(text: String, language: Language) {
        (self.text, self.language) = (text, language)
    }
}

public enum SpokenText {
    /// Splits text into passages, short enough for the voice and long enough to sound natural.
    public static func passages(_ text: String) -> [Passage] {
        var out: [Passage] = []
        for paragraph in text.split(whereSeparator: \.isNewline) {
            let first = out.count   // sentences are only joined within a paragraph
            let tokenizer = NLTokenizer(unit: .sentence)
            let paragraph = String(paragraph)
            tokenizer.string = paragraph
            for range in tokenizer.tokens(for: paragraph.startIndex..<paragraph.endIndex) {
                for piece in cut(paragraph[range].trimmingCharacters(in: .whitespaces)) {
                    let language = Language(of: piece)
                    if out.count > first, let last = out.last, last.language == language,
                       last.text.count + piece.count < 70 {
                        out[out.count - 1] = Passage(text: last.text + " " + piece, language: language)
                    } else {
                        out.append(Passage(text: piece, language: language))
                    }
                }
            }
        }
        return out.filter { $0.text.contains { $0.isLetter || $0.isNumber } }
    }

    /// Cuts a long sentence after a comma, or else between words.
    static func cut(_ sentence: String) -> [String] {
        let limit = Language(of: sentence) == .hebrew ? 140 : 200   // Hebrew letters stand for more sounds
        var rest = Substring(sentence), out: [String] = []
        while rest.count > limit {
            let head = rest.prefix(limit), floor = head.index(head.startIndex, offsetBy: limit / 4)
            let at = head[floor...].lastIndex { ",;:–—".contains($0) }.map { head.index(after: $0) }
                ?? head[floor...].lastIndex(of: " ") ?? head.endIndex
            out.append(rest[..<at].trimmingCharacters(in: .whitespaces))
            rest = rest[at...]
        }
        out.append(rest.trimmingCharacters(in: .whitespaces))
        return out.filter { !$0.isEmpty }
    }

    /// Removes vowel points and invisible marks. The model reads plain letters.
    static func plainHebrew(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for c in text.decomposedStringWithCompatibilityMapping.unicodeScalars {
            switch c.value {
            case 0x05BE: out.append("-")                                        // the Hebrew hyphen
            case 0x0591...0x05C7, 0xFEFF: break
            case _ where c.isDirectionMark: break
            default: out.append(c)
            }
        }
        return String(out).precomposedStringWithCanonicalMapping
    }

    /// Splits Hebrew text around words in Latin letters, which go to the English phonemizer.
    static func spans(_ text: String) -> [(text: String, language: Language)] {
        let word = "\\d*[A-Za-zÀ-ɏ][A-Za-zÀ-ɏ\\d]*(?:['’.\\-][A-Za-zÀ-ɏ\\d]+)*"
        let latin = try! NSRegularExpression(pattern: "\(word)(?:\\s+(?:\(word)|\\d+(?:[.,]\\d+)*(?![A-Za-zÀ-ɏ\\d])))*")
        var out: [(String, Language)] = [], at = text.startIndex
        for match in latin.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let range = Range(match.range, in: text)!
            if at < range.lowerBound { out.append((String(text[at..<range.lowerBound]), .hebrew)) }
            out.append((String(text[range]), .english))
            at = range.upperBound
        }
        if at < text.endIndex { out.append((String(text[at...]), .hebrew)) }
        return out
    }
}

/// The spelling of phonemes that the voice was trained on. Follows `ipa_text.py` of BlueTTS (MIT).
enum Phonemes {
    private static let symbols: [(String, String)] = [
        ("“", "\""), ("”", "\""), ("‘", "'"), ("’", "'"), ("´", "'"), ("`", "'"), ("–", "-"), ("‑", "-"), ("—", "-"),
        ("_", " "), ("[", " "), ("]", " "), ("|", " "), ("^", " "), ("$", " "), ("…", "..."),
    ]
    private static let affricates = [("t͡s|ts(?=[^\\w]|$)", "ʦ"), ("t͡ʃ|tʃ", "ʧ"), ("d͡ʒ|dʒ", "ʤ"), ("d͡z|dz", "ʣ")]

    static func normalized(_ text: String, _ language: Language, finalPeriod: Bool = true) -> String {
        var t = text.decomposedStringWithCanonicalMapping
        func replace(_ pattern: String, _ with: String) {
            t = t.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        replace("[\\x{1F1E6}-\\x{1FAFF}\\x{2600}-\\x{27BF}©]", "")
        for (from, to) in symbols { t = t.replacingOccurrences(of: from, with: to, options: .literal) }
        replace(" +([,.!?;:'])", "$1")
        replace("\"{2,}", "\"")
        replace("'{2,}", "'")
        if language == .hebrew {
            t = t.replacingOccurrences(of: "r", with: "ʁ", options: .literal)
                .replacingOccurrences(of: "g", with: "ɡ", options: .literal)
        }
        for (pattern, ligature) in affricates { replace(pattern, ligature) }
        if language == .hebrew { t = t.replacingOccurrences(of: "ʦ", with: "ts", options: .literal) }
        replace("\\s+", " ")
        t = t.trimmingCharacters(in: .whitespaces)
        if finalPeriod, t.range(of: "[.!?;:,'\")}»›]$", options: .regularExpression) == nil { t += "." }
        return t
    }
}
