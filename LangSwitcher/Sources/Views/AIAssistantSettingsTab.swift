import SwiftUI
import UniformTypeIdentifiers

// MARK: - Completions Settings Tab

struct CompletionsSettingsTab: View {
    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var l10n: LocalizationManager
    var openShortcuts: (ShortcutSection) -> Void = { _ in }

    var body: some View {
        Form {
            // MARK: - Master Toggle
            Section(l10n.t("general.autocompletion")) {
                Toggle(l10n.t("autocompletion.enabled"), isOn: $settingsManager.autoCompletionEnabled)
                    .font(.headline)

                Text(l10n.t("autocompletion.desc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if settingsManager.autoCompletionEnabled {
                // MARK: - Acceptance Behavior
                Section(l10n.t("completions.section.acceptance")) {
                    Toggle(l10n.t("autocompletion.acceptEntirePhrase"), isOn: $settingsManager.autoCompletionAcceptEntirePhrase)
                    Text(l10n.t("autocompletion.acceptEntirePhraseDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("autocompletion.includeTrailingSpace"), isOn: $settingsManager.autoCompletionIncludeTrailingSpace)
                    Text(l10n.t("autocompletion.includeTrailingSpaceDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("autocompletion.includeTrailingPunctuation"), isOn: $settingsManager.autoCompletionIncludeTrailingPunctuation)
                    Text(l10n.t("autocompletion.includeTrailingPunctuationDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // MARK: - Suggestions Tuning
                Section(l10n.t("completions.section.tuning")) {
                    Stepper("\(l10n.t("autocompletion.minPrefixLength")) \(settingsManager.autoCompletionMinPrefixLength)", value: $settingsManager.autoCompletionMinPrefixLength, in: 2...5)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(l10n.t("autocompletion.delay"))
                            Spacer()
                            Text("\(Int(settingsManager.autoCompletionDelay * 1000)) \(l10n.t("common.ms"))")
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $settingsManager.autoCompletionDelay, in: 0.0...0.30, step: 0.025)
                    }
                    .padding(.vertical, 2)

                    Toggle(l10n.t("autocompletion.includeCrossLayout"), isOn: $settingsManager.autoCompletionIncludeCrossLayout)
                    Text(l10n.t("autocompletion.crossLayoutDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("autocompletion.suggestProfanity"), isOn: $settingsManager.autoCompletionSuggestProfanity)
                    Text(l10n.t("autocompletion.suggestProfanityDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Toggle(l10n.t("autocompletion.fim"), isOn: $settingsManager.proFimEnabled)
                        Spacer()
                        ProBadge()
                    }
                    .padding(.top, 2)

                    Text(l10n.t("autocompletion.fimDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // MARK: - Shortcuts Link
                Section(l10n.t("shortcuts.link.sectionTitle")) {
                    ShortcutLinkRow(
                        title: l10n.t("shortcuts.section.completions"),
                        currentValue: "\(settingsManager.autoCompletionAcceptKey.displayName) · \(settingsManager.autoCompletionAcceptAllKey.displayName)"
                    ) {
                        openShortcuts(.completions)
                    }
                }

                // MARK: - Interactive Sandbox
                Section {
                    CompletionDemoTextField()
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - AI Assistant Settings Tab

struct AIAssistantSettingsTab: View {
    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var l10n: LocalizationManager

    @ObservedObject private var modelManager = AIModelManager.shared
    @ObservedObject private var powerService = PowerService.shared
    @ObservedObject private var inferenceEngine = AIInferenceEngine.shared
    @ObservedObject private var profiler = AIModelProfiler.shared
    @ObservedObject private var textHistoryStore = UserTextHistoryStore.shared
    @ObservedObject private var attentionCenter = AttentionCenter.shared
    @ObservedObject private var batteryManager = BatteryPowerManager.shared
    @ObservedObject private var loraManager = LoRAAdapterManager.shared

    @State private var modelToDelete: RecommendedAIModel?
    @State private var showDeleteAlert = false
    @State private var showClearHistoryAlert = false

    var body: some View {
        Form {
            // MARK: - Master Switch & Engine Status
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 28))
                            .foregroundStyle(.tint)
                            .frame(width: 32)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t("ai.masterSwitch.title"))
                                .font(.headline)
                            Text(settingsManager.aiPredictiveEnabled ? l10n.t("ai.masterSwitch.activeDesc") : l10n.t("ai.masterSwitch.disabledDesc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Toggle("", isOn: Binding(
                            get: { settingsManager.aiPredictiveEnabled },
                            set: { newValue in
                                settingsManager.aiPredictiveEnabled = newValue
                                if newValue {
                                    Task { await inferenceEngine.ensureRunning() }
                                } else {
                                    inferenceEngine.stop()
                                }
                            }
                        ))
                        .toggleStyle(.switch)
                    }

                    Divider()

                    // Engine status indicator
                    HStack(spacing: 8) {
                        Circle()
                            .fill(settingsManager.aiPredictiveEnabled && inferenceEngine.isRunning ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 8, height: 8)

                        if !settingsManager.aiPredictiveEnabled {
                            Text(l10n.t("ai.status.offMemoryFreed"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if inferenceEngine.isStarting {
                            Text(l10n.t("ai.status.starting"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ProgressView()
                                .controlSize(.mini)
                        } else if inferenceEngine.isRunning {
                            let loadedName = (inferenceEngine.currentLoadedModelPath as NSString?)?.lastPathComponent ?? modelManager.currentModel.name
                            Text(String(format: l10n.t("ai.status.running"), loadedName))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(l10n.t("ai.status.stopped"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if settingsManager.aiPredictiveEnabled {
                            if !inferenceEngine.isRunning && modelManager.isDownloaded(model: modelManager.currentModel) {
                                Button(l10n.t("ai.engine.start")) {
                                    Task {
                                        await inferenceEngine.ensureRunning()
                                    }
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                            } else if inferenceEngine.isRunning {
                                Button(l10n.t("ai.engine.restart")) {
                                    Task {
                                        inferenceEngine.stop()
                                        _ = await inferenceEngine.ensureRunning()
                                    }
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                            }
                        }
                    }
                    .padding(.top, 2)

                    // Inline Prediction Conflict Warning
                    if attentionCenter.activeIssues.contains(where: { $0.id == .inlinePredictionConflict }) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.body)
                                .foregroundStyle(.orange)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(l10n.t("attention.inlinePredictionConflict.title"))
                                    .font(.subheadline)
                                    .bold()
                                Text(l10n.t("attention.inlinePredictionConflict.desc"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button(l10n.t("attention.inlinePredictionConflict.action")) {
                                    InlinePredictionManager.disableAutomaticInlinePrediction()
                                    attentionCenter.refreshIssues()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .padding(.top, 2)
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.vertical, 4)
            }

            Section(l10n.t("ai.instructions.title")) {
                VStack(alignment: .leading, spacing: 12) {
                    // Persona & LoRA Picker
                    VStack(alignment: .leading, spacing: 6) {
                        Picker(l10n.t("ai.persona.title"), selection: $loraManager.activeAdapterId) {
                            ForEach(loraManager.allAdapters) { adapter in
                                Label(localizedPersonaName(for: adapter), systemImage: adapter.icon)
                                    .tag(adapter.id)
                            }
                        }
                        .pickerStyle(.menu)

                        if let active = loraManager.activeAdapter {
                            HStack {
                                Image(systemName: active.icon)
                                    .foregroundStyle(Color.accentColor)
                                Text(localizedPersonaDesc(for: active))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(6)
                            .background(Color(NSColor.controlBackgroundColor).opacity(0.5))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }

                    Divider()

                    Text(l10n.t("ai.instructions.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $settingsManager.aiCustomInstructions)
                        .font(.body)
                        .frame(minHeight: 64, maxHeight: 100)
                        .padding(4)
                        .background(Color(NSColor.textBackgroundColor))
                        .cornerRadius(6)
                    HStack(spacing: 8) {
                        presetButton(titleKey: "ai.instructions.preset.coder", textKey: "ai.instructions.preset.coder.text")
                        presetButton(titleKey: "ai.instructions.preset.concise", textKey: "ai.instructions.preset.concise.text")
                        presetButton(titleKey: "ai.instructions.preset.business", textKey: "ai.instructions.preset.business.text")
                        Spacer()
                        if !settingsManager.aiCustomInstructions.isEmpty {
                            Button(l10n.t("ai.instructions.clear")) { settingsManager.aiCustomInstructions = "" }
                                .buttonStyle(.link)
                        }
                    }
                }
            }

            // MARK: - Section 2: Local AI Models (Dropdown & RAM Guide)
            Section(l10n.t("ai.model.recommended")) {
                VStack(alignment: .leading, spacing: 8) {
                    // Model Dropdown Picker
                    Picker(l10n.t("ai.model.picker.label"), selection: Binding(
                        get: { settingsManager.selectedModelId },
                        set: { newId in
                            if newId == RecommendedAIModel.customModelID {
                                if settingsManager.customModelPath.isEmpty {
                                    selectCustomModelFile()
                                } else {
                                    modelManager.selectCustomModel(path: settingsManager.customModelPath)
                                    Task {
                                        await inferenceEngine.ensureRunning()
                                    }
                                }
                            } else {
                                let model = RecommendedAIModel.model(for: newId)
                                modelManager.selectModel(model)
                                Task {
                                    await inferenceEngine.ensureRunning()
                                }
                            }
                        }
                    )) {
                        Section(header: Text(l10n.t("ai.model.tier.8gb"))) {
                            ForEach(RecommendedAIModel.allModels.filter { $0.ramTier == "8 GB" }) { model in
                                Text(pickerTitle(for: model)).tag(model.id)
                            }
                        }
                        Section(header: Text(l10n.t("ai.model.tier.8_16gb"))) {
                            ForEach(RecommendedAIModel.allModels.filter { $0.ramTier == "8–16 GB" || $0.ramTier == "16 GB" }) { model in
                                Text(pickerTitle(for: model)).tag(model.id)
                            }
                        }
                        Section(header: Text(l10n.t("ai.model.tier.24gb"))) {
                            ForEach(RecommendedAIModel.allModels.filter { $0.ramTier.contains("24") }) { model in
                                Text(pickerTitle(for: model)).tag(model.id)
                            }
                        }
                        Divider()
                        Section(header: Text(l10n.t("ai.model.section.custom"))) {
                            Text(customPickerTitle).tag(RecommendedAIModel.customModelID)
                        }
                    }
                    .pickerStyle(.menu)

                    // Details Card for Selected Model
                    selectedModelCard(modelManager.currentModel)

                    // Background downloads strip (models downloading while another model is selected)
                    let backgroundDownloads = modelManager.activeDownloadingModels.filter { $0.id != modelManager.currentModel.id }
                    if !backgroundDownloads.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(backgroundDownloads) { model in
                                backgroundDownloadRow(model)
                            }
                        }
                    }

                    Divider()
                        .padding(.vertical, 2)

                    // Concise RAM Recommendations Guide
                    ramRecommendationsGuide

                    if let diskSummary = diskUsageSummaryText {
                        Text(diskSummary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            // MARK: - Section 3: Predictive Continuation Parameters
            Section(l10n.t("ai.predictive.parameters")) {
                if !settingsManager.aiPredictiveEnabled {
                    Text(l10n.t("ai.masterSwitch.disabledDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(l10n.t("ai.predictive.wordCount"))
                            Spacer()
                            Text(continuationLengthLabel(settingsManager.aiMaxContinuationWords))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        Picker(l10n.t("ai.predictive.wordCount"), selection: $settingsManager.aiMaxContinuationWords) {
                            Text("1").tag(1)
                            Text("2").tag(2)
                            Text("3").tag(3)
                            Text("4").tag(4)
                            Text(String(format: l10n.t("ai.predictive.wordsPro"), 8)).tag(8)
                            Text(String(format: l10n.t("ai.predictive.wordsPro"), 15)).tag(15)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(maxWidth: .infinity)
                    }
                    .padding(.top, 4)

                    if settingsManager.aiMaxContinuationWords > 4 {
                        HStack(spacing: 6) {
                            ProBadge()
                            Text(l10n.t("ai.predictive.proLengthDesc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 2)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(l10n.t("ai.predictive.debounceDelay"))
                            Spacer()
                            Text("\(Int((settingsManager.aiDebounceDelay * 1000).rounded())) \(l10n.t("common.ms"))")
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        Slider(
                            value: $settingsManager.aiDebounceDelay,
                            in: 0.15...1.0,
                            step: 0.05
                        )
                        .labelsHidden()
                        .frame(maxWidth: .infinity)

                        HStack {
                            Text(l10n.t("ai.predictive.fast"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(l10n.t("ai.predictive.slow"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 6)

                    Toggle(l10n.t("ai.predictive.streaming"), isOn: $settingsManager.aiStreamingEnabled)
                        .padding(.top, 6)

                    Text(l10n.t("ai.predictive.streaming.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("ai.predictive.screenContext"), isOn: $settingsManager.aiScreenContextEnabled)
                        .padding(.top, 6)

                    Text(l10n.t("ai.predictive.screenContext.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("ai.clipboardContext.enable"), isOn: $settingsManager.aiClipboardContextEnabled)
                        .padding(.top, 6)

                    Text(l10n.t("ai.clipboardContext.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Toggle(l10n.t("ai.deepContext"), isOn: $settingsManager.proDeepContextEnabled)
                        Spacer()
                        ProBadge()
                    }
                    .padding(.top, 6)

                    Text(l10n.t("ai.deepContextDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(l10n.t("ai.fieldAnchor.title"), isOn: $settingsManager.showFieldAnchorBadge)
                        .padding(.top, 6)

                    Text(l10n.t("ai.fieldAnchor.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // MARK: - Section 4: Battery Mode
            Section(l10n.t("ai.battery.title")) {
                Toggle(l10n.t("ai.battery.adaptiveManagement"), isOn: $settingsManager.aiBatteryModeEnabled)

                Text(l10n.t("ai.battery.desc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if settingsManager.aiBatteryModeEnabled {
                    Picker(l10n.t("ai.battery.policy.label"), selection: $settingsManager.aiBatteryPolicy) {
                        ForEach(BatteryPowerPolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                    .pickerStyle(.menu)

                    Text(settingsManager.aiBatteryPolicy.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Circle()
                        .fill(powerService.isOnBattery ? Color.orange : Color.green)
                        .frame(width: 8, height: 8)
                    Text(batteryManager.statusDescription(l10n: l10n))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }

            // MARK: - Section 5: Benchmark Profiler
            Section(l10n.t("ai.benchmark.title")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(l10n.t("ai.benchmark.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Button {
                            Task {
                                await profiler.runBenchmark()
                            }
                        } label: {
                            if profiler.isRunning {
                                HStack(spacing: 6) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text(l10n.t("ai.benchmark.running"))
                                }
                            } else {
                                Label(l10n.t("ai.benchmark.run"), systemImage: "gauge.with.dots.needle.bottom.50percent")
                            }
                        }
                        .disabled(profiler.isRunning || (!inferenceEngine.isRunning && !modelManager.isDownloaded(model: modelManager.currentModel)))

                        Spacer()

                        if let report = profiler.lastReport {
                            Text(String(format: l10n.t("ai.benchmark.lastRun"), report.date.formatted(date: .omitted, time: .shortened)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let report = profiler.lastReport {
                        VStack(alignment: .leading, spacing: 8) {
                            Divider()
                                .padding(.vertical, 2)

                            if report.samples.allSatisfy({ $0.continuation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                    Text(l10n.t("ai.benchmark.error.noResponse"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.orange.opacity(0.12))
                                .cornerRadius(6)
                            }

                            HStack(spacing: 12) {
                                statCard(
                                    title: l10n.t("ai.benchmark.ttft"),
                                    value: String(format: "%.0f %@", report.averageTTFTMs, l10n.t("common.ms")),
                                    icon: "bolt.fill",
                                    color: .orange
                                )
                                statCard(
                                    title: l10n.t("ai.benchmark.latency"),
                                    value: String(format: "%.0f %@", report.averageLatencyMs, l10n.t("common.ms")),
                                    icon: "clock.arrow.circlepath",
                                    color: .blue
                                )
                                statCard(
                                    title: l10n.t("ai.benchmark.speed"),
                                    value: String(format: "%.1f %@", report.averageTokensPerSecond, l10n.t("ai.benchmark.tps")),
                                    icon: "speedometer",
                                    color: .green
                                )
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text(l10n.t("ai.benchmark.samples"))
                                    .font(.caption)
                                    .fontWeight(.medium)
                                    .foregroundStyle(.secondary)

                                ForEach(report.samples) { sample in
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text("\"\(sample.prompt)\"")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            Spacer()
                                            Text(String(format: "%.0f %@", sample.ttftMs, l10n.t("common.ms")))
                                                .font(.caption2)
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                        }
                                        HStack {
                                            Text("→ ")
                                                .font(.caption)
                                                .foregroundStyle(.tint)
                                            Text(sample.continuation)
                                                .font(.caption)
                                                .fontWeight(.semibold)
                                            Spacer()
                                            Image(systemName: sample.isAppropriate ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                                .font(.caption)
                                                .foregroundStyle(sample.isAppropriate ? .green : .orange)
                                        }
                                    }
                                    .padding(6)
                                    .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
                                    .cornerRadius(6)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            // MARK: - Section 7: Personalization & Writing History
            Section(l10n.t("ai.personalization.title")) {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(l10n.t("ai.userProfile.title"))
                            .font(.subheadline)
                            .fontWeight(.medium)
                        Text(l10n.t("ai.userProfile.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $settingsManager.aiUserProfile)
                                .font(.body)
                                .frame(minHeight: 54, maxHeight: 80)
                                .padding(4)
                                .background(Color(NSColor.textBackgroundColor))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                )
                            if settingsManager.aiUserProfile.isEmpty {
                                Text(l10n.t("ai.userProfile.placeholder"))
                                    .font(.body)
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 8)
                                    .allowsHitTesting(false)
                            }
                        }
                    }

                    Divider()
                        .padding(.vertical, 2)

                    Toggle(l10n.t("ai.personalization.enable"), isOn: $settingsManager.aiPersonalizationEnabled)

                    Text(l10n.t("ai.personalization.desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if settingsManager.aiPersonalizationEnabled {
                        HStack {
                            Text(String(format: l10n.t("ai.personalization.count"), textHistoryStore.totalSnippetCount))
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Spacer()

                            if textHistoryStore.totalSnippetCount > 0 {
                                Button(l10n.t("ai.personalization.clear")) {
                                    showClearHistoryAlert = true
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                                .foregroundStyle(.red)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            modelToDelete?.isCustom == true ? l10n.t("ai.model.custom.disconnectConfirm") : l10n.t("ai.model.deleteConfirm"),
            isPresented: $showDeleteAlert,
            titleVisibility: .visible
        ) {
            Button(
                modelToDelete?.isCustom == true ? l10n.t("ai.model.custom.disconnect") : l10n.t("ai.model.deleteButton"),
                role: .destructive
            ) {
                if let model = modelToDelete {
                    if model.id == settingsManager.selectedModelId {
                        inferenceEngine.stop()
                    }
                    modelManager.deleteModel(model: model)
                }
            }
            Button(l10n.t("common.cancel"), role: .cancel) {}
        }
        .confirmationDialog(
            l10n.t("ai.personalization.clearConfirm"),
            isPresented: $showClearHistoryAlert,
            titleVisibility: .visible
        ) {
            Button(l10n.t("ai.personalization.clear"), role: .destructive) {
                textHistoryStore.clearHistory()
                AutocompletionAdaptiveStore.shared.clearAll()
            }
            Button(l10n.t("common.cancel"), role: .cancel) {}
        }
    }

    // MARK: - Helper Views & Components

    private func pickerTitle(for model: RecommendedAIModel) -> String {
        let modelState = modelManager.state(for: model)
        let statusTag: String
        switch modelState {
        case .ready:
            statusTag = " ✓"
        case .downloading(let progress, _, _):
            statusTag = " ↓ \(Int(progress * 100))%"
        case .error:
            statusTag = " ⚠"
        case .notDownloaded:
            statusTag = ""
        }
        let pro = (model.ramTier.contains("24") || model.id == "gemma-4-e2b") ? " · PRO" : ""
        let star = model.isDefault ? " ★" : ""
        return "\(model.name) · \(model.localizedSize(using: l10n))\(star)\(pro)\(statusTag)"
    }

    private var customPickerTitle: String {
        if settingsManager.customModelPath.isEmpty {
            return l10n.t("ai.model.custom.option")
        }
        let fileName = (settingsManager.customModelPath as NSString).lastPathComponent
        let size = modelManager.currentModel.isCustom ? modelManager.currentModel.localizedSize(using: l10n) : ""
        let sizePart = size.isEmpty ? "" : " · \(size)"
        return "📁 \(fileName)\(sizePart) ✓"
    }

    private func isEngineLoaded(model: RecommendedAIModel) -> Bool {
        guard inferenceEngine.isRunning, let loadedPath = inferenceEngine.currentLoadedModelPath else {
            return false
        }
        if model.isCustom {
            return loadedPath == settingsManager.customModelPath
        }
        return loadedPath == modelManager.modelPath(for: model)
    }

    @ViewBuilder
    private func modelStatusBadge(for model: RecommendedAIModel, state: AIModelState) -> some View {
        switch state {
        case .ready:
            let active = isEngineLoaded(model: model)
            HStack(spacing: 4) {
                Image(systemName: active ? "bolt.circle.fill" : "checkmark.circle.fill")
                    .font(.caption2)
                Text(l10n.t(active ? "ai.model.active" : "ai.model.downloaded"))
                    .font(.caption2)
                    .fontWeight(.medium)
            }
            .foregroundStyle(.green)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.green.opacity(0.12))
            .clipShape(Capsule())
        case .downloading(let progress, _, _):
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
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
        case .notDownloaded:
            Text(l10n.t("ai.model.status.notDownloaded"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.1))
                .clipShape(Capsule())
        }
    }

    @ViewBuilder
    private func backgroundDownloadRow(_ model: RecommendedAIModel) -> some View {
        if case .downloading(let progress, _, _) = modelManager.state(for: model) {
            let speed = modelManager.downloadSpeed(for: model)
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.blue)
                Button {
                    modelManager.selectModel(model)
                } label: {
                    Text(model.name)
                        .font(.caption)
                        .fontWeight(.medium)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)

                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 110)

                Text(speed.isEmpty ? "\(Int(progress * 100))%" : "\(Int(progress * 100))% · \(speed)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Spacer(minLength: 4)

                Button(l10n.t("ai.model.cancelDownload")) {
                    modelManager.cancelDownload(model: model)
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

    private func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= 1024 {
            return String(format: "%.2f %@", mb / 1024, l10n.currentLanguage == "ru" ? "ГБ" : "GB")
        }
        return String(format: "%.0f %@", mb, l10n.currentLanguage == "ru" ? "МБ" : "MB")
    }

    private var diskUsageSummaryText: String? {
        let llmBytes = WhisperDictationEngine.directorySizeBytes(at: modelManager.modelsDirectoryURL)
        let tinyASRBytes = TinyASRDictationEngine.shared.downloadedModelsSizeBytes
        let whisperBytes = WhisperDictationEngine.shared.downloadedModelsSizeBytes
        let parakeetBytes = ParakeetDictationEngine.shared.downloadedModelsSizeBytes
        let totalBytes = llmBytes + tinyASRBytes + whisperBytes + parakeetBytes
        guard totalBytes > 0 else { return nil }
        let summary = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        var parts: [String] = []
        if llmBytes > 0 { parts.append("AI: \(ByteCountFormatter.string(fromByteCount: llmBytes, countStyle: .file))") }
        if tinyASRBytes > 0 { parts.append("TinyASR: \(ByteCountFormatter.string(fromByteCount: tinyASRBytes, countStyle: .file))") }
        if whisperBytes > 0 { parts.append("Whisper: \(ByteCountFormatter.string(fromByteCount: whisperBytes, countStyle: .file))") }
        if parakeetBytes > 0 { parts.append("Parakeet: \(ByteCountFormatter.string(fromByteCount: parakeetBytes, countStyle: .file))") }
        let detail = parts.count > 1 ? "\(summary) (\(parts.joined(separator: " · ")))" : summary
        return String(format: l10n.t("models.diskUsage"), detail)
    }

    @ViewBuilder
    private func selectedModelCard(_ model: RecommendedAIModel) -> some View {
        let modelState = modelManager.state(for: model)
        let isDownloaded = modelState.isReady
        let speed = modelManager.downloadSpeed(for: model)

        VStack(alignment: .leading, spacing: 8) {
            // Header: Name, compact spec pill, clear status badge
            HStack(alignment: .center, spacing: 6) {
                Text(model.name)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(1)

                let specParts = [model.localizedSize(using: l10n), l10n.t(model.ramTierKey)]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if !specParts.isEmpty {
                    Text(specParts)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if model.ramTier.contains("24") || model.id == "gemma-4-e2b" {
                    ProBadge()
                }

                Spacer()

                modelStatusBadge(for: model, state: modelState)
            }

            // Single concise line for custom path (omit verbose marketing text)
            if model.isCustom {
                Text(settingsManager.customModelPath.isEmpty
                     ? l10n.t("ai.model.custom.noFileSelected")
                     : settingsManager.customModelPath)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            // Error details when download or validation failed
            if case .error(let message) = modelState {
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

            // Download progress bar
            if case .downloading(let progress, let bytesWritten, let totalBytes) = modelState {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)

                    HStack(spacing: 6) {
                        Text("\(formatBytes(bytesWritten)) / \(formatBytes(totalBytes))")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        if !speed.isEmpty {
                            Text("· \(speed)")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(l10n.t("ai.model.cancelDownload")) {
                            modelManager.cancelDownload(model: model)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            } else {
                // Action row
                HStack(spacing: 8) {
                    if model.isCustom {
                        Button {
                            selectCustomModelFile()
                        } label: {
                            Label(
                                settingsManager.customModelPath.isEmpty ? l10n.t("ai.model.custom.chooseFile") : l10n.t("ai.model.custom.changeFile"),
                                systemImage: "folder"
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if !settingsManager.customModelPath.isEmpty {
                            Button(role: .destructive) {
                                modelToDelete = model
                                showDeleteAlert = true
                            } label: {
                                Text(l10n.t("ai.model.custom.disconnect"))
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    } else if isDownloaded {
                        Button {
                            modelToDelete = model
                            showDeleteAlert = true
                        } label: {
                            Label(l10n.t("ai.model.deleteButton"), systemImage: "trash")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                    } else {
                        let isError: Bool = { if case .error = modelState { return true } else { return false } }()
                        Button {
                            modelManager.startDownload(model: model)
                        } label: {
                            Label(
                                l10n.t(isError ? "ai.model.retryDownload" : "ai.model.downloadShort"),
                                systemImage: isError ? "arrow.clockwise" : "arrow.down.circle"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Spacer()
                }
            }
        }
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
        .cornerRadius(8)
    }

    // MARK: - RAM Recommendations Guide

    @ViewBuilder
    private var ramRecommendationsGuide: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "memorychip")
                    .foregroundStyle(.blue)
                    .font(.caption)
                Text(l10n.t("ai.ramGuide.title"))
                    .font(.caption)
                    .fontWeight(.semibold)
            }

            VStack(alignment: .leading, spacing: 5) {
                ramGuideRow(
                    tierBadge: l10n.t("ai.ramGuide.badge.8gb"),
                    badgeColor: .green,
                    text: l10n.t("ai.ramGuide.8gb")
                )
                ramGuideRow(
                    tierBadge: l10n.t("ai.ramGuide.badge.16gb"),
                    badgeColor: .blue,
                    text: l10n.t("ai.ramGuide.16gb")
                )
                ramGuideRow(
                    tierBadge: l10n.t("ai.ramGuide.badge.24gb"),
                    badgeColor: .purple,
                    text: l10n.t("ai.ramGuide.24gb")
                )
            }
        }
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.4))
        .cornerRadius(8)
    }

    private func localizedPersonaName(for adapter: LoRAAdapterDescriptor) -> String {
        let key = "ai.persona.\(adapter.id).name"
        let localized = l10n.t(key)
        return localized == key ? adapter.name : localized
    }

    private func localizedPersonaDesc(for adapter: LoRAAdapterDescriptor) -> String {
        let key = "ai.persona.\(adapter.id).desc"
        let localized = l10n.t(key)
        if localized != key {
            return localized
        }
        return l10n.currentLanguage == "ru" ? adapter.systemPromptRu : adapter.systemPromptEn
    }

    @ViewBuilder
    private func ramGuideRow(tierBadge: String, badgeColor: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(tierBadge)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(badgeColor)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(badgeColor.opacity(0.12))
                .cornerRadius(4)
                .frame(width: 50, alignment: .leading)

            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func selectCustomModelFile() {
        let panel = NSOpenPanel()
        panel.title = l10n.t("ai.customModel.openPanelTitle")
        panel.prompt = l10n.t("ai.customModel.openPanelPrompt")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let ggufType = UTType(filenameExtension: "gguf") {
            panel.allowedContentTypes = [ggufType, .data]
        } else {
            panel.allowedContentTypes = [.data]
        }

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            modelManager.selectCustomModel(path: url.path)
            Task {
                await inferenceEngine.ensureRunning()
            }
        } else {
            if settingsManager.customModelPath.isEmpty {
                settingsManager.selectedModelId = modelManager.currentModel.id
            }
        }
    }

    private func continuationLengthLabel(_ words: Int) -> String {
        switch words {
        case 1:
            return l10n.t("ai.predictive.currentWordOnly")
        case 8, 15:
            return String(format: l10n.t("ai.predictive.wordsPro"), words)
        default:
            return String(format: l10n.t("ai.predictive.words"), words)
        }
    }

    private var powerStatusText: String {
        if powerService.isOnBattery {
            return l10n.t("ai.battery.status.battery")
        } else {
            return l10n.t("ai.battery.status.ac")
        }
    }

    @ViewBuilder
    private func presetButton(titleKey: String, textKey: String) -> some View {
        Button {
            settingsManager.aiCustomInstructions = l10n.t(textKey)
        } label: {
            Text(l10n.t(titleKey))
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.12))
                .cornerRadius(12)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func statCard(title: String, value: String, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .foregroundStyle(color)
                    .font(.caption)
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.title2)
                .fontWeight(.bold)
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
        .cornerRadius(8)
    }
}
