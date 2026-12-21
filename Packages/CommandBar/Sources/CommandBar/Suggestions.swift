import Foundation

/// Search suggestions from the configured engine's suggest endpoint.
///
/// The endpoint is derived from the search template's host. Engines without a
/// known endpoint (or a custom template) get no suggestions.
enum SuggestEndpoint {
    static func url(searchTemplate: String, query: String) -> URL? {
        guard let host = URL(string: searchTemplate.replacingOccurrences(of: "%s", with: "x"))?.host()?.lowercased()
        else { return nil }
        let template: String
        if host.contains("google.") {
            template = "https://suggestqueries.google.com/complete/search?client=firefox&q=%s"
        } else if host.contains("duckduckgo.") {
            template = "https://duckduckgo.com/ac/?type=list&q=%s"
        } else if host.contains("bing.") {
            template = "https://api.bing.com/osjson.aspx?query=%s"
        } else {
            return nil
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
    }

    /// Parses the OpenSearch suggestion format: `["query", ["one", "two", …], …]`.
    static func parse(_ data: Data) -> [String] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any], array.count > 1,
              let suggestions = array[1] as? [String] else { return [] }
        return suggestions
    }
}

/// The configured search engine's display name, or nil for a custom engine.
enum SearchEngineName {
    private static let names = ["google": "Google", "duckduckgo": "DuckDuckGo", "bing": "Bing", "kagi": "Kagi"]

    static func name(searchTemplate: String) -> String? {
        guard let host = URL(string: searchTemplate.replacingOccurrences(of: "%s", with: "x"))?.host()?.lowercased()
        else { return nil }
        return host.split(separator: ".").lazy.compactMap { names[String($0)] }.first
    }
}

/// Fetches suggestions, debounced, cancelling stale requests.
@MainActor
final class SuggestionFetcher {
    var debounce: Duration = .milliseconds(120)
    var searchTemplate: String
    /// Injected in tests.
    var load: @Sendable (URL) async throws -> Data
    private var task: Task<Void, Never>?

    init(searchTemplate: String, load: (@Sendable (URL) async throws -> Data)? = nil) {
        self.searchTemplate = searchTemplate
        self.load = load ?? { url in
            var request = URLRequest(url: url, timeoutInterval: 3)
            request.httpShouldHandleCookies = false
            return try await URLSession(configuration: .ephemeral).data(for: request).0
        }
    }

    /// Requests suggestions for `query`; `deliver` runs on the main actor with the
    /// result unless another request replaced this one first.
    func request(_ query: String, deliver: @escaping @MainActor ([String]) -> Void) {
        task?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, !trimmed.contains("://"),
              let url = SuggestEndpoint.url(searchTemplate: searchTemplate, query: trimmed) else {
            deliver([])
            return
        }
        let load = load
        let debounce = debounce
        task = Task {
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            let data = try? await load(url)
            guard !Task.isCancelled else { return }
            deliver(data.map(SuggestEndpoint.parse) ?? [])
        }
    }

    func cancel() { task?.cancel() }
}
