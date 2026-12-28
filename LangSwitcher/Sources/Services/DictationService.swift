import Foundation
import AppKit
import AVFoundation
import Speech

// MARK: - Dictation Activation Mode

enum DictationActivationMode: String, CaseIterable, Identifiable, Codable {
    case holdToTalk = "holdToTalk"
    case toggle = "toggle"

    var id: String { rawValue }

    @MainActor var displayName: String {
        let l10n = LocalizationManager.shared
        switch self {
        case .holdToTalk: return l10n.t("dictation.activation.holdToTalk")
        case .toggle: return l10n.t("dictation.activation.toggle")
        }
    }
}

// MARK: - Dictation Punctuation Guard

enum DictationPunctuationGuard {
    /// Validates and cleans an LLM-polished transcript.
    /// Allows punctuation, capitalization, splitting glued words, and minor ASR ending fixes,
    /// while rejecting assistant commentary, answered questions, or hallucinated rewrites.
    static func sanitize(original: String, candidate: String) -> String? {
        let origTrimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !origTrimmed.isEmpty else { return nil }

        var cleaned = candidate
            .replacingOccurrences(of: "<think>[\\s\\S]*?</think>", with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<\\|thought>[\\s\\S]*?<thought\\|>", with: "", options: [.regularExpression, .caseInsensitive])
        cleaned = AIInferenceEngine.strippingGeneratedMarkup(cleaned)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip common surrounding quotes only when the original transcript did not have them.
        let pairs: [(String, String)] = [("\"", "\""), ("«", "»"), ("“", "”")]
        for (open, close) in pairs {
            if cleaned.hasPrefix(open) && cleaned.hasSuffix(close) &&
                cleaned.count > open.count + close.count &&
                !origTrimmed.hasPrefix(open) && !origTrimmed.hasSuffix(close) {
                cleaned = String(cleaned.dropFirst(open.count).dropLast(close.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Collapse accidental newlines into spaces if the user spoke a single block.
        cleaned = cleaned.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        // Reject chatty assistant preambles if the original did not start with them.
        let lowerCleaned = cleaned.lowercased()
        let lowerOrig = origTrimmed.lowercased()
        let bannedPrefixes = [
            "вот исправленный", "исправленный текст:", "готовый текст:",
            "here is the", "corrected text:", "polished text:"
        ]
        for prefix in bannedPrefixes {
            if lowerCleaned.hasPrefix(prefix) && !lowerOrig.hasPrefix(prefix) {
                return nil
            }
        }

        let origStream = normalizedLetterStream(in: origTrimmed)
        let candStream = normalizedLetterStream(in: cleaned)
        guard !origStream.isEmpty, !candStream.isEmpty else { return nil }

        let lengthRatio = Double(candStream.count) / Double(origStream.count)
        guard lengthRatio >= 0.72 && lengthRatio <= 1.28 else { return nil }

        if origStream == candStream {
            return cleaned
        }

        let similarity = bigramDiceSimilarity(origStream, candStream)
        guard similarity >= 0.75 else { return nil }

        return cleaned
    }

    private static func normalizedLetterStream(in text: String) -> [Character] {
        var chars: [Character] = []
        chars.reserveCapacity(text.count)
        for ch in text.lowercased() {
            let folded: Character = (ch == "ё") ? "е" : ch
            if folded.isLetter || folded.isNumber {
                chars.append(folded)
            }
        }
        return chars
    }

    private static func bigramDiceSimilarity(_ a: [Character], _ b: [Character]) -> Double {
        guard a.count >= 2, b.count >= 2 else {
            return a == b ? 1.0 : 0.0
        }
        var countsA: [String: Int] = [:]
        countsA.reserveCapacity(a.count)
        for i in 0..<(a.count - 1) {
            let key = String([a[i], a[i + 1]])
            countsA[key, default: 0] += 1
        }
        var intersection = 0
        for i in 0..<(b.count - 1) {
            let key = String([b[i], b[i + 1]])
            if let remaining = countsA[key], remaining > 0 {
                intersection += 1
                countsA[key] = remaining - 1
            }
        }
        return (2.0 * Double(intersection)) / Double((a.count - 1) + (b.count - 1))
    }
}

// MARK: - Dictation Candidate Selector

struct DictationRecognitionCandidate: Equatable {
    let localeID: String
    let transcript: String
    let averageConfidence: Float
    let validWordRatio: Double
    let validWordCount: Int
    let scriptMatchRatio: Double
    let commonWordRatio: Double
    let commonWordCount: Int

    init(
        localeID: String,
        transcript: String,
        averageConfidence: Float,
        validWordRatio: Double,
        validWordCount: Int,
        scriptMatchRatio: Double = 1.0,
        commonWordRatio: Double = 0.0,
        commonWordCount: Int = 0
    ) {
        self.localeID = localeID
        self.transcript = transcript
        self.averageConfidence = averageConfidence
        self.validWordRatio = validWordRatio
        self.validWordCount = validWordCount
        self.scriptMatchRatio = scriptMatchRatio
        self.commonWordRatio = commonWordRatio
        self.commonWordCount = commonWordCount
    }
}

struct DictationCandidateQuality: Equatable {
    let validWordRatio: Double
    let validWordCount: Int
    let scriptMatchRatio: Double
    let commonWordRatio: Double
    let commonWordCount: Int
}

enum DictationCandidateSelector {
    private static let commonWordMaxRank = 15_000
    private static let maxEvaluatedWords = 80

    /// Returns true when `LanguageWordlists` has frequency ranks for the given locale.
    static func supportsFrequencyRanking(forLocaleID localeID: String) -> Bool {
        let lang = String(localeID.prefix(2)).lowercased()
        return lang == "ru" || lang == "en"
    }

    /// Maps a keyboard layout language code to an `SFSpeechRecognizer` locale identifier.
    static func localeIdentifier(forLayoutLanguageCode code: String?) -> String {
        switch code?.lowercased() {
        case "ru": return "ru-RU"
        case "uk", "ua": return "uk-UA"
        case "de": return "de-DE"
        case "fr": return "fr-FR"
        case "es": return "es-ES"
        case "pl": return "pl-PL"
        default: return "en-US"
        }
    }

    /// Resolves unique speech recognizer locales from the user's enabled system keyboard layouts.
    /// Falls back to Russian + English if no layouts are configured.
    static func resolvedLocaleIdentifiers(from layoutLanguageCodes: [String], maxCount: Int = 3) -> [String] {
        var locales: [String] = []
        for code in layoutLanguageCodes {
            let locale = localeIdentifier(forLayoutLanguageCode: code)
            if !locales.contains(locale) {
                locales.append(locale)
            }
            if locales.count >= maxCount {
                break
            }
        }
        return locales.isEmpty ? ["ru-RU", "en-US"] : locales
    }

    /// Picks the highest-scoring transcription across parallel language recognizers.
    /// Frequency-list signals are applied only when every candidate locale has a frequency table,
    /// avoiding artificial bias against languages such as German, French, Spanish, or Ukrainian.
    static func pickBest(from candidates: [DictationRecognitionCandidate]) -> DictationRecognitionCandidate? {
        let nonEmpty = candidates.filter {
            !$0.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !nonEmpty.isEmpty else { return nil }
        if nonEmpty.count == 1 { return nonEmpty[0] }

        let includeCommonWords = nonEmpty.allSatisfy { supportsFrequencyRanking(forLocaleID: $0.localeID) }
        return nonEmpty.max { lhs, rhs in
            score(for: lhs, includeCommonWords: includeCommonWords) < score(for: rhs, includeCommonWords: includeCommonWords)
        }
    }

    static func score(for candidate: DictationRecognitionCandidate, includeCommonWords: Bool = true) -> Double {
        let confidencePart = Double(max(0, candidate.averageConfidence)) * 2.0
        let validityPart = candidate.validWordRatio * 1.4
        let countPart = min(1.8, Double(candidate.validWordCount) * 0.15)
        let commonPart = includeCommonWords
            ? (candidate.commonWordRatio * 1.2 + min(1.2, Double(candidate.commonWordCount) * 0.12))
            : 0.0
        let scriptPenalty = candidate.scriptMatchRatio < 0.5 ? (0.5 - candidate.scriptMatchRatio) * 2.0 : 0.0
        return confidencePart + validityPart + countPart + commonPart - scriptPenalty
    }

    /// Computes script match ratio, spell-check validity, and wordlist frequency signals for a candidate transcript.
    /// Validity and frequency ratios are evaluated against in-script words so an occasional foreign-script tail
    /// does not unfairly discard an otherwise valid transcript.
    /// Evaluation is capped to the first `maxEvaluatedWords` words to keep `@MainActor` latency bounded on long dictations.
    @MainActor
    static func evaluateCandidateQuality(transcript: String, localeID: String) -> DictationCandidateQuality {
        let lang = String(localeID.prefix(2)).lowercased()
        let wordlistLang = LanguageWordlists.language(forCode: lang)
        let words = transcript
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count >= 2 }
            .prefix(maxEvaluatedWords)
        guard !words.isEmpty else {
            return DictationCandidateQuality(
                validWordRatio: 0,
                validWordCount: 0,
                scriptMatchRatio: 0,
                commonWordRatio: 0,
                commonWordCount: 0
            )
        }

        var inScriptCount = 0
        var valid = 0
        var common = 0
        for word in words {
            guard SpellCheckService.shared.matchesExpectedScript(word: word, language: lang) else {
                continue
            }
            inScriptCount += 1
            if SpellCheckService.shared.isValidWord(word, language: lang) {
                valid += 1
            }
            if let wordlistLang,
               let rank = LanguageWordlists.rank(of: word, in: wordlistLang),
               rank < commonWordMaxRank {
                common += 1
            }
        }

        let scriptRatio = Double(inScriptCount) / Double(words.count)
        guard inScriptCount > 0 else {
            return DictationCandidateQuality(
                validWordRatio: 0,
                validWordCount: 0,
                scriptMatchRatio: 0,
                commonWordRatio: 0,
                commonWordCount: 0
            )
        }

        return DictationCandidateQuality(
            validWordRatio: Double(valid) / Double(inScriptCount),
            validWordCount: valid,
            scriptMatchRatio: scriptRatio,
            commonWordRatio: Double(common) / Double(inScriptCount),
            commonWordCount: common
        )
    }
}

// MARK: - Dictation Text Formatter

enum DictationTextFormatter {
    private static let openingDelimiters: Set<Character> = ["(", "[", "{", "«", "“", "‘", "/"]
    private static let attachingLeadingPunctuation: Set<Character> = [
        ".", ",", "!", "?", ":", ";", "…", ")", "]", "}", "»", "”", "’"
    ]
    private static let sentenceEnders: Set<Character> = [".", "!", "?", "…"]
    private static let terminalPunctuation: Set<Character> = [
        ".", "!", "?", "…", ":", ";", ",", "-", "–", "—"
    ]

    /// Determines whether a leading space should be prepended before inserting `insertion`
    /// so consecutive dictations or dictating after existing text never glue words together.
    static func needsLeadingSpace(
        beforeCaret: String?,
        insertion: String,
        fallbackContinuedAfterNonWhitespace: Bool = false
    ) -> Bool {
        guard let first = insertion.first else { return false }
        if first.isWhitespace || attachingLeadingPunctuation.contains(first) {
            return false
        }
        guard let beforeCaret else {
            return fallbackContinuedAfterNonWhitespace
        }
        guard let last = beforeCaret.last else {
            return false
        }
        if last.isWhitespace || openingDelimiters.contains(last) {
            return false
        }
        return true
    }

    /// Determines whether the insertion starts a new sentence based on text before the caret.
    static func isStartingNewSentence(
        beforeCaret: String?,
        fallbackEndedSentence: Bool = true
    ) -> Bool {
        guard let beforeCaret else {
            return fallbackEndedSentence
        }
        var trimmedRight = beforeCaret[...]
        while let last = trimmedRight.last, last == " " || last == "\t" || last == "\u{00A0}" {
            trimmedRight = trimmedRight.dropLast()
        }
        guard let last = trimmedRight.last else {
            return true
        }
        if last == "\n" || last == "\r" || sentenceEnders.contains(last) {
            return true
        }
        return false
    }

    /// Deterministic post-processing for a completed dictation transcript.
    /// Fixes glued ASR sentence boundaries, ensures sentence-start capitalization,
    /// and guarantees a trailing period on multi-word utterances that lack terminal punctuation.
    static func finalizeTranscript(_ text: String, isNewSentence: Bool) -> String {
        var result = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }

        // Split glued sentence boundaries common in SFSpeechRecognizer (e.g. "ставишь?Ты", "привет.Как", "сейчасПочему").
        result = result.replacingOccurrences(
            of: "(?<=[\\p{L}\\p{N}])([?!])(?=[\\p{L}])",
            with: "$1 ",
            options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "(?<=[\\p{L}\\p{N}])\\.(?=[А-ЯЁ])",
            with: ". ",
            options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "(?<=[а-яё])(?=[А-ЯЁ])",
            with: " ",
            options: .regularExpression
        )

        if isNewSentence, let first = result.first, first.isLetter && first.isLowercase {
            result = first.uppercased() + result.dropFirst()
        }

        let words = result
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        if words.count >= 2, let last = result.last, !terminalPunctuation.contains(last) {
            if last.isLetter || last.isNumber || last == "»" || last == "”" || last == "\"" || last == ")" {
                result.append(".")
            }
        }

        return result
    }
}

// MARK: - Dictation Delta Helper

enum DictationDelta {
    /// Computes a safe delta to transform `previous` into `updated` without ever deleting
    /// pre-existing user text. Backspaces are only emitted when `verifiedBeforeCaret`
    /// confirms the exact `previous` tail is present at the cursor.
    static func diff(
        from previous: String,
        to updated: String,
        verifiedBeforeCaret: String? = nil
    ) -> (backspaceCount: Int, insertion: String) {
        if previous == updated || updated.isEmpty {
            return (0, "")
        }
        if previous.isEmpty {
            return (0, updated)
        }

        let prevChars = Array(previous)
        let nextChars = Array(updated)
        var common = 0
        let limit = min(prevChars.count, nextChars.count)
        while common < limit && prevChars[common] == nextChars[common] {
            common += 1
        }

        let backspaceCount = prevChars.count - common
        let insertion = String(nextChars[common...])

        // Pure append: safe in all editors without AX verification.
        if backspaceCount == 0 {
            return (0, insertion)
        }

        // Case-insensitive prefix match (e.g. "привет как" -> "Привет как дела"):
        // if we cannot verify the exact tail in AX, append only the new suffix instead of backspacing.
        if updated.lowercased().hasPrefix(previous.lowercased()),
           verifiedBeforeCaret?.hasSuffix(previous) != true {
            guard nextChars.count >= prevChars.count else {
                return (0, "")
            }
            let suffix = String(nextChars[prevChars.count...])
            return (0, suffix)
        }

        // Only allow backspaces if AX confirms our previously inserted phrase (or its trailing window)
        // is actually right before the caret, so moving the cursor cannot delete unrelated text.
        let verificationSuffix = previous.count > 180 ? String(previous.suffix(180)) : previous
        if let beforeCaret = verifiedBeforeCaret, beforeCaret.hasSuffix(verificationSuffix) {
            return (backspaceCount, insertion)
        }

        // Unverified punctuation/case revision (common in Electron/Chrome/terminals where AX context is nil):
        // append only the new words beyond the already-inserted normalized word prefix to avoid freezing.
        let appended = unverifiedAppendSuffix(from: previous, to: updated)
        if !appended.isEmpty {
            return (0, appended)
        }

        // Unverified shrink/rewrite: never send blind backspaces that could delete user's existing text.
        return (0, "")
    }

    private struct WordToken {
        let normalized: String
        let endIndex: String.Index
    }

    private static func wordTokens(in text: String) -> [WordToken] {
        var tokens: [WordToken] = []
        var currentStart: String.Index?
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if ch.isLetter || ch.isNumber {
                if currentStart == nil {
                    currentStart = idx
                }
            } else if let start = currentStart {
                tokens.append(WordToken(normalized: text[start..<idx].lowercased(), endIndex: idx))
                currentStart = nil
            }
            idx = text.index(after: idx)
        }
        if let start = currentStart {
            tokens.append(WordToken(normalized: text[start..<text.endIndex].lowercased(), endIndex: text.endIndex))
        }
        return tokens
    }

    private static func unverifiedAppendSuffix(from previous: String, to updated: String) -> String {
        let prevWords = wordTokens(in: previous)
        guard !prevWords.isEmpty else { return "" }
        let updatedWords = wordTokens(in: updated)
        guard updatedWords.count > prevWords.count else { return "" }
        for i in 0..<prevWords.count {
            if prevWords[i].normalized != updatedWords[i].normalized {
                return ""
            }
        }
        var suffix = String(updated[updatedWords[prevWords.count - 1].endIndex...])
        if previous.hasSuffix(" ") && suffix.hasPrefix(" ") {
            suffix.removeFirst()
        }
        return suffix
    }
}

// MARK: - Dictation Service

@MainActor
final class DictationService {
    static let shared = DictationService()

    enum State: Equatable {
        case idle
        case starting
        case listening(localeID: String)
        case finalizing
    }

    private(set) var state: State = .idle
    var isActive: Bool { state != .idle }

    private final class RecognitionStream {
        let localeID: String
        let recognizer: SFSpeechRecognizer
        let request: SFSpeechAudioBufferRecognitionRequest
        var task: SFSpeechRecognitionTask?
        var transcript: String = ""
        var averageConfidence: Float = 0
        var isFinal: Bool = false
        var didFail: Bool = false

        init(localeID: String, recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest) {
            self.localeID = localeID
            self.recognizer = recognizer
            self.request = request
        }

        var isDone: Bool { isFinal || didFail }
    }

    private struct LastCommittedSession {
        let bundleID: String?
        let endedWithWhitespace: Bool
        let endedSentence: Bool
    }

    private var audioEngine: AVAudioEngine?
    private var audioConfigObserver: NSObjectProtocol?
    private var escapeGlobalMonitor: Any?
    private var escapeLocalMonitor: Any?
    private var continuationInvalidationGlobalMonitor: Any?
    private var continuationInvalidationLocalMonitor: Any?
    private var lastCommittedSession: LastCommittedSession?
    private var streams: [RecognitionStream] = []
    private let whisperAccumulator = WhisperAudioAccumulator()
    private var isUsingWhisperSession = false
    private var isUsingSpeechAnalyzerSession = false
    private var whisperTask: Task<Void, Never>?

    private var latestTranscript: String = ""
    private var insertedTranscript: String = ""
    private var isApplyingDelta = false
    private var didReceiveFinalResult = false
    private var isLiveTypingSession = false
    private var isPolishingWithAI = false
    private var didPolishWithAI = false
    private var didResolveSessionContext = false
    private var sessionBeforeCaret: String?
    private var sessionHasResolvedBeforeCaret = false
    private var sessionFallbackContinuedAfterNonWhitespace = false
    private var sessionFallbackEndedSentence = true
    private var sessionLeadingSpace: String = ""
    private var activeLocaleID: String = "en-US"
    private var sessionGeneration: UInt64 = 0
    private var finalizeWorkItem: DispatchWorkItem?
    private var polishTask: Task<Void, Never>?
    private var polishTimeoutWorkItem: DispatchWorkItem?
    private var pendingAccessibilityService: AccessibilityService?

    private let overlayPanel = DictationOverlayPanel()

    init() {}

    func toggle(accessibilityService: AccessibilityService) {
        switch state {
        case .idle:
            start(accessibilityService: accessibilityService)
        case .starting:
            cancel()
        case .listening:
            stopAndInsert(accessibilityService: accessibilityService)
        case .finalizing:
            break
        }
    }

    func startDictation(accessibilityService: AccessibilityService) {
        guard state == .idle else { return }
        start(accessibilityService: accessibilityService)
    }

    func stopDictation(accessibilityService: AccessibilityService) {
        switch state {
        case .starting:
            cancel()
        case .listening:
            stopAndInsert(accessibilityService: accessibilityService)
        case .idle, .finalizing:
            break
        }
    }

    static func shouldFlushDuringListening(liveTyping: Bool) -> Bool {
        liveTyping
    }

    static func shouldAttemptAIPunctuation(
        isFinalizing: Bool,
        didReceiveFinalResult: Bool,
        liveTyping: Bool,
        didPolishWithAI: Bool,
        insertedTranscript: String,
        aiPunctuationEnabled: Bool,
        isAIAllowed: Bool,
        latestTranscript: String
    ) -> Bool {
        isFinalizing &&
            didReceiveFinalResult &&
            !liveTyping &&
            !didPolishWithAI &&
            insertedTranscript.isEmpty &&
            aiPunctuationEnabled &&
            isAIAllowed &&
            !latestTranscript.isEmpty
    }

    func cancel() {
        sessionGeneration &+= 1
        finalizeWorkItem?.cancel()
        finalizeWorkItem = nil
        polishTimeoutWorkItem?.cancel()
        polishTimeoutWorkItem = nil
        polishTask?.cancel()
        polishTask = nil
        whisperTask?.cancel()
        whisperTask = nil
        whisperAccumulator.reset()
        isUsingWhisperSession = false
        isUsingSpeechAnalyzerSession = false
        teardownAudioAndRecognition()
        latestTranscript = ""
        insertedTranscript = ""
        isApplyingDelta = false
        didReceiveFinalResult = false
        isLiveTypingSession = false
        isPolishingWithAI = false
        didPolishWithAI = false
        didResolveSessionContext = false
        sessionBeforeCaret = nil
        sessionHasResolvedBeforeCaret = false
        sessionFallbackContinuedAfterNonWhitespace = false
        sessionFallbackEndedSentence = true
        sessionLeadingSpace = ""
        pendingAccessibilityService = nil
        state = .idle
        overlayPanel.hide()
    }

    // MARK: - Start / Stop

    private func start(accessibilityService: AccessibilityService) {
        sessionGeneration &+= 1
        let generation = sessionGeneration
        state = .starting
        let mode = SettingsManager.shared.dictationEngineMode
        let useWhisper = mode.isWhisper && WhisperDictationEngine.shared.hasAvailableModel
        let useSpeechAnalyzer: Bool
        if !useWhisper, mode == .appleSpeechAnalyzer, #available(macOS 26.0, *), SpeechAnalyzerDictationEngine.isAvailable {
            useSpeechAnalyzer = true
        } else {
            useSpeechAnalyzer = false
        }
        let needsSpeechPermission = !useWhisper && !useSpeechAnalyzer
        requestPermissionsIfNeeded(requireSpeechRecognition: needsSpeechPermission) { [weak self] granted in
            guard let self, self.sessionGeneration == generation else { return }
            guard granted else {
                NSLog("[LangSwitcher] Dictation: microphone or speech recognition permission denied")
                self.state = .idle
                self.overlayPanel.showTemporaryMessage(LocalizationManager.shared.t("dictation.permissionDenied"))
                return
            }
            self.beginListening(accessibilityService: accessibilityService, generation: generation)
        }
    }

    private func beginListening(accessibilityService: AccessibilityService, generation: UInt64) {
        guard state == .starting, self.sessionGeneration == generation else { return }

        teardownAudioAndRecognition()
        whisperAccumulator.reset()

        let mode = SettingsManager.shared.dictationEngineMode
        let useWhisper = mode.isWhisper && WhisperDictationEngine.shared.hasAvailableModel
        let useSpeechAnalyzer: Bool
        if !useWhisper, mode == .appleSpeechAnalyzer, #available(macOS 26.0, *), SpeechAnalyzerDictationEngine.isAvailable {
            useSpeechAnalyzer = true
        } else {
            useSpeechAnalyzer = false
        }
        let recordsPCMBuffer = useWhisper || useSpeechAnalyzer
        var createdStreams: [RecognitionStream] = []

        if !recordsPCMBuffer {
            // Fallback when no local Whisper model is available: single non-conflicting SFSpeechRecognizer stream
            // so macOS speechd does not throttle parallel on-device recognition tasks.
            let currentLayoutLang = KeyboardLayoutDetector.getCurrentLayout()?.languageCode
            let fallbackLocale = DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: currentLayoutLang)
            if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: fallbackLocale)),
               recognizer.isAvailable {
                let request = SFSpeechAudioBufferRecognitionRequest()
                request.shouldReportPartialResults = true
                if #available(macOS 13.0, *) {
                    request.addsPunctuation = true
                }
                if recognizer.supportsOnDeviceRecognition {
                    request.requiresOnDeviceRecognition = true
                }
                createdStreams.append(RecognitionStream(localeID: fallbackLocale, recognizer: recognizer, request: request))
            } else {
                NSLog("[LangSwitcher] Dictation: no available SFSpeechRecognizer for fallback locale '\(fallbackLocale)'")
                teardownAudioAndRecognition()
                state = .idle
                overlayPanel.showTemporaryMessage(LocalizationManager.shared.t("dictation.unavailable"))
                return
            }
        }

        let requestsToFeed = createdStreams.map(\.request)
        let accumulator = self.whisperAccumulator
        let engine = AVAudioEngine()
        self.audioEngine = engine
        var formatValid = false
        var setupError: NSError?
        let setupSucceeded = LSRunCatchingObjCException({
            let inputNode = engine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)
            guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
                return
            }
            formatValid = true
            inputNode.removeTap(onBus: 0)
            // Pass format: nil so AVAudioEngine matches the active hardware input format after sleep/device switches.
            var lastMeterDispatch: CFAbsoluteTime = 0
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
                if recordsPCMBuffer {
                    accumulator.append(buffer: buffer)
                } else {
                    for req in requestsToFeed {
                        req.append(buffer)
                    }
                }
                let now = CFAbsoluteTimeGetCurrent()
                if now - lastMeterDispatch >= 0.025 {
                    lastMeterDispatch = now
                    let audioMetrics = DictationAudioMeter.metrics(from: buffer)
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionGeneration == generation, case .listening = self.state else { return }
                        self.overlayPanel.updateAudioMetrics(audioMetrics)
                    }
                }
            }
            engine.prepare()
        }, &setupError)

        guard setupSucceeded else {
            NSLog("[LangSwitcher] Dictation: audio tap setup threw ObjC exception: \(setupError?.localizedDescription ?? "unknown")")
            teardownAudioAndRecognition()
            state = .idle
            overlayPanel.showTemporaryMessage(LocalizationManager.shared.t("dictation.unavailable"))
            return
        }

        guard formatValid else {
            NSLog("[LangSwitcher] Dictation: invalid audio input format")
            teardownAudioAndRecognition()
            state = .idle
            overlayPanel.showTemporaryMessage(LocalizationManager.shared.t("dictation.unavailable"))
            return
        }

        var startObjCError: NSError?
        var startSwiftError: Error?
        let startSucceeded = LSRunCatchingObjCException({
            do {
                try engine.start()
            } catch {
                startSwiftError = error
            }
        }, &startObjCError)

        if !startSucceeded || startSwiftError != nil {
            let reason = startObjCError?.localizedDescription ?? startSwiftError?.localizedDescription ?? "unknown"
            NSLog("[LangSwitcher] Dictation: failed to start AVAudioEngine: \(reason)")
            teardownAudioAndRecognition()
            state = .idle
            overlayPanel.showTemporaryMessage(LocalizationManager.shared.t("dictation.unavailable"))
            return
        }

        let sessionGen = self.sessionGeneration
        audioConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.sessionGeneration == sessionGen else { return }
                guard case .listening = self.state else { return }
                NSLog("[LangSwitcher] Dictation: audio configuration changed during listening")
                self.refreshBestTranscript()
                if !self.latestTranscript.isEmpty, let service = self.pendingAccessibilityService {
                    self.stopAndInsert(accessibilityService: service)
                } else {
                    self.cancel()
                }
            }
        }

        installEscapeMonitors()

        let currentBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let last = lastCommittedSession, last.bundleID == currentBundleID {
            sessionFallbackContinuedAfterNonWhitespace = !last.endedWithWhitespace
            sessionFallbackEndedSentence = last.endedSentence
        } else {
            sessionFallbackContinuedAfterNonWhitespace = false
            sessionFallbackEndedSentence = true
        }
        clearLastCommittedSession()

        self.streams = createdStreams
        self.isUsingWhisperSession = useWhisper
        self.isUsingSpeechAnalyzerSession = useSpeechAnalyzer
        self.latestTranscript = ""
        self.insertedTranscript = ""
        let primaryLocale = recordsPCMBuffer ? "auto" : (createdStreams.first?.localeID ?? "en-US")
        self.isApplyingDelta = false
        self.didReceiveFinalResult = false
        self.isLiveTypingSession = recordsPCMBuffer ? false : SettingsManager.shared.dictationLiveTyping
        self.isPolishingWithAI = false
        self.didPolishWithAI = false
        self.didResolveSessionContext = false
        self.sessionBeforeCaret = nil
        self.sessionHasResolvedBeforeCaret = false
        self.sessionLeadingSpace = ""
        self.activeLocaleID = primaryLocale
        self.pendingAccessibilityService = accessibilityService
        let stateLabel = useWhisper ? "whisper-auto" : (useSpeechAnalyzer ? "speech-analyzer" : createdStreams.map(\.localeID).joined(separator: "+"))
        self.state = .listening(localeID: stateLabel)

        if useWhisper {
            NSLog("[LangSwitcher] Dictation: recording for local Whisper (%@)", WhisperDictationEngine.shared.activeModelName ?? "auto")
            Task { @MainActor in
                _ = await WhisperDictationEngine.shared.ensureLoaded()
            }
        } else if useSpeechAnalyzer {
            NSLog("[LangSwitcher] Dictation: recording for macOS SpeechAnalyzer")
        } else {
            NSLog("[LangSwitcher] Dictation: listening via SFSpeechRecognizer fallback \(createdStreams.map(\.localeID))")
        }
        overlayPanel.showListening()
        playFeedbackSound(isStart: true)

        for stream in createdStreams {
            stream.task = stream.recognizer.recognitionTask(with: stream.request) { [weak self, weak stream] result, error in
                Task { @MainActor [weak self, weak stream] in
                    guard let self, let stream, self.sessionGeneration == sessionGen else { return }
                    if let result {
                        let text = result.bestTranscription.formattedString
                        if !text.isEmpty {
                            stream.transcript = text
                            let confidences = result.bestTranscription.segments
                                .map(\.confidence)
                                .filter { $0 > 0 }
                            if !confidences.isEmpty {
                                stream.averageConfidence = confidences.reduce(0, +) / Float(confidences.count)
                            }
                            if case .listening = self.state,
                               Self.shouldFlushDuringListening(liveTyping: self.isLiveTypingSession) {
                                self.refreshBestTranscript()
                                self.flushPendingTranscript()
                            }
                        }
                        if result.isFinal {
                            stream.isFinal = true
                            self.handleStreamCompleted()
                        }
                    }
                    if let error {
                        NSLog("[LangSwitcher] Dictation[\(stream.localeID)]: recognition error: \(error.localizedDescription)")
                        stream.didFail = true
                        self.handleStreamCompleted()
                    }
                }
            }
        }
    }

    private func refreshBestTranscript() {
        let candidates: [DictationRecognitionCandidate] = streams.map { stream in
            let quality = DictationCandidateSelector.evaluateCandidateQuality(
                transcript: stream.transcript,
                localeID: stream.localeID
            )
            return DictationRecognitionCandidate(
                localeID: stream.localeID,
                transcript: stream.transcript,
                averageConfidence: stream.averageConfidence,
                validWordRatio: quality.validWordRatio,
                validWordCount: quality.validWordCount,
                scriptMatchRatio: quality.scriptMatchRatio,
                commonWordRatio: quality.commonWordRatio,
                commonWordCount: quality.commonWordCount
            )
        }
        if let best = DictationCandidateSelector.pickBest(from: candidates) {
            let includeCommon = candidates.allSatisfy { DictationCandidateSelector.supportsFrequencyRanking(forLocaleID: $0.localeID) }
            let summary = candidates.map { c in
                let s = String(format: "%.2f", DictationCandidateSelector.score(for: c, includeCommonWords: includeCommon))
                let conf = String(format: "%.2f", c.averageConfidence)
                return "\(c.localeID):len=\(c.transcript.count),valid=\(c.validWordCount),conf=\(conf),score=\(s)"
            }.joined(separator: " | ")
            NSLog("[LangSwitcher] Dictation winner=\(best.localeID) [\(summary)]")
            latestTranscript = best.transcript
            activeLocaleID = best.localeID
        }
    }

    private func handleStreamCompleted() {
        guard streams.allSatisfy(\.isDone) else { return }
        refreshBestTranscript()
        didReceiveFinalResult = true

        if state == .finalizing {
            flushPendingTranscript()
        } else if case .listening = state {
            if latestTranscript.isEmpty {
                cancel()
            } else if let service = pendingAccessibilityService {
                stopAndInsert(accessibilityService: service)
            } else {
                cancel()
            }
        }
    }

    private func stopAndInsert(accessibilityService: AccessibilityService) {
        guard case .listening = state else { return }
        state = .finalizing
        pendingAccessibilityService = accessibilityService
        overlayPanel.showTranscribing()

        if let observer = audioConfigObserver {
            NotificationCenter.default.removeObserver(observer)
            audioConfigObserver = nil
        }

        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            var stopError: NSError?
            let ok = LSRunCatchingObjCException({
                engine.inputNode.removeTap(onBus: 0)
            }, &stopError)
            if !ok {
                NSLog("[LangSwitcher] Dictation: removeTap in stopAndInsert threw ObjC exception: \(stopError?.localizedDescription ?? "unknown")")
            }
        }
        if isUsingWhisperSession || isUsingSpeechAnalyzerSession {
            playFeedbackSound(isStart: false)
            let samples = whisperAccumulator.snapshotSamples()
            whisperAccumulator.reset()
            let useWhisper = isUsingWhisperSession
            let enabledLangCodes = SettingsManager.shared.enabledLayouts.map(\.languageCode)
            let localeIDs = DictationCandidateSelector.resolvedLocaleIdentifiers(from: enabledLangCodes)
            let generation = sessionGeneration
            whisperTask?.cancel()
            whisperTask = Task { @MainActor [weak self] in
                let text: String?
                var detectedLocale: String?
                if useWhisper {
                    if let result = await WhisperDictationEngine.shared.transcribe(
                        samples: samples,
                        allowedLanguages: localeIDs
                    ) {
                        text = result.transcript
                        detectedLocale = result.localeID
                    } else {
                        text = nil
                    }
                } else if #available(macOS 26.0, *) {
                    if let result = await SpeechAnalyzerDictationEngine.transcribe(samples16k: samples, localeIdentifiers: localeIDs) {
                        text = result.transcript
                        detectedLocale = result.localeID
                    } else {
                        text = nil
                    }
                } else {
                    text = nil
                }
                guard let self, self.sessionGeneration == generation, !Task.isCancelled else { return }
                self.whisperTask = nil
                if let detectedLocale {
                    self.activeLocaleID = detectedLocale
                }
                self.latestTranscript = text ?? ""
                self.didReceiveFinalResult = true
                if self.latestTranscript.isEmpty {
                    self.commitFinalTranscript()
                } else {
                    self.flushPendingTranscript()
                }
            }
            return
        }

        for stream in streams {
            stream.request.endAudio()
        }

        playFeedbackSound(isStart: false)

        if didReceiveFinalResult || streams.allSatisfy(\.isDone) {
            refreshBestTranscript()
            didReceiveFinalResult = true
            flushPendingTranscript()
            return
        }

        let hasAnyTranscript = streams.contains {
            !$0.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let generation = sessionGeneration
        let timeout: TimeInterval = hasAnyTranscript ? 2.0 : 0.9
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.sessionGeneration == generation else { return }
            self.refreshBestTranscript()
            self.didReceiveFinalResult = true
            self.flushPendingTranscript()
        }
        finalizeWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: workItem)
    }

    private func resolveSessionCaretContextIfNeeded(service: AccessibilityService) {
        guard !didResolveSessionContext else { return }
        didResolveSessionContext = true
        if let ctx = service.captureCaretContext() {
            // If AX could not read text before a non-zero caret, or returned an empty fallback
            // right after an uninterrupted dictation commit in the same app (common in Electron/WebViews),
            // treat beforeCaret as unavailable so our session continuity fallback applies.
            let axEmptyRightAfterCommit = ctx.textBeforeCaret.isEmpty &&
                ctx.fullTextLength == 0 &&
                sessionFallbackContinuedAfterNonWhitespace
            if (ctx.textBeforeCaret.isEmpty && ctx.caretLocation > 0) || axEmptyRightAfterCommit {
                sessionBeforeCaret = nil
                sessionHasResolvedBeforeCaret = false
            } else {
                sessionBeforeCaret = ctx.textBeforeCaret
                sessionHasResolvedBeforeCaret = true
            }
        } else {
            sessionBeforeCaret = nil
            sessionHasResolvedBeforeCaret = false
        }
    }

    private func flushPendingTranscript() {
        guard !isApplyingDelta, !isPolishingWithAI else { return }
        guard let service = pendingAccessibilityService else {
            if state == .finalizing && didReceiveFinalResult {
                commitFinalTranscript()
            }
            return
        }

        resolveSessionCaretContextIfNeeded(service: service)

        if Self.shouldAttemptAIPunctuation(
            isFinalizing: state == .finalizing,
            didReceiveFinalResult: didReceiveFinalResult,
            liveTyping: isLiveTypingSession,
            didPolishWithAI: didPolishWithAI,
            insertedTranscript: insertedTranscript,
            aiPunctuationEnabled: SettingsManager.shared.dictationAIPunctuation,
            isAIAllowed: SettingsManager.shared.isAIAllowed,
            latestTranscript: latestTranscript
        ) {
            didPolishWithAI = true
            isPolishingWithAI = true
            finalizeWorkItem?.cancel()
            finalizeWorkItem = nil
            let rawText = latestTranscript
            let localeID = activeLocaleID
            let generation = sessionGeneration
            overlayPanel.showTranscribing()

            let task = Task { @MainActor [weak self] in
                let polished = await AIInferenceEngine.shared.polishDictationText(rawText, localeID: localeID)
                guard let self, self.sessionGeneration == generation, !Task.isCancelled else { return }
                self.polishTimeoutWorkItem?.cancel()
                self.polishTimeoutWorkItem = nil
                self.polishTask = nil
                self.isPolishingWithAI = false
                if let polished {
                    self.latestTranscript = polished
                }
                self.flushPendingTranscript()
            }
            polishTask = task

            let polishTimeout = max(6.0, min(12.0, Double(rawText.count) * 0.03 + 5.0))
            let timeoutItem = DispatchWorkItem { [weak self] in
                guard let self, self.sessionGeneration == generation, self.isPolishingWithAI else { return }
                NSLog("[LangSwitcher] Dictation AI punctuation timed out; falling back to deterministic formatter")
                self.polishTask?.cancel()
                self.polishTask = nil
                self.polishTimeoutWorkItem = nil
                self.isPolishingWithAI = false
                self.flushPendingTranscript()
            }
            polishTimeoutWorkItem = timeoutItem
            DispatchQueue.main.asyncAfter(deadline: .now() + polishTimeout, execute: timeoutItem)
            return
        }

        let resolvedBeforeCaret = sessionHasResolvedBeforeCaret ? sessionBeforeCaret : nil
        let isNewSentence = DictationTextFormatter.isStartingNewSentence(
            beforeCaret: resolvedBeforeCaret,
            fallbackEndedSentence: sessionFallbackEndedSentence
        )

        var target = latestTranscript
        if state == .finalizing && didReceiveFinalResult && !target.isEmpty {
            target = DictationTextFormatter.finalizeTranscript(target, isNewSentence: isNewSentence)
        } else {
            target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if insertedTranscript.isEmpty && !target.isEmpty {
            let needsSpace = DictationTextFormatter.needsLeadingSpace(
                beforeCaret: resolvedBeforeCaret,
                insertion: target,
                fallbackContinuedAfterNonWhitespace: sessionFallbackContinuedAfterNonWhitespace
            )
            sessionLeadingSpace = needsSpace ? " " : ""
        }

        let effectiveTarget = target.isEmpty ? "" : (sessionLeadingSpace + target)

        let diff: (backspaceCount: Int, insertion: String)
        if !isLiveTypingSession && insertedTranscript.isEmpty {
            diff = effectiveTarget.isEmpty ? (0, "") : (0, effectiveTarget)
        } else {
            let beforeCaret = service.captureCaretContext()?.textBeforeCaret
            diff = DictationDelta.diff(from: insertedTranscript, to: effectiveTarget, verifiedBeforeCaret: beforeCaret)
        }
        if diff.backspaceCount == 0 && diff.insertion.isEmpty {
            if state == .finalizing && didReceiveFinalResult {
                commitFinalTranscript()
            }
            return
        }

        isApplyingDelta = true
        if diff.backspaceCount == 0 && !effectiveTarget.hasPrefix(insertedTranscript) {
            // Appended only the new suffix without rewriting case of the earlier prefix
            insertedTranscript += diff.insertion
        } else {
            insertedTranscript = effectiveTarget
        }
        let generation = sessionGeneration
        let keepInClipboard = SettingsManager.shared.dictationKeepInClipboard && !isLiveTypingSession
        service.applyDictationDelta(
            backspaceCount: diff.backspaceCount,
            insertion: diff.insertion,
            keepInClipboard: keepInClipboard
        ) { [weak self] in
            guard let self, self.sessionGeneration == generation else { return }
            self.isApplyingDelta = false
            self.flushPendingTranscript()
        }
    }

    private func commitFinalTranscript() {
        sessionGeneration &+= 1
        finalizeWorkItem?.cancel()
        finalizeWorkItem = nil
        polishTimeoutWorkItem?.cancel()
        polishTimeoutWorkItem = nil
        polishTask?.cancel()
        polishTask = nil
        whisperTask?.cancel()
        whisperTask = nil
        whisperAccumulator.reset()
        isUsingWhisperSession = false
        isUsingSpeechAnalyzerSession = false

        let committedText = insertedTranscript
        if SettingsManager.shared.dictationKeepInClipboard && isLiveTypingSession && !committedText.isEmpty {
            let textToKeep = committedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !textToKeep.isEmpty {
                if let service = pendingAccessibilityService {
                    service.writeToClipboardAndCancelRestore(textToKeep)
                } else {
                    TransientPasteboard.writePersistentString(textToKeep)
                }
            }
        }
        if !committedText.isEmpty {
            let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let endedWithWhitespace = committedText.last?.isWhitespace == true
            let trimmedEnd = committedText.trimmingCharacters(in: .whitespaces)
            let endedSentence = trimmedEnd.last.map { [".", "!", "?", "…"].contains($0) } ?? true
            armLastCommittedSession(LastCommittedSession(
                bundleID: bundleID,
                endedWithWhitespace: endedWithWhitespace,
                endedSentence: endedSentence
            ))
        }

        NSLog("[LangSwitcher] Dictation: finished (len=\(committedText.count))")
        teardownAudioAndRecognition()
        latestTranscript = ""
        insertedTranscript = ""
        isApplyingDelta = false
        didReceiveFinalResult = false
        isLiveTypingSession = false
        isPolishingWithAI = false
        didPolishWithAI = false
        didResolveSessionContext = false
        sessionBeforeCaret = nil
        sessionHasResolvedBeforeCaret = false
        sessionFallbackContinuedAfterNonWhitespace = false
        sessionFallbackEndedSentence = true
        sessionLeadingSpace = ""
        pendingAccessibilityService = nil
        state = .idle
        overlayPanel.hide()
    }

    private func armLastCommittedSession(_ session: LastCommittedSession) {
        clearLastCommittedSession()
        lastCommittedSession = session

        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown]
        let isSynthetic: (NSEvent) -> Bool = { event in
            event.cgEvent?.getIntegerValueField(.eventSourceUserData) == AutoCorrectionService.syntheticEventMarker
        }
        continuationInvalidationGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            guard !isSynthetic(event) else { return }
            Task { @MainActor [weak self] in
                self?.clearLastCommittedSession()
            }
        }
        continuationInvalidationLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            if !isSynthetic(event) {
                Task { @MainActor [weak self] in
                    self?.clearLastCommittedSession()
                }
            }
            return event
        }
    }

    private func clearLastCommittedSession() {
        lastCommittedSession = nil
        if let monitor = continuationInvalidationGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            continuationInvalidationGlobalMonitor = nil
        }
        if let monitor = continuationInvalidationLocalMonitor {
            NSEvent.removeMonitor(monitor)
            continuationInvalidationLocalMonitor = nil
        }
    }

    private func installEscapeMonitors() {
        removeEscapeMonitors()
        escapeGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Self.isPlainEscape(event) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.cancel()
            }
        }
        escapeLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Self.isPlainEscape(event) else { return event }
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.cancel()
            }
            return event
        }
    }

    private func removeEscapeMonitors() {
        if let monitor = escapeGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            escapeGlobalMonitor = nil
        }
        if let monitor = escapeLocalMonitor {
            NSEvent.removeMonitor(monitor)
            escapeLocalMonitor = nil
        }
    }

    private static func isPlainEscape(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53 else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        return mods.isEmpty
    }

    private func teardownAudioAndRecognition() {
        removeEscapeMonitors()
        if let observer = audioConfigObserver {
            NotificationCenter.default.removeObserver(observer)
            audioConfigObserver = nil
        }
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            var teardownError: NSError?
            let ok = LSRunCatchingObjCException({
                engine.inputNode.removeTap(onBus: 0)
                engine.reset()
            }, &teardownError)
            if !ok {
                NSLog("[LangSwitcher] Dictation: audio teardown threw ObjC exception: \(teardownError?.localizedDescription ?? "unknown")")
            }
            self.audioEngine = nil
        }
        for stream in streams {
            stream.request.endAudio()
            stream.task?.cancel()
            stream.task = nil
        }
        streams.removeAll()
    }

    // MARK: - Permissions

    private func requestPermissionsIfNeeded(
        requireSpeechRecognition: Bool = true,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        if micStatus == .denied || micStatus == .restricted {
            completion(false)
            return
        }

        if !requireSpeechRecognition {
            if micStatus == .authorized {
                completion(true)
            } else {
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    Task { @MainActor in
                        completion(granted)
                    }
                }
            }
            return
        }

        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        if speechStatus == .denied || speechStatus == .restricted {
            completion(false)
            return
        }

        let ensureSpeech: (@escaping @MainActor (Bool) -> Void) -> Void = { done in
            if SFSpeechRecognizer.authorizationStatus() == .authorized {
                done(true)
                return
            }
            SFSpeechRecognizer.requestAuthorization { status in
                Task { @MainActor in
                    done(status == .authorized)
                }
            }
        }

        if micStatus == .authorized {
            ensureSpeech(completion)
        } else {
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in
                    guard granted else {
                        completion(false)
                        return
                    }
                    ensureSpeech(completion)
                }
            }
        }
    }

    // MARK: - Feedback Sound

    private lazy var beginFeedbackSound: NSSound? = Self.loadFeedbackSound(isStart: true)
    private lazy var endFeedbackSound: NSSound? = Self.loadFeedbackSound(isStart: false)

    static func shouldPlayFeedbackSound(playSounds: Bool, dictationPlaySounds: Bool = true) -> Bool {
        playSounds && dictationPlaySounds
    }

    private static func loadFeedbackSound(isStart: Bool) -> NSSound? {
        let soundPath = isStart
            ? "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/begin_record.caf"
            : "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/end_record.caf"
        if let sound = NSSound(contentsOfFile: soundPath, byReference: true) {
            sound.volume = 0.5
            return sound
        }
        return NSSound(named: isStart ? "Tink" : "Pop")
    }

    private func playFeedbackSound(isStart: Bool) {
        guard Self.shouldPlayFeedbackSound(
            playSounds: SettingsManager.shared.playSounds,
            dictationPlaySounds: SettingsManager.shared.dictationPlaySounds
        ) else {
            return
        }
        let sound = isStart ? beginFeedbackSound : endFeedbackSound
        sound?.stop()
        sound?.play()
    }
}

