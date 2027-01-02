import Foundation
import AppKit
import Carbon

@MainActor
extension AutoCorrectionService {

    // MARK: - Auto-Correction Logic

    /// Check the buffered word and correct it if it looks like wrong layout.
    func triggerCheckAndCorrect(triggerChar: Character) {
        var bufferedWord = wordBuffer
        let initialWord = bufferedWord
        wordBuffer = ""
        guard !isProcessingCorrection, !NSApp.isActive else { return }

        let focus = accessibilityService.focusedFieldRole()
        let allowed = AutoCorrectionGate.allowsAutoCorrection(
            role: focus?.role,
            subrole: focus?.subrole,
            bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            text: bufferedWord,
            excludedBundleIDs: Set(settingsManager.excludedAppBundleIDs)
        )
        // Conversion and spell checking log text. The gate must run before either
        // the ambiguous-key classifier or dictionary validation can inspect it.
        guard let initialToken = CorrectionToken.analyze(bufferedWord, whenAllowed: allowed,
            ambiguous: isAlternativeLetterKey, validConversion: { candidate in
                guard let info = self.textConverter.convertSelectedTextWithInfo(candidate),
                      let lang = self.settingsManager.enabledLayouts.first(where: { $0.id == info.targetLayoutID })?.languageCode
                else { return false }
                return self.spellCheckService.isValidWord(info.text, language: lang)
            }) else {
            previousWord = nil
            return
        }

        let axBefore = accessibilityService.captureCaretContext()?.textBeforeCaret
        let withTrigger = bufferedWord + String(triggerChar)
        let effectiveRecent = recentTextBuffer.hasSuffix(String(triggerChar)) ? recentTextBuffer : (recentTextBuffer + String(triggerChar))
        var textBeforeWord: String
        var didStripBufferedWord = false
        if let ax = axBefore, !ax.isEmpty {
            if ax.hasSuffix(withTrigger) {
                textBeforeWord = String(ax.dropLast(withTrigger.count))
                didStripBufferedWord = true
            } else if ax.hasSuffix(bufferedWord) {
                textBeforeWord = String(ax.dropLast(bufferedWord.count))
                didStripBufferedWord = true
            } else if effectiveRecent.hasSuffix(withTrigger) {
                textBeforeWord = String(effectiveRecent.dropLast(withTrigger.count))
                didStripBufferedWord = true
            } else if effectiveRecent.hasSuffix(bufferedWord) {
                textBeforeWord = String(effectiveRecent.dropLast(bufferedWord.count))
                didStripBufferedWord = true
            } else {
                textBeforeWord = effectiveRecent
            }
        } else if effectiveRecent.hasSuffix(withTrigger) {
            textBeforeWord = String(effectiveRecent.dropLast(withTrigger.count))
            didStripBufferedWord = true
        } else if effectiveRecent.hasSuffix(bufferedWord) {
            textBeforeWord = String(effectiveRecent.dropLast(bufferedWord.count))
            didStripBufferedWord = true
        } else {
            textBeforeWord = effectiveRecent
        }

        if didStripBufferedWord, let lastChar = textBeforeWord.last,
           lastChar.isLetter || lastChar.isNumber || isAlternativeLetterKey(lastChar) {
            let missingPrefix = String(textBeforeWord.reversed().prefix(while: {
                $0.isLetter || $0.isNumber || isAlternativeLetterKey($0)
            }).reversed())
            let prefixHasLatin = missingPrefix.unicodeScalars.contains { CharacterSet.letters.contains($0) && $0.value < 0x80 }
            let prefixHasCyrillic = missingPrefix.unicodeScalars.contains { ("\u{0400}"..."\u{04FF}").contains(UnicodeScalar($0.value)!) }
            let bufferHasLatin = bufferedWord.unicodeScalars.contains { CharacterSet.letters.contains($0) && $0.value < 0x80 }
            let bufferHasCyrillic = bufferedWord.unicodeScalars.contains { ("\u{0400}"..."\u{04FF}").contains(UnicodeScalar($0.value)!) }

            let scriptMismatch = (prefixHasLatin && bufferHasCyrillic) || (prefixHasCyrillic && bufferHasLatin)
            if !scriptMismatch {
                textBeforeWord = String(textBeforeWord.dropLast(missingPrefix.count))
                bufferedWord = missingPrefix + bufferedWord
                NSLog("[LangSwitcher] AutoCorrection: reconciled truncated buffer '\(initialWord)' with prefix '\(missingPrefix)' -> '\(bufferedWord)'")
            } else {
                NSLog("[LangSwitcher] AutoCorrection: skipping cross-script prefix reconciliation: prefix='\(missingPrefix)', buffer='\(bufferedWord)'")
            }
        }

        let token: CorrectionToken.Parts
        if bufferedWord == initialWord {
            token = initialToken
        } else {
            token = CorrectionToken.split(bufferedWord, ambiguous: isAlternativeLetterKey, validConversion: { candidate in
                guard let info = self.textConverter.convertSelectedTextWithInfo(candidate),
                      let lang = self.settingsManager.enabledLayouts.first(where: { $0.id == info.targetLayoutID })?.languageCode
                else { return false }
                return self.spellCheckService.isValidWord(info.text, language: lang)
            })
        }
        let word = token.word

        guard !AutoCorrectionGate.isPotentialSecret(word) else {
            previousWord = nil
            return
        }
        if !word.isEmpty { previousWord = word.lowercased() }

        // Check for comma before Cyrillic coordinating conjunctions («а», «но», «але»)
        if settingsManager.autoCorrectionCommaBeforeConjunctions && triggerChar == " " && !UserDictionary.shared.contains(word) {
            if SmartPunctuationEngine.shouldInsertCommaBeforeConjunction(word: word, precedingText: textBeforeWord) {
                NSLog("[LangSwitcher] AutoCorrection: inserting comma before conjunction '\(word)'")
                let expectedText = " " + bufferedWord + " "
                let replacementText = ", " + bufferedWord + " "
                performCheckedReplacement(expected: expectedText,
                                          replacement: replacementText) { [weak self] _ in
                    guard let self else { return }
                    self.previousWord = word.lowercased()
                    self.recordAppliedCorrection(
                        originalWord: " " + bufferedWord,
                        replacedWord: ", " + bufferedWord,
                        fullExpected: expectedText,
                        fullReplacement: replacementText
                    )
                    self.playCorrectionFeedback()
                    self.settingsManager.recordAutoCorrection(charCount: 2)
                }
                return
            }
        }

        // Allow single-letter wrong-layout function words (Latin->Russian: и, в, с, я, к, у, о, а;
        // Cyrillic->English: i, a) ONLY when preceding text already ends in the target script.
        let isSingleLetterContext = word.count == 1 &&
            (Self.isSingleLetterCyrillicContextCandidate(word: word, precedingText: textBeforeWord)
             || Self.isSingleLetterLatinContextCandidate(word: word, precedingText: textBeforeWord))
        guard Self.shouldCheckWordForCorrection(
            word: word, precedingText: textBeforeWord,
            capitalizeSentences: settingsManager.autoCorrectionCapitalizeSentences
        ) else { return }

        // Veto: User Dictionary words are intentional and must never be auto-corrected or converted
        if UserDictionary.shared.contains(word) {
            NSLog("[LangSwitcher] AutoCorrection: '\(word)' is in UserDictionary, skipping all corrections")
            return
        }

        // Retyping after deletion: if user deleted the corrected word and re-typed the original, learn it!
        if checkAndLearnRetypedWord(word, precedingText: textBeforeWord) {
            return
        }

        NSLog("[LangSwitcher] AutoCorrection: checking word '\(word)' (trigger='\(triggerChar)')")

        // Step 1: Try layout conversion if the word looks like wrong layout
        if (word.count > 1 || isSingleLetterContext),
           textConverter.looksLikeWrongLayout(word),
           let result = textConverter.convertSelectedTextWithInfo(word) {
            var convertedWord = result.text
            if settingsManager.autoCorrectionFixTwoInitialCapitals,
               let fixedCapitals = textConverter.fixTwoInitialCapitals(convertedWord) {
                convertedWord = fixedCapitals
            }
            if settingsManager.autoCorrectionCapitalizeSentences,
               let capitalized = SmartPunctuationEngine.capitalizeAfterSentence(word: convertedWord, precedingText: textBeforeWord) {
                convertedWord = capitalized
            }

            var isLayoutConversionValid = true
            let sourceScript = LanguageWordlists.writingScript(of: word)
            let targetScript = LanguageWordlists.writingScript(of: convertedWord)

            // Guard against short Cyrillic -> Latin false positives where macOS NSSpellChecker
            // accepts abbreviations or keyboard mash like "asdf" as valid English words.
            if sourceScript == "cyrillic" && targetScript == "latin" && word.count <= 4 {
                if !LanguageWordlists.confirmsConversion(convertedWord) {
                    NSLog("[LangSwitcher] AutoCorrection: short Cyrillic->Latin '\(word)' → '\(convertedWord)' not confirmed by wordlist, skipping")
                    isLayoutConversionValid = false
                }
            }

            if isLayoutConversionValid && !settingsManager.autoCorrectionUseSpellCheck {
                // Even when system spellcheck is disabled, never auto-convert a known word
                // or produce gibberish that isn't a real dictionary word.
                if LanguageWordlists.contains(word: word) {
                    NSLog("[LangSwitcher] AutoCorrection: '\(word)' is in LanguageWordlists, skipping layout conversion")
                    isLayoutConversionValid = false
                } else if !LanguageWordlists.confirmsConversion(convertedWord) {
                    NSLog("[LangSwitcher] AutoCorrection: '\(convertedWord)' not confirmed by LanguageWordlists (spellcheck off), skipping layout conversion")
                    isLayoutConversionValid = false
                }
            }

            if isLayoutConversionValid && settingsManager.autoCorrectionUseSpellCheck {
                let layouts = settingsManager.enabledLayouts
                let targetLang = layouts.first(where: { $0.id == result.targetLayoutID })?.languageCode

                if let lang = targetLang {
                    let isValidInSpellChecker = spellCheckService.isValidWord(convertedWord, language: lang)
                    let isValidInWordlist = LanguageWordlists.language(forCode: lang).map {
                        LanguageWordlists.isDictionaryWord(convertedWord, language: $0)
                    } ?? false
                    let isKnownPersonalWord = spellCheckService.matchesExpectedScript(word: convertedWord, language: lang)
                        && (UserDictionary.shared.contains(convertedWord) || adaptiveStore.frequencyScore(for: convertedWord) > 0)
                    if !isValidInSpellChecker && !isValidInWordlist && !isKnownPersonalWord {
                        NSLog("[LangSwitcher] AutoCorrection: '\(convertedWord)' not valid in '\(lang)', skipping layout conversion")
                        isLayoutConversionValid = false
                    }
                }

                let sourceLangs = layouts.map(\.languageCode)
                if isLayoutConversionValid && !isSingleLetterContext && spellCheckService.isValidWordInAnyLanguage(word, languages: sourceLangs) {
                    let srcCode = sourceScript == "latin"
                        ? (KeyboardLayoutDetector.getCurrentLayout()?.languageCode ?? "en")
                        : "ru"
                    let isTargetDominant = LanguageWordlists.isTargetDominant(
                        convertedWord: convertedWord,
                        over: word,
                        sourceLanguageCode: srcCode,
                        targetLanguageCode: targetLang
                    )

                    if !isTargetDominant {
                        NSLog("[LangSwitcher] AutoCorrection: '\(word)' is valid in source language, skipping layout conversion")
                        isLayoutConversionValid = false
                    } else {
                        NSLog("[LangSwitcher] AutoCorrection: '\(word)' valid in source language but '\(convertedWord)' is dominant, allowing conversion")
                    }
                }
            }

            if isLayoutConversionValid {
                NSLog("[LangSwitcher] AutoCorrection: layout converted '\(word)' → '\(convertedWord)'")
                let currentLayout = KeyboardLayoutDetector.getCurrentLayout()?.id
                let sourceLayout = result.sourceLayoutID ?? currentLayout
                let targetLayout = result.targetLayoutID
                let switchLayout = self.settingsManager.autoCorrectionSwitchLayout
                let convertedTrigger: Character
                if let src = sourceLayout {
                    convertedTrigger = LayoutMapper.convertTriggerPunctuation(triggerChar, from: src, to: targetLayout)
                } else {
                    convertedTrigger = triggerChar
                }
                let layouts = settingsManager.enabledLayouts
                let targetLang = layouts.first(where: { $0.id == targetLayout })?.languageCode
                let sourceLang = sourceLayout.flatMap { src in
                    layouts.first(where: { $0.id == src })?.languageCode
                } ?? (sourceScript == "latin" ? "en" : "ru")

                var expectedText = bufferedWord + String(triggerChar)
                var replacementText = token.prefix + convertedWord + token.punctuation + String(convertedTrigger)
                var recordedOriginal = word
                var recordedReplacement = convertedWord
                var correctedCharCount = bufferedWord.count

                if token.prefix.isEmpty,
                   let src = sourceLayout,
                   let tLang = targetLang,
                   let sScript = sourceScript,
                   let tScript = targetScript,
                   let retro = Self.retroactiveShortPrefixCorrection(
                       textBeforeWord: textBeforeWord,
                       sourceLayout: src,
                       targetLayout: targetLayout,
                       sourceLang: sourceLang,
                       targetLang: tLang,
                       sourceScript: sScript,
                       targetScript: tScript,
                       capitalizeSentences: settingsManager.autoCorrectionCapitalizeSentences,
                       spellCheckService: spellCheckService
                   ) {
                    NSLog("[LangSwitcher] AutoCorrection: retroactively converting short prefix '\(retro.originalPrefix)' → '\(retro.convertedPrefix)' alongside '\(word)' → '\(convertedWord)'")
                    expectedText = retro.originalPrefix + " " + expectedText
                    replacementText = retro.convertedPrefix + " " + replacementText
                    recordedOriginal = retro.originalPrefix + " " + recordedOriginal
                    recordedReplacement = retro.convertedPrefix + " " + recordedReplacement
                    correctedCharCount += retro.originalPrefix.count + 1
                }

                performCheckedReplacement(expected: expectedText,
                                          replacement: replacementText) { [weak self] _ in
                    guard let self else { return }
                    self.previousWord = convertedWord.lowercased()
                    if switchLayout {
                        NSLog("[LangSwitcher] AutoCorrection: switching layout to target '\(targetLayout)'")
                        KeyboardLayoutDetector.switchToLayout(targetLayout)
                    }
                    self.recordAppliedCorrection(
                        originalWord: recordedOriginal,
                        replacedWord: recordedReplacement,
                        fullExpected: expectedText,
                        fullReplacement: replacementText,
                        switchedFromLayoutID: switchLayout ? currentLayout : nil,
                        switchedToLayoutID: switchLayout ? targetLayout : nil
                    )
                    self.playCorrectionFeedback()
                    self.settingsManager.recordAutoCorrection(charCount: correctedCharCount)
                }
                return
            }
        }

        // Step 2: Check for Two Initial Capitals in current layout (e.g. "ПРобую" -> "Пробую", "THis" -> "This")
        if settingsManager.autoCorrectionFixTwoInitialCapitals,
           let fixedWord = textConverter.fixTwoInitialCapitals(word) {
            NSLog("[LangSwitcher] AutoCorrection: checking two initial capitals: '\(word)' → '\(fixedWord)'")

            if settingsManager.autoCorrectionUseSpellCheck {
                let layouts = settingsManager.enabledLayouts
                let langs = layouts.map(\.languageCode)

                let inSpellChecker = spellCheckService.isValidWordInAnyLanguage(fixedWord, languages: langs)
                let inWordlists = LanguageWordlists.contains(word: fixedWord)
                if !inSpellChecker && !inWordlists {
                    NSLog("[LangSwitcher] AutoCorrection: '\(fixedWord)' not valid in spellchecker or wordlists, skipping capital fix")
                    return
                }
            }

            NSLog("[LangSwitcher] AutoCorrection: two initial capitals corrected: '\(word)' → '\(fixedWord)'")
            let expectedText = bufferedWord + String(triggerChar)
            let replacementText = token.prefix + fixedWord + token.punctuation + String(triggerChar)
            performCheckedReplacement(expected: expectedText,
                                      replacement: replacementText) { [weak self] _ in
                guard let self else { return }
                self.previousWord = fixedWord.lowercased()
                self.recordAppliedCorrection(
                    originalWord: word,
                    replacedWord: fixedWord,
                    fullExpected: expectedText,
                    fullReplacement: replacementText
                )
                self.playCorrectionFeedback()
                self.settingsManager.recordAutoCorrection(charCount: bufferedWord.count)
            }
            return
        }

        // Step 3: Check for accidental Caps Lock (e.g. "пРИВЕТ" -> "Привет", "hELLO" -> "Hello")
        if settingsManager.autoCorrectionFixCapsLockErrors,
           let fixedCaps = SmartPunctuationEngine.fixCapsLockError(word) {
            NSLog("[LangSwitcher] AutoCorrection: checking Caps Lock error: '\(word)' → '\(fixedCaps)'")
            var isCapsValid = true
            if settingsManager.autoCorrectionUseSpellCheck {
                let layouts = settingsManager.enabledLayouts
                let langs = layouts.map(\.languageCode)
                let inSpell = spellCheckService.isValidWordInAnyLanguage(fixedCaps, languages: langs)
                let inList = LanguageWordlists.contains(word: fixedCaps)
                if !inSpell && !inList {
                    isCapsValid = false
                }
            }
            if isCapsValid {
                NSLog("[LangSwitcher] AutoCorrection: Caps Lock corrected: '\(word)' → '\(fixedCaps)'")
                let expectedText = bufferedWord + String(triggerChar)
                let replacementText = token.prefix + fixedCaps + token.punctuation + String(triggerChar)
                performCheckedReplacement(expected: expectedText,
                                          replacement: replacementText) { [weak self] _ in
                    guard let self else { return }
                    self.previousWord = fixedCaps.lowercased()
                    self.recordAppliedCorrection(
                        originalWord: word,
                        replacedWord: fixedCaps,
                        fullExpected: expectedText,
                        fullReplacement: replacementText
                    )
                    self.playCorrectionFeedback()
                    self.settingsManager.recordAutoCorrection(charCount: bufferedWord.count)
                }
                return
            }
        }

        // Step 3b: Check for mechanical word typos (e.g. "большоей" -> "большой", "поставитьл" -> "поставить", "привте" -> "привет")
        if settingsManager.autoCorrectionFixTypos {
            let layouts = settingsManager.enabledLayouts
            let langs = layouts.map(\.languageCode)
            if var fixedTypo = TypoCorrectionEngine.correctTypo(word, languages: langs, spellCheckService: spellCheckService) {
                if settingsManager.autoCorrectionCapitalizeSentences,
                   let capTypo = SmartPunctuationEngine.capitalizeAfterSentence(word: fixedTypo, precedingText: textBeforeWord) {
                    fixedTypo = capTypo
                }
                NSLog("[LangSwitcher] AutoCorrection: typo corrected: '\(word)' → '\(fixedTypo)'")
                let expectedText = bufferedWord + String(triggerChar)
                let replacementText = token.prefix + fixedTypo + token.punctuation + String(triggerChar)
                performCheckedReplacement(expected: expectedText,
                                          replacement: replacementText) { [weak self] _ in
                    guard let self else { return }
                    self.previousWord = fixedTypo.lowercased()
                    self.recordAppliedCorrection(
                        originalWord: word,
                        replacedWord: fixedTypo,
                        fullExpected: expectedText,
                        fullReplacement: replacementText
                    )
                    self.playCorrectionFeedback()
                    self.settingsManager.recordAutoCorrection(charCount: bufferedWord.count)
                }
                return
            }
        }

        // Step 4: Capitalize after sentence terminator or start of line (e.g. ". привет" -> ". Привет")
        if settingsManager.autoCorrectionCapitalizeSentences,
           let capitalized = SmartPunctuationEngine.capitalizeAfterSentence(word: word, precedingText: textBeforeWord) {
            NSLog("[LangSwitcher] AutoCorrection: checking sentence capitalization: '\(word)' → '\(capitalized)'")
            var isCapValid = true
            // Single-letter words such as Russian «а» are valid sentence starts;
            // spell checkers may reject their uppercase forms in isolation.
            if settingsManager.autoCorrectionUseSpellCheck && word.count > 1 {
                let layouts = settingsManager.enabledLayouts
                let langs = layouts.map(\.languageCode)
                let inSpell = spellCheckService.isValidWordInAnyLanguage(capitalized, languages: langs)
                let inList = LanguageWordlists.contains(word: capitalized)
                if !inSpell && !inList {
                    isCapValid = false
                }
            }
            if isCapValid {
                NSLog("[LangSwitcher] AutoCorrection: sentence capitalized: '\(word)' → '\(capitalized)'")
                let expectedText = bufferedWord + String(triggerChar)
                let replacementText = token.prefix + capitalized + token.punctuation + String(triggerChar)
                performCheckedReplacement(expected: expectedText,
                                          replacement: replacementText) { [weak self] _ in
                    guard let self else { return }
                    self.previousWord = capitalized.lowercased()
                    self.recordAppliedCorrection(
                        originalWord: word,
                        replacedWord: capitalized,
                        fullExpected: expectedText,
                        fullReplacement: replacementText
                    )
                    self.playCorrectionFeedback()
                    self.settingsManager.recordAutoCorrection(charCount: 1)
                }
                return
            }
        }

        NSLog("[LangSwitcher] AutoCorrection: '\(word)' does not need correction")
    }

