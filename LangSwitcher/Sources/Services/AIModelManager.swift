import Foundation
import CryptoKit

// MARK: - AI Model State

enum AIModelState: Equatable {
    case notDownloaded
    case downloading(progress: Double, bytesWritten: Int64, totalBytes: Int64)
    case ready(modelPath: String, fileSize: Int64)
    case error(message: String)
    
    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
    
    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}

// MARK: - AI Model Manager
// Manages local weights download, storage, status, and deletion for LangSwitcher's AI engine.

@MainActor
final class AIModelManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    
    static let shared = AIModelManager()
    
    static var defaultModelFileName: String {
        RecommendedAIModel.model(for: RecommendedAIModel.defaultModelID).fileName
    }
    
    static var defaultModelName: String {
        RecommendedAIModel.model(for: RecommendedAIModel.defaultModelID).name
    }
    
    @Published private(set) var state: AIModelState = .notDownloaded
    @Published private(set) var downloadSpeed: String = ""
    @Published private(set) var currentModel: RecommendedAIModel = RecommendedAIModel.model(for: RecommendedAIModel.defaultModelID)
    @Published private(set) var modelStates: [String: AIModelState] = [:]
    @Published private(set) var downloadSpeeds: [String: String] = [:]
    
    private final class ModelDownloadSession {
        let model: RecommendedAIModel
        let session: URLSession
        let task: URLSessionDownloadTask
        var lastSpeedCheckTime: Date
        var lastBytesWritten: Int64
        
        init(model: RecommendedAIModel, session: URLSession, task: URLSessionDownloadTask) {
            self.model = model
            self.session = session
            self.task = task
            self.lastSpeedCheckTime = Date()
            self.lastBytesWritten = 0
        }
    }
    
    private var activeDownloads: [String: ModelDownloadSession] = [:]
    private nonisolated let redirectedSHA256Lock = NSLock()
    private nonisolated(unsafe) var redirectedSHA256ByModelID: [String: String] = [:]
    
    private let customModelsDirectory: URL?
    
    init(modelsDirectory: URL? = nil) {
        self.customModelsDirectory = modelsDirectory
        super.init()
        discoverAndLinkLocalModels()
        let selectedID = SettingsManager.shared.selectedModelId
        self.currentModel = RecommendedAIModel.model(for: selectedID)
        checkExistingModel()
    }
    
    /// Discovers existing models from local apps (e.g. Cotypist) and links them into Dopishi/Models
    @discardableResult
    func discoverAndLinkLocalModels(sourceDirectories: [URL]? = nil) -> Bool {
        let fileManager = FileManager.default
        let destDir = modelsDirectoryURL
        
        do {
            try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
        } catch {
            NSLog("[LangSwitcher] AIModelManager: failed to create models directory at %@: %@", destDir.path, error.localizedDescription)
            return false
        }
        
        let discoverySourceDirs: [URL]
        if let customSources = sourceDirectories {
            discoverySourceDirs = customSources
        } else if customModelsDirectory == nil, let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            discoverySourceDirs = [
                appSupport.appendingPathComponent("app.cotypist.Cotypist/Models", isDirectory: true),
                appSupport.appendingPathComponent("LangSwitcher/Models", isDirectory: true)
            ]
        } else {
            discoverySourceDirs = []
        }
        
        var linkedAny = false
        
        for sourceDir in discoverySourceDirs {
            guard fileManager.fileExists(atPath: sourceDir.path) else { continue }
            
            for model in RecommendedAIModel.allModels {
                guard model.id != RecommendedAIModel.customModelID else { continue }
                let sourceFile = sourceDir.appendingPathComponent(model.fileName)
                let destFile = destDir.appendingPathComponent(model.fileName)
                
                // If destination already exists, no need to link
                if fileManager.fileExists(atPath: destFile.path) {
                    continue
                }
                
                // Check if source file exists, is valid GGUF and has sufficient size
                guard fileManager.fileExists(atPath: sourceFile.path),
                      Self.hasGGUFHeader(at: sourceFile.path),
                      let size = Self.fileSize(at: sourceFile.path), size > 10_000_000 else {
                    continue
                }
                
                // Try creating symbolic link first (remove stale/broken symlink if present to prevent EEXIST)
                try? fileManager.removeItem(at: destFile)
                do {
                    try fileManager.createSymbolicLink(at: destFile, withDestinationURL: sourceFile)
                    NSLog("[LangSwitcher] AIModelManager: linked model %@ from %@", model.fileName, sourceFile.path)
                    linkedAny = true
                } catch {
                    NSLog("[LangSwitcher] AIModelManager: symlink failed (%@), attempting copy...", error.localizedDescription)
                    do {
                        try fileManager.copyItem(at: sourceFile, to: destFile)
                        NSLog("[LangSwitcher] AIModelManager: copied model %@ from %@", model.fileName, sourceFile.path)
                        linkedAny = true
                    } catch {
                        NSLog("[LangSwitcher] AIModelManager: failed to copy model %@: %@", model.fileName, error.localizedDescription)
                    }
                }
            }
        }
        
        return linkedAny
    }
    
    nonisolated private static let legacyMigrationLock = NSLock()
    nonisolated(unsafe) private static var didAttemptLegacyDirMigration = false

    nonisolated var modelsDirectoryURL: URL {
        if let custom = customModelsDirectory {
            return custom
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Dopishi/Models", isDirectory: true)
        let legacyDir = appSupport.appendingPathComponent("LangSwitcher/Models", isDirectory: true)
        Self.legacyMigrationLock.lock()
        let shouldMigrate = !Self.didAttemptLegacyDirMigration
        if shouldMigrate {
            Self.didAttemptLegacyDirMigration = true
        }
        Self.legacyMigrationLock.unlock()

        if shouldMigrate,
           !FileManager.default.fileExists(atPath: dir.path),
           FileManager.default.fileExists(atPath: legacyDir.path) {
            let parent = dir.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            // Attempt atomic same-volume rename first; if cross-volume, migrate in background.
            if (try? FileManager.default.moveItem(at: legacyDir, to: dir)) == nil {
                DispatchQueue.global(qos: .utility).async {
                    try? FileManager.default.copyItem(at: legacyDir, to: dir)
                }
            }
        }
        return dir
    }
    
    nonisolated func modelFileURL(for model: RecommendedAIModel) -> URL {
        if model.id == RecommendedAIModel.customModelID {
            return URL(fileURLWithPath: model.fileName)
        }
        return modelsDirectoryURL.appendingPathComponent(model.fileName)
    }
    
    var modelFileURL: URL {
        let selectedID = SettingsManager.shared.selectedModelId
        let model = RecommendedAIModel.model(for: selectedID)
        return modelFileURL(for: model)
    }
    
    /// A .gguf extension alone does not establish compatibility (some apps
    /// store private/encrypted model data under that extension).
    nonisolated static func hasGGUFHeader(at path: String) -> Bool {
        guard let file = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? file.close() }
        return (try? file.read(upToCount: 4)) == Data("GGUF".utf8)
    }

    /// Resolves symlinks and returns the size of the target file
    nonisolated static func fileSize(at path: String) -> Int64? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved) else { return nil }
        return attrs[.size] as? Int64
    }

    /// Streaming SHA-256 hex digest using 1 MB chunks so multi-GB GGUF files use constant memory.
    nonisolated static func sha256Hex(ofFileAt path: String) -> String? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }

        var hasher = SHA256()
        let chunkSize = 1_048_576
        do {
            while let chunk = try file.read(upToCount: chunkSize), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Extract a 64-hex SHA-256 checksum from HuggingFace's `X-Linked-Etag` header if present.
    /// Generic CDN `ETag` is intentionally ignored because HuggingFace Xet storage returns a 64-hex
    /// `x-xet-hash` in `ETag` that is NOT the file's SHA-256 digest.
    nonisolated static func extractSHA256FromHTTPHeaders(_ response: HTTPURLResponse?) -> String? {
        guard let response,
              var value = response.value(forHTTPHeaderField: "X-Linked-Etag")?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        if value.hasPrefix("W/") || value.hasPrefix("w/") {
            value.removeFirst(2)
        }
        if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
            value.removeFirst()
            value.removeLast()
        }
        let lower = value.lowercased()
        if lower.count == 64 && lower.unicodeScalars.allSatisfy({
            ($0.value >= 48 && $0.value <= 57) || ($0.value >= 97 && $0.value <= 102)
        }) {
            return lower
        }
        return nil
    }

    /// Validate HTTP status, Content-Length, GGUF magic header, and SHA-256 integrity.
    nonisolated static func validateDownloadedModel(
        at path: String,
        response: HTTPURLResponse?,
        expectedSHA256: String?
    ) -> String? {
        if let status = response?.statusCode, !(200...299).contains(status) {
            return "HTTP \(status)"
        }
        if let response, response.isIdentityContentEncoding, response.expectedContentLength > 0 {
            guard let actualSize = Self.fileSize(at: path), actualSize == response.expectedContentLength else {
                return "Incomplete model download"
            }
        }
        guard Self.hasGGUFHeader(at: path) else {
            return "Invalid GGUF model file"
        }
        let normalizedExpected = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let nonEmptyExpected = (normalizedExpected?.isEmpty == false) ? normalizedExpected : nil
        if let targetSHA256 = nonEmptyExpected ?? Self.extractSHA256FromHTTPHeaders(response) {
            guard let actualSHA256 = Self.sha256Hex(ofFileAt: path), actualSHA256 == targetSHA256 else {
                return "Checksum mismatch"
            }
        }
        return nil
    }

    /// Current state for a specific model (independent of which model is selected).
    func state(for model: RecommendedAIModel) -> AIModelState {
        if let active = modelStates[model.id] {
            switch active {
            case .downloading, .error:
                return active
            case .ready(let path, let size):
                if FileManager.default.fileExists(atPath: path) {
                    return .ready(modelPath: path, fileSize: size)
                }
            case .notDownloaded:
                break
            }
        }
        if let path = modelPath(for: model), let size = Self.fileSize(at: path) {
            return .ready(modelPath: path, fileSize: size)
        }
        return .notDownloaded
    }
    
    /// Current download speed string for a specific model.
    func downloadSpeed(for model: RecommendedAIModel) -> String {
        downloadSpeeds[model.id] ?? ""
    }
    
    /// Whether a specific model is currently downloading.
    func isDownloading(model: RecommendedAIModel) -> Bool {
        if case .downloading = modelStates[model.id] { return true }
        return activeDownloads[model.id] != nil
    }
    
    /// All models currently downloading, sorted by name.
    var activeDownloadingModels: [RecommendedAIModel] {
        activeDownloads.values
            .map(\.model)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    
    private func syncCurrentState() {
        self.state = modelStates[currentModel.id] ?? .notDownloaded
        self.downloadSpeed = downloadSpeeds[currentModel.id] ?? ""
    }
    
    /// Switch active model without interrupting any in-progress downloads.
    func selectModel(_ model: RecommendedAIModel) {
        currentModel = model
        SettingsManager.shared.selectedModelId = model.id
        checkExistingModel()
    }
    
    /// Select user's custom local GGUF file
    func selectCustomModel(path: String) {
        SettingsManager.shared.customModelPath = path
        let custom = RecommendedAIModel.customModel(for: path)
        selectModel(custom)
    }
    
    /// Path to current active model if downloaded and ready, taking into account adaptive battery policy
    var activeModelPath: String? {
        let targetModel = BatteryPowerManager.shared.effectiveModel(standardModel: currentModel)
        if targetModel.id == currentModel.id {
            if case .ready(let path, _) = state {
                return path
            }
            return modelPath(for: currentModel)
        }
        return modelPath(for: targetModel) ?? modelPath(for: currentModel)
    }
    
    /// Candidate paths on disk to search for model weights
    private func candidatePaths(for model: RecommendedAIModel) -> [String] {
        if model.id == RecommendedAIModel.customModelID {
            let custom = SettingsManager.shared.customModelPath
            return custom.isEmpty ? [] : [custom]
        }
        var paths = [modelFileURL(for: model).path]
        if customModelsDirectory == nil {
            let cwdPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("models/\(model.fileName)").path
            paths.append(cwdPath)
            
            // Auto-detect existing local model from legacy LangSwitcher, Cotypist or common local model caches
            if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                let legacyPath = appSupport.appendingPathComponent("LangSwitcher/Models/\(model.fileName)").path
                paths.append(legacyPath)
                let cotypistPath = appSupport.appendingPathComponent("app.cotypist.Cotypist/Models/\(model.fileName)").path
                paths.append(cotypistPath)
            }
        }
        return paths
    }

    /// Check whether a specific model is already downloaded or accessible
    func isDownloaded(model: RecommendedAIModel) -> Bool {
        let fileManager = FileManager.default
        let standardPath = modelFileURL(for: model).path
        if fileManager.fileExists(atPath: standardPath),
           let size = Self.fileSize(at: standardPath), size > (model.id == RecommendedAIModel.customModelID ? 1_000_000 : 10_000_000) {
            return model.id == RecommendedAIModel.customModelID ? Self.hasGGUFHeader(at: standardPath) : true
        }
        for path in candidatePaths(for: model) {
            if path != standardPath, fileManager.fileExists(atPath: path),
               Self.hasGGUFHeader(at: path),
               let size = Self.fileSize(at: path), size > 10_000_000 {
                return true
            }
        }
        return false
    }
    
    /// Get path to downloaded model file if available
    func modelPath(for model: RecommendedAIModel) -> String? {
        let fileManager = FileManager.default
        let standardPath = modelFileURL(for: model).path
        if fileManager.fileExists(atPath: standardPath) {
            if model.id == RecommendedAIModel.customModelID {
                return Self.hasGGUFHeader(at: standardPath) ? standardPath : nil
            }
            if let size = Self.fileSize(at: standardPath), size > 10_000_000 {
                return standardPath
            }
        }
        for path in candidatePaths(for: model) {
            if path != standardPath, fileManager.fileExists(atPath: path), Self.hasGGUFHeader(at: path) {
                return path
            }
        }
        return nil
    }
    
    /// Check whether the active model file exists on disk
    func checkExistingModel() {
        let fileManager = FileManager.default
        discoverAndLinkLocalModels()
        if currentModel.id != SettingsManager.shared.selectedModelId {
            self.currentModel = RecommendedAIModel.model(for: SettingsManager.shared.selectedModelId)
        }
        
        if currentModel.id == RecommendedAIModel.customModelID {
            let customPath = SettingsManager.shared.customModelPath
            if !customPath.isEmpty && fileManager.fileExists(atPath: customPath) {
                guard Self.hasGGUFHeader(at: customPath) else {
                    modelStates[currentModel.id] = .error(message: LocalizationManager.shared.t("ai.model.invalidGGUF"))
                    syncCurrentState()
                    return
                }
                if let size = Self.fileSize(at: customPath), size > 1_000_000 {
                    modelStates[currentModel.id] = .ready(modelPath: customPath, fileSize: size)
                    syncCurrentState()
                    return
                }
            }
            modelStates[currentModel.id] = .notDownloaded
            syncCurrentState()
            return
        }
        
        // Preserve active download state for the current model
        if activeDownloads[currentModel.id] != nil, case .downloading = modelStates[currentModel.id] {
            syncCurrentState()
            return
        }
        
        let targetURL = modelFileURL(for: currentModel)
        
        // 1. Check primary Application Support path
        if fileManager.fileExists(atPath: targetURL.path) {
            if let size = Self.fileSize(at: targetURL.path), size > 10_000_000 {
                modelStates[currentModel.id] = .ready(modelPath: targetURL.path, fileSize: size)
                syncCurrentState()
                return
            }
        }
        
        // 2. Check candidate paths (workspace models/ folder, Cotypist, other local caches)
        for path in candidatePaths(for: currentModel) {
            if path != targetURL.path, fileManager.fileExists(atPath: path),
               Self.hasGGUFHeader(at: path),
               let size = Self.fileSize(at: path), size > 10_000_000 {
                modelStates[currentModel.id] = .ready(modelPath: path, fileSize: size)
                syncCurrentState()
                return
            }
        }
        
        // Preserve error state until user retries or cancels
        if case .error = modelStates[currentModel.id] {
            syncCurrentState()
            return
        }
        
        modelStates[currentModel.id] = .notDownloaded
        syncCurrentState()
    }
    
    /// Start 1-click download of the model weights without interrupting other downloads
    func startDownload(model: RecommendedAIModel? = nil) {
        let targetModel = model ?? currentModel
        guard targetModel.id != RecommendedAIModel.customModelID else { return }
        guard activeDownloads[targetModel.id] == nil else { return }
        
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
        } catch {
            modelStates[targetModel.id] = .error(message: error.localizedDescription)
            syncCurrentState()
            return
        }
        
        modelStates[targetModel.id] = .downloading(progress: 0.0, bytesWritten: 0, totalBytes: targetModel.estimatedSizeBytes)
        downloadSpeeds[targetModel.id] = ""
        syncCurrentState()
        
        let config = URLSessionConfiguration.default
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let task = session.downloadTask(with: targetModel.downloadURL)
        task.taskDescription = targetModel.id
        activeDownloads[targetModel.id] = ModelDownloadSession(model: targetModel, session: session, task: task)
        task.resume()
    }
    
    /// Cancel in-progress download for a specific model (or the currently selected model)
    func cancelDownload(model: RecommendedAIModel? = nil) {
        let targetModel = model ?? currentModel
        guard let download = activeDownloads.removeValue(forKey: targetModel.id) else {
            if case .error = modelStates[targetModel.id] {
                modelStates[targetModel.id] = .notDownloaded
                syncCurrentState()
            }
            return
        }
        download.task.cancel()
        download.session.invalidateAndCancel()
        downloadSpeeds.removeValue(forKey: targetModel.id)
        if let path = modelPath(for: targetModel), let size = Self.fileSize(at: path) {
            modelStates[targetModel.id] = .ready(modelPath: path, fileSize: size)
        } else {
            modelStates[targetModel.id] = .notDownloaded
        }
        syncCurrentState()
    }
    
    /// Delete downloaded model weights or disconnect custom model
    func deleteModel(model: RecommendedAIModel? = nil) {
        let targetModel = model ?? currentModel
        if targetModel.id == RecommendedAIModel.customModelID {
            let path = SettingsManager.shared.customModelPath
            if AIInferenceEngine.shared.currentLoadedModelPath == path {
                AIInferenceEngine.shared.stop()
            }
            SettingsManager.shared.customModelPath = ""
            selectModel(RecommendedAIModel.model(for: RecommendedAIModel.defaultModelID))
            return
        }
        let path = modelFileURL(for: targetModel).path
        if AIInferenceEngine.shared.currentLoadedModelPath == path {
            AIInferenceEngine.shared.stop()
        }
        if activeDownloads[targetModel.id] != nil {
            cancelDownload(model: targetModel)
        }
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: path) {
            try? fileManager.removeItem(atPath: path)
        }
        modelStates[targetModel.id] = .notDownloaded
        downloadSpeeds.removeValue(forKey: targetModel.id)
        if targetModel.id == currentModel.id {
            syncCurrentState()
        }
    }
    
    // MARK: - URLSessionDownloadDelegate

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Capture HuggingFace's true file SHA-256 from `X-Linked-Etag` on the 302 redirect
        // before following it to the Xet CDN (which returns an unrelated 64-hex `ETag`).
        if let sha = Self.extractSHA256FromHTTPHeaders(response) {
            let modelID = task.taskDescription ?? RecommendedAIModel.defaultModelID
            redirectedSHA256Lock.lock()
            redirectedSHA256ByModelID[modelID] = sha
            redirectedSHA256Lock.unlock()
        }
        completionHandler(request)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let modelID = downloadTask.taskDescription ?? RecommendedAIModel.defaultModelID
        let fallbackSize = RecommendedAIModel.model(for: modelID).estimatedSizeBytes
        
        Task { @MainActor in
            guard let download = self.activeDownloads[modelID], download.session === session else { return }
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : fallbackSize
            let progress = min(1.0, max(0.0, Double(totalBytesWritten) / Double(expected)))
            self.modelStates[modelID] = .downloading(progress: progress, bytesWritten: totalBytesWritten, totalBytes: expected)
            
            let now = Date()
            let interval = now.timeIntervalSince(download.lastSpeedCheckTime)
            if interval >= 0.75 {
                let bytesInInterval = totalBytesWritten - download.lastBytesWritten
                let bytesPerSec = max(0, Double(bytesInInterval) / interval)
                let mbPerSec = bytesPerSec / (1024 * 1024)
                self.downloadSpeeds[modelID] = String(format: "%.1f MB/s", mbPerSec)
                download.lastSpeedCheckTime = now
                download.lastBytesWritten = totalBytesWritten
            }
            if modelID == self.currentModel.id {
                self.syncCurrentState()
            }
        }
    }
    
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let fileManager = FileManager.default
        let modelID = downloadTask.taskDescription ?? RecommendedAIModel.defaultModelID
        let model = RecommendedAIModel.model(for: modelID)
        let destination = self.modelFileURL(for: model)
        let httpResponse = downloadTask.response as? HTTPURLResponse
        redirectedSHA256Lock.lock()
        let redirectedSHA256 = redirectedSHA256ByModelID.removeValue(forKey: modelID)
        redirectedSHA256Lock.unlock()
        let validationErrorMessage = Self.validateDownloadedModel(
            at: location.path,
            response: httpResponse,
            expectedSHA256: model.expectedSHA256 ?? redirectedSHA256
        )

        var moveError: Error?
        let destURL: URL = destination
        if validationErrorMessage == nil {
            do {
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.moveItem(at: location, to: destination)
            } catch {
                moveError = error
            }
        }
        
        session.finishTasksAndInvalidate()
        Task { @MainActor in
            guard let download = self.activeDownloads[modelID], download.session === session else { return }
            self.activeDownloads.removeValue(forKey: modelID)
            self.downloadSpeeds.removeValue(forKey: modelID)
            if let validationErrorMessage {
                self.modelStates[modelID] = .error(message: validationErrorMessage)
            } else if let error = moveError {
                self.modelStates[modelID] = .error(message: error.localizedDescription)
            } else {
                let size = Self.fileSize(at: destURL.path) ?? model.estimatedSizeBytes
                self.modelStates[modelID] = .ready(modelPath: destURL.path, fileSize: size)
                if modelID == self.currentModel.id {
                    self.syncCurrentState()
                    // Warm up engine only if this model is still selected
                    _ = await AIInferenceEngine.shared.start(modelPath: destURL.path)
                    return
                }
            }
            if modelID == self.currentModel.id {
                self.syncCurrentState()
            }
        }
    }
    
    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error = error else { return }
        let modelID = task.taskDescription ?? RecommendedAIModel.defaultModelID
        redirectedSHA256Lock.lock()
        redirectedSHA256ByModelID.removeValue(forKey: modelID)
        redirectedSHA256Lock.unlock()
        session.finishTasksAndInvalidate()
        Task { @MainActor in
            guard let download = self.activeDownloads[modelID], download.session === session else { return }
            self.activeDownloads.removeValue(forKey: modelID)
            self.downloadSpeeds.removeValue(forKey: modelID)
            let nsError = error as NSError
            if nsError.code != NSURLErrorCancelled {
                self.modelStates[modelID] = .error(message: error.localizedDescription)
            } else {
                self.modelStates[modelID] = .notDownloaded
            }
            if modelID == self.currentModel.id {
                self.syncCurrentState()
            }
        }
    }
}
