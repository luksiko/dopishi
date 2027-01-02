import Foundation
import SwiftUI
import Carbon
import ServiceManagement

// MARK: - Smart Conversion Mode
/// Determines behavior when no text is selected and the hotkey is pressed

enum SmartConversionMode: Int, CaseIterable, Codable {
    case lastWord = 0      // Convert only last word (current behavior)
    case greedyLine = 1    // Select to line start, find boundary, convert wrong-layout tail
    case disabled = 2      // No smart conversion — only works with explicit selection
    
    @MainActor var displayName: String {
        let l10n = LocalizationManager.shared
        switch self {
        case .lastWord: return l10n.t("smartMode.lastWord.name")
        case .greedyLine: return l10n.t("smartMode.greedyLine.name")
        case .disabled: return l10n.t("smartMode.disabled.name")
        }
    }
    
    @MainActor var description: String {
        let l10n = LocalizationManager.shared
        switch self {
        case .lastWord: return l10n.t("smartMode.lastWord.desc")
        case .greedyLine: return l10n.t("smartMode.greedyLine.desc")
        case .disabled: return l10n.t("smartMode.disabled.desc")
        }
    }
}

// MARK: - Layout Switch Mode
/// Controls whether the keyboard layout is automatically switched after a hotkey-triggered conversion

enum LayoutSwitchMode: Int, CaseIterable, Codable {
    case always = 0           // Always switch layout when hotkey is pressed
    case ifLastWordConverted = 1  // Switch if the last word was in wrong layout and got reconverted
    case ifAnyWordConverted = 2   // Switch if any word in the converted text needed reconversion
    case never = 3            // Never switch layout after conversion
    
    @MainActor var displayName: String {
        let l10n = LocalizationManager.shared
        switch self {
        case .always: return l10n.t("layoutSwitchMode.always.name")
        case .ifLastWordConverted: return l10n.t("layoutSwitchMode.ifLastWord.name")
        case .ifAnyWordConverted: return l10n.t("layoutSwitchMode.ifAnyWord.name")
        case .never: return l10n.t("layoutSwitchMode.never.name")
        }
    }
    
    @MainActor var description: String {
        let l10n = LocalizationManager.shared
        switch self {
        case .always: return l10n.t("layoutSwitchMode.always.desc")
        case .ifLastWordConverted: return l10n.t("layoutSwitchMode.ifLastWord.desc")
        case .ifAnyWordConverted: return l10n.t("layoutSwitchMode.ifAnyWord.desc")
        case .never: return l10n.t("layoutSwitchMode.never.desc")
        }
    }
}

// MARK: - Status Bar Icon Style
/// Style of the icon displayed in the macOS status bar (menu bar)

enum StatusBarIconStyle: Int, CaseIterable, Codable {
    case languageBadge = 0 // Language code in a frame (e.g. RU, EN)
    case keyboardIcon = 1  // System keyboard icon
    
    @MainActor var displayName: String {
        let l10n = LocalizationManager.shared
        switch self {
        case .languageBadge:
            let codes = SettingsManager.shared.enabledLayouts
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

// MARK: - Settings Manager
// Persists user preferences via UserDefaults

@MainActor
final class SettingsManager: ObservableObject {
    
    static let shared = SettingsManager()
    
    private let defaults = UserDefaults.standard
    
    // MARK: - Published Properties
    
    @Published var enabledLayouts: [KeyboardLayout] {
        didSet {
            saveLayouts()
            NotificationCenter.default.post(name: .enabledLayoutsDidChange, object: nil)
        }
    }
    
    /// true = double-shift mode, false = regular modifier+key hotkey
    @Published var useDoubleShift: Bool {
        didSet {
            defaults.set(useDoubleShift, forKey: Keys.useDoubleShift)
            NotificationCenter.default.post(name: .hotkeySettingsChanged, object: nil)
        }
    }
    
    @Published var hotkeyKeyCode: UInt16 {
        didSet {
            defaults.set(Int(hotkeyKeyCode), forKey: Keys.hotkeyKeyCode)
            if !useDoubleShift {
                NotificationCenter.default.post(name: .hotkeySettingsChanged, object: nil)
            }
        }
    }
    
    @Published var hotkeyModifiers: UInt {
        didSet {
            defaults.set(hotkeyModifiers, forKey: Keys.hotkeyModifiers)
            if !useDoubleShift {
                NotificationCenter.default.post(name: .hotkeySettingsChanged, object: nil)
            }
        }
    }
    
    /// Dedicated single key for toggling/cycling keyboard layout directly
    @Published var layoutSwitchKey: LayoutSwitchKey {
        didSet {
            defaults.set(layoutSwitchKey.rawValue, forKey: Keys.layoutSwitchKey)
            NotificationCenter.default.post(name: .layoutSwitchKeyChanged, object: nil)
        }
    }

    /// Master toggle for voice dictation feature
    @Published var dictationEnabled: Bool {
        didSet {
            defaults.set(dictationEnabled, forKey: Keys.dictationEnabled)
            NotificationCenter.default.post(name: .dictationKeyChanged, object: nil)
        }
    }

    /// Dedicated single key for toggling voice dictation (SFSpeechRecognizer)
    @Published var dictationKey: LayoutSwitchKey {
        didSet {
            defaults.set(dictationKey.rawValue, forKey: Keys.dictationKey)
            NotificationCenter.default.post(name: .dictationKeyChanged, object: nil)
        }
    }

    /// Activation format for voice dictation (tap-or-hold hybrid, hold-to-talk, or press-to-toggle)
    @Published var dictationActivationMode: DictationActivationMode {
        didSet {
            defaults.set(dictationActivationMode.rawValue, forKey: Keys.dictationActivationMode)
            NotificationCenter.default.post(name: .dictationKeyChanged, object: nil)
        }
    }

    /// When enabled, strips common hesitation filler words (e.g. "um", "uh", "эээ", "ммм") deterministically.
    @Published var dictationRemoveFillers: Bool {
        didSet {
            defaults.set(dictationRemoveFillers, forKey: Keys.dictationRemoveFillers)
        }
    }

    /// When enabled, converts spoken formatting commands ("new line", "new paragraph", "bullet point") into formatting.
    @Published var dictationSpokenFormatting: Bool {
        didSet {
            defaults.set(dictationSpokenFormatting, forKey: Keys.dictationSpokenFormatting)
        }
    }

    /// When enabled, reactivates the app that was focused when dictation started before pasting the final text.
    @Published var dictationReturnToApp: Bool {
        didSet {
            defaults.set(dictationReturnToApp, forKey: Keys.dictationReturnToApp)
        }
    }

    /// Minutes of idle time before unloading local ASR models from memory. 0 = never unload.
    @Published var dictationIdleUnloadMinutes: Int {
        didSet {
            defaults.set(dictationIdleUnloadMinutes, forKey: Keys.dictationIdleUnloadMinutes)
            DictationService.shared.rescheduleIdleUnloadIfNeeded()
        }
    }

    /// When enabled, inserts partial transcript deltas while speaking instead of inserting once at the end.
    @Published var dictationLiveTyping: Bool {
        didSet {
            defaults.set(dictationLiveTyping, forKey: Keys.dictationLiveTyping)
        }
    }

    /// When enabled (and a local AI model is loaded), polishes punctuation and capitalization after dictation finishes.
    @Published var dictationAIPunctuation: Bool {
        didSet {
            defaults.set(dictationAIPunctuation, forKey: Keys.dictationAIPunctuation)
        }
    }

    /// When enabled, restores English technical terms and abbreviations inside mixed RU/EN dictation transcripts.
    @Published var dictationMixedLanguageTerms: Bool {
        didSet {
            defaults.set(dictationMixedLanguageTerms, forKey: Keys.dictationMixedLanguageTerms)
        }
    }

    /// When enabled, leaves the dictated text in the clipboard instead of restoring the previous contents.
    @Published var dictationKeepInClipboard: Bool {
        didSet {
            defaults.set(dictationKeepInClipboard, forKey: Keys.dictationKeepInClipboard)
        }
    }

    /// Selected speech recognition backend for dictation (TinyASR, macOS built-in, Parakeet, or Whisper).
    @Published var dictationEngineMode: DictationEngineMode {
        didSet {
            defaults.set(dictationEngineMode.rawValue, forKey: Keys.dictationEngineMode)
            guard dictationEngineMode != oldValue else { return }
            switch oldValue {
            case .tinyASR:
                TinyASRDictationEngine.shared.unload()
            case .parakeetV3:
                ParakeetDictationEngine.shared.unload()
            case .whisperBase, .whisperSmall, .whisperLarge:
                WhisperDictationEngine.shared.unload()
            case .appleSpeechAnalyzer, .system:
                break
            }
            switch dictationEngineMode {
            case .tinyASR:
                TinyASRDictationEngine.shared.refreshDiscoveredModel()
            case .parakeetV3:
                ParakeetDictationEngine.shared.refreshDiscoveredModel()
            case .whisperBase, .whisperSmall, .whisperLarge:
                WhisperDictationEngine.shared.refreshDiscoveredModel(for: dictationEngineMode)
            case .appleSpeechAnalyzer, .system:
                break
            }
        }
    }
    
    private var isSyncingLaunchAtLogin = false

    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: Keys.launchAtLogin)
            if !isSyncingLaunchAtLogin {
                LaunchAtLoginHelper.setLaunchAtLogin(launchAtLogin)
            }
        }
    }
    
