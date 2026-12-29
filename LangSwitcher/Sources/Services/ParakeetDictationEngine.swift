import Foundation
import FluidAudio

// MARK: - Parakeet v3 Dictation Engine (FluidAudio / CoreML ANE)

/// Local multilingual ASR engine powered by NVIDIA Parakeet TDT 0.6B v3 via FluidAudio (CoreML / ANE).
/// Supports 25 European languages (including Russian and English) with automatic language detection
/// and sub-second latency on Apple Silicon.
@MainActor
final class ParakeetDictationEngine: ObservableObject {
    static let shared = ParakeetDictationEngine()

    static let displayTitle = "Parakeet v3"

    enum State: Equatable {
        case notReady
        case downloading(progress: Double)
        case loading
        case ready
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

    private var asrManager: AsrManager?
    private var loadTask: Task<Bool, Never>?
    private var downloadTask: Task<Void, Never>?
    private let customModelsDirectory: URL?

    init(modelsDirectory: URL? = nil) {
        self.customModelsDirectory = modelsDirectory
        refreshDiscoveredModel()
    }

    var modelsDirectoryURL: URL {
        if let custom = customModelsDirectory {
            return custom
        }
        return AsrModels.defaultCacheDirectory(for: .v3)
    }

    var hasAvailableModel: Bool {
        refreshDiscoveredModel()
    }

    var hasDownloadedModels: Bool {
        FileManager.default.fileExists(atPath: modelsDirectoryURL.path)
    }

    var downloadedModelsSizeBytes: Int64 {
        WhisperDictationEngine.directorySizeBytes(at: modelsDirectoryURL)
    }

    @discardableResult
    func refreshDiscoveredModel() -> Bool {
        let exists = AsrModels.modelsExist(at: modelsDirectoryURL, version: .v3)
        if !state.isBusy {
            state = exists ? .ready : .notReady
        }
        return exists
    }

    /// Releases the loaded Parakeet model from memory and cancels any in-flight tasks.
    func unload() {
        downloadTask?.cancel()
        downloadTask = nil
        loadTask?.cancel()
        loadTask = nil
        if let manager = asrManager {
            asrManager = nil
            Task { await manager.cleanup() }
        }
        state = .notReady
    }

    /// Cancels an active download and restores discovered state.
    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        if case .downloading = state {
            state = .notReady
        }
        refreshDiscoveredModel()
    }

    /// Deletes Dopishi's cached Parakeet v3 model files from disk.
    func deleteDownloadedModels() {
        unload()
        try? FileManager.default.removeItem(at: modelsDirectoryURL)
        refreshDiscoveredModel()
    }

    /// Downloads Parakeet v3 CoreML models via FluidAudio and loads them into memory.
    func downloadModel() {
        guard !state.isBusy else { return }
        state = .downloading(progress: 0)

        downloadTask?.cancel()
        let targetDir = modelsDirectoryURL
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.downloadTask = nil }
            do {
                _ = try await AsrModels.download(
                    to: targetDir,
                    version: .v3,
                    progressHandler: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.downloadTask != nil else { return }
                            self.state = .downloading(progress: progress.fractionCompleted)
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                _ = await self.ensureLoaded()
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                NSLog("[LangSwitcher] ParakeetDictationEngine: download failed: %@", error.localizedDescription)
                self.state = .error(message: error.localizedDescription)
            }
        }
    }

    /// Loads Parakeet v3 models from disk into `AsrManager` (idempotent, shares in-flight load).
    @discardableResult
    func ensureLoaded() async -> Bool {
        if asrManager != nil {
            return true
        }
        if let existingTask = loadTask {
            return await existingTask.value
        }
        guard refreshDiscoveredModel() else {
            return false
        }

        state = .loading
        let targetDir = modelsDirectoryURL
        let task = Task<Bool, Never> { @MainActor [weak self] in
            defer {
                self?.loadTask = nil
            }
            do {
                NSLog("[LangSwitcher] ParakeetDictationEngine: loading v3 models from %@", targetDir.path)
                let models = try await AsrModels.load(from: targetDir, version: .v3)
                guard let self, !Task.isCancelled else { return false }
                let manager = AsrManager(config: .default)
                try await manager.loadModels(models)
                guard !Task.isCancelled else {
                    await manager.cleanup()
                    return false
                }
                self.asrManager = manager
                self.state = .ready
                NSLog("[LangSwitcher] ParakeetDictationEngine: ready (Parakeet v3)")
                return true
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return false }
                NSLog("[LangSwitcher] ParakeetDictationEngine: failed to load model: %@", error.localizedDescription)
                self?.state = .error(message: error.localizedDescription)
                return false
            }
        }
        loadTask = task
        return await task.value
    }

    /// Transcribes 16 kHz mono PCM samples using Parakeet v3 TDT.
    func transcribe(
        samples: [Float],
        allowedLanguages: [String] = []
    ) async -> (transcript: String, localeID: String)? {
        // Require at least ~0.25s of audio to avoid empty decodes.
        guard samples.count >= 4_000 else { return nil }
        guard WhisperAudioAccumulator.hasSpeechEnergy(samples) else {
            NSLog("[LangSwitcher] ParakeetDictationEngine: skipping silent audio (%d samples)", samples.count)
            return nil
        }
        guard await ensureLoaded(), let manager = asrManager else { return nil }

        do {
            let layers = await manager.decoderLayerCount
            var decoderState = TdtDecoderState.make(decoderLayers: layers)
            let result = try await manager.transcribe(samples, decoderState: &decoderState)
            let cleaned = WhisperTranscriptCleaner.clean(result.text)
            guard !cleaned.isEmpty else { return nil }

            let detectedLocale = Self.inferLocaleID(from: cleaned, allowedLanguages: allowedLanguages)
            NSLog("[LangSwitcher] ParakeetDictationEngine: %d samples -> len=%d (locale=%@)", samples.count, cleaned.count, detectedLocale)
            return (cleaned, detectedLocale)
        } catch {
            NSLog("[LangSwitcher] ParakeetDictationEngine: transcription failed: %@", error.localizedDescription)
            return nil
        }
    }

    /// Infers a coarse locale ID from the transcribed script so post-processing picks the right language rules.
    static func inferLocaleID(from transcript: String, allowedLanguages: [String]) -> String {
        let hasCyrillic = transcript.unicodeScalars.contains { scalar in
            (0x0400...0x04FF).contains(scalar.value)
        }
        if hasCyrillic {
            if allowedLanguages.contains(where: { $0.lowercased().hasPrefix("uk") || $0.lowercased().hasPrefix("ua") }) &&
               !allowedLanguages.contains(where: { $0.lowercased().hasPrefix("ru") }) {
                return "uk-UA"
            }
            return "ru-RU"
        }
        if let firstNonCyrillic = allowedLanguages.first(where: {
            let lower = $0.lowercased()
            return !lower.hasPrefix("ru") && !lower.hasPrefix("uk") && !lower.hasPrefix("ua")
        }) {
            let code = WhisperLanguagePolicy.normalizeLanguageCode(firstNonCyrillic)
            return DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: code)
        }
        return "en-US"
    }
}
