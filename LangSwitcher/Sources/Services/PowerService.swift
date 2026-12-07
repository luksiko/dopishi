import Foundation
import IOKit.ps

// MARK: - Power Service
// Monitors system power sources (AC power vs Battery power) using IOKit.ps.
// Allows LangSwitcher to automatically pause AI inference to save battery.

private final class WeakPowerServiceBox {
    weak var service: PowerService?

    init(_ service: PowerService) {
        self.service = service
    }
}

@MainActor
final class PowerService: ObservableObject {
    
    static let shared = PowerService()
    
    @Published private(set) var isOnBattery: Bool = false
    @Published private(set) var powerSourceDescription: String = "AC Power"
    
    private var runLoopSource: CFRunLoopSource?
    private var callbackContext: UnsafeMutableRawPointer?
    private let powerSourceProvider: (() -> (isOnBattery: Bool, description: String))?
    
    init(powerSourceProvider: (() -> (isOnBattery: Bool, description: String))? = nil) {
        self.powerSourceProvider = powerSourceProvider
        updatePowerStatus()
        startMonitoring()
    }
    
    deinit {
        let source = runLoopSource
        let contextAddress = callbackContext.map { UInt(bitPattern: $0) }
        guard source != nil || contextAddress != nil else { return }

        let cleanup = {
            if let source {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            if let contextAddress, let context = UnsafeMutableRawPointer(bitPattern: contextAddress) {
                Unmanaged<WeakPowerServiceBox>.fromOpaque(context).release()
            }
        }

        if Thread.isMainThread {
            cleanup()
        } else {
            DispatchQueue.main.async(execute: cleanup)
        }
    }
    
    func updatePowerStatus() {
        if let customProvider = powerSourceProvider {
            let result = customProvider()
            self.isOnBattery = result.isOnBattery
            self.powerSourceDescription = result.description
            return
        }
        
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            self.isOnBattery = false
            self.powerSourceDescription = "AC Power"
            return
        }
        
        let type = (IOPSGetProvidingPowerSourceType(blob)?.takeRetainedValue() as String?) ?? ""
        let battery = (type == (kIOPMBatteryPowerKey as String))
        self.isOnBattery = battery
        self.powerSourceDescription = battery ? "Battery" : "AC Power"
        
        if battery && SettingsManager.shared.aiBatteryModeEnabled && SettingsManager.shared.aiBatteryPolicy == .pauseInference {
            AIInferenceEngine.shared.stop()
        }
    }
    
    private func startMonitoring() {
        guard powerSourceProvider == nil else { return }
        stopMonitoring()

        let box = WeakPowerServiceBox(self)
        let context = Unmanaged.passRetained(box).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context = context else { return }
            let box = Unmanaged<WeakPowerServiceBox>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async {
                box.service?.updatePowerStatus()
            }
        }, context)?.takeRetainedValue() else {
            Unmanaged<WeakPowerServiceBox>.fromOpaque(context).release()
            return
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.callbackContext = context
        self.runLoopSource = source
    }

    private func stopMonitoring() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let context = callbackContext {
            Unmanaged<WeakPowerServiceBox>.fromOpaque(context).release()
            callbackContext = nil
        }
    }
}
