import Foundation
import AppKit

// MARK: - Ghost Text Overlay Controller
// Manages the floating transparent panel that renders inline ghost text at the caret.

@MainActor
final class GhostTextOverlayController: NSObject {

    private var presentationRevision = 0
    private var panel: NSPanel?
    private var textView: GhostTextView?
    private(set) var currentSuffix: String = ""
    private(set) var currentCandidate: AutocompletionCandidate?
    private(set) var lastCaretRect: CGRect?
    private(set) var lastFieldRect: CGRect?
    private var lastBundleID: String?
    private(set) var lastLineSpacing: CGFloat?
    private(set) var pendingCaretAnchor: CGRect?
    private var pendingCaretPollTask: Task<Void, Never>?
    private var pendingCaretPollDeadline: Date?

    var isVisible: Bool {
        panel?.isVisible == true
    }

    var panelFrame: NSRect? {
        panel?.frame
    }

    override init() {
        super.init()
    }

    func show(
        candidate: AutocompletionCandidate,
        suffix: String,
        caretRect: CGRect?,
        fieldRect: CGRect? = nil,
        caretProvider: (() -> CGRect?)? = nil,
        bundleID: String? = nil,
        lineSpacing: CGFloat? = nil
    ) {
        guard !suffix.isEmpty else {
            hide()
            return
        }

        if let fieldRect = fieldRect {
            lastFieldRect = fieldRect
        }
        if let bundleID = bundleID {
            lastBundleID = bundleID
        }
        if let lineSpacing = lineSpacing {
            lastLineSpacing = lineSpacing
        }

        self.currentCandidate = candidate
        self.currentSuffix = suffix

        let previousAnchor = pendingCaretAnchor
        let initialCaret = Self.isValidCaretRect(caretRect) ? caretRect : (Self.isValidCaretRect(lastCaretRect) ? lastCaretRect : nil)

        if let initialCaret = initialCaret {
            let isStaleAnchor = previousAnchor != nil && Self.isCaretEqual(initialCaret, previousAnchor)

            if isStaleAnchor, let provider = caretProvider {
                // The caret bounds haven't moved yet after keystroke (typical in Electron apps like VS Code, Slack).
                // Update the text view content immediately and resize the panel so longer suffixes are never clipped.
                if let p = panel, p.isVisible, let tv = textView {
                    let screen = NSScreen.screens.first(where: { $0.frame.intersects(initialCaret) })
                        ?? NSScreen.main ?? NSScreen.screens.first
                    if let screen = screen,
                       let geometry = Self.computeLayoutGeometry(caret: initialCaret, fieldRect: lastFieldRect, visibleFrame: screen.visibleFrame) {
                        tv.update(
                            text: suffix,
                            customFont: tv.customFont,
                            fontSize: tv.fontSize,
                            lineSpacing: tv.lineSpacing,
                            firstLineHeadIndent: geometry.firstLineHeadIndent
                        )
                        let fittingSize = tv.idealSize(maxWidth: geometry.containerWidth)
                        let fontLineHeight = tv.layoutManager.defaultLineHeight(for: tv.activeFont)
                        let fontCenter = (tv.activeFont.ascender + tv.activeFont.descender) / 2
                        let caretBaseline = initialCaret.midY - fontCenter
                        let nextLineDrop: CGFloat = geometry.startsOnNextLine ? (fontLineHeight + tv.lineSpacing) : 0
                        let targetFirstLineBaseline = caretBaseline - nextLineDrop
                        var frame = p.frame
                        frame.origin.x = geometry.originX
                        frame.origin.y = round(targetFirstLineBaseline - (fittingSize.height - tv.baselineOffsetFromTop))
                        frame.size = CGSize(width: min(fittingSize.width, geometry.containerWidth), height: fittingSize.height)
                        if p.frame != frame {
                            p.setFrame(frame, display: true)
                        }
                    }
                }
                startPendingCaretPoll(anchor: initialCaret, provider: provider)
            } else {
                cancelPendingCaretPoll()
                pendingCaretAnchor = initialCaret
                lastCaretRect = initialCaret
                positionAndDisplay(caret: initialCaret, suffix: suffix, fieldRect: fieldRect, bundleID: bundleID, lineSpacing: lineSpacing)
            }
        } else if let provider = caretProvider {
            // Initial caret rect not available yet (e.g. during fast typing in webviews).
            startPendingCaretPoll(anchor: nil, provider: provider)
        } else {
            hide()
        }
    }

