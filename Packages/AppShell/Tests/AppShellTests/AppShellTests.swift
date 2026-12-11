import AppKit
@testable import AppShell
import DesignSystem
import Testing

@MainActor
private struct SampleFeature: KeystoneFeature {
    static let id = "sample"
    func register(in registry: FeatureRegistry) {}
}

@MainActor
@Test func registryRecordsInstalledFeatures() {
    let registry = FeatureRegistry()
    registry.install(SampleFeature())
    #expect(registry.installedFeatureIDs == ["sample"])
    #expect(registry.isInstalled("sample"))
    #expect(!registry.isInstalled("other"))
}

@MainActor
@Test func mainWindowHidesTitleBarOverFullSizeContent() throws {
    let controller = MainWindowController()
    let window = try #require(controller.window)
    #expect(window.styleMask.contains(.fullSizeContentView))
    #expect(window.titleVisibility == .hidden)
    #expect(window.titlebarAppearsTransparent)
}

@MainActor
@Test func mainWindowOpensAtDefaultSizeAndDoesNotCollapse() throws {
    let controller = MainWindowController()
    let window = try #require(controller.window)
    window.layoutIfNeeded()
    let size = window.contentLayoutRect.size
    #expect(size.width >= Metrics.minimumWindowSize.width)
    #expect(size.height >= Metrics.minimumWindowSize.height)
}

@MainActor
@Test func trafficLightsSitInsideTheSidebar() throws {
    let controller = MainWindowController()
    let window = try #require(controller.window)
    window.layoutIfNeeded()
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
        let button = try #require(window.standardWindowButton(kind))
        let frameInWindow = button.convert(button.bounds, to: nil)
        #expect(frameInWindow.maxX < Metrics.sidebarWidth)
    }
}

@MainActor
@Test func placeholderSidebarIsFixedWidthOnTheLeft() throws {
    let root = PlaceholderRootViewController()
    root.view.frame = NSRect(origin: .zero, size: Metrics.defaultWindowSize)
    root.view.layoutSubtreeIfNeeded()

    let sidebar = try #require(root.view.subviews.first { $0.accessibilityIdentifier() == "sidebar" })
    let content = try #require(root.view.subviews.first { $0.accessibilityIdentifier() == "content" })
    #expect(sidebar.frame.minX == 0)
    #expect(sidebar.frame.width == Metrics.sidebarWidth)
    #expect(content.frame.minX > sidebar.frame.maxX - 1)
    #expect(content.frame.maxX == root.view.bounds.maxX)
}
