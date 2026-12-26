import AppKit
import Combine
import Foundation

final class MenuBarController: NSObject {
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()
    private let onOpenSettings: () -> Void

    init(onOpenSettings: @escaping () -> Void) {
        self.onOpenSettings = onOpenSettings
        super.init()
        setupStatusItem()
        observeState()
    }

    /// Windows 2x2 panes laid out as a tiling grid, with the "focused" pane drawn as an outline (Hyprland active border).
    private static let brandImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            let cell: CGFloat = 6.4
            let gap: CGFloat = 1.8
            let origin = (18 - (cell * 2 + gap)) / 2
            for row in 0..<2 {
                for col in 0..<2 {
                    let rect = NSRect(x: origin + CGFloat(col) * (cell + gap), y: origin + CGFloat(row) * (cell + gap), width: cell, height: cell)
                    if row == 1 && col == 0 {
                        let ring = NSBezierPath(roundedRect: rect.insetBy(dx: 0.55, dy: 0.55), xRadius: 1.6, yRadius: 1.6)
                        ring.lineWidth = 1.1
                        ring.stroke()
                    } else {
                        NSBezierPath(roundedRect: rect, xRadius: 1.6, yRadius: 1.6).fill()
                    }
                }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "WUX Pro"
        return image
    }()

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = Self.brandImage
        }
        self.statusItem = item
        rebuildMenu()
    }

    private func clusterItem(_ cluster: ClusterConfig) -> NSMenuItem {
        let status = ClusterSupervisor.shared.snapshot
        let item = NSMenuItem(title: "Cluster Worker: \(cluster.enabled ? status.state : "off")", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        let lines = [status.detail].filter { !$0.isEmpty } + (status.sessions.isEmpty ? ["no sessions"] : status.sessions)
        for line in lines {
            let row = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            row.isEnabled = false
            menu.addItem(row)
        }
        menu.addItem(.separator())
        addToggle(menu, title: "Keep a Claude Session Waiting", on: cluster.enabled, action: #selector(toggleCluster))
        for (title, action) in [("Restart Now", #selector(restartCluster)), ("Open Log", #selector(openClusterLog))] {
            let row = NSMenuItem(title: title, action: action, keyEquivalent: "")
            row.target = self
            menu.addItem(row)
        }
        item.submenu = menu
        return item
    }

    private func observeState() {
        NotificationCenter.default.addObserver(forName: ClusterSupervisor.changed, object: nil, queue: .main) { [weak self] _ in
            self?.rebuildMenu()
        }
        DistributedNotificationCenter.default().addObserver(forName: AgentControl.lockChanged, object: nil, queue: .main) { [weak self] _ in
            self?.rebuildMenu()
        }

        ConfigStore.shared.$config
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildMenu() }
            .store(in: &cancellables)

        PermissionsManager.shared.$accessibilityGranted
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildMenu() }
            .store(in: &cancellables)

        PermissionsManager.shared.$runningConflicts
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildMenu() }
            .store(in: &cancellables)
    }

    func rebuildMenu() {
        let cfg = ConfigStore.shared.config
        let perms = PermissionsManager.shared
        let menu = NSMenu()

        // Header status
        let tapStatus = EventTapManager.shared.isRunning ? "Active" : (perms.accessibilityGranted ? "Paused" : "Needs Accessibility")
        let header = NSMenuItem(title: "WUX Pro v1.0.0 — \(tapStatus)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        if let button = statusItem?.button {
            if !perms.accessibilityGranted {
                button.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "WUX Pro")
            } else if !cfg.general.enabled {
                button.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: "WUX Pro")
            } else {
                button.image = Self.brandImage
            }
            button.image?.isTemplate = true
        }

        if !perms.accessibilityGranted {
            let grant = NSMenuItem(title: "Grant Accessibility Permission...", action: #selector(grantAccessibility), keyEquivalent: "")
            grant.target = self
            menu.addItem(grant)
        }

        if cfg.general.showConflictWarnings && !perms.runningConflicts.isEmpty {
            let names = perms.runningConflicts.map(\.name).joined(separator: ", ")
            let warn = NSMenuItem(title: "Overlap detected: \(names)", action: #selector(openSettings), keyEquivalent: "")
            warn.target = self
            menu.addItem(warn)
        }

        menu.addItem(.separator())

        let master = NSMenuItem(title: "Enable WUX Pro", action: #selector(toggleMaster), keyEquivalent: "")
        master.target = self
        master.state = cfg.general.enabled ? .on : .off
        menu.addItem(master)

        menu.addItem(.separator())

        addToggle(menu, title: "Windows Keymap (Ctrl↔Cmd)", on: cfg.keymap.enabled, action: #selector(toggleKeymap))
        addToggle(menu, title: "Alt+Tab Window Switcher", on: cfg.switcher.enabled, action: #selector(toggleSwitcher))
        addToggle(menu, title: "Super Clipboard (Win+V)", on: cfg.clipboard.enabled, action: #selector(toggleClipboard))
        addToggle(menu, title: "Space Manager (Win+Tab)", on: cfg.spaceManager.enabled, action: #selector(toggleSpaces))
        addToggle(menu, title: "Win + Drag Move/Resize & Snap", on: cfg.windowDrag.enabled, action: #selector(toggleDrag))
        addToggle(menu, title: "Mouse Tweaks (Flat Speed & Side Buttons)", on: cfg.mouse.enabled, action: #selector(toggleMouse))
        addToggle(menu, title: "Low-Latency Typing (KeyRepeat & Text)", on: cfg.typing.enabled, action: #selector(toggleTyping))

        addToggle(menu, title: "Floating Monitor Bubble", on: cfg.bubble.enabled, action: #selector(toggleBubble))

        menu.addItem(.separator())

        let openClip = NSMenuItem(title: "Open Super Clipboard", action: #selector(openClipboard), keyEquivalent: "")
        openClip.target = self
        menu.addItem(openClip)

        let viewer = NSMenuItem(title: "View Agent Workspace", action: #selector(viewAgentWorkspace), keyEquivalent: "")
        viewer.target = self
        menu.addItem(viewer)

        addToggle(menu, title: "Lock Agent Workspace (I take control)", on: AgentControl.isLocked, action: #selector(toggleAgentLock))

        menu.addItem(clusterItem(cfg.cluster))

        let settings = NSMenuItem(title: "Settings & Status...", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let restartTap = NSMenuItem(title: "Restart Event Engine", action: #selector(restartEngine), keyEquivalent: "r")
        restartTap.target = self
        menu.addItem(restartTap)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit WUX Pro", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem?.menu = menu
    }

    private func addToggle(_ menu: NSMenu, title: String, on: Bool, action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        menu.addItem(item)
    }

    @objc private func toggleMaster() { ConfigStore.shared.config.general.enabled.toggle() }
    @objc private func toggleKeymap() { ConfigStore.shared.config.keymap.enabled.toggle() }
    @objc private func toggleSwitcher() { ConfigStore.shared.config.switcher.enabled.toggle() }
    @objc private func toggleClipboard() { ConfigStore.shared.config.clipboard.enabled.toggle() }
    @objc private func viewAgentWorkspace() { DispatchQueue.global().async { _ = openAgentViewer() } }
    @objc private func toggleAgentLock() { AgentControl.setLocked(!AgentControl.isLocked) }
    @objc private func toggleCluster() { ConfigStore.shared.config.cluster.enabled.toggle() }
    @objc private func restartCluster() { ClusterSupervisor.shared.restart() }
    @objc private func openClusterLog() { NSWorkspace.shared.open(URL(fileURLWithPath: ClusterSupervisor.logPath)) }
    @objc private func openClipboard() { ClipboardManager.shared.toggleOverlay() }
    @objc private func toggleSpaces() { ConfigStore.shared.config.spaceManager.enabled.toggle() }
    @objc private func toggleDrag() { ConfigStore.shared.config.windowDrag.enabled.toggle() }
    @objc private func toggleMouse() { ConfigStore.shared.config.mouse.enabled.toggle() }
    @objc private func toggleBubble() { ConfigStore.shared.config.bubble.enabled.toggle() }
    @objc private func toggleTyping() { ConfigStore.shared.config.typing.enabled.toggle() }
    @objc private func grantAccessibility() { PermissionOnboarding.shared.show() }
    @objc private func openSettings() { onOpenSettings() }
    @objc private func restartEngine() { EventTapManager.shared.restart() }
    @objc private func quitApp() { NSApp.terminate(nil) }
}
