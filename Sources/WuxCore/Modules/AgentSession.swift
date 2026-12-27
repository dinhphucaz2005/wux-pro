import Darwin
import Foundation

/// Who is calling. Every agent session only sees, drives and stops its own apps.
/// The CLI records itself in a file; the server and the viewer read it.
struct AgentSession: Codable, Equatable {
    var key: String
    var agent: String
    var pid: Int32
    var cwd = ""
    var task = ""

    var alive: Bool { kill(pid, 0) == 0 }
    var project: String { URL(fileURLWithPath: cwd).lastPathComponent }

    /// The nearest agent above `pid`. Claude's binary is named after its version, so Claude is
    /// recognised by the variables it gives its shells.
    static func identify(pid: Int32, info: (Int32) -> (name: String, parent: Int32), env: [String: String]) -> AgentSession {
        var process = pid
        while process > 1 {
            let (name, parent) = info(process)
            if name.hasPrefix("agy") || name.hasPrefix("antigravity") {
                return AgentSession(key: "agy-\(process)", agent: "agy", pid: process)
            }
            if name == "claude" { break }
            process = parent
        }
        if let id = env["CLAUDE_CODE_SESSION_ID"], !id.isEmpty {
            let owner = env["CLAUDE_PID"].flatMap { Int32($0) } ?? (process > 1 ? process : pid)
            return AgentSession(key: "claude-\(id.prefix(8))", agent: "claude", pid: owner)
        }
        if process > 1 { return AgentSession(key: "claude-\(process)", agent: "claude", pid: process) }
        return AgentSession(key: "shell", agent: "shell", pid: pid)
    }

    private static func processInfo(_ pid: Int32) -> (name: String, parent: Int32) {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return ("", 0) }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (name, info.kp_eproc.e_ppid)
    }

    private static var directory: String { AgentControl.dir + "/agent-sessions" }

    static func load(_ key: String) -> AgentSession? {
        FileManager.default.contents(atPath: "\(directory)/\(key).json").flatMap { try? JSONDecoder().decode(AgentSession.self, from: $0) }
    }

    static func remove(_ key: String) { unlink("\(directory)/\(key).json") }

    /// The calling session, with what it said earlier.
    static func current() -> AgentSession {
        var session = identify(pid: getppid(), info: processInfo, env: ProcessInfo.processInfo.environment)
        session.task = load(session.key)?.task ?? ""
        session.cwd = FileManager.default.currentDirectoryPath
        return session
    }

    func save() {
        try? FileManager.default.createDirectory(atPath: Self.directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: URL(fileURLWithPath: "\(Self.directory)/\(key).json"), options: .atomic)
    }
}
