import Foundation
import AppKit
import Carbon

@MainActor
extension AutoCorrectionService {

    // MARK: - Autocompletion Logic

    /// Dismiss current suggestion popup and ghost text without resetting AI debounce or hiding the field anchor.
    func dismissSuggestionsOnly() {
        if let current = currentAIRequestId {
            if cancelledRequestIds.count > 100 {
                cancelledRequestIds.removeAll(keepingCapacity: true)
            }
            cancelledRequestIds.insert(current)
        }
        activeGhostState = nil
        currentAIRequestId = nil
        completionRefresh.cancel()
        suggestionTarget = nil
        phraseContinuationAnchor = nil
        lastCaretContext = nil
        ghostTextController.hide()
        WordAlternativesController.shared.hide()
        ThesaurusController.shared.hide()
        SmartRepliesController.shared.hide()
        fieldAnchorController.updateContextState(hasScreenContext: false, hasPendingQuestion: false)
        Task { await AILocalEngine.shared.resetStitch() }
    }

    /// Full dismissal called on Escape, App switch, or deactivation.
    func dismissAutocompletion(hideFieldAnchor: Bool = false) {
        if let current = currentAIRequestId {
            cancelledRequestIds.insert(current)
        }
        dismissSuggestionsOnly()
        aiDebounceTimer.cancel()
        ScreenContextService.shared.invalidateCache()
        if hideFieldAnchor {
            fieldAnchorDebounce.cancel()
            fieldAnchorController.hide()
        }
    }

    func scheduleFieldAnchorDebounce() {
        fieldAnchorDebounce.schedule(delay: 0.500) { [weak self] in
            self?.updateFieldAnchor()
        }
    }

    func scheduleAutocompletion() {
        completionRefresh.cancel()
        scheduleFieldAnchorDebounce()
        // Dictionary single-word autocompletion is disabled; completions are provided by AI (words & phrases).
        scheduleAIDebounce()
    }

    func updateFieldAnchor() {
        guard settingsManager.showFieldAnchorBadge, completionsEnabledForCurrentApp, !NSApp.isActive else {
            fieldAnchorController.hide()
            return
        }
        let focus = accessibilityService.focusedFieldRole()
        let frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard AppOverridesManager.shared.completionMode(for: frontmostBundleID) != .disabled else {
            fieldAnchorController.hide()
            return
        }
        guard AutoCorrectionGate.allowsCompletions(
            role: focus?.role,
            subrole: focus?.subrole,
            bundleID: frontmostBundleID,
            excludedBundleIDs: Set(settingsManager.excludedAppBundleIDs)
        ) else {
            fieldAnchorController.hide()
            return
        }
        if let fieldRect = accessibilityService.focusedFieldScreenRect() {
            fieldAnchorController.show(fieldRect: fieldRect)
        } else {
            fieldAnchorController.hide()
        }
    }

    func recordHistorySnippetIfEligible() {
        guard settingsManager.aiPersonalizationEnabled else { return }
        guard !NSApp.isActive else { return }
        let focus = accessibilityService.focusedFieldRole()
        let currentBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
        guard AutoCorrectionGate.allowsCompletions(
            role: focus?.role,
            subrole: focus?.subrole,
            bundleID: currentBundleID,
            excludedBundleIDs: Set(settingsManager.excludedAppBundleIDs)
        ) else { return }
        guard settingsManager.isAIEnabled(for: currentBundleID) else { return }
        
        guard let caretContext = accessibilityService.captureCaretContext(maxSurroundingLength: 1024),
              caretContext.hasUsablePredictionContext else { return }
        
        let text = caretContext.textBeforeCaret
        let lastLine = text.components(separatedBy: .newlines).last ?? text
        guard !AutoCorrectionGate.containsSensitiveInformation(lastLine) else { return }
        let windowInfo = accessibilityService.activeWindowContext()
        var activeDomain: String?
        if let app = NSWorkspace.shared.frontmostApplication,
           BrowserDomainExtractor.isBrowser(bundleID: app.bundleIdentifier) {
            activeDomain = BrowserDomainExtractor.shared.extractDomain(
                pid: app.processIdentifier,
                bundleID: app.bundleIdentifier ?? "",
                focusedElement: accessibilityService.focusedTextElement()
            )
        }
        UserTextHistoryStore.shared.recordSnippet(
            text: lastLine,
            bundleID: currentBundleID,
            domain: activeDomain,
            role: focus?.role,
            subrole: focus?.subrole,
            windowTitle: windowInfo.windowTitle,
            windowElement: windowInfo.windowElement
        )
    }

