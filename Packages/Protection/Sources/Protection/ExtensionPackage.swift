import CryptoKit
import Foundation

/// Why an extension could not be added, in words for the settings pane.
enum ExtensionError: LocalizedError, Equatable {
    case invalidIdentifier
    case downloadFailed
    case unsupported
    case invalidPackage

    var errorDescription: String? {
        switch self {
        case .invalidIdentifier: "Enter a Chrome Web Store link or extension ID."
        case .downloadFailed: "This extension couldn't be downloaded."
        case .unsupported: "This kind of extension isn't supported."
        case .invalidPackage: "This extension's package is not valid."
        }
    }
}

/// Downloads an extension from the Chrome Web Store, checks it and unpacks it
/// into the library. It does not touch the saved list.
///
/// The package's signature is not verified. The public key inside it must match
/// the requested id, but that it really comes from the store rests on HTTPS.
struct ExtensionPackage: Sendable {
    static let webStoreURL = URL(string: "https://chromewebstore.google.com/")!
    private static let webStoreHosts = ["chromewebstore.google.com", "chrome.google.com"]

    let library: ExtensionLibrary
    /// The Chrome version the store picks a compatible package for.
    let browserVersion: String
    /// Downloads a package. Replaced in tests.
    let fetch: @Sendable (URL) async throws -> Data

    /// `engineDescription` is `Engine.versionDescription`, e.g. "Chromium 158.0.8127.108 (CEF 158.0.7)".
    init(library: ExtensionLibrary, engineDescription: String, fetch: (@Sendable (URL) async throws -> Data)? = nil) {
        self.library = library
        let words = engineDescription.split(separator: " ")
        browserVersion = words.count > 1 ? String(words[1]) : ""
        self.fetch = fetch ?? { url in
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return data
        }
    }

    // MARK: Identifier and address

    /// The extension id in a bare id or a Chrome Web Store link.
    static func identifier(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isIdentifier(text) { return text }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host()?.lowercased(), webStoreHosts.contains(host) else { return nil }
        return url.pathComponents.first(where: isIdentifier)
    }

    private static func isIdentifier(_ text: String) -> Bool {
        text.wholeMatch(of: /[a-p]{32}/) != nil
    }

    func downloadURL(for id: String) -> URL? {
        URL(string: "https://clients2.google.com/service/update2/crx?response=redirect&acceptformat=crx2,crx3"
            + "&prodversion=\(browserVersion)&x=id%3D\(id)%26uc")
    }

    // MARK: Installing

    /// Downloads the extension and unpacks it into its library folder.
    func install(id: String) async throws -> InstalledExtension {
        guard let url = downloadURL(for: id), let data = try? await fetch(url), !data.isEmpty else {
            throw ExtensionError.downloadFailed
        }
        return try await Task.detached { try await unpack(data, id: id) }.value
    }

    private func unpack(_ data: Data, id: String) async throws -> InstalledExtension {
        let archive = try CRXArchive(data)
        guard let publicKey = archive.publicKeys.first(where: { CRXArchive.identifier(forPublicKey: $0) == id }) else {
            throw ExtensionError.invalidPackage
        }

        let files = FileManager.default
        // Inside the library, so the final move stays on one volume and the next
        // launch deletes whatever a crash leaves behind.
        let temporary = library.directory.appendingPathComponent("install-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: temporary) }
        let contents = temporary.appendingPathComponent("contents", isDirectory: true)
        try files.createDirectory(at: contents, withIntermediateDirectories: true)
        let zip = temporary.appendingPathComponent("package.zip")
        try archive.zip.write(to: zip)
        guard try await Self.unzip(zip, into: contents) == 0 else { throw ExtensionError.invalidPackage }
        guard !Self.containsSymbolicLink(contents) else { throw ExtensionError.invalidPackage }

        // Chromium reserves names starting with "_" and refuses to load this one unpacked.
        let metadata = contents.appendingPathComponent("_metadata")
        if files.fileExists(atPath: metadata.path) { try files.removeItem(at: metadata) }

        let manifest = try ExtensionManifest(folder: contents)
        try manifest.write(publicKey: publicKey)

        let installed = InstalledExtension(id: id, name: manifest.displayName ?? id, version: manifest.version, isEnabled: true)
        let destination = library.folder(for: installed)
        // The same version may be loaded right now: keep its files.
        if !files.fileExists(atPath: destination.path) {
            try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: contents, to: destination)
        }
        return installed
    }

