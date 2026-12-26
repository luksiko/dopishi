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

// MARK: - Dictation Language Mode

enum DictationLanguageMode: String, CaseIterable, Identifiable, Codable {
    case followLayout = "followLayout"
    case russian = "russian"
    case english = "english"

    var id: String { rawValue }

    @MainActor var displayName: String {
        let l10n = LocalizationManager.shared
        switch self {
        case .followLayout: return l10n.t("dictation.language.followLayout")
        case .russian: return l10n.t("dictation.language.russian")
        case .english: return l10n.t("dictation.language.english")
        }
    }
}

// MARK: - Dictation Audio Meter

enum DictationAudioMeter {
    struct Metrics: Equatable {
        /// Overall voice loudness in [0.0, 1.0].
        let level: CGFloat
        /// High-frequency / transient vocal detail (consonants, modulation) in [0.0, 1.0].
        let detail: CGFloat
    }

    /// Computes loudness and high-frequency vocal detail from an audio buffer.
    static func metrics(from buffer: AVAudioPCMBuffer) -> Metrics {
        guard let channelData = buffer.floatChannelData else { return Metrics(level: 0, detail: 0) }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 1 else { return Metrics(level: 0, detail: 0) }

        let samples = channelData[0]
        var sumSquares: Float = 0
        var diffSquares: Float = 0
        var prev = samples[0]
        sumSquares += prev * prev
        for i in 1..<frameCount {
            let s = samples[i]
            sumSquares += s * s
            let d = s - prev
            diffSquares += d * d
            prev = s
        }
        let rms = sqrt(sumSquares / Float(frameCount))
        let diffRms = sqrt(diffSquares / Float(frameCount - 1))
        let level = normalizedLevel(fromRMS: rms)
        // High-frequency energy ratio scaled by loudness so silence stays calm.
        let ratio = rms > 0.0001 ? min(1.0, (diffRms / rms) * 0.7) : 0
        let detail = min(1.0, level * CGFloat(ratio) * 1.35)
        return Metrics(level: level, detail: detail)
    }

    /// Computes a normalized [0.0, 1.0] voice loudness level from an audio buffer using RMS in dB.
    /// Maps [-50 dB, -10 dB] linearly into [0.0, 1.0].
    static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> CGFloat {
        metrics(from: buffer).level
    }

