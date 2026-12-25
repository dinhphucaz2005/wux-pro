import Darwin
import Foundation

/// One queued or running build, stored as `jobs/<id>.json`.
struct BuildJob: Codable {
    var id: String
    var pid: Int32
    var cwd: String
    var command: [String]
    var queuedAt: Date
    var startedAt: Date?
    /// Process group of the build itself, so a build that outlived its `WuxPro` still occupies its slot.
    var pgid: Int32?
    var finishedAt: Date?
    var exitCode: Int32?

    var isRunning: Bool { startedAt != nil }
}

private nonisolated(unsafe) var buildCancelSignal: Int32 = 0

/// Cross-process build queue on top of flock(2): no daemon, a dead process frees its slot by itself.
struct BuildQueue {
    static let refusedExitCode: Int32 = 75

    let root: URL
    var config: BuildConfig
    var echo = true
    var pollInterval: TimeInterval = 0.5

    init(root: URL = ConfigStore.configDirectory.appendingPathComponent("build", isDirectory: true),
         config: BuildConfig = ConfigStore.shared.snapshot.build) {
        self.root = root
        self.config = config
    }

    private var jobsDir: URL { root.appendingPathComponent("jobs", isDirectory: true) }
    var logsDir: URL { root.appendingPathComponent("logs", isDirectory: true) }
    private var historyURL: URL { root.appendingPathComponent("history.jsonl") }
    private func recordURL(_ id: String) -> URL { jobsDir.appendingPathComponent("\(id).json") }
    private func lockPath(_ id: String) -> String { jobsDir.appendingPathComponent("\(id).lock").path }

    // MARK: - Run

    func run(command: [String], cwd: String = FileManager.default.currentDirectoryPath) -> Int32 {
        guard !command.isEmpty else {
            note("nothing to run")
            return 2
        }
        do {
            try FileManager.default.createDirectory(at: jobsDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        } catch {
            note("cannot create \(root.path): \(error.localizedDescription)")
            return 1
        }
        let minFree = Int64(config.minFreeDiskGB) << 30
        if let free = Self.freeBytes(at: cwd), free < minFree {
            note("refused: \(Self.gigabytes(free)) free, need \(config.minFreeDiskGB) GB (build.minFreeDiskGB)")
            for dir in buildDirectories(extra: [cwd]).prefix(5) {
                note("  \(Self.gigabytes(dir.bytes))  \(dir.path)")
            }
            return Self.refusedExitCode
        }

        buildCancelSignal = 0
        let signals = [SIGINT, SIGTERM, SIGHUP]
        let previous = signals.map { signal($0) { buildCancelSignal = $0 } }
        let previousPipe = signal(SIGPIPE, SIG_IGN)
        defer {
            for (sig, handler) in zip(signals, previous) { _ = signal(sig, handler) }
            _ = signal(SIGPIPE, previousPipe)
        }

        let queuedAt = Date()
        let id = String(format: "%013lld-%d-%04x", Int64(queuedAt.timeIntervalSince1970 * 1000), getpid(), Int.random(in: 0...0xffff))
        let jobLock = open(lockPath(id), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard jobLock >= 0, flock(jobLock, LOCK_EX | LOCK_NB) == 0 else {
            note("cannot lock job \(id)")
            return 1
        }
        var job = BuildJob(id: id, pid: getpid(), cwd: cwd, command: command, queuedAt: queuedAt)
        withQueueLock { write(job) }
        defer {
            withQueueLock { remove(id) }
            close(jobLock)
        }

        var announced = false
        while true {
            if buildCancelSignal != 0 {
                job.exitCode = 128 + buildCancelSignal
                finish(&job)
                return job.exitCode!
            }
            let ahead: [BuildJob]? = withQueueLock {
                let live = liveJobs()
                let running = live.filter(\.isRunning)
                let firstWaiting = live.first { !$0.isRunning }
                guard running.count < max(1, config.slots), firstWaiting?.id == id else {
                    return live.filter { $0.id != id && ($0.isRunning || $0.id < id) }
                }
                job.startedAt = Date()
                write(job)
                return nil
            }
            guard let ahead else { break }
            if !announced {
                announced = true
                note("waiting, \(ahead.count) build(s) ahead:")
                for other in ahead { note("  \(other.isRunning ? "running" : "waiting")  \(other.cwd)  \(other.command.joined(separator: " "))") }
            }
            Thread.sleep(forTimeInterval: pollInterval)
        }

        job.exitCode = execute(&job)
        finish(&job)
        return job.exitCode!
    }

    private func execute(_ job: inout BuildJob) -> Int32 {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return 1 }
        let (readEnd, writeEnd) = (fds[0], fds[1])
        defer { close(readEnd) }

        var env = ProcessInfo.processInfo.environment
        for key in ["JOBS", "CMAKE_BUILD_PARALLEL_LEVEL"] {
            let requested = env[key].flatMap(Int.init) ?? .max
            env[key] = String(max(1, min(requested, config.jobs)))
        }
        env["WUX_BUILD_ID"] = job.id

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, writeEnd, 1)
        posix_spawn_file_actions_adddup2(&actions, writeEnd, 2)
        posix_spawn_file_actions_addchdir_np(&actions, job.cwd)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for sig in [SIGINT, SIGTERM, SIGHUP, SIGPIPE] { sigaddset(&defaults, sig) }
        posix_spawnattr_setsigdefault(&attr, &defaults)
        posix_spawnattr_setpgroup(&attr, 0)
        // CLOEXEC_DEFAULT: the build must not inherit our lock descriptors.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attr)
        }

