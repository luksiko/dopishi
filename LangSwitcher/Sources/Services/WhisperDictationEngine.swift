import Foundation
import AVFoundation
import Speech
import WhisperKit

// MARK: - Whisper 16kHz Audio Resampler & Accumulator

/// Thread-safe accumulator that resamples arbitrary hardware `AVAudioPCMBuffer` frames
/// into 16 kHz mono `[Float]` PCM suitable for WhisperKit.
final class WhisperAudioAccumulator: @unchecked Sendable {
    static let targetSampleRate: Double = 16_000
    /// Cap at 5 minutes of 16 kHz mono audio (~19 MB).
    static let maxSampleCount: Int = 16_000 * 60 * 5

    private let lock = NSLock()
    private var samples: [Float] = []
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private let targetFormat: AVAudioFormat

    init() {
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        )!
    }

    func reset() {
        lock.lock()
        samples.removeAll(keepingCapacity: false)
        converter = nil
        converterInputFormat = nil
        lock.unlock()
    }

    func append(buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        let inputFormat = buffer.format
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { return }

        lock.lock()
        defer { lock.unlock() }

        guard samples.count < Self.maxSampleCount else { return }

        // Fast path: already 16 kHz mono Float32.
        if abs(inputFormat.sampleRate - Self.targetSampleRate) < 1.0,
           inputFormat.channelCount == 1,
           inputFormat.commonFormat == .pcmFormatFloat32,
           let channelData = buffer.floatChannelData {
            let count = min(Int(buffer.frameLength), Self.maxSampleCount - samples.count)
            samples.append(contentsOf: UnsafeBufferPointer(start: channelData[0], count: count))
            return
        }

        if converter == nil || converterInputFormat != inputFormat {
            converter = AVAudioConverter(from: inputFormat, to: targetFormat)
            converterInputFormat = inputFormat
        }
        guard let activeConverter = converter else { return }

        let ratio = Self.targetSampleRate / inputFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(max(1, Int(ceil(Double(buffer.frameLength) * ratio)) + 16))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else {
            return
        }

        var didProvideInput = false
        var conversionError: NSError?
        let status = activeConverter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            if didProvideInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            didProvideInput = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, conversionError == nil,
              outputBuffer.frameLength > 0,
              let outChannel = outputBuffer.floatChannelData else {
            return
        }

        let remaining = Self.maxSampleCount - samples.count
        let count = min(Int(outputBuffer.frameLength), remaining)
        if count > 0 {
            samples.append(contentsOf: UnsafeBufferPointer(start: outChannel[0], count: count))
        }
    }

    func snapshotSamples() -> [Float] {
        lock.lock()
        let copy = samples
        lock.unlock()
        return copy
    }

    var sampleCount: Int {
        lock.lock()
        let count = samples.count
        lock.unlock()
        return count
    }

    /// Returns true if any 50ms window (at 16 kHz) contains enough RMS energy to represent speech.
    static func hasSpeechEnergy(
        _ samples: [Float],
        minWindowRMS: Float = 0.0025,
        windowSize: Int = 800
    ) -> Bool {
        guard !samples.isEmpty else { return false }
        let step = max(1, windowSize)
        var offset = 0
        while offset < samples.count {
            let end = min(offset + step, samples.count)
            let count = end - offset
            var sumSquares: Float = 0
            for i in offset..<end {
                let s = samples[i]
                sumSquares += s * s
            }
            let rms = sqrt(sumSquares / Float(count))
            if rms >= minWindowRMS {
                return true
            }
            offset = end
        }
        return false
    }
}

// MARK: - Whisper Transcript Cleaner

enum WhisperTranscriptCleaner {
    private static let silenceHallucinationPatterns: [String] = [
        // Russian Whisper/ASR silence & subtitle credit artifacts
        "^субтитры\\s+(?:сделал|создавал|подготовил|добавил).*$",
        "^редактор\\s+субтитров.*$",
        "^корректор\\s+.*$",
        "^продолжение\\s+следует$",
        "^спасибо\\s+за\\s+просмотр$",
        "^подписывайтесь\\s+на\\s+канал$",
        "^подпишитесь\\s+на\\s+канал$",
        // English Whisper/ASR silence & subtitle credit artifacts
        "^thank(?:s|\\s+you)\\s+for\\s+watching$",
        "^please\\s+subscribe$",
        "^subscribe\\s+to\\s+(?:my|the|our)\\s+channel$",
        "^subtitles?\\s+by.*$",
        "^captioned\\s+by.*$",
        "^translated\\s+by.*$",
        "^amara\\.org.*$",
        "^music\\s+playing$"
    ]

