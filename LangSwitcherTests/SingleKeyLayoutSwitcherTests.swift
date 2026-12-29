import XCTest
@testable import LangSwitcher

final class SingleKeyLayoutSwitcherTests: XCTestCase {
    
    // MARK: - SingleKeyDetector Tests
    
    func testCleanTapRightOptionTriggers() {
        let detector = SingleKeyDetector()
        detector.targetKey = .rightOption
        
        let t0: TimeInterval = 100.0
        // Key down (mask 0x0040 is present)
        let downTrigger = detector.handleModifierChange(
            keyCode: 61,
            flagsRaw: 0x0040,
            timestamp: t0
        )
        XCTAssertFalse(downTrigger, "Modifier down should not trigger immediately")
        XCTAssertTrue(detector.isKeyDown)
        
        // Key up 80ms later (mask 0x0040 is cleared)
        let t1: TimeInterval = 100.08
        let upTrigger = detector.handleModifierChange(
            keyCode: 61,
            flagsRaw: 0,
            timestamp: t1
        )
        XCTAssertTrue(upTrigger, "Clean tap within maxTapDuration should trigger")
        XCTAssertFalse(detector.isKeyDown)
    }
    
    func testHoldTooLongDoesNotTrigger() {
        let detector = SingleKeyDetector()
        detector.targetKey = .rightOption
        
        // Key down
        _ = detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 100.0)
        
