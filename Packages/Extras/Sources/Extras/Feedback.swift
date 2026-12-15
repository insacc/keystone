import AppShell
import Foundation

/// Bug reports and feedback. Release builds show a form that sends the report
/// directly (FeedbackForm, FeedbackSender), with no account needed. Builds
/// without a destination (development, forks) open a prefilled GitHub issue
/// instead. Beyond what the user writes or attaches, only the app and macOS
/// versions are included, never a page, tab or anything else from the profile.
enum Feedback {
    enum Kind: CaseIterable {
        case bug, feedback

        var commandTitle: String {
            switch self {
            case .bug: "Report a Bug\u{2026}"
            case .feedback: "Send Feedback\u{2026}"
            }
        }

        var issueTitle: String {
            switch self {
            case .bug: "Bug: "
            case .feedback: "Feedback: "
            }
        }

        /// The form's placeholder.
        var prompt: String {
            switch self {
            case .bug: "What happened, and what did you expect?"
            case .feedback: "What would you like to see, or what could be better?"
            }
        }

        var label: String {
            switch self {
            case .bug: "bug"
            case .feedback: "feedback"
            }
        }

        var template: String {
            switch self {
            case .bug:
                """
                **What happened?**


                **Steps to reproduce**
                1.
                2.

                **What did you expect to happen?**

                """
            case .feedback:
                """
                **What would you like to see, or what could be better?**


                **Why does it matter to you?**

                """
            }
        }
    }

    /// The system details at the bottom of every report.
    struct Environment: Equatable {
        var appVersion: String
        var macOSVersion: String
        var architecture: String

        static var current: Environment {
            let info = Bundle.main.infoDictionary ?? [:]
            let version = info["CFBundleShortVersionString"] as? String ?? "dev"
            let build = info["CFBundleVersion"] as? String
            let system = ProcessInfo.processInfo.operatingSystemVersion
            #if arch(arm64)
            let architecture = "Apple silicon"
            #else
            let architecture = "Intel"
            #endif
            return Environment(appVersion: build.map { "\(version) (\($0))" } ?? version,
                               macOSVersion: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
                               architecture: architecture)
        }

        var summary: String { "Keystone \(appVersion) · macOS \(macOSVersion) · \(architecture)" }
    }

    static let repository = URL(string: "https://github.com/insacc/keystone")!

    /// GitHub's new-issue page with the title, template and environment filled in.
    static func issueURL(_ kind: Kind, environment: Environment = .current) -> URL {
        let body = kind.template + "\n---\n" + environment.summary + "\n"
        var components = URLComponents(url: repository.appendingPathComponent("issues/new"),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "title", value: kind.issueTitle),
            URLQueryItem(name: "body", value: body),
            URLQueryItem(name: "labels", value: kind.label),
        ]
        return components.url!
    }

    /// "Report a Bug…" and "Send Feedback…" in the Help menu and the command bar.
    @MainActor
    static func register(in registry: FeatureRegistry, tabs: TabManager,
                         destination: FeedbackDestination? = .current) {
        let window = destination.map { destination in
            FeedbackWindow(model: FeedbackModel { report throws(FeedbackError) in
                try await FeedbackSender(destination: destination).send(report)
            }, shell: registry.shell)
        }
        for kind in Kind.allCases {
            registry.commands.register(Command(id: "feedback.\(kind.label)", title: kind.commandTitle,
                                               keywords: ["feedback", "bug", "report", "issue", "github", "help"],
                                               menu: .help, menuGroup: 1) {
                if let window {
                    window.show(kind)
                } else {
                    Task { await tabs.navigate(issueURL(kind).absoluteString, newTab: true) }
                }
            })
        }
    }
}
