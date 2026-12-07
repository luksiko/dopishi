import Foundation
import AppKit
import CryptoKit

extension HTTPURLResponse {
    /// True when the response payload was not transparently compressed (e.g. gzip/br/deflate).
    nonisolated var isIdentityContentEncoding: Bool {
        let encoding = value(forHTTPHeaderField: "Content-Encoding")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return encoding.isEmpty || encoding == "identity"
    }
}

// MARK: - Downloadable Dictionary Model

struct DownloadableDictionary: Identifiable, Equatable {
    let id: String              // e.g. "tg", "kk"
    let languageCode: String    // base language code
    let displayName: String     // e.g. "Таҷикӣ (Tajik)"
    let affURL: URL
    let dicURL: URL
    let affFileName: String
    let dicFileName: String
    let approximateSizeMB: Double
    let affSHA256: String?
    let dicSHA256: String?

    init(
        id: String,
        languageCode: String,
        displayName: String,
        affURL: URL,
        dicURL: URL,
        affFileName: String,
        dicFileName: String,
        approximateSizeMB: Double,
        affSHA256: String? = nil,
        dicSHA256: String? = nil
    ) {
        self.id = id
        self.languageCode = languageCode
        self.displayName = displayName
        self.affURL = affURL
        self.dicURL = dicURL
        self.affFileName = affFileName
        self.dicFileName = dicFileName
        self.approximateSizeMB = approximateSizeMB
        self.affSHA256 = affSHA256
        self.dicSHA256 = dicSHA256
    }
}

// MARK: - Dictionary Status

enum DictionaryStatus: Equatable {
    case systemProvided
    case installed(files: [String])
    case availableForDownload(DownloadableDictionary)
    case unsupported
}

// MARK: - Download State

enum DictionaryDownloadState: Equatable {
    case idle
    case downloading(progress: Double)
    case completed
    case failed(error: String)
}

// MARK: - Custom Dictionary Store
// Loads and manages in-memory wordsets from ~/Library/Spelling/*.dic files.
// Used by SpellCheckService, LanguageWordlists, and AutocompletionEngine to provide
// accurate verification and suggestions for languages not natively supported by macOS AppleSpell.

final class CustomDictionaryStore {
    static let shared = CustomDictionaryStore()

    private let queue = DispatchQueue(label: "com.dopishi.customdictionary", attributes: .concurrent)
    private var loadedWords: [String: Set<String>] = [:]
    private var loadedPrefixes: [String: [String]] = [:]

    private init() {
        loadAllInstalledDictionaries()
    }

    /// Scan ~/Library/Spelling for installed .dic files and load them
    func loadAllInstalledDictionaries() {
        let spellingDir = DictionaryDownloadManager.spellingDirectoryURL
        guard let files = try? FileManager.default.contentsOfDirectory(at: spellingDir, includingPropertiesForKeys: nil) else { return }

        for file in files where file.pathExtension.lowercased() == "dic" {
            let baseName = file.deletingPathExtension().lastPathComponent
            let lang = baseName.components(separatedBy: CharacterSet(charactersIn: "-_")).first?.lowercased() ?? baseName.lowercased()
            // Do not override core macOS native dictionary languages
            if !["en", "ru", "uk", "de", "fr", "es"].contains(lang) {
                loadDictionary(at: file, forLanguage: lang)
            }
        }
    }

    /// Parse a Hunspell .dic file and store words
    func loadDictionary(at url: URL, forLanguage lang: String) {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            NSLog("[LangSwitcher] CustomDictionaryStore: failed to read %@", url.path)
            return
        }

        var words = Set<String>()
        var wordList: [String] = []

        content.enumerateLines { line, _ in
            let word = line.split(separator: "/").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            if !word.isEmpty && !word.allSatisfy({ $0.isNumber }) {
                let lower = word.lowercased()
                words.insert(lower)
                wordList.append(lower)
            }
        }

