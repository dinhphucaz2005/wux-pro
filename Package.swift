// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WuxPro",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "WuxPro", targets: ["WuxPro"])
    ],
    targets: [
        .executableTarget(
            name: "WuxPro",
            path: "Sources/WuxPro",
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
