import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Foundation

struct DisplaySpaceState: Sendable {
    let displayUUID: String
    let currentSpaceID: Int
    let currentIndex: Int
    let spaceIDs: [Int]
}

enum SpaceDirection {
    case next
    case prev
}

final class SpaceManager: @unchecked Sendable {
    static let shared = SpaceManager()

    private typealias CGSMainConnectionIDFn = @convention(c) () -> Int32
    private typealias CGSCopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CGSCopyActiveMenuBarDisplayIDFn = @convention(c) (Int32) -> Unmanaged<CFString>?

    private let mainConnectionIDFn: CGSMainConnectionIDFn?
    private let copyManagedDisplaySpacesFn: CGSCopyManagedDisplaySpacesFn?
    private let copyActiveMenuBarDisplayIDFn: CGSCopyActiveMenuBarDisplayIDFn?
    private let queue = DispatchQueue(label: "dev.phuc.wux-pro.space-manager", qos: .userInteractive)
    /// Space đang được macOS trượt tới (chưa hiện trong CGS "Current Space"); chỉ đọc/ghi trên `queue`.
    private var pendingSpaceID: Int?
    private var pendingDeadline: CFAbsoluteTime = 0

    /// Exact modifier mask matching macOS AppleSymbolicHotKeys 79 & 81 (8650752 = 0x840000 = Control + SecondaryFn).
    private static let spaceSwitchFlags: CGEventFlags = [.maskControl, .maskSecondaryFn]

    private init() {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        if let sym1 = dlsym(rtldDefault, "CGSMainConnectionID") {
            self.mainConnectionIDFn = unsafeBitCast(sym1, to: CGSMainConnectionIDFn.self)
        } else {
            self.mainConnectionIDFn = nil
        }
        if let sym2 = dlsym(rtldDefault, "CGSCopyManagedDisplaySpaces") {
            self.copyManagedDisplaySpacesFn = unsafeBitCast(sym2, to: CGSCopyManagedDisplaySpacesFn.self)
        } else {
            self.copyManagedDisplaySpacesFn = nil
        }
        if let sym3 = dlsym(rtldDefault, "CGSCopyActiveMenuBarDisplayIdentifier") {
            self.copyActiveMenuBarDisplayIDFn = unsafeBitCast(sym3, to: CGSCopyActiveMenuBarDisplayIDFn.self)
        } else {
            self.copyActiveMenuBarDisplayIDFn = nil
        }
    }

    /// Queries the Space list for the active display (the exact display that Dock switches on Ctrl+Left/Right).
    func currentDisplaySpaces() -> DisplaySpaceState? {
        guard let getConn = mainConnectionIDFn,
              let copySpaces = copyManagedDisplaySpacesFn else {
            WuxLogger.shared.error("SpaceManager", "Private CGS symbols unavailable")
            return nil
        }

        let conn = getConn()
        guard let cfArray = copySpaces(conn)?.takeRetainedValue(),
              let displays = cfArray as? [[String: Any]] else {
            return nil
        }

        let targetUUID = activeDisplayUUID(conn: conn) ?? cursorDisplayUUID()
        let selectedDisplay = displays.first { dict in
            if let uuid = dict["Display Identifier"] as? String {
                return uuid == targetUUID
            }
            return false
        } ?? displays.first

        guard let displayDict = selectedDisplay,
              let displayUUID = displayDict["Display Identifier"] as? String,
              let currentSpace = displayDict["Current Space"] as? [String: Any],
              let currentID = currentSpace["ManagedSpaceID"] as? Int,
              let rawSpaces = displayDict["Spaces"] as? [[String: Any]] else {
            return nil
        }

        let ids: [Int] = rawSpaces.compactMap { sp in
            return sp["ManagedSpaceID"] as? Int
        }

        guard let idx = ids.firstIndex(of: currentID), !ids.isEmpty else {
            return nil
        }

        return DisplaySpaceState(
            displayUUID: displayUUID,
            currentSpaceID: currentID,
            currentIndex: idx,
            spaceIDs: ids
        )
    }

    func allDisplaySpaces() -> [DisplaySpaceState] {
        guard let getConn = mainConnectionIDFn,
              let copySpaces = copyManagedDisplaySpacesFn,
              let cfArray = copySpaces(getConn())?.takeRetainedValue(),
              let displays = cfArray as? [[String: Any]] else {
            return []
        }

        return displays.compactMap { displayDict in
            guard let displayUUID = displayDict["Display Identifier"] as? String,
                  let currentSpace = displayDict["Current Space"] as? [String: Any],
                  let currentID = currentSpace["ManagedSpaceID"] as? Int,
                  let rawSpaces = displayDict["Spaces"] as? [[String: Any]] else {
                return nil
            }
            let ids = rawSpaces.compactMap { $0["ManagedSpaceID"] as? Int }
            guard let idx = ids.firstIndex(of: currentID) else { return nil }
            return DisplaySpaceState(displayUUID: displayUUID, currentSpaceID: currentID, currentIndex: idx, spaceIDs: ids)
        }
    }

