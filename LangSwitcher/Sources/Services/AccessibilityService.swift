import Foundation
import AppKit
import ApplicationServices

// MARK: - Caret Context
// Represents the surrounding text and cursor state in the active text field.

struct CaretContext: Equatable {
    let fieldIdentifier: String
    let textBeforeCaret: String
    let textAfterCaret: String
    let selectedText: String
    let caretLocation: Int
    let fullTextLength: Int

    var hasUsablePredictionContext: Bool {
        fullTextLength > 0 && caretLocation > 0 && selectedText.isEmpty
            && !textBeforeCaret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Accessibility Service
// Handles getting and replacing selected text via macOS Accessibility API & pasteboard

final class AccessibilityService {
    let extractionCache = ExtractionCacheManager()
    let electronPIDLock = NSLock()
    var preparedElectronPIDs = Set<pid_t>()

    func isElectronOrChromiumApp(pid: pid_t) -> Bool {
        electronPIDLock.lock()
        defer { electronPIDLock.unlock() }
        return preparedElectronPIDs.contains(pid)
    }
    var pendingPaste: PasteConfirmation?
    var pendingSelection: PasteConfirmation?
    private var pendingBackspacePaste: (() -> Void)?
    private var pendingInsertRestoreWorkItem: DispatchWorkItem?
    private var savedInsertPasteboardContents: [[(NSPasteboard.PasteboardType, Data)]]?
    private var workspaceObserver: NSObjectProtocol?

    func recordKeystroke(_ characters: String, time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        extractionCache.advance(characters: characters, time: time)
    }

    func invalidateExtractionCache(reason: CursorRetryPlan.InvalidationReason) {
        extractionCache.invalidate(reason: reason)
    }

    init() {
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let app = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
                ?? NSWorkspace.shared.frontmostApplication
            guard let app else { return }
            self?.prepareBrowserAccessibilityAsync(for: app)
            self?.extractionCache.invalidate(reason: .focusChanged)
        }
        if let frontmost = NSWorkspace.shared.frontmostApplication {
            prepareBrowserAccessibilityAsync(for: frontmost)
        }
    }

    deinit {
        if let observer = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    var hasPendingPaste: Bool {
        pendingPaste != nil
    }

    var hasPendingBackspacePaste: Bool {
        pendingBackspacePaste != nil
    }

    /// Runs a paste scheduled after synthetic backspaces immediately (at most once)
    /// so subsequent keystrokes can never be inserted between the backspaces and the paste.
    func flushPendingBackspacePasteIfNeeded() {
        guard let paste = pendingBackspacePaste else { return }
        pendingBackspacePaste = nil
        paste()
    }

    func enqueuePendingBackspacePaste(delay: TimeInterval, action: @escaping () -> Void) {
        flushPendingBackspacePasteIfNeeded()
        var didRun = false
        let run: () -> Void = { [weak self] in
            guard !didRun else { return }
            didRun = true
            self?.pendingBackspacePaste = nil
            action()
        }
        pendingBackspacePaste = run
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            run()
        }
    }

    func finalizePendingPaste() {
        pendingSelection?.cancel()
        pendingPaste?.check(final: true)
        flushPendingBackspacePasteIfNeeded()
    }

    func confirmPendingPasteBeforeInput() {
        pendingSelection?.cancel()
        pendingPaste?.check()
        flushPendingBackspacePasteIfNeeded()
    }

    func cancelPendingReplacement() {
        pendingSelection?.cancel()
        pendingPaste?.check(final: true)
        flushPendingBackspacePasteIfNeeded()
    }


    /// Check if the app has accessibility permissions
    static var hasAccessibilityPermission: Bool {
        let trusted = AXIsProcessTrusted()
        NSLog("[LangSwitcher] AXIsProcessTrusted() = \(trusted), bundle = \(Bundle.main.bundlePath)")
        return trusted
    }

    /// Request accessibility permissions (opens System Preferences)
    static func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let result = AXIsProcessTrustedWithOptions(options)
        NSLog("[LangSwitcher] AXIsProcessTrustedWithOptions(prompt=true) = \(result)")
    }

