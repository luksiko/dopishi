import SwiftUI
import AVFoundation
import Speech

// MARK: - Pro Badge Component

struct ProBadge: View {
    var text: String = "PRO"

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                LinearGradient(
                    colors: [Color.purple, Color.blue],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(Capsule())
    }
}

// MARK: - Sidebar Tab Enum

enum SettingsSidebarTab: Int, CaseIterable, Identifiable {
    case general = 0
    case shortcuts = 1
    case autoCorrection = 2
    case layouts = 3
    case ai = 4
    case apps = 5
    case history = 6
    case about = 8
    case dictation = 9
    case completions = 10

    var id: Int { rawValue }

    static let mainTabs: [SettingsSidebarTab] = [
        .general, .shortcuts, .layouts, .autoCorrection, .completions, .ai, .dictation, .apps
    ]

    static let bottomTabs: [SettingsSidebarTab] = [
        .history, .about
    ]

    var titleKey: String {
        switch self {
        case .general: return "settings.tab.general"
        case .shortcuts: return "settings.tab.shortcuts"
        case .layouts: return "settings.tab.layouts"
        case .autoCorrection: return "settings.tab.autoCorrection"
        case .completions: return "settings.tab.completions"
        case .ai: return "settings.tab.ai"
        case .dictation: return "settings.tab.dictation"
        case .apps: return "settings.tab.apps"
        case .history: return "settings.tab.history"
        case .about: return "settings.tab.about"
        }
    }
}

// MARK: - Shortcut Section Anchor

enum ShortcutSection: Hashable {
    case layoutSwitch
    case conversion
    case completions
    case dictation
    case undo
}

// MARK: - Reusable Shortcut Deep-Link Row

