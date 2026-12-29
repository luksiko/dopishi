import Foundation
import Cocoa
import Carbon

// MARK: - Single Key Detector
/// Pure state detector for single-key modifier taps (e.g. Right Option, Right Command, Caps Lock)
final class SingleKeyDetector {
    
    var targetKey: LayoutSwitchKey = .disabled
    var maxTapDuration: TimeInterval = 0.45 // 450ms max between down and up
    var minTapDuration: TimeInterval = 0.01 // 10ms min to avoid hardware jitter
    
    private(set) var isKeyDown: Bool = false
    private(set) var keyDownTime: TimeInterval = 0
    private(set) var comboUsed: Bool = false
    private var lastTriggerTime: TimeInterval = 0
    
    func reset() {
        isKeyDown = false
        keyDownTime = 0
        comboUsed = false
    }
    
    /// Called when any regular key event occurs (e.g. keyDown or non-target modifier)
    func notifyOtherEventOccurred() {
        if isKeyDown {
            comboUsed = true
        }
    }
    
    /// Process a flagsChanged event
    /// - Returns: true if this event completes a valid single-key tap and should trigger a layout switch
    func handleModifierChange(
        keyCode: UInt16,
        flagsRaw: UInt,
        timestamp: TimeInterval
    ) -> Bool {
        guard targetKey != .disabled, let targetKeyCode = targetKey.keyCode else {
            return false
        }
        
        // Caps Lock special handling:
        // In macOS, pressing Caps Lock generates flagsChanged with keyCode 57
        if targetKey == .capsLock {
            if keyCode == targetKeyCode {
                if timestamp - lastTriggerTime > 0.2 { // 200ms debounce
                    lastTriggerTime = timestamp
                    return true
                }
            }
            return false
        }
        
        // Target modifier key changed
        if keyCode == targetKeyCode {
            let isDown = targetKey.isPressed(flagsRaw: flagsRaw)
            
            if isDown {
                // Key pressed down
                isKeyDown = true
                keyDownTime = timestamp
                comboUsed = false
                return false
            } else {
                // Key released
                let wasDown = isKeyDown
                let hadNoCombo = !comboUsed
                let duration = timestamp - keyDownTime
                reset()
                
                if wasDown && hadNoCombo && duration <= maxTapDuration && duration >= minTapDuration {
                    lastTriggerTime = timestamp
                    return true
                }
                return false
            }
        } else {
            // Another modifier changed while our target key was held down
            if isKeyDown {
                comboUsed = true
            }
            return false
        }
    }
}

// MARK: - Hold-To-Talk Detector
/// Pure state detector for push-to-talk modifier holds (press to start, release to stop).
final class HoldToTalkDetector {
    enum Event: Equatable {
        case none
        case pressed
        case released
        case comboCancelled
    }

    var targetKey: LayoutSwitchKey = .disabled
    /// Another key or mouse event within this window after press is treated as a shortcut combo.
    /// After this window, accidental clicks/keys do not cancel or suppress release.
    var comboGraceDuration: TimeInterval = 0.35

    private(set) var isKeyDown: Bool = false
    private(set) var keyDownTime: TimeInterval = 0
    private(set) var comboUsed: Bool = false

    func reset() {
        isKeyDown = false
        keyDownTime = 0
        comboUsed = false
    }

    /// Called when any non-target key or mouse event occurs.
    /// Returns `.comboCancelled` once if the target modifier was just pressed (shortcut combo).
    func notifyOtherEventOccurred(timestamp: TimeInterval) -> Event {
        guard isKeyDown, !comboUsed else { return .none }
        guard timestamp - keyDownTime <= comboGraceDuration else { return .none }
        comboUsed = true
        return .comboCancelled
    }

    /// Process a `flagsChanged` event for push-to-talk.
    func handleModifierChange(keyCode: UInt16, flagsRaw: UInt, timestamp: TimeInterval) -> Event {
        guard targetKey != .disabled,
              targetKey != .capsLock,
              let targetKeyCode = targetKey.keyCode else {
            return .none
        }

        if keyCode == targetKeyCode {
            let isDown = targetKey.isPressed(flagsRaw: flagsRaw)

            if isDown {
                guard !isKeyDown else { return .none }
                isKeyDown = true
                keyDownTime = timestamp
                comboUsed = false
                return .pressed
            } else {
                guard isKeyDown else { return .none }
                let hadCombo = comboUsed
                reset()
                return hadCombo ? .none : .released
            }
        } else {
            return notifyOtherEventOccurred(timestamp: timestamp)
        }
    }
}

