import AppKit
import Darwin
import Foundation

private let agentUsage = """
Usage: agent-ws <command>   (also: WuxPro --agent <command>; coordinates are pixels of the window's screenshot)
  task TEXT                    Tell the user what this session is doing (shown on its tab)
  run [--task TEXT] [--log FILE] -- CMD...
                               Start a program inside the workspace with your env and cwd
  open APP.app [args...]       Start a new instance of an app bundle inside the workspace
  windows | status             Windows of this session's apps, frontmost first
  shot FILE.png [--window ID]  Capture a window (--display: all of them in place)
  click X Y [--double] [--right] [--window ID]
  drag X Y X2 Y2 [--window ID]
  scroll X Y DY [--window ID]  positive DY scrolls down, in wheel notches
  type TEXT | key cmd+s        [--window ID]
  notify TITLE [BODY]          macOS notification, when the user has to decide something
  view [--screen NAME|off]     Mirror the workspace in a window, or full screen on a monitor
                               reserved for it (remembered; opens with start, run and open)
  start | stop                 Create the workspace; stop quits the apps of this session (the empty display closes after 15 min)
--window can be left out when there is only one window.
While the user holds the lock, run, open, stop and input commands exit with code 3.
"""

private let inputCommands: Set<String> = ["click", "drag", "scroll", "type", "key"]

struct AgentUsageError: Error { let message: String }

/// The request an agent command line stands for; `run` and `notify` are handled by the caller.
func parseAgentCommand(_ command: String, _ arguments: [String]) throws -> [String: Any] {
    var request: [String: Any] = ["cmd": command == "status" ? "windows" : command]
    func absolute(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }

    // Everything after `open APP` belongs to the app, and `--` ends our own options.
    if command == "open" {
        var args = arguments
        guard !args.isEmpty else { throw AgentUsageError(message: "open needs an .app path") }
        request["path"] = absolute(args.removeFirst())
        if args.first == "--" { args.removeFirst() }
        request["args"] = args
        return request
    }

    var positional: [String] = []
    var rest = arguments[...]
    while let arg = rest.popFirst() {
        switch arg {
        case "--": positional += rest; rest = []
        case "--window":
            guard let id = rest.popFirst().flatMap({ Int($0) }) else { throw AgentUsageError(message: "--window needs a window id") }
            request["window"] = id
        case "--screen":
            guard let name = rest.popFirst() else { throw AgentUsageError(message: "--screen needs a monitor name or off") }
            request["screen"] = name
        case "--double": request["double"] = true
        case "--right": request["right"] = true
        case "--display": request["wholeDisplay"] = true
        default: positional.append(arg)
        }
    }

    func numbers(_ keys: [String]) throws {
        let values = positional.compactMap { Int($0) }
        guard positional.count == keys.count, values.count == keys.count else {
            throw AgentUsageError(message: "\(command) needs whole numbers: \(keys.joined(separator: " "))")
        }
        for (key, value) in zip(keys, values) { request[key] = Double(value) }
    }

    switch command {
    case "start", "status", "stop", "windows", "view": break
    case "shot":
        guard let file = positional.first else { throw AgentUsageError(message: "shot needs a file") }
        request["path"] = absolute(file)
    case "click": try numbers(["x", "y"])
    case "drag": try numbers(["x", "y", "x2", "y2"])
    case "scroll": try numbers(["x", "y", "dy"])
    case "type": request["text"] = positional.joined(separator: " ")
    case "key":
        guard let keys = positional.first else { throw AgentUsageError(message: "key needs a combination") }
        request["keys"] = keys
    default: throw AgentUsageError(message: "unknown command \(command)")
    }
    return request
}

/// Chromium hands new windows to an already running instance of the same profile, outside the workspace.
private func isolatedBrowserArgs(_ program: String, _ args: [String]) -> [String] {
    let name = URL(fileURLWithPath: program).deletingPathExtension().lastPathComponent.lowercased()
    guard ["google chrome", "chromium", "microsoft edge", "brave browser"].contains(name),
          !args.contains(where: { $0.hasPrefix("--user-data-dir") }) else { return args }
    return args + ["--user-data-dir=\(AgentControl.dir)/browser-\(name.replacingOccurrences(of: " ", with: "-"))", "--no-first-run"]
}

