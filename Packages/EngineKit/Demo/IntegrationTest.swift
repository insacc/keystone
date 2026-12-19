import AppKit
import EngineKitCEF
import os

/// End-to-end checks of the CEF engine against Resources/fixture.html. Needs no
/// network: blocked requests, popups and downloads all use local or invalid URLs.
@MainActor
struct IntegrationTest {
    let app: DemoAppDelegate
    var tab: CEFTab { app.tab }
    var events: DemoTabDelegate { app.events }

    private final class Results {
        var failures: [String] = []
        var passes = 0
    }
    private let results = Results()

    func run() async -> Bool {
        log("integration: start")
        await sameDocumentHistory()
        await scripting()
        await pageActions()
        await navigation()
        await popupsAndDialogs()
        await lifecycle()
        log("integration: \(results.passes) passed, \(results.failures.count) failed")
        for failure in results.failures { log("integration: FAIL \(failure)") }
        return results.failures.isEmpty
    }

    /// Runs first: it needs a tab with a single history entry.
    private func sameDocumentHistory() async {
        await check("pushState updates canGoBack and canGoForward") {
            try await waitFor("first load") { tab.state.title == "EngineKit Fixture" && !tab.state.isLoading }
            try expect(!tab.state.canGoBack && !tab.state.canGoForward, "fresh tab has history")
            _ = try await tab.executeJavaScript("history.replaceState(null, '', '#zero')", userGesture: true)
            try await waitFor("replaceState") { tab.state.url?.fragment() == "zero" }
            try expect(!tab.state.canGoBack, "replaceState enabled back")
            for fragment in ["one", "two"] {
                _ = try await tab.executeJavaScript("history.pushState(null, '', '#\(fragment)')", userGesture: true)
                try await waitFor("push \(fragment)") { tab.state.url?.fragment() == fragment && tab.state.canGoBack }
                try expect(!tab.state.canGoForward, "forward at the newest entry")
            }
            tab.goBack()
            try await waitFor("back to one") {
                tab.state.url?.fragment() == "one" && tab.state.canGoBack && tab.state.canGoForward
            }
            tab.goBack()
            try await waitFor("back to the oldest entry") {
                tab.state.url?.fragment() == "zero" && !tab.state.canGoBack && tab.state.canGoForward
            }
            _ = try await tab.executeJavaScript("history.pushState(null, '', '#three')", userGesture: true)
            try await waitFor("push drops forward entries") {
                tab.state.url?.fragment() == "three" && tab.state.canGoBack && !tab.state.canGoForward
            }
        }
    }

    private func scripting() async {
        await check("loads the fixture") {
            try await waitFor("title") { tab.state.title == "EngineKit Fixture" && !tab.state.isLoading }
        }
        await check("executeJavaScript returns values and awaits promises") {
            try expect(try await tab.executeJavaScript("1 + 2") as? Int == 3, "1 + 2")
            try expect(try await tab.executeJavaScript("Promise.resolve('ok')") as? String == "ok", "promise")
            try expect(try await tab.executeJavaScript("document.title") as? String == "EngineKit Fixture", "title")
            try expect(try await tab.executeJavaScript("undefined") == nil, "undefined is nil")
        }
        await check("executeJavaScript throws page exceptions") {
            do {
                _ = try await tab.executeJavaScript("throw new Error('boom')")
                throw Failure("no error thrown")
            } catch EngineError.javaScript(let message) {
                try expect(message.contains("boom"), "message: \(message)")
            }
        }
        await check("console messages reach the delegate") {
            let seen = Flag()
            events.onConsole = { if $0.message == "ping-from-test" { seen.set() } }
            _ = try await tab.executeJavaScript("console.log('ping-from-test')")
            try await waitFor("console") { seen.value }
        }
        let background = "rgb(1, 2, 3)"
        let readBackground = "getComputedStyle(document.body).backgroundColor"
        var cssKey: CSSKey?
        await check("insertCSS applies now") {
            cssKey = try await tab.insertCSS("body { background: \(background) !important; }")
            try expect(try await tab.executeJavaScript(readBackground) as? String == background, "background")
        }
        await check("insertCSS survives navigation") {
            let url = try required(tab.state.url)
            tab.load(URL(string: url.absoluteString.components(separatedBy: "#")[0] + "?reload=1")!)
            try await waitFor("reload") { tab.state.url?.query() == "reload=1" && !tab.state.isLoading }
            try await waitFor("style after reload") {
                (try? await tab.executeJavaScript(readBackground) as? String) == background
            }
        }
        await check("removeCSS removes it") {
            await tab.removeCSS(try required(cssKey))
            try expect(try await tab.executeJavaScript(readBackground) as? String != background, "still styled")
        }
    }

