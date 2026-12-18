import Foundation
import os

struct LogEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let level: String
    let category: String
    let message: String

    var formatted: String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return "[\(df.string(from: timestamp))] [\(level)] [\(category)] \(message)"
    }
}

final class WuxLogger: ObservableObject, @unchecked Sendable {
    static let shared = WuxLogger()

    private let osLog = Logger(subsystem: "dev.phuc.wux-pro", category: "core")
    private let lock = NSLock()
    private var buffer: [LogEntry] = []
    private let maxEntries = 250

    @Published private(set) var entries: [LogEntry] = []

    private init() {}

    func info(_ category: String, _ message: String) {
        osLog.info("[\(category, privacy: .public)] \(message, privacy: .public)")
        append(level: "INFO", category: category, message: message)
    }

    func warn(_ category: String, _ message: String) {
        osLog.warning("[\(category, privacy: .public)] \(message, privacy: .public)")
        append(level: "WARN", category: category, message: message)
    }

    func error(_ category: String, _ message: String) {
        osLog.error("[\(category, privacy: .public)] \(message, privacy: .public)")
        append(level: "ERROR", category: category, message: message)
    }

    func clear() {
        lock.lock()
        buffer.removeAll()
        lock.unlock()
        DispatchQueue.main.async {
            self.entries = []
        }
    }

    private func append(level: String, category: String, message: String) {
        let entry = LogEntry(timestamp: Date(), level: level, category: category, message: message)
        lock.lock()
        buffer.append(entry)
        if buffer.count > maxEntries {
            buffer.removeFirst(buffer.count - maxEntries)
        }
        let snapshot = buffer
        lock.unlock()

        DispatchQueue.main.async {
            self.entries = snapshot
        }
    }
}
