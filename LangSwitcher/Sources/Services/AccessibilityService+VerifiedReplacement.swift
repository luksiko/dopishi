import Foundation
import AppKit
import ApplicationServices

extension AccessibilityService {

    struct ReplacementTarget {
        let element: AXUIElement
        let processID: pid_t
    }

    func captureReplacementTarget() -> ReplacementTarget? {
        guard let element = focusedTextElement(), let app = NSWorkspace.shared.frontmostApplication else { return nil }
        // Appending at the caret only needs a readable insertion point. Web
        // editors can support paste while exposing AX selection as read-only.
        return ReplacementTarget(element: element, processID: app.processIdentifier)
    }

    func isCurrentReplacementTarget(_ target: ReplacementTarget) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processID,
              let element = focusedTextElement() else { return false }
        return CFEqual(element, target.element)
    }

    /// Direct AX replacement is synchronous and must be confirmed by reading
    /// the resulting text. An acknowledged setter may still be a no-op.
    func replaceVerifiedSuffix(_ expected: String, with replacement: String, target: ReplacementTarget,
                               preferPasteInWebEditors: Bool = false) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processID,
              let focused = focusedTextElement(), CFEqual(focused, target.element) else { return false }
        // Electron acknowledges AX writes before its renderer applies them.
        // Use the confirmed asynchronous selection/paste path instead.
        guard !preferPasteInWebEditors || !isElectronOrChromiumApp(pid: target.processID) else { return false }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(focused, kAXSelectedTextAttribute as CFString,
                                            &settable) == .success, settable.boolValue else { return false }
        var value: CFTypeRef?
        var selectionValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String,
              AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString,
                                            &selectionValue) == .success,
              let selectionValue, CFGetTypeID(selectionValue) == AXValueGetTypeID() else { return false }
        var selection = CFRange()
        guard AXValueGetValue(selectionValue as! AXValue, .cfRange, &selection) else { return false }
        let sharedRange = copySharedCharacterRange(element: focused)
        let effectiveSelection = Self.mapToEffectiveRange(
            selectedRange: selection,
            sharedRange: sharedRange,
            fullTextLength: (text as NSString).length
        )
        guard let plan = Self.verifiedSuffixRange(text: text, selection: effectiveSelection, expected: expected)
        else { return false }
        let targetLocation = (sharedRange != nil && selection.location >= sharedRange!.location)
            ? plan.location + sharedRange!.location
            : plan.location
        var range = CFRange(location: targetLocation, length: plan.length)
        guard let rangeValue = AXValueCreate(.cfRange, &range),
              AXUIElementSetAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString,
                                            rangeValue) == .success else { return false }
        // Recheck the editor's actual selection before replacing any content.
        var actual: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXSelectedTextAttribute as CFString, &actual) == .success,
              actual as? String == expected else {
            restoreSelectionIfUnchanged(focused, selectedRange: range, original: selection)
            return false
        }
        AXUIElementSetAttributeValue(focused, kAXSelectedTextAttribute as CFString, replacement as CFString)
        var updated: CFTypeRef?
        AXUIElementCopyAttributeValue(focused, kAXValueAttribute as CFString, &updated)
        guard Self.replacementWasApplied(original: text, range: plan, replacement: replacement,
                                         observed: updated as? String) else {
            // Never leave a word highlighted after an ignored/failed setter.
            restoreSelectionIfUnchanged(focused, selectedRange: range, original: selection)
            return false
        }
        let endLocation = targetLocation + (replacement as NSString).length
        var endRange = CFRange(location: endLocation, length: 0)
        if let rangeValue = AXValueCreate(.cfRange, &endRange) {
            AXUIElementSetAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString, rangeValue)
        }
        return true
    }

    /// Inserts text directly at the current insertion point (caret) without replacing existing content.
    func insertAtCaret(_ text: String, target: ReplacementTarget) -> Bool {
        guard isCurrentReplacementTarget(target) else { return false }
        let element = target.element
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else { return false }

        let result = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
        return result == .success
    }

    /// Append without selecting/replacing existing text. Contenteditable fields
    /// may expose a readable caret but no AXSelectedText or writable AX range.
    func pasteContinuationAtCaret(_ text: String, target: ReplacementTarget,
                                  onApplied: @escaping (Bool) -> Void) -> Bool {
        pendingSelection?.cancel()
        pendingPaste?.check(final: true)
        guard !text.isEmpty, isCurrentReplacementTarget(target) else { return false }
        let element = target.element
        let appBundleID = NSRunningApplication(processIdentifier: target.processID)?.bundleIdentifier
            ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let prepared = Self.prepareClipboardReplacement(for: text, bundleID: appBundleID)
        let source = CGEventSource(stateID: .hidSystemState)

        // If pure whitespace cannot be pasted via Cmd+V, send as synthetic keystroke.
        if (prepared.prependLeadingSpace || prepared.appendTrailingSpace) && prepared.text.isEmpty {
            guard let spaceDown = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: true),
                  let spaceUp = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: false) else { return false }
            spaceDown.flags = []
            spaceUp.flags = []
            spaceDown.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
            spaceUp.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
            spaceDown.post(tap: .cgAnnotatedSessionEventTap)
            spaceUp.post(tap: .cgAnnotatedSessionEventTap)
            onApplied(true)
            return true
        }

        func caret() -> Int? {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXValueGetTypeID() {
                var range = CFRange()
                if AXValueGetValue(value as! AXValue, .cfRange, &range), range.length == 0 {
                    return range.location
                }
            }
            if let context = captureWebKitMarkerCaretContext(element: element, fieldIdentifier: "") {
                return context.caretLocation
            }
            return nil
        }
        func value() -> String? {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value)
            return (value as? String) ?? (value as? NSAttributedString)?.string
        }
        let originalCaret = caret()
        let original = value()
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false) else { return false }

        let pasteboard = NSPasteboard.general
        let saved = TransientPasteboard.snapshot(pasteboard: pasteboard)
        let revision = TransientPasteboard.writeString(prepared.text, pasteboard: pasteboard)
        let sent = Self.dispatchVerifiedPaste(to: target.processID, verifySelection: {
            self.isCurrentReplacementTarget(target) && (originalCaret == nil || caret() == originalCaret)
                && (original == nil || value() == original)
        }, post: { _ in
            if prepared.prependLeadingSpace {
                if let spaceDown = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: true),
                   let spaceUp = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: false) {
                    spaceDown.flags = []
                    spaceUp.flags = []
                    spaceDown.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
                    spaceUp.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
                    spaceDown.post(tap: .cgAnnotatedSessionEventTap)
                    spaceUp.post(tap: .cgAnnotatedSessionEventTap)
                }
            }
            for event in [down, up] {
                event.flags = .maskCommand
                event.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
                event.post(tap: .cgAnnotatedSessionEventTap)
            }
            if prepared.appendTrailingSpace {
                if let spaceDown = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: true),
                   let spaceUp = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: false) {
                    spaceDown.flags = []
                    spaceUp.flags = []
                    spaceDown.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
                    spaceUp.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
                    spaceDown.post(tap: .cgAnnotatedSessionEventTap)
                    spaceUp.post(tap: .cgAnnotatedSessionEventTap)
                }
            }
        })
        guard sent else {
            if pasteboard.changeCount == revision { TransientPasteboard.restore(saved, pasteboard: pasteboard) }
            return false
        }
        let pastePostedAt = ProcessInfo.processInfo.systemUptime
        let receipt = PasteConfirmation(applied: {
            if AutoCorrectionGate.isTerminalApp(bundleID: appBundleID) {
                return true
            }
            if let origCaret = originalCaret {
                return Self.continuationWasApplied(original: original, observed: value(),
                    caretBefore: origCaret, caretAfter: caret(), inserted: text)
            }
            // When the editor does not expose kAXSelectedTextRangeAttribute (e.g. Chromium/Electron custom webviews),
            // check kAXValueAttribute if available, otherwise consider the dispatched Cmd+V applied.
            if let orig = original, let obs = value() {
                return obs != orig && obs.count >= orig.count + text.count
            }
            return true
        }, finish: { [weak self] applied in
            guard let self else { return }
            self.pendingPaste = nil
            Self.schedulePasteboardRestore(
                saved,
                expectedChangeCount: revision,
                postedAt: pastePostedAt,
                pasteboard: pasteboard
            )
            onApplied(applied)
        })
        pendingPaste = receipt
        for attempt in 1...25 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(attempt) * 0.01) {
                receipt.check(final: attempt == 25)
            }
        }
        return true
    }

    static func continuationWasApplied(original: String?, observed: String?,
                                       caretBefore: Int, caretAfter: Int?, inserted: String) -> Bool {
        if let original, let observed {
            return replacementWasApplied(original: original,
                range: NSRange(location: caretBefore, length: 0), replacement: inserted,
                observed: observed, allowFollowingInput: true)
        }
        return caretAfter == caretBefore + inserted.utf16.count
    }

    /// Fallback for automatic word correction in editors with ignored AX setters.
    /// Re-read the text and focus before selecting anything; never send backspaces.
    func pasteVerifiedSuffix(_ expected: String, with replacement: String, target: ReplacementTarget,
                             completion: @escaping (Bool) -> Void,
                             onApplied: ((Bool) -> Void)? = nil) {
        // A stop/restart may have cancelled the old correction session while
        // its clipboard receipt is still pending. Finalize it before replacing it.
        pendingSelection?.cancel()
        pendingPaste?.check(final: true)
        guard isCurrentReplacementTarget(target) else { completion(false); return }
        let appBundleID = NSRunningApplication(processIdentifier: target.processID)?.bundleIdentifier
            ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let appBundleID, AutoCorrectionGate.isTerminalApp(bundleID: appBundleID) {
            guard let count = effectiveBackspaceCount(expected: expected, target: target) else {
                completion(false)
                return
            }
            replaceWithBackspaces(count: count, replacement: replacement) { applied in
                completion(applied)
                onApplied?(applied)
            }
            return
        }
        let element = target.element
        var value: CFTypeRef?
        var selectionValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String,
              AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString,
                                            &selectionValue) == .success,
              let selectionValue, CFGetTypeID(selectionValue) == AXValueGetTypeID() else { completion(false); return }
        var original = CFRange()
        guard AXValueGetValue(selectionValue as! AXValue, .cfRange, &original) else {
            completion(false); return
        }
        let sharedRange = copySharedCharacterRange(element: element)
        let effectiveSelection = Self.mapToEffectiveRange(
            selectedRange: original,
            sharedRange: sharedRange,
            fullTextLength: (text as NSString).length
        )
        let fallbackCaret = original.length == 0 ? original : CFRange(location: original.location + original.length, length: 0)

        let plan: NSRange
        if effectiveSelection.length == 0 {
            guard let suffixPlan = Self.verifiedSuffixRange(text: text, selection: effectiveSelection, expected: expected) else {
                completion(false); return
            }
            plan = suffixPlan
        } else if effectiveSelection.length == expected.utf16.count {
            // Text is already selected (e.g. from replaceVerifiedSuffix attempt)
            var selected: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected) == .success,
                  selected as? String == expected else {
                completion(false); return
            }
            plan = NSRange(location: effectiveSelection.location, length: effectiveSelection.length)
        } else {
            completion(false); return
        }

        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false) else {
            completion(false); return
        }
        let targetLocation = (sharedRange != nil && original.location >= sharedRange!.location)
            ? plan.location + sharedRange!.location
            : plan.location
        var range = CFRange(location: targetLocation, length: plan.length)
        if Self.requiresSelectionWrite(original: original, replacementRange: NSRange(location: targetLocation, length: plan.length)) {
            guard let rangeValue = AXValueCreate(.cfRange, &range),
                  AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, rangeValue) == .success else {
                completion(false); return
            }
        }
        // AX range changes can arrive asynchronously in Chromium editors.
        // Wait for the exact text AND range before touching the clipboard.
        let selectionConfirmation = PasteConfirmation(applied: { [self] in
            guard isCurrentReplacementTarget(target) else { return false }
            var observed: CFTypeRef?
            var selected: CFTypeRef?
            var selectedRange: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &observed) == .success,
               let obs = observed as? String, obs != text {
                return false
            }
            guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected) == .success,
                  selected as? String == expected,
                  AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selectedRange) == .success,
                  let selectedRange, CFGetTypeID(selectedRange) == AXValueGetTypeID() else { return false }
            var current = CFRange()
            return AXValueGetValue(selectedRange as! AXValue, .cfRange, &current)
                && current.location == range.location && current.length == range.length
        }, finish: { [self] ready in
            pendingSelection = nil
            guard ready else {
                if isCurrentReplacementTarget(target) {
                    restoreSelectionIfUnchanged(element, selectedRange: range, original: fallbackCaret)
                }
                completion(false)
                return
            }
            let appBundleID = NSRunningApplication(processIdentifier: target.processID)?.bundleIdentifier
                ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let prepared = Self.prepareClipboardReplacement(for: replacement, bundleID: appBundleID)

            let pasteboard = NSPasteboard.general
            let saved = TransientPasteboard.snapshot(pasteboard: pasteboard)
            let pasteboardRevision = TransientPasteboard.writeString(prepared.text, pasteboard: pasteboard)
            let sent = Self.dispatchVerifiedPaste(to: target.processID, verifySelection: {
                guard self.isCurrentReplacementTarget(target) else { return false }
                var selectedText: CFTypeRef?
                var selectedRangeValue: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedText) == .success,
                      selectedText as? String == expected,
                      AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selectedRangeValue) == .success,
                      let selectedRangeValue, CFGetTypeID(selectedRangeValue) == AXValueGetTypeID() else { return false }
                var currentRange = CFRange()
                return AXValueGetValue(selectedRangeValue as! AXValue, .cfRange, &currentRange)
                    && currentRange.location == range.location && currentRange.length == range.length
            }, post: { _ in
                if prepared.prependLeadingSpace {
                    if let spaceDown = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: true),
                       let spaceUp = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: false) {
                        spaceDown.flags = []
                        spaceUp.flags = []
                        spaceDown.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
                        spaceUp.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
                        spaceDown.post(tap: .cgAnnotatedSessionEventTap)
                        spaceUp.post(tap: .cgAnnotatedSessionEventTap)
                    }
                }
                for event in [down, up] {
                    event.flags = .maskCommand
                    event.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
                    event.post(tap: .cgAnnotatedSessionEventTap)
                }
                if prepared.appendTrailingSpace {
                    if let spaceDown = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: true),
                       let spaceUp = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: false) {
                        spaceDown.flags = []
                        spaceUp.flags = []
                        spaceDown.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
                        spaceUp.setIntegerValueField(.eventSourceUserData, value: AutoCorrectionService.syntheticEventMarker)
                        spaceDown.post(tap: .cgAnnotatedSessionEventTap)
                        spaceUp.post(tap: .cgAnnotatedSessionEventTap)
                    }
                }
            })
            guard sent else {
                if pasteboard.changeCount == pasteboardRevision {
                    TransientPasteboard.restore(saved, pasteboard: pasteboard)
                }
                if isCurrentReplacementTarget(target) {
                    restoreSelectionIfUnchanged(element, selectedRange: range, original: fallbackCaret)
                }
                completion(false)
                return
            }
            let pastePostedAt = ProcessInfo.processInfo.systemUptime
            // Once verified selection was matched and paste was posted via Cmd+V,
            // notify completion immediately so layout can switch without lag.
            completion(true)

            let confirmation = PasteConfirmation(applied: {
                var observed: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &observed) == .success,
                   let obs = observed as? String {
                    return Self.replacementWasApplied(original: text, range: plan, replacement: replacement,
                                                      observed: obs, allowFollowingInput: true)
                }
                // When kAXValueAttribute is unsupported (Electron, Chromium, WebKit contenteditable),
                // the paste is considered applied once dispatched.
                return true
            }, finish: { [weak self] applied in
                guard let self else { return }
                self.pendingPaste = nil
                onApplied?(applied)
                var observed: CFTypeRef?
                AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &observed)
                if !applied, observed as? String == text, self.isCurrentReplacementTarget(target) {
                    self.restoreSelectionIfUnchanged(element, selectedRange: range, original: fallbackCaret)
                }
                // Keep replacement on pasteboard long enough for async editors to read Cmd+V.
                Self.schedulePasteboardRestore(
                    saved,
                    expectedChangeCount: pasteboardRevision,
                    postedAt: pastePostedAt,
                    pasteboard: pasteboard
                )
            })
            pendingPaste = confirmation
            // Usually confirm within a few milliseconds, rather than leaving the
            // layout and correction state pending for a fixed 100 ms.
            for attempt in 1...20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(attempt) * 0.005) {
                    confirmation.check(final: attempt == 20)
                }
            }
        })
        pendingSelection = selectionConfirmation
        selectionConfirmation.check()
        for attempt in 1...20 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(attempt) * 0.005) {
                selectionConfirmation.check(final: attempt == 20)
            }
        }
    }

    static func requiresSelectionWrite(original: CFRange, replacementRange: NSRange) -> Bool {
        original.length == 0 && replacementRange.length > 0
    }

    static func dispatchVerifiedPaste(to processID: pid_t, verifySelection: () -> Bool,
                                      post: (pid_t) -> Void) -> Bool {
        guard verifySelection() else { return false }
        post(processID)
        return true
    }

    static func replacementWasApplied(original: String, range: NSRange,
                                      replacement: String, observed: String?,
                                      allowFollowingInput: Bool = false) -> Bool {
        let originalString = original as NSString
        guard range.location != NSNotFound, range.location >= 0, range.length >= 0,
              range.location <= originalString.length,
              range.length <= originalString.length - range.location,
              let observed else { return false }
        let expected = originalString.replacingCharacters(in: range, with: replacement)
        guard allowFollowingInput else { return observed == expected }
        let prefix = originalString.substring(to: range.location) + replacement
        let suffix = originalString.substring(from: range.location + range.length)
        return observed.hasPrefix(prefix) && observed.hasSuffix(suffix)
            && observed.utf16.count >= prefix.utf16.count + suffix.utf16.count
    }

    func restoreSelectionIfUnchanged(_ element: AXUIElement, selectedRange: CFRange, original: CFRange) {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return }
        var current = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &current),
              current.location == selectedRange.location, current.length == selectedRange.length else { return }
        var original = original
        if let range = AXValueCreate(.cfRange, &original) {
            AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, range)
        }
    }

    static func verifiedSuffixRange(text: String, selection: CFRange, expected: String) -> NSRange? {
        let string = text as NSString
        let count = expected.utf16.count
        guard count > 0, selection.length == 0, selection.location >= count,
              selection.location <= string.length else { return nil }
        let range = NSRange(location: selection.location - count, length: count)
        guard string.substring(with: range) == expected else { return nil }
        // A stale buffer must not match the tail of a larger word.
        if range.location > 0,
           let preceding = (string.substring(to: range.location)).last,
           preceding.isLetter || preceding.isNumber { return nil }
        return range
    }

}

final class PasteConfirmation {
    private let applied: () -> Bool
    private let finish: (Bool) -> Void
    private var finished = false

    init(applied: @escaping () -> Bool, finish: @escaping (Bool) -> Void) {
        self.applied = applied
        self.finish = finish
    }

    /// Cancel selection preparation without authorizing a paste, even if the
    /// renderer has just acknowledged the range as a physical key arrives.
    func cancel() {
        guard !finished else { return }
        finished = true
        finish(false)
    }

    func check(final: Bool = false) {
        guard !finished else { return }
        let success = applied()
        guard success || final else { return }
        finished = true
        finish(success)
    }
}
