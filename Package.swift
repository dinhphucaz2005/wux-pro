// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WuxPro",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "WuxPro", targets: ["WuxPro"]),
        .library(name: "WuxCore", type: .dynamic, targets: ["WuxCore"])
    ],
    targets: [
        .executableTarget(name: "WuxPro", path: "Sources/WuxPro"),
        .target(name: "CVirtualDisplay", path: "Sources/CVirtualDisplay"),
        .target(
            name: "WuxCore",
            dependencies: ["CVirtualDisplay"],
            path: "Sources/WuxCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Carbon")
            ]
        )
    ]
)
