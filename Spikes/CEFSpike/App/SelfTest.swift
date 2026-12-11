import AppKit

/// Automated part of the engine spike. Every result is printed as a `SPIKE:` line
/// on stdout; docs/ENGINE_SPIKE.md is written from a captured run.
@MainActor
final class SelfTest {
    /// Static HTTPS page with no self-refreshing scripts (example.com does not resolve on every network).
    static let staticPage = "https://httpbin.org/html"

    static let twentySites = [
        "https://en.wikipedia.org/wiki/Main_Page", "https://github.com/", "https://news.ycombinator.com/",
        "https://www.bbc.com/news", "https://www.nytimes.com/", "https://developer.apple.com/",
        "https://www.reddit.com/", "https://stackoverflow.com/questions", "https://www.theverge.com/",
        "https://www.youtube.com/", "https://www.amazon.com/", "https://www.figma.com/",
        "https://www.notion.so/", "https://maps.google.com/", "https://docs.python.org/3/",
        "https://www.apple.com/", "https://www.mozilla.org/", "https://arstechnica.com/",
        "https://www.cnn.com/", "https://www.imdb.com/",
    ]

    private unowned let app: SpikeAppDelegate
    private var loaded: Set<ObjectIdentifier> = []
    private var consoleLines: [String] = []

    init(app: SpikeAppDelegate) { self.app = app }

    func loadFinished(_ view: CEFBrowserView) { loaded.insert(ObjectIdentifier(view)) }
    func console(_ view: CEFBrowserView, _ message: String) { consoleLines.append(message) }

    private func log(_ line: String) { print("SPIKE:\(line)"); fflush(stdout) }

    private func sleep(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    @discardableResult
    private func wait(_ timeout: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            await sleep(0.2)
        }
        return condition()
    }

    private func waitLoad(_ view: CEFBrowserView, timeout: Double = 30) async -> Bool {
        await wait(timeout) { loaded.contains(ObjectIdentifier(view)) }
    }

    private func navigate(_ view: CEFBrowserView, _ url: String) async -> Bool {
        loaded.remove(ObjectIdentifier(view))
        view.loadURL(url)
        return await waitLoad(view)
    }

    /// Runs JS that ends with console.log("SPIKE:<tag> ..."), waits for the line.
    private func probe(_ view: CEFBrowserView, tag: String, _ script: String, timeout: Double = 20) async -> String? {
        let prefix = "SPIKE:\(tag) "
        let before = consoleLines.count
        view.executeJavaScript(script)
        var found: String?
        await wait(timeout) {
            found = consoleLines[before...].first { $0.hasPrefix(prefix) }
            return found != nil
        }
        return found.map { String($0.dropFirst(prefix.count)) }
    }

    private func flag(_ name: String) -> Bool { CommandLine.arguments.contains(name) }

