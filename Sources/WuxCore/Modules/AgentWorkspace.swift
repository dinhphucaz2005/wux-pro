import AppKit
import ApplicationServices
import CVirtualDisplay
import ScreenCaptureKit

struct AgentError: Error { let message: String }

/// An off-desk virtual display where agents run and drive apps with events posted to the target process,
/// so the user's cursor and keyboard focus are never touched. Lives in the `--agent-serve` process.
final class AgentWorkspace: @unchecked Sendable {
    static let displayVendorID: UInt32 = 0x5758
    private static let size = CGSize(width: 1920, height: 1080)

    private var display: CGVirtualDisplay?
    private var adopted = Set<pid_t>()
    private var userApp: NSRunningApplication?
    private var timer: Timer?
    private var lastUsed = Date()

    static func isAgentDisplay(_ id: CGDirectDisplayID) -> Bool { CGDisplayVendorNumber(id) == displayVendorID }

    /// Bounds of the agent display in any process, or nil when no workspace is running.
    static func activeBounds() -> CGRect? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return ids.prefix(Int(count)).first(where: isAgentDisplay).map(CGDisplayBounds)
    }

    private var bounds: CGRect { display.map { CGDisplayBounds($0.displayID) } ?? .zero }

    func start() throws {
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.name = "WUX Agent"
        descriptor.maxPixelsWide = UInt32(Self.size.width)
        descriptor.maxPixelsHigh = UInt32(Self.size.height)
        descriptor.sizeInMillimeters = CGSize(width: 520, height: 292)
        descriptor.vendorID = Self.displayVendorID
        descriptor.productID = 1
        descriptor.serialNum = 1
        descriptor.queue = .main
        guard let virtual = CGVirtualDisplay(descriptor: descriptor) else { throw AgentError(message: "macOS has no virtual display support") }
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 0
        settings.modes = [CGVirtualDisplayMode(width: UInt(Self.size.width), height: UInt(Self.size.height), refreshRate: 60)]
        guard virtual.apply(settings), virtual.displayID != 0 else { throw AgentError(message: "macOS refused to create the virtual display") }
        display = virtual
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        parkDisplay()

        userApp = NSWorkspace.shared.frontmostApplication
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.guardFocus(app)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.herd() }
    }

    /// Corner-to-corner with the bottom-right display: the real cursor has no shared edge to cross.
    private func parkDisplay() {
        guard let id = display?.displayID else { return }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let others = ids.prefix(Int(count)).filter { $0 != id }.map(CGDisplayBounds)
        guard let corner = others.max(by: { $0.maxX < $1.maxX }) else { return }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        CGConfigureDisplayOrigin(config, id, Int32(corner.maxX), Int32(corner.maxY))
        CGCompleteDisplayConfiguration(config, .forSession)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    }

    /// An agent app that activates itself (launch, dialog) hands focus straight back to the user's app.
    private func guardFocus(_ app: NSRunningApplication) {
        if owns(app.processIdentifier) {
            userApp?.activate()
        } else {
            userApp = app
        }
    }

    /// Programs started through `run` lead their own session, so apps spawned by `make` or a script count too.
    private func owns(_ pid: pid_t) -> Bool { adopted.contains(pid) || adopted.contains(getsid(pid)) }

    func terminateApps() {
        for pid in adopted {
            kill(-pid, SIGTERM)
            kill(pid, SIGTERM)
        }
    }

    private func herd() {
        adopted = adopted.filter { kill($0, 0) == 0 || kill(-$0, 0) == 0 }
        if !adopted.isEmpty {
            lastUsed = Date()
        } else if Date().timeIntervalSince(lastUsed) > 900 {
            WuxLogger.shared.info("Agent", "No agent app for 15 minutes, closing the workspace")
            unlink(AgentSocket.path)
            exit(0)
        }
        if let front = NSWorkspace.shared.frontmostApplication { guardFocus(front) }
        let target = bounds
        for pid in Set(windows().map(\.pid)) {
            for window in AccessibilityHelper.windows(for: pid) {
                guard let frame = AccessibilityHelper.frame(of: window), !target.contains(frame.origin) else { continue }
                let size = CGSize(width: min(frame.width, target.width), height: min(frame.height, target.height - 30))
                AccessibilityHelper.setFrame(CGRect(origin: CGPoint(x: target.minX, y: target.minY + 30), size: size), of: window, pid: pid)
            }
        }
    }

    // MARK: - Requests

    func handle(_ request: [String: Any]) async throws -> [String: Any] {
        let command = request["cmd"] as? String ?? ""
        if command != "status" { await MainActor.run { lastUsed = Date() } }
        switch command {
        case "status":
            let b = bounds
            return ["display": [b.minX, b.minY, b.width, b.height], "apps": adopted.map(Int.init)]
        case "adopt":
            guard let pid = request["pid"] as? Int else { throw AgentError(message: "adopt needs pid") }
            await MainActor.run { _ = adopted.insert(pid_t(pid)) }
            return [:]
        case "open":
            guard let path = request["path"] as? String else { throw AgentError(message: "open needs an .app path") }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.createsNewApplicationInstance = true
            configuration.arguments = request["args"] as? [String] ?? []
            let app = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration)
            await MainActor.run { _ = adopted.insert(app.processIdentifier) }
            return ["pid": Int(app.processIdentifier)]
        case "windows":
            return ["windows": windows().map { ["id": Int($0.id), "pid": Int($0.pid), "title": $0.title,
                                                "width": $0.frame.width, "height": $0.frame.height] }]
        case "shot":
            guard let path = request["path"] as? String else { throw AgentError(message: "shot needs path") }
            try await shot(window: request["window"] as? Int, to: path)
            return ["path": path]
        case "click", "drag", "scroll", "type", "key":
            try input(command, request, window: try window(request["window"] as? Int))
            return [:]
        default:
            throw AgentError(message: "unknown command \(command)")
        }
    }

    private struct Window { let id: CGWindowID; let pid: pid_t; let title: String; let frame: CGRect }

    /// Front-to-back windows of adopted apps.
    private func windows() -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, owns(pid),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict), frame.width > 1, frame.height > 1 else { return nil }
            return Window(id: id, pid: pid, title: info[kCGWindowName as String] as? String ?? "", frame: frame)
        }
    }

    private func window(_ id: Int?) throws -> Window {
        let all = windows()
        guard let found = id.map({ wanted in all.first { $0.id == CGWindowID(wanted) } }) ?? all.first else {
            throw AgentError(message: "no such agent window, see --agent windows")
        }
        return found
    }

    private func shot(window id: Int?, to path: String) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let filter: SCContentFilter
        let size: CGSize
        if let id {
            let target = try window(id)
            guard let sc = content.windows.first(where: { $0.windowID == target.id }) else { throw AgentError(message: "window not capturable") }
            filter = SCContentFilter(desktopIndependentWindow: sc)
            size = target.frame.size
        } else {
            guard let sc = content.displays.first(where: { $0.displayID == display?.displayID }) else { throw AgentError(message: "display not capturable") }
            filter = SCContentFilter(display: sc, excludingWindows: [])
            size = Self.size
        }
        // One pixel per point, so coordinates read off the image are the ones click takes.
        let configuration = SCStreamConfiguration()
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw AgentError(message: "cannot encode PNG") }
        try png.write(to: URL(fileURLWithPath: path))
    }

    private func input(_ command: String, _ request: [String: Any], window: Window) throws {
        let source = CGEventSource(stateID: .privateState)

        func point(_ x: String, _ y: String) throws -> CGPoint {
            guard let px = request[x] as? Double, let py = request[y] as? Double else { throw AgentError(message: "\(command) needs \(x) \(y)") }
            return CGPoint(x: window.frame.minX + px, y: window.frame.minY + py)
        }
        func post(_ event: CGEvent?, flags: CGEventFlags = []) {
            guard let event else { return }
            event.flags = flags
            event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            BackgroundInput.post(event, to: window.pid)
            usleep(15_000)
        }
        func mouse(_ type: CGEventType, _ at: CGPoint, button: CGMouseButton = .left, clicks: Int64 = 1) {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: button) else { return }
            event.setIntegerValueField(.mouseEventClickState, value: clicks)
            BackgroundInput.address(event, window: window.id, local: CGPoint(x: at.x - window.frame.minX, y: at.y - window.frame.minY))
            post(event)
        }

        BackgroundInput.focus(pid: window.pid, window: window.id)

        switch command {
        case "click":
            let at = try point("x", "y")
            let right = request["right"] as? Bool ?? false
            let button: CGMouseButton = right ? .right : .left
            mouse(.mouseMoved, at)
            for click in 1...((request["double"] as? Bool ?? false) ? 2 : 1) {
                mouse(right ? .rightMouseDown : .leftMouseDown, at, button: button, clicks: Int64(click))
                mouse(right ? .rightMouseUp : .leftMouseUp, at, button: button, clicks: Int64(click))
            }
        case "drag":
            let from = try point("x", "y")
            let to = try point("x2", "y2")
            mouse(.mouseMoved, from)
            mouse(.leftMouseDown, from)
            for step in 1...20 {
                let t = CGFloat(step) / 20
                mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
            }
            mouse(.leftMouseUp, to)
        case "scroll":
            let at = try point("x", "y")
            mouse(.mouseMoved, at)
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                wheel1: Int32(request["dy"] as? Double ?? 0), wheel2: Int32(request["dx"] as? Double ?? 0), wheel3: 0)
            guard let event else { break }
            event.location = at
            BackgroundInput.address(event, window: window.id, local: CGPoint(x: at.x - window.frame.minX, y: at.y - window.frame.minY))
            post(event)
        case "type":
            guard let text = request["text"] as? String else { throw AgentError(message: "type needs text") }
            for character in text {
                var units = Array(String(character).utf16)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                    post(event)
                }
            }
        case "key":
            var parts = (request["keys"] as? String ?? "").lowercased().split(separator: "+").map(String.init)
            guard let name = parts.popLast(), let code = Self.keyCodes[name] else { throw AgentError(message: "unknown key, use e.g. cmd+shift+s, enter, esc") }
            var flags: CGEventFlags = []
            for modifier in parts {
                switch modifier {
                case "cmd": flags.insert(.maskCommand)
                case "shift": flags.insert(.maskShift)
                case "alt": flags.insert(.maskAlternate)
                case "ctrl": flags.insert(.maskControl)
                default: throw AgentError(message: "unknown modifier \(modifier)")
                }
            }
            post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true), flags: flags)
            post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false), flags: flags)
        default:
            break
        }
    }

    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "backspace": 51, "esc": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "home": 115, "pageup": 116, "delete": 117, "end": 119, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
    ]
}
