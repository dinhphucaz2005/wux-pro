import Foundation

let frameworks = Bundle.main.privateFrameworksPath ?? Bundle.main.bundlePath + "/Contents/Frameworks"
let path = ProcessInfo.processInfo.environment["WUX_CORE"] ?? frameworks + "/libWuxCore.dylib"

guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL), let symbol = dlsym(handle, "wux_main") else {
    let reason = dlerror().map { String(cString: $0) } ?? "unknown"
    FileHandle.standardError.write(Data("WuxPro: cannot load core at \(path): \(reason)\n".utf8))
    exit(70)
}

typealias Entry = @convention(c) (Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
exit(unsafeBitCast(symbol, to: Entry.self)(CommandLine.argc, CommandLine.unsafeArgv))
