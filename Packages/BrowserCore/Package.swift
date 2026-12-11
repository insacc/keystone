// swift-tools-version: 6.0
import PackageDescription

// BrowserCore holds Keystone's data and state: no AppKit, no SwiftUI, no EngineKit.
// Phase 4 adds GRDB for SQLite persistence.
let package = Package(
    name: "BrowserCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BrowserCore", targets: ["BrowserCore"]),
    ],
    targets: [
        .target(name: "BrowserCore"),
        .testTarget(name: "BrowserCoreTests", dependencies: ["BrowserCore"]),
    ]
)
