import XCTest
@testable import LangSwitcher

final class DictationMixedTextTests: XCTestCase {

    private var suiteName: String!
    private var testDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.dopishi.tests.dictationMixed.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        testDefaults = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - Vocabulary Replacement

    func testApplyVocabularyHandlesInternalCommaAndPreservesPunctuation() {
        let input = "например, там тини, эсэр, модели."
        let output = DictationMixedTextProcessor.applyVocabulary(input, entries: DictationVocabularyStore.builtInEntries)
        XCTAssertEqual(output, "например, там TinyASR, модели.")
    }

    func testApplyVocabularyHandlesUniversalAcronyms() {
        let entries = DictationVocabularyStore.builtInEntries(forLanguageCodes: ["ru", "en"])
        XCTAssertEqual(
            DictationMixedTextProcessor.applyVocabulary("доставка из ю эс эй и ю кей", entries: entries),
            "доставка из USA и UK"
        )
        XCTAssertEqual(
            DictationMixedTextProcessor.applyVocabulary("shipping from u s a and u k via tiny asr", entries: entries),
            "shipping from USA and UK via TinyASR"
        )
    }

    func testApplyVocabularyReplacesBuiltInTerms() {
        let input = "мы тестируем паракит, виспер и коре мл вместе со свифт юай на гитхаб и чат джипити"
        let output = DictationMixedTextProcessor.applyVocabulary(input, entries: DictationVocabularyStore.builtInEntries)
        XCTAssertEqual(output, "мы тестируем Parakeet, Whisper и CoreML вместе со SwiftUI на GitHub и ChatGPT")
    }

    func testApplyVocabularyRespectsLanguageScoping() {
        let enOnly = DictationVocabularyStore.builtInEntries(forLanguageCodes: ["en", "de"])
        // Universal spaced form works in EN/DE
        XCTAssertEqual(
            DictationMixedTextProcessor.applyVocabulary("we use core ml and tiny asr", entries: enOnly),
            "we use CoreML and TinyASR"
        )
        // RU-only variant is NOT loaded when only EN/DE are active
        XCTAssertEqual(
            DictationMixedTextProcessor.applyVocabulary("паракит", entries: enOnly),
            "паракит"
        )

        let ukOnly = DictationVocabularyStore.builtInEntries(forLanguageCodes: ["uk"])
        XCTAssertEqual(
            DictationMixedTextProcessor.applyVocabulary("тіні есер і ю ес ей", entries: ukOnly),
            "TinyASR і USA"
        )
    }

    func testApplyVocabularyRespectsWordBoundaries() {
        let input = "паракитовый висперный гитхабовский макосовский"
        let output = DictationMixedTextProcessor.applyVocabulary(input, entries: DictationVocabularyStore.builtInEntries)
        XCTAssertEqual(output, input)
    }

    func testApplyVocabularyMatchesUserEntryPhoneticallyAcrossScripts() {
        let userEntry = DictationTermEntry(replacement: "Supabase", spokenVariants: [])
        XCTAssertEqual(
            DictationMixedTextProcessor.applyVocabulary("мы подключили супабейс к проекту", entries: [userEntry]),
            "мы подключили Supabase к проекту"
        )
        // Also works with diacritics/Latin variants
        let cityEntry = DictationTermEntry(replacement: "München", spokenVariants: [])
        XCTAssertEqual(
            DictationMixedTextProcessor.applyVocabulary("trip to munchen tomorrow", entries: [cityEntry]),
            "trip to München tomorrow"
        )
    }

    func testApplyVocabularyUserEntryOverridesBuiltIn() {
        let userEntry = DictationTermEntry(replacement: "TinyASR-Pro", spokenVariants: ["тини эсэр"])
        let combined = [userEntry] + DictationVocabularyStore.builtInEntries
        let output = DictationMixedTextProcessor.applyVocabulary("проверим тини, эсэр", entries: combined)
        XCTAssertEqual(output, "проверим TinyASR-Pro")
    }

