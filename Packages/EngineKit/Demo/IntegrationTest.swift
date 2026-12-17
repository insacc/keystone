import AppKit
import EngineKitCEF
import os

/// End-to-end checks of the CEF engine against Resources/fixture.html. Needs no
/// network: blocked requests, popups and downloads all use local or invalid URLs.
@MainActor
struct IntegrationTest {
    let app: DemoAppDelegate
    private var tab: CEFTab { app.tab }
    private var events: DemoTabDelegate { app.events }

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
        await backHistory()
        await aacPlayback()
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

    private func backHistory() async {
        await check("back history lists pages nearest first and jumps to one") {
            let start = try required(tab.state.url)
            let base = start.absoluteString.components(separatedBy: "?")[0]
            for step in ["history=1", "history=2"] {
                tab.load(URL(string: "\(base)?\(step)")!)
                try await waitFor(step) { tab.state.url?.query() == step && !tab.state.isLoading }
            }
            let entries = await tab.backHistory()
            try expect(entries.count >= 2 && entries[0].url.query() == "history=1" && entries[1].url == start,
                       "entries \(entries.map(\.url))")
            try expect(entries[0].title == "EngineKit Fixture", "title \(entries[0].title)")
            tab.goBack(to: entries[1])
            try await waitFor("jump back") { tab.state.url == start && !tab.state.isLoading && tab.state.canGoForward }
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

}

// MARK: - Lifecycle and helpers

extension IntegrationTest {
    /// What YouTube live streams do: AAC in fragmented MP4, appended in pieces.
    private func aacPlayback() async {
        await check("AAC plays through Media Source Extensions") {
            let file = try required(Bundle.main.url(forResource: "aac-tone", withExtension: "mp4"))
            let audio = try Data(contentsOf: file).base64EncodedString()
            let result = try await tab.executeJavaScript("""
                (async () => {
                  const type = 'audio/mp4; codecs="mp4a.40.2"';
                  if (!MediaSource.isTypeSupported(type)) return 'AAC is not supported';
                  if (MediaSource.isTypeSupported('audio/mp4; codecs="mp4a.99"')) return 'claims any codec';
                  const bytes = Uint8Array.from(atob('\(audio)'), c => c.charCodeAt(0));
                  const source = new MediaSource(), player = new Audio(URL.createObjectURL(source));
                  const event = (target, name) => new Promise((done, failed) => {
                    target.addEventListener(name, done, { once: true });
                    player.addEventListener('error', () => failed(new Error(player.error.message)), { once: true });
                  });
                  await event(source, 'sourceopen');
                  const buffer = source.addSourceBuffer(type);
                  for (let at = 0; at < bytes.length; at += 5000) {
                    const appended = event(buffer, 'updateend');
                    buffer.appendBuffer(bytes.subarray(at, at + 5000));
                    await appended;
                  }
                  source.endOfStream();
                  if (Math.abs(player.duration - 3) > 0.1) return 'duration ' + player.duration;
                  const context = new AudioContext(), analyser = context.createAnalyser();
                  context.createMediaElementSource(player).connect(analyser);
                  player.currentTime = 1;
                  await player.play();
                  const samples = new Float32Array(analyser.fftSize);
                  let peak = 0;
                  for (let i = 0; i < 100 && (player.currentTime < 1.3 || peak < 0.2); i++) {
                    await new Promise(done => setTimeout(done, 50));
                    analyser.getFloatTimeDomainData(samples);
                    peak = Math.max(peak, ...samples);
                  }
                  player.pause();
                  await context.close();
                  return player.currentTime >= 1.3 && peak > 0.2 && peak < 0.4 ? 'played'
                    : `at ${player.currentTime}, peak ${peak}`;
                })()
                """, userGesture: true) as? String
            try expect(result == "played", result ?? "nil")
        }
    }

    private func lifecycle() async {
        await check("downloads complete to the chosen folder") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ek-downloads-\(UUID().uuidString)")
            events.downloadDirectory = folder
            var finished: URL?
            events.onDownload = { if $0.status == .complete { finished = $0.destination } }
            defer { try? FileManager.default.removeItem(at: folder) }
            _ = try await tab.executeJavaScript("""
                const a = document.createElement('a'); a.href = 'data:text/plain,hello%20engine';
                a.download = 'engine.txt'; document.body.appendChild(a); a.click(); a.remove();
                """, userGesture: true)
            try await waitFor("download") { finished != nil }
            let text = try String(contentsOf: try required(finished), encoding: .utf8)
            try expect(text == "hello engine", "content \(text)")
        }
        await check("cookies can be set, read and deleted") {
            let url = URL(string: "https://cookies.invalid/")!
            let cookies = tab.profile.cookies
            try expect(await cookies.setCookie(EngineCookie(name: "k", value: "v", domain: "cookies.invalid"), for: url),
                       "set")
            try expect(await cookies.cookies(for: url).contains { $0.name == "k" && $0.value == "v" }, "read")
            try expect(await cookies.deleteCookies(for: url, named: "k") == 1, "delete")
        }
        await check("playing video is detected and can enter picture-in-picture") {
            _ = try await tab.executeJavaScript("fixture.startVideo()", userGesture: true)
            try await waitFor("hasVideoPlaying") { tab.state.hasVideoPlaying }
            try await tab.requestPictureInPicture()
            try expect(try await tab.executeJavaScript("!!document.pictureInPictureElement") as? Bool == true, "pip")
            try await tab.requestPictureInPicture()
        }
        await check("unload frees the browser and restore brings the page back") {
            let view = tab.view
            tab.unload()
            try await waitFor("unloaded") { tab.browserID == 0 }
            try expect(tab.state.isUnloaded, "state")
            tab.restore()
            try await waitFor("restored") { tab.browserID != 0 && !tab.state.isLoading && tab.state.title == "EngineKit Fixture" }
            try expect(tab.view === view, "view identity")
        }
        await check("close finishes the tab") {
            var closed = false
            events.onClose = { if $0 === tab { closed = true } }
            let stream = tab.stateUpdates()
            tab.close()
            try await waitFor("tabDidClose") { closed }
            for await _ in stream {}
        }
    }

    private var engine: CEFEngine { app.engine }

    // MARK: Helpers

    private func check(_ name: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            results.passes += 1
            log("integration: PASS \(name)")
        } catch {
            results.failures.append("\(name): \(error)")
            log("integration: FAIL \(name): \(error)")
        }
    }

    private func waitFor(_ what: String, timeout: Duration = .seconds(10),
                         _ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure("timed out waiting for \(what)")
    }

    private func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    private func required<T>(_ value: T?) throws -> T {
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
