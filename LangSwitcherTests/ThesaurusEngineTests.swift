import XCTest
@testable import LangSwitcher

final class ThesaurusEngineTests: XCTestCase {

    func testRussianSynonymsLower() {
        let results = ThesaurusEngine.suggest(word: "быстрый")
        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(results.contains("скорый"))
        XCTAssertTrue(results.contains("оперативный"))
    }

    func testRussianSynonymsCapitalized() {
        let results = ThesaurusEngine.suggest(word: "Быстрый")
        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(results.contains("Скорый"))
        XCTAssertTrue(results.contains("Оперативный"))
    }

    func testRussianSynonymsAllUpper() {
        let results = ThesaurusEngine.suggest(word: "БЫСТРЫЙ")
        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(results.contains("СКОРЫЙ"))
        XCTAssertTrue(results.contains("ОПЕРАТИВНЫЙ"))
    }

    func testEnglishSynonyms() {
        let results = ThesaurusEngine.suggest(word: "fast")
        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(results.contains("quick"))

        let capitalized = ThesaurusEngine.suggest(word: "Important")
        XCTAssertTrue(capitalized.contains("Crucial"))
    }

    func testNumberedCandidates() {
        let candidates = ThesaurusEngine.candidates(for: "важный", limit: 3)
        XCTAssertEqual(candidates.count, 3)
        XCTAssertEqual(candidates[0].shortcut, "1")
        XCTAssertEqual(candidates[1].shortcut, "2")
        XCTAssertEqual(candidates[2].shortcut, "3")
        XCTAssertEqual(candidates[0].synonym, "значимый")
    }

    func testUnknownWord() {
        let results = ThesaurusEngine.suggest(word: "qwerty_unknown_word_xyz")
        XCTAssertTrue(results.isEmpty)
    }

    func testExtractTrailingWordPreservesPunctuationAndNewlines() {
        let newlinePrefixed = ThesaurusController.extractTrailingWord(from: "Первая строка\nбыстрый")
        XCTAssertEqual(newlinePrefixed?.word, "быстрый")
        XCTAssertEqual(newlinePrefixed?.trailingSuffix, "")

        let parenPrefixed = ThesaurusController.extractTrailingWord(from: "Текст (важный")
        XCTAssertEqual(parenPrefixed?.word, "важный")
        XCTAssertEqual(parenPrefixed?.trailingSuffix, "")

        let trailingComma = ThesaurusController.extractTrailingWord(from: "Это важный, ")
        XCTAssertEqual(trailingComma?.word, "важный")
        XCTAssertEqual(trailingComma?.trailingSuffix, ", ")

        let trailingNewline = ThesaurusController.extractTrailingWord(from: "быстрый\n")
        XCTAssertNil(trailingNewline)
    }

    @MainActor
    func testThesaurusControllerAutoDismissesOnAppSwitchAndComputesFallbackAnchor() async {
        let controller = ThesaurusController()
        let anchor = ThesaurusController.fallbackAnchorRect()
        XCTAssertEqual(anchor.size.width, 2)
        XCTAssertEqual(anchor.size.height, 16)
        if !NSScreen.screens.isEmpty {
            XCTAssertTrue(NSScreen.screens.contains(where: { $0.frame.contains(anchor.origin) }))
        }

        let candidates = ThesaurusEngine.candidates(for: "быстрый")
        XCTAssertFalse(candidates.isEmpty)
        controller.show(word: "быстрый", candidates: candidates, anchor: anchor)
        XCTAssertTrue(controller.isVisible)

        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertFalse(controller.isVisible)
        controller.hide()
    }
}
