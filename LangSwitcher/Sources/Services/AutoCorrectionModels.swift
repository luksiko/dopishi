import Foundation
import AppKit

// MARK: - Active Ghost State
// Centralized state machine model tracking the life cycle, remaining suffix,
// insertion target, and geometry of an active AI ghost text suggestion.
struct ActiveGhostState: Equatable {
    let requestId: UUID
    let initialBuffer: String
    var remainingSuffix: String
    var fullCompletionText: String
    let fieldIdentifier: String
    var suggestionTarget: AccessibilityService.ReplacementTarget?
    var caretRect: CGRect
    let creationDate: Date

    static func == (lhs: ActiveGhostState, rhs: ActiveGhostState) -> Bool {
        lhs.requestId == rhs.requestId &&
        lhs.initialBuffer == rhs.initialBuffer &&
        lhs.remainingSuffix == rhs.remainingSuffix &&
        lhs.fullCompletionText == rhs.fullCompletionText &&
        lhs.fieldIdentifier == rhs.fieldIdentifier &&
        lhs.caretRect == rhs.caretRect
    }
}


// A policy shared by the watchdog and tests. No inactivity timeout: a user may
// simply not be typing, and that must never cause repeated tap recreation.
enum ServiceRecovery {
    enum Action: Equatable { case disable, waitForPermission, start, enable, none }

    static func action(enabled: Bool, trusted: Bool, valid: Bool, running: Bool) -> Action {
        guard enabled else { return .disable }
        guard trusted else { return .waitForPermission }
        guard valid else { return .start }
        return running ? .none : .enable
    }
}


/// Ambiguous physical keys (e.g. semicolon → ж) belong inside a word. At the
/// end, keep punctuation literal unless the complete converted word is valid.
enum CorrectionToken {
    static func isAlternativeLetter(_ char: Character, source: String, targets: [String]) -> Bool {
        guard !char.isWhitespace, !char.isLetter, !char.isNumber else { return false }
        if char == "§" || char == "±" { return true }
        return targets.contains { target in
            guard target != source,
                  let mapped = LayoutMapper.convert(text: String(char), from: source, to: target) else { return false }
            return mapped.count == 1 && mapped.first?.isLetter == true
        }
    }

    struct Parts {
        let prefix: String
        let word: String
        let punctuation: String
    }

    /// Keep text-processing closures lazy: protected/excluded fields must never
    /// reach converters or spell checkers that can log the supplied text.
    static func analyze(_ buffer: String, whenAllowed allowed: Bool,
                        ambiguous: (Character) -> Bool,
                        validConversion: (String) -> Bool) -> Parts? {
        guard allowed else { return nil }
        return split(buffer, ambiguous: ambiguous, validConversion: validConversion)
    }

    static func split(_ buffer: String, ambiguous: (Character) -> Bool,
                      validConversion: (String) -> Bool) -> Parts {
        let isQuote: (Character) -> Bool = { $0 == "\"" || $0 == "'" }
        let hasLeadingQuote = buffer.first.map(isQuote) ?? false
        let hasAmbiguousEnd = buffer.last.map(ambiguous) ?? false
        guard hasLeadingQuote || hasAmbiguousEnd, !validConversion(buffer) else {
            return Parts(prefix: "", word: buffer, punctuation: "")
        }
        // Try trimming sentence punctuation while retaining the initial key.
        // "njn. must become Этот., not a literal quote followed by тот.
        var unquotedWord = buffer
        var sentencePunctuation = ""
        while let last = unquotedWord.last, ambiguous(last) {
            sentencePunctuation.insert(unquotedWord.removeLast(), at: sentencePunctuation.startIndex)
            if !unquotedWord.isEmpty, validConversion(unquotedWord) {
                return Parts(prefix: "", word: unquotedWord, punctuation: sentencePunctuation)
            }
        }
        var core = buffer
        var prefix = ""
        // A recognized conversion such as "nj → Это was retained above.
        // Otherwise preserve opening quotation marks literally.
        while let first = core.first, isQuote(first) {
            prefix.append(core.removeFirst())
        }
        guard !core.isEmpty else { return Parts(prefix: "", word: buffer, punctuation: "") }
        if !prefix.isEmpty, validConversion(core) {
            return Parts(prefix: prefix, word: core, punctuation: "")
        }
        var punctuation = ""
        while let last = core.last, ambiguous(last) {
            punctuation.insert(core.removeLast(), at: punctuation.startIndex)
            // Keep the longest recognized word: yj;. is нож. rather than но;.
            if !core.isEmpty, validConversion(core) {
                return Parts(prefix: prefix, word: core, punctuation: punctuation)
            }
        }
        // Unknown words still retain literal trailing punctuation, including
        // when dictionary validation of corrections is disabled.
        return core.isEmpty ? Parts(prefix: "", word: buffer, punctuation: "")
            : Parts(prefix: prefix, word: core, punctuation: punctuation)
    }
}