    /// Opens macOS System Settings directly to Privacy & Security > Accessibility
    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Selected Text Conversion

    /// Get selected text and replace it using clipboard-based approach.
    /// Returns false if no text was selected/copied.
    func getAndReplaceSelectedText(with converter: @MainActor (String) -> String?) async -> Bool {
        let pasteboard = NSPasteboard.general
        let savedContents = savePasteboard()

        // Copy selected text (try native AX menu action first, fallback to ⌘C)
        let clearedChangeCount = pasteboard.clearContents()
        performCopy()
        try? await Task.sleep(nanoseconds: 150_000_000) // 150ms — give target app time to process copy
        let copiedChangeCount = pasteboard.changeCount

        guard let selectedText = pasteboard.string(forType: .string),
              !selectedText.isEmpty else {
            NSLog("[LangSwitcher] getAndReplaceSelectedText: no text on clipboard after ⌘C")
            TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: clearedChangeCount, pasteboard: pasteboard)
            return false
        }

        NSLog("[LangSwitcher] getAndReplaceSelectedText: copied text (len=\(selectedText.count))")

        guard let convertedText = await converter(selectedText) else {
            NSLog("[LangSwitcher] getAndReplaceSelectedText: converter returned nil")
            TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: copiedChangeCount, pasteboard: pasteboard)
            return false
        }

        NSLog("[LangSwitcher] getAndReplaceSelectedText: pasting converted text (len=\(convertedText.count))")

        // Paste converted text
        let expectedChangeCount = TransientPasteboard.writeString(convertedText)
        simulatePaste()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: expectedChangeCount)
        }

        return true
    }

    // MARK: - Smart Selection (Greedy Line)

    /// Select from cursor to start of line (⌘⇧←), copy, pass to converter,
    /// paste the result back. The converter is responsible for determining
    /// which portion to convert and returning the full replacement text.
    func selectLineAndReplace(with converter: @MainActor (String) -> String?) async -> Bool {
        let pasteboard = NSPasteboard.general
        let savedContents = savePasteboard()

        NSLog("[LangSwitcher] selectLineAndReplace: selecting to line start (⌘⇧←)...")

        // Select from cursor to beginning of line: Cmd+Shift+Left
        simulateSelectToLineStart()
        try? await Task.sleep(nanoseconds: 150_000_000) // 150ms

        // Copy the selection (native AX menu copy first, fallback to ⌘C)
        let clearedChangeCount = pasteboard.clearContents()
        performCopy()
        try? await Task.sleep(nanoseconds: 150_000_000) // 150ms
        let copiedChangeCount = pasteboard.changeCount

        guard let selectedText = pasteboard.string(forType: .string),
              !selectedText.isEmpty else {
            NSLog("[LangSwitcher] selectLineAndReplace: no text copied, deselecting")
            simulateRightArrow()
            TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: clearedChangeCount, pasteboard: pasteboard)
            return false
        }

        NSLog("[LangSwitcher] selectLineAndReplace: copied line (len=\(selectedText.count))")

        guard let convertedText = await converter(selectedText) else {
            NSLog("[LangSwitcher] selectLineAndReplace: converter returned nil, deselecting")
            simulateRightArrow()
            TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: copiedChangeCount, pasteboard: pasteboard)
            return false
        }

        NSLog("[LangSwitcher] selectLineAndReplace: pasting (len=\(convertedText.count))")

        // Paste (replaces the entire selection from cursor to line start)
        let expectedChangeCount = TransientPasteboard.writeString(convertedText)
        simulatePaste()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: expectedChangeCount)
        }

        return true
    }

    // MARK: - Smart Selection (Last Word)

    /// When no text is selected, select the last typed word/chunk via
    /// Option+Shift+Left (select word left), copy it, convert, paste back.
    /// This selects the word just before the cursor.
    func selectAndReplaceLastWord(with converter: @MainActor (String) -> String?) async -> Bool {
        let pasteboard = NSPasteboard.general
        let savedContents = savePasteboard()

        NSLog("[LangSwitcher] selectAndReplaceLastWord: selecting word left...")

        // First, try selecting last word: Shift+Option+Left arrow selects one word left
        simulateSelectWordLeft()
        try? await Task.sleep(nanoseconds: 150_000_000) // 150ms — give target app time to process selection

        // Copy the selection (native AX menu copy first, fallback to ⌘C)
        var clearedChangeCount = pasteboard.clearContents()
        performCopy()
        try? await Task.sleep(nanoseconds: 150_000_000) // 150ms — give target app time to process ⌘C

        var selectedText = pasteboard.string(forType: .string) ?? ""
        if !selectedText.isEmpty && selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Only whitespace was selected (user had typed a trailing space). Extend selection one more word left!
            NSLog("[LangSwitcher] selectAndReplaceLastWord: only whitespace selected, extending selection left...")
            simulateSelectWordLeft()
            try? await Task.sleep(nanoseconds: 150_000_000)
            clearedChangeCount = pasteboard.clearContents()
            performCopy()
            try? await Task.sleep(nanoseconds: 150_000_000)
            selectedText = pasteboard.string(forType: .string) ?? ""
        }
        let copiedChangeCount = pasteboard.changeCount

        guard !selectedText.isEmpty else {
            NSLog("[LangSwitcher] selectAndReplaceLastWord: no text copied after selection+copy, deselecting")
            simulateRightArrow()
            TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: clearedChangeCount, pasteboard: pasteboard)
            return false
        }

        NSLog("[LangSwitcher] selectAndReplaceLastWord: copied word (len=\(selectedText.count))")

        guard let convertedText = await converter(selectedText) else {
            NSLog("[LangSwitcher] selectAndReplaceLastWord: converter returned nil, deselecting")
            // No conversion needed — deselect by pressing Right arrow
            simulateRightArrow()
            TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: copiedChangeCount, pasteboard: pasteboard)
            return false
        }

        NSLog("[LangSwitcher] selectAndReplaceLastWord: pasting converted (len=\(convertedText.count))")

        // Paste converted text (replaces the selection)
        let expectedChangeCount = TransientPasteboard.writeString(convertedText)
        simulatePaste()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: expectedChangeCount)
        }

        return true
    }

    // MARK: - Keyboard Simulation

    /// Helper: post a key event with modifiers.
    /// Uses .hidSystemState to avoid interference with current keyboard state
    /// (e.g., if Shift is still physically held from double-shift trigger).
    private func postKeyEvent(virtualKey: CGKeyCode, keyDown: Bool, modifiers: CGEventFlags = []) {
        // Use .hidSystemState instead of .combinedSessionState to create events
        // independent of the current modifier state (avoids Shift bleed from double-tap)
        let source = CGEventSource(stateID: .hidSystemState)

        guard let event = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: keyDown) else {
            NSLog("[LangSwitcher] ERROR: Failed to create CGEvent (key=\(virtualKey), down=\(keyDown))")
            return
        }

        // Set flags explicitly — this overrides any current keyboard state
        event.flags = modifiers
        event.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
        event.post(tap: .cgAnnotatedSessionEventTap)

        NSLog("[LangSwitcher] Posted key event: key=0x\(String(virtualKey, radix: 16)), down=\(keyDown), mods=\(modifiers.rawValue)")
    }

    /// Simulate a full keystroke (key down + key up) with modifiers
    private func simulateKeystroke(virtualKey: CGKeyCode, modifiers: CGEventFlags = []) {
        postKeyEvent(virtualKey: virtualKey, keyDown: true, modifiers: modifiers)
        postKeyEvent(virtualKey: virtualKey, keyDown: false, modifiers: modifiers)
    }

    /// Types text directly into the focused field using synthetic Unicode CGEvent keystrokes.
    /// This bypasses the clipboard completely, making it ideal for terminals (Terminal, iTerm2),
    /// password/secure inputs, or environments where clipboard paste is prohibited or desynchronized.
    func typeTextDirectly(_ text: String) {
        guard !text.isEmpty else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        let characters = Array(text)
        var charIndex = 0

        // Chunk into slices of up to 16 UTF-16 code units (safely below macOS CGEvent limit).
        // Extended grapheme clusters (Characters) are kept intact to prevent splitting surrogate pairs.
        while charIndex < characters.count {
            var chunkString = ""
            while charIndex < characters.count {
                let nextCount = chunkString.utf16.count + characters[charIndex].utf16.count
                if nextCount > 16 && !chunkString.isEmpty {
                    break
                }
                chunkString.append(characters[charIndex])
                charIndex += 1
            }
            var chunk = Array(chunkString.utf16)

            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                continue
            }
            keyDown.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            keyUp.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)

            for event in [keyDown, keyUp] {
                event.flags = []
                event.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
                event.post(tap: .cgAnnotatedSessionEventTap)
            }
        }
    }

    /// Attempts to trigger Copy via native AX menu action first; falls back to synthetic ⌘C.
    private func performCopy() {
        if pressCopyMenuItem() {
            NSLog("[LangSwitcher] performCopy: successfully executed native AX copy menu action")
        } else {
            simulateCopy()
        }
    }

    /// Triggers the frontmost application's "Edit -> Copy" menu item action via Accessibility API.
    /// This bypasses synthetic keyboard simulation, avoiding modifier collisions and layout-dependent keys.
    func pressCopyMenuItem() -> Bool {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return false }
        return Self.pressCopyMenuItem(in: AXUIElementCreateApplication(frontApp.processIdentifier))
    }

    /// Internal search for Edit -> Copy menu item in the given application element.
    static func pressCopyMenuItem(in appElement: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(appElement, 0.05)

        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBar = menuBarRef, CFGetTypeID(menuBar) == AXUIElementGetTypeID() else {
            return false
        }

        var menuBarItemsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar as! AXUIElement, kAXChildrenAttribute as CFString, &menuBarItemsRef) == .success,
              let menuBarItems = menuBarItemsRef as? [AXUIElement] else {
            return false
        }

        // Scan menus (Edit is typically among the first 8 menus)
        for menuBarItem in menuBarItems.prefix(8) {
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(menuBarItem, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let menus = childrenRef as? [AXUIElement] else {
                continue
            }

            for menu in menus {
                var itemsRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                      let items = itemsRef as? [AXUIElement] else {
                    continue
                }

                for item in items {
                    // Check cmd key shortcut (plain Cmd+C without Shift/Option/Control)
                    var cmdCharRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(item, "AXMenuItemCmdChar" as CFString, &cmdCharRef) == .success,
                       let cmdChar = cmdCharRef as? String, cmdChar.lowercased() == "c" {
                        var cmdModifiersRef: CFTypeRef?
                        if AXUIElementCopyAttributeValue(item, "AXMenuItemCmdModifiers" as CFString, &cmdModifiersRef) == .success,
                           let mods = cmdModifiersRef as? Int, mods != 0 {
                            continue
                        }
                        var enabledRef: CFTypeRef?
                        if AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabledRef) == .success,
                           let isEnabled = enabledRef as? Bool, !isEnabled {
                            // Copy menu is present but disabled -> nothing selected
                            return false
                        }
                        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                    }

                    // Fallback: check localized title
                    var titleRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleRef) == .success,
                       let title = (titleRef as? String)?.lowercased() {
                        if title == "copy" || title == "копировать" || title == "скопировать" ||
                           title == "copier" || title == "kopieren" || title == "copiar" {
                            var enabledRef: CFTypeRef?
                            if AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabledRef) == .success,
                               let isEnabled = enabledRef as? Bool, !isEnabled {
                                return false
                            }
                            return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                        }
                    }
                }
            }
        }

        return false
    }

    private func simulateCopy() {
        NSLog("[LangSwitcher] Simulating ⌘C...")
        simulateKeystroke(virtualKey: 0x08, modifiers: .maskCommand) // C key
    }

    /// Insert dictated or generated text at the current cursor.
    /// Uses direct Unicode typing in terminals, and transient pasteboard + ⌘V in standard apps.
    /// When `keepInClipboard` is true, writes plain text without transient markers and does not restore the previous clipboard.
    func insertTextAtCursor(_ text: String, keepInClipboard: Bool = false, completion: (() -> Void)? = nil) {
        guard !text.isEmpty else {
            completion?()
            return
        }
        let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let bundleID, AutoCorrectionGate.isTerminalApp(bundleID: bundleID) {
            typeTextDirectly(text)
            if keepInClipboard {
                writeToClipboardAndCancelRestore(text)
            }
            completion?()
            return
        }
        pasteWithTransientClipboard(text, afterDelay: 0.03, keepInClipboard: keepInClipboard, completion: completion)
    }

    /// Cancels any pending transient clipboard restoration and writes plain text to the general pasteboard.
    func writeToClipboardAndCancelRestore(_ text: String) {
        pendingInsertRestoreWorkItem?.cancel()
        pendingInsertRestoreWorkItem = nil
        savedInsertPasteboardContents = nil
        TransientPasteboard.writePersistentString(text)
    }

    /// Apply a streaming dictation delta (optional backspaces + suffix insertion) directly into the active input field.
    func applyDictationDelta(
        backspaceCount: Int,
        insertion: String,
        keepInClipboard: Bool = false,
        completion: @escaping () -> Void
    ) {
        if backspaceCount == 0 {
            insertTextAtCursor(insertion, keepInClipboard: keepInClipboard, completion: completion)
            return
        }
        if insertion.isEmpty {
            for _ in 0..<backspaceCount {
                simulateKeystroke(virtualKey: 0x33)
            }
            let delay = max(0.03, Double(backspaceCount) * 0.008 + 0.015)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                completion()
            }
            return
        }
        let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let bundleID, AutoCorrectionGate.isTerminalApp(bundleID: bundleID) {
            for _ in 0..<backspaceCount {
                simulateKeystroke(virtualKey: 0x33)
            }
            let delay = max(0.03, Double(backspaceCount) * 0.008 + 0.015)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.typeTextDirectly(insertion)
                if keepInClipboard {
                    self?.writeToClipboardAndCancelRestore(insertion)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                    completion()
                }
            }
            return
        }

        let delay = max(0.045, Double(backspaceCount) * 0.008 + 0.02)
        pasteWithTransientClipboard(insertion, afterDelay: delay, keepInClipboard: keepInClipboard, beforePaste: {
            for _ in 0..<backspaceCount {
                self.simulateKeystroke(virtualKey: 0x33)
            }
        }, completion: completion)
    }

    /// Writes `text` to the transient pasteboard sharing `savedInsertPasteboardContents` so rapid
    /// insert/revision deltas never overwrite the user's original clipboard snapshot.
    /// When `keepInClipboard` is true, writes plain text without transient markers and skips restoration.
    private func pasteWithTransientClipboard(
        _ text: String,
        afterDelay delay: TimeInterval,
        keepInClipboard: Bool = false,
        beforePaste: (() -> Void)? = nil,
        completion: (() -> Void)? = nil
    ) {
        if keepInClipboard {
            writeToClipboardAndCancelRestore(text)
            beforePaste?()
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.simulatePaste()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    completion?()
                }
            }
            return
        }
        if savedInsertPasteboardContents == nil {
            savedInsertPasteboardContents = savePasteboard()
        }
        pendingInsertRestoreWorkItem?.cancel()
        let expectedChangeCount = TransientPasteboard.writeString(text)
        let restoreItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let savedContents = self.savedInsertPasteboardContents {
                TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: expectedChangeCount)
            }
            self.savedInsertPasteboardContents = nil
            self.pendingInsertRestoreWorkItem = nil
        }
        self.pendingInsertRestoreWorkItem = restoreItem
        beforePaste?()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.simulatePaste()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                completion?()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: restoreItem)
        }
    }

    private func simulatePaste() {
        NSLog("[LangSwitcher] Simulating ⌘V...")
        simulateKeystroke(virtualKey: 0x09, modifiers: .maskCommand) // V key
    }

    /// Simulate Cmd+Shift+Left to select from cursor to start of line
    private func simulateSelectToLineStart() {
        NSLog("[LangSwitcher] Simulating ⌘⇧←...")
        simulateKeystroke(virtualKey: 0x7B, modifiers: [.maskShift, .maskCommand]) // Left arrow + Cmd+Shift
    }

    /// Simulate Shift+Option+Left to select one word to the left
    private func simulateSelectWordLeft() {
        NSLog("[LangSwitcher] Simulating ⇧⌥←...")
        simulateKeystroke(virtualKey: 0x7B, modifiers: [.maskShift, .maskAlternate]) // Left arrow
    }

    /// Simulate Right arrow to deselect (move cursor to end of selection)
    private func simulateRightArrow() {
        NSLog("[LangSwitcher] Simulating →...")
        simulateKeystroke(virtualKey: 0x7C) // Right arrow, no modifiers
    }

    // MARK: - Thought Recovery Preview

    /// Select from the cursor to the start of the line and copy it, but keep
    /// the selection active instead of pasting. Used by the recovery preview,
    /// which decides what to paste while the user looks at the options. The
    /// caller must put the target app back in front before pasting or
    /// deselecting (the selection survives the app losing focus).
    func selectLineKeepingSelection() async -> String? {
        let pasteboard = NSPasteboard.general
        let savedContents = savePasteboard()

        NSLog("[LangSwitcher] selectLineKeepingSelection: selecting to line start...")
        simulateSelectToLineStart()
        try? await Task.sleep(nanoseconds: 150_000_000)

        let clearedChangeCount = pasteboard.clearContents()
        performCopy()
        try? await Task.sleep(nanoseconds: 150_000_000)
        let copiedChangeCount = pasteboard.changeCount

        guard let selectedText = pasteboard.string(forType: .string),
              !selectedText.isEmpty else {
            NSLog("[LangSwitcher] selectLineKeepingSelection: no text copied, deselecting")
            simulateRightArrow()
            TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: clearedChangeCount, pasteboard: pasteboard)
            return nil
        }

        NSLog("[LangSwitcher] selectLineKeepingSelection: copied (len=\(selectedText.count))")
        TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: copiedChangeCount, pasteboard: pasteboard)
        return selectedText
    }

    /// Paste `text` into the focused app, replacing the active selection.
    /// The caller is responsible for bringing the target app to the front.
    func pasteReplacingSelection(_ text: String) {
        let savedContents = savePasteboard()
        let expectedChangeCount = TransientPasteboard.writeString(text)
        NSLog("[LangSwitcher] pasteReplacingSelection (len=\(text.count))")
        simulatePaste()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            TransientPasteboard.restoreIfUnchanged(savedContents, expectedChangeCount: expectedChangeCount)
        }
    }

    struct PreparedReplacement: Equatable {
        let text: String
        let prependLeadingSpace: Bool
        let appendTrailingSpace: Bool
    }

    /// Prepares replacement text for clipboard paste.
    /// Only Microsoft Office apps (which strip spaces around words due to "Smart Cut and Paste")
    /// require typing boundary spaces via synthetic keystrokes. Standard macOS applications
    /// (browsers, Electron, chat apps, TextEdit) preserve clipboard spaces natively.
    static func prepareClipboardReplacement(for replacement: String, bundleID: String?) -> PreparedReplacement {
        let isSmartPasteApp = Self.isSmartPasteApp(bundleID: bundleID)
        let hasLeadingSpace = isSmartPasteApp && replacement.hasPrefix(" ")
        let hasTrailingSpace = isSmartPasteApp && replacement.hasSuffix(" ")

        var clipboardReplacement = replacement
        if hasLeadingSpace { clipboardReplacement = String(clipboardReplacement.dropFirst()) }
        if hasTrailingSpace && clipboardReplacement.hasSuffix(" ") { clipboardReplacement = String(clipboardReplacement.dropLast()) }

        return PreparedReplacement(
            text: clipboardReplacement,
            prependLeadingSpace: hasLeadingSpace,
            appendTrailingSpace: hasTrailingSpace
        )
    }

    /// Returns true when `replaceWithBackspaces` can inject text via synthetic
    /// Unicode keystrokes instead of touching the clipboard. Single-line short
    /// replacements (e.g. auto-capitalization or word layout fixes) avoid the
    /// Electron/Chromium Cmd+V vs. clipboard-restore race entirely.
    static func shouldUseDirectTypingForBackspaceReplacement(_ replacement: String) -> Bool {
        !replacement.isEmpty
            && replacement.count <= 64
            && !replacement.contains("\n")
            && !replacement.contains("\r")
    }

    /// Replaces trailing text using synthetic Backspace strokes followed by either
    /// direct Unicode typing (for short single-line text, avoiding clipboard races)
    /// or clipboard paste (for multi-line/long text).
    func replaceWithBackspaces(count: Int, replacement: String, completion: ((Bool) -> Void)? = nil) {
        guard count > 0, !replacement.isEmpty else {
            completion?(false)
            return
        }

        let delay = max(0.045, Double(count) * 0.008 + 0.02)

        if Self.shouldUseDirectTypingForBackspaceReplacement(replacement) {
            for _ in 0..<count {
                simulateKeystroke(virtualKey: 0x33) // Backspace key
            }

            enqueuePendingBackspacePaste(delay: delay) { [weak self] in
                guard let self else { completion?(false); return }
                self.typeTextDirectly(replacement)
                completion?(true)
            }
            return
        }

        let appBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let prepared = Self.prepareClipboardReplacement(for: replacement, bundleID: appBundleID)

        let pasteboard = NSPasteboard.general
        let savedContents = TransientPasteboard.snapshot(pasteboard: pasteboard)
        let revision = TransientPasteboard.writeString(prepared.text, pasteboard: pasteboard)

        for _ in 0..<count {
            simulateKeystroke(virtualKey: 0x33) // Backspace key
        }

        enqueuePendingBackspacePaste(delay: delay) { [weak self] in
            guard let self else { completion?(false); return }
            if prepared.prependLeadingSpace {
                self.simulateKeystroke(virtualKey: 0x31)
            }
            self.simulatePaste()
            let pastePostedAt = ProcessInfo.processInfo.systemUptime
            if prepared.appendTrailingSpace {
                self.simulateKeystroke(virtualKey: 0x31) // Space key
            }
            completion?(true)

            Self.schedulePasteboardRestore(
                savedContents,
                expectedChangeCount: revision,
                postedAt: pastePostedAt,
                pasteboard: pasteboard
            )
        }
    }

    static func isTailOfLargerWord(text: String, selection: CFRange, expected: String) -> Bool {
        let string = text as NSString
        let loc = selection.location

        let count = expected.utf16.count
        if count > 0, loc >= count, loc <= string.length {
            let range = NSRange(location: loc - count, length: count)
            if string.substring(with: range) == expected {
                if range.location > 0,
                   let preceding = (string.substring(to: range.location)).last,
                   preceding.isLetter || preceding.isNumber {
                    return true
                }
                return false
            }
        }

        // Also check if editor has word without trailing delimiter (e.g. space/newline/punctuation was not yet committed)
        if let last = expected.last, !last.isLetter && !last.isNumber {
            let trimmed = String(expected.dropLast())
            let trimmedCount = trimmed.utf16.count
            if trimmedCount > 0, loc >= trimmedCount, loc <= string.length {
                let range = NSRange(location: loc - trimmedCount, length: trimmedCount)
                if string.substring(with: range) == trimmed {
                    if range.location > 0,
                       let preceding = (string.substring(to: range.location)).last,
                       preceding.isLetter || preceding.isNumber {
                        return true
                    }
                    return false
                }
            }
        }

        return false
    }

    /// Backspaces are only safe when the complete expected suffix (including
    /// its delimiter) is visible at the current, collapsed caret. A snapshot
    /// without the delimiter may be stale: deleting one fewer character in
    /// that case can leave the original first letter before the replacement.
    func effectiveBackspaceCount(expected: String, target: ReplacementTarget) -> Int? {
        guard isCurrentReplacementTarget(target) else { return nil }
        var value: CFTypeRef?
        var selectionValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target.element, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String,
              AXUIElementCopyAttributeValue(target.element, kAXSelectedTextRangeAttribute as CFString, &selectionValue) == .success,
              let selectionValue, CFGetTypeID(selectionValue) == AXValueGetTypeID() else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(selectionValue as! AXValue, .cfRange, &selection) else { return nil }
        let sharedRange = copySharedCharacterRange(element: target.element)
        let effectiveSelection = Self.mapToEffectiveRange(
            selectedRange: selection,
            sharedRange: sharedRange,
            fullTextLength: (text as NSString).length
        )
        return Self.effectiveBackspaceCount(text: text, selection: effectiveSelection, expected: expected)
    }

    static func effectiveBackspaceCount(text: String, selection: CFRange, expected: String) -> Int? {
        guard verifiedSuffixRange(text: text, selection: selection, expected: expected) != nil else { return nil }
        return expected.count
    }

    /// Copy text to the clipboard without touching any app.
    func copyToPasteboard(_ text: String) {
        TransientPasteboard.writeString(text)
    }

    /// Collapse the still-active selection (right arrow) after the user
    /// cancelled the preview.
    func collapseSelection() {
        simulateRightArrow()
    }

    // MARK: - Pasteboard Save/Restore

    private func savePasteboard() -> [[(NSPasteboard.PasteboardType, Data)]] {
        TransientPasteboard.snapshot()
    }

    /// Default time to keep a replacement string on the pasteboard after `Cmd+V`.
    /// Electron/Chromium apps (e.g. ChatGPT) were observed reading the pasteboard
    /// 280–404ms after the synthetic paste event was posted.
    static let defaultPasteboardRestoreDwell: TimeInterval = 0.8

    /// Ensures the replacement text stays on the pasteboard for at least `minDwell`
    /// seconds after `Cmd+V` is posted so async editors (Electron, Chromium, WebKit,
    /// Terminal) never read back the restored previous clipboard contents.
    static func schedulePasteboardRestore(
        _ snapshot: [[(NSPasteboard.PasteboardType, Data)]],
        expectedChangeCount: Int,
        postedAt: TimeInterval,
        minDwell: TimeInterval = defaultPasteboardRestoreDwell,
        pasteboard: NSPasteboard = .general
    ) {
        let elapsed = ProcessInfo.processInfo.systemUptime - postedAt
        let remaining = max(0, minDwell - elapsed)
        if remaining == 0 {
            TransientPasteboard.restoreIfUnchanged(snapshot, expectedChangeCount: expectedChangeCount, pasteboard: pasteboard)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining) {
                TransientPasteboard.restoreIfUnchanged(snapshot, expectedChangeCount: expectedChangeCount, pasteboard: pasteboard)
            }
        }
    }
}


/// One receipt per paste. Physical input can request confirmation before the
/// next key is passed on, and queued timer checks cannot complete it twice.
