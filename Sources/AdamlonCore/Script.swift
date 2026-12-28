import CNative
import Foundation

/// A passage that is ready to be spoken and followed: how it looks, how it sounds, and which letters make which sounds.
public struct Script: Equatable, Sendable {
    /// Something that is marked while it is heard: a syllable in Hebrew, a word in English. Places are in characters of
    /// `text`; a Hebrew letter and its points are one character.
    public struct Part: Equatable, Sendable {
        public let word: Range<Int>
        public let letters: Range<Int>
        let firstPhoneme: Int
    }

    public let text: String
    public let language: Language
    public let parts: [Part]
    let phonemes: String
}

/// Turns passages into scripts. Not thread safe.
final class ScriptWriter {
    private let hebrew: HebrewPhonemizer
    private let vowels: VowelWriter
    private let english: OpaquePointer

    init(models: URL, resources: URL, threads: Int) throws {
        hebrew = try HebrewPhonemizer(model: models.appendingPathComponent(ModelStore.File.hebrew.name), threads: threads)
        vowels = try VowelWriter(model: models.appendingPathComponent(ModelStore.File.vowels.name),
                                 vocabulary: resources.appendingPathComponent("nikud-tokenizer.json"), threads: threads)
        setenv("POLYG2P_EN_MODEL", "large", 1)   // the variant the voice was trained with
        guard let english = ktt_g2p_new(resources.appendingPathComponent("g2p").path)
        else { throw SpeechError("Could not load the English pronunciation rules") }
        self.english = english
    }

    /// The sounds of one word that is spoken, piece by piece.
    struct SpokenWord {
        let text: String
        /// `letter` counts the letters and digits of `text`. A word that is not split has one piece.
        var pieces: [(letter: Int, ipa: String)]
    }

    func script(_ passage: Passage) throws -> Script {
        guard passage.language == .hebrew else {
            let ipa = Phonemes.normalized(try englishPhonemes(passage.text), .english)
            let words = try englishWords(passage.text, ipa)
            return Script(text: passage.text, language: .english, parts: Self.parts(words, ipa, passage.text), phonemes: ipa)
        }

        let shown = SpokenText.plainHebrew(passage.text)
        var text = shown
        if let words = ktt_hebrew_words(shown) {
            text = String(cString: words)
            ktt_string_free(words)
        }
        let spans = SpokenText.spans(text).map { span in
            (text: span.language == .hebrew ? Self.spellNumbers(span.text) : span.text, language: span.language)
        }
        var letters = try vowels.letters(shown)
        let places = Alignment.places(of: spans.flatMap { Self.words($0.text) }, in: shown)

        var spoken: [SpokenWord] = [], sentence: [String] = []
        for (i, span) in spans.enumerated() {
            guard !Self.words(span.text).isEmpty else { sentence.append(span.text); continue }
            var part: String
            if span.language == .english {
                part = Phonemes.normalized(try englishPhonemes(span.text), .english, finalPeriod: false)
                spoken += try englishWords(span.text, part)
            } else {
                let (ipa, words) = try hebrewWords(span.text, places[spoken.count...], &letters)
                part = Phonemes.normalized(ipa, .hebrew, finalPeriod: false)
                spoken += words
            }
            // The phonemizer ends every text with a period. Inside a sentence there is none.
            if i < spans.count - 1, part.hasSuffix("."), !span.text.trimmingCharacters(in: .whitespaces).hasSuffix(".") {
                part.removeLast()
            }
            sentence.append(part)
        }
        let ipa = Phonemes.normalized(sentence.joined(separator: " "), .hebrew)
        return Script(text: VowelWriter.text(letters), language: .hebrew, parts: Self.parts(spoken, ipa, shown, places),
                      phonemes: ipa)
    }

