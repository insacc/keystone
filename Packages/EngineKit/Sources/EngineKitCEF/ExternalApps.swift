import AppKit

/// Links whose scheme belongs to another app (claude:, zoommtg:, mailto:…).
@MainActor
enum ExternalApps {
    /// Asks on `window`'s sheet, then hands `url` to its app. `site` is the requesting page's host.
    static func open(_ url: URL, requestedBy site: String?, in window: NSWindow) async {
        guard let name = appName(for: url) else {
            let alert = NSAlert()
            alert.messageText = "No app can open this link"
            alert.informativeText = "Nothing on this Mac opens “\(url.scheme?.lowercased() ?? ""):” links."
            alert.addButton(withTitle: "OK")
            _ = await alert.beginSheetModal(for: window)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Open “\(name)”?"
        alert.informativeText = site.map { "\($0) wants to open this link in \(name)." }
            ?? "This page wants to open this link in \(name)."
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }
        do {
            try await NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())
        } catch {
            let failure = NSAlert()
            failure.messageText = "Couldn’t open “\(name)”"
            failure.informativeText = error.localizedDescription
            failure.addButton(withTitle: "OK")
            _ = await failure.beginSheetModal(for: window)
        }
    }

    /// Schemes Chromium loads itself; any other scheme belongs to another app. (Chromium hands
    /// `ftp:` to the OS since it dropped FTP, so it is not listed.)
    private static let engineSchemes: Set<String> = [
        "http", "https", "ws", "wss", "file", "data", "blob", "about", "javascript", "filesystem",
        "view-source", "chrome", "chrome-error", "chrome-untrusted", "chrome-extension", "chrome-devtools",
        "devtools",
    ]

    /// True when `url` would fail in the tab with `ERR_UNKNOWN_URL_SCHEME`, so it should go to another app.
    static func isExternal(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        return !engineSchemes.contains(scheme)
    }

    /// "Claude" for /Applications/Claude.app; nil when no app on this Mac opens `url`.
    static func appName(for url: URL) -> String? {
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        let name = FileManager.default.displayName(atPath: appURL.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