// MARK: - Tap-Or-Hold Detector
/// Pure state detector for hybrid dictation activation:
/// short tap latches hands-free toggle mode (next tap stops), while holding >= `holdThreshold`
/// acts as push-to-talk (release stops immediately).
final class TapOrHoldDetector {
    enum Event: Equatable {
        case none
        case started
        case stoppedFromHold
        case latchedToggle
        case stoppedFromToggle
        case comboCancelled
    }

    var targetKey: LayoutSwitchKey = .disabled
    var holdThreshold: TimeInterval = 0.30
    var comboGraceDuration: TimeInterval = 0.35

    private(set) var isKeyDown: Bool = false
    private(set) var keyDownTime: TimeInterval = 0
    private(set) var comboUsed: Bool = false
    private(set) var isLatched: Bool = false

    func reset() {
        isKeyDown = false
        keyDownTime = 0
        comboUsed = false
        isLatched = false
    }

    /// Called when any non-target key or mouse event occurs.
    /// Returns `.comboCancelled` once if the target modifier was just pressed (shortcut combo)
    /// while not already in a latched hands-free session.
    func notifyOtherEventOccurred(timestamp: TimeInterval) -> Event {
        guard isKeyDown, !comboUsed else { return .none }
        guard timestamp - keyDownTime <= comboGraceDuration else { return .none }
        comboUsed = true
        return isLatched ? .none : .comboCancelled
    }

    /// Process a `flagsChanged` event for hybrid tap-or-hold activation.
    /// Pass `isCurrentlyActive: false` when the dictation session was cancelled externally (e.g. Esc)
    /// so any stale latch automatically resets before handling the event.
    func handleModifierChange(
        keyCode: UInt16,
        flagsRaw: UInt,
        timestamp: TimeInterval,
        isCurrentlyActive: Bool = true
    ) -> Event {
        guard targetKey != .disabled,
              targetKey != .capsLock,
              let targetKeyCode = targetKey.keyCode else {
            return .none
        }

        if isLatched && !isCurrentlyActive {
            isLatched = false
        }

        if keyCode == targetKeyCode {
            let isDown = targetKey.isPressed(flagsRaw: flagsRaw)

            if isDown {
                guard !isKeyDown else { return .none }
                isKeyDown = true
                keyDownTime = timestamp
                comboUsed = false
                return isLatched ? .none : .started
            } else {
                guard isKeyDown else { return .none }
                let duration = timestamp - keyDownTime
                let hadCombo = comboUsed
                isKeyDown = false
                keyDownTime = 0
                comboUsed = false

                if hadCombo {
                    return .none
                }
                if isLatched {
                    isLatched = false
                    return .stoppedFromToggle
                }
                if duration < holdThreshold {
                    isLatched = true
                    return .latchedToggle
                }
                return .stoppedFromHold
            }
        } else {
            return notifyOtherEventOccurred(timestamp: timestamp)
        }
    }
}

// MARK: - Single Key Layout Switcher
/// Listens globally for a single key press (e.g. Right Option, Caps Lock) and triggers layout switching or push-to-talk.
final class SingleKeyLayoutSwitcher {
    
    typealias SwitchAction = () -> Void

    private enum Mode {
        case tap
        case hold
        case tapOrHold
    }
    
    private var mode: Mode = .tap
    private var action: SwitchAction?
    private var holdPressAction: SwitchAction?
    private var holdReleaseAction: SwitchAction?
    private var holdComboCancelAction: SwitchAction?
    private var tapOrHoldIsActive: (() -> Bool)?
    private var tapOrHoldStartAction: SwitchAction?
    private var tapOrHoldStopHoldAction: SwitchAction?
    private var tapOrHoldStopToggleAction: SwitchAction?
    private var tapOrHoldComboCancelAction: SwitchAction?
    private var registeredKey: LayoutSwitchKey = .disabled
    private var isUsingEventTap: Bool = false
    let detector = SingleKeyDetector()
    let holdDetector = HoldToTalkDetector()
    let tapOrHoldDetector = TapOrHoldDetector()
    
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    
    private var flagsGlobalMonitor: Any?
    private var flagsLocalMonitor: Any?
    private var keyGlobalMonitor: Any?
    private var keyLocalMonitor: Any?
    private var mouseGlobalMonitor: Any?
    private var mouseLocalMonitor: Any?
    