    // MARK: - Revert & User Dictionary Auto-Learning

    func recordAppliedCorrection(
        originalWord: String,
        replacedWord: String,
        fullExpected: String,
        fullReplacement: String,
        switchedFromLayoutID: String? = nil,
        switchedToLayoutID: String? = nil
    ) {
        let applied = AppliedAutoCorrection(
            originalWord: originalWord,
            replacedWord: replacedWord,
            fullExpected: fullExpected,
            fullReplacement: fullReplacement,
            switchedFromLayoutID: switchedFromLayoutID,
            switchedToLayoutID: switchedToLayoutID,
            timestamp: Date()
        )
        self.pendingRevertCorrection = applied
        self.lastAutoCorrection = applied
        self.didDeleteSinceLastAutoCorrection = false
        if !recentTextBuffer.hasSuffix(fullReplacement) {
            if recentTextBuffer.hasSuffix(fullExpected) {
                recentTextBuffer.removeLast(fullExpected.count)
            }
            recentTextBuffer.append(fullReplacement)
        }

        if settingsManager.loggingEnabled {
            ConversionLogStore.shared.log(
                inputText: originalWord,
                outputText: replacedWord,
                sourceLayout: switchedFromLayoutID ?? KeyboardLayoutDetector.getCurrentLayout()?.id ?? "unknown",
                targetLayout: switchedToLayoutID ?? "unknown",
                conversionMode: "autoCorrect"
            )
        }
    }

