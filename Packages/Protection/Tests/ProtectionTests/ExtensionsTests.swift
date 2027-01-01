import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Protection
import Testing

private let publicKey = Data("a public key".utf8)
private let extensionID = CRXArchive.identifier(forPublicKey: publicKey)
private let manifest = """
{
  // Chrome allows comments.
  "manifest_version": 3, "name": "Sample", "version": "1.2"
}
"""

// MARK: Building packages

private func littleEndian(_ value: Int) -> Data {
    withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) }
}

/// A length-delimited protobuf field shorter than 128 bytes.
private func field(_ number: UInt8, _ bytes: Data) -> Data {
    Data([number << 3 | 2, UInt8(bytes.count)]) + bytes
}

/// A CRX3 file with these files in it, signed (in name only) with `key`.
private func package(_ files: [String: String], link: String? = nil, key: Data = publicKey) throws -> Data {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let contents = directory.appendingPathComponent("contents")
    for (path, text) in files {
        let file = contents.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    if let link {
        try FileManager.default.createSymbolicLink(atPath: contents.appendingPathComponent(link).path,
                                                   withDestinationPath: "/etc/hosts")
    }
    let zip = Process()
    zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    zip.currentDirectoryURL = contents
    zip.arguments = ["-q", "-r", "-y", directory.appendingPathComponent("package.zip").path, "."]
    try zip.run()
    zip.waitUntilExit()
    let archive = try Data(contentsOf: directory.appendingPathComponent("package.zip"))
    // A decoy ECDSA proof first: the key that matches the id must be picked.
    let header = field(3, field(1, Data("another key".utf8))) + field(2, field(1, key) + field(2, Data([1, 2, 3])))
    return Data("Cr24".utf8) + littleEndian(3) + littleEndian(header.count) + header + archive
}

@MainActor
private struct ExtensionsHarness {
    let directory: URL
    let library: ExtensionLibrary

    init() throws {
        directory = try temporaryDirectory()
        library = ExtensionLibrary(dataDirectory: directory)
    }

    /// A controller as a fresh launch would create it, downloading `data`.
    func controller(downloading data: Data?) -> ExtensionsController {
        let package = ExtensionPackage(library: library, engineDescription: "Chromium 158.0.1.2 (CEF 158)") { _ in
            guard let data else { throw URLError(.notConnectedToInternet) }
            return data
        }
        return ExtensionsController(library: library, package: package)
    }

    var libraryContents: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: library.directory.path)) ?? []).sorted()
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}

// MARK: Identifier and CRX format

@Test func readsTheIdentifierFromLinksAndBareIDs() {
    let id = "eimadpbcbfnmbkopoojfekhnkhdbieeh"
    #expect(ExtensionPackage.identifier(from: "  \(id)\n") == id)
    #expect(ExtensionPackage.identifier(from: "https://chromewebstore.google.com/detail/dark-reader/\(id)?hl=en") == id)
    #expect(ExtensionPackage.identifier(from: "https://chrome.google.com/webstore/detail/\(id)") == id)
    #expect(ExtensionPackage.identifier(from: "https://example.com/detail/\(id)") == nil)
    #expect(ExtensionPackage.identifier(from: "https://chromewebstore.google.com/") == nil)
    #expect(ExtensionPackage.identifier(from: "\(id)a") == nil)
    #expect(ExtensionPackage.identifier(from: "zimadpbcbfnmbkopoojfekhnkhdbieeh") == nil)
    #expect(ExtensionPackage.identifier(from: "") == nil)
}

@Test func asksTheStoreForThisBrowserVersion() throws {
    let library = ExtensionLibrary(dataDirectory: URL(fileURLWithPath: "/tmp/unused"))
    let package = ExtensionPackage(library: library, engineDescription: "Chromium 158.0.8127.108 (CEF 158.0.7)")
    let url = try #require(package.downloadURL(for: extensionID)).absoluteString
    #expect(url.contains("prodversion=158.0.8127.108&"))
    #expect(url.hasSuffix("&x=id%3D\(extensionID)%26uc"))
}

@Test func damagedPackagesAreRejected() throws {
    let valid = try package(["manifest.json": manifest])
    #expect(try CRXArchive(valid).publicKeys.contains(publicKey))
    let headerLength = Int(valid[8])
    for length in 0..<(12 + headerLength) {
        #expect(throws: ExtensionError.invalidPackage, "cut to \(length) bytes") { try CRXArchive(valid.prefix(length)) }
    }
    var version2 = valid
    version2[4] = 2
    #expect(throws: ExtensionError.invalidPackage) { try CRXArchive(version2) }
    // A field that claims far more bytes than there are.
    let oversized = [UInt8]([0x12]) + [UInt8](repeating: 0xFF, count: 9) + [0x01]
    #expect(throws: ExtensionError.invalidPackage) { try ProtobufFields.read(oversized) }
}

