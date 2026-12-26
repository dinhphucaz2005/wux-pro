import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import ScreenCaptureKit

struct SwitcherWindowItem: Identifiable {
    let id: String
    let windowID: CGWindowID
    let pid: pid_t
    let appName: String
    let bundleID: String
    let title: String
    let icon: NSImage
    let axWindow: AXUIElement?
    let isMinimized: Bool
    let bounds: CGRect
    var thumbnail: NSImage?
}

final class WindowSwitcherState: ObservableObject {
    @Published var items: [SwitcherWindowItem] = []
    @Published var selectedIndex: Int = 0
    @Published var isVisible: Bool = false
}

final class WindowSwitcher: @unchecked Sendable {
    static let shared = WindowSwitcher()

    let uiState = WindowSwitcherState()

    private let lock = NSLock()
    private let switcherQueue = DispatchQueue(label: "dev.phuc.wux-pro.switcher", qos: .userInteractive)
    private var _isActive = false
    private var _isLoading = false
    private var _pendingSteps = 0
    private var _pendingCommit = false
    private var _generation: UInt64 = 0
    private var _selectedIndex = 0
    private var _items: [SwitcherWindowItem] = []
    private var consumedKeyDowns = Set<CGKeyCode>()
    private var thumbnailCache: [CGWindowID: NSImage] = [:]