        queue.async(flags: .barrier) {
            self.loadedWords[lang] = words
            self.loadedPrefixes[lang] = wordList.sorted()
        }

        NSLog("[LangSwitcher] CustomDictionaryStore: loaded %d words for '%@' from %@", words.count, lang, url.lastPathComponent)
    }

    /// Check if in-memory dictionary words are loaded for a language
    func hasDictionary(for language: String) -> Bool {
        let lang = language.lowercased()
        return queue.sync {
            guard let set = loadedWords[lang] else { return false }
            return !set.isEmpty
        }
    }

    /// Validate whether a word belongs to the language dictionary (with inflection suffix handling)
    func isValidWord(_ word: String, language: String) -> Bool {
        let lang = language.lowercased()
        let lower = word.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return false }

        return queue.sync {
            guard let set = loadedWords[lang] else { return false }
            if set.contains(lower) { return true }

            // Inflection suffix rules for languages lacking built-in AppleSpell
            switch lang {
            case "tg":
                // Tajik noun/verb suffixes (-ҳо, -ӣ, -ро, -он, -ам, -ат, -аш, -а, -е, -ем, -ед, -анд)
                let suffixes = ["ҳо", "ӣ", "ро", "он", "ам", "ат", "аш", "а", "е", "ем", "ед", "анд", "гон", "ён", "вон"]
                for sfx in suffixes where lower.hasSuffix(sfx) && lower.count > sfx.count + 2 {
                    let stem = String(lower.dropLast(sfx.count))
                    if set.contains(stem) { return true }
                }
            case "kk":
                // Kazakh agglutinative suffixes (plural, case, possessive)
                let suffixes = ["лар", "лер", "дар", "дер", "тар", "тер", "дың", "дің", "ның", "нің", "ты", "ті", "ды", "ді", "ға", "ге", "қа", "ке", "да", "де", "та", "те", "нан", "нен", "дан", "ден", "тан", "тен"]
                for sfx in suffixes where lower.hasSuffix(sfx) && lower.count > sfx.count + 2 {
                    let stem = String(lower.dropLast(sfx.count))
                    if set.contains(stem) { return true }
                }
            case "be":
                // Belarusian common endings
                let suffixes = ["аў", "яў", "ей", "ам", "ям", "амі", "ямі", "ах", "ях", "ы", "і", "е", "у", "ю", "а", "я"]
                for sfx in suffixes where lower.hasSuffix(sfx) && lower.count > sfx.count + 2 {
                    let stem = String(lower.dropLast(sfx.count))
                    if set.contains(stem) { return true }
                }
            default:
                break
            }

            return false
        }
    }

    /// Retrieve all words for script union / veto checks
    func allWords(for language: String) -> Set<String> {
        let lang = language.lowercased()
        return queue.sync {
            return loadedWords[lang] ?? []
        }
    }

    /// Autocompletion candidates matching given prefix
    func candidateCompletions(prefix: String, language: String, limit: Int = 5) -> [String] {
        let lang = language.lowercased()
        let lower = prefix.lowercased()
        guard !lower.isEmpty else { return [] }

        return queue.sync {
            guard let list = loadedPrefixes[lang] else { return [] }
            var results: [String] = []
            for w in list {
                if w.hasPrefix(lower) && w != lower {
                    results.append(w)
                    if results.count >= limit { break }
                }
            }
            return results
        }
    }
}

// MARK: - Dictionary Download Manager
// Downloads, places, and manages Hunspell dictionaries in ~/Library/Spelling/.

@MainActor
final class DictionaryDownloadManager: ObservableObject {
    static let shared = DictionaryDownloadManager()

    @Published var downloadStates: [String: DictionaryDownloadState] = [:]
    @Published var refreshCounter: Int = 0

