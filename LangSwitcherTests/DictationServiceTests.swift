import XCTest
@testable import LangSwitcher

@MainActor
final class DictationServiceTests: XCTestCase {

    func testLocaleIdentifierFollowsLayoutLanguage() {
        XCTAssertEqual(DictationService.localeIdentifier(forLayoutLanguageCode: "ru", mode: .followLayout), "ru-RU")
        XCTAssertEqual(DictationService.localeIdentifier(forLayoutLanguageCode: "en", mode: .followLayout), "en-US")
        XCTAssertEqual(DictationService.localeIdentifier(forLayoutLanguageCode: "uk", mode: .followLayout), "uk-UA")
        XCTAssertEqual(DictationService.localeIdentifier(forLayoutLanguageCode: nil, mode: .followLayout), "en-US")
    }

    func testLocaleIdentifierRespectsExplicitOverride() {
        XCTAssertEqual(DictationService.localeIdentifier(forLayoutLanguageCode: "en", mode: .russian), "ru-RU")
        XCTAssertEqual(DictationService.localeIdentifier(forLayoutLanguageCode: "ru", mode: .english), "en-US")
    }

    func testDictationDeltaAppendAndRevision() {
        let append = DictationDelta.diff(from: "Привет", to: "Привет как дела")
        XCTAssertEqual(append.backspaceCount, 0)
        XCTAssertEqual(append.insertion, " как дела")

        let verifiedRevision = DictationDelta.diff(
            from: "Привет как",
            to: "Привет, как дела",
            verifiedBeforeCaret: "Текст до Привет как"
        )
        XCTAssertEqual(verifiedRevision.backspaceCount, 4) // " как"
        XCTAssertEqual(verifiedRevision.insertion, ", как дела")

        let unverifiedRevision = DictationDelta.diff(
            from: "Привет как",
            to: "Совсем другое",
            verifiedBeforeCaret: nil
        )
        XCTAssertEqual(unverifiedRevision.backspaceCount, 0)
        XCTAssertEqual(unverifiedRevision.insertion, "")

        let unverifiedCaseChange = DictationDelta.diff(
            from: "привет",
            to: "Привет мир",
            verifiedBeforeCaret: nil
        )
        XCTAssertEqual(unverifiedCaseChange.backspaceCount, 0)
        XCTAssertEqual(unverifiedCaseChange.insertion, " мир")

        let identical = DictationDelta.diff(from: "Тест", to: "Тест")
        XCTAssertEqual(identical.backspaceCount, 0)
        XCTAssertEqual(identical.insertion, "")
    }

    func testDictationCancelResetsToIdleSafely() {
        let service = DictationService()
        XCTAssertEqual(service.state, .idle)
        XCTAssertFalse(service.isActive)
        service.cancel()
        XCTAssertEqual(service.state, .idle)
    }
}