    static func normalizedLevel(fromRMS rms: Float) -> CGFloat {
        guard rms > 0.00001 else { return 0 }
        let db = 20 * log10(rms)
        let minDb: Float = -50.0
        let maxDb: Float = -10.0
        let normalized = (db - minDb) / (maxDb - minDb)
        return CGFloat(min(1.0, max(0.0, normalized)))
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
}

enum DictationCandidateSelector {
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
    static func pickBest(from candidates: [DictationRecognitionCandidate]) -> DictationRecognitionCandidate? {
        let nonEmpty = candidates.filter {
            !$0.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !nonEmpty.isEmpty else { return nil }
        if nonEmpty.count == 1 { return nonEmpty[0] }

        return nonEmpty.max { lhs, rhs in
            score(for: lhs) < score(for: rhs)
        }
    }

    static func score(for candidate: DictationRecognitionCandidate) -> Double {
        let confidencePart = Double(max(0, candidate.averageConfidence)) * 2.2
        let validityPart = candidate.validWordRatio * 1.5
        let lengthPart = min(1.0, Double(candidate.validWordCount) / 4.0) * 0.35
        return confidencePart + validityPart + lengthPart
    }

    /// Computes dictionary validity ratio and valid word count for a candidate transcript in its locale.
    @MainActor
    static func evaluateWordValidity(transcript: String, localeID: String) -> (ratio: Double, validCount: Int) {
        let lang = String(localeID.prefix(2)).lowercased()
        let words = transcript
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count >= 2 }
        guard !words.isEmpty else { return (0, 0) }
        var valid = 0
        for word in words {
            if SpellCheckService.shared.isValidWord(word, language: lang) {
                valid += 1
            }
        }
        return (Double(valid) / Double(words.count), valid)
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

    private var audioEngine: AVAudioEngine?
    private var audioConfigObserver: NSObjectProtocol?
    private var escapeGlobalMonitor: Any?
    private var escapeLocalMonitor: Any?
    private var streams: [RecognitionStream] = []

    private var latestTranscript: String = ""
    private var insertedTranscript: String = ""
    private var currentLanguageBadge: String = "AUTO"
    private var isApplyingDelta = false
    private var didReceiveFinalResult = false
    private var isLiveTypingSession = false
    private var isPolishingWithAI = false
    private var didPolishWithAI = false
    private var activeLocaleID: String = "en-US"
    private var sessionGeneration: UInt64 = 0
    private var finalizeWorkItem: DispatchWorkItem?
    private var polishTask: Task<Void, Never>?
    private var polishTimeoutWorkItem: DispatchWorkItem?
    private var pendingAccessibilityService: AccessibilityService?

    private let overlayPanel = DictationOverlayPanel()

    init() {}

    /// Maps a keyboard layout language code and user preference to an `SFSpeechRecognizer` locale identifier.
    static func localeIdentifier(forLayoutLanguageCode code: String?, mode: DictationLanguageMode) -> String {
        switch mode {
        case .russian:
            return "ru-RU"
        case .english:
            return "en-US"
        case .followLayout:
            return DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: code)
        }
    }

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
        teardownAudioAndRecognition()
        latestTranscript = ""
        insertedTranscript = ""
        isApplyingDelta = false
        didReceiveFinalResult = false
        isLiveTypingSession = false
        isPolishingWithAI = false
        didPolishWithAI = false
        pendingAccessibilityService = nil
        state = .idle
        overlayPanel.hide()
    }

    // MARK: - Start / Stop

    private func start(accessibilityService: AccessibilityService) {
        sessionGeneration &+= 1
        let generation = sessionGeneration
        state = .starting
        requestPermissionsIfNeeded { [weak self] granted in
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

        let enabledLangCodes = SettingsManager.shared.enabledLayouts.map(\.languageCode)
        let candidateLocales = DictationCandidateSelector.resolvedLocaleIdentifiers(from: enabledLangCodes)

        teardownAudioAndRecognition()

        var createdStreams: [RecognitionStream] = []
        for localeID in candidateLocales {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)),
                  recognizer.isAvailable else {
                NSLog("[LangSwitcher] Dictation: SFSpeechRecognizer unavailable for '\(localeID)'")
                continue
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if #available(macOS 13.0, *) {
                request.addsPunctuation = true
            }
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            createdStreams.append(RecognitionStream(localeID: localeID, recognizer: recognizer, request: request))
        }

        guard !createdStreams.isEmpty else {
            NSLog("[LangSwitcher] Dictation: no available SFSpeechRecognizer for locales \(candidateLocales)")
            teardownAudioAndRecognition()
            state = .idle
            overlayPanel.showTemporaryMessage(LocalizationManager.shared.t("dictation.unavailable"))
            return
        }

