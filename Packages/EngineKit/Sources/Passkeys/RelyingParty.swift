import Foundation

public struct RelyingParty: Sendable {
    public let host: String
    public let id: String
    public let needsDomainCheck: Bool

    public init(origin: String, id: String?) throws {
        guard let url = URL(string: origin), let host = url.host()?.lowercased(), !host.isEmpty,
              url.scheme == "https" || (url.scheme == "http" && (host == "localhost" || host.hasSuffix(".localhost"))),
              !host.contains(":"), inet_addr(host) == INADDR_NONE, host != "255.255.255.255" else {
            throw PasskeyError.security
        }
        let requested = id ?? host
        guard !requested.isEmpty, requested.utf8.allSatisfy({ $0 < 128 }), !requested.hasPrefix(".") else {
            throw PasskeyError.security
        }
        self.host = host
        self.id = requested.lowercased()
        needsDomainCheck = self.id != host
        if needsDomainCheck && !host.hasSuffix("." + self.id) { throw PasskeyError.security }
    }
}
