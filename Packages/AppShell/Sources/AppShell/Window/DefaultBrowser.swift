import AppKit
import SwiftUI

/// Whether Keystone opens web links, and making it do so.
@MainActor
enum DefaultBrowser {
    static let schemes = ["http", "https"]

    /// True when macOS sends http links to this app.
    static var isDefault: Bool {
        guard let probe = URL(string: "https://example.com"),
              let handler = NSWorkspace.shared.urlForApplication(toOpen: probe) else { return false }
        return handler.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    /// Asks macOS to make Keystone the default browser (it shows its own confirmation).
    static func makeDefault() async -> Bool {
        let app = Bundle.main.bundleURL
        for scheme in schemes {
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme)
            } catch {
                NSLog("Keystone: cannot become the default browser for \(scheme): \(error)")
                return false
            }
        }
        // .html files follow the https handler on recent macOS; set it where allowed.
        try? await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: .html)
        return isDefault
    }
}

/// The General settings row: status and a button.
struct DefaultBrowserRow: View {
    @State private var isDefault = DefaultBrowser.isDefault
    @State private var working = false

    var body: some View {
        LabeledContent("Default browser") {
            if isDefault {
                Label("Keystone is your default browser", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
            } else {
                Button("Make Keystone my default browser") {
                    working = true
                    Task {
                        isDefault = await DefaultBrowser.makeDefault()
                        working = false
                    }
                }
                .disabled(working)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isDefault = DefaultBrowser.isDefault
        }
    }
}
