import XCTest
import AppKit
@testable import LangSwitcher

@MainActor
final class AIInferenceTests: XCTestCase {
    
    func testAIDebounceTimerCancellation() async {
        let debouncer = AIDebounceTimer()
        var executed = false
        
        debouncer.schedule(delay: 0.1) {
            executed = true
        }
        
        // Cancel immediately
        debouncer.cancel()
        
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(executed, "Cancelled debouncer task should not execute")
    }
    
    func testAIDebounceTimerExecutionAfterDelay() async {
        let debouncer = AIDebounceTimer()
        var executed = false
        
        debouncer.schedule(delay: 0.05) {
            executed = true
        }
        
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(executed, "Debouncer task should execute after delay")
    }
    
    func testTokenBudgetAllowsMultipleRussianWords() {
        let context = "Сегодня мы планируем обсудить новый проек"
        XCTAssertGreaterThanOrEqual(AIInferenceEngine.predictionTokenBudget(context: context, maxWords: 4), 32)
        XCTAssertEqual(AIInferenceEngine.cleanAndTrimContinuation(
            raw: context + "т с нашей командой завтра", context: context,
            wordBuffer: "проек", maxWords: 4), "т с нашей командой")
    }

    func testRejectsRepetitiveContinuationMatchingContextTail() {
        // Direct repetition of words already at the end of the context
        let context = "Привет, рад вас слышать!"
        let raw = "рад вас слышать!"
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: raw, context: context, wordBuffer: "", maxWords: 4))
    }

    func testRejectsRepeatedPhraseOccurredInRecentContext() {
        // Multi-word phrase occurred recently in sentence
        let context = "Спасибо большое за помощь! Мы очень ценим ваше участие, спасибо большое"
        let raw = "за помощь!"
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: raw, context: context, wordBuffer: "", maxWords: 4))
    }

    func testRejectsLeadingPunctuationAfterTerminalPunctuation() {
        // Do not attach comma right after exclamation mark or period
        let context = "Спасибо большое за помощь!"
        let raw = ", рад вас слышать!"
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: raw, context: context, wordBuffer: "", maxWords: 4))
    }

    func testContinuationCleaningAndTrimming() {
        let engine = AIInferenceEngine.shared
        // Test binary lookup doesn't crash
        _ = engine.findEngineBinary()
    }
    
    func testMessagesPreserveCaretBoundariesAndPreferences() throws {
        let messages = AIInferenceEngine.completionMessages(context: "Я проверяю проек", afterCaret: " завтра.", instructions: "Термины на английском")
        XCTAssertEqual(messages.count, 2)
        XCTAssertTrue(messages[0]["content"]!.contains("Термины на английском"))
        XCTAssertEqual(messages.last?["content"], "Я проверяю проек")
        XCTAssertTrue(messages[0]["content"]!.contains(" завтра."))
        XCTAssertFalse(messages.description.contains("watch a movie"))
        XCTAssertFalse(messages.description.contains("<|im_start|>"))
    }

    func testMessagesIncludeAppAndWindowTitleContext() {
        let ruMessages = AIInferenceEngine.completionMessages(
            context: "Привет, как дела с",
            afterCaret: "",
            instructions: nil,
            appName: "Slack",
            windowTitle: "#general — Dev Team"
        )
        let ruSystem = ruMessages[0]["content"] ?? ""
        XCTAssertTrue(ruSystem.contains("Активное приложение: Slack."))
        XCTAssertTrue(ruSystem.contains("Контекст/тема окна: \"#general — Dev Team\"."))

        let enMessages = AIInferenceEngine.completionMessages(
            context: "const user = await db.",
            afterCaret: "",
            instructions: nil,
            appName: "Visual Studio Code",
            windowTitle: "auth.ts — backend"
        )
        let enSystem = enMessages[0]["content"] ?? ""
        XCTAssertTrue(enSystem.contains("Active application: Visual Studio Code."))
        XCTAssertTrue(enSystem.contains("Window context: \"auth.ts — backend\"."))
    }

    func testWordHealingAcceptsOnlyTheTypedPrefix() {
        XCTAssertEqual(AIInferenceEngine.healedContinuation(" handler correctly", wordBuffer: "handl"), "er correctly")
        XCTAssertEqual(AIInferenceEngine.healedContinuation(" событий", wordBuffer: "событ"), "ий")
        XCTAssertNil(AIInferenceEngine.healedContinuation("keyboard events", wordBuffer: "handl"))
    }

    func testPrefixAvoidsStandaloneWhitespaceTokenAndPreservesMidWord() {
        XCTAssertEqual(AIInferenceEngine.continuationPrefix("Привет мир "), "Привет мир")
        XCTAssertEqual(AIInferenceEngine.continuationPrefix("keyboard handl"), "keyboard handl")
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: ".", context: "hello", wordBuffer: "", maxWords: 4))
    }

    func testBudgetDoesNotGrowWithContextEcho() {
        XCTAssertEqual(AIInferenceEngine.predictionTokenBudget(context: String(repeating: "я ", count: 1000), maxWords: 4), 32)
    }

    func testCleanAndTrimContinuationMidWordEcho() {
        // Model echoed context + completed word
        let cleaned = AIInferenceEngine.cleanAndTrimContinuation(
            raw: "когда работает программа программистами?",
            context: "когда работает программа п",
            wordBuffer: "п",
            maxWords: 3
        )
        XCTAssertEqual(cleaned, "рограммистами?")
    }
    
    func testCleanAndTrimContinuationRawMidWord() {
        // Model produced raw continuation without repeating context
        let cleaned = AIInferenceEngine.cleanAndTrimContinuation(
            raw: "акета python? в чем",
            context: "когда работает программа п",
            wordBuffer: "п",
            maxWords: 3
        )
        XCTAssertEqual(cleaned, "акета python? в")
    }
    
    func testCleanAndTrimContinuationLeadingSpace() {
        let cleaned = AIInferenceEngine.cleanAndTrimContinuation(
            raw: " программировании?",
            context: "когда работает Cotypist о",
            wordBuffer: "о",
            maxWords: 3
        )
        XCTAssertEqual(cleaned, " программировании?")
    }
    
    func testCleanAndTrimContinuationStripsThinkingTags() {
        let cleaned = AIInferenceEngine.cleanAndTrimContinuation(
            raw: "<think>internal reasoning here</think>отлично работает",
            context: "все ",
            wordBuffer: "",
            maxWords: 3
        )
        XCTAssertEqual(cleaned, "отлично работает")
    }
    
    func testCleanAndTrimRejectsLatinTranslationForRussianContext() {
        let cleaned = AIInferenceEngine.cleanAndTrimContinuation(
            raw: "I love you very much",
            context: "Я люблю ",
            wordBuffer: "",
            maxWords: 3
        )
        XCTAssertNil(cleaned, "Model translating Russian context to English must be rejected")
    }


    func testTechnicalEnglishIsAllowedInRussianText() {
        XCTAssertEqual(AIInferenceEngine.cleanAndTrimContinuation(raw: "null перед использованием объекта", context: "Проверить на ", wordBuffer: "", maxWords: 4), "null перед использованием объекта")
    }

    func testRejectUnpromptedQuotedEntities() {
        // Hallucinated quote like «Охотнике» when neither context nor screenContext has quotes
        let result = AIInferenceEngine.cleanAndTrimContinuation(
            raw: " можно сказать о «Охотнике», ?",
            context: "Что еще",
            wordBuffer: "",
            maxWords: 4
        )
        XCTAssertNil(result, "Unprompted quoted entities must be rejected as hallucinations")
    }

    func testRejectEssayQuestionsOnShortInput() {
        let result = AIInferenceEngine.cleanAndTrimContinuation(
            raw: " можно сказать о фильме",
            context: "Что еще",
            wordBuffer: "",
            maxWords: 4
        )
        XCTAssertNil(result, "Open-ended essay questions on short input must be rejected")
    }

    func testMalformedPunctuationCleanup() {
        let result = AIInferenceEngine.cleanAndTrimContinuation(
            raw: "хорошо, ?",
            context: "Все будет ",
            wordBuffer: "",
            maxWords: 4
        )
        XCTAssertEqual(result, "хорошо?")
    }

    func testBaseModelMarkupAndRepeatedSuffixAreRemoved() {
        XCTAssertEqual(AIInferenceEngine.cleanAndTrimContinuation(raw: "<code>null</code>, чтобы избежать ошибки", context: "Проверка на ", wordBuffer: "", maxWords: 4), "null, чтобы избежать ошибки")
        XCTAssertEqual(AIInferenceEngine.cleanAndTrimContinuation(raw: "the report tomorrow morning.", context: "I will send ", wordBuffer: "", maxWords: 4, afterCaret: " tomorrow morning."), "the report")
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: " tomorrow morning.", context: "I will send ", wordBuffer: "", maxWords: 4, afterCaret: " tomorrow morning."))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "<start_of_turn>user", context: "hello ", wordBuffer: "", maxWords: 4))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "[User 001]", context: "Привет ", wordBuffer: "", maxWords: 4))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "[User 002]", context: "Привет ", wordBuffer: "", maxWords: 4))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "User [002]", context: "Привет ", wordBuffer: "", maxWords: 4))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "[Model 001]", context: "Привет ", wordBuffer: "", maxWords: 4))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Model [002]", context: "Привет ", wordBuffer: "", maxWords: 4))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "[002]", context: "Привет ", wordBuffer: "", maxWords: 4))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "User: как дела?", context: "Привет ", wordBuffer: "", maxWords: 4))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Model: как дела?", context: "Привет ", wordBuffer: "", maxWords: 4))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "[User 001] как дела?", context: "Привет, ", wordBuffer: "", maxWords: 4))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "[User 002] как дела?", context: "Привет, ", wordBuffer: "", maxWords: 4))
        XCTAssertEqual(AIInferenceEngine.cleanAndTrimContinuation(raw: "как дела? [User 001]", context: "Привет, ", wordBuffer: "", maxWords: 4), "как дела?")
        XCTAssertEqual(AIInferenceEngine.cleanAndTrimContinuation(raw: "как дела? [User 002]", context: "Привет, ", wordBuffer: "", maxWords: 4), "как дела?")
        XCTAssertEqual(AIInferenceEngine.cleanAndTrimContinuation(raw: "как дела? User [002]", context: "Привет, ", wordBuffer: "", maxWords: 4), "как дела?")
        XCTAssertEqual(AIInferenceEngine.cleanAndTrimContinuation(raw: "как дела? Model [001]", context: "Привет, ", wordBuffer: "", maxWords: 4), "как дела?")
    }

    func testGGUFTemplateDetectionAndMalformedMetadata() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        func number(_ value: UInt64, bytes: Int) -> Data {
            Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        func string(_ value: String) -> Data { number(UInt64(value.utf8.count), bytes: 8) + Data(value.utf8) }
        let header = Data("GGUF".utf8) + number(3, bytes: 4) + number(0, bytes: 8)
        let base = header + number(1, bytes: 8) + string("general.architecture") + number(8, bytes: 4) + string("gemma4")
        try base.write(to: path)
        XCTAssertEqual(AIInferenceEngine.embeddedChatTemplate(at: path.path), false)
        var chat = header
        chat += number(2, bytes: 8)
        chat += string("tokenizer.ggml.tokens")
        chat += number(9, bytes: 4)
        chat += number(8, bytes: 4)
        chat += number(2, bytes: 8)
        chat += string("hello")
        chat += string("world")
        chat += string("tokenizer.chat_template")
        chat += number(8, bytes: 4)
        chat += string("{{ messages }}")
        try chat.write(to: path)
        XCTAssertEqual(AIInferenceEngine.embeddedChatTemplate(at: path.path), true)
        try chat.dropLast().write(to: path)
        XCTAssertNil(AIInferenceEngine.embeddedChatTemplate(at: path.path))
        try Data("not GGUF".utf8).write(to: path)
        XCTAssertNil(AIInferenceEngine.embeddedChatTemplate(at: path.path))
    }

    func testRichCaretContextAndMissingSelectionText() {
        let text = String(repeating: "Описание задачи. ", count: 40) + "Я исправил Tab. "
        let context = AccessibilityService.makeCaretContext(fieldIdentifier: "field", text: text + "После курсора", selection: CFRange(location: (text as NSString).length, length: 0), selectedText: "", maxSurroundingLength: 2048)
        XCTAssertEqual(context.textBeforeCaret, text)
        XCTAssertEqual(context.textAfterCaret, "После курсора")
        XCTAssertTrue(context.hasUsablePredictionContext)
        let selected = AccessibilityService.makeCaretContext(fieldIdentifier: "field", text: "Привет мир", selection: CFRange(location: 7, length: 3), selectedText: "", maxSurroundingLength: 2048)
        XCTAssertEqual(selected.selectedText, "мир")
        XCTAssertFalse(selected.hasUsablePredictionContext)
        XCTAssertFalse(CaretContext(fieldIdentifier: "unknown", textBeforeCaret: "", textAfterCaret: "", selectedText: "", caretLocation: 12, fullTextLength: 0).hasUsablePredictionContext)
    }

    func testSettingsManagerFieldAnchorBadgeToggle() {
        let settings = SettingsManager.shared
        let initial = settings.showFieldAnchorBadge
        
        settings.showFieldAnchorBadge = !initial
        XCTAssertEqual(settings.showFieldAnchorBadge, !initial)
        
        settings.showFieldAnchorBadge = initial
        XCTAssertEqual(settings.showFieldAnchorBadge, initial)
    }

    func testSettingsManagerStreamingToggle() {
        let settings = SettingsManager.shared
        let initial = settings.aiStreamingEnabled
        
        settings.aiStreamingEnabled = !initial
        XCTAssertEqual(settings.aiStreamingEnabled, !initial)
        
        settings.aiStreamingEnabled = initial
        XCTAssertEqual(settings.aiStreamingEnabled, initial)
    }
}


