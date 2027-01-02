import AppKit
import EngineKitCEF

@MainActor
final class StubPasskeyAuthorizer: PasskeyAuthorizing {
    let isAvailable = true
    var requests: [PasskeyRequest] = []
    var cancellations = 0
    var hold = false
    var refuse = false
    var holdCancellation = false
    private(set) var overlaps = 0
    private var pending: CheckedContinuation<Void, Error>?
    var waiting: Bool { pending != nil }

    func perform(_ request: PasskeyRequest, in window: NSWindow) async throws -> PasskeyCredential {
        if waiting {
            overlaps += 1
            throw PasskeyError.operation
        }
        requests.append(request)
        if refuse { throw PasskeyError.notAllowed }
        if hold { try await withCheckedThrowingContinuation { pending = $0 } }
        return PasskeyCredential(id: Data([1, 2]), attachment: .platform, clientDataJSON: Data([3]),
                                 authenticatorData: Data([4]), signature: Data([5]))
    }

    func resume() {
        hold = false
        pending?.resume()
        pending = nil
    }

    func cancel() {
        cancellations += 1
        hold = false
        if !holdCancellation { finishCancellation() }
    }

    func finishCancellation() {
        holdCancellation = false
        pending?.resume(throwing: PasskeyError.notAllowed)
        pending = nil
    }
}

extension IntegrationTest {
    func passkeys() async {
        await check("passkey fixture") {
            let fixture = try required(tab.state.url)
            let stub = try required(CEFEngine.shared.passkeyAuthorizer as? StubPasskeyAuthorizer)
            let server = try LocalPageServer()
            defer { withExtendedLifetime(server) {} }
            try await waitFor("loopback port") { server.port != nil }
            let port = try required(server.port)
            let origin = "http://login.app.localhost:\(port)"
            let page = try required(URL(string: origin + "/"))
            tab.load(page)
            try await waitFor("passkey page") { tab.state.title == "Passkey fixture" && !tab.state.isLoading }
            await check("passkey parent domain") {
                try await verifyPasskey("ask('app.localhost')", equals: "AQI")
                try expect(stub.requests.last?.party.id == "app.localhost", "wrong relying party")
            }
            await check("passkey public suffix") {
                let count = stub.requests.count
                try await verifyPasskey("ask('localhost')", equals: "SecurityError")
                try expect(stub.requests.count == count, "sheet for public suffix")
            }
            await check("passkey iframe policy") {
                let count = stub.requests.count
                try await verifyPasskey(frameRequest(port: port, allowed: false), equals: "NotAllowedError")
                try expect(stub.requests.count == count, "sheet without delegation")
                try await verifyPasskey(frameRequest(port: port, allowed: true), equals: "AQI")
                let request = try required(stub.requests.last)
                try expect(request.crossOrigin && request.topOrigin == origin, "wrong ancestor origin")
            }
            await check("passkey cross-site iframe navigation during slow pagehide") {
                defer { stub.resume() }
                let before = stub.cancellations
                try await holdRequest(stub, expression: frameRequest(port: port, allowed: true, path: "/slowHide"))
                _ = try await tab.executeJavaScript("document.querySelector('iframe').src = '/replacement'; void 0")
                try await waitFor("replacement frame credential") {
                    (try? await tab.executeJavaScript("document.querySelector('iframe') === null") as? Bool) == true
                }
                try expect(stub.cancellations == before + 1 && !stub.waiting, "old iframe sheet still active")
                try await verifyPasskey("window.first", equals: "AQI")
            }
            await iframeNavigations(stub, server: server, port: port)
            await pendingPasskeys(stub, page: page)
            await check("passkey cancelled sheet") {
                stub.refuse = true
                defer { stub.refuse = false }
                let count = stub.requests.count
                try await verifyPasskey("ask()", equals: "NotAllowedError")
                try expect(stub.requests.count == count + 1, "sheet not attempted")
            }
            tab.load(fixture)
            try await waitFor("back to fixture") { tab.state.title == "EngineKit Fixture" && !tab.state.isLoading }
        }
    }

