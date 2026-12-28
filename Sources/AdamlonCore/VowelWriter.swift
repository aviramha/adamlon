import Foundation

/// Chooses the vowel points (nikud) of Hebrew letters, with Dicta's DictaBERT-large-char-menaked.
final class VowelWriter {
    static let dagesh = "\u{05BC}", shva = "\u{05B0}", holam = "\u{05B9}", kubutz = "\u{05BB}", patah = "\u{05B7}"
    private static let vowelMarks = ["\u{05B0}", "\u{05B1}", "\u{05B2}", "\u{05B3}", "\u{05B4}", "\u{05B5}", "\u{05B6}",
                                     "\u{05B7}", "\u{05B8}", "\u{05B9}", "\u{05BA}", "\u{05BB}"]
    /// The classes of the network. The second is a letter that only lengthens a vowel, which gets no points.
    static let classes = ["", "", dagesh] + vowelMarks + vowelMarks.map { dagesh + $0 } + ["\u{05C7}", dagesh + "\u{05C7}"]

    /// What the network thinks of one character.
    struct Letter {
        let letter: Character
        fileprivate(set) var marks: [Float]   // log probability of each class
        fileprivate(set) var dots: [Float]    // of the dot of ש: right (sh), left (s)
        var chosen: Int
        var isSin: Bool
        var points: String { VowelWriter.classes[chosen] }
    }

    private let network: Network
    private let vocabulary: [String: Int64]

    init(model: URL, vocabulary: URL, threads: Int) throws {
        network = try Network(model, threads: threads)
        struct Tokenizer: Decodable {
            struct Model: Decodable { let vocab: [String: Int64] }
            let model: Model
        }
        self.vocabulary = try JSONDecoder().decode(Tokenizer.self, from: Data(contentsOf: vocabulary)).model.vocab
    }

    /// One result for each character of a text without points.
    func letters(_ text: String) throws -> [Letter] {
        let characters = Array(text)
        guard !characters.isEmpty, let start = vocabulary["[CLS]"], let end = vocabulary["[SEP]"],
              let unknown = vocabulary["[UNK]"] else { return [] }
        let ids = [start] + characters.map { vocabulary[$0.lowercased()] ?? unknown } + [end]
        let n = ids.count, count = Self.classes.count
        let result = try network.run([
            "input_ids": .ints(ids, [1, n]), "attention_mask": .ints([Int64](repeating: 1, count: n), [1, n]),
            "token_type_ids": .ints([Int64](repeating: 0, count: n), [1, n]),
        ], outputs: ["nikud_logits", "shin_logits"])
        guard result[0].values.count == n * count, result[1].values.count == n * 2
        else { throw SpeechError("The vowel model gave an unexpected result") }
        return characters.enumerated().map { i, c in
            let marks = Array(result[0].values[(i + 1) * count..<(i + 2) * count])
            let dots = Array(result[1].values[(i + 1) * 2..<(i + 2) * 2])
            return Letter(letter: c, marks: marks, dots: dots, chosen: marks.indices.max { marks[$0] < marks[$1] }!,
                          isSin: dots[1] > dots[0])
        }
    }

    /// The text with its points, as children's books print it.
    static func text(_ letters: [Letter]) -> String {
        var points = letters.map { l in l.letter.unicodeScalars.contains(where: \.isHebrewLetter) ? l.points : "" }
        for i in points.indices.dropLast() where letters[i + 1].letter == "ו" && points[i + 1].isEmpty {
            // The network may write the vowel on the letter before a silent ו. It is easier to read on the ו.
            for (mark, onVav) in [(holam, holam), (kubutz, dagesh)] where points[i].hasSuffix(mark) {
                points[i].removeLast(mark)
                points[i + 1] = onVav
            }
        }
        return zip(letters, points).map { l, p in
            // The short "o" kamatz looks the same in print, and not every font has it.
            String(l.letter) + (l.letter == "ש" ? (l.isSin ? "\u{05C2}" : "\u{05C1}") : "")
                + p.replacingOccurrences(of: "\u{05C7}", with: "\u{05B8}", options: .literal)
        }.joined()
    }
}

private extension String {
    /// Letters with points are one `Character`, so this works on scalars.
    mutating func removeLast(_ mark: String) {
        unicodeScalars.removeLast(mark.unicodeScalars.count)
    }
    func hasSuffix(_ mark: String) -> Bool { unicodeScalars.last == mark.unicodeScalars.last }
}

