import Foundation

enum AltF4Behavior: String, Codable, CaseIterable, Identifiable {
    case quit = "quit"
    case closeWindow = "closeWindow"
    case disabled = "disabled"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .quit: return "Quit App (Cmd+Q)"
        case .closeWindow: return "Close Window (Cmd+W)"
        case .disabled: return "Disabled"
        }
    }
}

enum WinDBehavior: String, Codable, CaseIterable, Identifiable {
    case raycast = "raycast"
    case showDesktop = "showDesktop"
    case customCommand = "customCommand"
    case disabled = "disabled"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .raycast: return "Open Raycast"
        case .showDesktop: return "Show Desktop (Mission Control)"
        case .customCommand: return "Custom Shell Command"
        case .disabled: return "Disabled"
        }
    }
}

enum WinShiftSBehavior: String, Codable, CaseIterable, Identifiable {
    case toolbar = "toolbar"
    case clipboardArea = "clipboardArea"
    case selection = "selection"
    case disabled = "disabled"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .toolbar: return "Thanh chụp / quay màn hình (Cmd+Shift+5)"
        case .clipboardArea: return "Snip vùng → Clipboard (Cmd+Ctrl+Shift+4)"
        case .selection: return "Chụp vùng → File (Cmd+Shift+4)"
        case .disabled: return "Disabled"
        }
    }
}

enum DragModifier: String, Codable, CaseIterable, Identifiable {
    case cmd = "cmd"
    case cmdCtrl = "cmdCtrl"
    case opt = "opt"
    case cmdOpt = "cmdOpt"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .cmd: return "Win / Cmd"
        case .cmdCtrl: return "Win + Ctrl"
        case .opt: return "Alt / Option"
        case .cmdOpt: return "Win + Alt"
        }
    }
}

struct GeneralConfig: Codable, Equatable {
    var enabled: Bool = true
    var launchAtLogin: Bool = false
    var showConflictWarnings: Bool = true
}

struct KeymapConfig: Codable, Equatable {
    var enabled: Bool = true
    var ctrlToCmdOutsideTerminal: Bool = true
    var terminalCtrlShiftCV: Bool = true
    var wordNavCtrlArrows: Bool = true
    var homeEndLineNav: Bool = true
    var ctrlClickToCmdClick: Bool = true
    var altF4Behavior: AltF4Behavior = .quit
    var winEEnabled: Bool = true
    var winECommand: String = "if pgrep -f '/Applications/HyprFM.app/Contents/MacOS/HyprFM' >/dev/null; then /Applications/HyprFM.app/Contents/MacOS/HyprFM; fi; open -a /Applications/HyprFM.app"
    var winDBehavior: WinDBehavior = .raycast
    var winDCustomCommand: String = "open -a '/Applications/Raycast.app'"
    var winLLockScreen: Bool = true
    var winShiftSBehavior: WinShiftSBehavior = .clipboardArea
    var printScreenScreenshot: Bool = true
    var terminalBundleIDs: [String] = [
        "net.kovidgoyal.kitty",
        "dev.gorex.app",
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "com.github.wez.wezterm",
        "org.alacritty"
    ]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = KeymapConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        ctrlToCmdOutsideTerminal = try c.decodeIfPresent(Bool.self, forKey: .ctrlToCmdOutsideTerminal) ?? d.ctrlToCmdOutsideTerminal
        terminalCtrlShiftCV = try c.decodeIfPresent(Bool.self, forKey: .terminalCtrlShiftCV) ?? d.terminalCtrlShiftCV
        wordNavCtrlArrows = try c.decodeIfPresent(Bool.self, forKey: .wordNavCtrlArrows) ?? d.wordNavCtrlArrows
        homeEndLineNav = try c.decodeIfPresent(Bool.self, forKey: .homeEndLineNav) ?? d.homeEndLineNav
        ctrlClickToCmdClick = try c.decodeIfPresent(Bool.self, forKey: .ctrlClickToCmdClick) ?? d.ctrlClickToCmdClick
        altF4Behavior = try c.decodeIfPresent(AltF4Behavior.self, forKey: .altF4Behavior) ?? d.altF4Behavior
        winEEnabled = try c.decodeIfPresent(Bool.self, forKey: .winEEnabled) ?? d.winEEnabled
        winECommand = try c.decodeIfPresent(String.self, forKey: .winECommand) ?? d.winECommand
        winDBehavior = try c.decodeIfPresent(WinDBehavior.self, forKey: .winDBehavior) ?? d.winDBehavior
        winDCustomCommand = try c.decodeIfPresent(String.self, forKey: .winDCustomCommand) ?? d.winDCustomCommand
        winLLockScreen = try c.decodeIfPresent(Bool.self, forKey: .winLLockScreen) ?? d.winLLockScreen
        winShiftSBehavior = try c.decodeIfPresent(WinShiftSBehavior.self, forKey: .winShiftSBehavior) ?? d.winShiftSBehavior
        printScreenScreenshot = try c.decodeIfPresent(Bool.self, forKey: .printScreenScreenshot) ?? d.printScreenScreenshot
        terminalBundleIDs = try c.decodeIfPresent([String].self, forKey: .terminalBundleIDs) ?? d.terminalBundleIDs
    }
}

