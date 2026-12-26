import Foundation

struct ClusterStatus: Codable {
    var state: String = "off"  // off | running | retrying | needs-consent | external | unavailable
    var detail: String = ""
    var pid: Int32 = 0
    var since: Double = 0
    var restarts: Int = 0
    var sessions: [String] = []
}

/// Keeps one `claude remote-control` server waiting, so the user's other machines can reach this Mac.
/// Restarts it with back-off. Nothing listens on the network: Remote Control connects outward.
final class ClusterSupervisor: @unchecked Sendable {
    static let shared = ClusterSupervisor()
    static let changed = Notification.Name("dev.phuc.wux-pro.cluster-changed")

    static var statePath: String { AgentControl.dir + "/cluster.json" }
    static var logPath: String { AgentControl.dir + "/cluster.log" }

    private let queue = DispatchQueue(label: "dev.phuc.wux-pro.cluster")
    private var config = ClusterConfig()
    private var process: Process?
    private var generation = 0
    private var failures = 0
    private var timer: DispatchSourceTimer?
    private var status = ClusterStatus()
    private let lock = NSLock()
    private var published = ClusterStatus()

    /// Last saved status, safe to read from the menu.
    var snapshot: ClusterStatus {
        lock.lock()
        defer { lock.unlock() }
        return published
    }

    static func backoff(failures: Int) -> TimeInterval { min(600, 5 * pow(2, Double(max(0, min(failures, 20) - 1)))) }

    /// What the server's output says when it stopped for something only the user can give.
    static func userActionNeeded(in output: String) -> String? {
        if output.contains("Enable Remote Control?") { return "run `claude remote-control` once in a terminal and answer y" }
        if output.contains("Workspace not trusted") { return "run `claude` once in the worker folder and accept the trust question" }
        if output.contains("claude auth login") || output.contains("/login") { return "log in with `claude auth login`" }
        return nil
    }

    func apply(_ config: ClusterConfig) {
        queue.async {
            guard config != self.config || (config.enabled && self.timer == nil) else { return }
            self.config = config
            self.shutDown()
            guard config.enabled else { return self.publish("off") }
            self.startRefreshing()
            self.failures = 0
            self.launch()
        }
    }

    func restart() {
        queue.async {
            guard self.config.enabled else { return }
            self.shutDown()
            self.startRefreshing()
            self.failures = 0
            self.launch()
        }
    }

    /// Blocks until the server is gone; used when the app quits.
    func stop() {
        queue.sync {
            shutDown()
            publish("off")
        }
    }

    private func shutDown() {
        generation += 1
        timer?.cancel()
        timer = nil
        if let process, process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        process = nil
    }

    private var claudePath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let override = ProcessInfo.processInfo.environment["WUX_CLUSTER_CLAUDE"]
        return ([override].compactMap { $0 } + ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        // LaunchServices gives apps a bare PATH; sessions need the build tools.
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return env
    }

