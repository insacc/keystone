// swift-tools-version: 6.0
import PackageDescription

// Feature module. May depend on BrowserCore, EngineKit, AppShell, DesignSystem; never on another feature.
let package = Package(
    name: "Routing",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Routing", targets: ["Routing"]),
    ],
    dependencies: [
        .package(path: "../BrowserCore"),
        .package(path: "../EngineKit"),
        .package(path: "../AppShell"),
        .package(path: "../DesignSystem"),
    ],
    targets: [
        .target(
            name: "Routing",
            dependencies: [
                .product(name: "BrowserCore", package: "BrowserCore"),
                .product(name: "EngineKit", package: "EngineKit"),
                .product(name: "AppShell", package: "AppShell"),
                .product(name: "DesignSystem", package: "DesignSystem"),
            ]
        ),
        .testTarget(name: "RoutingTests", dependencies: ["Routing"]),
    ]
)
