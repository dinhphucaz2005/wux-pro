import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// Private Apple API to map AXUIElement -> CGWindowID (widely used by AltTab, AeroSpace, yabai)
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

final class FrontmostAppTracker: @unchecked Sendable {
    static let shared = FrontmostAppTracker()

    private let lock = NSLock()
    private var _bundleID: String = ""
    private var _pid: pid_t = 0
    private var _name: String = ""

    private init() {
        updateFromWorkspace()
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.set(app: app)
            } else {
                self?.updateFromWorkspace()
            }
        }
        nc.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.updateFromWorkspace()
        }
        nc.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.updateFromWorkspace()
        }
    }

    func updateFromWorkspace() {
        if let app = NSWorkspace.shared.frontmostApplication {
            set(app: app)
        }
    }

    private func set(app: NSRunningApplication) {
        lock.lock()
        _bundleID = app.bundleIdentifier ?? ""
        _pid = app.processIdentifier
        _name = app.localizedName ?? ""
        lock.unlock()
    }

    private func refreshFromLiveWorkspace() -> (bundleID: String, pid: pid_t, name: String) {
        if let app = NSWorkspace.shared.frontmostApplication {
            let bid = app.bundleIdentifier ?? ""
            let pid = app.processIdentifier
            let name = app.localizedName ?? ""
            lock.lock()
            _bundleID = bid
            _pid = pid
            _name = name
            lock.unlock()
            return (bid, pid, name)
        }
        lock.lock()
        defer { lock.unlock() }
        return (_bundleID, _pid, _name)
    }

    var bundleID: String {
        refreshFromLiveWorkspace().bundleID
    }

    var pid: pid_t {
        refreshFromLiveWorkspace().pid
    }

    var name: String {
        refreshFromLiveWorkspace().name
    }

    func isTerminal(config: KeymapConfig) -> Bool {
        let current = bundleID
        guard !current.isEmpty else { return false }
        return config.terminalBundleIDs.contains(current)
    }
}

enum AccessibilityHelper {
    static func windowID(of element: AXUIElement) -> CGWindowID? {
        var wid: CGWindowID = 0
        let err = _AXUIElementGetWindow(element, &wid)
        return (err == .success && wid != 0) ? wid : nil
    }

    static func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        let err = AXUIElementGetPid(element, &pid)
        return err == .success ? pid : nil
    }

    static func stringAttribute(_ attr: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func boolAttribute(_ attr: String, of element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? ((value as? NSNumber)?.boolValue ?? false)
    }

    static func pointAttribute(_ attr: String, of element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success,
              let ref = value,
              CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        return AXValueGetValue(ref as! AXValue, .cgPoint, &pt) ? pt : nil
    }

    static func sizeAttribute(_ attr: String, of element: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success,
              let ref = value,
              CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var sz = CGSize.zero
        return AXValueGetValue(ref as! AXValue, .cgSize, &sz) ? sz : nil
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        guard let origin = pointAttribute(kAXPositionAttribute, of: window),
              let size = sizeAttribute(kAXSizeAttribute, of: window) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func setPosition(_ point: CGPoint, of window: AXUIElement) {
        var pt = point
        if let val = AXValueCreate(.cgPoint, &pt) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, val)
        }
    }

    static func setSize(_ size: CGSize, of window: AXUIElement) {
        var sz = size
        if let val = AXValueCreate(.cgSize, &sz) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, val)
        }
    }

    static func setFrame(_ frame: CGRect, of window: AXUIElement, pid: pid_t? = nil) {
        // Temporarily disable AXEnhancedUserInterface if enabled (avoids lag/jitter on Electron/Chrome)
        let appEl = (pid ?? self.pid(of: window)).map { AXUIElementCreateApplication($0) }
        var restoredEnhancedUI = false
        if let appEl = appEl, boolAttribute("AXEnhancedUserInterface", of: appEl) {
            AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
            restoredEnhancedUI = true
        }
        setPosition(frame.origin, of: window)
        setSize(frame.size, of: window)
        setPosition(frame.origin, of: window)
        if restoredEnhancedUI, let appEl = appEl {
            AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    static func windowElement(at point: CGPoint) -> (window: AXUIElement, pid: pid_t)? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.15)
        var elementRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &elementRef) == .success,
              let el = elementRef else {
            return nil
        }

        // First try kAXWindowAttribute directly
        var winVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXWindowAttribute as CFString, &winVal) == .success,
           let winRef = winVal,
           CFGetTypeID(winRef) == AXUIElementGetTypeID() {
            let win = winRef as! AXUIElement
            if let p = pid(of: win) {
                return (win, p)
            }
        }

        // Fallback: walk up parent chain looking for AXWindow role
        var current: AXUIElement? = el
        var depth = 0
        while let node = current, depth < 16 {
            if stringAttribute(kAXRoleAttribute, of: node) == (kAXWindowRole as String) {
                if let p = pid(of: node) {
                    return (node, p)
                }
            }
            var parentVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentVal) == .success,
               let pRef = parentVal,
               CFGetTypeID(pRef) == AXUIElementGetTypeID() {
                current = (pRef as! AXUIElement)
            } else {
                break
            }
            depth += 1
        }
        return nil
    }

    static func focusedWindow() -> (window: AXUIElement, pid: pid_t)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.15)
        var winVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winVal) == .success,
           let ref = winVal,
           CFGetTypeID(ref) == AXUIElementGetTypeID() {
            return (ref as! AXUIElement, app.processIdentifier)
        }
        if AXUIElementCopyAttributeValue(appEl, kAXMainWindowAttribute as CFString, &winVal) == .success,
           let ref = winVal,
           CFGetTypeID(ref) == AXUIElementGetTypeID() {
            return (ref as! AXUIElement, app.processIdentifier)
        }
        return nil
    }

    static func raise(window: AXUIElement, pid: pid_t) {
        // Unminimize if minimized
        if boolAttribute(kAXMinimizedAttribute, of: window) {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.activate()
        }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    static func close(window: AXUIElement) {
        var btnVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &btnVal) == .success,
           let ref = btnVal,
           CFGetTypeID(ref) == AXUIElementGetTypeID() {
            AXUIElementPerformAction(ref as! AXUIElement, kAXPressAction as CFString)
        }
    }

    static func minimize(window: AXUIElement) {
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
    }

    static func windows(for pid: pid_t) -> [AXUIElement] {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.15)
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &val) == .success,
              let list = val as? [AXUIElement] else {
            return []
        }
        return list
    }

    /// Convert NSScreen visibleFrame (bottom-left origin) into AX/Quartz top-left origin coordinates.
    static func axVisibleFrame(for screen: NSScreen) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let vis = screen.visibleFrame
        let axY = primaryHeight - (vis.origin.y + vis.height)
        return CGRect(x: vis.origin.x, y: axY, width: vis.width, height: vis.height)
    }

    static func screenContaining(axPoint: CGPoint) -> NSScreen? {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let cocoaPoint = CGPoint(x: axPoint.x, y: primaryHeight - axPoint.y)
        return NSScreen.screens.first { $0.frame.contains(cocoaPoint) } ?? NSScreen.main
    }
}
