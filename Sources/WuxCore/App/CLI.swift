import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation


let WUX_VERSION = "1.0.0"

func handleCLI(_ args: [String]) -> Int32? {
    guard args.count > 1 else { return nil }
    let cmd = args[1]

    switch cmd {
    case "--version", "-v":
        print("WUX Pro \(WUX_VERSION)")
        return 0

    case "--help", "-h":
        print("""
        WUX Pro \(WUX_VERSION) — Windows UX ProMax (All-in-One macOS UX Engine)
        Usage:
          WuxPro                  Launch menu-bar app
          WuxPro --status         Show permissions, spaces, conflicts, and config path
          WuxPro --space-status   Show managed spaces across displays
          WuxPro --space-next     Cycle to next Space on cursor's display
          WuxPro --space-prev     Cycle to previous Space on cursor's display
          WuxPro --space-goto N   Jump to the Nth Space (1-based) on cursor's display
          WuxPro --list-windows   List windows visible to Alt+Tab Switcher
          WuxPro --dropdown-toggle Show/hide the Dropdown Terminal once
          WuxPro --all-desktops ID Assign an app (bundle id) to All Desktops and restart the Dock
          WuxPro --build-run -- CMD  Queue a heavy build, then run CMD with capped parallelism
          WuxPro --build-status [--json]  Running and queued builds, memory, disk, build folders
          WuxPro --build-cancel ID Cancel a queued or running build
          WuxPro --agent CMD      Agent workspace (agent-ws): run and drive apps without taking focus (--agent for help)
          WuxPro --cluster-status  State of the waiting Claude session (supervised by the menu-bar app)
          WuxPro --cluster-supervise  Run that supervisor in the foreground, without the app
          WuxPro --bubble-panel   Show/hide the monitor panel of the running app's bubble
          WuxPro --ask QUESTION   Ask the assistant about this machine and its builds
          WuxPro --self-test      Run internal unit & integration smoke checks
          WuxPro --version        Print version
        """)
        return 0

    case "--status", "--check-perms":
        let ax = AXIsProcessTrusted()
        let sr = CGPreflightScreenCaptureAccess()
        let conflicts = PermissionsManager.shared.detectConflicts()
        let spaces = SpaceManager.shared.allDisplaySpaces()
        let ptrState = MouseManager.shared.readSystemPointerState()
        let typState = TypingManager.shared.readSystemTypingState()
        print("WUX Pro \(WUX_VERSION)")
        print("Config:           \(ConfigStore.configURL.path)")
        print("Accessibility:    \(ax ? "GRANTED" : "NOT GRANTED")")
        print("Screen Recording: \(sr ? "GRANTED" : "NOT GRANTED (icon-only Alt+Tab fallback)")")
        print(String(format: "Mouse Pointer:    linear=%@ speed=%.4f externalMice=%d", ptrState.linearScaling ? "ON" : "OFF", ptrState.pointerSpeed, ptrState.externalMouseCount))
        print("Typing Engine:    initial=\(typState.initialRepeatMs)ms repeat=\(typState.keyRepeatMs)ms pressAndHold=\(typState.pressAndHoldDisabled ? "OFF" : "ON") fontSmooth=\(typState.fontSmoothingDisabled ? "OFF" : "ON")")
        print("Displays/Spaces:  \(spaces.count) display(s)")
        for sp in spaces {
            print("  - \(sp.displayUUID): current=\(sp.currentSpaceID) (index \(sp.currentIndex)/\(sp.spaceIDs.count)) ids=\(sp.spaceIDs)")
        }
        if conflicts.isEmpty {
            print("Overlaps:         none")
        } else {
            print("Overlaps:         \(conflicts.map { "\($0.name) (\($0.overlapNote))" }.joined(separator: ", "))")
        }
        return 0

    case "--space-status":
        let spaces = SpaceManager.shared.allDisplaySpaces()
        if spaces.isEmpty {
            fputs("Unable to query CGS spaces\n", stderr)
            return 1
        }
        for sp in spaces {
            print("display=\(sp.displayUUID) current=\(sp.currentSpaceID) index=\(sp.currentIndex) count=\(sp.spaceIDs.count) ids=\(sp.spaceIDs)")
        }
        return 0

    case "--dropdown-toggle":
        DropdownTerminal.shared.toggle()
        Thread.sleep(forTimeInterval: 2.5)
        return 0

    case "--all-desktops":
        guard args.count > 2 else {
            fputs("Usage: WuxPro --all-desktops <bundle-id>\n", stderr)
            return 1
        }
        if AllDesktops.isEnabled(bundleID: args[2]) {
            print("\(args[2]) is already assigned to All Desktops")
        } else {
            AllDesktops.enable(bundleID: args[2])
            Thread.sleep(forTimeInterval: 1.0)
            print("\(args[2]) assigned to All Desktops, Dock restarted")
        }
        return 0

    case "--space-next":
        SpaceManager.shared.cycle(.next)
        Thread.sleep(forTimeInterval: 0.25)
        return 0

    case "--space-goto":
        guard args.count > 2, let n = Int(args[2]), SpaceManager.shared.switchTo(index: n - 1) else {
            fputs("No such Space\n", stderr)
            return 1
        }
        Thread.sleep(forTimeInterval: 1.0)
        return 0

    case "--space-prev":
        SpaceManager.shared.cycle(.prev)
        Thread.sleep(forTimeInterval: 0.25)
        return 0

    case "--list-windows":
        let items = WindowSwitcher.shared.enumerateWindows(config: ConfigStore.shared.snapshot.switcher)
        print("Found \(items.count) window(s):")
        for (i, w) in items.enumerated() {
            print("  [\(i)] wid=\(w.windowID) pid=\(w.pid) app=\"\(w.appName)\" min=\(w.isMinimized) title=\"\(w.title)\"")
        }
        return 0

    case "--build-run":
        var command = Array(args.dropFirst(2))
        if command.first == "--" { command.removeFirst() }
        guard !command.isEmpty else {
            fputs("Usage: WuxPro --build-run -- <command> [args...]\n", stderr)
            return 2
        }
        // Nested call from inside a queued build: waiting for a slot would deadlock.
        if ProcessInfo.processInfo.environment["WUX_BUILD_ID"] != nil {
            let argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
            execvp(command[0], argv)
            fputs("cannot run \(command[0]): \(String(cString: strerror(errno)))\n", stderr)
            return 127
        }
        return BuildQueue().run(command: command)

    case "--build-status":
        return printBuildStatus(json: args.contains("--json"))

    case "--build-cancel":
        guard args.count > 2, let job = BuildQueue().cancel(args[2]) else {
            fputs("No single build matches. See WuxPro --build-status\n", stderr)
            return 1
        }
        print("Cancelled \(job.id)  \(job.cwd)  \(job.command.joined(separator: " "))")
        return 0

    case "--agent":
        return runAgentCLI(Array(args.dropFirst(2)))

    case "--agent-serve":
        return AgentSocket.serve()

    case "--agent-view":
        return AgentViewer.run()

    case "--cluster-supervise":
        return runClusterSupervisor()

    case "--cluster-status":
        print((try? String(contentsOfFile: ClusterSupervisor.statePath, encoding: .utf8)) ?? "{\"state\":\"off\"}")
        return 0

    case "--bubble-panel":
        DistributedNotificationCenter.default().postNotificationName(BubbleOverlay.togglePanelNotification, object: nil, deliverImmediately: true)
        return 0

    case "--ask":
        guard args.count > 2 else {
            fputs("Usage: WuxPro --ask <question>\n", stderr)
            return 2
        }
        let sample = SystemMonitor().sample()
        let reply = Assistant().ask(args.dropFirst(2).joined(separator: " "), context: Assistant.context(sample))
        print(reply.text)
        return reply.ok ? 0 : 1

    case "--self-test":
        return runSelfTest()

    default:
        // Ignore macOS LaunchServices -psn_* arguments
        if cmd.hasPrefix("-psn_") {
            return nil
        }
        fputs("Unknown option: \(cmd)\nRun WuxPro --help for usage.\n", stderr)
        return 2
    }
}

