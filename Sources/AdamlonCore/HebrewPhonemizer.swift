import Foundation

/// Hebrew without vowel points to IPA with stress, using the KolAI-Nikud network.
///
/// The network scores a consonant, a vowel and stress for every letter. The decoding picks the best combination for
/// each letter, with one stress per word. It follows `renikud_onnx.py` of the model (Apache-2.0).
final class HebrewPhonemizer {
    private static let alef: UInt32 = 0x05D0, taf: UInt32 = 0x05EA
    private static let maxLetters = 2000   // the network reads 2,048 positions
    private static let none = "∅"

    private let network: Network
    private let vocabulary: [Unicode.Scalar: Int64]
    private let unknown: Int64, start: Int64, end: Int64
    private let consonants: [String], vowels: [String]
    private let allowed: [Unicode.Scalar: Set<Int>]
    private let geresh: [Unicode.Scalar: String]
    private let vowelByConsonant, stressByConsonant, stressByVowel: [[Float]]
    private let softConditions: Bool

    init(model: URL, threads: Int) throws {
        let network = try Network(model, threads: threads)
        self.network = network
        func json<T: Decodable>(_ key: String, _ type: T.Type) throws -> T {
            guard let text = network.metadata(key) else { throw SpeechError("The Hebrew model has no \(key)") }
            return try JSONDecoder().decode(type, from: Data(text.utf8))
        }
        func names(_ key: String) throws -> [String] {
            let map = try json(key, [String: String].self)
            return (0..<map.count).map { map[String($0)].flatMap { $0 == Self.none ? nil : $0 } ?? "" }
        }
        func byLetter<V>(_ map: [String: V]) -> [Unicode.Scalar: V] {
            Dictionary(map.compactMap { k, v in k.unicodeScalars.count == 1 ? (k.unicodeScalars.first!, v) : nil },
                       uniquingKeysWith: { a, _ in a })
        }
        let words = try json("vocab", [String: Int64].self)
        vocabulary = byLetter(words)
        unknown = words["[UNK]"] ?? 0
        guard let start = network.metadata("cls_token_id").flatMap(Int64.init),
              let end = network.metadata("sep_token_id").flatMap(Int64.init)
        else { throw SpeechError("The Hebrew model has no start or end token") }
        (self.start, self.end) = (start, end)
        consonants = try names("consonant_vocab")
        vowels = try names("vowel_vocab")
        allowed = byLetter(try json("letter_consonant_constraints", [String: [Int]].self)).mapValues(Set.init)
        geresh = byLetter((try? json("geresh_map", [String: String].self)) ?? [:])
        vowelByConsonant = try json("vowel_cond_consonant", [[Float]].self)
        stressByConsonant = try json("stress_cond_consonant", [[Float]].self)
        stressByVowel = try json("stress_cond_vowel", [[Float]].self)
        softConditions = (network.metadata("cascade_cond") ?? "softmax") == "softmax"
    }

    /// The sounds of one letter. Both are empty for a silent letter; other characters stand for themselves.
    struct Sound: Equatable {
        var consonant = "", vowel = "", isStressed = false, vowelComesFirst = false
        var ipa: String {
            let vowel = (isStressed && !vowel.isEmpty ? "ˈ" : "") + vowel
            return vowelComesFirst ? vowel + consonant : consonant + vowel
        }
    }

    /// What the network thinks of a text. It can be read more than once, with different limits.
    struct Scores {
        let text: [Unicode.Scalar]
        fileprivate var consonants: [[Float]] = [], vowels: [[Float]] = [], stress: [[Float]] = []
    }

    /// Which sounds a letter may get.
    struct Limit { let consonants, vowels: Set<String>? }

    func scores(_ text: String) throws -> Scores {
        let scalars = Array(text
            .replacingOccurrences(of: "[׳'`´’‘]", with: "'", options: .regularExpression)
            .replacingOccurrences(of: "[״\"“”]", with: "\"", options: .regularExpression).unicodeScalars)
        var out = Scores(text: scalars), at = 0
        while at < scalars.count {
            var cut = min(scalars.count, at + Self.maxLetters)
            if cut < scalars.count, let space = scalars[at..<cut].lastIndex(of: " "), space > at { cut = space }
            try run(Array(scalars[at..<cut]), into: &out)
            at = cut
        }
        return out
    }

    private static func isHebrew(_ c: Unicode.Scalar) -> Bool { (alef...taf).contains(c.value) }

    private func run(_ text: [Unicode.Scalar], into out: inout Scores) throws {
        let ids = [start] + text.map { vocabulary[$0] ?? unknown } + [end]
        let n = ids.count
        let result = try network.run([
            "input_ids": .ints(ids, [1, n]), "attention_mask": .ints([Int64](repeating: 1, count: n), [1, n]),
            "speaker": .ints([0], [1]), "target_speaker": .ints([0], [1]),
        ], outputs: ["consonant_logits", "vowel_logits", "stress_logits"])
        let (nc, nv) = (consonants.count, vowels.count)
        guard result[0].values.count == n * nc, result[1].values.count == n * nv, result[2].values.count == n * 2
        else { throw SpeechError("The Hebrew model gave an unexpected result") }
        for t in 1..<(n - 1) {   // without the start and end tokens
            out.consonants.append(Array(result[0].values[t * nc..<(t + 1) * nc]))
            out.vowels.append(Array(result[1].values[t * nv..<(t + 1) * nv]))
            out.stress.append(Array(result[2].values[t * 2..<(t + 1) * 2]))
        }
    }