    @discardableResult
    func revertPendingCorrection() -> Bool {
        guard let pending = pendingRevertCorrection else { return false }
        pendingRevertCorrection = nil
        lastAutoCorrection = nil
        didDeleteSinceLastAutoCorrection = false

        NSLog("[LangSwitcher] AutoCorrection: reverting '\(pending.replacedWord)' → '\(pending.originalWord)'")

        // 1. Immediately teach user dictionary so this word is never modified again (skip pure case/capitalization or punctuation reverts)
        let isWordCorrection = pending.originalWord.contains(where: \.isLetter)
            && !pending.originalWord.contains(where: \.isWhitespace)
            && pending.originalWord.lowercased() != pending.replacedWord.lowercased()
        if isWordCorrection {
            let learned = UserDictionary.shared.learn(pending.originalWord)
            NSLog("[LangSwitcher] AutoCorrection: learned '\(pending.originalWord)' to UserDictionary: \(learned)")
        }

        // 2. Revert layout switch if one occurred
        if let from = pending.switchedFromLayoutID, pending.switchedToLayoutID != nil {
            NSLog("[LangSwitcher] AutoCorrection: reverting layout switch back to '\(from)'")
            KeyboardLayoutDetector.switchToLayout(from)
        }

        // 3. Update internal buffers
        if recentTextBuffer.hasSuffix(pending.fullReplacement) {
            recentTextBuffer.removeLast(pending.fullReplacement.count)
            recentTextBuffer.append(pending.fullExpected)
        }
        wordBuffer = ""
        previousWord = pending.originalWord.lowercased()

        // 4. Revert text in target editor
        performCheckedReplacement(expected: pending.fullReplacement, replacement: pending.fullExpected) { [weak self] applied in
            guard let self else { return }
            if applied {
                self.playFeedbackSound()
            }
        }
        return true
    }