func runAgentCLI(_ arguments: [String]) -> Int32 {
    var args = arguments
    guard !args.isEmpty else { print(agentUsage); return 2 }
    let command = args.removeFirst()
    if ["help", "--help", "-h"].contains(command) { print(agentUsage); return 0 }

    // For the user (also over SSH), not for agents.
    if command == "_lock" || command == "_unlock" {
        AgentControl.setLocked(command == "_lock")
        return 0
    }
    if command == "notify" { return notifyUser(args) }

    var session = AgentSession.current()
    if command == "task" {
        guard !args.isEmpty else { fputs("agent-ws: task needs a text\n", stderr); return 2 }
        session.task = args.joined(separator: " ")
        session.save()
        return 0
    }
    if command == "show" { // for the user
        guard let key = args.first else { print(agentUsage); return 2 }
        return AgentSocket.send(["cmd": "show", "show": key])?["ok"] as? Bool == true ? 0 : 1
    }

    if (inputCommands.contains(command) || ["run", "open", "stop"].contains(command)) && AgentControl.isLocked {
        fputs(AgentControl.lockedMessage + "\n", stderr)
        return AgentControl.lockedExitCode
    }

    var log: String?
    if command == "run" {
        while let first = args.first {
            if first == "--log", args.count > 1 { log = args[1]; args.removeFirst(2); continue }
            if first == "--task", args.count > 1 { session.task = args[1]; args.removeFirst(2); continue }
            if first == "--" { args.removeFirst() }
            break
        }
        guard !args.isEmpty else { print(agentUsage); return 2 }
        session.save()
        if session.task.isEmpty { fputs("agent-ws: say what you are doing: agent-ws task \"...\"\n", stderr) }
        guard startAgentServer() else { return serverFailed() }
        if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true {
            fputs("agent-ws: the Mac's screen is locked: windows cannot be captured, and move into the workspace only after unlock\n", stderr)
        }
        if AgentViewer.dedicatedScreen != nil { _ = openAgentViewer() }
        return spawnInWorkspace([args[0]] + isolatedBrowserArgs(args[0], Array(args.dropFirst())), log: log, session: session.key)
    }

    var request: [String: Any]
    do {
        request = try parseAgentCommand(command, args)
    } catch {
        fputs("agent-ws: \((error as? AgentUsageError)?.message ?? "\(error)")\n\(agentUsage)\n", stderr)
        return 2
    }
    if command == "open", let path = request["path"] as? String {
        request["args"] = isolatedBrowserArgs(path, request["args"] as? [String] ?? [])
    }

    request["session"] = session.key
    if command == "open" { session.save() }

    // Asking about or closing a workspace that is not running must not create a display.
    if AgentSocket.send(["cmd": "ping"]) == nil {
        switch command {
        case "stop": AgentSession.remove(session.key); return 0
        case "windows", "status": print("[]"); return 0
        case "start", "open", "view":
            guard startAgentServer() else { return serverFailed() }
        default:
            fputs("agent-ws: no agent window, start an app with: agent-ws run -- <command>\n", stderr)
            return 1
        }
    }

    if command == "view" {
        if let screen = request["screen"] as? String {
            if screen != "off", !NSScreen.screens.contains(where: { $0.localizedName == screen }) {
                fputs("no monitor named \(screen), connected: \(NSScreen.screens.map(\.localizedName).joined(separator: ", "))\n", stderr)
                return 1
            }
            AgentViewer.dedicatedScreen = screen == "off" ? nil : screen
            DistributedNotificationCenter.default().postNotificationName(AgentViewer.quitNotification, object: nil, deliverImmediately: true)
            usleep(500_000)
            if screen == "off" { return 0 }
        }
        return openAgentViewer() ? 0 : 1
    }
    if ["start", "open"].contains(command), AgentViewer.dedicatedScreen != nil { _ = openAgentViewer() }
    if inputCommands.contains(command) {
        session.save()
        announce(request)
    }
    if command == "start" { request["cmd"] = "status" }

    guard var reply = AgentSocket.send(request) else {
        if command == "stop" { return 0 }
        fputs("No reply from the agent workspace\n", stderr)
        return 1
    }
    guard reply.removeValue(forKey: "ok") as? Bool == true else {
        fputs("\(reply["error"] as? String ?? "failed")\n", stderr)
        return reply["locked"] as? Bool == true ? AgentControl.lockedExitCode : 1
    }
    if command == "stop" { AgentSession.remove(session.key) }
    let output: Any? = command == "windows" || command == "status" ? reply["windows"] : (reply.isEmpty ? nil : reply)
    if let output, let data = try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .withoutEscapingSlashes]) {
        print(String(decoding: data, as: UTF8.self))
    }
    return 0
}

