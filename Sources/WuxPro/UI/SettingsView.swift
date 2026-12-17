import SwiftUI

struct SettingsView: View {
    @ObservedObject var store = ConfigStore.shared
    @ObservedObject var perms = PermissionsManager.shared
    @ObservedObject var mouseMgr = MouseManager.shared
    @ObservedObject var logger = WuxLogger.shared
    @State private var selectedTab: SettingsTab = .overview
    @State private var newTerminalBundleID: String = ""
    @State private var allDesktopsRefresh = 0

    enum SettingsTab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case keymap = "Keymap"
        case spaces = "Spaces & Snap"
        case dropdown = "Dropdown"
        case switcher = "Alt+Tab"
        case clipboard = "Clipboard"
        case mouse = "Mouse"
        case logs = "Logs"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .overview: return "gauge.with.dots.needle.67percent"
            case .keymap: return "keyboard"
            case .spaces: return "rectangle.3.group"
            case .dropdown: return "rectangle.topthird.inset.filled"
            case .switcher: return "macwindow.on.rectangle"
            case .clipboard: return "doc.on.clipboard"
            case .mouse: return "computermouse"
            case .logs: return "doc.text.magnifyingglass"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Fixed left sidebar (no NavigationSplitView glass overlap on macOS 26)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(SettingsTab.allCases) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: tab.icon)
                                .frame(width: 18)
                                .foregroundStyle(selectedTab == tab ? Color.white : Color.accentColor)
                            Text(tab.rawValue)
                                .font(.system(size: 13, weight: selectedTab == tab ? .semibold : .regular))
                                .foregroundStyle(selectedTab == tab ? Color.white : Color.primary)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(selectedTab == tab ? Color.accentColor : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(10)
            .frame(width: 188)
            .frame(maxHeight: .infinity)
            .background(Color(nsColor: .underPageBackgroundColor))

            Divider()

            // Opaque detail pane keyed by selectedTab so old AppKit controls never ghost or overlap
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    switch selectedTab {
                    case .overview: overviewTab
                    case .keymap: keymapTab
                    case .spaces: spacesAndDragTab
                    case .dropdown: dropdownTab
                    case .switcher: switcherTab
                    case .clipboard: clipboardTab
                    case .mouse: mouseTab
                    case .logs: logsTab
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(selectedTab)
            .transaction { $0.animation = nil }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .groupBoxStyle(SettingsCardStyle())
        .frame(minWidth: 780, minHeight: 540)
    }

    // MARK: - Overview

    private var overviewTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Windows UX ProMax (WUX Pro)")
                        .font(.title2.bold())
                    Text("All-in-One Windows / Hyprland UX engine for macOS")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Master Enabled", isOn: $store.config.general.enabled)
                    .toggleStyle(.switch)
            }

            Divider()

            GroupBox("Permissions (TCC)") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: perms.accessibilityGranted ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundColor(perms.accessibilityGranted ? .green : .red)
                        VStack(alignment: .leading) {
                            Text("Accessibility (Bắt buộc)").fontWeight(.medium)
                            Text("Cần cho CGEventTap (Keymap, Win+Drag, Alt+Tab, Mouse) và AXUIElement.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(perms.accessibilityGranted ? "Open Settings" : "Grant Access") {
                            if perms.accessibilityGranted {
                                perms.openAccessibilitySettings()
                            } else {
                                PermissionOnboarding.shared.show()
                            }
                        }
                    }

                    Divider()

                    HStack {
                        Image(systemName: perms.screenRecordingGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundColor(perms.screenRecordingGranted ? .green : .orange)
                        VStack(alignment: .leading) {
                            Text("Screen Recording (Tuỳ chọn)").fontWeight(.medium)
                            Text("Hiển thị ảnh thu nhỏ (thumbnail) trong Alt+Tab. Không cấp vẫn chạy tốt bằng icon ứng dụng.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(perms.screenRecordingGranted ? "Open Settings" : "Grant Access") {
                            perms.requestScreenRecordingPrompt()
                        }
                    }

                    if !perms.accessibilityGranted {
                        Divider()
                        HStack {
                            Text("System Settings đã bật nhưng WUX Pro vẫn báo chưa có quyền?")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("Reset Stale TCC") {
                                perms.resetStaleTCCPermissions()
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .padding(8)
            }

            if !perms.runningConflicts.isEmpty {
                GroupBox("Running Overlapping Utilities") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Các công cụ sau đang chạy song song và có thể gây nhân đôi phím tắt/drag nếu bật cùng lúc:")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        ForEach(perms.runningConflicts) { app in
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                Text(app.name).fontWeight(.medium)
                                Text("— \(app.overlapNote)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                        }
                    }
                    .padding(8)
                }
            }

            GroupBox("Modules & Startup") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Launch at Login", isOn: Binding(
                        get: { store.config.general.launchAtLogin },
                        set: { val in
                            store.config.general.launchAtLogin = val
                            PermissionsManager.shared.setLaunchAtLogin(val)
                        }
                    ))
                    Toggle("Show overlap warnings in Menu Bar", isOn: $store.config.general.showConflictWarnings)

                    HStack {
                        Text("Config file: \(ConfigStore.configURL.path)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset Defaults") {
                            store.resetDefaults()
                        }
                        Button("Restart Tap") {
                            EventTapManager.shared.restart()
                        }
                    }
                }
                .padding(8)
            }
        }
    }

    // MARK: - Keymap

    private var keymapTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Enable Windows Keymap Module", isOn: $store.config.keymap.enabled)
                .font(.headline)

            GroupBox("Keyboard & Clipboard") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Ctrl + Keys → Cmd + Keys (ngoài Terminal)", isOn: $store.config.keymap.ctrlToCmdOutsideTerminal)
                    Toggle("Terminal: Ctrl + Shift + C/V → Copy/Paste (giữ Ctrl+C làm SIGINT)", isOn: $store.config.keymap.terminalCtrlShiftCV)
                    Toggle("Word Nav & Delete (Ctrl + Arrows/Backspace/Del → Option + ...)", isOn: $store.config.keymap.wordNavCtrlArrows)
                    Toggle("Windows Home / End & Ctrl + Home / End", isOn: $store.config.keymap.homeEndLineNav)
                    Toggle("Ctrl + Left Click → Cmd + Left Click (ngoài Terminal)", isOn: $store.config.keymap.ctrlClickToCmdClick)
                }
                .padding(8)
            }

            GroupBox("System Shortcuts") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Alt + F4", selection: $store.config.keymap.altF4Behavior) {
                        ForEach(AltF4Behavior.allCases) { b in
                            Text(b.label).tag(b)
                        }
                    }

                    Toggle("Win + L → Lock Screen", isOn: $store.config.keymap.winLLockScreen)
                    Picker("Win + Shift + S", selection: $store.config.keymap.winShiftSBehavior) {
                        ForEach(WinShiftSBehavior.allCases) { b in
                            Text(b.label).tag(b)
                        }
                    }
                    Toggle("PrintScreen (F13) → Screenshot (Cmd+Shift+4)", isOn: $store.config.keymap.printScreenScreenshot)

                    Divider()

                    Toggle("Win + E → File Manager Command", isOn: $store.config.keymap.winEEnabled)
                    TextField("Win+E shell command", text: $store.config.keymap.winECommand)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())

                    Picker("Win + D", selection: $store.config.keymap.winDBehavior) {
                        ForEach(WinDBehavior.allCases) { b in
                            Text(b.label).tag(b)
                        }
                    }
                    if store.config.keymap.winDBehavior == .customCommand {
                        TextField("Win+D shell command", text: $store.config.keymap.winDCustomCommand)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())
                    }
                }
                .padding(8)
            }

            GroupBox("Low-Latency Typing & Text (Tắt delay & overhead macOS)") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Enable Low-Latency Typing Engine", isOn: $store.config.typing.enabled)
                        .fontWeight(.medium)
                    Toggle("Hook IOHID Key Repeat (giảm trễ giữ phím như Hyprland)", isOn: $store.config.typing.fastKeyRepeat)

                    SliderRow(
                        title: "Initial delay",
                        value: Binding(
                            get: { Double(store.config.typing.initialKeyRepeatMs) },
                            set: { store.config.typing.initialKeyRepeatMs = Int($0.rounded()) }
                        ),
                        range: 120...600, step: 15, format: "%.0f ms"
                    )
                    .disabled(!store.config.typing.fastKeyRepeat)

                    SliderRow(
                        title: "Repeat interval",
                        value: Binding(
                            get: { Double(store.config.typing.keyRepeatMs) },
                            set: { store.config.typing.keyRepeatMs = Int($0.rounded()) }
                        ),
                        range: 15...100, step: 5, format: "%.0f ms"
                    )
                    .disabled(!store.config.typing.fastKeyRepeat)

                    Toggle("Tắt Press-and-Hold popup dấu khi giữ phím (ApplePressAndHoldEnabled = false)", isOn: $store.config.typing.disablePressAndHold)
                    Toggle("Tắt Inline Prediction, SpellCheck, Smart Quotes & UI/Scroll animations", isOn: $store.config.typing.disableTextOverhead)
                    Toggle("Tắt Font Smoothing (CGFontRenderingFontSmoothingDisabled = 1)", isOn: $store.config.typing.disableFontSmoothing)

                    HStack(spacing: 8) {
                        Button("Ultra Fast (225 / 25ms)") {
                            store.config.typing.fastKeyRepeat = true
                            store.config.typing.initialKeyRepeatMs = 225
                            store.config.typing.keyRepeatMs = 25
                        }
                        Button("Hyprland Match (250 / 40ms)") {
                            store.config.typing.fastKeyRepeat = true
                            store.config.typing.initialKeyRepeatMs = 250
                            store.config.typing.keyRepeatMs = 40
                        }
                    }
                    .fixedSize()
                    let st = TypingManager.shared.readSystemTypingState()
                    Text("Live: \(st.initialRepeatMs)ms / \(st.keyRepeatMs)ms · PAH=\(st.pressAndHoldDisabled ? "OFF" : "ON")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Lưu ý: Key Repeat ăn ngay toàn hệ thống; các app Cocoa/Electron đang mở cần mở lại để nhận thiết lập PressAndHold/Text overhead mới.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
            }

            GroupBox("Terminal Bundle IDs (giữ nguyên Ctrl)") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(store.config.keymap.terminalBundleIDs, id: \.self) { bid in
                        HStack {
                            Text(bid).font(.caption.monospaced())
                            Spacer()
                            Button(role: .destructive) {
                                store.config.keymap.terminalBundleIDs.removeAll { $0 == bid }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    HStack {
                        TextField("Add bundle ID (e.g. com.example.term)", text: $newTerminalBundleID)
                            .textFieldStyle(.roundedBorder)
                        Button("Add") {
                            let trimmed = newTerminalBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty && !store.config.keymap.terminalBundleIDs.contains(trimmed) {
                                store.config.keymap.terminalBundleIDs.append(trimmed)
                                newTerminalBundleID = ""
                            }
                        }
                    }
                }
                .padding(8)
            }
        }
    }

    // MARK: - Spaces & Window Drag/Snap

    private var spacesAndDragTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Virtual Desktops / Space Manager (In-Process CGS)") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Enable Space Manager", isOn: $store.config.spaceManager.enabled).fontWeight(.medium)
                    Toggle("Win + Tab / Win + Shift + Tab → Cycle Spaces vòng tròn", isOn: $store.config.spaceManager.winTabCycleSpaces)
                    Toggle("Win + Left / Right → Switch adjacent Space", isOn: $store.config.spaceManager.winArrowsSwitchSpaces)
                    Toggle("Win + Up → Mission Control", isOn: $store.config.spaceManager.winUpMissionControl)
                    Toggle("Win + 1 … 9 → chuyển thẳng tới Space số 1 … 9 (bỏ qua nếu Space không tồn tại)", isOn: $store.config.spaceManager.winNumberSwitchSpaces)
                    Stepper("Wrap step delay: \(store.config.spaceManager.wrapStepDelayMs) ms", value: $store.config.spaceManager.wrapStepDelayMs, in: 20...150, step: 5)
                }
                .padding(8)
            }

            GroupBox("Window Move & Resize (Thay Easy Move+Resize)") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Enable Modifier + Left Drag (Move) & Right Drag (Resize)", isOn: $store.config.windowDrag.enabled).fontWeight(.medium)
                    Picker("Drag Modifier", selection: $store.config.windowDrag.modifier) {
                        ForEach(DragModifier.allCases) { m in
                            Text(m.label).tag(m)
                        }
                    }
                    Toggle("Bring window to front on drag", isOn: $store.config.windowDrag.bringToFrontOnDrag)
                }
                .padding(8)
            }

            GroupBox("Window Snapping") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Enable Window Snap shortcuts", isOn: $store.config.windowDrag.snapShortcutsEnabled)
                    Text("Phím tắt: Win + Alt + Left/Right (Nửa trái/phải), Win + Alt + Up/Return (Phóng to / Khôi phục), Win + Alt + Down (Khôi phục), Win + Alt + C (Căn giữa). Nếu tắt 'Win + Left/Right Switch Space' ở trên thì Win + Arrows sẽ Snap trực tiếp như Windows!")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Text("Snap gap: \(Int(store.config.windowDrag.snapGapPx)) px")
                        Slider(value: $store.config.windowDrag.snapGapPx, in: 0...24, step: 2)
                    }
                }
                .padding(8)
            }
        }
    }

    // MARK: - Switcher

    private var switcherTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Enable Alt+Tab Window Switcher", isOn: $store.config.switcher.enabled)
                .font(.headline)

            GroupBox("Switcher Behavior") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Show live thumbnails (ScreenCaptureKit)", isOn: $store.config.switcher.showThumbnails)
                    Toggle("Include windows on other Spaces", isOn: $store.config.switcher.includeAllSpaces)
                    Toggle("Include minimized windows", isOn: $store.config.switcher.includeMinimized)
                    Toggle("Only show windows on active monitor", isOn: $store.config.switcher.showOnlyActiveScreen)
                }
                .padding(8)
            }

            GroupBox("Shortcuts while HUD is open") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("• Alt + Tab / Right Arrow: Cửa sổ tiếp theo")
                    Text("• Alt + Shift + Tab / Left Arrow: Cửa sổ trước đó")
                    Text("• Q: Đóng cửa sổ đang chọn")
                    Text("• M: Thu nhỏ cửa sổ đang chọn")
                    Text("• Esc: Huỷ không chuyển")
                    Text("• Thả phím Alt / Enter / Click chuột: Chuyển tới cửa sổ đang chọn")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(8)
            }
        }
    }

    // MARK: - Clipboard

    private var clipboardTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Enable Super Clipboard (Win + V)", isOn: $store.config.clipboard.enabled)
                .font(.headline)

            GroupBox("Behavior") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Auto-paste (Cmd+V) immediately on select", isOn: $store.config.clipboard.autoPasteOnSelect)
                    Toggle("Capture copied images & screenshots (PNG + TIFF)", isOn: $store.config.clipboard.captureImages)
                    Toggle("Capture copied files & folders (Finder / HyprFM)", isOn: $store.config.clipboard.captureFiles)
                    Toggle("Auto-copy macOS screenshots & recordings (Win+Shift+S) into Clipboard", isOn: $store.config.clipboard.autoCaptureScreenshots)
                    Toggle("Ignore passwords & concealed items (1Password, Keychain)", isOn: $store.config.clipboard.ignorePasswordManagers)
                    Toggle("Delegate Win + V to Raycast Clipboard History instead", isOn: $store.config.clipboard.useRaycastClipboard)
                    Stepper("Max history items: \(store.config.clipboard.maxItems)", value: $store.config.clipboard.maxItems, in: 20...200, step: 10)

                    HStack {
                        Button("Open Super Clipboard Now") {
                            ClipboardManager.shared.showOverlay()
                        }
                        Button("Clear Unpinned History") {
                            ClipboardManager.shared.clearUnpinned()
                        }
                        Spacer()
                        Text("Saved: \(ClipboardManager.shared.itemCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
            }

            GroupBox("Shortcuts while Super Clipboard is open") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("• Win + V: Mở / đóng Super Clipboard ngay cạnh con trỏ chuột")
                    Text("• ↑ / ↓ hoặc Tab: Di chuyển mục đang chọn")
                    Text("• 1..9: Dán nhanh mục số 1 đến 9")
                    Text("• Enter hoặc Click chuột: Dán vào ứng dụng đang focus")
                    Text("• P: Ghim / Bỏ ghim mục đang chọn")
                    Text("• Backspace / Delete: Xoá mục đang chọn")
                    Text("• Esc hoặc Click ra ngoài: Đóng")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(8)
            }
        }
    }

    // MARK: - Mouse

    // MARK: - Dropdown Terminal

    private func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private var dropdownCandidates: [String] {
        var ids = [store.config.dropdown.appBundleID, "com.apple.Terminal"] + store.config.keymap.terminalBundleIDs
        var seen = Set<String>()
        ids = ids.filter { seen.insert($0).inserted && NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        return ids
    }

    private func chooseDropdownApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.message = "Chọn app dùng làm Dropdown (terminal hoặc bất kỳ app nào)"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        store.config.dropdown.appBundleID = id
    }

    private var dropdownTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Enable Dropdown Terminal (Win + Shift + Enter)", isOn: $store.config.dropdown.enabled)
                .font(.headline)

            GroupBox("App dùng làm Dropdown") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: store.config.dropdown.appBundleID) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                .resizable()
                                .frame(width: 32, height: 32)
                        }
                        Picker("", selection: $store.config.dropdown.appBundleID) {
                            ForEach(dropdownCandidates, id: \.self) { id in
                                Text(appName(id)).tag(id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                        Button("Chọn app khác…") { chooseDropdownApp() }
                        Spacer()
                    }
                    Text("Dùng được với bất kỳ app nào, không chỉ terminal. Dropdown dùng cửa sổ đầu tiên của app (tự mở app nếu chưa chạy).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
            }

            GroupBox("Kích thước (so với màn hình đang chứa con trỏ)") {
                VStack(alignment: .leading, spacing: 10) {
                    SliderRow(title: "Chiều cao", value: dropdownIntBinding(\.heightPercent), range: 20...100, step: 5, format: "%.0f %%")
                    SliderRow(title: "Chiều rộng", value: dropdownIntBinding(\.widthPercent), range: 40...100, step: 5, format: "%.0f %%")
                }
                .padding(8)
            }

            GroupBox("Hiện ở mọi workspace (không nhảy Space)") {
                VStack(alignment: .leading, spacing: 10) {
                    let bundleID = store.config.dropdown.appBundleID
                    let enabled = { _ = allDesktopsRefresh; return AllDesktops.isEnabled(bundleID: bundleID) }()
                    HStack(spacing: 8) {
                        Image(systemName: enabled ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundColor(enabled ? .green : .orange)
                        Text(enabled ? "\(appName(bundleID)) đã được gán vào All Desktops" : "\(appName(bundleID)) chưa gán All Desktops: hiện Dropdown sẽ nhảy sang Space chứa cửa sổ của app")
                            .font(.callout)
                    }
                    if !enabled {
                        Button("Bật All Desktops cho \(appName(bundleID))") {
                            AllDesktops.enable(bundleID: bundleID)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { allDesktopsRefresh += 1 }
                        }
                    }
                    Text("macOS không cho app ngoài chuyển cửa sổ của app khác sang Space khác, nên cách duy nhất là gán app vào All Desktops (giống Dock → Options → Assign To → All Desktops). Nút trên ghi vào cài đặt Spaces của macOS và khởi động lại Dock một lần (màn hình nháy ~2 giây). Gỡ lại bằng cùng menu trong Dock. Áp dụng cho mọi cửa sổ của app đó.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Bật / Tắt thử ngay") { DropdownTerminal.shared.toggle() }
                }
                .padding(8)
            }
        }
    }

    private func dropdownIntBinding(_ keyPath: WritableKeyPath<DropdownConfig, Int>) -> Binding<Double> {
        Binding(
            get: { Double(store.config.dropdown[keyPath: keyPath]) },
            set: { store.config.dropdown[keyPath: keyPath] = Int($0) }
        )
    }

    private func mouseIntBinding(_ keyPath: WritableKeyPath<MouseConfig, Int>) -> Binding<Double> {
        Binding(
            get: { Double(store.config.mouse[keyPath: keyPath]) },
            set: { store.config.mouse[keyPath: keyPath] = Int($0) }
        )
    }

    private var mouseTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Enable Mouse Tweaks (Thay LinearMouse)", isOn: $store.config.mouse.enabled)
                .font(.headline)

            GroupBox("Pointer Speed & Acceleration (Đồng bộ Hyprland / Windows)") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Tắt gia tốc chuột (Linear / Flat — giống Hyprland accel_profile = flat)", isOn: $store.config.mouse.disablePointerAcceleration)
                    Toggle("Ghi đè tốc độ chuột rời (Tracking speed)", isOn: $store.config.mouse.overridePointerSpeed)

                    SliderRow(title: "Pointer speed / DPI", value: $store.config.mouse.pointerSpeed, range: 0.25...5.0, step: 0.05, format: "%.2fx")
                        .disabled(!store.config.mouse.overridePointerSpeed)

                    HStack(spacing: 8) {
                        Button("0.69 macOS") {
                            store.config.mouse.overridePointerSpeed = true
                            store.config.mouse.pointerSpeed = 0.6875
                        }
                        Button("1.00 Flat") {
                            store.config.mouse.disablePointerAcceleration = true
                            store.config.mouse.overridePointerSpeed = true
                            store.config.mouse.pointerSpeed = 1.0
                        }
                        Button("1.75 Fast") {
                            store.config.mouse.disablePointerAcceleration = true
                            store.config.mouse.overridePointerSpeed = true
                            store.config.mouse.pointerSpeed = 1.75
                        }
                        Button("3.00 High DPI") {
                            store.config.mouse.disablePointerAcceleration = true
                            store.config.mouse.overridePointerSpeed = true
                            store.config.mouse.pointerSpeed = 3.0
                        }
                    }
                    .fixedSize()

                    let st = mouseMgr.liveState
                    Text(String(format: "Live: linear=%@ · accel=%.2f · mice=%d", st.linearScaling ? "ON" : "OFF", st.pointerSpeed, st.externalMouseCount))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
            }

            GroupBox("Scroll Wheel") {
                VStack(alignment: .leading, spacing: 10) {
                    SliderRow(title: "Tốc độ cuộn", value: $store.config.mouse.scrollSpeed, range: 0.25...5.0, step: 0.05, format: "%.2fx")
                    Text("1.00x = giữ nguyên tốc độ macOS. Chỉ áp dụng cho con lăn có nấc, Trackpad và Magic Mouse không bị đụng.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider()

                    Toggle("Smooth scroll: con lăn có nấc trượt mượt thay vì nhảy từng nấc (không ảnh hưởng Trackpad)", isOn: $store.config.mouse.smoothScroll)
                    SliderRow(title: "Độ dài trượt", value: mouseIntBinding(\.smoothScrollDurationMs), range: 50...400, step: 10, format: "%.0f ms")
                        .disabled(!store.config.mouse.smoothScroll)

                    Divider()

                    Toggle("Lọc tick cuộn ngược lẻ tẻ (chuột phát tick sai chiều, bị macOS khuếch đại thành nảy lên/xuống)", isOn: $store.config.mouse.filterReverseScroll)
                    SliderRow(title: "Cửa sổ lọc", value: mouseIntBinding(\.reverseScrollHoldMs), range: 50...400, step: 10, format: "%.0f ms")
                        .disabled(!store.config.mouse.filterReverseScroll)
                    Text("Tick ngược trong cửa sổ này sau một tick cùng chiều sẽ bị bỏ; từ \(store.config.mouse.reverseScrollConfirm) tick ngược liên tiếp trở lên được coi là đổi chiều thật. Không ảnh hưởng Trackpad.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
            }

            GroupBox("Side Buttons") {
                Toggle("Side buttons (Button 4/5) → Back (Cmd+[) / Forward (Cmd+])", isOn: $store.config.mouse.sideButtonsBackForward)
                    .padding(8)
            }
        }
    }

    // MARK: - Logs

    private var logsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Runtime Event Log").font(.headline)
                Spacer()
                Button("Clear") { logger.clear() }
            }
            GroupBox {
                if logger.entries.isEmpty {
                    Text("No log entries yet.")
                        .foregroundStyle(.secondary)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(logger.entries.reversed()) { entry in
                            Text(entry.formatted)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }
        }
    }
}

private struct SettingsCardStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            configuration.label
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            configuration.content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.primary.opacity(0.07))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
                )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .frame(width: 140, alignment: .leading)
            Slider(value: $value, in: range, step: step)
            Text(String(format: format, value))
                .monospacedDigit()
                .frame(width: 64, alignment: .trailing)
        }
    }
}