    private init() {}

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isActive
    }

    // MARK: - CGEventTap Entry Point

    func handle(type: CGEventType, event: CGEvent, config: SwitcherConfig) -> EventTapAction {
        guard config.enabled else { return .passThrough }

        let mods = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])

        if type == .flagsChanged {
            if isActive && !mods.contains(.maskAlternate) {
                commitSelection()
            }
            return .passThrough
        }

        guard type == .keyDown || type == .keyUp else { return .passThrough }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let isKeyDown = (type == .keyDown)

        if !isKeyDown {
            let wasConsumed = lock.withLock { consumedKeyDowns.remove(keyCode) != nil }
            if wasConsumed {
                return .consume
            }
        }

        // Trigger Alt+Tab or Alt+Shift+Tab
        if keyCode == CGKeyCode(kVK_Tab) && mods.contains(.maskAlternate) && !mods.contains(.maskCommand) && !mods.contains(.maskControl) {
            if isKeyDown {
                lock.withLock { _ = consumedKeyDowns.insert(keyCode) }
                let backwards = mods.contains(.maskShift)
                if !isActive {
                    open(backwards: backwards, config: config)
                } else {
                    stepSelection(delta: backwards ? -1 : 1)
                }
            }
            return .consume
        }

        guard isActive else { return .passThrough }

        // While Switcher HUD is open, intercept navigation & action keys
        if isKeyDown {
            lock.withLock { _ = consumedKeyDowns.insert(keyCode) }
            switch Int(keyCode) {
            case kVK_Escape:
                cancel()
            case kVK_Return:
                commitSelection()
            case kVK_RightArrow, kVK_DownArrow:
                stepSelection(delta: 1)
            case kVK_LeftArrow, kVK_UpArrow:
                stepSelection(delta: -1)
            case kVK_ANSI_Q:
                closeSelectedWindow()
            case kVK_ANSI_M:
                minimizeSelectedWindow()
            default:
                break
            }
        }
        return .consume
    }

    // MARK: - Window Enumeration (Also used by CLI `--list-windows`)

    func enumerateWindows(config: SwitcherConfig) -> [SwitcherWindowItem] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let runningApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != selfPID && !$0.isTerminated
        }
        let appByPID = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.processIdentifier, $0) })

        // 1. Query on-screen windows in front-to-back z-order via CGWindowList
        let cgOptions: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let cgList = (CGWindowListCopyWindowInfo(cgOptions, kCGNullWindowID) as? [[String: Any]]) ?? []

        // Build per-app AXWindow lookup map (wid -> AXUIElement)
        var axMapByPID: [pid_t: [CGWindowID: AXUIElement]] = [:]
        var axAllByPID: [pid_t: [AXUIElement]] = [:]
        if AXIsProcessTrusted() {
            for app in runningApps {
                let wins = AccessibilityHelper.windows(for: app.processIdentifier)
                axAllByPID[app.processIdentifier] = wins
                var map: [CGWindowID: AXUIElement] = [:]
                for w in wins {
                    if let wid = AccessibilityHelper.windowID(of: w) {
                        map[wid] = w
                    }
                }
                axMapByPID[app.processIdentifier] = map
            }
        }

        let activeScreenFrame: CGRect? = {
            guard config.showOnlyActiveScreen,
                  let evt = CGEvent(source: nil),
                  let scr = AccessibilityHelper.screenContaining(axPoint: evt.location) else {
                return nil
            }
            return AccessibilityHelper.axVisibleFrame(for: scr)
        }()

        var results: [SwitcherWindowItem] = []
        var seenWIDs = Set<CGWindowID>()

        let agentDisplay = AgentWorkspace.activeBounds()

        // Add on-screen windows in MRU/Z-order first
        for info in cgList {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let app = appByPID[pid],
                  let wid = info[kCGWindowNumber as String] as? CGWindowID,
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 80 && bounds.height >= 60 else {
                continue
            }

            // Agent windows are not the user's: keep them out, including from the off-screen pass below.
            if agentDisplay?.contains(bounds.origin) == true {
                seenWIDs.insert(wid)
                continue
            }

            if let filterFrame = activeScreenFrame {
                let center = CGPoint(x: bounds.midX, y: bounds.midY)
                if !filterFrame.contains(center) { continue }
            }

            let axWin = axMapByPID[pid]?[wid]
            if let axWin = axWin {
                let subrole = AccessibilityHelper.stringAttribute(kAXSubroleAttribute, of: axWin) ?? ""
                if !subrole.isEmpty && subrole != "AXStandardWindow" && subrole != "AXDialog" {
                    continue
                }
            }

            let cgTitle = (info[kCGWindowName as String] as? String) ?? ""
            let axTitle = axWin.flatMap { AccessibilityHelper.stringAttribute(kAXTitleAttribute, of: $0) } ?? ""
            let finalTitle = !axTitle.isEmpty ? axTitle : (!cgTitle.isEmpty ? cgTitle : (app.localizedName ?? "Window"))

            seenWIDs.insert(wid)
            lock.lock()
            let cachedThumb = thumbnailCache[wid]
            lock.unlock()

            results.append(SwitcherWindowItem(
                id: "\(pid)-\(wid)",
                windowID: wid,
                pid: pid,
                appName: app.localizedName ?? "App",
                bundleID: app.bundleIdentifier ?? "",
                title: finalTitle,
                icon: app.icon ?? NSImage(named: NSImage.applicationIconName) ?? NSImage(),
                axWindow: axWin,
                isMinimized: false,
                bounds: bounds,
                thumbnail: cachedThumb
            ))
        }

        // 2. Append minimized or other-Space windows discovered via AXUIElement
        if config.includeAllSpaces || config.includeMinimized {
            for app in runningApps {
                let pid = app.processIdentifier
                guard let wins = axAllByPID[pid] else { continue }
                for axWin in wins {
                    let wid = AccessibilityHelper.windowID(of: axWin) ?? 0
                    if wid == 0 { continue }
                    if seenWIDs.contains(wid) { continue }

                    let subrole = AccessibilityHelper.stringAttribute(kAXSubroleAttribute, of: axWin) ?? ""
                    if !subrole.isEmpty && subrole != "AXStandardWindow" { continue }

                    let minimized = AccessibilityHelper.boolAttribute(kAXMinimizedAttribute, of: axWin)
                    if minimized && !config.includeMinimized { continue }
                    if !minimized && !config.includeAllSpaces { continue }

                    let frame = AccessibilityHelper.frame(of: axWin) ?? .zero
                    if !minimized && (frame.width < 80 || frame.height < 60) { continue }
                    if agentDisplay?.contains(frame.origin) == true { continue }

                    let title = AccessibilityHelper.stringAttribute(kAXTitleAttribute, of: axWin)
                    let finalTitle = (title?.isEmpty == false) ? title! : (app.localizedName ?? "Window")

                    if wid != 0 { seenWIDs.insert(wid) }
                    lock.lock()
                    let cachedThumb = wid != 0 ? thumbnailCache[wid] : nil
                    lock.unlock()

                    results.append(SwitcherWindowItem(
                        id: "\(pid)-\(wid)-\(results.count)",
                        windowID: wid,
                        pid: pid,
                        appName: app.localizedName ?? "App",
                        bundleID: app.bundleIdentifier ?? "",
                        title: finalTitle,
                        icon: app.icon ?? NSImage(named: NSImage.applicationIconName) ?? NSImage(),
                        axWindow: axWin,
                        isMinimized: minimized,
                        bounds: frame,
                        thumbnail: cachedThumb
                    ))
                }
            }
        }

        return results
    }

    // MARK: - Switcher State Transitions

    private func open(backwards: Bool, config: SwitcherConfig) {
        lock.lock()
        _generation &+= 1
        let gen = _generation
        _isActive = true
        _isLoading = true
        _pendingSteps = 0
        _pendingCommit = false
        _items = []
        _selectedIndex = 0
        lock.unlock()

        switcherQueue.async { [weak self] in
            guard let self = self else { return }
            let windows = self.enumerateWindows(config: config)

            self.lock.lock()
            guard self._generation == gen else {
                self.lock.unlock()
                return
            }
            self._isLoading = false
            guard !windows.isEmpty else {
                self._isActive = false
                self._pendingCommit = false
                self.lock.unlock()
                return
            }

            let count = windows.count
            let baseIdx = count == 1 ? 0 : (backwards ? (count - 1) : 1)
            let initialIdx = ((baseIdx + self._pendingSteps) % count + count) % count

            if self._pendingCommit {
                self._pendingCommit = false
                self._isActive = false
                let item = windows[initialIdx]
                self.lock.unlock()
                DispatchQueue.main.async {
                    self.activate(item: item)
                }
                return
            }

            guard self._isActive else {
                self.lock.unlock()
                return
            }

            self._items = windows
            self._selectedIndex = initialIdx
            self.lock.unlock()

            DispatchQueue.main.async {
                self.uiState.items = windows
                self.uiState.selectedIndex = initialIdx
                self.uiState.isVisible = true
                SwitcherOverlayController.shared.show()
            }

            if config.showThumbnails && CGPreflightScreenCaptureAccess() {
                self.refreshThumbnailsAsync(for: windows)
            }
        }
    }

    private func stepSelection(delta: Int) {
        lock.lock()
        guard _isActive else {
            lock.unlock()
            return
        }
        if _isLoading {
            _pendingSteps += delta
            lock.unlock()
            return
        }
        guard !_items.isEmpty else {
            lock.unlock()
            return
        }
        let count = _items.count
        _selectedIndex = ((_selectedIndex + delta) % count + count) % count
        let idx = _selectedIndex
        lock.unlock()

        DispatchQueue.main.async {
            self.uiState.selectedIndex = idx
        }
    }

    func selectAndCommit(index: Int) {
        lock.lock()
        guard index >= 0 && index < _items.count else {
            lock.unlock()
            return
        }
        _selectedIndex = index
        lock.unlock()
        commitSelection()
    }

    func commitSelection() {
        lock.lock()
        guard _isActive else {
            lock.unlock()
            return
        }
        if _isLoading {
            _pendingCommit = true
            _isActive = false
            lock.unlock()
            return
        }
        let item = (_selectedIndex >= 0 && _selectedIndex < _items.count) ? _items[_selectedIndex] : nil
        _isActive = false
        lock.unlock()

        DispatchQueue.main.async {
            self.uiState.isVisible = false
            SwitcherOverlayController.shared.hide()
            if let item = item {
                self.activate(item: item)
            }
        }
    }

    func cancel() {
        lock.lock()
        _generation &+= 1
        _isLoading = false
        _pendingCommit = false
        _isActive = false
        lock.unlock()

        DispatchQueue.main.async {
            self.uiState.isVisible = false
            SwitcherOverlayController.shared.hide()
        }
    }

    func closeSelectedWindow() {
        lock.lock()
        guard _isActive, _selectedIndex >= 0, _selectedIndex < _items.count else {
            lock.unlock()
            return
        }
        let item = _items.remove(at: _selectedIndex)
        if _items.isEmpty {
            _isActive = false
        } else {
            _selectedIndex = min(_selectedIndex, _items.count - 1)
        }
        let remaining = _items
        let idx = _selectedIndex
        let active = _isActive
        lock.unlock()

        if let axWin = item.axWindow {
            AccessibilityHelper.close(window: axWin)
        }

        DispatchQueue.main.async {
            self.uiState.items = remaining
            self.uiState.selectedIndex = idx
            if !active {
                self.uiState.isVisible = false
                SwitcherOverlayController.shared.hide()
            }
        }
    }

    func minimizeSelectedWindow() {
        lock.lock()
        guard _isActive, _selectedIndex >= 0, _selectedIndex < _items.count else {
            lock.unlock()
            return
        }
        let item = _items[_selectedIndex]
        lock.unlock()

        if let axWin = item.axWindow {
            AccessibilityHelper.minimize(window: axWin)
            WuxLogger.shared.info("Switcher", "Minimized window '\(item.title)'")
        }
    }

    private func activate(item: SwitcherWindowItem) {
        if let axWin = item.axWindow {
            AccessibilityHelper.raise(window: axWin, pid: item.pid)
        } else if let app = NSRunningApplication(processIdentifier: item.pid) {
            app.activate()
        }
    }

    // MARK: - Live Thumbnails via ScreenCaptureKit (macOS 14+)

    private func storeThumbnail(_ image: NSImage, for windowID: CGWindowID) {
        lock.withLock {
            thumbnailCache[windowID] = image
        }
    }

    private func refreshThumbnailsAsync(for items: [SwitcherWindowItem]) {
        Task.detached(priority: .userInitiated) {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                let scByID = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })

                for item in items where item.windowID != 0 && !item.isMinimized {
                    guard self.isActive else { break }
                    guard let scWindow = scByID[item.windowID] else { continue }

                    let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                    let cfg = SCStreamConfiguration()
                    let aspect = max(0.3, min(3.0, scWindow.frame.width / max(1, scWindow.frame.height)))
                    cfg.width = 360
                    cfg.height = Int(max(140, min(260, 360.0 / aspect)))
                    cfg.showsCursor = false

                    if let cgImg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) {
                        let nsImg = NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
                        self.storeThumbnail(nsImg, for: item.windowID)

                        await MainActor.run {
                            if let idx = self.uiState.items.firstIndex(where: { $0.windowID == item.windowID }) {
                                self.uiState.items[idx].thumbnail = nsImg
                            }
                        }
                    }
                }
            } catch {
                WuxLogger.shared.warn("Switcher", "ScreenCaptureKit thumbnail capture skipped: \(error.localizedDescription)")
            }
        }
    }
}
