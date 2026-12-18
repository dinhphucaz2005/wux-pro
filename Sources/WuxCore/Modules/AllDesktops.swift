import Foundation

/// macOS "Dock > Options > Assign To > All Desktops" lives in com.apple.spaces `app-bindings`.
/// It is the only way for a window owned by another app to follow you across Spaces without switching Space.
enum AllDesktops {
    private static let domain = "com.apple.spaces" as CFString
    private static let key = "app-bindings" as CFString

    static func isEnabled(bundleID: String) -> Bool {
        CFPreferencesAppSynchronize(domain)
        let bindings = CFPreferencesCopyAppValue(key, domain) as? [String: Any]
        return bindings?[bundleID] as? String == "AllSpaces"
    }

    /// Adds only this app's binding, keeps the others, then restarts the Dock once so it takes effect.
    static func enable(bundleID: String) {
        CFPreferencesAppSynchronize(domain)
        var bindings = (CFPreferencesCopyAppValue(key, domain) as? [String: Any]) ?? [:]
        bindings[bundleID] = "AllSpaces"
        CFPreferencesSetAppValue(key, bindings as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)

        let restart = Process()
        restart.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        restart.arguments = ["Dock"]
        try? restart.run()
        WuxLogger.shared.info("Dropdown", "Assigned \(bundleID) to All Desktops and restarted Dock")
    }
}