        let argv: [UnsafeMutablePointer<CChar>?] = job.command.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        _ = setpriority(PRIO_PROCESS, 0, max(getpriority(PRIO_PROCESS, 0), Int32(config.niceness)))
        var child: pid_t = 0
        let spawned = posix_spawnp(&child, job.command[0], &actions, &attr, argv, envp)
        close(writeEnd)
        guard spawned == 0 else {
            note("cannot run \(job.command[0]): \(String(cString: strerror(spawned)))")
            return 127
        }
        job.pgid = child
        withQueueLock { write(job) }

        let logURL = logsDir.appendingPathComponent("\(job.id).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try? FileHandle(forWritingTo: logURL)
        defer { try? log?.close() }

        _ = fcntl(readEnd, F_SETFL, O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 65536)
        func drain() {
            while true {
                let n = read(readEnd, &buffer, buffer.count)
                guard n > 0 else { return }
                if echo { _ = Darwin.write(1, buffer, n) }
                try? log?.write(contentsOf: Data(buffer[0..<n]))
            }
        }

        var status: Int32 = 0
        var cancelledAt: Date?
        while true {
            var poller = pollfd(fd: readEnd, events: Int16(POLLIN), revents: 0)
            _ = poll(&poller, 1, 100)
            drain()
            let done = waitpid(child, &status, WNOHANG)
            if done == child { break }
            if done < 0 && errno != EINTR { return 1 }
            if buildCancelSignal != 0 {
                if let since = cancelledAt {
                    if Date().timeIntervalSince(since) > 10 { kill(-child, SIGKILL) }
                } else {
                    cancelledAt = Date()
                    kill(-child, SIGTERM)
                }
            }
            // poll returns at once after EOF; do not spin while the child is still exiting.
            if poller.revents & Int16(POLLHUP) != 0 { usleep(20_000) }
        }
        drain()
        if buildCancelSignal != 0 {
            kill(-child, SIGKILL)
            return 128 + buildCancelSignal
        }
        let signalled = status & 0x7f
        return signalled == 0 ? (status >> 8) & 0xff : 128 + signalled
    }