    /// Returns true when a full transcript matches common Whisper subtitle credits / silence hallucinations.
    static func isSilenceHallucination(_ text: String) -> Bool {
        let trimChars = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ".,!?…:;—–-"))
        let normalized = text.trimmingCharacters(in: trimChars).lowercased()
        guard !normalized.isEmpty else { return true }
        for pattern in silenceHallucinationPatterns {
            if normalized.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
        }
        return false
    }

    /// Removes non-speech markers emitted by Whisper on silence/noise (e.g. `[BLANK_AUDIO]`, `(music)`),
    /// and discards well-known full-utterance silence hallucinations.
    static func clean(_ raw: String) -> String {
        var text = raw
        // Strip bracketed or parenthesized non-speech tags that span a short phrase.
        text = text.replacingOccurrences(
            of: "\\[(?:BLANK_AUDIO|MUSIC|APPLAUSE|LAUGHTER|SILENCE|SOUND|музыка|аплодисменты|тишина|смех|шум)[^\\]]*\\]",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(
            of: "\\((?:music|applause|laughter|silence|музыка|аплодисменты|тишина|смех)\\)",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        // Strip special Whisper tokens if any leaked through.
        text = text.replacingOccurrences(
            of: "<\\|[^|]+\\|>",
            with: "",
            options: .regularExpression
        )
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isSilenceHallucination(cleaned) {
            return ""
        }
        return cleaned
    }
}

// MARK: - Whisper Language Policy

/// Constrains Whisper auto-detection to the user's configured keyboard layout languages
/// so small models (e.g. `whisper-base`) cannot hallucinate unrelated languages like Hebrew or Arabic.
enum WhisperLanguagePolicy {
    static func normalizeLanguageCode(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return "" }
        let primary = trimmed
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .first
            .map(String.init) ?? trimmed
        if primary == "ua" { return "uk" }
        return primary
    }

    static func normalizeAllowedLanguages(_ codes: [String], maxCount: Int = 3) -> [String] {
        var result: [String] = []
        for raw in codes {
            let normalized = normalizeLanguageCode(raw)
            guard !normalized.isEmpty, !result.contains(normalized) else { continue }
            result.append(normalized)
            if result.count >= maxCount { break }
        }
        return result
    }

    static func confidenceFromAvgLogProb(_ avgLogProb: Float?) -> Float {
        guard let avgLogProb, avgLogProb.isFinite else { return 0.0 }
        return min(1.0, max(0.0, exp(avgLogProb)))
    }

    /// Returns true if an auto-detected Whisper transcript can be accepted immediately
    /// without re-running constrained transcription across the user's allowed languages.
    static func shouldAcceptAutoDetected(
        language: String,
        transcript: String,
        allowedLanguages: [String],
        quality: DictationCandidateQuality
    ) -> Bool {
        let allowed = normalizeAllowedLanguages(allowedLanguages)
        guard !allowed.isEmpty else { return true }

        let detected = normalizeLanguageCode(language)
        guard allowed.contains(detected) else {
            return false
        }

        let words = transcript
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count >= 2 }
        guard !words.isEmpty else { return true }

        // Reject if Whisper emitted a script that doesn't match the detected/allowed language
        // (e.g. Hebrew/Arabic/CJK output when allowed languages are Russian/English).
        if quality.scriptMatchRatio < 0.5 {
            return false
        }

        // For multi-word utterances when multiple languages are enabled, re-check against
        // other allowed languages if most words failed spell-checking (phonetic gibberish).
        if allowed.count > 1, words.count >= 2, quality.validWordRatio < 0.5 {
            return false
        }

        return true
    }
}

// MARK: - Dictation Engine Mode

enum DictationEngineMode: String, CaseIterable, Identifiable, Codable {
    case appleSpeechAnalyzer = "appleSpeechAnalyzer"
    case system = "system"
    case parakeetV3 = "parakeetV3"
    case whisperBase = "whisperBase"
    case whisperSmall = "whisperSmall"
    case whisperLarge = "whisperLarge"

    var id: String { rawValue }

