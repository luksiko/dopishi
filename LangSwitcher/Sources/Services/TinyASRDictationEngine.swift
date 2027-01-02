import Foundation
import os
import zlib
import TinyASR
#if canImport(CTinyASR)
import CTinyASR
#endif

// MARK: - TinyLID Wrapper (Spoken Language Identification)

#if canImport(CTinyASR)
/// Thread-safe wrapper around TinyASR's native `tinylid` spoken language identifier.
/// Loaded once from `tinylid.bin` (+ optional Silero VAD) and serialized across recognition calls.
private final class TinyLIDModelBox: @unchecked Sendable {
    private let handle: OpaquePointer
    private let lock = NSLock()

    init?(modelURL: URL, vadURL: URL?, threads: UInt32 = 2) {
        guard let modelData = try? Data(contentsOf: modelURL), !modelData.isEmpty else {
            return nil
        }
        let pointer: OpaquePointer? = modelData.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return tinylid_load(base, rawBuffer.count)
        }
        guard let pointer else { return nil }
        if let vadURL, let vadData = try? Data(contentsOf: vadURL), !vadData.isEmpty {
            let vadResult: Int32 = vadData.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return Int32(-1) }
                return tinylid_set_vad(pointer, base, rawBuffer.count)
            }
            if vadResult != 0 {
                NSLog("[LangSwitcher] TinyLIDModelBox: tinylid_set_vad failed with status %d", vadResult)
            }
        }
        tinylid_set_threads(pointer, max(1, threads))
        self.handle = pointer
    }

    deinit {
        tinylid_free(handle)
    }

    /// Detects the most likely spoken language among `candidates` (TinyASR codes like `["ru", "en"]`).
    func detect(samples16k: [Float], candidates: [String]) -> (language: String, probability: Float)? {
        guard !samples16k.isEmpty, !candidates.isEmpty else { return nil }
        let csv = candidates.joined(separator: ",")
        var langBuf = [CChar](repeating: 0, count: 32)
        var prob: Float = 0

        lock.lock()
        let status: Int32 = samples16k.withUnsafeBufferPointer { sampleBuf in
            csv.withCString { cCandidates in
                tinylid_detect(handle, sampleBuf.baseAddress, sampleBuf.count, cCandidates, &langBuf, langBuf.count, &prob)
            }
        }
        lock.unlock()

        guard status == 1 else { return nil }
        langBuf[langBuf.count - 1] = 0
        let detected = String(cString: langBuf).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detected.isEmpty else { return nil }
        return (detected, prob)
    }
}
#endif

// MARK: - Streaming Download Delegate

/// Bridges `URLSessionDownloadTask` progress and completion to Swift async/await with cancellation support.
private final class TinyASRFileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationTempURL: URL
    private let progressHandler: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var lastReportedFraction: Double = -1
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var isFinished = false

    init(destinationTempURL: URL, progressHandler: @escaping @Sendable (Double) -> Void) {
        self.destinationTempURL = destinationTempURL
        self.progressHandler = progressHandler
        super.init()
    }

    func download(from remoteURL: URL) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if isFinished {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                let config = URLSessionConfiguration.ephemeral
                config.waitsForConnectivity = false
                let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                let downloadTask = urlSession.downloadTask(with: remoteURL)
                self.session = urlSession
                self.task = downloadTask
                lock.unlock()

                downloadTask.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func cancel() {
        lock.lock()
        let activeTask = task
        let activeSession = session
        let cont = continuation
        continuation = nil
        isFinished = true
        lock.unlock()

        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
        cont?.resume(throwing: CancellationError())
    }

    private func finish(with result: Result<Void, Error>) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        task = nil
        lock.unlock()

        activeSession?.finishTasksAndInvalidate()
        switch result {
        case .success:
            cont?.resume()
        case .failure(let error):
            cont?.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(0.95, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 0.95)
        lock.lock()
        let shouldReport = fraction - lastReportedFraction >= 0.02
        if shouldReport {
            lastReportedFraction = fraction
        }
        lock.unlock()
        if shouldReport {
            progressHandler(fraction)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let err = NSError(
                domain: "TinyASRDownload",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) downloading \(downloadTask.originalRequest?.url?.lastPathComponent ?? "model")"]
            )
            finish(with: .failure(err))
            return
        }

        do {
            if FileManager.default.fileExists(atPath: destinationTempURL.path) {
                try FileManager.default.removeItem(at: destinationTempURL)
            }
            try FileManager.default.moveItem(at: location, to: destinationTempURL)
            finish(with: .success(()))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            finish(with: .failure(CancellationError()))
        } else {
            finish(with: .failure(error))
        }
    }
}

