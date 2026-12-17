import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Foundation
import IOKit.hidsystem

final class KeymapManager: @unchecked Sendable {
    static let shared = KeymapManager()

    private struct RemappedKeyRecord {
        let keyCode: CGKeyCode
        let flags: CGEventFlags
    }

    /// Keys remapped from Ctrl+<key> -> Cmd+<key> outside Terminal apps.
    /// NOTE: Intentionally excludes kVK_Tab so Ctrl+Tab / Ctrl+Shift+Tab switch tabs natively on macOS!
    /// NOTE: Ctrl+Y (without Shift) is handled earlier as Cmd+Shift+Z (Redo), while Ctrl+Shift+Y maps here -> Cmd+Shift+Y.
    static let ctrlToCmdKeys: Set<CGKeyCode> = [
        CGKeyCode(kVK_ANSI_A), CGKeyCode(kVK_ANSI_B), CGKeyCode(kVK_ANSI_C), CGKeyCode(kVK_ANSI_D),
        CGKeyCode(kVK_ANSI_E), CGKeyCode(kVK_ANSI_F), CGKeyCode(kVK_ANSI_G), CGKeyCode(kVK_ANSI_H),
        CGKeyCode(kVK_ANSI_I), CGKeyCode(kVK_ANSI_J), CGKeyCode(kVK_ANSI_K), CGKeyCode(kVK_ANSI_L),
        CGKeyCode(kVK_ANSI_M), CGKeyCode(kVK_ANSI_N), CGKeyCode(kVK_ANSI_O), CGKeyCode(kVK_ANSI_P),
        CGKeyCode(kVK_ANSI_Q), CGKeyCode(kVK_ANSI_R), CGKeyCode(kVK_ANSI_S), CGKeyCode(kVK_ANSI_T),
        CGKeyCode(kVK_ANSI_U), CGKeyCode(kVK_ANSI_V), CGKeyCode(kVK_ANSI_W), CGKeyCode(kVK_ANSI_X),
        CGKeyCode(kVK_ANSI_Y), CGKeyCode(kVK_ANSI_Z),
        CGKeyCode(kVK_ANSI_0), CGKeyCode(kVK_ANSI_1), CGKeyCode(kVK_ANSI_2), CGKeyCode(kVK_ANSI_3),
        CGKeyCode(kVK_ANSI_4), CGKeyCode(kVK_ANSI_5), CGKeyCode(kVK_ANSI_6), CGKeyCode(kVK_ANSI_7),
        CGKeyCode(kVK_ANSI_8), CGKeyCode(kVK_ANSI_9),
        CGKeyCode(kVK_ANSI_LeftBracket), CGKeyCode(kVK_ANSI_RightBracket),
        CGKeyCode(kVK_ANSI_Minus), CGKeyCode(kVK_ANSI_Equal),
        CGKeyCode(kVK_ANSI_Slash), CGKeyCode(kVK_ANSI_Backslash),
        CGKeyCode(kVK_ANSI_Comma), CGKeyCode(kVK_ANSI_Period),
        CGKeyCode(kVK_ANSI_Semicolon), CGKeyCode(kVK_ANSI_Quote), CGKeyCode(kVK_ANSI_Grave),
        CGKeyCode(kVK_Return), CGKeyCode(kVK_ANSI_KeypadEnter),
        CGKeyCode(kVK_ANSI_KeypadPlus), CGKeyCode(kVK_ANSI_KeypadMinus), CGKeyCode(kVK_ANSI_Keypad0)
    ]

    private static let spaceNumberKeys: [CGKeyCode: Int] = [
        CGKeyCode(kVK_ANSI_1): 0, CGKeyCode(kVK_ANSI_2): 1, CGKeyCode(kVK_ANSI_3): 2,
        CGKeyCode(kVK_ANSI_4): 3, CGKeyCode(kVK_ANSI_5): 4, CGKeyCode(kVK_ANSI_6): 5,
        CGKeyCode(kVK_ANSI_7): 6, CGKeyCode(kVK_ANSI_8): 7, CGKeyCode(kVK_ANSI_9): 8
    ]