    func positionAndDisplay(
        caret: CGRect,
        suffix: String,
        fieldRect: CGRect? = nil,
        bundleID: String? = nil,
        lineSpacing: CGFloat? = nil
    ) {
        if let fieldRect = fieldRect {
            lastFieldRect = fieldRect
        }
        if let bundleID = bundleID {
            lastBundleID = bundleID
        }
        if let lineSpacing = lineSpacing {
            lastLineSpacing = lineSpacing
        }
        let effectiveField = fieldRect ?? lastFieldRect
        let targetBundleID = bundleID ?? lastBundleID ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        let p = getOrCreatePanel()

        if textView == nil {
            let v = GhostTextView()
            p.contentView = v
            textView = v
        }

        guard let tv = textView else { return }

        var customFont = EditorFontCustomizer.shared.font(for: targetBundleID, caretHeight: caret.height)
        if customFont == nil && EditorFontCustomizer.isCodeEditorOrTerminal(bundleID: targetBundleID) {
            let fallbackSize: CGFloat
            if caret.height > 10, caret.height < 40 {
                fallbackSize = max(11.0, min(24.0, caret.height - 3.0))
            } else {
                fallbackSize = 13.5
            }
            customFont = NSFont.monospacedSystemFont(ofSize: fallbackSize, weight: .regular)
        }

        let resolvedFontSize: CGFloat
        if let font = customFont {
            resolvedFontSize = font.pointSize
        } else if caret.height > 8, caret.height < 120 {
            // Proportional font line-height scaling: font point size is typically ~76% of line height
            resolvedFontSize = max(11.0, min(64.0, round(caret.height * 0.76)))
        } else {
            resolvedFontSize = 13.5
        }

        let fontForMetrics = customFont ?? NSFont.systemFont(ofSize: resolvedFontSize, weight: .regular)
        let fontLineHeight = tv.layoutManager.defaultLineHeight(for: fontForMetrics)
        let hostLineHeight = caret.height
        let effectiveLineSpacing = lineSpacing ?? lastLineSpacing
        let targetLineSpacing = effectiveLineSpacing ?? max(0, hostLineHeight - fontLineHeight)

        // Ensure within screen visible frame
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(caret) })
            ?? NSScreen.main ?? NSScreen.screens.first else {
            hide()
            return
        }

        let vf = screen.visibleFrame
        guard let geometry = Self.computeLayoutGeometry(caret: caret, fieldRect: effectiveField, visibleFrame: vf) else {
            hide()
            return
        }

        tv.update(
            text: suffix,
            customFont: customFont,
            fontSize: resolvedFontSize,
            lineSpacing: targetLineSpacing,
            firstLineHeadIndent: geometry.firstLineHeadIndent
        )

        // Typographic baseline alignment:
        // In Cocoa screen coordinates (origin at bottom-left, y increasing upwards),
        // the caret spans the line height. With symmetric leading, the caret baseline is:
        // caretBaseline = caret.midY - (tv.activeFont.ascender + tv.activeFont.descender) / 2
        // Inside the flipped ghost text view, the glyph baseline is at tv.baselineOffsetFromTop from top.
        // Therefore, for the ghost text baseline to match targetFirstLineBaseline:
        // origin.y + fittingSize.height - tv.baselineOffsetFromTop = targetFirstLineBaseline
        let fontCenter = (tv.activeFont.ascender + tv.activeFont.descender) / 2
        let caretBaseline = caret.midY - fontCenter
        let nextLineDrop: CGFloat = geometry.startsOnNextLine ? (fontLineHeight + targetLineSpacing) : 0
        let targetFirstLineBaseline = caretBaseline - nextLineDrop

        let fittingSize = tv.idealSize(maxWidth: geometry.containerWidth)
        var origin = CGPoint(
            x: geometry.originX,
            y: round(targetFirstLineBaseline - (fittingSize.height - tv.baselineOffsetFromTop))
        )

        var panelSize = fittingSize
        panelSize.width = min(fittingSize.width, geometry.containerWidth)

        if origin.y < vf.minY {
            origin.y = vf.minY + 2
        }
        if origin.y + panelSize.height > vf.maxY {
            origin.y = vf.maxY - panelSize.height - 2
        }

        let newFrame = NSRect(origin: origin, size: panelSize)
        if p.frame != newFrame {
            p.setFrame(newFrame, display: true)
        }
        if !p.isVisible {
            p.orderFrontRegardless()
        }
    }

    struct OverlayLayoutGeometry: Equatable {
        let originX: CGFloat
        let containerWidth: CGFloat
        let firstLineHeadIndent: CGFloat
        let startsOnNextLine: Bool
    }

    /// Computes Cotypist-style full-width wrapping geometry:
    /// When `fieldRect` brackets the caret, the transparent panel spans from the field's left edge
    /// to its right edge, using `firstLineHeadIndent = caret.maxX - originX` so line 1 starts at
    /// the caret while wrapped continuation lines start at the field's left edge across full width.
    /// If the caret is too close to the right edge (`remainingOnFirstLine < 16`), the suggestion
    /// begins cleanly on the next line from `fieldRect.minX` with `firstLineHeadIndent = 0`.
    static func computeLayoutGeometry(
        caret: CGRect,
        fieldRect: CGRect?,
        visibleFrame: CGRect
    ) -> OverlayLayoutGeometry? {
        if let f = fieldRect,
           f.width >= 32,
           f.minX <= caret.maxX + 4,
           f.maxX >= caret.minX - 4 {
            let leftEdge = max(visibleFrame.minX + 2, f.minX)
            let rightEdge = min(visibleFrame.maxX - 2, f.maxX - 4)
            let width = rightEdge - leftEdge
            guard width >= 16 else { return nil }

            let remainingOnFirstLine = rightEdge - caret.maxX
            if remainingOnFirstLine < 16 {
                return OverlayLayoutGeometry(
                    originX: leftEdge,
                    containerWidth: width,
                    firstLineHeadIndent: 0,
                    startsOnNextLine: true
                )
            } else {
                let indent = max(0, caret.maxX - leftEdge)
                return OverlayLayoutGeometry(
                    originX: leftEdge,
                    containerWidth: width,
                    firstLineHeadIndent: indent,
                    startsOnNextLine: false
                )
            }
        }

        // Fallback when fieldRect is unavailable: anchor at caret.maxX up to screen right edge
        let originX = caret.maxX
        let width = (visibleFrame.maxX - 2) - originX
        guard width >= 16 else { return nil }
        return OverlayLayoutGeometry(
            originX: originX,
            containerWidth: width,
            firstLineHeadIndent: 0,
            startsOnNextLine: false
        )
    }

    func hide() {
        cancelPendingCaretPoll()
        presentationRevision &+= 1
        panel?.orderOut(nil)
        currentSuffix = ""
        currentCandidate = nil
        lastCaretRect = nil
        lastFieldRect = nil
        lastBundleID = nil
        lastLineSpacing = nil
        pendingCaretAnchor = nil
    }

    // MARK: - Caret Stabilization Polling Implementation

    func cancelPendingCaretPoll() {
        pendingCaretPollTask?.cancel()
        pendingCaretPollTask = nil
        pendingCaretPollDeadline = nil
    }

    func startPendingCaretPoll(anchor: CGRect?, provider: @escaping () -> CGRect?) {
        cancelPendingCaretPoll()

        let deadline = Date().addingTimeInterval(0.12) // 120ms hard timeout
        self.pendingCaretPollDeadline = deadline

        pendingCaretPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 12_000_000) // 12ms poll interval
                guard !Task.isCancelled, let self = self else { return }

                if let currentDeadline = self.pendingCaretPollDeadline, Date() >= currentDeadline {
                    if self.panel?.isVisible != true {
                        self.hide()
                    } else {
                        self.cancelPendingCaretPoll()
                    }
                    return
                }

                if let newRect = provider(), Self.isValidCaretRect(newRect) {
                    let hasResolved: Bool
                    if let anchor = anchor {
                        hasResolved = !Self.isCaretEqual(newRect, anchor)
                    } else {
                        hasResolved = true
                    }

                    if hasResolved {
                        self.pendingCaretAnchor = newRect
                        self.lastCaretRect = newRect
                        if !self.currentSuffix.isEmpty {
                            self.positionAndDisplay(caret: newRect, suffix: self.currentSuffix, lineSpacing: self.lastLineSpacing)
                        }
                        self.cancelPendingCaretPoll()
                        return
                    }
                }
            }
        }
    }

    static func isValidCaretRect(_ rect: CGRect?) -> Bool {
        guard let rect = rect, !rect.isEmpty, !rect.isNull else { return false }
        guard rect.width > 0 && rect.height > 0 else { return false }
        guard rect.origin.x.isFinite && rect.origin.y.isFinite else { return false }
        if rect.origin == .zero && rect.size.width <= 1.0 && rect.size.height <= 1.0 {
            return false
        }
        if rect.width > 40 || rect.height > 60 {
            return false
        }
        return true
    }

    static func isCaretEqual(_ a: CGRect?, _ b: CGRect?) -> Bool {
        guard let a = a, let b = b else { return a == nil && b == nil }
        return abs(a.origin.x - b.origin.x) < 0.5 &&
               abs(a.origin.y - b.origin.y) < 0.5 &&
               abs(a.size.width - b.size.width) < 0.5 &&
               abs(a.size.height - b.size.height) < 0.5
    }

    static func hasCaretAdvanced(from stale: CGRect?, to current: CGRect?) -> Bool {
        guard let current = current, isValidCaretRect(current) else { return false }
        guard let stale = stale, isValidCaretRect(stale) else { return true }
        if isCaretEqual(stale, current) { return false }
        if abs(current.origin.y - stale.origin.y) >= 4.0 { return true }
        return current.origin.x > stale.origin.x + 1.0
    }

    /// Retain a known continuation while AX catches up with the insertion.
    /// Immediately positions at estimated coordinates if available to avoid visual stutter,
    /// then refines position once real AX caret advances past the insertion point.
    func showContinuation(
        candidate: AutocompletionCandidate,
        suffix: String,
        staleAnchor: CGRect? = nil,
        estimatedCaret: CGRect? = nil,
        bundleID: String? = nil,
        caretProvider: @escaping () -> CGRect?,
        isCurrent: @escaping () -> Bool,
        lineSpacing: CGFloat? = nil
    ) {
        cancelPendingCaretPoll()
        guard !suffix.isEmpty else {
            hide()
            return
        }

        if let lineSpacing = lineSpacing {
            lastLineSpacing = lineSpacing
        }

        presentationRevision &+= 1
        currentCandidate = candidate
        currentSuffix = suffix

        // If estimatedCaret is provided, display IMMEDIATELY at the estimated position
        // so that the next word is seamlessly visible at the new cursor location.
        if let estimated = estimatedCaret, Self.isValidCaretRect(estimated) {
            self.pendingCaretAnchor = estimated
            self.lastCaretRect = estimated
            self.positionAndDisplay(caret: estimated, suffix: suffix, bundleID: bundleID, lineSpacing: lineSpacing)
        } else {
            panel?.orderOut(nil)
        }

        // Probe caretProvider synchronously once
        if let currentCaret = caretProvider(), Self.isValidCaretRect(currentCaret) {
            if Self.hasCaretAdvanced(from: staleAnchor, to: currentCaret) {
                self.pendingCaretAnchor = currentCaret
                self.lastCaretRect = currentCaret
                self.positionAndDisplay(caret: currentCaret, suffix: suffix, bundleID: bundleID, lineSpacing: lineSpacing)
                return
            }
        }

        let revision = presentationRevision
        let deadline = Date().addingTimeInterval(0.35)

        pendingCaretPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 12_000_000)
                guard !Task.isCancelled, let self = self else { return }
                guard self.presentationRevision == revision, isCurrent() else {
                    self.hide()
                    return
                }

                if let currentCaret = caretProvider(), Self.isValidCaretRect(currentCaret) {
                    if Self.hasCaretAdvanced(from: staleAnchor, to: currentCaret) {
                        self.cancelPendingCaretPoll()
                        self.pendingCaretAnchor = currentCaret
                        self.lastCaretRect = currentCaret
                        self.positionAndDisplay(caret: currentCaret, suffix: suffix, bundleID: bundleID, lineSpacing: lineSpacing)
                        return
                    }
                }

                if Date() >= deadline {
                    if self.panel?.isVisible != true, let estimated = estimatedCaret, Self.isValidCaretRect(estimated) {
                        self.cancelPendingCaretPoll()
                        self.pendingCaretAnchor = estimated
                        self.lastCaretRect = estimated
                        self.positionAndDisplay(caret: estimated, suffix: suffix, bundleID: bundleID, lineSpacing: lineSpacing)
                    } else if self.panel?.isVisible != true {
                        self.hide()
                    }
                    return
                }
            }
        }
    }

    private func getOrCreatePanel() -> NSPanel {
        if let existing = panel { return existing }

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 24),
            styleMask: [.nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = true // Allow clicks to pass straight into the text editor

        self.panel = p
        return p
    }
}

