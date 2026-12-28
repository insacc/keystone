import Foundation

/// Downloads a live folder's source and reads its entries.
struct LiveFolderFetcher: Sendable {
    typealias Load = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    var load: Load = { try await LiveFolderFetcher.session.data(for: $0) }

    /// Keeps no cookies or cache on disk.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // A server that trickles data forever must not hold up a refresh.
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()
    static let maximumBytes = 5 * 1024 * 1024
    static let gitHubHost = "api.github.com"

    func fetch(_ source: LiveFolderSource) async throws(LiveFolderError) -> LiveFolderFeed {
        switch source {
        case .feed(let url):
            return try await fetchFeed(url)
        case .gitHubPullRequests(let owner, let repository):
            return try await fetchPullRequests(owner: owner, repository: repository)
        }
    }

    // MARK: Feeds

    private func fetchFeed(_ url: URL) async throws(LiveFolderError) -> LiveFolderFeed {
        let host = url.host() ?? url.absoluteString
        let (data, response) = try await download(URLRequest(url: url), host: host)
        guard (200..<300).contains(response.statusCode) else {
            throw .httpStatus(host: host, code: response.statusCode)
        }
        guard let document = FeedDocument.parse(data) else { throw .notAFeed }
        var seen: Set<String> = []
        let entries = document.entries.compactMap { entry -> LiveFolderEntry? in
            guard !entry.link.isEmpty, let link = URL(string: entry.link, relativeTo: url)?.absoluteURL,
                  ["http", "https"].contains(link.scheme?.lowercased() ?? ""),
                  seen.insert(link.absoluteString).inserted else { return nil }
            return LiveFolderEntry(key: link.absoluteString, title: entry.title.isEmpty ? link.absoluteString : entry.title)
        }
        return LiveFolderFeed(title: document.title.isEmpty ? host : document.title, entries: entries)
    }

    // MARK: GitHub

    private struct PullRequest: Decodable {
        var number: Int
        var title: String
        var address: String

        enum CodingKeys: String, CodingKey {
            case number, title
            case address = "html_url"
        }
    }

    private func fetchPullRequests(owner: String, repository: String) async throws(LiveFolderError) -> LiveFolderFeed {
        let host = Self.gitHubHost
        let query = "state=open&sort=updated&direction=desc&per_page=50"
        guard let url = URL(string: "https://\(host)/repos/\(owner)/\(repository)/pulls?\(query)") else {
            throw .invalidRepository
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // GitHub rejects requests without a User-Agent.
        request.setValue("Keystone", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await download(request, host: host)
        switch response.statusCode {
        case 200..<300:
            break
        case 404:
            throw .repositoryNotFound
        case let code where [403, 429].contains(code) && response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0":
            throw .rateLimited
        default:
            throw .httpStatus(host: host, code: response.statusCode)
        }
        guard let pullRequests = try? JSONDecoder().decode([PullRequest].self, from: data) else {
            throw .unreachable(host: host)
        }
        return LiveFolderFeed(title: LiveFolderText.pullRequestsTitle("\(owner)/\(repository)"),
                              entries: pullRequests.map {
                                  LiveFolderEntry(key: $0.address, title: "#\($0.number) \($0.title)")
                              })
    }

    private func download(_ request: URLRequest, host: String) async throws(LiveFolderError) -> (Data, HTTPURLResponse) {
        var request = request
        request.timeoutInterval = 20
        // "Refresh" must ask the server, not URLSession's memory cache.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await load(request), let response = response as? HTTPURLResponse else {
            throw .unreachable(host: host)
        }
        guard data.count <= Self.maximumBytes else { throw .tooLarge }
        return (data, response)
    }
}

/// The parts of an RSS or Atom document a live folder uses, as written in it.
struct FeedDocument {
    struct Entry {
        var title = ""
        var link = ""
    }

    var title = ""
    var entries: [Entry] = []

    /// Nil when `data` is not well-formed XML with an RSS or Atom root.
    static func parse(_ data: Data) -> FeedDocument? {
        let reader = FeedReader()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = reader
        return parser.parse() ? reader.document : nil
    }
}

private final class FeedReader: NSObject, XMLParserDelegate {
    private static let roots: Set<String> = ["rss", "RDF", "rdf:RDF", "feed"]
    private(set) var document = FeedDocument()
    /// Open elements, outermost first.
    private var path: [String] = []
    private var entry: FeedDocument.Entry?
    private var text = ""
    /// Depth of the title or link being read; nested markup (an XHTML title) adds to it.
    private var textDepth: Int?

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        if path.isEmpty, !Self.roots.contains(name) {
            parser.abortParsing()
            return
        }
        let parent = path.last
        path.append(name)
        guard textDepth == nil else { return }
        if name == "item" || name == "entry", entry == nil {
            entry = FeedDocument.Entry()
        } else if isEntry(parent), name == "link", let address = attributes["href"] {
            let relation = attributes["rel"] ?? "alternate"
            if relation == "alternate", entry?.link.isEmpty == true { entry?.link = Self.clean(address) }
        } else if (isEntry(parent) && (name == "title" || name == "link")) || (isFeed(parent) && name == "title") {
            text = ""
            textDepth = path.count
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if textDepth != nil { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        if textDepth != nil { text += String(bytes: block, encoding: .utf8) ?? "" }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if textDepth == path.count {
            save(Self.clean(text), of: name)
            textDepth = nil
        }
        path.removeLast()
        if name == "item" || name == "entry", !path.contains(name), let finished = entry {
            document.entries.append(finished)
            entry = nil
        }
    }

    private func save(_ value: String, of name: String) {
        if entry == nil {
            if document.title.isEmpty { document.title = value }
        } else if name == "title" {
            if entry?.title.isEmpty == true { entry?.title = value }
        } else if entry?.link.isEmpty == true {
            entry?.link = value
        }
    }

    private func isEntry(_ name: String?) -> Bool { name == "item" || name == "entry" }
    private func isFeed(_ name: String?) -> Bool { name == "channel" || name == "feed" }

    /// Trimmed, on one line.
    private static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
