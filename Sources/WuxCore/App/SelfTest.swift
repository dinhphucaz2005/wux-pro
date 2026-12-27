import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

func runSelfTest() -> Int32 {
    var failures = 0
    func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        if condition {
            print("[PASS] \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        } else {
            print("[FAIL] \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            failures += 1
        }
    }

    // 1. Config JSON round-trip
    let original = WuxConfig()
    if let data = try? JSONEncoder().encode(original),
       let decoded = try? JSONDecoder().decode(WuxConfig.self, from: data) {
        check("Config JSON round-trip", decoded == original, "\(data.count) bytes")
    } else {
        check("Config JSON round-trip", false, "encode/decode failed")
    }

    // 2. Keymap coverage checks (excludes kVK_Tab so Ctrl+Tab switches tabs natively)
    check("Keymap Ctrl->Cmd table", !KeymapManager.ctrlToCmdKeys.contains(CGKeyCode(kVK_Tab)) && KeymapManager.ctrlToCmdKeys.contains(CGKeyCode(kVK_ANSI_A)), "\(KeymapManager.ctrlToCmdKeys.count) keys, Tab excluded")

    // 3. Synthetic key remapping logic (offline CGEvent transform)
    if let src = CGEventSource(stateID: .privateState),
       let ctrlC = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true) {
        ctrlC.flags = .maskControl
        let cfg = WuxConfig()
        // Test outside terminal: if frontmost happens to be a terminal, override terminal list to empty for deterministic test
        var nonTermKeymap = cfg.keymap
        nonTermKeymap.terminalBundleIDs = []
        let action = KeymapManager.shared.handle(
            type: .keyDown,
            event: ctrlC,
            keymap: nonTermKeymap,
            spaces: cfg.spaceManager,
            drag: cfg.windowDrag
        )
        if case .replace(let out) = action {
            let hasCmd = out.flags.contains(.maskCommand) && !out.flags.contains(.maskControl)
            let tagged = out.getIntegerValueField(.eventSourceUserData) == WUX_SYNTHETIC_MARKER
            check("Keymap Ctrl+C -> Cmd+C (non-terminal)", hasCmd && tagged, "flags=\(out.flags.rawValue) marker=ok")
        } else {
            check("Keymap Ctrl+C -> Cmd+C (non-terminal)", false, "expected .replace")
        }

        if let ctrlA = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_A), keyDown: true) {
            ctrlA.flags = .maskControl
            let selAct = KeymapManager.shared.handle(
                type: .keyDown,
                event: ctrlA,
                keymap: nonTermKeymap,
                spaces: cfg.spaceManager,
                drag: cfg.windowDrag
            )
            if case .replace(let out) = selAct {
                let kc = CGKeyCode(out.getIntegerValueField(.keyboardEventKeycode))
                let ok = kc == CGKeyCode(kVK_ANSI_A) && out.flags.contains(.maskCommand) && !out.flags.contains(.maskControl)
                check("Keymap Ctrl+A -> Cmd+A (select all, non-terminal)", ok, "keycode=\(kc) flags=\(out.flags.rawValue)")
            } else {
                check("Keymap Ctrl+A -> Cmd+A (select all, non-terminal)", false, "expected .replace")
            }
        }

        // Test Home -> Cmd+Left
        if let homeEvt = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Home), keyDown: true) {
            homeEvt.flags = .maskShift
            let homeAct = KeymapManager.shared.handle(
                type: .keyDown,
                event: homeEvt,
                keymap: nonTermKeymap,
                spaces: cfg.spaceManager,
                drag: cfg.windowDrag
            )
            if case .replace(let out) = homeAct {
                let kc = CGKeyCode(out.getIntegerValueField(.keyboardEventKeycode))
                let ok = kc == CGKeyCode(kVK_LeftArrow) && out.flags.contains(.maskCommand) && out.flags.contains(.maskShift)
                check("Keymap Shift+Home -> Cmd+Shift+Left", ok, "keycode=\(kc)")
            } else {
                check("Keymap Shift+Home -> Cmd+Shift+Left", false, "expected .replace")
            }
        }

        // Test Win+Shift+S -> matches Screenshot/Recording shortcut cleanly (use autorepeat=1 so test doesn't pop UI)
        if let snipEvt = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_S), keyDown: true) {
            snipEvt.flags = [.maskCommand, .maskShift]
            snipEvt.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
            var snipKeymap = nonTermKeymap
            snipKeymap.winShiftSBehavior = .toolbar
            let snipAct = KeymapManager.shared.handle(
                type: .keyDown,
                event: snipEvt,
                keymap: snipKeymap,
                spaces: cfg.spaceManager,
                drag: cfg.windowDrag
            )
            if case .consume = snipAct {
                check("Keymap Win+Shift+S -> Screenshot/Recording", true, "toolbar (Cmd+Shift+5)")
            } else {
                check("Keymap Win+Shift+S -> Screenshot/Recording", false, "expected .consume")
            }
        }

        // Test Win+L -> Lock Screen consumption & SACLockScreenImmediate symbol availability
        if let lockEvt = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_L), keyDown: true) {
            lockEvt.flags = .maskCommand
            lockEvt.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
            let lockAct = KeymapManager.shared.handle(
                type: .keyDown,
                event: lockEvt,
                keymap: nonTermKeymap,
                spaces: cfg.spaceManager,
                drag: cfg.windowDrag
            )
            let hasSAC = KeymapManager.resolveSACLockScreenImmediate() != nil
            if case .consume = lockAct, hasSAC {
                check("Keymap Win+L -> Lock Screen", true, "SACLockScreenImmediate resolved")
            } else {
                check("Keymap Win+L -> Lock Screen", false, "consume=\(lockAct) sac=\(hasSAC)")
            }
        }

        // Test Ctrl+Tab passes through natively (for browser/IDE tab switching!)
        if let ctrlTab = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Tab), keyDown: true) {
            ctrlTab.flags = .maskControl
            let tabAct = KeymapManager.shared.handle(
                type: .keyDown,
                event: ctrlTab,
                keymap: nonTermKeymap,
                spaces: cfg.spaceManager,
                drag: cfg.windowDrag
            )
            if case .passThrough = tabAct {
                check("Keymap Ctrl+Tab -> native tab switch", true, "passThrough")
            } else {
                check("Keymap Ctrl+Tab -> native tab switch", false, "should passThrough")
            }
        }

        // Test Ctrl+Y -> Cmd+Shift+Z (Windows Redo)
        if let ctrlY = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_Y), keyDown: true) {
            ctrlY.flags = .maskControl
            let yAct = KeymapManager.shared.handle(
                type: .keyDown,
                event: ctrlY,
                keymap: nonTermKeymap,
                spaces: cfg.spaceManager,
                drag: cfg.windowDrag
            )
            if case .replace(let out) = yAct {
                let kc = CGKeyCode(out.getIntegerValueField(.keyboardEventKeycode))
                let ok = kc == CGKeyCode(kVK_ANSI_Z) && out.flags.contains(.maskCommand) && out.flags.contains(.maskShift)
                check("Keymap Ctrl+Y -> Cmd+Shift+Z (Redo)", ok)
            } else {
                check("Keymap Ctrl+Y -> Cmd+Shift+Z (Redo)", false, "expected .replace")
            }
        }

        if let ctrlW = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_W), keyDown: true) {
            ctrlW.flags = .maskControl
            let wAct = KeymapManager.shared.handle(
                type: .keyDown,
                event: ctrlW,
                keymap: nonTermKeymap,
                spaces: cfg.spaceManager,
                drag: cfg.windowDrag
            )
            if case .replace(let out) = wAct {
                let kc = CGKeyCode(out.getIntegerValueField(.keyboardEventKeycode))
                let ok = kc == CGKeyCode(kVK_ANSI_W) && out.flags.contains(.maskCommand) && !out.flags.contains(.maskControl)
                check("Keymap Ctrl+W -> Cmd+W (close tab, non-terminal)", ok, "keycode=\(kc) flags=\(out.flags.rawValue)")
            } else {
                check("Keymap Ctrl+W -> Cmd+W (close tab, non-terminal)", false, "expected .replace")
            }
        }

        // Test Ctrl+F4 -> Cmd+W (Close Tab)
        if let ctrlF4 = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_F4), keyDown: true) {
            ctrlF4.flags = .maskControl
            let f4Act = KeymapManager.shared.handle(
                type: .keyDown,
                event: ctrlF4,
                keymap: nonTermKeymap,
                spaces: cfg.spaceManager,
                drag: cfg.windowDrag
            )
            if case .replace(let out) = f4Act {
                let kc = CGKeyCode(out.getIntegerValueField(.keyboardEventKeycode))
                let ok = kc == CGKeyCode(kVK_ANSI_W) && out.flags.contains(.maskCommand)
                check("Keymap Ctrl+F4 -> Cmd+W", ok)
            } else {
                check("Keymap Ctrl+F4 -> Cmd+W", false, "expected .replace")
            }
        }

        // Test Ctrl+Left -> Option+Left
        if let wordEvt = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_LeftArrow), keyDown: true) {
            wordEvt.flags = .maskControl
            let wordAct = KeymapManager.shared.handle(
                type: .keyDown,
                event: wordEvt,
                keymap: nonTermKeymap,
                spaces: cfg.spaceManager,
                drag: cfg.windowDrag
            )
            if case .replace(let out) = wordAct {
                let ok = out.flags.contains(.maskAlternate) && !out.flags.contains(.maskControl)
                check("Keymap Ctrl+Left -> Option+Left", ok)
            } else {
                check("Keymap Ctrl+Left -> Option+Left", false, "expected .replace")
            }
        }

        // Test keyUp pairing when modifier is released BEFORE the key (Ctrl+Y down -> bare Y up -> Cmd+Shift+Z up)
        KeymapManager.shared.resetHeldState()
        if let ctrlYDown = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_Y), keyDown: true),
           let bareYUp = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_Y), keyDown: false) {
            ctrlYDown.flags = .maskControl
            bareYUp.flags = []
            _ = KeymapManager.shared.handle(type: .keyDown, event: ctrlYDown, keymap: nonTermKeymap, spaces: cfg.spaceManager, drag: cfg.windowDrag)
            let upAct = KeymapManager.shared.handle(type: .keyUp, event: bareYUp, keymap: nonTermKeymap, spaces: cfg.spaceManager, drag: cfg.windowDrag)
            if case .replace(let out) = upAct {
                let kc = CGKeyCode(out.getIntegerValueField(.keyboardEventKeycode))
                let ok = kc == CGKeyCode(kVK_ANSI_Z) && out.flags.contains(.maskCommand) && out.flags.contains(.maskShift)
                check("Keymap keyUp pairing after early modifier release", ok, "keycode=\(kc)")
            } else {
                check("Keymap keyUp pairing after early modifier release", false, "expected .replace")
            }
        }

        // Test Ctrl+Shift+Y -> Cmd+Shift+Y
        if let ctrlShiftY = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_Y), keyDown: true) {
            ctrlShiftY.flags = [.maskControl, .maskShift]
            let yShiftAct = KeymapManager.shared.handle(type: .keyDown, event: ctrlShiftY, keymap: nonTermKeymap, spaces: cfg.spaceManager, drag: cfg.windowDrag)
            if case .replace(let out) = yShiftAct {
                let kc = CGKeyCode(out.getIntegerValueField(.keyboardEventKeycode))
                let ok = kc == CGKeyCode(kVK_ANSI_Y) && out.flags.contains(.maskCommand) && out.flags.contains(.maskShift) && !out.flags.contains(.maskControl)
                check("Keymap Ctrl+Shift+Y -> Cmd+Shift+Y", ok, "keycode=\(kc)")
            } else {
                check("Keymap Ctrl+Shift+Y -> Cmd+Shift+Y", false, "expected .replace")
            }
        }

        // Test Alt+F4 -> Cmd+Q (down + paired up even without Alt on keyUp)
        KeymapManager.shared.resetHeldState()
        if let altF4Down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_F4), keyDown: true),
           let bareF4Up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_F4), keyDown: false) {
            altF4Down.flags = .maskAlternate
            bareF4Up.flags = []
            let downAct = KeymapManager.shared.handle(type: .keyDown, event: altF4Down, keymap: nonTermKeymap, spaces: cfg.spaceManager, drag: cfg.windowDrag)
            let upAct = KeymapManager.shared.handle(type: .keyUp, event: bareF4Up, keymap: nonTermKeymap, spaces: cfg.spaceManager, drag: cfg.windowDrag)
            if case .replace(let dOut) = downAct, case .replace(let uOut) = upAct {
                let ok = CGKeyCode(dOut.getIntegerValueField(.keyboardEventKeycode)) == CGKeyCode(kVK_ANSI_Q)
                    && CGKeyCode(uOut.getIntegerValueField(.keyboardEventKeycode)) == CGKeyCode(kVK_ANSI_Q)
                    && dOut.flags.contains(.maskCommand) && !dOut.flags.contains(.maskAlternate)
                check("Keymap Alt+F4 -> Cmd+Q paired", ok)
            } else {
                check("Keymap Alt+F4 -> Cmd+Q paired", false, "expected .replace")
            }
        }

        // Test Ctrl+' -> Cmd+'
        if let ctrlQuote = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_Quote), keyDown: true) {
            ctrlQuote.flags = .maskControl
            let qAct = KeymapManager.shared.handle(type: .keyDown, event: ctrlQuote, keymap: nonTermKeymap, spaces: cfg.spaceManager, drag: cfg.windowDrag)
            if case .replace(let out) = qAct {
                let ok = CGKeyCode(out.getIntegerValueField(.keyboardEventKeycode)) == CGKeyCode(kVK_ANSI_Quote) && out.flags.contains(.maskCommand)
                check("Keymap Ctrl+' -> Cmd+'", ok)
            } else {
                check("Keymap Ctrl+' -> Cmd+'", false, "expected .replace")
            }
        }
        KeymapManager.shared.resetHeldState()
    } else {
        check("CGEventSource creation", false, "unable to create CGEventSource")
    }

    // 4. Legacy MouseConfig JSON backward-compatible decoding + fixed-point pointer speed
    let legacyMouseJSON = Data(#"{"enabled":true,"reverseDiscreteWheel":true,"sideButtonsBackForward":true,"wheelMultiplier":1}"#.utf8)
    if let decodedMouse = try? JSONDecoder().decode(MouseConfig.self, from: legacyMouseJSON) {
        let ok = decodedMouse.disablePointerAcceleration && decodedMouse.overridePointerSpeed && decodedMouse.pointerSpeed == 1.0
        check("MouseConfig legacy JSON decode", ok, "linear=\(decodedMouse.disablePointerAcceleration) speed=\(decodedMouse.pointerSpeed)")
    } else {
        check("MouseConfig legacy JSON decode", false, "decode failed")
    }
    check(
        "Mouse pointer fixed-point conversion",
        MouseManager.fixedPointSpeed(for: 1.0) == 65536 && MouseManager.fixedPointSpeed(for: 0.6875) == 45056,
        "1.0->\(MouseManager.fixedPointSpeed(for: 1.0)), 0.6875->\(MouseManager.fixedPointSpeed(for: 0.6875))"
    )
    check(
        "TypingManager unit conversions",
        TypingManager.nanoseconds(forMs: 225) == 225_000_000 && TypingManager.ticks(forMs: 225) == 15 && TypingManager.ticks(forMs: 25) == 2,
        "225ms->15 ticks, 25ms->2 ticks"
    )

    // 6. CGS Space query
    let spaces = SpaceManager.shared.allDisplaySpaces()
    check("CGS SpaceManager query", !spaces.isEmpty, "\(spaces.count) display(s)")

    // 7. Window Switcher enumeration
    let wins = WindowSwitcher.shared.enumerateWindows(config: SwitcherConfig())
    check("WindowSwitcher enumeration", true, "\(wins.count) window(s) enumerated")

    // 8. Super Clipboard Win+V trigger + File & Image pasteboard round-trip (isolated pasteboard)
    if let src = CGEventSource(stateID: .privateState),
       let winV = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true) {
        winV.flags = .maskCommand
        winV.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        let clipAct = ClipboardManager.shared.handle(type: .keyDown, event: winV, config: ClipboardConfig())
        if case .consume = clipAct {
            check("Super Clipboard Win+V trigger", true, "consumed")
        } else {
            check("Super Clipboard Win+V trigger", false, "expected .consume")
        }
    }

    do {
        let testPB = NSPasteboard.withUniqueName()
        let tmpFile = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        let fileItem = ClipboardItem(
            kind: .files,
            filePaths: [tmpFile.path],
            sourceAppName: "SelfTest",
            sourceBundleID: "dev.phuc.wux-pro"
        )
        ClipboardManager.shared.writeToPasteboard(fileItem, on: testPB)
        let extractedFiles = ClipboardManager.shared.extractFileURLs(from: testPB)
        check("Super Clipboard File pasteboard round-trip", extractedFiles.first?.path == tmpFile.path, extractedFiles.first?.lastPathComponent ?? "nil")

        let sampleImg = NSImage(size: NSSize(width: 16, height: 16))
        sampleImg.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 16, height: 16).fill()
        sampleImg.unlockFocus()
        if let tiff = sampleImg.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            testPB.clearContents()
            let pbItem = NSPasteboardItem()
            pbItem.setData(png, forType: .png)
            pbItem.setData(tiff, forType: .tiff)
            testPB.writeObjects([pbItem])
            let hasPNG = testPB.data(forType: .png) != nil
            let hasTIFF = testPB.data(forType: .tiff) != nil
            check("Super Clipboard Image PNG+TIFF round-trip", hasPNG && hasTIFF, "\(png.count)B PNG")
        }
        testPB.releaseGlobally()
    }

    // Scroll reversal filter (pure core)
    do {
        let ms: UInt64 = 1_000_000
        func run(_ seq: [(Int, UInt64)], hold: Int = 150, confirm: Int = 3) -> [Int] {
            var core = ScrollReversalCore(holdMs: hold, confirm: confirm)
            return seq.compactMap { core.shouldDrop(delta: $0.0, nowNs: $0.1 * ms) ? nil : $0.0 }
        }
        // Alternating +39 -39 within 5 ms (the measured macOS pattern) -> negatives dropped.
        let alt = run([(39, 0), (-39, 1), (39, 2), (-39, 3), (39, 4), (-39, 5)])
        check("ScrollFilter drops isolated reverse ticks", alt == [39, 39, 39], "kept=\(alt)")

        // Real reversal: 8 down then 8 up at 10 ms -> first 2 up ticks lost, rest pass.
        var rev: [(Int, UInt64)] = (0..<8).map { (1, UInt64($0) * 10) }
        rev += (0..<8).map { (-1, 80 + UInt64($0) * 10) }
        let revOut = run(rev)
        check("ScrollFilter keeps real reversal", revOut.filter { $0 < 0 }.count == 6 && revOut.filter { $0 > 0 }.count == 8, "kept=\(revOut.count)/16")

        // Opposite tick after a pause longer than the hold window is a new gesture.
        let gap = run([(1, 0), (1, 10), (-1, 400)])
        check("ScrollFilter accepts opposite after hold window", gap == [1, 1, -1])

        // Measured profile: ~7% isolated strays inside a one-way stream -> none survive, no good tick lost.
        var stream: [(Int, UInt64)] = []
        var strays = 0
        for i in 0..<200 {
            let t = UInt64(i) * 9
            if i % 14 == 7 { stream.append((-1, t)); strays += 1 } else { stream.append((1, t)) }
        }
        let cleaned = run(stream)
        check("ScrollFilter removes measured stray rate", cleaned.allSatisfy { $0 > 0 } && cleaned.count == 200 - strays, "\(strays) strays dropped, \(cleaned.count) kept")
    }

    // Scroll reversal filter on real CGEvents
    do {
        func wheel(_ lines: Int32, tsMs: UInt64, continuous: Bool = false) -> CGEvent? {
            guard let src = CGEventSource(stateID: .privateState),
                  let ev = CGEvent(scrollWheelEvent2Source: src, units: continuous ? .pixel : .line, wheelCount: 2, wheel1: lines, wheel2: 0, wheel3: 0) else { return nil }
            ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
            ev.timestamp = tsMs * 1_000_000
            return ev
        }
        let filter = ScrollReversalFilter()
        let cfg = MouseConfig()
        var outcome: [Bool] = []  // true = consumed
        for (i, d) in [Int32]([3, 3, -3, 3, -3, 3]).enumerated() {
            if let ev = wheel(d, tsMs: UInt64(i) * 5), case .consume = filter.handle(event: ev, config: cfg) { outcome.append(true) } else { outcome.append(false) }
        }
        check("ScrollFilter CGEvent wheel stray consumed", outcome == [false, false, true, false, true, false], "consumed=\(outcome)")

        var off = cfg
        off.filterReverseScroll = false
        let f2 = ScrollReversalFilter()
        var passed = true
        for (i, d) in [Int32]([3, -3, 3]).enumerated() {
            if let ev = wheel(d, tsMs: UInt64(i) * 5), case .consume = f2.handle(event: ev, config: off) { passed = false }
        }
        check("ScrollFilter disabled passes everything", passed)

        let f3 = ScrollReversalFilter()
        var trackpadPassed = true
        for (i, d) in [Int32]([30, -30, 30]).enumerated() {
            if let ev = wheel(d, tsMs: UInt64(i) * 5, continuous: true), case .consume = f3.handle(event: ev, config: cfg) { trackpadPassed = false }
        }
        check("ScrollFilter leaves continuous (trackpad) events alone", trackpadPassed)
    }

    // Smooth scroll core
    do {
        var core = SmoothScrollCore(durationMs: 150)
        core.add(dx: 0, dy: 120)
        var total: Int32 = 0
        var frames = 0
        var firstFrame: Int32 = 0
        var monotonic = true
        var prev = Int32.max
        while !core.isIdle && frames < 500 {
            let out = core.step(dt: 0.008)
            if frames == 0 { firstFrame = out.dy }
            if Int(out.dy) > Int(prev) + 1 { monotonic = false }
            prev = out.dy
            total += out.dy
            frames += 1
        }
        check("SmoothScroll conserves distance", total == 120, "emitted=\(total)")
        check("SmoothScroll eases over ~150ms, not one jump", firstFrame < 120 && frames >= 12 && frames <= 60 && monotonic, "frames=\(frames) first=\(firstFrame)")

        var rev = SmoothScrollCore(durationMs: 150)
        rev.add(dx: 0, dy: 200)
        _ = rev.step(dt: 0.008)
        rev.add(dx: 0, dy: -50)
        var back: Int32 = 0
        var n = 0
        while !rev.isIdle && n < 500 { back += rev.step(dt: 0.008).dy; n += 1 }
        check("SmoothScroll real reversal drops leftover", back == -50, "emitted=\(back)")
    }

    // Smooth scroll handler on real CGEvents (posting captured, nothing reaches the system)
    do {
        var posted: [(Int32, Int32)] = []
        let postLock = NSLock()
        let engine = SmoothScrollEngine { dx, dy, _, _ in
            postLock.lock(); posted.append((dx, dy)); postLock.unlock()
        }
        func wheel(_ lines: Int32, continuous: Bool) -> CGEvent? {
            guard let src = CGEventSource(stateID: .privateState),
                  let ev = CGEvent(scrollWheelEvent2Source: src, units: continuous ? .pixel : .line, wheelCount: 2, wheel1: lines, wheel2: 0, wheel3: 0) else { return nil }
            ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
            return ev
        }
        let cfg = MouseConfig()
        if let notch = wheel(3, continuous: false), case .consume = engine.handle(event: notch, config: cfg) {
            Thread.sleep(forTimeInterval: 0.4)
            postLock.lock()
            let sum = posted.reduce(0) { $0 + Int($1.1) }
            let count = posted.count
            postLock.unlock()
            check("SmoothScroll notched wheel consumed and re-posted in steps", sum != 0 && count > 3, "steps=\(count) sum=\(sum)")
        } else {
            check("SmoothScroll notched wheel consumed and re-posted in steps", false, "not consumed")
        }
        if let pad = wheel(30, continuous: true), case .passThrough = engine.handle(event: pad, config: cfg) {
            check("SmoothScroll leaves continuous (trackpad) events alone", true)
        } else {
            check("SmoothScroll leaves continuous (trackpad) events alone", false, "event taken")
        }
        var off = cfg
        off.smoothScroll = false
        if let notch = wheel(3, continuous: false), case .passThrough = engine.handle(event: notch, config: off) {
            check("SmoothScroll disabled passes everything", true)
        } else {
            check("SmoothScroll disabled passes everything", false, "event taken")
        }
    }

    // Old config files without the new scroll keys must still decode with defaults.
    if let legacy = "{\"mouse\":{\"enabled\":true,\"pointerSpeed\":1.0}}".data(using: .utf8),
       let cfg = try? JSONDecoder().decode(WuxConfig.self, from: legacy) {
        check("Config decodes legacy mouse block", cfg.mouse.filterReverseScroll && cfg.mouse.reverseScrollHoldMs == 150 && cfg.mouse.reverseScrollConfirm == 3)
    } else {
        check("Config decodes legacy mouse block", false, "decode failed")
    }

    // Build queue (temporary directory, real child processes)
    do {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wux-build-test-\(getpid())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = BuildConfig()
        cfg.minFreeDiskGB = 0
        cfg.jobs = 3
        cfg.niceness = 0
        var queue = BuildQueue(root: tmp, config: cfg)
        queue.echo = false
        queue.pollInterval = 0.05

        let code = queue.run(command: ["/bin/sh", "-c", "echo jobs=$JOBS cmake=$CMAKE_BUILD_PARALLEL_LEVEL; exit 3"], cwd: "/")
        let logName = (try? FileManager.default.contentsOfDirectory(atPath: queue.logsDir.path))?.first ?? ""
        let log = (try? String(contentsOf: queue.logsDir.appendingPathComponent(logName), encoding: .utf8)) ?? ""
        check("Build queue returns exit code", code == 3, "code=\(code)")
        check("Build queue caps parallelism", log.contains("jobs=3 cmake=3"), log.trimmingCharacters(in: .newlines))

        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { _ = queue.run(command: ["/bin/sleep", "1"], cwd: "/") }
        Thread.sleep(forTimeInterval: 0.3)
        _ = queue.run(command: ["/usr/bin/true"], cwd: "/")
        group.wait()
        let runs = queue.history().suffix(2).sorted { $0.queuedAt < $1.queuedAt }
        let serialized = runs.count == 2 && runs[1].startedAt! >= runs[0].finishedAt!
        check("Build queue runs one build at a time", serialized)
        check("Build queue is empty afterwards", queue.jobs().isEmpty)

        var full = queue
        full.config.minFreeDiskGB = 1_000_000
        check("Build queue refuses on low disk", full.run(command: ["/usr/bin/true"], cwd: "/") == BuildQueue.refusedExitCode)
    }

    // Agent workspace command line (parsing only, nothing is started)
    do {
        let click = try? parseAgentCommand("click", ["10", "20", "--double", "--window", "7"])
        check("Agent CLI parses click", click?["x"] as? Double == 10 && click?["y"] as? Double == 20 && click?["window"] as? Int == 7 && click?["double"] as? Bool == true)
        check("Agent CLI rejects non-numbers", (try? parseAgentCommand("click", ["10", "a"])) == nil && (try? parseAgentCommand("drag", ["1", "2", "3"])) == nil)
        let typed = try? parseAgentCommand("type", ["--window", "7", "--", "--double", "ok"])
        check("Agent CLI types text after -- verbatim", typed?["text"] as? String == "--double ok" && typed?["double"] == nil)
        let tree: [Int32: (name: String, parent: Int32)] = [30: ("zsh", 20), 20: ("2.1.358", 10), 10: ("zsh", 1), 50: ("bash", 40), 40: ("agy", 20)]
        let env = ["CLAUDE_CODE_SESSION_ID": "abcdefgh-1234", "CLAUDE_PID": "20"]
        let claude = AgentSession.identify(pid: 30, info: { tree[$0] ?? ("", 0) }, env: env)
        check("Agent session is Claude's session id", claude.key == "claude-abcdefgh" && claude.pid == 20, claude.key)
        check("Agent session of agy started by Claude is its own", AgentSession.identify(pid: 50, info: { tree[$0] ?? ("", 0) }, env: env).key == "agy-40")
        check("Agent session without an agent is the shell", AgentSession.identify(pid: 10, info: { tree[$0] ?? ("", 0) }, env: [:]).key == "shell")
        let save = AgentWorkspace.parseKeys("super+s")
        check("Agent keys accept Linux names", save?.0 == 1 && save?.1 == .maskCommand && AgentWorkspace.parseKeys("Return")?.0 == 36 && AgentWorkspace.parseKeys("hyper+s") == nil)
    }

    // Cluster supervisor decisions (no process is started)
    do {
        let delays = [1, 2, 3, 50].map { ClusterSupervisor.backoff(failures: $0) }
        check("Cluster restart backs off and caps", delays == [5, 10, 20, 600], "\(delays)")
        check("Cluster stops retrying fast when consent is needed",
              ClusterSupervisor.userActionNeeded(in: "Enable Remote Control? (y/n)") != nil && ClusterSupervisor.userActionNeeded(in: "segfault") == nil)
        let legacy = "{\"mouse\":{\"enabled\":true}}".data(using: .utf8)!
        check("Config without a cluster block decodes", (try? JSONDecoder().decode(WuxConfig.self, from: legacy))?.cluster == ClusterConfig())
    }

    print(failures == 0 ? "ALL SELF-TESTS PASSED" : "\(failures) SELF-TEST(S) FAILED")
    return failures == 0 ? 0 : 1
}