struct SpaceManagerConfig: Codable, Equatable {
    var enabled: Bool = true
    var winTabCycleSpaces: Bool = true
    var winArrowsSwitchSpaces: Bool = true
    var winUpMissionControl: Bool = true
    var winNumberSwitchSpaces: Bool = true
    var wrapStepDelayMs: Int = 55

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SpaceManagerConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        winTabCycleSpaces = try c.decodeIfPresent(Bool.self, forKey: .winTabCycleSpaces) ?? d.winTabCycleSpaces
        winArrowsSwitchSpaces = try c.decodeIfPresent(Bool.self, forKey: .winArrowsSwitchSpaces) ?? d.winArrowsSwitchSpaces
        winUpMissionControl = try c.decodeIfPresent(Bool.self, forKey: .winUpMissionControl) ?? d.winUpMissionControl
        winNumberSwitchSpaces = try c.decodeIfPresent(Bool.self, forKey: .winNumberSwitchSpaces) ?? d.winNumberSwitchSpaces
        wrapStepDelayMs = try c.decodeIfPresent(Int.self, forKey: .wrapStepDelayMs) ?? d.wrapStepDelayMs
    }
}

struct WindowDragConfig: Codable, Equatable {
    var enabled: Bool = true
    var modifier: DragModifier = .cmd
    var bringToFrontOnDrag: Bool = true
    var snapShortcutsEnabled: Bool = true
    var snapGapPx: Double = 6.0
}

struct SwitcherConfig: Codable, Equatable {
    var enabled: Bool = true
    var showThumbnails: Bool = true
    var includeAllSpaces: Bool = true
    var includeMinimized: Bool = true
    var showOnlyActiveScreen: Bool = false
}

struct MouseConfig: Codable, Equatable {
    var enabled: Bool = true
    var sideButtonsBackForward: Bool = true
    var disablePointerAcceleration: Bool = true
    var overridePointerSpeed: Bool = true
    var pointerSpeed: Double = 1.0
    /// Drop isolated opposite-direction wheel ticks (faulty notched wheels) before macOS scroll acceleration amplifies them.
    var smoothScroll: Bool = true
    var smoothScrollDurationMs: Int = 150
    var scrollSpeed: Double = 1.0
    var filterReverseScroll: Bool = true
    var reverseScrollHoldMs: Int = 150
    var reverseScrollConfirm: Int = 3

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MouseConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        sideButtonsBackForward = try c.decodeIfPresent(Bool.self, forKey: .sideButtonsBackForward) ?? d.sideButtonsBackForward
        disablePointerAcceleration = try c.decodeIfPresent(Bool.self, forKey: .disablePointerAcceleration) ?? d.disablePointerAcceleration
        overridePointerSpeed = try c.decodeIfPresent(Bool.self, forKey: .overridePointerSpeed) ?? d.overridePointerSpeed
        pointerSpeed = try c.decodeIfPresent(Double.self, forKey: .pointerSpeed) ?? d.pointerSpeed
        smoothScroll = try c.decodeIfPresent(Bool.self, forKey: .smoothScroll) ?? d.smoothScroll
        smoothScrollDurationMs = try c.decodeIfPresent(Int.self, forKey: .smoothScrollDurationMs) ?? d.smoothScrollDurationMs
        scrollSpeed = try c.decodeIfPresent(Double.self, forKey: .scrollSpeed) ?? d.scrollSpeed
        filterReverseScroll = try c.decodeIfPresent(Bool.self, forKey: .filterReverseScroll) ?? d.filterReverseScroll
        reverseScrollHoldMs = try c.decodeIfPresent(Int.self, forKey: .reverseScrollHoldMs) ?? d.reverseScrollHoldMs
        reverseScrollConfirm = try c.decodeIfPresent(Int.self, forKey: .reverseScrollConfirm) ?? d.reverseScrollConfirm
    }
}

