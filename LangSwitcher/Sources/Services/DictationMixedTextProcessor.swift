import Foundation

// MARK: - Dictation Term Entry

/// Maps a target written term (e.g. "TinyASR", "USA", "UK", "CoreML") to optional
/// spoken/ASR distortion variants (e.g. ["тини эсэр", "tiny asr"]).
struct DictationTermEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var replacement: String
    var spokenVariants: [String]

    init(id: UUID = UUID(), replacement: String, spokenVariants: [String] = []) {
        self.id = id
        self.replacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        var normalized: [String] = []
        for raw in spokenVariants {
            let trimmed = raw
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            normalized.append(trimmed)
        }
        self.spokenVariants = normalized
    }
}

// MARK: - Dictation Vocabulary Store

/// Stores universal built-in and user-defined terminology (acronyms, brands, names,
/// technical terms) for multilingual voice dictation.
@MainActor
final class DictationVocabularyStore: ObservableObject {

    static let shared = DictationVocabularyStore()

    static let defaultStorageKey = "dictationVocabularyEntries"
    static let maxUserEntries = 500

    @Published private(set) var userEntries: [DictationTermEntry] = []

    private let defaults: UserDefaults
    private let storageKey: String

    private struct BuiltInTerm {
        let replacement: String
        let universalVariants: [String]
        let languageVariants: [String: [String]]
    }

