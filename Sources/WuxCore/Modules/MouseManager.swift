import Carbon.HIToolbox
import Combine
import CoreGraphics
import Foundation
import IOKit
import IOKit.hidsystem

struct SystemPointerState: Equatable {
    var linearScaling: Bool
    var pointerSpeed: Double
    var externalMouseCount: Int
    var resolutionDPI: Double = 400.0
}

final class MouseManager: ObservableObject, @unchecked Sendable {
    static let shared = MouseManager()

    @Published private(set) var liveState = SystemPointerState(linearScaling: false, pointerSpeed: 0.6875, externalMouseCount: 0)

    private init() {}

    private let lock = NSLock()

    // Pointer acceleration & linear speed controller state
    private var cancellables = Set<AnyCancellable>()
    private var isMonitoring: Bool = false
    private var hidEventClient: CFTypeRef?
    private var baselineCaptured: Bool = false
    private var baselineLinear: Bool = false
    private var baselineSpeed: Double = 0.6875
    private var baselineResolutions: [UInt64: Double] = [:]
    private var lastAppliedSignature: String?

    private struct HIDClientAPI {
        typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
        typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary?) -> Void
        typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
        typealias MatchingCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, CFTypeRef?) -> Void
        typealias RegisterMatchingFn = @convention(c) (CFTypeRef, MatchingCallback, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
        typealias ScheduleRunLoopFn = @convention(c) (CFTypeRef, CFRunLoop, CFString) -> Void
        typealias ServiceSetPropFn = @convention(c) (CFTypeRef, CFString, CFTypeRef) -> UInt8
        typealias ServiceCopyPropFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
        typealias ServiceConformsToFn = @convention(c) (CFTypeRef, UInt32, UInt32) -> UInt8

        let create: CreateFn
        let setMatching: SetMatchingFn
        let copyServices: CopyServicesFn
        let registerMatching: RegisterMatchingFn
        let scheduleRunLoop: ScheduleRunLoopFn
        let serviceSetProperty: ServiceSetPropFn
        let serviceCopyProperty: ServiceCopyPropFn
        let serviceConformsTo: ServiceConformsToFn

        static func load() -> HIDClientAPI? {
            guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
                return nil
            }
            guard let pCreate = dlsym(handle, "IOHIDEventSystemClientCreate"),
                  let pSetMatching = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
                  let pCopyServices = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
                  let pRegMatch = dlsym(handle, "IOHIDEventSystemClientRegisterDeviceMatchingCallback"),
                  let pSched = dlsym(handle, "IOHIDEventSystemClientScheduleWithRunLoop"),
                  let pSetProp = dlsym(handle, "IOHIDServiceClientSetProperty"),
                  let pCopyProp = dlsym(handle, "IOHIDServiceClientCopyProperty"),
                  let pConforms = dlsym(handle, "IOHIDServiceClientConformsTo") else {
                return nil
            }
            return HIDClientAPI(
                create: unsafeBitCast(pCreate, to: CreateFn.self),
                setMatching: unsafeBitCast(pSetMatching, to: SetMatchingFn.self),
                copyServices: unsafeBitCast(pCopyServices, to: CopyServicesFn.self),
                registerMatching: unsafeBitCast(pRegMatch, to: RegisterMatchingFn.self),
                scheduleRunLoop: unsafeBitCast(pSched, to: ScheduleRunLoopFn.self),
                serviceSetProperty: unsafeBitCast(pSetProp, to: ServiceSetPropFn.self),
                serviceCopyProperty: unsafeBitCast(pCopyProp, to: ServiceCopyPropFn.self),
                serviceConformsTo: unsafeBitCast(pConforms, to: ServiceConformsToFn.self)
            )
        }
    }

    private lazy var hidAPI: HIDClientAPI? = HIDClientAPI.load()

    /// Converts a macOS pointer tracking multiplier (e.g. 1.0 or 0.6875) to 16.16 fixed-point.
    static func fixedPointSpeed(for speed: Double) -> Int32 {
        let clamped = max(0.0, min(5.0, speed))
        return Int32((clamped * 65536.0).rounded())
    }

    // MARK: - Pointer Acceleration & Linear Speed Lifecycle

    func startMonitoring() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let alreadyRunning = self.lock.withLock { self.isMonitoring }
            guard !alreadyRunning else { return }

            self.captureBaselineIfNeeded()
            self.setupHIDHotplugMonitor()

            struct WatchState: Equatable {
                let generalEnabled: Bool
                let mouse: MouseConfig
            }
            ConfigStore.shared.$config
                .map { WatchState(generalEnabled: $0.general.enabled, mouse: $0.mouse) }
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.applyPointerSettings()
                }
                .store(in: &self.cancellables)

            self.lock.withLock { self.isMonitoring = true }
            self.applyPointerSettings()
        }
    }

    func stopMonitoring() {
        cancellables.removeAll()
        applyPointerSettings(forceRestore: true)
        lock.withLock {
            isMonitoring = false
            hidEventClient = nil
        }
    }

    func readSystemPointerState() -> SystemPointerState {
        var linear = false
        var speed = 0.6875
        var resolutionDPI = 400.0

        if let connect = openHIDSystemConnect() {
            defer { IOServiceClose(connect) }
            var linearVal: Unmanaged<CFTypeRef>?
            if IOHIDCopyCFTypeParameter(connect, kIOHIDUseLinearScalingMouseAccelerationKey as CFString, &linearVal) == KERN_SUCCESS,
               let num = linearVal?.takeRetainedValue() as? NSNumber {
                linear = num.intValue != 0
            }
            var mouseAccelVal: Unmanaged<CFTypeRef>?
            if IOHIDCopyCFTypeParameter(connect, kIOHIDMouseAccelerationType as CFString, &mouseAccelVal) == KERN_SUCCESS,
               let num = mouseAccelVal?.takeRetainedValue() as? NSNumber {
                speed = num.doubleValue / 65536.0
            } else {
                var accelVal: Unmanaged<CFTypeRef>?
                if IOHIDCopyCFTypeParameter(connect, kIOHIDPointerAccelerationKey as CFString, &accelVal) == KERN_SUCCESS,
                   let num = accelVal?.takeRetainedValue() as? NSNumber {
                    speed = num.doubleValue / 65536.0
                }
            }
        }

        let (hidClient, mice) = externalMouseServices()
        withExtendedLifetime(hidClient) {
            if let api = hidAPI, let first = mice.first {
                if let num = api.serviceCopyProperty(first, kIOHIDPointerResolutionKey as CFString)?.takeRetainedValue() as? NSNumber {
                    let dpi = num.doubleValue / 65536.0
                    if dpi > 1.0 { resolutionDPI = dpi }
                }
            }
        }
        return SystemPointerState(linearScaling: linear, pointerSpeed: speed, externalMouseCount: mice.count, resolutionDPI: resolutionDPI)
    }

    @discardableResult
    func applyPointerSettings(forceRestore: Bool = false) -> Int {
        captureBaselineIfNeeded()

        let cfg = ConfigStore.shared.snapshot
        let active = !forceRestore && cfg.general.enabled && cfg.mouse.enabled

        let targetLinear: Bool
        let targetSpeed: Double
        let syncSpeedPref: Bool

        if active {
            targetLinear = cfg.mouse.disablePointerAcceleration
            if cfg.mouse.overridePointerSpeed {
                targetSpeed = max(0.1, min(5.0, cfg.mouse.pointerSpeed))
                syncSpeedPref = true
            } else {
                targetSpeed = lock.withLock { baselineSpeed }
                syncSpeedPref = false
            }
        } else {
            targetLinear = lock.withLock { baselineLinear }
            targetSpeed = lock.withLock { baselineSpeed }
            syncSpeedPref = true
        }

        // macOS HIDMouseAcceleration scales smoothly up to 3.0; above 3.0 we also lower HIDPointerResolution
        // on external mouse services so effective DPI/cursor speed keeps scaling cleanly up to 5.0x.
        let accelValue = min(3.0, targetSpeed)
        let extraDPIScale = targetSpeed > 3.0 ? (targetSpeed / 3.0) : 1.0
        let fixedSpeed = Self.fixedPointSpeed(for: accelValue)
        let linearNum: NSNumber = NSNumber(value: targetLinear ? 1 : 0)
        let speedNum: NSNumber = NSNumber(value: fixedSpeed)

        // 1. Apply to global IOHIDSystem parameters (takes effect immediately, no restart)
        //    CRITICAL: macOS uses kIOHIDMouseAccelerationType ("HIDMouseAcceleration") for mouse tracking speed!
        if let connect = openHIDSystemConnect() {
            defer { IOServiceClose(connect) }
            _ = IOHIDSetCFTypeParameter(connect, kIOHIDUseLinearScalingMouseAccelerationKey as CFString, linearNum)
            if (active && cfg.mouse.overridePointerSpeed) || !active {
                _ = IOHIDSetCFTypeParameter(connect, kIOHIDMouseAccelerationType as CFString, speedNum)
                _ = IOHIDSetCFTypeParameter(connect, kIOHIDPointerAccelerationKey as CFString, speedNum)
            }
        }

        // 2. Apply specifically to matching external Mouse IOHIDServiceClients (leaves Trackpads untouched)
        let (hidClient, mice) = externalMouseServices()
        withExtendedLifetime(hidClient) {
            if let api = hidAPI {
                for svc in mice {
                    _ = api.serviceSetProperty(svc, kIOHIDUseLinearScalingMouseAccelerationKey as CFString, linearNum)
                    if (active && cfg.mouse.overridePointerSpeed) || !active {
                        _ = api.serviceSetProperty(svc, kIOHIDMouseAccelerationType as CFString, speedNum)
                        _ = api.serviceSetProperty(svc, kIOHIDPointerAccelerationKey as CFString, speedNum)

                        // Scale HIDPointerResolution when speed > 3.0x (or restore baseline when <= 3.0x)
                        let key = serviceKey(for: svc, api: api)
                        var baseDPI = lock.withLock { baselineResolutions[key] }
                        if baseDPI == nil {
                            if let resNum = api.serviceCopyProperty(svc, kIOHIDPointerResolutionKey as CFString)?.takeRetainedValue() as? NSNumber {
                                let parsed = resNum.doubleValue / 65536.0
                                if parsed >= 50.0 {
                                    baseDPI = parsed
                                    lock.withLock { baselineResolutions[key] = parsed }
                                }
                            }
                        }
                        if let baseDPI = baseDPI {
                            let desiredDPI = max(80.0, (active ? (baseDPI / extraDPIScale) : baseDPI))
                            let resFixed = Int32((desiredDPI * 65536.0).rounded())
                            _ = api.serviceSetProperty(svc, kIOHIDPointerResolutionKey as CFString, NSNumber(value: resFixed))
                        }
                    }
                }
            }
        }

        // 3. Keep global macOS CFPreferences in sync so System Settings & replugged defaults match
        CFPreferencesSetValue(
            "com.apple.mouse.linear" as CFString,
            targetLinear ? kCFBooleanTrue : kCFBooleanFalse,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        if syncSpeedPref {
            CFPreferencesSetValue(
                "com.apple.mouse.scaling" as CFString,
                NSNumber(value: accelValue),
                kCFPreferencesAnyApplication,
                kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost
            )
        }
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)

        let updatedState = readSystemPointerState()
        DispatchQueue.main.async {
            self.liveState = updatedState
        }

        let sig = "\(active)|\(targetLinear)|\(fixedSpeed)|\(String(format: "%.2f", extraDPIScale))|\(mice.count)"
        let changed = lock.withLock { () -> Bool in
            if lastAppliedSignature == sig { return false }
            lastAppliedSignature = sig
            return true
        }
        if changed {
            WuxLogger.shared.info(
                "Mouse",
                String(
                    format: "Pointer sync (%@): linear=%@, speed=%.2f (HIDMouseAccel=%d, dpi=%.0f), externalMice=%d",
                    active ? "active" : "restored",
                    targetLinear ? "ON" : "OFF",
                    targetSpeed,
                    fixedSpeed,
                    updatedState.resolutionDPI,
                    mice.count
                )
            )
        }
        return mice.count
    }

    private func serviceKey(for svc: CFTypeRef, api: HIDClientAPI) -> UInt64 {
        let vid = (api.serviceCopyProperty(svc, "VendorID" as CFString)?.takeRetainedValue() as? NSNumber)?.uint64Value ?? 0
        let pid = (api.serviceCopyProperty(svc, "ProductID" as CFString)?.takeRetainedValue() as? NSNumber)?.uint64Value ?? 0
        let loc = (api.serviceCopyProperty(svc, "LocationID" as CFString)?.takeRetainedValue() as? NSNumber)?.uint64Value ?? 0
        return (vid << 32) ^ (pid << 16) ^ loc
    }

    private func captureBaselineIfNeeded() {
        let alreadyCaptured = lock.withLock { baselineCaptured }
        guard !alreadyCaptured else { return }

        var lin = false
        var spd = 0.6875

        if let connect = openHIDSystemConnect() {
            defer { IOServiceClose(connect) }
            var linearVal: Unmanaged<CFTypeRef>?
            if IOHIDCopyCFTypeParameter(connect, kIOHIDUseLinearScalingMouseAccelerationKey as CFString, &linearVal) == KERN_SUCCESS,
               let num = linearVal?.takeRetainedValue() as? NSNumber {
                lin = num.intValue != 0
            }
            var mouseAccelVal: Unmanaged<CFTypeRef>?
            if IOHIDCopyCFTypeParameter(connect, kIOHIDMouseAccelerationType as CFString, &mouseAccelVal) == KERN_SUCCESS,
               let num = mouseAccelVal?.takeRetainedValue() as? NSNumber {
                let parsed = num.doubleValue / 65536.0
                if parsed > 0.05 {
                    spd = parsed
                }
            }
        }

        lock.withLock {
            if !baselineCaptured {
                baselineLinear = lin
                baselineSpeed = spd
                baselineCaptured = true
            }
        }
    }

    private func openHIDSystemConnect() -> io_connect_t? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect)
        guard kr == KERN_SUCCESS else { return nil }
        return connect
    }

    private func setupHIDHotplugMonitor() {
        guard let api = hidAPI else { return }
        let existing = lock.withLock { hidEventClient }
        guard existing == nil else { return }

        guard let client = api.create(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        let matching: [String: Any] = [
            "DeviceUsagePage": 1,
            "DeviceUsage": 2
        ]
        api.setMatching(client, matching as CFDictionary)
        api.registerMatching(client, { _, _, _ in
            DispatchQueue.main.async {
                _ = MouseManager.shared.applyPointerSettings()
            }
        }, nil, nil)
        api.scheduleRunLoop(client, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        lock.withLock { hidEventClient = client }
    }

    private func externalMouseServices() -> (client: CFTypeRef?, services: [CFTypeRef]) {
        guard let api = hidAPI else { return (nil, []) }
        let client: CFTypeRef?
        if let existing = lock.withLock({ hidEventClient }) {
            client = existing
        } else if let created = api.create(kCFAllocatorDefault)?.takeRetainedValue() {
            let matching: [String: Any] = [
                "DeviceUsagePage": 1,
                "DeviceUsage": 2
            ]
            api.setMatching(created, matching as CFDictionary)
            client = created
        } else {
            client = nil
        }

        guard let activeClient = client,
              let services = api.copyServices(activeClient)?.takeRetainedValue() as? [AnyObject] else {
            return (client, [])
        }

        let matched: [CFTypeRef] = services.compactMap { obj in
            let ref = obj as CFTypeRef
            guard api.serviceConformsTo(ref, 1, 2) != 0 else { return nil }
            // Exclude built-in trackpads and HID Digitizer TouchPads (0x0D:0x05),
            // NOTE: do NOT check HIDTrackpadAcceleration because macOS mirrors it onto all HIDEventServiceProperties!
            if let builtIn = api.serviceCopyProperty(ref, "Built-In" as CFString)?.takeRetainedValue() as? NSNumber,
               builtIn.boolValue {
                return nil
            }
            if api.serviceConformsTo(ref, 13, 5) != 0 {
                return nil
            }
            if let product = api.serviceCopyProperty(ref, "Product" as CFString)?.takeRetainedValue() as? String,
               product.localizedCaseInsensitiveContains("Trackpad") || product.localizedCaseInsensitiveContains("Touchpad") {
                return nil
            }
            return ref
        }
        return (activeClient, matched)
    }

    // MARK: - CGEventTap Side Buttons

    func handle(type: CGEventType, event: CGEvent, config: MouseConfig) -> EventTapAction {
        guard config.enabled else { return .passThrough }

        switch type {
        case .otherMouseDown, .otherMouseUp:
            guard config.sideButtonsBackForward else { return .passThrough }
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            // Mouse side buttons: 3 = Back, 4 = Forward
            if button == 3 || button == 4 {
                if type == .otherMouseDown {
                    let keyCode = CGKeyCode(button == 3 ? kVK_ANSI_LeftBracket : kVK_ANSI_RightBracket)
                    EventTapManager.postSyntheticKeyPress(keyCode: keyCode, flags: .maskCommand)
                }
                return .consume
            }
            return .passThrough

        default:
            return .passThrough
        }
    }
}
