import Foundation
import AppKit
import AVFoundation
import Speech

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
            let suffix = String(nextChars[prevChars.count...])
            return (0, suffix)
        }

        // Only allow backspaces if AX confirms our previously inserted tail is actually at the caret.
        let tailToDelete = String(prevChars[common...])
        if let beforeCaret = verifiedBeforeCaret, beforeCaret.hasSuffix(tailToDelete) {
            return (backspaceCount, insertion)
        }

        // Unverified shrink/rewrite: never send blind backspaces that could delete user's existing text.
        return (0, "")
    }
}

// MARK: - Dictation Service

@MainActor
final class DictationService {
    static let shared = DictationService()

    enum State: Equatable {
        case idle
        case listening(localeID: String)
        case finalizing
    }

    private(set) var state: State = .idle
    var isActive: Bool { state != .idle }

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var speechRecognizer: SFSpeechRecognizer?

    private var latestTranscript: String = ""
    private var insertedTranscript: String = ""
    private var currentLanguageBadge: String = "EN"
    private var isApplyingDelta = false
    private var didReceiveFinalResult = false
    private var sessionGeneration: UInt64 = 0
    private var finalizeWorkItem: DispatchWorkItem?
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
    }

    func toggle(accessibilityService: AccessibilityService) {
        switch state {
        case .idle:
            start(accessibilityService: accessibilityService)
        case .listening:
            stopAndInsert(accessibilityService: accessibilityService)
        case .finalizing:
            break
        }
    }

    func cancel() {
        sessionGeneration &+= 1
        finalizeWorkItem?.cancel()
        finalizeWorkItem = nil
        teardownAudioAndRecognition()
        latestTranscript = ""
        insertedTranscript = ""
        isApplyingDelta = false
        didReceiveFinalResult = false
        pendingAccessibilityService = nil
        state = .idle
        overlayPanel.hide()
    }

    // MARK: - Start / Stop

    private func start(accessibilityService: AccessibilityService) {
        sessionGeneration &+= 1
        let generation = sessionGeneration
        requestPermissionsIfNeeded { [weak self] granted in
            guard let self, self.sessionGeneration == generation else { return }
            guard granted else {
                NSLog("[LangSwitcher] Dictation: microphone or speech recognition permission denied")
                self.overlayPanel.showTemporaryMessage(LocalizationManager.shared.t("dictation.permissionDenied"))
                return
            }
            self.beginListening(accessibilityService: accessibilityService, generation: generation)
        }
    }

    private func beginListening(accessibilityService: AccessibilityService, generation: UInt64) {
        guard state == .idle, self.sessionGeneration == generation else { return }

        let currentLayoutLang = KeyboardLayoutDetector.getCurrentLayout()?.languageCode
        let mode = SettingsManager.shared.dictationLanguageMode
        let localeID = Self.localeIdentifier(forLayoutLanguageCode: currentLayoutLang, mode: mode)
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID))

        guard let recognizer, recognizer.isAvailable else {
            NSLog("[LangSwitcher] Dictation: SFSpeechRecognizer unavailable for '\(localeID)'")
            overlayPanel.showTemporaryMessage(LocalizationManager.shared.t("dictation.unavailable"))
            return
        }

        teardownAudioAndRecognition()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let engine = self.audioEngine ?? AVAudioEngine()
        self.audioEngine = engine
        let inputNode = engine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            NSLog("[LangSwitcher] Dictation: invalid audio input format")
            overlayPanel.showTemporaryMessage(LocalizationManager.shared.t("dictation.unavailable"))
            return
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak request] buffer, _ in
            request?.append(buffer)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            NSLog("[LangSwitcher] Dictation: failed to start AVAudioEngine: \(error.localizedDescription)")
            inputNode.removeTap(onBus: 0)
            overlayPanel.showTemporaryMessage(LocalizationManager.shared.t("dictation.unavailable"))
            return
        }

        self.speechRecognizer = recognizer
        self.recognitionRequest = request
        self.latestTranscript = ""
        self.insertedTranscript = ""
        self.currentLanguageBadge = String(localeID.prefix(2)).uppercased()
        self.isApplyingDelta = false
        self.didReceiveFinalResult = false
        self.pendingAccessibilityService = accessibilityService
        self.state = .listening(localeID: localeID)

        overlayPanel.showListening(languageBadge: currentLanguageBadge, transcript: "")
        NSSound(named: "Tink")?.play()

        let sessionGen = self.sessionGeneration
        self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.sessionGeneration == sessionGen else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    if !text.isEmpty {
                        self.latestTranscript = text
                        if case .listening = self.state {
                            self.overlayPanel.showListening(languageBadge: self.currentLanguageBadge, transcript: text)
                        }
                        self.flushPendingTranscript()
                    }
                    if result.isFinal {
                        self.didReceiveFinalResult = true
                        if self.state == .finalizing {
                            self.flushPendingTranscript()
                        } else if case .listening = self.state {
                            if self.latestTranscript.isEmpty {
                                self.cancel()
                            } else if let service = self.pendingAccessibilityService {
                                self.stopAndInsert(accessibilityService: service)
                            } else {
                                self.cancel()
                            }
                        }
                    }
                }
                if let error {
                    NSLog("[LangSwitcher] Dictation: recognition error: \(error.localizedDescription)")
                    if self.state == .finalizing {
                        self.didReceiveFinalResult = true
                        self.flushPendingTranscript()
                    } else if case .listening = self.state {
                        if self.latestTranscript.isEmpty {
                            self.cancel()
                        } else if let service = self.pendingAccessibilityService {
                            self.didReceiveFinalResult = true
                            self.stopAndInsert(accessibilityService: service)
                        } else {
                            self.cancel()
                        }
                    }
                }
            }
        }
    }

    private func stopAndInsert(accessibilityService: AccessibilityService) {
        guard case .listening = state else { return }
        state = .finalizing
        pendingAccessibilityService = accessibilityService

        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()

        NSSound(named: "Pop")?.play()

        if didReceiveFinalResult {
            flushPendingTranscript()
            return
        }

        let generation = sessionGeneration
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.sessionGeneration == generation else { return }
            self.didReceiveFinalResult = true
            self.flushPendingTranscript()
        }
        finalizeWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }

    private func flushPendingTranscript() {
        guard !isApplyingDelta else { return }
        guard let service = pendingAccessibilityService else {
            if state == .finalizing && didReceiveFinalResult {
                commitFinalTranscript()
            }
            return
        }

        let target = latestTranscript
        let beforeCaret = service.captureCaretContext()?.textBeforeCaret
        let diff = DictationDelta.diff(from: insertedTranscript, to: target, verifiedBeforeCaret: beforeCaret)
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

        NSLog("[LangSwitcher] Dictation: finished (len=\(insertedTranscript.count))")
        teardownAudioAndRecognition()
        latestTranscript = ""
        insertedTranscript = ""
        isApplyingDelta = false
        didReceiveFinalResult = false
        pendingAccessibilityService = nil
        state = .idle
        overlayPanel.hide()
    }

    private func teardownAudioAndRecognition() {
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
            engine.reset()
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        speechRecognizer = nil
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

// MARK: - Floating Dictation HUD

@MainActor
private final class DictationOverlayPanel {
    private var panel: NSPanel?
    private let badgeLabel = NSTextField(labelWithString: "RU")
    private let textLabel = NSTextField(labelWithString: "")
    private let dotView = NSView()
    private var hideTimer: DispatchWorkItem?

    func showListening(languageBadge: String, transcript: String) {
        hideTimer?.cancel()
        hideTimer = nil

        let panel = ensurePanel()
        badgeLabel.stringValue = languageBadge
        dotView.layer?.backgroundColor = NSColor.systemRed.cgColor
        textLabel.stringValue = transcript.isEmpty
            ? LocalizationManager.shared.t("dictation.listening")
            : transcript

        positionPanel(panel)
        panel.orderFrontRegardless()
    }

    func showTemporaryMessage(_ message: String) {
        let panel = ensurePanel()
        badgeLabel.stringValue = "!"
        dotView.layer?.backgroundColor = NSColor.systemOrange.cgColor
        textLabel.stringValue = message

        positionPanel(panel)
        panel.orderFrontRegardless()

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
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 42),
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

        let container = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 360, height: 42))
        container.material = .hudWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 5
        dotView.layer?.backgroundColor = NSColor.systemRed.cgColor
        dotView.translatesAutoresizingMaskIntoConstraints = false

        badgeLabel.font = .monospacedSystemFont(ofSize: 11, weight: .bold)
        badgeLabel.textColor = .secondaryLabelColor
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        textLabel.font = .systemFont(ofSize: 13, weight: .medium)
        textLabel.textColor = .labelColor
        textLabel.lineBreakMode = .byTruncatingHead
        textLabel.maximumNumberOfLines = 1
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(dotView)
        container.addSubview(badgeLabel)
        container.addSubview(textLabel)

        NSLayoutConstraint.activate([
            dotView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            dotView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            dotView.widthAnchor.constraint(equalToConstant: 10),
            dotView.heightAnchor.constraint(equalToConstant: 10),

            badgeLabel.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 8),
            badgeLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),

            textLabel.leadingAnchor.constraint(equalTo: badgeLabel.trailingAnchor, constant: 10),
            textLabel.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -14),
            textLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        newPanel.contentView = container
        self.panel = newPanel
        return newPanel
    }

    private func positionPanel(_ panel: NSPanel) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let frame = screen?.visibleFrame else { return }
        let x = frame.midX - panel.frame.width / 2
        let y = frame.maxY - panel.frame.height - 24
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
