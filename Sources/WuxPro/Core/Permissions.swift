import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ServiceManagement

struct ConflictApp: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleID: String
    let overlapNote: String
}

final class PermissionsManager: ObservableObject, @unchecked Sendable {
    static let shared = PermissionsManager()

    @Published private(set) var accessibilityGranted: Bool = false
    @Published private(set) var screenRecordingGranted: Bool = false
    @Published private(set) var runningConflicts: [ConflictApp] = []

    private var timer: Timer?

    private let knownConflicts: [ConflictApp] = [
        ConflictApp(id: "karabiner", name: "Karabiner-Elements", bundleID: "org.pqrs.Karabiner-Elements.Settings", overlapNote: "Keymap & Space rules"),
        ConflictApp(id: "karabiner-server", name: "Karabiner Console Server", bundleID: "org.pqrs.Karabiner-Console-User-Server", overlapNote: "Keymap & Space rules"),
        ConflictApp(id: "alttab", name: "AltTab", bundleID: "com.lwouis.alt-tab-macos", overlapNote: "Alt+Tab Window Switcher"),
        ConflictApp(id: "easymoveresize", name: "Easy Move+Resize", bundleID: "org.dmarcotte.Easy-Move-Resize", overlapNote: "Win + Drag Move/Resize"),
        ConflictApp(id: "linearmouse", name: "LinearMouse", bundleID: "com.lujjjh.LinearMouse", overlapNote: "Mouse wheel & side buttons")
    ]

    private init() {
        self.accessibilityGranted = AXIsProcessTrusted()
        self.screenRecordingGranted = CGPreflightScreenCaptureAccess()
        self.runningConflicts = detectConflicts()
    }

    func startMonitoring() {
        stopMonitoring()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let ax = AXIsProcessTrusted()
        let sr = CGPreflightScreenCaptureAccess()
        let conflicts = detectConflicts()

        DispatchQueue.main.async {
            let axChanged = self.accessibilityGranted != ax
            if axChanged { self.accessibilityGranted = ax }
            if self.screenRecordingGranted != sr { self.screenRecordingGranted = sr }
            if self.runningConflicts != conflicts { self.runningConflicts = conflicts }
            guard axChanged else { return }
            if ax {
                WuxLogger.shared.info("Permissions", "Accessibility granted — restarting unified EventTap")
                EventTapManager.shared.restart()
                MouseManager.shared.startMonitoring()
                TypingManager.shared.startMonitoring()
            } else {
                WuxLogger.shared.warn("Permissions", "Accessibility revoked — stopping EventTap and restoring system input settings")
                EventTapManager.shared.stop()
                MouseManager.shared.stopMonitoring()
                TypingManager.shared.stopMonitoring()
            }
        }
    }

    func detectConflicts() -> [ConflictApp] {
        let runningApps = NSWorkspace.shared.runningApplications
        let runningIDs = Set(runningApps.compactMap { $0.bundleIdentifier })
        var found: [ConflictApp] = []
        var seenNames = Set<String>()

        for item in knownConflicts {
            if runningIDs.contains(item.bundleID) {
                let key = item.name.contains("Karabiner") ? "Karabiner-Elements" : item.name
                if !seenNames.contains(key) {
                    seenNames.insert(key)
                    found.append(ConflictApp(
                        id: item.id,
                        name: key,
                        bundleID: item.bundleID,
                        overlapNote: item.overlapNote
                    ))
                }
            }
        }
        return found
    }

    func requestAccessibilityPrompt() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func requestScreenRecordingPrompt() {
        _ = CGRequestScreenCaptureAccess()
        openScreenRecordingSettings()
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Uses Apple's `tccutil` to purge stale Accessibility/ScreenCapture entries when System Settings UI is out of sync.
    func resetStaleTCCPermissions() {
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.phuc.wux-pro"
        DispatchQueue.global(qos: .userInitiated).async {
            for service in ["Accessibility", "ScreenCapture"] {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                proc.arguments = ["reset", service, bundleID]
                try? proc.run()
                proc.waitUntilExit()
            }
            WuxLogger.shared.info("Permissions", "Reset stale TCC entries for \(bundleID); prompting Accessibility")
            DispatchQueue.main.async {
                self.refresh()
                self.requestAccessibilityPrompt()
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
                WuxLogger.shared.info("Permissions", "Registered Launch at Login via SMAppService")
            } else {
                try SMAppService.mainApp.unregister()
                WuxLogger.shared.info("Permissions", "Unregistered Launch at Login")
            }
        } catch {
            WuxLogger.shared.warn("Permissions", "SMAppService toggle failed (expected if running unsigned outside /Applications): \(error.localizedDescription)")
        }
    }
}