    /// Checks if the word is a retype of a recently corrected word after deletion.
    /// If so, learns it into UserDictionary and returns true.
    /// When `precedingText` is provided (live typing path), requires that the user actually
    /// pressed Backspace and that `replacedWord` is no longer present in `precedingText`.
    @discardableResult
    func checkAndLearnRetypedWord(_ word: String, precedingText: String? = nil) -> Bool {
        guard let last = lastAutoCorrection,
              Date().timeIntervalSince(last.timestamp) < 60.0,
              last.originalWord.lowercased() == word.lowercased(),
              last.originalWord.lowercased() != last.replacedWord.lowercased() else {
            return false
        }
        if let precedingText {
            guard didDeleteSinceLastAutoCorrection,
                  !precedingText.lowercased().contains(last.replacedWord.lowercased()) else {
                return false
            }
        }
        NSLog("[LangSwitcher] AutoCorrection: user re-typed '\(word)' (previously corrected to '\(last.replacedWord)'). Learning to UserDictionary and abstaining.")
        UserDictionary.shared.learn(word)
        lastAutoCorrection = nil
        pendingRevertCorrection = nil
        didDeleteSinceLastAutoCorrection = false
        playFeedbackSound()
        return true
    }

    func playFeedbackSound() {
        if settingsManager.playSounds { settingsManager.playConversionFeedbackSound() }
    }

