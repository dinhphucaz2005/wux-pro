import AppKit
import ApplicationServices
import Foundation

/// Quake-style dropdown: one window of a user-chosen app is pinned to the top of the focused display
/// and toggled with a hotkey. Single-window apps hide cleanly via `app.hide()` (no cross-monitor parking);
/// multi-window apps park below the current display's bottom edge so they never jump onto an adjacent monitor.
/// For the window to follow you across Spaces without a Space switch, the app must be assigned to All Desktops (see AllDesktops).
final class DropdownTerminal: @unchecked Sendable {
    static let shared = DropdownTerminal()

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "dev.phuc.wux-pro.dropdown", qos: .userInteractive)
    private var toggleGeneration: UInt64 = 0
    private var windowID: CGWindowID = 0
    private var previousPID: pid_t = 0
    private var baselineSize: CGSize?
    private var appliedPercent: (width: Int, height: Int)?
    private var lastShownAt = Date.distantPast

    private init() {}

    func toggle() {
        let gen = lock.withLock { () -> UInt64 in
            toggleGeneration &+= 1
            return toggleGeneration
        }
        queue.async { self.performToggle(generation: gen) }
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        lock.withLock { toggleGeneration == generation }
    }

    private func performToggle(generation: UInt64) {
        guard isCurrent(generation) else { return }
        let cfg = ConfigStore.shared.snapshot.dropdown
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: cfg.appBundleID) else {
            WuxLogger.shared.warn("Dropdown", "App not found: \(cfg.appBundleID)")
            return
        }
        guard let app = runningApp(bundleID: cfg.appBundleID, url: appURL) else {
            WuxLogger.shared.warn("Dropdown", "Could not launch \(cfg.appBundleID)")
            return
        }

        // Capture focused display & previous app BEFORE unhiding so focus doesn't get confused.
        let frontApp = NSWorkspace.shared.frontmostApplication
        let targetScreen = resolveFocusedScreen(excludingPID: app.processIdentifier, frontApp: frontApp)
        let wasHidden = app.isHidden
        if wasHidden {
            app.unhide()
        }

        guard let window = dropdownWindow(of: app, appURL: appURL, wasHidden: wasHidden, generation: generation) else {
            if isCurrent(generation) {
                WuxLogger.shared.warn("Dropdown", "No window of \(cfg.appBundleID) on this Space. Assign the app to All Desktops in Settings → Dropdown")
            }
            return
        }
        guard isCurrent(generation) else { return }

        let justShown = Date().timeIntervalSince(lastShownAt) < 0.5
        let isFront = justShown || frontApp?.processIdentifier == app.processIdentifier
        let currentFrame = AccessibilityHelper.frame(of: window)
        let parked = isParked(frame: currentFrame)
        let minimized = AccessibilityHelper.boolAttribute(kAXMinimizedAttribute, of: window)

        if isFront && !parked && !minimized && !wasHidden {
            hide(window: window, app: app, frame: currentFrame)
        } else {
            show(
                window: window,
                app: app,
                config: cfg,
                targetScreen: targetScreen,
                frontApp: frontApp,
                currentFrame: currentFrame,
                generation: generation
            )
        }
    }

    /// Picks the display of the currently focused window first (matching Hyprland's focused monitor),
    /// falling back to the display under the cursor when no focused window is found.
    private func resolveFocusedScreen(excludingPID: pid_t, frontApp: NSRunningApplication?) -> NSScreen {
        if let front = frontApp,
           front.processIdentifier != excludingPID,
           let focused = AccessibilityHelper.focusedWindow(),
           let frame = AccessibilityHelper.frame(of: focused.window) {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            if let screen = AccessibilityHelper.screenContaining(axPoint: center) {
                return screen
            }
        }
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func isParked(frame: CGRect?) -> Bool {
        guard let frame = frame else { return false }
        for screen in NSScreen.screens {
            let area = AccessibilityHelper.axVisibleFrame(for: screen)
            if frame.minX >= area.minX - 40 && frame.maxX <= area.maxX + 40 {
                if frame.minY >= area.maxY - 60 {
                    return true
                }
            }
        }
        let maxX = NSScreen.screens.map { $0.frame.maxX }.max() ?? 0
        return frame.minX >= maxX - 60
    }

    private func show(
        window: AXUIElement,
        app: NSRunningApplication,
        config: DropdownConfig,
        targetScreen: NSScreen,
        frontApp: NSRunningApplication?,
        currentFrame: CGRect?,
        generation: UInt64
    ) {
        if let front = frontApp, front.processIdentifier != app.processIdentifier {
            previousPID = front.processIdentifier
        }
        let area = AccessibilityHelper.axVisibleFrame(for: targetScreen)

        let presetChanged = appliedPercent?.width != config.widthPercent || appliedPercent?.height != config.heightPercent
        var size = currentFrame?.size ?? .zero
        if presetChanged || size == .zero {
            size = CGSize(
                width: area.width * CGFloat(config.widthPercent) / 100,
                height: area.height * CGFloat(config.heightPercent) / 100
            )
        }
        size = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
        let frame = CGRect(x: area.midX - size.width / 2, y: area.minY, width: size.width, height: size.height)
        let needsResize = presetChanged || currentFrame.map {
            abs($0.width - frame.width) > 4 || abs($0.height - frame.height) > 4
        } ?? true
        let needsMove = currentFrame.map {
            abs($0.minX - frame.minX) > 4 || abs($0.minY - frame.minY) > 4
        } ?? true

        lastShownAt = Date()
        if AccessibilityHelper.boolAttribute(kAXMinimizedAttribute, of: window) {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        if needsResize {
            AccessibilityHelper.setFrame(frame, of: window, pid: app.processIdentifier)
        } else if needsMove {
            AccessibilityHelper.setPosition(frame.origin, of: window)
        }

        AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        AccessibilityHelper.raise(window: window, pid: app.processIdentifier)

        let settled = settleFrame(frame, enforceSize: needsResize, of: window, app: app, generation: generation)
        if let settled = settled {
            baselineSize = settled.size
        } else {
            baselineSize = frame.size
        }
        appliedPercent = (config.widthPercent, config.heightPercent)
        WuxLogger.shared.info("Dropdown", "Shown \(config.appBundleID) \(Int(settled?.width ?? frame.width))x\(Int(settled?.height ?? frame.height))")
    }

    private func hide(window: AXUIElement, app: NSRunningApplication, frame: CGRect?) {
        rememberSize(of: window)
        lastShownAt = .distantPast

        let winCount = AccessibilityHelper.windows(for: app.processIdentifier).count
        if winCount <= 1 {
            // Single-window dropdown app (e.g. GoRex): hide in place so it never jumps across displays.
            app.hide()
        } else if let frame = frame {
            // Multi-window app: park below its own screen's bottom edge instead of crossing onto another monitor.
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let screen = AccessibilityHelper.screenContaining(axPoint: center) ?? NSScreen.main ?? NSScreen.screens[0]
            let area = AccessibilityHelper.axVisibleFrame(for: screen)
            AccessibilityHelper.setPosition(CGPoint(x: frame.minX, y: area.maxY + 200), of: window)
        }

        if previousPID != 0, previousPID != app.processIdentifier {
            NSRunningApplication(processIdentifier: previousPID)?.activate()
        }
        WuxLogger.shared.info("Dropdown", "Hidden")
    }

    /// Briefly verifies frame & focus without blocking the queue for seconds if the user toggles again.
    private func settleFrame(
        _ target: CGRect,
        enforceSize: Bool,
        of window: AXUIElement,
        app: NSRunningApplication,
        generation: UInt64
    ) -> CGRect? {
        var latest: CGRect?
        for attempt in 0..<6 {
            guard isCurrent(generation) else { return latest }
            usleep(attempt == 0 ? 15_000 : 30_000)
            guard isCurrent(generation) else { return latest }

            let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
            if !isFront {
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                AccessibilityHelper.raise(window: window, pid: app.processIdentifier)
            }
            guard let actual = AccessibilityHelper.frame(of: window) else { continue }
            latest = actual
            let positioned = abs(actual.minX - target.minX) <= 8 && abs(actual.minY - target.minY) <= 8
            let sized = !enforceSize || (abs(actual.width - target.width) <= 8 && abs(actual.height - target.height) <= 8)
            if isFront && positioned && sized {
                return actual
            }
            if !positioned || !sized {
                if enforceSize {
                    AccessibilityHelper.setFrame(target, of: window, pid: app.processIdentifier)
                } else {
                    AccessibilityHelper.setPosition(target.origin, of: window)
                }
            }
        }
        return latest
    }

    /// Remembers a size only when the user dragged the window away from the size we settled on,
    /// so an app that ignores or snaps our size never overwrites the saved preset.
    private func rememberSize(of window: AXUIElement) {
        guard let baseline = baselineSize,
              let frame = AccessibilityHelper.frame(of: window),
              abs(frame.width - baseline.width) > 24 || abs(frame.height - baseline.height) > 24,
              let screen = AccessibilityHelper.screenContaining(axPoint: CGPoint(x: frame.midX, y: frame.midY)) else { return }
        let area = AccessibilityHelper.axVisibleFrame(for: screen)
        let width = min(max(Int((frame.width / area.width * 100).rounded()), 40), 100)
        let height = min(max(Int((frame.height / area.height * 100).rounded()), 20), 100)
        baselineSize = frame.size
        appliedPercent = (width, height)
        DispatchQueue.main.async {
            ConfigStore.shared.config.dropdown.widthPercent = width
            ConfigStore.shared.config.dropdown.heightPercent = height
        }
        WuxLogger.shared.info("Dropdown", "Remembered size \(width)% x \(height)%")
    }

    private func runningApp(bundleID: String, url: URL) -> NSRunningApplication? {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            return running
        }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var launched: NSRunningApplication?
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, _ in
            launched = app
            done.signal()
        }
        _ = done.wait(timeout: .now() + 8)
        return launched
    }

    private func dropdownWindow(
        of app: NSRunningApplication,
        appURL: URL,
        wasHidden: Bool,
        generation: UInt64
    ) -> AXUIElement? {
        let maxAttempts = wasHidden ? 60 : 40
        let pollDelayUs: useconds_t = wasHidden ? 4_000 : 25_000
        var openTriggered = false

        for attempt in 0..<maxAttempts {
            guard isCurrent(generation) else { return nil }
            let windows = AccessibilityHelper.windows(for: app.processIdentifier)
            if windowID != 0,
               let known = windows.first(where: { AccessibilityHelper.windowID(of: $0) == windowID }) {
                return known
            }
            let standard = windows.filter {
                AccessibilityHelper.stringAttribute(kAXSubroleAttribute, of: $0) == kAXStandardWindowSubrole as String
            }
            if let picked = standard.first ?? windows.first {
                windowID = AccessibilityHelper.windowID(of: picked) ?? 0
                return picked
            }
            if !wasHidden && !openTriggered && attempt == 5 {
                openTriggered = true
                NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            }
            usleep(pollDelayUs)
        }
        return nil
    }
}