    /// Curated, unambiguous acronyms and tech/AI/macOS terms.
    /// `universalVariants` apply across all languages (e.g. spaced ASR forms).
    /// `languageVariants` apply only when the corresponding language is enabled or active.
    private nonisolated static let builtInTerms: [BuiltInTerm] = [
        // Universal acronyms / regions
        BuiltInTerm(
            replacement: "USA",
            universalVariants: ["u s a"],
            languageVariants: [
                "ru": ["ю эс эй", "юэсэй"],
                "uk": ["ю ес ей", "юесей"]
            ]
        ),
        BuiltInTerm(
            replacement: "UK",
            universalVariants: ["u k"],
            languageVariants: [
                "ru": ["ю кей", "ю-кей"],
                "uk": ["ю кей", "ю-кей"]
            ]
        ),
        BuiltInTerm(
            replacement: "EU",
            universalVariants: [],
            languageVariants: [
                "ru": ["и ю"],
                "uk": ["і ю"]
            ]
        ),
        // Speech / AI / tech terms
        BuiltInTerm(
            replacement: "TinyASR",
            universalVariants: ["tiny asr", "tiny a s r"],
            languageVariants: [
                "ru": ["тини эсэр", "тини аср", "тайни эсэр", "тайни аср", "тини эй эс ар", "тайни эй эс ар"],
                "uk": ["тіні есер", "тіні аср", "тайні есер", "тайні аср", "тіні ей ес ар"]
            ]
        ),
        BuiltInTerm(
            replacement: "Parakeet",
            universalVariants: [],
            languageVariants: [
                "ru": ["паракит", "паракет", "пэракит"],
                "uk": ["паракіт", "паракет"]
            ]
        ),
        BuiltInTerm(
            replacement: "Whisper",
            universalVariants: [],
            languageVariants: [
                "ru": ["виспер", "уиспер", "виспэр"],
                "uk": ["віспер", "уіспер"]
            ]
        ),
        BuiltInTerm(
            replacement: "CoreML",
            universalVariants: ["core ml", "core m l"],
            languageVariants: [
                "ru": ["коре мл", "кор мл", "кор эм эл", "коре эм эл"],
                "uk": ["коре мл", "кор мл", "кор ем ел"]
            ]
        ),
        BuiltInTerm(
            replacement: "SwiftUI",
            universalVariants: ["swift ui", "swift u i"],
            languageVariants: [
                "ru": ["свифт юай", "свифтьюай", "свифт ю ай"],
                "uk": ["свіфт юай", "свіфт ю ай"]
            ]
        ),
        BuiltInTerm(
            replacement: "Xcode",
            universalVariants: ["x code"],
            languageVariants: [
                "ru": ["икскод", "экскод", "экс код"],
                "uk": ["ікскод", "екскод", "екс код"]
            ]
        ),
        BuiltInTerm(
            replacement: "GitHub",
            universalVariants: ["git hub"],
            languageVariants: [
                "ru": ["гитхаб", "гит хаб"],
                "uk": ["гітхаб", "гіт хаб"]
            ]
        ),
        BuiltInTerm(
            replacement: "GitLab",
            universalVariants: ["git lab"],
            languageVariants: [
                "ru": ["гитлаб", "гит лаб"],
                "uk": ["гітлаб", "гіт лаб"]
            ]
        ),
        BuiltInTerm(
            replacement: "ChatGPT",
            universalVariants: ["chat gpt", "chat g p t"],
            languageVariants: [
                "ru": ["чат гпт", "чат джипити", "чатжпт", "чат джи пи ти"],
                "uk": ["чат гпт", "чат джипіті", "чатжпт"]
            ]
        ),
        BuiltInTerm(
            replacement: "OpenAI",
            universalVariants: ["open ai", "open a i"],
            languageVariants: [
                "ru": ["опен эй ай", "оупен эй ай", "опен ай"],
                "uk": ["опен ей ай", "оупен ей ай"]
            ]
        ),
        BuiltInTerm(
            replacement: "DeepSeek",
            universalVariants: ["deep seek"],
            languageVariants: [
                "ru": ["дипсик", "дип сик"],
                "uk": ["діпсік", "діп сік"]
            ]
        ),
        BuiltInTerm(
            replacement: "TypeScript",
            universalVariants: ["type script"],
            languageVariants: [
                "ru": ["тайпскрипт", "тайп скрипт"],
                "uk": ["тайпскрипт", "тайп скрипт"]
            ]
        ),
        BuiltInTerm(
            replacement: "JavaScript",
            universalVariants: ["java script"],
            languageVariants: [
                "ru": ["джаваскрипт", "джава скрипт"],
                "uk": ["джаваскрипт", "джава скрипт"]
            ]
        ),
        BuiltInTerm(
            replacement: "PostgreSQL",
            universalVariants: ["postgre sql", "postgres ql"],
            languageVariants: [
                "ru": ["постгрес кью эл", "постгрескьюэл"],
                "uk": ["постгрес кью ел", "постгрескьюел"]
            ]
        ),
        BuiltInTerm(
            replacement: "Kubernetes",
            universalVariants: [],
            languageVariants: [
                "ru": ["кубернетес", "кубернетис"],
                "uk": ["кубернетес", "кубернетіс"]
            ]
        ),
        BuiltInTerm(
            replacement: "macOS",
            universalVariants: ["mac os", "mac o s"],
            languageVariants: [
                "ru": ["макос", "мак ос", "мак оэс"],
                "uk": ["макос", "мак ос", "мак оес"]
            ]
        ),
        BuiltInTerm(
            replacement: "API",
            universalVariants: ["a p i"],
            languageVariants: ["ru": ["эй пи ай"], "uk": ["ей пі ай"]]
        ),
        BuiltInTerm(
            replacement: "ASR",
            universalVariants: ["a s r"],
            languageVariants: ["ru": ["эй эс ар"], "uk": ["ей ес ар"]]
        ),
        BuiltInTerm(
            replacement: "LLM",
            universalVariants: ["l l m"],
            languageVariants: ["ru": ["эл эл эм"], "uk": ["ел ел ем"]]
        ),
        BuiltInTerm(
            replacement: "SDK",
            universalVariants: ["s d k"],
            languageVariants: ["ru": ["эс ди кей"], "uk": ["ес ді кей"]]
        ),
        BuiltInTerm(
            replacement: "CLI",
            universalVariants: ["c l i"],
            languageVariants: ["ru": ["си эл ай"], "uk": ["сі ел ай"]]
        ),
        BuiltInTerm(
            replacement: "CI/CD",
            universalVariants: ["ci cd", "c i c d"],
            languageVariants: ["ru": ["си ай си ди"], "uk": ["сі ай сі ді"]]
        ),
        BuiltInTerm(
            replacement: "SQL",
            universalVariants: ["s q l"],
            languageVariants: ["ru": ["эс кью эл"], "uk": ["ес кью ел"]]
        ),
        BuiltInTerm(
            replacement: "HTML",
            universalVariants: ["h t m l"],
            languageVariants: ["ru": ["эйч ти эм эл"], "uk": ["ейч ті ем ел"]]
        ),
        BuiltInTerm(
            replacement: "CSS",
            universalVariants: ["c s s"],
            languageVariants: ["ru": ["си эс эс"], "uk": ["сі ес ес"]]
        ),
        BuiltInTerm(
            replacement: "URL",
            universalVariants: ["u r l"],
            languageVariants: ["ru": ["ю ар эл"], "uk": ["ю ар ел"]]
        ),
        BuiltInTerm(
            replacement: "MCP",
            universalVariants: ["m c p"],
            languageVariants: ["ru": ["эм си пи"], "uk": ["ем сі пі"]]
        ),
        BuiltInTerm(
            replacement: "MLX",
            universalVariants: ["m l x"],
            languageVariants: ["ru": ["эм эл икс"], "uk": ["ем ел ікс"]]
        ),
        BuiltInTerm(
            replacement: "GGUF",
            universalVariants: ["g g u f"],
            languageVariants: ["ru": ["джи джи ю эф"], "uk": ["джі джі ю еф"]]
        ),
        BuiltInTerm(
            replacement: "Qwen",
            universalVariants: [],
            languageVariants: ["ru": ["квен", "квэн"], "uk": ["квен"]]
        ),
        BuiltInTerm(
            replacement: "Gemma",
            universalVariants: [],
            languageVariants: ["ru": ["джемма"], "uk": ["джемма"]]
        )
    ]

