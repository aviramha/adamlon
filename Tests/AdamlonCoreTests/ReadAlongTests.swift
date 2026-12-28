import XCTest
@testable import AdamlonCore

final class ReadAlongTests: XCTestCase {
    typealias Sound = HebrewPhonemizer.Sound

    func testWordsKeepTheirLetters() {
        let places = Alignment.places(of: ["שלום", "ילדים"], in: "שלום, ילדים!")
        XCTAssertEqual(places, [.init(word: 0..<5, letters: [0, 1, 2, 3]), .init(word: 6..<12, letters: [6, 7, 8, 9, 10])])
    }

    func testNumbersPointAtTheirDigits() {
        let places = Alignment.places(of: ["יש", "שלושים", "וחמש", "חתולים"], in: "יש 35 חתולים")
        XCTAssertEqual(places.map(\.word), [0..<2, 3..<5, 3..<5, 6..<12])
        XCTAssertEqual(places.map { $0.letters == nil }, [false, true, true, false])
    }

    func testWordsSplitDifferently() {
        let places = Alignment.places(of: ["בית", "ספר", "טוב"], in: "בית-ספר טוב")
        XCTAssertEqual(places.map(\.letters), [[0, 1, 2], [4, 5, 6], [8, 9, 10]])
        XCTAssertEqual(places.map(\.word), [0..<7, 0..<7, 8..<11])
    }

    func testMoreShownThanSpokenAndNothingShown() {
        XCTAssertEqual(Alignment.places(of: ["א"], in: "א ב ג").map(\.word), [0..<1])
        XCTAssertEqual(Alignment.places(of: ["א", "ב"], in: "א").map(\.word), [0..<1, 0..<1])
        XCTAssertEqual(Alignment.places(of: ["א"], in: "!").map(\.word), [0..<1])
        XCTAssertEqual(Alignment.places(of: [], in: "א"), [])
    }

    func testSyllables() {
        func split(_ word: String, _ sounds: [(String, String)]) -> [Int] {
            ScriptWriter.syllables(sounds.map { Sound(consonant: $0.0, vowel: $0.1) }, Array(word.unicodeScalars)).map(\.letter)
        }
        XCTAssertEqual(split("ילדים", [("j", "e"), ("l", "a"), ("d", "i"), ("", ""), ("m", "")]), [0, 1, 2])
        XCTAssertEqual(split("תשובה", [("t", ""), ("ʃ", "u"), ("", ""), ("v", "a"), ("", "")]), [0, 3])
        XCTAssertEqual(split("לקרוא", [("l", "i"), ("k", ""), ("ʁ", "o"), ("", ""), ("", "")]), [0, 2])
        XCTAssertEqual(split("רוח", [("ʁ", "u"), ("", "a"), ("χ", "")]), [0, 2])
        XCTAssertEqual(split("ץ", [("ts", "")]), [0])
    }

    func testPathOnlyMovesForward() {
        // Frame 2 looks back at the first token by mistake.
        let looks: [Float] = [0.9, 0.05, 0.05, 0.1, 0.8, 0.1, 0.5, 0.45, 0.05, 0, 0.1, 0.9]
        XCTAssertEqual(Alignment.path(looks, frames: 4, tokens: 3), [0, 1, 1, 2])
        XCTAssertEqual(Alignment.path([], frames: 0, tokens: 3), [])
        XCTAssertEqual(Alignment.path([1], frames: 1, tokens: 1), [0])
    }

    func testPointsAndSounds() {
        func limit(_ letter: Character, _ points: String, sin: Bool = false, first: Bool = false) -> HebrewPhonemizer.Limit {
            Agreement.limit(letter, points, isSin: sin, first: first)
        }
        let dagesh = VowelWriter.dagesh
        XCTAssertTrue(Agreement.allows(limit("פ", dagesh + "\u{05B7}"), Sound(consonant: "p", vowel: "a")))
        XCTAssertFalse(Agreement.allows(limit("פ", "\u{05B6}"), Sound(consonant: "p", vowel: "a")))
        XCTAssertFalse(Agreement.allows(limit("פ", "\u{05B6}"), Sound(consonant: "p", vowel: "e")))
        XCTAssertTrue(Agreement.allows(limit("ל", VowelWriter.shva), Sound(consonant: "l", vowel: "e")))
        XCTAssertTrue(Agreement.allows(limit("ש", "\u{05B8}", sin: true), Sound(consonant: "s", vowel: "a")))
        XCTAssertTrue(Agreement.allows(limit("ה", "\u{05B6}", first: true), Sound(consonant: "h", vowel: "a")))
        XCTAssertEqual(VowelWriter.classes.count, 29)
    }

    /// With the real networks, where they are downloaded.
    func testReadingAndPointsAgree() throws {
        let store = ModelStore()
        try XCTSkipUnless(store.isComplete, "The models are not downloaded")
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Vendor/resources")
        let writer = try ScriptWriter(models: store.folder, resources: resources, threads: 4)
        func script(_ text: String) throws -> Script { try writer.script(Passage(text: text, language: .hebrew)) }
        XCTAssertEqual(try script("שלום ילדים.").text, "שָׁלוֹם יְלָדִים.")
        XCTAssertTrue(try script("הספר גזר לי את השיער קצר מדי").phonemes.contains("sapˈaʁ"))
        XCTAssertTrue(try script("הספר גזר לי את השיער קצר מדי").text.contains("סַּפָּר"))
        let mixed = try script("יש לי 3 חתולים ו-Minecraft, בבית־ספר!")
        XCTAssertEqual(mixed.parts.map(\.firstPhoneme), mixed.parts.map(\.firstPhoneme).sorted())
        XCTAssertTrue(mixed.parts.allSatisfy { !$0.letters.isEmpty && $0.word.contains($0.letters.lowerBound)
            && $0.letters.upperBound <= $0.word.upperBound && $0.word.upperBound <= mixed.text.count })
    }
}
