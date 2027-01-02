import AppKit
import AppShell
import SwiftUI

@MainActor
final class Changelog: NSObject {
    private weak var shell: Shell?
    private let version: String
    private let defaults: UserDefaults
    private var window: NSWindow?

    init(shell: Shell?, version: String, defaults: UserDefaults = .standard) {
        self.shell = shell
        self.version = version
        self.defaults = defaults
    }

    func install(in registry: FeatureRegistry) {
        registry.commands.register(Command(id: "help.changelog", title: "What’s New in Keystone",
                                           keywords: ["changelog", "changes", "release notes", "updates", "version"],
                                           menu: .help, menuGroup: 0) { self.show() })

        guard shouldPresent, ProcessInfo.processInfo.environment["KEYSTONE_UI_TOUR"] == nil else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(browserBecameMain),
                                               name: NSWindow.didBecomeMainNotification, object: nil)
    }

    // Track marketing versions, so rebuilding or returning to an older version won't repeat the window.
    private var seenKey: String { "Keystone.changelog.seen." + version }
    var shouldPresent: Bool { !version.isEmpty && !defaults.bool(forKey: seenKey) }

    func markPresented() {
        defaults.set(true, forKey: seenKey)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeMainNotification, object: nil)
    }

    @objc private func browserBecameMain(_ notification: Notification) {
        guard let browser = notification.object as? NSWindow, browser === shell?.windowController?.window else { return }
        // Let Shell finish restoring tabs and presenting any startup UI first.
        Task { @MainActor [weak self] in
            guard let self, shouldPresent, browser.isVisible else { return }
            show()
        }
    }

    func show(present: (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) }) {
        guard let shell else { return }
        if window == nil {
            let view = ChangelogView(version: version, support: { [weak self, weak shell] in
                self?.window?.close()
                shell?.registry.commands.perform("help.support")
            }, dismiss: { [weak self] in self?.window?.close() })
            let hostingView = NSHostingView(rootView: view)
            hostingView.sizingOptions = []
            hostingView.safeAreaRegions = []
            let panel = NSWindow(contentRect: NSRect(origin: .zero, size: ChangelogView.size),
                                 styleMask: [.titled, .closable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
            panel.title = "What’s New in Keystone"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isReleasedWhenClosed = false
            panel.isMovableByWindowBackground = true
            panel.contentView = hostingView
            window = panel
        }
        guard let window else { return }
        if !window.isVisible {
            if let frame = shell.windowController?.window?.frame {
                window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
            } else {
                window.center()
            }
        }
        present(window)
        if window.isVisible { markPresented() }
    }
}