struct TypingConfig: Codable, Equatable {
    var enabled: Bool = true
    var fastKeyRepeat: Bool = true
    var initialKeyRepeatMs: Int = 225
    var keyRepeatMs: Int = 25
    var disablePressAndHold: Bool = true
    var disableTextOverhead: Bool = true
    var disableFontSmoothing: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TypingConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        fastKeyRepeat = try c.decodeIfPresent(Bool.self, forKey: .fastKeyRepeat) ?? d.fastKeyRepeat
        initialKeyRepeatMs = try c.decodeIfPresent(Int.self, forKey: .initialKeyRepeatMs) ?? d.initialKeyRepeatMs
        keyRepeatMs = try c.decodeIfPresent(Int.self, forKey: .keyRepeatMs) ?? d.keyRepeatMs
        disablePressAndHold = try c.decodeIfPresent(Bool.self, forKey: .disablePressAndHold) ?? d.disablePressAndHold
        disableTextOverhead = try c.decodeIfPresent(Bool.self, forKey: .disableTextOverhead) ?? d.disableTextOverhead
        disableFontSmoothing = try c.decodeIfPresent(Bool.self, forKey: .disableFontSmoothing) ?? d.disableFontSmoothing
    }
}

struct ClipboardConfig: Codable, Equatable {
    var enabled: Bool = true
    var useRaycastClipboard: Bool = false
    var autoPasteOnSelect: Bool = true
    var captureImages: Bool = true
    var captureFiles: Bool = true
    var autoCaptureScreenshots: Bool = true
    var ignorePasswordManagers: Bool = true
    var maxItems: Int = 80

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ClipboardConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        useRaycastClipboard = try c.decodeIfPresent(Bool.self, forKey: .useRaycastClipboard) ?? d.useRaycastClipboard
        autoPasteOnSelect = try c.decodeIfPresent(Bool.self, forKey: .autoPasteOnSelect) ?? d.autoPasteOnSelect
        captureImages = try c.decodeIfPresent(Bool.self, forKey: .captureImages) ?? d.captureImages
        captureFiles = try c.decodeIfPresent(Bool.self, forKey: .captureFiles) ?? d.captureFiles
        autoCaptureScreenshots = try c.decodeIfPresent(Bool.self, forKey: .autoCaptureScreenshots) ?? d.autoCaptureScreenshots
        ignorePasswordManagers = try c.decodeIfPresent(Bool.self, forKey: .ignorePasswordManagers) ?? d.ignorePasswordManagers
        maxItems = try c.decodeIfPresent(Int.self, forKey: .maxItems) ?? d.maxItems
    }
}

struct DropdownConfig: Codable, Equatable {
    var enabled: Bool = true
    var appBundleID: String = "com.apple.Terminal"
    var heightPercent: Int = 45
    var widthPercent: Int = 100

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DropdownConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        appBundleID = try c.decodeIfPresent(String.self, forKey: .appBundleID) ?? d.appBundleID
        heightPercent = try c.decodeIfPresent(Int.self, forKey: .heightPercent) ?? d.heightPercent
        widthPercent = try c.decodeIfPresent(Int.self, forKey: .widthPercent) ?? d.widthPercent
    }
}

struct BuildConfig: Codable, Equatable {
    var slots: Int = 1
    var jobs: Int = 8
    var minFreeDiskGB: Int = 20
    var niceness: Int = 10

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BuildConfig()
        slots = try c.decodeIfPresent(Int.self, forKey: .slots) ?? d.slots
        jobs = try c.decodeIfPresent(Int.self, forKey: .jobs) ?? d.jobs
        minFreeDiskGB = try c.decodeIfPresent(Int.self, forKey: .minFreeDiskGB) ?? d.minFreeDiskGB
        niceness = try c.decodeIfPresent(Int.self, forKey: .niceness) ?? d.niceness
    }
}

/// The Claude session this Mac keeps waiting for the user's other machines.
struct ClusterConfig: Codable, Equatable {
    var enabled: Bool = true
    var name: String = "mac-mini-worker"
    var repository: String = "~/StudioProjects/personal/pulse-craft"
    var directory: String = "~/StudioProjects/personal/pc-cluster/dispatch"
    var capacity: Int = 4

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ClusterConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        repository = try c.decodeIfPresent(String.self, forKey: .repository) ?? d.repository
        directory = try c.decodeIfPresent(String.self, forKey: .directory) ?? d.directory
        capacity = try c.decodeIfPresent(Int.self, forKey: .capacity) ?? d.capacity
    }
}

