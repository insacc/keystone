import Foundation

struct PasskeyAttestation {
    let authenticatorData: Data
    let algorithm: Int
    let publicKey: Data?

    static func parse(_ object: Data) -> Self? {
        var reader = CBOR(bytes: object)
        guard let count = reader.count(5) else { return nil }
        var data: Data?
        for _ in 0..<count {
            guard let name = reader.string(3) else { return nil }
            if name == Data("authData".utf8) {
                guard data == nil, let value = reader.string(2) else { return nil }
                data = value
            } else if !reader.skip() { return nil }
        }
        // rpIdHash, flags, signCount, AAGUID, two-byte credential ID length, ID, COSE key.
        guard reader.bytes.isEmpty, let data, data.count >= 55, data[32] & 0x40 != 0 else { return nil }
        let offset = 55 + Int(data[53]) * 256 + Int(data[54])
        guard offset < data.count else { return nil }
        var key = CBOR(bytes: data.dropFirst(offset))
        guard let result = key.readKey(data) else { return nil }
        if data[32] & 0x80 != 0 {
            guard let extensionCount = key.count(5) else { return nil }
            for _ in 0..<extensionCount {
                guard key.string(3) != nil, key.skip() else { return nil }
            }
        }
        return key.bytes.isEmpty ? result : nil
    }
}

/// Definite-length CBOR only. Consume slices, never allocate based on untrusted lengths.
private struct CBOR {
    var bytes: Data

    mutating func header() -> (Int, UInt64)? {
        guard let first = bytes.popFirst() else { return nil }
        let size = first & 31
        guard size <= 27 else { return nil }
        var value = UInt64(size)
        if size >= 24 {
            value = 0
            for _ in 0..<(1 << Int(size - 24)) {
                guard let next = bytes.popFirst() else { return nil }
                value = value << 8 | UInt64(next)
            }
        }
        return (Int(first >> 5), value)
    }

    mutating func count(_ type: Int) -> Int? {
        guard let (major, length) = header(), major == type, length <= bytes.count else { return nil }
        return Int(length)
    }

    mutating func string(_ type: Int) -> Data? {
        guard let length = count(type) else { return nil }
        return consumeString(type, length: length).map { Data($0) }
    }

    private mutating func consumeString(_ type: Int, length: Int) -> Data? {
        let payload = bytes.prefix(length)
        if type == 3 && String(data: payload, encoding: .utf8) == nil { return nil }
        bytes.removeFirst(length)
        return payload
    }

    mutating func integer() -> Int? {
        guard let (major, value) = header(), major <= 1, let number = Int(exactly: value) else { return nil }
        return major == 0 ? number : ~number
    }

    mutating func skip(_ depth: Int = 0) -> Bool {
        guard depth < 24, let (major, value) = header() else { return false }
        switch major {
        case 2, 3:
            guard value <= bytes.count, consumeString(major, length: Int(value)) != nil else { return false }
        case 4, 5:
            guard value <= bytes.count else { return false }
            for _ in 0..<value {
                if !skip(depth + 1) || (major == 5 && !skip(depth + 1)) { return false }
            }
        case 6: return skip(depth + 1)
        default: break
        }
        return true
    }

    mutating func readKey(_ data: Data) -> PasskeyAttestation? {
        guard let count = count(5) else { return nil }
        var fields: [Int: Data] = [:]
        for _ in 0..<count {
            guard let label = integer(), fields[label] == nil else { return nil }
            let start = bytes
            guard skip() else { return nil }
            fields[label] = start.prefix(start.count - bytes.count)
        }
        guard let field = fields[3] else { return nil }
        var reader = CBOR(bytes: field)
        guard let algorithm = reader.integer() else { return nil }
        guard algorithm == -7 || Self.hasPublicMaterial(fields, algorithm: algorithm) else { return nil }
        let publicKey = algorithm == -7 ? Self.es256Key(fields) : nil
        guard algorithm != -7 || publicKey != nil else { return nil }
        return PasskeyAttestation(authenticatorData: data, algorithm: algorithm, publicKey: publicKey)
    }

    // Unsupported algorithms still need a structurally complete COSE public key.
    private static func hasPublicMaterial(_ fields: [Int: Data], algorithm: Int) -> Bool {
        func number(_ label: Int) -> Int? {
            guard let field = fields[label] else { return nil }
            var reader = CBOR(bytes: field)
            return reader.integer()
        }
        func length(_ label: Int) -> Int {
            guard let field = fields[label] else { return 0 }
            var reader = CBOR(bytes: field)
            return reader.string(2)?.count ?? 0
        }
        let keyType = number(1)
        let curve = number(-1)
        // Bind known signature algorithms to their COSE key family and curve.
        // For unknown algorithms preserve the number only for complete public keys.
        switch algorithm {
        case -8: guard keyType == 1, curve == 6 || curve == 7 else { return false }
        case -19: guard keyType == 1, curve == 6 else { return false }
        case -53: guard keyType == 1, curve == 7 else { return false }
        case -9: guard keyType == 2, curve == 1 else { return false }
        case -35, -51: guard keyType == 2, curve == 2 else { return false }
        case -36, -52: guard keyType == 2, curve == 3 else { return false }
        case -47: guard keyType == 2, curve == 8 else { return false }
        case -37, -38, -39, -257, -258, -259, -65535:
            guard keyType == 3 else { return false }
        default: break
        }
        switch keyType {
        case 1: // OKP
            guard let curve, let size = [4: 32, 5: 56, 6: 32, 7: 57][curve] else { return false }
            return fields[-3] == nil && length(-2) == size
        case 2: // EC2
            guard let curve, let size = [1: 32, 2: 48, 3: 66, 8: 32][curve] else { return false }
            return length(-2) == size && length(-3) == size
        case 3: // RSA
            return length(-1) > 0 && length(-2) > 0
        default: return false
        }
    }

    private static func es256Key(_ fields: [Int: Data]) -> Data? {
        guard fields[1] == Data([2]), fields[-1] == Data([1]) else { return nil }
        // id-ecPublicKey, prime256v1, uncompressed X9.63 point.
        var encoded = Data([
            0x30, 0x59, 0x30, 0x13, 6, 7, 0x2a, 0x86, 0x48, 0xce, 0x3d, 2, 1,
            6, 8, 0x2a, 0x86, 0x48, 0xce, 0x3d, 3, 1, 7, 3, 0x42, 0, 4,
        ])
        for label in [-2, -3] {
            guard let field = fields[label] else { return nil }
            var coordinate = CBOR(bytes: field)
            guard let value = coordinate.string(2), value.count == 32 else { return nil }
            encoded.append(value)
        }
        return encoded
    }
}
