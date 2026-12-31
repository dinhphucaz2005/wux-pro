import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

final class WindowDragManager: @unchecked Sendable {
    static let shared = WindowDragManager()

    private enum DragMode {
        case move
        case resize(horizontal: Int, vertical: Int) // -1 = left/top edge, +1 = right/bottom edge
    }

    private struct DragSession {
        let window: AXUIElement
        let pid: pid_t
        let mode: DragMode
        let startMouse: CGPoint
        let startFrame: CGRect
    }

    private let lock = NSLock()
    private var session: DragSession?
    private let axQueue = DispatchQueue(label: "dev.phuc.wux-pro.window-drag", qos: .userInteractive)
    private var lastUpdateTime: CFAbsoluteTime = 0

    private init() {}

    func handle(type: CGEventType, event: CGEvent, config: WindowDragConfig) -> EventTapAction {
        guard config.enabled else { return .passThrough }

        switch type {
        case .leftMouseDown:
            guard matchesModifier(event.flags, required: config.modifier) else { return .passThrough }
            return beginDrag(at: event.location, isResize: false, bringToFront: config.bringToFrontOnDrag)

        case .rightMouseDown:
            guard matchesModifier(event.flags, required: config.modifier) else { return .passThrough }
            return beginDrag(at: event.location, isResize: true, bringToFront: config.bringToFrontOnDrag)

        case .leftMouseDragged, .rightMouseDragged:
            lock.lock()
            let active = session
            lock.unlock()
            guard let active = active else { return .passThrough }
            updateDrag(session: active, currentMouse: event.location)
            return .consume

        case .leftMouseUp, .rightMouseUp:
            lock.lock()
            let wasActive = session != nil
            session = nil
            lock.unlock()
            return wasActive ? .consume : .passThrough

        case .flagsChanged:
            lock.lock()
            let isActive = session != nil
            if isActive && !matchesModifier(event.flags, required: config.modifier) {
                session = nil
            }
            lock.unlock()
            return .passThrough

        default:
            return .passThrough
        }
    }

    /// AX calls on our own windows run AppKit in-process, which traps off the main thread.
    private func queue(for pid: pid_t) -> DispatchQueue {
        pid == getpid() ? .main : axQueue
    }

    private func beginDrag(at point: CGPoint, isResize: Bool, bringToFront: Bool) -> EventTapAction {
        guard let hit = AccessibilityHelper.windowElement(at: point),
              let frame = AccessibilityHelper.frame(of: hit.window) else {
            return .passThrough
        }

        // Ignore Desktop / Dock / Finder desktop window
        if let role = AccessibilityHelper.stringAttribute(kAXSubroleAttribute, of: hit.window),
           role == "AXDesktop" {
            return .passThrough
        }

        let mode: DragMode
        if isResize {
            let horiz = (point.x < frame.midX) ? -1 : 1
            let vert = (point.y < frame.midY) ? -1 : 1
            mode = .resize(horizontal: horiz, vertical: vert)
        } else {
            mode = .move
        }

        let newSession = DragSession(
            window: hit.window,
            pid: hit.pid,
            mode: mode,
            startMouse: point,
            startFrame: frame
        )

        lock.lock()
        session = newSession
        lastUpdateTime = 0
        lock.unlock()

        if bringToFront {
            queue(for: hit.pid).async {
                AccessibilityHelper.raise(window: hit.window, pid: hit.pid)
            }
        }

        return .consume
    }

    private func updateDrag(session: DragSession, currentMouse: CGPoint) {
        // Throttle AX writes to ~120Hz so WindowServer stays silky smooth
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        if now - lastUpdateTime < 0.008 {
            lock.unlock()
            return
        }
        lastUpdateTime = now
        lock.unlock()

        let dx = currentMouse.x - session.startMouse.x
        let dy = currentMouse.y - session.startMouse.y

        switch session.mode {
        case .move:
            let newOrigin = CGPoint(x: session.startFrame.origin.x + dx, y: session.startFrame.origin.y + dy)
            queue(for: session.pid).async {
                AccessibilityHelper.setPosition(newOrigin, of: session.window)
            }

        case .resize(let horiz, let vert):
            let minW: CGFloat = 240
            let minH: CGFloat = 140
            var x = session.startFrame.origin.x
            var y = session.startFrame.origin.y
            var w = session.startFrame.size.width
            var h = session.startFrame.size.height

            if horiz > 0 {
                w = max(minW, session.startFrame.size.width + dx)
            } else {
                let candidateW = max(minW, session.startFrame.size.width - dx)
                x = session.startFrame.maxX - candidateW
                w = candidateW
            }

            if vert > 0 {
                h = max(minH, session.startFrame.size.height + dy)
            } else {
                let candidateH = max(minH, session.startFrame.size.height - dy)
                y = session.startFrame.maxY - candidateH
                h = candidateH
            }

            let target = CGRect(x: x, y: y, width: w, height: h)
            queue(for: session.pid).async {
                if horiz < 0 || vert < 0 {
                    AccessibilityHelper.setPosition(target.origin, of: session.window)
                }
                AccessibilityHelper.setSize(target.size, of: session.window)
            }
        }
    }

    private func matchesModifier(_ flags: CGEventFlags, required: DragModifier) -> Bool {
        let relevant: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        let active = flags.intersection(relevant)
        switch required {
        case .cmd:
            return active == .maskCommand
        case .cmdCtrl:
            return active == [.maskCommand, .maskControl]
        case .opt:
            return active == .maskAlternate
        case .cmdOpt:
            return active == [.maskCommand, .maskAlternate]
        }
    }
}
