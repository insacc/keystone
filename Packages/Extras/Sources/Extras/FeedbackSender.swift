import Foundation

/// Where reports go: an Orbit (Stackwire) project. Its feedback endpoint needs
/// only the public project id, which can file reports but not read them, so it
/// is fine to ship in the app and in its open source.
struct FeedbackDestination: Equatable, Sendable {
    static let defaultBaseURL = URL(string: "https://api.stackwire.app")!

    let projectId: String
    let endpoint: URL

    init?(projectId: String, baseURL: URL = FeedbackDestination.defaultBaseURL) {
        let id = projectId.trimmingCharacters(in: .whitespacesAndNewlines)
        // An unset build setting reaches Info.plist as "" or, unexpanded, "$(NAME)".
        guard !id.isEmpty, !id.contains("$("), !id.contains(where: \.isWhitespace) else { return nil }
        self.projectId = id
        endpoint = baseURL.appending(path: "v1/feedback/")
    }

    /// Set by the build (KEYSTONE_FEEDBACK_PROJECT, Release only). Nil in development builds and forks.
    static var current: FeedbackDestination? {
        (Bundle.main.object(forInfoDictionaryKey: "KSFeedbackProjectID") as? String)
            .flatMap { FeedbackDestination(projectId: $0) }
    }
}

/// One report, holding only what the user typed or chose to attach, plus the version line.
struct FeedbackReport: Equatable, Sendable {
    /// Orbit rejects longer messages.
    static let messageLimit = 5000

    var kind: Feedback.Kind
    var message: String
    var email: String
    /// JPEG data, only when the user attached it. Not sent until Orbit takes attachments.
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

/// Sends a report as a single request to Orbit's feedback endpoint. No SDK:
/// nothing is collected or sent except when the user presses Send.
struct FeedbackSender: Sendable {
    /// Whether reports can carry the window picture. Off until Orbit accepts attachments.
    static let supportsAttachments = false

    var destination: FeedbackDestination
    var transport: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
        try await URLSession(configuration: .ephemeral).data(for: request)
    }

    /// A POST, never retried: a replay would file the same report twice.
    func send(_ report: FeedbackReport) async throws(FeedbackError) {
        let response: URLResponse
        do {
            (_, response) = try await transport(request(for: report))
        } catch {
            throw .offline
        }
        guard let http = response as? HTTPURLResponse else { throw .rejected }
        if http.statusCode == 429 { throw .tooMany }
        guard (200..<300).contains(http.statusCode) else { throw .rejected }
    }

    func request(for report: FeedbackReport) throws -> URLRequest {
        var request = URLRequest(url: destination.endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(destination.projectId, forHTTPHeaderField: "X-Project-Id")
        // Orbit's enums are integers: kind feedback 1, bug 2; platform macOS 1.
        var body: [String: Any] = [
            "kind": report.kind == .bug ? 2 : 1,
            "message": report.message,
            "platform": 1,
            "app_version": report.environment.appVersion,
            "metadata": [
                "macos": report.environment.macOSVersion,
                "arch": report.environment.architecture,
            ],
        ]
        if !report.email.isEmpty { body["email"] = report.email }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        return request
    }
}