/// Serializes edits, including stop/restart while a delayed edit is pending.
struct ReplacementSession {
    private var generation = 0
    private(set) var isBusy = false
    mutating func begin() -> Int? {
        guard !isBusy else { return nil }
        generation &+= 1
        isBusy = true
        return generation
    }
    /// Acceptance has no pending delimiter to wait for. Only a committed edit
    /// may consume the key; failures leave it available to the editor.
    mutating func performImmediately(_ edit: () -> Bool) -> Bool {
        guard let operation = begin() else { return false }
        defer { finish(operation) }
        return edit()
    }

    func isCurrent(_ operation: Int) -> Bool { isBusy && operation == generation }
    mutating func finish(_ operation: Int) {
        if isCurrent(operation) { isBusy = false }
    }
    mutating func cancel() {
        generation &+= 1
        isBusy = false
    }
}


/// Coalesces caret refreshes and makes dismissal cancel pending work.
@MainActor
final class AutocompletionRefresh {
    private var revision = 0

    func cancel() {
        revision &+= 1
    }

    func schedule(delay: Double = 0.150, _ refresh: @escaping @MainActor () -> Void) {
        cancel()
        if delay <= 0 {
            refresh()
            return
        }
        let scheduledRevision = revision
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.revision == scheduledRevision else { return }
            refresh()
        }
    }
}


/// A continuation replaces the preceding accepted word plus its separator with
/// that same anchor and the next insertion, preserving all accepted text.
struct PhraseAcceptancePlan {
    let expected: String
    let replacement: String

    /// A same-layout completion can be committed without selecting typed text.
    var appendingSuffix: String? {
        guard replacement.hasPrefix(expected) else { return nil }
        return String(replacement.dropFirst(expected.count))
    }

    init(buffer: String, continuationAnchor: String?, insertion: String) {
        if buffer.isEmpty, let anchor = continuationAnchor {
            expected = anchor
            // Restore a word boundary before numbers, quoted words and symbols
            // too. Deferred punctuation such as ", next" must remain attached.
            let firstToken = insertion.prefix(while: { !$0.isWhitespace })
            let startsWord = firstToken.contains { $0.isLetter || $0.isNumber || $0.isSymbol }
            let needsSeparator = anchor.last?.isWhitespace == false && startsWord && !insertion.hasPrefix(" ")
            replacement = anchor + (needsSeparator ? " " : "") + insertion
        } else if !buffer.isEmpty, insertion.hasPrefix(" "), !insertion.hasPrefix(buffer) {
            // Buffer is complete (e.g. "Как") and insertion starts with a leading space (" правильно "):
            expected = buffer
            replacement = buffer + insertion
        } else {
            expected = buffer
            replacement = insertion
        }
    }
}

/// Debounces background AI continuation tasks and cancels them on new keystrokes.
@MainActor
final class AIDebounceTimer {
    private var revision = 0
    private var currentTask: Task<Void, Never>?

