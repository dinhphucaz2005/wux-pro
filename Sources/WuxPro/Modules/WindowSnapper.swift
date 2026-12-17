import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

enum SnapPosition: String {
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case maximize
    case center
    case restore
}

final class WindowSnapper: @unchecked Sendable {
    static let shared = WindowSnapper()

    private let lock = NSLock()
    private var savedFrames: [CGWindowID: CGRect] = [:]
    private let queue = DispatchQueue(label: "dev.phuc.wux-pro.snapper", qos: .userInteractive)

    private init() {}

    func snapFocusedWindow(to position: SnapPosition) {
        let gap = CGFloat(ConfigStore.shared.snapshot.windowDrag.snapGapPx)
        queue.async {
            guard let (window, pid) = AccessibilityHelper.focusedWindow(),
                  let currentFrame = AccessibilityHelper.frame(of: window) else {
                return
            }

            let centerPt = CGPoint(x: currentFrame.midX, y: currentFrame.midY)
            guard let screen = AccessibilityHelper.screenContaining(axPoint: centerPt) else { return }
            let area = AccessibilityHelper.axVisibleFrame(for: screen).insetBy(dx: gap, dy: gap)

            let wid = AccessibilityHelper.windowID(of: window)

            if position == .restore {
                if let wid = wid, let prev = self.popSavedFrame(for: wid) {
                    AccessibilityHelper.setFrame(prev, of: window, pid: pid)
                    WuxLogger.shared.info("Snap", "Restored window frame")
                }
                return
            }

            let target: CGRect
            switch position {
            case .leftHalf:
                target = CGRect(x: area.minX, y: area.minY, width: (area.width - gap) / 2, height: area.height)
            case .rightHalf:
                let w = (area.width - gap) / 2
                target = CGRect(x: area.minX + w + gap, y: area.minY, width: w, height: area.height)
            case .topHalf:
                target = CGRect(x: area.minX, y: area.minY, width: area.width, height: (area.height - gap) / 2)
            case .bottomHalf:
                let h = (area.height - gap) / 2
                target = CGRect(x: area.minX, y: area.minY + h + gap, width: area.width, height: h)
            case .maximize:
                // Toggle back to saved frame if already maximized
                if let wid = wid, Self.approximatelyEqual(currentFrame, area), let prev = self.popSavedFrame(for: wid) {
                    AccessibilityHelper.setFrame(prev, of: window, pid: pid)
                    WuxLogger.shared.info("Snap", "Unmaximized window to previous frame")
                    return
                }
                target = area
            case .center:
                let w = min(area.width * 0.72, max(currentFrame.width, 960))
                let h = min(area.height * 0.80, max(currentFrame.height, 680))
                target = CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
            case .restore:
                return
            }

            if let wid = wid {
                self.saveFrameIfNeeded(currentFrame, for: wid)
            }

            AccessibilityHelper.setFrame(target, of: window, pid: pid)
            WuxLogger.shared.info("Snap", "Snapped window -> \(position.rawValue)")
        }
    }

    private func saveFrameIfNeeded(_ frame: CGRect, for wid: CGWindowID) {
        lock.lock()
        if savedFrames[wid] == nil {
            savedFrames[wid] = frame
        }
        lock.unlock()
    }

    private func popSavedFrame(for wid: CGWindowID) -> CGRect? {
        lock.lock()
        defer { lock.unlock() }
        return savedFrames.removeValue(forKey: wid)
    }

    private static func approximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 16) -> Bool {
        abs(a.minX - b.minX) <= tolerance &&
        abs(a.minY - b.minY) <= tolerance &&
        abs(a.width - b.width) <= tolerance &&
        abs(a.height - b.height) <= tolerance
    }
}
