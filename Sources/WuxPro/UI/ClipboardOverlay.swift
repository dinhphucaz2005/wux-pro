import AppKit
import SwiftUI

final class ClipboardOverlayController {
    static let shared = ClipboardOverlayController()

    private var panel: NSPanel?

    private init() {}

    func show() {
        ensurePanel()
        guard let panel = panel else { return }

        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouseLoc) } ?? NSScreen.main ?? NSScreen.screens[0]
        let vis = screen.visibleFrame

        let width: CGFloat = 420
        let height: CGFloat = 500

        // Position near cursor (Windows 11 style) clamped cleanly inside visible screen frame
        let x = max(vis.minX + 12, min(mouseLoc.x - width / 2, vis.maxX - width - 12))
        let y = max(vis.minY + 12, min(mouseLoc.y - height + 40, vis.maxY - height - 12))

        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func contains(axPoint: CGPoint) -> Bool {
        guard let panel = panel, panel.isVisible else { return false }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let cocoaPt = CGPoint(x: axPoint.x, y: primaryHeight - axPoint.y)
        return panel.frame.contains(cocoaPt)
    }

    private func ensurePanel() {
        if panel != nil { return }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        p.isMovableByWindowBackground = true

        let hosting = NSHostingView(rootView: ClipboardOverlayView(state: ClipboardManager.shared.uiState))
        p.contentView = hosting
        self.panel = p
    }
}

struct ClipboardOverlayView: View {
    @ObservedObject var state: ClipboardUIState

    var body: some View {
        ZStack {
            VisualEffectBackdrop(material: .hudWindow, blendingMode: .behindWindow)
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                )

            VStack(spacing: 0) {
                // Header
                HStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard.fill")
                        .foregroundStyle(Color.accentColor)
                    Text("Super Clipboard")
                        .font(.system(size: 13, weight: .semibold))
                    Text("(\(state.filteredItems.count))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") {
                        ClipboardManager.shared.clearUnpinned()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Button {
                        ClipboardManager.shared.dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 8)

                // Quick filter pills (All / Text / Images / Files / Pinned)
                HStack(spacing: 5) {
                    ForEach(ClipboardFilter.allCases) { f in
                        Button {
                            state.filter = f
                            state.selectedIndex = 0
                        } label: {
                            Text(f.rawValue)
                                .font(.system(size: 11, weight: state.filter == f ? .semibold : .regular))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(state.filter == f ? Color.accentColor : Color.white.opacity(0.08))
                                )
                                .foregroundColor(state.filter == f ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

                Divider().opacity(0.35)

                if state.filteredItems.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: emptyIconName)
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                        Text("Không có mục nào")
                            .font(.subheadline.weight(.medium))
                        Text("Copy văn bản, ảnh chụp màn hình hoặc tệp từ Finder/HyprFM để lưu tại đây.")
                            .font(.caption)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 24)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVStack(spacing: 6) {
                                ForEach(Array(state.filteredItems.enumerated()), id: \.element.id) { idx, item in
                                    ClipboardRowCard(
                                        item: item,
                                        index: idx,
                                        isSelected: idx == state.selectedIndex
                                    )
                                    .id(item.id)
                                    .onTapGesture {
                                        ClipboardManager.shared.paste(item: item)
                                    }
                                }
                            }
                            .padding(10)
                        }
                        .onChange(of: state.selectedIndex) { _, newIdx in
                            let list = state.filteredItems
                            if newIdx >= 0 && newIdx < list.count {
                                withAnimation(.easeOut(duration: 0.1)) {
                                    proxy.scrollTo(list[newIdx].id, anchor: .center)
                                }
                            }
                        }
                    }
                }

                Divider().opacity(0.35)

                // Footer hints
                HStack(spacing: 9) {
                    Text("↑↓/1-9: Chọn")
                    Text("←→: Lọc")
                    Text("Enter: Dán")
                    Text("P: Ghim")
                    Text("Del: Xoá")
                    Spacer()
                    Text("Esc")
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var emptyIconName: String {
        switch state.filter {
        case .images: return "photo"
        case .files: return "doc.on.doc"
        case .pinned: return "pin"
        default: return "clipboard"
        }
    }
}

private struct ClipboardRowCard: View {
    let item: ClipboardItem
    let index: Int
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // Shortcut number badge (1..9)
            Text(index < 9 ? "\(index + 1)" : "•")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .frame(width: 18, height: 18)
                .background(isSelected ? Color.accentColor : Color.white.opacity(0.1))
                .foregroundColor(isSelected ? .white : .secondary)
                .cornerRadius(5)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                switch item.kind {
                case .image:
                    imageContent
                case .files:
                    filesContent
                case .text:
                    Text(item.previewText)
                        .font(.system(size: 12))
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 5) {
                    kindBadge
                    Text(item.sourceAppName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("•")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Text(item.timestamp, style: .relative)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    if let sz = item.formattedByteSize, item.kind != .text {
                        Text("• \(sz)")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    } else if item.kind == .text, let count = item.text?.count {
                        Text("• \(count) chars")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
            }

            VStack(spacing: 6) {
                Button {
                    ClipboardManager.shared.togglePin(itemID: item.id)
                } label: {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11))
                        .foregroundColor(item.isPinned ? .orange : .secondary)
                }
                .buttonStyle(.plain)

                Button {
                    ClipboardManager.shared.delete(itemID: item.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? Color.accentColor.opacity(0.24) : Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? Color.accentColor : Color.white.opacity(0.08), lineWidth: isSelected ? 1.5 : 1)
        )
    }

    @ViewBuilder
    private var imageContent: some View {
        if let img = ClipboardManager.shared.image(for: item) {
            VStack(alignment: .leading, spacing: 3) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 92, alignment: .leading)
                    .cornerRadius(6)
                if let w = item.imageWidth, let h = item.imageHeight {
                    Text("PNG • \(w)×\(h) px")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            Text(item.previewText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var filesContent: some View {
        let paths = item.filePaths ?? []
        let existsCount = paths.filter { FileManager.default.fileExists(atPath: $0) }.count

        HStack(alignment: .center, spacing: 8) {
            if let thumb = ClipboardManager.shared.image(for: item) {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 44, height: 44)
                    .clipped()
                    .cornerRadius(6)
            } else {
                Image(nsImage: ClipboardManager.shared.fileIcon(for: item))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 34, height: 34)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.previewText)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let first = paths.first {
                    let parent = URL(fileURLWithPath: first).deletingLastPathComponent().path
                    Text(parent)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }

                if existsCount < paths.count {
                    Text(existsCount == 0 ? "File đã bị di chuyển/xoá" : "Chỉ còn \(existsCount)/\(paths.count) file")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var kindBadge: some View {
        switch item.kind {
        case .image:
            Text("IMG")
                .font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color.purple.opacity(0.35))
                .foregroundColor(.white)
                .cornerRadius(3)
        case .files:
            let n = item.filePaths?.count ?? 1
            Text(n > 1 ? "\(n) FILES" : "FILE")
                .font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color.blue.opacity(0.35))
                .foregroundColor(.white)
                .cornerRadius(3)
        case .text:
            EmptyView()
        }
    }
}