extension AIInferenceTests {
    func testGenericTypesAreNotRemovedAsHTMLTags() {
        for type in ["Array<String>", "Dictionary<String,Int>", "List<T>", "Container<b>", "Array<Array<String>>"] {
            XCTAssertEqual(AIInferenceEngine.cleanAndTrimContinuation(raw: type + " для списка",
                context: "Используй ", wordBuffer: "", maxWords: 4), type + " для списка")
        }
    }

    func testNestedHTMLFormattingIsRemovedWithoutChangingGenericTypes() {
        XCTAssertEqual(AIInferenceEngine.strippingGeneratedMarkup(
            "<code><strong>Array<String></strong></code> для списка"), "Array<String> для списка")
        XCTAssertEqual(AIInferenceEngine.strippingGeneratedMarkup(
            "<span class=\"value\">null</span> перед использованием"), "null перед использованием")
    }

    func testEnglishContinuationAfterRussianParagraphIsAllowed() {
        let context = "Заметка о проекте.\nIn my opinion, "
        XCTAssertEqual(AIInferenceEngine.cleanAndTrimContinuation(raw: "this is working well",
            context: context, wordBuffer: "", maxWords: 4), "this is working well")
        let messages = AIInferenceEngine.completionMessages(context: context, afterCaret: "", instructions: nil, allowProfanity: true)
        XCTAssertEqual(messages.first?["content"], AIInferenceEngine.defaultSystemPromptEn)
    }

