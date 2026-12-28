import AppShell
import DesignSystem
import SwiftUI

/// "Safari" in the URL bar on pages whose media needs DRM, which Keystone can't
/// play. A click opens the page in the first installed browser; the right-click
/// menu lists them all.
struct ProtectedMediaButton: View {
    let model: ProtectedMediaModel
    @State private var failure: String?
    @State private var showingFailure = false

    var body: some View {
        if let url = model.activeURLNeedsFallback {
            content(url: url, browsers: model.installedBrowsers())
        }
    }

    @ViewBuilder
    private func content(url: URL, browsers: [FallbackBrowser]) -> some View {
        if let primary = browsers.first {
            Button { open(url, in: primary) } label: {
                label(primary.name, systemImage: "play.slash")
            }
            .buttonStyle(.chrome)
            .help(Self.help(primary))
            .accessibilityLabel("Open in \(primary.name) to play protected media")
            .contextMenu {
                ForEach(browsers) { browser in
                    Button(Self.menuTitle(browser)) { open(url, in: browser) }
                }
            }
            .popover(isPresented: $showingFailure, arrowEdge: .bottom) {
                Text(failure ?? "")
                    .padding(12)
                    .frame(width: 260, alignment: .leading)
            }
        }
    }

    static func help(_ browser: FallbackBrowser) -> String {
        "Keystone can't play protected video or music (DRM) yet. Open this page in \(browser.name) to play it."
    }

    static func menuTitle(_ browser: FallbackBrowser) -> String { "Open in \(browser.name)" }

    static func failureText(_ browser: FallbackBrowser) -> String { "Couldn't open \(browser.name)." }

    /// Width the button must be offered before it shows the browser's name; "Safari" itself
    /// takes less. The URL bar offers the button and the address equal shares, so the rest
    /// goes to the address: by then it fits a domain like "open.spotify.com" whole.
    private static let widthForName: CGFloat = 82

    /// The icon and the browser's name, or the icon alone when the URL bar is tight (a
    /// narrow sidebar), so the address keeps the room. The tooltip and the accessibility
    /// label name the browser either way. No `layoutPriority`: with it, the button would
    /// be offered the address's room too and always show the name.
    private func label(_ title: String, systemImage: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                Image(systemName: systemImage)
                Text(title).lineLimit(1)
            }
            .fixedSize()
            .frame(idealWidth: Self.widthForName)
            Image(systemName: systemImage)
                .fixedSize()
        }
        .font(.system(size: 10, weight: .semibold))
        .padding(.horizontal, 4)
        .frame(height: 22)
    }

    private func open(_ url: URL, in browser: FallbackBrowser) {
        Task {
            if await model.open(url, in: browser) { return }
            failure = Self.failureText(browser)
            showingFailure = true
        }
    }
}