    /// All built-in entries with variants across all supported languages (convenience for tests/fallbacks).
    nonisolated static let builtInEntries: [DictationTermEntry] = builtInTerms.map { term in
        let langVariants = term.languageVariants.keys.sorted().flatMap { term.languageVariants[$0] ?? [] }
        return DictationTermEntry(
            replacement: term.replacement,
            spokenVariants: term.universalVariants + langVariants
        )
    }

    /// Built-in entries scoped to the active/enabled language codes (e.g. `["en", "ru"]`).
    /// Universal variants are always included; language-specific variants are included only for active languages.
    nonisolated static func builtInEntries(forLanguageCodes languageCodes: [String]) -> [DictationTermEntry] {
        let normalizedCodes = Set(languageCodes.compactMap { code -> String? in
            let base = code.components(separatedBy: CharacterSet(charactersIn: "-_")).first?.lowercased() ?? ""
            guard !base.isEmpty else { return nil }
            return base == "ua" ? "uk" : base
        })

        return builtInTerms.compactMap { term in
            var variants = term.universalVariants
            if normalizedCodes.isEmpty {
                for key in term.languageVariants.keys.sorted() {
                    variants.append(contentsOf: term.languageVariants[key] ?? [])
                }
            } else {
                for code in normalizedCodes {
                    if let specific = term.languageVariants[code] {
                        variants.append(contentsOf: specific)
                    }
                }
            }
            guard !variants.isEmpty else { return nil }
            return DictationTermEntry(replacement: term.replacement, spokenVariants: variants)
        }
    }

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = DictationVocabularyStore.defaultStorageKey
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.userEntries = Self.loadEntries(from: defaults, key: storageKey)
    }

    /// Combined entries with user entries first (always active across all languages).
    var allEntries: [DictationTermEntry] {
        userEntries + Self.builtInEntries
    }

    /// Returns user entries (always active) followed by built-in entries scoped to `languageCodes`.
    func activeEntries(forLanguageCodes languageCodes: [String]) -> [DictationTermEntry] {
        userEntries + Self.builtInEntries(forLanguageCodes: languageCodes)
    }

    func canAdd(replacement: String) -> Bool {
        replacement.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
    }

    @discardableResult
    func add(replacement: String, spokenVariants: [String] = []) -> Bool {
        let entry = DictationTermEntry(replacement: replacement, spokenVariants: spokenVariants)
        guard entry.replacement.count >= 2 else { return false }

        if let existingIndex = userEntries.firstIndex(where: {
            $0.replacement.caseInsensitiveCompare(entry.replacement) == .orderedSame
        }) {
            var existing = userEntries[existingIndex]
            existing.replacement = entry.replacement
            var seen = Set(existing.spokenVariants.map { $0.lowercased() })
            for variant in entry.spokenVariants {
                if seen.insert(variant.lowercased()).inserted {
                    existing.spokenVariants.append(variant)
                }
            }
            userEntries[existingIndex] = existing
        } else {
            userEntries.insert(entry, at: 0)
            if userEntries.count > Self.maxUserEntries {
                userEntries.removeLast(userEntries.count - Self.maxUserEntries)
            }
        }
        persist()
        return true
    }

    func remove(id: UUID) {
        let before = userEntries.count
        userEntries.removeAll { $0.id == id }
        if userEntries.count != before {
            persist()
        }
    }

    func removeAll() {
        guard !userEntries.isEmpty else { return }
        userEntries.removeAll()
        persist()
    }

    /// Builds a deduplicated, prioritized list of hint terms for LLM polishing:
    /// user terms first, then screen/caret context terms, then universal built-in terms.
    func hintTerms(contextTerms: [String], maxCount: Int = 25) -> [String] {
        guard maxCount > 0 else { return [] }
        var seen = Set<String>()
        var result: [String] = []

        func appendTerm(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { return }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { return }
            result.append(trimmed)
        }

        for entry in userEntries {
            appendTerm(entry.replacement)
            if result.count >= maxCount { return result }
        }
        for term in contextTerms {
            appendTerm(term)
            if result.count >= maxCount { return result }
        }
        for term in Self.builtInTerms {
            appendTerm(term.replacement)
            if result.count >= maxCount { return result }
        }
        return result
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(userEntries) else { return }
        defaults.set(data, forKey: storageKey)
    }

    private static func loadEntries(from defaults: UserDefaults, key: String) -> [DictationTermEntry] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([DictationTermEntry].self, from: data) else {
            return []
        }
        return decoded
    }
}

