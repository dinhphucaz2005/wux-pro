import CoreGraphics
import Foundation

/// Pure decision core: drops isolated wheel ticks that run opposite to the dominant direction.
/// Some mice emit stray reverse ticks inside a burst of correct ticks (measured ~7% on the raw HID
/// stream). macOS' non-linear scroll acceleration amplifies them into visible bounce.
/// A reverse run only counts as a real direction change once `confirm` reverse ticks arrive in a row.
struct ScrollReversalCore {
    var holdNs: UInt64
    var confirm: Int

    private var dir = 0
    private var lastAcceptedNs: UInt64 = 0
    private var pendingReverse = 0

    init(holdMs: Int = 150, confirm: Int = 3) {
        self.holdNs = UInt64(max(holdMs, 1)) * 1_000_000
        self.confirm = max(confirm, 1)
    }

    /// Returns true when the tick must be dropped. `delta` must be non-zero.
    mutating func shouldDrop(delta: Int, nowNs: UInt64) -> Bool {
        let d = delta > 0 ? 1 : -1
        let idle = nowNs < lastAcceptedNs || nowNs - lastAcceptedNs > holdNs
        if dir == 0 || idle || d == dir {
            accept(d, nowNs)
            return false
        }
        pendingReverse += 1
        if pendingReverse >= confirm {
            accept(d, nowNs)
            return false
        }
        return true
    }

    private mutating func accept(_ d: Int, _ nowNs: UInt64) {
        dir = d
        lastAcceptedNs = nowNs
        pendingReverse = 0
    }
}

/// Event-tap adapter. Only notched wheels are filtered; trackpads and Magic Mouse (continuous) pass untouched.
final class ScrollReversalFilter: @unchecked Sendable {
    static let shared = ScrollReversalFilter()

    private let lock = NSLock()
    private var vertical = ScrollReversalCore()
    private var horizontal = ScrollReversalCore()
    private var tuning: (hold: Int, confirm: Int) = (150, 3)
    private(set) var seen = 0
    private(set) var dropped = 0

    init() {}

    func handle(event: CGEvent, config: MouseConfig) -> EventTapAction {
        guard config.enabled, config.filterReverseScroll else { return .passThrough }
        if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 { return .passThrough }
        if event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
            || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return .passThrough }

        let dy = Self.delta(event, axis: 1)
        let dx = Self.delta(event, axis: 2)
        guard dy != 0 || dx != 0 else { return .passThrough }
        let now = event.timestamp

        lock.lock()
        if tuning != (config.reverseScrollHoldMs, config.reverseScrollConfirm) {
            tuning = (config.reverseScrollHoldMs, config.reverseScrollConfirm)
            vertical = ScrollReversalCore(holdMs: tuning.hold, confirm: tuning.confirm)
            horizontal = ScrollReversalCore(holdMs: tuning.hold, confirm: tuning.confirm)
        }
        let dropY = dy != 0 && vertical.shouldDrop(delta: dy, nowNs: now)
        let dropX = dx != 0 && horizontal.shouldDrop(delta: dx, nowNs: now)
        seen += 1
        if dropY || dropX { dropped += 1 }
        let droppedCount = dropped
        lock.unlock()

        guard dropY || dropX else { return .passThrough }
        if ScrollTrace.shared.enabled { ScrollTrace.shared.write("DROP stray tick dy=\(dy) dx=\(dx)") }
        if droppedCount % 25 == 0 {
            WuxLogger.shared.info("Scroll", "Dropped \(droppedCount) reverse wheel ticks so far")
        }
        let keepY = dy != 0 && !dropY
        let keepX = dx != 0 && !dropX
        if !keepY && !keepX { return .consume }
        // Diagonal event with only one stray axis: neutralise that axis, keep the other.
        if dropY { Self.zero(event, axis: 1) }
        if dropX { Self.zero(event, axis: 2) }
        return .passThrough
    }

    /// Signed delta of one axis, preferring pixel units, then fixed-point, then lines.
    static func delta(_ event: CGEvent, axis: Int) -> Int {
        let point = event.getIntegerValueField(axis == 1 ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventPointDeltaAxis2)
        if point != 0 { return Int(point) }
        let fixed = event.getDoubleValueField(axis == 1 ? .scrollWheelEventFixedPtDeltaAxis1 : .scrollWheelEventFixedPtDeltaAxis2)
        if fixed != 0 { return fixed > 0 ? 1 : -1 }
        return Int(event.getIntegerValueField(axis == 1 ? .scrollWheelEventDeltaAxis1 : .scrollWheelEventDeltaAxis2))
    }

    private static func zero(_ event: CGEvent, axis: Int) {
        event.setIntegerValueField(axis == 1 ? .scrollWheelEventDeltaAxis1 : .scrollWheelEventDeltaAxis2, value: 0)
        event.setIntegerValueField(axis == 1 ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventPointDeltaAxis2, value: 0)
        event.setDoubleValueField(axis == 1 ? .scrollWheelEventFixedPtDeltaAxis1 : .scrollWheelEventFixedPtDeltaAxis2, value: 0)
    }
}