    /// The worker folder is its own linked worktree, so the server never touches the user's checkout.
    private func prepareDirectory(_ path: String) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) { return true }
        let repo = (config.repository as NSString).expandingTildeInPath
        guard fm.fileExists(atPath: repo + "/.git") else { return false }
        try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        return Self.output("/usr/bin/git", ["-C", repo, "worktree", "add", "--detach", path], environment) != nil
    }

    private func launch() {
        guard let claude = claudePath else { return publish("unavailable", "claude is not installed") }
        let directory = (config.directory as NSString).expandingTildeInPath
        guard prepareDirectory(directory) else { return publish("unavailable", "no worker folder: \(directory)") }
        if reclaimOrDefer() { return }

        let fm = FileManager.default
        try? fm.createDirectory(atPath: AgentControl.dir, withIntermediateDirectories: true)
        if ((try? fm.attributesOfItem(atPath: Self.logPath))?[.size] as? Int ?? 0) > 1_000_000 {
            try? fm.removeItem(atPath: Self.logPath + ".old")
            try? fm.moveItem(atPath: Self.logPath, toPath: Self.logPath + ".old")
        }
        if !fm.fileExists(atPath: Self.logPath) { fm.createFile(atPath: Self.logPath, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let log = FileHandle(forWritingAtPath: Self.logPath) else { return publish("unavailable", "cannot write \(Self.logPath)") }
        _ = try? log.seekToEnd()
        try? log.write(contentsOf: Data("\n=== \(Date()) start\n".utf8))
        let offset = (try? log.offset()) ?? 0

        let child = Process()
        child.executableURL = URL(fileURLWithPath: claude)
        // No --permission-mode: sessions follow the user's own setting on this Mac.
        child.arguments = ["remote-control", "--name", config.name, "--spawn", "worktree", "--capacity", String(config.capacity)]
        child.currentDirectoryURL = URL(fileURLWithPath: directory)
        child.environment = environment
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = log
        child.standardError = log
        let mine = generation
        let started = Date()
        child.terminationHandler = { [weak self] ended in
            self?.queue.async { self?.exited(ended, started: started, offset: offset, generation: mine) }
        }
        do { try child.run() } catch { return publish("unavailable", error.localizedDescription) }
        process = child

        let awake = Process()
        awake.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        awake.arguments = ["-is", "-w", String(child.processIdentifier)]
        try? awake.run()
        publish("running", "", pid: child.processIdentifier)
    }

    private func exited(_ child: Process, started: Date, offset: UInt64, generation: Int) {
        guard generation == self.generation else { return }
        process = nil
        var tail = ""
        if let log = FileHandle(forReadingAtPath: Self.logPath) {
            try? log.seek(toOffset: offset)
            tail = String(decoding: (try? log.readToEnd()) ?? Data(), as: UTF8.self).suffix(4000).description
        }
        if let action = Self.userActionNeeded(in: tail) {
            status.restarts += 1
            publish("needs-consent", action)
            return schedule(after: 600)
        }
        failures = Date().timeIntervalSince(started) > 300 ? 1 : failures + 1
        status.restarts += 1
        let delay = Self.backoff(failures: failures)
        publish("retrying", "exit \(child.terminationStatus), next try in \(Int(delay)) s")
        schedule(after: delay)
    }

    private func schedule(after delay: TimeInterval) {
        let mine = generation
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, mine == self.generation, self.process == nil else { return }
            self.launch()
        }
    }

    /// A server left by a previous run of the app is stopped; one the user started is left alone.
    private func reclaimOrDefer() -> Bool {
        let marker = "remote-control --name \(config.name) "
        let previous = (try? Data(contentsOf: URL(fileURLWithPath: Self.statePath)))
            .flatMap { try? JSONDecoder().decode(ClusterStatus.self, from: $0) }?.pid ?? 0
        let listing = Self.output("/bin/ps", ["-axo", "pid=,command="], environment) ?? ""
        for line in listing.split(separator: "\n") where line.contains(marker) {
            guard let pid = Int32(line.split(separator: " ").first ?? "") else { continue }
            if pid == previous {
                kill(pid, SIGTERM)
                usleep(1_000_000)
            } else {
                publish("external", "a server named \(config.name) is already running (pid \(pid))")
                schedule(after: 60)
                return true
            }
        }
        return false
    }

    private func startRefreshing() {
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + 2, repeating: 60)
        source.setEventHandler { [weak self] in self?.refreshSessions() }
        source.resume()
        timer = source
    }

    private func refreshSessions() {
        guard let claude = claudePath, let json = Self.output(claude, ["agents", "--json"], environment),
              let list = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return }
        let lines = list.map { "\($0["name"] as? String ?? "?") — \($0["state"] as? String ?? $0["status"] as? String ?? "?")" }
        guard lines != status.sessions else { return }
        status.sessions = lines
        save()
    }

    private func publish(_ state: String, _ detail: String = "", pid: Int32 = 0) {
        if state != status.state { status.since = Date().timeIntervalSince1970 }
        status.state = state
        status.detail = detail
        // The pid is kept while not running so a later launch can tell its own leftover apart.
        if pid != 0 || state == "off" { status.pid = pid }
        WuxLogger.shared.info("Cluster", "\(state) \(detail)")
        save()
    }

    private func save() {
        lock.lock()
        published = status
        lock.unlock()
        try? FileManager.default.createDirectory(atPath: AgentControl.dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(status) { try? data.write(to: URL(fileURLWithPath: Self.statePath), options: .atomic) }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    /// Standard output of a short command, nil when it fails.
    private static func output(_ path: String, _ arguments: [String], _ environment: [String: String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}

/// `--cluster-supervise`: the supervisor without the menu-bar app, until SIGINT or SIGTERM.
func runClusterSupervisor() -> Int32 {
    var config = ConfigStore.shared.config.cluster
    config.enabled = true
    var sources: [DispatchSourceSignal] = []
    for number in [SIGINT, SIGTERM] {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler {
            ClusterSupervisor.shared.stop()
            exit(0)
        }
        source.resume()
        sources.append(source)
    }
    ClusterSupervisor.shared.apply(config)
    withExtendedLifetime(sources) { RunLoop.main.run() }
    return 0
}
