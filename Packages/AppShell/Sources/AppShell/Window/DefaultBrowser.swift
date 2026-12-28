import AppKit
import Observation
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

/// Whether Keystone is the default browser, checked again whenever Keystone becomes active.
/// It lives outside the callout: a view that draws nothing gets no notifications.
@MainActor @Observable
final class DefaultBrowserStatus {
    private(set) var isDefault: Bool
    private(set) var isWorking = false
    @ObservationIgnored private let check: @MainActor () -> Bool

    init(check: @escaping @MainActor () -> Bool = { DefaultBrowser.isDefault }) {
        self.check = check
        isDefault = check()
        // Selector-based: the observer goes away with this object.
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    @objc func refresh() { isDefault = check() }

    func makeDefault() {
        isWorking = true
        Task {
            isDefault = await DefaultBrowser.makeDefault()
            isWorking = false
        }
    }
}

/// General's first card, shown only while another app is the default browser.
struct DefaultBrowserCallout: View {
    let status: DefaultBrowserStatus

    var body: some View {
        if !status.isDefault {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                Text("Keystone isn't your default browser.")
                Spacer()
                Button("Set as Default Browser", action: status.makeDefault)
                    .disabled(status.isWorking)
            }
        }
    }
}