    deinit {
        unregister()
    }
    
    /// Register a designated key for layout switching (tap mode)
    func register(key: LayoutSwitchKey, action: @escaping SwitchAction) {
        unregister()
        
        guard key != .disabled else { return }
        
        self.mode = .tap
        self.action = action
        self.registeredKey = key
        detector.targetKey = key
        
        // First try creating a CGEventTap for zero latency and event consumption (Caps Lock)
        if installEventTap() {
            isUsingEventTap = true
        } else {
            isUsingEventTap = false
            NSLog("[LangSwitcher] SingleKeyLayoutSwitcher: CGEventTap not available, falling back to NSEvent monitors")
            installNSEventMonitors()
        }
    }

    /// Register a designated modifier key for push-to-talk (hold mode).
    func registerHold(
        key: LayoutSwitchKey,
        onPress: @escaping SwitchAction,
        onRelease: @escaping SwitchAction,
        onComboCancel: @escaping SwitchAction
    ) {
        unregister()

        guard key != .disabled, key != .capsLock else { return }

        self.mode = .hold
        self.holdPressAction = onPress
        self.holdReleaseAction = onRelease
        self.holdComboCancelAction = onComboCancel
        self.registeredKey = key
        holdDetector.targetKey = key

        if installEventTap() {
            isUsingEventTap = true
        } else {
            isUsingEventTap = false
            NSLog("[LangSwitcher] SingleKeyLayoutSwitcher: CGEventTap not available for hold mode, falling back to NSEvent monitors")
            installNSEventMonitors()
        }
    }

    /// Register a designated modifier key for hybrid tap-or-hold activation.
    func registerTapOrHold(
        key: LayoutSwitchKey,
        isActive: @escaping () -> Bool,
        onStart: @escaping SwitchAction,
        onStopFromHold: @escaping SwitchAction,
        onStopFromToggle: @escaping SwitchAction,
        onComboCancel: @escaping SwitchAction
    ) {
        unregister()

        guard key != .disabled, key != .capsLock else { return }

        self.mode = .tapOrHold
        self.tapOrHoldIsActive = isActive
        self.tapOrHoldStartAction = onStart
        self.tapOrHoldStopHoldAction = onStopFromHold
        self.tapOrHoldStopToggleAction = onStopFromToggle
        self.tapOrHoldComboCancelAction = onComboCancel
        self.registeredKey = key
        tapOrHoldDetector.targetKey = key

        if installEventTap() {
            isUsingEventTap = true
        } else {
            isUsingEventTap = false
            NSLog("[LangSwitcher] SingleKeyLayoutSwitcher: CGEventTap not available for tap-or-hold mode, falling back to NSEvent monitors")
            installNSEventMonitors()
        }
    }

    /// Upgrades from NSEvent fallback monitors to a CGEventTap once Accessibility permission is granted.
    func upgradeToEventTapIfNeeded() {
        guard !isUsingEventTap,
              registeredKey != .disabled,
              AXIsProcessTrusted() else {
            return
        }
        let key = registeredKey
        switch mode {
        case .tap:
            guard let savedAction = action else { return }
            NSLog("[LangSwitcher] SingleKeyLayoutSwitcher: Accessibility granted, upgrading to CGEventTap for \(key.rawValue)")
            register(key: key, action: savedAction)
        case .hold:
            guard let onPress = holdPressAction,
                  let onRelease = holdReleaseAction,
                  let onComboCancel = holdComboCancelAction else { return }
            NSLog("[LangSwitcher] SingleKeyLayoutSwitcher: Accessibility granted, upgrading hold mode to CGEventTap for \(key.rawValue)")
            registerHold(key: key, onPress: onPress, onRelease: onRelease, onComboCancel: onComboCancel)
        case .tapOrHold:
            guard let isActive = tapOrHoldIsActive,
                  let onStart = tapOrHoldStartAction,
                  let onStopHold = tapOrHoldStopHoldAction,
                  let onStopToggle = tapOrHoldStopToggleAction,
                  let onComboCancel = tapOrHoldComboCancelAction else { return }
            NSLog("[LangSwitcher] SingleKeyLayoutSwitcher: Accessibility granted, upgrading tap-or-hold mode to CGEventTap for \(key.rawValue)")
            registerTapOrHold(
                key: key,
                isActive: isActive,
                onStart: onStart,
                onStopFromHold: onStopHold,
                onStopFromToggle: onStopToggle,
                onComboCancel: onComboCancel
            )
        }
    }
    
