import AppKit
import ScreenCaptureKit

/// A borderless panel only takes the keyboard while the user is in control.
private final class ViewerPanel: NSPanel {
    override var canBecomeKey: Bool { AgentControl.isLocked }
}

/// Window mirroring the agent display, in its own `--agent-view` process. Watch-only until the user
/// locks the agents out, then clicks, scrolls and keys in it go to the workspace.
/// With a dedicated screen set, it covers that monitor without ever taking focus.
final class AgentViewer: NSObject, SCStreamOutput, SCStreamDelegate, NSWindowDelegate, @unchecked Sendable {
    static let quitNotification = Notification.Name("dev.phuc.wux-pro.quit-agent-view")
    static let actionNotification = Notification.Name("dev.phuc.wux-pro.agent-action")
    private static let screenPath = AgentControl.dir + "/agent-view-screen"

    /// Name of the monitor reserved for the viewer, nil for an ordinary window.
    static var dedicatedScreen: String? {
        get { try? String(contentsOfFile: screenPath, encoding: .utf8) }
        set {
            if let newValue { try? newValue.write(toFile: screenPath, atomically: true, encoding: .utf8) }
            else { unlink(screenPath) }
        }
    }

    private let screenName = AgentViewer.dedicatedScreen
    private lazy var window: NSWindow = {
        let frame = NSRect(x: 0, y: 0, width: 960, height: 540)
        guard screenName != nil else {
            return NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        }
        let panel = ViewerPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.backgroundColor = .black
        return panel
    }()
    private let idle = NSTextField(labelWithString: "WUX Agent: đang chờ việc (bấm đúp để đóng)")
    private let caption = NSTextField(labelWithString: "")
    private var stream: SCStream?
    private var displayID: CGDirectDisplayID?

    static func run() -> Int32 {
        // One viewer only: a second launch just brings the first one forward.
        let raise = Notification.Name("dev.phuc.wux-pro.raise-agent-view")
        let lock = open(AgentControl.dir + "/agent-view.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if flock(lock, LOCK_EX | LOCK_NB) != 0 {
            DistributedNotificationCenter.default().postNotificationName(raise, object: nil, deliverImmediately: true)
            return 0
        }
        let app = NSApplication.shared
        app.setActivationPolicy(dedicatedScreen == nil ? .regular : .accessory)
        let viewer = AgentViewer()
        viewer.show()
        DistributedNotificationCenter.default().addObserver(forName: raise, object: nil, queue: .main) { _ in
            viewer.window.deminiaturize(nil)
            viewer.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        DistributedNotificationCenter.default().addObserver(forName: quitNotification, object: nil, queue: .main) { _ in exit(0) }
        DistributedNotificationCenter.default().addObserver(forName: actionNotification, object: nil, queue: .main) { note in
            viewer.mark(note.userInfo ?? [:])
        }
        withExtendedLifetime(viewer) { app.run() }
        return 0
    }

    private let sender = DispatchQueue(label: "dev.phuc.wux-pro.viewer-input")
    private var pressedAt: CGPoint?

    /// Where a point of the viewer falls on the agent display, nil outside the mirrored picture.
    private func workspacePoint(_ location: NSPoint) -> CGPoint? {
        guard let content = window.contentView, let displayID else { return nil }
        let display = CGDisplayBounds(displayID)
        let size = content.bounds.size
        let scale = min(size.width / display.width, size.height / display.height)
        guard scale > 0 else { return nil }
        let x = (location.x - (size.width - display.width * scale) / 2) / scale
        let y = ((size.height + display.height * scale) / 2 - location.y) / scale
        guard x >= 0, y >= 0, x < display.width, y < display.height else { return nil }
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// Send one of the user's events to the workspace; false when it is meant for the viewer window itself.
    private func forward(_ event: NSEvent) -> Bool {
        var request: [String: Any] = ["user": true, "onDisplay": true]
        switch event.type {
        case .keyDown:
            request["cmd"] = "key"
            request["code"] = Int(event.keyCode)
            request["flags"] = event.cgEvent?.flags.rawValue ?? 0
            if event.modifierFlags.intersection([.command, .control]).isEmpty, let text = event.characters,
               let first = text.unicodeScalars.first, first.value >= 32, first.value != 127, !(0xF700...0xF8FF).contains(first.value) {
                request["text"] = text
            }
        case .leftMouseDown, .rightMouseDown:
            pressedAt = workspacePoint(event.locationInWindow)
            guard pressedAt != nil else { return false }
            window.makeKey()
            return true
        case .leftMouseUp, .rightMouseUp:
            guard let from = pressedAt else { return false }
            pressedAt = nil
            let to = workspacePoint(event.locationInWindow) ?? from
            request["x"] = from.x
            request["y"] = from.y
            if hypot(to.x - from.x, to.y - from.y) > 4 {
                request["cmd"] = "drag"
                request["x2"] = to.x
                request["y2"] = to.y
            } else {
                request["cmd"] = "click"
                request["right"] = event.type == .rightMouseUp
                request["double"] = event.clickCount == 2
            }
        case .scrollWheel:
            guard let at = workspacePoint(event.locationInWindow), event.scrollingDeltaY != 0 else { return false }
            request["cmd"] = "scroll"
            request["x"] = at.x
            request["y"] = at.y
            let precise = event.hasPreciseScrollingDeltas
            request["pixels"] = precise
            request["dy"] = -(precise ? event.scrollingDeltaY : (event.scrollingDeltaY > 0 ? 1 : -1))
        default:
            return false
        }
        sender.async { _ = AgentSocket.send(request) }
        return true
    }

    private func show() {
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.backgroundColor = NSColor.black.cgColor
        window.contentView?.layer?.contentsGravity = .resizeAspect
        window.delegate = self
        if let content = window.contentView {
            for label in [idle, caption] {
                label.textColor = .white
                label.translatesAutoresizingMaskIntoConstraints = false
                content.addSubview(label)
                label.centerXAnchor.constraint(equalTo: content.centerXAnchor).isActive = true
            }
            idle.centerYAnchor.constraint(equalTo: content.centerYAnchor).isActive = true
            caption.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16).isActive = true
            caption.drawsBackground = true
            caption.backgroundColor = NSColor.black.withAlphaComponent(0.75)
            caption.font = .monospacedSystemFont(ofSize: 18, weight: .medium)
            caption.isHidden = true
        }
        if screenName == nil {
            window.contentAspectRatio = NSSize(width: 16, height: 9)
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .scrollWheel, .keyDown]
        NSEvent.addLocalMonitorForEvents(matching: events) { [unowned self] event in
            if AgentControl.isLocked { return forward(event) ? nil : event }
            if screenName != nil, event.type == .leftMouseDown, event.clickCount == 2 { exit(0) }
            return event
        }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.follow() }.fire()
    }

