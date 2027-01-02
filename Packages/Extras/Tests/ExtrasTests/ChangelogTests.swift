import AppKit
import AppShell
import BrowserCore
import EngineKit
@testable import Extras
import Foundation
import SwiftUI
import Testing

@MainActor
@Test func changelogHostingFillsWindowOnOpenAndReopen() throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
    let changelog = Changelog(shell: shell, version: "0.0.7", defaults: defaults)

    func openAndCheckLayout() throws -> NSWindow {
        var presented: NSWindow?
        changelog.show { window in
            // Exercise real window ordering without displaying UI or taking focus.
            window.animationBehavior = .none
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.order(.below, relativeTo: 0)
            presented = window
        }
        let window = try #require(presented)
        defer { window.close() }
        #expect(window.isVisible)
        window.layoutIfNeeded()
        let hostingView = try #require(window.contentView as? NSHostingView<ChangelogView>)
        hostingView.layoutSubtreeIfNeeded()
        let expectedBounds = NSRect(x: 0, y: 0, width: 530, height: 570)
        #expect(window.frame.size == expectedBounds.size)
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(hostingView.sizingOptions.isEmpty)
        #expect(hostingView.safeAreaRegions.isEmpty)
        #expect(hostingView.bounds == expectedBounds)
        #expect(hostingView.convert(hostingView.bounds, to: nil) == expectedBounds)
        return window
    }

    let first = try openAndCheckLayout()
    #expect(!first.isVisible)
    let reopened = try openAndCheckLayout()
    #expect(reopened === first)
}

@MainActor
@Test func changelogPresentsOncePerMarketingVersion() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    func release(_ version: String) -> Changelog {
        Changelog(shell: nil, version: version, defaults: defaults)
    }
    let first = release("0.0.7")
    #expect(first.shouldPresent)
    first.markPresented()
    #expect(!release("0.0.7").shouldPresent)
    let next = release("0.0.8")
    #expect(next.shouldPresent)
    next.markPresented()
    #expect(!release("0.0.7").shouldPresent)
    #expect(!release("").shouldPresent)

    let registry = FeatureRegistry()
    next.install(in: registry)
    #expect(registry.commands.command("help.changelog")?.menu == .help)
    #expect(registry.commands.search("changelog").contains { $0.id == "help.changelog" })
}