    func playCorrectionFeedback() {
        playFeedbackSound()
        settingsManager.incrementConversionCount()
    }

    // MARK: - Input Buffering During Active Replacement

    /// Maximum buffered keyDown events (each keystroke emits keyDown + keyUp).
    static let maxBufferedCorrectionKeyDowns = 20

    func bufferEventDuringCorrection(_ event: CGEvent) {
        let keyDownCount = pendingCorrectionEvents.reduce(0) { $0 + ($1.type == .keyDown ? 1 : 0) }
        if event.type == .keyDown && keyDownCount >= Self.maxBufferedCorrectionKeyDowns {
            NSLog("[LangSwitcher] AutoCorrection: pending keys buffer limit reached (%d keyDowns), cancelling correction", keyDownCount)
            cancelActiveCorrectionAndFlush()
            return
        }
        guard pendingCorrectionEvents.count < Self.maxBufferedCorrectionKeyDowns * 3 else {
            NSLog("[LangSwitcher] AutoCorrection: pending events buffer limit reached (%d events), cancelling correction", pendingCorrectionEvents.count)
            cancelActiveCorrectionAndFlush()
            return
        }
        if let copy = event.copy() {
            pendingCorrectionEvents.append(copy)
        }
    }

    func flushPendingCorrectionEvents() {
        correctionSafetyTimer?.cancel()
        correctionSafetyTimer = nil
        guard !pendingCorrectionEvents.isEmpty else { return }
        let events = pendingCorrectionEvents
        pendingCorrectionEvents.removeAll()

        for (index, event) in events.enumerated() {
            event.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
            event.post(tap: .cgAnnotatedSessionEventTap)

            if event.type == .keyDown {
                let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                let flags = event.flags
                let characters = getCharactersFromEvent(event)
                processKey(keyCode: keyCode, flags: flags, characters: characters)

                // If replaying this key started another auto-correction replacement,
                // keep the remaining events buffered until that replacement finishes
                // so we never type the next word in the middle of backspaces/paste.
                if isAutoCorrectionInFlight {
                    let remaining = Array(events.dropFirst(index + 1))
                    if !remaining.isEmpty {
                        pendingCorrectionEvents.insert(contentsOf: remaining, at: 0)
                    }
                    return
                }
            }
        }
    }

    func setAwaitingBoundaryCheckForTesting(_ value: Bool) {
        awaitingBoundaryCheck = value
    }

    func finishBoundaryCheck() {
        guard awaitingBoundaryCheck else { return }
        awaitingBoundaryCheck = false
        if !isAutoCorrectionInFlight {
            flushPendingCorrectionEvents()
        }
    }

    func markAwaitingBoundaryCheckIfNeeded(event: CGEvent) {
        guard event.type == .keyDown,
              typeAheadHandledCount == 0,
              settingsManager.autoCorrectionEnabled,
              !settingsManager.isTemporarilyPaused,
              !DictationService.shared.isActive,
              !NSApp.isActive,
              !wordBuffer.isEmpty else { return }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        guard !flags.contains(.maskCommand) && !flags.contains(.maskControl) else { return }
        let isControlKey = keyCode == 0x33 || keyCode == 0x35 || keyCode == 0x30 || (keyCode >= 0x7B && keyCode <= 0x7E)
        if keyCode == 0x31 || keyCode == 0x24 || keyCode == 0x4C {
            awaitingBoundaryCheck = true
        } else if !isControlKey,
                  let char = getCharactersFromEvent(event)?.first,
                  (char.isPunctuation || char.isSymbol),
                  !isAlternativeLetterKey(char) {
            awaitingBoundaryCheck = true
        }
    }

    func finishReplacementSession(_ operation: Int, onSuccess: (() -> Void)? = nil) {
        guard replacementSession.isCurrent(operation) else { return }
        correctionSafetyTimer?.cancel()
        correctionSafetyTimer = nil
        replacementSession.finish(operation)
        isAutoCorrectionInFlight = false
        awaitingBoundaryCheck = false
        onSuccess?()
        flushPendingCorrectionEvents()
    }

    func cancelActiveCorrectionAndFlush() {
        correctionSafetyTimer?.cancel()
        correctionSafetyTimer = nil
        replacementSession.cancel()
        isAutoCorrectionInFlight = false
        awaitingBoundaryCheck = false
        accessibilityService.cancelPendingReplacement()
        flushPendingCorrectionEvents()
    }

