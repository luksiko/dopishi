import Foundation
import AppKit
import ApplicationServices

extension AccessibilityService {

    // MARK: - Focused Field Inspection

    /// Role/subrole of the currently focused UI element, or nil when it
    /// cannot be determined (no AX permission, non-standard UI).
    /// Thin AX glue — policy lives in AutoCorrectionGate; callers fail
    /// closed on nil.
    func focusedFieldRole() -> (role: String?, subrole: String?)? {
        let axElement: AXUIElement
        if let element = focusedTextElement() {
            axElement = element
        } else {
            let system = AXUIElementCreateSystemWide()
            var directValue: CFTypeRef?
            if AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &directValue) != .success,
               let app = NSWorkspace.shared.frontmostApplication {
                AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                              kAXFocusedUIElementAttribute as CFString, &directValue)
            }
            guard let directValue, CFGetTypeID(directValue) == AXUIElementGetTypeID() else {
                NSLog("[LangSwitcher] focusedFieldRole: no confirmed text editor")
                return nil
            }
            axElement = directValue as! AXUIElement
        }
        var roleValue: CFTypeRef?
        AXUIElementCopyAttributeValue(axElement, kAXRoleAttribute as CFString, &roleValue)
        var subroleValue: CFTypeRef?
        AXUIElementCopyAttributeValue(axElement, kAXSubroleAttribute as CFString, &subroleValue)

        let role = roleValue as? String
        let subrole = subroleValue as? String
        NSLog("[LangSwitcher] focusedFieldRole: role='\(role ?? "nil")' subrole='\(subrole ?? "nil")'")
        return (role, subrole)
    }

    // MARK: - Caret Context Inspection

    // MARK: WebKit AXTextMarker Dynamic Bindings
    private typealias AXTextMarkerRangeCopyMarkerFunc = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    private typealias AXTextMarkerRangeCreateFunc = @convention(c) (CFAllocator?, CFTypeRef, CFTypeRef) -> Unmanaged<CFTypeRef>?

    private static let copyStartMarkerFn: AXTextMarkerRangeCopyMarkerFunc? = {
        guard let handle = dlopen(nil, RTLD_NOW) else { return nil }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "AXTextMarkerRangeCopyStartMarker") else { return nil }
        return unsafeBitCast(sym, to: AXTextMarkerRangeCopyMarkerFunc.self)
    }()

    private static let copyEndMarkerFn: AXTextMarkerRangeCopyMarkerFunc? = {
        guard let handle = dlopen(nil, RTLD_NOW) else { return nil }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "AXTextMarkerRangeCopyEndMarker") else { return nil }
        return unsafeBitCast(sym, to: AXTextMarkerRangeCopyMarkerFunc.self)
    }()

    private static let createRangeFn: AXTextMarkerRangeCreateFunc? = {
        guard let handle = dlopen(nil, RTLD_NOW) else { return nil }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "AXTextMarkerRangeCreate") else { return nil }
        return unsafeBitCast(sym, to: AXTextMarkerRangeCreateFunc.self)
    }()

    private func copyStartMarker(from range: CFTypeRef, element: AXUIElement) -> CFTypeRef? {
        if let fn = Self.copyStartMarkerFn, let marker = fn(range)?.takeRetainedValue() {
            return marker
        }
        var startRef: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(element, "AXStartTextMarkerForTextMarkerRange" as CFString, range, &startRef) == .success {
            return startRef
        }
        return nil
    }

    private func copyEndMarker(from range: CFTypeRef, element: AXUIElement) -> CFTypeRef? {
        if let fn = Self.copyEndMarkerFn, let marker = fn(range)?.takeRetainedValue() {
            return marker
        }
        var endRef: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(element, "AXEndTextMarkerForTextMarkerRange" as CFString, range, &endRef) == .success {
            return endRef
        }
        return nil
    }

    private func createMarkerRange(start: CFTypeRef, end: CFTypeRef, element: AXUIElement) -> CFTypeRef? {
        if let fn = Self.createRangeFn, let range = fn(kCFAllocatorDefault, start, end)?.takeRetainedValue() {
            return range
        }
        var rangeRef: CFTypeRef?
        let pair = [start, end] as CFArray
        if AXUIElementCopyParameterizedAttributeValue(element, "AXTextMarkerRangeForUnorderedTextMarkers" as CFString, pair, &rangeRef) == .success {
            return rangeRef
        }
        return nil
    }

    /// WebKit / Safari / Apple Mail / Google Docs context extraction using AXTextMarker and AXTextMarkerRange.
    /// Used when standard kAXSelectedTextRangeAttribute is unsupported or omitted by the web engine.
    func captureWebKitMarkerCaretContext(element: AXUIElement, fieldIdentifier: String, maxSurroundingLength: Int = 200) -> CaretContext? {
        var selectedMarkerRangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &selectedMarkerRangeRef) == .success,
              let selectedMarkerRange = selectedMarkerRangeRef else { return nil }

        var selectedTextRef: CFTypeRef?
        var selectedText = ""
        if AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString, selectedMarkerRange, &selectedTextRef) == .success,
           let str = selectedTextRef as? String {
            selectedText = str
        }

        guard let caretStartMarker = copyStartMarker(from: selectedMarkerRange, element: element),
              let caretEndMarker = copyEndMarker(from: selectedMarkerRange, element: element) else { return nil }

        // Scope bounds: Attempt paragraph first, then line, then full element boundaries
        var scopeStartMarker: CFTypeRef?
        var scopeEndMarker: CFTypeRef?

        var scopeRangeRef: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(element, "AXParagraphTextMarkerRangeForTextMarker" as CFString, selectedMarkerRange, &scopeRangeRef) == .success,
           let scopeRange = scopeRangeRef {
            scopeStartMarker = copyStartMarker(from: scopeRange, element: element)
            scopeEndMarker = copyEndMarker(from: scopeRange, element: element)
        }

        if scopeStartMarker == nil {
            if AXUIElementCopyParameterizedAttributeValue(element, "AXLineTextMarkerRangeForTextMarker" as CFString, selectedMarkerRange, &scopeRangeRef) == .success,
               let scopeRange = scopeRangeRef {
                scopeStartMarker = copyStartMarker(from: scopeRange, element: element)
                scopeEndMarker = copyEndMarker(from: scopeRange, element: element)
            }
        }

        if scopeStartMarker == nil {
            var docStartRef: CFTypeRef?
            var docEndRef: CFTypeRef?
            AXUIElementCopyAttributeValue(element, "AXStartTextMarker" as CFString, &docStartRef)
            AXUIElementCopyAttributeValue(element, "AXEndTextMarker" as CFString, &docEndRef)
            scopeStartMarker = docStartRef
            scopeEndMarker = docEndRef
        }

        var textBefore = ""
        if let start = scopeStartMarker,
           let rangeBefore = createMarkerRange(start: start, end: caretStartMarker, element: element) {
            var strRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString, rangeBefore, &strRef) == .success,
               let str = strRef as? String {
                textBefore = str
            }
        }

        var textAfter = ""
        if let end = scopeEndMarker,
           let rangeAfter = createMarkerRange(start: caretEndMarker, end: end, element: element) {
            var strRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString, rangeAfter, &strRef) == .success,
               let str = strRef as? String {
                textAfter = str
            }
        }

        if textBefore.count > maxSurroundingLength {
            textBefore = String(textBefore.suffix(maxSurroundingLength))
        }
        if textAfter.count > maxSurroundingLength {
            textAfter = String(textAfter.prefix(maxSurroundingLength))
        }

        return CaretContext(
            fieldIdentifier: fieldIdentifier,
            textBeforeCaret: textBefore,
            textAfterCaret: textAfter,
            selectedText: selectedText,
            caretLocation: textBefore.utf16.count,
            fullTextLength: textBefore.utf16.count + selectedText.utf16.count + textAfter.utf16.count
        )
    }

    /// Fast, lightweight identifier for currently focused text element.
    func focusedFieldIdentifier() -> String? {
        guard let element = focusedTextElement(),
              let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let bundleID = app.bundleIdentifier ?? "unknown"
        let pid = app.processIdentifier
        let elementHash = CFHash(element)
        return "\(bundleID):\(pid):\(elementHash)"
    }

    /// Returns the frontmost app name, bundle identifier, focused window title, and window AX element.
    /// Fast query (<0.1ms) used to ground AI completion prompts and enforce privacy gates.
    func activeWindowContext() -> (appName: String?, bundleID: String?, windowTitle: String?, windowElement: AXUIElement?) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return (nil, nil, nil, nil) }
        let appName = app.localizedName
        let bundleID = app.bundleIdentifier

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var windowRef: CFTypeRef?
        var windowTitle: String?
        var windowElement: AXUIElement?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
           let window = windowRef, CFGetTypeID(window) == AXUIElementGetTypeID() {
            let winEl = window as! AXUIElement
            windowElement = winEl
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(winEl, kAXTitleAttribute as CFString, &titleRef) == .success,
               let str = titleRef as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && !AutoCorrectionGate.containsSensitiveInformation(trimmed) {
                    windowTitle = String(trimmed.prefix(120))
                }
            }
        }
        return (appName, bundleID, windowTitle, windowElement)
    }

    /// Reads kAXSharedCharacterRangeAttribute from an element if present (e.g. Word tables, multi-container editors).
    func copySharedCharacterRange(element: AXUIElement) -> CFRange? {
        var sharedRangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSharedCharacterRangeAttribute as CFString, &sharedRangeRef) == .success,
           let val = sharedRangeRef, CFGetTypeID(val) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(val as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 {
                return range
            }
        }
        return nil
    }

    /// Captures the surrounding text before/after caret and identifies the focused field.
    /// When `preferCache` is true and valid typing prediction is cached, returns it with 0 AX IPC latency.
    func captureCaretContext(maxSurroundingLength: Int = 200, preferCache: Bool = false) -> CaretContext? {
        let uptime = ProcessInfo.processInfo.systemUptime
        if preferCache, let cached = extractionCache.getCachedContext(currentTime: uptime), !cached.textBeforeCaret.isEmpty {
            return cached
        }

        guard let element = focusedTextElement(),
              let app = NSWorkspace.shared.frontmostApplication else {
            extractionCache.recordFailure()
            return nil
        }

        let bundleID = app.bundleIdentifier ?? "unknown"
        let pid = app.processIdentifier
        let elementHash = CFHash(element)
        let fieldID = "\(bundleID):\(pid):\(elementHash)"

        // Terminal support: com.apple.Terminal (terminalLastPage) and xtermScreen (iTerm2, Ghostty, Alacritty, Warp)
        if AutoCorrectionGate.isTerminalApp(bundleID: bundleID) {
            let approach: TextExtractionApproach = (bundleID == "com.apple.Terminal") ? .terminalLastPage : .xtermScreen
            if let (termCtx, parsed) = captureTerminalCaretContext(element: element, bundleID: bundleID, approach: approach, maxSurroundingLength: maxSurroundingLength) {
                let bounds = resolveTerminalCaretBounds(element: element, bundleID: bundleID, approach: approach, promptText: termCtx.textBeforeCaret, parsedResult: parsed)
                extractionCache.update(
                    context: termCtx,
                    bundleID: bundleID,
                    elementHash: elementHash,
                    approach: approach,
                    caretRect: bounds?.caret,
                    fieldRect: bounds?.fieldRect,
                    estimatedCharWidth: 8.5,
                    time: uptime
                )
                return termCtx
            }
        }

        var rangeRef: CFTypeRef?
        var selectedRange = CFRange(location: 0, length: 0)
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           let rangeValue = rangeRef, CFGetTypeID(rangeValue) == AXValueGetTypeID(),
           AXValueGetValue(rangeValue as! AXValue, .cfRange, &selectedRange),
           selectedRange.location >= 0, selectedRange.length >= 0 {
            var selectedTextRef: CFTypeRef?
            var selectedText = ""
            if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedTextRef) == .success,
               let str = selectedTextRef as? String {
                selectedText = str
            }

            let sharedRange = copySharedCharacterRange(element: element)

            var valueRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
               let fullText = (valueRef as? String) ?? (valueRef as? NSAttributedString)?.string {
                let fullTextLength = (fullText as NSString).length
                let effectiveSelection = Self.mapToEffectiveRange(
                    selectedRange: selectedRange,
                    sharedRange: sharedRange,
                    fullTextLength: fullTextLength
                )

                // Do not silently clamp a stale AX caret into a newer, shorter value.
                guard effectiveSelection.location <= fullTextLength,
                      effectiveSelection.length <= fullTextLength - effectiveSelection.location else { return nil }
                let ctx = Self.makeCaretContext(fieldIdentifier: fieldID, text: fullText,
                                             selection: effectiveSelection, selectedText: selectedText,
                                             maxSurroundingLength: maxSurroundingLength)
                extractionCache.update(
                    context: ctx,
                    bundleID: bundleID,
                    elementHash: elementHash,
                    approach: .standardAX,
                    caretRect: nil,
                    fieldRect: nil,
                    estimatedCharWidth: 8.5,
                    time: uptime
                )
                return ctx
            }

            // Fallback: If kAXValueAttribute is unavailable (common in AppKit NSTextView, Xcode, etc.),
            // use parameterized attribute kAXStringForRangeParameterizedAttribute around the caret.
            let effectiveLocation: Int
            if let shared = sharedRange, selectedRange.location < shared.location {
                effectiveLocation = selectedRange.location + shared.location
            } else {
                effectiveLocation = selectedRange.location
            }
            let queryStart = max(0, effectiveLocation - maxSurroundingLength)
            let queryLength = (effectiveLocation - queryStart) + selectedRange.length + maxSurroundingLength
            var queryRange = CFRange(location: queryStart, length: queryLength)
            if let rangeValue = AXValueCreate(.cfRange, &queryRange) {
                var strRef: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, rangeValue, &strRef) == .success {
                    let chunk = (strRef as? String) ?? (strRef as? NSAttributedString)?.string
                    if let chunk = chunk, !chunk.isEmpty {
                        let caretOffsetInChunk = min(effectiveLocation - queryStart, (chunk as NSString).length)
                        let textBefore = (chunk as NSString).substring(to: caretOffsetInChunk)
                        let selLengthInChunk = min(selectedRange.length, (chunk as NSString).length - caretOffsetInChunk)
                        let textAfterStart = caretOffsetInChunk + selLengthInChunk
                        let textAfter = textAfterStart <= (chunk as NSString).length
                            ? (chunk as NSString).substring(from: textAfterStart)
                            : ""
                        let selText = selectedText.isEmpty && selLengthInChunk > 0
                            ? (chunk as NSString).substring(with: NSRange(location: caretOffsetInChunk, length: selLengthInChunk))
                            : selectedText

                        let ctx = CaretContext(
                            fieldIdentifier: fieldID,
                            textBeforeCaret: textBefore,
                            textAfterCaret: textAfter,
                            selectedText: selText,
                            caretLocation: selectedRange.location,
                            fullTextLength: max(selectedRange.location + (chunk as NSString).length - caretOffsetInChunk, (chunk as NSString).length)
                        )
                        extractionCache.update(
                            context: ctx,
                            bundleID: bundleID,
                            elementHash: elementHash,
                            approach: .standardAX,
                            caretRect: nil,
                            fieldRect: nil,
                            estimatedCharWidth: 8.5,
                            time: uptime
                        )
                        return ctx
                    }
                }
            }

            let ctx = CaretContext(
                fieldIdentifier: fieldID,
                textBeforeCaret: "",
                textAfterCaret: "",
                selectedText: selectedText,
                caretLocation: selectedRange.location,
                fullTextLength: 0
            )
            extractionCache.update(
                context: ctx,
                bundleID: bundleID,
                elementHash: elementHash,
                approach: .standardAX,
                caretRect: nil,
                fieldRect: nil,
                estimatedCharWidth: 8.5,
                time: uptime
            )
            return ctx
        }

        // WebKit / Safari / Apple Mail / Google Docs AXTextMarker fallback
        if let markerContext = captureWebKitMarkerCaretContext(element: element, fieldIdentifier: fieldID, maxSurroundingLength: maxSurroundingLength) {
            extractionCache.update(
                context: markerContext,
                bundleID: bundleID,
                elementHash: elementHash,
                approach: .webKitMarker,
                caretRect: nil,
                fieldRect: nil,
                estimatedCharWidth: 8.5,
                time: uptime
            )
            return markerContext
        }

        extractionCache.recordFailure()
        return nil
    }

    /// AX ranges and stored caret locations are UTF-16 offsets. Expand only
    /// the context window edges so a small window never splits an emoji.
    static func makeCaretContext(fieldIdentifier: String, text: String, selection: CFRange,
                                 selectedText: String, maxSurroundingLength: Int = 200) -> CaretContext {
        let string = text as NSString
        let count = string.length
        let caret = max(0, min(selection.location, count))
        let selectionEnd = caret + min(max(0, selection.length), count - caret)
        let limit = min(max(0, maxSurroundingLength), count)
        var start = caret - min(caret, limit)
        var end = selectionEnd + min(count - selectionEnd, limit)
        if start < caret { start = string.rangeOfComposedCharacterSequence(at: start).location }
        if end > selectionEnd {
            let last = string.rangeOfComposedCharacterSequence(at: end - 1)
            end = last.location + last.length
        }
        return CaretContext(fieldIdentifier: fieldIdentifier,
            textBeforeCaret: string.substring(with: NSRange(location: start, length: caret - start)),
            textAfterCaret: string.substring(with: NSRange(location: selectionEnd, length: end - selectionEnd)),
            selectedText: selectionEnd > caret
                ? string.substring(with: NSRange(location: caret, length: selectionEnd - caret)) : selectedText,
            caretLocation: caret, fullTextLength: count)
    }

    // MARK: - Caret Positioning

    /// Retrieves both the measured caret insertion rect and the enclosing input field bounds
    /// converted to Cocoa screen coordinates (`primaryScreenMaxY - pt.y - sz.height`).
    func caretAndFieldBounds(preferCache: Bool = false) -> (caret: CGRect, fieldRect: CGRect?)? {
        let uptime = ProcessInfo.processInfo.systemUptime
        if preferCache, let cached = extractionCache.getCachedCaretBounds(currentTime: uptime) {
            return cached
        }

        guard let element = focusedTextElement(), let primaryScreen = NSScreen.screens.first else {
            extractionCache.recordFailure()
            return nil
        }
        let frontmostID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        // Terminal cursor resolution fallback
        if let frontmostID, AutoCorrectionGate.isTerminalApp(bundleID: frontmostID) {
            let approach: TextExtractionApproach = (frontmostID == "com.apple.Terminal") ? .terminalLastPage : .xtermScreen
            let promptText = extractionCache.currentRecord?.textBeforeCaret
            if let bounds = resolveTerminalCaretBounds(element: element, bundleID: frontmostID, approach: approach, promptText: promptText) {
                if var rec = extractionCache.currentRecord {
                    rec.caretRect = bounds.caret
                    rec.fieldRect = bounds.fieldRect
                    extractionCache.update(
                        context: rec.toCaretContext(),
                        bundleID: frontmostID,
                        elementHash: rec.elementHash,
                        approach: approach,
                        caretRect: bounds.caret,
                        fieldRect: bounds.fieldRect,
                        estimatedCharWidth: rec.estimatedCharWidth,
                        time: uptime
                    )
                }
                return bounds
            }
        }

        var selectedValue: CFTypeRef?
        var selectedRange: CFRange?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString,
                                         &selectedValue) == .success,
           let value = selectedValue, CFGetTypeID(value) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(value as! AXValue, .cfRange, &range) { selectedRange = range }
        }
        let sharedRange = copySharedCharacterRange(element: element)
        let primaryScreenMaxY = primaryScreen.frame.maxY
        let caret = Self.resolveCaretBounds(selectedRange: selectedRange,
            primaryScreenMaxY: primaryScreenMaxY,
            rangeBounds: { query in
                var q = query
                guard let value = AXValueCreate(.cfRange, &q) else { return nil }
                if let rect = self.parameterizedRect(element, attribute: kAXBoundsForRangeParameterizedAttribute as String,
                                                     parameter: value) {
                    return rect
                }
                // Handle Word table & complex element shared character range mapping:
                if let shared = sharedRange {
                    let altRange: CFRange
                    if q.location >= shared.location {
                        altRange = CFRange(location: q.location - shared.location, length: q.length)
                    } else {
                        altRange = CFRange(location: q.location + shared.location, length: q.length)
                    }
                    var alt = altRange
                    if let altVal = AXValueCreate(.cfRange, &alt),
                       let altRect = self.parameterizedRect(element, attribute: kAXBoundsForRangeParameterizedAttribute as String,
                                                            parameter: altVal) {
                        return altRect
                    }
                }
                return nil
            }, markerBounds: { self.selectedMarkerCaretBounds(element) })
        guard let caret, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(caret) }) else {
            extractionCache.recordFailure()
            return nil
        }
        let adjustedCaret = Self.adjustCaretForApp(caret: caret, bundleID: frontmostID)

        var fieldRect: CGRect?
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
           AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
           let position = positionValue, let size = sizeValue,
           CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() {
            var pt = CGPoint.zero
            var sz = CGSize.zero
            if AXValueGetValue(position as! AXValue, .cgPoint, &pt),
               AXValueGetValue(size as! AXValue, .cgSize, &sz),
               pt.x.isFinite, pt.y.isFinite, sz.width.isFinite, sz.height.isFinite,
               sz.width > 0, sz.height > 0 {
                fieldRect = CGRect(x: pt.x, y: primaryScreenMaxY - pt.y - sz.height,
                                   width: sz.width, height: sz.height)
            }
        }

        if var rec = extractionCache.currentRecord, let frontmostID {
            extractionCache.update(
                context: rec.toCaretContext(),
                bundleID: frontmostID,
                elementHash: rec.elementHash,
                approach: rec.approach,
                caretRect: adjustedCaret,
                fieldRect: fieldRect,
                estimatedCharWidth: rec.estimatedCharWidth,
                time: uptime
            )
        }

        return (caret: adjustedCaret, fieldRect: fieldRect)
    }

    /// Only return measured insertion bounds. Field bounds and mouse location
    /// are not cursor positions and must never anchor inline suggestions.
    func caretScreenRect(preferCache: Bool = false) -> CGRect? {
        caretAndFieldBounds(preferCache: preferCache)?.caret
    }

    // MARK: - Terminal Text & Caret Extraction
    
    /// Extracts the terminal screen text or command prompt from Apple Terminal or xterm-based emulators.
    func captureTerminalCaretContext(
        element: AXUIElement,
        bundleID: String,
        approach: TextExtractionApproach,
        maxSurroundingLength: Int = 200
    ) -> (context: CaretContext, parsed: TerminalPromptExtractor.TerminalExtractionResult)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        let elementHash = CFHash(element)
        let fieldID = "terminal:\(bundleID):\(pid):\(elementHash)"
        
        guard let screenText = extractTerminalScreenText(element: element) else { return nil }
        let parsed = TerminalPromptExtractor.parseTerminalBuffer(screenText)
        
        let command = parsed.currentCommand ?? ""
        let textBefore = String(command.suffix(maxSurroundingLength))
        let context = CaretContext(
            fieldIdentifier: fieldID,
            textBeforeCaret: textBefore,
            textAfterCaret: "",
            selectedText: "",
            caretLocation: textBefore.utf16.count,
            fullTextLength: textBefore.utf16.count
        )
        return (context: context, parsed: parsed)
    }
    
    /// Traverses terminal window and text view nodes to extract the visible terminal screen text.
    func extractTerminalScreenText(element: AXUIElement) -> String? {
        // 1. Direct value on element (e.g. Apple Terminal AXTextArea or iTerm2 view)
        var valueRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success {
            if let str = valueRef as? String, !str.isEmpty {
                return str
            } else if let attrStr = valueRef as? NSAttributedString, !attrStr.string.isEmpty {
                return attrStr.string
            }
        }
        
        // 2. Visible character range parameterized string
        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXVisibleCharacterRangeAttribute as CFString, &rangeRef) == .success,
           let rangeValue = rangeRef, CFGetTypeID(rangeValue) == AXValueGetTypeID() {
            var cfRange = CFRange(location: 0, length: 0)
            if AXValueGetValue(rangeValue as! AXValue, .cfRange, &cfRange), cfRange.length > 0 {
                let boundedLength = min(cfRange.length, 4000)
                var query = CFRange(location: cfRange.location, length: boundedLength)
                if let val = AXValueCreate(.cfRange, &query) {
                    var strRef: CFTypeRef?
                    if AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, val, &strRef) == .success {
                        if let s = strRef as? String, !s.isEmpty { return s }
                        if let attr = strRef as? NSAttributedString, !attr.string.isEmpty { return attr.string }
                    }
                }
            }
        }
        
        // 3. Inspect children of the element (e.g. AXScrollArea -> AXTextArea or AXGroup)
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children {
                var childVal: CFTypeRef?
                if AXUIElementCopyAttributeValue(child, kAXValueAttribute as CFString, &childVal) == .success {
                    if let s = childVal as? String, !s.isEmpty { return s }
                    if let attr = childVal as? NSAttributedString, !attr.string.isEmpty { return attr.string }
                }
            }
        }
        
        // 4. Description attribute fallback (used by some xterm emulators)
        var descRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXDescriptionAttribute as CFString, &descRef) == .success,
           let str = descRef as? String, !str.isEmpty {
            return str
        }
        
        return nil
    }

    /// Resolves caret bounds and viewport rect for terminal emulators.
    func resolveTerminalCaretBounds(
        element: AXUIElement,
        bundleID: String,
        approach: TextExtractionApproach,
        promptText: String?,
        parsedResult: TerminalPromptExtractor.TerminalExtractionResult? = nil
    ) -> (caret: CGRect, fieldRect: CGRect?)? {
        guard let primaryScreen = NSScreen.screens.first else { return nil }
        let primaryScreenMaxY = primaryScreen.frame.maxY
        
        // 1. Determine element frame
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        var pt = CGPoint.zero
        var sz = CGSize.zero
        
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
           AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
           let p = positionValue, let s = sizeValue,
           CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() {
            _ = AXValueGetValue(p as! AXValue, .cgPoint, &pt)
            _ = AXValueGetValue(s as! AXValue, .cgSize, &sz)
        }
        
        if sz.width <= 0 || sz.height <= 0 {
            // Try window level if element size is unpopulated
            var windowRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &windowRef) == .success,
               let win = windowRef, CFGetTypeID(win) == AXUIElementGetTypeID() {
                var wPos: CFTypeRef?
                var wSize: CFTypeRef?
                if AXUIElementCopyAttributeValue(win as! AXUIElement, kAXPositionAttribute as CFString, &wPos) == .success,
                   AXUIElementCopyAttributeValue(win as! AXUIElement, kAXSizeAttribute as CFString, &wSize) == .success,
                   let wp = wPos, let ws = wSize,
                   CFGetTypeID(wp) == AXValueGetTypeID(), CFGetTypeID(ws) == AXValueGetTypeID() {
                    _ = AXValueGetValue(wp as! AXValue, .cgPoint, &pt)
                    _ = AXValueGetValue(ws as! AXValue, .cgSize, &sz)
                }
            }
        }
        
        guard sz.width > 20, sz.height > 20 else { return nil }
        let fieldRect = CGRect(x: pt.x, y: primaryScreenMaxY - pt.y - sz.height, width: sz.width, height: sz.height)
        
        // 2. Try native parameterized range bounds if terminal supports it
        var query = CFRange(location: (promptText?.utf16.count ?? 0), length: 0)
        if let queryVal = AXValueCreate(.cfRange, &query),
           let rect = parameterizedRect(element, attribute: kAXBoundsForRangeParameterizedAttribute as String, parameter: queryVal),
           fieldRect.contains(CGPoint(x: rect.midX, y: rect.midY)) {
            return (caret: rect, fieldRect: fieldRect)
        }
        
        // 3. Monospace font cell prediction
        let font: NSFont = {
            if Thread.isMainThread {
                return MainActor.assumeIsolated {
                    EditorFontCustomizer.shared.font(for: bundleID, caretHeight: nil)
                        ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
                }
            } else {
                return NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            }
        }()
        
        let cellWidth: CGFloat = ("M" as NSString).size(withAttributes: [.font: font]).width
        let cellHeight: CGFloat = max(14, font.ascender - font.descender + font.leading)
        
        // Padding defaults: Apple Terminal ~10pt left / 6pt bottom, iTerm2 ~8pt left / 5pt bottom
        let paddingLeft: CGFloat = (bundleID == "com.apple.Terminal") ? 10.0 : 8.0
        let paddingBottom: CGFloat = (bundleID == "com.apple.Terminal") ? 6.0 : 5.0
        let paddingTop: CGFloat = (bundleID == "com.apple.Terminal") ? 6.0 : 4.0
        
        let parsed = parsedResult ?? {
            if let screenText = extractTerminalScreenText(element: element) {
                return TerminalPromptExtractor.parseTerminalBuffer(screenText)
            }
            return nil
        }()
        
        let column: Int
        if let parsed, parsed.cursorColumn > 0 {
            column = parsed.cursorColumn
        } else {
            let commandLen = promptText?.count ?? 0
            let promptPrefixLen = 2 // typical prompt marker "$ " or "❯ "
            column = promptPrefixLen + commandLen
        }
        
        let caretX = min(fieldRect.minX + paddingLeft + CGFloat(column) * cellWidth, fieldRect.maxX - 4)
        
        let caretY: CGFloat
        if let parsed, let lineIdx = parsed.promptLineIndex {
            let computedY = fieldRect.maxY - paddingTop - CGFloat(lineIdx + 1) * cellHeight
            caretY = max(fieldRect.minY + paddingBottom, min(computedY, fieldRect.maxY - paddingTop - cellHeight))
        } else {
            caretY = fieldRect.minY + paddingBottom
        }
        
        let caretRect = CGRect(x: caretX, y: caretY, width: 2, height: cellHeight)
        
        return (caret: caretRect, fieldRect: fieldRect)
    }

    /// App-specific coordinate corrections for applications with uncompensated container insets.
    static func adjustCaretForApp(caret: CGRect, bundleID: String?) -> CGRect {
        // Universal TextKit caret baseline resolution in `resolveCaretBounds` dynamically
        // aligns coordinates across all editors (Apple Notes, Telegram, TextEdit, Pages).
        return caret
    }

    /// Detects applications whose rich text / paste handlers strip trailing spaces (e.g. Microsoft Word Smart Cut and Paste).
    static func isSmartPasteApp(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return bundleID == "com.microsoft.Word"
            || bundleID == "com.microsoft.Powerpoint"
            || bundleID == "com.microsoft.Outlook"
            || bundleID == "com.microsoft.Excel"
            || bundleID == "com.microsoft.onenote.mac"
    }

    /// Popup fallback only. This is deliberately never used for inline text.
    func focusedFieldScreenRect() -> CGRect? {
        guard let element = focusedTextElement(), let screen = NSScreen.screens.first else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.05)
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let position = positionValue, let size = sizeValue,
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
              point.x.isFinite, point.y.isFinite, dimensions.width.isFinite, dimensions.height.isFinite,
              dimensions.width > 0, dimensions.height > 0 else { return nil }
        let rect = CGRect(x: point.x, y: screen.frame.maxY - point.y - dimensions.height,
                          width: dimensions.width, height: dimensions.height)
        guard let visible = NSScreen.screens.first(where: { $0.visibleFrame.intersects(rect) })?.visibleFrame else { return nil }
        return rect.intersection(visible)
    }

    /// Reads NSAccessibilityLineSpacingAttribute if supported by the host editor element.
    func focusedLineSpacing(element: AXUIElement? = nil) -> CGFloat? {
        guard let targetElement = element ?? focusedTextElement() else { return nil }
        AXUIElementSetMessagingTimeout(targetElement, 0.05)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(targetElement, "AXLineSpacing" as CFString, &value) == .success {
            if let num = value as? NSNumber {
                let val = CGFloat(num.doubleValue)
                if val > 0 && val < 100 {
                    return val
                }
            } else if let str = value as? String, let dbl = Double(str) {
                let val = CGFloat(dbl)
                if val > 0 && val < 100 {
                    return val
                }
            }
        }
        return nil
    }

    func focusedTextElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) != .success,
           let app = NSWorkspace.shared.frontmostApplication {
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appElement, 0.05)
            AXUIElementCopyAttributeValue(appElement,
                                          kAXFocusedUIElementAttribute as CFString, &value)
        }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let root = value as! AXUIElement
        AXUIElementSetMessagingTimeout(root, 0.05)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.04
        let resolved = Self.resolveFocusedTextNode(root: root, attributes: { element in
            AXUIElementSetMessagingTimeout(element, 0.05)
            var role: CFTypeRef?
            var subrole: CFTypeRef?
            var focused: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
            AXUIElementCopyAttributeValue(element, kAXFocusedAttribute as CFString, &focused)
            return (role as? String, subrole as? String, (focused as? Bool) == true)
        }, focusedChild: { element in
            AXUIElementSetMessagingTimeout(element, 0.05)
            var child: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString,
                                                &child) == .success,
                  let child, CFGetTypeID(child) == AXUIElementGetTypeID() else { return nil }
            return child as! AXUIElement
        }, children: { element in
            var children: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
            return children as? [AXUIElement] ?? []
        }, shouldContinue: { ProcessInfo.processInfo.systemUptime < deadline })

        if resolved == nil, let app = NSWorkspace.shared.frontmostApplication,
           AutoCorrectionGate.isTerminalApp(bundleID: app.bundleIdentifier) {
            return root
        }
        return resolved
    }

    /// Follow confirmed focus, including nested web editors, never a merely
    /// editable descendant. Bound the traversal and reject ambiguous focus.
    static func resolveFocusedTextNode<Node: Hashable>(
        root: Node, attributes: (Node) -> (role: String?, subrole: String?, focused: Bool),
        focusedChild: (Node) -> Node?, children: (Node) -> [Node],
        limit: Int = 128, shouldContinue: () -> Bool = { true }
    ) -> Node? {
        let leafTextRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXGenericElement", "AXParagraph", "AXCell"]
        var pending: [(Node, Bool)] = [(root, true)]
        var visited: Set<Node> = []
        var result: Node?
        var webAreaFallback: Node?
        while !pending.isEmpty {
            guard visited.count < limit, shouldContinue() else { break }
            let (node, linkedFocus) = pending.removeLast()
            guard visited.insert(node).inserted else { continue }
            let info = attributes(node)
            let confirmed = linkedFocus || info.focused
            if AutoCorrectionGate.isSecureField(role: info.role, subrole: info.subrole) {
                if confirmed { return nil }
                continue
            }
            if leafTextRoles.contains(info.role ?? "") {
                if confirmed {
                    guard result == nil || result == node else { return nil }
                    result = node
                }
                continue
            }
            if info.role == "AXWebArea" && confirmed && webAreaFallback == nil {
                webAreaFallback = node
            }
            if let child = focusedChild(node), child != node {
                pending.append((child, true))
                continue
            }
            if ["AXWindow", "AXGroup", "AXWebArea", "AXScrollArea", "AXSplitGroup", "AXTable", "AXRow", "AXLayoutArea", "AXLayoutItem"].contains(info.role ?? "") {
                pending.append(contentsOf: children(node).reversed().map { ($0, false) })
            }
        }
        return result ?? webAreaFallback
    }

    func prepareBrowserAccessibilityAsync(for app: NSRunningApplication) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.prepareBrowserAccessibility(for: app)
        }
    }

    /// Electron and Chromium document these attributes for third-party assistive applications.
    /// Request once per active process asynchronously on app activation, not on every keystroke.
    func prepareBrowserAccessibility(for app: NSRunningApplication? = nil) {
        guard let app = app ?? NSWorkspace.shared.frontmostApplication,
              AXIsProcessTrusted() else { return }

        let pid = app.processIdentifier
        electronPIDLock.lock()
        if preparedElectronPIDs.contains(pid) {
            electronPIDLock.unlock()
            return
        }
        electronPIDLock.unlock()

        let bundlePath = app.bundleURL?.path ?? ""
        let bundleID = app.bundleIdentifier ?? ""
        let isElectronOrChromium = bundlePath.contains("Electron") ||
                                   bundlePath.contains("Chrome") ||
                                   bundlePath.contains("Opera") ||
                                   bundlePath.contains("Brave") ||
                                   bundlePath.contains("Edge") ||
                                   bundlePath.contains("Arc") ||
                                   bundlePath.contains("Antigravity") ||
                                   bundleID.contains("antigravity") ||
                                   bundleID.contains("vscode") ||
                                   bundleID.contains("cursor") ||
                                   FileManager.default.fileExists(atPath: (app.bundleURL?.appendingPathComponent(
                                    "Contents/Frameworks/Electron Framework.framework").path) ?? "")

        guard isElectronOrChromium else { return }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        electronPIDLock.lock()
        preparedElectronPIDs.insert(pid)
        electronPIDLock.unlock()
    }

    private func parameterizedRect(_ element: AXUIElement, attribute: String, parameter: CFTypeRef) -> CGRect? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString, parameter, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(value as! AXValue, .cgRect, &rect) ? rect : nil
    }

    private func selectedMarkerCaretBounds(_ element: AXUIElement) -> CGRect? {
        var markerRange: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString,
                                           &markerRange) == .success, let markerRange else { return nil }
        // A selected span is not an insertion point. Require an empty marker string.
        var selectedText: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString,
            markerRange, &selectedText) == .success, let text = selectedText as? String, text.isEmpty else { return nil }
        return parameterizedRect(element, attribute: "AXBoundsForTextMarkerRange", parameter: markerRange)
    }

    /// Minimum vertical offset (in Cocoa points) between zero-length layout fragment top
    /// and actual character baseline to detect TextKit 2 insertion-point rendering anomaly.
    static let textKitBaselineAnomalyThreshold: CGFloat = 4.0

    static func resolveCaretBounds(selectedRange: CFRange?, primaryScreenMaxY: CGFloat,
                                   rangeBounds: (CFRange) -> CGRect?, markerBounds: () -> CGRect?) -> CGRect? {
        if let range = selectedRange {
            guard range.location >= 0, range.length == 0 else { return nil }
            let zeroBounds = rangeBounds(range)
            let prevBounds = range.location > 0 ? rangeBounds(CFRange(location: range.location - 1, length: 1)) : nil

            // 1. If preceding character is available, verify and compensate for TextKit 2 layout offset anomaly:
            // in Apple Notes and TextKit 2 apps, zero-length ranges return paragraph/layout fragment tops
            // (shifted up ~1 line height in screen space), while the preceding character's maxX strictly matches X.
            if let prev = prevBounds,
               let prevCaret = normalizedCaretBounds(prev, primaryScreenMaxY: primaryScreenMaxY, precedingCharacter: true) {
                if let zero = zeroBounds,
                   let zeroCaret = normalizedCaretBounds(zero, primaryScreenMaxY: primaryScreenMaxY, precedingCharacter: false) {
                    // Check if X coordinates align horizontally (same line, not a soft wrap)
                    if abs(zeroCaret.minX - prevCaret.minX) <= 1.5 {
                        // Same line: if zero-length Y is substantially higher than preceding char Y (TextKit 2 bug),
                        // use the true line baseline from preceding character.
                        if zeroCaret.origin.y > prevCaret.origin.y + textKitBaselineAnomalyThreshold {
                            return prevCaret
                        }
                        return zeroCaret
                    } else {
                        // Soft wrap or start of newline: check if succeeding character provides the true line baseline
                        if let next = rangeBounds(CFRange(location: range.location, length: 1)),
                           let nextCaret = normalizedCaretBounds(next, primaryScreenMaxY: primaryScreenMaxY, precedingCharacter: false),
                           abs(zeroCaret.minX - nextCaret.minX) <= 1.5,
                           zeroCaret.origin.y > nextCaret.origin.y + textKitBaselineAnomalyThreshold {
                            return nextCaret
                        }
                        return zeroCaret
                    }
                }
                return prevCaret
            }

            // 2. If at start of line (or document), check succeeding character (length: 1 at location)
            // for the same TextKit 2 top-offset anomaly.
            if let zero = zeroBounds,
               let zeroCaret = normalizedCaretBounds(zero, primaryScreenMaxY: primaryScreenMaxY, precedingCharacter: false) {
                if let next = rangeBounds(CFRange(location: range.location, length: 1)),
                   let nextCaret = normalizedCaretBounds(next, primaryScreenMaxY: primaryScreenMaxY, precedingCharacter: false) {
                    if abs(zeroCaret.minX - nextCaret.minX) <= 1.5,
                       zeroCaret.origin.y > nextCaret.origin.y + textKitBaselineAnomalyThreshold {
                        return nextCaret
                    }
                }
                return zeroCaret
            }
        }
        guard let bounds = markerBounds(), bounds.width <= 2 else { return nil }
        return normalizedCaretBounds(bounds, primaryScreenMaxY: primaryScreenMaxY, precedingCharacter: false)
    }

    static func normalizedCaretBounds(_ rect: CGRect, primaryScreenMaxY: CGFloat,
                                      precedingCharacter: Bool) -> CGRect? {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite,
              rect.width >= 0, rect.width <= 100, rect.height > 0, rect.height <= 80 else { return nil }
        return CGRect(x: precedingCharacter ? rect.maxX : rect.minX,
                      y: primaryScreenMaxY - rect.maxY, width: 1, height: rect.height)
    }

    /// Maps selected range to local element coordinates using kAXSharedCharacterRangeAttribute
    /// when the element represents a cell in a Microsoft Word table or complex multi-container layout.
    static func mapToEffectiveRange(
        selectedRange: CFRange,
        sharedRange: CFRange?,
        fullTextLength: Int? = nil
    ) -> CFRange {
        guard let shared = sharedRange, selectedRange.location >= shared.location else {
            return selectedRange
        }
        let localOffset = selectedRange.location - shared.location
        if let fullLen = fullTextLength {
            guard localOffset <= fullLen else { return selectedRange }
            return CFRange(location: localOffset, length: min(selectedRange.length, fullLen - localOffset))
        }
        return CFRange(location: localOffset, length: selectedRange.length)
    }

    /// Maps a local element range back to document coordinates using kAXSharedCharacterRangeAttribute
    /// if the host application expects document-relative range coordinates.
    static func mapToDocumentRange(
        localRange: CFRange,
        sharedRange: CFRange?
    ) -> CFRange {
        guard let shared = sharedRange else { return localRange }
        return CFRange(location: localRange.location + shared.location, length: localRange.length)
    }

}
