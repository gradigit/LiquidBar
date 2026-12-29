// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LiquidBar",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    targets: [
        .systemLibrary(name: "CWindowList"),
        .target(name: "LiquidScopeCore"),
        .executableTarget(name: "LiquidScope", dependencies: ["LiquidScopeCore"]),
        .executableTarget(
            name: "LiquidBar",
            dependencies: ["CWindowList"],
            path: "Sources/LiquidBar",
            resources: [
                .process("Resources"),
            ],
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
                .linkedFramework("IOKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ScreenCaptureKit"),
            ]
        ),
        .testTarget(
            name: "LiquidBarTests",
            dependencies: ["LiquidBar"]
        ),
    ]
)