    func scheduleAIDebounce(force: Bool = false) {
        aiDebounceTimer.cancel()
        guard settingsManager.isAIAllowed, completionsEnabledForCurrentApp, Date() >= (snoozeUntil ?? .distantPast) else { return }
        guard AIModelManager.shared.state.isReady else { return }
        guard !NSApp.isActive else { return }

        let captureRevision = physicalInputRevision
        let activeLayoutID = KeyboardLayoutDetector.getCurrentLayout()?.id ?? "com.apple.keylayout.US"
        let frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard settingsManager.isAIEnabled(for: frontmostBundleID),
              AppOverridesManager.shared.isAllowed(for: frontmostBundleID, isManualTrigger: force) else { return }
        let maxWords = settingsManager.aiMaxContinuationWords

        let effectiveDelay = force ? 0 : BatteryPowerManager.shared.effectiveDebounceDelay(baseDelay: settingsManager.aiDebounceDelay)
        aiDebounceTimer.schedule(delay: effectiveDelay) { [weak self] in
            guard let self = self else { return }
            guard self.physicalInputRevision == captureRevision else { return }
            guard self.settingsManager.isAIAllowed else { return }

            // No one-word fallback: it invents a topic when AX context is unavailable.
            guard self.completionsEnabledForCurrentApp, Date() >= (self.snoozeUntil ?? .distantPast),
                  let caretContext = self.accessibilityService.captureCaretContext(maxSurroundingLength: 2048),
                  caretContext.hasUsablePredictionContext else { return }
            let focus = self.accessibilityService.focusedFieldRole()
            let currentBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            guard AutoCorrectionGate.allowsCompletions(role: focus?.role, subrole: focus?.subrole,
                bundleID: currentBundleID,
                excludedBundleIDs: Set(self.settingsManager.excludedAppBundleIDs)) else { return }
            guard self.settingsManager.isAIEnabled(for: currentBundleID),
                  AppOverridesManager.shared.isAllowed(for: currentBundleID, isManualTrigger: force) else { return }

            let requestId = UUID()
            self.currentAIRequestId = requestId
            let fieldID = caretContext.fieldIdentifier
            let initialBuffer = self.wordBuffer
            let initialCaret = self.accessibilityService.caretScreenRect() ?? .zero

            let liveContext = caretContext.textBeforeCaret
            let currentLang = AIInferenceEngine.containsCyrillic(liveContext) ? "ru" : "en"

            var screenContextText: String?
            var hasPendingQuestion = false
            var webDomain: String?
            if self.settingsManager.aiScreenContextEnabled {
                if let screenCtx = await ScreenContextService.shared.extractScreenContextAsync(
                    frontmostApp: NSWorkspace.shared.frontmostApplication,
                    focusedElement: self.accessibilityService.focusedTextElement(),
                    excludedBundleIDs: Set(self.settingsManager.excludedAppBundleIDs)
                ) {
                    screenContextText = screenCtx.formattedContext
                    hasPendingQuestion = screenCtx.hasPendingQuestion
                    webDomain = screenCtx.webDomain
                }
            }
            if webDomain == nil, let app = NSWorkspace.shared.frontmostApplication,
               BrowserDomainExtractor.isBrowser(bundleID: app.bundleIdentifier) {
                webDomain = BrowserDomainExtractor.shared.extractDomain(
                    pid: app.processIdentifier,
                    bundleID: app.bundleIdentifier ?? "",
                    focusedElement: self.accessibilityService.focusedTextElement()
                )
            }

            guard self.currentAIRequestId == requestId else { return }

            let currentInstructions = self.settingsManager.aiInstructions(
                for: currentBundleID,
                domain: webDomain,
                query: liveContext,
                language: currentLang
            )
            let clipboardContextText = self.settingsManager.aiClipboardContextEnabled
                ? ClipboardContextService.currentClipboardContext(currentContext: liveContext)
                : nil

            self.fieldAnchorController.updateContextState(
                hasScreenContext: screenContextText != nil,
                hasPendingQuestion: hasPendingQuestion
            )

            var effectiveMaxWords = maxWords
            let contextWordCount = liveContext.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").count
            if screenContextText == nil && contextWordCount <= 1 {
                // When there is zero dialogue context and the user has only typed a single word,
                // keep continuation conservative to prevent ungrounded topic invention.
                effectiveMaxWords = min(maxWords, self.wordBuffer.isEmpty ? 1 : 2)
            }

            let hasContext = screenContextText != nil
            let windowInfo = self.accessibilityService.activeWindowContext()
            let appName = windowInfo.appName
            let windowTitle = windowInfo.windowTitle

            let allowProfanity = self.settingsManager.autoCompletionSuggestProfanity
            let afterCaretText = self.settingsManager.proFimEnabled ? String(caretContext.textAfterCaret.prefix(512)) : ""

            if self.settingsManager.aiStreamingEnabled {
                let streamResult = await AIInferenceEngine.shared.predictContinuationStream(
                    context: liveContext,
                    afterCaret: afterCaretText,
                    wordBuffer: self.wordBuffer,
                    maxWords: effectiveMaxWords,
                    customInstructions: currentInstructions,
                    screenContext: screenContextText,
                    clipboardContext: clipboardContextText,
                    hasPendingQuestion: hasPendingQuestion,
                    appName: appName,
                    windowTitle: windowTitle,
                    webDomain: webDomain,
                    allowProfanity: allowProfanity
                ) { [weak self] partialSuffix in
                    guard let self else { return }
                    guard self.currentAIRequestId == requestId else { return }
                    guard self.completionsEnabledForCurrentApp else { return }
                    if !allowProfanity && ProfanityFilter.isProfane(partialSuffix) {
                        self.dismissSuggestionsOnly()
                        return
                    }

                    // Word boundary check: only update streaming ghost text
                    // when a full word boundary is formed (space, punctuation, or newline)
                    let hasWordBoundary = partialSuffix.last?.isWhitespace == true ||
                                          partialSuffix.last?.isPunctuation == true ||
                                          partialSuffix.last?.isNewline == true
                    guard hasWordBoundary else { return }

                    // Validate field identity and text context before presenting
                    guard self.accessibilityService.focusedFieldIdentifier() == fieldID,
                          let currentContext = self.accessibilityService.captureCaretContext(maxSurroundingLength: 512),
                          currentContext.fieldIdentifier == fieldID,
                          initialBuffer.isEmpty || currentContext.textBeforeCaret.hasSuffix(initialBuffer) else {
                        self.dismissSuggestionsOnly()
                        return
                    }

                    self.presentAIPrediction(
                        suffix: partialSuffix,
                        activeLayoutID: activeLayoutID,
                        hasScreenContext: hasContext,
                        requestId: requestId,
                        fieldIdentifier: fieldID,
                        initialBuffer: initialBuffer,
                        caretRect: initialCaret,
                        isFinal: false
                    )
                }
                if let finalSuffix = streamResult {
                    guard self.currentAIRequestId == requestId else { return }
                    guard self.completionsEnabledForCurrentApp else { return }
                    if !allowProfanity && ProfanityFilter.isProfane(finalSuffix) {
                        self.dismissSuggestionsOnly()
                        return
                    }
                    guard self.accessibilityService.focusedFieldIdentifier() == fieldID,
                          let currentContext = self.accessibilityService.captureCaretContext(maxSurroundingLength: 512),
                          currentContext.fieldIdentifier == fieldID,
                          initialBuffer.isEmpty || currentContext.textBeforeCaret.hasSuffix(initialBuffer) else {
                        self.dismissSuggestionsOnly()
                        return
                    }
                    self.presentAIPrediction(
                        suffix: finalSuffix,
                        activeLayoutID: activeLayoutID,
                        hasScreenContext: hasContext,
                        requestId: requestId,
                        fieldIdentifier: fieldID,
                        initialBuffer: initialBuffer,
                        caretRect: initialCaret,
                        isFinal: true
                    )
                } else {
                    // Stale / cancelled / failed stream requests must not dismiss or overwrite an active valid suggestion.
                    guard self.currentAIRequestId == requestId else { return }
                    if self.accessibilityService.focusedFieldIdentifier() != fieldID {
                        self.dismissSuggestionsOnly()
                    }
                }
            } else {
                let afterCaretText = self.settingsManager.proFimEnabled ? String(caretContext.textAfterCaret.prefix(512)) : ""
                guard let suffix = await AIInferenceEngine.shared.predictContinuation(
                    context: liveContext,
                    afterCaret: afterCaretText,
                    wordBuffer: self.wordBuffer,
                    maxWords: effectiveMaxWords,
                    customInstructions: currentInstructions,
                    screenContext: screenContextText,
                    clipboardContext: clipboardContextText,
                    hasPendingQuestion: hasPendingQuestion,
                    appName: appName,
                    windowTitle: windowTitle,
                    webDomain: webDomain,
                    allowProfanity: allowProfanity
                ) else {
                    guard self.currentAIRequestId == requestId else { return }
                    if self.accessibilityService.focusedFieldIdentifier() != fieldID {
                        self.dismissSuggestionsOnly()
                    }
                    return
                }
                guard self.currentAIRequestId == requestId else { return }
                guard self.completionsEnabledForCurrentApp else { return }
                if !allowProfanity && ProfanityFilter.isProfane(suffix) {
                    self.dismissSuggestionsOnly()
                    return
                }
                guard self.accessibilityService.focusedFieldIdentifier() == fieldID,
                      let currentContext = self.accessibilityService.captureCaretContext(maxSurroundingLength: 512),
                      currentContext.fieldIdentifier == fieldID,
                      initialBuffer.isEmpty || currentContext.textBeforeCaret.hasSuffix(initialBuffer) else {
                    self.dismissSuggestionsOnly()
                    return
                }

                self.presentAIPrediction(
                    suffix: suffix,
                    activeLayoutID: activeLayoutID,
                    hasScreenContext: hasContext,
                    requestId: requestId,
                    fieldIdentifier: fieldID,
                    initialBuffer: initialBuffer,
                    caretRect: initialCaret,
                    isFinal: true
                )
            }
        }
    }

