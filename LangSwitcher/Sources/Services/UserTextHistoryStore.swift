import Foundation
import SQLite3
import ApplicationServices

// MARK: - User Text Snippet Model

struct UserTextSnippet: Identifiable, Equatable {
    let id: Int64
    let timestamp: Date
    let bundleID: String
    let text: String
    let wordCount: Int
    let language: String
    let domain: String?

    init(
        id: Int64,
        timestamp: Date,
        bundleID: String,
        text: String,
        wordCount: Int,
        language: String,
        domain: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.bundleID = bundleID
        self.text = text
        self.wordCount = wordCount
        self.language = language
        self.domain = domain
    }
}

// MARK: - User Text History Store
// Privately records confirmed sentences and phrases typed by the user.
// Personalizes AI continuation models and feeds offline vocabulary learning.
// Data is stored purely locally in SQLite and never transmitted over the network.

@MainActor
final class UserTextHistoryStore: ObservableObject {
    
    static let shared = UserTextHistoryStore()
    
    @Published private(set) var totalSnippetCount: Int = 0
    
    static let maxHistorySnippets = 5000
    private var db: OpaquePointer?
    private static let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    
    init(databasePath: String? = nil) {
        openDatabase(at: databasePath ?? Self.defaultDatabasePath)
        createTableIfNeeded()
        updateSnippetCount()
    }
    
    deinit {
        if let db = db {
            sqlite3_close(db)
        }
    }
    
    static var defaultDatabasePath: String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Dopishi", isDirectory: true)
        let legacyDir = appSupport.appendingPathComponent("LangSwitcher", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) && FileManager.default.fileExists(atPath: legacyDir.path) {
            try? FileManager.default.copyItem(at: legacyDir, to: dir)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("user_text_history.sqlite").path
    }
    
    // MARK: - Open Database & Migration
    
    private func openDatabase(at path: String) {
        if sqlite3_open(path, &db) != SQLITE_OK {
            let err = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            NSLog("[LangSwitcher] UserTextHistoryStore: failed to open database: %@", err)
            if let db {
                sqlite3_close(db)
            }
            db = nil
        }
    }
    