    /// Runs unzip and returns its exit status. No input, so it can't stop to ask anything.
    private static func unzip(_ archive: URL, into folder: URL) async throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-q", archive.path, "-d", folder.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }

    /// Also true when the folder can't be listed completely.
    private static func containsSymbolicLink(_ folder: URL) -> Bool {
        var failed = false
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey]) { _, _ in
            failed = true
            return false
        }
        guard let enumerator else { return true }
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: [.isSymbolicLinkKey]) else { return true }
            if values.isSymbolicLink == true { return true }
        }
        return failed
    }
}

/// An unpacked extension's manifest.json, checked for what Keystone can run.
struct ExtensionManifest {
    let version: String
    private let folder: URL
    private let values: [String: Any]

    /// Reads and checks `manifest.json` in `folder`.
    init(folder: URL) throws {
        guard let values = Self.readObject(folder.appendingPathComponent("manifest.json")) else {
            throw ExtensionError.invalidPackage
        }
        guard values["manifest_version"] as? Int == 3, values["theme"] == nil, values["app"] == nil else {
            throw ExtensionError.unsupported
        }
        // The version becomes a folder name.
        guard let version = values["version"] as? String, version.wholeMatch(of: /[0-9]+(\.[0-9]+){0,3}/) != nil else {
            throw ExtensionError.invalidPackage
        }
        self.folder = folder
        self.values = values
        self.version = version
    }

    /// Writes the manifest back with its public key, which is what gives an
    /// unpacked extension its Web Store id.
    func write(publicKey: Data) throws {
        var updated = values
        updated["key"] = publicKey.base64EncodedString()
        let data = try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .withoutEscapingSlashes])
        try data.write(to: folder.appendingPathComponent("manifest.json"))
    }

    /// The name, looked up in the default locale when it is a `__MSG_key__` placeholder.
    var displayName: String? {
        localized(values["name"])
    }

    private func localized(_ value: Any?) -> String? {
        guard let name = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        guard let placeholder = name.wholeMatch(of: /__MSG_(.+)__/) else { return name }
        guard let locale = values["default_locale"] as? String,
              let file = resource("_locales/\(locale)/messages.json"),
              let messages = Self.readObject(file) else { return nil }
        let key = placeholder.1.lowercased()
        let entry = messages.first { $0.key.lowercased() == key }?.value as? [String: Any]
        let message = (entry?["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return message?.isEmpty == false ? message : nil
    }

    func action(for item: InstalledExtension) -> ExtensionAction? {
        guard let action = values["action"] as? [String: Any] else { return nil }
        return ExtensionAction(id: item.id, title: localized(action["default_title"]) ?? item.name,
                               icon: icon(action["default_icon"]) ?? icon(values["icons"]),
                               popup: popup(action["default_popup"], id: item.id))
    }

    private func popup(_ declaration: Any?, id: String) -> ExtensionAction.Popup {
        guard let declaration else { return .none }
        guard let path = declaration as? String else { return .unavailable }
        guard !path.isEmpty else { return .none }
        guard var parts = URLComponents(string: path), resource(path) != nil else { return .unavailable }
        parts.scheme = "chrome-extension"
        parts.host = id
        if !parts.path.hasPrefix("/") { parts.percentEncodedPath = "/" + parts.percentEncodedPath }
        guard let url = parts.url else { return .unavailable }
        return .page(url)
    }

    private func icon(_ declaration: Any?) -> Data? {
        if let path = declaration as? String, let file = resource(path) { return try? Data(contentsOf: file) }
        guard let sizes = declaration as? [String: String] else { return nil }
        // Prefer 32 pixels, then the next larger image, then the largest smaller one.
        let pixels = sizes.keys.compactMap { Int($0) }.filter { $0 > 0 }.sorted()
        for size in pixels.filter({ $0 >= 32 }) + pixels.filter({ $0 < 32 }).reversed() {
            if let path = sizes[String(size)], let file = resource(path), let data = try? Data(contentsOf: file) {
                return data
            }
        }
        return nil
    }

    private func resource(_ reference: String) -> URL? {
        guard let parts = URLComponents(string: reference), parts.scheme == nil, parts.host == nil,
              !reference.hasPrefix("//"), let path = parts.percentEncodedPath.removingPercentEncoding,
              !path.contains("\\"), !path.contains("\0"), !path.contains(":"), !path.contains("%"),
              !path.hasPrefix("//"), !path.split(separator: "/").contains("..") else { return nil }
        let root = folder.resolvingSymlinksInPath()
        let file = root.appendingPathComponent(path).resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.path + "/"),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return file
    }

    /// Chrome allows comments in these files, hence JSON5.
    private static func readObject(_ file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data, options: .json5Allowed)) as? [String: Any]
    }
}