    func testRussianParagraphStillRejectsEnglishTranslationAfterEnglishHistory() {
        let context = "Project notes in English.\r\nЯ люблю "
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "I love you very much",
            context: context, wordBuffer: "", maxWords: 4))
        let messages = AIInferenceEngine.completionMessages(context: context, afterCaret: "", instructions: nil, allowProfanity: true)
        XCTAssertEqual(messages.first?["content"], AIInferenceEngine.defaultSystemPromptRu)
    }
}


extension AIInferenceTests {
    func testUnclosedFormattingTagDoesNotLeakIntoSuggestion() {
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "<code>null",
            context: "Проверка на ", wordBuffer: "", maxWords: 4))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "use <strong>this value",
            context: "You should ", wordBuffer: "", maxWords: 4))
    }
}


extension AIInferenceTests {
    func testStopReloadsTemplateMetadataWhenModelIsReplacedAtSamePath() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let engine = AIInferenceEngine()
        defer { engine.stop() }
        func number(_ value: UInt64, bytes: Int) -> Data {
            Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        func string(_ value: String) -> Data { number(UInt64(value.utf8.count), bytes: 8) + Data(value.utf8) }
        func writeModel(hasTemplate: Bool) throws {
            var data = Data("GGUF".utf8)
            data += number(3, bytes: 4)
            data += number(0, bytes: 8)
            data += number(hasTemplate ? 1 : 0, bytes: 8)
            if hasTemplate {
                data += string("tokenizer.chat_template")
                data += number(8, bytes: 4)
                data += string("{{ messages }}")
            }
            try data.write(to: path, options: .atomic)
        }
        try writeModel(hasTemplate: true)
        let initial = await engine.modelUsesChatTemplate(at: path.path)
        XCTAssertEqual(initial, true)
        try writeModel(hasTemplate: false)
        engine.stop()
        let base = await engine.modelUsesChatTemplate(at: path.path)
        XCTAssertEqual(base, false)
        try writeModel(hasTemplate: true)
        engine.stop()
        let chat = await engine.modelUsesChatTemplate(at: path.path)
        XCTAssertEqual(chat, true)
    }

