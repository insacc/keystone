import Foundation

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init(base64URL text: String) throws {
        let padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), data.base64URL == text else { throw PasskeyError.operation }
        self = data
    }
}

public enum PasskeyError: String, Error, Codable, Sendable {
    case notAllowed = "NotAllowedError"
    case security = "SecurityError"
    case invalidState = "InvalidStateError"
    case notSupported = "NotSupportedError"
    case operation = "OperationError"
}

public enum PasskeyKind: String, Codable, Sendable { case get, create, availability }
public enum PasskeyAttachment: String, Codable, Sendable {
    case platform
    case external = "cross-platform"
}

enum Preference: String, Codable, Sendable { case required, preferred, discouraged }
enum Attestation: String, Codable, Sendable { case none, direct, indirect, enterprise }
struct Descriptor: Codable, Sendable {
    let id: String
    let transports: [String]?
}
struct Party: Codable, Sendable {
    let id: String?
    let name: String
}
struct User: Codable, Sendable {
    let id: String
    let name: String
    let displayName: String
}
struct Options: Codable, Sendable {
    let challenge: String
    let rpId: String?
    let relyingParty: Party?
    enum CodingKeys: String, CodingKey {
        case relyingParty = "rp"
        case challenge, rpId, user, allowCredentials, excludeCredentials, pubKeyCredParams
        case attachment, residentKey, userVerification, attestation
    }
    let user: User?
    let allowCredentials: [Descriptor]?
    let excludeCredentials: [Descriptor]?
    let pubKeyCredParams: [Int]?
    let attachment: PasskeyAttachment?
    let residentKey: Preference?
    let userVerification: Preference?
    let attestation: Attestation?
}

/// Trusted frame metadata is never decoded from page options.
public struct PasskeyRequest: Sendable {
    public let kind: PasskeyKind
    public let origin: String
    public let topOrigin: String?
    public let crossOrigin: Bool
    public let party: RelyingParty
    let options: Options

    public init(kind: PasskeyKind, json: String, origin: String, topOrigin: String?, crossOrigin: Bool) throws {
        self.kind = kind
        self.origin = origin
        self.topOrigin = topOrigin
        self.crossOrigin = crossOrigin
        options = try JSONDecoder().decode(Options.self, from: Data(json.utf8))
        if kind == .create && (options.relyingParty == nil || options.user == nil) { throw PasskeyError.operation }
        party = try RelyingParty(origin: origin, id: kind == .get ? options.rpId : options.relyingParty?.id)
    }
}

public struct PasskeyCredential: Codable, Sendable {
    let id: String
    let attachment: PasskeyAttachment
    let clientDataJSON: String
    let authenticatorData: String
    var signature: String?
    var userHandle: String?
    var attestationObject: String?
    var publicKey: String?
    var publicKeyAlgorithm: Int?
    var transports: [String]?

    public init(id: Data, attachment: PasskeyAttachment, clientDataJSON: Data, authenticatorData: Data,
                signature: Data? = nil, userHandle: Data? = nil) {
        self.id = id.base64URL
        self.attachment = attachment
        self.clientDataJSON = clientDataJSON.base64URL
        self.authenticatorData = authenticatorData.base64URL
        self.signature = signature?.base64URL
        self.userHandle = userHandle?.isEmpty == false ? userHandle?.base64URL : nil
    }
}

public struct PasskeyReply: Codable, Sendable {
    struct Failure: Codable {
        let name: PasskeyError
        let message: String
    }
    var credential: PasskeyCredential?
    var available: Bool?
    var error: Failure?

    public init(credential: PasskeyCredential) { self.credential = credential }
    public init(available: Bool) { self.available = available }
    public init(error: PasskeyError) { self.error = Failure(name: error, message: error.rawValue) }

    public var json: String {
        guard let data = try? JSONEncoder().encode(self), let json = String(data: data, encoding: .utf8) else {
            return #"{"error":{"name":"OperationError","message":""}}"#
        }
        return json
    }
}
