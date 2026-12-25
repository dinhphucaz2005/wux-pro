import CoreGraphics
import Darwin

/// Private SkyLight calls that let a background process take mouse and key events without being activated.
enum BackgroundInput {
    private typealias SetWindowLocationFn = @convention(c) (CGEvent, CGPoint) -> Void
    private typealias PostToPidFn = @convention(c) (pid_t, CGEvent) -> Void
    private typealias ProcessForPidFn = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32
    private typealias PostRecordFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt8>) -> Int32

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        _ = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        return dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: T.self) }
    }

    private static let setWindowLocation = symbol("CGEventSetWindowLocation", as: SetWindowLocationFn.self)
    private static let postEvent = symbol("SLEventPostToPid", as: PostToPidFn.self)
    private static let processForPid = symbol("GetProcessForPID", as: ProcessForPidFn.self)
    private static let postRecord = symbol("SLPSPostEventRecordTo", as: PostRecordFn.self)

    /// Make `window` key inside its own app. The user's app is not told anything, so it keeps focus.
    static func focus(pid: pid_t, window: CGWindowID) {
        guard let processForPid, let postRecord else { return }
        var serial = [UInt32](repeating: 0, count: 2)
        guard serial.withUnsafeMutableBytes({ processForPid(pid, $0.baseAddress!) }) == 0 else { return }
        var record = [UInt8](repeating: 0, count: 0xf8)
        record[0x04] = 0xf8
        record[0x08] = 0x0d
        record[0x8a] = 0x01
        withUnsafeBytes(of: window) { record.replaceSubrange(0x3c..<0x40, with: $0) }
        _ = serial.withUnsafeMutableBytes { psn in postRecord(psn.baseAddress!, &record) }
        usleep(50_000)
    }

    static func post(_ event: CGEvent, to pid: pid_t) {
        if let postEvent { postEvent(pid, event) } else { event.postToPid(pid) }
    }

    /// Window id and window-local position, which the window server would normally fill in.
    static func address(_ event: CGEvent, window: CGWindowID, local: CGPoint) {
        for field in [CGEventField(rawValue: 51)!, .mouseEventWindowUnderMousePointer, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent] {
            event.setIntegerValueField(field, value: Int64(window))
        }
        setWindowLocation?(event, local)
    }
}