// MARK: - Multilingual Phonetic Normalizer (Cross-Script Guard)

/// Converts Cyrillic (RU/UK/BE) and Latin (including DE/FR/ES/PL diacritics) into a coarse
/// phonetic representation so `DictationPunctuationGuard` can allow cross-script or acronym/term
/// restorations in ANY direction while rejecting unrelated rewrites or full-sentence translations.
enum DictationPhoneticNormalizer {

    static func phoneticStream(for text: String) -> [Character] {
        // Step 1: lowercase, transliterate Cyrillic and accented Latin to coarse ASCII phonetic form.
        var translit = ""
        translit.reserveCapacity(text.count)
        for ch in text.lowercased() {
            switch ch {
            // Cyrillic (RU, UK, BE)
            case "а": translit.append("a")
            case "б": translit.append("b")
            case "в": translit.append("v")
            case "г", "ґ": translit.append("g")
            case "д": translit.append("d")
            case "е", "ё", "э": translit.append("e")
            case "є": translit.append("ye")
            case "ж": translit.append("zh")
            case "з": translit.append("z")
            case "и", "і", "ы", "й": translit.append("i")
            case "ї": translit.append("yi")
            case "к": translit.append("k")
            case "л": translit.append("l")
            case "м": translit.append("m")
            case "н": translit.append("n")
            case "о": translit.append("o")
            case "п": translit.append("p")
            case "р": translit.append("r")
            case "с": translit.append("s")
            case "т": translit.append("t")
            case "у", "ў": translit.append("u")
            case "ф": translit.append("f")
            case "х": translit.append("h")
            case "ц": translit.append("ts")
            case "ч": translit.append("ch")
            case "ш", "щ": translit.append("sh")
            case "ъ", "ь": break
            case "ю": translit.append("yu")
            case "я": translit.append("ya")
            // European Latin diacritics (DE, FR, ES, PL, etc.)
            case "à", "á", "â", "ã", "ä", "å", "ą", "æ": translit.append("a")
            case "è", "é", "ê", "ë", "ę": translit.append("e")
            case "ì", "í", "î", "ï": translit.append("i")
            case "ò", "ó", "ô", "õ", "ö", "ø", "œ": translit.append("o")
            case "ù", "ú", "û", "ü": translit.append("u")
            case "ý", "ÿ": translit.append("i")
            case "ß": translit.append("s")
            case "ç", "ć": translit.append("s")
            case "č": translit.append("ch")
            case "ñ", "ń": translit.append("n")
            case "ł": translit.append("l")
            case "ś", "š": translit.append("sh")
            case "ź", "ż", "ž": translit.append("zh")
            default:
                // Strip remaining combining diacritical marks after decomposition if any
                if ch.isASCII && (ch.isLetter || ch.isNumber) {
                    translit.append(ch)
                }
            }
        }

        // Step 2: normalize common Latin phonetic digraphs and equivalents.
        let chars = Array(translit)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            if c == "p" && next == "h" {
                appendCollapsed("f", to: &out); i += 2; continue
            }
            if c == "c" && next == "k" {
                appendCollapsed("k", to: &out); i += 2; continue
            }
            if c == "q" && next == "u" {
                appendCollapsed("k", to: &out)
                appendCollapsed("v", to: &out)
                i += 2; continue
            }
            if c == "t" && next == "h" {
                appendCollapsed("t", to: &out); i += 2; continue
            }
            if c == "w" && next == "h" {
                appendCollapsed("v", to: &out); i += 2; continue
            }
            if (c == "e" && (next == "e" || next == "a")) || (c == "i" && next == "e") {
                appendCollapsed("i", to: &out); i += 2; continue
            }
            if c == "o" && next == "o" {
                appendCollapsed("u", to: &out); i += 2; continue
            }

            switch c {
            case "c":
                if let next, next == "e" || next == "i" || next == "y" {
                    appendCollapsed("s", to: &out)
                } else {
                    appendCollapsed("k", to: &out)
                }
            case "w":
                appendCollapsed("v", to: &out)
            case "y":
                appendCollapsed("i", to: &out)
            case "x":
                appendCollapsed("k", to: &out)
                appendCollapsed("s", to: &out)
            case "q":
                appendCollapsed("k", to: &out)
            default:
                appendCollapsed(c, to: &out)
            }
            i += 1
        }
        return out
    }

    static func consonantSkeleton(for phonetic: [Character]) -> [Character] {
        var result: [Character] = []
        result.reserveCapacity(phonetic.count)
        for ch in phonetic where ch != "a" && ch != "e" && ch != "i" && ch != "o" && ch != "u" && ch != "y" {
            appendCollapsed(ch, to: &result)
        }
        return result
    }

    /// True if `original` and `candidate` differ in script composition (in ANY direction:
    /// Cyrillic -> Latin, Latin -> Cyrillic, or diacritics/ASCII).
    static func changesScriptComposition(original: String, candidate: String) -> Bool {
        let origCounts = scriptCounts(in: original)
        let candCounts = scriptCounts(in: candidate)
        return origCounts.latin != candCounts.latin || origCounts.cyrillic != candCounts.cyrillic
    }

    /// True if `original` and `candidate` are phonetically consistent enough to be the same
    /// utterance with restored terms, acronyms, brands, or names (never a full translation).
    static func isPhoneticallyConsistent(original: String, candidate: String) -> Bool {
        let origPhonetic = phoneticStream(for: original)
        let candPhonetic = phoneticStream(for: candidate)
        guard !origPhonetic.isEmpty, !candPhonetic.isEmpty else { return false }

        let lengthRatio = Double(candPhonetic.count) / Double(origPhonetic.count)
        guard lengthRatio >= 0.62 && lengthRatio <= 1.38 else { return false }

        let phoneticDice = bigramDiceSimilarity(origPhonetic, candPhonetic)
        if phoneticDice >= 0.65 {
            return true
        }

        let origCons = consonantSkeleton(for: origPhonetic)
        let candCons = consonantSkeleton(for: candPhonetic)
        let consonantDice: Double
        if origCons.count >= 3 && candCons.count >= 3 {
            consonantDice = bigramDiceSimilarity(origCons, candCons)
        } else {
            consonantDice = (origCons == candCons || isSingleEditApart(origCons, candCons)) ? 1.0 : 0.0
        }

        return phoneticDice >= 0.48 && consonantDice >= 0.72
    }

    static func bigramDiceSimilarity(_ a: [Character], _ b: [Character]) -> Double {
        guard a.count >= 2, b.count >= 2 else {
            return a == b ? 1.0 : 0.0
        }
        var countsA: [String: Int] = [:]
        countsA.reserveCapacity(a.count)
        for i in 0..<(a.count - 1) {
            let key = String([a[i], a[i + 1]])
            countsA[key, default: 0] += 1
        }
        var intersection = 0
        for i in 0..<(b.count - 1) {
            let key = String([b[i], b[i + 1]])
            if let remaining = countsA[key], remaining > 0 {
                intersection += 1
                countsA[key] = remaining - 1
            }
        }
        return (2.0 * Double(intersection)) / Double((a.count - 1) + (b.count - 1))
    }

    private static func appendCollapsed(_ ch: Character, to array: inout [Character]) {
        if array.last != ch {
            array.append(ch)
        }
    }

    private static func scriptCounts(in text: String) -> (latin: Int, cyrillic: Int) {
        var latin = 0
        var cyrillic = 0
        for scalar in text.unicodeScalars {
            if (0x0400...0x052F).contains(scalar.value) {
                cyrillic += 1
            } else if (0x0041...0x005A).contains(scalar.value) ||
                        (0x0061...0x007A).contains(scalar.value) ||
                        (0x00C0...0x024F).contains(scalar.value) {
                latin += 1
            }
        }
        return (latin, cyrillic)
    }

    private static func isSingleEditApart(_ a: [Character], _ b: [Character]) -> Bool {
        if abs(a.count - b.count) > 1 { return false }
        var i = 0
        var j = 0
        var edits = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] {
                i += 1
                j += 1
            } else {
                edits += 1
                if edits > 1 { return false }
                if a.count > b.count {
                    i += 1
                } else if b.count > a.count {
                    j += 1
                } else {
                    i += 1
                    j += 1
                }
            }
        }
        if i < a.count || j < b.count {
            edits += 1
        }
        return edits <= 1
    }
}