// MARK: Installing

@MainActor
@Test func installsAnExtensionAndLoadsItAtTheNextLaunch() async throws {
    let harness = try ExtensionsHarness()
    defer { harness.cleanUp() }
    #expect(harness.library.prepareForLaunch().isEmpty)
    let controller = harness.controller(downloading: try package([
        "manifest.json": """
        { "manifest_version": 3, "name": "__MSG_appName__", "version": "1.2", "default_locale": "en" }
        """,
        "_locales/en/messages.json": #"{ "APPNAME": { "message": "Localized" } }"#,
        "_metadata/verified_contents.json": "[]",
    ]))
    #expect(await controller.add("https://chromewebstore.google.com/detail/sample/\(extensionID)"))
    #expect(controller.errorMessage == nil)
    let expected = InstalledExtension(id: extensionID, name: "Localized", version: "1.2", isEnabled: true)
    #expect(controller.extensions == [expected])
    #expect(controller.needsRestart)
    #expect(harness.library.load() == [expected])
    #expect(harness.libraryContents == [extensionID, "extensions.json"].sorted(), "no temporary files")

    let folder = harness.library.folder(for: expected)
    #expect(harness.library.prepareForLaunch().map(\.path) == [folder.path])
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("_metadata").path))
    let written = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
    #expect((written as? [String: Any])?["key"] as? String == publicKey.base64EncodedString())
    #expect(!harness.controller(downloading: nil).needsRestart, "applied by the relaunch")
}

@MainActor
@Test func updatesKeepTheRunningVersionUntilTheNextLaunch() async throws {
    let harness = try ExtensionsHarness()
    defer { harness.cleanUp() }
    await harness.controller(downloading: try package(["manifest.json": manifest])).add(extensionID)
    let old = try #require(harness.library.load().first)

    let controller = harness.controller(downloading: try package([
        "manifest.json": #"{ "manifest_version": 3, "name": "Sample", "version": "1.3" }"#,
    ]))
    controller.setEnabled(false, for: old)
    #expect(harness.library.prepareForLaunch().isEmpty, "off")
    #expect(await controller.add(extensionID))
    let new = try #require(controller.extensions.first)
    #expect(controller.extensions.count == 1)
    #expect(new.version == "1.3" && new.isEnabled)
    #expect(FileManager.default.fileExists(atPath: harness.library.folder(for: old).path))
    #expect(harness.library.prepareForLaunch().map(\.path) == [harness.library.folder(for: new).path])
    #expect(!FileManager.default.fileExists(atPath: harness.library.folder(for: old).path))
}

@MainActor
@Test func removingDeletesTheFilesAtTheNextLaunch() async throws {
    let harness = try ExtensionsHarness()
    defer { harness.cleanUp() }
    await harness.controller(downloading: try package(["manifest.json": manifest])).add(extensionID)
    let controller = harness.controller(downloading: nil)
    let item = try #require(controller.extensions.first)
    #expect(!controller.needsRestart)
    controller.setEnabled(false, for: item)
    #expect(controller.needsRestart)
    controller.setEnabled(true, for: item)
    #expect(!controller.needsRestart, "back to what is running")
    controller.remove(item)
    #expect(controller.needsRestart)
    #expect(FileManager.default.fileExists(atPath: harness.library.folder(for: item).path))
    #expect(harness.library.prepareForLaunch().isEmpty)
    #expect(harness.libraryContents == ["extensions.json"])
}

private struct FailedInstall {
    var input = extensionID
    var data: Data?
    var message: String
}

