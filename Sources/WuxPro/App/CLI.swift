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
