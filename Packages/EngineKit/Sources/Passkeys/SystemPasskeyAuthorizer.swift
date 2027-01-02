import AppKit
@preconcurrency import AuthenticationServices
import Security

@MainActor
public protocol PasskeyAuthorizing: AnyObject {
    var isAvailable: Bool { get }
    func perform(_ request: PasskeyRequest, in window: NSWindow) async throws -> PasskeyCredential
    func cancel()
}

@MainActor
public final class SystemPasskeyAuthorizer: NSObject, PasskeyAuthorizing,
    ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private let manager = ASAuthorizationWebBrowserPublicKeyCredentialManager()
    private var controller: ASAuthorizationController?
    private var continuation: CheckedContinuation<PasskeyCredential, Error>?
    private var anchor: NSWindow?
    private var alert: NSAlert?

    public static func ifEntitled() -> SystemPasskeyAuthorizer? {
        let key = "com.apple.developer.web-browser.public-key-credential" as CFString
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, key, nil),
              CFGetTypeID(value) == CFBooleanGetTypeID(), value as? Bool == true else { return nil }
        return SystemPasskeyAuthorizer()
    }

    public var isAvailable: Bool { manager.authorizationStateForPlatformCredentials != .denied }

    public func perform(_ request: PasskeyRequest, in window: NSWindow) async throws -> PasskeyCredential {
        guard anchor == nil else { throw PasskeyError.operation }
        anchor = window
        defer { anchor = nil }
        switch manager.authorizationStateForPlatformCredentials {
        case .denied:
            let notice = NSAlert()
            notice.messageText = "Keystone can't use your passkeys"
            notice.informativeText = "Allow Keystone under Passkeys Access for Web Browsers in System Settings › Privacy & Security, "
                + "then try again."
            alert = notice
            _ = await notice.beginSheetModal(for: window)
            alert = nil
            throw PasskeyError.notAllowed
        case .notDetermined:
            guard await manager.requestAuthorizationForPublicKeyCredentials() == .authorized else { throw PasskeyError.notAllowed }
        case .authorized: break
        @unknown default: throw PasskeyError.notAllowed
        }
        guard !Task.isCancelled else { throw PasskeyError.notAllowed }
        let requests = try request.authorizationRequests()
        guard !requests.isEmpty else { throw PasskeyError.notSupported }
        return try await withCheckedThrowingContinuation { continuation in
            let controller = ASAuthorizationController(authorizationRequests: requests)
            self.controller = controller
            self.continuation = continuation
            controller.delegate = self
            controller.presentationContextProvider = self
            controller.performRequests()
        }
    }

    public func cancel() {
        controller?.cancel()
        if let alert { anchor?.endSheet(alert.window) }
    }

    public func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        anchor ?? ASPresentationAnchor()
    }

    private func finish(_ sender: ASAuthorizationController, _ result: Result<PasskeyCredential, Error>) {
        guard sender === controller else { return }
        controller = nil
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }

    public func authorizationController(controller: ASAuthorizationController,
                                        didCompleteWithAuthorization authorization: ASAuthorization) {
        finish(controller, Result { try PasskeyCredential.convert(authorization.credential) })
    }

    public func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        let failure = error as NSError
        NSLog("Passkey authorization: %@ %ld", failure.domain, failure.code)
        if #available(macOS 15, *), (error as? ASAuthorizationError)?.code == .matchedExcludedCredential {
            finish(controller, .failure(PasskeyError.invalidState))
        } else {
            finish(controller, .failure(PasskeyError.notAllowed))
        }
    }
}

