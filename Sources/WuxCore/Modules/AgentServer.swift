import AppKit
import Darwin

/// JSON-lines API over a user-only Unix socket: one request object per connection, one reply.
enum AgentSocket {
    static let path = AgentControl.dir + "/agent.sock"

    private static func withAddress<T>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8.prefix($0.count - 1)) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    private static func readLine(_ fd: Int32) -> Data {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while data.last != 10, data.count < 1 << 20 {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            data.append(contentsOf: chunk[0..<n])
        }
        return data
    }

    private static func write(_ object: [String: Any], to fd: Int32) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        data.append(10)
        data.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress! + sent, buffer.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    /// nil when no server is listening.
    static func send(_ request: [String: Any]) -> [String: Any]? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        guard withAddress({ connect(fd, $0, $1) }) == 0 else { return nil }
        write(request, to: fd)
        return (try? JSONSerialization.jsonObject(with: readLine(fd))) as? [String: Any]
    }

    static func serve() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        if send(["cmd": "ping"]) != nil { return 0 }
        NSApplication.shared.setActivationPolicy(.prohibited)

        let workspace = AgentWorkspace()
        do { try workspace.start() } catch {
            let message = (error as? AgentError)?.message ?? "\(error)"
            WuxLogger.shared.error("Agent", message)
            fputs("\(message)\n", stderr)
            return 1
        }

        try? FileManager.default.createDirectory(atPath: AgentControl.dir, withIntermediateDirectories: true)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        let mask = umask(0o177)
        let bound = withAddress { bind(fd, $0, $1) }
        umask(mask)
        guard bound == 0, listen(fd, 8) == 0 else { return 1 }

        // One request at a time: input sequences of two agents must not interleave.
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { continue }
                let request = (try? JSONSerialization.jsonObject(with: readLine(client))) as? [String: Any] ?? [:]
                let command = request["cmd"] as? String ?? ""
                // Checked again here so a direct socket client is held to the lock too; "user" marks input from the viewer.
                if ["adopt", "open", "stop", "click", "drag", "scroll", "type", "key"].contains(command),
                   request["user"] as? Bool != true, AgentControl.isLocked {
                    write(["ok": false, "locked": true, "error": AgentControl.lockedMessage], to: client)
                    close(client)
                    continue
                }
                if command == "stop" {
                    let session = request["session"] as? String
                    DispatchQueue.main.sync { workspace.terminateApps(of: session) }
                    // The display stays until the idle timeout: recreating it reshuffles the user's displays,
                    // and macOS may keep the old one online while the physical displays sleep.
                    write(["ok": true], to: client)
                    close(client)
                    continue
                }
                let done = DispatchSemaphore(value: 0)
                Task.detached {
                    do {
                        var reply = try await workspace.handle(request)
                        reply["ok"] = true
                        write(reply, to: client)
                    } catch {
                        let message = (error as? AgentError)?.message ?? error.localizedDescription
                        write(["ok": false, "error": message, "locked": message == AgentControl.lockedMessage], to: client)
                    }
                    done.signal()
                }
                done.wait()
                close(client)
            }
        }
        NSApplication.shared.run()
        return 0
    }
}