    func run() async {
        let a = app.browserA!, b = app.browserB!
        log("selftest start")
        if flag("--tabs-only") {
            if flag("--with-chrome-window") {
                CEFBridge.openTopLevelWindow(withURL: Self.staticPage, style: .chrome)
                await sleep(5)
            }
            await memoryStep()
            app.finish(exitCode: 0)
            return
        }

        // 1. Startup, two browsers, runtime style.
        let bothLoaded = await wait(45) { self.loaded.contains(ObjectIdentifier(a)) && self.loaded.contains(ObjectIdentifier(b)) }
        log("result two-browsers-loaded=\(bothLoaded) titleA=\"\(a.title)\" titleB=\"\(b.title)\"")
        log("result runtime-style A requested=alloy actual=\(name(a.actualStyle))")
        let chromeChild = app.makeBrowser(url: Self.staticPage, context: nil, style: .chrome)
        chromeChild.setBrowserHidden(true)
        _ = await waitLoad(chromeChild)
        log("result runtime-style child-view requested=chrome actual=\(name(chromeChild.actualStyle))")
        chromeChild.closeBrowser()

        // 2. Live resize: CEF's view must follow the container.
        let window = app.windowForTest
        let original = window.frame
        for size in [NSSize(width: 900, height: 600), NSSize(width: 1500, height: 950)] {
            window.setFrame(NSRect(origin: original.origin, size: size), display: true)
            await sleep(0.5)
            let container = app.contentAreaForTest.bounds.size
            let engine = a.engineViewFrame.size
            log("result resize window=\(Int(size.width))x\(Int(size.height)) container=\(fmt(container)) engineView=\(fmt(engine)) match=\(container == engine)")
        }
        window.setFrame(original, display: true)

        // 3. Request-context isolation: cookies + localStorage (same origin in both).
        _ = await navigate(a, Self.staticPage)
        _ = await navigate(b, Self.staticPage)
        let setA = await probe(a, tag: "cookieA", """
            document.cookie = 'spike=A; max-age=3600; path=/'; localStorage.setItem('spike', 'A');
            console.log('SPIKE:cookieA ' + JSON.stringify({cookie: document.cookie, ls: localStorage.getItem('spike')}));
            """)
        let readB = await probe(b, tag: "cookieB", """
            console.log('SPIKE:cookieB ' + JSON.stringify({cookie: document.cookie, ls: localStorage.getItem('spike')}));
            """)
        log("result isolation A=\(setA ?? "timeout") B=\(readB ?? "timeout")")

        // 4. Switching without reload (both on a static page, so nothing reloads by itself).
        // A marker in the page's JS heap proves the document survived, not just the URL.
        _ = await probe(a, tag: "markA", "window.__spike = 'alive'; console.log('SPIKE:markA set');")
        let loadsA = a.mainFrameLoadCount, loadsB = b.mainFrameLoadCount
        for index in [1, 0, 1, 0] { app.select(index); await sleep(0.4) }
        let marker = await probe(a, tag: "markA2", "console.log('SPIKE:markA2 ' + window.__spike);")
        log("result switch-no-reload loadsA \(loadsA)->\(a.mainFrameLoadCount) loadsB \(loadsB)->\(b.mainFrameLoadCount) jsState=\(marker ?? "timeout") ok=\(loadsA == a.mainFrameLoadCount && loadsB == b.mainFrameLoadCount && marker == "alive")")

        // 5. Codecs, MSE, EME/Widevine, PiP and media-session APIs.
        let probeScript = """
            (async () => {
              const v = document.createElement('video'), r = {};
              const t = {h264: 'video/mp4; codecs="avc1.42E01E"', aac: 'audio/mp4; codecs="mp4a.40.2"',
                hevc: 'video/mp4; codecs="hvc1.1.6.L93.B0"', vp9: 'video/webm; codecs="vp9"',
                av1: 'video/mp4; codecs="av01.0.05M.08"', opus: 'audio/webm; codecs="opus"',
                mp3: 'audio/mpeg'};
              for (const k in t) r['canPlay_' + k] = v.canPlayType(t[k]) || 'no';
              r.mse_h264 = !!(window.MediaSource && MediaSource.isTypeSupported(t.h264));
              r.mse_vp9 = !!(window.MediaSource && MediaSource.isTypeSupported(t.vp9));
              r.pipEnabled = !!document.pictureInPictureEnabled;
              r.documentPiP = 'documentPictureInPicture' in window;
              r.mediaSession = 'mediaSession' in navigator;
              r.getUserMedia = !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia);
              try {
                await navigator.requestMediaKeySystemAccess('com.widevine.alpha', [{initDataTypes: ['cenc'],
                  videoCapabilities: [{contentType: t.h264, robustness: 'SW_SECURE_DECODE'}]}]);
                r.widevine = 'yes';
              } catch (e) { r.widevine = 'no (' + e.name + ')'; }
              try {
                const play = document.createElement('video');
                play.muted = true;
                play.src = 'https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/360/Big_Buck_Bunny_360_10s_1MB.mp4';
                document.body.appendChild(play);
                r.h264_playback = await new Promise(res => {
                  play.onplaying = () => res('playing ' + play.videoWidth + 'x' + play.videoHeight);
                  play.onerror = () => res('error ' + (play.error && play.error.code));
                  setTimeout(() => res('timeout'), 12000);
                  play.play().catch(e => res('play() rejected ' + e.name));
                });
              } catch (e) { r.h264_playback = 'exception ' + e; }
              r.userAgent = navigator.userAgent;
              console.log('SPIKE:media ' + JSON.stringify(r));
            })();
            """
        log("result media \(await probe(a, tag: "media", probeScript, timeout: 30) ?? "timeout")")

        // 6. window.open without a user gesture (OnBeforePopup is logged by the bridge).
        let before = CEFBridge.liveBrowserCount()
        a.executeJavaScript("window.open('https://www.wikipedia.org/', '_blank', 'width=500,height=400');")
        let popupOpened = await wait(10) { CEFBridge.liveBrowserCount() > before }
        log("result popup-without-gesture opened=\(popupOpened)")

        // 6b. Same with a synthesised click (user gesture): popup + PiP + fullscreen-free.
        let gesturePage = """
            document.body.innerHTML = '';
            const btn = document.createElement('button');
            btn.textContent = 'gesture';
            btn.style.cssText = 'position:fixed;inset:0;width:100vw;height:100vh;font-size:40px';
            const vid = document.createElement('video');
            vid.muted = true; vid.loop = true;
            vid.src = 'https://test-videos.co.uk/vids/bigbuckbunny/webm/vp9/360/Big_Buck_Bunny_360_10s_1MB.webm';
            vid.style.cssText = 'position:fixed;top:0;left:0;width:160px;pointer-events:none';
            document.body.append(btn, vid);
            vid.play().catch(() => {});
            vid.addEventListener('enterpictureinpicture', () => console.log('SPIKE:pip entered'));
            btn.onclick = async () => {
              const w = window.open('https://www.wikipedia.org/', 'oauth', 'width=500,height=600');
              console.log('SPIKE:gesture-popup ' + (w ? 'window returned' : 'blocked'));
              try { await vid.requestPictureInPicture(); console.log('SPIKE:pip ok'); }
              catch (e) { console.log('SPIKE:pip failed ' + e.name + ': ' + e.message); }
            };
            console.log('SPIKE:gesture-ready ' + innerWidth + 'x' + innerHeight);
            """
        if let ready = await probe(a, tag: "gesture-ready", gesturePage) {
            await sleep(3)  // let the video start
            let beforeGesture = CEFBridge.liveBrowserCount()
            let popupLine = consoleLines.count
            a.clickAt(x: 400, y: 300)  // CefBrowserHost::SendMouseClickEvent
            var popupResult = await wait(4) { self.consoleLines[popupLine...].contains { $0.hasPrefix("SPIKE:gesture-popup") } }
            log("gesture via SendMouseClickEvent delivered=\(popupResult)")
            if !popupResult {
                // Fall back to a real AppKit event routed through the window.
                let window = app.windowForTest
                let point = a.convert(NSPoint(x: 400, y: a.bounds.height - 300), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                      timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil,
                                                      eventNumber: 0, clickCount: 1, pressure: 1) {
                        window.sendEvent(event)
                    }
                }
                popupResult = await wait(10) { self.consoleLines[popupLine...].contains { $0.hasPrefix("SPIKE:gesture-popup") } }
                log("gesture via NSWindow.sendEvent delivered=\(popupResult)")
            }
            await sleep(4)
            let pip = consoleLines[popupLine...].filter { $0.hasPrefix("SPIKE:pip") }
            log("result gesture viewport=\(ready) popupLogged=\(popupResult) liveBrowsers \(beforeGesture)->\(CEFBridge.liveBrowserCount()) pip=\(pip)")
        } else {
            log("result gesture page setup timed out")
        }

