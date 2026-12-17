import AppKit
import SwiftUI

final class PermissionOnboarding: @unchecked Sendable {
    static let shared = PermissionOnboarding()

    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "WUX Pro"
        win.isReleasedWhenClosed = false
        win.center()
        win.contentView = NSHostingView(rootView: PermissionOnboardingView { [weak self] in self?.close() })
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = win
    }

    private func close() {
        window?.close()
        window = nil
    }
}

struct PermissionOnboardingView: View {
    @ObservedObject var perms = PermissionsManager.shared
    let onClose: () -> Void
    @State private var showAdvanced = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: perms.accessibilityGranted ? "checkmark.shield.fill" : "hand.raised.fill")
                .font(.system(size: 44))
                .foregroundStyle(perms.accessibilityGranted ? .green : .accentColor)
                .padding(.top, 8)

            VStack(spacing: 6) {
                Text(perms.accessibilityGranted ? "Đã cấp quyền Accessibility" : "WUX Pro cần quyền Accessibility")
                    .font(.title3.bold())
                Text(perms.accessibilityGranted
                     ? "WUX Pro đang chạy trên thanh menu."
                     : "Để bắt phím tắt, kéo cửa sổ và lọc tick cuộn chuột, macOS yêu cầu bạn cho phép một lần.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if !perms.accessibilityGranted {
                VStack(alignment: .leading, spacing: 10) {
                    step(1, "Bấm “Cấp quyền”, rồi chọn “Mở Cài đặt hệ thống” trong hộp thoại của macOS.")
                    step(2, "Bật công tắc WUX Pro tại Quyền riêng tư & Bảo mật → Trợ năng.")
                    step(3, "Quay lại đây. Cửa sổ này tự đóng khi quyền có hiệu lực, không cần mở lại app.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))

                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Đang chờ quyền…").font(.caption).foregroundStyle(.secondary)
                }

                HStack {
                    Button("Để sau", action: onClose)
                    Spacer()
                    Button("Mở Cài đặt hệ thống") { perms.openAccessibilitySettings() }
                    Button("Cấp quyền") { perms.requestAccessibilityPrompt() }
                        .keyboardShortcut(.defaultAction)
                }

                DisclosureGroup("Đã bật mà vẫn báo thiếu quyền?", isExpanded: $showAdvanced) {
                    HStack {
                        Text("Xoá mục cũ trong danh sách quyền rồi cấp lại (thường gặp sau khi cài bản mới).")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Đặt lại quyền") { perms.resetStaleTCCPermissions() }.controlSize(.small)
                    }
                    .padding(.top, 4)
                }
                .font(.caption)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onChange(of: perms.accessibilityGranted) { _, granted in
            guard granted else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: onClose)
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)")
                .font(.caption.bold())
                .frame(width: 20, height: 20)
                .background(Color.accentColor.opacity(0.2), in: Circle())
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}
