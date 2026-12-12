@testable import BrowserCore
import Foundation
import Testing

@MainActor
@Test func visitsAreCountedPerProfile() async throws {
    let store = try BrowserStore.inMemory()
    let profile = try #require(try await store.profiles().first)
    let other = try await store.createProfile(name: "Other")
    try await store.recordVisit(profile: profile.id, url: "https://a.example", title: "")
    try await store.recordVisit(profile: profile.id, url: "https://a.example", title: "A")
    try await store.recordVisit(profile: other.id, url: "https://a.example", title: "A")
    try await store.updateHistoryTitle(profile: profile.id, url: "https://a.example", title: "Alpha")
    let recent = try await store.recentHistory(profile: profile.id)
    #expect(recent.count == 1)
    #expect(recent.first?.visitCount == 2 && recent.first?.title == "Alpha")

    try await store.deleteHistory(profile: profile.id, url: "https://a.example")
    #expect(try await store.recentHistory(profile: profile.id).isEmpty)
    #expect(try await store.recentHistory(profile: other.id).count == 1)
}

@MainActor
@Test func historySearchMatchesPrefixesAndRanksSensibly() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let store = try BrowserStore.inMemory(now: { now })
    let profile = try #require(try await store.profiles().first).id
    let old = now.addingTimeInterval(-90 * 86_400)
    try await store.recordVisit(profile: profile, url: "https://github.com/keystone", title: "Keystone on GitHub", at: now)
    for _ in 0..<5 {
        try await store.recordVisit(profile: profile, url: "https://news.example/github-story",
                                    title: "A story about something", at: old)
    }
    try await store.recordVisit(profile: profile, url: "https://blog.example/post", title: "Why GitHub matters", at: old)
    try await store.recordVisit(profile: profile, url: "https://unrelated.example", title: "Cooking", at: now)

    let results = try await store.searchHistory(profile: profile, query: "git")
    #expect(results.count == 3)
    #expect(results.first?.entry.url == "https://github.com/keystone")  // host prefix + title + recent
    #expect(results.map(\.score) == results.map(\.score).sorted(by: >))

    let both = try await store.searchHistory(profile: profile, query: "keystone git")
    #expect(both.map(\.entry.url) == ["https://github.com/keystone"])
    #expect(try await store.searchHistory(profile: profile, query: "  \"* ").isEmpty)
    #expect(try await store.searchHistory(profile: profile, query: "cook").first?.entry.title == "Cooking")
}

@MainActor
@Test func titleMatchesOutrankURLOnlyMatches() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let store = try BrowserStore.inMemory(now: { now })
    let profile = try #require(try await store.profiles().first).id
    try await store.recordVisit(profile: profile, url: "https://example.org/swift", title: "Unrelated", at: now)
    try await store.recordVisit(profile: profile, url: "https://example.org/page", title: "Swift concurrency", at: now)
    let results = try await store.searchHistory(profile: profile, query: "swift")
    #expect(results.first?.entry.title == "Swift concurrency")
}

@MainActor
@Test func clearHistorySince() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let store = try BrowserStore.inMemory(now: { now })
    let profile = try #require(try await store.profiles().first).id
    try await store.recordVisit(profile: profile, url: "https://old.example", title: "Old", at: now.addingTimeInterval(-7200))
    try await store.recordVisit(profile: profile, url: "https://new.example", title: "New", at: now)
    try await store.clearHistory(profile: profile, since: now.addingTimeInterval(-3600))
    #expect(try await store.recentHistory(profile: profile).map(\.title) == ["Old"])
    #expect(try await store.searchHistory(profile: profile, query: "new").isEmpty)
    try await store.clearHistory(profile: profile)
    #expect(try await store.recentHistory(profile: profile).isEmpty)
}

@MainActor
@Test func importedHistoryMergesAndIsSearchable() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let store = try BrowserStore.inMemory(now: { now })
    let profile = try #require(try await store.profiles().first).id
    try await store.recordVisit(profile: profile, url: "https://known.example", title: "", at: now)
    let entries = [
        HistoryEntry(profileID: profile, url: "https://known.example", title: "Known", visitedAt: now.addingTimeInterval(-60),
                     visitCount: 9),
        HistoryEntry(profileID: profile, url: "https://imported.example", title: "Imported page", visitedAt: now,
                     visitCount: 3),
    ]
    #expect(try await store.importHistory(entries) == 1)
    #expect(try await store.importHistory(entries) == 0, "importing again adds nothing")
    let recent = try await store.recentHistory(profile: profile)
    let known = try #require(recent.first { $0.url == "https://known.example" })
    #expect(known.title == "Known")
    #expect(known.visitCount == 9)
    #expect(known.visitedAt == now)
    #expect(recent.first { $0.url == "https://imported.example" }?.visitCount == 3)
    #expect(try await store.searchHistory(profile: profile, query: "imported").first?.entry.url == "https://imported.example")
}