    func cancel() {
        revision &+= 1
        currentTask?.cancel()
        currentTask = nil
    }

    func schedule(delay: Double, action: @escaping @MainActor () async -> Void) {
        cancel()
        let scheduledRevision = revision
        currentTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, self.revision == scheduledRevision else { return }
            await action()
        }
    }
}


/// Text at a manual activation point is not necessarily a word still being typed.
struct CompletionTypingContext {
    let prefix: String
    let previousWord: String?

    init(beforeCaret: String) {
        let words = beforeCaret.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if let last = beforeCaret.last, last.isLetter || last.isNumber {
            prefix = words.last ?? ""
            previousWord = words.dropLast().last?.lowercased()
        } else {
            prefix = ""
            previousWord = words.last?.lowercased()
        }
    }
}

struct CompletionAppPauses {
    private var deadlines: [String: Date] = [:]

    func isPaused(bundleID: String?, now: Date) -> Bool {
        guard let bundleID, let until = deadlines[bundleID] else { return false }
        return now < until
    }

    @discardableResult
    mutating func toggle(bundleID: String, now: Date) -> Bool {
        if isPaused(bundleID: bundleID, now: now) {
            deadlines.removeValue(forKey: bundleID)
            return false
        }
        deadlines[bundleID] = now.addingTimeInterval(300)
        return true
    }
}

/// A missing AX receipt does not prove that a dispatched paste failed. Replaying
/// its acceptance key could navigate away after the editor inserted the text.
enum CompletionPasteOutcome {
    case notDispatched, unconfirmed, applied

    var shouldReplayShortcut: Bool { self == .notDispatched }
}

/// Split at word boundaries while preserving punctuation for a later acceptance.
struct CompletionAcceptanceText {
    let insertion: String
    let remaining: String?

    private static let clausePunctuation: Set<Character> = [
        ".", ",", "!", "?", ";", ":", "…", "»", "\"", "”", "’", ")", "]", "}"
    ]

    private static let hyphenConnectedPrefixes: Set<String> = [
        "из", "кое", "по", "онлайн", "веб", "интернет", "бизнес", "пресс", "топ", "экс", "мини", "микро"
    ]

    private static let hyphenConnectedSuffixes: Set<String> = [
        "то", "либо", "нибудь", "таки", "ка", "де"
    ]

    private static let hyphenPrefixAllowedSecondWords: [String: Set<String>] = [
        "из": ["за", "под"],
        "по": ["моему", "твоему", "нашему", "вашему", "русски", "английски", "новому", "старому", "прежнему", "видимому", "любому", "другому"],
        "кое": ["кто", "что", "как", "где", "куда", "кого", "кому", "чем"]
    ]

    private static let hyphenSuffixAllowedFirstWords: Set<String> = [
        "кто", "что", "как", "где", "когда", "почему", "зачем", "куда", "откуда", "какой", "какая", "какое", "какие", "чей", "чья", "чье", "чьи", "все"
    ]