    func presentAIPrediction(
        suffix: String,
        activeLayoutID: String,
        hasScreenContext: Bool = false,
        requestId: UUID? = nil,
        fieldIdentifier: String? = nil,
        initialBuffer: String? = nil,
        caretRect: CGRect? = nil,
        isFinal: Bool = false
    ) {
        guard !suffix.isEmpty else { return }
        let effectiveRequestId = requestId ?? currentAIRequestId ?? UUID()
        if let reqId = requestId {
            if cancelledRequestIds.contains(reqId) {
                return
            }
            if let current = currentAIRequestId, current != reqId {
                return
            }
        }

        // Check focus & gate if focused element is present (block password managers & excluded apps even when role is nil)
        let frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let excludedIDs = Set(settingsManager.excludedAppBundleIDs)
        if let fieldRole = accessibilityService.focusedFieldRole() {
            guard AutoCorrectionGate.allowsCompletions(
                role: fieldRole.role,
                subrole: fieldRole.subrole,
                bundleID: frontmostBundleID,
                excludedBundleIDs: excludedIDs
            ) else { return }
        } else if let bundleID = frontmostBundleID,
                  AutoCorrectionGate.passwordManagerBundleIDs.contains(bundleID) || excludedIDs.contains(bundleID) {
            return
        }

        // Determine whether the caret currently has preceding whitespace.
        // If typing directly against a word boundary (e.g. "Как|"), the suggestion
        // must include a leading space so it does not glue to the caret or word.
        let ctx = self.accessibilityService.captureCaretContext(maxSurroundingLength: 256, preferCache: false) ?? self.lastCaretContext
        let textBefore = ctx?.textBeforeCaret ?? ""
        let hasPrecedingSpace: Bool = {
            if let lastRecent = recentTextBuffer.last {
                return lastRecent.isWhitespace || lastRecent.isNewline
            }
            return textBefore.isEmpty || textBefore.last?.isWhitespace == true
        }()

        var displaySuffix: String
        let trimmedLeading = suffix.trimmingCharacters(in: .whitespaces)
        if hasPrecedingSpace {
            displaySuffix = trimmedLeading
        } else if wordBuffer.isEmpty {
            if let firstChar = trimmedLeading.first, firstChar.isLetter || firstChar.isNumber || firstChar.isSymbol {
                displaySuffix = " " + trimmedLeading
            } else {
                displaySuffix = suffix
            }
        } else {
            if suffix.hasPrefix(" ") && !trimmedLeading.isEmpty {
                displaySuffix = " " + trimmedLeading
            } else {
                displaySuffix = suffix
            }
        }
        let fullPhrase = wordBuffer.isEmpty ? displaySuffix : (wordBuffer + displaySuffix)

        guard !displaySuffix.isEmpty else { return }

        if !settingsManager.autoCompletionSuggestProfanity {
            if ProfanityFilter.isProfane(displaySuffix) || ProfanityFilter.isProfane(fullPhrase) {
                return
            }
        }

        // Prefix Invariance Enforcement:
        // Updates are only permitted if newCandidate extends alreadyVisibleText
        var effectiveRemainingSuffix = displaySuffix
        if let existing = self.activeGhostState {
            let alreadyVisibleText = existing.remainingSuffix
            let fullPrior = existing.fullCompletionText
            var candidateToCheck = displaySuffix

            let normalizedVisible = alreadyVisibleText.trimmingCharacters(in: .whitespaces)
            let normalizedCandidate = candidateToCheck.trimmingCharacters(in: .whitespaces)

            if existing.requestId == effectiveRequestId {
                let isPrefixValid = candidateToCheck.hasPrefix(alreadyVisibleText) ||
                                   (candidateToCheck.hasPrefix(fullPrior) && fullPrior.hasSuffix(alreadyVisibleText)) ||
                                   (!normalizedVisible.isEmpty && normalizedCandidate.hasPrefix(normalizedVisible))

                if !isPrefixValid {
                    NSLog("[LangSwitcher] Prefix invariance: discarded divergence (new='%@', visible='%@')", displaySuffix, alreadyVisibleText)
                    return
                }

                let typedCount = fullPrior.count - alreadyVisibleText.count
                if typedCount > 0 && candidateToCheck.hasPrefix(fullPrior) && candidateToCheck.count >= typedCount {
                    effectiveRemainingSuffix = String(candidateToCheck.dropFirst(typedCount))
                } else if candidateToCheck.hasPrefix(alreadyVisibleText) {
                    effectiveRemainingSuffix = candidateToCheck
                } else if displaySuffix.hasPrefix(" ") && !effectiveRemainingSuffix.hasPrefix(" ") {
                    effectiveRemainingSuffix = " " + effectiveRemainingSuffix
                }
            } else {
                // Background extension / new request while ghost text is visible:
                // MUST start with alreadyVisibleText to prevent visual jumping
                if candidateToCheck.hasPrefix(alreadyVisibleText) || (!normalizedVisible.isEmpty && normalizedCandidate.hasPrefix(normalizedVisible)) {
                    effectiveRemainingSuffix = candidateToCheck
                } else {
                    NSLog("[LangSwitcher] Prefix invariance: discarded extension divergence (new='%@', visible='%@')", displaySuffix, alreadyVisibleText)
                    return
                }
            }
            if displaySuffix.hasPrefix(" ") && !effectiveRemainingSuffix.hasPrefix(" ") {
                effectiveRemainingSuffix = " " + effectiveRemainingSuffix
            }
        }

        let effectiveFieldID = fieldIdentifier ?? accessibilityService.focusedFieldIdentifier() ?? ""
        let target = accessibilityService.captureReplacementTarget()
        let bounds = accessibilityService.caretAndFieldBounds(preferCache: true)
        let liveCaret = bounds?.caret ?? caretRect ?? .zero

        let state = ActiveGhostState(
            requestId: effectiveRequestId,
            initialBuffer: initialBuffer ?? wordBuffer,
            remainingSuffix: effectiveRemainingSuffix,
            fullCompletionText: displaySuffix,
            fieldIdentifier: effectiveFieldID,
            suggestionTarget: target,
            caretRect: liveCaret,
            creationDate: Date()
        )
        self.activeGhostState = state
        self.currentAIRequestId = effectiveRequestId
        self.suggestionTarget = target
        if isFinal {
            self.lastCaretContext = accessibilityService.captureCaretContext(preferCache: true)
        } else {
            self.lastCaretContext = self.lastCaretContext ?? accessibilityService.captureCaretContext(preferCache: true)
        }

        let aiCandidate = AutocompletionCandidate(
            word: wordBuffer.isEmpty ? effectiveRemainingSuffix : (wordBuffer + effectiveRemainingSuffix),
            targetLayoutID: activeLayoutID,
            isCrossLayout: false,
            score: 1500,
            hasScreenContext: hasScreenContext
        )

        ghostTextController.show(
            candidate: aiCandidate,
            suffix: effectiveRemainingSuffix,
            caretRect: liveCaret,
            fieldRect: bounds?.fieldRect,
            caretProvider: { [weak self] in self?.accessibilityService.caretScreenRect(preferCache: true) },
            lineSpacing: accessibilityService.focusedLineSpacing()
        )
    }

