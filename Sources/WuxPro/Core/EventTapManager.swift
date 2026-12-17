import AppKit
import CoreGraphics
import Foundation

/// Magic tag stamped on all CGEvent instances synthesized by WuxPro so our own tap ignores them.
let WUX_SYNTHETIC_MARKER: Int64 = 0x57555850 // "WUXP"

enum EventTapAction {
    case passThrough
    case consume
    case replace(CGEvent)
}

final class EventTapManager: @unchecked Sendable {
    static let shared = EventTapManager()

    private final class TapContext {
        unowned let manager: EventTapManager
        let isKeyTap: Bool
        init(manager: EventTapManager, isKeyTap: Bool) {
            self.manager = manager
            self.isKeyTap = isKeyTap
        }
    }

    private let lock = NSLock()
    private var keyEventTap: CFMachPort?
    private var keyRunLoopSource: CFRunLoopSource?
    private var keyThread: Thread?
    private var keyRunLoop: CFRunLoop?

    private var mouseEventTap: CFMachPort?
    private var mouseRunLoopSource: CFRunLoopSource?
    private var mouseThread: Thread?
    private var mouseRunLoop: CFRunLoop?

    private lazy var keyContext = TapContext(manager: self, isKeyTap: true)
    private lazy var mouseContext = TapContext(manager: self, isKeyTap: false)

    private var watchdogTimer: DispatchSourceTimer?
    private let watchdogQueue = DispatchQueue(label: "dev.phuc.wux-pro.tap-watchdog", qos: .utility)
    private static let syntheticQueue = DispatchQueue(label: "dev.phuc.wux-pro.synthetic-keys", qos: .userInteractive)
    private var observersRegistered = false

    private(set) var isRunning: Bool = false

    /// Ordered pipeline of handlers evaluated on every non-synthetic CGEvent.
    var pipeline: ((CGEventType, CGEvent) -> EventTapAction)?
    /// Called when the keyboard tap is temporarily disabled by macOS so transient held-key state can be cleared.
    var onKeyTapDisabled: ((CGEventType) -> Void)?

    private init() {}

    func start() {
        lock.lock()
        if isRunning {
            lock.unlock()
            return
        }
        guard AXIsProcessTrusted() else {
            lock.unlock()
            WuxLogger.shared.warn("EventTap", "Accessibility permission not granted; tap not started")
            return
        }
        isRunning = true
        lock.unlock()

        registerWakeAndSessionObservers()
        startKeyThread()
        startMouseThread()
        startWatchdog()
    }

    func stop() {
        stopWatchdog()

        lock.lock()
        isRunning = false
        let kRL = keyRunLoop
        let kTap = keyEventTap
        let kSrc = keyRunLoopSource
        keyRunLoop = nil
        keyEventTap = nil
        keyRunLoopSource = nil
        keyThread = nil

        let mRL = mouseRunLoop
        let mTap = mouseEventTap
        let mSrc = mouseRunLoopSource
        mouseRunLoop = nil
        mouseEventTap = nil
        mouseRunLoopSource = nil
        mouseThread = nil
        lock.unlock()

        teardownTap(tap: kTap, source: kSrc, runLoop: kRL)
        teardownTap(tap: mTap, source: mSrc, runLoop: mRL)
        WuxLogger.shared.info("EventTap", "Unified CGEventTap stopped")
    }

