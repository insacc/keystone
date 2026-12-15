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
    /// URLs whose fetch failed. Observed (and announced through `onLoad`) so a view
    /// that got nil while `/favicon.ico` was pending asks again and starts discovery.
    /// Only the fetch task writes it, never a view update, so observing it can't loop.
    private var failed: Set<String> = []
    /// Site origin (`https://host`) -> icon URL declared by its page. Observed so tiles redraw.
    private var discoveredIcons: [String: String] = [:]
    @ObservationIgnored private var discovering: Set<String> = []
    @ObservationIgnored private var undiscoverable: Set<String> = []
    /// Called when an image arrives (AppKit views that redraw by hand).
    @ObservationIgnored public var onLoad: (() -> Void)?

    /// The icon for a page: its stored favicon URL, else the site's /favicon.ico,
    /// so pages that haven't loaded this session still show their site. When that
    /// file is missing, the icon the page declares in its `<link rel="icon">` tags.
    public func image(for faviconURL: String?, page: String?) -> NSImage? {
        if let image = image(for: faviconURL) { return image }
        let fallback = Self.fallbackURL(forPage: page)
        if let image = image(for: fallback) { return image }
        guard let fallback, failed.contains(fallback), let page else { return nil }
        return discoveredImage(forPage: page)
    }

    /// `https://host/favicon.ico` for a web page; nil for anything else.
    public nonisolated static func fallbackURL(forPage page: String?) -> String? {
        origin(ofPage: page).map { "\($0)/favicon.ico" }
    }

    /// `scheme://host` for an http(s) page; nil for anything else.
    nonisolated static func origin(ofPage page: String?) -> String? {
        guard let page, let url = URL(string: page), let host = url.host(),
              let scheme = url.scheme, ["http", "https"].contains(scheme) else { return nil }
        return "\(scheme)://\(host)"
    }

    /// The image of the icon the site declares; starts discovering it on first ask.
    /// Fetches the site root, never `page` itself: callers pass history and tab URLs,
    /// which can be one-time links (login, reset, unsubscribe, signed downloads) that a
    /// background GET would use up, and the result is keyed by origin anyway.
    private func discoveredImage(forPage page: String) -> NSImage? {
        guard let origin = Self.origin(ofPage: page), let rootURL = URL(string: "\(origin)/") else { return nil }
        if let icon = discoveredIcons[origin] { return image(for: icon) }
        guard !discovering.contains(origin), !undiscoverable.contains(origin) else { return nil }
        discovering.insert(origin)
        Task {
            defer { discovering.remove(origin) }
            let fetched = try? await URLSession.shared.data(from: rootURL)
            if let fetched, let html = Self.decodeHTML(fetched.0),
               let icon = Self.iconURL(inHTML: html, base: fetched.1.url ?? rootURL) {
                discoveredIcons[origin] = icon.absoluteString
                onLoad?()
            } else {
                undiscoverable.insert(origin)  // don't ask again this session
            }
        }
        return nil
    }

    private nonisolated static let maxHTMLBytes = 512 * 1024

    private nonisolated static func decodeHTML(_ data: Data) -> String? {
        let prefix = data.prefix(maxHTMLBytes)
        return String(data: prefix, encoding: .utf8) ?? String(data: prefix, encoding: .isoLatin1)
    }

    /// The best icon declared by `<link rel="…icon…" href="…">` in `html`, resolved against `base`.
    public nonisolated static func iconURL(inHTML html: String, base: URL) -> URL? {
        guard let linkPattern = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive])
        else { return nil }
        var icons: [URL] = []
        var svgIcons: [URL] = []
        var touchIcons: [URL] = []
        let range = NSRange(html.startIndex..., in: html)
        for match in linkPattern.matches(in: html, range: range) {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])
            guard let rel = attribute("rel", in: tag), let href = attribute("href", in: tag) else { continue }
            let tokens = Set(rel.lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
            let isIcon = tokens.contains("icon")
            let isTouchIcon = tokens.contains("apple-touch-icon") || tokens.contains("apple-touch-icon-precomposed")
            guard isIcon || isTouchIcon else { continue }
            let decoded = href.replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespaces)
            guard !decoded.isEmpty, !decoded.lowercased().hasPrefix("data:"),
                  let url = URL(string: decoded, relativeTo: base)?.absoluteURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            if isIcon {
                if url.path.lowercased().hasSuffix(".svg") { svgIcons.append(url) } else { icons.append(url) }
            } else {
                touchIcons.append(url)
            }
        }
        return icons.first ?? touchIcons.first ?? svgIcons.first
    }

    /// The value of `name` in an HTML tag: double-quoted, single-quoted or bare.
    /// Must follow whitespace, so `data-rel` doesn't count as `rel`.
    private nonisolated static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "(?i)(?<=[\\s<])\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for group in 2...4 {
            if let range = Range(match.range(at: group), in: tag) { return String(tag[range]) }
        }
        return nil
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
                onLoad?()  // callers ask again; a failed /favicon.ico moves on to discovery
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