    @Published var showNotifications: Bool {
        didSet { defaults.set(showNotifications, forKey: Keys.showNotifications) }
    }
    
    @Published var playSounds: Bool {
        didSet { defaults.set(playSounds, forKey: Keys.playSounds) }
    }

    @Published var playSoundVolume: Double {
        didSet { defaults.set(playSoundVolume, forKey: Keys.playSoundVolume) }
    }

    @Published var dictationPlaySounds: Bool {
        didSet { defaults.set(dictationPlaySounds, forKey: Keys.dictationPlaySounds) }
    }

    @Published var dictationSoundVolume: Double {
        didSet { defaults.set(dictationSoundVolume, forKey: Keys.dictationSoundVolume) }
    }

    static func clampedSoundVolume(_ value: Double) -> Float {
        Float(min(1.0, max(0.0, value)))
    }

    @MainActor func playConversionFeedbackSound() {
        guard let sound = NSSound(named: .init("Tink")) else { return }
        sound.volume = Self.clampedSoundVolume(playSoundVolume)
        sound.stop()
        sound.play()
    }

    @Published var dictationSoundPreset: DictationSoundPreset {
        didSet { defaults.set(dictationSoundPreset.rawValue, forKey: Keys.dictationSoundPreset) }
    }

    @Published var dictationOverlayStyle: DictationOverlayStyle {
        didSet { defaults.set(dictationOverlayStyle.rawValue, forKey: Keys.dictationOverlayStyle) }
    }
    
    @Published var smartConversionMode: SmartConversionMode {
        didSet { defaults.set(smartConversionMode.rawValue, forKey: Keys.smartConversionMode) }
    }
    
    @Published var layoutSwitchMode: LayoutSwitchMode {
        didSet { defaults.set(layoutSwitchMode.rawValue, forKey: Keys.layoutSwitchMode) }
    }
    
    @Published var conversionCount: Int {
        didSet { defaults.set(conversionCount, forKey: Keys.conversionCount) }
    }
    
    /// Whether conversion logging is enabled. Default: OFF (privacy first).
    @Published var loggingEnabled: Bool {
        didSet { defaults.set(loggingEnabled, forKey: Keys.loggingEnabled) }
    }
    
    /// Max number of log entries to keep. 0 = unlimited. Default: 100.
    @Published var logMaxEntries: Int {
        didSet {
            defaults.set(logMaxEntries, forKey: Keys.logMaxEntries)
            if logMaxEntries > 0 {
                ConversionLogStore.shared.trimToMaxEntries(logMaxEntries)
            }
        }
    }
    
    /// Whether auto-correction on word boundary (space/enter/punctuation) is enabled.
    @Published var autoCorrectionEnabled: Bool {
        didSet {
            defaults.set(autoCorrectionEnabled, forKey: Keys.autoCorrectionEnabled)
            NotificationCenter.default.post(name: .autoCorrectionSettingsChanged, object: nil)
        }
    }
    
    /// Whether to use NSSpellChecker to validate converted words (reduces false positives).
    @Published var autoCorrectionUseSpellCheck: Bool {
        didSet { defaults.set(autoCorrectionUseSpellCheck, forKey: Keys.autoCorrectionUseSpellCheck) }
    }
    
    /// Whether to switch the keyboard layout after auto-correction.
    @Published var autoCorrectionSwitchLayout: Bool {
        didSet { defaults.set(autoCorrectionSwitchLayout, forKey: Keys.autoCorrectionSwitchLayout) }
    }

    /// Whether to fix two initial capitals in words (e.g. "ПРобую" -> "Пробую", "THis" -> "This"). Default: true.
    @Published var autoCorrectionFixTwoInitialCapitals: Bool {
        didSet { defaults.set(autoCorrectionFixTwoInitialCapitals, forKey: Keys.autoCorrectionFixTwoInitialCapitals) }
    }

    /// Whether to capitalize the first letter after a period or sentence start. Default: true.
    @Published var autoCorrectionCapitalizeSentences: Bool {
        didSet { defaults.set(autoCorrectionCapitalizeSentences, forKey: Keys.autoCorrectionCapitalizeSentences) }
    }

    /// Whether to insert a comma before coordinating conjunctions «а» and «но». Default: true.
    @Published var autoCorrectionCommaBeforeConjunctions: Bool {
        didSet { defaults.set(autoCorrectionCommaBeforeConjunctions, forKey: Keys.autoCorrectionCommaBeforeConjunctions) }
    }

    /// Whether to remove accidental space before punctuation marks (e.g. "слово ," -> "слово,"). Default: true.
    @Published var autoCorrectionRemoveSpaceBeforePunctuation: Bool {
        didSet { defaults.set(autoCorrectionRemoveSpaceBeforePunctuation, forKey: Keys.autoCorrectionRemoveSpaceBeforePunctuation) }
    }

    /// Whether to replace double hyphens "--" with em-dash "—" and triple dots "..." with ellipsis "…". Default: true.
    @Published var autoCorrectionSmartDashesAndEllipsis: Bool {
        didSet { defaults.set(autoCorrectionSmartDashesAndEllipsis, forKey: Keys.autoCorrectionSmartDashesAndEllipsis) }
    }

    /// Whether to fix accidental Caps Lock typing (e.g. "пРИВЕТ" -> "Привет", "hELLO" -> "Hello"). Default: true.
    @Published var autoCorrectionFixCapsLockErrors: Bool {
        didSet { defaults.set(autoCorrectionFixCapsLockErrors, forKey: Keys.autoCorrectionFixCapsLockErrors) }
    }

    /// Whether to fix single-edit mechanical typos in words on the fly (e.g. "большоей" -> "большой", "поставитьл" -> "поставить"). Default: true.
    @Published var autoCorrectionFixTypos: Bool {
        didSet { defaults.set(autoCorrectionFixTypos, forKey: Keys.autoCorrectionFixTypos) }
    }

    /// Whether to replace emoji shortcodes like :fire: or :огонь: or :jujym: with Unicode emojis. Default: true.
    @Published var autoCorrectionEmojiShortcodes: Bool {
        didSet { defaults.set(autoCorrectionEmojiShortcodes, forKey: Keys.autoCorrectionEmojiShortcodes) }
    }

    /// Whether pressing Backspace immediately after an auto-correction reverts it and adds the word to the user dictionary. Default: true.
    @Published var autoCorrectionRevertOnBackspace: Bool {
        didSet { defaults.set(autoCorrectionRevertOnBackspace, forKey: Keys.autoCorrectionRevertOnBackspace) }
    }

    /// Whether real-time word autocompletion HUD is enabled. Default: true.
    @Published var autoCompletionEnabled: Bool {
        didSet {
            defaults.set(autoCompletionEnabled, forKey: Keys.autoCompletionEnabled)
            NotificationCenter.default.post(name: .autoCompletionSettingsChanged, object: nil)
        }
    }

    /// Key used to accept autocompletion suggestion. Default: .tab.
    @Published var autoCompletionAcceptKey: AutocompletionAcceptKey {
        didSet {
            defaults.set(autoCompletionAcceptKey.rawValue, forKey: Keys.autoCompletionAcceptKey)
            NotificationCenter.default.post(name: .autoCompletionSettingsChanged, object: nil)
        }
    }

    /// Custom key code when acceptKey is .custom. Default: 0x30 (Tab).
    @Published var autoCompletionCustomKeyCode: UInt16 {
        didSet {
            defaults.set(Int(autoCompletionCustomKeyCode), forKey: Keys.autoCompletionCustomKeyCode)
            NotificationCenter.default.post(name: .autoCompletionSettingsChanged, object: nil)
        }
    }

    /// Custom modifiers when acceptKey is .custom. Default: 0.
    @Published var autoCompletionCustomModifiers: UInt {
        didSet {
            defaults.set(autoCompletionCustomModifiers, forKey: Keys.autoCompletionCustomModifiers)
            NotificationCenter.default.post(name: .autoCompletionSettingsChanged, object: nil)
        }
    }

    /// Key for accepting the entire completion phrase. Default: .shiftTab.
    @Published var autoCompletionAcceptAllKey: AutocompletionAcceptAllKey {
        didSet {
            defaults.set(autoCompletionAcceptAllKey.rawValue, forKey: Keys.autoCompletionAcceptAllKey)
            NotificationCenter.default.post(name: .autoCompletionSettingsChanged, object: nil)
        }
    }

    /// Custom key code when acceptAllKey is .custom. Default: 0x30 (Tab).
    @Published var autoCompletionCustomAcceptAllKeyCode: UInt16 {
        didSet {
            defaults.set(Int(autoCompletionCustomAcceptAllKeyCode), forKey: Keys.autoCompletionCustomAcceptAllKeyCode)
            NotificationCenter.default.post(name: .autoCompletionSettingsChanged, object: nil)
        }
    }

    /// Custom modifiers when acceptAllKey is .custom. Default: Shift.
    @Published var autoCompletionCustomAcceptAllModifiers: UInt {
        didSet {
            defaults.set(autoCompletionCustomAcceptAllModifiers, forKey: Keys.autoCompletionCustomAcceptAllModifiers)
            NotificationCenter.default.post(name: .autoCompletionSettingsChanged, object: nil)
        }
    }