    private func finish(_ job: inout BuildJob) {
        job.finishedAt = Date()
        guard let line = try? Self.encoder.encode(job) else { return }
        withQueueLock {
            var lines = ((try? String(contentsOf: historyURL, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            lines.append(String(decoding: line, as: UTF8.self))
            try? (lines.suffix(200).joined(separator: "\n") + "\n").write(to: historyURL, atomically: true, encoding: .utf8)
            let logs = ((try? FileManager.default.contentsOfDirectory(atPath: logsDir.path)) ?? []).sorted()
            for old in logs.dropLast(50) { try? FileManager.default.removeItem(at: logsDir.appendingPathComponent(old)) }
        }
    }

    // MARK: - State

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private func withQueueLock<T>(_ body: () -> T) -> T {
        let fd = open(root.appendingPathComponent("queue.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if fd >= 0 { while flock(fd, LOCK_EX) != 0 && errno == EINTR {} }
        defer { if fd >= 0 { close(fd) } }
        return body()
    }

    private func write(_ job: BuildJob) {
        try? Self.encoder.encode(job).write(to: recordURL(job.id), options: .atomic)
    }

    private func remove(_ id: String) {
        try? FileManager.default.removeItem(at: recordURL(id))
        unlink(lockPath(id))
    }

    /// Jobs oldest first, dropping records left by dead processes. Call with the queue lock held.
    private func liveJobs() -> [BuildJob] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: jobsDir.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
        return names.compactMap { name in
            let id = String(name.dropLast(5))
            guard let data = try? Data(contentsOf: recordURL(id)),
                  let job = try? Self.decoder.decode(BuildJob.self, from: data) else { return nil }
            if ownerAlive(id) { return job }
            if let pgid = job.pgid, pgid > 1, kill(-pgid, 0) == 0 { return job }
            remove(id)
            return nil
        }
    }

    private func ownerAlive(_ id: String) -> Bool {
        let fd = open(lockPath(id), O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0
    }

    func jobs() -> [BuildJob] {
        guard FileManager.default.fileExists(atPath: jobsDir.path) else { return [] }
        return withQueueLock { liveJobs() }
    }

    func history() -> [BuildJob] {
        ((try? String(contentsOf: historyURL, encoding: .utf8)) ?? "")
            .split(separator: "\n")
            .compactMap { try? Self.decoder.decode(BuildJob.self, from: Data($0.utf8)) }
    }

    /// Cancels the job whose id starts or ends with `key`. Returns the job, or nil when not exactly one matches.
    func cancel(_ key: String) -> BuildJob? {
        let matches = jobs().filter { $0.id == key || $0.id.hasPrefix(key) || $0.id.hasSuffix(key) }
        guard !key.isEmpty, matches.count == 1, let job = matches.first else { return nil }
        if withQueueLock({ ownerAlive(job.id) }) {
            kill(job.pid, SIGTERM)
        } else if let pgid = job.pgid, pgid > 1 {
            kill(-pgid, SIGTERM)
        }
        return job
    }

    // MARK: - Machine

    static func freeBytes(at path: String) -> Int64? {
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: path)
        return (attrs?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / Double(1 << 30))
    }

    static func freeMemoryPercent() -> Int? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0 ? Int(level) : nil
    }

    /// Build output folders of every directory that has used the queue, biggest first.
    func buildDirectories(extra: [String] = []) -> [(path: String, bytes: Int64)] {
        let fm = FileManager.default
        let roots = Set(extra + jobs().map(\.cwd) + history().map(\.cwd))
        var found = Set<String>()
        for dir in roots {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                guard name == ".build" || name == "dist" || name == "build" || name.hasPrefix("build-") else { continue }
                var isDirectory: ObjCBool = false
                let path = (dir as NSString).appendingPathComponent(name)
                if fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { found.insert(path) }
            }
        }
        guard !found.isEmpty else { return [] }
        let du = Process()
        let out = Pipe()
        du.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        du.arguments = ["-sk"] + found.sorted()
        du.standardOutput = out
        du.standardError = FileHandle.nullDevice
        guard (try? du.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        du.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line -> (path: String, bytes: Int64)? in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let kb = Int64(parts[0]) else { return nil }
            return (String(parts[1]), kb * 1024)
        }.sorted { $0.bytes > $1.bytes }
    }

    private func note(_ message: String) {
        if echo { fputs("[wux] \(message)\n", stderr) }
    }
}
