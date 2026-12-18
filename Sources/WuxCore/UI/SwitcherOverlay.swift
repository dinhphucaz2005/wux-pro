import AppKit
import SwiftUI

final class SwitcherOverlayController {
    static let shared = SwitcherOverlayController()

    static let cardWidth: CGFloat = 188
    static let cardHeight: CGFloat = 154
    static let cardSpacing: CGFloat = 14
    static let horizontalPadding: CGFloat = 18
    static let minPanelWidth: CGFloat = 480

    private var panel: NSPanel?

    private init() {}

    static func columnCount(for itemCount: Int, screenWidth: CGFloat) -> Int {
        let usable = max(cardWidth, screenWidth - 120 - horizontalPadding * 2)
        let maxPerRow = max(1, min(6, Int((usable + cardSpacing) / (cardWidth + cardSpacing))))
        return max(1, min(itemCount, maxPerRow))
    }

    func show() {
        ensurePanel()
        guard let panel = panel else { return }

        let targetScreen: NSScreen = {
            let mouseLoc = NSEvent.mouseLocation
            return NSScreen.screens.first { $0.frame.contains(mouseLoc) } ?? NSScreen.main ?? NSScreen.screens[0]
        }()

        let total = max(1, WindowSwitcher.shared.uiState.items.count)
        let cols = Self.columnCount(for: total, screenWidth: targetScreen.visibleFrame.width)
        let totalRows = Int(ceil(Double(total) / Double(cols)))
        let visibleRows = max(1, min(totalRows, 3))

        let contentWidth = CGFloat(cols) * Self.cardWidth
            + CGFloat(max(0, cols - 1)) * Self.cardSpacing
            + Self.horizontalPadding * 2
        let width = max(Self.minPanelWidth, contentWidth)

        let height = CGFloat(visibleRows) * Self.cardHeight
            + CGFloat(max(0, visibleRows - 1)) * Self.cardSpacing
            + 78

        let clampedWidth = min(targetScreen.visibleFrame.width - 60, width)
        let clampedHeight = min(targetScreen.visibleFrame.height - 80, height)

        let x = targetScreen.visibleFrame.midX - clampedWidth / 2
        let y = targetScreen.visibleFrame.midY - clampedHeight / 2
        panel.setFrame(NSRect(x: x, y: y, width: clampedWidth, height: clampedHeight), display: true)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func ensurePanel() {
        if panel != nil { return }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 240),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        p.isMovable = false

        let hosting = NSHostingView(rootView: SwitcherOverlayView(state: WindowSwitcher.shared.uiState))
        p.contentView = hosting
        self.panel = p
    }
}

struct VisualEffectBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 18
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

struct SwitcherOverlayView: View {
    @ObservedObject var state: WindowSwitcherState

    private var gridColumns: [GridItem] {
        let screenW = NSScreen.main?.visibleFrame.width ?? 1440
        let cols = SwitcherOverlayController.columnCount(for: max(1, state.items.count), screenWidth: screenW)
        return Array(
            repeating: GridItem(.fixed(SwitcherOverlayController.cardWidth), spacing: SwitcherOverlayController.cardSpacing),
            count: cols
        )
    }

    var body: some View {
        ZStack {
            VisualEffectBackdrop(material: .hudWindow, blendingMode: .behindWindow)
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                )

            VStack(spacing: 10) {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: gridColumns, alignment: .center, spacing: SwitcherOverlayController.cardSpacing) {
                        ForEach(Array(state.items.enumerated()), id: \.element.id) { idx, item in
                            SwitcherCard(item: item, isSelected: idx == state.selectedIndex)
                                .onTapGesture {
                                    WindowSwitcher.shared.selectAndCommit(index: idx)
                                }
                        }
                    }
                    .padding(.horizontal, SwitcherOverlayController.horizontalPadding)
                    .padding(.top, 16)
                    .padding(.bottom, 4)
                }

                Divider()
                    .opacity(0.25)
                    .padding(.horizontal, 14)

                HStack(spacing: 12) {
                    footerHint("arrow.left.arrow.right", "Tab: Chọn")
                    footerHint("xmark.circle", "Q: Đóng")
                    footerHint("minus.circle", "M: Thu nhỏ")
                    footerHint("escape", "Esc: Huỷ")
                    Spacer(minLength: 8)
                    Text("WUX Pro")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 12)
            }
        }
        .transaction { $0.animation = nil }
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private func footerHint(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 10))
            Text(text)
                .font(.system(size: 10.5))
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct SwitcherCard: View {
    let item: SwitcherWindowItem
    let isSelected: Bool

    private let thumbWidth: CGFloat = SwitcherOverlayController.cardWidth - 16
    private let thumbHeight: CGFloat = 102

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 9)
                    .fill(Color.black.opacity(0.36))

                if let thumb = item.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: thumbWidth, height: thumbHeight)
                        .clipped()
                } else {
                    Image(nsImage: item.icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 52, height: 52)
                        .opacity(item.isMinimized ? 0.55 : 0.95)
                }

                if item.isMinimized {
                    VStack {
                        HStack {
                            Spacer()
                            Text("MIN")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.85))
                                .foregroundColor(.black)
                                .cornerRadius(4)
                                .padding(6)
                        }
                        Spacer()
                    }
                }
            }
            .frame(width: thumbWidth, height: thumbHeight)
            .clipShape(RoundedRectangle(cornerRadius: 9))

            HStack(spacing: 6) {
                Image(nsImage: item.icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(item.appName)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(width: thumbWidth, alignment: .leading)
        }
        .padding(8)
        .frame(width: SwitcherOverlayController.cardWidth, height: SwitcherOverlayController.cardHeight)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isSelected ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isSelected ? Color.accentColor : Color.white.opacity(0.10), lineWidth: isSelected ? 2 : 1)
        )
        .clipped()
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }
}
