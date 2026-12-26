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

        let unverifiedPunctuation = DictationDelta.diff(
            from: "привет как",
            to: "Привет, как дела",
            verifiedBeforeCaret: nil
        )
        XCTAssertEqual(unverifiedPunctuation.backspaceCount, 0)
        XCTAssertEqual(unverifiedPunctuation.insertion, " дела")

        let unverifiedMultiStep = DictationDelta.diff(
            from: "привет как дела",
            to: "Привет, как дела сегодня",
            verifiedBeforeCaret: nil
        )
        XCTAssertEqual(unverifiedMultiStep.backspaceCount, 0)
        XCTAssertEqual(unverifiedMultiStep.insertion, " сегодня")

        let rejectedTailOnlyMatch = DictationDelta.diff(
            from: "Привет как",
            to: "Привет мир",
            verifiedBeforeCaret: "Другой текст как"
        )
        XCTAssertEqual(rejectedTailOnlyMatch.backspaceCount, 0)
        XCTAssertEqual(rejectedTailOnlyMatch.insertion, "")

        let trailingSpaceNoDoubleSpace = DictationDelta.diff(
            from: "привет как ",
            to: "Привет, как дела",
            verifiedBeforeCaret: nil
        )
        XCTAssertEqual(trailingSpaceNoDoubleSpace.backspaceCount, 0)
        XCTAssertEqual(trailingSpaceNoDoubleSpace.insertion, "дела")

        let unverifiedShrunkWords = DictationDelta.diff(
            from: "привет как дела",
            to: "Привет, как",
            verifiedBeforeCaret: nil
        )
        XCTAssertEqual(unverifiedShrunkWords.backspaceCount, 0)
        XCTAssertEqual(unverifiedShrunkWords.insertion, "")

        let longPrefix = String(repeating: "слово ", count: 35) + "конец" // > 180 chars
        let longUpdated = String(repeating: "слово ", count: 35) + "финал"
        let longWindow = String(longPrefix.suffix(200))
        let longVerified = DictationDelta.diff(
            from: longPrefix,
            to: longUpdated,
            verifiedBeforeCaret: longWindow
        )
        XCTAssertEqual(longVerified.backspaceCount, 5)
        XCTAssertEqual(longVerified.insertion, "финал")
    }

    func testObjCExceptionCatcherCatchesNSException() {
        var normalError: NSError?
        let normalResult = LSRunCatchingObjCException({
            _ = 1 + 1
        }, &normalError)
        XCTAssertTrue(normalResult)
        XCTAssertNil(normalError)

        var caughtError: NSError?
        let caughtResult = LSRunCatchingObjCException({
            NSException(name: .genericException, reason: "boom", userInfo: nil).raise()
        }, &caughtError)
        XCTAssertFalse(caughtResult)
        XCTAssertNotNil(caughtError)
        XCTAssertEqual(caughtError?.localizedDescription, "boom")
    }

    func testDictationCancelResetsToIdleSafely() {
        let service = DictationService()
        XCTAssertEqual(service.state, .idle)
        XCTAssertFalse(service.isActive)
        service.cancel()
        XCTAssertEqual(service.state, .idle)
    }
}
