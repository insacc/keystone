import AppKit
@testable import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Protection
import Testing

private let extensionID = String(repeating: "a", count: 32)
private let popupID = "protection.extensionPopup"
private let popupAction = ExtensionAction(id: extensionID, title: "Sample", icon: nil,
                                         popup: .page(URL(string: "chrome-extension://\(extensionID)/popup.html")!))

@MainActor
@Test func popupUsesActiveSpaceProfile() async throws {
    let store = try BrowserStore.inMemory()
    let profile = try await store.createProfile(name: "Work")
    let work = try await store.createSpace(name: "Work", profileID: profile.id)
    let shell = Shell(store: store, engine: FakeEngine(), engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-protection"))
    let tabs = shell.tabManager
    await tabs.start()
    defer { tabs.stop() }
    let home = try #require(tabs.spaces.first { $0.profileID != profile.id })
    await tabs.switchToSpace(home.id)
    let popup = ExtensionPopupController(shell: shell)
    _ = await tabs.openTab(URL(string: "https://personal.example/")!)
    let personal = try #require(tabs.activeTab)
    popup.activate(popupAction)
    let first = try #require(popup.browser as? FakeTab)
    #expect(first.profile === personal.profile)
    #expect(tabs.activeTab === personal)
    popup.dismiss()
    await tabs.switchToSpace(work.id)
    _ = await tabs.openTab(URL(string: "https://work.example/")!)
    let page = try #require(tabs.activeTab)
    popup.activate(popupAction)
    let second = try #require(popup.browser as? FakeTab)
    #expect(second.profile === page.profile)
    #expect(second.profile !== first.profile)
    #expect(tabs.sidebarItemID(for: second) == nil)
    #expect(tabs.activeTab === page)
    popup.dismiss()
}

@MainActor
private func attachPopupWindow(to shell: Shell) -> NSWindow {
    _ = NSApplication.shared
    // Never order the owning window onto the screen.
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 900, height: 700),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    shell.overlays.attach(to: window) { [weak window] in
        window?.contentView?.bounds.insetBy(dx: 8, dy: 8) ?? .zero
    }
    return window
}

@MainActor
private func waitForPopupState(_ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(6)
    while !ready(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
@Test func closingOwnerClosesExtensionPopup() async throws {
    let shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-protection"))
    await shell.tabManager.start()
    defer { shell.tabManager.stop() }
    let window = attachPopupWindow(to: shell)
    let popup = ExtensionPopupController(shell: shell)
    defer { popup.dismiss() }
    popup.activate(popupAction)
    let browser = try #require(popup.browser as? FakeTab)
    let panel = try #require(shell.overlays.panel(popupID))
    try #require(panel.parent === window)
    window.close()
    #expect(browser.isClosed)
    #expect(popup.browser == nil)
    #expect(panel.parent == nil)
    #expect(!shell.overlays.isShowing(popupID))
}

@MainActor
@Test func deactivationClosesExtensionPopup() async throws {
    let shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-protection"))
    await shell.tabManager.start()
    defer { shell.tabManager.stop() }
    let window = attachPopupWindow(to: shell)
    defer { window.close() }
    // Isolate the application-wide notification from concurrently running popup tests.
    let notifications = NotificationCenter()
    let popup = ExtensionPopupController(shell: shell, applicationNotifications: notifications)
    popup.activate(popupAction)
    let browser = try #require(popup.browser as? FakeTab)
    let panel = try #require(shell.overlays.panel(popupID))
    try #require(panel.parent === window)
    notifications.post(name: NSApplication.didResignActiveNotification, object: NSApplication.shared)
    #expect(browser.isClosed)
    #expect(popup.browser == nil)
    #expect(panel.parent == nil)
    #expect(!shell.overlays.isShowing(popupID))
}

@MainActor
@Test func overflowToggleAppliesOnlyToTheOpeningClick() async throws {
    let shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-protection"))
    await shell.tabManager.start()
    defer { shell.tabManager.stop() }
    let window = attachPopupWindow(to: shell)
    defer { window.close() }
    let popup = ExtensionPopupController(shell: shell)
    defer { popup.dismiss() }
    let opening = try #require(NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 1,
        windowNumber: window.windowNumber, context: nil, eventNumber: 42, clickCount: 1, pressure: 1
    ))
    popup.activate(popupAction)
    let browser = try #require(popup.browser as? FakeTab)
    popup.overlayDismissed(by: opening)
    let select = popup.overflowSelection(for: opening)
    select(popupAction)
    #expect(browser.isClosed)
    #expect(popup.browser == nil)
    #expect(!shell.overlays.isShowing(popupID))
    popup.overflowSelection(for: nil)(popupAction)
    try #require(shell.overlays.isShowing(popupID))
    popup.overlayDismissed(by: opening)
    let otherID = String(repeating: "b", count: 32)
    let destination = try #require(URL(string: "chrome-extension://\(otherID)/popup.html"))
    popup.overflowSelection(for: opening)(ExtensionAction(id: otherID, title: "Other", icon: nil, popup: .page(destination)))
    #expect(popup.browser?.state.url == destination)
}