// MARK: - Mixed Text Processor

/// Deterministic vocabulary replacement and cross-script context term extraction
/// for multilingual voice dictation.
enum DictationMixedTextProcessor {

    private static let englishStopwords: Set<String> = [
        "the", "and", "for", "with", "this", "that", "from", "have", "your",
        "will", "are", "not", "but", "you", "all", "can", "was", "one", "our",
        "out", "file", "line", "text", "true", "false", "null", "void", "return",
        "import", "func", "var", "let", "class", "struct", "enum", "private",
        "public", "static", "const", "function"
    ]

    /// Applies explicit spoken-variant replacements (longest match first, user entries take precedence)
    /// and automatic single-word phonetic matching across scripts for user entries without explicit variants.
    static func applyVocabulary(
        _ text: String,
        entries: [DictationTermEntry]
    ) -> String {
        guard !text.isEmpty, !entries.isEmpty else { return text }

        var seenVariants = Set<String>()
        var pairs: [(variant: String, replacement: String)] = []
        for entry in entries {
            guard !entry.replacement.isEmpty else { continue }
            for variant in entry.spokenVariants {
                let normalizedKey = variant
                    .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                guard !normalizedKey.isEmpty, seenVariants.insert(normalizedKey).inserted else { continue }
                pairs.append((variant: normalizedKey, replacement: entry.replacement))
            }
        }

        // Longest variant first so multi-word phrases win over shorter sub-phrases.
        pairs.sort { $0.variant.count > $1.variant.count }

        var result = text
        for pair in pairs {
            let escapedWords = pair.variant
                .split(separator: " ")
                .map { NSRegularExpression.escapedPattern(for: String($0)) }
            guard !escapedWords.isEmpty else { continue }
            let corePattern = escapedWords.joined(separator: "[\\s,;\\-–—]+")
            let pattern = "(?<![\\p{L}\\p{N}])\(corePattern)(?![\\p{L}\\p{N}])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let nsRange = NSRange(result.startIndex..., in: result)
            let safeTemplate = NSRegularExpression.escapedTemplate(for: pair.replacement)
            result = regex.stringByReplacingMatches(in: result, options: [], range: nsRange, withTemplate: safeTemplate)
        }

        // Script-agnostic phonetic fallback for entries without explicit spoken variants.
        let phoneticEntries: [(replacement: String, lower: String, phonetic: [Character], consonants: [Character])] = entries.compactMap { entry in
            guard entry.spokenVariants.isEmpty else { return nil }
            let rep = entry.replacement
            guard rep.count >= 4, rep.contains(where: { $0.isLetter }) else { return nil }
            // Single-word entries only for phonetic token replacement.
            guard !rep.contains(where: { $0.isWhitespace }) else { return nil }
            let phon = DictationPhoneticNormalizer.phoneticStream(for: rep)
            let cons = DictationPhoneticNormalizer.consonantSkeleton(for: phon)
            guard !phon.isEmpty, cons.count >= 2 else { return nil }
            return (rep, rep.lowercased(), phon, cons)
        }

        if !phoneticEntries.isEmpty,
           let tokenRegex = try? NSRegularExpression(pattern: "[\\p{L}]{4,}", options: []) {
            let nsString = result as NSString
            let matches = tokenRegex.matches(in: result, options: [], range: NSRange(location: 0, length: nsString.length))
            if !matches.isEmpty {
                var mutable = result
                for match in matches.reversed() {
                    guard let range = Range(match.range, in: mutable) else { continue }
                    let token = String(mutable[range])
                    let tokenLower = token.lowercased()
                    // Skip if already exactly the target word (ignoring case)
                    if phoneticEntries.contains(where: { $0.lower == tokenLower }) {
                        continue
                    }
                    let tokenPhon = DictationPhoneticNormalizer.phoneticStream(for: token)
                    let tokenCons = DictationPhoneticNormalizer.consonantSkeleton(for: tokenPhon)
                    guard !tokenPhon.isEmpty, !tokenCons.isEmpty else { continue }

                    var bestReplacement: String?
                    var bestScore = 0.0
                    for candidate in phoneticEntries where candidate.consonants == tokenCons {
                        let dice = DictationPhoneticNormalizer.bigramDiceSimilarity(tokenPhon, candidate.phonetic)
                        let threshold = tokenCons.count >= 4 ? 0.50 : 0.68
                        if dice >= threshold && dice > bestScore {
                            bestScore = dice
                            bestReplacement = candidate.replacement
                        }
                    }
                    if let replacement = bestReplacement {
                        mutable.replaceSubrange(range, with: replacement)
                    }
                }
                result = mutable
            }
        }

        return result
    }

