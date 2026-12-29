import AppShell
@testable import Extras
import Foundation
import Testing

@MainActor
@Test func changelogPresentsOncePerMarketingVersion() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    func release(_ version: String) -> Changelog {
        Changelog(shell: nil, version: version, defaults: defaults)
    }
    let first = release("0.0.7")
    #expect(first.shouldPresent)
    first.markPresented()
    #expect(!release("0.0.7").shouldPresent)
    let next = release("0.0.8")
    #expect(next.shouldPresent)
    next.markPresented()
    #expect(!release("0.0.7").shouldPresent)
    #expect(!release("").shouldPresent)

    let registry = FeatureRegistry()
    next.install(in: registry)
    #expect(registry.commands.command("help.changelog")?.menu == .help)
    #expect(registry.commands.search("changelog").contains { $0.id == "help.changelog" })
}