private func serverFailed() -> Int32 {
    fputs("Agent workspace did not start, see ~/.config/wux-pro/wux.log\n", stderr)
    return 1
}

private func notifyUser(_ args: [String]) -> Int32 {
    guard let title = args.first else { print(agentUsage); return 2 }
    let script = Process()
    script.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    // Text travels as argv, never as script source.
    script.arguments = ["-e", "on run argv", "-e", "display notification (item 2 of argv) with title (item 1 of argv) sound name \"Ping\"",
                        "-e", "end run", title, args.dropFirst().joined(separator: " ")]
    guard (try? script.run()) != nil else { return 1 }
    script.waitUntilExit()
    return script.terminationStatus
}

/// Tells an open viewer what is about to happen; typed text stays out of the caption.
private func announce(_ request: [String: Any]) {
    var action: [String: Any] = [:]
    let command = request["cmd"] as? String ?? ""
    switch command {
    case "type": action["text"] = "gõ \((request["text"] as? String ?? "").count) ký tự"
    case "key": action["text"] = "phím \(request["keys"] as? String ?? "")"
    default: action["text"] = command
    }
    let windows = AgentSocket.send(["cmd": "windows", "session": request["session"] ?? ""])?["windows"] as? [[String: Any]]
    action["window"] = request["window"] ?? windows?.first?["id"]
    action["x"] = request["x"]
    action["y"] = request["y"]
    DistributedNotificationCenter.default().postNotificationName(AgentViewer.actionNotification, object: nil, userInfo: action, deliverImmediately: true)
}

/// LaunchServices drops the caller's environment, so a non-default workspace is passed explicitly.
private var agentDirEnvironment: [String] {
    ProcessInfo.processInfo.environment["WUX_AGENT_DIR"].map { ["--env", "WUX_AGENT_DIR=\($0)"] } ?? []
}

/// Blocks while the workspace starts, so UI callers run it off the main thread.
func openAgentViewer() -> Bool {
    guard startAgentServer() else { return false }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-n"] + agentDirEnvironment + [Bundle.main.bundlePath, "--args", "--agent-view"]
    guard (try? open.run()) != nil else { return false }
    open.waitUntilExit()
    return open.terminationStatus == 0
}

/// Launched through LaunchServices so macOS checks WUX Pro's own permissions, not the calling terminal's.
private func startAgentServer() -> Bool {
    if AgentSocket.send(["cmd": "ping"]) != nil { return true }
    let bundle = Bundle.main.bundlePath
    guard bundle.hasSuffix(".app") else { return false }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-n", "-g"] + agentDirEnvironment + [bundle, "--args", "--agent-serve"]
    guard (try? open.run()) != nil else { return false }
    for _ in 0..<150 {
        usleep(200_000)
        if AgentSocket.send(["cmd": "ping"]) != nil { return true }
    }
    return false
}

/// Spawned suspended so the workspace owns the pid before the program can open a window or take focus.
private func spawnInWorkspace(_ program: [String], log: String?, session: String) -> Int32 {
    let logPath = log ?? NSTemporaryDirectory() + "wux-agent-\(getpid()).log"
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, logPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
    posix_spawn_file_actions_adddup2(&actions, 1, 2)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED | POSIX_SPAWN_SETSID))
    var pid: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = program.map { strdup($0) } + [nil]
    let status = posix_spawnp(&pid, program[0], &actions, &attributes, argv, environ)
    guard status == 0 else {
        fputs("cannot run \(program[0]): \(String(cString: strerror(status)))\n", stderr)
        return 127
    }
    let adopted = AgentSocket.send(["cmd": "adopt", "pid": Int(pid), "session": session])?["ok"] as? Bool == true
    kill(pid, adopted ? SIGCONT : SIGKILL)
    guard adopted else { return 1 }
    print("{\"log\":\"\(logPath)\",\"pid\":\(pid)}")
    return 0
}
