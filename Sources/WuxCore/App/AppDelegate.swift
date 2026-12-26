import AppKit
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarController?
    private var settingsWindow: NSWindow?
    private var clusterWatch: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Accessory (menu bar) app without Dock icon
        NSApp.setActivationPolicy(.accessory)

        WuxLogger.shared.info("App", "WUX Pro v1.0.0 starting up")
        _ = FrontmostAppTracker.shared
        _ = ConfigStore.shared

        // Wire the single unified CGEventTap pipeline in deterministic priority order:
        // 1. Alt+Tab Window Switcher
        // 2. Super Clipboard (Win+V)
        // 3. Win + Drag Window Move / Resize
        // 4. Mouse Tweaks (flat pointer speed & side buttons)
        // 5. Space Manager, Window Snap, System Shortcuts & Windows Keymap
        EventTapManager.shared.onKeyTapDisabled = { type in
            KeymapManager.shared.resetHeldState()
            if type == .tapDisabledByUserInput {
                WindowSwitcher.shared.cancel()
            }
        }

        EventTapManager.shared.pipeline = { type, event in
            let cfg = ConfigStore.shared.snapshot

            // Wheel events: drop stray reverse ticks first, then ease what is left. No other module handles scroll.
            if type == .scrollWheel {
                ScrollTrace.shared.input(event)
                if case .consume = ScrollReversalFilter.shared.handle(event: event, config: cfg.mouse) { return .consume }
                // Terminals scroll by whole rows (a raw notch = 3 rows); easing it into 1-2 px steps makes them crawl and stutter.
                if FrontmostAppTracker.shared.isTerminal(config: cfg.keymap) { return .passThrough }
                return SmoothScrollEngine.shared.handle(event: event, config: cfg.mouse)
            }

            let swAction = WindowSwitcher.shared.handle(type: type, event: event, config: cfg.switcher)
            if case .passThrough = swAction {
                // continue
            } else {
                return swAction
            }

            let clipAction = ClipboardManager.shared.handle(type: type, event: event, config: cfg.clipboard)
            if case .passThrough = clipAction {
                // continue
            } else {
                return clipAction
            }

            let dragAction = WindowDragManager.shared.handle(type: type, event: event, config: cfg.windowDrag)
            if case .passThrough = dragAction {
                // continue
            } else {
                return dragAction
            }

            let mouseAction = MouseManager.shared.handle(type: type, event: event, config: cfg.mouse)
            if case .passThrough = mouseAction {
                // continue
            } else {
                return mouseAction
            }

            return KeymapManager.shared.handle(
                type: type,
                event: event,
                keymap: cfg.keymap,
                spaces: cfg.spaceManager,
                drag: cfg.windowDrag
            )
        }

        menuBar = MenuBarController { [weak self] in
            self?.openSettingsWindow()
        }

        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("dev.phuc.wux-pro.open-settings"), object: nil, queue: .main) { [weak self] _ in
            self?.openSettingsWindow()
        }

        BubbleOverlay.shared.start()
        AgentStatusPanel.shared.start()
        // Follows the config, including its initial value: the menu's off switch only edits the config.
        clusterWatch = ConfigStore.shared.$config.map(\.cluster).removeDuplicates()
            .sink { ClusterSupervisor.shared.apply($0) }
        ClipboardManager.shared.startMonitoring()
        MouseManager.shared.startMonitoring()
        TypingManager.shared.startMonitoring()
        PermissionsManager.shared.startMonitoring()

        if PermissionsManager.shared.accessibilityGranted {
            EventTapManager.shared.start()
        } else {
            WuxLogger.shared.warn("App", "Accessibility permission missing — showing permission onboarding")
            PermissionOnboarding.shared.show()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ClusterSupervisor.shared.stop()
        EventTapManager.shared.stop()
        MouseManager.shared.stopMonitoring()
        TypingManager.shared.stopMonitoring()
        ClipboardManager.shared.stopMonitoring()
        PermissionsManager.shared.stopMonitoring()
    }

    func openSettingsWindow() {
        if let win = settingsWindow {
            win.makeKeyAndOrderFront(nil)
            win.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "WUX Pro — Windows UX ProMax"
        win.center()
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: SettingsView())
        win.level = .floating
        win.collectionBehavior = [.moveToActiveSpace]
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        self.settingsWindow = win
    }
}
