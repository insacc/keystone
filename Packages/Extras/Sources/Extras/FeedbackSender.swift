import Foundation

/// Where reports go: a Sentry DSN, `https://<public key>@<host>/<project id>`.
/// It can only submit reports, not read them, so it is fine to ship in the app.
struct FeedbackDestination: Equatable, Sendable {
    let dsn: String
    let publicKey: String
    let endpoint: URL

    init?(dsn: String) {
        guard let parts = URLComponents(string: dsn), let scheme = parts.scheme, ["http", "https"].contains(scheme),
              let key = parts.user, !key.isEmpty, let host = parts.host, !host.isEmpty else { return nil }
        let project = parts.path.split(separator: "/").joined()
        guard !project.isEmpty, project.allSatisfy(\.isNumber) else { return nil }
        var endpoint = URLComponents()
        endpoint.scheme = scheme
        endpoint.host = host
        endpoint.port = parts.port
        endpoint.path = "/api/\(project)/envelope/"
        guard let url = endpoint.url else { return nil }
        self.dsn = dsn
        publicKey = key
        self.endpoint = url
    }

    /// Set by the build (KEYSTONE_FEEDBACK_DSN, Release only). Nil in development builds and forks.
    static var current: FeedbackDestination? {
        (Bundle.main.object(forInfoDictionaryKey: "KSFeedbackDSN") as? String).flatMap(FeedbackDestination.init(dsn:))
    }
}

/// One report, holding only what the user typed or chose to attach, plus the version line.
struct FeedbackReport: Equatable, Sendable {
    /// Sentry rejects longer messages (counted in Unicode code points).
    static let messageLimit = 4096

    var kind: Feedback.Kind
    var message: String
    var email: String
    /// JPEG data, only when the user attached it.
    var screenshot: Data?
    var environment: Feedback.Environment
}

enum FeedbackError: Error, Equatable {
    case tooMany, offline, rejected

    var message: String {
        switch self {
        case .tooMany: "Too many reports right now. Your text is still here; please try again later."
        case .offline: "Couldn\u{2019}t connect. Your text is still here; check your connection and try again."
        case .rejected: "The report couldn\u{2019}t be delivered. Your text is still here; please try again later."
        }
    }
}

/// Sends a report as a single request to Sentry's User Feedback. No Sentry SDK:
/// nothing is collected or sent except when the user presses Send.
struct FeedbackSender: Sendable {
    var destination: FeedbackDestination
    var transport: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
        try await URLSession(configuration: .ephemeral).data(for: request)
    }

    func send(_ report: FeedbackReport) async throws(FeedbackError) {
        let response: URLResponse
        do {
            (_, response) = try await transport(request(for: report, id: UUID(), date: Date()))
        } catch {
            throw .offline
        }
        guard let http = response as? HTTPURLResponse else { throw .rejected }
        if http.statusCode == 429 || Self.isLimited(http.value(forHTTPHeaderField: "X-Sentry-Rate-Limits")) {
            throw .tooMany
        }
        guard (200..<300).contains(http.statusCode) else { throw .rejected }
    }

    /// A report over quota can still be answered with 200 and this header
    /// (`seconds:categories:scope,…`; no categories means all of them).
    static func isLimited(_ header: String?) -> Bool {
        (header ?? "").split(separator: ",").contains { limit in
            let fields = limit.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count > 1 else { return false }
            return fields[1].isEmpty || fields[1].split(separator: ";").contains("feedback")
        }
    }

    func request(for report: FeedbackReport, id: UUID, date: Date) throws -> URLRequest {
        var request = URLRequest(url: destination.endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-sentry-envelope", forHTTPHeaderField: "Content-Type")
        request.setValue("Sentry sentry_version=7, sentry_client=keystone.feedback/1.0, sentry_key=\(destination.publicKey)",
                         forHTTPHeaderField: "X-Sentry-Auth")
        request.httpBody = try envelope(for: report, id: id, date: date)
        return request
    }

    /// Newline-separated: envelope header, then a header and payload per item.
    private func envelope(for report: FeedbackReport, id: UUID, date: Date) throws -> Data {
        let eventID = id.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var feedback: [String: Any] = ["message": report.message]
        if !report.email.isEmpty { feedback["contact_email"] = report.email }
        let event: [String: Any] = [
            "event_id": eventID,
            "timestamp": date.timeIntervalSince1970,
            "platform": "other",
            "level": "info",
            "release": "keystone@\(report.environment.appVersion)",
            "tags": [
                "kind": report.kind.label,
                "macos": report.environment.macOSVersion,
                "arch": report.environment.architecture,
            ],
            "contexts": ["feedback": feedback],
            // Do not record the sender's IP address.
            "sdk": ["name": "keystone.feedback", "version": "1.0", "settings": ["infer_ip": "never"]] as [String: Any],
        ]
        let payload = try JSONSerialization.data(withJSONObject: event, options: .sortedKeys)
        var body = try line(["event_id": eventID, "dsn": destination.dsn, "sent_at": date.formatted(.iso8601)])
        body += try line(["type": "feedback", "length": payload.count]) + payload + Data("\n".utf8)
        if let screenshot = report.screenshot {
            body += try line([
                "type": "attachment", "length": screenshot.count, "filename": "screenshot.jpg", "content_type": "image/jpg",
            ])
            body += screenshot + Data("\n".utf8)
        }
        return body
    }

    private func line(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)
    }
}
