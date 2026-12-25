import Darwin
import Foundation

private let agentUsage = """
Usage: WuxPro --agent <command>   (coordinates are pixels of the window's screenshot)
  start | status | stop            Virtual display where agent apps live; stop also quits them
  run [--log FILE] -- CMD...       Start a program inside the workspace with your env and cwd
  open APP.app [args...]           Start an app bundle inside the workspace
  windows                          Windows of agent apps, frontmost first
  shot FILE.png [--window ID]      Capture a window, or the whole agent display
  click X Y [--double] [--right]   [--window ID]
  drag X Y X2 Y2                   [--window ID]
  scroll X Y DY [DX]               [--window ID]
  type TEXT | key cmd+shift+s      [--window ID]
"""

func runAgentCLI(_ arguments: [String]) -> Int32 {
    var args = arguments
    guard !args.isEmpty else { print(agentUsage); return 2 }
    let command = args.removeFirst()
    var request: [String: Any] = ["cmd": command]

    var program: [String] = []
    if let separator = args.firstIndex(of: "--") {
        program = Array(args[(separator + 1)...])
        args = Array(args[..<separator])
    }
    func option(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        defer { args.removeSubrange(i...(i + 1)) }
        return args[i + 1]
    }
    func flag(_ name: String) -> Bool {
        guard let i = args.firstIndex(of: name) else { return false }
        args.remove(at: i)
        return true
    }
    func numbers(_ keys: [String]) {
        for (key, value) in zip(keys, args) { request[key] = Double(value) }
    }
    func absolute(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }

    let window = option("--window")
    if let window { request["window"] = Int(window) ?? -1 }

    switch command {
    case "start", "status", "stop", "windows": break
    case "run": break
    case "open":
        guard !args.isEmpty else { print(agentUsage); return 2 }
        request["path"] = absolute(args.removeFirst())
        request["args"] = args + program
    case "shot":
        guard let file = args.first else { print(agentUsage); return 2 }
        request["path"] = absolute(file)
    case "click":
        request["double"] = flag("--double")
        request["right"] = flag("--right")
        numbers(["x", "y"])
    case "drag": numbers(["x", "y", "x2", "y2"])
    case "scroll": numbers(["x", "y", "dy", "dx"])
    case "type": request["text"] = (args + program).joined(separator: " ")
    case "key": request["keys"] = args.first ?? ""
    default:
        print(agentUsage)
        return 2
    }

    if command == "stop" {
        _ = AgentSocket.send(request)
        return 0
    }
    guard startAgentServer() else {
        fputs("Agent workspace did not start, see ~/.config/wux-pro/wux.log\n", stderr)
        return 1
    }

    if command == "run" {
        let log = option("--log")
        guard !program.isEmpty else { print(agentUsage); return 2 }
        return spawnInWorkspace(program, log: log)
    }
    if command == "start" { request["cmd"] = "status" }

    guard var reply = AgentSocket.send(request) else {
        fputs("No reply from the agent workspace\n", stderr)
        return 1
    }
    guard reply.removeValue(forKey: "ok") as? Bool == true else {
        fputs("\(reply["error"] as? String ?? "failed")\n", stderr)
        return 1
    }
    if !reply.isEmpty, let data = try? JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys, .withoutEscapingSlashes]) {
        print(String(decoding: data, as: UTF8.self))
    }
    return 0
}

/// Launched through LaunchServices so macOS checks WUX Pro's own permissions, not the calling terminal's.
private func startAgentServer() -> Bool {
    if AgentSocket.send(["cmd": "status"]) != nil { return true }
    let bundle = Bundle.main.bundlePath
    guard bundle.hasSuffix(".app") else { return false }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-n", "-g", bundle, "--args", "--agent-serve"]
    guard (try? open.run()) != nil else { return false }
    for _ in 0..<50 {
        usleep(200_000)
        if AgentSocket.send(["cmd": "status"]) != nil { return true }
    }
    return false
}

/// Spawned suspended so the workspace owns the pid before the program can open a window or take focus.
private func spawnInWorkspace(_ program: [String], log: String?) -> Int32 {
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
    let adopted = AgentSocket.send(["cmd": "adopt", "pid": Int(pid)])?["ok"] as? Bool == true
    kill(pid, adopted ? SIGCONT : SIGKILL)
    guard adopted else { return 1 }
    print("{\"log\":\"\(logPath)\",\"pid\":\(pid)}")
    return 0
}
