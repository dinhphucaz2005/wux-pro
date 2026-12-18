import Combine
import Foundation
import IOKit
import IOKit.hidsystem

struct SystemTypingState: Equatable {
    var initialRepeatMs: Int
    var keyRepeatMs: Int
    var pressAndHoldDisabled: Bool
    var fontSmoothingDisabled: Bool
}

final class TypingManager: @unchecked Sendable {
    static let shared = TypingManager()

    private init() {}

    private let lock = NSLock()
    private var cancellables = Set<AnyCancellable>()
    private var isMonitoring: Bool = false
    private var baselineCaptured: Bool = false
    private var baselineInitialNs: Int64 = 500_000_000
    private var baselineRepeatNs: Int64 = 83_333_333
    private var lastAppliedSignature: String?

    /// Converts milliseconds to IOHID nanoseconds (clamped to safe bounds).
    static func nanoseconds(forMs ms: Int) -> Int64 {
        Int64(max(10, min(2000, ms))) * 1_000_000
    }

    /// Converts milliseconds to macOS NSGlobalDomain key-repeat tick units (15ms per tick).
    static func ticks(forMs ms: Int) -> Int {
        max(1, Int((Double(max(10, ms)) / 15.0).rounded()))
    }

    func startMonitoring() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let alreadyRunning = self.lock.withLock { self.isMonitoring }
            guard !alreadyRunning else { return }

            self.captureBaselineIfNeeded()

