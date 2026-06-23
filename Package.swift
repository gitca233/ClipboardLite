// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClipboardLite",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ClipboardLite", targets: ["ClipboardLite"])
    ],
    targets: [
        .executableTarget(
            name: "ClipboardLite",
            path: "Sources/ClipboardLite",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices")
            ]
        )
    ]
)