    func restart() {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            self.start()
        }
    }

    private func teardownTap(tap: CFMachPort?, source: CFRunLoopSource?, runLoop: CFRunLoop?) {
        if let tap = tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let rl = runLoop {
            if let src = source {
                CFRunLoopRemoveSource(rl, src, .commonModes)
            }
            CFRunLoopStop(rl)
        }
    }

    private func startKeyThread() {
        let thread = Thread { [weak self] in
            self?.runKeyTapLoop()
        }
        thread.name = "dev.phuc.wux-pro.key-tap"
        thread.qualityOfService = .userInteractive
        lock.lock()
        keyThread = thread
        lock.unlock()
        thread.start()
    }

    private func startMouseThread() {
        let thread = Thread { [weak self] in
            self?.runMouseTapLoop()
        }
        thread.name = "dev.phuc.wux-pro.mouse-tap"
        thread.qualityOfService = .userInteractive
        lock.lock()
        mouseThread = thread
        lock.unlock()
        thread.start()
    }

    private static let tapCallback: CGEventTapCallBack = { proxy, type, event, userInfo in
        guard let userInfo = userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let ctx = Unmanaged<TapContext>.fromOpaque(userInfo).takeUnretainedValue()
        return ctx.manager.handleEvent(proxy: proxy, type: type, event: event, isKeyTap: ctx.isKeyTap)
    }

    private func runKeyTapLoop() {
        let keyEvents: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        var keyMask: CGEventMask = 0
        for e in keyEvents { keyMask |= (1 << e.rawValue) }

        let ctxPtr = Unmanaged.passUnretained(keyContext).toOpaque()

        // Keyboard tap at .cghidEventTap (head insert) so Ctrl+Left/Right is intercepted BEFORE macOS AppleSymbolicHotKeys.
        var keyLocName = "cghidEventTap"
        var kTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: keyMask,
            callback: Self.tapCallback,
            userInfo: ctxPtr
        )
        if kTap == nil {
            keyLocName = "cgSessionEventTap"
            kTap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: keyMask,
                callback: Self.tapCallback,
                userInfo: ctxPtr
            )
        }

        guard let keyTap = kTap else {
            WuxLogger.shared.error("EventTap", "Keyboard CGEvent.tapCreate failed — check Accessibility permission")
            return
        }

        let kSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, keyTap, 0)
        let rl = CFRunLoopGetCurrent()

        lock.lock()
        guard isRunning else {
            lock.unlock()
            CFMachPortInvalidate(keyTap)
            return
        }
        self.keyEventTap = keyTap
        self.keyRunLoopSource = kSource
        self.keyRunLoop = rl
        lock.unlock()

        CFRunLoopAddSource(rl, kSource, .commonModes)
        CGEvent.tapEnable(tap: keyTap, enable: true)
        WuxLogger.shared.info("EventTap", "Keyboard CGEventTap active on dedicated RunLoop (\(keyLocName))")
        CFRunLoopRun()
    }

    private func runMouseTapLoop() {
        let mouseEvents: [CGEventType] = [
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp,
            .rightMouseDown,
            .rightMouseDragged,
            .rightMouseUp,
            .otherMouseDown,
            .otherMouseUp,
            .scrollWheel
        ]
        var mouseMask: CGEventMask = 0
        for e in mouseEvents { mouseMask |= (1 << e.rawValue) }

        let ctxPtr = Unmanaged.passUnretained(mouseContext).toOpaque()

        // Mouse & Scroll tap at .cgSessionEventTap so scroll-wheel inversion runs AFTER IOHIDEventSystem
        // scroll ramp/natural-direction processing (eliminates first-tick macOS-direction glitch).
        guard let mouseTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mouseMask,
            callback: Self.tapCallback,
            userInfo: ctxPtr
        ) else {
            WuxLogger.shared.error("EventTap", "Mouse CGEvent.tapCreate failed — check Accessibility permission")
            return
        }

        let mSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, mouseTap, 0)
        let rl = CFRunLoopGetCurrent()

        lock.lock()
        guard isRunning else {
            lock.unlock()
            CFMachPortInvalidate(mouseTap)
            return
        }
        self.mouseEventTap = mouseTap
        self.mouseRunLoopSource = mSource
        self.mouseRunLoop = rl
        lock.unlock()

        CFRunLoopAddSource(rl, mSource, .commonModes)
        CGEvent.tapEnable(tap: mouseTap, enable: true)
        WuxLogger.shared.info("EventTap", "Mouse CGEventTap active on dedicated RunLoop (cgSessionEventTap)")
        CFRunLoopRun()
    }

    private func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, isKeyTap: Bool) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByUserInput && !AXIsProcessTrusted() {
            WuxLogger.shared.warn("EventTap", "Accessibility revoked — stopping CGEventTap")
            DispatchQueue.main.async { self.stop() }
            return Unmanaged.passUnretained(event)
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let tap = isKeyTap ? keyEventTap : mouseEventTap
            lock.unlock()
            if let tap = tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            if isKeyTap {
                onKeyTapDisabled?(type)
            }
            let kind = isKeyTap ? "key" : "mouse"
            let reason = (type == .tapDisabledByTimeout) ? "timeout" : "userInput"
            WuxLogger.shared.warn("EventTap", "Re-enabled \(kind) CGEventTap after \(reason)")
            return Unmanaged.passUnretained(event)
        }

        // Ignore synthetic events emitted by WuxPro itself
        if event.getIntegerValueField(.eventSourceUserData) == WUX_SYNTHETIC_MARKER {
            return Unmanaged.passUnretained(event)
        }

        guard ConfigStore.shared.snapshot.general.enabled else {
            return Unmanaged.passUnretained(event)
        }

        guard let pipeline = pipeline else {
            return Unmanaged.passUnretained(event)
        }

        switch pipeline(type, event) {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .consume:
            return nil
        case .replace(let newEvent):
            newEvent.setIntegerValueField(.eventSourceUserData, value: WUX_SYNTHETIC_MARKER)
            return Unmanaged.passRetained(newEvent)
        }
    }

    // MARK: - Watchdog & Wake/Unlock Recovery

    private func startWatchdog() {
        stopWatchdog()
        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            self?.verifyAndRecoverTaps()
        }
        lock.lock()
        watchdogTimer = timer
        lock.unlock()
        timer.resume()
    }

    private func stopWatchdog() {
        lock.lock()
        let timer = watchdogTimer
        watchdogTimer = nil
        lock.unlock()
        timer?.cancel()
    }

    func verifyAndRecoverTaps() {
        lock.lock()
        let running = isRunning
        let kTap = keyEventTap
        let kSrc = keyRunLoopSource
        let kRL = keyRunLoop
        let mTap = mouseEventTap
        let mSrc = mouseRunLoopSource
        let mRL = mouseRunLoop
        lock.unlock()

        guard running, AXIsProcessTrusted() else { return }

        if let tap = kTap, CFMachPortIsValid(tap) {
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                if CGEvent.tapIsEnabled(tap: tap) {
                    WuxLogger.shared.info("EventTap", "Watchdog re-enabled key CGEventTap")
                } else {
                    WuxLogger.shared.warn("EventTap", "Key CGEventTap remained disabled — recreating")
                    recreateKeyTap(oldTap: tap, oldSource: kSrc, oldRunLoop: kRL)
                }
            }
        } else {
            WuxLogger.shared.warn("EventTap", "Key CGEventTap missing or invalid — recreating")
            recreateKeyTap(oldTap: kTap, oldSource: kSrc, oldRunLoop: kRL)
        }

        if let tap = mTap, CFMachPortIsValid(tap) {
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                if CGEvent.tapIsEnabled(tap: tap) {
                    WuxLogger.shared.info("EventTap", "Watchdog re-enabled mouse CGEventTap")
                } else {
                    WuxLogger.shared.warn("EventTap", "Mouse CGEventTap remained disabled — recreating")
                    recreateMouseTap(oldTap: tap, oldSource: mSrc, oldRunLoop: mRL)
                }
            }
        } else {
            WuxLogger.shared.warn("EventTap", "Mouse CGEventTap missing or invalid — recreating")
            recreateMouseTap(oldTap: mTap, oldSource: mSrc, oldRunLoop: mRL)
        }
    }

    private func recreateKeyTap(oldTap: CFMachPort?, oldSource: CFRunLoopSource?, oldRunLoop: CFRunLoop?) {
        lock.lock()
        guard isRunning else {
            lock.unlock()
            return
        }
        keyEventTap = nil
        keyRunLoopSource = nil
        keyRunLoop = nil
        keyThread = nil
        lock.unlock()
        teardownTap(tap: oldTap, source: oldSource, runLoop: oldRunLoop)
        startKeyThread()
    }

    private func recreateMouseTap(oldTap: CFMachPort?, oldSource: CFRunLoopSource?, oldRunLoop: CFRunLoop?) {
        lock.lock()
        guard isRunning else {
            lock.unlock()
            return
        }
        mouseEventTap = nil
        mouseRunLoopSource = nil
        mouseRunLoop = nil
        mouseThread = nil
        lock.unlock()
        teardownTap(tap: oldTap, source: oldSource, runLoop: oldRunLoop)
        startMouseThread()
    }

    private func registerWakeAndSessionObservers() {
        lock.lock()
        if observersRegistered {
            lock.unlock()
            return
        }
        observersRegistered = true
        lock.unlock()

        let wsNC = NSWorkspace.shared.notificationCenter
        wsNC.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.watchdogQueue.asyncAfter(deadline: .now() + 0.35) {
                self?.verifyAndRecoverTaps()
            }
        }
        wsNC.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            self?.watchdogQueue.asyncAfter(deadline: .now() + 0.2) {
                self?.verifyAndRecoverTaps()
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.watchdogQueue.asyncAfter(deadline: .now() + 0.2) {
                self?.verifyAndRecoverTaps()
            }
        }
    }

    // MARK: - Synthetic Event Helpers

    /// Posts a clean key down + key up using `.privateState` so physically held modifiers do NOT bleed into the synthesized event.
    static func postSyntheticKeyPress(
        keyCode: CGKeyCode,
        flags: CGEventFlags,
        tapLocation: CGEventTapLocation = .cghidEventTap,
        holdMicroseconds: useconds_t = 0
    ) {
        guard let src = CGEventSource(stateID: .privateState) else { return }
        src.userData = WUX_SYNTHETIC_MARKER
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: WUX_SYNTHETIC_MARKER)
        up.setIntegerValueField(.eventSourceUserData, value: WUX_SYNTHETIC_MARKER)
        down.post(tap: tapLocation)
        if holdMicroseconds > 0 {
            usleep(holdMicroseconds)
        }
        up.post(tap: tapLocation)
    }

    /// Dispatches a synthetic key press asynchronously on a dedicated queue so the EventTap callback never blocks.
    static func postSyntheticKeyPressAsync(
        keyCode: CGKeyCode,
        flags: CGEventFlags,
        tapLocation: CGEventTapLocation = .cghidEventTap,
        holdMicroseconds: useconds_t = 18_000
    ) {
        syntheticQueue.async {
            postSyntheticKeyPress(
                keyCode: keyCode,
                flags: flags,
                tapLocation: tapLocation,
                holdMicroseconds: holdMicroseconds
            )
        }
    }

    /// Creates a modified copy of an existing keyboard event (preserving autorepeat, keyDown/keyUp state) with swapped keyCode and flags.
    static func makeRemappedKeyEvent(from original: CGEvent, keyCode: CGKeyCode, flags: CGEventFlags) -> CGEvent? {
        guard let copy = original.copy() else { return nil }
        copy.setIntegerValueField(.keyboardEventKeycode, value: Int64(keyCode))
        copy.flags = flags
        copy.setIntegerValueField(.eventSourceUserData, value: WUX_SYNTHETIC_MARKER)
        return copy
    }
}