    /// Language codes that Apple's `SpeechTranscriber` does not natively support in `SpeechAnalyzer`.
    /// When any enabled layout uses one of these languages, default selection falls back to `.system` (`SFSpeechRecognizer`).
    static let speechAnalyzerUnsupportedLanguageCodes: Set<String> = ["ru", "uk", "ua", "pl"]

    static var isSpeechAnalyzerAvailableOnCurrentOS: Bool {
        if #available(macOS 26.0, *) {
            return SpeechAnalyzerDictationEngine.isAvailable
        }
        return false
    }

    /// Prefers macOS 26+ native `SpeechAnalyzer` only when all enabled input languages are supported
    /// by `SpeechTranscriber`; otherwise falls back to built-in `SFSpeechRecognizer` (`.system`).
    static var defaultMode: DictationEngineMode {
        let codes = KeyboardLayoutDetector.getInstalledLayouts().map(\.languageCode)
        return defaultMode(forLayoutLanguageCodes: codes)
    }

    static func defaultMode(
        forLayoutLanguageCodes languageCodes: [String],
        speechAnalyzerAvailable: Bool = isSpeechAnalyzerAvailableOnCurrentOS
    ) -> DictationEngineMode {
        guard speechAnalyzerAvailable else {
            return .system
        }
        let normalized = languageCodes
            .map { WhisperLanguagePolicy.normalizeLanguageCode($0) }
            .filter { !$0.isEmpty }
        guard !normalized.isEmpty else {
            return .appleSpeechAnalyzer
        }
        let allSupported = normalized.allSatisfy { !speechAnalyzerUnsupportedLanguageCodes.contains($0) }
        return allSupported ? .appleSpeechAnalyzer : .system
    }

    var whisperVariant: String? {
        switch self {
        case .appleSpeechAnalyzer, .system, .parakeetV3: return nil
        case .whisperBase: return "openai_whisper-base"
        case .whisperSmall: return "openai_whisper-small"
        case .whisperLarge: return "openai_whisper-large-v3-v20240930_turbo_632MB"
        }
    }

    var isWhisper: Bool { whisperVariant != nil }

    var isParakeet: Bool { self == .parakeetV3 }

    var isAvailableOnCurrentOS: Bool {
        if self == .appleSpeechAnalyzer {
            if #available(macOS 26.0, *) {
                return SpeechAnalyzerDictationEngine.isAvailable
            }
            return false
        }
        return true
    }

    @MainActor var displayName: String {
        let l10n = LocalizationManager.shared
        switch self {
        case .appleSpeechAnalyzer: return l10n.t("dictation.engine.appleSpeechAnalyzer")
        case .system: return l10n.t("dictation.engine.system")
        case .parakeetV3: return l10n.t("dictation.engine.parakeetV3")
        case .whisperBase: return l10n.t("dictation.engine.whisperBase")
        case .whisperSmall: return l10n.t("dictation.engine.whisperSmall")
        case .whisperLarge: return l10n.t("dictation.engine.whisperLarge")
        }
    }
}

// MARK: - Whisper Dictation Engine

@MainActor
final class WhisperDictationEngine: ObservableObject {
    static let shared = WhisperDictationEngine()

    static let defaultDownloadVariant = "openai_whisper-small"

    enum State: Equatable {
        case notReady
        case downloading(progress: Double)
        case loading(modelName: String)
        case ready(modelName: String)
        case error(message: String)

        var isReady: Bool {
            if case .ready = self { return true }
            return false
        }

        var isBusy: Bool {
            switch self {
            case .downloading, .loading: return true
            default: return false
            }
        }
    }

    @Published private(set) var state: State = .notReady
    @Published private(set) var activeModelFolder: URL?
    @Published private(set) var activeModelName: String?
    @Published private(set) var downloadingMode: DictationEngineMode?

    private var whisperKit: WhisperKit?
    private var loadedFolderPath: String?
    private var loadingFolderPath: String?
    private var loadTask: Task<Bool, Never>?
    private var downloadTask: Task<Void, Never>?
    private let customSearchDirectories: [URL]?

    init(searchDirectories: [URL]? = nil) {
        self.customSearchDirectories = searchDirectories
        refreshDiscoveredModel()
    }