@MainActor
@Test func failedInstallsExplainWhyAndSaveNothing() async throws {
    let unsupported = "This kind of extension isn't supported."
    let invalid = "This extension's package is not valid."
    let cases: [FailedInstall] = [
        FailedInstall(input: "not an id", data: nil, message: "Enter a Chrome Web Store link or extension ID."),
        FailedInstall(data: nil, message: "This extension couldn't be downloaded."),
        FailedInstall(data: Data(), message: "This extension couldn't be downloaded."),
        FailedInstall(data: Data("<html>".utf8), message: invalid),
        FailedInstall(data: try package(["manifest.json": manifest], key: Data("wrong key".utf8)), message: invalid),
        FailedInstall(data: try package(["manifest.json": manifest]).dropLast(40), message: invalid),
        FailedInstall(data: try package(["manifest.json": manifest], link: "link"), message: invalid),
        FailedInstall(data: try package(["readme.txt": "no manifest"]), message: invalid),
        FailedInstall(data: try package(["manifest.json": #"{"manifest_version": 3, "name": "A", "version": "../1"}"#]), message: invalid),
        FailedInstall(data: try package(["manifest.json": #"{"manifest_version": 2, "name": "A", "version": "1"}"#]), message: unsupported),
        FailedInstall(data: try package([
            "manifest.json": #"{"manifest_version": 3, "name": "A", "version": "1", "theme": {}}"#,
        ]), message: unsupported),
    ]
    for (index, failure) in cases.enumerated() {
        let harness = try ExtensionsHarness()
        defer { harness.cleanUp() }
        let controller = harness.controller(downloading: failure.data)
        #expect(await !controller.add(failure.input), "case \(index)")
        #expect(controller.errorMessage == failure.message, "case \(index)")
        #expect(controller.extensions.isEmpty && !controller.isInstalling)
        #expect(harness.libraryContents.isEmpty, "case \(index)")
    }
}

// MARK: Launch

@Test func launchCleansUpLeftoversButNeverWithAnUnreadableList() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = ExtensionLibrary(dataDirectory: directory)
    let leftover = library.directory.appendingPathComponent("install-crashed/contents")
    try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)

    let list = library.directory.appendingPathComponent("extensions.json")
    try Data("not json".utf8).write(to: list)
    #expect(library.prepareForLaunch().isEmpty)
    #expect(FileManager.default.fileExists(atPath: leftover.path))

    try FileManager.default.removeItem(at: list)
    #expect(library.prepareForLaunch().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: leftover.path))
}

@Test func aCommaInThePathLoadsNothing() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = ExtensionLibrary(dataDirectory: directory.appendingPathComponent("a,b"))
    let item = InstalledExtension(id: extensionID, name: "Sample", version: "1", isEnabled: true)
    try FileManager.default.createDirectory(at: library.folder(for: item), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: library.folder(for: item).appendingPathComponent("manifest.json"))
    try library.save([item])
    #expect(library.prepareForLaunch().isEmpty)
    #expect(library.load() == [item])
}

// MARK: Actions

private let sample = InstalledExtension(id: extensionID, name: "Installed", version: "1", isEnabled: true)

private func actionManifest(_ action: String = "{}", version: String = "1") -> String {
    """
    { // comments in manifests are allowed
      "manifest_version": 3, "name": "Installed", "version": "\(version)", "default_locale": "en",
      "action": \(action) }
    """
}

private func writeManifest(_ text: String, in folder: URL) throws -> ExtensionManifest {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: folder.appendingPathComponent("manifest.json"))
    return try ExtensionManifest(folder: folder)
}

@MainActor
@Test func launchActionsAreOrderedUniqueAndEligible() async throws {
    let harness = try ExtensionsHarness()
    defer { harness.cleanUp() }
    let library = harness.library
    func item(_ letter: String, enabled: Bool = true) -> InstalledExtension {
        InstalledExtension(id: String(repeating: letter, count: 32), name: letter, version: "1", isEnabled: enabled)
    }
    let disabled = item("a", enabled: false)
    let missing = item("b")
    let malformed = item("c")
    let background = item("d")
    let last = item("e")
    for entry in [disabled, sample, last, malformed] {
        _ = try writeManifest(actionManifest(), in: library.folder(for: entry))
    }
    try Data("{".utf8).write(to: library.folder(for: malformed).appendingPathComponent("manifest.json"))
    let noAction = actionManifest().replacingOccurrences(of: "\"action\"", with: "\"background\"")
    _ = try writeManifest(noAction, in: library.folder(for: background))
    try library.save([disabled, missing, sample, malformed, background, sample, last])
    _ = library.prepareForLaunch()
    let controller = harness.controller(downloading: nil)
    await controller.discovery?.value
    #expect(controller.actions.map(\.id) == [sample.id, last.id])
    #expect(controller.actions.first?.popup == ExtensionAction.Popup.none)
    let comma = ExtensionLibrary(dataDirectory: harness.directory.appendingPathComponent("a,b"))
    _ = try writeManifest(actionManifest(), in: comma.folder(for: sample))
    #expect(ExtensionAction.discover(in: comma, snapshot: [sample]).isEmpty)
}

@Test func localizedTitleAndPopupOrigin() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let locale = directory.appendingPathComponent("_locales/en")
    try FileManager.default.createDirectory(at: locale, withIntermediateDirectories: true)
    let messages = #"{"TITLE":{"message":"Localized"}}"#
    try Data(messages.utf8).write(to: locale.appendingPathComponent("messages.json"))
    try Data().write(to: directory.appendingPathComponent("panel 1.html"))
    let path = "panel%201.html?key=a%26b#section"
    let declaration = #"{"default_title":"__MSG_title__","default_popup":"\#(path)"}"#
    let metadata = try writeManifest(actionManifest(declaration), in: directory)
    let action = try #require(metadata.action(for: sample))
    #expect(action.title == "Localized")
    #expect(action.popup == .page(URL(string: "chrome-extension://\(extensionID)/\(path)")!))
}

@Test func unusableTitlesUseInstalledName() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    for declaration in ["{}", #"{"default_title":"  "}"#, #"{"default_title":"__MSG_missing__"}"#] {
        let manifest = actionManifest(declaration).replacingOccurrences(of: "Installed", with: "Manifest name")
        let metadata = try writeManifest(manifest, in: directory)
        #expect(metadata.action(for: sample)?.title == sample.name)
    }
}