    private func pageActions() async {
        await check("find counts matches") {
            let result = await tab.find("needle", forward: true, matchCase: false)
            try expect(result.matchCount == 3, "count \(result.matchCount)")
            tab.stopFind(clearSelection: true)
        }
        await check("snapshot captures the page") {
            let image = try required(await tab.takeSnapshot())
            try expect(image.size.width > 100 && image.size.height > 100, "size \(image.size)")
        }
        await check("zoom is reported") {
            tab.setZoom(1.5)
            try expect(tab.state.zoomFactor == 1.5, "zoom")
            tab.setZoom(1)
        }
        await check("request filter sees and blocks requests") {
            let hits = Counter()
            engine.requestFilter = ClosureRequestFilter { request in
                guard request.url.host() == "blocked.invalid" else { return .allow }
                hits.increment()
                return .block
            }
            defer { engine.requestFilter = nil }
            let outcome = try await tab.executeJavaScript("""
                new Promise(done => { const img = new Image(); img.onload = () => done('loaded');
                  img.onerror = () => done('error'); img.src = 'https://blocked.invalid/pixel.png?' + Date.now(); })
                """) as? String
            try expect(outcome == "error", "outcome \(outcome ?? "nil")")
            try expect(hits.value > 0, "filter not consulted")
        }
    }

    private func navigation() async {
        await check("shouldNavigate can cancel and redirect into a new tab") {
            var newTabs: [URL] = []
            events.onNewTab = { url, _ in newTabs.append(url) }
            events.navigationDecider = { request in
                request.url.host() == "cancel.invalid" ? .cancel
                    : request.url.host() == "elsewhere.invalid" ? .openInNewTab(.background) : .allow
            }
            let aborted = Flag()
            events.onConsole = {
                if $0.message.hasPrefix("Load failed (-3)"), $0.source.contains("elsewhere.invalid") { aborted.set() }
            }
            defer {
                events.navigationDecider = nil
                events.onConsole = nil
            }
            let before = tab.state.url
            _ = try await tab.executeJavaScript("location.href = 'https://cancel.invalid/'")
            _ = try await tab.executeJavaScript("location.href = 'https://elsewhere.invalid/'")
            try await waitFor("new-tab request") { newTabs.contains { $0.host() == "elsewhere.invalid" } }
            try await waitFor("cancelled load report") { aborted.value }
            try expect(tab.state.url == before, "navigated away")
        }
        await check("a page that fails to load takes over the address and icon") {
            let before = try required(tab.state.url)
            let failed = URL(string: "https://failed.invalid/page")!
            // With a gesture, like a clicked link: Back skips pages that navigated away without one.
            _ = try await tab.executeJavaScript("location.href = '\(failed.absoluteString)'", userGesture: true)
            try await waitFor("failed address") { tab.state.url == failed && !tab.state.isLoading }
            try expect(tab.state.faviconData == nil, "old icon image kept")
            let icon = tab.state.faviconURL
            try expect(icon == nil || icon?.host() == failed.host(), "old icon address kept: \(String(describing: icon))")
            tab.goBack()
            try await waitFor("address after going back") {
                tab.state.url == before && tab.state.title == "EngineKit Fixture" && !tab.state.isLoading
            }
        }
    }

    private func popupsAndDialogs() async {
        await check("window.open without features asks for a new tab") {
            var requested: URL?
            events.onNewTab = { url, _ in requested = url }
            _ = try await tab.executeJavaScript("window.open('https://newtab.invalid/')", userGesture: true)
            try await waitFor("wantsNewTab") { requested?.host() == "newtab.invalid" }
        }
        await check("popups open as tabs that close with window.close") {
            var popup: (any EngineTab)?
            var closed = false
            events.onPopup = { tab, _ in popup = tab }
            events.onClose = { if $0 === popup { closed = true } }
            _ = try await tab.executeJavaScript(
                "window.__popup = window.open('about:blank', 'auth', 'width=420,height=520'); !!window.__popup",
                userGesture: true)
            try await waitFor("popup") { popup != nil }
            let opened = try required(popup)
            try await waitFor("popup browser") {
                (try? await opened.executeJavaScript("window.opener !== null") as? Bool) == true
            }
            _ = try await tab.executeJavaScript("window.__popup.close()")
            try await waitFor("popup closed") { closed }
        }
        await check("JavaScript dialogs go through the delegate") {
            events.dialogAnswer = { dialog in
                dialog.kind == .prompt ? JavaScriptDialogResult(accepted: true, promptText: "typed")
                    : JavaScriptDialogResult(accepted: true)
            }
            defer { events.dialogAnswer = nil }
            try expect(try await tab.executeJavaScript("confirm('sure?')") as? Bool == true, "confirm")
            try expect(try await tab.executeJavaScript("prompt('name?', 'x')") as? String == "typed", "prompt")
        }
    }

    private var engine: CEFEngine { app.engine }

    // MARK: Helpers

    func check(_ name: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            results.passes += 1
            log("integration: PASS \(name)")
        } catch {
            results.failures.append("\(name): \(error)")
            log("integration: FAIL \(name): \(error)")
        }
    }

    func waitFor(_ what: String, timeout: Duration = .seconds(10),
                 _ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure("timed out waiting for \(what)")
    }

    func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    func required<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure("missing value") }
        return value
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@MainActor
final class Flag {
    private(set) var value = false
    func set() { value = true }
}

final class Counter: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    func increment() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}
