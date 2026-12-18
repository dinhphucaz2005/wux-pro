import CoreGraphics
import Foundation

/// Temporary diagnostics: while ~/.config/wux-pro/scroll-trace.flag exists, raw wheel input and emitted steps go to scroll-trace.log.
final class ScrollTrace: @unchecked Sendable {
    static let shared = ScrollTrace()

    private let dir = NSHomeDirectory() + "/.config/wux-pro"
    private let lock = NSLock()
    private var checkedAt: UInt64 = 0
    private var active = false
    private var handle: FileHandle?
    private let startNs = DispatchTime.now().uptimeNanoseconds

    var enabled: Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock(); defer { lock.unlock() }
        if now &- checkedAt > 500_000_000 {
            checkedAt = now
            let on = FileManager.default.fileExists(atPath: dir + "/scroll-trace.flag")
            if on && !active {
                FileManager.default.createFile(atPath: dir + "/scroll-trace.log", contents: nil)
                handle = FileHandle(forWritingAtPath: dir + "/scroll-trace.log")
            } else if !on {
                try? handle?.close()
                handle = nil
            }
            active = on
        }
        return active
    }

    func write(_ line: String) {
        let ms = Double(DispatchTime.now().uptimeNanoseconds &- startNs) / 1e6
        let text = String(format: "%10.1f ", ms) + line + "\n"
        lock.lock()
        handle?.write(Data(text.utf8))
        lock.unlock()
    }

    func input(_ event: CGEvent) {
        guard enabled else { return }
        let f = { (k: CGEventField) in event.getIntegerValueField(k) }
        write("in  pt=\(f(.scrollWheelEventPointDeltaAxis1)) fx=\(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)) ln=\(f(.scrollWheelEventDeltaAxis1)) x=\(f(.scrollWheelEventDeltaAxis2)) cont=\(f(.scrollWheelEventIsContinuous)) ph=\(f(.scrollWheelEventScrollPhase)) mom=\(f(.scrollWheelEventMomentumPhase)) syn=\(f(.eventSourceUserData) == WUX_SYNTHETIC_MARKER ? 1 : 0)")
    }
}