    // MARK: - Context Term Extraction (Cross-Script)

    func testExtractContextTermsPrioritizesTechTermsAndFiltersNoise() {
        let context = """
        Привет, посмотри https://example.com/a1b2c3d4e5
        В проекте есть TinyASR, USA, UK, CoreML, GPT-4o и Next.js.
        This is the file for your import struct func class.
        commit hash deadbeef1234
        """
        let terms = DictationMixedTextProcessor.extractContextTerms(from: context, limit: 15)
        XCTAssertTrue(terms.contains("TinyASR"))
        XCTAssertTrue(terms.contains("USA"))
        XCTAssertTrue(terms.contains("UK"))
        XCTAssertTrue(terms.contains("CoreML"))
        XCTAssertTrue(terms.contains("GPT-4o"))
        XCTAssertTrue(terms.contains("Next.js"))

        // Noise should be filtered out
        XCTAssertFalse(terms.contains("the"))
        XCTAssertFalse(terms.contains("for"))
        XCTAssertFalse(terms.contains("import"))
        XCTAssertFalse(terms.contains("struct"))
        XCTAssertFalse(terms.contains("example.com/a1b2c3d4e5"))
        XCTAssertFalse(terms.contains("deadbeef1234"))
    }

    // MARK: - Multilingual Phonetic Normalizer & Guard

    func testPhoneticNormalizerHandlesUkrainianAndDiacritics() {
        XCTAssertEqual(
            DictationPhoneticNormalizer.phoneticStream(for: "München"),
            DictationPhoneticNormalizer.phoneticStream(for: "munchen")
        )
        XCTAssertEqual(
            DictationPhoneticNormalizer.phoneticStream(for: "café"),
            DictationPhoneticNormalizer.phoneticStream(for: "cafe")
        )
        XCTAssertEqual(
            DictationPhoneticNormalizer.phoneticStream(for: "кіїв"),
            DictationPhoneticNormalizer.phoneticStream(for: "киев")
        )
    }

    func testGuardAcceptsCrossScriptAndDiacriticRestorationBothWays() {
        // Cyrillic -> Latin
        XCTAssertEqual(
            DictationPunctuationGuard.sanitize(original: "тини, эсэр", candidate: "TinyASR"),
            "TinyASR"
        )
        XCTAssertEqual(
            DictationPunctuationGuard.sanitize(
                original: "надо поработать над тини, эсэр и паракит",
                candidate: "Надо поработать над TinyASR и Parakeet."
            ),
            "Надо поработать над TinyASR и Parakeet."
        )
        // Latin -> Cyrillic (symmetric)
        XCTAssertEqual(
            DictationPunctuationGuard.sanitize(original: "privet aleksandr", candidate: "Привет, Александр."),
            "Привет, Александр."
        )
        // Within-Latin diacritic / acronym normalization
        XCTAssertEqual(
            DictationPunctuationGuard.sanitize(original: "tiny asr in munchen", candidate: "TinyASR in München."),
            "TinyASR in München."
        )
    }

    func testGuardRejectsFullTranslationAndHallucinations() {
        XCTAssertNil(
            DictationPunctuationGuard.sanitize(
                original: "привет как дела",
                candidate: "Hello, how are you?"
            )
        )
        XCTAssertNil(
            DictationPunctuationGuard.sanitize(
                original: "привет как дела",
                candidate: "У меня всё хорошо, спасибо!"
            )
        )
        XCTAssertNil(
            DictationPunctuationGuard.sanitize(
                original: "тини, эсэр",
                candidate: "Вот исправленный текст: TinyASR"
            )
        )
    }

    // MARK: - Vocabulary Store Persistence