// MARK: - Rounded Background Layout Manager
// Dedicated layout manager matching Cotypist's architecture for single completion overlays.
// Handles line fragment padding, exact baseline alignment, and background/glyph rendering.
final class RoundedBackgroundLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(
        _ rectArray: UnsafePointer<NSRect>,
        count rectCount: Int,
        forCharacterRange charRange: NSRange,
        color: NSColor
    ) {
        guard rectCount > 0 else { return }
        color.setFill()
        for i in 0..<rectCount {
            let rect = rectArray[i]
            let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
            path.fill()
        }
    }
}

// MARK: - Native AppKit Ghost Text View
// Ultra-lightweight native view: 0 SwiftUI constraints, 0 recursion, zero overhead.
// Uses NSTextContainer + NSLayoutManager (RoundedBackgroundLayoutManager) for exact typography,
// baseline alignment, line fragment padding suppression, multiline word wrapping, and lineSpacing.
final class GhostTextView: NSView {
    override var isFlipped: Bool { true }

    private let textStorage = NSTextStorage()
    let layoutManager = RoundedBackgroundLayoutManager()
    let textContainer = NSTextContainer()
    private var isBatchUpdating = false

    var text: String = "" {
        didSet {
            updateTextStorage()
        }
    }

    var customFont: NSFont? {
        didSet {
            updateTextStorage()
        }
    }

