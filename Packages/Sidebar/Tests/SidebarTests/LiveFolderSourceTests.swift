import Foundation
@testable import Sidebar
import Testing

private func parsed(_ input: String, _ kind: LiveFolderSourceKind) -> Result<LiveFolderSource, LiveFolderError> {
    do throws(LiveFolderError) {
        return .success(try LiveFolderSource.parse(input, as: kind))
    } catch {
        return .failure(error)
    }
}

@Test(arguments: [
    ("https://a.test/feed", "https://a.test/feed"),
    ("  a.test/feed.xml\n", "https://a.test/feed.xml"),
    ("http://a.test/feed", "https://a.test/feed"),
    ("HTTPS://a.test/feed?x=1", "https://a.test/feed?x=1"),
    ("a.test:8443/feed", "https://a.test:8443/feed"),
])
func feedAddressesBecomeHTTPS(input: String, expected: String) throws {
    #expect(parsed(input, .feed) == .success(.feed(url: try #require(URL(string: expected)))))
}

@Test(arguments: ["", "ftp://example.com/feed", "mailto:a@b.test", "javascript:alert(1)", "https://", "file:///tmp/a", "not a feed"])
func otherFeedAddressesAreRefused(input: String) {
    #expect(parsed(input, .feed) == .failure(.invalidFeedAddress))
}

@Test(arguments: [
    "owner/my.repo", " owner/my.repo ", "github.com/owner/my.repo", "https://github.com/owner/my.repo",
    "https://www.github.com/owner/my.repo/", "http://github.com/owner/my.repo/pulls",
    "https://github.com/owner/my.repo/pulls/", "https://github.com/owner/my.repo.git",
])
func repositoriesAreReadFromNamesAndAddresses(input: String) {
    #expect(parsed(input, .gitHubPullRequests) == .success(.gitHubPullRequests(owner: "owner", repository: "my.repo")))
}

@Test(arguments: ["", "not a repo", "owner", "owner/", "/repo", "a/b/c", "https://gitlab.com/a/b", "../..", "owner/.git", "a/b?c"])
func otherRepositoriesAreRefused(input: String) {
    #expect(parsed(input, .gitHubPullRequests) == .failure(.invalidRepository))
}

@Test func statusTextsDescribeTheLastRefresh() throws {
    let now = Date()
    var live = LiveFolderPayload(source: .feed(url: try #require(URL(string: "https://a.test"))))
    #expect(live.statusText(now: now) == "Not refreshed yet")
    #expect(live.isDue(at: now))
    live.lastRefreshedAt = now
    live.lastAttemptAt = now.addingTimeInterval(-29 * 60)
    #expect(live.statusText(now: now).hasPrefix("Updated "))
    #expect(!live.isDue(at: now))
    live.lastAttemptAt = now.addingTimeInterval(-30 * 60)
    #expect(live.isDue(at: now))
    live.lastError = "Couldn't reach a.test."
    #expect(live.statusText(now: now) == "Couldn't refresh: Couldn't reach a.test.")
}

// MARK: Fetching

private let feedURL = URL(string: "https://a.test/blog/feed.xml")!

private func fetcher(_ body: String, status: Int = 200, headers: [String: String] = [:]) -> LiveFolderFetcher {
    LiveFolderFetcher { request in
        (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

private func failure(_ fetcher: LiveFolderFetcher, _ source: LiveFolderSource = .feed(url: feedURL)) async -> LiveFolderError? {
    do throws(LiveFolderError) {
        _ = try await fetcher.fetch(source)
        return nil
    } catch {
        return error
    }
}

@Test func rssItemsBecomeEntries() async throws {
    let feed = try await fetcher("""
    <?xml version="1.0"?>
    <rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom" xmlns:media="http://search.yahoo.com/mrss/"><channel>
      <atom:link href="https://a.test/feed.xml" rel="self"/>
      <image><title>Logo</title><link>https://a.test/logo</link></image>
      <title> A &amp; B </title><link>https://a.test/</link>
      <item><title><![CDATA[First <one>]]></title><media:title>No</media:title><link>https://a.test/1</link></item>
      <item><title>Relative</title><link>../2</link></item>
      <item><title>Again</title><link>https://a.test/1</link></item>
      <item><title>No link</title></item>
      <item><title>Other scheme</title><link>javascript:alert(1)</link></item>
      <item><link>https://a.test/3</link></item>
    </channel></rss>
    """).fetch(.feed(url: feedURL))
    #expect(feed == LiveFolderFeed(title: "A & B", entries: [
        LiveFolderEntry(key: "https://a.test/1", title: "First <one>"),
        LiveFolderEntry(key: "https://a.test/2", title: "Relative"),
        LiveFolderEntry(key: "https://a.test/3", title: "https://a.test/3"),
    ]))
}

@Test func rss1ItemsOutsideTheChannelAreRead() async throws {
    let feed = try await fetcher("""
    <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/">
      <channel><title>Old</title><link>https://a.test/</link></channel>
      <item><title>One</title><link>https://a.test/1</link></item>
    </rdf:RDF>
    """).fetch(.feed(url: feedURL))
    #expect(feed == LiveFolderFeed(title: "Old", entries: [LiveFolderEntry(key: "https://a.test/1", title: "One")]))
}

@Test func atomEntriesUseTheirAlternateLink() async throws {
    let feed = try await fetcher("""
    <feed xmlns="http://www.w3.org/2005/Atom"><title>Atom</title><link rel="self" href="https://a.test/self"/>
      <entry><title type="xhtml"><div>Rich <b>title</b></div></title>
        <link rel="edit" href="https://a.test/edit"/><link rel="alternate" href="https://a.test/1"/>
        <source><title>Elsewhere</title></source><content type="xhtml"><div><title>Inner</title></div></content></entry>
      <entry><title>Two</title><link href="/2"/></entry>
    </feed>
    """).fetch(.feed(url: feedURL))
    #expect(feed == LiveFolderFeed(title: "Atom", entries: [
        LiveFolderEntry(key: "https://a.test/1", title: "Rich title"),
        LiveFolderEntry(key: "https://a.test/2", title: "Two"),
    ]))
}