    /// Known downloadable Hunspell dictionaries catalog
    static let catalog: [String: DownloadableDictionary] = [
        "tg": DownloadableDictionary(
            id: "tg",
            languageCode: "tg",
            displayName: "Таҷикӣ (Tajik)",
            affURL: URL(string: "https://raw.githubusercontent.com/karl-sjogren/hunspell_dictionaries/master/tg_TG.aff")!,
            dicURL: URL(string: "https://raw.githubusercontent.com/karl-sjogren/hunspell_dictionaries/master/tg_TG.dic")!,
            affFileName: "tg_TG.aff",
            dicFileName: "tg_TG.dic",
            approximateSizeMB: 1.7
        ),
        "kk": DownloadableDictionary(
            id: "kk",
            languageCode: "kk",
            displayName: "Қазақша (Kazakh)",
            affURL: URL(string: "https://raw.githubusercontent.com/kergalym/myspell-kk/master/kk_KZ.aff")!,
            dicURL: URL(string: "https://raw.githubusercontent.com/kergalym/myspell-kk/master/kk_KZ.dic")!,
            affFileName: "kk_KZ.aff",
            dicFileName: "kk_KZ.dic",
            approximateSizeMB: 1.5
        ),
        "be": DownloadableDictionary(
            id: "be",
            languageCode: "be",
            displayName: "Беларуская (Belarusian)",
            affURL: URL(string: "https://raw.githubusercontent.com/LibreOffice/dictionaries/master/be_BY/be-official.aff")!,
            dicURL: URL(string: "https://raw.githubusercontent.com/LibreOffice/dictionaries/master/be_BY/be-official.dic")!,
            affFileName: "be_BY.aff",
            dicFileName: "be_BY.dic",
            approximateSizeMB: 3.2
        ),
        "hy": DownloadableDictionary(
            id: "hy",
            languageCode: "hy",
            displayName: "Հայերեն (Armenian)",
            affURL: URL(string: "https://raw.githubusercontent.com/karl-sjogren/hunspell_dictionaries/master/hy.aff")!,
            dicURL: URL(string: "https://raw.githubusercontent.com/karl-sjogren/hunspell_dictionaries/master/hy.dic")!,
            affFileName: "hy.aff",
            dicFileName: "hy.dic",
            approximateSizeMB: 1.2
        )
    ]

