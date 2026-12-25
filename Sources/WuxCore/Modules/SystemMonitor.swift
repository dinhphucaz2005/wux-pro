import Darwin
import Foundation

struct ProcessUsage: Identifiable {
    let id: Int32
    let name: String
    let cpu: Double
    let memoryBytes: Int64
}

struct MachineSample {
    var cpuPercent = 0
    var memoryPercent = 0
    var freeDiskBytes: Int64 = 0
    var builds: [BuildJob] = []
    var recent: [BuildJob] = []
}

/// Reads machine load and the build queue. Not thread safe: call from one serial queue.
final class SystemMonitor {
    private var lastTicks: (busy: UInt64, total: UInt64)?

    func sample() -> MachineSample {
        let queue = BuildQueue()
        return MachineSample(
            cpuPercent: cpuPercent(),
            memoryPercent: BuildQueue.freeMemoryPercent().map { 100 - $0 } ?? 0,
            freeDiskBytes: BuildQueue.freeBytes(at: NSHomeDirectory()) ?? 0,
            builds: queue.jobs(),
            recent: Array(queue.history().suffix(3).reversed())
        )
    }

    /// Load since the previous call; the first call reports the average since boot.
    private func cpuPercent() -> Int {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let (user, system, idle, nice) = info.cpu_ticks
        let busy = UInt64(user) + UInt64(system) + UInt64(nice)
        let total = busy + UInt64(idle)
        let previous = lastTicks ?? (0, 0)
        lastTicks = (busy, total)
        guard total > previous.total, busy >= previous.busy else { return 0 }
        return Int((Double(busy - previous.busy) / Double(total - previous.total) * 100).rounded())
    }

    static func topProcesses(limit: Int = 5) -> [ProcessUsage] {
        let ps = Process()
        let out = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-Aceo", "pid=,pcpu=,rss=,comm=", "-r"]
        ps.standardOutput = out
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").prefix(limit).compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]), let cpu = Double(parts[1]), let kb = Int64(parts[2]) else { return nil }
            return ProcessUsage(id: pid, name: String(parts[3]), cpu: cpu, memoryBytes: kb * 1024)
        }
    }
}