struct ShortcutLinkRow: View {
    @EnvironmentObject var l10n: LocalizationManager
    let title: String
    let currentValue: String
    var warning: String? = nil
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.body)

                Spacer()

                Text(currentValue)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 5))

                Button(action: action) {
                    HStack(spacing: 3) {
                        Text(l10n.t("shortcuts.link.configure"))
                        Image(systemName: "arrow.right")
                            .font(.caption2)
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            if let warning {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - Sidebar Item Button

struct SidebarItemButton: View {
    let tab: SettingsSidebarTab
    let isSelected: Bool
    let title: String
    let iconName: String
    let iconColors: [Color]
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: iconColors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 24, height: 24)

                    Image(systemName: iconName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }

                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : (isHovered ? Color.primary.opacity(0.04) : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Settings View

struct SettingsView: View {
    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var l10n: LocalizationManager
    @State private var selectedTab: SettingsSidebarTab = .general
    @State private var targetShortcutSection: ShortcutSection? = nil

    private var mainTabs: [SettingsSidebarTab] { SettingsSidebarTab.mainTabs }
    private var bottomTabs: [SettingsSidebarTab] { SettingsSidebarTab.bottomTabs }

    private func openShortcuts(_ section: ShortcutSection) {
        targetShortcutSection = section
        selectedTab = .shortcuts
    }

    var body: some View {
        HStack(spacing: 0) {
            // Modern macOS Sidebar
            VStack(spacing: 0) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(mainTabs) { tab in
                            SidebarItemButton(
                                tab: tab,
                                isSelected: selectedTab == tab,
                                title: tabTitle(tab),
                                iconName: tabIcon(tab),
                                iconColors: tabColors(tab)
                            ) {
                                selectedTab = tab
                            }
                        }

                        Divider()
                            .padding(.vertical, 8)
                            .padding(.horizontal, 4)

                        ForEach(bottomTabs) { tab in
                            SidebarItemButton(
                                tab: tab,
                                isSelected: selectedTab == tab,
                                title: tabTitle(tab),
                                iconName: tabIcon(tab),
                                iconColors: tabColors(tab)
                            ) {
                                selectedTab = tab
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 12)
                }

                Spacer()
            }
            .frame(width: 225)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.4))

            Divider()

            // Detail View
            ZStack {
                Color(NSColor.windowBackgroundColor)
                    .ignoresSafeArea()

                Group {
                    switch selectedTab {
                    case .general:
                        GeneralSettingsTab()
                    case .shortcuts:
                        ShortcutsSettingsTab(targetSection: $targetShortcutSection)
                    case .autoCorrection:
                        AutoCorrectionSettingsTab(openShortcuts: openShortcuts)
                    case .layouts:
                        LayoutsSettingsTab(openShortcuts: openShortcuts)
                    case .completions:
                        CompletionsSettingsTab(openShortcuts: openShortcuts)
                    case .ai:
                        AIAssistantSettingsTab()
                    case .dictation:
                        DictationSettingsTab(openShortcuts: openShortcuts)
                    case .apps:
                        AppsSettingsTab()
                    case .history:
                        ConversionLogView(logStore: ConversionLogStore.shared)
                    case .about:
                        AboutSettingsTab()
                    }
                }
                .environmentObject(settingsManager)
                .environmentObject(l10n)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 720, minHeight: 520)
        .frame(idealWidth: 780, idealHeight: 600)
        .onAppear {
            if let tab = SettingsSidebarTab(rawValue: settingsManager.selectedSettingsTab) {
                selectedTab = tab
            } else {
                selectedTab = .general
            }
            settingsManager.refreshSystemLayouts()
        }
        .onChange(of: settingsManager.selectedSettingsTab) { newTabRaw in
            if let tab = SettingsSidebarTab(rawValue: newTabRaw) {
                selectedTab = tab
            }
        }
        .onChange(of: selectedTab) { newTab in
            settingsManager.selectedSettingsTab = newTab.rawValue
        }
    }

    private func tabTitle(_ tab: SettingsSidebarTab) -> String {
        l10n.t(tab.titleKey)
    }

    private func tabIcon(_ tab: SettingsSidebarTab) -> String {
        switch tab {
        case .general: return "gearshape.fill"
        case .shortcuts: return "command"
        case .layouts: return "keyboard.fill"
        case .autoCorrection: return "text.badge.checkmark"
        case .completions: return "text.cursor"
        case .ai: return "sparkles"
        case .dictation: return "mic.fill"
        case .apps: return "square.grid.2x2.fill"
        case .history: return "chart.bar.xaxis"
        case .about: return "info.circle.fill"
        }
    }

    private func tabColors(_ tab: SettingsSidebarTab) -> [Color] {
        switch tab {
        case .general: return [Color.gray, Color.secondary]
        case .shortcuts: return [Color.orange, Color.red]
        case .layouts: return [Color.teal, Color.cyan]
        case .autoCorrection: return [Color.blue, Color.indigo]
        case .completions: return [Color.pink, Color.purple]
        case .ai: return [Color.purple, Color.indigo]
        case .dictation: return [Color.red, Color.orange]
        case .apps: return [Color.green, Color.mint]
        case .history: return [Color.orange, Color.yellow]
        case .about: return [Color.blue, Color.teal]
        }
    }
}

// MARK: - Dictation Settings Tab

struct DictationSettingsTab: View {
    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var l10n: LocalizationManager
    @ObservedObject private var whisperEngine = WhisperDictationEngine.shared
    @ObservedObject private var parakeetEngine = ParakeetDictationEngine.shared
    @ObservedObject private var tinyASREngine = TinyASRDictationEngine.shared
    var openShortcuts: (ShortcutSection) -> Void = { _ in }

    @State private var micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @State private var speechAuthorized = SFSpeechRecognizer.authorizationStatus() == .authorized

    private var keyConflictMessage: String? {
        guard settingsManager.dictationEnabled,
              settingsManager.dictationKey != .disabled,
              settingsManager.dictationKey == settingsManager.layoutSwitchKey else {
            return nil
        }
        return l10n.t("dictation.keyConflict")
    }

    var body: some View {
        Form {
            Section(l10n.t("dictation.section.title")) {
                Toggle(l10n.t("dictation.enabled"), isOn: $settingsManager.dictationEnabled)

                ShortcutLinkRow(
                    title: l10n.t("dictation.key"),
                    currentValue: settingsManager.dictationKey.displayName,
                    warning: keyConflictMessage
                ) {
                    openShortcuts(.dictation)
                }

                Picker(l10n.t("dictation.activationMode"), selection: $settingsManager.dictationActivationMode) {
                    ForEach(DictationActivationMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .disabled(!settingsManager.dictationEnabled)

                if settingsManager.dictationEnabled &&
                    (settingsManager.dictationActivationMode == .holdToTalk ||
                     settingsManager.dictationActivationMode == .tapOrHold) &&
                    settingsManager.dictationKey == .capsLock {
                    Text(l10n.t("dictation.activation.capsLockFallback"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Toggle(l10n.t("dictation.removeFillers"), isOn: $settingsManager.dictationRemoveFillers)
                    .disabled(!settingsManager.dictationEnabled)

                Text(l10n.t("dictation.removeFillers.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(l10n.t("dictation.spokenFormatting"), isOn: $settingsManager.dictationSpokenFormatting)
                    .disabled(!settingsManager.dictationEnabled)

                Text(l10n.t("dictation.spokenFormatting.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(l10n.t("dictation.returnToApp"), isOn: $settingsManager.dictationReturnToApp)
                    .disabled(!settingsManager.dictationEnabled)

                Toggle(l10n.t("dictation.liveTyping"), isOn: $settingsManager.dictationLiveTyping)
                    .disabled(!settingsManager.dictationEnabled)

                Text(l10n.t("dictation.liveTyping.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(l10n.t("dictation.aiPunctuation"), isOn: $settingsManager.dictationAIPunctuation)
                    .disabled(!settingsManager.dictationEnabled || settingsManager.dictationLiveTyping || !settingsManager.isAIAllowed)

                Text(l10n.t("dictation.aiPunctuation.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(l10n.t("dictation.mixedLanguageTerms"), isOn: $settingsManager.dictationMixedLanguageTerms)
                    .disabled(!settingsManager.dictationEnabled)

                Text(l10n.t("dictation.mixedLanguageTerms.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if settingsManager.dictationMixedLanguageTerms {
                    DictationVocabularySettingsSection()
                        .disabled(!settingsManager.dictationEnabled)
                }

                Picker(l10n.t("dictation.overlayStyle"), selection: $settingsManager.dictationOverlayStyle) {
                    ForEach(DictationOverlayStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .disabled(!settingsManager.dictationEnabled)

                Toggle(l10n.t("dictation.playSounds"), isOn: $settingsManager.dictationPlaySounds)
                    .disabled(!settingsManager.dictationEnabled)

                if settingsManager.dictationPlaySounds {
                    HStack(spacing: 8) {
                        Picker(l10n.t("dictation.soundPreset"), selection: $settingsManager.dictationSoundPreset) {
                            ForEach(DictationSoundPreset.allCases) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        Button {
                            DictationService.previewSoundPreset(settingsManager.dictationSoundPreset)
                        } label: {
                            Image(systemName: "speaker.wave.2.fill")
                        }
                        .buttonStyle(.borderless)
                        .help(l10n.t("dictation.soundPreset.preview"))
                    }
                    .disabled(!settingsManager.dictationEnabled)
                    .onChange(of: settingsManager.dictationSoundPreset) { newPreset in
                        DictationService.previewSoundPreset(newPreset)
                    }

                    SoundVolumeRow(
                        title: l10n.t("dictation.soundVolume"),
                        volume: $settingsManager.dictationSoundVolume,
                        onPreview: {
                            DictationService.previewSoundPreset(settingsManager.dictationSoundPreset)
                        }
                    )
                    .disabled(!settingsManager.dictationEnabled)
                }

                Toggle(l10n.t("dictation.keepInClipboard"), isOn: $settingsManager.dictationKeepInClipboard)
                    .disabled(!settingsManager.dictationEnabled)

                Text(l10n.t("dictation.keepInClipboard.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(l10n.t(
                    settingsManager.dictationKey == .capsLock
                        ? "dictation.hint.toggle"
                        : (settingsManager.dictationActivationMode == .tapOrHold
                            ? "dictation.hint.tapOrHold"
                            : (settingsManager.dictationActivationMode == .holdToTalk
                                ? "dictation.hint.holdToTalk"
                                : "dictation.hint.toggle"))
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(l10n.t("dictation.whisper.title")) {
                Picker(l10n.t("dictation.engine.picker"), selection: $settingsManager.dictationEngineMode) {
                    ForEach(DictationEngineMode.allCases.filter(\.isAvailableOnCurrentOS)) { mode in
                        Text(dictationPickerTitle(for: mode)).tag(mode)
                    }
                }
                .disabled(!settingsManager.dictationEnabled)

                if settingsManager.dictationEngineMode.isTinyASR {
                    let missingPacks = tinyASREngine.missingPacks(
                        forLanguageCodes: settingsManager.enabledLayouts.map(\.languageCode)
                    )
                    localASRModelStatusCard(
                        title: TinyASRDictationEngine.displayTitle,
                        badgeText: l10n.t("dictation.tinyASR.recommendedBadge"),
                        state: tinyASRCardState,
                        downloadingKey: "dictation.tinyASR.downloading",
                        missingKey: "dictation.tinyASR.missing",
                        onDownload: { tinyASREngine.downloadModel() },
                        onCancel: { tinyASREngine.cancelDownload() }
                    )

                    if tinyASREngine.state.isReady && !missingPacks.isEmpty {
                        HStack {
                            Text(missingPacks.joined(separator: ", "))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(l10n.t("dictation.whisper.download")) {
                                tinyASREngine.downloadModel()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!settingsManager.dictationEnabled)
                        }
                    }

                    let tinyASRBytes = tinyASREngine.downloadedModelsSizeBytes
                    if tinyASRBytes > 0 {
                        HStack {
                            Text(String(format: l10n.t("models.diskUsage"), ByteCountFormatter.string(fromByteCount: tinyASRBytes, countStyle: .file)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !tinyASREngine.state.isBusy {
                                Button(l10n.t("dictation.tinyASR.delete"), role: .destructive) {
                                    tinyASREngine.deleteDownloadedModels()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                } else if settingsManager.dictationEngineMode.isParakeet {
                    localASRModelStatusCard(
                        title: ParakeetDictationEngine.displayTitle,
                        badgeText: nil,
                        state: parakeetCardState,
                        downloadingKey: "dictation.parakeet.downloading",
                        missingKey: "dictation.parakeet.missing",
                        onDownload: { parakeetEngine.downloadModel() },
                        onCancel: { parakeetEngine.cancelDownload() }
                    )

                    let parakeetBytes = parakeetEngine.downloadedModelsSizeBytes
                    if parakeetBytes > 0 {
                        HStack {
                            Text(String(format: l10n.t("models.diskUsage"), ByteCountFormatter.string(fromByteCount: parakeetBytes, countStyle: .file)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if parakeetEngine.hasDownloadedModels && !parakeetEngine.state.isBusy {
                                Button(l10n.t("dictation.parakeet.delete"), role: .destructive) {
                                    parakeetEngine.deleteDownloadedModels()
                                }
                                .controlSize(.small)
                            }
                        }
                    } else if parakeetEngine.hasDownloadedModels && !parakeetEngine.state.isBusy {
                        Button(l10n.t("dictation.parakeet.delete"), role: .destructive) {
                            parakeetEngine.deleteDownloadedModels()
                        }
                    }
                } else if settingsManager.dictationEngineMode.isWhisper {
                    whisperModelStatusCard

                    let whisperBytes = whisperEngine.downloadedModelsSizeBytes
                    if whisperBytes > 0 {
                        HStack {
                            Text(String(format: l10n.t("models.diskUsage"), ByteCountFormatter.string(fromByteCount: whisperBytes, countStyle: .file)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if whisperEngine.hasDownloadedModels && !whisperEngine.state.isBusy {
                                Button(l10n.t("dictation.whisper.delete"), role: .destructive) {
                                    whisperEngine.deleteDownloadedModels()
                                }
                                .controlSize(.small)
                            }
                        }
                    } else if whisperEngine.hasDownloadedModels && !whisperEngine.state.isBusy {
                        Button(l10n.t("dictation.whisper.delete"), role: .destructive) {
                            whisperEngine.deleteDownloadedModels()
                        }
                    }
                }

                if settingsManager.dictationEngineMode.supportsIdleUnload {
                    Picker(l10n.t("dictation.idleUnload"), selection: $settingsManager.dictationIdleUnloadMinutes) {
                        Text(l10n.t("dictation.idleUnload.never")).tag(0)
                        ForEach([2, 5, 15, 30], id: \.self) { minutes in
                            Text(String(format: l10n.t("dictation.idleUnload.minutes"), minutes)).tag(minutes)
                        }
                    }
                    .disabled(!settingsManager.dictationEnabled)

                    if settingsManager.dictationIdleUnloadMinutes > 0 {
                        Text(l10n.t("dictation.idleUnload.warning"))
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                dictationBackgroundDownloadStrip

                Text(l10n.t(
                    settingsManager.dictationEngineMode == .tinyASR
                        ? "dictation.engine.tinyASR.hint"
                        : (settingsManager.dictationEngineMode == .appleSpeechAnalyzer
                            ? "dictation.engine.appleSpeechAnalyzer.hint"
                            : (settingsManager.dictationEngineMode == .system
                                ? "dictation.engine.system.hint"
                                : (settingsManager.dictationEngineMode == .parakeetV3
                                    ? "dictation.engine.parakeetV3.hint"
                                    : "dictation.whisper.hint")))
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(l10n.t("dictation.permissions.title")) {
                HStack {
                    Text(l10n.t("dictation.permissions.mic"))
                    Spacer()
                    Text(l10n.t(micAuthorized ? "dictation.permissions.granted" : "dictation.permissions.missing"))
                        .foregroundStyle(micAuthorized ? Color.green : Color.orange)
                }

                HStack {
                    Text(l10n.t("dictation.permissions.speech"))
                    Spacer()
                    Text(l10n.t(speechAuthorized ? "dictation.permissions.granted" : "dictation.permissions.missing"))
                        .foregroundStyle(speechAuthorized ? Color.green : Color.orange)
                }

                if !micAuthorized || !speechAuthorized {
                    Button(l10n.t("dictation.permissions.openSettings")) {
                        let anchor = !micAuthorized ? "Privacy_Microphone" : "Privacy_SpeechRecognition"
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            refreshPermissionStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissionStatus()
        }
    }

    private func refreshPermissionStatus() {
        micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        speechAuthorized = SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    private func dictationPickerTitle(for mode: DictationEngineMode) -> String {
        let base = mode.displayName
        switch mode {
        case .tinyASR:
            switch tinyASREngine.state {
            case .ready:
                return "\(base) ✓"
            case .downloading(let progress):
                return "\(base) ↓ \(Int(progress * 100))%"
            case .error:
                return "\(base) ⚠"
            case .loading, .notReady:
                return base
            }
        case .appleSpeechAnalyzer, .system:
            return base
        case .parakeetV3:
            switch parakeetEngine.state {
            case .ready:
                return "\(base) ✓"
            case .downloading(let progress):
                return "\(base) ↓ \(Int(progress * 100))%"
            case .error:
                return "\(base) ⚠"
            case .loading, .notReady:
                return base
            }
        case .whisperBase, .whisperSmall, .whisperLarge:
            if case .downloading(let progress) = whisperEngine.state,
               whisperEngine.downloadingMode == mode {
                return "\(base) ↓ \(Int(progress * 100))%"
            }
            if whisperEngine.isModelDownloaded(for: mode) {
                return "\(base) ✓"
            }
            if case .error = whisperEngine.state,
               settingsManager.dictationEngineMode == mode {
                return "\(base) ⚠"
            }
            return base
        }
    }

    @ViewBuilder
    private var dictationBackgroundDownloadStrip: some View {
        if case .downloading(let progress) = tinyASREngine.state,
           !settingsManager.dictationEngineMode.isTinyASR {
            backgroundDownloadRow(
                title: TinyASRDictationEngine.displayTitle,
                progress: progress,
                onSelect: { settingsManager.dictationEngineMode = .tinyASR },
                onCancel: { tinyASREngine.cancelDownload() }
            )
        }
        if case .downloading(let progress) = parakeetEngine.state,
           !settingsManager.dictationEngineMode.isParakeet {
            backgroundDownloadRow(
                title: ParakeetDictationEngine.displayTitle,
                progress: progress,
                onSelect: { settingsManager.dictationEngineMode = .parakeetV3 },
                onCancel: { parakeetEngine.cancelDownload() }
            )
        }

        if case .downloading(let progress) = whisperEngine.state,
           let downloadingMode = whisperEngine.downloadingMode,
           settingsManager.dictationEngineMode != downloadingMode {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.blue)
                Button {
                    settingsManager.dictationEngineMode = downloadingMode
                } label: {
                    Text(downloadingMode.displayName)
                        .font(.caption)
                        .fontWeight(.medium)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 110)
                Text("\(Int(progress * 100))%")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button(l10n.t("ai.model.cancelDownload")) {
                    whisperEngine.cancelDownload()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.blue.opacity(0.08))
            .cornerRadius(8)
        }
    }

    @ViewBuilder
    private var whisperModelStatusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(whisperCardTitle)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(1)

                Spacer()

                whisperStatusBadge
            }

            if case .error(let message) = whisperEngine.state {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08))
                .cornerRadius(6)
            }

            switch whisperEngine.state {
            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                    HStack {
                        Text(l10n.t("dictation.whisper.downloading"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(l10n.t("ai.model.cancelDownload")) {
                            whisperEngine.cancelDownload()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            case .notReady:
                HStack {
                    Text(l10n.t("dictation.whisper.missing"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l10n.t("dictation.whisper.download")) {
                        whisperEngine.downloadModel(for: settingsManager.dictationEngineMode)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!settingsManager.dictationEnabled)
                }
            case .error:
                HStack {
                    Spacer()
                    Button(l10n.t("ai.model.retryDownload")) {
                        whisperEngine.downloadModel(for: settingsManager.dictationEngineMode)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!settingsManager.dictationEnabled)
                }
            case .loading, .ready:
                EmptyView()
            }
        }
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
        .cornerRadius(8)
    }

    private var whisperCardTitle: String {
        switch whisperEngine.state {
        case .ready(let modelName), .loading(let modelName):
            return modelName
        case .downloading, .notReady, .error:
            return whisperEngine.activeModelName ?? settingsManager.dictationEngineMode.displayName
        }
    }

    @ViewBuilder
    private var whisperStatusBadge: some View {
        switch whisperEngine.state {
        case .ready:
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                Text(l10n.t("ai.model.downloaded"))
                    .font(.caption2)
                    .fontWeight(.medium)
            }
            .foregroundStyle(.green)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.green.opacity(0.12))
            .clipShape(Capsule())
        case .loading:
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                Text(l10n.t("dictation.whisper.loading"))
                    .font(.caption2)
                    .fontWeight(.medium)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.12))
            .clipShape(Capsule())
        case .downloading(let progress):
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption2)
                Text("\(Int(progress * 100))%")
                    .font(.caption2)
                    .fontWeight(.medium)
                    .monospacedDigit()
            }
            .foregroundStyle(.blue)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.blue.opacity(0.12))
            .clipShape(Capsule())
        case .error:
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                Text(l10n.t("ai.model.status.error"))
                    .font(.caption2)
                    .fontWeight(.medium)
            }
            .foregroundStyle(.red)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.red.opacity(0.12))
            .clipShape(Capsule())
        case .notReady:
            Text(l10n.t("ai.model.status.notDownloaded"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.1))
                .clipShape(Capsule())
        }
    }

    private enum LocalASRCardState {
        case notReady
        case downloading(Double)
        case loading
        case ready
        case error(String)
    }

    private var tinyASRCardState: LocalASRCardState {
        switch tinyASREngine.state {
        case .notReady: return .notReady
        case .downloading(let p): return .downloading(p)
        case .loading: return .loading
        case .ready: return .ready
        case .error(let m): return .error(m)
        }
    }

    private var parakeetCardState: LocalASRCardState {
        switch parakeetEngine.state {
        case .notReady: return .notReady
        case .downloading(let p): return .downloading(p)
        case .loading: return .loading
        case .ready: return .ready
        case .error(let m): return .error(m)
        }
    }

    @ViewBuilder
    private func backgroundDownloadRow(
        title: String,
        progress: Double,
        onSelect: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.caption)
                .foregroundStyle(.blue)
            Button(action: onSelect) {
                Text(title)
                    .font(.caption)
                    .fontWeight(.medium)
            }
            .buttonStyle(.plain)
            ProgressView(value: progress, total: 1.0)
                .progressViewStyle(.linear)
                .frame(maxWidth: 110)
            Text("\(Int(progress * 100))%")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button(l10n.t("ai.model.cancelDownload"), action: onCancel)
                .buttonStyle(.bordered)
                .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.blue.opacity(0.08))
        .cornerRadius(8)
    }

    @ViewBuilder
    private func localASRModelStatusCard(
        title: String,
        badgeText: String?,
        state: LocalASRCardState,
        downloadingKey: String,
        missingKey: String,
        onDownload: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(1)

                if let badgeText {
                    Text(badgeText)
                        .font(.caption2)
                        .fontWeight(.medium)
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.12))
                        .clipShape(Capsule())
                }

                Spacer()

                localASRStatusBadge(state: state)
            }

            if case .error(let message) = state {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08))
                .cornerRadius(6)
            }

            switch state {
            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                    HStack {
                        Text(l10n.t(downloadingKey))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(l10n.t("ai.model.cancelDownload"), action: onCancel)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                }
            case .notReady:
                HStack {
                    Text(l10n.t(missingKey))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l10n.t("dictation.whisper.download"), action: onDownload)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!settingsManager.dictationEnabled)
                }
            case .error:
                HStack {
                    Spacer()
                    Button(l10n.t("ai.model.retryDownload"), action: onDownload)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!settingsManager.dictationEnabled)
                }
            case .loading, .ready:
                EmptyView()
            }
        }
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
        .cornerRadius(8)
    }

    @ViewBuilder
    private func localASRStatusBadge(state: LocalASRCardState) -> some View {
        switch state {
        case .ready:
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                Text(l10n.t("ai.model.downloaded"))
                    .font(.caption2)
                    .fontWeight(.medium)
            }
            .foregroundStyle(.green)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.green.opacity(0.12))
            .clipShape(Capsule())
        case .loading:
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                Text(l10n.t("dictation.whisper.loading"))
                    .font(.caption2)
                    .fontWeight(.medium)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.12))
            .clipShape(Capsule())
        case .downloading(let progress):
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption2)
                Text("\(Int(progress * 100))%")
                    .font(.caption2)
                    .fontWeight(.medium)
                    .monospacedDigit()
            }
            .foregroundStyle(.blue)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.blue.opacity(0.12))
            .clipShape(Capsule())
        case .error:
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                Text(l10n.t("ai.model.status.error"))
                    .font(.caption2)
                    .fontWeight(.medium)
            }
            .foregroundStyle(.red)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.red.opacity(0.12))
            .clipShape(Capsule())
        case .notReady:
            Text(l10n.t("ai.model.status.notDownloaded"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.1))
                .clipShape(Capsule())
        }
    }
}

// MARK: - General Settings Tab

struct GeneralSettingsTab: View {
    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var l10n: LocalizationManager
    @ObservedObject private var updateManager = UpdateManager.shared

    @State private var hasAccessibility = AccessibilityService.hasAccessibilityPermission
    @State private var showPermissionsGuide = false

    var body: some View {
        Form {
            // ── 1. Accessibility Permissions Status (Priority #1) ───
            Section {
                if hasAccessibility {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(.green)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t("permissions.active"))
                                .font(.body)
                                .fontWeight(.medium)
                            Text(l10n.t("permissions.activeDesc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button(l10n.t("permissions.openSystemSettings")) {
                            AccessibilityService.openAccessibilitySettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(.orange)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(l10n.t("permissions.accessibilityTitle"))
                                    .font(.body)
                                    .fontWeight(.semibold)
                                Text(l10n.t("permissions.notGranted"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button(l10n.t("permissions.grantAccess")) {
                                AccessibilityService.requestAccessibilityPermission()
                                hasAccessibility = AccessibilityService.hasAccessibilityPermission
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }

                        DisclosureGroup(l10n.t("permissions.guide"), isExpanded: $showPermissionsGuide) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(l10n.t("permissions.step1"))
                                Text(l10n.t("permissions.step2"))
                                Text(l10n.t("permissions.step3"))
                                Text(l10n.t("permissions.step4"))
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            // ── 2. Setup Wizard ─────────────────────────────────────
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 20))
                        .foregroundStyle(.tint)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(l10n.t("settings.setupWizard.title"))
                            .font(.body)
                            .fontWeight(.medium)
                        Text(l10n.t("settings.setupWizard.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button(l10n.t("settings.setupWizard.button")) {
                        NotificationCenter.default.post(name: NSNotification.Name("OpenOnboardingRequested"), object: nil)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.vertical, 2)
            }

            // ── 3. Appearance & Language ────────────────────────────
            Section {
                Picker(l10n.t("general.language"), selection: $l10n.currentLanguage) {
                    ForEach(LocalizationManager.availableLanguages, id: \.code) { lang in
                        Text(lang.name).tag(lang.code)
                    }
                }

                Picker(l10n.t("general.statusBarIcon"), selection: $settingsManager.statusBarIconStyle) {
                    ForEach(StatusBarIconStyle.allCases, id: \.self) { style in
                        Text(iconStyleDisplayName(style)).tag(style)
                    }
                }
            }

            // ── 4. System Integration ───────────────────────────────
            Section {
                Toggle(l10n.t("general.launchAtLogin"), isOn: $settingsManager.launchAtLogin)
                if LaunchAtLoginHelper.requiresApproval {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(l10n.t("general.launchAtLoginApprovalRequired"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button(l10n.t("general.openSystemSettings")) {
                            LaunchAtLoginHelper.openSystemSettings()
                        }
                        .font(.caption)
                        .buttonStyle(.link)
                    }
                }
                Toggle(l10n.t("general.playSound"), isOn: $settingsManager.playSounds)
                if settingsManager.playSounds {
                    SoundVolumeRow(
                        title: l10n.t("general.playSoundVolume"),
                        volume: $settingsManager.playSoundVolume,
                        showPreviewButton: true,
                        onPreview: {
                            settingsManager.playConversionFeedbackSound()
                        }
                    )
                }
                Toggle(l10n.t("general.showNotifications"), isOn: $settingsManager.showNotifications)
            }

            // ── 5. Updates ──────────────────────────────────────────
            Section(l10n.t("general.updates")) {
                Toggle(l10n.t("general.autoUpdateCheck"), isOn: $updateManager.automaticallyChecksForUpdates)
                if updateManager.automaticallyChecksForUpdates {
                    Toggle(l10n.t("general.autoUpdateDownload"), isOn: $updateManager.automaticallyDownloadsUpdates)
                }
                Text(l10n.t("general.updatesDesc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button(l10n.t("general.checkNow")) {
                    updateManager.checkForUpdates()
                }
                .disabled(!updateManager.canCheckForUpdates)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            settingsManager.refreshSystemLayouts()
            settingsManager.refreshLaunchAtLoginStatus()
            updateManager.refreshStatus()
            hasAccessibility = AccessibilityService.hasAccessibilityPermission
        }
    }

    private func iconStyleDisplayName(_ style: StatusBarIconStyle) -> String {
        switch style {
        case .languageBadge:
            let codes = settingsManager.enabledLayouts
                .map { $0.languageCode.uppercased() }
                .filter { !$0.isEmpty }
            var uniqueCodes: [String] = []
            for code in codes where !uniqueCodes.contains(code) {
                uniqueCodes.append(code)
            }
            let base = l10n.t("settings.iconStyle.languageBadge")
            if !uniqueCodes.isEmpty {
                let maxShown = 3
                let shown = uniqueCodes.prefix(maxShown).joined(separator: ", ")
                let suffix = uniqueCodes.count > maxShown ? "…" : ""
                return "\(base) (\(shown)\(suffix))"
            }
            return "\(base) (EN)"
        case .keyboardIcon:
            return l10n.t("settings.iconStyle.keyboardIcon")
        }
    }
}

// MARK: - Shortcuts Settings Tab

struct ShortcutsSettingsTab: View {
    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var l10n: LocalizationManager
    @Binding var targetSection: ShortcutSection?
    @State private var highlightedSection: ShortcutSection? = nil

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                // ── 1. Single Key Layout Switch ─────────────────────────
                Section {
                    Picker(l10n.t("layoutSwitchKey.current"), selection: $settingsManager.layoutSwitchKey) {
                        ForEach(LayoutSwitchKey.allCases) { key in
                            Text(key.displayName).tag(key)
                        }
                    }

                    Text(l10n.t("layoutSwitchKey.hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    sectionHeader(l10n.t("shortcuts.section.layoutSwitch"), section: .layoutSwitch)
                }
                .id(ShortcutSection.layoutSwitch)

                // ── 2. Text Conversion Shortcut ─────────────────────────
                Section {
                    Toggle(l10n.t("hotkey.useDoubleShift"), isOn: $settingsManager.useDoubleShift)

                    Text(l10n.t("hotkey.doubleShiftHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !settingsManager.useDoubleShift {
                        HStack {
                            Text(l10n.t("hotkey.customTitle"))
                            Spacer()
                            HotkeyRecorderView(
                                keyCode: $settingsManager.hotkeyKeyCode,
                                modifiers: Binding(
                                    get: { settingsManager.hotkeyModifierFlags },
                                    set: { settingsManager.hotkeyModifierFlags = $0 }
                                )
                            )
                            .environmentObject(l10n)
                        }
                        .padding(.top, 2)
                    }
                } header: {
                    sectionHeader(l10n.t("shortcuts.section.conversion"), section: .conversion)
                }
                .id(ShortcutSection.conversion)

                // ── 3. Autocompletion Shortcuts ─────────────────────────
                Section {
                    HStack {
                        Text(l10n.t("autocompletion.completeNextWord"))
                        Spacer()
                        Picker("", selection: $settingsManager.autoCompletionAcceptKey) {
                            ForEach(AutocompletionAcceptKey.allCases) { key in
                                Text(key.displayName).tag(key)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 170)
                    }

                    if settingsManager.autoCompletionAcceptKey == .custom {
                        AutocompletionKeyRecorderView(
                            keyCode: $settingsManager.autoCompletionCustomKeyCode,
                            modifiers: $settingsManager.autoCompletionCustomModifiers
                        )
                    }

                    HStack {
                        Text(l10n.t("autocompletion.triggerFullCompletion"))
                        Spacer()
                        Picker("", selection: $settingsManager.autoCompletionAcceptAllKey) {
                            ForEach(AutocompletionAcceptAllKey.allCases) { key in
                                Text(key.displayName).tag(key)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 170)
                    }

                    if settingsManager.autoCompletionAcceptAllKey == .custom {
                        AutocompletionKeyRecorderView(
                            keyCode: $settingsManager.autoCompletionCustomAcceptAllKeyCode,
                            modifiers: $settingsManager.autoCompletionCustomAcceptAllModifiers
                        )
                    }

                    HStack {
                        Text(l10n.t("autocompletion.whenEscapePressed"))
                        Spacer()
                        Picker("", selection: $settingsManager.autoCompletionEscapeAction) {
                            ForEach(AutocompletionEscapeAction.allCases) { action in
                                Text(action.displayName).tag(action)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 200)
                    }

                    Divider()
                        .padding(.vertical, 2)

                    AutocompletionKeyRecorderView(
                        title: l10n.t("autocompletion.forceActivate"),
                        keyCode: $settingsManager.autoCompletionForceActivateKeyCode,
                        modifiers: $settingsManager.autoCompletionForceActivateModifiers,
                        canClear: true,
                        enabled: $settingsManager.autoCompletionForceActivateEnabled
                    )

                    AutocompletionKeyRecorderView(
                        title: l10n.t("autocompletion.toggleCurrentApp"),
                        keyCode: $settingsManager.autoCompletionToggleCurrentAppKeyCode,
                        modifiers: $settingsManager.autoCompletionToggleCurrentAppModifiers,
                        canClear: true,
                        enabled: $settingsManager.autoCompletionToggleCurrentAppEnabled
                    )

                    AutocompletionKeyRecorderView(
                        title: l10n.t("autocompletion.toggleGlobally"),
                        keyCode: $settingsManager.autoCompletionToggleGlobalKeyCode,
                        modifiers: $settingsManager.autoCompletionToggleGlobalModifiers,
                        canClear: true,
                        enabled: $settingsManager.autoCompletionToggleGlobalEnabled
                    )
                } header: {
                    sectionHeader(l10n.t("shortcuts.section.completions"), section: .completions)
                }
                .id(ShortcutSection.completions)

                // ── 4. Voice Dictation Key ──────────────────────────────
                Section {
                    Picker(l10n.t("dictation.key"), selection: $settingsManager.dictationKey) {
                        ForEach(LayoutSwitchKey.allCases) { key in
                            Text(key.displayName).tag(key)
                        }
                    }

                    if settingsManager.dictationEnabled &&
                        settingsManager.dictationKey != .disabled &&
                        settingsManager.dictationKey == settingsManager.layoutSwitchKey {
                        Text(l10n.t("dictation.keyConflict"))
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    sectionHeader(l10n.t("shortcuts.section.dictation"), section: .dictation)
                }
                .id(ShortcutSection.dictation)

                // ── 5. Undo & Quick Revert ──────────────────────────────
                Section {
                    Toggle(l10n.t("shortcuts.revertOnBackspace"), isOn: $settingsManager.autoCorrectionRevertOnBackspace)
                    Text(l10n.t("shortcuts.revertOnBackspaceDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    sectionHeader(l10n.t("shortcuts.section.undo"), section: .undo)
                }
                .id(ShortcutSection.undo)
            }
            .formStyle(.grouped)
            .onAppear {
                scrollToTargetIfNeeded(proxy: proxy)
            }
            .onChange(of: targetSection) { _ in
                scrollToTargetIfNeeded(proxy: proxy)
            }
        }
    }

    @ViewBuilder
    private func sectionHeader(_ title: String, section: ShortcutSection) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .foregroundStyle(highlightedSection == section ? Color.accentColor : Color.primary)
            if highlightedSection == section {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: highlightedSection)
    }

    private func scrollToTargetIfNeeded(proxy: ScrollViewProxy) {
        guard let section = targetSection else { return }
        targetSection = nil
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(section, anchor: .top)
                highlightedSection = section
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                if highlightedSection == section {
                    withAnimation(.easeOut(duration: 0.35)) {
                        highlightedSection = nil
                    }
                }
            }
        }
    }
}

// MARK: - Auto-Correction Settings Tab

struct AutoCorrectionSettingsTab: View {
    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var l10n: LocalizationManager
    var openShortcuts: (ShortcutSection) -> Void = { _ in }

    var body: some View {
        Form {
            // ── Master Toggle ───────────────────────────────────────
            Section {
                Toggle(l10n.t("general.autoCorrectionEnabled"), isOn: $settingsManager.autoCorrectionEnabled)
                    .font(.headline)

                Text(l10n.t("general.autoCorrectionDesc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if settingsManager.autoCorrectionEnabled {
                // ── 1. Layout & Typos ───────────────────────────────
                Section(l10n.t("general.autoCorrectionGroup.layout")) {
                    Toggle(l10n.t("general.autoCorrectionSpellCheck"), isOn: $settingsManager.autoCorrectionUseSpellCheck)
                    Text(l10n.t("general.autoCorrectionSpellCheckDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("general.autoCorrectionSwitchLayout"), isOn: $settingsManager.autoCorrectionSwitchLayout)
                    Text(l10n.t("general.autoCorrectionSwitchLayoutDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("general.autoCorrectionFixTypos"), isOn: $settingsManager.autoCorrectionFixTypos)
                    Text(l10n.t("general.autoCorrectionFixTyposDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // ── 2. Capitalization & Letter Case ─────────────────
                Section(l10n.t("general.autoCorrectionGroup.casing")) {
                    Toggle(l10n.t("general.autoCorrectionCapitalizeSentences"), isOn: $settingsManager.autoCorrectionCapitalizeSentences)
                    Text(l10n.t("general.autoCorrectionCapitalizeSentencesDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("general.autoCorrectionFixTwoCapitals"), isOn: $settingsManager.autoCorrectionFixTwoInitialCapitals)
                    Text(l10n.t("general.autoCorrectionFixTwoCapitalsDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("general.autoCorrectionFixCapsLock"), isOn: $settingsManager.autoCorrectionFixCapsLockErrors)
                    Text(l10n.t("general.autoCorrectionFixCapsLockDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // ── 3. Smart Punctuation & Typography ───────────────
                Section(l10n.t("general.autoCorrectionGroup.punctuation")) {
                    Toggle(l10n.t("general.autoCorrectionCommaBeforeConjunctions"), isOn: $settingsManager.autoCorrectionCommaBeforeConjunctions)
                    Text(l10n.t("general.autoCorrectionCommaBeforeConjunctionsDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("general.autoCorrectionRemoveSpaceBeforePunctuation"), isOn: $settingsManager.autoCorrectionRemoveSpaceBeforePunctuation)
                    Text(l10n.t("general.autoCorrectionRemoveSpaceBeforePunctuationDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("general.autoCorrectionSmartDashesAndEllipsis"), isOn: $settingsManager.autoCorrectionSmartDashesAndEllipsis)
                    Text(l10n.t("general.autoCorrectionSmartDashesAndEllipsisDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("general.autoCorrectionEmojiShortcodes"), isOn: $settingsManager.autoCorrectionEmojiShortcodes)
                    Text(l10n.t("general.autoCorrectionEmojiShortcodesDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // ── 4. Thought Recovery Buffer (always accessible, works via hotkey even without real-time auto-correction) ──
            Section(l10n.t("general.thoughtRecovery")) {
                Toggle(l10n.t("general.thoughtRecoveryEnabled"), isOn: $settingsManager.thoughtRecoveryEnabled)

                Toggle(l10n.t("general.thoughtRecoveryPreview"), isOn: $settingsManager.thoughtRecoveryPreview)
                    .disabled(!settingsManager.thoughtRecoveryEnabled)

                Text(l10n.t("general.thoughtRecoveryHint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if settingsManager.recoveryCount > 0 {
                    HStack {
                        Text(l10n.t("general.recoveryStats"))
                            .font(.caption)
                        Spacer()
                        Text("\(settingsManager.recoveryCount) · \(l10n.t("general.recoveryRevertRate")) \(Int(settingsManager.recoveryRevertRate * 100))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // ── 5. Shortcuts Link ────────────────────────────────────
            Section(l10n.t("shortcuts.link.sectionTitle")) {
                ShortcutLinkRow(
                    title: l10n.t("shortcuts.section.undo"),
                    currentValue: settingsManager.autoCorrectionRevertOnBackspace ? "⌫ / ⌥Z" : l10n.t("layoutSwitchKey.disabled")
                ) {
                    openShortcuts(.undo)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Layouts & Dictionaries Settings Tab

struct LayoutsSettingsTab: View {
    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var l10n: LocalizationManager
    @ObservedObject private var dictionaryManager = DictionaryDownloadManager.shared
    var openShortcuts: (ShortcutSection) -> Void = { _ in }
    @State private var testInput: String = "ghbdtn"
    @State private var convertedPreview: String = ""

    var body: some View {
        Form {
            // ── 1. Installed System Layouts & Hunspell Dictionaries ──
            Section(l10n.t("layouts.title")) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(settingsManager.enabledLayouts) { layout in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: "keyboard")
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(layout.localizedName)
                                        .font(.body)
                                        .fontWeight(.medium)
                                    Text(layout.id)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(layout.languageCode.uppercased())
                                    .font(.caption2)
                                    .fontWeight(.semibold)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.12))
                                    .clipShape(Capsule())
                            }

                            // Dictionary status & action row
                            let status = dictionaryManager.status(for: layout.languageCode)
                            let dlState = dictionaryManager.downloadStates[layout.languageCode.lowercased()] ?? .idle

                            HStack(spacing: 6) {
                                switch status {
                                case .systemProvided:
                                    Image(systemName: "checkmark.seal")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(l10n.t("layouts.dict.system"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)

                                case .installed:
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.green)
                                    Text(l10n.t("layouts.dict.installed"))
                                        .font(.caption2)
                                        .foregroundStyle(.green)
                                    Spacer()
                                    Button {
                                        dictionaryManager.openSpellingDirectory()
                                    } label: {
                                        Image(systemName: "folder")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.borderless)
                                    .help(l10n.t("layouts.dict.openFolder"))

                                case .availableForDownload(let dict):
                                    switch dlState {
                                    case .downloading(let progress):
                                        ProgressView(value: progress)
                                            .frame(width: 50)
                                            .scaleEffect(0.7)
                                        Text(l10n.t("layouts.dict.downloading"))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)

                                    case .completed:
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.green)
                                        Text(l10n.t("layouts.dict.installed"))
                                            .font(.caption2)
                                            .foregroundStyle(.green)

                                    case .failed(let err):
                                        Image(systemName: "exclamationmark.triangle")
                                            .font(.caption2)
                                            .foregroundStyle(.red)
                                        Text(err)
                                            .font(.caption2)
                                            .foregroundStyle(.red)
                                            .lineLimit(1)
                                        Spacer()
                                        Button(l10n.t("layouts.dict.retry")) {
                                            Task { await dictionaryManager.downloadDictionary(for: dict) }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)

                                    case .idle:
                                        Image(systemName: "exclamationmark.circle")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                        Text(l10n.t("layouts.dict.missing"))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Button {
                                            Task { await dictionaryManager.downloadDictionary(for: dict) }
                                        } label: {
                                            HStack(spacing: 3) {
                                                Image(systemName: "arrow.down.circle")
                                                Text("\(l10n.t("layouts.dict.download")) (~\(String(format: "%.1f", dict.approximateSizeMB)) \(l10n.t("common.mb")))")
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.mini)
                                    }

                                case .unsupported:
                                    Image(systemName: "questionmark.circle")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(l10n.t("layouts.dict.notAvailable"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.leading, 24)
                            .padding(.top, 1)
                        }
                        .padding(.vertical, 2)
                    }

                    Divider()
                        .padding(.vertical, 2)

                    HStack {
                        Button(l10n.t("layouts.dict.openFolder")) {
                            dictionaryManager.openSpellingDirectory()
                        }
                        .buttonStyle(.link)
                        .font(.caption)

                        Spacer()

                        Button(l10n.t("layouts.refresh")) {
                            settingsManager.refreshSystemLayouts()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.top, 2)
                }
                .padding(.vertical, 4)
            }

            // ── 2. Conversion Behavior ──────────────────────────────
            Section(l10n.t("layouts.section.conversion")) {
                Picker(l10n.t("general.smartConversion"), selection: $settingsManager.smartConversionMode) {
                    ForEach(SmartConversionMode.allCases, id: \.self) { mode in
                        Text(smartModeDisplayName(mode)).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)

                Text(smartModeDescription(settingsManager.smartConversionMode))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()
                    .padding(.vertical, 4)

                Picker(l10n.t("general.layoutSwitch"), selection: $settingsManager.layoutSwitchMode) {
                    ForEach(LayoutSwitchMode.allCases, id: \.self) { mode in
                        Text(layoutSwitchModeDisplayName(mode)).tag(mode)
                    }
                }

                Text(layoutSwitchModeDescription(settingsManager.layoutSwitchMode))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()
                    .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 6) {
                    Text(l10n.t("setup.tab.testConversion"))
                        .font(.subheadline)
                        .fontWeight(.medium)

                    HStack(spacing: 8) {
                        TextField(l10n.t("setup.tab.testConversionPlaceholder"), text: $testInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { applyTestConversion() }
                            .onChange(of: testInput) { newValue in
                                updateTestConversion(for: newValue)
                            }

                        Button(action: applyTestConversion) {
                            Label(l10n.t("onboarding.step3.convert"), systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(testInput.isEmpty)
                    }

                    if !convertedPreview.isEmpty {
                        HStack {
                            Text(l10n.t("setup.tab.testConversionResult"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(convertedPreview)
                                .font(.system(.body, design: .monospaced))
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }

            // ── 3. Shortcuts Links ──────────────────────────────────
            Section(l10n.t("shortcuts.link.sectionTitle")) {
                ShortcutLinkRow(
                    title: l10n.t("shortcuts.section.layoutSwitch"),
                    currentValue: settingsManager.layoutSwitchKey.displayName
                ) {
                    openShortcuts(.layoutSwitch)
                }

                ShortcutLinkRow(
                    title: l10n.t("shortcuts.section.conversion"),
                    currentValue: settingsManager.hotkeyDescription
                ) {
                    openShortcuts(.conversion)
                }
            }

            // ── 4. User Dictionary & Learned Words ───────────────────
            Section {
                UserDictionarySettingsSection()
            }
        }
        .formStyle(.grouped)
        .onAppear {
            settingsManager.refreshSystemLayouts()
            updateTestConversion(for: testInput)
        }
    }

    private func smartModeDisplayName(_ mode: SmartConversionMode) -> String {
        switch mode {
        case .lastWord: return l10n.t("smartMode.lastWord.name")
        case .greedyLine: return l10n.t("smartMode.greedyLine.name")
        case .disabled: return l10n.t("smartMode.disabled.name")
        }
    }

    private func smartModeDescription(_ mode: SmartConversionMode) -> String {
        switch mode {
        case .lastWord: return l10n.t("smartMode.lastWord.desc")
        case .greedyLine: return l10n.t("smartMode.greedyLine.desc")
        case .disabled: return l10n.t("smartMode.disabled.desc")
        }
    }

    private func layoutSwitchModeDisplayName(_ mode: LayoutSwitchMode) -> String {
        switch mode {
        case .always: return l10n.t("layoutSwitchMode.always.name")
        case .ifLastWordConverted: return l10n.t("layoutSwitchMode.ifLastWord.name")
        case .ifAnyWordConverted: return l10n.t("layoutSwitchMode.ifAnyWord.name")
        case .never: return l10n.t("layoutSwitchMode.never.name")
        }
    }

    private func layoutSwitchModeDescription(_ mode: LayoutSwitchMode) -> String {
        switch mode {
        case .always: return l10n.t("layoutSwitchMode.always.desc")
        case .ifLastWordConverted: return l10n.t("layoutSwitchMode.ifLastWord.desc")
        case .ifAnyWordConverted: return l10n.t("layoutSwitchMode.ifAnyWord.desc")
        case .never: return l10n.t("layoutSwitchMode.never.desc")
        }
    }

    private func applyTestConversion() {
        guard !testInput.isEmpty else { return }
        updateTestConversion(for: testInput)
        let converted = convertedPreview
        if !converted.isEmpty && converted != testInput {
            testInput = converted
            updateTestConversion(for: converted)
        }
    }

    private func updateTestConversion(for text: String) {
        let active = settingsManager.enabledLayouts
        let candidateIDs = active.map(\.id)
        let detected = LayoutMapper.detectSourceLayout(text: text, candidateLayouts: candidateIDs)
        let sourceID = detected ?? active.first?.id ?? "com.apple.keylayout.US"
        let targetID = active.first(where: { $0.id != sourceID })?.id ?? "com.apple.keylayout.Russian"
        convertedPreview = LayoutMapper.convert(text: text, from: sourceID, to: targetID) ?? text
    }
}

// MARK: - About Settings Tab

struct AboutSettingsTab: View {
    @EnvironmentObject var l10n: LocalizationManager
    @ObservedObject private var updateManager = UpdateManager.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    .padding(.top, 10)

                VStack(spacing: 4) {
                    Text(l10n.t("about.appName"))
                        .font(.title2)
                        .fontWeight(.bold)

                    Text(String(format: l10n.t("about.versionFormat"), Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.17"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Text(l10n.t("about.tab.description"))
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 420)

                Divider()
                    .frame(maxWidth: 360)

                VStack(spacing: 8) {
                    Text(l10n.t("about.howToUse"))
                        .font(.headline)

                    VStack(alignment: .leading, spacing: 6) {
                        Label(l10n.t("about.step1"), systemImage: "1.circle")
                        Label(l10n.t("about.step2"), systemImage: "2.circle")
                        Label(l10n.t("about.step3"), systemImage: "3.circle")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Divider()
                    .frame(maxWidth: 360)

                HStack(spacing: 16) {
                    Link(l10n.t("about.github"), destination: URL(string: "https://github.com/luksiko/dopishi")!)
                        .font(.caption)

                    Text("•")
                        .foregroundStyle(.secondary)

                    Text(l10n.t("about.license"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button(l10n.t("general.checkNow")) {
                    updateManager.checkForUpdates()
                }
                .disabled(!updateManager.canCheckForUpdates)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
    }
}

// MARK: - Compatibility Aliases for Previous Views

typealias LayoutSettingsTab = LayoutsSettingsTab
typealias HotkeySettingsTab = ShortcutsSettingsTab

// MARK: - User Dictionary Settings Section

struct UserDictionarySettingsSection: View {
    @ObservedObject var userDictionary = UserDictionary.shared
    @EnvironmentObject var l10n: LocalizationManager
    @State private var newWord: String = ""
    @State private var searchText: String = ""
    @State private var isExpanded: Bool = false
    @State private var showClearAlert: Bool = false

    var filteredWords: [String] {
        let all = userDictionary.learnedWordsList
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text(l10n.t("general.userDictionaryDesc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    TextField(l10n.t("general.userDictionaryAddPlaceholder"), text: $newWord)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            addWord()
                        }

                    Button(l10n.t("general.userDictionaryAdd")) {
                        addWord()
                    }
                    .disabled(!userDictionary.canLearn(newWord))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if userDictionary.words.isEmpty {
                    Text(l10n.t("general.userDictionaryEmpty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    if userDictionary.words.count > 6 {
                        HStack {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.secondary)
                                .font(.caption)
                            TextField(l10n.t("common.search"), text: $searchText)
                                .textFieldStyle(.plain)
                                .font(.caption)
                            if !searchText.isEmpty {
                                Button {
                                    searchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(5)
                        .background(Color(NSColor.controlBackgroundColor))
                        .cornerRadius(6)
                    }

                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(filteredWords, id: \.self) { word in
                                HStack {
                                    Text(word)
                                        .font(.system(.body, design: .monospaced))
                                    Spacer()
                                    Button {
                                        userDictionary.forget(word)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(l10n.t("common.delete"))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.secondary.opacity(0.06))
                                .cornerRadius(4)
                            }
                        }
                    }
                    .frame(maxHeight: 180)

                    HStack {
                        Spacer()
                        Button(role: .destructive) {
                            showClearAlert = true
                        } label: {
                            Text(l10n.t("general.userDictionaryClearAll"))
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            HStack {
                Text(l10n.t("general.userDictionary"))
                Spacer()
                Text(l10n.t("general.userDictionaryCount").replacingOccurrences(of: "%d", with: "\(userDictionary.words.count)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .alert(l10n.t("general.userDictionaryClearConfirmTitle"), isPresented: $showClearAlert) {
            Button(l10n.t("common.cancel"), role: .cancel) { }
            Button(l10n.t("general.userDictionaryClearAll"), role: .destructive) {
                userDictionary.removeAll()
            }
        } message: {
            Text(l10n.t("general.userDictionaryClearConfirmMessage"))
        }
    }

    private func addWord() {
        let trimmed = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        if userDictionary.learn(trimmed) {
            newWord = ""
        }
    }
}

// MARK: - Dictation Mixed-Language Vocabulary Section

struct DictationVocabularySettingsSection: View {
    @ObservedObject var vocabularyStore = DictationVocabularyStore.shared
    @EnvironmentObject var l10n: LocalizationManager
    @State private var isExpanded = false
    @State private var newTerm = ""
    @State private var newVariants = ""
    @State private var showClearAlert = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text(l10n.t("dictation.vocabulary.desc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    TextField(l10n.t("dictation.vocabulary.termPlaceholder"), text: $newTerm)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 120)
                        .onSubmit {
                            addEntry()
                        }

                    TextField(l10n.t("dictation.vocabulary.variantsPlaceholder"), text: $newVariants)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            addEntry()
                        }

                    Button(l10n.t("dictation.vocabulary.add")) {
                        addEntry()
                    }
                    .disabled(!vocabularyStore.canAdd(replacement: newTerm))
                }

                if vocabularyStore.userEntries.isEmpty {
                    Text(l10n.t("dictation.vocabulary.empty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(vocabularyStore.userEntries) { entry in
                                HStack(spacing: 8) {
                                    Text(entry.replacement)
                                        .font(.system(.body, design: .monospaced).weight(.medium))
                                    if !entry.spokenVariants.isEmpty {
                                        Text(entry.spokenVariants.joined(separator: ", "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button {
                                        vocabularyStore.remove(id: entry.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.secondary.opacity(0.06))
                                .cornerRadius(4)
                            }
                        }
                    }
                    .frame(maxHeight: 160)

                    HStack {
                        Spacer()
                        Button(role: .destructive) {
                            showClearAlert = true
                        } label: {
                            Text(l10n.t("dictation.vocabulary.clearAll"))
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            HStack {
                Text(l10n.t("dictation.vocabulary.title"))
                Spacer()
                Text(l10n.t("dictation.vocabulary.count").replacingOccurrences(of: "%d", with: "\(vocabularyStore.userEntries.count)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .alert(l10n.t("dictation.vocabulary.clearConfirmTitle"), isPresented: $showClearAlert) {
            Button(l10n.t("common.cancel"), role: .cancel) { }
            Button(l10n.t("dictation.vocabulary.clearAll"), role: .destructive) {
                vocabularyStore.removeAll()
            }
        } message: {
            Text(l10n.t("dictation.vocabulary.clearConfirmMessage"))
        }
    }

    private func addEntry() {
        let variants = newVariants
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if vocabularyStore.add(replacement: newTerm, spokenVariants: variants) {
            newTerm = ""
            newVariants = ""
        }
    }
}

private struct SoundVolumeRow: View {
    let title: String
    @Binding var volume: Double
    var showPreviewButton: Bool = false
    let onPreview: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer()
            Image(systemName: "speaker.fill")
                .foregroundStyle(.secondary)
                .font(.caption)
            Slider(
                value: $volume,
                in: 0.05...1.0,
                step: 0.05,
                onEditingChanged: { editing in
                    if !editing {
                        onPreview()
                    }
                }
            )
            .frame(width: 140)
            Image(systemName: "speaker.wave.3.fill")
                .foregroundStyle(.secondary)
                .font(.caption)
            Text("\(Int(round(volume * 100)))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
            if showPreviewButton {
                Button(action: onPreview) {
                    Image(systemName: "speaker.wave.2.fill")
                }
                .buttonStyle(.borderless)
            }
        }
    }
}