    /// Max autocompletion suggestions to show (1...6). Default: 4.
    @Published var autoCompletionMaxSuggestions: Int {
        didSet { defaults.set(autoCompletionMaxSuggestions, forKey: Keys.autoCompletionMaxSuggestions) }
    }

    /// Minimum prefix length before showing completions (2...5). Default: 2.
    @Published var autoCompletionMinPrefixLength: Int {
        didSet { defaults.set(autoCompletionMinPrefixLength, forKey: Keys.autoCompletionMinPrefixLength) }
    }

    /// Whether number keys (1...5) select completions directly. Default: true.
    @Published var autoCompletionUseNumberShortcuts: Bool {
        didSet { defaults.set(autoCompletionUseNumberShortcuts, forKey: Keys.autoCompletionUseNumberShortcuts) }
    }

    /// Whether to include trailing space when accepting a single word. Default: true.
    @Published var autoCompletionIncludeTrailingSpace: Bool {
        didSet { defaults.set(autoCompletionIncludeTrailingSpace, forKey: Keys.autoCompletionIncludeTrailingSpace) }
    }

    /// Whether the primary accept key accepts the entire phrase. Default: false (next word).
    @Published var autoCompletionAcceptEntirePhrase: Bool {
        didSet { defaults.set(autoCompletionAcceptEntirePhrase, forKey: Keys.autoCompletionAcceptEntirePhrase) }
    }

    /// Whether to include trailing punctuation when accepting a single word. Default: true.
    @Published var autoCompletionIncludeTrailingPunctuation: Bool {
        didSet { defaults.set(autoCompletionIncludeTrailingPunctuation, forKey: Keys.autoCompletionIncludeTrailingPunctuation) }
    }

    /// Action when Escape is pressed while a suggestion is showing. Default: .pauseFewSeconds.
    @Published var autoCompletionEscapeAction: AutocompletionEscapeAction {
        didSet {
            defaults.set(autoCompletionEscapeAction.rawValue, forKey: Keys.autoCompletionEscapeAction)
        }
    }

    /// Shortcut to force-activate completions at cursor. Default: Control + Section/Grave.
    @Published var autoCompletionForceActivateKeyCode: UInt16 {
        didSet { defaults.set(Int(autoCompletionForceActivateKeyCode), forKey: Keys.autoCompletionForceActivateKeyCode) }
    }
    @Published var autoCompletionForceActivateModifiers: UInt {
        didSet { defaults.set(autoCompletionForceActivateModifiers, forKey: Keys.autoCompletionForceActivateModifiers) }
    }
    @Published var autoCompletionForceActivateEnabled: Bool {
        didSet { defaults.set(autoCompletionForceActivateEnabled, forKey: Keys.autoCompletionForceActivateEnabled) }
    }

    /// Shortcut to temporarily toggle completions in the current app. Default: Control + Option + Command + Section.
    @Published var autoCompletionToggleCurrentAppKeyCode: UInt16 {
        didSet { defaults.set(Int(autoCompletionToggleCurrentAppKeyCode), forKey: Keys.autoCompletionToggleCurrentAppKeyCode) }
    }
    @Published var autoCompletionToggleCurrentAppModifiers: UInt {
        didSet { defaults.set(autoCompletionToggleCurrentAppModifiers, forKey: Keys.autoCompletionToggleCurrentAppModifiers) }
    }
    @Published var autoCompletionToggleCurrentAppEnabled: Bool {
        didSet { defaults.set(autoCompletionToggleCurrentAppEnabled, forKey: Keys.autoCompletionToggleCurrentAppEnabled) }
    }

    /// Shortcut to toggle completions globally.
    @Published var autoCompletionToggleGlobalKeyCode: UInt16 {
        didSet { defaults.set(Int(autoCompletionToggleGlobalKeyCode), forKey: Keys.autoCompletionToggleGlobalKeyCode) }
    }
    @Published var autoCompletionToggleGlobalModifiers: UInt {
        didSet { defaults.set(autoCompletionToggleGlobalModifiers, forKey: Keys.autoCompletionToggleGlobalModifiers) }
    }
    @Published var autoCompletionToggleGlobalEnabled: Bool {
        didSet {
            defaults.set(autoCompletionToggleGlobalEnabled, forKey: Keys.autoCompletionToggleGlobalEnabled)
            NotificationCenter.default.post(name: .autoCompletionSettingsChanged, object: nil)
        }
    }

    /// Whether cross-layout suggestions (e.g. ghbd -> привет) are included. Default: true.
    @Published var autoCompletionIncludeCrossLayout: Bool {
        didSet { defaults.set(autoCompletionIncludeCrossLayout, forKey: Keys.autoCompletionIncludeCrossLayout) }
    }

    /// Whether to suggest profanity and curse words in autocompletion. Default: false (OFF).
    @Published var autoCompletionSuggestProfanity: Bool {
        didSet { defaults.set(autoCompletionSuggestProfanity, forKey: Keys.autoCompletionSuggestProfanity) }
    }

    /// Delay before showing autocompletion popup (in seconds). Default: 0.150 (150 ms).
    @Published var autoCompletionDelay: Double {
        didSet { defaults.set(autoCompletionDelay, forKey: Keys.autoCompletionDelay) }
    }

    // MARK: - AI Assistant Settings

    /// Whether predictive AI continuation (2-4 words) is enabled. Default: true.
    @Published var aiPredictiveEnabled: Bool {
        didSet {
            defaults.set(aiPredictiveEnabled, forKey: Keys.aiPredictiveEnabled)
            NotificationCenter.default.post(name: .aiSettingsChanged, object: nil)
            if !aiPredictiveEnabled {
                AIInferenceEngine.shared.stop()
            }
        }
    }

    /// Whether a subtle floating indicator badge is shown in the top-left of the active text field. Default: true.
    @Published var showFieldAnchorBadge: Bool {
        didSet { defaults.set(showFieldAnchorBadge, forKey: Keys.showFieldAnchorBadge) }
    }

    /// Whether AI is automatically disabled when running on battery power. Default: true.
    @Published var aiBatteryModeEnabled: Bool {
        didSet {
            defaults.set(aiBatteryModeEnabled, forKey: Keys.aiBatteryModeEnabled)
            BatteryPowerManager.shared.updateEffectiveState()
            NotificationCenter.default.post(name: .aiSettingsChanged, object: nil)
        }
    }

    /// Battery power management policy (adaptiveEco, throttleOnly, pauseInference, unrestricted). Default: .adaptiveEco.
    @Published var aiBatteryPolicy: BatteryPowerPolicy {
        didSet {
            defaults.set(aiBatteryPolicy.rawValue, forKey: Keys.aiBatteryPolicy)
            BatteryPowerManager.shared.updateEffectiveState()
            NotificationCenter.default.post(name: .aiSettingsChanged, object: nil)
        }
    }

    /// Maximum number of words in an AI prediction (1...15). Default: 3.
    /// Setting value 1 corresponds to "Current word only" mode.
    @Published var aiMaxContinuationWords: Int {
        didSet { defaults.set(aiMaxContinuationWords, forKey: Keys.aiMaxContinuationWords) }
    }

    /// Whether completions should only finish the current word being typed without generating subsequent words.
    var isCurrentWordOnlyCompletion: Bool {
        aiMaxContinuationWords == 1
    }

    /// Typing debounce delay for AI continuation (in seconds). Default: 0.350 (350 ms).
    @Published var aiDebounceDelay: Double {
        didSet { defaults.set(aiDebounceDelay, forKey: Keys.aiDebounceDelay) }
    }

    /// Whether to stream token generation progressively for lower Time-to-First-Token. Default: true.
    @Published var aiStreamingEnabled: Bool {
        didSet { defaults.set(aiStreamingEnabled, forKey: Keys.aiStreamingEnabled) }
    }

    /// Whether to extract screen context (recent chat messages / window text) for AI predictions. Default: true.
    @Published var aiScreenContextEnabled: Bool {
        didSet {
            defaults.set(aiScreenContextEnabled, forKey: Keys.aiScreenContextEnabled)
            NotificationCenter.default.post(name: .aiSettingsChanged, object: nil)
        }
    }

    /// Whether to include non-sensitive clipboard text as context for AI predictions. Default: true.
    @Published var aiClipboardContextEnabled: Bool {
        didSet { defaults.set(aiClipboardContextEnabled, forKey: Keys.aiClipboardContextEnabled) }
    }

    /// User-defined system instructions for the AI assistant.
    @Published var aiCustomInstructions: String {
        didSet { defaults.set(aiCustomInstructions, forKey: Keys.aiCustomInstructions) }
    }

    /// Short personal profile ("who I am, languages, tone") included in AI context.
    @Published var aiUserProfile: String {
        didSet { defaults.set(aiUserProfile, forKey: Keys.aiUserProfile) }
    }

    /// Whether writing history and style personalization is enabled. Default: true.
    @Published var aiPersonalizationEnabled: Bool {
        didSet { defaults.set(aiPersonalizationEnabled, forKey: Keys.aiPersonalizationEnabled) }
    }

    /// Per-application custom instructions, vocabulary, and toggles.
    @Published var perAppAISettings: [String: AppAISettings] {
        didSet { savePerAppAISettings() }
    }

    /// Currently active/selected model identifier. Default: "qwen2.5-0.5b".
    @Published var selectedModelId: String {
        didSet {
            defaults.set(selectedModelId, forKey: Keys.selectedModelId)
            NotificationCenter.default.post(name: .aiSettingsChanged, object: nil)
        }
    }

