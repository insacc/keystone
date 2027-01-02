// swift-tools-version: 6.0
import Foundation
import PackageDescription

// EngineKit is the only module allowed to touch CEF.
//
// - `EngineKit`: pure Swift protocols, models and FakeEngine. Features depend on
//   this product only; it never links Chromium.
// - `EngineKitCEF`: the real engine (Swift adapters over the Objective-C++
//   `CEFBridge` target). Only the app targets link it.
//
// CEF lives in Vendor/cef/current (scripts/fetch-cef.sh); its path is derived
// from this file so the package works from any worktree.
let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // EngineKit
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repo
    .path
let cefRoot = "\(repoRoot)/Vendor/cef/current"

let package = Package(
    name: "EngineKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "EngineKit", targets: ["EngineKit"]),
        .library(name: "EngineKitCEF", targets: ["EngineKitCEF"]),
    ],
    targets: [
        .target(name: "EngineKit"),
        .target(
            name: "CEFBridge",
            cxxSettings: [
                .unsafeFlags(["-isystem", cefRoot, "-std=c++20", "-fno-rtti", "-fno-exceptions", "-fobjc-arc"]),
            ],
            linkerSettings: [
                .linkedFramework("Cocoa"),
                .unsafeFlags(["\(cefRoot)/build/libcef_dll_wrapper/libcef_dll_wrapper.a"]),
            ]
        ),
        .target(name: "Passkeys"),
        .target(name: "EngineKitCEF", dependencies: ["EngineKit", "CEFBridge", "Passkeys"]),
        // Compiled into the CEF helper apps (project.yml); a target here so it can be tested.
        .target(name: "AACTranscoder", linkerSettings: [.linkedFramework("AudioToolbox")]),
        .testTarget(name: "EngineKitTests", dependencies: ["EngineKit", "AACTranscoder", "Passkeys"]),
    ],
    cxxLanguageStandard: .cxx20
)