private extension PasskeyRequest {
    func assertions(client: ASPublicKeyCredentialClientData, local: [ASAuthorizationPlatformPublicKeyCredentialDescriptor],
                    external: [ASAuthorizationSecurityKeyPublicKeyCredentialDescriptor],
                    verification: ASAuthorizationPublicKeyCredentialUserVerificationPreference) -> [ASAuthorizationRequest] {
        let platform = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: party.id)
        let assertion = platform.createCredentialAssertionRequest(clientData: client)
        assertion.allowedCredentials = local
        assertion.userVerificationPreference = verification
        assertion.shouldShowHybridTransport = true
        if #available(macOS 14.4, *) {
            let security = ASAuthorizationSecurityKeyPublicKeyCredentialProvider(relyingPartyIdentifier: party.id)
            let key = security.createCredentialAssertionRequest(clientData: client)
            key.allowedCredentials = external
            key.userVerificationPreference = verification
            return [assertion, key]
        }
        return [assertion]
    }

    func authorizationRequests() throws -> [ASAuthorizationRequest] {
        let client = ASPublicKeyCredentialClientData(
            challenge: try Data(base64URL: options.challenge), origin: origin,
            topOrigin: topOrigin, crossOrigin: crossOrigin ? .crossOrigin : .sameOriginWithAncestors
        )
        let verification = ASAuthorizationPublicKeyCredentialUserVerificationPreference(
            rawValue: (options.userVerification ?? .preferred).rawValue
        )
        let descriptors = (kind == .get ? options.allowCredentials : options.excludeCredentials) ?? []
        let identifiers = try descriptors.map { try Data(base64URL: $0.id) }
        let local = identifiers.map { ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0) }
        let external = zip(identifiers, descriptors).map { identifier, descriptor in
            ASAuthorizationSecurityKeyPublicKeyCredentialDescriptor(credentialID: identifier,
                transports: (descriptor.transports ?? []).map { .init(rawValue: $0) })
        }
        if kind == .get {
            return assertions(client: client, local: local, external: external, verification: verification)
        }
        var result: [ASAuthorizationRequest] = []
        guard let user = options.user else { throw PasskeyError.operation }
        let userID = try Data(base64URL: user.id)
        let attestation = ASAuthorizationPublicKeyCredentialAttestationKind(rawValue: options.attestation?.rawValue ?? "none")
        var algorithms = options.pubKeyCredParams ?? []
        if algorithms.isEmpty { algorithms = [-7, -257] }
        if options.attachment != .external && algorithms.contains(-7) {
            let platform = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: party.id)
            let registration = platform.createCredentialRegistrationRequest(clientData: client, name: user.name, userID: userID)
            registration.displayName = user.displayName
            registration.userVerificationPreference = verification
            registration.attestationPreference = attestation
            registration.excludedCredentials = local
            registration.shouldShowHybridTransport = true
            result.append(registration)
        }
        if #available(macOS 14.4, *), options.attachment != .platform {
            let security = ASAuthorizationSecurityKeyPublicKeyCredentialProvider(relyingPartyIdentifier: party.id)
            let key = security.createCredentialRegistrationRequest(clientData: client, displayName: user.displayName,
                                                                   name: user.name, userID: userID)
            key.credentialParameters = algorithms.map { .init(algorithm: .init(rawValue: $0)) }
            key.userVerificationPreference = verification
            key.attestationPreference = attestation
            key.residentKeyPreference = .init(rawValue: options.residentKey?.rawValue ?? "discouraged")
            key.excludedCredentials = external
            result.append(key)
        }
        return result
    }
}

private extension PasskeyCredential {
    static func convert(_ credential: any ASAuthorizationCredential) throws -> PasskeyCredential {
        if let assertion = credential as? any ASAuthorizationPublicKeyCredentialAssertion {
            let platform = assertion as? ASAuthorizationPlatformPublicKeyCredentialAssertion
            return PasskeyCredential(id: assertion.credentialID, attachment: platform?.attachment == .platform ? .platform : .external,
                                     clientDataJSON: assertion.rawClientDataJSON, authenticatorData: assertion.rawAuthenticatorData,
                                     signature: assertion.signature, userHandle: assertion.userID)
        }
        guard let registration = credential as? any ASAuthorizationPublicKeyCredentialRegistration,
              let object = registration.rawAttestationObject, let parsed = PasskeyAttestation.parse(object) else {
            throw PasskeyError.notAllowed
        }
        let platform = registration as? ASAuthorizationPlatformPublicKeyCredentialRegistration
        var result = PasskeyCredential(id: registration.credentialID, attachment: platform?.attachment == .platform ? .platform : .external,
                                       clientDataJSON: registration.rawClientDataJSON, authenticatorData: parsed.authenticatorData)
        result.attestationObject = object.base64URL
        result.publicKey = parsed.publicKey?.base64URL
        result.publicKeyAlgorithm = parsed.algorithm
        result.transports = platform == nil ? ["usb"] : ["hybrid", "internal"]
        return result
    }
}