// MARK: - TinyASR Dictation Engine

/// Local ultra-lightweight multilingual ASR engine powered by Telegram's TinyASR
/// (INT4 Zipformer + Silero VAD + TinyLID, ~32–38 MiB per language pack).
/// Runs natively on both Apple Silicon and Intel CPUs with minimal RAM footprint.
@MainActor
final class TinyASRDictationEngine: ObservableObject {
    static let shared = TinyASRDictationEngine()

    nonisolated private static let logger = Logger(subsystem: "com.dopishi.app", category: "Dictation")

    static let displayTitle = "TinyASR"

    /// Pinned Apache-2.0 revision on Hugging Face (`TelegramMessenger/TinyASR`).
    static let huggingFaceRevision = "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239"
    static let baseDownloadURL = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/\(huggingFaceRevision)/models"

    static let defaultPack = "en-ru-uk"
    static let vadFilename = "silero_vad.onnx"
    static let lidFilename = "tinylid.bin"

    /// Hard cap on decompressed output per model file to defend against malformed or malicious gzip streams.
    nonisolated static let maxDecompressedBytes: Int64 = 128 * 1024 * 1024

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

    private var loadedModelsByPack: [String: TinyASR.Model] = [:]
    private var loadedLanguageToPack: [String: String] = [:]
    #if canImport(CTinyASR)
    private var loadedLIDModel: TinyLIDModelBox?
    #endif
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
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Dopishi", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("TinyASR", isDirectory: true)
    }

    var hasAvailableModel: Bool {
        refreshDiscoveredModel()
    }

    var hasDownloadedModels: Bool {
        FileManager.default.fileExists(atPath: modelsDirectoryURL.path) && downloadedModelsSizeBytes > 0
    }

    var downloadedModelsSizeBytes: Int64 {
        WhisperDictationEngine.directorySizeBytes(at: modelsDirectoryURL)
    }

    /// Unified minimum expected byte size for each downloaded TinyASR artifact.
    nonisolated static func minimumValidFileSize(for filename: String) -> Int64 {
        if filename.lowercased().hasSuffix(".tzf") {
            return 1_000_000
        }
        return 100_000
    }

    private func isValidFileOnDisk(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return size >= Self.minimumValidFileSize(for: url.lastPathComponent)
    }

    /// Returns the discovered valid `.tzf` pack URLs currently stored on disk.
    func discoveredPackURLs() -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: modelsDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries
            .filter { $0.pathExtension.lowercased() == "tzf" }
            .filter { isValidFileOnDisk($0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Returns pack names required for `languageCodes` that are not yet present on disk.
    func missingPacks(forLanguageCodes languageCodes: [String]) -> [String] {
        let required = Self.requiredPacks(forLanguageCodes: languageCodes)
        let existing = Set(discoveredPackURLs().map { $0.deletingPathExtension().lastPathComponent })
        return required.filter { !existing.contains($0) }
    }

    @discardableResult
    func refreshDiscoveredModel() -> Bool {
        let vadURL = modelsDirectoryURL.appendingPathComponent(Self.vadFilename)
        let exists = isValidFileOnDisk(vadURL) && !discoveredPackURLs().isEmpty
        if !state.isBusy {
            state = exists ? .ready : .notReady
        }
        return exists
    }

    /// Releases loaded TinyASR and TinyLID models from memory and cancels in-flight tasks.
    func unload() {
        downloadTask?.cancel()
        downloadTask = nil
        loadTask?.cancel()
        loadTask = nil
        loadedModelsByPack.removeAll()
        loadedLanguageToPack.removeAll()
        #if canImport(CTinyASR)
        loadedLIDModel = nil
        #endif
        state = .notReady
        refreshDiscoveredModel()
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

    /// Deletes Dopishi's cached TinyASR model files from disk.
    func deleteDownloadedModels() {
        unload()
        try? FileManager.default.removeItem(at: modelsDirectoryURL)
        state = .notReady
    }

    // MARK: - Language & Pack Mapping

    /// Normalizes a locale or layout code (`"en-US"`, `"ua"`, `"ru_RU"`) into a TinyASR ISO 639-1 code.
    nonisolated static func normalizeLanguageCode(_ code: String) -> String {
        let base = WhisperLanguagePolicy.normalizeLanguageCode(code)
        if base == "ua" { return "uk" }
        return base
    }

    /// Resolves the minimal set of TinyASR packs required to cover the given language codes.
    nonisolated static func requiredPacks(forLanguageCodes languageCodes: [String]) -> [String] {
        let normalized = languageCodes
            .map { normalizeLanguageCode($0) }
            .filter { !$0.isEmpty }
        guard !normalized.isEmpty else {
            return [defaultPack]
        }

        let codeSet = Set(normalized)
        var packs: [String] = []
        func appendUnique(_ pack: String) {
            if !packs.contains(pack) {
                packs.append(pack)
            }
        }

        for code in normalized {
            switch code {
            case "ru", "uk":
                appendUnique("en-ru-uk")
            case "de", "fr":
                appendUnique("fr-de")
            case "es", "it", "pt":
                appendUnique("en-es-it-pt")
            case "pl", "cs", "sk":
                appendUnique("pl-cs-sk")
            case "nl", "sv", "no", "da", "is", "af":
                appendUnique("nl-sv-no-da-is-af")
            case "tr", "az":
                appendUnique("tr-az")
            case "ja", "ko", "zh", "ar", "he", "vi":
                appendUnique(code)
            case "en":
                // Reuse en-es-it-pt if Spanish/Italian/Portuguese is present without Russian/Ukrainian.
                let hasSlavic = codeSet.contains("ru") || codeSet.contains("uk")
                let hasRomanceEn = codeSet.contains("es") || codeSet.contains("it") || codeSet.contains("pt")
                appendUnique((!hasSlavic && hasRomanceEn) ? "en-es-it-pt" : "en-ru-uk")
            default:
                appendUnique(defaultPack)
            }
        }

        return packs.isEmpty ? [defaultPack] : packs
    }

    /// Clamps non-finite or out-of-range PCM samples into `[-1, 1]` as required by TinyASR.
    nonisolated static func sanitizePCM(_ samples: [Float]) -> [Float] {
        var result = [Float](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let s = samples[i]
            if !s.isFinite {
                result[i] = 0
            } else if s > 1.0 {
                result[i] = 1.0
            } else if s < -1.0 {
                result[i] = -1.0
            } else {
                result[i] = s
            }
        }
        return result
    }

    /// Sanitizes PCM to `[-1, 1]` and applies bounded peak normalization for quiet microphone recordings
    /// (e.g. VoiceProcessingIO / built-in laptop mic) so Silero VAD and TinyLID do not drop soft speech.
    nonisolated static func preparePCMForRecognition(_ samples: [Float]) -> (samples: [Float], peak: Float, gain: Float) {
        var sanitized = sanitizePCM(samples)
        var peak: Float = 0
        for s in sanitized {
            let a = abs(s)
            if a > peak { peak = a }
        }
        guard peak > 0.001, peak < 0.35 else {
            return (sanitized, peak, 1.0)
        }
        let gain = min(Float(25.0), 0.5 / peak)
        for i in 0..<sanitized.count {
            let scaled = sanitized[i] * gain
            sanitized[i] = min(1.0, max(-1.0, scaled))
        }
        return (sanitized, peak, gain)
    }

    // MARK: - Download

    /// Downloads TinyASR pack(s) matching the user's enabled layouts, plus Silero VAD and TinyLID.
    func downloadModel(forLanguageCodes languageCodes: [String]? = nil) {
        guard !state.isBusy else { return }
        state = .downloading(progress: 0)

        let codes = languageCodes ?? SettingsManager.shared.enabledLayouts.map(\.languageCode)
        let packs = Self.requiredPacks(forLanguageCodes: codes)
        var filesToDownload = packs.map { "\($0).tzf" }
        filesToDownload.append(Self.vadFilename)
        filesToDownload.append(Self.lidFilename)

        downloadTask?.cancel()
        let targetDir = modelsDirectoryURL
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.downloadTask = nil }
            do {
                try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                let totalFiles = Double(filesToDownload.count)

                for (index, filename) in filesToDownload.enumerated() {
                    try Task.checkCancellation()
                    let destinationURL = targetDir.appendingPathComponent(filename)
                    if self.isValidFileOnDisk(destinationURL) {
                        self.state = .downloading(progress: Double(index + 1) / totalFiles)
                        continue
                    }

                    guard let baseURL = URL(string: Self.baseDownloadURL) else {
                        throw URLError(.badURL)
                    }
                    let remoteURL = baseURL.appendingPathComponent("\(filename).gz")

                    let fileStart = Double(index) / totalFiles
                    let fileSpan = 1.0 / totalFiles

                    try await Self.downloadAndGunzip(from: remoteURL, to: destinationURL) { [weak self] fraction in
                        Task { @MainActor [weak self] in
                            guard let self, self.downloadTask != nil else { return }
                            self.state = .downloading(progress: min(0.99, fileStart + fraction * fileSpan))
                        }
                    }
                }

                guard !Task.isCancelled else { return }
                // Reset loaded cache so newly downloaded packs are picked up cleanly.
                self.loadedModelsByPack.removeAll()
                self.loadedLanguageToPack.removeAll()
                #if canImport(CTinyASR)
                self.loadedLIDModel = nil
                #endif
                self.state = .downloading(progress: 1.0)
                _ = await self.ensureLoaded()
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                NSLog("[LangSwitcher] TinyASRDictationEngine: download failed: %@", error.localizedDescription)
                self.state = .error(message: error.localizedDescription)
            }
        }
    }

    private nonisolated static func downloadAndGunzip(
        from remoteURL: URL,
        to destinationURL: URL,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws {
        let dir = destinationURL.deletingLastPathComponent()
        let gzTempURL = dir.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).gz")
        let outTempURL = dir.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")

        defer {
            try? FileManager.default.removeItem(at: gzTempURL)
            try? FileManager.default.removeItem(at: outTempURL)
        }

        let downloader = TinyASRFileDownloader(destinationTempURL: gzTempURL, progressHandler: progressHandler)
        try await downloader.download(from: remoteURL)

        try Task.checkCancellation()
        try gunzipFile(from: gzTempURL, to: outTempURL)

        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: outTempURL)
        } else {
            try FileManager.default.moveItem(at: outTempURL, to: destinationURL)
        }
        progressHandler(1.0)
    }

    /// Streams gzip decompression using system `zlib` (`gzopen` / `gzread`) with size cap and EOF/CRC validation.
    nonisolated static func gunzipFile(
        from sourceURL: URL,
        to destinationURL: URL,
        maxBytes: Int64 = maxDecompressedBytes
    ) throws {
        guard let gz = gzopen(sourceURL.path, "rb") else {
            throw NSError(
                domain: "TinyASRDecompress",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to open gzip stream \(sourceURL.lastPathComponent)"]
            )
        }

        var isClosed = false
        defer {
            if !isClosed {
                _ = gzclose(gz)
            }
        }

        let created = FileManager.default.createFile(
            atPath: destinationURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        )
        guard created else {
            throw NSError(
                domain: "TinyASRDecompress",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Failed to create output file \(destinationURL.lastPathComponent)"]
            )
        }
        let outHandle = try FileHandle(forWritingTo: destinationURL)
        defer { try? outHandle.close() }

        let chunkSize = 65_536
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var totalWritten: Int64 = 0

        while true {
            try Task.checkCancellation()
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuf in
                gzread(gz, rawBuf.baseAddress, UInt32(chunkSize))
            }
            if bytesRead > 0 {
                totalWritten += Int64(bytesRead)
                if totalWritten > maxBytes {
                    throw NSError(
                        domain: "TinyASRDecompress",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "Decompressed file exceeds maximum allowed size (\(maxBytes) bytes)"]
                    )
                }
                try outHandle.write(contentsOf: Data(bytes: buffer, count: Int(bytesRead)))
            } else if bytesRead == 0 {
                if gzeof(gz) == 0 {
                    var errNum: Int32 = 0
                    let errMsg = gzerror(gz, &errNum).map { String(cString: $0) } ?? "unexpected EOF"
                    throw NSError(
                        domain: "TinyASRDecompress",
                        code: Int(errNum != 0 ? errNum : 4),
                        userInfo: [NSLocalizedDescriptionKey: "Truncated gzip stream: \(errMsg)"]
                    )
                }
                break
            } else {
                var errNum: Int32 = 0
                let errMsg = gzerror(gz, &errNum).map { String(cString: $0) } ?? "zlib error \(errNum)"
                throw NSError(
                    domain: "TinyASRDecompress",
                    code: Int(errNum),
                    userInfo: [NSLocalizedDescriptionKey: "Decompression failed: \(errMsg)"]
                )
            }
        }

        isClosed = true
        let closeStatus = gzclose(gz)
        guard closeStatus == Z_OK else {
            throw NSError(
                domain: "TinyASRDecompress",
                code: Int(closeStatus),
                userInfo: [NSLocalizedDescriptionKey: "Gzip stream integrity check failed (zlib status \(closeStatus))"]
            )
        }
    }

    // MARK: - Loading

    private nonisolated static func loadModelsOffMain(
        packURLs: [URL],
        vadURL: URL,
        lidURL: URL,
        threads: UInt32
    ) async throws -> (models: [String: TinyASR.Model], langToPack: [String: String], lidLoaded: Any?) {
        var models: [String: TinyASR.Model] = [:]
        var langToPack: [String: String] = [:]
        for packURL in packURLs {
            try Task.checkCancellation()
            let packName = packURL.deletingPathExtension().lastPathComponent
            let model = try TinyASR.Model(asrURL: packURL, vadURL: vadURL, threads: threads)
            models[packName] = model
            for lang in model.languages {
                if langToPack[lang] == nil {
                    langToPack[lang] = packName
                }
            }
        }
        try Task.checkCancellation()
        #if canImport(CTinyASR)
        let lidBox: TinyLIDModelBox? = FileManager.default.fileExists(atPath: lidURL.path)
            ? TinyLIDModelBox(modelURL: lidURL, vadURL: vadURL, threads: threads)
            : nil
        return (models, langToPack, lidBox)
        #else
        return (models, langToPack, nil)
        #endif
    }

    /// Loads discovered TinyASR pack(s) and TinyLID into memory (idempotent, shares in-flight load).
    @discardableResult
    func ensureLoaded() async -> Bool {
        if !loadedModelsByPack.isEmpty {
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
        let packURLs = discoveredPackURLs()
        let vadURL = targetDir.appendingPathComponent(Self.vadFilename)
        let lidURL = targetDir.appendingPathComponent(Self.lidFilename)
        let threads = UInt32(min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2)))

        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            defer { self.loadTask = nil }
            do {
                let loaded = try await Self.loadModelsOffMain(
                    packURLs: packURLs,
                    vadURL: vadURL,
                    lidURL: lidURL,
                    threads: threads
                )
                guard !Task.isCancelled else { return false }
                self.loadedModelsByPack = loaded.models
                self.loadedLanguageToPack = loaded.langToPack
                #if canImport(CTinyASR)
                self.loadedLIDModel = loaded.lidLoaded as? TinyLIDModelBox
                #endif
                self.state = .ready
                Self.logger.notice("TinyASR ready: \(self.loadedModelsByPack.count, privacy: .public) packs, languages=\(self.loadedLanguageToPack.keys.sorted().joined(separator: ","), privacy: .public)")
                return true
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return false }
                Self.logger.error("TinyASR load failed: \(error.localizedDescription, privacy: .public)")
                self.state = .error(message: error.localizedDescription)
                return false
            }
        }
        loadTask = task
        return await task.value
    }

    // MARK: - Transcription

    private nonisolated static func runTranscriptionOffMain(
        samples: [Float],
        candidates: [String],
        fallbackLang: String,
        modelsByPack: [String: TinyASR.Model],
        langToPack: [String: String],
        lidBox: Any?
    ) async -> (transcript: String, language: String)? {
        guard !Task.isCancelled else { return nil }
        let prepared = preparePCMForRecognition(samples)
        let sanitized = prepared.samples
        var chosenLang = fallbackLang

        #if canImport(CTinyASR)
        if candidates.count > 1 {
            if let lidModel = lidBox as? TinyLIDModelBox {
                if let detected = lidModel.detect(samples16k: sanitized, candidates: candidates) {
                    chosenLang = detected.language
                    let msg = "TinyASR tinylid detected=\(detected.language) p=\(String(format: "%.2f", detected.probability)) peak=\(String(format: "%.4f", prepared.peak)) gain=\(String(format: "%.1f", prepared.gain))x from=[\(candidates.joined(separator: ","))]"
                    logger.notice("\(msg, privacy: .public)")
                    DictationDiagnosticsLog.append(msg)
                } else {
                    let msg = "TinyASR tinylid no-speech peak=\(String(format: "%.4f", prepared.peak)) gain=\(String(format: "%.1f", prepared.gain))x fallback=\(fallbackLang)"
                    logger.notice("\(msg, privacy: .public)")
                    DictationDiagnosticsLog.append(msg)
                }
            } else {
                let msg = "TinyASR tinylid unavailable fallback=\(fallbackLang)"
                logger.warning("\(msg, privacy: .public)")
                DictationDiagnosticsLog.append(msg)
            }
        }
        #endif

        guard !Task.isCancelled else { return nil }
        guard let packName = langToPack[chosenLang],
              let model = modelsByPack[packName] else {
            let msg = "TinyASR missing pack for language=\(chosenLang)"
            logger.error("\(msg, privacy: .public)")
            DictationDiagnosticsLog.append(msg)
            return nil
        }

        do {
            let recognizer = try model.makeFileRecognizer(language: chosenLang, beamWidth: 4)
            var words: [Word] = []
            let chunkSize = 4096
            var offset = 0
            while offset < sanitized.count {
                guard !Task.isCancelled else { return nil }
                let end = min(offset + chunkSize, sanitized.count)
                words.append(contentsOf: try recognizer.push(Array(sanitized[offset..<end])))
                offset = end
            }
            words.append(contentsOf: try recognizer.finish())
            let rawText = Word.render(words).trimmingCharacters(in: .whitespacesAndNewlines)
            return (rawText, chosenLang)
        } catch {
            let msg = "TinyASR transcription failed: \(error.localizedDescription)"
            logger.error("\(msg, privacy: .public)")
            DictationDiagnosticsLog.append(msg)
            return nil
        }
    }

    /// Transcribes recorded 16 kHz mono PCM samples using TinyASR (+ TinyLID for automatic language selection).
    func transcribe(
        samples: [Float],
        allowedLanguages: [String]
    ) async -> (transcript: String, localeID: String)? {
        guard samples.count >= 4_000 else {
            let msg = "TinyASR skipping short audio: \(samples.count) samples"
            Self.logger.notice("\(msg, privacy: .public)")
            DictationDiagnosticsLog.append(msg)
            return nil
        }
        guard WhisperAudioAccumulator.hasSpeechEnergy(samples) else {
            let msg = "TinyASR skipping silent audio: \(samples.count) samples"
            Self.logger.notice("\(msg, privacy: .public)")
            DictationDiagnosticsLog.append(msg)
            return nil
        }

        guard await ensureLoaded(), !loadedModelsByPack.isEmpty else {
            let msg = "TinyASR model not loaded (state=\(String(describing: self.state)))"
            Self.logger.error("\(msg, privacy: .public)")
            DictationDiagnosticsLog.append(msg)
            return nil
        }

        let modelsByPack = loadedModelsByPack
        let langToPack = loadedLanguageToPack
        #if canImport(CTinyASR)
        let lidBox: Any? = loadedLIDModel
        #else
        let lidBox: Any? = nil
        #endif

        // Build ordered unique candidate language codes available in loaded packs.
        var candidates: [String] = []
        for localeID in allowedLanguages {
            let code = Self.normalizeLanguageCode(localeID)
            if langToPack[code] != nil, !candidates.contains(code) {
                candidates.append(code)
            }
        }
        if candidates.isEmpty {
            candidates = langToPack.keys.sorted()
        }
        guard let fallbackLang = candidates.first else { return nil }

        let result = await Self.runTranscriptionOffMain(
            samples: samples,
            candidates: candidates,
            fallbackLang: fallbackLang,
            modelsByPack: modelsByPack,
            langToPack: langToPack,
            lidBox: lidBox
        )

        guard let result else { return nil }
        let cleaned = WhisperTranscriptCleaner.clean(result.transcript)
        guard !cleaned.isEmpty else {
            let msg = "TinyASR empty transcript after clean (rawLen=\(result.transcript.count), lang=\(result.language))"
            Self.logger.notice("\(msg, privacy: .public)")
            DictationDiagnosticsLog.append(msg)
            return nil
        }
        let localeID = DictationCandidateSelector.localeIdentifier(forLayoutLanguageCode: result.language)
        let msg = "TinyASR done: \(samples.count) samples -> len=\(cleaned.count) (lang=\(result.language), locale=\(localeID))"
        Self.logger.notice("\(msg, privacy: .public)")
        DictationDiagnosticsLog.append(msg)
        return (cleaned, localeID)
    }
}
