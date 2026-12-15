import AppKit

/// Spike UI: one window, two CEF browsers (separate request contexts) stacked in
/// one content area. A segmented control switches between them; nothing reloads.
/// Run with `--selftest` to execute the automated probes and quit.
@MainActor
final class SpikeAppDelegate: NSObject, NSApplicationDelegate {
    private(set) var exitCode: Int32 = 0
    private var window: NSWindow!
    private var urlField: NSTextField!
    private var switcher: NSSegmentedControl!
    private let contentArea = NSView()
    private(set) var browserA: CEFBrowserView!
    private(set) var browserB: CEFBrowserView!
    private let contextA = CEFContext(name: "ProfileA")
    private let contextB = CEFContext(name: "ProfileB")
    private var extraBrowsers: [CEFBrowserView] = []
    private var selfTest: SelfTest?

    var active: CEFBrowserView { switcher.selectedSegment == 0 ? browserA : browserB }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        buildWindow()
        print("SPIKE:version \(CEFBridge.versionString())")
        if CommandLine.arguments.contains("--selftest") {
            let test = SelfTest(app: self)
            selfTest = test
            Task { await test.run() }
        }
    }

    func finish(exitCode: Int32) {
        self.exitCode = exitCode
        CEFBridge.requestQuit()
    }

    // MARK: Window

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "CEFSpike: \(CEFBridge.versionString())"
        window.isReleasedWhenClosed = false

        switcher = NSSegmentedControl(labels: ["A (ProfileA)", "B (ProfileB)"], trackingMode: .selectOne,
                                      target: self, action: #selector(switchBrowser(_:)))
        switcher.selectedSegment = 0
        urlField = NSTextField(string: "")
        urlField.placeholderString = "URL"
        urlField.target = self
        urlField.action = #selector(go(_:))
        // Only navigate on Return; otherwise moving focus away (e.g. when switching
        // browsers) ends editing and fires the action, reloading the page.
        urlField.cell?.sendsActionOnEndEditing = false
        let devTools = NSButton(title: "DevTools", target: self, action: #selector(devTools(_:)))
        let chromeWindow = NSButton(title: "Chrome-style window", target: self, action: #selector(openChromeWindow(_:)))
        let alloyWindow = NSButton(title: "Alloy window", target: self, action: #selector(openAlloyWindow(_:)))
        let twenty = NSButton(title: "Open 20 tabs", target: self, action: #selector(openTwenty(_:)))
        let bar = NSStackView(views: [switcher, urlField, devTools, chromeWindow, alloyWindow, twenty])
        bar.orientation = .horizontal
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        urlField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let root = NSView()
        for view in [bar, contentArea] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentArea.topAnchor.constraint(equalTo: bar.bottomAnchor),
            contentArea.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentArea.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentArea.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 600),
            root.heightAnchor.constraint(greaterThanOrEqualToConstant: 400),
        ])
        root.frame = NSRect(x: 0, y: 0, width: 1280, height: 820)
        window.contentView = root
        window.center()
        root.layoutSubtreeIfNeeded()

        browserA = makeBrowser(url: "https://www.google.com/", context: contextA)
        browserB = makeBrowser(url: "https://en.wikipedia.org/wiki/Arc_(web_browser)", context: contextB)
        browserB.setBrowserHidden(true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func makeBrowser(url: String, context: CEFContext?, style: CEFRuntimeStyle = .alloy) -> CEFBrowserView {
        let view = CEFBrowserView(frame: contentArea.bounds, url: url, context: context, style: style)
        view.autoresizingMask = [.width, .height]
        view.delegate = self
        contentArea.addSubview(view)
        return view
    }

    var windowForTest: NSWindow { window }
    var contentAreaForTest: NSView { contentArea }

    func select(_ index: Int) {
        switcher.selectedSegment = index
        switchBrowser(switcher)
    }

    func addExtraBrowser(url: String) -> CEFBrowserView {
        let view = makeBrowser(url: url, context: nil)
        view.setBrowserHidden(true)
        extraBrowsers.append(view)
        return view
    }

    // MARK: Actions

    @objc private func switchBrowser(_ sender: NSSegmentedControl) {
        let showA = sender.selectedSegment == 0
        browserA.setBrowserHidden(!showA)
        browserB.setBrowserHidden(showA)
        urlField.stringValue = active.currentURL
        window.makeFirstResponder(active)
    }

    @objc private func go(_ sender: NSTextField) {
        var text = sender.stringValue.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "https://" + text }
        active.loadURL(text)
    }

    @objc private func devTools(_ sender: Any?) { active.showDevTools() }

    @objc private func openChromeWindow(_ sender: Any?) {
        CEFBridge.openTopLevelWindow(withURL: "https://chromewebstore.google.com/", style: .chrome)
    }

    @objc private func openAlloyWindow(_ sender: Any?) {
        CEFBridge.openTopLevelWindow(withURL: "https://www.youtube.com/", style: .alloy)
    }

    @objc private func openTwenty(_ sender: Any?) {
        for url in SelfTest.twentySites { _ = addExtraBrowser(url: url) }
    }

    private func makeMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit CEFSpike", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let viewItem = NSMenuItem()
        let view = NSMenu(title: "View")
        let showA = view.addItem(withTitle: "Show A", action: #selector(selectA), keyEquivalent: "1")
        showA.target = self
        let showB = view.addItem(withTitle: "Show B", action: #selector(selectB), keyEquivalent: "2")
        showB.target = self
        viewItem.submenu = view
        main.addItem(viewItem)
        return main
    }

    @objc private func selectA() { select(0) }
    @objc private func selectB() { select(1) }
}

extension SpikeAppDelegate: @preconcurrency CEFBrowserViewDelegate {
    func browserView(_ view: CEFBrowserView, didChangeURL url: String) {
        if view === active { urlField.stringValue = url }
    }

    func browserView(_ view: CEFBrowserView, didFinishLoadingWithStatus httpStatus: Int) {
        selfTest?.loadFinished(view)
    }

    func browserView(_ view: CEFBrowserView, consoleMessage message: String) {
        selfTest?.console(view, message)
    }
}
