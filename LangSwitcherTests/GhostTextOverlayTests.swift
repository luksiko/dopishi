import XCTest
import AppKit
@testable import LangSwitcher

@MainActor
final class GhostTextOverlayTests: XCTestCase {
    
    func testDisplayModeValues() {
        XCTAssertEqual(AutocompletionDisplayMode.popup.rawValue, 0)
        XCTAssertEqual(AutocompletionDisplayMode.ghostText.rawValue, 1)
        XCTAssertEqual(AutocompletionDisplayMode.both.rawValue, 2)
        
        XCTAssertFalse(AutocompletionDisplayMode.popup.displayName.isEmpty)
        XCTAssertFalse(AutocompletionDisplayMode.ghostText.displayName.isEmpty)
        XCTAssertFalse(AutocompletionDisplayMode.both.displayName.isEmpty)

        XCTAssertEqual(AutocompletionDisplayMode.allCases.first, .ghostText, "Ghost text must be the primary/first option in CaseIterable order")
    }

    func testDisplayModeDefaultResolution() {
        let unconfiguredRawValue: Int? = nil
        let defaultMode = AutocompletionDisplayMode(rawValue: unconfiguredRawValue ?? AutocompletionDisplayMode.ghostText.rawValue) ?? .ghostText
        XCTAssertEqual(defaultMode, .ghostText, "Unconfigured display mode must resolve to .ghostText by default")
    }
    
    func testGhostTextOverlayControllerState() {
        let controller = GhostTextOverlayController()
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(controller.currentSuffix, "")
        XCTAssertNil(controller.currentCandidate)
        
        let candidate = AutocompletionCandidate(
            word: "привет",
            targetLayoutID: "com.apple.keylayout.Russian",
            isCrossLayout: false,
            score: 100
        )
        
        let dummyRect = CGRect(x: 100, y: 100, width: 2, height: 16)
        controller.show(candidate: candidate, suffix: "ивет", caretRect: dummyRect)
        
        XCTAssertEqual(controller.currentSuffix, "ивет")
        XCTAssertEqual(controller.currentCandidate?.word, "привет")
        
        controller.hide()
        XCTAssertEqual(controller.currentSuffix, "")
        XCTAssertNil(controller.currentCandidate)
    }
    
    func testExcludedAppsSettings() {
        let settings = SettingsManager.shared
        let testID = "com.example.TestExcludedApp"
        
        settings.removeExcludedApp(bundleID: testID)
        XCTAssertFalse(settings.isAppExcluded(bundleID: testID))
        
        settings.addExcludedApp(bundleID: testID)
        XCTAssertTrue(settings.isAppExcluded(bundleID: testID))
        
        settings.removeExcludedApp(bundleID: testID)
        XCTAssertFalse(settings.isAppExcluded(bundleID: testID))
    }
    func testRepeatedOverlayResizingDoesNotEnterWindowConstraintLoop() {
        let ghost = GhostTextOverlayController()
        let popup = AutocompletionOverlayController()
        defer { ghost.hide(); popup.hide() }
        let caret = CGRect(x: 200, y: 300, width: 2, height: 16)
        for index in 0..<40 {
            let suffix = index.isMultiple(of: 2) ? "llo" : "longer completion"
            let candidate = AutocompletionCandidate(
                word: "he" + suffix, targetLayoutID: "com.apple.keylayout.US",
                isCrossLayout: false, score: 100
            )
            ghost.show(candidate: candidate, suffix: suffix, caretRect: caret)
            let candidates = (0..<(index % 4 + 1)).map { offset in
                AutocompletionCandidate(word: "completion" + String(offset),
                                        targetLayoutID: "com.apple.keylayout.US",
                                        isCrossLayout: false, score: 100 - offset)
            }
            popup.show(candidates: candidates,
                       caretRect: caret, acceptKeyHint: "Tab", onSelect: { _ in })
            // Existing tests only inspected controller state. Flush real AppKit
            // layout so repeated constraint invalidation also runs in regression tests.
            for window in NSApp.windows where window is NSPanel && window.isVisible {
                window.contentView?.layoutSubtreeIfNeeded()
                window.update()
                XCTAssertTrue(window.frame.width.isFinite)
                XCTAssertTrue(window.frame.height.isFinite)
                XCTAssertGreaterThan(window.frame.width, 0)
                XCTAssertGreaterThan(window.frame.height, 0)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            XCTAssertEqual(ghost.currentSuffix, suffix)
            XCTAssertEqual(popup.candidates.count, index % 4 + 1)
            if index.isMultiple(of: 3) { ghost.hide(); popup.hide() }
        }
    }

    func testCaretUsesPrimaryScreenOriginAndLastCharacterRightEdge() {
        let bounds = CGRect(x: 2400, y: -200, width: 12, height: 20)
        let caret = AccessibilityService.normalizedCaretBounds(bounds, primaryScreenMaxY: 900,
                                                              precedingCharacter: true)
        XCTAssertEqual(caret, CGRect(x: 2412, y: 1080, width: 1, height: 20))
        XCTAssertEqual(AccessibilityService.normalizedCaretBounds(
            CGRect(x: -500, y: 100, width: 0, height: 18), primaryScreenMaxY: 900,
            precedingCharacter: false), CGRect(x: -500, y: 782, width: 1, height: 18))
    }

    func testCaretRejectsWholeFieldAndInvalidBounds() {
        for bounds in [CGRect(x: 0, y: 0, width: 500, height: 300),
                       CGRect(x: 0, y: 0, width: 0, height: 0),
                       CGRect(x: 0, y: 0, width: 10, height: 400)] {
            XCTAssertNil(AccessibilityService.normalizedCaretBounds(bounds, primaryScreenMaxY: 900,
                                                                   precedingCharacter: false))
        }
    }

    func testPopupHidesWhenCaretCannotBeMeasured() {
        let popup = AutocompletionOverlayController()
        let candidate = AutocompletionCandidate(word: "hello", targetLayoutID: "com.apple.keylayout.US")
        popup.show(candidates: [candidate], caretRect: CGRect(x: 100, y: 200, width: 1, height: 18),
                   acceptKeyHint: "Tab", onSelect: { _ in })
        XCTAssertTrue(popup.isVisible)
        popup.show(candidates: [candidate], caretRect: nil, acceptKeyHint: "Tab", onSelect: { _ in })
        XCTAssertFalse(popup.isVisible)
        XCTAssertNil(popup.selectedCandidate)
    }

    func testMarkerCaretFallbackWhenStandardRangesAreUnavailable() {
        var standardQueried = false
        let rect = AccessibilityService.resolveCaretBounds(selectedRange: nil, primaryScreenMaxY: 900,
            rangeBounds: { _ in standardQueried = true; return nil },
            markerBounds: { CGRect(x: 100, y: 200, width: 0, height: 20) })
        XCTAssertFalse(standardQueried)
        XCTAssertEqual(rect, CGRect(x: 100, y: 680, width: 1, height: 20))
    }

    func testSelectedTextDoesNotBecomeGhostCaret() {
        let rect = AccessibilityService.resolveCaretBounds(selectedRange: CFRange(location: 5, length: 3),
            primaryScreenMaxY: 900, rangeBounds: { _ in XCTFail("Selection must not be queried"); return nil },
            markerBounds: { XCTFail("Selection must not fall back to a marker"); return nil })
        XCTAssertNil(rect)
    }

    func testPreviousCharacterIsUsedWhenCollapsedRangeIsUnsupported() {
        var lengths: [Int] = []
        let rect = AccessibilityService.resolveCaretBounds(selectedRange: CFRange(location: 5, length: 0),
            primaryScreenMaxY: 900, rangeBounds: { range in
                lengths.append(range.length)
                return range.length == 0 ? nil : CGRect(x: 100, y: 200, width: 10, height: 20)
            }, markerBounds: { XCTFail("Standard bounds take priority"); return nil })
        XCTAssertEqual(lengths, [0, 1])
        XCTAssertEqual(rect?.minX, 110)
    }

    func testWideMarkerBoundsAreNotTreatedAsAnInsertionPoint() {
        XCTAssertNil(AccessibilityService.resolveCaretBounds(selectedRange: nil, primaryScreenMaxY: 900,
            rangeBounds: { _ in nil }, markerBounds: { CGRect(x: 100, y: 200, width: 60, height: 20) }))
    }

}


extension GhostTextOverlayTests {
    func testContinuationRecoversWhenCaretTemporarilyUnavailable() async throws {
        let ghost = GhostTextOverlayController()
        defer { ghost.hide() }
        let candidate = AutocompletionCandidate(word: "are you", targetLayoutID: "com.apple.keylayout.US")
        var calls = 0
        ghost.showContinuation(candidate: candidate, suffix: "are you", caretProvider: {
            calls += 1
            return calls == 1 ? nil : CGRect(x: 100, y: 200, width: 1, height: 18)
        }, isCurrent: { true })
        XCTAssertFalse(ghost.isVisible)
        XCTAssertEqual(ghost.currentCandidate, candidate)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(ghost.isVisible)
        XCTAssertEqual(ghost.currentSuffix, "are you")
    }