    init(candidate: String, typedPrefix: String, entirePhrase: Bool,
         appendSpace: Bool, includePunctuation: Bool) {
        guard !entirePhrase else {
            var text = candidate
            if !includePunctuation {
                let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                var stripped = trimmed
                while let last = stripped.last, Self.clausePunctuation.contains(last) {
                    stripped.removeLast()
                }
                stripped = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
                if !stripped.isEmpty {
                    text = stripped
                }
            }
            insertion = text + (appendSpace ? " " : "")
            remaining = nil
            return
        }
        let hasLeadingSpace = candidate.hasPrefix(" ")
        var words = candidate.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { insertion = ""; remaining = nil; return }
        var first = words.removeFirst()

        // 1. Reconnect hyphen-separated tokens (e.g. "что - то", "онлайн - магазин", "по - моему")
        while !words.isEmpty {
            if first.hasSuffix("-") || first.hasSuffix("–") {
                first += words.removeFirst()
            } else if words.first == "-" || words.first == "–" {
                first += words.removeFirst()
                if !words.isEmpty {
                    first += words.removeFirst()
                }
            } else if let next = words.first, next.hasPrefix("-") || next.hasPrefix("–") {
                first += words.removeFirst()
            } else {
                break
            }
        }

        // 2. Reconnect Russian compound words/particles emitted by LLM with spaces instead of hyphens
        if !words.isEmpty {
            let lowerFirst = first.lowercased()
            let lowerNext = words.first!.lowercased()
            let cleanNext = lowerNext.trimmingCharacters(in: CharacterSet(charactersIn: "-–.,!?;:"))

            var shouldJoinWithHyphen = false
            if let allowed = Self.hyphenPrefixAllowedSecondWords[lowerFirst], allowed.contains(cleanNext) {
                shouldJoinWithHyphen = true
            } else if Self.hyphenConnectedSuffixes.contains(cleanNext) && Self.hyphenSuffixAllowedFirstWords.contains(lowerFirst) {
                shouldJoinWithHyphen = true
            } else if ["онлайн", "веб", "интернет", "бизнес", "пресс", "топ", "экс", "мини", "микро"].contains(lowerFirst) && cleanNext.count >= 2 {
                shouldJoinWithHyphen = true
            }

            if shouldJoinWithHyphen {
                let nextWord = words.removeFirst()
                first += "-" + nextWord
            }
        }

        // 3. If typedPrefix matches first word, advance to the next token
        if !typedPrefix.isEmpty, first.lowercased() == typedPrefix.lowercased(), !words.isEmpty {
            let next = words.removeFirst()
            first += (next.allSatisfy({ Self.clausePunctuation.contains($0) }) ? "" : " ") + next
        }

        // 4. Handle trailing punctuation (preserving attached hyphens)
        var deferred = ""
        if !includePunctuation, first.contains(where: { $0.isLetter || $0.isNumber }) {
            while let last = first.last, Self.clausePunctuation.contains(last) {
                deferred.insert(first.removeLast(), at: deferred.startIndex)
            }
        } else if includePunctuation, let next = words.first,
                  next.allSatisfy({ Self.clausePunctuation.contains($0) }) {
            first += words.removeFirst()
        }

        if !deferred.isEmpty, !typedPrefix.isEmpty, first.lowercased() == typedPrefix.lowercased() {
            // The word is already complete. Accept the missing punctuation as
            // its own step instead of attempting an empty append and passing Tab.
            first += deferred
            deferred = ""
        }
        if !deferred.isEmpty { words.insert(deferred, at: 0) }

        let punctuationPending = !includePunctuation && words.first?.first.map({ Self.clausePunctuation.contains($0) }) == true
        let leading = (hasLeadingSpace && !first.hasPrefix(" ")) ? " " : ""
        let trailing = (appendSpace && !punctuationPending) ? " " : ""
        insertion = leading + first + trailing
        remaining = words.isEmpty ? nil : words.joined(separator: " ")
    }
}

// MARK: - Applied Auto-Correction Record

struct AppliedAutoCorrection {
    let originalWord: String
    let replacedWord: String
    let fullExpected: String
    let fullReplacement: String
    let switchedFromLayoutID: String?
    let switchedToLayoutID: String?
    let timestamp: Date

    init(
        originalWord: String,
        replacedWord: String,
        fullExpected: String,
        fullReplacement: String,
        switchedFromLayoutID: String? = nil,
        switchedToLayoutID: String? = nil,
        timestamp: Date = Date()
    ) {
        self.originalWord = originalWord
        self.replacedWord = replacedWord
        self.fullExpected = fullExpected
        self.fullReplacement = fullReplacement
        self.switchedFromLayoutID = switchedFromLayoutID
        self.switchedToLayoutID = switchedToLayoutID
        self.timestamp = timestamp
    }
}