    func testConcurrentModelUsesChatTemplateDeduplication() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let engine = AIInferenceEngine()
        defer { engine.stop() }
        func number(_ value: UInt64, bytes: Int) -> Data {
            Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        func string(_ value: String) -> Data { number(UInt64(value.utf8.count), bytes: 8) + Data(value.utf8) }
        var data = Data("GGUF".utf8)
        data += number(3, bytes: 4)
        data += number(0, bytes: 8)
        data += number(1, bytes: 8)
        data += string("tokenizer.chat_template")
        data += number(8, bytes: 4)
        data += string("{{ messages }}")
        try data.write(to: path, options: .atomic)

        // Launch 10 simultaneous tasks awaiting template detection
        await withTaskGroup(of: Bool?.self) { group in
            for _ in 0..<10 {
                group.addTask {
                    await engine.modelUsesChatTemplate(at: path.path)
                }
            }
            for await res in group {
                XCTAssertEqual(res, true)
            }
        }
    }

    func testEnsureRunningDetectsDeadEngine() async {
        let nilModelEngine = AIInferenceEngine(activeModelPathProvider: { nil })
        let runningWhenNil = await nilModelEngine.ensureRunning()
        XCTAssertFalse(runningWhenNil)

        let missingModelEngine = AIInferenceEngine(activeModelPathProvider: { "/nonexistent/dopishi-test-model.gguf" })
        let runningWhenMissing = await missingModelEngine.ensureRunning()
        XCTAssertFalse(runningWhenMissing)
    }

    func testBaseModelContextPrefixFormatsNaturalContext() {
        let prefix = AIInferenceEngine.baseModelContextPrefix(
            context: "Привет, как твои ",
            instructions: "Write in a friendly voice.",
            screenContext: "Собеседник: Привет! Как дела?",
            appName: "Telegram",
            windowTitle: "Чат с коллегой",
            webDomain: nil
        )
        XCTAssertTrue(prefix.contains("Контекст диалога:"))
        XCTAssertTrue(prefix.contains("Собеседник: Привет! Как дела?"))
        XCTAssertTrue(prefix.contains("Стиль и правила:"))
        XCTAssertTrue(prefix.contains("Write in a friendly voice."))
    }

    func testHealedContinuationDoesNotDoubleStripRepeatedPrefix() {
        let context = "Свежий ко"
        let wordBuffer = "ко"
        let raw = "кокосовый сок"
        let healed = AIInferenceEngine.healedContinuation(raw, wordBuffer: wordBuffer)
        XCTAssertEqual(healed, "косовый сок")

        let cleaned = AIInferenceEngine.cleanAndTrimContinuation(
            raw: healed ?? raw,
            context: context,
            wordBuffer: healed != nil ? "" : wordBuffer,
            maxWords: 4
        )
        XCTAssertEqual(cleaned, "косовый сок")
    }

    func testProfanityFilteringInContinuation() {
        // Profanity disabled by default (allowProfanity: false) -> should reject profane continuations
        let rejected = AIInferenceEngine.cleanAndTrimContinuation(
            raw: "это полный пиздец",
            context: "Привет, ",
            wordBuffer: "",
            maxWords: 4,
            allowProfanity: false
        )
        XCTAssertNil(rejected, "Expected profane continuation to be rejected when allowProfanity is false")

        // Profanity allowed (allowProfanity: true) -> should keep continuation
        let allowed = AIInferenceEngine.cleanAndTrimContinuation(
            raw: "это полный пиздец",
            context: "Привет, ",
            wordBuffer: "",
            maxWords: 4,
            allowProfanity: true
        )
        XCTAssertEqual(allowed, "это полный пиздец")

        // Non-profane continuation with allowProfanity: false -> should be accepted
        let clean = AIInferenceEngine.cleanAndTrimContinuation(
            raw: "отличная идея для проекта",
            context: "Это ",
            wordBuffer: "",
            maxWords: 4,
            allowProfanity: false
        )
        XCTAssertEqual(clean, "отличная идея для проекта")
    }

    func testSystemPromptCompletionInstructionsFocusOnContinuation() {
        XCTAssertTrue(AIInferenceEngine.defaultSystemPromptEn.contains("Now, please complete the following text"))
        XCTAssertTrue(AIInferenceEngine.defaultSystemPromptEn.contains("preferred languages: ru, en"))
        XCTAssertTrue(AIInferenceEngine.defaultSystemPromptRu.contains("Now, please complete the following text"))
        XCTAssertTrue(AIInferenceEngine.defaultSystemPromptRu.contains("preferred languages: ru, en"))
    }

    func testPendingQuestionUsesConcisePrompt() {
        let ruMsgs = AIInferenceEngine.completionMessages(
            context: "Ты свободен?",
            afterCaret: "",
            instructions: nil,
            hasPendingQuestion: true
        )
        let ruSystem = ruMsgs[0]["content"] ?? ""
        XCTAssertTrue(ruSystem.contains("2-4 слова"))

        let enMsgs = AIInferenceEngine.completionMessages(
            context: "Are you free?",
            afterCaret: "",
            instructions: nil,
            hasPendingQuestion: true
        )
        let enSystem = enMsgs[0]["content"] ?? ""
        XCTAssertTrue(enSystem.contains("2-4 words"))
    }