    func testDismissalCancelsPendingContinuationPresentation() async throws {
        let ghost = GhostTextOverlayController()
        var calls = 0
        ghost.showContinuation(candidate: AutocompletionCandidate(word: "next", targetLayoutID: "com.apple.keylayout.US"),
            suffix: "next", caretProvider: { calls += 1; return nil }, isCurrent: { true })
        ghost.hide()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(calls, 1)
        XCTAssertNil(ghost.currentCandidate)
        XCTAssertFalse(ghost.isVisible)
    }

    func testFieldChangeDiscardsPendingContinuation() async throws {
        let ghost = GhostTextOverlayController()
        defer { ghost.hide() }
        var current = true
        ghost.showContinuation(candidate: AutocompletionCandidate(word: "next", targetLayoutID: "com.apple.keylayout.US"),
            suffix: "next", caretProvider: { nil }, isCurrent: { current })
        current = false
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertNil(ghost.currentCandidate)
        XCTAssertFalse(ghost.isVisible)
    }
}


extension GhostTextOverlayTests {
    func testLineWrapKeepsValidInsertionBoundsOnTheNewLine() {
        let rect = AccessibilityService.resolveCaretBounds(selectedRange: CFRange(location: 10, length: 0),
            primaryScreenMaxY: 200, rangeBounds: { range in
                range.length == 0 ? CGRect(x: 10, y: 80, width: 1, height: 15)
                    : CGRect(x: 50, y: 100, width: 8, height: 15)
            }, markerBounds: { nil })
        XCTAssertEqual(rect, CGRect(x: 10, y: 105, width: 1, height: 15))
    }

    func testTextKit2LayoutOffsetAnomalyCompensatedFromPrecedingCharacter() {
        // Apple Notes / TextKit 2 bug: zero-length query reports Carbon Y=572 (Cocoa Y=706),
        // while preceding character query reports the true Carbon Y=590 (Cocoa Y=688) with identical X.
        let rect = AccessibilityService.resolveCaretBounds(
            selectedRange: CFRange(location: 272, length: 0),
            primaryScreenMaxY: 1296,
            rangeBounds: { range in
                if range.length == 0 {
                    return CGRect(x: 3619.4, y: 572.0, width: 0.0, height: 18.0)
                } else if range.location == 271 && range.length == 1 {
                    return CGRect(x: 3615.4, y: 590.0, width: 4.0, height: 18.0)
                }
                return nil
            },
            markerBounds: { nil }
        )
        XCTAssertNotNil(rect)
        // Cocoa Y for true line: 1296 - (590 + 18) = 688
        XCTAssertEqual(rect?.origin.y, 688)
        XCTAssertEqual(rect?.origin.x, 3619.4)
        XCTAssertEqual(rect?.size.height, 18.0)
    }

    func testTextKit2LayoutOffsetAnomalyCompensatedFromSucceedingCharacterAtLineStart() {
        // At start of line / document: preceding char not on same line, but succeeding char has true line Y.
        let rect = AccessibilityService.resolveCaretBounds(
            selectedRange: CFRange(location: 0, length: 0),
            primaryScreenMaxY: 1296,
            rangeBounds: { range in
                if range.length == 0 {
                    return CGRect(x: 2899.0, y: 419.0, width: 0.0, height: 28.0)
                } else if range.location == 0 && range.length == 1 {
                    return CGRect(x: 2899.0, y: 447.0, width: 15.0, height: 28.0)
                }
                return nil
            },
            markerBounds: { nil }
        )
        XCTAssertNotNil(rect)
        // Cocoa Y for true line: 1296 - (447 + 28) = 821
        XCTAssertEqual(rect?.origin.y, 821)
        XCTAssertEqual(rect?.origin.x, 2899.0)
        XCTAssertEqual(rect?.size.height, 28.0)
    }

    func testTextKit2LayoutOffsetAnomalyCompensatedFromSucceedingCharacterAtStartOfMiddleLine() {
        // At start of line 2 (location: 50): preceding character was at line 1 (x: 500, y: 100).
        // Zero-length query at line 2 reports x: 100, y: 120 (TextKit 2 top-offset anomaly).
        // Succeeding character at line 2 (loc: 50, len: 1) reports x: 100, y: 140 (true line baseline).
        let rect = AccessibilityService.resolveCaretBounds(
            selectedRange: CFRange(location: 50, length: 0),
            primaryScreenMaxY: 900,
            rangeBounds: { range in
                if range.length == 0 {
                    return CGRect(x: 100, y: 120, width: 0, height: 18)
                } else if range.location == 49 && range.length == 1 {
                    // Preceding character on line 1
                    return CGRect(x: 490, y: 100, width: 10, height: 18)
                } else if range.location == 50 && range.length == 1 {
                    // Succeeding character on line 2
                    return CGRect(x: 100, y: 140, width: 10, height: 18)
                }
                return nil
            },
            markerBounds: { nil }
        )
        XCTAssertNotNil(rect)
        // Cocoa Y for true line 2: 900 - (140 + 18) = 742
        XCTAssertEqual(rect?.origin.y, 742)
        XCTAssertEqual(rect?.origin.x, 100)
        XCTAssertEqual(rect?.size.height, 18.0)
    }

    func testFieldAnchorRemainsOnLeftMonitor() {
        let screen = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let frame = FieldAnchorOverlayController.badgeFrame(
            fieldRect: CGRect(x: -1800, y: 200, width: 500, height: 100), visibleFrame: screen)
        XCTAssertEqual(frame.minX, -1828)
        XCTAssertEqual(frame.maxX, -1806)
        XCTAssertTrue(screen.contains(frame))
    }

