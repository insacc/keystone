import AppKit
import EngineKitCEF

/// End-to-end checks of the CEF engine against Resources/fixture.html. Needs no
/// network: blocked requests, popups and downloads all use local or invalid URLs.
@MainActor
struct IntegrationTest {
    let app: DemoAppDelegate
    var tab: CEFTab { app.tab }
    var events: DemoTabDelegate { app.events }

    final class Results {
        var failures: [String] = []
        var passes = 0
    }
    let results = Results()

    func run() async -> Bool {
        log("integration: start")
        await sameDocumentHistory()
        await scripting()
        await pageActions()
        await backHistory()
        await aacPlayback()
        await navigation()
        await externalLinks()
        await popupsAndDialogs()
        await incognito()
        await passkeys()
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
        await check("H.264 advertisement matches the CEF codec build") {
            // The proprietary build enables AAC and AVC together. The AAC shim wraps
            // MediaSource, not canPlayType, so native AAC identifies the build.
            let matchesBuild = try await tab.executeJavaScript("""
                (() => {
                    const video = document.createElement('video');
                    const proprietary = !!video.canPlayType('audio/mp4; codecs="mp4a.40.2"');
                    const type = 'video/mp4; codecs="avc1.42C01F"';
                    return MediaSource.isTypeSupported(type) === proprietary &&
                        !!video.canPlayType(type) === proprietary;
                })()
                """)
            try expect(matchesBuild as? Bool == true, "unexpected H.264 codec advertisement")
        }
        await check("FedCM is off (its account chooser crashes CEF)") {
            try expect(try await tab.executeJavaScript("isSecureContext") as? Bool == true, "secure context")
            try expect(try await tab.executeJavaScript("'IdentityCredential' in window") as? Bool == false,
                       "IdentityCredential is exposed")
            try expect(try await tab.executeJavaScript("'IdentityProvider' in window") as? Bool == false,
                       "IdentityProvider is exposed")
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

    var engine: CEFEngine { app.engine }
}

// MARK: - External links

extension IntegrationTest {
    private func externalLinks() async {
        let target = "keystone-no-such-scheme://x"
        await check("unhandled iframe warns without a sheet") {
            try await checkUnhandledLink("""
                const probe = document.createElement('iframe');
                probe.src = '\(target)';
                document.body.append(probe);
                """, userGesture: false)
        }
        await check("unhandled click warns without a sheet and keeps the page") {
            try await checkUnhandledLink("location.href = '\(target)'", userGesture: true)
        }
        await check("mailto prompts after unhandled links and Cancel keeps the page") {
            let before = try required(tab.state.url)
            let window = try required(app.window)
            try expect(window.attachedSheet == nil, "unexpected sheet before mailto")
            _ = try await tab.executeJavaScript("location.href = 'mailto:a@example.com'", userGesture: true)
            try await waitFor("open-in-app sheet") { window.attachedSheet != nil }
            let sheet = try required(window.attachedSheet)
            let addressWhileAsking = tab.state.url
            window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
            try await waitFor("sheet dismissed") { window.attachedSheet == nil }
            try expect(addressWhileAsking == before, "address changed while asking")
            try await expectFixture(at: before)
        }
    }

    private func checkUnhandledLink(_ script: String, userGesture: Bool) async throws {
        let before = try required(tab.state.url)
        let window = try required(app.window)
        let warned = Flag()
        events.onConsole = { message in
            if message.level == .warning, message.message.contains("keystone-no-such-scheme:"),
               message.message.contains("no app on this Mac opens it") {
                warned.set()
            }
        }
        defer { events.onConsole = nil }
        _ = try await tab.executeJavaScript(script, userGesture: userGesture)
        try await waitFor("missing app warning") { warned.value }
        try await expectFixture(at: before)
        try expect(window.attachedSheet == nil, "unexpected sheet for unhandled link")
    }

    private func expectFixture(at address: URL) async throws {
        try expect(tab.state.url == address, "address changed")
        try expect(tab.state.title == "EngineKit Fixture", "title changed")
        let marker = try await tab.executeJavaScript("document.getElementById('marker').textContent")
        try expect(marker as? String == "ready", "fixture content replaced")
    }
}

// MARK: - Media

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
}
