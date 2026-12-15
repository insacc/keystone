@testable import AppShell
import Foundation
import Testing

private func resolve(_ input: String) -> String? {
    AddressInput.url(for: input, searchTemplate: "https://search.test/?q=%s")?.absoluteString
}

@Test(arguments: [
    ("https://example.com/a?b=c", "https://example.com/a?b=c"),
    ("http://example.com", "http://example.com"),
    ("file:///tmp/x.html", "file:///tmp/x.html"),
    ("about:blank", "about:blank"),
    ("mailto:someone@example.com", "mailto:someone@example.com"),
    ("chrome://version", "chrome://version"),
])
func schemeURLsAreUsedAsIs(input: String, expected: String) {
    #expect(resolve(input) == expected)
}

@Test(arguments: [
    ("example.com", "https://example.com"),
    ("  news.ycombinator.com/item?id=1 ", "https://news.ycombinator.com/item?id=1"),
    ("sub.domain.co.uk", "https://sub.domain.co.uk"),
    ("localhost:3000", "http://localhost:3000"),
    ("localhost", "http://localhost"),
    ("192.168.1.10/admin", "http://192.168.1.10/admin"),
    ("my-site.dev:8443/x", "https://my-site.dev:8443/x"),
])
func domainLikeInputGetsAScheme(input: String, expected: String) {
    #expect(resolve(input) == expected)
}

@Test(arguments: [
    ("swift concurrency", "https://search.test/?q=swift%20concurrency"),
    ("hello", "https://search.test/?q=hello"),
    ("what is 1+1?", "https://search.test/?q=what%20is%201%2B1%3F"),
    ("a&b=c", "https://search.test/?q=a%26b%3Dc"),
    ("file.txt is missing", "https://search.test/?q=file.txt%20is%20missing"),
    ("example.c", "https://search.test/?q=example.c"),
    ("1.5", "https://search.test/?q=1.5"),
    ("localhost:abc", "https://search.test/?q=localhost:abc"),
    ("çay nasıl demlenir", "https://search.test/?q=%C3%A7ay%20nas%C4%B1l%20demlenir"),
])
func everythingElseIsASearch(input: String, expected: String) {
    #expect(resolve(input) == expected)
}

@Test func emptyInputIsNothing() {
    #expect(AddressInput.url(for: "   ") == nil)
}

@Test func defaultSearchEngineIsGoogle() {
    #expect(AddressInput.url(for: "keystone browser")?.host() == "www.google.com")
}