    private func siblingNavigation(_ stub: StubPasskeyAuthorizer, server: LocalPageServer) async {
        await check("passkey iframe HTTP 204 preserves request across same-name sibling commit") {
            defer { server.finishNavigation(); stub.resume() }
            let before = stub.cancellations
            _ = try await tab.executeJavaScript("""
            window.makeSibling = () => {
              const frame = document.createElement('iframe');
              frame.name = 'duplicate';
              frame.src = '/idle';
              document.body.append(frame);
              return frame;
            };
            window.original = makeSibling(); void 0
            """)
            try await waitFor("original frame") {
                (try? await tab.executeJavaScript("typeof original.contentWindow.ask") as? String) == "function"
            }
            try await holdRequest(stub, expression: "original.contentWindow.ask()")
            _ = try await tab.executeJavaScript("original.src = '/empty'; void 0")
            try await waitFor("pending 204") { server.waiting }
            _ = try await tab.executeJavaScript("window.sibling = makeSibling(); void 0")
            try await waitFor("sibling commit") {
                (try? await tab.executeJavaScript("typeof sibling.contentWindow.ask") as? String) == "function"
            }
            try await verifyPasskey("sibling.contentWindow.ask()", equals: "OperationError")
            server.finishNavigation()
            try await waitFor("204 response") { server.sentNoContent && !tab.state.isLoading }
            try expect(stub.waiting && stub.cancellations == before, "cancelled without a commit")
            stub.resume()
            try await verifyPasskey("window.first", equals: "AQI")
            _ = try await tab.executeJavaScript("original.remove(); sibling.remove(); void 0")
        }
    }

    private func delayedProbe(_ stub: StubPasskeyAuthorizer, server: LocalPageServer, port: UInt16) async {
        await check("passkey competitor stays busy when authorization finishes before frame probe") {
            defer { server.finishNavigation(); stub.resume() }
            let count = stub.requests.count
            try await holdRequest(stub, expression: """
            new Promise(resolve => {
              window.liveFrame = document.createElement('iframe');
              liveFrame.allow = 'publickey-credentials-get *';
              liveFrame.src = 'http://identity.other.localhost:\(port)/busy';
              window.competitor = document.createElement('iframe');
              competitor.src = '/idle';
              window.frameState = '';
              window.addEventListener('message', function receive(event) {
                if (event.source !== liveFrame.contentWindow) return;
                if (event.data === 'busy' || event.data === 'ready') {
                  window.frameState = event.data;
                  return;
                }
                window.removeEventListener('message', receive);
                resolve(event.data);
              });
              document.body.append(liveFrame, competitor);
            })
            """)
            _ = try await tab.executeJavaScript("liveFrame.src = '/empty'; void 0")
            try await waitFor("pending no-content navigation") { server.waiting }
            _ = try await tab.executeJavaScript("liveFrame.contentWindow.postMessage('pause', '*')")
            try await waitFor("busy outgoing renderer") {
                (try? await tab.executeJavaScript("frameState") as? String) == "busy"
            }
            // Ordered IPC from the sibling: the second rejection confirms the first arrived.
            _ = try await tab.executeJavaScript("window.competing = competitor.contentWindow.ask(); void 0")
            try await verifyPasskey("competitor.contentWindow.ask()", equals: "OperationError")
            stub.resume()
            try await verifyPasskey("window.competing", equals: "OperationError")
            let state = try await tab.executeJavaScript("frameState") as? String
            try expect(state == "busy" && stub.requests.count == count + 1, "probe won race or second sheet opened")
            server.finishNavigation()
            try await verifyPasskey("window.first", equals: "AQI")
            _ = try await tab.executeJavaScript("liveFrame.remove(); competitor.remove(); void 0")
        }
    }

    private func iframeNavigations(_ stub: StubPasskeyAuthorizer, server: LocalPageServer, port: UInt16) async {
        await siblingNavigation(stub, server: server)
        await delayedProbe(stub, server: server, port: port)
        await check("passkey started during cross-site iframe navigation") {
            defer { server.finishNavigation(); stub.resume() }
            let before = stub.cancellations
            _ = try await tab.executeJavaScript("""
            window.outgoing = document.createElement('iframe');
            outgoing.src = '/idle';
            outgoing.onload = () => {
              outgoing.onload = null;
              outgoing.src = 'http://identity.other.localhost:\(port)/slow';
            };
            outgoing.allow = 'publickey-credentials-get *';
            window.replacement = new Promise(resolve => {
              window.addEventListener('message', event => { outgoing.remove(); resolve(event.data); }, {once:true});
            });
            document.body.append(outgoing); void 0
            """)
            try await waitFor("delayed navigation") { server.waiting }
            try await holdRequest(stub, expression: "outgoing.contentWindow.ask()")
            server.finishNavigation()
            try await verifyPasskey("window.replacement", equals: "AQI")
            try expect(stub.cancellations == before + 1 && !stub.waiting, "late iframe request survived commit")
        }
    }