struct BubbleConfig: Codable, Equatable {
    var enabled: Bool = true
    var x: Double?
    var y: Double?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        x = try c.decodeIfPresent(Double.self, forKey: .x)
        y = try c.decodeIfPresent(Double.self, forKey: .y)
    }
}

struct WuxConfig: Codable, Equatable {
    var version: Int = 1
    var general: GeneralConfig = GeneralConfig()
    var keymap: KeymapConfig = KeymapConfig()
    var spaceManager: SpaceManagerConfig = SpaceManagerConfig()
    var windowDrag: WindowDragConfig = WindowDragConfig()
    var switcher: SwitcherConfig = SwitcherConfig()
    var mouse: MouseConfig = MouseConfig()
    var typing: TypingConfig = TypingConfig()
    var clipboard: ClipboardConfig = ClipboardConfig()
    var dropdown: DropdownConfig = DropdownConfig()
    var build: BuildConfig = BuildConfig()
    var bubble: BubbleConfig = BubbleConfig()
    var cluster: ClusterConfig = ClusterConfig()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WuxConfig()
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? d.version
        general = try c.decodeIfPresent(GeneralConfig.self, forKey: .general) ?? d.general
        keymap = try c.decodeIfPresent(KeymapConfig.self, forKey: .keymap) ?? d.keymap
        spaceManager = try c.decodeIfPresent(SpaceManagerConfig.self, forKey: .spaceManager) ?? d.spaceManager
        windowDrag = try c.decodeIfPresent(WindowDragConfig.self, forKey: .windowDrag) ?? d.windowDrag
        switcher = try c.decodeIfPresent(SwitcherConfig.self, forKey: .switcher) ?? d.switcher
        mouse = try c.decodeIfPresent(MouseConfig.self, forKey: .mouse) ?? d.mouse
        typing = try c.decodeIfPresent(TypingConfig.self, forKey: .typing) ?? d.typing
        clipboard = try c.decodeIfPresent(ClipboardConfig.self, forKey: .clipboard) ?? d.clipboard
        dropdown = try c.decodeIfPresent(DropdownConfig.self, forKey: .dropdown) ?? d.dropdown
        build = try c.decodeIfPresent(BuildConfig.self, forKey: .build) ?? d.build
        bubble = try c.decodeIfPresent(BubbleConfig.self, forKey: .bubble) ?? d.bubble
        cluster = try c.decodeIfPresent(ClusterConfig.self, forKey: .cluster) ?? d.cluster
    }
}

final class ConfigStore: ObservableObject, @unchecked Sendable {
    static let shared = ConfigStore()

    static var configDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/wux-pro", isDirectory: true)
    }

    static var configURL: URL {
        configDirectory.appendingPathComponent("config.json")
    }

    private let lock = NSLock()
    private var _snapshot: WuxConfig = WuxConfig()

    @Published var config: WuxConfig {
        didSet {
            lock.lock()
            _snapshot = config
            lock.unlock()
            save()
        }
    }

    var snapshot: WuxConfig {
        lock.lock()
        defer { lock.unlock() }
        return _snapshot
    }

    private init() {
        let loaded = Self.loadFromDisk() ?? WuxConfig()
        self._snapshot = loaded
        self.config = loaded
        if !FileManager.default.fileExists(atPath: Self.configURL.path) {
            save()
        }
    }

    private static func loadFromDisk() -> WuxConfig? {
        guard let data = try? Data(contentsOf: configURL) else { return nil }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(WuxConfig.self, from: data)
        } catch {
            WuxLogger.shared.warn("Config", "Failed to decode config.json, using defaults: \(error.localizedDescription)")
            return nil
        }
    }

    func reload() {
        if let loaded = Self.loadFromDisk() {
            DispatchQueue.main.async {
                self.config = loaded
            }
        }
    }

    func save() {
        let cfg = snapshot
        do {
            try FileManager.default.createDirectory(at: Self.configDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(cfg)
            try data.write(to: Self.configURL, options: .atomic)
        } catch {
            WuxLogger.shared.error("Config", "Failed to save config.json: \(error.localizedDescription)")
        }
    }

    func resetDefaults() {
        DispatchQueue.main.async {
            self.config = WuxConfig()
        }
    }
}