    func testDefaultContinuationWordsIsConcise() {
        XCTAssertEqual(SettingsManager.shared.aiMaxContinuationWords, 3)
    }

    func testUserContinuationDirectiveFraming() {
        let ruMsgs = AIInferenceEngine.completionMessages(
            context: "Привет, как твои",
            afterCaret: "",
            instructions: nil,
            frameUserDirective: true
        )
        let ruUser = ruMsgs.last?["content"] ?? ""
        XCTAssertTrue(ruUser.hasPrefix("/no_think\n"))
        XCTAssertTrue(ruUser.contains("Привет, как твои"))

        let enMsgs = AIInferenceEngine.completionMessages(
            context: "Hello, how are",
            afterCaret: "",
            instructions: nil,
            frameUserDirective: true
        )
        let enUser = enMsgs.last?["content"] ?? ""
        XCTAssertTrue(enUser.hasPrefix("/no_think\n"))
        XCTAssertTrue(enUser.contains("Hello, how are"))
    }

    func testConversationalGreetingsAndBoilerplateAreFiltered() {
        // Standalone greetings or acknowledgments should be rejected (with or without leading space)
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Здравствуйте!", context: "Привет ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: " Здравствуйте!", context: "Привет ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "здравствуйте", context: "Привет ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Конечно!", context: "Ты придешь? ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: " Конечно!", context: "Ты придешь? ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Sure!", context: "Will you come? ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: " Sure!", context: "Will you come? ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Hello!", context: "Hi ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: " Hello!", context: "Hi ", wordBuffer: "", maxWords: 3))

        // Chatbot replies with boilerplate should be strictly rejected
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Здравствуйте! Чем я могу помочь?", context: "Привет ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: " Здравствуйте! Чем я могу вам помочь?", context: "Привет ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Конечно, я готов помочь с этим", context: "Помоги с кодом ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: " Конечно, я готов вам помочь", context: "Помоги с кодом ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Я могу помочь вам с этим вопросом", context: "Как сделать ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Я с радостью помогу вам", context: "Как сделать ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Привет! Чем могу помочь?", context: "Привет ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Hello! How can I help you today?", context: "Hi ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: " Hello! How can I assist you?", context: "Hi ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Sure, I can help you with that", context: "Can you help ", wordBuffer: "", maxWords: 3))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: " Sure, I can assist you with this", context: "Can you help ", wordBuffer: "", maxWords: 3))

        // Greeting followed by real continuation should strip the greeting
        let continuationNoSpace = AIInferenceEngine.cleanAndTrimContinuation(raw: "Конечно, мы поедем завтра", context: "Поедем ли мы? ", wordBuffer: "", maxWords: 3)
        XCTAssertEqual(continuationNoSpace?.trimmingCharacters(in: .whitespaces), "мы поедем завтра")

        let continuationWithSpace = AIInferenceEngine.cleanAndTrimContinuation(raw: " Конечно, мы поедем завтра", context: "Поедем ли мы? ", wordBuffer: "", maxWords: 3)
        XCTAssertEqual(continuationWithSpace?.trimmingCharacters(in: .whitespaces), "мы поедем завтра")

        let enContinuation = AIInferenceEngine.cleanAndTrimContinuation(raw: " Sure, we will go tomorrow", context: "Will we go? ", wordBuffer: "", maxWords: 3)
        XCTAssertEqual(enContinuation?.trimmingCharacters(in: .whitespaces), "we will go")

        // Words that start with greeting prefixes (e.g. Приветствие, Конечность, History) must NOT be truncated
        let greetingPrefixCollisionRu = AIInferenceEngine.cleanAndTrimContinuation(raw: "Приветствие участников начнется скоро", context: "Когда начнется? ", wordBuffer: "", maxWords: 3)
        XCTAssertEqual(greetingPrefixCollisionRu?.trimmingCharacters(in: .whitespaces), "Приветствие участников начнется")

        let historyPrefixCollisionEn = AIInferenceEngine.cleanAndTrimContinuation(raw: "History was made today", context: "What happened? ", wordBuffer: "", maxWords: 3)
        XCTAssertEqual(historyPrefixCollisionEn?.trimmingCharacters(in: .whitespaces), "History was made")
    }

    func testNaturalDialoguePhrasesAreNotDropped() {
        let ru1 = AIInferenceEngine.cleanAndTrimContinuation(raw: "я готов встретиться завтра", context: "Когда ты свободен? ", wordBuffer: "", maxWords: 4)
        XCTAssertNotNil(ru1, "'я готов встретиться завтра' should not be dropped")
        XCTAssertEqual(ru1?.trimmingCharacters(in: .whitespaces), "я готов встретиться завтра")

        let ru2 = AIInferenceEngine.cleanAndTrimContinuation(raw: "обращайтесь в любое время", context: "Спасибо за консультацию! ", wordBuffer: "", maxWords: 4)
        XCTAssertNotNil(ru2, "'обращайтесь в любое время' should not be dropped")
        XCTAssertEqual(ru2?.trimmingCharacters(in: .whitespaces), "обращайтесь в любое время")

        let ru3 = AIInferenceEngine.cleanAndTrimContinuation(raw: "не за что!", context: "Большое спасибо! ", wordBuffer: "", maxWords: 4)
        XCTAssertNotNil(ru3, "'не за что!' should not be dropped")
        XCTAssertEqual(ru3?.trimmingCharacters(in: .whitespaces), "не за что!")

        let en1 = AIInferenceEngine.cleanAndTrimContinuation(raw: "i can help with that", context: "Who knows Swift? ", wordBuffer: "", maxWords: 5)
        XCTAssertNotNil(en1, "'i can help with that' should not be dropped")
        XCTAssertEqual(en1?.trimmingCharacters(in: .whitespaces), "i can help with that")

        let en2 = AIInferenceEngine.cleanAndTrimContinuation(raw: "no problem at all", context: "Thanks for the help! ", wordBuffer: "", maxWords: 4)
        XCTAssertNotNil(en2, "'no problem at all' should not be dropped")
        XCTAssertEqual(en2?.trimmingCharacters(in: .whitespaces), "no problem at all")

        // Domain phrases discussing AI must not be falsely dropped
        let aiDomainRu1 = AIInferenceEngine.cleanAndTrimContinuation(raw: "концепция ИИ изменилась", context: "Наша ", wordBuffer: "", maxWords: 4)
        XCTAssertNotNil(aiDomainRu1, "'концепция ИИ изменилась' should not be dropped")
        XCTAssertEqual(aiDomainRu1?.trimmingCharacters(in: .whitespaces), "концепция ИИ изменилась")

        let aiDomainRu2 = AIInferenceEngine.cleanAndTrimContinuation(raw: "развития ИИ в компании", context: "Стратегия ", wordBuffer: "", maxWords: 4)
        XCTAssertNotNil(aiDomainRu2, "'развития ИИ в компании' should not be dropped")

        let aiDomainEn = AIInferenceEngine.cleanAndTrimContinuation(raw: "as an AI researcher at Stanford", context: "I work ", wordBuffer: "", maxWords: 6)
        XCTAssertNotNil(aiDomainEn, "'as an AI researcher at Stanford' should not be dropped")
        XCTAssertEqual(aiDomainEn?.trimmingCharacters(in: .whitespaces), "as an AI researcher at Stanford")

        // Explicit chatbot identity disclosures must still be dropped
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "As an AI language model, I cannot do that", context: "Help me ", wordBuffer: "", maxWords: 6))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Я искусственный интеллект, созданный для помощи", context: "Кто ты? ", wordBuffer: "", maxWords: 6))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Как языковая модель, я не имею своего мнения", context: "Что думаешь? ", wordBuffer: "", maxWords: 6))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Я — ИИ, и я готов помочь", context: "Привет ", wordBuffer: "", maxWords: 6))
        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(raw: "Как вам помочь?", context: "Привет ", wordBuffer: "", maxWords: 4))
    }

    func testClosedThinkingBlockSuppression() {
        // Standard template output without thinking tag
        let standard = "<|im_start|>assistant\n"
        let res1 = AIInferenceEngine.appendingClosedThinkingBlock(to: standard)
        XCTAssertEqual(res1, "<|im_start|>assistant\n<think>\n\n</think>\n")

        // DeepSeek-style template that already ends with <think>\n
        let deepseek = "<｜Assistant｜><think>\n"
        let res2 = AIInferenceEngine.appendingClosedThinkingBlock(to: deepseek)
        XCTAssertEqual(res2, "<｜Assistant｜><think>\n\n</think>\n")

        // Template that ends with <think> without trailing newline
        let partial = "<start_of_turn>model\n<think>"
        let res3 = AIInferenceEngine.appendingClosedThinkingBlock(to: partial)
        XCTAssertEqual(res3, "<start_of_turn>model\n<think>\n\n</think>\n")

        // Template that already contains a closed thinking block
        let closed = "<|im_start|>assistant\n<think>done</think>\n"
        let res4 = AIInferenceEngine.appendingClosedThinkingBlock(to: closed)
        XCTAssertEqual(res4, closed)
    }

    // MARK: - Stage 2: FIM & Completion Length Mode Tests

    func testFIMPromptConstructionWithSuffix() {
        let prompt = AIInferenceEngine.buildCompletionPrompt(
            context: "func calculateTotal(",
            rawPrompt: "func calculateTotal(",
            afterCaret: ") -> Double {",
            instructions: nil,
            screenContext: nil,
            appName: "Xcode",
            windowTitle: "Billing.swift",
            webDomain: nil,
            persona: nil,
            allowProfanity: false
        )

        XCTAssertTrue(prompt.hasPrefix("<|fim_prefix|>"))
        XCTAssertTrue(prompt.contains("<|fim_suffix|>) -> Double {<|fim_middle|>"))
        XCTAssertTrue(prompt.contains("func calculateTotal("))
        XCTAssertFalse(prompt.contains("<|im_start|>"), "FIM mode must not use forced chat templates")
    }

    func testRawContinuationPromptWithoutSuffix() {
        let prompt = AIInferenceEngine.buildCompletionPrompt(
            context: "Сегодня прекрасная погода для",
            rawPrompt: "Сегодня прекрасная погода для",
            afterCaret: "",
            instructions: nil,
            screenContext: nil,
            appName: "Telegram",
            windowTitle: "Chat with Alexey",
            webDomain: nil,
            persona: nil,
            allowProfanity: false
        )

        XCTAssertFalse(prompt.contains("<|fim_prefix|>"))
        XCTAssertFalse(prompt.contains("<|fim_suffix|>"))
        XCTAssertFalse(prompt.contains("<|fim_middle|>"))
        XCTAssertFalse(prompt.contains("<|im_start|>"), "Raw continuation must not force ChatML templates")
        XCTAssertTrue(prompt.hasSuffix("Сегодня прекрасная погода для"))
    }

    func testCleanAndTrimContinuationStopsAtFIMTokens() {
        // Output containing <|fim_suffix|> or <|fim_middle|>
        let cleanedFim = AIInferenceEngine.cleanAndTrimContinuation(
            raw: " прогулки в парке<|fim_suffix|>ignored rest",
            context: "Сегодня ",
            wordBuffer: "",
            maxWords: 4
        )
        XCTAssertEqual(cleanedFim, " прогулки в парке")

        let cleanedFileSep = AIInferenceEngine.cleanAndTrimContinuation(
            raw: " отличная идея<|file_separator|>second file",
            context: "Это ",
            wordBuffer: "",
            maxWords: 4
        )
        XCTAssertEqual(cleanedFileSep, " отличная идея")
    }

    func testCurrentWordOnlyCompletionLengthMode() {
        // User typed "пров" and model generates "ерка всех тестов перед релизом"
        let resultMidWord = AIInferenceEngine.cleanAndTrimContinuation(
            raw: "ерка всех тестов",
            context: "Запущена пров",
            wordBuffer: "пров",
            maxWords: 1
        )
        // With maxWords == 1 ("Current word only"), only the current word is finished
        XCTAssertEqual(resultMidWord, "ерка")

        // User typed space, model generates "function, which returns value"
        let resultAfterSpace = AIInferenceEngine.cleanAndTrimContinuation(
            raw: "function, which returns value",
            context: "Call the ",
            wordBuffer: "",
            maxWords: 1
        )
        XCTAssertEqual(resultAfterSpace, "function")
    }

    func testSettingsManagerCurrentWordOnlyFlag() {
        let settings = SettingsManager.shared
        let orig = settings.aiMaxContinuationWords
        defer { settings.aiMaxContinuationWords = orig }

        settings.aiMaxContinuationWords = 1
        XCTAssertTrue(settings.isCurrentWordOnlyCompletion)

        settings.aiMaxContinuationWords = 3
        XCTAssertFalse(settings.isCurrentWordOnlyCompletion)
    }

    // MARK: - Microsoft Word Table & Complex Element Tests

    func testMicrosoftWordSharedCharacterRangeMapping() {
        // Word table cell text length = 20, document-relative caret = 1405, shared range = 1400..1420
        let shared = CFRange(location: 1400, length: 20)
        let selectedDocRelative = CFRange(location: 1407, length: 0)

        let mapped = AccessibilityService.mapToEffectiveRange(
            selectedRange: selectedDocRelative,
            sharedRange: shared,
            fullTextLength: 20
        )
        XCTAssertEqual(mapped.location, 7, "Caret location 1407 in shared range 1400 must map to local cell index 7")
        XCTAssertEqual(mapped.length, 0)

        // When caret is already local (location < shared.location)
        let selectedLocal = CFRange(location: 5, length: 0)
        let mappedLocal = AccessibilityService.mapToEffectiveRange(
            selectedRange: selectedLocal,
            sharedRange: shared,
            fullTextLength: 20
        )
        XCTAssertEqual(mappedLocal.location, 5, "Local caret index should be preserved")
    }

    func testMicrosoftWordMapToDocumentRange() {
        let shared = CFRange(location: 1400, length: 20)
        let localRange = CFRange(location: 7, length: 5)
        let docRange = AccessibilityService.mapToDocumentRange(localRange: localRange, sharedRange: shared)
        XCTAssertEqual(docRange.location, 1407)
        XCTAssertEqual(docRange.length, 5)

        let noSharedRange = AccessibilityService.mapToDocumentRange(localRange: localRange, sharedRange: nil)
        XCTAssertEqual(noSharedRange.location, 7)
        XCTAssertEqual(noSharedRange.length, 5)
    }

    func testWordTableCellRoleSupportedInGateAndFocusNode() {
        // AXCell must be accepted as an editable text input role in AutoCorrectionGate
        XCTAssertTrue(AutoCorrectionGate.allowsAutoCorrection(role: "AXCell", subrole: nil, bundleID: "com.microsoft.Word"))
        XCTAssertTrue(AutoCorrectionGate.allowsCompletions(role: "AXCell", subrole: nil, bundleID: "com.microsoft.Word"))

        // AXCell must be resolved as a valid leaf text node in resolveFocusedTextNode
        let cellNode = "word_table_cell"
        let resolved = AccessibilityService.resolveFocusedTextNode(
            root: "window",
            attributes: { node in
                if node == "window" { return (role: "AXWindow", subrole: nil, focused: true) }
                if node == "table" { return (role: "AXTable", subrole: nil, focused: true) }
                if node == "row" { return (role: "AXRow", subrole: nil, focused: true) }
                if node == cellNode { return (role: "AXCell", subrole: nil, focused: true) }
                return (role: nil, subrole: nil, focused: false)
            },
            focusedChild: { node in
                if node == "window" { return "table" }
                if node == "table" { return "row" }
                if node == "row" { return cellNode }
                return nil
            },
            children: { node in
                if node == "window" { return ["table"] }
                if node == "table" { return ["row"] }
                if node == "row" { return [cellNode] }
                return []
            }
        )
        XCTAssertEqual(resolved, cellNode)
    }

    func testCleanAndTrimContinuationStopsAtEotId() {
        let cleanedEot = AIInferenceEngine.cleanAndTrimContinuation(
            raw: " world<|eot_id|>extra text after turn",
            context: "Hello",
            wordBuffer: "",
            maxWords: 4
        )
        XCTAssertEqual(cleanedEot, " world")
    }

    func testSettingsManagerProFimEnabledDefault() {
        let settings = SettingsManager.shared
        XCTAssertTrue(settings.proFimEnabled, "proFimEnabled must default to true")
    }

    // MARK: - Stage 1 Base vs Instruct Prompt & Gemma 4 Stop Token Tests

    func testBaseModelContextPrefixIsEmptyByDefault() {
        let prefix = AIInferenceEngine.baseModelContextPrefix(
            context: "Привет, как твои ",
            instructions: nil,
            screenContext: nil,
            appName: "Telegram",
            windowTitle: nil,
            webDomain: nil,
            persona: nil,
            allowProfanity: false
        )
        XCTAssertEqual(prefix, "")
        XCTAssertFalse(prefix.contains("Стиль и правила"))
        XCTAssertFalse(prefix.contains("Без ненормативной лексики"))
    }

    func testBuildInstructPrefillMessagesAndAssembly() {
        let messages = AIInferenceEngine.buildInstructPrefillMessages(
            instructions: "Write concisely",
            screenContext: "Partner: How are you?",
            hasPendingQuestion: false,
            appName: "Slack",
            windowTitle: "#general",
            webDomain: nil,
            persona: nil,
            allowProfanity: false,
            isCyrillic: false,
            afterCaret: ""
        )
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].role, "user")
        XCTAssertTrue(messages[0].content.contains("Now, please complete the following text"))
        XCTAssertTrue(messages[0].content.contains("Active application: Slack."))
        XCTAssertTrue(messages[0].content.contains("Write concisely"))
        XCTAssertTrue(messages[0].content.contains("Partner: How are you?"))

        let gemmaRendered = "<start_of_turn>user\n\(messages[0].content)\n<end_of_turn>\n<start_of_turn>model\n"
        let gemmaAssembled = AIInferenceEngine.assembleInstructPrefillPrompt(
            renderedTemplate: gemmaRendered,
            rawPrompt: "I am doing"
        )
        XCTAssertEqual(gemmaAssembled, gemmaRendered + "I am doing")
        XCTAssertFalse(gemmaAssembled.contains("<think>"))

        let qwenRendered = "<|im_start|>user\n\(messages[0].content)<|im_end|>\n<|im_start|>assistant\n"
        let qwenAssembled = AIInferenceEngine.assembleInstructPrefillPrompt(
            renderedTemplate: qwenRendered,
            rawPrompt: "I am doing"
        )
        XCTAssertEqual(qwenAssembled, qwenRendered + "<think>\n\n</think>\nI am doing")
    }

    func testCleanAndTrimContinuationStopsAtGemma4TurnTags() {
        let cleanedTurnOpen = AIInferenceEngine.cleanAndTrimContinuation(
            raw: " очень хорошо<|turn>user",
            context: "Дела",
            wordBuffer: "",
            maxWords: 4
        )
        XCTAssertEqual(cleanedTurnOpen, " очень хорошо")

        let cleanedTurnClose = AIInferenceEngine.cleanAndTrimContinuation(
            raw: " скоро приеду<turn|>extra",
            context: "Я",
            wordBuffer: "",
            maxWords: 4
        )
        XCTAssertEqual(cleanedTurnClose, " скоро приеду")

        XCTAssertNil(AIInferenceEngine.cleanAndTrimContinuation(
            raw: "<|turn>model",
            context: "Привет ",
            wordBuffer: "",
            maxWords: 4
        ))
    }

    func testIsValidAfterStrippedSpace() {
        XCTAssertTrue(AIInferenceEngine.isValidAfterStrippedSpace(" друг", trailingSpaceStripped: true))
        XCTAssertTrue(AIInferenceEngine.isValidAfterStrippedSpace(", конечно", trailingSpaceStripped: true))
        XCTAssertFalse(AIInferenceEngine.isValidAfterStrippedSpace("ик", trailingSpaceStripped: true))
        XCTAssertFalse(AIInferenceEngine.isValidAfterStrippedSpace("", trailingSpaceStripped: true))
        XCTAssertTrue(AIInferenceEngine.isValidAfterStrippedSpace("ик", trailingSpaceStripped: false))
    }

    // MARK: - Stage 2 Token Healing & Clipboard Context Tests

    func testTokenHealedPromptMidWordAndBoundaries() {
        let midWord = AIInferenceEngine.tokenHealedPrompt(context: "Привет мир пр", wordBuffer: "пр")
        XCTAssertEqual(midWord.prompt, "Привет мир")
        XCTAssertEqual(midWord.requiredPrefix, " пр")

        let noBuffer = AIInferenceEngine.tokenHealedPrompt(context: "Привет пр", wordBuffer: "")
        XCTAssertEqual(noBuffer.prompt, "Привет пр")
        XCTAssertNil(noBuffer.requiredPrefix)

        let tooLong = AIInferenceEngine.tokenHealedPrompt(context: "Привет програм", wordBuffer: "програм")
        XCTAssertEqual(tooLong.prompt, "Привет програм")
        XCTAssertNil(tooLong.requiredPrefix)

        let noLeadingSpace = AIInferenceEngine.tokenHealedPrompt(context: "пр", wordBuffer: "пр")
        XCTAssertEqual(noLeadingSpace.prompt, "пр")
        XCTAssertNil(noLeadingSpace.requiredPrefix)
    }

    func testClipboardContextIncludedInPrompts() {
        let basePrefix = AIInferenceEngine.baseModelContextPrefix(
            context: "Привет, ",
            instructions: nil,
            screenContext: nil,
            clipboardContext: "Встреча в 15:00",
            appName: nil,
            windowTitle: nil,
            webDomain: nil
        )
        XCTAssertTrue(basePrefix.contains("Буфер обмена:\nВстреча в 15:00"))

        let instructMsgs = AIInferenceEngine.buildInstructPrefillMessages(
            instructions: nil,
            screenContext: nil,
            clipboardContext: "Copied meeting link",
            hasPendingQuestion: false,
            appName: nil,
            windowTitle: nil,
            webDomain: nil,
            persona: nil,
            allowProfanity: true,
            isCyrillic: false,
            afterCaret: ""
        )
        XCTAssertTrue(instructMsgs[0].content.contains("Recent clipboard:\nCopied meeting link"))
    }
}