    /// Path to user-specified local GGUF model file.
    @Published var customModelPath: String {
        didSet {
            defaults.set(customModelPath, forKey: Keys.customModelPath)
            NotificationCenter.default.post(name: .aiSettingsChanged, object: nil)
        }
    }

    /// Total characters saved via autocompletion and autocorrection.
    @Published var savedCharactersCount: Int {
        didSet { defaults.set(savedCharactersCount, forKey: Keys.savedCharactersCount) }
    }

    /// Total keystrokes/clicks saved via autocompletion.
    @Published var savedClicksCount: Int {
        didSet { defaults.set(savedClicksCount, forKey: Keys.savedClicksCount) }
    }

    // MARK: - Navigation & Temporary Pause

    /// Selected settings tab index (0: General, 1: Layout, 2: AI, 3: Apps, 4: History).
    @Published var selectedSettingsTab: Int = 0

    /// Temporary pause expiration date (if active).
    @Published var temporaryPauseUntil: Date?

    var isTemporarilyPaused: Bool {
        guard let until = temporaryPauseUntil else { return false }
        return Date() < until
    }

    func pauseTemporarily(minutes: Int) {
        temporaryPauseUntil = Date().addingTimeInterval(TimeInterval(minutes * 60))
        NotificationCenter.default.post(name: .autoCompletionSettingsChanged, object: nil)
    }

    func resumeFromPause() {
        temporaryPauseUntil = nil
        NotificationCenter.default.post(name: .autoCompletionSettingsChanged, object: nil)
    }

    // MARK: - Pro Capabilities

    /// Whether iCloud E2EE sync is enabled for user vocabulary and settings.
    @Published var iCloudSyncEnabled: Bool {
        didSet { defaults.set(iCloudSyncEnabled, forKey: Keys.iCloudSyncEnabled) }
    }

    /// Whether multi-language automatic layout switching (3+ languages) is enabled.
    @Published var proMultiLanguageAutoDetect: Bool {
        didSet { defaults.set(proMultiLanguageAutoDetect, forKey: Keys.proMultiLanguageAutoDetect) }
    }

    /// Whether Fill-In-The-Middle (FIM) generation is enabled.
    @Published var proFimEnabled: Bool {
        didSet { defaults.set(proFimEnabled, forKey: Keys.proFimEnabled) }
    }

    /// Whether deep clipboard context (last 5 min) is incorporated into AI prompts.
    @Published var proDeepContextEnabled: Bool {
        didSet { defaults.set(proDeepContextEnabled, forKey: Keys.proDeepContextEnabled) }
    }