    /// True if a valid CoreML folder for `mode` exists on disk, without mutating published state.
    func isModelDownloaded(for mode: DictationEngineMode) -> Bool {
        guard mode.isWhisper else { return false }
        let fm = FileManager.default
        var found: [URL] = []
        for root in searchRoots(for: mode) {
            guard fm.fileExists(atPath: root.path) else { continue }
            if Self.isValidModelFolder(root) {
                found.append(root)
                continue
            }
            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children where Self.isValidModelFolder(child) {
                found.append(child)
            }
        }
        switch mode {
        case .whisperBase:
            return found.contains { $0.lastPathComponent.lowercased().contains("base") }
        case .whisperSmall:
            return found.contains { $0.lastPathComponent.lowercased().contains("small") }
        case .whisperLarge:
            return found.contains {
                let lower = $0.lastPathComponent.lowercased()
                return lower.contains("large") && lower.contains("turbo")
            }
        case .appleSpeechAnalyzer, .system, .parakeetV3:
            return false
        }
    }
    /// True if the currently selected Whisper model is discovered on disk (or loaded).
    var hasAvailableModel: Bool {
        let mode = SettingsManager.shared.dictationEngineMode
        guard mode.isWhisper else { return false }
        return refreshDiscoveredModel(for: mode) != nil
    }

