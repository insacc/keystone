import AppKit
import EngineKitCEF

func log(_ message: String) {
#if KEYSTONE_H264_PROBE
    if CommandLine.arguments.contains("--h264-probe") { return }
#endif
    let line = "[demo] \(message)\n"
    FileHandle.standardOutput.write(Data(line.utf8))
}

@MainActor
final class DemoAppDelegate: NSObject, NSApplicationDelegate {
    let engine: CEFEngine
    let storage: URL
    let integration: Bool
    var exitCode: Int32 = 0

    private(set) var window: NSWindow!
    private(set) var tab: CEFTab!
    let events = DemoTabDelegate()
    private let urlField = NSTextField()
    private var popupPanels: [ObjectIdentifier: NSPanel] = [:]

    init(engine: CEFEngine, storage: URL, integration: Bool) {
        self.engine = engine
        self.storage = storage
        self.integration = integration
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("engine \(engine.versionDescription)")
        let profile = engine.cefProfile(id: "default", storageURL: storage.appendingPathComponent("Default"))
#if KEYSTONE_H264_PROBE
        if H264Probe.enabled {
            guard let fixture = H264Probe.fixture else { H264Probe.finish(2, ["reason": "missing fixture"]) }
            exitCode = 2
            events.navigationDecider = { $0.url == fixture ? .allow : .cancel }
            events.onConsole = { [weak self] message in
                guard let self, let status = H264Probe.receive(message.message, source: message.source,
                                                               version: self.engine.versionDescription) else { return }
                self.exitCode = status
                NSApp.terminate(nil)
            }
            tab = profile.makeCEFTab(url: fixture)
            tab.delegate = events
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
                              styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = tab.view
            return
        }
#endif
        let start: URL
        if integration {
            guard let fixture = Bundle.main.url(forResource: "fixture", withExtension: "html") else {
                log("FAIL fixture.html missing from bundle")
                exitCode = 1
                NSApp.terminate(nil)
                return
            }
            start = fixture
        } else {
            start = CommandLine.arguments.dropFirst().first { !$0.hasPrefix("-") }.flatMap(URL.init(string:))
                ?? URL(string: "https://www.wikipedia.org")!
        }
        tab = profile.makeCEFTab(url: start)
        tab.delegate = events
        events.app = self
        makeWindow()
        observe(tab, name: "tab")
        NSApp.activate()

        if integration {
            Task {
                let passed = await IntegrationTest(app: self).run()
                exitCode = passed ? 0 : 1
                QuitDeadline.arm()
                NSApp.terminate(nil)
                if NSApp.windows.contains(where: \.isVisible) {
                    log("integration: FAIL windows visible while quitting")
                    exitCode = 1
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: Window

    private func makeWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
                          defer: false)
        window.title = "EngineKitDemo"
        window.isReleasedWhenClosed = false
        let content = NSView()
        window.contentView = content

        let back = NSButton(title: "◀", target: self, action: #selector(goBack))
        let forward = NSButton(title: "▶", target: self, action: #selector(goForward))
        let reload = NSButton(title: "↻", target: self, action: #selector(reload))
        let devTools = NSButton(title: "DevTools", target: self, action: #selector(showDevTools))
        urlField.target = self
        urlField.action = #selector(navigate)
        urlField.cell?.sendsActionOnEndEditing = false
        urlField.placeholderString = "URL"
        let bar = NSStackView(views: [back, forward, reload, urlField, devTools])
        bar.orientation = .horizontal
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        bar.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bar)

        let page = tab.view
        page.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(page)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.topAnchor.constraint(equalTo: bar.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func goBack() { tab.goBack() }
    @objc private func goForward() { tab.goForward() }
    @objc private func reload() { tab.reload() }
    @objc private func showDevTools() { tab.showDevTools() }

    @objc private func navigate() {
        var text = urlField.stringValue.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "https://" + text }
        if let url = URL(string: text) { tab.load(url) }
    }

    /// Logs every state change of a tab.
    func observe(_ tab: CEFTab, name: String) {
        Task { [weak self] in
            var previous = TabState()
            for await state in tab.stateUpdates() {
                for change in Self.diff(previous, state) { log("\(name) state \(change)") }
                previous = state
                if name == "tab", let self, self.urlField.currentEditor() == nil {
                    self.urlField.stringValue = state.url?.absoluteString ?? ""
                    self.window?.title = state.title.isEmpty ? "EngineKitDemo" : state.title
                }
            }
            log("\(name) state stream finished")
        }
    }

    private static func diff(_ old: TabState, _ new: TabState) -> [String] {
        var changes: [String] = []
        func check<T: Equatable>(_ label: String, _ path: KeyPath<TabState, T>) {
            if old[keyPath: path] != new[keyPath: path] { changes.append("\(label)=\(new[keyPath: path])") }
        }
        check("url", \.url)
        check("title", \.title)
        check("faviconURL", \.faviconURL)
        if old.faviconData != new.faviconData { changes.append("faviconData=\(new.faviconData?.count ?? 0) bytes") }
        check("isLoading", \.isLoading)
        check("canGoBack", \.canGoBack)
        check("canGoForward", \.canGoForward)
        check("isAudible", \.isAudible)
        check("isMuted", \.isMuted)
        check("hasVideoPlaying", \.hasVideoPlaying)
        check("isCrashed", \.isCrashed)
        check("isUnloaded", \.isUnloaded)
        check("isFullscreen", \.isFullscreen)
        check("zoomFactor", \.zoomFactor)
        return changes
    }

    // MARK: Popups

    func show(popup: CEFTab, request: PopupRequest) {
        let size = request.requestedFrame?.size ?? CGSize(width: 500, height: 640)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered,
                            defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = request.url?.host() ?? "Popup"
        popup.view.frame = NSRect(origin: .zero, size: size)
        popup.view.autoresizingMask = [.width, .height]
        panel.contentView = popup.view
        panel.center()
        panel.orderFront(nil)
        popupPanels[ObjectIdentifier(popup)] = panel
        popup.delegate = events
        observe(popup, name: "popup")
    }

    func popupClosed(_ popup: any EngineTab) {
        popupPanels.removeValue(forKey: ObjectIdentifier(popup))?.close()
    }
}
