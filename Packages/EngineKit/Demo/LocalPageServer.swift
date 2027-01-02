import Foundation
import Network

/// A secure-context fixture for Chromium's *.localhost names, never exposed on the LAN.
@MainActor
final class LocalPageServer {
    private var delayedResponse: (() -> Void)?
    var waiting: Bool { delayedResponse != nil }
    var sentNoContent = false

    func finishNavigation() {
        delayedResponse?()
        delayedResponse = nil
    }

    private let listener: NWListener
    var port: UInt16? { listener.port?.rawValue }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
                guard let data else { connection.cancel(); return }
                let request = String(decoding: data, as: UTF8.self)
                if request.hasPrefix("GET /empty ") {
                    let response = "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n"
                    MainActor.assumeIsolated {
                        self?.delayedResponse = { [weak self] in
                            connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
                                MainActor.assumeIsolated { self?.sentNoContent = true }
                                connection.cancel()
                            })
                        }
                    }
                    return
                }
                let page = """
                <!doctype html><title>Passkey fixture</title><body><script>
                window.ask = rpId => navigator.credentials.get({publicKey:{challenge:new Uint8Array([1,2]),rpId}})
                  .then(value => value.id, error => error.name);
                if (location.pathname === '/busy') {
                  addEventListener('message', () => {
                    parent.postMessage('busy', '*');
                    const deadline = performance.now() + 2000;
                    while (performance.now() < deadline) { /* delay the frame probe */ }
                    parent.postMessage('ready', '*');
                  }, {once: true});
                }
                if (location.pathname === '/slowHide') {
                  addEventListener('pagehide', () => {
                    const deadline = performance.now() + 750;
                    while (performance.now() < deadline) { /* keep the outgoing renderer busy */ }
                  }, {once: true});
                }
                if (parent !== window && location.pathname !== '/idle') {
                  ask(location.hostname).then(result => parent.postMessage(result, '*'));
                }
                </script></body>
                """
                let headers = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n"
                    + "Content-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n"
                let respond = {
                    connection.send(content: Data((headers + page).utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
                if request.hasPrefix("GET /slow ") {
                    MainActor.assumeIsolated { self?.delayedResponse = respond }
                } else {
                    respond()
                }
            }
        }
        listener.start(queue: .main)
    }

    deinit { listener.cancel() }
}