        let requestsToFeed = createdStreams.map(\.request)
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
                for req in requestsToFeed {
                    req.append(buffer)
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

        self.streams = createdStreams
        self.latestTranscript = ""
        self.insertedTranscript = ""
        let primaryLocale = createdStreams[0].localeID
        self.currentLanguageBadge = createdStreams.count > 1 ? "AUTO" : String(primaryLocale.prefix(2)).uppercased()
        self.isApplyingDelta = false
        self.didReceiveFinalResult = false
        self.isLiveTypingSession = SettingsManager.shared.dictationLiveTyping
        self.isPolishingWithAI = false
        self.didPolishWithAI = false
        self.activeLocaleID = primaryLocale
        self.pendingAccessibilityService = accessibilityService
        self.state = .listening(localeID: createdStreams.map(\.localeID).joined(separator: "+"))

        NSLog("[LangSwitcher] Dictation: listening in parallel locales \(createdStreams.map(\.localeID))")
        overlayPanel.showListening(languageBadge: currentLanguageBadge, transcript: "")
        NSSound(named: "Tink")?.play()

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
                            self.refreshBestTranscript()
                            if case .listening = self.state {
                                if Self.shouldFlushDuringListening(liveTyping: self.isLiveTypingSession) {
                                    self.flushPendingTranscript()
                                }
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
            let validity = DictationCandidateSelector.evaluateWordValidity(
                transcript: stream.transcript,
                localeID: stream.localeID
            )
            return DictationRecognitionCandidate(
                localeID: stream.localeID,
                transcript: stream.transcript,
                averageConfidence: stream.averageConfidence,
                validWordRatio: validity.ratio,
                validWordCount: validity.validCount
            )
        }
        if let best = DictationCandidateSelector.pickBest(from: candidates) {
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
        overlayPanel.showTranscribing(languageBadge: currentLanguageBadge)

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
        for stream in streams {
            stream.request.endAudio()
        }

        NSSound(named: "Pop")?.play()

        if didReceiveFinalResult || streams.allSatisfy(\.isDone) {
            refreshBestTranscript()
            didReceiveFinalResult = true
            flushPendingTranscript()
            return
        }

        let generation = sessionGeneration
        let timeout: TimeInterval = (latestTranscript.isEmpty && insertedTranscript.isEmpty) ? 0.45 : 1.2
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.sessionGeneration == generation else { return }
            self.refreshBestTranscript()
            self.didReceiveFinalResult = true
            self.flushPendingTranscript()
        }
        finalizeWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: workItem)
    }

    private func flushPendingTranscript() {
        guard !isApplyingDelta, !isPolishingWithAI else { return }
        guard let service = pendingAccessibilityService else {
            if state == .finalizing && didReceiveFinalResult {
                commitFinalTranscript()
            }
            return
        }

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
            overlayPanel.showTranscribing(languageBadge: currentLanguageBadge)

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

            let timeoutItem = DispatchWorkItem { [weak self] in
                guard let self, self.sessionGeneration == generation, self.isPolishingWithAI else { return }
                NSLog("[LangSwitcher] Dictation AI punctuation timed out; falling back to raw transcript")
                self.polishTask?.cancel()
                self.polishTask = nil
                self.polishTimeoutWorkItem = nil
                self.isPolishingWithAI = false
                self.flushPendingTranscript()
            }
            polishTimeoutWorkItem = timeoutItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0, execute: timeoutItem)
            return
        }

        let target = latestTranscript
        let diff: (backspaceCount: Int, insertion: String)
        if !isLiveTypingSession && insertedTranscript.isEmpty {
            diff = target.isEmpty ? (0, "") : (0, target)
        } else {
            let beforeCaret = service.captureCaretContext()?.textBeforeCaret
            diff = DictationDelta.diff(from: insertedTranscript, to: target, verifiedBeforeCaret: beforeCaret)
        }
        if diff.backspaceCount == 0 && diff.insertion.isEmpty {
            if state == .finalizing && didReceiveFinalResult {
                commitFinalTranscript()
            }
            return
        }

        isApplyingDelta = true
        if diff.backspaceCount == 0 && !target.hasPrefix(insertedTranscript) {
            // Appended only the new suffix without rewriting case of the earlier prefix
            insertedTranscript += diff.insertion
        } else {
            insertedTranscript = target
        }
        let generation = sessionGeneration
        service.applyDictationDelta(backspaceCount: diff.backspaceCount, insertion: diff.insertion) { [weak self] in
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

        NSLog("[LangSwitcher] Dictation: finished (len=\(insertedTranscript.count))")
        teardownAudioAndRecognition()
        latestTranscript = ""
        insertedTranscript = ""
        isApplyingDelta = false
        didReceiveFinalResult = false
        isLiveTypingSession = false
        isPolishingWithAI = false
        didPolishWithAI = false
        pendingAccessibilityService = nil
        state = .idle
        overlayPanel.hide()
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

    private func requestPermissionsIfNeeded(completion: @escaping @MainActor (Bool) -> Void) {
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let speechStatus = SFSpeechRecognizer.authorizationStatus()

        if micStatus == .denied || micStatus == .restricted ||
            speechStatus == .denied || speechStatus == .restricted {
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
}

// MARK: - Fluid Multi-Ribbon Voice Waveform View

@MainActor
private final class DictationWaveformView: NSView {
    enum Mode {
        case listening
        case transcribing
        case idle
    }

    private var timer: Timer?
    private var phase: CGFloat = 0
    private var modeBlend: CGFloat = 0 // 0 = listening (warm aurora), 1 = transcribing (cool aurora)
    private var targetLevel: CGFloat = 0
    private var targetDetail: CGFloat = 0
    private var smoothedLevel: CGFloat = 0
    private var smoothedDetail: CGFloat = 0
    private var mode: Mode = .idle

    // Ring buffer of recent loudness values so energy flows across the wave organically.
    private var energyHistory: [CGFloat] = Array(repeating: 0, count: 24)
    private var historyIndex: Int = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
    }

    override var isOpaque: Bool { false }

    func setMode(_ newMode: Mode) {
        mode = newMode
        switch newMode {
        case .listening:
            startTimerIfNeeded()
        case .transcribing:
            targetLevel = 0.25
            targetDetail = 0.15
            startTimerIfNeeded()
        case .idle:
            stopTimer()
            targetLevel = 0
            targetDetail = 0
            smoothedLevel = 0
            smoothedDetail = 0
            energyHistory = Array(repeating: 0, count: energyHistory.count)
            needsDisplay = true
        }
    }

    func updateAudioMetrics(_ metrics: DictationAudioMeter.Metrics) {
        targetLevel = min(1.0, max(0.0, metrics.level))
        targetDetail = min(1.0, max(0.0, metrics.detail))
    }

    func stop() {
        stopTimer()
        mode = .idle
        targetLevel = 0
        targetDetail = 0
        smoothedLevel = 0
        smoothedDetail = 0
        modeBlend = 0
        energyHistory = Array(repeating: 0, count: energyHistory.count)
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let speed: CGFloat = (mode == .transcribing) ? 0.11 : (0.065 + smoothedLevel * 0.085)
        phase += speed

        let targetBlend: CGFloat = (mode == .transcribing) ? 1.0 : 0.0
        modeBlend += (targetBlend - modeBlend) * 0.12

        // Fast attack, silky decay for organic voice feel.
        let levelAlpha: CGFloat = targetLevel > smoothedLevel ? 0.36 : 0.11
        smoothedLevel += (targetLevel - smoothedLevel) * levelAlpha

        let detailAlpha: CGFloat = targetDetail > smoothedDetail ? 0.32 : 0.12
        smoothedDetail += (targetDetail - smoothedDetail) * detailAlpha

        // Decay target slightly between mic callbacks so silence settles smoothly.
        if mode == .listening {
            targetLevel *= 0.94
            targetDetail *= 0.92
        }

        energyHistory[historyIndex] = smoothedLevel
        historyIndex = (historyIndex + 1) % energyHistory.count

        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        guard mode != .idle else { return }

        let width = bounds.width
        let height = bounds.height
        let midY = height / 2
        let horizontalInset: CGFloat = 14
        let drawableWidth = max(1, width - horizontalInset * 2)

        // 1. Soft ambient core glow reactive to voice energy.
        drawAmbientGlow(in: ctx, width: width, height: height, midY: midY)

        // 2. Three overlapping tapered fluid ribbons (back aura -> mid harmonic -> crisp hero line).
        let baseAmplitude: CGFloat
        if mode == .transcribing {
            baseAmplitude = height * 0.24
        } else {
            let idleBreath = 0.10 + 0.04 * sin(phase * 0.6)
            baseAmplitude = height * min(0.42, idleBreath + smoothedLevel * 0.36)
        }

        // Back wide translucent ribbon (filled aurora wave)
        drawRibbon(
            in: ctx,
            xStart: horizontalInset,
            width: drawableWidth,
            midY: midY,
            amplitude: baseAmplitude * 1.08,
            frequency: 2.1,
            phaseOffset: -phase * 0.85,
            harmonicWeight: 0.30 + smoothedDetail * 0.35,
            lineWidth: 2.2,
            colors: blendedPalette(
                warm: [
                    NSColor(calibratedRed: 0.48, green: 0.35, blue: 1.0, alpha: 0.55),
                    NSColor(calibratedRed: 1.0, green: 0.24, blue: 0.52, alpha: 0.65),
                    NSColor(calibratedRed: 0.48, green: 0.35, blue: 1.0, alpha: 0.55)
                ],
                cool: [
                    NSColor(calibratedRed: 0.38, green: 0.40, blue: 0.98, alpha: 0.50),
                    NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.98, alpha: 0.65),
                    NSColor(calibratedRed: 0.38, green: 0.40, blue: 0.98, alpha: 0.50)
                ]
            ),
            fillAlpha: 0.16 + smoothedLevel * 0.12,
            glowColor: nil
        )

        // Middle vibrant ribbon
        drawRibbon(
            in: ctx,
            xStart: horizontalInset,
            width: drawableWidth,
            midY: midY,
            amplitude: baseAmplitude * (0.78 + smoothedDetail * 0.30),
            frequency: 3.2,
            phaseOffset: phase * 1.15 + 1.1,
            harmonicWeight: 0.42 + smoothedDetail * 0.40,
            lineWidth: 2.0,
            colors: blendedPalette(
                warm: [
                    NSColor(calibratedRed: 1.0, green: 0.32, blue: 0.48, alpha: 0.82),
                    NSColor(calibratedRed: 1.0, green: 0.54, blue: 0.34, alpha: 0.92),
                    NSColor(calibratedRed: 0.78, green: 0.34, blue: 1.0, alpha: 0.82)
                ],
                cool: [
                    NSColor(calibratedRed: 0.44, green: 0.48, blue: 1.0, alpha: 0.82),
                    NSColor(calibratedRed: 0.22, green: 0.85, blue: 0.88, alpha: 0.92),
                    NSColor(calibratedRed: 0.52, green: 0.42, blue: 1.0, alpha: 0.82)
                ]
            ),
            fillAlpha: 0.09,
            glowColor: nil
        )

        // Front hero luminous ribbon with soft outer bloom
        let heroGlow = blendColor(
            NSColor(calibratedRed: 1.0, green: 0.38, blue: 0.54, alpha: 0.75),
            NSColor(calibratedRed: 0.32, green: 0.82, blue: 1.0, alpha: 0.75),
            t: modeBlend
        )
        drawRibbon(
            in: ctx,
            xStart: horizontalInset,
            width: drawableWidth,
            midY: midY,
            amplitude: baseAmplitude * 0.92,
            frequency: 2.6,
            phaseOffset: phase * 1.45,
            harmonicWeight: 0.25 + smoothedDetail * 0.45,
            lineWidth: 2.4,
            colors: blendedPalette(
                warm: [
                    NSColor(calibratedRed: 1.0, green: 0.65, blue: 0.75, alpha: 0.90),
                    NSColor(calibratedRed: 1.0, green: 0.96, blue: 0.98, alpha: 1.0),
                    NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.62, alpha: 0.90)
                ],
                cool: [
                    NSColor(calibratedRed: 0.68, green: 0.88, blue: 1.0, alpha: 0.90),
                    NSColor(calibratedRed: 0.94, green: 0.99, blue: 1.0, alpha: 1.0),
                    NSColor(calibratedRed: 0.65, green: 0.96, blue: 0.88, alpha: 0.90)
                ]
            ),
            fillAlpha: 0,
            glowColor: heroGlow
        )
    }

    private func drawAmbientGlow(in ctx: CGContext, width: CGFloat, height: CGFloat, midY: CGFloat) {
        let glowAlpha: CGFloat = mode == .transcribing ? 0.22 : (0.12 + smoothedLevel * 0.26)
        let centerColor = blendColor(
            NSColor(calibratedRed: 1.0, green: 0.28, blue: 0.48, alpha: glowAlpha),
            NSColor(calibratedRed: 0.28, green: 0.72, blue: 1.0, alpha: glowAlpha),
            t: modeBlend
        )
        let edgeColor = centerColor.withAlphaComponent(0)
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [centerColor.cgColor, edgeColor.cgColor] as CFArray,
            locations: [0.0, 1.0]
        ) else { return }

        ctx.saveGState()
        let center = CGPoint(x: width / 2, y: midY)
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1.8, y: 0.85)
        ctx.drawRadialGradient(
            gradient,
            startCenter: .zero,
            startRadius: 0,
            endCenter: .zero,
            endRadius: height * 0.72,
            options: []
        )
        ctx.restoreGState()
    }

    private func drawRibbon(
        in ctx: CGContext,
        xStart: CGFloat,
        width: CGFloat,
        midY: CGFloat,
        amplitude: CGFloat,
        frequency: CGFloat,
        phaseOffset: CGFloat,
        harmonicWeight: CGFloat,
        lineWidth: CGFloat,
        colors: [CGColor],
        fillAlpha: CGFloat,
        glowColor: NSColor?
    ) {
        let steps = 72
        let path = CGMutablePath()

        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = xStart + t * width

            // Smooth Hann taper: 0 at both ends, 1 in the center.
            let s = sin(.pi * t)
            let envelope = s * s

            // Sample traveling history energy from center outward for living motion.
            let distFromCenter = abs(t - 0.5) * 2.0
            let lag = Int(distFromCenter * CGFloat(energyHistory.count - 1))
            let histIdx = (historyIndex - 1 - lag + energyHistory.count * 2) % energyHistory.count
            let localEnergy = mode == .transcribing ? 0.65 : (0.35 + 0.65 * energyHistory[histIdx])

            let primary = sin(t * .pi * 2 * frequency + phaseOffset)
            let secondary = sin(t * .pi * 2 * (frequency * 1.85) - phaseOffset * 1.3) * harmonicWeight
            let yOffset = (primary + secondary * 0.55) / (1.0 + harmonicWeight * 0.55)
            let y = midY + yOffset * amplitude * envelope * localEnergy

            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }

        // Optional soft translucent aurora fill between wave and centerline.
        if fillAlpha > 0 {
            let fillPath = path.mutableCopy()!
            fillPath.addLine(to: CGPoint(x: xStart + width, y: midY))
            fillPath.addLine(to: CGPoint(x: xStart, y: midY))
            fillPath.closeSubpath()

            ctx.saveGState()
            ctx.addPath(fillPath)
            ctx.clip()
            let fillColors = colors.map { $0.copy(alpha: fillAlpha) ?? $0 }
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: fillColors as CFArray,
                locations: [0.0, 0.5, 1.0]
            ) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: xStart, y: midY),
                    end: CGPoint(x: xStart + width, y: midY),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        // Gradient stroke along the ribbon.
        ctx.saveGState()
        if let glowColor {
            ctx.setShadow(offset: .zero, blur: 7, color: glowColor.cgColor)
        }
        ctx.addPath(path)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.replacePathWithStrokedPath()
        ctx.clip()

        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors as CFArray,
            locations: [0.0, 0.5, 1.0]
        ) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: xStart, y: midY),
                end: CGPoint(x: xStart + width, y: midY),
                options: []
            )
        }
        ctx.restoreGState()
    }

    private func blendedPalette(warm: [NSColor], cool: [NSColor]) -> [CGColor] {
        zip(warm, cool).map { blendColor($0, $1, t: modeBlend).cgColor }
    }

    private func blendColor(_ a: NSColor, _ b: NSColor, t: CGFloat) -> NSColor {
        let clamped = min(1.0, max(0.0, t))
        guard let c1 = a.usingColorSpace(.sRGB), let c2 = b.usingColorSpace(.sRGB) else {
            return a
        }
        return NSColor(
            srgbRed: c1.redComponent + (c2.redComponent - c1.redComponent) * clamped,
            green: c1.greenComponent + (c2.greenComponent - c1.greenComponent) * clamped,
            blue: c1.blueComponent + (c2.blueComponent - c1.blueComponent) * clamped,
            alpha: c1.alphaComponent + (c2.alphaComponent - c1.alphaComponent) * clamped
        )
    }
}