    @Published var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }

    @Published var hasMigratedDefaultModelToGemma: Bool {
        didSet { defaults.set(hasMigratedDefaultModelToGemma, forKey: Keys.hasMigratedDefaultModelToGemma) }
    }

    /// Computed check: whether AI inference is allowed based on preferences and battery state.
    var isAIAllowed: Bool {
        guard aiPredictiveEnabled else { return false }
        if aiBatteryModeEnabled && PowerService.shared.isOnBattery {
            if aiBatteryPolicy == .pauseInference {
                return false
            }
        }
        return true
    }

    /// Autocompletion display presentation style (inline ghost text, popup HUD, or both). Default: .ghostText.
    @Published var autoCompletionDisplayMode: AutocompletionDisplayMode {
        didSet {
            defaults.set(autoCompletionDisplayMode.rawValue, forKey: Keys.autoCompletionDisplayMode)
            NotificationCenter.default.post(name: .autoCompletionSettingsChanged, object: nil)
        }
    }

    /// Applications where autocompletion and auto-correction are disabled.
    @Published var excludedAppBundleIDs: [String] {
        didSet {
            defaults.set(excludedAppBundleIDs, forKey: Keys.excludedAppBundleIDs)
            NotificationCenter.default.post(name: .autoCorrectionSettingsChanged, object: nil)
        }
    }

    /// Style of icon in the macOS menu bar. Default: language badge in a frame (RU, EN).
    @Published var statusBarIconStyle: StatusBarIconStyle {
        didSet {
            defaults.set(statusBarIconStyle.rawValue, forKey: Keys.statusBarIconStyle)
            NotificationCenter.default.post(name: .statusBarIconStyleChanged, object: nil)
        }
    }

    /// Thought Recovery: reconstruct a whole line span by span instead of
    /// converting one wrong-layout tail. Default: ON.
    @Published var thoughtRecoveryEnabled: Bool {
        didSet { defaults.set(thoughtRecoveryEnabled, forKey: Keys.thoughtRecoveryEnabled) }
    }

    /// Show the reconstruction (with alternatives) before applying it, instead
    /// of pasting straight into the app. Default: OFF.
    @Published var thoughtRecoveryPreview: Bool {
        didSet { defaults.set(thoughtRecoveryPreview, forKey: Keys.thoughtRecoveryPreview) }
    }

    /// How many lines Thought Recovery rewrote.
    @Published var recoveryCount: Int {
        didSet { defaults.set(recoveryCount, forKey: Keys.recoveryCount) }
    }

    /// How many recoveries the user reverted.
    @Published var recoveryRevertCount: Int {
        didSet { defaults.set(recoveryRevertCount, forKey: Keys.recoveryRevertCount) }
    }

    // MARK: - Computed
    
    /// Share of recoveries the user reverted.
    var recoveryRevertRate: Double {
        guard recoveryCount > 0 else { return 0 }
        return Double(recoveryRevertCount) / Double(recoveryCount)
    }
    
    var hotkeyModifierFlags: NSEvent.ModifierFlags {
        get { NSEvent.ModifierFlags(rawValue: hotkeyModifiers) }
        set { hotkeyModifiers = newValue.rawValue }
    }
    
    var hotkeyDescription: String {
        if useDoubleShift {
            return "⇧⇧ (Double Shift)"
        }
        let mods = HotkeyManager.modifierFlagsToString(hotkeyModifierFlags)
        let key = HotkeyManager.keyCodeToString(hotkeyKeyCode)
        return "\(mods)\(key)"
    }
    
    /// Determines whether the given event matches the configured autocompletion accept key (next word)
    func isAutocompletionAcceptKey(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        let nonModFlags = flags.intersection([.maskCommand, .maskAlternate, .maskControl])
        switch autoCompletionAcceptKey {
        case .tab:
            let hasShift = flags.contains(.maskShift)
            return keyCode == 0x30 && nonModFlags.isEmpty && !hasShift
        case .space:
            return keyCode == 0x31 && nonModFlags.isEmpty
        case .enter:
            return keyCode == 0x24 && nonModFlags.isEmpty
        case .rightArrow:
            return keyCode == 0x7C && nonModFlags.isEmpty
        case .custom:
            return matchKeyAndModifiers(keyCode: keyCode, flags: flags, targetKeyCode: autoCompletionCustomKeyCode, targetModifiers: autoCompletionCustomModifiers)
        }
    }

    /// Determines whether the given event matches the accept next word shortcut: ⌥→ (Option + Right Arrow)
    func isAutocompletionAcceptNextWordKey(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        let hasOpt = flags.contains(.maskAlternate)
        let otherMods = flags.intersection([.maskCommand, .maskControl, .maskShift])
        return keyCode == 0x7C && hasOpt && otherMods.isEmpty
    }

    /// Determines whether the given event matches the configured accept all key (entire phrase)
    func isAutocompletionAcceptAllKey(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        let nonModFlags = flags.intersection([.maskCommand, .maskAlternate, .maskControl])
        switch autoCompletionAcceptAllKey {
        case .cmdSection:
            let hasCmd = flags.contains(.maskCommand)
            let otherMods = flags.intersection([.maskAlternate, .maskControl, .maskShift])
            // 0x0A is § on ISO keyboards, 0x32 is ` / ~ on ANSI
            let isSectionOrGrave = (keyCode == 0x0A || keyCode == 0x32)
            return isSectionOrGrave && hasCmd && otherMods.isEmpty
        case .shiftTab:
            let hasShift = flags.contains(.maskShift)
            return keyCode == 0x30 && hasShift && nonModFlags.isEmpty
        case .cmdReturn:
            let hasCmd = flags.contains(.maskCommand)
            let otherMods = flags.intersection([.maskAlternate, .maskControl, .maskShift])
            return keyCode == 0x24 && hasCmd && otherMods.isEmpty
        case .optionTab:
            let hasOpt = flags.contains(.maskAlternate)
            let otherMods = flags.intersection([.maskCommand, .maskControl, .maskShift])
            return keyCode == 0x30 && hasOpt && otherMods.isEmpty
        case .custom:
            return matchKeyAndModifiers(keyCode: keyCode, flags: flags, targetKeyCode: autoCompletionCustomAcceptAllKeyCode, targetModifiers: autoCompletionCustomAcceptAllModifiers)
        }
    }

    /// Helper to match keyCode and modifier flags against recorded target shortcut
    func matchKeyAndModifiers(keyCode: UInt16, flags: CGEventFlags, targetKeyCode: UInt16, targetModifiers: UInt) -> Bool {
        guard keyCode == targetKeyCode else { return false }
        let relevantMask: UInt64 = CGEventFlags.maskCommand.rawValue | CGEventFlags.maskAlternate.rawValue | CGEventFlags.maskControl.rawValue | CGEventFlags.maskShift.rawValue
        let actualMods = UInt(flags.rawValue & relevantMask)
        let expectedNSEventMods = NSEvent.ModifierFlags(rawValue: targetModifiers).intersection(.deviceIndependentFlagsMask)
        let actualNSEventMods = NSEvent.ModifierFlags(rawValue: actualMods).intersection(.deviceIndependentFlagsMask)
        return actualNSEventMods == expectedNSEventMods
    }

    /// Determines whether the given event matches the force-activate completions shortcut
    func isAutocompletionForceActivateKey(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        guard autoCompletionForceActivateEnabled else { return false }
        return matchKeyAndModifiers(keyCode: keyCode, flags: flags, targetKeyCode: autoCompletionForceActivateKeyCode, targetModifiers: autoCompletionForceActivateModifiers)
    }

    /// Determines whether the given event matches the shortcut to toggle completions for current app
    func isAutocompletionToggleCurrentAppKey(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        guard autoCompletionToggleCurrentAppEnabled else { return false }
        return matchKeyAndModifiers(keyCode: keyCode, flags: flags, targetKeyCode: autoCompletionToggleCurrentAppKeyCode, targetModifiers: autoCompletionToggleCurrentAppModifiers)
    }

    /// Determines whether the given event matches the shortcut to toggle completions globally
    func isAutocompletionToggleGlobalKey(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        guard autoCompletionToggleGlobalEnabled else { return false }
        return matchKeyAndModifiers(keyCode: keyCode, flags: flags, targetKeyCode: autoCompletionToggleGlobalKeyCode, targetModifiers: autoCompletionToggleGlobalModifiers)
    }
    
    /// Keep the global toggle reachable even when both typing features are off.
    var needsKeyboardMonitoring: Bool {
        autoCorrectionEnabled || autoCompletionEnabled || autoCompletionToggleGlobalEnabled
    }

    // MARK: - Excluded Apps Management
    
    func addExcludedApp(bundleID: String) {
        guard !bundleID.isEmpty, !excludedAppBundleIDs.contains(bundleID) else { return }
        excludedAppBundleIDs.append(bundleID)
    }
    
    func removeExcludedApp(bundleID: String) {
        excludedAppBundleIDs.removeAll { $0 == bundleID }
    }
    
    func isAppExcluded(bundleID: String?) -> Bool {
        guard let bid = bundleID else { return false }
        return excludedAppBundleIDs.contains(bid)
    }
    
    // MARK: - Per-App AI Settings Management
    
    func aiInstructions(
        for bundleID: String?,
        domain: String? = nil,
        query: String? = nil,
        language: String? = nil
    ) -> String {
        var parts: [String] = []
        let profile = aiUserProfile.trimmingCharacters(in: .whitespacesAndNewlines)
        if !profile.isEmpty {
            parts.append(profile)
        }
        let global = aiCustomInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !global.isEmpty {
            parts.append(global)
        }
        if let bid = bundleID, let appSetting = perAppAISettings[bid] {
            let appInst = appSetting.customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
            if !appInst.isEmpty {
                parts.append(appInst)
            }
            if !appSetting.customVocabulary.isEmpty {
                let vocabList = appSetting.customVocabulary.joined(separator: ", ")
                parts.append("Preferred terminology: \(vocabList)")
            }
        }
        if aiPersonalizationEnabled, let bid = bundleID {
            if let stylePrompt = UserTextHistoryStore.shared.stylePrompt(
                for: bid,
                domain: domain,
                query: query,
                language: language
            ) {
                parts.append(stylePrompt)
            }
        }
        return parts.joined(separator: "\n")
    }
    
    func isAIEnabled(for bundleID: String?) -> Bool {
        guard isAIAllowed else { return false }
        return AppOverridesManager.shared.completionMode(for: bundleID) != .disabled
    }
    
    func completionMode(for bundleID: String?) -> AppCompletionMode {
        AppOverridesManager.shared.completionMode(for: bundleID)
    }
    
    func setAppAISettings(_ settings: AppAISettings) {
        perAppAISettings[settings.bundleID] = settings
    }
    
    func removeAppAISettings(bundleID: String) {
        perAppAISettings.removeValue(forKey: bundleID)
    }
    
    private func savePerAppAISettings() {
        if let data = try? JSONEncoder().encode(perAppAISettings) {
            defaults.set(data, forKey: Keys.perAppAISettings)
        }
    }
    
    // MARK: - Keys
    
    private enum Keys {
        static let enabledLayouts = "enabledLayouts"
        static let useDoubleShift = "useDoubleShift"
        static let layoutSwitchKey = "layoutSwitchKey"
        static let dictationEnabled = "dictationEnabled"
        static let dictationKey = "dictationKey"
        static let dictationActivationMode = "dictationActivationMode"
        static let dictationRemoveFillers = "dictationRemoveFillers"
        static let dictationSpokenFormatting = "dictationSpokenFormatting"
        static let dictationReturnToApp = "dictationReturnToApp"
        static let dictationIdleUnloadMinutes = "dictationIdleUnloadMinutes"
        static let dictationLiveTyping = "dictationLiveTyping"
        static let dictationAIPunctuation = "dictationAIPunctuation"
        static let dictationMixedLanguageTerms = "dictationMixedLanguageTerms"
        static let dictationKeepInClipboard = "dictationKeepInClipboard"
        static let dictationEngineMode = "dictationEngineMode"
        static let dictationPlaySounds = "dictationPlaySounds"
        static let dictationSoundVolume = "dictationSoundVolume"
        static let dictationSoundPreset = "dictationSoundPreset"
        static let dictationOverlayStyle = "dictationOverlayStyle"
        static let hotkeyKeyCode = "hotkeyKeyCode"
        static let hotkeyModifiers = "hotkeyModifiers"
        static let launchAtLogin = "launchAtLogin"
        static let showNotifications = "showNotifications"
        static let playSounds = "playSounds"
        static let playSoundVolume = "playSoundVolume"
        static let smartConversionMode = "smartConversionMode"
        static let layoutSwitchMode = "layoutSwitchMode"
        static let conversionCount = "conversionCount"
        static let loggingEnabled = "loggingEnabled"
        static let logMaxEntries = "logMaxEntries"
        static let autoCorrectionEnabled = "autoCorrectionEnabled"
        static let autoCorrectionUseSpellCheck = "autoCorrectionUseSpellCheck"
        static let autoCorrectionSwitchLayout = "autoCorrectionSwitchLayout"
        static let autoCorrectionFixTwoInitialCapitals = "autoCorrectionFixTwoInitialCapitals"
        static let autoCorrectionCapitalizeSentences = "autoCorrectionCapitalizeSentences"
        static let autoCorrectionCommaBeforeConjunctions = "autoCorrectionCommaBeforeConjunctions"
        static let autoCorrectionRemoveSpaceBeforePunctuation = "autoCorrectionRemoveSpaceBeforePunctuation"
        static let autoCorrectionSmartDashesAndEllipsis = "autoCorrectionSmartDashesAndEllipsis"
        static let autoCorrectionFixCapsLockErrors = "autoCorrectionFixCapsLockErrors"
        static let autoCorrectionFixTypos = "autoCorrectionFixTypos"
        static let autoCorrectionEmojiShortcodes = "autoCorrectionEmojiShortcodes"
        static let autoCorrectionRevertOnBackspace = "autoCorrectionRevertOnBackspace"
        static let autoCompletionEnabled = "autoCompletionEnabled"
        static let autoCompletionAcceptKey = "autoCompletionAcceptKey"
        static let autoCompletionCustomKeyCode = "autoCompletionCustomKeyCode"
        static let autoCompletionCustomModifiers = "autoCompletionCustomModifiers"
        static let autoCompletionAcceptAllKey = "autoCompletionAcceptAllKey"
        static let autoCompletionCustomAcceptAllKeyCode = "autoCompletionCustomAcceptAllKeyCode"
        static let autoCompletionCustomAcceptAllModifiers = "autoCompletionCustomAcceptAllModifiers"
        static let autoCompletionIncludeTrailingSpace = "autoCompletionIncludeTrailingSpace"
        static let autoCompletionAcceptEntirePhrase = "autoCompletionAcceptEntirePhrase"
        static let autoCompletionIncludeTrailingPunctuation = "autoCompletionIncludeTrailingPunctuation"
        static let autoCompletionEscapeAction = "autoCompletionEscapeAction"
        static let autoCompletionForceActivateKeyCode = "autoCompletionForceActivateKeyCode"
        static let autoCompletionForceActivateModifiers = "autoCompletionForceActivateModifiers"
        static let autoCompletionForceActivateEnabled = "autoCompletionForceActivateEnabled"
        static let autoCompletionToggleCurrentAppKeyCode = "autoCompletionToggleCurrentAppKeyCode"
        static let autoCompletionToggleCurrentAppModifiers = "autoCompletionToggleCurrentAppModifiers"
        static let autoCompletionToggleCurrentAppEnabled = "autoCompletionToggleCurrentAppEnabled"
        static let autoCompletionToggleGlobalKeyCode = "autoCompletionToggleGlobalKeyCode"
        static let autoCompletionToggleGlobalModifiers = "autoCompletionToggleGlobalModifiers"
        static let autoCompletionToggleGlobalEnabled = "autoCompletionToggleGlobalEnabled"
        static let autoCompletionMaxSuggestions = "autoCompletionMaxSuggestions"
        static let autoCompletionMinPrefixLength = "autoCompletionMinPrefixLength"
        static let autoCompletionUseNumberShortcuts = "autoCompletionUseNumberShortcuts"
        static let autoCompletionIncludeCrossLayout = "autoCompletionIncludeCrossLayout"
        static let autoCompletionSuggestProfanity = "autoCompletionSuggestProfanity"
        static let autoCompletionDisplayMode = "autoCompletionDisplayMode"
        static let autoCompletionDelay = "autoCompletionDelay"
        static let excludedAppBundleIDs = "excludedAppBundleIDs"
        static let statusBarIconStyle = "statusBarIconStyle"
        static let thoughtRecoveryEnabled = "thoughtRecoveryEnabled"
        static let thoughtRecoveryPreview = "thoughtRecoveryPreview"
        static let recoveryCount = "recoveryCount"
        static let recoveryRevertCount = "recoveryRevertCount"
        static let aiPredictiveEnabled = "aiPredictiveEnabled"
        static let showFieldAnchorBadge = "showFieldAnchorBadge"
        static let aiBatteryModeEnabled = "aiBatteryModeEnabled"
        static let aiBatteryPolicy = "aiBatteryPolicy"
        static let aiMaxContinuationWords = "aiMaxContinuationWords"
        static let aiDebounceDelay = "aiDebounceDelay"
        static let aiStreamingEnabled = "aiStreamingEnabled"
        static let aiScreenContextEnabled = "aiScreenContextEnabled"
        static let aiClipboardContextEnabled = "aiClipboardContextEnabled"
        static let aiCustomInstructions = "aiCustomInstructions"
        static let aiUserProfile = "aiUserProfile"
        static let aiPersonalizationEnabled = "aiPersonalizationEnabled"
        static let perAppAISettings = "perAppAISettings"
        static let selectedModelId = "selectedModelId"
        static let customModelPath = "customModelPath"
        static let savedCharactersCount = "savedCharactersCount"
        static let savedClicksCount = "savedClicksCount"
        static let iCloudSyncEnabled = "iCloudSyncEnabled"
        static let proMultiLanguageAutoDetect = "proMultiLanguageAutoDetect"
        static let proFimEnabled = "proFimEnabled"
        static let proDeepContextEnabled = "proDeepContextEnabled"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let hasMigratedDefaultModelToGemma = "hasMigratedDefaultModelToGemma"
    }
    
    // MARK: - Init
    
    private init() {
        // Default: double-shift mode
        let savedUseDoubleShift = defaults.object(forKey: Keys.useDoubleShift) as? Bool
        self.useDoubleShift = savedUseDoubleShift ?? true  // Default ON
        
        let savedLayoutSwitchKey = defaults.string(forKey: Keys.layoutSwitchKey)
        self.layoutSwitchKey = savedLayoutSwitchKey.flatMap { LayoutSwitchKey(rawValue: $0) } ?? .disabled

        let savedDictationKey = defaults.string(forKey: Keys.dictationKey)
        let resolvedDictationKey = savedDictationKey.flatMap { LayoutSwitchKey(rawValue: $0) } ?? .disabled
        self.dictationKey = resolvedDictationKey

        if defaults.object(forKey: Keys.dictationEnabled) != nil {
            self.dictationEnabled = defaults.bool(forKey: Keys.dictationEnabled)
        } else {
            self.dictationEnabled = (resolvedDictationKey != .disabled)
        }

        let savedDictationActivationMode = defaults.string(forKey: Keys.dictationActivationMode)
        self.dictationActivationMode = savedDictationActivationMode.flatMap { DictationActivationMode(rawValue: $0) } ?? .holdToTalk

        self.dictationRemoveFillers = defaults.object(forKey: Keys.dictationRemoveFillers) as? Bool ?? true
        self.dictationSpokenFormatting = defaults.object(forKey: Keys.dictationSpokenFormatting) as? Bool ?? true
        self.dictationReturnToApp = defaults.object(forKey: Keys.dictationReturnToApp) as? Bool ?? true
        self.dictationLiveTyping = defaults.object(forKey: Keys.dictationLiveTyping) as? Bool ?? false
        self.dictationAIPunctuation = defaults.object(forKey: Keys.dictationAIPunctuation) as? Bool ?? true
        self.dictationMixedLanguageTerms = defaults.object(forKey: Keys.dictationMixedLanguageTerms) as? Bool ?? true
        self.dictationKeepInClipboard = defaults.object(forKey: Keys.dictationKeepInClipboard) as? Bool ?? false

        let savedDictationEngine = defaults.string(forKey: Keys.dictationEngineMode)
        let resolvedDictationEngine = savedDictationEngine.flatMap { DictationEngineMode(rawValue: $0) }
        let effectiveDictationEngine = (resolvedDictationEngine?.isAvailableOnCurrentOS == true)
            ? resolvedDictationEngine!
            : DictationEngineMode.defaultMode
        self.dictationEngineMode = effectiveDictationEngine
        let defaultIdleUnload = effectiveDictationEngine.supportsIdleUnload ? 5 : 0
        self.dictationIdleUnloadMinutes = defaults.object(forKey: Keys.dictationIdleUnloadMinutes) as? Int ?? defaultIdleUnload
        
        // Fallback hotkey settings (Option+S) for regular mode
        let savedKeyCode = defaults.object(forKey: Keys.hotkeyKeyCode) as? Int
        self.hotkeyKeyCode = UInt16(savedKeyCode ?? 0x01) // 0x01 = S key
        
        let savedMods = defaults.object(forKey: Keys.hotkeyModifiers) as? UInt
        self.hotkeyModifiers = savedMods ?? NSEvent.ModifierFlags.option.rawValue
        
        let savedLaunchAtLogin = defaults.bool(forKey: Keys.launchAtLogin)
        let loginStatus = LaunchAtLoginHelper.status
        if loginStatus == .enabled {
            self.launchAtLogin = true
        } else if loginStatus == .notRegistered {
            self.launchAtLogin = false
        } else {
            self.launchAtLogin = savedLaunchAtLogin
        }
        self.showNotifications = defaults.object(forKey: Keys.showNotifications) as? Bool ?? true
        self.playSounds = defaults.object(forKey: Keys.playSounds) as? Bool ?? true
        let savedPlaySoundVolume = defaults.object(forKey: Keys.playSoundVolume) as? Double ?? 0.7
        self.playSoundVolume = min(1.0, max(0.0, savedPlaySoundVolume))
        self.dictationPlaySounds = defaults.object(forKey: Keys.dictationPlaySounds) as? Bool ?? true
        let savedDictationSoundVolume = defaults.object(forKey: Keys.dictationSoundVolume) as? Double ?? 0.7
        self.dictationSoundVolume = min(1.0, max(0.0, savedDictationSoundVolume))
        let savedDictationSoundPreset = defaults.string(forKey: Keys.dictationSoundPreset)
        self.dictationSoundPreset = savedDictationSoundPreset.flatMap { DictationSoundPreset(rawValue: $0) } ?? .dictation
        let savedDictationOverlayStyle = defaults.string(forKey: Keys.dictationOverlayStyle)
        self.dictationOverlayStyle = savedDictationOverlayStyle.flatMap { DictationOverlayStyle(rawValue: $0) } ?? .notch
        let savedSmartMode = defaults.object(forKey: Keys.smartConversionMode) as? Int
        self.smartConversionMode = SmartConversionMode(rawValue: savedSmartMode ?? 1) ?? .greedyLine // Default: greedy
        
        let savedLayoutSwitchMode = defaults.object(forKey: Keys.layoutSwitchMode) as? Int
        self.layoutSwitchMode = LayoutSwitchMode(rawValue: savedLayoutSwitchMode ?? 0) ?? .always // Default: always
        
        self.conversionCount = defaults.integer(forKey: Keys.conversionCount)
        self.loggingEnabled = defaults.object(forKey: Keys.loggingEnabled) as? Bool ?? false  // Default: OFF
        self.logMaxEntries = defaults.object(forKey: Keys.logMaxEntries) as? Int ?? 100       // Default: 100
        self.autoCorrectionEnabled = defaults.object(forKey: Keys.autoCorrectionEnabled) as? Bool ?? false     // Default: OFF
        self.autoCorrectionUseSpellCheck = defaults.object(forKey: Keys.autoCorrectionUseSpellCheck) as? Bool ?? true  // Default: ON
        self.autoCorrectionSwitchLayout = defaults.object(forKey: Keys.autoCorrectionSwitchLayout) as? Bool ?? true    // Default: ON
        self.autoCorrectionFixTwoInitialCapitals = defaults.object(forKey: Keys.autoCorrectionFixTwoInitialCapitals) as? Bool ?? true // Default: ON
        self.autoCorrectionCapitalizeSentences = defaults.object(forKey: Keys.autoCorrectionCapitalizeSentences) as? Bool ?? true // Default: ON
        self.autoCorrectionCommaBeforeConjunctions = defaults.object(forKey: Keys.autoCorrectionCommaBeforeConjunctions) as? Bool ?? true // Default: ON
        self.autoCorrectionRemoveSpaceBeforePunctuation = defaults.object(forKey: Keys.autoCorrectionRemoveSpaceBeforePunctuation) as? Bool ?? true // Default: ON
        self.autoCorrectionSmartDashesAndEllipsis = defaults.object(forKey: Keys.autoCorrectionSmartDashesAndEllipsis) as? Bool ?? true // Default: ON
        self.autoCorrectionFixCapsLockErrors = defaults.object(forKey: Keys.autoCorrectionFixCapsLockErrors) as? Bool ?? true // Default: ON
        self.autoCorrectionFixTypos = defaults.object(forKey: Keys.autoCorrectionFixTypos) as? Bool ?? false // Default: OFF (reduces false positive auto-replacements)
        self.autoCorrectionEmojiShortcodes = defaults.object(forKey: Keys.autoCorrectionEmojiShortcodes) as? Bool ?? true // Default: ON
        self.autoCorrectionRevertOnBackspace = defaults.object(forKey: Keys.autoCorrectionRevertOnBackspace) as? Bool ?? true // Default: ON
        
        self.autoCompletionEnabled = defaults.object(forKey: Keys.autoCompletionEnabled) as? Bool ?? true      // Default: ON
        let savedAcceptKey = defaults.string(forKey: Keys.autoCompletionAcceptKey)
        self.autoCompletionAcceptKey = savedAcceptKey.flatMap { AutocompletionAcceptKey(rawValue: $0) } ?? .tab
        let savedCustomCode = defaults.object(forKey: Keys.autoCompletionCustomKeyCode) as? Int
        self.autoCompletionCustomKeyCode = UInt16(savedCustomCode ?? 0x30)
        self.autoCompletionCustomModifiers = defaults.object(forKey: Keys.autoCompletionCustomModifiers) as? UInt ?? 0
        let savedAcceptAllKey = defaults.string(forKey: Keys.autoCompletionAcceptAllKey)
        self.autoCompletionAcceptAllKey = savedAcceptAllKey.flatMap { AutocompletionAcceptAllKey(rawValue: $0) } ?? .shiftTab
        let savedCustomAllCode = defaults.object(forKey: Keys.autoCompletionCustomAcceptAllKeyCode) as? Int
        self.autoCompletionCustomAcceptAllKeyCode = UInt16(savedCustomAllCode ?? 0x30)
        self.autoCompletionCustomAcceptAllModifiers = defaults.object(forKey: Keys.autoCompletionCustomAcceptAllModifiers) as? UInt ?? NSEvent.ModifierFlags.shift.rawValue
        self.autoCompletionMaxSuggestions = defaults.object(forKey: Keys.autoCompletionMaxSuggestions) as? Int ?? 4
        self.autoCompletionMinPrefixLength = defaults.object(forKey: Keys.autoCompletionMinPrefixLength) as? Int ?? 2
        self.autoCompletionUseNumberShortcuts = defaults.object(forKey: Keys.autoCompletionUseNumberShortcuts) as? Bool ?? true
        self.autoCompletionIncludeTrailingSpace = defaults.object(forKey: Keys.autoCompletionIncludeTrailingSpace) as? Bool ?? true
        self.autoCompletionAcceptEntirePhrase = defaults.object(forKey: Keys.autoCompletionAcceptEntirePhrase) as? Bool ?? true
        self.autoCompletionIncludeTrailingPunctuation = defaults.object(forKey: Keys.autoCompletionIncludeTrailingPunctuation) as? Bool ?? true
        let savedEscapeAction = defaults.string(forKey: Keys.autoCompletionEscapeAction)
        self.autoCompletionEscapeAction = savedEscapeAction.flatMap { AutocompletionEscapeAction(rawValue: $0) } ?? .pauseFewSeconds
        
        let savedForceCode = defaults.object(forKey: Keys.autoCompletionForceActivateKeyCode) as? Int
        self.autoCompletionForceActivateKeyCode = UInt16(savedForceCode ?? 0x0A) // 0x0A = § or 0x32 = `
        self.autoCompletionForceActivateModifiers = defaults.object(forKey: Keys.autoCompletionForceActivateModifiers) as? UInt ?? NSEvent.ModifierFlags.control.rawValue
        self.autoCompletionForceActivateEnabled = defaults.object(forKey: Keys.autoCompletionForceActivateEnabled) as? Bool ?? true
        
        let savedAppCode = defaults.object(forKey: Keys.autoCompletionToggleCurrentAppKeyCode) as? Int
        self.autoCompletionToggleCurrentAppKeyCode = UInt16(savedAppCode ?? 0x0A)
        self.autoCompletionToggleCurrentAppModifiers = defaults.object(forKey: Keys.autoCompletionToggleCurrentAppModifiers) as? UInt ?? (NSEvent.ModifierFlags.control.rawValue | NSEvent.ModifierFlags.option.rawValue | NSEvent.ModifierFlags.command.rawValue)
        self.autoCompletionToggleCurrentAppEnabled = defaults.object(forKey: Keys.autoCompletionToggleCurrentAppEnabled) as? Bool ?? true
        
        let savedGlobalCode = defaults.object(forKey: Keys.autoCompletionToggleGlobalKeyCode) as? Int
        self.autoCompletionToggleGlobalKeyCode = UInt16(savedGlobalCode ?? 0x00)
        self.autoCompletionToggleGlobalModifiers = defaults.object(forKey: Keys.autoCompletionToggleGlobalModifiers) as? UInt ?? 0
        self.autoCompletionToggleGlobalEnabled = defaults.object(forKey: Keys.autoCompletionToggleGlobalEnabled) as? Bool ?? false
        self.autoCompletionIncludeCrossLayout = defaults.object(forKey: Keys.autoCompletionIncludeCrossLayout) as? Bool ?? true
        self.autoCompletionSuggestProfanity = defaults.object(forKey: Keys.autoCompletionSuggestProfanity) as? Bool ?? false // Default: OFF
        self.autoCompletionDisplayMode = .ghostText
        let savedDelay = defaults.object(forKey: Keys.autoCompletionDelay) as? Double
        if let saved = savedDelay, abs(saved - 0.035) < 0.001 {
            self.autoCompletionDelay = 0.150
            defaults.set(0.150, forKey: Keys.autoCompletionDelay)
        } else {
            self.autoCompletionDelay = savedDelay ?? 0.150
        }
        
        let savedExcluded = defaults.stringArray(forKey: Keys.excludedAppBundleIDs)
        self.excludedAppBundleIDs = savedExcluded ?? Array(AutoCorrectionGate.defaultExcludedBundleIDs).sorted()
        
        self.thoughtRecoveryEnabled = defaults.object(forKey: Keys.thoughtRecoveryEnabled) as? Bool ?? true  // Default: ON
        self.thoughtRecoveryPreview = defaults.object(forKey: Keys.thoughtRecoveryPreview) as? Bool ?? false // Default: OFF
        self.recoveryCount = defaults.integer(forKey: Keys.recoveryCount)
        self.recoveryRevertCount = defaults.integer(forKey: Keys.recoveryRevertCount)
        
        self.aiPredictiveEnabled = defaults.object(forKey: Keys.aiPredictiveEnabled) as? Bool ?? true   // Default: ON
        self.showFieldAnchorBadge = defaults.object(forKey: Keys.showFieldAnchorBadge) as? Bool ?? true // Default: ON
        self.aiBatteryModeEnabled = defaults.object(forKey: Keys.aiBatteryModeEnabled) as? Bool ?? true // Default: ON
        self.aiBatteryPolicy = defaults.string(forKey: Keys.aiBatteryPolicy).flatMap { BatteryPowerPolicy(rawValue: $0) } ?? .adaptiveEco
        self.aiMaxContinuationWords = defaults.object(forKey: Keys.aiMaxContinuationWords) as? Int ?? 3  // Default: 3 words
        self.aiDebounceDelay = defaults.object(forKey: Keys.aiDebounceDelay) as? Double ?? 0.350        // Default: 350 ms
        self.aiStreamingEnabled = defaults.object(forKey: Keys.aiStreamingEnabled) as? Bool ?? true     // Default: ON
        self.aiScreenContextEnabled = defaults.object(forKey: Keys.aiScreenContextEnabled) as? Bool ?? true // Default: ON
        self.aiClipboardContextEnabled = defaults.object(forKey: Keys.aiClipboardContextEnabled) as? Bool ?? true // Default: ON
        self.aiCustomInstructions = defaults.string(forKey: Keys.aiCustomInstructions) ?? ""
        self.aiUserProfile = defaults.string(forKey: Keys.aiUserProfile) ?? ""
        self.aiPersonalizationEnabled = defaults.object(forKey: Keys.aiPersonalizationEnabled) as? Bool ?? true // Default: ON
        if let data = defaults.data(forKey: Keys.perAppAISettings),
           let savedPerApp = try? JSONDecoder().decode([String: AppAISettings].self, from: data) {
            self.perAppAISettings = savedPerApp
        } else {
            self.perAppAISettings = [:]
        }
        self.selectedModelId = defaults.string(forKey: Keys.selectedModelId) ?? RecommendedAIModel.defaultModelID
        self.customModelPath = defaults.string(forKey: Keys.customModelPath) ?? ""
        self.savedCharactersCount = defaults.integer(forKey: Keys.savedCharactersCount)
        self.savedClicksCount = defaults.integer(forKey: Keys.savedClicksCount)
        self.iCloudSyncEnabled = defaults.bool(forKey: Keys.iCloudSyncEnabled)
        self.proMultiLanguageAutoDetect = defaults.bool(forKey: Keys.proMultiLanguageAutoDetect)
        self.proFimEnabled = defaults.object(forKey: Keys.proFimEnabled) == nil ? true : defaults.bool(forKey: Keys.proFimEnabled)
        self.proDeepContextEnabled = defaults.bool(forKey: Keys.proDeepContextEnabled)
        self.hasCompletedOnboarding = defaults.bool(forKey: Keys.hasCompletedOnboarding)
        self.hasMigratedDefaultModelToGemma = defaults.bool(forKey: Keys.hasMigratedDefaultModelToGemma)
        
        let savedIconStyle = defaults.object(forKey: Keys.statusBarIconStyle) as? Int
        self.statusBarIconStyle = StatusBarIconStyle(rawValue: savedIconStyle ?? 0) ?? .languageBadge
        
        // Load layouts: validate against actual system installed layouts and dynamically merge
        let systemLayouts = KeyboardLayoutDetector.getInstalledLayouts()
        let systemIDs = Set(systemLayouts.map { $0.id.lowercased() })
        let resolvedEnabledLayouts: [KeyboardLayout]
        
        if let data = defaults.data(forKey: Keys.enabledLayouts),
           let savedLayouts = try? JSONDecoder().decode([KeyboardLayout].self, from: data),
           !savedLayouts.isEmpty {
            var merged: [KeyboardLayout] = []
            let validSaved = savedLayouts.filter { systemIDs.contains($0.id.lowercased()) }
            let validSavedIDs = Set(validSaved.map { $0.id.lowercased() })
            merged.append(contentsOf: validSaved)
            for layout in systemLayouts {
                if !validSavedIDs.contains(layout.id.lowercased()) {
                    merged.append(layout)
                }
            }
            if merged.count >= 2 {
                resolvedEnabledLayouts = merged
            } else {
                resolvedEnabledLayouts = systemLayouts
                if let encoded = try? JSONEncoder().encode(systemLayouts) {
                    defaults.set(encoded, forKey: Keys.enabledLayouts)
                }
            }
        } else {
            resolvedEnabledLayouts = systemLayouts
        }
        self.enabledLayouts = resolvedEnabledLayouts

        migrateSelectedModelFromQwenIfGemmaAvailable()
        setupInputSourceObservers()
    }
    
    // MARK: - Methods
    
    func migrateSelectedModelFromQwenIfGemmaAvailable(candidatePaths: [String]? = nil) {
        guard !hasMigratedDefaultModelToGemma else { return }
        guard selectedModelId.hasPrefix("qwen") else { return }
        let fm = FileManager.default
        let paths: [String]
        if let customPaths = candidatePaths {
            paths = customPaths
        } else if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let gemmaFileName = "gemma-4-E2B-i1-Q4_K_M.gguf"
            paths = [
                appSupport.appendingPathComponent("Dopishi/Models/\(gemmaFileName)").path,
                appSupport.appendingPathComponent("app.cotypist.Cotypist/Models/\(gemmaFileName)").path,
                appSupport.appendingPathComponent("LangSwitcher/Models/\(gemmaFileName)").path
            ]
        } else {
            paths = []
        }
        
        let gemmaExistsLocally = paths.contains { path in
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            return fm.fileExists(atPath: resolved) && ((try? fm.attributesOfItem(atPath: resolved)[.size] as? Int64) ?? 0) > 10_000_000
        }
        
        if gemmaExistsLocally {
            NSLog("[LangSwitcher] SettingsManager: migrating selectedModelId from %@ to gemma-4-e2b because Gemma 4 E2B is available locally", selectedModelId)
            selectedModelId = "gemma-4-e2b"
            defaults.set("gemma-4-e2b", forKey: Keys.selectedModelId)
            hasMigratedDefaultModelToGemma = true
        }
    }

    func migrateAutoCompletionDelayIfNeeded() {
        let savedDelay = defaults.object(forKey: Keys.autoCompletionDelay) as? Double
        if let saved = savedDelay, abs(saved - 0.035) < 0.001 {
            NSLog("[LangSwitcher] SettingsManager: migrating autoCompletionDelay from 0.035 to 0.150")
            autoCompletionDelay = 0.150
            defaults.set(0.150, forKey: Keys.autoCompletionDelay)
        }
    }
    
    private func setupInputSourceObservers() {
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(systemInputSourcesDidChange),
            name: NSNotification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(systemInputSourcesDidChange),
            name: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemInputSourcesDidChange),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(systemInputSourcesDidChange),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func systemInputSourcesDidChange() {
        Task { @MainActor in
            LayoutCharacterMap.clearDynamicCache()
            self.refreshSystemLayouts()
        }
    }

    func refreshSystemLayouts() {
        let systemLayouts = KeyboardLayoutDetector.getInstalledLayouts()
        guard !systemLayouts.isEmpty else { return }
        let systemIDs = Set(systemLayouts.map { $0.id.lowercased() })
        
        var merged: [KeyboardLayout] = []
        let currentValid = enabledLayouts.filter { systemIDs.contains($0.id.lowercased()) }
        let currentValidIDs = Set(currentValid.map { $0.id.lowercased() })
        merged.append(contentsOf: currentValid)
        for layout in systemLayouts {
            if !currentValidIDs.contains(layout.id.lowercased()) {
                merged.append(layout)
            }
        }
        let finalLayouts = merged.isEmpty ? systemLayouts : merged
        if finalLayouts != enabledLayouts {
            NSLog("[LangSwitcher] refreshSystemLayouts: updated enabledLayouts from \(enabledLayouts.count) to \(finalLayouts.count) layouts")
            enabledLayouts = finalLayouts
        }
    }
    
    func incrementConversionCount() {
        conversionCount += 1
    }

    func incrementRecoveryCount() {
        recoveryCount += 1
    }

    func incrementRecoveryRevertCount() {
        recoveryRevertCount += 1
    }
    
    func recordSavedText(inserted: Int, typed: Int) {
        let saved = max(0, inserted - typed)
        savedCharactersCount += saved
        savedClicksCount += saved
        defaults.set(savedCharactersCount, forKey: Keys.savedCharactersCount)
        defaults.set(savedClicksCount, forKey: Keys.savedClicksCount)
    }

    func recordAutoCorrection(charCount: Int) {
        savedCharactersCount += charCount
        savedClicksCount += charCount * 2
        defaults.set(savedCharactersCount, forKey: Keys.savedCharactersCount)
        defaults.set(savedClicksCount, forKey: Keys.savedClicksCount)
    }

    func resetStatistics() {
        conversionCount = 0
        recoveryCount = 0
        recoveryRevertCount = 0
        savedCharactersCount = 0
        savedClicksCount = 0
        defaults.set(0, forKey: Keys.conversionCount)
        defaults.set(0, forKey: Keys.recoveryCount)
        defaults.set(0, forKey: Keys.recoveryRevertCount)
        defaults.set(0, forKey: Keys.savedCharactersCount)
        defaults.set(0, forKey: Keys.savedClicksCount)
    }
    
    func refreshLaunchAtLoginStatus() {
        let status = LaunchAtLoginHelper.status
        guard status != .notFound && status != .requiresApproval else { return }
        let systemEnabled = (status == .enabled)
        if launchAtLogin != systemEnabled {
            isSyncingLaunchAtLogin = true
            launchAtLogin = systemEnabled
            isSyncingLaunchAtLogin = false
        }
    }
    
    private func saveLayouts() {
        if let data = try? JSONEncoder().encode(enabledLayouts) {
            defaults.set(data, forKey: Keys.enabledLayouts)
        }
    }
}