    func updateAutocompletion(force: Bool = false) {
        // Dictionary single-word autocompletion is disabled; only AI completions (words & phrases) are used.
        if !settingsManager.isAIAllowed && phraseContinuationAnchor == nil {
            ghostTextController.hide()
        }
    }

    /// Accept and insert the candidate completion.
    /// If entirePhrase is false and candidate has multiple words, only the first word is inserted
    /// and the remaining words stay in ghost text.
    @discardableResult
    func acceptCandidate(_ candidate: AutocompletionCandidate, appendSpace: Bool, entirePhrase: Bool = true,
                         failureEvent: CGEvent? = nil) -> Bool {
        guard !isProcessingCorrection,
              !wordBuffer.isEmpty || phraseContinuationAnchor != nil || ghostTextController.isVisible || activeGhostState != nil else {
            dismissAutocompletion()
            return false
        }
        
        // A suggestion belongs to the field captured when it was presented.
        // Never redirect an old suggestion to a newly focused editor.
        guard let validTarget = activeGhostState?.suggestionTarget ?? suggestionTarget,
              accessibilityService.isCurrentReplacementTarget(validTarget) else {
            NSLog("[LangSwitcher] Completion rejected: missing or changed target")
            dismissAutocompletion()
            return false
        }

        // Stale check via CaretContext: verify field hasn't changed and caret hasn't jumped backwards
        let currentCtx = accessibilityService.captureCaretContext()
        if let lastCtx = lastCaretContext, let currentCtx = currentCtx {
            guard currentCtx.fieldIdentifier == lastCtx.fieldIdentifier,
                  currentCtx.selectedText.isEmpty,
                  currentCtx.caretLocation >= lastCtx.caretLocation else {
                NSLog("[LangSwitcher] Completion rejected: changed caret or selection")
                dismissAutocompletion()
                return false
            }
        }
        
        let textPlan = CompletionAcceptanceText(candidate: candidate.word, typedPrefix: wordBuffer,
            entirePhrase: entirePhrase, appendSpace: appendSpace,
            includePunctuation: settingsManager.autoCompletionIncludeTrailingPunctuation)
        let insertionText = textPlan.insertion
        let remainingPhrase = textPlan.remaining

        let acceptance = PhraseAcceptancePlan(buffer: wordBuffer, continuationAnchor: phraseContinuationAnchor,
                                              insertion: insertionText)
        let precedingWord = previousWord
        let accessibility = accessibilityService
        
        guard let operation = replacementSession.begin() else { return false }
        startReplacementWatchdog(operation: operation)
        let replay = failureEvent?.copy()
        var submitting = true
        var rejected = false
        func recoverShortcut(after outcome: CompletionPasteOutcome) {
            guard outcome.shouldReplayShortcut, !submitting, let replay,
                  accessibility.isCurrentReplacementTarget(validTarget) else { return }
            replay.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
            replay.post(tap: .cgAnnotatedSessionEventTap)
        }
        // Same-layout completions only append their missing tail. Do not select
        // the prefix: web editors may apply AX selection changes asynchronously.
        let suffix = acceptance.appendingSuffix
        let expected = suffix == nil ? acceptance.expected : ""
        let replacement = suffix ?? acceptance.replacement
        if let context = currentCtx {
            guard context.selectedText.isEmpty,
                  (suffix != nil && context.fullTextLength == 0
                   || (suffix != nil && phraseContinuationAnchor != nil)
                   || context.textBeforeCaret.hasSuffix(acceptance.expected)) else {
                NSLog("[LangSwitcher] Completion rejected: prefix unavailable or changed")
                finishReplacementSession(operation)
                dismissAutocompletion()
                return false
            }
        } else {
            // In Electron / Chromium custom webviews (e.g. Antigravity), captureCaretContext()
            // may return nil if kAXSelectedTextRangeAttribute is temporarily omitted after a paste.
            // Allow appending continuations at caret as long as the replacement target is still valid.
            guard suffix != nil else {
                NSLog("[LangSwitcher] Completion rejected: no AX caret context for full replacement")
                finishReplacementSession(operation)
                dismissAutocompletion()
                return false
            }
        }

        // Transition state immediately for word-by-word continuations so that
        // the second word remains visible and interactive in both ghost text and popup
        // even while Electron/Chromium is still processing the asynchronous Cmd+V paste.
        self.wordBuffer = ""
        self.typeAheadHandledCount = 0
        let acceptedWord = insertionText.trimmingCharacters(in: .whitespaces)
        self.previousWord = acceptedWord.lowercased()

        let anchorCaret = self.activeGhostState?.caretRect ?? self.accessibilityService.caretScreenRect(preferCache: true)
        if let remaining = remainingPhrase, !remaining.isEmpty {
            self.phraseContinuationAnchor = insertionText
            let remainingCandidate = AutocompletionCandidate(
                word: remaining,
                targetLayoutID: candidate.targetLayoutID,
                isCrossLayout: false,
                score: candidate.score,
                hasScreenContext: candidate.hasScreenContext
            )
            self.suggestionTarget = validTarget
            self.lastCaretContext = currentCtx ?? self.lastCaretContext
            let continuationRequestId = UUID()
            self.currentAIRequestId = continuationRequestId
            let fieldID = currentCtx?.fieldIdentifier ?? self.activeGhostState?.fieldIdentifier ?? self.accessibilityService.focusedFieldIdentifier() ?? ""
            let frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let liveCaret = self.accessibilityService.caretScreenRect(preferCache: false)
            let estimatedCaret: CGRect? = {
                if let live = liveCaret, GhostTextOverlayController.hasCaretAdvanced(from: anchorCaret, to: live) {
                    return live
                }
                guard let anchor = anchorCaret, GhostTextOverlayController.isValidCaretRect(anchor) else { return nil }
                let fallbackSize: CGFloat = (anchor.height > 8 && anchor.height < 120) ? max(11.0, min(64.0, round(anchor.height * 0.76))) : 13.5
                let font = EditorFontCustomizer.shared.font(for: frontmostBundleID, caretHeight: anchor.height)
                    ?? NSFont.systemFont(ofSize: fallbackSize)
                let advance = (insertionText as NSString).size(withAttributes: [.font: font]).width
                return CGRect(
                    x: anchor.origin.x + advance,
                    y: anchor.origin.y,
                    width: anchor.width,
                    height: anchor.height
                )
            }()

            self.activeGhostState = ActiveGhostState(
                requestId: continuationRequestId,
                initialBuffer: "",
                remainingSuffix: remaining,
                fullCompletionText: remaining,
                fieldIdentifier: fieldID,
                suggestionTarget: validTarget,
                caretRect: estimatedCaret ?? anchorCaret ?? .zero,
                creationDate: Date()
            )
            self.ghostTextController.showContinuation(
                candidate: remainingCandidate,
                suffix: remaining,
                staleAnchor: anchorCaret,
                estimatedCaret: estimatedCaret,
                bundleID: frontmostBundleID,
                caretProvider: { [weak self] in self?.accessibilityService.caretScreenRect(preferCache: false) },
                isCurrent: { [weak self] in
                    guard let self, self.phraseContinuationAnchor == insertionText else { return false }
                    return self.accessibilityService.isCurrentReplacementTarget(validTarget)
                },
                lineSpacing: self.accessibilityService.focusedLineSpacing()
            )
        } else {
            self.dismissAutocompletion()
        }

        let staleAnchor = anchorCaret
        let appliedReceipt: (Bool) -> Void = { [weak self] applied in
                guard let self, self.replacementSession.isCurrent(operation) else { return }
                self.finishReplacementSession(operation)
                guard applied else {
                    NSLog("[LangSwitcher] Completion paste unconfirmed; acceptance key remains consumed")
                    recoverShortcut(after: .unconfirmed)
                    return
                }
                self.adaptiveStore.recordWordUsage(word: acceptedWord, after: precedingWord)
                if candidate.isCrossLayout { KeyboardLayoutDetector.switchToLayout(candidate.targetLayoutID) }
                self.playCorrectionFeedback()
                self.settingsManager.recordSavedText(inserted: acceptance.replacement.count, typed: acceptance.expected.count)
                CompletionStatsTracker.shared.recordAcceptedCompletion(insertedText: acceptance.replacement, typedPrefix: acceptance.expected)

                // Record accepted writing sample for local style personalization
                let targetApp = NSWorkspace.shared.frontmostApplication
                let targetBundleID = targetApp?.bundleIdentifier ?? "unknown"
                let windowInfo = self.accessibilityService.activeWindowContext()
                let focusInfo = self.accessibilityService.focusedFieldRole()
                var acceptedDomain: String?
                if let app = targetApp, BrowserDomainExtractor.isBrowser(bundleID: app.bundleIdentifier) {
                    acceptedDomain = BrowserDomainExtractor.shared.extractDomain(
                        pid: app.processIdentifier,
                        bundleID: targetBundleID,
                        focusedElement: self.accessibilityService.focusedTextElement()
                    )
                }
                let fullAcceptedText: String = {
                    if let ctx = currentCtx, !ctx.textBeforeCaret.isEmpty {
                        let line = ctx.textBeforeCaret.components(separatedBy: .newlines).last ?? ctx.textBeforeCaret
                        return line + acceptance.replacement
                    }
                    return acceptance.expected + acceptance.replacement
                }()
                UserTextHistoryStore.shared.recordAcceptedSample(
                    text: fullAcceptedText,
                    bundleID: targetBundleID,
                    domain: acceptedDomain,
                    role: focusInfo?.role,
                    subrole: focusInfo?.subrole,
                    windowTitle: windowInfo.windowTitle,
                    windowElement: windowInfo.windowElement
                )

                if let remaining = remainingPhrase, !remaining.isEmpty, self.phraseContinuationAnchor == insertionText {
                    self.suggestionTarget = self.accessibilityService.captureReplacementTarget() ?? validTarget
                    self.lastCaretContext = self.accessibilityService.captureCaretContext(preferCache: false) ?? self.lastCaretContext
                    if let bounds = self.accessibilityService.caretAndFieldBounds(preferCache: false),
                       GhostTextOverlayController.hasCaretAdvanced(from: staleAnchor, to: bounds.caret) {
                        let liveCaret = bounds.caret
                        self.activeGhostState?.caretRect = liveCaret
                        if let currentCand = self.ghostTextController.currentCandidate {
                            self.ghostTextController.show(
                                candidate: currentCand,
                                suffix: remaining,
                                caretRect: liveCaret,
                                fieldRect: bounds.fieldRect,
                                caretProvider: { [weak self] in self?.accessibilityService.caretScreenRect(preferCache: false) },
                                lineSpacing: self.accessibilityService.focusedLineSpacing()
                            )
                        }
                    }
                }
        }
        if suffix != nil {
            self.accessibilityService.recordKeystroke(insertionText)
            let dispatched = accessibility.pasteContinuationAtCaret(replacement, target: validTarget,
                                                                   onApplied: appliedReceipt)
            if !dispatched {
                rejected = true
                finishReplacementSession(operation)
                dismissAutocompletion()
            }
        } else {
            self.accessibilityService.recordKeystroke(acceptance.replacement)
            accessibility.pasteVerifiedSuffix(expected, with: replacement, target: validTarget,
                completion: { [weak self] dispatched in
                    guard !dispatched, let self else { return }
                    rejected = true
                    self.finishReplacementSession(operation)
                    self.dismissAutocompletion()
                    recoverShortcut(after: .notDispatched)
                }, onApplied: appliedReceipt)
        }
        submitting = false
        return !rejected
    }

}
