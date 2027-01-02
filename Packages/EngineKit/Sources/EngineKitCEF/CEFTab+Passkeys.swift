import AppKit
import CEFBridge
import Passkeys

extension CEFTab {
    public func browserView(_ view: KSBrowserView, passkeyRequest message: KSPasskeyRequest,
                            completion: @escaping (String) -> Void) {
        let engine = CEFEngine.shared
        let kind = PasskeyKind(rawValue: message.kind)
        if kind == .availability {
            completion(PasskeyReply(available: engine.passkeyAuthorizer?.isAvailable == true).json)
            return
        }
        guard let kind, let authorizer = engine.passkeyAuthorizer, let window = view.window,
              window.isVisible, !hidden, !view.isHiddenOrHasHiddenAncestor else {
            completion(PasskeyReply(error: .notAllowed).json)
            return
        }
        // A replacement document can request a credential before the cancelled
        // sheet's delegate has answered. Reserve the slot while it unwinds.
        let previous = engine.activePasskey?.task
        if let previous, !previous.isCancelled {
            completion(PasskeyReply(error: .operation).json)
            return
        }
        let task = Task { @MainActor in
            await previous?.value
            let reply: PasskeyReply
            do {
                let request = try PasskeyRequest(kind: kind, json: message.json, origin: message.origin,
                                                 topOrigin: message.topOrigin, crossOrigin: message.crossOrigin)
                try Task.checkCancellation()
                if request.party.needsDomainCheck {
                    let allowed = await withCheckedContinuation { continuation in
                        KSEngine.checkDomain(request.party.id, isAllowedForHost: request.party.host) {
                            continuation.resume(returning: $0)
                        }
                    }
                    guard allowed else { throw PasskeyError.security }
                }
                try Task.checkCancellation()
                guard view.window === window, window.isVisible, !hidden, !view.isHiddenOrHasHiddenAncestor else {
                    throw PasskeyError.notAllowed
                }
                reply = PasskeyReply(credential: try await authorizer.perform(request, in: window))
            } catch {
                reply = PasskeyReply(error: error as? PasskeyError ?? .notAllowed)
            }
            // The bridge synchronously dispatches any competitor still waiting on a
            // frame probe. Keep the slot busy through that dispatch: it arrived
            // before this reply. Navigation cancellation already marks the task cancelled.
            completion(Task.isCancelled ? PasskeyReply(error: .notAllowed).json : reply.json)
            if engine.activePasskey?.identifier == message.identifier {
                engine.activePasskey = nil
            }
        }
        engine.activePasskey = .init(tabID: id, identifier: message.identifier, task: task)
    }

    public func browserView(_ view: KSBrowserView, cancelPasskeyRequest identifier: Int) {
        let engine = CEFEngine.shared
        guard let active = engine.activePasskey, active.tabID == id, active.identifier == identifier else { return }
        active.task.cancel()
        engine.passkeyAuthorizer?.cancel()
    }
}