/// The points on the page and the voice come from two networks. Where they read a word in different ways ("sefer", a
/// book, or "sapar", a barber), the one that is less sure gives in, so that a child hears what is written.
enum Agreement {
    typealias Sound = HebrewPhonemizer.Sound
    typealias Limit = HebrewPhonemizer.Limit
    private static let hard: [Character: (hard: String, soft: String)] = ["ב": ("b", "v"), "כ": ("k", "χ"), "פ": ("p", "f")]
    private static let vowels: [Unicode.Scalar: String] = [
        "\u{05B7}": "a", "\u{05B8}": "a", "\u{05B2}": "a", "\u{05B6}": "e", "\u{05B5}": "e", "\u{05B1}": "e", "\u{05B4}": "i",
        "\u{05B9}": "o", "\u{05BA}": "o", "\u{05C7}": "o", "\u{05B3}": "o", "\u{05BB}": "u"]

    /// The sounds that points stand for. `first` is for the first letter of a word.
    static func limit(_ letter: Character, _ points: String, isSin: Bool, first: Bool) -> Limit {
        var sounds = Set(points.unicodeScalars.compactMap { vowels[$0] })
        if letter == "ו", points == VowelWriter.dagesh { sounds = ["u"] }
        if sounds.isEmpty { sounds = points.contains(scalar: VowelWriter.shva) ? ["", "e"] : [""] }
        if first, letter == "ה", sounds == ["e"] { sounds.insert("a") }   // הֶחָתוּל, which people say with "a"
        var consonants: Set<String>?
        if let pair = hard[letter] { consonants = [points.contains(scalar: VowelWriter.dagesh) ? pair.hard : pair.soft] }
        if letter == "ש" { consonants = [isSin ? "s" : "ʃ"] }
        return Limit(consonants: consonants, vowels: sounds)
    }

    static func allows(_ limit: Limit, _ sound: Sound) -> Bool {
        (limit.vowels?.contains(sound.vowel) ?? true) && (limit.consonants?.contains(sound.consonant) ?? true)
    }

    /// Changes the points of one word where that is the smaller change, or returns limits for the voice.
    /// - Parameters:
    ///   - word: for each letter, its place among `letters` and among `sounds`.
    ///   - voiceLoss: how much less likely the voice finds a limit, see `HebrewPhonemizer.loss`.
    static func settle(_ word: [(shown: Int, spoken: Int)], _ letters: inout [VowelWriter.Letter], _ sounds: [Sound],
                       voiceLoss: (Int, Limit) -> Float) -> [Int: Limit] {
        var limits: [Int: Limit] = [:], better: [Int: (chosen: Int, isSin: Bool)] = [:]
        var pointsLoss: Float = 0, soundLoss: Float = 0, differs = false
        for (k, at) in word.enumerated() {
            let l = letters[at.shown], sound = sounds[at.spoken]
            // Before a ו that stands for a vowel, and in it, the two write the same thing in different places.
            if l.letter == "ו", sound.consonant.isEmpty, k > 0 { continue }
            if k + 1 < word.count, letters[word[k + 1].shown].letter == "ו", sounds[word[k + 1].spoken].consonant.isEmpty,
               ["o", "u"].contains(sound.vowel) { continue }
            // "ru-aχ": the "a" under the last letter is heard before it.
            if k == word.count - 1, k > 0, "חעה".contains(l.letter), [VowelWriter.patah, ""].contains(l.points) { continue }
            let written = limit(l.letter, l.points, isSin: l.isSin, first: k == 0)
            limits[at.spoken] = written
            if allows(written, sound) { continue }
            differs = true
            soundLoss += voiceLoss(at.spoken, written)
            var best: (chosen: Int, isSin: Bool, score: Float)?
            for sin in l.letter == "ש" ? [false, true] : [false] {
                for c in l.marks.indices where allows(limit(l.letter, VowelWriter.classes[c], isSin: sin, first: k == 0), sound) {
                    let score = l.marks[c] + (l.letter == "ש" ? l.dots[sin ? 1 : 0] : 0)
                    if score > best?.score ?? -.infinity { best = (c, sin, score) }
                }
            }
            guard let best else { pointsLoss = .infinity; continue }
            better[at.shown] = (best.chosen, best.isSin)
            pointsLoss += l.marks[l.chosen] + (l.letter == "ש" ? l.dots.max()! : 0) - best.score
        }
        guard differs else { return [:] }
        if pointsLoss > soundLoss { return limits }
        for (i, new) in better { (letters[i].chosen, letters[i].isSin) = new }
        return [:]
    }
}

private extension String {
    func contains(scalar: String) -> Bool { unicodeScalars.contains(scalar.unicodeScalars.first!) }
}