    private static let browserBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.apple.Safari",
        "org.mozilla.firefox",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",
        "app.zen-browser.zen"
    ]

    private static let navBackForwardBundleIDs: Set<String> = browserBundleIDs.union([
        "com.apple.finder",
        "io.github.soyeb-jim285.HyprFM"
    ])

    private let lock = NSLock()
    /// Tracks keyCodes consumed on keyDown so matching keyUp is also cleanly swallowed.
    private var consumedKeyDowns = Set<CGKeyCode>()
    /// Tracks physical keyCodes remapped on keyDown so keyUp matches even if modifiers were released first.
    private var remappedKeyDowns: [CGKeyCode: RemappedKeyRecord] = [:]
    private let shellQueue = DispatchQueue(label: "dev.phuc.wux-pro.shell", qos: .userInitiated)

    private init() {}

    func resetHeldState() {
        lock.lock()
        consumedKeyDowns.removeAll()
        remappedKeyDowns.removeAll()
        lock.unlock()
    }

    func handle(
        type: CGEventType,
        event: CGEvent,
        keymap: KeymapConfig,
        spaces: SpaceManagerConfig,
        drag: WindowDragConfig
    ) -> EventTapAction {
        // 1. Ctrl + Left Click -> Cmd + Left Click (outside Terminal)
        if type == .leftMouseDown || type == .leftMouseUp || type == .leftMouseDragged {
            guard keymap.enabled && keymap.ctrlClickToCmdClick else { return .passThrough }
            let mods = cleanModifiers(event.flags)
            if mods.contains(.maskControl) && !mods.contains(.maskCommand) && !mods.contains(.maskAlternate) {
                if !FrontmostAppTracker.shared.isTerminal(config: keymap) {
                    event.flags = rebuildFlags(
                        from: event.flags,
                        base: .maskCommand,
                        preserveShift: true,
                        includeNonCoalesced: false
                    )
                    return .passThrough
                }
            }
            return .passThrough
        }

        guard type == .keyDown || type == .keyUp else { return .passThrough }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let isKeyDown = (type == .keyDown)
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let mods = cleanModifiers(event.flags)

        // Pair keyUp with any consumed or remapped keyDown regardless of modifier release order or app switch.
        if !isKeyDown {
            lock.lock()
            let wasConsumed = consumedKeyDowns.remove(keyCode) != nil
            let remappedRecord = remappedKeyDowns.removeValue(forKey: keyCode)
            lock.unlock()
            if wasConsumed {
                return .consume
            }
            if let rec = remappedRecord,
               let remapped = EventTapManager.makeRemappedKeyEvent(from: event, keyCode: rec.keyCode, flags: rec.flags) {
                return .replace(remapped)
            }
        }

        // 2. Space Manager shortcuts (Win+Tab, Win+Shift+Tab, Win+Left/Right, Win+1..9, Win+Up)
        if spaces.enabled {
            if spaces.winTabCycleSpaces && keyCode == CGKeyCode(kVK_Tab) {
                if mods == .maskCommand {
                    if isKeyDown && !isAutoRepeat {
                        markConsumed(keyCode)
                        SpaceManager.shared.cycle(.next)
                    }
                    return .consume
                }
                if mods == [.maskCommand, .maskShift] {
                    if isKeyDown && !isAutoRepeat {
                        markConsumed(keyCode)
                        SpaceManager.shared.cycle(.prev)
                    }
                    return .consume
                }
            }

            if spaces.winArrowsSwitchSpaces {
                if mods == .maskCommand && keyCode == CGKeyCode(kVK_LeftArrow) {
                    if isKeyDown && !isAutoRepeat {
                        markConsumed(keyCode)
                        SpaceManager.shared.switchAdjacent(.prev)
                    }
                    return .consume
                }
                if mods == .maskCommand && keyCode == CGKeyCode(kVK_RightArrow) {
                    if isKeyDown && !isAutoRepeat {
                        markConsumed(keyCode)
                        SpaceManager.shared.switchAdjacent(.next)
                    }
                    return .consume
                }
            }

            if spaces.winNumberSwitchSpaces && mods == .maskCommand, let index = Self.spaceNumberKeys[keyCode] {
                if isKeyDown && isAutoRepeat {
                    lock.lock()
                    let held = consumedKeyDowns.contains(keyCode)
                    lock.unlock()
                    return held ? .consume : .passThrough
                }
                if isKeyDown && SpaceManager.shared.switchTo(index: index) {
                    markConsumed(keyCode)
                    return .consume
                }
                return .passThrough
            }

            if spaces.winUpMissionControl && mods == .maskCommand && keyCode == CGKeyCode(kVK_UpArrow) {
                if isKeyDown && !isAutoRepeat {
                    markConsumed(keyCode)
                    SpaceManager.shared.triggerMissionControl()
                }
                return .consume
            }
        }

        // 3. Window Snap shortcuts:
        //    - Always available on Win+Alt+Arrow / Win+Alt+Return / Win+Alt+C
        //    - Also on Win+Arrow when winArrowsSwitchSpaces is disabled!
        if drag.snapShortcutsEnabled {
            let snapWithWinOpt = (mods == [.maskCommand, .maskAlternate])
            let snapWithWinOnly = (!spaces.winArrowsSwitchSpaces && mods == .maskCommand)
            if snapWithWinOpt || snapWithWinOnly {
                var targetSnap: SnapPosition?
                switch Int(keyCode) {
                case kVK_LeftArrow: targetSnap = .leftHalf
                case kVK_RightArrow: targetSnap = .rightHalf
                case kVK_UpArrow where snapWithWinOpt || !spaces.winUpMissionControl: targetSnap = .maximize
                case kVK_DownArrow: targetSnap = .restore
                case kVK_Return where snapWithWinOpt: targetSnap = .maximize
                case kVK_ANSI_C where snapWithWinOpt: targetSnap = .center
                default: break
                }
                if let snap = targetSnap {
                    if isKeyDown && !isAutoRepeat {
                        markConsumed(keyCode)
                        WindowSnapper.shared.snapFocusedWindow(to: snap)
                    }
                    return .consume
                }
            }
        }

        if mods == [.maskCommand, .maskShift] && keyCode == CGKeyCode(kVK_Return) && ConfigStore.shared.snapshot.dropdown.enabled {
            if isKeyDown && !isAutoRepeat {
                markConsumed(keyCode)
                DropdownTerminal.shared.toggle()
            }
            return .consume
        }

        guard keymap.enabled else { return .passThrough }

        // 4. Global System Shortcuts (Alt+F4, Win+E, Win+D, Win+L, Win+Shift+S, PrintScreen, Ctrl+Shift+Esc)
        if keymap.altF4Behavior != .disabled && mods == .maskAlternate && keyCode == CGKeyCode(kVK_F4) {
            if isKeyDown && isAutoRepeat {
                return .consume
            }
            let targetKey = CGKeyCode(keymap.altF4Behavior == .quit ? kVK_ANSI_Q : kVK_ANSI_W)
            let newFlags = rebuildFlags(from: event.flags, base: .maskCommand, preserveShift: false)
            return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: targetKey, flags: newFlags)
        }

        if keymap.winEEnabled && mods == .maskCommand && keyCode == CGKeyCode(kVK_ANSI_E) {
            if isKeyDown && !isAutoRepeat {
                markConsumed(keyCode)
                runShell(keymap.winECommand)
            }
            return .consume
        }

        if keymap.winDBehavior != .disabled && mods == .maskCommand && keyCode == CGKeyCode(kVK_ANSI_D) {
            if isKeyDown && !isAutoRepeat {
                markConsumed(keyCode)
                switch keymap.winDBehavior {
                case .raycast:
                    runShell("open -a '/Applications/Raycast.app'")
                case .showDesktop:
                    SpaceManager.shared.triggerShowDesktop()
                case .customCommand:
                    runShell(keymap.winDCustomCommand)
                case .disabled:
                    break
                }
            }
            return .consume
        }

        if keymap.winLLockScreen && mods == .maskCommand && keyCode == CGKeyCode(kVK_ANSI_L) {
            if isKeyDown && !isAutoRepeat {
                markConsumed(keyCode)
                lockScreen()
            }
            return .consume
        }

        if keymap.winShiftSBehavior != .disabled && mods == [.maskCommand, .maskShift] && keyCode == CGKeyCode(kVK_ANSI_S) {
            if isKeyDown && !isAutoRepeat {
                markConsumed(keyCode)
                switch keymap.winShiftSBehavior {
                case .toolbar:
                    EventTapManager.postSyntheticKeyPressAsync(keyCode: CGKeyCode(kVK_ANSI_5), flags: [.maskCommand, .maskShift])
                case .clipboardArea:
                    EventTapManager.postSyntheticKeyPressAsync(keyCode: CGKeyCode(kVK_ANSI_4), flags: [.maskCommand, .maskControl, .maskShift])
                case .selection:
                    EventTapManager.postSyntheticKeyPressAsync(keyCode: CGKeyCode(kVK_ANSI_4), flags: [.maskCommand, .maskShift])
                case .disabled:
                    break
                }
                WuxLogger.shared.info("Keymap", "Win+Shift+S -> Screenshot/Recording (\(keymap.winShiftSBehavior.rawValue))")
            }
            return .consume
        }

        if keymap.printScreenScreenshot && mods.isEmpty && keyCode == CGKeyCode(kVK_F13) {
            if isKeyDown && !isAutoRepeat {
                markConsumed(keyCode)
                EventTapManager.postSyntheticKeyPressAsync(keyCode: CGKeyCode(kVK_ANSI_4), flags: [.maskCommand, .maskShift])
            }
            return .consume
        }

        // Ctrl + Shift + Esc -> Activity Monitor (Windows Task Manager)
        if mods == [.maskControl, .maskShift] && keyCode == CGKeyCode(kVK_Escape) {
            if isKeyDown && !isAutoRepeat {
                markConsumed(keyCode)
                runShell("open -a 'Activity Monitor'")
                WuxLogger.shared.info("Keymap", "Ctrl+Shift+Esc -> Activity Monitor")
            }
            return .consume
        }

        // 5. App-aware remapping (Terminal vs Finder vs General Non-Terminal)
        let currentBundleID = FrontmostAppTracker.shared.bundleID
        let isTerminal = keymap.terminalBundleIDs.contains(currentBundleID)

        if isTerminal {
            if keymap.terminalCtrlShiftCV && mods == [.maskControl, .maskShift] {
                if keyCode == CGKeyCode(kVK_ANSI_C) || keyCode == CGKeyCode(kVK_ANSI_V) {
                    let newFlags = rebuildFlags(from: event.flags, base: .maskCommand, preserveShift: false)
                    return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: keyCode, flags: newFlags)
                }
            }
            // Prevent macOS AppleSymbolicHotKeys (Ctrl+Left/Right -> Switch Space) from hijacking word-jump in terminals
            if keymap.wordNavCtrlArrows &&
               mods.contains(.maskControl) && !mods.contains(.maskCommand) && !mods.contains(.maskAlternate) {
                if keyCode == CGKeyCode(kVK_LeftArrow) || keyCode == CGKeyCode(kVK_RightArrow) {
                    let newFlags = rebuildFlags(from: event.flags, base: .maskAlternate, preserveShift: true, preserveNavBits: true)
                    return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: keyCode, flags: newFlags)
                }
            }
            return .passThrough
        }

        // Windows Finder UX: F2 -> Rename (Return), ForwardDelete -> Move to Trash (Cmd+Backspace), Alt+Enter -> Get Info (Cmd+I)
        if currentBundleID == "com.apple.finder" {
            if mods.isEmpty && keyCode == CGKeyCode(kVK_F2) {
                let newFlags = rebuildFlags(from: event.flags, base: [], preserveShift: false)
                return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: CGKeyCode(kVK_Return), flags: newFlags)
            }
            if mods.isEmpty && keyCode == CGKeyCode(kVK_ForwardDelete) {
                let newFlags = rebuildFlags(from: event.flags, base: .maskCommand, preserveShift: false)
                return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: CGKeyCode(kVK_Delete), flags: newFlags)
            }
            if mods == .maskAlternate && keyCode == CGKeyCode(kVK_Return) {
                let newFlags = rebuildFlags(from: event.flags, base: .maskCommand, preserveShift: false)
                return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: CGKeyCode(kVK_ANSI_I), flags: newFlags)
            }
        }

        // Windows Browser UX: F5 -> Reload (Cmd+R), Ctrl+F5 / Shift+F5 -> Hard Reload (Cmd+Shift+R)
        if Self.browserBundleIDs.contains(currentBundleID) && keyCode == CGKeyCode(kVK_F5) {
            if mods.isEmpty {
                let newFlags = rebuildFlags(from: event.flags, base: .maskCommand, preserveShift: false)
                return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: CGKeyCode(kVK_ANSI_R), flags: newFlags)
            }
            if mods == .maskControl || mods == .maskShift {
                let newFlags = rebuildFlags(from: event.flags, base: [.maskCommand, .maskShift], preserveShift: false)
                return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: CGKeyCode(kVK_ANSI_R), flags: newFlags)
            }
        }

        // Windows Browser & File Manager UX: Alt+Left -> Back (Cmd+[), Alt+Right -> Forward (Cmd+])
        if Self.navBackForwardBundleIDs.contains(currentBundleID) && mods == .maskAlternate {
            if keyCode == CGKeyCode(kVK_LeftArrow) {
                let newFlags = rebuildFlags(from: event.flags, base: .maskCommand, preserveShift: false)
                return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: CGKeyCode(kVK_ANSI_LeftBracket), flags: newFlags)
            }
            if keyCode == CGKeyCode(kVK_RightArrow) {
                let newFlags = rebuildFlags(from: event.flags, base: .maskCommand, preserveShift: false)
                return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: CGKeyCode(kVK_ANSI_RightBracket), flags: newFlags)
            }
        }

        // Windows Close Tab: Ctrl+F4 -> Cmd+W
        if mods == .maskControl && keyCode == CGKeyCode(kVK_F4) {
            let newFlags = rebuildFlags(from: event.flags, base: .maskCommand, preserveShift: false)
            return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: CGKeyCode(kVK_ANSI_W), flags: newFlags)
        }

        // Windows Redo: Ctrl+Y -> Cmd+Shift+Z (outside Terminal); Ctrl+Shift+Y falls through to ctrlToCmdKeys
        if keymap.ctrlToCmdOutsideTerminal && mods == .maskControl && keyCode == CGKeyCode(kVK_ANSI_Y) {
            let newFlags = rebuildFlags(from: event.flags, base: [.maskCommand, .maskShift], preserveShift: false)
            return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: CGKeyCode(kVK_ANSI_Z), flags: newFlags)
        }

        // 6. Outside Terminal: Home / End & Ctrl + Home / End (preserving Shift for selection!)
        if keymap.homeEndLineNav && (keyCode == CGKeyCode(kVK_Home) || keyCode == CGKeyCode(kVK_End)) {
            if !mods.contains(.maskCommand) && !mods.contains(.maskAlternate) {
                let newFlags = rebuildFlags(from: event.flags, base: .maskCommand, preserveShift: true, preserveNavBits: true)
                let mappedKey: CGKeyCode
                if mods.contains(.maskControl) {
                    mappedKey = CGKeyCode(keyCode == CGKeyCode(kVK_Home) ? kVK_UpArrow : kVK_DownArrow)
                } else {
                    mappedKey = CGKeyCode(keyCode == CGKeyCode(kVK_Home) ? kVK_LeftArrow : kVK_RightArrow)
                }
                return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: mappedKey, flags: newFlags)
            }
        }

        // 7. Outside Terminal: Word Nav & Delete (Ctrl + Left/Right/Backspace/ForwardDelete -> Option + ...)
        if keymap.wordNavCtrlArrows && mods.contains(.maskControl) && !mods.contains(.maskCommand) && !mods.contains(.maskAlternate) {
            if keyCode == CGKeyCode(kVK_LeftArrow) ||
               keyCode == CGKeyCode(kVK_RightArrow) ||
               keyCode == CGKeyCode(kVK_Delete) ||
               keyCode == CGKeyCode(kVK_ForwardDelete) {
                let isArrow = (keyCode == CGKeyCode(kVK_LeftArrow) || keyCode == CGKeyCode(kVK_RightArrow))
                let newFlags = rebuildFlags(from: event.flags, base: .maskAlternate, preserveShift: true, preserveNavBits: isArrow)
                return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: keyCode, flags: newFlags)
            }
        }

        // 8. Outside Terminal: Ctrl + <keys> -> Cmd + <keys> (preserving Shift!)
        if keymap.ctrlToCmdOutsideTerminal && mods.contains(.maskControl) && !mods.contains(.maskCommand) && !mods.contains(.maskAlternate) {
            if Self.ctrlToCmdKeys.contains(keyCode) {
                let newFlags = rebuildFlags(from: event.flags, base: .maskCommand, preserveShift: true)
                return remapEvent(from: event, rawKeyCode: keyCode, isKeyDown: isKeyDown, targetKeyCode: keyCode, flags: newFlags)
            }
        }

        return .passThrough
    }

    private func remapEvent(
        from original: CGEvent,
        rawKeyCode: CGKeyCode,
        isKeyDown: Bool,
        targetKeyCode: CGKeyCode,
        flags: CGEventFlags
    ) -> EventTapAction {
        guard let remapped = EventTapManager.makeRemappedKeyEvent(from: original, keyCode: targetKeyCode, flags: flags) else {
            return .passThrough
        }
        if isKeyDown {
            lock.lock()
            remappedKeyDowns[rawKeyCode] = RemappedKeyRecord(keyCode: targetKeyCode, flags: flags)
            lock.unlock()
        }
        return .replace(remapped)
    }

    private func cleanModifiers(_ flags: CGEventFlags) -> CGEventFlags {
        flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
    }

    /// Rebuilds clean CGEventFlags without stale device-dependent Control bits while matching physical Apple modifier masks.
    private func rebuildFlags(
        from original: CGEventFlags,
        base: CGEventFlags,
        preserveShift: Bool,
        preserveNavBits: Bool = false,
        includeNonCoalesced: Bool = true
    ) -> CGEventFlags {
        var result = base
        if preserveShift && original.contains(.maskShift) {
            result.insert(.maskShift)
        }
        if original.contains(.maskAlphaShift) {
            result.insert(.maskAlphaShift)
        }
        if result.contains(.maskCommand) {
            result.insert(CGEventFlags(rawValue: UInt64(NX_DEVICELCMDKEYMASK)))
        }
        if result.contains(.maskAlternate) {
            result.insert(CGEventFlags(rawValue: UInt64(NX_DEVICELALTKEYMASK)))
        }
        if result.contains(.maskShift) {
            result.insert(CGEventFlags(rawValue: UInt64(NX_DEVICELSHIFTKEYMASK)))
        }
        if includeNonCoalesced {
            result.insert(.maskNonCoalesced)
        }
        if preserveNavBits {
            if original.contains(.maskNumericPad) { result.insert(.maskNumericPad) }
            if original.contains(.maskSecondaryFn) { result.insert(.maskSecondaryFn) }
        }
        return result
    }

    private func markConsumed(_ keyCode: CGKeyCode) {
        lock.lock()
        consumedKeyDowns.insert(keyCode)
        lock.unlock()
    }

    private func runShell(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        shellQueue.async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-c", trimmed]
            do {
                try proc.run()
            } catch {
                WuxLogger.shared.error("Keymap", "Shell command failed: \(error.localizedDescription)")
            }
        }
    }

    static func resolveSACLockScreenImmediate() -> (@convention(c) () -> Void)? {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let sym = dlsym(handle, "SACLockScreenImmediate") else {
            return nil
        }
        return unsafeBitCast(sym, to: (@convention(c) () -> Void).self)
    }

    private func lockScreen() {
        WuxLogger.shared.info("Keymap", "Win+L triggered — locking screen")
        // Delay 150ms so physical key-up doesn't immediately wake the lock screen, then call on Main thread.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            if let lockFn = Self.resolveSACLockScreenImmediate() {
                lockFn()
                WuxLogger.shared.info("Keymap", "Locked screen via SACLockScreenImmediate")
            } else {
                EventTapManager.postSyntheticKeyPress(keyCode: CGKeyCode(kVK_ANSI_Q), flags: [.maskCommand, .maskControl])
                WuxLogger.shared.warn("Keymap", "SACLockScreenImmediate unavailable — fell back to Cmd+Ctrl+Q")
            }
        }
    }
}