/// A CRX3 file: "Cr24", version, header length, protobuf header, ZIP archive.
struct CRXArchive {
    /// The public keys of every signature in the header.
    let publicKeys: [Data]
    let zip: Data

    init(_ data: Data) throws {
        let prefix = [UInt8](data.prefix(12))
        guard prefix.count == 12, Array(prefix[0..<4]) == Array("Cr24".utf8), Self.integer(prefix[4..<8]) == 3 else {
            throw ExtensionError.invalidPackage
        }
        let headerLength = Self.integer(prefix[8..<12])
        guard headerLength <= data.count - 12 else { throw ExtensionError.invalidPackage }
        let body = data.dropFirst(12)
        // Fields 2 (RSA) and 3 (ECDSA) are key proofs; field 1 of a proof is its public key.
        let proofs = try ProtobufFields.read([UInt8](body.prefix(headerLength))).filter { $0.number == 2 || $0.number == 3 }
        publicKeys = try proofs.compactMap { proof in
            try ProtobufFields.read(proof.bytes).first { $0.number == 1 }.map { Data($0.bytes) }
        }
        zip = Data(body.dropFirst(headerLength))
    }

    /// Chrome's id for a key: the first 16 bytes of its SHA-256, each hex digit as a letter from a to p.
    static func identifier(forPublicKey key: Data) -> String {
        let letters = Array("abcdefghijklmnop")
        return String(SHA256.hash(data: key).prefix(16).flatMap { [letters[Int($0 >> 4)], letters[Int($0 & 15)]] })
    }

    /// Four little-endian bytes.
    private static func integer(_ bytes: ArraySlice<UInt8>) -> Int {
        bytes.reversed().reduce(0) { $0 << 8 | Int($1) }
    }
}

/// Just enough protobuf to list a message's length-delimited fields.
enum ProtobufFields {
    struct Field {
        let number: UInt64
        let bytes: [UInt8]
    }

    static func read(_ message: [UInt8]) throws -> [Field] {
        var fields: [Field] = []
        var position = 0
        while position < message.count {
            let tag = try varint(message, &position)
            switch tag & 7 {
            case 0: _ = try varint(message, &position)
            case 1: _ = try take(8, message, &position)
            case 2:
                let length = try varint(message, &position)
                fields.append(Field(number: tag >> 3, bytes: try take(length, message, &position)))
            case 5: _ = try take(4, message, &position)
            default: throw ExtensionError.invalidPackage
            }
        }
        return fields
    }

    private static func varint(_ message: [UInt8], _ position: inout Int) throws -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: UInt64(0), to: 64, by: 7) {
            guard position < message.count else { throw ExtensionError.invalidPackage }
            let byte = message[position]
            position += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
        }
        throw ExtensionError.invalidPackage
    }

    private static func take(_ length: UInt64, _ message: [UInt8], _ position: inout Int) throws -> [UInt8] {
        guard length <= UInt64(message.count - position) else { throw ExtensionError.invalidPackage }
        let start = position
        position += Int(length)
        return Array(message[start..<position])
    }
}
