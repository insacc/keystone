// swift-tools-version: 6.0
import PackageDescription

// BrowserCore holds Keystone's data and state: no AppKit, no SwiftUI, no EngineKit.
// Persistence is SQLite through GRDB (numbered migrations, FTS5 history search).
let package = Package(
    name: "BrowserCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BrowserCore", targets: ["BrowserCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1"),
    ],
    targets: [
        .target(name: "BrowserCore", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "BrowserCoreTests", dependencies: ["BrowserCore"]),
    ]
)