        // 6c. DevTools opens as its own CEF-owned window.
        let beforeDevTools = CEFBridge.liveBrowserCount()
        a.showDevTools()
        let devToolsOpened = await wait(10) { CEFBridge.liveBrowserCount() > beforeDevTools }
        log("result devtools opened=\(devToolsOpened)")

        // 7. Downloads (Alloy needs an OnBeforeDownload handler or it cancels).
        a.loadURL("https://httpbin.org/response-headers?Content-Disposition=attachment%3B%20filename%3Dspike-download.txt")
        await sleep(6)

        // 8. Chrome style as a CEF-owned top-level window.
        let beforeTop = CEFBridge.liveBrowserCount()
        CEFBridge.openTopLevelWindow(withURL: Self.staticPage, style: .chrome)
        let topOpened = await wait(15) { CEFBridge.liveBrowserCount() > beforeTop }
        log("result chrome-style-top-level-window opened=\(topOpened)")

        await memoryStep()
        log("selftest done")
        app.finish(exitCode: 0)
    }

    /// Memory with 20 more tabs (each its own browser, hidden like background tabs).
    private func memoryStep() async {
        log("memory baseline \(memorySummary())")
        var tabs: [CEFBrowserView] = []
        for url in Self.twentySites {
            log("opening tab \(url)")
            tabs.append(app.addExtraBrowser(url: url))
            await sleep(flag("--slow-tabs") ? 2 : 0.05)
        }
        let allLoaded = await wait(60) { tabs.allSatisfy { self.loaded.contains(ObjectIdentifier($0)) } }
        await sleep(10)
        log("result memory 22 tabs (20 hidden + A + B), allLoaded=\(allLoaded): \(memorySummary())")
    }

    private func name(_ style: CEFRuntimeStyle) -> String { style == .chrome ? "chrome" : "alloy" }
    private func fmt(_ size: NSSize) -> String { "\(Int(size.width))x\(Int(size.height))" }

    /// Sums resident memory of the app and all of its helper processes.
    private func memorySummary() -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "rss=,command="]
        let pipe = Pipe()
        task.standardOutput = pipe
        do { try task.run() } catch { return "ps failed" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        var total = 0, count = 0, renderers = 0
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.contains("CEFSpike.app/") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard let kb = Int(parts.first ?? "") else { continue }
            total += kb
            count += 1
            if line.contains("--type=renderer") { renderers += 1 }
        }
        return "processes=\(count) renderers=\(renderers) rssTotal=\(total / 1024)MB"
    }
}
