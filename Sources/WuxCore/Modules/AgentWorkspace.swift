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
    /// Apps started for agents, each with the key of the session that started it.
    private var adopted = [pid_t: String]()
    /// The session the viewer shows. The others keep working out of sight.
    private var shown: String?
    private var userApp: NSRunningApplication?
    private var userWindow: CGWindowID?
    private var timer: Timer?
    private var lastUsed = Date()

    static func isAgentDisplay(_ id: CGDirectDisplayID) -> Bool { CGDisplayVendorNumber(id) == displayVendorID }

    /// Area of the agent display(s) as seen from any process, or nil when there is none.
    static func activeBounds() -> CGRect? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let agent = ids.prefix(Int(count)).filter(isAgentDisplay).map(CGDisplayBounds)
        return agent.first.map { agent.dropFirst().reduce($0) { $0.union($1) } }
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
        descriptor.queue = .main
        // macOS can keep the display of a closed workspace online for a while (seen with the physical
        // displays asleep) and refuses a second one with the same serial number.
        var created: CGVirtualDisplay?
        for serial in 1...8 where created == nil {
            descriptor.serialNum = UInt32(serial)
            created = CGVirtualDisplay(descriptor: descriptor)
        }
        guard let virtual = created else { throw AgentError(message: "macOS refused to create a virtual display") }
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 0
        settings.modes = [CGVirtualDisplayMode(width: UInt(Self.size.width), height: UInt(Self.size.height), refreshRate: 60)]
        guard virtual.apply(settings), virtual.displayID != 0 else { throw AgentError(message: "macOS refused to create the virtual display") }
        display = virtual
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        parkDisplay()
        try? FileManager.default.createDirectory(atPath: AgentControl.dir, withIntermediateDirectories: true)
        try? String(virtual.displayID).write(toFile: AgentControl.displayPath, atomically: true, encoding: .utf8)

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
        if owner(app.processIdentifier) != nil {
            userApp?.activate()
        } else {
            userApp = app
        }
    }

    /// Programs started through `run` lead their own session, so apps spawned by `make` or a script count too.
    private func owner(_ pid: pid_t) -> String? { adopted[pid] ?? adopted[getsid(pid)] }

    /// Quit the apps of one session, or of all of them.
    func terminateApps(of session: String? = nil) {
        for (pid, key) in adopted where session == nil || key == session {
            kill(-pid, SIGTERM)
            kill(pid, SIGTERM)
        }
    }

    private func herd() {
        adopted = adopted.filter { kill($0.key, 0) == 0 || kill(-$0.key, 0) == 0 }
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
        let session = request["session"] as? String
        if !["status", "ping", "sessions"].contains(command) { await MainActor.run { lastUsed = Date() } }
        let fromUser = request["user"] as? Bool ?? false
        if !fromUser, ["adopt", "open", "click", "drag", "scroll", "type", "key"].contains(command) {
            AgentControl.note(command == "adopt" || command == "open" ? "run" : command)
        }
        switch command {
        case "ping":
            return [:]
        case "status":
            let b = bounds
            return ["display": [b.minX, b.minY, b.width, b.height], "apps": adopted.keys.map(Int.init)]
        case "adopt":
            guard let pid = request["pid"] as? Int, let session else { throw AgentError(message: "adopt needs pid and session") }
            await MainActor.run { adopted[pid_t(pid)] = session }
            return [:]
        case "show":
            guard let key = request["show"] as? String, windows().contains(where: { $0.session == key }) else {
                throw AgentError(message: "that session has no windows")
            }
            await MainActor.run { shown = key }
            return [:]
        case "sessions":
            return ["sessions": await MainActor.run { sessions() }]
        case "open":
            guard let path = request["path"] as? String else { throw AgentError(message: "open needs an .app path") }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.createsNewApplicationInstance = true
            configuration.arguments = request["args"] as? [String] ?? []
            let running = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
            let app = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration)
            // A single-instance app hands back the user's own process; adopting it would move their windows away.
            guard !running.contains(app.processIdentifier) else {
                throw AgentError(message: "this app is already running and does not start a second instance; it was left alone")
            }
            guard let session else { throw AgentError(message: "open needs a session") }
            await MainActor.run { adopted[app.processIdentifier] = session }
            return ["pid": Int(app.processIdentifier)]
        case "windows":
            return ["windows": windows(of: session).map { ["id": Int($0.id), "pid": Int($0.pid), "app": $0.app, "title": $0.title,
                                                "w": Int($0.frame.width), "h": Int($0.frame.height)] }]
        case "shot":
            guard let path = request["path"] as? String else { throw AgentError(message: "shot needs path") }
            let whole = request["wholeDisplay"] as? Bool ?? false
            let id = whole ? nil : request["window"] as? Int
            // Without --window a shot must match what click would hit, so it needs exactly one window.
            try await shot(window: whole || (id == nil && windows(of: session).isEmpty) ? nil : Int(try window(id, of: session).id),
                           of: session, to: path)
            return ["path": path]
        case "click", "drag", "scroll", "type", "key":
            var local = request
            let target: Window
            if request["onDisplay"] as? Bool == true {
                target = try userTarget(&local)
            } else {
                target = try window(request["window"] as? Int, of: session)
            }
            try input(command, local, window: target, fromUser: fromUser)
            return [:]
        default:
            throw AgentError(message: "unknown command \(command)")
        }
    }

    private struct Window { let id: CGWindowID; let pid: pid_t; let session: String; let app: String; let title: String; let frame: CGRect }

    /// One entry per session with windows, choosing the one shown when the last choice is gone.
    private func sessions() -> [[String: Any]] {
        let all = windows()
        let keys = Set(all.map(\.session)).sorted()
        if shown.map({ !keys.contains($0) }) ?? true { shown = all.first?.session }
        return keys.map { key in
            let info = AgentSession.load(key)
            let own = all.filter { $0.session == key }
            // apps keep tiny helper windows: mirrored, but not counted
            let visible = own.filter { $0.frame.height > 40 }
            return ["key": key, "agent": info?.agent ?? key, "project": info?.project ?? "", "task": info?.task ?? "",
                    "alive": info?.alive ?? false, "shown": key == shown, "windows": own.map { Int($0.id) },
                    "titles": visible.map { $0.title.isEmpty ? $0.app : $0.title }]
        }
    }

    /// Front-to-back windows of adopted apps, of one session or of all of them.
    private func windows(of session: String? = nil) -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let key = owner(pid), session == nil || key == session,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict), frame.width > 1, frame.height > 1 else { return nil }
            return Window(id: id, pid: pid, session: key, app: info[kCGWindowOwnerName as String] as? String ?? "", title: info[kCGWindowName as String] as? String ?? "", frame: frame)
        }
    }

    private func window(_ id: Int?, of session: String?) throws -> Window {
        guard let session else { throw AgentError(message: "the request names no session") }
        let all = windows(of: session)
        guard let id else {
            guard all.count == 1 else {
                throw AgentError(message: all.isEmpty ? "no agent window, see agent-ws windows" : "pass --window ID, see: agent-ws windows")
            }
            return all[0]
        }
        guard let found = all.first(where: { Int($0.id) == id }) else { throw AgentError(message: "no such agent window, see agent-ws windows") }
        return found
    }

    /// Input from the viewer is in workspace coordinates: find the window there and make them window-relative.
    /// Keys follow the window the user last pointed at.
    private func userTarget(_ request: inout [String: Any]) throws -> Window {
        let all = shown.map { windows(of: $0) } ?? [] // only what the viewer shows
        let origin = bounds.origin
        let found: Window?
        if let x = request["x"] as? Double, let y = request["y"] as? Double {
            let at = CGPoint(x: origin.x + x, y: origin.y + y)
            found = all.first { $0.frame.contains(at) }
            guard let found else { throw AgentError(message: "nothing at that point of the workspace") }
            userWindow = found.id
            for (keys, value) in [(("x", "y"), (x, y)), (("x2", "y2"), (request["x2"] as? Double, request["y2"] as? Double))] as [((String, String), (Double?, Double?))] {
                if let px = value.0, let py = value.1 {
                    request[keys.0] = Double(origin.x - found.frame.minX) + px
                    request[keys.1] = Double(origin.y - found.frame.minY) + py
                }
            }
        } else {
            found = all.first { $0.id == userWindow } ?? all.first
        }
        guard let found else { throw AgentError(message: "no agent window") }
        return found
    }

    private func shot(window id: Int?, of session: String?, to path: String) async throws {
        if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true, id != nil {
            throw AgentError(message: "the Mac's screen is locked: windows cannot be captured until the user unlocks it (input still works)")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let filter: SCContentFilter
        let size: CGSize
        if let id {
            let target = try window(id, of: session)
            guard let sc = content.windows.first(where: { $0.windowID == target.id }) else { throw AgentError(message: "window not capturable") }
            filter = SCContentFilter(desktopIndependentWindow: sc)
            size = target.frame.size
        } else {
            guard let sc = content.displays.first(where: { $0.displayID == display?.displayID }) else { throw AgentError(message: "display not capturable") }
            let own = Set(windows(of: session).map(\.id))
            filter = SCContentFilter(display: sc, including: content.windows.filter { own.contains($0.windowID) })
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

    private func input(_ command: String, _ request: [String: Any], window: Window, fromUser: Bool) throws {
        // The user can take over in the middle of a long drag or text; buttons and keys are still released.
        func interrupted() -> Bool { !fromUser && AgentControl.isLocked }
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
            for step in 1...20 where !interrupted() {
                let t = CGFloat(step) / 20
                mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
            }
            mouse(.leftMouseUp, to)
        case "scroll":
            let at = try point("x", "y")
            mouse(.mouseMoved, at)
            // One line event per wheel notch. A positive wheel value scrolls up, the opposite of DY.
            let lines = request["pixels"] as? Bool != true
            let dy = Int32(max(-2000, min(2000, request["dy"] as? Double ?? 0)))
            let steps = lines ? min(Int(abs(dy)), 100) : 1
            let value: Int32 = lines ? -dy.signum() : -dy
            for _ in 0..<steps where !interrupted() {
                guard let event = CGEvent(scrollWheelEvent2Source: source, units: lines ? .line : .pixel, wheelCount: 1,
                                          wheel1: value, wheel2: 0, wheel3: 0) else { break }
                event.location = at
                BackgroundInput.address(event, window: window.id, local: CGPoint(x: at.x - window.frame.minX, y: at.y - window.frame.minY))
                post(event)
            }
        case "type":
            guard let text = request["text"] as? String else { throw AgentError(message: "type needs text") }
            for character in text where !interrupted() {
                var units = Array(String(character).utf16)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                    post(event)
                }
            }
        case "key":
            // A key pressed by the user in the viewer arrives as a raw key code.
            if let code = request["code"] as? Int {
                let flags = CGEventFlags(rawValue: request["flags"] as? UInt64 ?? 0)
                var units = Array((request["text"] as? String ?? "").utf16)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)
                    if !units.isEmpty { event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units) }
                    post(event, flags: flags)
                }
            } else {
                guard let (code, flags) = Self.parseKeys(request["keys"] as? String ?? "") else {
                    throw AgentError(message: "unknown key, use e.g. cmd+shift+s, enter, esc")
                }
                post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true), flags: flags)
                post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false), flags: flags)
            }
        default:
            break
        }
        if interrupted() { throw AgentError(message: AgentControl.lockedMessage) }
    }

    /// "cmd+shift+s" to a key code and modifiers; the Linux names (super, control, return) are accepted too.
    static func parseKeys(_ combination: String) -> (CGKeyCode, CGEventFlags)? {
        var parts = combination.lowercased().split(separator: "+").map(String.init)
        guard let name = parts.popLast(), let code = keyCodes[["return": "enter", "escape": "esc"][name] ?? name] else { return nil }
        var flags: CGEventFlags = []
        for modifier in parts {
            switch modifier {
            case "cmd", "super", "logo": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "option": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: return nil
            }
        }
        return (code, flags)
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