    private func delayedCancellation(_ stub: StubPasskeyAuthorizer, page: URL) async {
        await check("passkey replacement waits for cancellation callback") {
            defer { stub.finishCancellation(); stub.resume() }
            let before = stub.cancellations
            let count = stub.requests.count
            try await holdRequest(stub)
            stub.holdCancellation = true
            let replacement = page.appendingPathComponent("delayedCancellation")
            tab.load(replacement)
            try await waitFor("cancellation requested") {
                tab.state.url == replacement && !tab.state.isLoading && stub.cancellations == before + 1
            }
            // Same-frame IPC is ordered. A rejected second call proves the first
            // replacement request reached the browser before we release the sheet.
            _ = try await tab.executeJavaScript("window.replacement = ask(); void 0")
            try await verifyPasskey("ask()", equals: "OperationError")
            try expect(stub.waiting && stub.requests.count == count + 1, "old authorization not held")
            stub.finishCancellation()
            try await verifyPasskey("window.replacement", equals: "AQI")
            try expect(stub.overlaps == 0 && stub.requests.count == count + 2, "overlapping authorizations")
        }
    }

    private func pendingPasskeys(_ stub: StubPasskeyAuthorizer, page: URL) async {
        await check("passkey abort despite stopped propagation") {
            defer { stub.resume() }
            let before = stub.cancellations
            try await holdRequest(stub, expression: """
            (() => {
              window.controller = new AbortController();
              const signal = controller.signal;
              signal.addEventListener('abort', event => event.stopImmediatePropagation());
              return navigator.credentials.get({signal, publicKey:{challenge:new Uint8Array([1])}})
                .then(value => value.id, error => error === signal.reason ? 'aborted' : 'wrong reason');
            })()
            """)
            _ = try await tab.executeJavaScript("controller.abort({}); void 0")
            try await waitFor("native abort") { stub.cancellations == before + 1 && !stub.waiting }
            try await verifyPasskey("window.first", equals: "aborted")
        }
        await check("passkey concurrent request") {
            defer { stub.resume() }
            try await holdRequest(stub)
            try await verifyPasskey("ask()", equals: "OperationError")
            try expect(stub.waiting, "first request lost")
            stub.resume()
            try await verifyPasskey("window.first", equals: "AQI")
        }
        await delayedCancellation(stub, page: page)
        await check("passkey navigation cancellation") {
            defer { stub.resume() }
            let before = stub.cancellations
            try await holdRequest(stub)
            let next = page.appendingPathComponent("next")
            tab.load(next)
            try await waitFor("navigation cancellation") {
                tab.state.url == next && !tab.state.isLoading && stub.cancellations == before + 1 && !stub.waiting
            }
            try await verifyPasskey("ask()", equals: "AQI")
        }
    }

    private func holdRequest(_ stub: StubPasskeyAuthorizer, expression: String = "ask()") async throws {
        stub.hold = true
        _ = try await tab.executeJavaScript("window.first = \(expression); void 0")
        try await waitFor("pending authorization") { stub.waiting }
    }

    private func verifyPasskey(_ expression: String, equals expected: String) async throws {
        _ = try await tab.executeJavaScript("window.answer = null; (\(expression)).then(value => window.answer = value); void 0")
        try await waitFor("passkey result") { (try? await tab.executeJavaScript("window.answer") as? String) != nil }
        let value = try await tab.executeJavaScript("window.answer") as? String
        try expect(value == expected, "expected \(expected), got \(value ?? "nil")")
    }

    private func frameRequest(port: UInt16, allowed: Bool, path: String = "/") -> String {
        """
        new Promise(resolve => {
          const frame = document.createElement('iframe');
          frame.src = 'http://identity.other.localhost:\(port)\(path)';
          if (\(allowed)) frame.allow = 'publickey-credentials-get *';
          window.addEventListener('message', event => { frame.remove(); resolve(event.data); }, {once:true});
          document.body.append(frame);
        })
        """
    }
}
