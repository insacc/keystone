import Foundation

/// Turns what the user typed in an address field into a URL.
///
/// - Anything with a scheme (`https:`, `file:`, `about:`, `mailto:`…) is used as-is.
/// - Domain-like input (`example.com`, `localhost:3000`, `192.168.1.1/x`) gets `https://`
///   (`http://` for localhost and IP addresses).
/// - Everything else is a search with `searchTemplate` (`%s` = the query).
public enum AddressInput {
    public static let defaultSearchTemplate = "https://www.google.com/search?q=%s"

    private static let knownSchemes: Set<String> = [
        "http", "https", "file", "about", "chrome", "data", "javascript", "mailto", "ftp", "blob", "view-source", "tel",
    ]

    public static func url(for input: String, searchTemplate: String = defaultSearchTemplate) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = schemeURL(text) { return url }
        if !text.contains(" "), let host = hostPart(text), isDomainLike(host) {
            let scheme = isLocal(host) ? "http" : "https"
            if let url = URL(string: "\(scheme)://\(text)") { return url }
        }
        return searchURL(text, template: searchTemplate)
    }

    public static func searchURL(_ query: String, template: String = defaultSearchTemplate) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
    }

    private static func schemeURL(_ text: String) -> URL? {
        guard !text.contains(" "), let colon = text.firstIndex(of: ":") else { return nil }
        let scheme = text[..<colon].lowercased()
        guard knownSchemes.contains(scheme) else { return nil }
        // "localhost:3000" has a colon but no known scheme, handled as a domain.
        return URL(string: text)
    }

    private static func hostPart(_ text: String) -> String? {
        let end = text.firstIndex { "/?#".contains($0) } ?? text.endIndex
        let authority = text[..<end]
        let host = authority.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
        if authority.contains(":") {
            let port = authority.split(separator: ":", maxSplits: 1).last ?? ""
            guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return nil }
        }
        return host.isEmpty ? nil : host.lowercased()
    }

    private static func isDomainLike(_ host: String) -> Bool {
        if isLocal(host) { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        guard labels.allSatisfy({ $0.unicodeScalars.allSatisfy(allowed.contains) }) else { return false }
        // The top-level label is letters (com, dev, co) or the host is an IPv4 address.
        guard let tld = labels.last else { return false }
        return tld.allSatisfy(\.isLetter) && tld.count >= 2 || isIPv4(host)
    }

    private static func isLocal(_ host: String) -> Bool {
        host == "localhost" || host.hasSuffix(".localhost") || isIPv4(host)
    }

    private static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".")
        return parts.count == 4 && parts.allSatisfy { part in Int(part).map { (0...255).contains($0) } ?? false }
    }
}
