// swift-tools-version: 6.0
import PackageDescription

// The window, TabManager (Phase 3) and the registries feature modules plug into.
// AppShell never imports a feature module: the app target installs features.
let package = Package(
    name: "AppShell",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AppShell", targets: ["AppShell"]),
    ],
    dependencies: [
        .package(path: "../BrowserCore"),
        .package(path: "../EngineKit"),
        .package(path: "../DesignSystem"),
    ],
    targets: [
        .target(
            name: "AppShell",
            dependencies: [
                .product(name: "BrowserCore", package: "BrowserCore"),
                .product(name: "EngineKit", package: "EngineKit"),
                .product(name: "DesignSystem", package: "DesignSystem"),
            ]
        ),
        .testTarget(name: "AppShellTests", dependencies: ["AppShell"]),
    ]
)
