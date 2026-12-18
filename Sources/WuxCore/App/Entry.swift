import AppKit

@_cdecl("wux_main")
public func wuxMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32 {
    let args = (0..<Int(argc)).compactMap { argv[$0].map { String(cString: $0) } }
    if let code = handleCLI(args) { return code }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
    return 0
}
