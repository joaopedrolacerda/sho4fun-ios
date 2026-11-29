// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Shot4Fun",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .executable(name: "Shot4Fun", targets: ["Shot4Fun"]),
    ],
    targets: [
        .executableTarget(
            name: "Shot4Fun",
            path: "Sources/Shot4Fun",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
    ]
)
