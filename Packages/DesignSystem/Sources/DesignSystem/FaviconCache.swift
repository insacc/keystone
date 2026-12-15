import AppKit
import Observation

/// Favicon images by URL, fetched once and shared by everything that shows a
/// page (sidebar rows, Favorites, command bar results). Observable, so SwiftUI
/// views redraw when an image arrives.
@MainActor
@Observable
public final class FaviconCache {
    public static let shared = FaviconCache()
    private var images: [String: NSImage] = [:]
    @ObservationIgnored private var pending: Set<String> = []
    @ObservationIgnored private var failed: Set<String> = []
    /// Called when an image arrives (AppKit views that redraw by hand).
    @ObservationIgnored public var onLoad: (() -> Void)?

    /// The icon for a page: its stored favicon URL, else the site's /favicon.ico,
    /// so pages that haven't loaded this session still show their site.
    public func image(for faviconURL: String?, page: String?) -> NSImage? {
        if let image = image(for: faviconURL) { return image }
        return image(for: Self.fallbackURL(forPage: page))
    }

    /// `https://host/favicon.ico` for a web page; nil for anything else.
    public nonisolated static func fallbackURL(forPage page: String?) -> String? {
        guard let page, let url = URL(string: page), let host = url.host(),
              let scheme = url.scheme, ["http", "https"].contains(scheme) else { return nil }
        return "\(scheme)://\(host)/favicon.ico"
    }

    /// The image for `url` if cached; otherwise starts a fetch and calls `onLoad` later.
    public func image(for url: String?) -> NSImage? {
        guard let url else { return nil }
        if let image = images[url] { return image }
        guard !pending.contains(url), !failed.contains(url), let remote = URL(string: url),
              ["http", "https"].contains(remote.scheme ?? "")
        else { return nil }
        pending.insert(url)
        Task {
            let data = try? await URLSession.shared.data(from: remote).0
            pending.remove(url)
            if let data, let image = NSImage(data: data), image.isValid {
                images[url] = image
                onLoad?()
            } else {
                failed.insert(url)  // don't ask again this session
            }
        }
        return nil
    }

    /// Remembers an image the app already has (a live tab's favicon).
    public func store(_ image: NSImage, for url: String) {
        guard images[url] !== image else { return }
        images[url] = image
    }
}
