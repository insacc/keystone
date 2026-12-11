// swift-tools-version: 6.0
import PackageDescription

// Feature module. May depend on BrowserCore, EngineKit, AppShell, DesignSystem; never on another feature.
let package = Package(
    name: "Protection",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Protection", targets: ["Protection"]),
    ],
    dependencies: [
        .package(path: "../BrowserCore"),
        .package(path: "../EngineKit"),
        .package(path: "../AppShell"),
        .package(path: "../DesignSystem"),
    ],
    targets: [
        // Brave's adblock-rust behind a C interface; built by scripts/build-adblock.sh.
        .binaryTarget(name: "AdblockFFI", path: "Vendor/AdblockFFI.xcframework"),
        .target(
            name: "Protection",
            dependencies: [
                "AdblockFFI",
                .product(name: "BrowserCore", package: "BrowserCore"),
                .product(name: "EngineKit", package: "EngineKit"),
                .product(name: "AppShell", package: "AppShell"),
                .product(name: "DesignSystem", package: "DesignSystem"),
            ]
        ),
        .testTarget(name: "ProtectionTests", dependencies: ["Protection"]),
    ]
)