    /// Extracts high-signal technical terms, acronyms, CamelCase identifiers, and brand names
    /// from screen or caret context across any script.
    static func extractContextTerms(from text: String?, limit: Int = 20) -> [String] {
        guard let text, !text.isEmpty, limit > 0 else { return [] }
        guard let regex = try? NSRegularExpression(pattern: "[\\p{L}][\\p{L}\\p{N}._+\\-/]{1,32}", options: []) else {
            return []
        }

        let nsString = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsString.length))

        var seen = Set<String>()
        var prioritized: [String] = []
        var secondary: [String] = []

        for match in matches {
            let nsRange = match.range
            if nsRange.location >= 3 {
                let prefix = nsString.substring(with: NSRange(location: nsRange.location - 3, length: 3))
                if prefix == "://" { continue }
            }

            var token = nsString.substring(with: nsRange)
            while let last = token.last, [".", ",", ":", ";", "-", "/", "+"].contains(last) {
                token.removeLast()
            }
            guard token.count >= 2 else { continue }

            let lower = token.lowercased()
            if lower.hasPrefix("http") || lower.hasPrefix("www.") || token.contains("://") {
                continue
            }
            if englishStopwords.contains(lower) {
                continue
            }
            if isLikelyHexHash(token) {
                continue
            }
            guard seen.insert(lower).inserted else { continue }

            if isHighSignalTerm(token) {
                prioritized.append(token)
            } else if token.count >= 3 && token.unicodeScalars.allSatisfy({
                (0x0041...0x005A).contains($0.value) ||
                (0x0061...0x007A).contains($0.value) ||
                (0x00C0...0x024F).contains($0.value)
            }) {
                // Keep Latin words only as low-priority fallback so ordinary Cyrillic prose doesn't fill hints.
                secondary.append(token)
            }
        }

        let combined = prioritized + secondary
        return Array(combined.prefix(limit))
    }

    private static func isHighSignalTerm(_ token: String) -> Bool {
        let hasUpper = token.contains { $0.isUppercase }
        let hasLower = token.contains { $0.isLowercase }
        let hasDigitOrSymbol = token.contains { $0.isNumber || $0 == "." || $0 == "/" || $0 == "_" || $0 == "+" || $0 == "-" }
        let isAcronym = token.count >= 2 && token.count <= 6 && token.allSatisfy { $0.isUppercase }
        let isCamelCase = hasUpper && hasLower && token.dropFirst().contains { $0.isUppercase }
        return isCamelCase || isAcronym || hasDigitOrSymbol
    }

    private static func isLikelyHexHash(_ token: String) -> Bool {
        guard token.count >= 7 else { return false }
        let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        let isAllHex = token.unicodeScalars.allSatisfy { hexChars.contains($0) }
        let hasDigit = token.contains { $0.isNumber }
        return isAllHex && hasDigit
    }
}