// MARK: - Launch at Login Helper

public enum LaunchAtLoginHelper {
    public static var isEnabled: Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    public static var status: SMAppService.Status {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status
        }
        return .notFound
    }

    public static var requiresApproval: Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .requiresApproval
        }
        return false
    }

    @discardableResult
    public static func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    if SMAppService.mainApp.status != .enabled {
                        try SMAppService.mainApp.register()
                        NSLog("[LangSwitcher] SMAppService registered mainApp for launch at login")
                    }
                } else {
                    if SMAppService.mainApp.status == .enabled {
                        try SMAppService.mainApp.unregister()
                        NSLog("[LangSwitcher] SMAppService unregistered mainApp from launch at login")
                    }
                }
                return true
            } catch {
                NSLog("[LangSwitcher] LaunchAtLoginHelper error (enabled=\(enabled)): \(error)")
                return false
            }
        }
        return false
    }

    public static func syncStatus(preferenceEnabled: Bool) {
        if #available(macOS 13.0, *) {
            let currentStatus = SMAppService.mainApp.status
            if preferenceEnabled && currentStatus != .enabled && currentStatus != .requiresApproval {
                do {
                    try SMAppService.mainApp.register()
                    NSLog("[LangSwitcher] Synced launch at login: registered")
                } catch {
                    NSLog("[LangSwitcher] Synced launch at login failed to register: \(error)")
                }
            } else if !preferenceEnabled && currentStatus == .enabled {
                do {
                    try SMAppService.mainApp.unregister()
                    NSLog("[LangSwitcher] Synced launch at login: unregistered")
                } catch {
                    NSLog("[LangSwitcher] Synced launch at login failed to unregister: \(error)")
                }
            }
        }
    }

    public static func openSystemSettings() {
        if #available(macOS 13.0, *) {
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}