// MARK: - Floating Dictation HUD

@MainActor
private final class DictationOverlayPanel {
    private var panel: NSPanel?
    private let waveformView = DictationWaveformView(frame: NSRect(x: 0, y: 0, width: 168, height: 42))
    private let messageLabel = NSTextField(labelWithString: "")
    private var hideTimer: DispatchWorkItem?

    private let wavePillSize = NSSize(width: 168, height: 42)
    private let messagePillSize = NSSize(width: 340, height: 42)

    func showListening(languageBadge: String, transcript: String) {
        hideTimer?.cancel()
        hideTimer = nil

        let panel = ensurePanel()
        messageLabel.isHidden = true
        waveformView.isHidden = false
        waveformView.setMode(.listening)

        resizeAndPosition(panel, to: wavePillSize)
        presentPanel(panel)
    }

    func updateAudioMetrics(_ metrics: DictationAudioMeter.Metrics) {
        waveformView.updateAudioMetrics(metrics)
    }

    func showTranscribing(languageBadge: String) {
        hideTimer?.cancel()
        hideTimer = nil

        let panel = ensurePanel()
        messageLabel.isHidden = true
        waveformView.isHidden = false
        waveformView.setMode(.transcribing)

        resizeAndPosition(panel, to: wavePillSize)
        presentPanel(panel)
    }