    /// The words of a text that have a sound.
    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.contains(where: \.isSpoken) }
    }

    // MARK: Hebrew

    private func hebrewWords(_ text: String, _ places: ArraySlice<Alignment.Place>, _ letters: inout [VowelWriter.Letter])
        throws -> (ipa: String, words: [SpokenWord]) {
        let scores = try hebrew.scores(text)
        let scalars = scores.text
        let words = scalars.indices.split { scalars[$0].properties.isWhitespace }
            .map { $0.filter { Character(scalars[$0]).isSpoken } }.filter { !$0.isEmpty }
        var sounds = hebrew.sounds(scores)
        var limits: [Int: HebrewPhonemizer.Limit] = [:]
        for (word, place) in zip(words, places) {
            guard let there = place.letters, there.count == word.count else { continue }
            let pairs = zip(there, word).filter { scalars[$0.1].isHebrewLetter }.map { (shown: $0.0, spoken: $0.1) }
            limits.merge(Agreement.settle(pairs, &letters, sounds) { hebrew.loss(scores, at: $0, $1) }) { a, _ in a }
        }
        if !limits.isEmpty { sounds = hebrew.sounds(scores, limits: limits) }
        return (sounds.map(\.ipa).joined(), words.map { word in
            let whole = Array(word.first!...word.last!)
            let starts = Self.syllables(word.map { sounds[$0] }, word.map { scalars[$0] })
            return SpokenWord(text: String(String.UnicodeScalarView(whole.map { scalars[$0] })), pieces: starts.enumerated().map { k, from in
                let end = k + 1 < starts.count ? word[starts[k + 1].sound] : word.last! + 1
                return (from.letter, sounds[word[from.sound]..<end].map(\.ipa).joined())
            })
        })
    }

    /// Where the syllables of a word start. Letters without a vowel close the syllable before them; at the start of a
    /// word they open the first one. `sound` differs from `letter` where a letter is seen in one syllable and heard in
    /// the next: רוּחַ is "ru-aχ", with the "a" on the ו.
    static func syllables(_ sounds: [HebrewPhonemizer.Sound], _ letters: [Unicode.Scalar]) -> [(letter: Int, sound: Int)] {
        var out = [(letter: 0, sound: 0)], hadVowel = false
        for i in sounds.indices where !sounds[i].vowel.isEmpty && letters[i].isHebrewLetter {
            if hadVowel {
                let isSilentVav = letters[i] == "ו" && sounds[i].consonant.isEmpty && i + 1 < letters.count
                out.append((isSilentVav ? i + 1 : i, i))
            }
            hadVowel = true
        }
        return out
    }

    /// Numbers that the Hebrew text library left as digits.
    static func spellNumbers(_ text: String) -> String {
        let format = NumberFormatter()
        format.locale = Locale(identifier: "he")
        format.numberStyle = .spellOut
        var out = text
        while let digits = out.range(of: "[0-9]+", options: .regularExpression) {
            let words = Int(out[digits]).flatMap { format.string(from: NSNumber(value: $0)) } ?? ""
            out.replaceSubrange(digits, with: SpokenText.plainHebrew(words))
        }
        return out
    }

    // MARK: English

    private func englishPhonemes(_ text: String) throws -> String {
        guard let ipa = ktt_g2p_english(english, text) else { throw SpeechError("Could not read \"\(text)\"") }
        defer { ktt_string_free(ipa) }
        return String(cString: ipa)
    }

    /// Finds the sounds of each word in those of the whole text. A number may be several words of sound.
    private func englishWords(_ text: String, _ ipa: String) throws -> [SpokenWord] {
        let words = Self.words(text), sounds = Self.words(ipa)
        var counts = [Int](repeating: 1, count: words.count)
        if words.count != sounds.count { counts = try words.map { Self.words(try englishPhonemes($0)).count } }
        let total = counts.reduce(0, +)
        var at = 0
        return zip(words, counts).map { word, count in
            // When the words on their own give another number of sounds than together, spread what there is.
            let from = total == sounds.count ? at : at * sounds.count / max(total, 1)
            at += count
            let to = total == sounds.count ? at : at * sounds.count / max(total, 1)
            return SpokenWord(text: word, pieces: [(0, sounds[from..<max(from, to)].joined(separator: " "))])
        }
    }

    // MARK: Following

    /// Finds where the pieces of the words start in the sounds of the whole passage.
    static func parts(_ words: [SpokenWord], _ ipa: String, _ shown: String, _ places: [Alignment.Place]? = nil) -> [Script.Part] {
        let places = places ?? Alignment.places(of: words.map(\.text), in: shown)
        let scalars = Array(ipa.unicodeScalars)
        func isSound(_ s: Unicode.Scalar) -> Bool { s.properties.isAlphabetic }
        let all = scalars.indices.filter { isSound(scalars[$0]) }
        func length(_ s: String) -> Int {
            Phonemes.normalized(s, .hebrew, finalPeriod: false).unicodeScalars.filter(isSound).count
        }
        let lengths = words.map { $0.pieces.map { length($0.ipa) } }
        let total = lengths.joined().reduce(0, +)
        guard total > 0, !all.isEmpty else { return [] }
        var out: [Script.Part] = [], at = 0
        for ((word, sizes), place) in zip(zip(words, lengths), places) {
            for (k, piece) in word.pieces.enumerated() {
                // The two totals only differ when two sounds melted into one sign.
                let first = all[min(at * all.count / total, all.count - 1)]
                at += sizes[k]
                var letters = place.word
                if let there = place.letters, word.pieces.count > 1, piece.letter < there.count {
                    let next = k + 1 < word.pieces.count ? word.pieces[k + 1].letter : there.count
                    letters = there[piece.letter]..<(next < there.count ? there[next] : there.last! + 1)
                }
                out.append(Script.Part(word: place.word, letters: letters, firstPhoneme: first))
            }
        }
        return out
    }
}