    private func createTableIfNeeded() {
        guard let db = db else { return }
        let sql = """
        CREATE TABLE IF NOT EXISTS user_text_history (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp REAL NOT NULL,
            bundle_id TEXT NOT NULL,
            text TEXT NOT NULL,
            word_count INTEGER NOT NULL,
            language TEXT NOT NULL,
            domain TEXT
        );
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let err = errMsg.map { String(cString: $0) } ?? "unknown"
            NSLog("[LangSwitcher] UserTextHistoryStore: failed to create table: %@", err)
            sqlite3_free(errMsg)
        }

        // Safely migrate existing databases lacking the domain column
        _ = sqlite3_exec(db, "ALTER TABLE user_text_history ADD COLUMN domain TEXT;", nil, nil, nil)

        let indexAndFTSSql = """
        CREATE INDEX IF NOT EXISTS idx_uth_bundle ON user_text_history(bundle_id);
        CREATE INDEX IF NOT EXISTS idx_uth_time ON user_text_history(timestamp DESC);
        CREATE INDEX IF NOT EXISTS idx_uth_bundle_lang ON user_text_history(bundle_id, language, timestamp DESC);
        CREATE INDEX IF NOT EXISTS idx_uth_lang ON user_text_history(language, timestamp DESC);
        CREATE INDEX IF NOT EXISTS idx_uth_domain ON user_text_history(domain, timestamp DESC);

        CREATE VIRTUAL TABLE IF NOT EXISTS user_text_history_fts USING fts5(
            text,
            content='user_text_history',
            content_rowid='id',
            tokenize='unicode61 remove_diacritics 2'
        );

        CREATE TRIGGER IF NOT EXISTS uth_ai AFTER INSERT ON user_text_history BEGIN
            INSERT INTO user_text_history_fts(rowid, text) VALUES (new.id, new.text);
        END;

        CREATE TRIGGER IF NOT EXISTS uth_ad AFTER DELETE ON user_text_history BEGIN
            INSERT INTO user_text_history_fts(user_text_history_fts, rowid, text) VALUES ('delete', old.id, old.text);
        END;

        CREATE TRIGGER IF NOT EXISTS uth_au AFTER UPDATE ON user_text_history BEGIN
            INSERT INTO user_text_history_fts(user_text_history_fts, rowid, text) VALUES ('delete', old.id, old.text);
            INSERT INTO user_text_history_fts(rowid, text) VALUES (new.id, new.text);
        END;
        """
        var ftsErr: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, indexAndFTSSql, nil, nil, &ftsErr) != SQLITE_OK {
            let err = ftsErr.map { String(cString: $0) } ?? "unknown"
            NSLog("[LangSwitcher] UserTextHistoryStore: failed to create FTS5 schema: %@", err)
            sqlite3_free(ftsErr)
            return
        }

        // Rebuild FTS index once if existing rows haven't been indexed yet.
        // External-content FTS5 reads user_text_history directly, so check the shadow docsize table.
        var checkStmt: OpaquePointer?
        let checkSQL = "SELECT EXISTS(SELECT 1 FROM user_text_history) AND NOT EXISTS(SELECT 1 FROM user_text_history_fts_docsize);"
        if sqlite3_prepare_v2(db, checkSQL, -1, &checkStmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(checkStmt) }
            if sqlite3_step(checkStmt) == SQLITE_ROW, sqlite3_column_int(checkStmt, 0) == 1 {
                _ = sqlite3_exec(db, "INSERT INTO user_text_history_fts(user_text_history_fts) VALUES('rebuild');", nil, nil, nil)
            }
        }
    }
    
    // MARK: - Privacy & Sanitization
    
    static func sanitize(text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return nil }
        
        let words = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        guard words.count >= 3 else { return nil }
        
        // Truncate to reasonable snippet size
        let cleanText = String(trimmed.prefix(400))
        
        // 1. Drop sensitive data via AutoCorrectionGate (Cotypist-grade Secret Sanitizer)
        guard !AutoCorrectionGate.containsSensitiveInformation(cleanText) else {
            return nil
        }
        
        // 2. Drop single passwords or verification codes
        if words.count <= 4 && words.allSatisfy({ $0.allSatisfy(\.isNumber) || ($0.count > 10 && $0.contains(where: \.isPunctuation)) }) {
            return nil
        }
        
        // 3. Delegate to AutoCorrectionGate for redaction (e.g. emails)
        return AutoCorrectionGate.sanitize(text: cleanText)
    }
    
    // MARK: - Insert & Learning
    
    /// Records an accepted user writing sample for few-shot style personalization.
    /// Strictly obeys privacy exclusions for secure fields and incognito browser windows.
    func recordAcceptedSample(
        text: String,
        bundleID: String,
        domain: String? = nil,
        role: String? = nil,
        subrole: String? = nil,
        windowTitle: String? = nil,
        windowElement: AXUIElement? = nil
    ) {
        recordSnippet(
            text: text,
            bundleID: bundleID,
            domain: domain,
            role: role,
            subrole: subrole,
            windowTitle: windowTitle,
            windowElement: windowElement
        )
    }

    func recordSnippet(
        text: String,
        bundleID: String,
        domain: String? = nil,
        role: String? = nil,
        subrole: String? = nil,
        windowTitle: String? = nil,
        windowElement: AXUIElement? = nil
    ) {
        // Enforce privacy exclusions:
        // 1. Never record in password / secure fields
        if AutoCorrectionGate.isSecureField(role: role, subrole: subrole) {
            return
        }

        // 2. Never record in private/incognito browser windows (Safari, Chrome, Firefox, Brave, Vivaldi, Comet, Zen)
        if AutoCorrectionGate.isPrivateOrIncognitoWindow(
            bundleID: bundleID,
            windowTitle: windowTitle,
            windowElement: windowElement
        ) {
            return
        }

        guard let sanitized = Self.sanitize(text: text) else { return }
        
        let words = sanitized.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let isCyrillic = AIInferenceEngine.containsCyrillic(sanitized)
        let currentLangCode = KeyboardLayoutDetector.getCurrentLayout()?.languageCode.lowercased()
        let language: String = {
            if isCyrillic {
                if let code = currentLangCode, code == "uk" || code == "be" || code == "bg" || code == "kk" {
                    return code
                }
                return "ru"
            } else {
                if let code = currentLangCode, code != "ru" && code != "uk" && !code.isEmpty {
                    return code
                }
                return "en"
            }
        }()
        
        let normalizedDomain: String? = {
            guard let trimmed = domain?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }()

        // Check if identical or prefix of the latest snippet for this app
        if let latest = fetchLatestSnippet(for: bundleID) {
            if latest.text == sanitized {
                return
            }
            if sanitized.hasPrefix(latest.text) && sanitized != latest.text {
                updateSnippet(id: latest.id, newText: sanitized, wordCount: words.count, domain: normalizedDomain)
                let oldWords = latest.text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
                if words.count > oldWords.count && Array(words.prefix(oldWords.count)) == oldWords {
                    feedAdaptiveStore(
                        words: Array(words.dropFirst(oldWords.count)),
                        initialPreviousWord: oldWords.last
                    )
                } else if words.count == oldWords.count, let lastWord = words.last, lastWord != oldWords.last {
                    feedAdaptiveStore(
                        words: [lastWord],
                        initialPreviousWord: oldWords.dropLast().last
                    )
                }
                return
            }
        }
        
        insertSnippet(text: sanitized, bundleID: bundleID, wordCount: words.count, language: language, domain: normalizedDomain)
        feedAdaptiveStore(words: words)
        pruneIfNeeded()
    }
    
    private func feedAdaptiveStore(words: [String], initialPreviousWord: String? = nil) {
        AutocompletionAdaptiveStore.shared.recordSentenceWords(words, initialPreviousWord: initialPreviousWord)
    }
    
    private func insertSnippet(text: String, bundleID: String, wordCount: Int, language: String, domain: String?) {
        guard let db = db else { return }
        let sql = "INSERT INTO user_text_history (timestamp, bundle_id, text, word_count, language, domain) VALUES (?, ?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        
        let now = Date().timeIntervalSince1970
        sqlite3_bind_double(stmt, 1, now)
        sqlite3_bind_text(stmt, 2, (bundleID as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, (text as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 4, Int32(wordCount))
        sqlite3_bind_text(stmt, 5, (language as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
        if let domain {
            sqlite3_bind_text(stmt, 6, (domain as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 6)
        }
        
        if sqlite3_step(stmt) == SQLITE_DONE {
            totalSnippetCount += 1
        }
    }
    
    private func updateSnippet(id: Int64, newText: String, wordCount: Int, domain: String?) {
        guard let db = db else { return }
        let sql = "UPDATE user_text_history SET text = ?, word_count = ?, timestamp = ?, domain = COALESCE(?, domain) WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        
        let now = Date().timeIntervalSince1970
        sqlite3_bind_text(stmt, 1, (newText as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 2, Int32(wordCount))
        sqlite3_bind_double(stmt, 3, now)
        if let domain {
            sqlite3_bind_text(stmt, 4, (domain as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 4)
        }
        sqlite3_bind_int64(stmt, 5, id)
        
        _ = sqlite3_step(stmt)
    }
    
    // MARK: - Query & Style Prompt Generation
    
    func fetchLatestSnippet(for bundleID: String) -> UserTextSnippet? {
        fetchSnippets(for: bundleID, limit: 1).first
    }
    
    func fetchSnippets(for bundleID: String? = nil, language: String? = nil, limit: Int = 5) -> [UserTextSnippet] {
        guard let db = db else { return [] }
        var conditions: [String] = []
        if bundleID != nil {
            conditions.append("bundle_id = ?")
        }
        if language != nil {
            conditions.append("language = ?")
        }
        
        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let sql = "SELECT id, timestamp, bundle_id, text, word_count, language, domain FROM user_text_history \(whereClause) ORDER BY timestamp DESC LIMIT ?;"
        
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        
        var paramIndex: Int32 = 1
        if let bundleID = bundleID {
            sqlite3_bind_text(stmt, paramIndex, (bundleID as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
            paramIndex += 1
        }
        if let language = language {
            sqlite3_bind_text(stmt, paramIndex, (language as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
            paramIndex += 1
        }
        sqlite3_bind_int(stmt, paramIndex, Int32(limit))
        
        var results: [UserTextSnippet] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(Self.decodeSnippetRow(stmt))
        }
        return results
    }

    private static func decodeSnippetRow(_ stmt: OpaquePointer?) -> UserTextSnippet {
        let id = sqlite3_column_int64(stmt, 0)
        let time = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
        let bid = columnString(stmt, 2)
        let text = columnString(stmt, 3)
        let wc = Int(sqlite3_column_int(stmt, 4))
        let lang = columnString(stmt, 5)
        let domainStr = columnOptionalString(stmt, 6)
        return UserTextSnippet(id: id, timestamp: time, bundleID: bid, text: text, wordCount: wc, language: lang, domain: domainStr)
    }

    private static func columnOptionalString(_ stmt: OpaquePointer?, _ col: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, col) else { return nil }
        let s = String(cString: ptr)
        return s.isEmpty ? nil : s
    }

    /// Extracts safe prefix-matching FTS5 terms from recent text for BM25 retrieval.
    static func buildFTSQuery(from text: String) -> String? {
        let tail = String(text.suffix(120))
        let rawTokens = tail.components(separatedBy: CharacterSet.alphanumerics.inverted)
        var selected: [String] = []
        var seen = Set<String>()
        for token in rawTokens.reversed() {
            let cleaned = token.replacingOccurrences(of: "\"", with: "")
            guard cleaned.count >= 3 else { continue }
            let key = cleaned.lowercased()
            guard seen.insert(key).inserted else { continue }
            selected.append("\"\(cleaned)\"*")
            if selected.count >= 8 { break }
        }
        guard !selected.isEmpty else { return nil }
        return selected.reversed().joined(separator: " OR ")
    }

    /// Retrieves up to `limit` history snippets ranked by FTS5 BM25 relevance with app/domain boosts,
    /// backfilling remaining slots with recent snippets from the same app.
    func fetchRelevantSnippets(
        query: String,
        bundleID: String? = nil,
        domain: String? = nil,
        language: String? = nil,
        limit: Int = 3
    ) -> [UserTextSnippet] {
        guard limit > 0 else { return [] }
        var results: [UserTextSnippet] = []
        var seenIDs = Set<Int64>()

        if let db = db, let ftsQuery = Self.buildFTSQuery(from: query) {
            let langCondition = language != nil ? "AND h.language = ? " : ""
            let sql = """
            SELECT h.id, h.timestamp, h.bundle_id, h.text, h.word_count, h.language, h.domain
            FROM user_text_history h
            JOIN user_text_history_fts f ON h.id = f.rowid
            WHERE user_text_history_fts MATCH ? \(langCondition)
            ORDER BY (bm25(user_text_history_fts) - (CASE WHEN h.domain = NULLIF(?, '') THEN 1.5 ELSE 0.0 END) - (CASE WHEN h.bundle_id = NULLIF(?, '') THEN 1.0 ELSE 0.0 END)) ASC
            LIMIT ?;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                var paramIndex: Int32 = 1
                sqlite3_bind_text(stmt, paramIndex, (ftsQuery as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
                paramIndex += 1
                if let language {
                    sqlite3_bind_text(stmt, paramIndex, (language as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
                    paramIndex += 1
                }
                sqlite3_bind_text(stmt, paramIndex, ((domain ?? "") as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
                paramIndex += 1
                sqlite3_bind_text(stmt, paramIndex, ((bundleID ?? "") as NSString).utf8String, -1, Self.SQLITE_TRANSIENT)
                paramIndex += 1
                sqlite3_bind_int(stmt, paramIndex, Int32(limit))

                while sqlite3_step(stmt) == SQLITE_ROW {
                    let row = Self.decodeSnippetRow(stmt)
                    if seenIDs.insert(row.id).inserted {
                        results.append(row)
                    }
                }
            }
        }

        if results.count < limit {
            let fallback = fetchSnippets(for: bundleID, language: language, limit: limit)
            for item in fallback where seenIDs.insert(item.id).inserted {
                results.append(item)
                if results.count >= limit { break }
            }
        }
        return results
    }
    
    /// Generates a compact few-shot style instruction matching the target language and current topic.
    func stylePrompt(
        for bundleID: String,
        domain: String? = nil,
        query: String? = nil,
        language: String? = nil,
        limit: Int = 3
    ) -> String? {
        var snippets: [UserTextSnippet]
        if let q = query, !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            snippets = fetchRelevantSnippets(query: q, bundleID: bundleID, domain: domain, language: language, limit: limit)
            if snippets.isEmpty && language != nil {
                snippets = fetchRelevantSnippets(query: q, bundleID: bundleID, domain: domain, language: nil, limit: limit)
            }
        } else {
            snippets = fetchSnippets(for: bundleID, language: language, limit: limit)
            if snippets.isEmpty && language != nil {
                snippets = fetchSnippets(for: bundleID, language: nil, limit: limit)
            }
        }
        guard !snippets.isEmpty else { return nil }
        
        let samples = snippets.map { "- \"\($0.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces))\"" }
        return "User's personal writing style examples:\n" + samples.joined(separator: "\n") + "\nMatch the user's vocabulary, capitalization, and tone."
    }
    
    // MARK: - Pruning & Clear
    
    private func pruneIfNeeded() {
        guard let db = db, totalSnippetCount > Self.maxHistorySnippets else { return }
        let sql = "DELETE FROM user_text_history WHERE id IN (SELECT id FROM user_text_history ORDER BY timestamp ASC LIMIT 1000);"
        sqlite3_exec(db, sql, nil, nil, nil)
        updateSnippetCount()
    }
    
    func clearHistory() {
        guard let db = db else { return }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, "DELETE FROM user_text_history;", nil, nil, &errMsg) == SQLITE_OK {
            totalSnippetCount = 0
            if sqlite3_exec(db, "VACUUM;", nil, nil, &errMsg) != SQLITE_OK {
                let err = errMsg.map { String(cString: $0) } ?? "unknown"
                NSLog("[LangSwitcher] UserTextHistoryStore: VACUUM failed: %@", err)
                if let errMsg { sqlite3_free(errMsg) }
            }
        } else {
            let err = errMsg.map { String(cString: $0) } ?? "unknown"
            NSLog("[LangSwitcher] UserTextHistoryStore: failed to clear history: %@", err)
            if let errMsg { sqlite3_free(errMsg) }
        }
    }

    private static func columnString(_ stmt: OpaquePointer?, _ col: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: ptr)
    }
    
    private func updateSnippetCount() {
        guard let db = db else {
            totalSnippetCount = 0
            return
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM user_text_history;", -1, &stmt, nil) == SQLITE_OK else {
            return
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            totalSnippetCount = Int(sqlite3_column_int(stmt, 0))
        }
    }
}
