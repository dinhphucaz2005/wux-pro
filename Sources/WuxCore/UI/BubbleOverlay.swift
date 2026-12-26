import AppKit
import Combine
import SwiftUI

private let bubbleSize: CGFloat = 60
private let panelSize = NSSize(width: 360, height: 520)

final class BubbleModel: ObservableObject {
    @Published var sample = MachineSample()
    @Published var processes: [ProcessUsage] = []
    @Published var question = ""
    @Published var answer = ""
    @Published var asking = false

    private let monitor = SystemMonitor()
    private let assistant = Assistant()
    private let work = DispatchQueue(label: "dev.phuc.wux-pro.bubble", qos: .utility)
    private let chat = DispatchQueue(label: "dev.phuc.wux-pro.assistant", qos: .userInitiated)

    func refresh(details: Bool) {
        work.async { [weak self] in
            guard let self else { return }
            let sample = self.monitor.sample()
            let processes = details ? SystemMonitor.topProcesses() : nil
            DispatchQueue.main.async {
                self.sample = sample
                if let processes { self.processes = processes }
            }
        }
    }

    func ask() {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !asking else { return }
        self.question = ""
        asking = true
        answer = ""
        let sample = sample
        chat.async { [weak self] in
            guard let self else { return }
            let reply = self.assistant.ask(question, context: Assistant.context(sample))
            DispatchQueue.main.async {
                self.asking = false
                self.answer = reply.text
                if !reply.ok { self.question = question }
            }
        }
    }

    func newConversation() {
        chat.async { [weak self] in self?.assistant.reset() }
        answer = ""
    }

    func cancel(_ job: BuildJob) {
        work.async { _ = BuildQueue().cancel(job.id) }
    }
}

private func loadColor(_ percent: Int) -> Color {
    percent >= 85 ? .red : percent >= 60 ? .orange : .green
}

private struct BubbleView: View {
    @ObservedObject var model: BubbleModel