    var fontSize: CGFloat = 13.5 {
        didSet {
            font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
            updateTextStorage()
        }
    }

    var lineSpacing: CGFloat = 0 {
        didSet {
            if oldValue != lineSpacing {
                updateTextStorage()
            }
        }
    }

    var firstLineHeadIndent: CGFloat = 0 {
        didSet {
            if oldValue != firstLineHeadIndent {
                updateTextStorage()
            }
        }
    }

    func update(
        text: String,
        customFont: NSFont?,
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        firstLineHeadIndent: CGFloat = 0
    ) {
        isBatchUpdating = true
        self.customFont = customFont
        self.fontSize = fontSize
        self.font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        self.lineSpacing = lineSpacing
        self.firstLineHeadIndent = firstLineHeadIndent
        self.text = text
        isBatchUpdating = false
        updateTextStorage()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTextStorage()
    }

    private var font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
    var activeFont: NSFont {
        customFont ?? font
    }

    var baselineOffsetFromTop: CGFloat {
        activeFont.ascender
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupTextSystem()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupTextSystem()
    }

    private func setupTextSystem() {
        textContainer.lineFragmentPadding = 0
        textContainer.lineBreakMode = .byWordWrapping
        textContainer.maximumNumberOfLines = 0
        textContainer.widthTracksTextView = false
        textContainer.heightTracksTextView = false

        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)
    }

    func textAttributes() -> [NSAttributedString.Key: Any] {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byWordWrapping
        if lineSpacing > 0 {
            paragraphStyle.lineSpacing = lineSpacing
        }
        if firstLineHeadIndent > 0 {
            paragraphStyle.firstLineHeadIndent = firstLineHeadIndent
            paragraphStyle.headIndent = 0
        }

        // Color bound to placeholderTextColor with light alpha, harsh black shadow removed
        let ghostColor = NSColor.placeholderTextColor.withAlphaComponent(0.85)

        return [
            .font: activeFont,
            .foregroundColor: ghostColor,
            .paragraphStyle: paragraphStyle
        ]
    }

    private func updateTextStorage() {
        guard !isBatchUpdating else { return }
        if text.isEmpty {
            textStorage.setAttributedString(NSAttributedString())
        } else {
            let baseAttributes = textAttributes()
            let attrString = NSMutableAttributedString(string: text, attributes: baseAttributes)

            // Match Cotypist behavior: reset firstLineHeadIndent to 0 for paragraphs after the first newline
            // so explicit multiline completions align to the left edge rather than the caret column.
            if firstLineHeadIndent > 0, let firstNewline = text.firstIndex(of: "\n") {
                let afterNewline = text.index(after: firstNewline)
                if afterNewline < text.endIndex,
                   let baseStyle = baseAttributes[.paragraphStyle] as? NSParagraphStyle,
                   let continuationStyle = baseStyle.mutableCopy() as? NSMutableParagraphStyle {
                    continuationStyle.firstLineHeadIndent = 0
                    let nsRange = NSRange(afterNewline..<text.endIndex, in: text)
                    attrString.addAttribute(.paragraphStyle, value: continuationStyle, range: nsRange)
                }
            }

            textStorage.setAttributedString(attrString)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !text.isEmpty, bounds.width > 0, bounds.height > 0 else { return }

        textContainer.size = bounds.size
        let glyphRange = layoutManager.glyphRange(for: textContainer)
        guard glyphRange.length > 0 else { return }

        layoutManager.drawBackground(forGlyphRange: glyphRange, at: .zero)
        layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: .zero)
    }

    func idealSize(maxWidth: CGFloat = CGFloat.greatestFiniteMagnitude) -> CGSize {
        guard !text.isEmpty else { return .zero }
        textContainer.size = NSSize(width: maxWidth, height: CGFloat.greatestFiniteMagnitude)
        _ = layoutManager.glyphRange(for: textContainer)
        let usedRect = layoutManager.usedRect(for: textContainer)
        let contentWidth = max(usedRect.maxX, firstLineHeadIndent)
        let contentHeight = max(usedRect.maxY, usedRect.height)
        return CGSize(width: min(maxWidth, ceil(contentWidth) + 4), height: max(16, ceil(contentHeight)))
    }
}