    @MainActor
    func testVocabularyStoreAddMergeRemoveAndPersistence() {
        let store = DictationVocabularyStore(defaults: testDefaults, storageKey: "vocabTest")
        XCTAssertTrue(store.userEntries.isEmpty)
        XCTAssertFalse(store.canAdd(replacement: "a"))
        XCTAssertTrue(store.canAdd(replacement: "Supabase"))

        XCTAssertTrue(store.add(replacement: "Supabase", spokenVariants: ["супабейс"]))
        XCTAssertEqual(store.userEntries.count, 1)

        // Merging duplicate case-insensitive term adds new variant without creating duplicate entry
        XCTAssertTrue(store.add(replacement: "supabase", spokenVariants: ["супабейс", "сюпабейс"]))
        XCTAssertEqual(store.userEntries.count, 1)
        XCTAssertEqual(store.userEntries.first?.spokenVariants, ["супабейс", "сюпабейс"])

        // Reload from persisted defaults
        let reloaded = DictationVocabularyStore(defaults: testDefaults, storageKey: "vocabTest")
        XCTAssertEqual(reloaded.userEntries.count, 1)
        XCTAssertEqual(reloaded.userEntries.first?.replacement, "supabase")

        // User entries are always active regardless of language codes
        let activeDE = reloaded.activeEntries(forLanguageCodes: ["de"])
        XCTAssertEqual(activeDE.first?.replacement, "supabase")

        // Hint terms prioritize user terms, then context, then built-in
        let hints = reloaded.hintTerms(contextTerms: ["Next.js", "CoreML"], maxCount: 6)
        XCTAssertEqual(hints.first, "supabase")
        XCTAssertTrue(hints.contains("Next.js"))
        XCTAssertTrue(hints.contains("CoreML"))
        XCTAssertLessThanOrEqual(hints.count, 6)

        if let id = reloaded.userEntries.first?.id {
            reloaded.remove(id: id)
        }
        XCTAssertTrue(reloaded.userEntries.isEmpty)

        reloaded.add(replacement: "Redis", spokenVariants: ["редис"])
        reloaded.add(replacement: "Docker", spokenVariants: ["докер"])
        reloaded.removeAll()
        XCTAssertTrue(reloaded.userEntries.isEmpty)
    }

    // MARK: - AI Polish Prompt Builder (All Locales)

    func testBuildDictationPolishPromptIncludesHintsForRussianAndOtherLocales() {
        let (ruPrompt, ruStops) = AIInferenceEngine.buildDictationPolishPrompt(
            text: "надо проверить тини эсэр",
            localeID: "ru-RU",
            renderedChatTemplate: nil,
            restoreTerminology: true,
            vocabularyHints: ["USA", "UK", "TinyASR"]
        )
        XCTAssertTrue(ruPrompt.contains("USA"))
        XCTAssertTrue(ruPrompt.contains("UK"))
        XCTAssertTrue(ruPrompt.contains("TinyASR"))
        XCTAssertTrue(ruPrompt.contains("Термины контекста:"))
        XCTAssertTrue(ruStops.contains("\n"))

        let (dePrompt, deStops) = AIInferenceEngine.buildDictationPolishPrompt(
            text: "wir testen tiny asr in u k",
            localeID: "de-DE",
            renderedChatTemplate: nil,
            restoreTerminology: true,
            vocabularyHints: ["USA", "UK", "TinyASR"]
        )
        XCTAssertTrue(dePrompt.contains("USA"))
        XCTAssertTrue(dePrompt.contains("UK"))
        XCTAssertTrue(dePrompt.contains("TinyASR"))
        XCTAssertTrue(dePrompt.contains("Context terms:"))
        XCTAssertTrue(deStops.contains("\n"))
    }

    // MARK: - Text Formatter Integration

    func testFinalizeTranscriptAppliesVocabularyWithCapitalizationAndPeriod() {
        let formatted = DictationTextFormatter.finalizeTranscript(
            "тини, эсэр работает хорошо",
            isNewSentence: true,
            vocabularyEntries: DictationVocabularyStore.builtInEntries
        )
        XCTAssertEqual(formatted, "TinyASR работает хорошо.")
    }
}
