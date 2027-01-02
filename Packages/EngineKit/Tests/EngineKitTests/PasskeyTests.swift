import Foundation
@testable import Passkeys
import Testing

struct PasskeyTests {
    @Test func domainBoundary() throws {
        let origin = "https://login.example.com"
        let parent = try RelyingParty(origin: origin, id: "EXAMPLE.com")
        #expect(parent.id == "example.com" && parent.needsDomainCheck)
        let exact = try RelyingParty(origin: origin, id: nil)
        #expect(exact.id == "login.example.com" && !exact.needsDomainCheck)
        for domain in ["other.com", "ample.com", "exämple.com", ""] {
            #expect(throws: PasskeyError.security) { try RelyingParty(origin: origin, id: domain) }
        }
        for address in ["127.0.0.1", "[::1]", "192.0.2.1"] {
            #expect(throws: PasskeyError.security) { try RelyingParty(origin: "https://\(address)", id: nil) }
        }
    }

    @Test func insecureOrigins() throws {
        for origin in ["http://example.com", "http://notlocalhost", "http://localhost.example.com", "ftp://localhost"] {
            #expect(throws: PasskeyError.security) { try RelyingParty(origin: origin, id: nil) }
        }
        for host in ["localhost", "login.app.localhost"] {
            let party = try RelyingParty(origin: "http://\(host):9876", id: nil)
            #expect(party.id == host)
        }
    }

    @Test func wireFormat() throws {
        let bytes = Data([251, 255])
        #expect(bytes.base64URL == "-_8")
        #expect(try Data(base64URL: "-_8") == bytes)
        let request = try PasskeyRequest(kind: .get, json: #"{"challenge":"-_8","allowCredentials":[{"id":"AQ"}]}"#,
                                         origin: "https://example.org", topOrigin: nil, crossOrigin: false)
        #expect(request.options.allowCredentials?.first?.id == "AQ")
        let creation = """
        {"challenge":"-_8","rp":{"id":"example.org","name":"Example"},"user":{"id":"AQ","name":"john","displayName":"John"},
         "pubKeyCredParams":[-7,-257],"excludeCredentials":[{"id":"Ag"}],"attachment":"cross-platform"}
        """
        let registration = try PasskeyRequest(kind: .create, json: creation, origin: "https://login.example.org",
                                              topOrigin: nil, crossOrigin: false)
        #expect(registration.party.id == "example.org" && registration.party.needsDomainCheck)
        #expect(registration.options.attachment == .external)
        #expect(registration.options.pubKeyCredParams == [-7, -257])
        #expect(registration.options.excludeCredentials?.first?.id == "Ag")
        let credential = PasskeyCredential(id: bytes, attachment: .external, clientDataJSON: bytes, authenticatorData: bytes,
                                           signature: bytes, userHandle: Data())
        let json = PasskeyReply(credential: credential).json
        #expect(json.contains(#""id":"-_8""#))
        #expect(!json.contains("userHandle"))
        #expect(PasskeyReply(error: .security).json.contains(#""name":"SecurityError""#))
    }

    @Test func es256AndTruncation() throws {
        var data = Data(repeating: 0, count: 55)
        data[32] = 0x41
        data[54] = 1
        data += Data([0xaa, 0xa5, 1, 2, 3, 0x26, 0x20, 1, 0x21, 0x58, 32])
        let x = Data(0..<32)
        let y = Data(32..<64)
        data += x + Data([0x22, 0x58, 32]) + y
        var object = Data([0xa1, 0x68]) + Data("authData".utf8) + Data([0x58, UInt8(data.count)]) + data
        let result = try #require(PasskeyAttestation.parse(object))
        #expect(result.algorithm == -7)
        #expect(result.authenticatorData == data)
        let header = try #require(Data(base64Encoded: "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE"))
        #expect(result.publicKey == header + x + y)
        for end in object.indices {
            #expect(PasskeyAttestation.parse(object.prefix(end)) == nil)
        }
        data[32] = 0xc1
        func withExtensions(_ extensions: [UInt8]) -> PasskeyAttestation? {
            let payload = data + Data(extensions)
            let header = Data([0xa1, 0x68]) + Data("authData".utf8) + Data([0x58, UInt8(payload.count)])
            return PasskeyAttestation.parse(header + payload)
        }
        #expect(withExtensions([0xf6]) == nil)
        #expect(withExtensions([0x80]) == nil)
        #expect(withExtensions([0xa1, 0x61, 0x78]) == nil)
        #expect(withExtensions([0xa1, 0x61, 0xff, 0xf5]) == nil)
        #expect(withExtensions([0xa1, 0x61, 0xc3, 0xf5]) == nil)
        #expect(withExtensions([0xa1, 0x62, 0xc3, 0xa9, 0xf5])?.publicKey == result.publicKey)
        #expect(withExtensions([0xa1, 0x61, 0x78, 0x61, 0xff]) == nil)
        #expect(withExtensions([0xa1, 0x61, 0x78, 0x41, 0xff])?.publicKey == result.publicKey)
        #expect(withExtensions([0xa1, 0x61, 0x78, 0xf5])?.publicKey == result.publicKey)
        object[12 + 53] = 255
        #expect(PasskeyAttestation.parse(object) == nil)
        #expect(PasskeyAttestation.parse(Data([0xbb] + Array(repeating: 255, count: 8))) == nil)
    }

    @Test func unsupportedAlgorithmRequiresPublicMaterial() throws {
        func parse(_ key: Data) -> PasskeyAttestation? {
            var data = Data(repeating: 0, count: 56)
            data[32] = 0x41
            data[54] = 1
            data += key
            let header = Data([0xa1, 0x68]) + Data("authData".utf8) + Data([0x58, UInt8(data.count)])
            return PasskeyAttestation.parse(header + data)
        }
        #expect(parse(Data([0xa1, 3, 0x27])) == nil)
        #expect(parse(Data([0xa3, 1, 1, 3, 0x27, 0x20, 6])) == nil)
        let coordinates = Data([0x21, 0x58, 32]) + Data(0..<32) + Data([0x22, 0x58, 32]) + Data(32..<64)
        #expect(parse(Data([0xa5, 1, 2, 3, 0x27, 0x20, 1]) + coordinates) == nil)
        let rsa = Data([0x20, 0x42, 1, 3, 0x21, 0x41, 3])
        #expect(parse(Data([0xa4, 1, 3, 3, 0x27]) + rsa) == nil)
        let registration = try #require(parse(Data([0xa4, 1, 3, 3, 0x39, 1, 0]) + rsa))
        #expect(registration.algorithm == -257 && registration.publicKey == nil)
        #expect(parse(Data([0xa4, 1, 1, 3, 0x27, 0x20, 4, 0x21, 0x58, 32]) + Data(0..<32)) == nil)
        let ed25519 = Data([0xa4, 1, 1, 3, 0x27, 0x20, 6, 0x21, 0x58])
        #expect(parse(ed25519 + Data([31]) + Data(0..<31)) == nil)
        let result = try #require(parse(ed25519 + Data([32]) + Data(0..<32)))
        #expect(result.algorithm == -8 && result.publicKey == nil)
    }

    @MainActor @Test func unentitledProcess() {
        #expect(SystemPasskeyAuthorizer.ifEntitled() == nil)
    }
}
