import EngineKitCEF
import Foundation

/// Run last: close the demo tab and leave the extension window open for quit.
extension IntegrationTest {
    func lifecycle() async {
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
        await checkShutdown()
    }

    private func checkQuitDeadline(_ name: String, extraArguments: [String] = []) async {
        await check(name) {
            let probe = Process()
            probe.executableURL = try required(Bundle.main.executableURL)
            probe.arguments = ["--integration-test", QuitDeadline.probeArgument] + extraArguments
            let output = Pipe()
            probe.standardOutput = output
            let started = ContinuousClock.now
            try probe.run()
            defer { if probe.isRunning { probe.terminate() } }
            try await waitFor("quit deadline probe", timeout: .seconds(6)) { !probe.isRunning }
            let elapsed = started.duration(to: .now)
            try expect(elapsed >= .seconds(4) && elapsed < .seconds(5), "elapsed: \(elapsed)")
            try expect(probe.terminationReason == .exit && probe.terminationStatus == 1, "exit: \(probe.terminationStatus)")
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let message = try required(String(data: data, encoding: .utf8))
            try expect(message.contains("integration: FAIL quit stalled"), "missing stall diagnostic")
        }
    }

    private func checkShutdown() async {
        await checkQuitDeadline("a stalled quit exits with status 1 after four seconds")
        await checkQuitDeadline("a failed check exits with status 1 even when teardown stalls",
                                extraArguments: [QuitDeadline.failedRunArgument])
        await check("close finishes the tab") {
            var closed = false
            events.onClose = { if $0 === tab { closed = true } }
            let stream = tab.stateUpdates()
            tab.close()
            try await waitFor("tabDidClose") { closed }
            for await _ in stream {}
        }
        await check("a window opened by an extension is tracked") {
            try await waitFor("extension browser") { app.engine.liveBrowserCount >= 1 }
        }
    }
}
