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
}

// MARK: - Whisper Transcript Cleaner

enum WhisperTranscriptCleaner {
    /// Removes non-speech markers emitted by Whisper on silence/noise (e.g. `[BLANK_AUDIO]`, `(music)`).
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
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Dictation Engine Mode

enum DictationEngineMode: String, CaseIterable, Identifiable, Codable {
    case appleSpeechAnalyzer = "appleSpeechAnalyzer"
    case system = "system"
    case whisperBase = "whisperBase"
    case whisperSmall = "whisperSmall"
    case whisperLarge = "whisperLarge"

    var id: String { rawValue }

    /// Prefers macOS 26+ native `SpeechAnalyzer` on supported systems, falling back to `SFSpeechRecognizer`.
    static var defaultMode: DictationEngineMode {
        if #available(macOS 26.0, *), SpeechAnalyzerDictationEngine.isAvailable {
            return .appleSpeechAnalyzer
        }
        return .system
    }

    var whisperVariant: String? {
        switch self {
        case .appleSpeechAnalyzer, .system: return nil
        case .whisperBase: return "openai_whisper-base"
        case .whisperSmall: return "openai_whisper-small"
        case .whisperLarge: return "openai_whisper-large-v3-v20240930"
        }
    }

    var isWhisper: Bool { whisperVariant != nil }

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

    /// Releases the loaded Whisper model from RAM immediately and cancels any in-flight load/download.
    func unload() {
        downloadTask?.cancel()
        downloadTask = nil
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
        } else if mode == .whisperLarge,
                  let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            baseRoots = [
                modelsDirectoryURL,
                appSupport.appendingPathComponent("MacWhisper/models/whisperkit/models/argmaxinc/whisperkit-coreml", isDirectory: true)
            ]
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
            filtered = found.filter { $0.lastPathComponent.lowercased().contains("large") }
        case .appleSpeechAnalyzer, .system:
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
                        audioEncoderCompute: .cpuAndGPU,
                        textDecoderCompute: .cpuAndGPU
                    ),
                    verbose: false,
                    logLevel: .error,
                    prewarm: false,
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
        state = .downloading(progress: 0)

        downloadTask?.cancel()
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.downloadTask = nil }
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
                guard !Task.isCancelled else { return }
                NSLog("[LangSwitcher] WhisperDictationEngine: download failed: %@", error.localizedDescription)
                self.state = .error(message: error.localizedDescription)
            }
        }
    }

    /// Transcribes 16 kHz mono PCM samples using automatic language detection (handles RU, EN, and code-switching).
    func transcribe(samples: [Float]) async -> String? {
        // Require at least ~0.25s of audio to avoid empty hallucinations.
        guard samples.count >= 4_000 else { return nil }
        guard await ensureLoaded(), let pipe = whisperKit else { return nil }

        let options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: nil, // Auto-detect language per utterance / code-switching
            temperature: 0.0,
            usePrefillPrompt: true,
            usePrefillCache: true,
            detectLanguage: true,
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
            NSLog("[LangSwitcher] WhisperDictationEngine: transcribed %d samples -> len=%d", samples.count, cleaned.count)
            return cleaned.isEmpty ? nil : cleaned
        } catch {
            NSLog("[LangSwitcher] WhisperDictationEngine: transcription failed: %@", error.localizedDescription)
            return nil
        }
    }
}