            struct WatchState: Equatable {
                let generalEnabled: Bool
                let typing: TypingConfig
            }
            ConfigStore.shared.$config
                .map { WatchState(generalEnabled: $0.general.enabled, typing: $0.typing) }
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.applyTypingSettings()
                }
                .store(in: &self.cancellables)

            self.lock.withLock { self.isMonitoring = true }
            self.applyTypingSettings()
        }
    }

    func stopMonitoring() {
        cancellables.removeAll()
        applyTypingSettings(forceRestore: true)
        lock.withLock { isMonitoring = false }
    }

    func readSystemTypingState() -> SystemTypingState {
        var initMs = 500
        var repMs = 83

        if let connect = openHIDSystemConnect() {
            defer { IOServiceClose(connect) }
            var initVal: Unmanaged<CFTypeRef>?
            if IOHIDCopyCFTypeParameter(connect, kIOHIDInitialKeyRepeatKey as CFString, &initVal) == KERN_SUCCESS,
               let num = initVal?.takeRetainedValue() as? NSNumber {
                initMs = Int((num.doubleValue / 1_000_000.0).rounded())
            }
            var repVal: Unmanaged<CFTypeRef>?
            if IOHIDCopyCFTypeParameter(connect, kIOHIDKeyRepeatKey as CFString, &repVal) == KERN_SUCCESS,
               let num = repVal?.takeRetainedValue() as? NSNumber {
                repMs = Int((num.doubleValue / 1_000_000.0).rounded())
            }
        }

        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        var pahExists: DarwinBoolean = false
        let pahVal = CFPreferencesGetAppBooleanValue(
            "ApplePressAndHoldEnabled" as CFString,
            kCFPreferencesAnyApplication,
            &pahExists
        )
        let pressAndHoldDisabled = pahExists.boolValue ? !pahVal : false

        let fsNum = CFPreferencesCopyValue(
            "CGFontRenderingFontSmoothingDisabled" as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? NSNumber
        let fontSmoothingDisabled = (fsNum?.intValue ?? 0) != 0

        return SystemTypingState(
            initialRepeatMs: initMs,
            keyRepeatMs: repMs,
            pressAndHoldDisabled: pressAndHoldDisabled,
            fontSmoothingDisabled: fontSmoothingDisabled
        )
    }

    func applyTypingSettings(forceRestore: Bool = false) {
        captureBaselineIfNeeded()

        let cfg = ConfigStore.shared.snapshot
        let active = !forceRestore && cfg.general.enabled && cfg.typing.enabled

        let targetInitNs: Int64
        let targetRepeatNs: Int64
        let initTicks: Int
        let repeatTicks: Int

        if active && cfg.typing.fastKeyRepeat {
            targetInitNs = Self.nanoseconds(forMs: cfg.typing.initialKeyRepeatMs)
            targetRepeatNs = Self.nanoseconds(forMs: cfg.typing.keyRepeatMs)
            initTicks = Self.ticks(forMs: cfg.typing.initialKeyRepeatMs)
            repeatTicks = Self.ticks(forMs: cfg.typing.keyRepeatMs)
        } else {
            let (baseInit, baseRep) = lock.withLock { (baselineInitialNs, baselineRepeatNs) }
            targetInitNs = baseInit
            targetRepeatNs = baseRep
            initTicks = Self.ticks(forMs: Int((Double(baseInit) / 1_000_000.0).rounded()))
            repeatTicks = Self.ticks(forMs: Int((Double(baseRep) / 1_000_000.0).rounded()))
        }

        // 1. Live IOHIDSystem parameters (takes effect immediately across all apps)
        if let connect = openHIDSystemConnect() {
            defer { IOServiceClose(connect) }
            _ = IOHIDSetCFTypeParameter(connect, kIOHIDInitialKeyRepeatKey as CFString, NSNumber(value: targetInitNs))
            _ = IOHIDSetCFTypeParameter(connect, kIOHIDKeyRepeatKey as CFString, NSNumber(value: targetRepeatNs))
        }

        // 2. NSGlobalDomain preferences for Press-and-Hold, Text Overhead, Font Smoothing, and Repeat ticks
        let disablePAH = active && cfg.typing.disablePressAndHold
        let disableOverhead = active && cfg.typing.disableTextOverhead
        let disableSmooth = active && cfg.typing.disableFontSmoothing

        if !forceRestore {
            setGlobalPref("InitialKeyRepeat", NSNumber(value: initTicks))
            setGlobalPref("KeyRepeat", NSNumber(value: repeatTicks))
            setGlobalPref("ApplePressAndHoldEnabled", disablePAH ? kCFBooleanFalse : kCFBooleanTrue)

            let textFalseKeys = [
                "NSAutomaticInlinePredictionEnabled",
                "NSAutomaticSpellingCorrectionEnabled",
                "NSAutomaticTextCompletionEnabled",
                "NSAutomaticQuoteSubstitutionEnabled",
                "NSAutomaticDashSubstitutionEnabled",
                "NSAutomaticPeriodSubstitutionEnabled",
                "NSScrollAnimationEnabled",
                "NSAutomaticWindowAnimationsEnabled"
            ]
            for key in textFalseKeys {
                setGlobalPref(key, disableOverhead ? kCFBooleanFalse : nil)
            }
            setGlobalPref("NSWindowResizeTime", disableOverhead ? NSNumber(value: 0.001) : nil)
            setGlobalPref("CGFontRenderingFontSmoothingDisabled", NSNumber(value: disableSmooth ? 1 : 0))
            CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }

        let sig = "\(active)|\(targetInitNs)|\(targetRepeatNs)|\(disablePAH)|\(disableOverhead)|\(disableSmooth)"
        let changed = lock.withLock { () -> Bool in
            if lastAppliedSignature == sig { return false }
            lastAppliedSignature = sig
            return true
        }
        if changed {
            WuxLogger.shared.info(
                "Typing",
                String(
                    format: "Typing sync (%@): initial=%lldms, repeat=%lldms, pressAndHold=%@, textOverhead=%@, fontSmooth=%@",
                    active ? "active" : "restored",
                    targetInitNs / 1_000_000,
                    targetRepeatNs / 1_000_000,
                    disablePAH ? "OFF" : "ON",
                    disableOverhead ? "OFF" : "ON",
                    disableSmooth ? "OFF" : "ON"
                )
            )
        }
    }

    private func setGlobalPref(_ key: String, _ value: CFTypeRef?) {
        CFPreferencesSetValue(
            key as CFString,
            value,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
    }

    private func captureBaselineIfNeeded() {
        let alreadyCaptured = lock.withLock { baselineCaptured }
        guard !alreadyCaptured else { return }

        var initNs: Int64 = 500_000_000
        var repNs: Int64 = 83_333_333

        if let connect = openHIDSystemConnect() {
            defer { IOServiceClose(connect) }
            var initVal: Unmanaged<CFTypeRef>?
            if IOHIDCopyCFTypeParameter(connect, kIOHIDInitialKeyRepeatKey as CFString, &initVal) == KERN_SUCCESS,
               let num = initVal?.takeRetainedValue() as? NSNumber {
                let parsed = num.int64Value
                if parsed > 0 { initNs = parsed }
            }
            var repVal: Unmanaged<CFTypeRef>?
            if IOHIDCopyCFTypeParameter(connect, kIOHIDKeyRepeatKey as CFString, &repVal) == KERN_SUCCESS,
               let num = repVal?.takeRetainedValue() as? NSNumber {
                let parsed = num.int64Value
                if parsed > 0 { repNs = parsed }
            }
        }

        lock.withLock {
            if !baselineCaptured {
                baselineInitialNs = initNs
                baselineRepeatNs = repNs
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
}