    var body: some View {
        let sample = model.sample
        let lowDisk = sample.freeDiskBytes < Int64(ConfigStore.shared.snapshot.build.minFreeDiskGB) << 30
        ZStack {
            Circle().fill(.regularMaterial)
            Circle().stroke(Color.primary.opacity(0.12), lineWidth: 4).padding(3)
            Circle()
                .trim(from: 0, to: CGFloat(max(sample.cpuPercent, 2)) / 100)
                .stroke(loadColor(sample.cpuPercent), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(3)
            VStack(spacing: 0) {
                Text("\(sample.cpuPercent)%").font(.system(size: 13, weight: .bold).monospacedDigit())
                Text(lowDisk ? "đĩa!" : "CPU").font(.system(size: 8)).foregroundStyle(lowDisk ? Color.red : Color.secondary)
            }
        }
        .frame(width: bubbleSize - 8, height: bubbleSize - 8)
        .frame(width: bubbleSize, height: bubbleSize)
        .overlay(alignment: .topTrailing) {
            if !sample.builds.isEmpty {
                Text("\(sample.builds.count)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color.accentColor))
            }
        }
    }
}

private struct MonitorView: View {
    @ObservedObject var model: BubbleModel
    let close: () -> Void

    var body: some View {
        let sample = model.sample
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("WUX Monitor").font(.headline)
                Spacer()
                Button { DispatchQueue.global().async { _ = openAgentViewer() } } label: { Label("Space ảo", systemImage: "display") }
                    .controlSize(.small)
                    .help("Mở cửa sổ xem Agent Workspace")
                Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain)
            }
            meter("CPU", sample.cpuPercent)
            meter("RAM", sample.memoryPercent)
            Text("Đĩa còn \(BuildQueue.gigabytes(sample.freeDiskBytes))").font(.caption)

            section("Build")
            if sample.builds.isEmpty { dim("Không có build nào.") }
            ForEach(sample.builds, id: \.id) { job in
                HStack {
                    Image(systemName: job.isRunning ? "hammer.fill" : "hourglass")
                    row(job)
                    Spacer()
                    Button("Huỷ") { model.cancel(job) }.controlSize(.small)
                }
            }
            ForEach(sample.recent, id: \.id) { job in
                HStack {
                    Image(systemName: job.exitCode == 0 ? "checkmark.circle" : "xmark.circle")
                        .foregroundStyle(job.exitCode == 0 ? Color.green : Color.red)
                    row(job).foregroundStyle(.secondary)
                }
            }

            section("Đang tốn CPU")
            ForEach(model.processes) { p in
                HStack {
                    Text(p.name).lineLimit(1)
                    Spacer()
                    Text(String(format: "%.0f%%  %@", p.cpu, BuildQueue.gigabytes(p.memoryBytes))).monospacedDigit()
                }
                .font(.caption)
            }

            section("Trợ lý")
            ScrollView {
                Text(model.asking ? "Đang hỏi Claude…" : model.answer.isEmpty ? "Hỏi về máy, build đang chạy hoặc vì sao build lỗi." : model.answer)
                    .font(.callout)
                    .foregroundStyle(model.answer.isEmpty ? Color.secondary : Color.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                TextField("Hỏi trợ lý…", text: $model.question)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.ask() }
                Button(action: model.newConversation) { Image(systemName: "square.and.pencil") }
                    .help("Cuộc trò chuyện mới")
            }
        }
        .padding(14)
        .frame(width: panelSize.width, height: panelSize.height, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func meter(_ title: String, _ percent: Int) -> some View {
        HStack {
            Text(title).font(.caption).frame(width: 34, alignment: .leading)
            ProgressView(value: Double(min(max(percent, 0), 100)), total: 100).tint(loadColor(percent))
            Text("\(percent)%").font(.caption.monospacedDigit()).frame(width: 38, alignment: .trailing)
        }
    }

    private func section(_ title: String) -> some View {
        Text(title.uppercased()).font(.caption2.bold()).foregroundStyle(.secondary)
    }

    private func dim(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private func row(_ job: BuildJob) -> some View {
        Text("\((job.cwd as NSString).lastPathComponent) · \(job.command.joined(separator: " "))")
            .font(.caption)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

/// Covers the bubble: moving the mouse drags the window, a press without movement is a click.
private final class DragHandle: NSView {
    var onClick: () -> Void = {}
    var onDragEnd: () -> Void = {}
    private var start: (mouse: NSPoint, origin: NSPoint)?
    private var dragged = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        start = (NSEvent.mouseLocation, window.frame.origin)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let start else { return }
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - start.mouse.x, dy = mouse.y - start.mouse.y
        if !dragged && hypot(dx, dy) < 4 { return }
        dragged = true
        window.setFrameOrigin(NSPoint(x: start.origin.x + dx, y: start.origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        if dragged { onDragEnd() } else { onClick() }
        start = nil
    }
}

/// Borderless panel that accepts typing without activating the app.
private final class KeyPanel: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }

    // A menu bar app has no Edit menu, so the editing shortcuts are dispatched here.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            let actions: [String: Selector] = [
                "x": #selector(NSText.cut(_:)), "c": #selector(NSText.copy(_:)), "v": #selector(NSText.paste(_:)),
                "a": #selector(NSText.selectAll(_:)), "z": Selector(("undo:"))
            ]
            if let key = event.charactersIgnoringModifiers, let action = actions[key],
               NSApp.sendAction(action, to: nil, from: self) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class BubbleOverlay {
    static let shared = BubbleOverlay()
    static let togglePanelNotification = Notification.Name("dev.phuc.wux-pro.toggle-bubble-panel")

    private let model = BubbleModel()
    private var bubble: NSPanel?
    private var monitorPanel: KeyPanel?
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()

    func start() {
        ConfigStore.shared.$config
            .map(\.bubble.enabled)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in enabled ? self?.show() : self?.hide() }
            .store(in: &cancellables)
        DistributedNotificationCenter.default().addObserver(forName: Self.togglePanelNotification, object: nil, queue: .main) { [weak self] _ in
            self?.togglePanel()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, let bubble = self.bubble else { return }
            bubble.setFrameOrigin(self.clamped(bubble.frame.origin, size: bubble.frame.size))
        }
    }

    private func show() {
        guard bubble == nil else { return }
        let window = makePanel(NSPanel.self, size: NSSize(width: bubbleSize, height: bubbleSize))
        let host = NSHostingView(rootView: BubbleView(model: model))
        let handle = DragHandle(frame: NSRect(x: 0, y: 0, width: bubbleSize, height: bubbleSize))
        handle.onClick = { [weak self] in self?.togglePanel() }
        handle.onDragEnd = { [weak self] in self?.savePosition() }
        host.frame = handle.frame
        let container = NSView(frame: handle.frame)
        container.addSubview(host)
        container.addSubview(handle)
        window.contentView = container

        let cfg = ConfigStore.shared.snapshot.bubble
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let fallback = NSPoint(x: screen.maxX - bubbleSize - 16, y: screen.midY)
        let saved = cfg.x.flatMap { x in cfg.y.map { NSPoint(x: x, y: $0) } }
        window.setFrameOrigin(clamped(saved ?? fallback, size: window.frame.size))
        window.orderFrontRegardless()
        bubble = window

        model.refresh(details: false)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.model.refresh(details: self.monitorPanel?.isVisible == true)
        }
    }

    private func hide() {
        timer?.invalidate()
        timer = nil
        monitorPanel?.orderOut(nil)
        bubble?.orderOut(nil)
        bubble = nil
    }

    func togglePanel() {
        if let panel = monitorPanel, panel.isVisible {
            panel.orderOut(nil)
            return
        }
        guard let bubble else { return }
        let panel = monitorPanel ?? {
            let p = makePanel(KeyPanel.self, size: panelSize)
            p.onCancel = { [weak p] in p?.orderOut(nil) }
            p.contentView = NSHostingView(rootView: MonitorView(model: model) { [weak p] in p?.orderOut(nil) })
            monitorPanel = p
            return p
        }()
        let anchor = bubble.frame
        let screen = (bubble.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let x = anchor.midX > screen.midX ? anchor.minX - panelSize.width - 8 : anchor.maxX + 8
        panel.setFrameOrigin(clamped(NSPoint(x: x, y: anchor.maxY - panelSize.height), size: panelSize))
        model.refresh(details: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func makePanel<T: NSPanel>(_ type: T.Type, size: NSSize) -> T {
        let p = T(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        return p
    }

    private func clamped(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let center = NSPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        let screen = (NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main)?.visibleFrame ?? .zero
        return NSPoint(x: min(max(origin.x, screen.minX), screen.maxX - size.width),
                       y: min(max(origin.y, screen.minY), screen.maxY - size.height))
    }

    private func savePosition() {
        guard let bubble else { return }
        monitorPanel?.orderOut(nil)
        ConfigStore.shared.config.bubble.x = bubble.frame.origin.x
        ConfigStore.shared.config.bubble.y = bubble.frame.origin.y
    }
}
