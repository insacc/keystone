// swift-tools-version: 6.0
import PackageDescription

// EngineKit is the only module allowed to touch CEF. It exposes Swift protocols;
// the Objective-C++ wrapper over CEF (Vendor/cef/current) arrives in Phases 1-2.
let package = Package(
    name: "EngineKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "EngineKit", targets: ["EngineKit"]),
    ],
    targets: [
        .target(name: "EngineKit"),
        .testTarget(name: "EngineKitTests", dependencies: ["EngineKit"]),
    ]
)