    /// Handles keyboard events when a replacement is currently in flight.
    /// During auto-correction of a completed word (~35-100ms in Electron/web editors),
    /// normal typing keystrokes are buffered and replayed in order once the replacement
    /// completes so fast multi-word typing does not cancel the previous word's correction.
    /// During autocompletion pastes, typing cancels and passes through with 0ms latency.
    func handleEventDuringActiveCorrection(_ event: CGEvent) -> Bool {
        guard isProcessingCorrection || awaitingBoundaryCheck else { return false }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        // 1. Modifiers or shortcuts (Command or Control, e.g. ⌘Z, ⌘C, ⌘V, ⌘A):
        // Cancel active correction and let the shortcut through immediately!
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            cancelActiveCorrectionAndFlush()
            return false // not consumed, let through
        }

        // 2. Accept shortcuts for autocompletion that can finalize pending paste:
        let isAcceptShortcut = settingsManager.isAutocompletionAcceptKey(keyCode: keyCode, flags: flags)
            || settingsManager.isAutocompletionAcceptAllKey(keyCode: keyCode, flags: flags)
            || settingsManager.isAutocompletionAcceptNextWordKey(keyCode: keyCode, flags: flags)
        if isAcceptShortcut && accessibilityService.hasPendingPaste {
            if interceptCompletionKeyEvent(event) {
                return true // consumed
            }
        }

        // 3. Navigation / deletion keys (Escape, Backspace, Arrows, Tab):
        if keyCode == 0x35 || keyCode == 0x33 || (keyCode >= 0x7B && keyCode <= 0x7E) || keyCode == 0x30 {
            cancelActiveCorrectionAndFlush()
            return false // not consumed, let through
        }

        // 4. During auto-correction replacement (or synchronous boundary check handoff),
        // buffer normal typing keys — including Enter/Return so sending a message right after
        // Space/punctuation doesn't abort the final word's auto-correction.
        if isAutoCorrectionInFlight || awaitingBoundaryCheck {
            bufferEventDuringCorrection(event)
            return true // consumed and replayed after replacement finishes
        }