    /// The workspace can stop and come back with a new display while the window stays open.
    private func follow() {
        if let screenName {
            // Unplugged monitor: hide instead of jumping onto the user's main screen.
            if let screen = NSScreen.screens.first(where: { $0.localizedName == screenName }) {
                if window.frame != screen.frame { window.setFrame(screen.frame, display: true) }
                if !window.isVisible { window.orderFrontRegardless() }
            } else {
                window.orderOut(nil)
            }
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let current = AgentControl.displayID.flatMap { id in ids.prefix(Int(count)).first { $0 == id && AgentWorkspace.isAgentDisplay($0) } }
        if AgentControl.isLocked {
            caption.stringValue = "  Bạn đang điều khiển: bấm, cuộn, gõ ngay trong cửa sổ này  "
            caption.isHidden = false
        } else if caption.stringValue.hasPrefix("  Bạn đang") {
            caption.isHidden = true
            caption.stringValue = ""
        }
        idle.isHidden = current != nil
        window.title = current == nil ? "Agent Workspace — not running" : (AgentControl.isLocked ? "Agent Workspace — bạn đang điều khiển" : "Agent Workspace (view only)")
        guard current != displayID else { return }
        displayID = current
        stream?.stopCapture { _ in }
        stream = nil
        window.contentView?.layer?.contents = nil
        guard let current else { return }
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == current }) else {
                    displayID = nil
                    return
                }
                let configuration = SCStreamConfiguration()
                configuration.width = display.width
                configuration.height = display.height
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 15)
                let new = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration, delegate: self)
                try new.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
                try await new.startCapture()
                stream = new
            } catch {
                WuxLogger.shared.error("AgentViewer", error.localizedDescription)
                displayID = nil
            }
        }
    }

    /// Agent input never moves the real cursor, so draw where it lands.
    private func mark(_ action: [AnyHashable: Any]) {
        guard let text = action["text"] as? String, let content = window.contentView, let layer = content.layer else { return }
        caption.stringValue = "  \(text)  "
        caption.isHidden = false
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hideCaption), object: nil)
        perform(#selector(hideCaption), with: nil, afterDelay: 3)

        guard let x = action["x"] as? Double, let y = action["y"] as? Double, let id = action["window"] as? Int, let displayID,
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(id)) as? [[String: Any]])?.first,
              let dict = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: dict) else { return }
        let display = CGDisplayBounds(displayID)
        let size = content.bounds.size
        let scale = min(size.width / display.width, size.height / display.height)
        let at = CGPoint(x: (size.width - display.width * scale) / 2 + (frame.minX - display.minX + x) * scale,
                         y: (size.height + display.height * scale) / 2 - (frame.minY - display.minY + y) * scale)
        let dot = CALayer()
        dot.frame = CGRect(x: at.x - 18, y: at.y - 18, width: 36, height: 36)
        dot.cornerRadius = 18
        dot.borderWidth = 4
        dot.borderColor = NSColor.white.cgColor
        dot.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.7).cgColor
        dot.zPosition = 1
        layer.addSublayer(dot)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { dot.removeFromSuperlayer() }
    }

    @objc private func hideCaption() { caption.isHidden = true }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let buffer = sampleBuffer.imageBuffer, let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return }
        window.contentView?.layer?.contents = surface
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.displayID = nil }
    }

    func windowWillClose(_ notification: Notification) { exit(0) }
}
