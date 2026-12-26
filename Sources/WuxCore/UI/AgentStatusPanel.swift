import AppKit

/// Small panel on the user's screen, shown while an agent is at work or the user holds the lock.
/// Lives in the menu-bar app; it never takes focus.
final class AgentStatusPanel: NSObject {
    static let shared = AgentStatusPanel()

    private let label = NSTextField(labelWithString: "")
    private lazy var lockButton = NSButton(title: "", target: self, action: #selector(toggleLock))
    private lazy var panel: NSPanel = {
        let view = NSButton(title: "Xem", target: self, action: #selector(openViewer))
        let stack = NSStackView(views: [label, lockButton, view])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .windowBackgroundColor
        panel.hasShadow = true
        panel.contentView = stack
        return panel
    }()

    func start() {
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        DistributedNotificationCenter.default().addObserver(forName: AgentControl.lockChanged, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }

    private func refresh() {
        let locked = AgentControl.isLocked
        let last = AgentControl.lastAction()
        guard locked || (last?.age ?? .infinity) < 60 else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        label.stringValue = locked ? "Bạn đang điều khiển, agent bị khoá"
            : "Agent đang điều khiển · \(last?.name ?? "") (\(Int(last?.age ?? 0))s)"
        lockButton.title = locked ? "MỞ KHOÁ" : "KHOÁ"
        guard let content = panel.contentView, let screen = NSScreen.main else { return }
        let size = content.fittingSize
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(x: visible.maxX - size.width - 12, y: visible.minY + 12, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
    }

    @objc private func toggleLock() { AgentControl.setLocked(!AgentControl.isLocked) }
    @objc private func openViewer() { DispatchQueue.global().async { _ = openAgentViewer() } }
}