        // Key up 600ms later (> maxTapDuration 450ms)
        let upTrigger = detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 100.6)
        XCTAssertFalse(upTrigger, "Holding modifier longer than maxTapDuration must not trigger")
    }
    
    func testComboWithOtherKeyDoesNotTrigger() {
        let detector = SingleKeyDetector()
        detector.targetKey = .rightOption
        
        // Key down
        _ = detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 100.0)
        
        // Another key (e.g. 'A' or 'Tab') is pressed during hold
        detector.notifyOtherEventOccurred()
        XCTAssertTrue(detector.comboUsed)
        
        // Key up
        let upTrigger = detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 100.1)
        XCTAssertFalse(upTrigger, "Modifier used in combination with another key must not trigger")
    }
    
    func testComboWithAnotherModifierDoesNotTrigger() {
        let detector = SingleKeyDetector()
        detector.targetKey = .rightOption
        
        // Right Option down
        _ = detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 100.0)
        
        // Shift modifier changes while Option is down (keyCode 56)
        _ = detector.handleModifierChange(keyCode: 56, flagsRaw: 0x0040 | 0x0002, timestamp: 100.05)
        XCTAssertTrue(detector.comboUsed)
        
        // Right Option up
        let upTrigger = detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0002, timestamp: 100.1)
        XCTAssertFalse(upTrigger, "Another modifier pressed during hold must prevent trigger")
    }
    
    func testDisabledTargetDoesNotTrigger() {
        let detector = SingleKeyDetector()
        detector.targetKey = .disabled
        
        let down = detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 100.0)
        let up = detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 100.05)
        
        XCTAssertFalse(down)
        XCTAssertFalse(up)
    }
    
    func testCapsLockTriggerAndDebounce() {
        let detector = SingleKeyDetector()
        detector.targetKey = .capsLock
        
        // First Caps Lock press (keyCode 57)
        let trigger1 = detector.handleModifierChange(keyCode: 57, flagsRaw: 0, timestamp: 100.0)
        XCTAssertTrue(trigger1, "Caps lock press should trigger")
        
        // Rapid bounce (50ms later)
        let trigger2 = detector.handleModifierChange(keyCode: 57, flagsRaw: 0, timestamp: 100.05)
        XCTAssertFalse(trigger2, "Debounce should suppress rapid bounce")
        
        // Subsequent press after debounce period (300ms later)
        let trigger3 = detector.handleModifierChange(keyCode: 57, flagsRaw: 0, timestamp: 100.35)
        XCTAssertTrue(trigger3, "Subsequent Caps Lock after debounce must trigger")
    }
    
    func testRightCommandTap() {
        let detector = SingleKeyDetector()
        detector.targetKey = .rightCommand
        
        // Right Command down (mask 0x0010, keyCode 54)
        _ = detector.handleModifierChange(keyCode: 54, flagsRaw: 0x0010, timestamp: 200.0)
        // Right Command up
        let trigger = detector.handleModifierChange(keyCode: 54, flagsRaw: 0, timestamp: 200.08)
        XCTAssertTrue(trigger, "Right Command clean tap should trigger")
    }
    
    func testRightShiftTap() {
        let detector = SingleKeyDetector()
        detector.targetKey = .rightShift
        
        // Right Shift down (mask 0x0004, keyCode 60)
        _ = detector.handleModifierChange(keyCode: 60, flagsRaw: 0x0004, timestamp: 300.0)
        // Right Shift up
        let trigger = detector.handleModifierChange(keyCode: 60, flagsRaw: 0, timestamp: 300.09)
        XCTAssertTrue(trigger, "Right Shift clean tap should trigger")
    }
    
    func testFnKeyTap() {
        let detector = SingleKeyDetector()
        detector.targetKey = .fn
        
        // Fn down (NSEvent.ModifierFlags.function = 1 << 23 = 0x00800000, keyCode 63)
        let fnFlags: UInt = NSEvent.ModifierFlags.function.rawValue
        _ = detector.handleModifierChange(keyCode: 63, flagsRaw: fnFlags, timestamp: 400.0)
        XCTAssertTrue(detector.isKeyDown)
        
        // Fn up
        let trigger = detector.handleModifierChange(keyCode: 63, flagsRaw: 0, timestamp: 400.1)
        XCTAssertTrue(trigger, "Fn clean tap should trigger")
    }
    
    func testLeftControlTapWithoutDeviceMask() {
        let detector = SingleKeyDetector()
        detector.targetKey = .leftControl
        
        // Left Control down with standard Carbon/CGEventFlags maskControl (0x40000) without low device bits
        let downTrigger = detector.handleModifierChange(
            keyCode: 59,
            flagsRaw: UInt(NSEvent.ModifierFlags.control.rawValue),
            timestamp: 450.0
        )
        XCTAssertFalse(downTrigger)
        XCTAssertTrue(detector.isKeyDown)
        
        // Left Control up
        let upTrigger = detector.handleModifierChange(
            keyCode: 59,
            flagsRaw: 0,
            timestamp: 450.08
        )
        XCTAssertTrue(upTrigger, "Clean Left Control tap with high modifier flags only should trigger")
        XCTAssertFalse(detector.isKeyDown)
    }

    func testMouseClickCancelsModifierTap() {
        let detector = SingleKeyDetector()
        detector.targetKey = .rightOption
        
        // Right Option down
        _ = detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 500.0)
        // Mouse click occurs during hold
        detector.notifyOtherEventOccurred()
        XCTAssertTrue(detector.comboUsed)
        
        // Right Option up
        let trigger = detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 500.1)
        XCTAssertFalse(trigger, "Mouse click during modifier hold must cancel single-key trigger")
    }
    
    func testHighBitFlagsDoNotTrap() {
        let detector = SingleKeyDetector()
        detector.targetKey = .rightOption

        // Bit >= 32 set alongside rightOption device mask (e.g. from virtual HID drivers)
        let highFlags: UInt = (UInt(1) << 40) | 0x0040
        let down = detector.handleModifierChange(keyCode: 61, flagsRaw: highFlags, timestamp: 600.0)
        XCTAssertFalse(down)
        XCTAssertTrue(detector.isKeyDown)

        let up = detector.handleModifierChange(keyCode: 61, flagsRaw: UInt(1) << 40, timestamp: 600.08)
        XCTAssertTrue(up)
    }

    // MARK: - LayoutSwitchKey Enum Tests
    
    func testLayoutSwitchKeyCodable() throws {
        for key in LayoutSwitchKey.allCases {
            let data = try JSONEncoder().encode(key)
            let decoded = try JSONDecoder().decode(LayoutSwitchKey.self, from: data)
            XCTAssertEqual(key, decoded)
        }
    }
    
    func testLayoutSwitchKeyKeyCodes() {
        XCTAssertNil(LayoutSwitchKey.disabled.keyCode)
        XCTAssertEqual(LayoutSwitchKey.rightOption.keyCode, 61)
        XCTAssertEqual(LayoutSwitchKey.rightCommand.keyCode, 54)
        XCTAssertEqual(LayoutSwitchKey.rightShift.keyCode, 60)
        XCTAssertEqual(LayoutSwitchKey.rightControl.keyCode, 62)
        XCTAssertEqual(LayoutSwitchKey.capsLock.keyCode, 57)
        XCTAssertEqual(LayoutSwitchKey.leftOption.keyCode, 58)
        XCTAssertEqual(LayoutSwitchKey.leftControl.keyCode, 59)
        XCTAssertEqual(LayoutSwitchKey.leftCommand.keyCode, 55)
        XCTAssertEqual(LayoutSwitchKey.leftShift.keyCode, 56)
        XCTAssertEqual(LayoutSwitchKey.fn.keyCode, 63)
    }
    
    @MainActor
    func testLayoutSwitchKeyDisplayNames() {
        for key in LayoutSwitchKey.allCases {
            XCTAssertFalse(key.displayName.isEmpty)
        }
    }

    // MARK: - HoldToTalkDetector Tests

    func testHoldToTalkPressAndRelease() {
        let detector = HoldToTalkDetector()
        detector.targetKey = .rightOption

        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 100.0), .pressed)
        XCTAssertTrue(detector.isKeyDown)
        // Repeated down event while already held should be ignored
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 100.1), .none)
        // Release should emit .released
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 101.2), .released)
        XCTAssertFalse(detector.isKeyDown)
        // Extra up event should be ignored
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 101.3), .none)
    }

    func testHoldToTalkComboWithinGraceCancelsOnceAndSuppressesRelease() {
        let detector = HoldToTalkDetector()
        detector.targetKey = .rightOption

        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 100.0), .pressed)
        XCTAssertEqual(detector.notifyOtherEventOccurred(timestamp: 100.1), .comboCancelled)
        // Second key event during same hold should not cancel again
        XCTAssertEqual(detector.notifyOtherEventOccurred(timestamp: 100.15), .none)
        // Releasing after combo must not emit .released
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 100.2), .none)
        XCTAssertFalse(detector.isKeyDown)
    }

    func testHoldToTalkOtherEventAfterGraceDoesNotCancelOrSuppressRelease() {
        let detector = HoldToTalkDetector()
        detector.targetKey = .rightOption

        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 100.0), .pressed)
        // Mouse click 1 second into dictation must not cancel or trap release
        XCTAssertEqual(detector.notifyOtherEventOccurred(timestamp: 101.0), .none)
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 101.5), .released)
        XCTAssertFalse(detector.isKeyDown)
    }

    func testHoldToTalkOtherModifierWithinGraceCancelsHold() {
        let detector = HoldToTalkDetector()
        detector.targetKey = .rightOption

        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 100.0), .pressed)
        XCTAssertEqual(detector.handleModifierChange(keyCode: 56, flagsRaw: 0x0040 | 0x0002, timestamp: 100.05), .comboCancelled)
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0002, timestamp: 100.1), .none)
    }

    func testHoldToTalkIgnoresCapsLockAndDisabled() {
        let detector = HoldToTalkDetector()
        detector.targetKey = .capsLock
        XCTAssertEqual(detector.handleModifierChange(keyCode: 57, flagsRaw: 0, timestamp: 100.0), .none)
        XCTAssertEqual(detector.handleModifierChange(keyCode: 57, flagsRaw: 0x00010000, timestamp: 100.1), .none)

        detector.targetKey = .disabled
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 100.0), .none)
    }

    func testHoldToTalkRightOptionReleaseWhileLeftOptionHeld() {
        let detector = HoldToTalkDetector()
        detector.targetKey = .rightOption

        // Press Right Option (0x0040)
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x80040, timestamp: 100.0), .pressed)
        // Hold Left Option (0x0020) later after grace window
        XCTAssertEqual(detector.handleModifierChange(keyCode: 58, flagsRaw: 0x80060, timestamp: 101.0), .none)
        // Release Right Option while Left Option (0x0020) and generic .option (0x80000) remain set
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x80020, timestamp: 101.5), .released)
        XCTAssertFalse(detector.isKeyDown)
    }

    // MARK: - TapOrHoldDetector Tests

    func testTapOrHoldShortTapLatchesThenSecondTapStops() {
        let detector = TapOrHoldDetector()
        detector.targetKey = .rightOption

        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 10.0), .started)
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 10.12), .latchedToggle)
        XCTAssertTrue(detector.isLatched)

        // Second tap starts no new session and stops toggle on release.
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 12.0), .none)
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 12.1), .stoppedFromToggle)
        XCTAssertFalse(detector.isLatched)
    }

    func testTapOrHoldLongHoldStopsFromHoldWithoutLatching() {
        let detector = TapOrHoldDetector()
        detector.targetKey = .rightOption

        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 10.0), .started)
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 10.65), .stoppedFromHold)
        XCTAssertFalse(detector.isLatched)
    }

    func testTapOrHoldComboCancelsWhenUnlatched() {
        let detector = TapOrHoldDetector()
        detector.targetKey = .rightOption

        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 10.0), .started)
        XCTAssertEqual(detector.notifyOtherEventOccurred(timestamp: 10.08), .comboCancelled)
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 10.15), .none)
        XCTAssertFalse(detector.isLatched)
    }

    func testTapOrHoldResetsStaleLatchAfterExternalCancel() {
        let detector = TapOrHoldDetector()
        detector.targetKey = .rightOption

        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 10.0), .started)
        XCTAssertEqual(detector.handleModifierChange(keyCode: 61, flagsRaw: 0, timestamp: 10.1), .latchedToggle)
        XCTAssertTrue(detector.isLatched)

        // External Esc cancel happened -> isCurrentlyActive is false.
        XCTAssertEqual(
            detector.handleModifierChange(keyCode: 61, flagsRaw: 0x0040, timestamp: 15.0, isCurrentlyActive: false),
            .started
        )
        XCTAssertFalse(detector.isLatched)
    }
}