private func printBuildStatus(json: Bool) -> Int32 {
    let queue = BuildQueue()
    let jobs = queue.jobs()
    let free = BuildQueue.freeBytes(at: FileManager.default.homeDirectoryForCurrentUser.path) ?? 0
    let memory = BuildQueue.freeMemoryPercent()
    let dirs = queue.buildDirectories()
    let recent = queue.history().suffix(5)

    if json {
        let iso = ISO8601DateFormatter()
        func describe(_ j: BuildJob) -> [String: Any] {
            var d: [String: Any] = ["id": j.id, "cwd": j.cwd, "command": j.command, "queuedAt": iso.string(from: j.queuedAt),
                                    "state": j.finishedAt != nil ? "done" : (j.isRunning ? "running" : "waiting"),
                                    "log": queue.logsDir.appendingPathComponent("\(j.id).log").path]
            if let code = j.exitCode { d["exitCode"] = Int(code) }
            return d
        }
        var out: [String: Any] = [
            "slots": queue.config.slots, "jobsPerBuild": queue.config.jobs,
            "freeDiskBytes": free, "minFreeDiskGB": queue.config.minFreeDiskGB,
            "builds": jobs.map(describe), "recent": recent.map(describe),
            "buildDirectories": dirs.map { ["path": $0.path, "bytes": $0.bytes] }
        ]
        if let memory { out["freeMemoryPercent"] = memory }
        guard let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return 1 }
        print(String(decoding: data, as: UTF8.self))
        return 0
    }

    print("Slots \(queue.config.slots), \(queue.config.jobs) jobs each. Free: disk \(BuildQueue.gigabytes(free))\(memory.map { ", memory \($0)%" } ?? "")")
    print(jobs.isEmpty ? "No builds running or queued." : "Builds:")
    for j in jobs {
        let since = Int(Date().timeIntervalSince(j.startedAt ?? j.queuedAt))
        print("  \(j.isRunning ? "running" : "waiting") \(since)s  [\(j.id.suffix(4))]  \(j.cwd)  \(j.command.joined(separator: " "))")
    }
    if !recent.isEmpty {
        print("Recent:")
        for j in recent {
            let seconds = j.startedAt.flatMap { start in j.finishedAt.map { Int($0.timeIntervalSince(start)) } } ?? 0
            print("  exit \(j.exitCode ?? -1) \(seconds)s  \(j.cwd)  \(j.command.joined(separator: " "))")
            print("      log \(queue.logsDir.appendingPathComponent("\(j.id).log").path)")
        }
    }
    if !dirs.isEmpty {
        print("Build folders:")
        for d in dirs.prefix(10) { print("  \(BuildQueue.gigabytes(d.bytes))  \(d.path)") }
    }
    return 0
}
