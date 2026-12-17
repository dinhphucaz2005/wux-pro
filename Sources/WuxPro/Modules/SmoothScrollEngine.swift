import CoreGraphics
import Foundation

/// Pure easing core: wheel distance is queued and released as whole pixels along an exponential ease-out,
/// so a notch turns into a short glide instead of one jump.
struct SmoothScrollCore {
    private var tau: Double
    private var pendingX = 0.0
    private var pendingY = 0.0
    private var carryX = 0.0
    private var carryY = 0.0

    /// `durationMs` is the time to cover ~95% of the distance.
    init(durationMs: Int = 150) {
        tau = Double(max(durationMs, 1)) / 3000
    }

    var isIdle: Bool { pendingX == 0 && pendingY == 0 }

    /// A new wheel move against the distance still queued is a real reversal: drop what was left.
    mutating func add(dx: Double, dy: Double) {
        if dx != 0 { pendingX = (pendingX * dx < 0) ? dx : pendingX + dx; carryX = 0 }
        if dy != 0 { pendingY = (pendingY * dy < 0) ? dy : pendingY + dy; carryY = 0 }
    }

    mutating func step(dt: Double) -> (dx: Int32, dy: Int32) {
        let fraction = 1 - exp(-dt / tau)
        return (Self.advance(&pendingX, &carryX, fraction), Self.advance(&pendingY, &carryY, fraction))
    }

    private static func advance(_ pending: inout Double, _ carry: inout Double, _ fraction: Double) -> Int32 {
        guard pending != 0 else { return 0 }
        if abs(pending) < 1 {
            let rest = (pending + carry).rounded(.toNearestOrAwayFromZero)
            pending = 0
            carry = 0
            return Int32(rest)
        }
        let move = pending * fraction
        pending -= move
        carry += move
        let out = carry.rounded(.towardZero)
        carry -= out
        return Int32(out)
    }
}

/// Event-tap adapter: consumes notched wheel events and re-posts the same distance as eased pixel scroll events.
/// Runs after ScrollReversalFilter, so stray reverse ticks never get smoothed into a bounce.
final class SmoothScrollEngine: @unchecked Sendable {
    static let shared = SmoothScrollEngine { dx, dy, location, flags in SmoothScrollEngine.postToSystem(dx: dx, dy: dy, location: location, flags: flags) }

    private let post: (Int32, Int32, CGPoint, CGEventFlags) -> Void
    private let queue = DispatchQueue(label: "dev.phuc.wux-pro.smooth-scroll", qos: .userInteractive)
    private let lock = NSLock()
    private var core = SmoothScrollCore()
    private var durationMs = 150
    private var location = CGPoint.zero
    private var flags: CGEventFlags = []
    private var lastTickNs: UInt64 = 0
    private var timer: DispatchSourceTimer?
    private var source: CGEventSource?

    init(post: @escaping (Int32, Int32, CGPoint, CGEventFlags) -> Void) {
        self.post = post
    }

    func handle(event: CGEvent, config: MouseConfig) -> EventTapAction {
        let speed = min(max(config.scrollSpeed, 0.25), 5.0)
        guard config.enabled, config.smoothScroll || speed != 1.0 else { return .passThrough }
        if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 { return .passThrough }
        if event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
            || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return .passThrough }

        let dy = Self.pixels(event, axis: 1) * speed
        let dx = Self.pixels(event, axis: 2) * speed
        guard dx != 0 || dy != 0 else { return .passThrough }

        lock.lock()
        let effectiveDurationMs = config.smoothScroll ? config.smoothScrollDurationMs : 1
        if durationMs != effectiveDurationMs {
            durationMs = effectiveDurationMs
            core = SmoothScrollCore(durationMs: durationMs)
        }
        core.add(dx: dx, dy: dy)
        location = event.location
        flags = event.flags
        if timer == nil {
            lastTickNs = DispatchTime.now().uptimeNanoseconds
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
        lock.unlock()
        return .consume
    }

    private func tick() {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        let dt = min(max(Double(now &- lastTickNs) / 1e9, 0.001), 0.05)
        lastTickNs = now
        let out = core.step(dt: dt)
        let loc = location
        let fl = flags
        if core.isIdle {
            timer?.cancel()
            timer = nil
        }
        lock.unlock()
        if out.dx != 0 || out.dy != 0 { post(out.dx, out.dy, loc, fl) }
    }

    /// Pixels of one axis: macOS' own point delta (keeps its acceleration), else fixed-point lines, else lines.
    private static func pixels(_ event: CGEvent, axis: Int) -> Double {
        let point = event.getIntegerValueField(axis == 1 ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventPointDeltaAxis2)
        if point != 0 { return Double(point) }
        let fixed = event.getDoubleValueField(axis == 1 ? .scrollWheelEventFixedPtDeltaAxis1 : .scrollWheelEventFixedPtDeltaAxis2)
        if fixed != 0 { return fixed * 10 }
        return Double(event.getIntegerValueField(axis == 1 ? .scrollWheelEventDeltaAxis1 : .scrollWheelEventDeltaAxis2)) * 10
    }

    private static func postToSystem(dx: Int32, dy: Int32, location: CGPoint, flags: CGEventFlags) {
        guard let src = CGEventSource(stateID: .privateState),
              let ev = CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        ev.location = location
        ev.flags = flags
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        ev.setIntegerValueField(.eventSourceUserData, value: WUX_SYNTHETIC_MARKER)
        ev.post(tap: .cgSessionEventTap)
    }
}