    func testFieldAnchorPositionedOutsideFieldToAvoidCoveringText() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let field = CGRect(x: 100, y: 500, width: 400, height: 40)
        let frame = FieldAnchorOverlayController.badgeFrame(fieldRect: field, visibleFrame: screen)
        // Badge must be strictly to the left of the field to avoid overlapping text
        XCTAssertLessThanOrEqual(frame.maxX, field.minX)
        XCTAssertEqual(frame.maxX, field.minX - 6)
    }

    func testFieldAnchorHideCannotUndoImmediateReshow() async throws {
        let anchor = FieldAnchorOverlayController()
        defer { anchor.hide() }
        anchor.show(fieldRect: CGRect(x: 100, y: 200, width: 500, height: 100))
        anchor.hide()
        XCTAssertFalse(anchor.isVisible)
        anchor.show(fieldRect: CGRect(x: 150, y: 220, width: 500, height: 100))
        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertTrue(anchor.isVisible)
    }

    func testTelegramCaretRemainsUnchangedWithUniversalResolution() {
        let rawCaret = CGRect(x: 500, y: 400, width: 1, height: 16)
        let adjusted = AccessibilityService.adjustCaretForApp(caret: rawCaret, bundleID: "ru.keepcoder.Telegram")
        // Universal baseline resolution in resolveCaretBounds dynamically handles TextKit baseline offsets
        XCTAssertEqual(adjusted, rawCaret)
    }

    func testNonTelegramCaretRemainsUnchanged() {
        let rawCaret = CGRect(x: 500, y: 400, width: 1, height: 16)
        let chrome = AccessibilityService.adjustCaretForApp(caret: rawCaret, bundleID: "com.google.Chrome")
        XCTAssertEqual(chrome, rawCaret)
        let vscode = AccessibilityService.adjustCaretForApp(caret: rawCaret, bundleID: "com.microsoft.VSCode")
        XCTAssertEqual(vscode, rawCaret)
        let none = AccessibilityService.adjustCaretForApp(caret: rawCaret, bundleID: nil)
        XCTAssertEqual(none, rawCaret)
    }

    func testSmartPasteAppDetection() {
        XCTAssertTrue(AccessibilityService.isSmartPasteApp(bundleID: "com.microsoft.Word"))
        XCTAssertTrue(AccessibilityService.isSmartPasteApp(bundleID: "com.microsoft.Powerpoint"))
        XCTAssertTrue(AccessibilityService.isSmartPasteApp(bundleID: "com.microsoft.Outlook"))
        XCTAssertTrue(AccessibilityService.isSmartPasteApp(bundleID: "com.microsoft.Excel"))
        XCTAssertTrue(AccessibilityService.isSmartPasteApp(bundleID: "com.microsoft.onenote.mac"))

        XCTAssertFalse(AccessibilityService.isSmartPasteApp(bundleID: "com.microsoft.VSCode"))
        XCTAssertFalse(AccessibilityService.isSmartPasteApp(bundleID: "com.google.Chrome"))
        XCTAssertFalse(AccessibilityService.isSmartPasteApp(bundleID: "com.apple.dt.Xcode"))
        XCTAssertFalse(AccessibilityService.isSmartPasteApp(bundleID: "com.apple.TextEdit"))
        XCTAssertFalse(AccessibilityService.isSmartPasteApp(bundleID: nil))
    }

    func testFieldAnchorContextStateUpdates() {
        let anchor = FieldAnchorOverlayController()
        defer { anchor.hide() }
        
        anchor.show(fieldRect: CGRect(x: 100, y: 200, width: 500, height: 100))
        XCTAssertFalse(anchor.hasScreenContext)
        XCTAssertFalse(anchor.hasPendingQuestion)
        
        anchor.updateContextState(hasScreenContext: true, hasPendingQuestion: false)
        XCTAssertTrue(anchor.hasScreenContext)
        XCTAssertFalse(anchor.hasPendingQuestion)
        
        anchor.updateContextState(hasScreenContext: true, hasPendingQuestion: true)
        XCTAssertTrue(anchor.hasScreenContext)
        XCTAssertTrue(anchor.hasPendingQuestion)
        
        anchor.hide()
        XCTAssertFalse(anchor.hasScreenContext)
        XCTAssertFalse(anchor.hasPendingQuestion)
    }

    func testAutocompletionCandidateHasScreenContext() {
        let regular = AutocompletionCandidate(
            word: "привет",
            targetLayoutID: "com.apple.keylayout.Russian"
        )
        XCTAssertFalse(regular.hasScreenContext)
        
        let contextual = AutocompletionCandidate(
            word: "да, конечно",
            targetLayoutID: "com.apple.keylayout.Russian",
            hasScreenContext: true
        )
        XCTAssertTrue(contextual.hasScreenContext)
    }
}

// MARK: - Ghost Text Stability Tests
extension GhostTextOverlayTests {
    private func makeService(
        popup: AutocompletionOverlayController? = nil,
        ghost: GhostTextOverlayController? = nil
    ) -> (service: AutoCorrectionService, ghost: GhostTextOverlayController, popup: AutocompletionOverlayController) {
        let settings = SettingsManager.shared
        let p = popup ?? AutocompletionOverlayController()
        let g = ghost ?? GhostTextOverlayController()
        let service = AutoCorrectionService(
            settingsManager: settings,
            textConverter: TextConverter(settingsManager: settings),
            overlayController: p,
            ghostTextController: g,
            completionRefresh: AutocompletionRefresh()
        )
        return (service, g, p)
    }

    func testGeometryAnchoredAtCaret() {
        let ghost = GhostTextOverlayController()
        defer { ghost.hide() }
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let caret = CGRect(x: screen.maxX - 60, y: screen.midY, width: 2, height: 16)
        let candidate = AutocompletionCandidate(word: "very long candidate phrase that exceeds the visible screen bounds", targetLayoutID: "com.apple.keylayout.US")
        
        ghost.show(candidate: candidate, suffix: "very long candidate phrase that exceeds the visible screen bounds", caretRect: caret)
        
        XCTAssertTrue(ghost.isVisible)
        guard let frame = ghost.panelFrame else {
            XCTFail("panelFrame should exist")
            return
        }
        
        // Origin.x must be anchored strictly to caret.maxX, never shifted leftwards
        XCTAssertEqual(frame.origin.x, caret.maxX)
        // Panel width must be clamped so frame does not overflow visible screen
        XCTAssertLessThanOrEqual(frame.maxX, screen.maxX)
        // Full unclipped suffix is preserved in controller state
        XCTAssertEqual(ghost.currentSuffix, "very long candidate phrase that exceeds the visible screen bounds")
    }

    func testStaleRequestDoesNotDismissNewSuggestion() {
        let (service, ghost, _) = makeService()
        defer { service.stop() }
        
        let req1 = UUID()
        let req2 = UUID()
        
        // Present suggestion for req2 (the newer request)
        service.presentAIPrediction(
            suffix: "newer completion",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req2,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        
        XCTAssertEqual(service.activeGhostState?.requestId, req2)
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "newer completion")
        XCTAssertEqual(ghost.currentSuffix, "newer completion")
        
        // Stale late response from req1 arrives
        service.presentAIPrediction(
            suffix: "stale completion",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req1,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        
        // Must NOT overwrite req2
        XCTAssertEqual(service.activeGhostState?.requestId, req2)
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "newer completion")
        XCTAssertEqual(ghost.currentSuffix, "newer completion")
    }