    var modelsDirectoryURL: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Dopishi/WhisperModels", isDirectory: true)
    }

    /// True if Dopishi itself has downloaded models on disk that can be deleted.
    var hasDownloadedModels: Bool {
        FileManager.default.fileExists(atPath: modelsDirectoryURL.path)
    }

    /// Total disk usage in bytes for Dopishi's downloaded Whisper models.
    var downloadedModelsSizeBytes: Int64 {
        Self.directorySizeBytes(at: modelsDirectoryURL)
    }

    /// Computes total allocated/file size in bytes inside a directory URL.
    static func directorySizeBytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    /// Cancels an active Whisper model download and refreshes discovered model state.
    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadingMode = nil
        if case .downloading = state {
            state = .notReady
        }
        refreshDiscoveredModel(for: SettingsManager.shared.dictationEngineMode)
    }

    /// Releases the loaded Whisper model from RAM immediately and cancels any in-flight load/download.
    func unload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadingMode = nil
        loadTask?.cancel()
        loadTask = nil
        loadingFolderPath = nil
        whisperKit = nil
        loadedFolderPath = nil
        activeModelFolder = nil
        activeModelName = nil
        state = .notReady
    }

    /// Deletes only Dopishi's own downloaded Whisper models (never touches external apps like MacWhisper).
    func deleteDownloadedModels() {
        unload()
        try? FileManager.default.removeItem(at: modelsDirectoryURL)
        refreshDiscoveredModel(for: SettingsManager.shared.dictationEngineMode)
    }

    private func searchRoots(for mode: DictationEngineMode) -> [URL] {
        let baseRoots: [URL]
        if let custom = customSearchDirectories {
            baseRoots = custom
        } else {
            baseRoots = [modelsDirectoryURL]
        }

        // WhisperKit.download(downloadBase:from:"argmaxinc/whisperkit-coreml") nests downloaded models
        // under `<base>/models/argmaxinc/whisperkit-coreml/<variant>`. Include both direct and nested paths.
        var expanded: [URL] = []
        for root in baseRoots {
            expanded.append(root)
            expanded.append(root.appendingPathComponent("models/argmaxinc/whisperkit-coreml", isDirectory: true))
        }
        return expanded
    }

    /// Scans search roots for a valid compiled CoreML WhisperKit model matching `mode`.
    @discardableResult
    func refreshDiscoveredModel(for mode: DictationEngineMode = .whisperSmall) -> URL? {
        guard mode.isWhisper else {
            if !state.isBusy && loadedFolderPath == nil {
                activeModelFolder = nil
                activeModelName = nil
                state = .notReady
            }
            return nil
        }

        let fm = FileManager.default
        var found: [URL] = []

        for root in searchRoots(for: mode) {
            guard fm.fileExists(atPath: root.path) else { continue }
            if Self.isValidModelFolder(root) {
                found.append(root)
                continue
            }
            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for child in children where Self.isValidModelFolder(child) {
                found.append(child)
            }
        }

        let filtered: [URL]
        switch mode {
        case .whisperBase:
            filtered = found.filter { $0.lastPathComponent.lowercased().contains("base") }
        case .whisperSmall:
            filtered = found.filter { $0.lastPathComponent.lowercased().contains("small") }
        case .whisperLarge:
            filtered = found.filter {
                let lower = $0.lastPathComponent.lowercased()
                return lower.contains("large") && lower.contains("turbo")
            }
        case .appleSpeechAnalyzer, .system, .parakeetV3:
            filtered = []
        }

        let best = filtered.max { Self.variantPriority($0.lastPathComponent) < Self.variantPriority($1.lastPathComponent) }
        if let best {
            activeModelFolder = best
            activeModelName = Self.prettyModelName(best.lastPathComponent)
            if !state.isBusy {
                state = .ready(modelName: activeModelName ?? best.lastPathComponent)
            }
        } else if !state.isBusy {
            activeModelFolder = nil
            activeModelName = nil
            state = .notReady
        }
        return best
    }

    static func isValidModelFolder(_ url: URL) -> Bool {
        let fm = FileManager.default
        let required = ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"]
        return required.allSatisfy { name in
            fm.fileExists(atPath: url.appendingPathComponent(name).path)
        }
    }

    static func variantPriority(_ folderName: String) -> Int {
        let lower = folderName.lowercased()
        // Prefer compact multilingual models (small/base) to keep RAM usage low in a menu bar app.
        if lower.contains("small") { return 100 }
        if lower.contains("base") { return 80 }
        if lower.contains("tiny") { return 60 }
        if lower.contains("large-v3") && lower.contains("turbo") { return 40 }
        if lower.contains("medium") { return 30 }
        if lower.contains("large") { return 10 }
        return 20
    }

    static func prettyModelName(_ folderName: String) -> String {
        var name = folderName
            .replacingOccurrences(of: "openai_whisper-", with: "")
            .replacingOccurrences(of: "-v20240930", with: "")
            .replacingOccurrences(of: "_632MB", with: "")
            .replacingOccurrences(of: "_turbo", with: " Turbo")
        if name.isEmpty { name = folderName }
        return "Whisper \(name)"
    }

    /// Loads the selected WhisperKit model into CoreML/GPU (idempotent, shares in-flight task).
    @discardableResult
    func ensureLoaded(mode: DictationEngineMode? = nil) async -> Bool {
        let targetMode = mode ?? SettingsManager.shared.dictationEngineMode
        guard targetMode.isWhisper else {
            unload()
            return false
        }
        guard let folder = refreshDiscoveredModel(for: targetMode) else {
            return false
        }
        if loadedFolderPath == folder.path, whisperKit != nil {
            return true
        }
        if let existingTask = loadTask {
            if loadingFolderPath == folder.path {
                return await existingTask.value
            }
            existingTask.cancel()
            loadTask = nil
            loadingFolderPath = nil
        }

        let name = Self.prettyModelName(folder.lastPathComponent)
        loadingFolderPath = folder.path
        state = .loading(modelName: name)

        let task = Task<Bool, Never> { @MainActor [weak self] in
            defer {
                if self?.loadingFolderPath == folder.path {
                    self?.loadTask = nil
                    self?.loadingFolderPath = nil
                }
            }
            do {
                NSLog("[LangSwitcher] WhisperDictationEngine: loading model from %@", folder.path)
                let config = WhisperKitConfig(
                    modelFolder: folder.path,
                    computeOptions: ModelComputeOptions(
                        audioEncoderCompute: .cpuAndNeuralEngine,
                        textDecoderCompute: .cpuAndNeuralEngine
                    ),
                    verbose: false,
                    logLevel: .error,
                    prewarm: true,
                    load: true,
                    download: false
                )
                let pipe = try await WhisperKit(config)
                guard let self,
                      !Task.isCancelled,
                      SettingsManager.shared.dictationEngineMode == targetMode else {
                    NSLog("[LangSwitcher] WhisperDictationEngine: discarded stale load for %@", name)
                    return false
                }
                self.whisperKit = pipe
                self.loadedFolderPath = folder.path
                self.activeModelFolder = folder
                self.activeModelName = name
                self.state = .ready(modelName: name)
                NSLog("[LangSwitcher] WhisperDictationEngine: ready (%@)", name)
                return true
            } catch {
                guard !Task.isCancelled else { return false }
                NSLog("[LangSwitcher] WhisperDictationEngine: failed to load model: %@", error.localizedDescription)
                self?.state = .error(message: error.localizedDescription)
                return false
            }
        }
        loadTask = task
        return await task.value
    }

    /// Downloads the Whisper model variant corresponding to `mode` into Dopishi/WhisperModels.
    func downloadModel(for mode: DictationEngineMode? = nil) {
        let targetMode = mode ?? SettingsManager.shared.dictationEngineMode
        let variant = targetMode.whisperVariant ?? Self.defaultDownloadVariant
        guard !state.isBusy else { return }
        downloadingMode = targetMode
        state = .downloading(progress: 0)

        downloadTask?.cancel()
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.downloadTask = nil
                self.downloadingMode = nil
            }
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: self.modelsDirectoryURL, withIntermediateDirectories: true)

                let folder = try await WhisperKit.download(
                    variant: variant,
                    downloadBase: self.modelsDirectoryURL,
                    from: "argmaxinc/whisperkit-coreml",
                    progressCallback: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.downloadTask != nil else { return }
                            self.state = .downloading(progress: progress.fractionCompleted)
                        }
                    }
                )
                guard !Task.isCancelled, SettingsManager.shared.dictationEngineMode == targetMode else { return }
                self.activeModelFolder = folder
                self.activeModelName = Self.prettyModelName(folder.lastPathComponent)
                _ = await self.ensureLoaded(mode: targetMode)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                NSLog("[LangSwitcher] WhisperDictationEngine: download failed: %@", error.localizedDescription)
                self.state = .error(message: error.localizedDescription)
            }
        }
    }

    /// Transcribes 16 kHz mono PCM samples constrained to `allowedLanguages` (e.g. `["ru-RU", "en-US"]` or `["ru", "en"]`).
    /// Uses fast single-pass auto-detection when multiple languages are enabled, and automatically falls back
    /// to constrained per-language decoding if Whisper misdetects an unconfigured language or produces wrong-script gibberish.
    func transcribe(
        samples: [Float],
        allowedLanguages: [String] = []
    ) async -> (transcript: String, localeID: String)? {
        // Require at least ~0.25s of audio to avoid empty hallucinations.
        guard samples.count >= 4_000 else { return nil }
        guard WhisperAudioAccumulator.hasSpeechEnergy(samples) else {
            NSLog("[LangSwitcher] WhisperDictationEngine: skipping silent audio (%d samples)", samples.count)
            return nil
        }
        guard await ensureLoaded(), let pipe = whisperKit else { return nil }

        let allowed = WhisperLanguagePolicy.normalizeAllowedLanguages(allowedLanguages)

        // Single configured language: lock Whisper directly to it (fastest & zero misdetection).
        if allowed.count == 1 {
            let lang = allowed[0]
            guard let pass = await runTranscriptionPass(pipe: pipe, samples: samples, forcedLanguage: lang) else {
                return nil
            }
            let localeID = DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: lang)
            NSLog("[LangSwitcher] WhisperDictationEngine: locked[%@] %d samples -> len=%d", lang, samples.count, pass.transcript.count)
            return (pass.transcript, localeID)
        }

        // Fast path: auto-detect first.
        guard let autoPass = await runTranscriptionPass(pipe: pipe, samples: samples, forcedLanguage: nil) else {
            return nil
        }

        let detectedCode = WhisperLanguagePolicy.normalizeLanguageCode(autoPass.detectedLanguage)
        let detectedLocale = DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: detectedCode)

        if allowed.isEmpty {
            NSLog("[LangSwitcher] WhisperDictationEngine: auto[%@] %d samples -> len=%d", detectedCode, samples.count, autoPass.transcript.count)
            return (autoPass.transcript, detectedLocale)
        }

        let autoQuality = DictationCandidateSelector.evaluateCandidateQuality(
            transcript: autoPass.transcript,
            localeID: detectedLocale
        )
        if WhisperLanguagePolicy.shouldAcceptAutoDetected(
            language: detectedCode,
            transcript: autoPass.transcript,
            allowedLanguages: allowed,
            quality: autoQuality
        ) {
            NSLog(
                "[LangSwitcher] WhisperDictationEngine: auto accepted[%@] %d samples -> len=%d (valid=%.2f, script=%.2f)",
                detectedCode, samples.count, autoPass.transcript.count, autoQuality.validWordRatio, autoQuality.scriptMatchRatio
            )
            return (autoPass.transcript, detectedLocale)
        }

        NSLog(
            "[LangSwitcher] WhisperDictationEngine: auto rejected[%@] (allowed=%@, valid=%.2f, script=%.2f); re-transcribing constrained",
            detectedCode, allowed.joined(separator: ","), autoQuality.validWordRatio, autoQuality.scriptMatchRatio
        )

        // Fallback: decode explicitly in each allowed language and pick the highest-scoring candidate.
        var candidates: [DictationRecognitionCandidate] = []
        let reuseAutoCandidate = allowed.contains(detectedCode)
        if reuseAutoCandidate {
            candidates.append(DictationRecognitionCandidate(
                localeID: detectedLocale,
                transcript: autoPass.transcript,
                averageConfidence: WhisperLanguagePolicy.confidenceFromAvgLogProb(autoPass.avgLogProb),
                validWordRatio: autoQuality.validWordRatio,
                validWordCount: autoQuality.validWordCount,
                scriptMatchRatio: autoQuality.scriptMatchRatio,
                commonWordRatio: autoQuality.commonWordRatio,
                commonWordCount: autoQuality.commonWordCount
            ))
        }

        for lang in allowed {
            guard !Task.isCancelled else { return nil }
            if reuseAutoCandidate && lang == detectedCode { continue }
            guard let pass = await runTranscriptionPass(pipe: pipe, samples: samples, forcedLanguage: lang) else {
                continue
            }
            let localeID = DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: lang)
            let quality = DictationCandidateSelector.evaluateCandidateQuality(
                transcript: pass.transcript,
                localeID: localeID
            )
            candidates.append(DictationRecognitionCandidate(
                localeID: localeID,
                transcript: pass.transcript,
                averageConfidence: WhisperLanguagePolicy.confidenceFromAvgLogProb(pass.avgLogProb),
                validWordRatio: quality.validWordRatio,
                validWordCount: quality.validWordCount,
                scriptMatchRatio: quality.scriptMatchRatio,
                commonWordRatio: quality.commonWordRatio,
                commonWordCount: quality.commonWordCount
            ))
        }

        guard let best = DictationCandidateSelector.pickBest(from: candidates) else {
            return nil
        }

        let includeCommon = candidates.allSatisfy { DictationCandidateSelector.supportsFrequencyRanking(forLocaleID: $0.localeID) }
        let summary = candidates.map { c in
            let s = String(format: "%.2f", DictationCandidateSelector.score(for: c, includeCommonWords: includeCommon))
            let conf = String(format: "%.2f", c.averageConfidence)
            return "\(c.localeID):len=\(c.transcript.count),valid=\(c.validWordCount),conf=\(conf),score=\(s)"
        }.joined(separator: " | ")
        NSLog("[LangSwitcher] WhisperDictationEngine: constrained winner=%@ [%@]", best.localeID, summary)
        return (best.transcript, best.localeID)
    }

    private func runTranscriptionPass(
        pipe: WhisperKit,
        samples: [Float],
        forcedLanguage: String?
    ) async -> (transcript: String, detectedLanguage: String, avgLogProb: Float?)? {
        let options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: forcedLanguage,
            temperature: 0.0,
            usePrefillPrompt: true,
            usePrefillCache: true,
            detectLanguage: forcedLanguage == nil,
            skipSpecialTokens: true,
            withoutTimestamps: true,
            suppressBlank: true
        )

        do {
            let results = try await pipe.transcribe(audioArray: samples, decodeOptions: options)
            let combined = results
                .map(\.text)
                .joined(separator: " ")
            let cleaned = WhisperTranscriptCleaner.clean(combined)
            guard !cleaned.isEmpty else { return nil }

            let detectedLang = forcedLanguage
                ?? results.first(where: { !$0.language.isEmpty })?.language
                ?? ""
            let logProbs = results
                .flatMap(\.segments)
                .map(\.avgLogprob)
                .filter(\.isFinite)
            let meanLogProb: Float? = logProbs.isEmpty
                ? nil
                : (logProbs.reduce(0, +) / Float(logProbs.count))

            return (cleaned, detectedLang, meanLogProb)
        } catch {
            NSLog("[LangSwitcher] WhisperDictationEngine: transcription failed (lang=%@): %@", forcedLanguage ?? "auto", error.localizedDescription)
            return nil
        }
    }
}