        // 5. During autocompletion paste, cancel and pass straight through with 0ms latency.
        cancelActiveCorrectionAndFlush()
        return false
    }

    func startReplacementWatchdog(operation: Int, timeout: TimeInterval = 0.35) {
        correctionSafetyTimer?.cancel()
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.replacementSession.isCurrent(operation) else { return }
            NSLog("[LangSwitcher] AutoCorrection: replacement watchdog timeout (%.0fms), aborting to unblock user typing", timeout * 1000)
            self.cancelActiveCorrectionAndFlush()
        }
        correctionSafetyTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: timer)
    }

    @discardableResult
    func performCheckedReplacement(expected: String, replacement: String, target existingTarget: AccessibilityService.ReplacementTarget? = nil, onSuccess: @escaping (Bool) -> Void) -> Bool {
        guard let operation = replacementSession.begin() else { return false }
        isAutoCorrectionInFlight = true
        let initialRevision = physicalInputRevision
        startReplacementWatchdog(operation: operation)
        completionRefresh.cancel()
        accessibilityService.invalidateExtractionCache(reason: .replacementApplied)

        guard let target = existingTarget ?? accessibilityService.captureReplacementTarget() else {
            // Target app does not expose an accessible text node (e.g. Electron / Chromium web view).
            // Wait 35ms to let the trailing delimiter settle, then use recentTextBuffer-verified backspaces.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [weak self] in
                guard let self, self.replacementSession.isCurrent(operation) else { return }
                guard self.physicalInputRevision == initialRevision else {
                    NSLog("[LangSwitcher] performCheckedReplacement: user typed new input during 35ms settle, aborting backspaces for '\(expected)'")
                    self.finishReplacementSession(operation)
                    return
                }
                guard self.isRecentTextBufferSafeForBackspace(expected: expected) else {
                    NSLog("[LangSwitcher] performCheckedReplacement: no AX target and recentTextBuffer does not safely verify '\(expected)', aborting backspaces")
                    self.finishReplacementSession(operation)
                    return
                }
                let pasteDelay = max(0.045, Double(expected.count) * 0.008 + 0.02)
                self.startReplacementWatchdog(operation: operation, timeout: max(0.35, pasteDelay + 0.20))
                NSLog("[LangSwitcher] performCheckedReplacement: no AX target, using backspace fallback for '\(expected)' → '\(replacement)'")
                self.accessibilityService.replaceWithBackspaces(count: expected.count, replacement: replacement) { [weak self] applied in
                    guard let self, self.replacementSession.isCurrent(operation) else { return }
                    self.finishReplacementSession(operation) {
                        if applied { onSuccess(true) }
                    }
                }
            }
            return true
        }

        // 1. Immediate path: replace immediately if the editor has already committed the delimiter
        if accessibilityService.replaceVerifiedSuffix(expected, with: replacement, target: target,
                                                          preferPasteInWebEditors: true) {
            waitForCorrectionCaret(replacement, target: target, operation: operation, onSuccess: onSuccess)
            return true
        }

        // 2. Delayed path: wait 35ms for the delimiter to reach web/remote editors
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [weak self] in
            guard let self else { return }
            guard self.replacementSession.isCurrent(operation) else { return }
            guard self.physicalInputRevision == initialRevision else {
                NSLog("[LangSwitcher] performCheckedReplacement: user typed new input during 35ms settle, aborting replacement for '\(expected)'")
                self.finishReplacementSession(operation)
                return
            }
            guard self.accessibilityService.isCurrentReplacementTarget(target) else {
                self.finishReplacementSession(operation)
                return
            }
            if self.accessibilityService.replaceVerifiedSuffix(expected, with: replacement, target: target,
                                                              preferPasteInWebEditors: true) {
                self.waitForCorrectionCaret(replacement, target: target, operation: operation, onSuccess: onSuccess)
            } else {
                // Some web editors expose a writable AXSelectedText but ignore
                // its setter. Paste only into a freshly verified selection.
                self.accessibilityService.pasteVerifiedSuffix(expected, with: replacement, target: target) { [weak self] applied in
                    guard let self, self.replacementSession.isCurrent(operation) else { return }
                    if applied {
                        self.waitForCorrectionCaret(replacement, target: target, operation: operation, onSuccess: onSuccess)
                    } else {
                        guard self.physicalInputRevision == initialRevision else {
                            NSLog("[LangSwitcher] performCheckedReplacement: user typed new input during AX paste wait, aborting backspaces for '\(expected)'")
                            self.finishReplacementSession(operation)
                            return
                        }
                        // Do not use a stale AX snapshot or the keystroke buffer
                        // to infer a shorter or unverified deletion. Give the
                        // renderer two more chances to expose the full suffix.
                        self.retryVerifiedBackspaceReplacement(
                            expected: expected, replacement: replacement, target: target,
                            operation: operation, revision: initialRevision, retries: 2,
                            onSuccess: onSuccess
                        )
                    }
                }
            }
        }
        return true
    }

    // AX writes and Cmd+V can precede caret movement. Keep typing queued until
    // the replacement (including its delimiter) is immediately before the caret.
    // When `dispatched` is already confirmed (e.g. Cmd+V or backspaces+paste in Electron
    // where AXValue is stale/unreadable), still invoke `onSuccess(true)` on timeout so
    // layout switching and history logging fire reliably.
    private func waitForCorrectionCaret(
        _ replacement: String, target: AccessibilityService.ReplacementTarget,
        operation: Int, assumeAppliedOnTimeout: Bool = true, onSuccess: @escaping (Bool) -> Void
    ) {
        Self.confirmCorrectionCaret(isReady: { [weak self] in
            guard let self, self.replacementSession.isCurrent(operation) else { return true }
            return self.accessibilityService.effectiveBackspaceCount(expected: replacement, target: target) != nil
        }, finish: { [weak self] confirmed in
            self?.finishReplacementSession(operation) {
                if confirmed || assumeAppliedOnTimeout { onSuccess(true) }
            }
        })
    }

    private func isRecentTextBufferSafeForBackspace(expected: String) -> Bool {
        let effectiveRecent = recentTextBuffer.hasSuffix(expected)
            ? recentTextBuffer
            : (recentTextBuffer + expected.suffix(1))
        guard effectiveRecent.hasSuffix(expected) else { return false }
        let textBefore = effectiveRecent.dropLast(expected.count)
        if let preceding = textBefore.last, preceding.isLetter || preceding.isNumber {
            return false
        }
        return true
    }

    static func confirmCorrectionCaret(isReady: @escaping () -> Bool, finish: @escaping (Bool) -> Void) {
        if isReady() {
            finish(true)
            return
        }
        let receipt = PasteConfirmation(applied: isReady, finish: finish)
        for attempt in 1...20 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(attempt) * 0.005) {
                receipt.check(final: attempt == 20)
            }
        }
    }

    private func retryVerifiedBackspaceReplacement(
        expected: String, replacement: String, target: AccessibilityService.ReplacementTarget,
        operation: Int, revision: Int, retries: Int, onSuccess: @escaping (Bool) -> Void
    ) {
        guard replacementSession.isCurrent(operation) else { return }
        guard physicalInputRevision == revision, accessibilityService.isCurrentReplacementTarget(target) else {
            finishReplacementSession(operation)
            return
        }
        if let count = accessibilityService.effectiveBackspaceCount(expected: expected, target: target) {
            let pasteDelay = max(0.045, Double(count) * 0.008 + 0.02)
            startReplacementWatchdog(operation: operation, timeout: max(0.35, pasteDelay + 0.20))
            accessibilityService.replaceWithBackspaces(count: count, replacement: replacement) { [weak self] applied in
                guard let self, self.replacementSession.isCurrent(operation) else { return }
                guard applied else {
                    self.finishReplacementSession(operation)
                    return
                }
                self.waitForCorrectionCaret(replacement, target: target, operation: operation, onSuccess: onSuccess)
            }
        } else if retries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                self?.retryVerifiedBackspaceReplacement(
                    expected: expected, replacement: replacement, target: target,
                    operation: operation, revision: revision, retries: retries - 1, onSuccess: onSuccess
                )
            }
        } else if accessibilityService.isElectronOrChromiumApp(pid: target.processID),
                  isRecentTextBufferSafeForBackspace(expected: expected) {
            // Electron / Chromium contenteditable AXValue frequently goes stale after a Cmd+V paste.
            // Fall back to recentTextBuffer-verified backspaces so subsequent words keep auto-correcting.
            let pasteDelay = max(0.045, Double(expected.count) * 0.008 + 0.02)
            startReplacementWatchdog(operation: operation, timeout: max(0.35, pasteDelay + 0.20))
            NSLog("[LangSwitcher] AutoCorrection: Electron AX stale, using recentTextBuffer-verified backspace count (\(expected.count)) for '\(expected)'")
            accessibilityService.replaceWithBackspaces(count: expected.count, replacement: replacement) { [weak self] applied in
                guard let self, self.replacementSession.isCurrent(operation) else { return }
                guard applied else {
                    self.finishReplacementSession(operation)
                    return
                }
                self.waitForCorrectionCaret(replacement, target: target, operation: operation, onSuccess: onSuccess)
            }
        } else {
            NSLog("[LangSwitcher] AutoCorrection: full suffix not verified; skipping backspace fallback")
            finishReplacementSession(operation)
        }
    }

    // MARK: - Character Extraction

    struct RetroactiveShortPrefix: Equatable {
        let originalPrefix: String
        let convertedPrefix: String
    }

    /// Single-letter Latin keys that map to high-frequency Russian 1-letter words (и, в, с, я, к, у, о, а).
    /// Excludes 'a' and 'i' (valid English 1-letter words; their Russian mappings 'ф'/'ш' are not words anyway).
    private static let singleLetterRussianKeys: Set<String> = ["b", "d", "c", "z", "r", "e", "j", "f"]

    /// Single-letter Cyrillic keys that map to high-frequency English 1-letter words (i, a).
    private static let singleLetterEnglishKeys: Set<String> = ["ш", "ф"]

    /// Sentence capitalization and wrong-layout conversion have independent
    /// single-letter eligibility rules.
    static func shouldCheckWordForCorrection(word: String, precedingText: String, capitalizeSentences: Bool) -> Bool {
        if word.count > 1 { return true }
        guard word.count == 1 else { return false }
        return isSingleLetterCyrillicContextCandidate(word: word, precedingText: precedingText)
            || isSingleLetterLatinContextCandidate(word: word, precedingText: precedingText)
            || (capitalizeSentences && SmartPunctuationEngine.capitalizeAfterSentence(word: word, precedingText: precedingText) != nil)
    }

    /// Returns true if `word` is a single Latin letter corresponding to a Russian 1-letter word
    /// AND `precedingText` ends with a Cyrillic word (ignoring trailing spaces/punctuation).
    static func isSingleLetterCyrillicContextCandidate(word: String, precedingText: String) -> Bool {
        guard word.count == 1, singleLetterRussianKeys.contains(word.lowercased()) else {
            return false
        }
        guard let lastLetter = precedingText.reversed().first(where: { $0.isLetter }) else {
            return false
        }
        return lastLetter.unicodeScalars.allSatisfy { (0x0400...0x052F).contains($0.value) }
    }

    /// Returns true if `word` is a single Cyrillic letter corresponding to an English 1-letter word
    /// AND `precedingText` ends with a Latin word (ignoring trailing spaces/punctuation).
    static func isSingleLetterLatinContextCandidate(word: String, precedingText: String) -> Bool {
        guard word.count == 1, singleLetterEnglishKeys.contains(word.lowercased()) else {
            return false
        }
        guard let lastLetter = precedingText.reversed().first(where: { $0.isLetter }) else {
            return false
        }
        return lastLetter.unicodeScalars.allSatisfy {
            (0x0041...0x005A).contains($0.value) || (0x0061...0x007A).contains($0.value)
        }
    }

    /// When a word is definitively auto-corrected from `sourceLayout` to `targetLayout`,
    /// checks if it was immediately preceded by an unconverted 1–2 letter word in the same
    /// wrong layout (e.g. `z gbie ` -> `я пишу `, `vs gjikb ` -> `мы пошли `, `ш цфте ` -> `i want `).
    static func retroactiveShortPrefixCorrection(
        textBeforeWord: String,
        sourceLayout: String,
        targetLayout: String,
        sourceLang: String,
        targetLang: String,
        sourceScript: String,
        targetScript: String,
        capitalizeSentences: Bool,
        spellCheckService: SpellCheckService = .shared
    ) -> RetroactiveShortPrefix? {
        guard textBeforeWord.hasSuffix(" ") else { return nil }
        let beforeSpace = textBeforeWord.dropLast()
        guard !beforeSpace.isEmpty, beforeSpace.last?.isWhitespace == false else { return nil }

        let prevWord = String(beforeSpace.reversed().prefix(while: { $0.isLetter }).reversed())
        guard prevWord.count == 1 || prevWord.count == 2 else { return nil }

        let textBeforePrev = String(beforeSpace.dropLast(prevWord.count))
        if let charBefore = textBeforePrev.last {
            let allowedBoundary: Bool = charBefore.isWhitespace
                || charBefore == "(" || charBefore == "[" || charBefore == "{"
                || charBefore == "\"" || charBefore == "«" || charBefore == "“"
                || charBefore == "—" || charBefore == "–"
            guard allowedBoundary else { return nil }
        }

        guard !UserDictionary.shared.contains(prevWord) else { return nil }
        guard LanguageWordlists.writingScript(of: prevWord) == sourceScript else { return nil }

        guard var convertedPrev = LayoutMapper.convert(text: prevWord, from: sourceLayout, to: targetLayout),
              !convertedPrev.isEmpty,
              convertedPrev != prevWord,
              LanguageWordlists.writingScript(of: convertedPrev) == targetScript else {
            return nil
        }

        if prevWord.count == 1 {
            if sourceScript == "latin" && targetScript == "cyrillic" {
                guard singleLetterRussianKeys.contains(prevWord.lowercased()) else { return nil }
            } else if sourceScript == "cyrillic" && targetScript == "latin" {
                guard singleLetterEnglishKeys.contains(prevWord.lowercased()) else { return nil }
            } else {
                return nil
            }
        } else {
            let validInSpell = spellCheckService.isValidWord(convertedPrev, language: targetLang)
            let validInWordlist = LanguageWordlists.language(forCode: targetLang).map {
                LanguageWordlists.isDictionaryWord(convertedPrev, language: $0)
            } ?? false
            guard validInSpell || validInWordlist else { return nil }

            if sourceScript == "cyrillic" && targetScript == "latin" {
                guard LanguageWordlists.confirmsConversion(convertedPrev) else { return nil }
            }

            // If the 2-letter prefix is also a valid source-language word (e.g. "vs", "co"),
            // avoid touching it when it directly follows another source-language word without
            // a sentence boundary (e.g. "commit vs ghbdtn").
            if spellCheckService.isValidWord(prevWord, language: sourceLang) {
                let trimmedBeforePrev = textBeforePrev.trimmingCharacters(in: .whitespaces)
                let startsSentenceOrLine = trimmedBeforePrev.isEmpty
                    || textBeforePrev.hasSuffix("\n")
                    || textBeforePrev.hasSuffix("\r")
                    || trimmedBeforePrev.hasSuffix(".")
                    || trimmedBeforePrev.hasSuffix("!")
                    || trimmedBeforePrev.hasSuffix("?")
                if !startsSentenceOrLine,
                   let lastLetter = trimmedBeforePrev.reversed().first(where: { $0.isLetter }) {
                    let prevContextScript = LanguageWordlists.writingScript(of: String(lastLetter))
                    if prevContextScript == sourceScript {
                        return nil
                    }
                }
            }
        }

        if capitalizeSentences,
           let capitalized = SmartPunctuationEngine.capitalizeAfterSentence(word: convertedPrev, precedingText: textBeforePrev) {
            convertedPrev = capitalized
        }

        return RetroactiveShortPrefix(originalPrefix: prevWord, convertedPrefix: convertedPrev)
    }

    /// Extract typed characters from a CGEvent.
}
