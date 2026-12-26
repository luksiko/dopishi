import XCTest
import AVFoundation
@testable import LangSwitcher

@MainActor
final class DictationServiceTests: XCTestCase {

    func testCandidateSelectorMapsLayoutLanguageCodes() {
        XCTAssertEqual(DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: "ru"), "ru-RU")
        XCTAssertEqual(DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: "en"), "en-US")
        XCTAssertEqual(DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: "uk"), "uk-UA")
        XCTAssertEqual(DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: nil), "en-US")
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

    func testDictationActivationModeCodableAndDisplayNames() throws {
        for mode in DictationActivationMode.allCases {
            let data = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(DictationActivationMode.self, from: data)
            XCTAssertEqual(decoded, mode)
            XCTAssertFalse(mode.displayName.isEmpty)
        }
    }

    func testDictationShouldFlushDuringListeningRespectsLiveTyping() {
        XCTAssertFalse(DictationService.shouldFlushDuringListening(liveTyping: false))
        XCTAssertTrue(DictationService.shouldFlushDuringListening(liveTyping: true))
    }

    func testShouldAttemptAIPunctuationRespectsAIAllowedAndFlags() {
        XCTAssertTrue(DictationService.shouldAttemptAIPunctuation(
            isFinalizing: true,
            didReceiveFinalResult: true,
            liveTyping: false,
            didPolishWithAI: false,
            insertedTranscript: "",
            aiPunctuationEnabled: true,
            isAIAllowed: true,
            latestTranscript: "привет как дела"
        ))
        XCTAssertFalse(DictationService.shouldAttemptAIPunctuation(
            isFinalizing: true,
            didReceiveFinalResult: true,
            liveTyping: false,
            didPolishWithAI: false,
            insertedTranscript: "",
            aiPunctuationEnabled: true,
            isAIAllowed: false,
            latestTranscript: "привет как дела"
        ))
        XCTAssertFalse(DictationService.shouldAttemptAIPunctuation(
            isFinalizing: true,
            didReceiveFinalResult: true,
            liveTyping: true,
            didPolishWithAI: false,
            insertedTranscript: "",
            aiPunctuationEnabled: true,
            isAIAllowed: true,
            latestTranscript: "привет как дела"
        ))
    }

    func testDictationStopIsSafeWhenIdle() {
        let service = DictationService()
        service.stopDictation(accessibilityService: AccessibilityService())
        XCTAssertEqual(service.state, .idle)
    }

    func testAudioMeterNormalizedLevelBoundsAndMonotonicity() {
        XCTAssertEqual(DictationAudioMeter.normalizedLevel(fromRMS: 0), 0)
        XCTAssertEqual(DictationAudioMeter.normalizedLevel(fromRMS: 0.0001), 0)
        let quiet = DictationAudioMeter.normalizedLevel(fromRMS: 0.01)   // -40 dB -> 0.25
        let normal = DictationAudioMeter.normalizedLevel(fromRMS: 0.05)  // ~-26 dB -> ~0.60
        let loud = DictationAudioMeter.normalizedLevel(fromRMS: 0.5)     // -6 dB -> 1.0
        XCTAssertGreaterThan(quiet, 0.2)
        XCTAssertLessThan(quiet, 0.3)
        XCTAssertGreaterThan(normal, quiet)
        XCTAssertEqual(loud, 1.0)
    }

    func testAudioMeterMetricsCapturesHighFrequencyDetail() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let lowBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        lowBuf.frameLength = 512
        let highBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        highBuf.frameLength = 512

        for i in 0..<512 {
            // Low-frequency smooth tone vs high-frequency alternating signal of same amplitude
            lowBuf.floatChannelData![0][i] = 0.1 * sin(Float(i) * 0.05)
            highBuf.floatChannelData![0][i] = (i % 2 == 0) ? 0.1 : -0.1
        }
        let lowMetrics = DictationAudioMeter.metrics(from: lowBuf)
        let highMetrics = DictationAudioMeter.metrics(from: highBuf)
        XCTAssertGreaterThan(lowMetrics.level, 0.5)
        XCTAssertGreaterThan(highMetrics.detail, lowMetrics.detail)
    }

    func testCandidateSelectorResolvesEnabledSystemLayouts() {
        XCTAssertEqual(
            DictationCandidateSelector.resolvedLocaleIdentifiers(from: ["en", "ru"]),
            ["en-US", "ru-RU"]
        )
        XCTAssertEqual(
            DictationCandidateSelector.resolvedLocaleIdentifiers(from: ["en", "en", "ru", "de", "fr"], maxCount: 3),
            ["en-US", "ru-RU", "de-DE"]
        )
        XCTAssertEqual(
            DictationCandidateSelector.resolvedLocaleIdentifiers(from: []),
            ["ru-RU", "en-US"]
        )
    }

    func testCandidateSelectorPicksHigherConfidenceAndDictionaryValidity() {
        let ru = DictationRecognitionCandidate(
            localeID: "ru-RU",
            transcript: "Привет как дела",
            averageConfidence: 0.91,
            validWordRatio: 1.0,
            validWordCount: 3
        )
        let enNoise = DictationRecognitionCandidate(
            localeID: "en-US",
            transcript: "pre vet cock",
            averageConfidence: 0.25,
            validWordRatio: 0.33,
            validWordCount: 1
        )
        XCTAssertEqual(DictationCandidateSelector.pickBest(from: [enNoise, ru]), ru)

        let enValid = DictationRecognitionCandidate(
            localeID: "en-US",
            transcript: "hello how are you doing today",
            averageConfidence: 0,
            validWordRatio: 1.0,
            validWordCount: 6
        )
        let ruGibberish = DictationRecognitionCandidate(
            localeID: "ru-RU",
            transcript: "хэллоу хау ар ю",
            averageConfidence: 0,
            validWordRatio: 0.25,
            validWordCount: 1
        )
        XCTAssertEqual(DictationCandidateSelector.pickBest(from: [ruGibberish, enValid]), enValid)

        // Full valid Russian phrase must beat short hallucinated English snippet
        let ruFull = DictationRecognitionCandidate(
            localeID: "ru-RU",
            transcript: "Если я на английской раскладке начинаю говорить на русском",
            averageConfidence: 0.65,
            validWordRatio: 1.0,
            validWordCount: 8
        )
        let enShort = DictationRecognitionCandidate(
            localeID: "en-US",
            transcript: "yes go",
            averageConfidence: 0.72,
            validWordRatio: 1.0,
            validWordCount: 2
        )
        XCTAssertEqual(DictationCandidateSelector.pickBest(from: [enShort, ruFull]), ruFull)
    }

    func testPunctuationGuardAcceptsPunctuationAndCasingOnly() {
        let raw = "А ты ставишь запятые когда идёт произнесение текста может быть что-то новое узнаешь когда пойдём домой"
        let punctuated = "А ты ставишь запятые, когда идет произнесение текста? Может быть, что-то новое узнаешь, когда пойдем домой."
        XCTAssertEqual(
            DictationPunctuationGuard.sanitize(original: raw, candidate: punctuated),
            punctuated
        )
    }

    func testPunctuationGuardStripsQuotesAndThinkingMarkup() {
        let raw = "привет как дела"
        let wrapped = "<think>add comma and question mark</think>\n«Привет, как дела?»"
        XCTAssertEqual(
            DictationPunctuationGuard.sanitize(original: raw, candidate: wrapped),
            "Привет, как дела?"
        )
        let gemmaWrapped = "<|thought>format punctuation<thought|>Привет, как дела?"
        XCTAssertEqual(
            DictationPunctuationGuard.sanitize(original: raw, candidate: gemmaWrapped),
            "Привет, как дела?"
        )
    }

    func testPunctuationGuardAllowsGluedWordsAndMinorASREndingFixes() {
        let raw = "Например ты ставишь запятые перед но перед а когда я сейчасПочему не ставишь?Ты причёсывает мой текст с помощью AI хотя вроде у тебя стоит эта галочка но ты не делаешь это красивой полностью"
        let polished = "Например, ты ставишь запятые перед «но», перед «а», когда я сейчас... Почему не ставишь? Ты причёсываешь мой текст с помощью AI, хотя вроде у тебя стоит эта галочка, но ты не делаешь это красиво и полностью."
        XCTAssertEqual(
            DictationPunctuationGuard.sanitize(original: raw, candidate: polished),
            polished
        )
    }

    func testPunctuationGuardRejectsAlteredOrAnsweredText() {
        let raw = "привет как дела"
        XCTAssertNil(DictationPunctuationGuard.sanitize(original: raw, candidate: "Вот исправленный текст: Привет, как дела?"))
        XCTAssertNil(DictationPunctuationGuard.sanitize(original: raw, candidate: "У меня всё хорошо, спасибо!"))
        XCTAssertNil(DictationPunctuationGuard.sanitize(original: raw, candidate: "Привет"))
        XCTAssertNil(DictationPunctuationGuard.sanitize(original: raw, candidate: "   "))
    }
}
