import Darwin
import Foundation

/// Files shared by the agent workspace processes: the user's lock and the last agent action.
enum AgentControl {
    static let lockChanged = Notification.Name("dev.phuc.wux-pro.agent-lock")
    static let lockedExitCode: Int32 = 3
    static let lockedMessage = "agent-ws: locked, the user is in control. Do not work around it: tell the user (agent-ws notify) and wait."

    /// The account home, not $HOME: agents often run programs with an isolated HOME.
    /// WUX_AGENT_DIR starts a second, independent workspace (used to test a new build).
    static let dir = ProcessInfo.processInfo.environment["WUX_AGENT_DIR"]
        ?? String(cString: getpwuid(getuid()).pointee.pw_dir) + "/.config/wux-pro"

    private static var lockPath: String { dir + "/agent.locked" }
    private static var lastPath: String { dir + "/agent.last" }

    /// Display id of the running workspace, for the viewer (a closed one can leave its display online).
    static var displayPath: String { dir + "/agent.display" }

    static var displayID: UInt32? { (try? String(contentsOfFile: displayPath, encoding: .utf8)).flatMap { UInt32($0) } }

    static var isLocked: Bool { access(lockPath, F_OK) == 0 }

    static func setLocked(_ locked: Bool) {
        if locked {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: lockPath, contents: nil)
        } else {
            unlink(lockPath)
        }
        DistributedNotificationCenter.default().postNotificationName(lockChanged, object: nil, deliverImmediately: true)
    }

    static func note(_ action: String) {
        try? action.write(toFile: lastPath, atomically: true, encoding: .utf8)
    }

    /// The last agent action and how many seconds ago it ran.
    static func lastAction() -> (name: String, age: TimeInterval)? {
        guard let name = try? String(contentsOfFile: lastPath, encoding: .utf8),
              let date = (try? FileManager.default.attributesOfItem(atPath: lastPath))?[.modificationDate] as? Date else { return nil }
        return (name, Date().timeIntervalSince(date))
    }
}