    /// macOS user spelling directory
    nonisolated static var spellingDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Spelling", isDirectory: true)
    }

    private init() {}

    /// Determine dictionary status for a given language code
    func status(for languageCode: String) -> DictionaryStatus {
        _ = refreshCounter
        let code = languageCode.lowercased()

        // 1. Is it supported by macOS built-in NSSpellChecker?
        if isSystemSupported(code) {
            return .systemProvided
        }

        // 2. Is it installed in ~/Library/Spelling/?
        let installedFiles = findInstalledFiles(for: code)
        if !installedFiles.isEmpty {
            return .installed(files: installedFiles)
        }

        // 3. Is there a catalog entry available to download?
        if let dict = Self.catalog[code] {
            return .availableForDownload(dict)
        }

        return .unsupported
    }

    /// Check if NSSpellChecker has built-in support for the language
    func isSystemSupported(_ code: String) -> Bool {
        let available = NSSpellChecker.shared.availableLanguages
        return available.contains { lang in
            let lower = lang.lowercased()
            return lower == code || lower.hasPrefix("\(code)_") || lower.hasPrefix("\(code)-")
        }
    }

    /// Look for .dic/.aff files matching this language code in ~/Library/Spelling/
    /// Requires at least one .dic file so an orphaned .aff from a partial download never reports `.installed`.
    func findInstalledFiles(for code: String, in dir: URL = DictionaryDownloadManager.spellingDirectoryURL) -> [String] {
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return []
        }

        let matches = contents.filter { file in
            let lower = file.lowercased()
            guard lower.hasSuffix(".dic") || lower.hasSuffix(".aff") else { return false }
            let base = file.components(separatedBy: ".").first?.lowercased() ?? ""
            return base == code || base.hasPrefix("\(code)_") || base.hasPrefix("\(code)-")
        }
        guard matches.contains(where: { $0.lowercased().hasSuffix(".dic") }) else {
            return []
        }
        return matches
    }

    nonisolated static func isValidDownloadedDictionaryData(_ data: Data) -> Bool {
        let maxBytes = 50 * 1024 * 1024
        guard !data.isEmpty, data.count <= maxBytes else { return false }
        let prefix = String(decoding: data.prefix(256), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html") {
            return false
        }
        return true
    }

    nonisolated static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func verifyDownloadedData(
        _ data: Data,
        response: HTTPURLResponse?,
        expectedSHA256: String?
    ) -> Bool {
        guard isValidDownloadedDictionaryData(data) else { return false }
        // URLSession transparently decompresses gzip/br responses while expectedContentLength remains wire size.
        if let response, response.isIdentityContentEncoding, response.expectedContentLength > 0 {
            guard Int64(data.count) == response.expectedContentLength else { return false }
        }
        if let expectedSHA256 = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !expectedSHA256.isEmpty {
            guard sha256Hex(of: data) == expectedSHA256 else { return false }
        }
        return true
    }

    /// Download dictionary files asynchronously and install into ~/Library/Spelling/
    func downloadDictionary(for dict: DownloadableDictionary) async {
        let code = dict.languageCode
        downloadStates[code] = .downloading(progress: 0.1)

        do {
            let spellingDir = Self.spellingDirectoryURL
            try FileManager.default.createDirectory(at: spellingDir, withIntermediateDirectories: true)

            // Download both .aff and .dic before writing either to disk
            downloadStates[code] = .downloading(progress: 0.25)
            let (affData, affResp) = try await URLSession.shared.data(from: dict.affURL)
            let affHTTP = affResp as? HTTPURLResponse
            guard affHTTP?.statusCode == 200,
                  Self.verifyDownloadedData(affData, response: affHTTP, expectedSHA256: dict.affSHA256) else {
                throw NSError(domain: "DictionaryDownloadManager", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to download affix file"])
            }

            downloadStates[code] = .downloading(progress: 0.6)
            let (dicData, dicResp) = try await URLSession.shared.data(from: dict.dicURL)
            let dicHTTP = dicResp as? HTTPURLResponse
            guard dicHTTP?.statusCode == 200,
                  Self.verifyDownloadedData(dicData, response: dicHTTP, expectedSHA256: dict.dicSHA256) else {
                throw NSError(domain: "DictionaryDownloadManager", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to download dictionary file"])
            }

            let affTarget = spellingDir.appendingPathComponent(dict.affFileName)
            let dicTarget = spellingDir.appendingPathComponent(dict.dicFileName)
            try affData.write(to: affTarget, options: .atomic)
            do {
                try dicData.write(to: dicTarget, options: .atomic)
            } catch {
                try? FileManager.default.removeItem(at: affTarget)
                throw error
            }

            // Special compatibility alias for Tajik: write both tg_TG and tg_TJ
            if code == "tg" {
                let tjAff = spellingDir.appendingPathComponent("tg_TJ.aff")
                let tjDic = spellingDir.appendingPathComponent("tg_TJ.dic")
                try? affData.write(to: tjAff, options: .atomic)
                try? dicData.write(to: tjDic, options: .atomic)
            }

            // Load multi-MB .dic off @MainActor so UI never stalls
            await Task.detached(priority: .userInitiated) {
                CustomDictionaryStore.shared.loadDictionary(at: dicTarget, forLanguage: code)
            }.value

            downloadStates[code] = .completed
            refreshCounter += 1
            NSLog("[LangSwitcher] Successfully installed dictionary for '%@' into %@", code, spellingDir.path)
        } catch {
            NSLog("[LangSwitcher] Dictionary download failed for '%@': %@", code, error.localizedDescription)
            downloadStates[code] = .failed(error: error.localizedDescription)
        }
    }

    /// Open ~/Library/Spelling in Finder
    func openSpellingDirectory() {
        let url = Self.spellingDirectoryURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
    }
}