@MainActor
@Test func dismissedPopupIgnoresLateResults() async throws {
    let engine = FakeEngine()
    let shell = Shell(store: try BrowserStore.inMemory(), engine: engine, engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-protection"))
    await shell.tabManager.start()
    defer { shell.tabManager.stop() }
    let window = attachPopupWindow(to: shell)
    defer { window.close() }
    let popup = ExtensionPopupController(shell: shell)
    popup.activate(popupAction)
    let first = try #require(popup.browser as? FakeTab)
    try #require(shell.overlays.isShowing(popupID))
    let originalPanel = try #require(shell.overlays.panel(popupID))
    #expect(originalPanel.parent === window)
    #expect(originalPanel.contentView === first.view)
    let identity = ["origin": "chrome-extension://\(extensionID)", "id": extensionID]
    var replacementPanel: NSPanel?
    first.javaScriptHandler = { _ in
        popup.dismiss()
        #expect(shell.overlays.visibleIDs.isEmpty)
        #expect(originalPanel.parent == nil)
        popup.activate(popupAction)
        let nextPanel = try #require(shell.overlays.panel(popupID))
        #expect(nextPanel !== originalPanel)
        replacementPanel = nextPanel
        (popup.browser as? FakeTab)?.javaScriptHandler = { _ in identity }
        return ["origin": "chrome-extension://\(extensionID)", "id": extensionID, "width": 800.0, "height": 600.0] as [String: Any]
    }
    try await waitForPopupState { first.isClosed }
    #expect(first.executedScripts.count == 1)
    #expect(first.isClosed)
    let replacement = try #require(popup.browser as? FakeTab)
    first.finishLoading()
    await Task.yield()
    let panel = try #require(replacementPanel)
    #expect(shell.overlays.panel(popupID) === panel)
    #expect(panel.contentView === replacement.view)
    #expect(panel.parent === window)
    #expect(popup.browser === replacement)
    #expect(popup.popupSize == CGSize(width: 360, height: 480))
    popup.dismiss()
    await Task.yield()
    replacement.finishLoading()
    await Task.yield()
    #expect(panel.parent == nil)
    #expect(replacement.isClosed)
    #expect(popup.browser == nil)
    #expect(engine.allTabs.isEmpty)
    #expect(shell.overlays.visibleIDs.isEmpty)
}

private enum PopupFailure: CaseIterable, Sendable {
    case missingIdentity, wrongIdentity, wrongOrigin, scriptError, crash, externalLoad, stalledReload

    func verificationResult() throws -> [String: Any] {
        let origin = "chrome-extension://\(extensionID)"
        switch self {
        case .missingIdentity: return ["origin": origin]
        case .wrongIdentity: return ["origin": origin, "id": String(repeating: "b", count: 32)]
        case .wrongOrigin: return ["origin": "https://outside.example", "id": extensionID]
        case .scriptError: throw EngineError.javaScript("verification failed")
        case .crash, .externalLoad, .stalledReload:
            return ["origin": origin, "id": extensionID, "width": 400.0, "height": 300.0]
        }
    }
}

@MainActor
@Test(arguments: PopupFailure.allCases)
private func popupFailureClosesBrowserAndPanel(_ failure: PopupFailure) async throws {
    let shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-protection"))
    await shell.tabManager.start()
    let window = attachPopupWindow(to: shell)
    // The initial load shares the reload deadline and competes with other AppKit tests.
    let popup = ExtensionPopupController(shell: shell, loadTimeout: failure == .stalledReload ? .seconds(3) : .seconds(15))
    defer {
        popup.dismiss()
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        window.close()
        shell.tabManager.stop()
    }
    popup.activate(popupAction)
    let browser = try #require(popup.browser as? FakeTab)
    var panel = try #require(shell.overlays.panel(popupID))
    try #require(panel.parent === window)
    browser.javaScriptHandler = { _ in try failure.verificationResult() }
    switch failure {
    case .crash, .externalLoad, .stalledReload:
        try await waitForPopupState { popup.popupSize?.width == 400 || browser.isClosed }
        let measuredSize = try #require(popup.popupSize, "Closed before measurement; scripts: \(browser.executedScripts.count)")
        try #require(measuredSize == CGSize(width: 400, height: 300))
        // Measurement replaces the initial panel. Check the one actually hosting the browser.
        panel = try #require(shell.overlays.panel(popupID))
        try #require(panel.parent === window && panel.contentView === browser.view)
        browser.completesLoadsImmediately = false
        if failure == .crash {
            browser.simulateCrash()
        } else if failure == .externalLoad {
            browser.load(URL(string: "https://outside.example/")!)
            try #require(browser.state.isLoading)
        } else {
            browser.reload(ignoringCache: false)
            try #require(browser.state.isLoading && !browser.isClosed)
            try await Task.sleep(for: .milliseconds(50))
            try #require(!browser.isClosed)
        }
    default: break
    }
    try await waitForPopupState { browser.isClosed }
    #expect(browser.executedScripts.count == 1)
    #expect(browser.isClosed)
    #expect(popup.browser == nil)
    #expect(panel.parent == nil)
    #expect(!shell.overlays.isShowing(popupID))
}

@MainActor
@Test func popupTracksAvailableBoundsOnResize() async throws {
    let shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-protection"))
    await shell.tabManager.start()
    let window = attachPopupWindow(to: shell)
    let popup = ExtensionPopupController(shell: shell)
    defer {
        popup.dismiss()
        window.close()
        shell.tabManager.stop()
    }
    popup.activate(popupAction)
    let browser = try #require(popup.browser as? FakeTab)
    browser.javaScriptHandler = { _ in
        ["origin": "chrome-extension://\(extensionID)", "id": extensionID, "width": 1200.0, "height": 900.0] as [String: Any]
    }
    try await waitForPopupState { popup.popupSize?.width == 1200 || browser.isClosed }
    let initial = try #require(shell.overlays.panel(popupID))
    #expect(initial.frame.size == CGSize(width: 800, height: 600))
    window.setContentSize(CGSize(width: 320, height: 400))
    let small = try #require(shell.overlays.panel(popupID))
    #expect(window.frame.insetBy(dx: 8, dy: 8).contains(small.frame))
    #expect(small.contentView === browser.view)
    window.setContentSize(CGSize(width: 900, height: 700))
    let restored = try #require(shell.overlays.panel(popupID))
    #expect(restored.frame.size == CGSize(width: 800, height: 600))
}
