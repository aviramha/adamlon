import XCTest
@testable import AdamlonCore

final class SpokenTextTests: XCTestCase {
    func testShortSentencesAreJoinedAndLanguagesKeptApart() {
        let passages = SpokenText.passages("שלום. מה שלומך?\nHello there.")
        XCTAssertEqual(passages, [Passage(text: "שלום. מה שלומך?", language: .hebrew),
                                  Passage(text: "Hello there.", language: .english)])
    }

    func testLongSentenceIsCutWithoutLosingWords() {
        let long = Array(repeating: "הארנב הקטן קפץ מעל האבן, ואז רץ מהר", count: 12).joined(separator: " ")
        let pieces = SpokenText.cut(long)
        XCTAssertGreaterThan(pieces.count, 1)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 141 })
        XCTAssertEqual(pieces.joined(separator: " "), long)
    }

    func testOneEndlessWordIsStillCut() {
        XCTAssertEqual(SpokenText.cut(String(repeating: "a", count: 500)).joined().count, 500)
    }

    func testNothingToSay() {
        XCTAssertEqual(SpokenText.passages(" … — !\n\n"), [])
    }

    func testVowelPointsAreRemoved() {
        XCTAssertEqual(SpokenText.plainHebrew("שָׁלוֹם בֵּית־סֵפֶר"), "שלום בית-ספר")
    }

    func testEnglishWordsInHebrew() {
        let spans = SpokenText.spans("הורדתי את Minecraft 2 אתמול")
        XCTAssertEqual(spans.map(\.text), ["הורדתי את ", "Minecraft 2", " אתמול"])
        XCTAssertEqual(spans.map(\.language), [.hebrew, .english, .hebrew])
    }

    func testPhonemeSpelling() {
        XCTAssertEqual(Phonemes.normalized("tʃˈiz , gˈɛts", .english), "ʧˈiz, gˈɛʦ.")
        XCTAssertEqual(Phonemes.normalized("tsˈav", .hebrew), "tsˈav.")
    }

    func testNumbersLeftOverAreSpelled() {
        XCTAssertFalse(ScriptWriter.spellNumbers("יש 42 כאן").contains { $0.isNumber })
    }

    func testLinesBecomeParagraphs() {
        func line(_ text: String, _ starts: Bool) -> TextReader.Line {
            .init(text: text, confidence: 90, box: .zero, startsParagraph: starts)
        }
        XCTAssertEqual(TextReader.join([line("The rab-", true), line("bit ran.\n", false), line("Then it slept.", true)]),
                       "The rabbit ran.\nThen it slept.")
    }

    func testFullLineGoesOnInTheNext() {
        func line(_ text: String, _ y: Int, _ width: Int) -> TextReader.Line {
            .init(text: text, confidence: 90, box: CGRect(x: 0, y: y, width: width, height: 20), startsParagraph: true)
        }
        XCTAssertEqual(TextReader.join([line("הגננת כבר", 0, 200), line("מחכה להם", 25, 60)]), "הגננת כבר מחכה להם")
        XCTAssertEqual(TextReader.join([line("כותרת", 0, 60), line("הסיפור מתחיל", 25, 200)]), "כותרת\nהסיפור מתחיל")
    }

    func testDoubleTap() {
        func fires(_ steps: [(Double, Bool, Bool, Int)]) -> Bool {   // time, shift, another modifier, keys and clicks
            var detector = DoubleTapDetector()
            return steps.map { detector.update(time: $0, isDown: $1, othersDown: $2, otherEvents: $3) }.contains(true)
        }
        XCTAssertTrue(fires([(0, false, false, 0), (1, true, false, 0), (1.08, false, false, 0), (1.2, true, false, 0), (1.28, false, false, 0)]))
        // Too slow, held down, typed a capital, used with another modifier, and only once:
        XCTAssertFalse(fires([(0, false, false, 0), (1, true, false, 0), (1.08, false, false, 0), (2, true, false, 0), (2.08, false, false, 0)]))
        XCTAssertFalse(fires([(0, false, false, 0), (1, true, false, 0), (1.08, false, false, 0), (1.2, true, false, 0), (2.2, false, false, 0)]))
        XCTAssertFalse(fires([(0, false, false, 0), (1, true, false, 0), (1.08, false, false, 1), (1.2, true, false, 1), (1.28, false, false, 1)]))
        XCTAssertFalse(fires([(0, false, false, 0), (1, true, true, 0), (1.08, false, false, 0), (1.2, true, false, 0), (1.28, false, false, 0)]))
        XCTAssertFalse(fires([(0, false, false, 0), (1, true, false, 0), (1.08, false, false, 0)]))
    }
}