    /// How much less likely the letter is under a limit than at its best. 0 when the limit changes nothing.
    func loss(_ scores: Scores, at i: Int, _ limit: Limit) -> Float {
        func loss(_ logits: [Float], _ names: [String], _ wanted: Set<String>?, _ legal: Set<Int>?) -> Float {
            guard let wanted else { return 0 }
            let all = logits.indices.filter { legal?.contains($0) ?? true }
            let best = all.map { logits[$0] }.max() ?? 0
            return best - (all.filter { wanted.contains(names[$0]) }.map { logits[$0] }.max() ?? best - 1000)
        }
        return loss(scores.vowels[i], vowels, limit.vowels, nil)
            + loss(scores.consonants[i], consonants, limit.consonants, allowed[scores.text[i]])
    }

    /// One sound for each scalar of the text.
    func sounds(_ scores: Scores, limits: [Int: Limit] = [:]) -> [Sound] {
        let text = scores.text, (nc, nv) = (consonants.count, vowels.count)
        struct Reading { var consonant = 0, vowel = 0, score = -Float.infinity }
        var plain = [Reading](repeating: Reading(), count: text.count)
        var stressed = plain
        for i in text.indices where Self.isHebrew(text[i]) {
            let (c, v, s) = (scores.consonants[i], scores.vowels[i], scores.stress[i])
            // The scores of vowels and stress already include what the network guessed before them. Take that out, so
            // that each combination can be scored on its own.
            let guessC = conditions(c), guessV = conditions(v)
            let baseV = (0..<nv).map { k in v[k] - (0..<nc).reduce(Float(0)) { $0 + guessC[$1] * vowelByConsonant[$1][k] } }
            let baseS = (0..<2).map { k in
                s[k] - (0..<nc).reduce(Float(0)) { $0 + guessC[$1] * stressByConsonant[$1][k] }
                    - (0..<nv).reduce(Float(0)) { $0 + guessV[$1] * stressByVowel[$1][k] }
            }
            let logC = Self.logSoftmax(c)
            let legal = allowed[text[i]], limit = limits[i]
            for ci in 0..<nc where legal?.contains(ci) ?? false && limit?.consonants?.contains(consonants[ci]) ?? true {
                let logV = Self.logSoftmax((0..<nv).map { baseV[$0] + vowelByConsonant[ci][$0] })
                for vi in 0..<nv where limit?.vowels?.contains(vowels[vi]) ?? true {
                    let logS = Self.logSoftmax((0..<2).map { baseS[$0] + stressByConsonant[ci][$0] + stressByVowel[vi][$0] })
                    let score = logC[ci] + logV[vi]
                    if score + logS[0] > plain[i].score { plain[i] = Reading(consonant: ci, vowel: vi, score: score + logS[0]) }
                    // Vowel 0 is "no vowel", which cannot carry the stress.
                    if vi > 0, score + logS[1] > stressed[i].score {
                        stressed[i] = Reading(consonant: ci, vowel: vi, score: score + logS[1])
                    }
                }
            }
        }

        var stresses = Set<Int>()
        for word in text.indices.split(whereSeparator: { text[$0].properties.isWhitespace }) {
            let letters = word.filter { stressed[$0].score > -.infinity }
            if let best = letters.max(by: { stressed[$0].score - plain[$0].score < stressed[$1].score - plain[$1].score }) {
                stresses.insert(best)
            }
        }

        return text.indices.map { i in
            let letter = text[i]
            guard Self.isHebrew(letter) else {
                return Sound(consonant: letter == "'" || letter == "\"" ? "" : String(letter))
            }
            let reading = stresses.contains(i) ? stressed[i] : plain[i]
            var sound = Sound(consonant: consonants[reading.consonant], vowel: vowels[reading.vowel],
                              isStressed: stresses.contains(i))
            if let special = geresh[letter], i + 1 < text.count, text[i + 1] == "'" { sound.consonant = special }
            if letter == "ח", sound.vowel == "a", i + 1 == text.count || !text[i + 1].properties.isAlphabetic {
                (sound.consonant, sound.vowelComesFirst) = ("χ", true)   // as in "ru-aχ"
            }
            return sound
        }
    }

    private func conditions(_ logits: [Float]) -> [Float] {
        if softConditions { return Self.logSoftmax(logits).map(exp) }
        let best = logits.indices.max { logits[$0] < logits[$1] }
        return logits.indices.map { $0 == best ? 1 : 0 }
    }

    private static func logSoftmax(_ x: [Float]) -> [Float] {
        let top = x.max() ?? 0
        let total = log(x.reduce(Float(0)) { $0 + exp($1 - top) })
        return x.map { $0 - top - total }
    }
}
