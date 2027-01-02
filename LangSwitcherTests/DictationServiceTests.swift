import XCTest
import AVFoundation
import zlib
@testable import LangSwitcher

@MainActor
final class DictationServiceTests: XCTestCase {

    func testCandidateSelectorMapsLayoutLanguageCodes() {
        XCTAssertEqual(DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: "ru"), "ru-RU")
        XCTAssertEqual(DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: "en"), "en-US")
        XCTAssertEqual(DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: "uk"), "uk-UA")
        XCTAssertEqual(DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: nil), "en-US")
    }

    func testCandidateSelectorQualityUsesCommonWordsAndScriptPenalty() {
        let ruText = "Его жена несколько дней стоит иногда тошнота и слабость Boy is them"
        let ruQuality = DictationCandidateSelector.evaluateCandidateQuality(transcript: ruText, localeID: "ru-RU")
        XCTAssertGreaterThan(ruQuality.scriptMatchRatio, 0.6)
        XCTAssertGreaterThan(ruQuality.validWordRatio, 0.8)
        XCTAssertGreaterThan(ruQuality.commonWordCount, 4)

        let ruMisheardEnglish = "Hello how are you doing today my friend"
        let ruWrongQuality = DictationCandidateSelector.evaluateCandidateQuality(transcript: ruMisheardEnglish, localeID: "ru-RU")
        let enRightQuality = DictationCandidateSelector.evaluateCandidateQuality(transcript: ruMisheardEnglish, localeID: "en-US")
        let ruWrongCandidate = DictationRecognitionCandidate(
            localeID: "ru-RU",
            transcript: ruMisheardEnglish,
            averageConfidence: 0,
            validWordRatio: ruWrongQuality.validWordRatio,
            validWordCount: ruWrongQuality.validWordCount,
            scriptMatchRatio: ruWrongQuality.scriptMatchRatio,
            commonWordRatio: ruWrongQuality.commonWordRatio,
            commonWordCount: ruWrongQuality.commonWordCount
        )
        let enRightCandidate = DictationRecognitionCandidate(
            localeID: "en-US",
            transcript: ruMisheardEnglish,
            averageConfidence: 0,
            validWordRatio: enRightQuality.validWordRatio,
            validWordCount: enRightQuality.validWordCount,
            scriptMatchRatio: enRightQuality.scriptMatchRatio,
            commonWordRatio: enRightQuality.commonWordRatio,
            commonWordCount: enRightQuality.commonWordCount
        )
        XCTAssertEqual(DictationCandidateSelector.pickBest(from: [ruWrongCandidate, enRightCandidate]), enRightCandidate)

        let ruRealText = "Раз два три проверка микрофона"
        let enGibberishText = "Ras duatri previero que micrafuna"
        let ruRealQuality = DictationCandidateSelector.evaluateCandidateQuality(transcript: ruRealText, localeID: "ru-RU")
        let enGibberishQuality = DictationCandidateSelector.evaluateCandidateQuality(transcript: enGibberishText, localeID: "en-US")
        let ruRealCandidate = DictationRecognitionCandidate(
            localeID: "ru-RU",
            transcript: ruRealText,
            averageConfidence: 0,
            validWordRatio: ruRealQuality.validWordRatio,
            validWordCount: ruRealQuality.validWordCount,
            scriptMatchRatio: ruRealQuality.scriptMatchRatio,
            commonWordRatio: ruRealQuality.commonWordRatio,
            commonWordCount: ruRealQuality.commonWordCount
        )
        let enGibberish = DictationRecognitionCandidate(
            localeID: "en-US",
            transcript: enGibberishText,
            averageConfidence: 0,
            validWordRatio: enGibberishQuality.validWordRatio,
            validWordCount: enGibberishQuality.validWordCount,
            scriptMatchRatio: enGibberishQuality.scriptMatchRatio,
            commonWordRatio: enGibberishQuality.commonWordRatio,
            commonWordCount: enGibberishQuality.commonWordCount
        )
        XCTAssertEqual(DictationCandidateSelector.pickBest(from: [enGibberish, ruRealCandidate]), ruRealCandidate)
    }

    func testCandidateSelectorDoesNotBiasFrequencyScoreAgainstUnsupportedLanguage() {
        let deCandidate = DictationRecognitionCandidate(
            localeID: "de-DE",
            transcript: "guten morgen wie geht es dir heute",
            averageConfidence: 0,
            validWordRatio: 1.0,
            validWordCount: 7,
            scriptMatchRatio: 1.0,
            commonWordRatio: 0.0,
            commonWordCount: 0
        )
        let enCandidate = DictationRecognitionCandidate(
            localeID: "en-US",
            transcript: "good morning how are you",
            averageConfidence: 0,
            validWordRatio: 1.0,
            validWordCount: 5,
            scriptMatchRatio: 1.0,
            commonWordRatio: 1.0,
            commonWordCount: 5
        )
        XCTAssertEqual(DictationCandidateSelector.pickBest(from: [enCandidate, deCandidate]), deCandidate)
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

    func testWhisperTranscriptCleanerStripsArtifacts() {
        XCTAssertEqual(WhisperTranscriptCleaner.clean("[BLANK_AUDIO]"), "")
        XCTAssertEqual(WhisperTranscriptCleaner.clean("  (music) Привет, hello world! [applause]  "), "Привет, hello world!")
        XCTAssertEqual(WhisperTranscriptCleaner.clean("<|ru|>Как дела?<|endoftext|>"), "Как дела?")
    }

    func testWhisperAudioAccumulatorResamplesTo16kHzMono() {
        let accumulator = WhisperAudioAccumulator()
        let format48k = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buf = AVAudioPCMBuffer(pcmFormat: format48k, frameCapacity: 4_800)!
        buf.frameLength = 4_800
        for ch in 0..<2 {
            for i in 0..<4_800 {
                buf.floatChannelData![ch][i] = 0.25 * sin(Float(i) * 0.05)
            }
        }
        accumulator.append(buffer: buf)
        let samples = accumulator.snapshotSamples()
        // 4800 frames @ 48 kHz == 0.1s == 1600 frames @ 16 kHz (minus ~240 frames AVAudioConverter filter delay on first chunk)
        XCTAssertGreaterThan(samples.count, 1_300)
        XCTAssertLessThan(samples.count, 1_700)

        accumulator.reset()
        XCTAssertEqual(accumulator.sampleCount, 0)
    }

    func testWhisperEngineDiscoversBestValidModelFolder() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("whisper-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let smallDir = tmp.appendingPathComponent("openai_whisper-small")
        let legacyLargeDir = tmp.appendingPathComponent("openai_whisper-large-v3-v20240930")
        let turboDir = tmp.appendingPathComponent("openai_whisper-large-v3-v20240930_turbo_632MB")
        let brokenDir = tmp.appendingPathComponent("openai_whisper-large-v3-turbo")

        for dir in [smallDir, legacyLargeDir, turboDir] {
            for part in ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"] {
                try FileManager.default.createDirectory(at: dir.appendingPathComponent(part), withIntermediateDirectories: true)
            }
        }
        // Broken folder missing TextDecoder should be ignored even though it has highest priority name
        try FileManager.default.createDirectory(at: brokenDir.appendingPathComponent("MelSpectrogram.mlmodelc"), withIntermediateDirectories: true)

        let engine = WhisperDictationEngine(searchDirectories: [tmp])
        XCTAssertNotNil(engine.refreshDiscoveredModel(for: .whisperSmall))
        XCTAssertEqual(engine.activeModelFolder?.lastPathComponent, "openai_whisper-small")
        XCTAssertEqual(engine.activeModelName, "Whisper small")
        XCTAssertNil(engine.refreshDiscoveredModel(for: .system))
        // .whisperLarge now targets only turbo variants and ignores legacy non-turbo large-v3
        XCTAssertNotNil(engine.refreshDiscoveredModel(for: .whisperLarge))
        XCTAssertEqual(engine.activeModelFolder?.lastPathComponent, "openai_whisper-large-v3-v20240930_turbo_632MB")
        XCTAssertEqual(engine.activeModelName, "Whisper large-v3 Turbo")

        // Verify nested HuggingFace download layout (`models/argmaxinc/whisperkit-coreml/<variant>`)
        let nestedBase = tmp.appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-base")
        for part in ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"] {
            try FileManager.default.createDirectory(at: nestedBase.appendingPathComponent(part), withIntermediateDirectories: true)
        }
        XCTAssertNotNil(engine.refreshDiscoveredModel(for: .whisperBase))
        XCTAssertEqual(engine.activeModelFolder?.lastPathComponent, "openai_whisper-base")

        engine.unload()
        XCTAssertEqual(engine.state, .notReady)
        XCTAssertNil(engine.activeModelFolder)
        XCTAssertNil(engine.activeModelName)
    }

    func testWhisperDirectorySizeBytesAndCancelDownload() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("whisper-size-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        XCTAssertEqual(WhisperDictationEngine.directorySizeBytes(at: tmp), 0)

        let payload = Data(repeating: 0xAB, count: 4096)
        try payload.write(to: tmp.appendingPathComponent("sample.bin"))
        XCTAssertEqual(WhisperDictationEngine.directorySizeBytes(at: tmp), 4096)

        let missing = tmp.appendingPathComponent("does-not-exist")
        XCTAssertEqual(WhisperDictationEngine.directorySizeBytes(at: missing), 0)

        let engine = WhisperDictationEngine(searchDirectories: [tmp])
        engine.cancelDownload()
        XCTAssertEqual(engine.state, .notReady)
    }

    func testParakeetEngineModeAndLocaleInference() {
        XCTAssertTrue(DictationEngineMode.parakeetV3.isParakeet)
        XCTAssertFalse(DictationEngineMode.parakeetV3.isWhisper)
        XCTAssertNil(DictationEngineMode.parakeetV3.whisperVariant)

        XCTAssertEqual(ParakeetDictationEngine.inferLocaleID(from: "Привет мир", allowedLanguages: ["ru-RU", "en-US"]), "ru-RU")
        XCTAssertEqual(ParakeetDictationEngine.inferLocaleID(from: "Привіт світ", allowedLanguages: ["uk-UA"]), "uk-UA")
        XCTAssertEqual(ParakeetDictationEngine.inferLocaleID(from: "Hello world", allowedLanguages: ["ru-RU", "en-US"]), "en-US")
        XCTAssertEqual(ParakeetDictationEngine.inferLocaleID(from: "Hallo Welt", allowedLanguages: ["de-DE"]), "de-DE")
    }

    func testDictationEngineModeCodableAndDisplayNames() throws {
        for mode in DictationEngineMode.allCases {
            let data = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(DictationEngineMode.self, from: data)
            XCTAssertEqual(decoded, mode)
            XCTAssertFalse(mode.displayName.isEmpty)
        }
        XCTAssertFalse(DictationEngineMode.system.isWhisper)
        XCTAssertNil(DictationEngineMode.system.whisperVariant)
        XCTAssertEqual(DictationEngineMode.whisperBase.whisperVariant, "openai_whisper-base")
        XCTAssertEqual(DictationEngineMode.whisperSmall.whisperVariant, "openai_whisper-small")
    }

    func testTextFormatterNeedsLeadingSpace() {
        // Continuing right after previous sentence or word -> needs space
        XCTAssertTrue(DictationTextFormatter.needsLeadingSpace(beforeCaret: "Привет.", insertion: "Как дела?"))
        XCTAssertTrue(DictationTextFormatter.needsLeadingSpace(beforeCaret: "Привет", insertion: "как дела"))
        XCTAssertTrue(DictationTextFormatter.needsLeadingSpace(beforeCaret: "Хорошо,", insertion: "давай."))

        // Already separated or at start of field/line/bracket -> no space
        XCTAssertFalse(DictationTextFormatter.needsLeadingSpace(beforeCaret: "", insertion: "Привет."))
        XCTAssertFalse(DictationTextFormatter.needsLeadingSpace(beforeCaret: "Привет. ", insertion: "Как дела?"))
        XCTAssertFalse(DictationTextFormatter.needsLeadingSpace(beforeCaret: "Привет.\n", insertion: "Как дела?"))
        XCTAssertFalse(DictationTextFormatter.needsLeadingSpace(beforeCaret: "(", insertion: "тест"))
        XCTAssertFalse(DictationTextFormatter.needsLeadingSpace(beforeCaret: "«", insertion: "цитата"))

        // Leading punctuation or whitespace in insertion -> no extra space
        XCTAssertFalse(DictationTextFormatter.needsLeadingSpace(beforeCaret: "Привет", insertion: ", мир"))
        XCTAssertFalse(DictationTextFormatter.needsLeadingSpace(beforeCaret: "Привет", insertion: " мир"))
        XCTAssertFalse(DictationTextFormatter.needsLeadingSpace(beforeCaret: "Привет", insertion: ""))

        // AX unavailable (nil) -> relies on uninterrupted session continuity fallback
        XCTAssertTrue(DictationTextFormatter.needsLeadingSpace(
            beforeCaret: nil,
            insertion: "Следующее предложение.",
            fallbackContinuedAfterNonWhitespace: true
        ))
        XCTAssertFalse(DictationTextFormatter.needsLeadingSpace(
            beforeCaret: nil,
            insertion: "Новое сообщение.",
            fallbackContinuedAfterNonWhitespace: false
        ))
    }

    func testTextFormatterIsStartingNewSentence() {
        XCTAssertTrue(DictationTextFormatter.isStartingNewSentence(beforeCaret: ""))
        XCTAssertTrue(DictationTextFormatter.isStartingNewSentence(beforeCaret: "Привет."))
        XCTAssertTrue(DictationTextFormatter.isStartingNewSentence(beforeCaret: "Привет!   "))
        XCTAssertTrue(DictationTextFormatter.isStartingNewSentence(beforeCaret: "Как дела?\t"))
        XCTAssertTrue(DictationTextFormatter.isStartingNewSentence(beforeCaret: "Первая строка\n"))
        XCTAssertFalse(DictationTextFormatter.isStartingNewSentence(beforeCaret: "Привет, "))
        XCTAssertFalse(DictationTextFormatter.isStartingNewSentence(beforeCaret: "Привет"))
        XCTAssertTrue(DictationTextFormatter.isStartingNewSentence(beforeCaret: nil, fallbackEndedSentence: true))
        XCTAssertFalse(DictationTextFormatter.isStartingNewSentence(beforeCaret: nil, fallbackEndedSentence: false))
    }

    func testTextFormatterFinalizeTranscriptAddsPeriodAndFixesGluedBoundaries() {
        XCTAssertEqual(
            DictationTextFormatter.finalizeTranscript("привет как дела", isNewSentence: true),
            "Привет как дела."
        )
        XCTAssertEqual(
            DictationTextFormatter.finalizeTranscript("Привет, как дела?", isNewSentence: true),
            "Привет, как дела?"
        )
        XCTAssertEqual(
            DictationTextFormatter.finalizeTranscript("отлично работает!", isNewSentence: true),
            "Отлично работает!"
        )
        XCTAssertEqual(
            DictationTextFormatter.finalizeTranscript("продолжение фразы", isNewSentence: false),
            "продолжение фразы."
        )
        // Single word is not forced to have a trailing period
        XCTAssertEqual(
            DictationTextFormatter.finalizeTranscript("погода", isNewSentence: true),
            "Погода"
        )
        // Glued ASR boundaries are separated cleanly without breaking camelCase or URLs
        XCTAssertEqual(
            DictationTextFormatter.finalizeTranscript("почему не ставишь?Ты проверял.Да", isNewSentence: true),
            "Почему не ставишь? Ты проверял. Да."
        )
        XCTAssertEqual(
            DictationTextFormatter.finalizeTranscript("сейчасПочему это происходит", isNewSentence: true),
            "Сейчас Почему это происходит."
        )
        XCTAssertEqual(
            DictationTextFormatter.finalizeTranscript("open myVar on example.com", isNewSentence: true),
            "Open myVar on example.com."
        )
    }

    func testBuildDictationPolishPromptHandlesBaseAndInstructModels() {
        // Base model (no chat template) -> few-shot prompt with newline stop
        let ruBase = AIInferenceEngine.buildDictationPolishPrompt(
            text: "привет как дела",
            localeID: "ru-RU",
            renderedChatTemplate: nil
        )
        XCTAssertTrue(ruBase.prompt.contains("Исходный текст: привет как дела"))
        XCTAssertTrue(ruBase.prompt.hasSuffix("Готовый текст:"))
        XCTAssertTrue(ruBase.stopSequences.contains("\n"))

        let enBase = AIInferenceEngine.buildDictationPolishPrompt(
            text: "hello world",
            localeID: "en-US",
            renderedChatTemplate: nil
        )
        XCTAssertTrue(enBase.prompt.contains("Raw: hello world"))
        XCTAssertTrue(enBase.prompt.hasSuffix("Polished:"))
        XCTAssertTrue(enBase.stopSequences.contains("\n"))

        // Gemma 4 instruct template -> suppresses thinking block
        let gemmaIT = AIInferenceEngine.buildDictationPolishPrompt(
            text: "привет как дела",
            localeID: "ru-RU",
            renderedChatTemplate: "<|turn>user\nпривет<turn|>\n<|turn>model\n"
        )
        XCTAssertTrue(gemmaIT.prompt.hasSuffix("<|thought>\n<thought|>\n"))
        XCTAssertFalse(gemmaIT.stopSequences.contains("\n"))
        XCTAssertTrue(gemmaIT.stopSequences.contains("\n\n"))

        // Qwen-style instruct template -> closes <think> block
        let qwenIT = AIInferenceEngine.buildDictationPolishPrompt(
            text: "привет как дела",
            localeID: "ru-RU",
            renderedChatTemplate: "<|im_start|>assistant\n"
        )
        XCTAssertTrue(qwenIT.prompt.contains("</think>"))
    }

    func testShouldPlayFeedbackSoundFollowsPlaySoundsSetting() {
        XCTAssertTrue(DictationService.shouldPlayFeedbackSound(dictationPlaySounds: true))
        XCTAssertFalse(DictationService.shouldPlayFeedbackSound(dictationPlaySounds: false))
    }

    func testWhisperLanguagePolicyNormalizesAndDeduplicatesCodes() {
        XCTAssertEqual(
            WhisperLanguagePolicy.normalizeAllowedLanguages(["en-US", "ru-RU", "EN", "ua", "uk-UA"]),
            ["en", "ru", "uk"]
        )
        XCTAssertEqual(
            WhisperLanguagePolicy.normalizeAllowedLanguages(["en", "ru", "de", "fr"], maxCount: 3),
            ["en", "ru", "de"]
        )
    }

    func testWhisperLanguagePolicyRejectsUnconfiguredLanguageLikeHebrew() {
        let hebrewText = "דושה זו אתם פתחותם קוגנית טיראפי."
        let hebrewQuality = DictationCandidateSelector.evaluateCandidateQuality(
            transcript: hebrewText,
            localeID: "en-US"
        )
        XCTAssertFalse(
            WhisperLanguagePolicy.shouldAcceptAutoDetected(
                language: "he",
                transcript: hebrewText,
                allowedLanguages: ["en-US", "ru-RU"],
                quality: hebrewQuality
            )
        )
        // Even if Whisper misreported language as "ru", Hebrew script must still be rejected.
        let hebrewAsRuQuality = DictationCandidateSelector.evaluateCandidateQuality(
            transcript: hebrewText,
            localeID: "ru-RU"
        )
        XCTAssertFalse(
            WhisperLanguagePolicy.shouldAcceptAutoDetected(
                language: "ru",
                transcript: hebrewText,
                allowedLanguages: ["en-US", "ru-RU"],
                quality: hebrewAsRuQuality
            )
        )
    }

    func testWhisperLanguagePolicyAcceptsValidRussianAndRejectsPhoneticGibberish() {
        let ruText = "Проверяй работу программы"
        let ruQuality = DictationCandidateSelector.evaluateCandidateQuality(
            transcript: ruText,
            localeID: "ru-RU"
        )
        XCTAssertTrue(
            WhisperLanguagePolicy.shouldAcceptAutoDetected(
                language: "ru",
                transcript: ruText,
                allowedLanguages: ["en-US", "ru-RU"],
                quality: ruQuality
            )
        )

        let gibberish = "Dusha zo atem patkhotem kognit tirapi"
        let enQuality = DictationCandidateSelector.evaluateCandidateQuality(
            transcript: gibberish,
            localeID: "en-US"
        )
        XCTAssertFalse(
            WhisperLanguagePolicy.shouldAcceptAutoDetected(
                language: "en",
                transcript: gibberish,
                allowedLanguages: ["en-US", "ru-RU"],
                quality: enQuality
            )
        )
    }

    func testWhisperLanguagePolicyConfidenceFromAvgLogProb() {
        XCTAssertEqual(WhisperLanguagePolicy.confidenceFromAvgLogProb(nil), 0.0, accuracy: 0.001)
        XCTAssertEqual(WhisperLanguagePolicy.confidenceFromAvgLogProb(0.0), 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(WhisperLanguagePolicy.confidenceFromAvgLogProb(-0.15), 0.85)
        XCTAssertLessThan(WhisperLanguagePolicy.confidenceFromAvgLogProb(-2.0), 0.15)
    }

    @MainActor
    func testDictationKeepInClipboardSettingPersists() {
        let key = "dictationKeepInClipboard"
        let defaults = UserDefaults.standard
        let originalValue = defaults.object(forKey: key)
        let originalSetting = SettingsManager.shared.dictationKeepInClipboard
        defer {
            SettingsManager.shared.dictationKeepInClipboard = originalSetting
            if let originalValue {
                defaults.set(originalValue, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        SettingsManager.shared.dictationKeepInClipboard = true
        XCTAssertTrue(defaults.bool(forKey: key))

        SettingsManager.shared.dictationKeepInClipboard = false
        XCTAssertFalse(defaults.bool(forKey: key))
    }

    func testDefaultEngineModeRecommendsTinyASR() {
        XCTAssertEqual(DictationEngineMode.defaultMode, .tinyASR)
        XCTAssertEqual(DictationEngineMode.allCases.first, .tinyASR)
        XCTAssertTrue(DictationEngineMode.tinyASR.isTinyASR)
        XCTAssertFalse(DictationEngineMode.tinyASR.isParakeet)
        XCTAssertFalse(DictationEngineMode.tinyASR.isWhisper)
        XCTAssertNil(DictationEngineMode.tinyASR.whisperVariant)
    }

    // MARK: - Silence Hallucination & Energy Guard Tests

    func testWhisperTranscriptCleanerStripsSilenceHallucinations() {
        XCTAssertEqual(WhisperTranscriptCleaner.clean("Субтитры сделал DimaTorzok."), "")
        XCTAssertEqual(WhisperTranscriptCleaner.clean("Редактор субтитров А.Семкин"), "")
        XCTAssertEqual(WhisperTranscriptCleaner.clean("Продолжение следует..."), "")
        XCTAssertEqual(WhisperTranscriptCleaner.clean("Thank you for watching!"), "")
        XCTAssertEqual(WhisperTranscriptCleaner.clean("Please subscribe."), "")
        XCTAssertEqual(WhisperTranscriptCleaner.clean("Amara.org"), "")
        XCTAssertEqual(WhisperTranscriptCleaner.clean("Привет, как твои дела?"), "Привет, как твои дела?")
        XCTAssertEqual(WhisperTranscriptCleaner.clean("Thanks for watching this demo with me."), "Thanks for watching this demo with me.")
    }

    func testWhisperAudioAccumulatorHasSpeechEnergy() {
        XCTAssertFalse(WhisperAudioAccumulator.hasSpeechEnergy([]))
        let silence = Array(repeating: Float(0.0), count: 8_000)
        XCTAssertFalse(WhisperAudioAccumulator.hasSpeechEnergy(silence))
        let quietNoise = Array(repeating: Float(0.0005), count: 8_000)
        XCTAssertFalse(WhisperAudioAccumulator.hasSpeechEnergy(quietNoise))

        var shortUtterance = Array(repeating: Float(0.0), count: 8_000)
        for i in 1600..<2400 {
            shortUtterance[i] = 0.05
        }
        XCTAssertTrue(WhisperAudioAccumulator.hasSpeechEnergy(shortUtterance))
    }

    // MARK: - Filler Words & Spoken Formatting Tests

    func testRemoveFillerWordsPreservesValidWords() {
        XCTAssertEqual(
            DictationTextFormatter.removeFillerWords("эээ привет ммм как дела"),
            "привет как дела"
        )
        XCTAssertEqual(
            DictationTextFormatter.removeFillerWords("um, I think, uh, this works"),
            "I think, this works"
        )
        // Single "а" and words containing filler substrings must never be stripped.
        XCTAssertEqual(
            DictationTextFormatter.removeFillerWords("а мама купила эффект и umbrella"),
            "а мама купила эффект и umbrella"
        )
    }

    func testApplySpokenFormattingAndFinalizePreserveNewlines() {
        XCTAssertEqual(
            DictationTextFormatter.applySpokenFormatting("первая строка новая строка вторая строка"),
            "первая строка\nвторая строка"
        )
        XCTAssertEqual(
            DictationTextFormatter.finalizeTranscript(
                "привет новый абзац как дела",
                isNewSentence: true,
                removeFillers: true,
                spokenFormatting: true
            ),
            "Привет\n\nКак дела."
        )
        XCTAssertEqual(
            DictationTextFormatter.finalizeTranscript(
                "пункт списка молоко пункт списка хлеб",
                isNewSentence: true,
                removeFillers: true,
                spokenFormatting: true
            ),
            "• Молоко\n• Хлеб"
        )
        XCTAssertEqual(
            DictationTextFormatter.finalizeTranscript(
                "hello new line world",
                isNewSentence: true,
                spokenFormatting: true
            ),
            "Hello\nworld."
        )
    }

    func testPunctuationGuardPreservesNewlinesWhenOriginalHasThem() {
        let original = "привет\n\nкак дела"
        let candidate = "Привет,\n\nкак дела?"
        XCTAssertEqual(
            DictationPunctuationGuard.sanitize(original: original, candidate: candidate),
            "Привет,\n\nкак дела?"
        )
    }

    // MARK: - Recent Dictations Tests

    @MainActor
    func testRecentDictationsKeepsMaxFiveUniqueNewestFirst() {
        let service = DictationService()
        service.recordRecentDictation("   ")
        XCTAssertTrue(service.recentDictations.isEmpty)

        for i in 1...7 {
            service.recordRecentDictation("note \(i)")
        }
        XCTAssertEqual(service.recentDictations, ["note 7", "note 6", "note 5", "note 4", "note 3"])

        service.recordRecentDictation("note 5")
        XCTAssertEqual(service.recentDictations, ["note 5", "note 7", "note 6", "note 4", "note 3"])
    }

    func testShouldPreloadEngineOnlyForLocalModelsWhenIdleUnloadDisabled() {
        // Models <= 500 MB (TinyASR, Whisper Base/Small) never idle-unload and always preload.
        XCTAssertFalse(DictationEngineMode.tinyASR.supportsIdleUnload)
        XCTAssertFalse(DictationEngineMode.whisperBase.supportsIdleUnload)
        XCTAssertFalse(DictationEngineMode.whisperSmall.supportsIdleUnload)
        XCTAssertTrue(DictationEngineMode.parakeetV3.supportsIdleUnload)
        XCTAssertTrue(DictationEngineMode.whisperLarge.supportsIdleUnload)

        XCTAssertTrue(DictationService.shouldPreloadEngine(dictationEnabled: true, engineMode: .tinyASR, idleUnloadMinutes: 0))
        XCTAssertTrue(DictationService.shouldPreloadEngine(dictationEnabled: true, engineMode: .tinyASR, idleUnloadMinutes: 5))
        XCTAssertTrue(DictationService.shouldPreloadEngine(dictationEnabled: true, engineMode: .whisperBase, idleUnloadMinutes: 5))
        XCTAssertTrue(DictationService.shouldPreloadEngine(dictationEnabled: true, engineMode: .whisperSmall, idleUnloadMinutes: 5))
        XCTAssertTrue(DictationService.shouldPreloadEngine(dictationEnabled: true, engineMode: .parakeetV3, idleUnloadMinutes: 0))
        XCTAssertTrue(DictationService.shouldPreloadEngine(dictationEnabled: true, engineMode: .whisperLarge, idleUnloadMinutes: 0))
        XCTAssertFalse(DictationService.shouldPreloadEngine(dictationEnabled: false, engineMode: .tinyASR, idleUnloadMinutes: 0))
        XCTAssertFalse(DictationService.shouldPreloadEngine(dictationEnabled: false, engineMode: .parakeetV3, idleUnloadMinutes: 0))
        XCTAssertFalse(DictationService.shouldPreloadEngine(dictationEnabled: true, engineMode: .system, idleUnloadMinutes: 0))
        XCTAssertFalse(DictationService.shouldPreloadEngine(dictationEnabled: true, engineMode: .parakeetV3, idleUnloadMinutes: 5))
        XCTAssertFalse(DictationService.shouldPreloadEngine(dictationEnabled: true, engineMode: .whisperLarge, idleUnloadMinutes: 5))
    }

    // MARK: - TinyASR Engine Tests

    func testTinyASRPackResolution() {
        XCTAssertEqual(TinyASRDictationEngine.requiredPacks(forLanguageCodes: ["en", "ru"]), ["en-ru-uk"])
        XCTAssertEqual(TinyASRDictationEngine.requiredPacks(forLanguageCodes: ["en", "ru", "ua"]), ["en-ru-uk"])
        XCTAssertEqual(TinyASRDictationEngine.requiredPacks(forLanguageCodes: ["en", "es"]), ["en-es-it-pt"])
        XCTAssertEqual(TinyASRDictationEngine.requiredPacks(forLanguageCodes: ["en", "de", "fr"]), ["en-ru-uk", "fr-de"])
        XCTAssertEqual(TinyASRDictationEngine.requiredPacks(forLanguageCodes: ["ru", "pl"]), ["en-ru-uk", "pl-cs-sk"])
        XCTAssertEqual(TinyASRDictationEngine.requiredPacks(forLanguageCodes: []), ["en-ru-uk"])
    }

    func testTinyASRSanitizePCMClampsOutOfRangeAndNonFinite() {
        let input: [Float] = [-2.5, -1.0, -0.25, 0.0, 0.5, 1.0, 3.2, .nan, .infinity, -.infinity]
        let sanitized = TinyASRDictationEngine.sanitizePCM(input)
        XCTAssertEqual(sanitized, [-1.0, -1.0, -0.25, 0.0, 0.5, 1.0, 1.0, 0.0, 0.0, 0.0])

        // Quiet speech (peak 0.02) gets boosted to peak 0.5 (gain 25x capped)
        let quiet: [Float] = [0.0, 0.01, -0.02, 0.005]
        let prepared = TinyASRDictationEngine.preparePCMForRecognition(quiet)
        XCTAssertEqual(prepared.peak, 0.02, accuracy: 0.0001)
        XCTAssertEqual(prepared.gain, 25.0, accuracy: 0.01)
        XCTAssertEqual(prepared.samples[2], -0.5, accuracy: 0.001)

        // Normal-level speech (peak >= 0.35) is left unscaled
        let normal: [Float] = [0.0, 0.5, -0.4]
        let preparedNormal = TinyASRDictationEngine.preparePCMForRecognition(normal)
        XCTAssertEqual(preparedNormal.gain, 1.0, accuracy: 0.0001)
        XCTAssertEqual(preparedNormal.samples, normal)
    }

    func testTinyASRModelDiscoveryAndDeletion() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TinyASRTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let engine = TinyASRDictationEngine(modelsDirectory: tmpDir)
        XCTAssertFalse(engine.hasAvailableModel)
        XCTAssertEqual(engine.state, .notReady)

        // Truncated VAD (< 100 KB) + valid pack should remain .notReady
        let vadURL = tmpDir.appendingPathComponent(TinyASRDictationEngine.vadFilename)
        let packURL = tmpDir.appendingPathComponent("en-ru-uk.tzf")
        try Data(repeating: 0xAB, count: 1024).write(to: vadURL)
        try Data(repeating: 0xCD, count: 1_100_000).write(to: packURL)
        XCTAssertFalse(engine.refreshDiscoveredModel())
        XCTAssertEqual(engine.state, .notReady)

        // Valid VAD (>= 100 KB) + valid pack -> .ready
        try Data(repeating: 0xAB, count: 120_000).write(to: vadURL)
        XCTAssertTrue(engine.refreshDiscoveredModel())
        XCTAssertEqual(engine.state, .ready)
        XCTAssertGreaterThan(engine.downloadedModelsSizeBytes, 1_100_000)

        // Missing pack detection when adding a new layout language
        XCTAssertEqual(engine.missingPacks(forLanguageCodes: ["en", "ru"]), [])
        XCTAssertEqual(engine.missingPacks(forLanguageCodes: ["en", "ru", "de"]), ["fr-de"])

        // Unload resets state cleanly
        engine.unload()
        XCTAssertEqual(engine.state, .ready)

        engine.deleteDownloadedModels()
        XCTAssertFalse(engine.hasAvailableModel)
        XCTAssertEqual(engine.state, .notReady)
    }

    func testTinyASRNormalizeLanguageCode() {
        XCTAssertEqual(TinyASRDictationEngine.normalizeLanguageCode("en-US"), "en")
        XCTAssertEqual(TinyASRDictationEngine.normalizeLanguageCode("ru_RU"), "ru")
        XCTAssertEqual(TinyASRDictationEngine.normalizeLanguageCode("ua"), "uk")
        XCTAssertEqual(TinyASRDictationEngine.normalizeLanguageCode("uk-UA"), "uk")
    }

    func testTinyASRGunzipRoundTripSizeCapAndCorruption() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TinyASRGzipTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let payload = Data(repeating: 0x41, count: 4096) + Data("TinyASR test payload".utf8)
        let gzURL = tmpDir.appendingPathComponent("sample.bin.gz")
        let outURL = tmpDir.appendingPathComponent("sample.bin")

        // Write valid gzip stream via zlib
        guard let gz = gzopen(gzURL.path, "wb") else {
            XCTFail("Failed to open gzip output")
            return
        }
        payload.withUnsafeBytes { raw in
            _ = gzwrite(gz, raw.baseAddress, UInt32(raw.count))
        }
        XCTAssertEqual(gzclose(gz), Z_OK)

        // Round-trip succeeds
        try TinyASRDictationEngine.gunzipFile(from: gzURL, to: outURL)
        XCTAssertEqual(try Data(contentsOf: outURL), payload)

        // Exceeding maxBytes cap throws
        let cappedOut = tmpDir.appendingPathComponent("capped.bin")
        XCTAssertThrowsError(try TinyASRDictationEngine.gunzipFile(from: gzURL, to: cappedOut, maxBytes: 1024))

        // Truncated gzip stream throws
        let fullGz = try Data(contentsOf: gzURL)
        let truncatedURL = tmpDir.appendingPathComponent("truncated.bin.gz")
        try fullGz.prefix(max(1, fullGz.count - 6)).write(to: truncatedURL)
        let truncOut = tmpDir.appendingPathComponent("truncated.bin")
        XCTAssertThrowsError(try TinyASRDictationEngine.gunzipFile(from: truncatedURL, to: truncOut))
    }

    func testDictationNotchGeometryResolution() {
        let screenFrame = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let leftArea = NSRect(x: 0, y: 948, width: 656, height: 34)
        let rightArea = NSRect(x: 856, y: 948, width: 656, height: 34)

        let notch = DictationNotchGeometry.resolve(
            screenFrame: screenFrame,
            safeAreaTop: 34,
            auxiliaryTopLeft: leftArea,
            auxiliaryTopRight: rightArea
        )
        XCTAssertEqual(
            notch,
            DictationNotchGeometry(originX: 656, width: 200, height: 34, screenTopY: 982)
        )

        XCTAssertNil(
            DictationNotchGeometry.resolve(
                screenFrame: screenFrame,
                safeAreaTop: 0,
                auxiliaryTopLeft: leftArea,
                auxiliaryTopRight: rightArea
            )
        )
        XCTAssertNil(
            DictationNotchGeometry.resolve(
                screenFrame: screenFrame,
                safeAreaTop: 34,
                auxiliaryTopLeft: nil,
                auxiliaryTopRight: rightArea
            )
        )
        // Too narrow (<= 40) or too wide (>= 50% of screen width)
        XCTAssertNil(
            DictationNotchGeometry.resolve(
                screenFrame: screenFrame,
                safeAreaTop: 34,
                auxiliaryTopLeft: NSRect(x: 0, y: 948, width: 736, height: 34),
                auxiliaryTopRight: NSRect(x: 776, y: 948, width: 736, height: 34)
            )
        )
        XCTAssertNil(
            DictationNotchGeometry.resolve(
                screenFrame: screenFrame,
                safeAreaTop: 34,
                auxiliaryTopLeft: NSRect(x: 0, y: 948, width: 300, height: 34),
                auxiliaryTopRight: NSRect(x: 1212, y: 948, width: 300, height: 34)
            )
        )
        // Fractional safeAreaTop rounds up to whole points to match AppKit NSPanel frame snapping
        let fractionalNotch = DictationNotchGeometry.resolve(
            screenFrame: screenFrame,
            safeAreaTop: 27.5,
            auxiliaryTopLeft: leftArea,
            auxiliaryTopRight: rightArea
        )
        XCTAssertEqual(fractionalNotch?.height, 28)
    }

    func testDictationOverlayLayoutNotchAndFloating() {
        let visibleFrame = NSRect(x: 0, y: 0, width: 1512, height: 948)
        let notch = DictationNotchGeometry(originX: 656, width: 200, height: 34, screenTopY: 982)

        let notchWave = DictationOverlayLayout.compute(mode: .wave, visibleFrame: visibleFrame, notch: notch)
        XCTAssertTrue(notchWave.isNotchAttached)
        XCTAssertEqual(notchWave.panelFrame, NSRect(x: 656, y: 918, width: 200, height: 64))
        XCTAssertEqual(notchWave.activeAreaHeight, 30)
        XCTAssertEqual(notchWave.cornerRadius, 14)
        XCTAssertEqual(notchWave.slideOffset, 30)

        let notchMessage = DictationOverlayLayout.compute(mode: .message, visibleFrame: visibleFrame, notch: notch)
        XCTAssertTrue(notchMessage.isNotchAttached)
        XCTAssertEqual(notchMessage.panelFrame, NSRect(x: 606, y: 914, width: 300, height: 68))
        XCTAssertEqual(notchMessage.activeAreaHeight, 34)
        XCTAssertEqual(notchMessage.cornerRadius, 14)

        let floatingWave = DictationOverlayLayout.compute(mode: .wave, visibleFrame: visibleFrame, notch: nil)
        XCTAssertFalse(floatingWave.isNotchAttached)
        XCTAssertEqual(floatingWave.panelFrame.size, NSSize(width: 112, height: 28))
        XCTAssertEqual(floatingWave.panelFrame.maxY, visibleFrame.maxY - 10)
        XCTAssertEqual(floatingWave.cornerRadius, 14)
        XCTAssertEqual(floatingWave.slideOffset, 0)

        let floatingMessage = DictationOverlayLayout.compute(mode: .message, visibleFrame: visibleFrame, notch: nil)
        XCTAssertFalse(floatingMessage.isNotchAttached)
        XCTAssertEqual(floatingMessage.panelFrame.size, NSSize(width: 340, height: 42))
        XCTAssertEqual(floatingMessage.panelFrame.maxY, visibleFrame.maxY - 10)
        XCTAssertEqual(floatingMessage.cornerRadius, 21)

        let forcedFloating = DictationOverlayLayout.compute(
            mode: .wave,
            visibleFrame: visibleFrame,
            notch: notch,
            style: .floating
        )
        XCTAssertFalse(forcedFloating.isNotchAttached)
        XCTAssertEqual(forcedFloating.panelFrame.size, NSSize(width: 112, height: 28))
        XCTAssertEqual(forcedFloating.panelFrame.maxY, visibleFrame.maxY - 10)
    }

    func testDictationSoundPresetsHaveDistinctStartAndStopSources() {
        for preset in DictationSoundPreset.allCases {
            let start = preset.soundSource(isStart: true)
            let stop = preset.soundSource(isStart: false)
            XCTAssertTrue(
                start.bundleResource != stop.bundleResource || start.filePath != stop.filePath || start.named != stop.named,
                "Expected distinct start and stop sources for \(preset.rawValue)"
            )
            if let resource = start.bundleResource {
                XCTAssertNotNil(
                    Bundle.main.url(forResource: resource, withExtension: "wav", subdirectory: "Sounds"),
                    "Missing bundled start WAV \(resource).wav for \(preset.rawValue)"
                )
            }
            if let resource = stop.bundleResource {
                XCTAssertNotNil(
                    Bundle.main.url(forResource: resource, withExtension: "wav", subdirectory: "Sounds"),
                    "Missing bundled stop WAV \(resource).wav for \(preset.rawValue)"
                )
            }
            XCTAssertNotNil(preset.loadSound(isStart: true), "Missing start sound for \(preset.rawValue)")
            XCTAssertNotNil(preset.loadSound(isStart: false), "Missing stop sound for \(preset.rawValue)")
        }
    }

    func testDictationOverlayPanelRendersWithoutBorder() {
        let overlay = DictationOverlayPanel()
        overlay.showListening()
        defer { overlay.hide() }

        guard let panel = overlay.panel, let layout = overlay.currentLayout else {
            XCTFail("Expected dictation overlay panel and layout to be created")
            return
        }
        XCTAssertEqual(panel.frame.size.width, layout.panelFrame.size.width, accuracy: 1.0)
        XCTAssertEqual(panel.frame.size.height, layout.panelFrame.size.height, accuracy: 1.0)
        guard let surfaceView = panel.contentView?.subviews.first else {
            XCTFail("Expected surface subview in dictation overlay panel")
            return
        }
        XCTAssertEqual(surfaceView.layer?.borderWidth, 0)
        XCTAssertEqual(surfaceView.layer?.backgroundColor, NSColor.black.cgColor)
        XCTAssertEqual(surfaceView.layer?.cornerRadius, layout.cornerRadius)
    }

    func testSoundVolumeClamping() {
        XCTAssertEqual(SettingsManager.clampedSoundVolume(-0.5), 0.0)
        XCTAssertEqual(SettingsManager.clampedSoundVolume(0.0), 0.0)
        XCTAssertEqual(SettingsManager.clampedSoundVolume(0.65), 0.65, accuracy: 0.0001)
        XCTAssertEqual(SettingsManager.clampedSoundVolume(1.5), 1.0)
    }
}