@Test func anEmptyFeedIsNotAnError() async throws {
    let feed = try await fetcher("<rss><channel></channel></rss>").fetch(.feed(url: feedURL))
    #expect(feed == LiveFolderFeed(title: "a.test", entries: []))
}

@Test func feedProblemsAreReported() async {
    #expect(await failure(fetcher("<html><head><title>Page</title></head></html>")) == .notAFeed)
    #expect(await failure(fetcher("<rss><channel><title>Cut")) == .notAFeed)
    #expect(await failure(fetcher("")) == .notAFeed)
    #expect(await failure(fetcher("", status: 500)) == .httpStatus(host: "a.test", code: 500))
    #expect(await failure(LiveFolderFetcher { _ in throw URLError(.cannotFindHost) }) == .unreachable(host: "a.test"))
    let limit = LiveFolderFetcher.maximumBytes
    #expect(await failure(fetcher(String(repeating: " ", count: limit + 1))) == .tooLarge)
    #expect(await failure(fetcher(String(repeating: " ", count: limit))) == .notAFeed, "exactly 5 MB is still read")
}

private let repository = LiveFolderSource.gitHubPullRequests(owner: "o", repository: "r")

@Test func pullRequestsKeepGitHubsOrder() async throws {
    let fetcher = LiveFolderFetcher { request in
        let url = request.url!
        #expect(url.absoluteString
            == "https://api.github.com/repos/o/r/pulls?state=open&sort=updated&direction=desc&per_page=50")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Keystone")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
        #expect(request.timeoutInterval == 20)
        let body = """
        [{"number": 9, "title": "Newer", "html_url": "https://github.com/o/r/pull/9", "draft": false},
         {"number": 3, "title": "Older", "html_url": "https://github.com/o/r/pull/3"}]
        """
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    #expect(try await fetcher.fetch(repository) == LiveFolderFeed(title: "o/r Pull Requests", entries: [
        LiveFolderEntry(key: "https://github.com/o/r/pull/9", title: "#9 Newer"),
        LiveFolderEntry(key: "https://github.com/o/r/pull/3", title: "#3 Older"),
    ]))
}

@Test func gitHubProblemsAreReported() async {
    let exhausted = ["x-ratelimit-remaining": "0"]
    #expect(await failure(fetcher("{}", status: 404), repository) == .repositoryNotFound)
    #expect(await failure(fetcher("{}", status: 403, headers: exhausted), repository) == .rateLimited)
    #expect(await failure(fetcher("{}", status: 429, headers: exhausted), repository) == .rateLimited)
    #expect(await failure(fetcher("{}", status: 403), repository) == .httpStatus(host: "api.github.com", code: 403))
    #expect(await failure(fetcher("{}", status: 500, headers: exhausted), repository)
        == .httpStatus(host: "api.github.com", code: 500))
}
