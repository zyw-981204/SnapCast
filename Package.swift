// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SnapCast",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "SnapCastCore",
            targets: ["SnapCastCore"]
        ),
        .executable(
            name: "SnapCast",
            targets: ["SnapCast"]
        )
    ],
    targets: [
        .target(
            name: "SnapCastCore",
            path: "Sources/SnapCastCore",
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Vision"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "SnapCast",
            dependencies: ["SnapCastCore"],
            path: "Sources/SnapCast",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo")
            ]
        ),
        .testTarget(
            name: "SnapCastTests",
            dependencies: ["SnapCastCore"],
            path: "Tests/SnapCastTests"
        )
    ]
)