    /// Unregister all active monitors and event taps
    func unregister() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
                runLoopSource = nil
            }
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        
        if let m = flagsGlobalMonitor { NSEvent.removeMonitor(m); flagsGlobalMonitor = nil }
        if let m = flagsLocalMonitor { NSEvent.removeMonitor(m); flagsLocalMonitor = nil }
        if let m = keyGlobalMonitor { NSEvent.removeMonitor(m); keyGlobalMonitor = nil }
        if let m = keyLocalMonitor { NSEvent.removeMonitor(m); keyLocalMonitor = nil }
        if let m = mouseGlobalMonitor { NSEvent.removeMonitor(m); mouseGlobalMonitor = nil }
        if let m = mouseLocalMonitor { NSEvent.removeMonitor(m); mouseLocalMonitor = nil }
        
        mode = .tap
        action = nil
        holdPressAction = nil
        holdReleaseAction = nil
        holdComboCancelAction = nil
        tapOrHoldIsActive = nil
        tapOrHoldStartAction = nil
        tapOrHoldStopHoldAction = nil
        tapOrHoldStopToggleAction = nil
        tapOrHoldComboCancelAction = nil
        registeredKey = .disabled
        isUsingEventTap = false
        detector.reset()
        detector.targetKey = .disabled
        holdDetector.reset()
        holdDetector.targetKey = .disabled
        tapOrHoldDetector.reset()
        tapOrHoldDetector.targetKey = .disabled
    }
    
    // MARK: - Event Tap
    
    private func installEventTap() -> Bool {
        let mask = (1 << CGEventType.flagsChanged.rawValue) |
                   (1 << CGEventType.keyDown.rawValue)
        
        let callback: CGEventTapCallBack = { proxy, type, event, refcon in
            guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
            let switcher = Unmanaged<SingleKeyLayoutSwitcher>.fromOpaque(refcon).takeUnretainedValue()
            return switcher.handleCGEvent(proxy: proxy, type: type, event: event)
        }
        
        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: refcon
        ) else {
            return false
        }
        
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        
        self.eventTap = tap
        self.runLoopSource = source
        CGEvent.tapEnable(tap: tap, enable: true)

        // Install passive mouse monitors so clicks notify the detector without intercepting in CGEventTap
        if mouseGlobalMonitor == nil {
            let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            mouseGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self] _ in
                self?.handleOtherEvent()
            }
        }
        if mouseLocalMonitor == nil {
            let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            mouseLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents) { [weak self] event in
                self?.handleOtherEvent()
                return event
            }
        }
        
        NSLog("[LangSwitcher] SingleKeyLayoutSwitcher: CGEventTap installed successfully for key \(registeredKey.rawValue)")
        return true
    }

    private func handleOtherEvent() {
        switch mode {
        case .tap:
            detector.notifyOtherEventOccurred()
        case .hold:
            let now = ProcessInfo.processInfo.systemUptime
            if holdDetector.notifyOtherEventOccurred(timestamp: now) == .comboCancelled {
                DispatchQueue.main.async { [weak self] in
                    self?.holdComboCancelAction?()
                }
            }
        case .tapOrHold:
            let now = ProcessInfo.processInfo.systemUptime
            if tapOrHoldDetector.notifyOtherEventOccurred(timestamp: now) == .comboCancelled {
                DispatchQueue.main.async { [weak self] in
                    self?.tapOrHoldComboCancelAction?()
                }
            }
        }
    }

    private func dispatchHoldEvent(_ event: HoldToTalkDetector.Event) {
        switch event {
        case .none:
            break
        case .pressed:
            DispatchQueue.main.async { [weak self] in
                self?.holdPressAction?()
            }
        case .released:
            DispatchQueue.main.async { [weak self] in
                self?.holdReleaseAction?()
            }
        case .comboCancelled:
            DispatchQueue.main.async { [weak self] in
                self?.holdComboCancelAction?()
            }
        }
    }

    private func dispatchTapOrHoldEvent(_ event: TapOrHoldDetector.Event) {
        switch event {
        case .none, .latchedToggle:
            break
        case .started:
            DispatchQueue.main.async { [weak self] in
                self?.tapOrHoldStartAction?()
            }
        case .stoppedFromHold:
            DispatchQueue.main.async { [weak self] in
                self?.tapOrHoldStopHoldAction?()
            }
        case .stoppedFromToggle:
            DispatchQueue.main.async { [weak self] in
                self?.tapOrHoldStopToggleAction?()
            }
        case .comboCancelled:
            DispatchQueue.main.async { [weak self] in
                self?.tapOrHoldComboCancelAction?()
            }
        }
    }
    
    private func handleCGEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        
        if type == .keyDown {
            handleOtherEvent()
            return Unmanaged.passUnretained(event)
        }
        
        if type == .flagsChanged {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let flagsRaw = UInt(event.flags.rawValue)

            switch mode {
            case .tap:
                let now = ProcessInfo.processInfo.systemUptime
                let shouldTrigger = detector.handleModifierChange(
                    keyCode: keyCode,
                    flagsRaw: flagsRaw,
                    timestamp: now
                )
                
                // Caps Lock special handling: always consume the event to prevent OS caps-lock toggle
                if detector.targetKey == .capsLock && keyCode == 57 {
                    if shouldTrigger {
                        DispatchQueue.main.async { [weak self] in
                            self?.action?()
                        }
                    }
                    return nil
                }
                
                if shouldTrigger {
                    DispatchQueue.main.async { [weak self] in
                        self?.action?()
                    }
                }
            case .hold:
                let now = ProcessInfo.processInfo.systemUptime
                let holdEvent = holdDetector.handleModifierChange(
                    keyCode: keyCode,
                    flagsRaw: flagsRaw,
                    timestamp: now
                )
                dispatchHoldEvent(holdEvent)
            case .tapOrHold:
                let now = ProcessInfo.processInfo.systemUptime
                let active = tapOrHoldIsActive?() ?? true
                let event = tapOrHoldDetector.handleModifierChange(
                    keyCode: keyCode,
                    flagsRaw: flagsRaw,
                    timestamp: now,
                    isCurrentlyActive: active
                )
                dispatchTapOrHoldEvent(event)
            }
        }
        
        return Unmanaged.passUnretained(event)
    }
    
    // MARK: - NSEvent Monitors Fallback
    
    private func installNSEventMonitors() {
        flagsGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleNSEventFlags(event)
        }
        
        flagsLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleNSEventFlags(event)
            return event
        }
        
        keyGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            self?.handleOtherEvent()
        }
        
        keyLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleOtherEvent()
            return event
        }
        
        let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        mouseGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self] _ in
            self?.handleOtherEvent()
        }
        mouseLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents) { [weak self] event in
            self?.handleOtherEvent()
            return event
        }
    }
    
    private func handleNSEventFlags(_ event: NSEvent) {
        switch mode {
        case .tap:
            let now = ProcessInfo.processInfo.systemUptime
            let shouldTrigger = detector.handleModifierChange(
                keyCode: event.keyCode,
                flagsRaw: event.modifierFlags.rawValue,
                timestamp: now
            )
            if shouldTrigger {
                DispatchQueue.main.async { [weak self] in
                    self?.action?()
                }
            }
        case .hold:
            let now = ProcessInfo.processInfo.systemUptime
            let holdEvent = holdDetector.handleModifierChange(
                keyCode: event.keyCode,
                flagsRaw: event.modifierFlags.rawValue,
                timestamp: now
            )
            dispatchHoldEvent(holdEvent)
        case .tapOrHold:
            let now = ProcessInfo.processInfo.systemUptime
            let active = tapOrHoldIsActive?() ?? true
            let result = tapOrHoldDetector.handleModifierChange(
                keyCode: event.keyCode,
                flagsRaw: event.modifierFlags.rawValue,
                timestamp: now,
                isCurrentlyActive: active
            )
            dispatchTapOrHoldEvent(result)
        }
    }
}
