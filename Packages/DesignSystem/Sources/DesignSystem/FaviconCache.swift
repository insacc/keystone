import AppKit
import CryptoKit
import Network
import Observation

/// Favicon images by URL, fetched once and shared by everything that shows a
/// page (sidebar rows, Favorites, command bar results). Kept on disk between
/// launches, so tabs show their icon before they are opened. Observable, so
/// SwiftUI views redraw when an image arrives.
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
    /// Site origin (`https://host[:port]`) -> icon URL declared by its page. Observed so tiles redraw.
    private var discoveredIcons: [String: String] = [:]
    @ObservationIgnored private var discovering: Set<String> = []
    @ObservationIgnored private var undiscoverable: Set<String> = []
    /// Called when an image arrives (AppKit views that redraw by hand).
    @ObservationIgnored public var onLoad: (() -> Void)?
    /// Where icons are kept between launches; nil (tests) keeps them in memory only.
    @ObservationIgnored private var directory: URL?
    /// Icons read back from `directory`. Not observed: filled during view updates.
    @ObservationIgnored private var savedImages: [String: NSImage] = [:]
    /// Seconds to wait before each new try after a connection failure.
    @ObservationIgnored private let retryDelays: [Double]
    /// Icon URLs and site origins still out of reach after the retries; see `networkChanged()`.
    @ObservationIgnored private(set) var unreachable: Set<String> = []
    @ObservationIgnored private var unreachableOrigins: Set<String> = []
    @ObservationIgnored private var networkChanges = 0
    @ObservationIgnored private var pathMonitor: NWPathMonitor?

    @ObservationIgnored let session: URLSession
    /// Running fetches and discoveries, for `stop()`.
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored public private(set) var isStopped = false

    init(retryDelays: [Double] = [5, 30], session: URLSession? = nil) {
        self.retryDelays = retryDelays
        self.session = session ?? Self.defaultSession
    }

    /// A cache that never touches the disk (incognito windows). Skipping `keepIcons(in:)`
    /// alone would not do: the default session keeps responses in a cache file.
    public static func inMemory() -> FaviconCache {
        FaviconCache(session: makeSession(.ephemeral))
    }

    /// Ends every request and retry and starts no more: the incognito session that owned this
    /// cache is over, and its sites must not hear from it again. Icons already here stay.
    public func stop() {
        isStopped = true
        onLoad = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        for task in running.values { task.cancel() }
    }

    /// Runs `work` until it ends or `stop()` cancels it.
    private func run(_ work: @escaping @MainActor () async -> Void) {
        guard !isStopped else { return }
        let id = UUID()
        running[id] = Task {
            await work()
            running[id] = nil
        }
    }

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

    /// `https://host[:port]/favicon.ico` for a web page; nil for anything else.
    public nonisolated static func fallbackURL(forPage page: String?) -> String? {
        origin(ofPage: page).map { "\($0)/favicon.ico" }
    }

    /// `scheme://host[:port]` for an http(s) page; nil for anything else.
    nonisolated static func origin(ofPage page: String?) -> String? {
        guard let page, let url = URL(string: page), let host = url.host(),
              let scheme = url.scheme, ["http", "https"].contains(scheme) else { return nil }
        let port = url.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }

    /// The image of the icon the site declares; starts discovering it on first ask.
    /// Fetches the site root, never `page` itself: callers pass history and tab URLs,
    /// which can be one-time links (login, reset, unsubscribe, signed downloads) that a
    /// background GET would use up, and the result is keyed by origin anyway.
    private func discoveredImage(forPage page: String) -> NSImage? {
        guard let origin = Self.origin(ofPage: page) else { return nil }
        if let icon = discoveredIcons[origin] { return image(for: icon) }
        guard !discovering.contains(origin), !undiscoverable.contains(origin) else { return nil }
        discoverIcon(of: origin)
        return nil
    }

    private func discoverIcon(of origin: String) {
        guard let rootURL = URL(string: "\(origin)/"), discovering.insert(origin).inserted else { return }
        run { [self] in
            defer { discovering.remove(origin) }
            let result = await fetch(rootURL)
            if case .loaded(let data, let response) = result, let html = Self.decodeHTML(data),
               let icon = Self.iconURL(inHTML: html, base: response.url ?? rootURL) {
                discoveredIcons[origin] = icon.absoluteString
                onLoad?()
                return
            }
            if case .unreachable = result { unreachableOrigins.insert(origin) }
            undiscoverable.insert(origin)  // don't ask again, unless the network changes
        }
    }

    private nonisolated static let maxHTMLBytes = 512 * 1024

    private nonisolated static func decodeHTML(_ data: Data) -> String? {
        let prefix = data.prefix(maxHTMLBytes)
        return String(data: prefix, encoding: .utf8) ?? String(data: prefix, encoding: .isoLatin1)
    }

    /// The image for `url` if in memory or on disk; otherwise starts a fetch and calls `onLoad` later.
    public func image(for url: String?) -> NSImage? {
        guard let url else { return nil }
        if let image = images[url] ?? savedImages[url] { return image }
        guard !pending.contains(url), !failed.contains(url), let remote = URL(string: url),
              ["http", "https", "data"].contains(remote.scheme?.lowercased() ?? "")
        else { return nil }
        if let image = savedImage(for: url) { return image }
        load(url, from: remote)
        return nil
    }

    private func load(_ url: String, from remote: URL) {
        guard pending.insert(url).inserted else { return }
        run { [self] in
            let result = await fetch(remote)
            pending.remove(url)
            if case .loaded(let data, _) = result, store(data, for: url) { return }
            if case .unreachable = result { unreachable.insert(url) }
            failed.insert(url)  // don't ask again, unless the network changes
            onLoad?()  // callers ask again; a failed /favicon.ico moves on to discovery
        }
    }

    /// Remembers an image the app already has (a live tab's favicon).
    public func store(_ image: NSImage, for url: String) {
        guard images[url] !== image else { return }
        images[url] = image
    }

    /// Remembers an icon's bytes, now and for later launches. False if they are not an image.
    @discardableResult
    public func store(_ data: Data, for url: String) -> Bool {
        guard let image = NSImage(data: data), image.isValid else { return false }
        images[url] = image
        save(data, for: url)
        onLoad?()
        return true
    }

    // MARK: Downloads

    private nonisolated static let defaultSession = makeSession(.default)

    private nonisolated static func makeSession(_ configuration: URLSessionConfiguration) -> URLSession {
        // Waiting would also cover refused connections and failed lookups, which then
        // never throw: `fetch` could not retry them, and they would hang until the timeout.
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }

    private nonisolated static let transientErrors: Set<URLError.Code> = [
        .timedOut, .networkConnectionLost, .notConnectedToInternet,
        .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
    ]

    private enum FetchResult {
        case loaded(Data, URLResponse)
        /// No connection, even after the retries: worth another try when the network changes.
        case unreachable
        case failed
    }

    /// Loads `url`, trying again when the connection (not the server) fails. A network
    /// change meanwhile starts the retries over.
    private func fetch(_ url: URL) async -> FetchResult {
        var delays = retryDelays[...]
        var seenChanges = networkChanges
        while true {
            do {
                let (data, response) = try await session.data(from: url)
                return .loaded(data, response)
            } catch {
                guard let code = (error as? URLError)?.code, Self.transientErrors.contains(code)
                else { return .failed }
                guard !isStopped else { return .failed }
                watchNetwork()
                if seenChanges != networkChanges {
                    seenChanges = networkChanges
                    delays = retryDelays[...]
                }
                guard let delay = delays.popFirst() else { return .unreachable }
                try? await Task.sleep(for: .seconds(delay))
                guard !isStopped else { return .failed }  // the sleep ends early when cancelled
            }
        }
    }

    /// Starts watching for network changes, once something could not be reached.
    private func watchNetwork() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.networkChanged() }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
    }

    /// Asks again for everything that could not be reached. The URLs stay in `failed`
    /// until then, so an icon found another way doesn't flicker.
    func networkChanged() {
        networkChanges += 1
        let urls = unreachable
        let origins = unreachableOrigins
        unreachable = []
        unreachableOrigins = []
        for url in urls where images[url] == nil {
            if let remote = URL(string: url) { load(url, from: remote) }
        }
        for origin in origins { discoverIcon(of: origin) }
    }

    // MARK: Icons on disk

    private nonisolated static let maxSavedBytes = 1024 * 1024
    private nonisolated static let maxSavedAge: TimeInterval = 180 * 86400

    /// Keeps icons in `directory` from now on and drops files not written for 180 days.
    /// Not for an `inMemory()` cache.
    public func keepIcons(in directory: URL) {
        self.directory = directory
        let cutoff = Date().addingTimeInterval(-Self.maxSavedAge)
        Self.removeFiles(in: directory) { $0 < cutoff }
    }

    /// Deletes icons saved since `date` (nil: all). Icons on screen stay until relaunch.
    public func removeSavedIcons(since date: Date?) {
        guard let directory else { return }
        Self.removeFiles(in: directory) { modified in date.map { modified >= $0 } ?? true }
    }

    /// Deletes the files whose modification date `matches`, in the background.
    private nonisolated static func removeFiles(in directory: URL,
                                                where matches: @escaping @Sendable (Date) -> Bool) {
        Task.detached(priority: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files {
                let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
                if matches(values?.contentModificationDate ?? .distantPast) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    /// The file for an icon URL; nil for `data:` URLs, which already hold their image.
    private func file(for url: String) -> URL? {
        guard let directory, !url.lowercased().hasPrefix("data:") else { return nil }
        let name = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name)
    }

    private func savedImage(for url: String) -> NSImage? {
        guard let file = file(for: url), let data = try? Data(contentsOf: file),
              let image = NSImage(data: data), image.isValid else { return nil }
        savedImages[url] = image
        return image
    }

    private func save(_ data: Data, for url: String) {
        guard data.count <= Self.maxSavedBytes, let file = file(for: url) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }
}

// MARK: - Icons declared in HTML

extension FaviconCache {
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
}