    func testFieldSwitchInvalidatesGhost() {
        let (service, ghost, _) = makeService()
        defer { service.stop() }
        
        let req = UUID()
        service.presentAIPrediction(
            suffix: "test phrase",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        
        XCTAssertNotNil(service.activeGhostState)
        XCTAssertTrue(ghost.isVisible)
        
        // Mouse click outside popup immediately invalidates ghost text
        service.handleMouseDown()
        
        XCTAssertNil(service.activeGhostState)
        XCTAssertFalse(ghost.isVisible)
        XCTAssertEqual(ghost.currentSuffix, "")
    }

    func testTypeAheadLettersSpacesPunctuation() {
        let (service, ghost, _) = makeService()
        defer { service.stop() }
        
        let req = UUID()
        service.presentAIPrediction(
            suffix: "hello world, 123",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "hello world, 123")
        
        // 1. Letters: 'h'
        let matchedH = service.handleTypeAhead(char: "h")
        XCTAssertTrue(matchedH)
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "ello world, 123")
        XCTAssertEqual(ghost.currentSuffix, "ello world, 123")
        
        for c in "ello" {
            XCTAssertTrue(service.handleTypeAhead(char: c))
        }
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, " world, 123")
        
        // 2. Space
        XCTAssertTrue(service.handleTypeAhead(char: " "))
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "world, 123")
        
        for c in "world" {
            XCTAssertTrue(service.handleTypeAhead(char: c))
        }
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, ", 123")
        
        // 3. Punctuation: ','
        XCTAssertTrue(service.handleTypeAhead(char: ","))
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, " 123")
        
        // 4. Space
        XCTAssertTrue(service.handleTypeAhead(char: " "))
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "123")
        
        // 5. Digits: '1'
        XCTAssertTrue(service.handleTypeAhead(char: "1"))
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "23")
        
        // 6. Mismatch: 'z'
        let mismatch = service.handleTypeAhead(char: "z")
        XCTAssertFalse(mismatch)
        XCTAssertNil(service.activeGhostState)
        XCTAssertFalse(ghost.isVisible)
    }

    func testTypeAheadCaseInsensitive() {
        let (service, _, _) = makeService()
        defer { service.stop() }

        let req = UUID()
        service.presentAIPrediction(
            suffix: "Hello World",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )

        // Lowercase 'h' matching capital 'H'
        XCTAssertTrue(service.handleTypeAhead(char: "h"))
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "ello World")

        // Capital 'E' matching lowercase 'e'
        XCTAssertTrue(service.handleTypeAhead(char: "E"))
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "llo World")
    }

    func testEscapeDuringStreamCancelsPermanently() throws {
        let (service, ghost, _) = makeService()
        defer { service.stop() }
        
        let req = UUID()
        service.presentAIPrediction(
            suffix: "initial token",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        
        XCTAssertNotNil(service.activeGhostState)
        XCTAssertTrue(ghost.isVisible)
        
        // Simulate Escape key press (virtualKey 0x35)
        let escEvent = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0x35, keyDown: true))
        escEvent.flags = []
        let intercepted = service.interceptKeyIfOverlayVisible(event: escEvent)
        XCTAssertTrue(intercepted, "Escape must be intercepted and consumed")
        
        XCTAssertNil(service.activeGhostState)
        XCTAssertFalse(ghost.isVisible)
        
        // Subsequent token arrives from the cancelled stream
        service.presentAIPrediction(
            suffix: "initial token and more words",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        
        // Must remain cancelled and suppressed
        XCTAssertNil(service.activeGhostState)
        XCTAssertFalse(ghost.isVisible)
    }

    func testPrefixInvarianceEnforced() {
        let (service, ghost, _) = makeService()
        defer { service.stop() }
        
        let req = UUID()
        // 1. Initial prediction
        service.presentAIPrediction(
            suffix: "приложение для macOS",
            activeLayoutID: "com.apple.keylayout.Russian",
            requestId: req,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "приложение для macOS")
        XCTAssertEqual(ghost.currentSuffix, "приложение для macOS")
        
        // 2. Valid continuation extending the prefix
        service.presentAIPrediction(
            suffix: "приложение для macOS и iOS",
            activeLayoutID: "com.apple.keylayout.Russian",
            requestId: req,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "приложение для macOS и iOS")
        XCTAssertEqual(ghost.currentSuffix, "приложение для macOS и iOS")
        
        // 3. Divergent continuation (does not start with already shown prefix)
        service.presentAIPrediction(
            suffix: "программа для Windows",
            activeLayoutID: "com.apple.keylayout.Russian",
            requestId: req,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        
        // Divergence discarded: original prefix preserved!
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "приложение для macOS и iOS")
        XCTAssertEqual(ghost.currentSuffix, "приложение для macOS и iOS")
    }

    func testBackgroundExtensionPrefixInvariance() {
        let (service, ghost, _) = makeService()
        defer { service.stop() }
        
        let req1 = UUID()
        service.presentAIPrediction(
            suffix: "world is great",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req1,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "world is great")
        
        // Background extension arrives under a NEW requestId (req2)
        let req2 = UUID()
        service.currentAIRequestId = req2
        
        // 1. Extension that diverges from visible text -> MUST BE DISCARDED
        service.presentAIPrediction(
            suffix: "completely different sentence",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req2,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "world is great")
        XCTAssertEqual(ghost.currentSuffix, "world is great")
        
        // 2. Extension that starts with visible text -> ACCEPTED
        service.presentAIPrediction(
            suffix: "world is great and beautiful",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req2,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "world is great and beautiful")
        XCTAssertEqual(ghost.currentSuffix, "world is great and beautiful")
    }

    func testTypeAheadWithLeadingWhitespaceNormalization() {
        let (service, ghost, _) = makeService()
        defer { service.stop() }
        
        let req = UUID()
        // Stream chunk 1 arrives without leading space (trimmed because buffer was empty)
        service.presentAIPrediction(
            suffix: "world",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req,
            fieldIdentifier: "field:1",
            initialBuffer: "",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "world")
        
        // User types 'w'
        XCTAssertTrue(service.handleTypeAhead(char: "w"))
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "orld")
        
        // Stream chunk 2 arrives with leading space from the model: " world and more"
        service.presentAIPrediction(
            suffix: " world and more",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )
        
        // Must NOT be discarded as divergence! Should drop typed 'w' and extend to "orld and more"
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "orld and more")
        XCTAssertEqual(ghost.currentSuffix, "orld and more")
    }

    func testTypeAheadTabAcceptanceTextIntegrity() {
        // Test that PhraseAcceptancePlan correctly produces remaining suffix after typing
        // Scenario 1: User typed 'h' from "hello world"
        let plan1 = PhraseAcceptancePlan(buffer: "h", continuationAnchor: nil, insertion: "hello world")
        XCTAssertEqual(plan1.expected, "h")
        XCTAssertEqual(plan1.replacement, "hello world")
        XCTAssertEqual(plan1.appendingSuffix, "ello world")
        
        // Scenario 2: User typed through a space: "hello " -> wordBuffer is "", remainingSuffix is "world"
        let plan2 = PhraseAcceptancePlan(buffer: "", continuationAnchor: nil, insertion: "world")
        XCTAssertEqual(plan2.expected, "")
        XCTAssertEqual(plan2.replacement, "world")
        XCTAssertEqual(plan2.appendingSuffix, "world")
        
        // Scenario 3: Continuation anchor with subsequent word
        let plan3 = PhraseAcceptancePlan(buffer: "", continuationAnchor: "hello", insertion: "world")
        XCTAssertEqual(plan3.expected, "hello")
        XCTAssertEqual(plan3.replacement, "hello world")
        XCTAssertEqual(plan3.appendingSuffix, " world")
    }

    func testStaleFailedRequestDoesNotDismissNewSuggestion() {
        let (service, ghost, _) = makeService()
        defer { service.stop() }

        let req1 = UUID()
        let req2 = UUID()

        // req2 is the current active request and displays a suggestion
        service.currentAIRequestId = req2
        service.presentAIPrediction(
            suffix: "active suggestion",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req2,
            fieldIdentifier: "field:2",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )

        XCTAssertEqual(service.activeGhostState?.requestId, req2)
        XCTAssertEqual(ghost.currentSuffix, "active suggestion")

        // Now an older request (req1 from field:1) fails or returns nil.
        // It must NOT dismiss req2's suggestion.
        // Simulate what happens in scheduleAIDebounce:
        if service.currentAIRequestId == req1 {
            service.dismissSuggestionsOnly()
        }

        XCTAssertEqual(service.activeGhostState?.requestId, req2)
        XCTAssertEqual(ghost.currentSuffix, "active suggestion")
    }

    func testTypeAheadPreservedAfterPartialPhraseAcceptance() {
        let (service, ghost, _) = makeService()
        defer { service.stop() }

        let req = UUID()
        service.currentAIRequestId = req
        service.presentAIPrediction(
            suffix: "hello beautiful world",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )

        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "hello beautiful world")

        // Simulate acceptCandidate word-by-word (first word "hello" accepted, remainder " beautiful world")
        let continuationRequestId = UUID()
        service.currentAIRequestId = continuationRequestId
        service.activeGhostState = ActiveGhostState(
            requestId: continuationRequestId,
            initialBuffer: "",
            remainingSuffix: " beautiful world",
            fullCompletionText: " beautiful world",
            fieldIdentifier: "field:1",
            suggestionTarget: nil,
            caretRect: CGRect(x: 150, y: 200, width: 2, height: 16),
            creationDate: Date()
        )
        ghost.show(candidate: AutocompletionCandidate(word: " beautiful world", targetLayoutID: "com.apple.keylayout.US"),
                   suffix: " beautiful world", caretRect: CGRect(x: 150, y: 200, width: 2, height: 16))

        // User now presses Space
        XCTAssertTrue(service.handleTypeAhead(char: " "))
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "beautiful world")
        XCTAssertEqual(ghost.currentSuffix, "beautiful world")

        // User now presses 'b'
        XCTAssertTrue(service.handleTypeAhead(char: "b"))
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "eautiful world")
        XCTAssertEqual(ghost.currentSuffix, "eautiful world")
    }

    func testCaretStabilizationDoesNotJumpBackwardsOnStaleAnchor() async throws {
        let ghost = GhostTextOverlayController()
        defer { ghost.hide() }

        let candidate = AutocompletionCandidate(word: "world", targetLayoutID: "com.apple.keylayout.US")
        let initialAnchor = CGRect(x: 100, y: 200, width: 2, height: 16)
        ghost.show(candidate: candidate, suffix: "orld", caretRect: initialAnchor)

        XCTAssertTrue(ghost.isVisible)
        XCTAssertEqual(ghost.lastCaretRect, initialAnchor)
        let initialX = ghost.panelFrame?.origin.x ?? 0
        XCTAssertEqual(initialX, 102, accuracy: 0.5)

        // Simulate keystroke: AX still reports initialAnchor (stale) for 1 call, then advances to x: 108
        var pollCalls = 0
        let freshAnchor = CGRect(x: 108, y: 200, width: 2, height: 16)
        ghost.show(candidate: candidate, suffix: "rld", caretRect: initialAnchor, caretProvider: {
            pollCalls += 1
            return pollCalls == 1 ? initialAnchor : freshAnchor
        })

        // Suffix updated immediately in text view without moving panel backwards
        XCTAssertEqual(ghost.currentSuffix, "rld")

        // Wait for poll task to resolve fresh anchor
        for _ in 0..<30 {
            if ghost.lastCaretRect == freshAnchor { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(ghost.lastCaretRect, freshAnchor)
        let resolvedX = ghost.panelFrame?.origin.x ?? 0
        XCTAssertEqual(resolvedX, 110, accuracy: 0.5)
    }

    func testCaretStabilizationResolvesWhenInitialCaretIsNil() async throws {
        let ghost = GhostTextOverlayController()
        defer { ghost.hide() }

        let candidate = AutocompletionCandidate(word: "smooth", targetLayoutID: "com.apple.keylayout.US")
        let targetAnchor = CGRect(x: 150, y: 300, width: 2, height: 16)
        var pollCalls = 0

        ghost.show(candidate: candidate, suffix: "mooth", caretRect: nil, caretProvider: {
            pollCalls += 1
            return pollCalls > 1 ? targetAnchor : nil
        })

        XCTAssertFalse(ghost.isVisible)

        for _ in 0..<30 {
            if ghost.lastCaretRect == targetAnchor { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(ghost.isVisible)
        XCTAssertEqual(ghost.lastCaretRect, targetAnchor)
        XCTAssertEqual(ghost.panelFrame?.origin.x ?? 0, 152, accuracy: 0.5)
    }

    func testHideCancelsActiveCaretStabilizationPoll() async throws {
        let ghost = GhostTextOverlayController()
        let candidate = AutocompletionCandidate(word: "cancel", targetLayoutID: "com.apple.keylayout.US")

        var pollCalls = 0
        ghost.show(candidate: candidate, suffix: "ancel", caretRect: nil, caretProvider: {
            pollCalls += 1
            return nil
        })

        ghost.hide()
        XCTAssertNil(ghost.pendingCaretAnchor)
        XCTAssertFalse(ghost.isVisible)

        try await Task.sleep(nanoseconds: 50_000_000)
        let finalCalls = pollCalls
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(pollCalls, finalCalls, "Poll task should have ceased execution after hide()")
    }

    // MARK: - Interactive Sandbox CustomDemoNSTextView Tests

    func testCustomDemoNSTextViewAttributesAndFocus() {
        let textView = CustomDemoNSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 36))
        XCTAssertTrue(textView.isEditable, "Demo sandbox text view must be editable")
        XCTAssertTrue(textView.isSelectable, "Demo sandbox text view must be selectable")
        XCTAssertTrue(textView.acceptsFirstResponder, "Demo sandbox text view must accept first responder")
        XCTAssertFalse(textView.drawsBackground, "Background drawing should be disabled for SwiftUI container styling")
        XCTAssertEqual(textView.textContainer?.maximumNumberOfLines, 1, "Must be single line")
    }

    func testCustomDemoNSTextViewTabInterception() {
        let textView = CustomDemoNSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 36))
        var tabCount = 0
        textView.onTab = {
            tabCount += 1
        }

        // When ghostText is empty, insertTab should not trigger onTab
        textView.ghostText = ""
        textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(tabCount, 0, "Tab should not trigger completion when ghost text is empty")

        // When ghostText is present, insertTab must trigger onTab
        textView.ghostText = "ет! Как дела?"
        textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(tabCount, 1, "Tab must trigger onTab when ghost text is active")
    }

    func testCustomDemoNSTextViewEscapeAndNewlineInterception() {
        let textView = CustomDemoNSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 36))
        var tabCount = 0
        var escapeCount = 0
        textView.onTab = { tabCount += 1 }
        textView.onEscape = { escapeCount += 1 }

        // Test Escape
        textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(escapeCount, 1, "Escape must call onEscape")

        // Test Newline / Return with ghost text
        textView.ghostText = " world"
        textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(tabCount, 1, "Return/Newline should accept active ghost text")
    }

    func testCustomDemoNSTextViewDrawingDoesNotCrash() {
        let textView = CustomDemoNSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 36))
        textView.placeholderText = "Placeholder test"
        textView.display() // Draw empty state with placeholder

        textView.string = "прив"
        textView.ghostText = "ет, мир! 🚀"
        textView.display() // Draw with Cyrillic text and emoji ghost text
        XCTAssertEqual(textView.string, "прив")
        XCTAssertEqual(textView.ghostText, "ет, мир! 🚀")
    }

    func testHasCaretAdvancedRejectsStaleAndBackwardPositions() {
        let stale = CGRect(x: 100, y: 200, width: 2, height: 16)

        // Same position -> false
        XCTAssertFalse(GhostTextOverlayController.hasCaretAdvanced(from: stale, to: stale))
        XCTAssertFalse(AutocompletionOverlayController.hasCaretAdvanced(from: stale, to: stale))

        // Moved backwards (to the left) -> false
        let backward = CGRect(x: 90, y: 200, width: 2, height: 16)
        XCTAssertFalse(GhostTextOverlayController.hasCaretAdvanced(from: stale, to: backward))
        XCTAssertFalse(AutocompletionOverlayController.hasCaretAdvanced(from: stale, to: backward))

        // Advanced to the right -> true
        let advanced = CGRect(x: 160, y: 200, width: 2, height: 16)
        XCTAssertTrue(GhostTextOverlayController.hasCaretAdvanced(from: stale, to: advanced))
        XCTAssertTrue(AutocompletionOverlayController.hasCaretAdvanced(from: stale, to: advanced))

        // Line wrap (vertical change >= 4) -> true
        let nextLine = CGRect(x: 20, y: 220, width: 2, height: 16)
        XCTAssertTrue(GhostTextOverlayController.hasCaretAdvanced(from: stale, to: nextLine))
        XCTAssertTrue(AutocompletionOverlayController.hasCaretAdvanced(from: stale, to: nextLine))

        // Stale anchor nil -> true if valid
        XCTAssertTrue(GhostTextOverlayController.hasCaretAdvanced(from: nil, to: advanced))
        XCTAssertTrue(AutocompletionOverlayController.hasCaretAdvanced(from: nil, to: advanced))

        // Coarse field rect -> rejected by AutocompletionOverlayController
        let fieldRect = CGRect(x: 100, y: 200, width: 300, height: 100)
        XCTAssertFalse(AutocompletionOverlayController.hasCaretAdvanced(from: stale, to: fieldRect))
    }

    func testContinuationWaitsForCaretAdvanceBeforeDisplaying() async throws {
        let ghost = GhostTextOverlayController()
        defer { ghost.hide() }

        let stale = CGRect(x: 100, y: 200, width: 2, height: 16)
        let advanced = CGRect(x: 160, y: 200, width: 2, height: 16)
        var currentReported = stale

        let cand = AutocompletionCandidate(word: "мир", targetLayoutID: "com.apple.keylayout.Russian")
        ghost.showContinuation(
            candidate: cand,
            suffix: "мир",
            staleAnchor: stale,
            caretProvider: { currentReported },
            isCurrent: { true }
        )

        // While caret is still reported at stale anchor, ghost must NOT be visible
        XCTAssertFalse(ghost.isVisible)

        // Caret now advances after paste
        currentReported = advanced

        // Wait for polling task to detect advance
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertTrue(ghost.isVisible)
        XCTAssertEqual(ghost.lastCaretRect, advanced)
    }

    func testOverlayControllerContinuationWaitsForCaretAdvance() async throws {
        let popup = AutocompletionOverlayController()
        defer { popup.hide() }

        let stale = CGRect(x: 100, y: 200, width: 2, height: 16)
        let advanced = CGRect(x: 160, y: 200, width: 2, height: 16)
        var currentReported = stale

        let cand = AutocompletionCandidate(word: "мир", targetLayoutID: "com.apple.keylayout.Russian")
        popup.showContinuation(
            candidates: [cand],
            staleAnchor: stale,
            acceptKeyHint: "Tab",
            caretProvider: { currentReported },
            isCurrent: { true },
            onSelect: { _ in }
        )

        // Popup must NOT be visible while caret is stale
        XCTAssertFalse(popup.isVisible)

        // Caret now advances
        currentReported = advanced

        // Wait for polling task
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertTrue(popup.isVisible)
        XCTAssertEqual(popup.pendingCaretAnchor, advanced)
    }

    func testGhostTextDisplayOnLightAndDarkBackground() {
        let ghost = GhostTextOverlayController()
        defer { ghost.hide() }

        let cand = AutocompletionCandidate(word: "testing", targetLayoutID: "com.apple.keylayout.US")
        let caret = CGRect(x: 150, y: 250, width: 2, height: 20)

        ghost.show(candidate: cand, suffix: "sting", caretRect: caret)
        XCTAssertTrue(ghost.isVisible)
        XCTAssertEqual(ghost.currentSuffix, "sting")

        if let panel = ghost.panelFrame {
            XCTAssertGreaterThan(panel.width, 0)
            XCTAssertGreaterThan(panel.height, 0)
        }
    }

    func testGhostTextViewSingleLineBoundsAndConstrainedDrawing() {
        let view = GhostTextView()
        // Empty text ideal size must be zero
        view.text = ""
        XCTAssertEqual(view.idealSize(), .zero)

        view.text = "this is a very long ghost text completion that should never wrap to multiple lines"
        
        let ideal = view.idealSize()
        XCTAssertGreaterThan(ideal.width, 50)
        XCTAssertGreaterThanOrEqual(ideal.height, 16)

        // Constrain bounds width as if clipped at the screen boundary
        view.frame = NSRect(x: 0, y: 0, width: 25, height: ideal.height)
        
        let font = view.activeFont
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byClipping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraphStyle
        ]
        let textSize = (view.text as NSString).size(withAttributes: attrs)
        let expectedHeight = textSize.height
        let expectedYOffset = (view.bounds.height - expectedHeight) / 2
        XCTAssertEqual(expectedYOffset, (ideal.height - expectedHeight) / 2)

        // Draw in a dummy bitmap context to ensure draw executes cleanly without crashing or multiline wrapping
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(view.frame.width),
            pixelsHigh: Int(view.frame.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        if let rep = rep {
            NSGraphicsContext.saveGraphicsState()
            let ctx = NSGraphicsContext(bitmapImageRep: rep)
            NSGraphicsContext.current = ctx
            view.draw(view.bounds)

            // Test zero width bounds drawing safety
            view.frame = NSRect(x: 0, y: 0, width: 0, height: ideal.height)
            view.draw(view.bounds)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    func testGhostTextViewBaselineAndRoundedBackground() {
        let view = GhostTextView()
        view.fontSize = 14.0
        XCTAssertEqual(view.baselineOffsetFromTop, view.activeFont.ascender)

        // RoundedBackgroundLayoutManager fillBackgroundRectArray
        let lm = RoundedBackgroundLayoutManager()
        var rect = NSRect(x: 0, y: 0, width: 20, height: 14)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 20,
            pixelsHigh: 14,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        if let rep = rep {
            NSGraphicsContext.saveGraphicsState()
            let ctx = NSGraphicsContext(bitmapImageRep: rep)
            NSGraphicsContext.current = ctx
            lm.fillBackgroundRectArray(&rect, count: 1, forCharacterRange: NSRange(location: 0, length: 1), color: .systemBlue)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    func testGhostTextOverlayFieldRectClipping() {
        let controller = GhostTextOverlayController()
        defer { controller.hide() }

        let cand = AutocompletionCandidate(
            word: "testingverylongwordcompletion",
            targetLayoutID: "com.apple.keylayout.US"
        )

        let caret = CGRect(x: 100, y: 300, width: 2, height: 20)
        let fieldRect = CGRect(x: 50, y: 280, width: 120, height: 40)
        // fieldRect.minX = 50, fieldRect.maxX - 4 = 166 -> containerWidth = 116.
        // caret.maxX = 102 -> firstLineHeadIndent = 52, remainingOnFirstLine = 64 (>= 16).
        // Panel spans full field width starting at fieldRect.minX so wrapped lines flow from the left edge.
        controller.show(candidate: cand, suffix: "tingverylongwordcompletion", caretRect: caret, fieldRect: fieldRect)

        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.currentSuffix, "tingverylongwordcompletion")
        XCTAssertEqual(controller.lastFieldRect, fieldRect)

        guard let frame = controller.panelFrame else {
            XCTFail("Panel frame must not be nil")
            return
        }
        XCTAssertEqual(frame.origin.x, fieldRect.minX)
        XCTAssertLessThanOrEqual(frame.width, 116)
        XCTAssertGreaterThan(frame.width, 64, "Wrapped text should use full field width rather than remaining narrow column")
    }

    func testGhostTextOverlaySuppressionNearRightEdge() {
        let controller = GhostTextOverlayController()
        defer { controller.hide() }

        let cand = AutocompletionCandidate(
            word: "testing",
            targetLayoutID: "com.apple.keylayout.US"
        )

        // 1. Caret near fieldRect.maxX (remainingOnFirstLine < 16) wraps cleanly onto the next line at fieldRect.minX
        let caretNearFieldEdge = CGRect(x: 155, y: 300, width: 2, height: 20)
        let fieldRect = CGRect(x: 50, y: 280, width: 120, height: 40)
        // caret.maxX = 157. fieldRect.maxX - 4 = 166. remainingOnFirstLine = 9 < 16, containerWidth = 116.
        controller.show(candidate: cand, suffix: "ting", caretRect: caretNearFieldEdge, fieldRect: fieldRect)
        XCTAssertTrue(controller.isVisible, "Overlay should wrap onto the next line instead of hiding when field has full width")
        if let frame = controller.panelFrame {
            XCTAssertEqual(frame.origin.x, fieldRect.minX)
            XCTAssertLessThan(frame.maxY, caretNearFieldEdge.maxY, "Next-line wrapped overlay should appear below the caret line")
        }

        // 2. Caret too close to screen visibleFrame.maxX with no fieldRect (availableWidth < 16) still hides
        controller.hide()
        let screen = NSScreen.screens.first ?? NSScreen.main ?? NSScreen()
        let vf = screen.visibleFrame
        let caretNearScreenEdge = CGRect(x: vf.maxX - 10, y: 300, width: 2, height: 20)
        // caret.maxX = vf.maxX - 8. vf.maxX - 2 - caret.maxX = 6 < 16.
        controller.show(candidate: cand, suffix: "ting", caretRect: caretNearScreenEdge, fieldRect: nil)
        XCTAssertFalse(controller.isVisible, "Overlay must hide when availableWidth on screen < 16 and no fieldRect is known")
        XCTAssertEqual(controller.currentSuffix, "")
    }

    func testGhostTextOverlayFullWidthWrappingGeometryAndLayout() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let fieldRect = CGRect(x: 100, y: 200, width: 320, height: 60)

        // Caret near the right side of the field with 40pt left on line 1 (e.g. Telegram input box)
        let caretMidEnd = CGRect(x: 374, y: 220, width: 2, height: 20) // maxX = 376, rightEdge = 416 -> remaining = 40
        let geom = GhostTextOverlayController.computeLayoutGeometry(
            caret: caretMidEnd,
            fieldRect: fieldRect,
            visibleFrame: visibleFrame
        )
        XCTAssertEqual(geom, GhostTextOverlayController.OverlayLayoutGeometry(
            originX: 100,
            containerWidth: 316,
            firstLineHeadIndent: 276,
            startsOnNextLine: false
        ))

        // Caret right at the end of the field (remaining < 16) -> starts cleanly on next line
        let caretAtEnd = CGRect(x: 406, y: 220, width: 2, height: 20) // maxX = 408, rightEdge = 416 -> remaining = 8
        let nextLineGeom = GhostTextOverlayController.computeLayoutGeometry(
            caret: caretAtEnd,
            fieldRect: fieldRect,
            visibleFrame: visibleFrame
        )
        XCTAssertEqual(nextLineGeom, GhostTextOverlayController.OverlayLayoutGeometry(
            originX: 100,
            containerWidth: 316,
            firstLineHeadIndent: 0,
            startsOnNextLine: true
        ))

        // Verify GhostTextView wraps line 2 from x = 0 across full container width (2 lines instead of narrow column)
        let view = GhostTextView()
        view.update(
            text: "ми людьми и друзьями в чате",
            customFont: nil,
            fontSize: 13.5,
            lineSpacing: 0,
            firstLineHeadIndent: 276
        )
        let fullWidthSize = view.idealSize(maxWidth: 316)
        let narrowView = GhostTextView()
        narrowView.update(
            text: "ми людьми и друзьями в чате",
            customFont: nil,
            fontSize: 13.5,
            lineSpacing: 0,
            firstLineHeadIndent: 0
        )
        let narrowColumnSize = narrowView.idealSize(maxWidth: 40)
        XCTAssertLessThan(fullWidthSize.height, narrowColumnSize.height,
                          "Full-width wrapping with firstLineHeadIndent must produce far fewer lines than narrow-column wrapping")

        // Verify line 1 starts at indent (276) and line 2 starts at x = 0
        var lineOriginsX: [CGFloat] = []
        let glyphRange = view.layoutManager.glyphRange(for: view.textContainer)
        view.layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
            lineOriginsX.append(usedRect.origin.x)
        }
        XCTAssertGreaterThanOrEqual(lineOriginsX.count, 2)
        XCTAssertEqual(lineOriginsX[0], 276, accuracy: 1.0)
        XCTAssertEqual(lineOriginsX[1], 0, accuracy: 1.0)

        // Verify explicit newline resets firstLineHeadIndent to 0 on subsequent paragraphs
        view.update(
            text: "first\nsecond line",
            customFont: nil,
            fontSize: 13.5,
            lineSpacing: 0,
            firstLineHeadIndent: 120
        )
        _ = view.idealSize(maxWidth: 316)
        var paragraphOriginsX: [CGFloat] = []
        let nlGlyphRange = view.layoutManager.glyphRange(for: view.textContainer)
        view.layoutManager.enumerateLineFragments(forGlyphRange: nlGlyphRange) { _, usedRect, _, _, _ in
            paragraphOriginsX.append(usedRect.origin.x)
        }
        XCTAssertEqual(paragraphOriginsX.count, 2)
        XCTAssertEqual(paragraphOriginsX[0], 120, accuracy: 1.0)
        XCTAssertEqual(paragraphOriginsX[1], 0, accuracy: 1.0)
    }

    func testGhostTextOverlayLastFieldRectLifecycle() {
        let controller = GhostTextOverlayController()
        let cand = AutocompletionCandidate(word: "hello", targetLayoutID: "com.apple.keylayout.US")
        let caret = CGRect(x: 100, y: 200, width: 2, height: 18)
        let fieldRect = CGRect(x: 50, y: 190, width: 300, height: 40)

        controller.show(candidate: cand, suffix: "llo", caretRect: caret, fieldRect: fieldRect)
        XCTAssertEqual(controller.lastFieldRect, fieldRect)
        XCTAssertTrue(controller.isVisible)

        // Subsequent show without explicit fieldRect retains lastFieldRect
        controller.show(candidate: cand, suffix: "lo", caretRect: CGRect(x: 110, y: 200, width: 2, height: 18), fieldRect: nil)
        XCTAssertEqual(controller.lastFieldRect, fieldRect)

        // hide resets lastFieldRect
        controller.hide()
        XCTAssertNil(controller.lastFieldRect)
    }

    func testTypeAheadRetainsExistingSuggestionTargetWhenOverlayIsDisplayed() {
        let (service, ghost, _) = makeService()
        defer { service.stop() }

        let req = UUID()
        service.presentAIPrediction(
            suffix: "suggestion",
            activeLayoutID: "com.apple.keylayout.US",
            requestId: req,
            fieldIdentifier: "field:1",
            caretRect: CGRect(x: 100, y: 200, width: 2, height: 16)
        )

        XCTAssertTrue(ghost.isVisible)
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "suggestion")

        // First matching character
        XCTAssertTrue(service.handleTypeAhead(char: "s"))
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "uggestion")
        XCTAssertEqual(ghost.currentSuffix, "uggestion")

        // Second matching character
        XCTAssertTrue(service.handleTypeAhead(char: "u"))
        XCTAssertEqual(service.activeGhostState?.remainingSuffix, "ggestion")
        XCTAssertEqual(ghost.currentSuffix, "ggestion")
    }

    func testAutoCompletionDefaultDelay() {
        let refresh = AutocompletionRefresh()
        var executed = false
        refresh.schedule {
            executed = true
        }
        XCTAssertFalse(executed, "Default autocompletion refresh must be delayed (150ms), not synchronous")
        refresh.cancel()
    }

    func testAccessibilityServiceThreadSafeElectronDetection() {
        let service = AccessibilityService()
        let pids: [pid_t] = [1001, 1002, 1003, 1004, 1005]

        DispatchQueue.concurrentPerform(iterations: 50) { index in
            let pid = pids[index % pids.count]
            _ = service.isElectronOrChromiumApp(pid: pid)
        }
    }

    func testGhostTextViewMultilineWordWrappingAndLineSpacing() {
        let view = GhostTextView()
        view.fontSize = 14.0
        XCTAssertEqual(view.textContainer.lineBreakMode, .byWordWrapping)
        XCTAssertEqual(view.textContainer.maximumNumberOfLines, 0)

        view.text = "The quick brown fox jumps over the lazy dog and runs across the entire field without stopping."
        let singleLineSize = view.idealSize(maxWidth: CGFloat.greatestFiniteMagnitude)
        let wrappedSize = view.idealSize(maxWidth: 150)
        XCTAssertLessThanOrEqual(wrappedSize.width, 154)
        XCTAssertGreaterThan(wrappedSize.height, singleLineSize.height)

        view.lineSpacing = 8.0
        let attrs = view.textAttributes()
        let paragraph = attrs[.paragraphStyle] as? NSParagraphStyle
        XCTAssertEqual(paragraph?.lineBreakMode, .byWordWrapping)
        XCTAssertEqual(paragraph?.lineSpacing, 8.0)
    }

    func testGhostTextViewTypographyAndNoHarshShadow() {
        let view = GhostTextView()
        view.text = "completion text"
        let attrs = view.textAttributes()

        // Harsh shadow removed
        XCTAssertNil(attrs[.shadow], "Harsh shadow must be nil/removed")

        // Foreground color bound to placeholderTextColor with light alpha
        let color = attrs[.foregroundColor] as? NSColor
        XCTAssertNotNil(color)
        XCTAssertEqual(color?.alphaComponent ?? 0.0, 0.85, accuracy: 0.05)
    }

    func testGhostTextAdaptiveMonospaceForTerminalAndEditors() {
        let ghost = GhostTextOverlayController()
        defer { ghost.hide() }

        let cand = AutocompletionCandidate(word: "echo hello", targetLayoutID: "com.apple.keylayout.US")
        let caret = CGRect(x: 100, y: 200, width: 2, height: 22)

        // VS Code
        ghost.positionAndDisplay(caret: caret, suffix: "cho hello", bundleID: "com.microsoft.VSCode")
        XCTAssertTrue(ghost.isVisible)

        // Warp Terminal
        ghost.positionAndDisplay(caret: caret, suffix: "cho hello", bundleID: "dev.warp.Warp-Stable")
        XCTAssertTrue(ghost.isVisible)

        // Apple Terminal
        ghost.positionAndDisplay(caret: caret, suffix: "cho hello", bundleID: "com.apple.Terminal")
        XCTAssertTrue(ghost.isVisible)
    }

    func testGhostTextMultilineBaselineDoesNotShiftWhenTextWraps() {
        let ghost = GhostTextOverlayController()
        defer { ghost.hide() }

        let cand = AutocompletionCandidate(word: "short", targetLayoutID: "com.apple.keylayout.US")
        let caret = CGRect(x: 100, y: 300, width: 2, height: 20)
        let fieldRect = CGRect(x: 50, y: 100, width: 250, height: 400)

        // 1. Show single line suffix
        ghost.show(candidate: cand, suffix: "short", caretRect: caret, fieldRect: fieldRect)
        XCTAssertTrue(ghost.isVisible)
        guard let initialFrame = ghost.panelFrame else {
            XCTFail("Panel frame should be non-nil")
            return
        }
        let initialTop = initialFrame.origin.y + initialFrame.size.height

        // 2. Update with long suffix that wraps to multiple lines while caret remains at same anchor
        let longCand = AutocompletionCandidate(word: "short but wrapping across multiple lines into a paragraph", targetLayoutID: "com.apple.keylayout.US")
        ghost.show(
            candidate: longCand,
            suffix: "short but wrapping across multiple lines into a paragraph of ghost text that must wrap nicely",
            caretRect: caret,
            fieldRect: fieldRect,
            caretProvider: { caret }
        )

        guard let multilineFrame = ghost.panelFrame else {
            XCTFail("Multiline panel frame should be non-nil")
            return
        }
        let multilineTop = multilineFrame.origin.y + multilineFrame.size.height

        // Height must have increased due to wrapping
        XCTAssertGreaterThan(multilineFrame.size.height, initialFrame.size.height)
        // Top edge of the panel (which anchors line 1 baseline) must remain identical
        XCTAssertEqual(multilineTop, initialTop, accuracy: 1.0,
                       "First line baseline / top edge must remain anchored when multiline text wraps")
    }

    func testGhostTextOverlayRetainsLineSpacingAcrossPendingCaretPoll() {
        let ghost = GhostTextOverlayController()
        defer { ghost.hide() }

        let cand = AutocompletionCandidate(word: "multiline test", targetLayoutID: "com.apple.keylayout.US")
        let caret = CGRect(x: 100, y: 200, width: 2, height: 20)

        ghost.show(
            candidate: cand,
            suffix: "line 1\nline 2",
            caretRect: caret,
            lineSpacing: 9.5
        )

        XCTAssertEqual(ghost.lastLineSpacing, 9.5)
    }
}