    /// Cyclically switches spaces (wraps from last -> first and first -> last).
    func cycle(_ direction: SpaceDirection) {
        let delayMs = ConfigStore.shared.snapshot.spaceManager.wrapStepDelayMs
        queue.async {
            guard let state = self.currentDisplaySpaces() else { return }
            let count = state.spaceIDs.count
            guard count > 1 else {
                WuxLogger.shared.info("SpaceManager", "Only 1 space on display \(state.displayUUID); nothing to cycle")
                return
            }

            let baseIndex = self.logicalBaseIndex(state)
            let targetIndex: Int
            switch direction {
            case .next:
                targetIndex = (baseIndex + 1) % count
            case .prev:
                targetIndex = (baseIndex - 1 + count) % count
            }

            self.step(state: state, from: baseIndex, to: targetIndex, delayMs: delayMs)
            WuxLogger.shared.info("SpaceManager", "Cycle \(direction == .next ? "next" : "prev") on \(state.displayUUID): index \(baseIndex) -> \(targetIndex)")
        }
    }

    /// Jumps straight to the Nth Space (0-based) of the cursor's display. Returns false when that Space does not exist.
    func switchTo(index: Int) -> Bool {
        guard let state = currentDisplaySpaces(), index >= 0, index < state.spaceIDs.count else { return false }
        let delayMs = ConfigStore.shared.snapshot.spaceManager.wrapStepDelayMs
        queue.async {
            let baseIndex = self.logicalBaseIndex(state)
            guard baseIndex != index else { return }
            self.step(state: state, from: baseIndex, to: index, delayMs: delayMs)
            WuxLogger.shared.info("SpaceManager", "Switch to Space \(index + 1) on \(state.displayUUID): index \(baseIndex) -> \(index)")
        }
        return true
    }

    private func step(state: DisplaySpaceState, from baseIndex: Int, to targetIndex: Int, delayMs: Int) {
        let delta = targetIndex - baseIndex
        let steps = abs(delta)
        let keyCode = CGKeyCode(delta > 0 ? kVK_RightArrow : kVK_LeftArrow)
        pendingSpaceID = state.spaceIDs[targetIndex]
        pendingDeadline = CFAbsoluteTimeGetCurrent() + 1.2 + Double(steps * max(35, delayMs)) / 1000

        for step in 0..<steps {
            // Post to .cghidEventTap with WUX_SYNTHETIC_MARKER + .privateState + 18ms pulse:
            // WuxPro's own .cghidEventTap passes WUX_SYNTHETIC_MARKER straight through to AppleSymbolicHotKeys,
            // while physical Ctrl+Left/Right (without marker) gets intercepted and remapped to Option+Left/Right!
            EventTapManager.postSyntheticKeyPress(
                keyCode: keyCode,
                flags: Self.spaceSwitchFlags,
                tapLocation: .cghidEventTap,
                holdMicroseconds: 18_000
            )
            if step + 1 < steps {
                usleep(useconds_t(max(35, delayMs) * 1000))
            }
        }
    }

    /// Đích đang trượt tới nếu còn trong hạn (để nhấn liên tiếp đi tiếp từ đó), không thì dùng space hiện tại.
    private func logicalBaseIndex(_ state: DisplaySpaceState) -> Int {
        if pendingSpaceID == state.currentSpaceID {
            pendingSpaceID = nil
        }
        guard let pending = pendingSpaceID,
              CFAbsoluteTimeGetCurrent() < pendingDeadline,
              let idx = state.spaceIDs.firstIndex(of: pending) else {
            pendingSpaceID = nil
            return state.currentIndex
        }
        return idx
    }

    func switchAdjacent(_ direction: SpaceDirection) {
        let keyCode = CGKeyCode(direction == .next ? kVK_RightArrow : kVK_LeftArrow)
        queue.async {
            EventTapManager.postSyntheticKeyPress(
                keyCode: keyCode,
                flags: Self.spaceSwitchFlags,
                tapLocation: .cghidEventTap,
                holdMicroseconds: 18_000
            )
        }
    }

    func triggerMissionControl() {
        queue.async {
            EventTapManager.postSyntheticKeyPress(
                keyCode: CGKeyCode(kVK_UpArrow),
                flags: Self.spaceSwitchFlags,
                tapLocation: .cghidEventTap,
                holdMicroseconds: 18_000
            )
        }
    }

    func triggerShowDesktop() {
        queue.async {
            EventTapManager.postSyntheticKeyPress(
                keyCode: CGKeyCode(kVK_F11),
                flags: [],
                tapLocation: .cghidEventTap,
                holdMicroseconds: 18_000
            )
        }
    }

    private func activeDisplayUUID(conn: Int32) -> String? {
        guard let fn = copyActiveMenuBarDisplayIDFn,
              let cfStr = fn(conn)?.takeRetainedValue() else {
            return nil
        }
        let str = cfStr as String
        return str.isEmpty ? nil : str
    }

    private func cursorDisplayUUID() -> String {
        var displayID = CGMainDisplayID()
        if let evt = CGEvent(source: nil) {
            let pt = evt.location
            var hit: CGDirectDisplayID = 0
            var count: UInt32 = 0
            if CGGetDisplaysWithPoint(pt, 1, &hit, &count) == .success && count > 0 {
                displayID = hit
            }
        }
        guard let uuidRef = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
              let str = CFUUIDCreateString(kCFAllocatorDefault, uuidRef) as String? else {
            return "Main"
        }
        return str
    }
}