    func showTemporaryMessage(_ message: String) {
        let panel = ensurePanel()
        waveformView.setMode(.idle)
        waveformView.isHidden = true
        messageLabel.stringValue = message
        messageLabel.isHidden = false

        resizeAndPosition(panel, to: messagePillSize)
        presentPanel(panel)

        hideTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.hide()
        }
        hideTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }

    func hide() {
        hideTimer?.cancel()
        hideTimer = nil
        waveformView.stop()
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                if let panel, panel.alphaValue == 0 {
                    panel.orderOut(nil)
                }
            }
        })
    }

    private func presentPanel(_ panel: NSPanel) {
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let newPanel = NSPanel(
            contentRect: NSRect(origin: .zero, size: wavePillSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .floating
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.ignoresMouseEvents = true
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let container = NSVisualEffectView(frame: NSRect(origin: .zero, size: wavePillSize))
        container.material = .hudWindow
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = wavePillSize.height / 2
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor

        waveformView.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.font = .systemFont(ofSize: 13, weight: .medium)
        messageLabel.textColor = .labelColor
        messageLabel.alignment = .center
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.maximumNumberOfLines = 1
        messageLabel.isHidden = true
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(waveformView)
        container.addSubview(messageLabel)

        NSLayoutConstraint.activate([
            waveformView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            waveformView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            waveformView.topAnchor.constraint(equalTo: container.topAnchor),
            waveformView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            messageLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            messageLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            messageLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        newPanel.contentView = container
        self.panel = newPanel
        return newPanel
    }

    private func resizeAndPosition(_ panel: NSPanel, to size: NSSize) {
        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let frame = screen?.visibleFrame else { return }
        let x = frame.midX - size.width / 2
        let y = frame.maxY - size.height - 24
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }
}