@Test func actionsRejectUnsafeResources() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let folder = directory.appendingPathComponent("version")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let outside = directory.appendingPathComponent("outside")
    try Data([1]).write(to: outside)
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: outside)
    try Data([2]).write(to: folder.appendingPathComponent("inside"))
    let paths = ["../outside", "%2e%2e/outside", "link", "missing", "https://example.org/inside", "//host/inside", outside.absoluteString]
    for path in paths {
        let declaration = #"{"default_popup":"\#(path)","default_icon":"\#(path)"}"#
        let metadata = try writeManifest(actionManifest(declaration), in: folder)
        let action = try #require(metadata.action(for: sample))
        #expect(action.popup == .unavailable)
        #expect(action.icon == nil)
    }
    try Data([3]).write(to: folder.appendingPathComponent("small"))
    let icons = #"{"default_icon":{"16":"small","32":"inside"}}"#
    let metadata = try writeManifest(actionManifest(icons), in: folder)
    #expect(metadata.action(for: sample)?.icon == Data([2]))
}

@MainActor
@Test func actionChangesWaitForRestart() async throws {
    let harness = try ExtensionsHarness()
    defer { harness.cleanUp() }
    let install = harness.controller(downloading: try package(["manifest.json": actionManifest()]))
    #expect(await install.add(extensionID))
    await install.discovery?.value
    #expect(install.actions.isEmpty)
    let update = actionManifest(#"{"default_title":"New"}"#, version: "2")
    let running = harness.controller(downloading: try package(["manifest.json": update]))
    await running.discovery?.value
    #expect(running.actions.map(\.title) == [sample.name])
    running.setEnabled(false, for: sample)
    #expect(running.actions.map(\.title) == [sample.name])
    let disabled = harness.controller(downloading: nil)
    await disabled.discovery?.value
    #expect(disabled.actions.isEmpty)
    #expect(await running.add(extensionID))
    #expect(running.actions.map(\.title) == [sample.name])
    let updated = harness.controller(downloading: nil)
    await updated.discovery?.value
    #expect(updated.actions.map(\.title) == ["New"])
    updated.remove(sample)
    #expect(updated.actions.map(\.title) == ["New"])
    let removed = harness.controller(downloading: nil)
    await removed.discovery?.value
    #expect(removed.actions.isEmpty)
}

// MARK: Feature

@MainActor
@Test func extensionsCommandAndPaneNeedADataDirectory() throws {
    let harness = try ExtensionsHarness()
    defer { harness.cleanUp() }
    let shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-protection"))
    let package = ExtensionPackage(library: harness.library, engineDescription: shell.engine.versionDescription)
    #expect(shell.registry.commands.command("extensions.show") == nil)
    ProtectionFeature.installExtensions(ExtensionsController(library: harness.library, package: package), shell: shell)
    let command = try #require(shell.registry.commands.command("extensions.show"))
    #expect(command.title == "Extensions…" && command.menu == .app)
    #expect(shell.registry.settingsPanes.sections.contains { $0.id == "extensions" && $0.tab == .advanced })
}
