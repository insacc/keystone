import AppKit
@testable import AppShell
import BrowserCore
import EngineKit
@testable import Essentials
import Foundation
import Testing

/// A normal shell and an incognito session of it, both with Essentials.
@MainActor
private struct Session {
    let main: Shell
    let controller: IncognitoController
    let shell: Shell
    let essentials: Essentials

    init() async throws {
        let engine = FakeEngine()
        main = Shell(store: try .inMemory(), engine: engine, engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-ess-incognito"))
        var installed: Essentials?
        controller = IncognitoController(main: main, sharedCommandIDs: []) { registry in
            guard let shell = registry.shell else { return }
            let essentials = Essentials(shell: shell)
            essentials.install()
            installed = essentials
        }
        await main.tabManager.start()
        shell = try await controller.startSession()
        essentials = try #require(installed)
        await shell.tabManager.start()
    }

    func open(_ url: String) async throws -> FakeTab {
        let id = try #require(await shell.tabManager.openTab(URL(string: url)!))
        return try #require(shell.tabManager.liveTab(for: id) as? FakeTab)
    }

    func end() {
        controller.sessionEnded()
        main.tabManager.stop()
    }
}

@MainActor
@Test func incognitoPermissionsStayOutOfTheNormalSettings() async throws {
    let session = try await Session()
    defer { session.end() }
    session.essentials.permissions.ask = { _ in .init(decision: .allow, remember: true) }
    let tab = try await session.open("https://meet.example/")
    #expect(await tab.simulatePermissionRequest(origin: "https://meet.example", kinds: [.camera]) == .allow)
    // Remembered for the session…
    let key = PermissionsController.settingKey
    let remembered = try await session.shell.store.rawSetting(key)
    #expect(remembered?.rawValue.contains("meet.example") == true)
    // …and nowhere else.
    #expect(try await session.main.store.rawSetting(key) == nil)
}

/// The mark on a file, as macOS reads it. It leaves the URLs out even when it was given them.
private func quarantine(of file: URL) throws -> [String: Any] {
    // A new URL: the old one may have cached its values.
    let values = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.quarantinePropertiesKey])
    return try #require(values.quarantineProperties)
}

/// So the addresses are checked in what Keystone hands to macOS, and the mark on the file itself.
@MainActor
@Test(arguments: [true, false]) func onlyNormalDownloadsTellMacOSTheirAddresses(isIncognito: Bool) async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await Session()
    defer { session.end() }
    let shell = isIncognito ? session.shell : session.main
    let essentials = isIncognito ? session.essentials : Essentials(shell: shell)
    if !isIncognito { essentials.install() }
    let page = URL(string: "https://a.example/")!
    let source = URL(string: "https://a.example/report.pdf")!
    essentials.downloads.folder = folder
    var handedOver: [URL: [String: Any]] = [:]
    let apply: (URL, [String: Any]) -> Void = { file, properties in
        handedOver[file] = properties
        DownloadsModel.setQuarantine(file, properties)
    }
    essentials.downloads.applyQuarantine = apply
    let id = try #require(await shell.tabManager.openTab(page))
    let tab = try #require(shell.tabManager.liveTab(for: id) as? FakeTab)
    let download = tab.simulateDownload(url: source, suggestedFileName: "report.pdf", totalBytes: 10)
    let file = try #require(download.destination)
    try Data(count: 10).write(to: file)
    download.simulateProgress(10)

    // "Save Image As…" marks its file the same way.
    var menu = essentials.contextMenu
    menu.fetch = { _ in Data(count: 10) }
    menu.applyQuarantine = apply
    let image = folder.appendingPathComponent("image.png")
    await menu.save(source, to: image, page: page)

    for saved in [file, image] {
        let mark = try quarantine(of: saved)
        #expect(mark["LSQuarantineType"] as? String == "LSQuarantineTypeWebDownload")
        #expect(mark["LSQuarantineAgentName"] as? String == "Keystone")
        let properties = try #require(handedOver[saved])
        #expect(properties["LSQuarantineDataURL"] as? URL == (isIncognito ? nil : source))
        #expect(properties["LSQuarantineOriginURL"] as? URL == (isIncognito ? nil : page))
        if isIncognito { #expect(!"\(properties)".contains("a.example"), "not under any other key either") }
    }
}

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func pngImage() throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

/// The page menu's image items, with a fetch that finishes only when told to, even once cancelled.
@MainActor
@Test(arguments: ["Save Image As…", "Copy Image"], [true, false])
func anImageStillLoadingGoesNowhereAfterTheSessionEnded(title: String, ends: Bool) async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await Session()
    defer { session.end() }
    let target = folder.appendingPathComponent("image.png")
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("copied before", forType: .string)
    let image = try pngImage()
    let (gate, finish) = AsyncStream.makeStream(of: Void.self)
    var (started, finished) = (0, 0)
    var logged: [String] = []
    var menu = session.essentials.contextMenu
    menu.chooseDestination = { _ in target }
    menu.pasteboard = pasteboard
    menu.log = { logged.append($0) }
    menu.fetch = { _ in
        started += 1
        await Task { for await _ in gate { break } }.value
        finished += 1
        return image
    }
    let tab = try await session.open("https://a.example/")
    let params = ContextMenuParams(location: .zero, mediaKind: .image, mediaURL: URL(string: "https://a.example/image.png"))
    let item = try #require(menu.menu(for: tab, params: params).items.first { $0.title == title })
    func choose() { _ = (item.target as? NSObject)?.perform(item.action, with: item) }
    func isSaved() -> Bool { FileManager.default.fileExists(atPath: target.path) }
    func isCopied() -> Bool { pasteboard.canReadObject(forClasses: [NSImage.self]) }
    choose()
    for _ in 0..<200 where started == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(started == 1)
    if ends { session.end() }
    finish.finish()
    for _ in 0..<200 where finished == 0 { try await Task.sleep(for: .milliseconds(10)) }
    for _ in 0..<20 where !isSaved() && !isCopied() { try await Task.sleep(for: .milliseconds(10)) }
    #expect(finished == 1)
    #expect(isSaved() == (title == "Save Image As…" && !ends))
    #expect(isCopied() == (title == "Copy Image" && !ends))
    #expect((pasteboard.string(forType: .string) == "copied before") == !isCopied(), "what was copied before stays")
    #expect(logged.isEmpty)
    if ends {
        choose()
        try await Task.sleep(for: .milliseconds(50))
        #expect(started == 1, "nothing starts after the end")
    }
}

/// The system log is on disk.
@MainActor
@Test func aFailedIncognitoSaveLogsNoAddress() async throws {
    let session = try await Session()
    defer { session.end() }
    var logged: [String] = []
    var menu = session.essentials.contextMenu
    menu.log = { logged.append($0) }
    menu.fetch = { url in throw URLError(.cannotFindHost, userInfo: [NSURLErrorFailingURLErrorKey: url]) }
    await menu.save(URL(string: "https://secret.example/image.png")!, to: URL(fileURLWithPath: "/tmp/ks-never-written"), page: nil)
    #expect(logged.count == 1)
    #expect(!logged.joined().contains("secret.example"))
}

/// Essentials and the registry hold each other; ending the session must break that.
@MainActor
@Test func endingTheSessionFreesEssentials() async throws {
    weak var essentials: Essentials?
    weak var shell: Shell?
    do {
        let session = try await Session()
        essentials = session.essentials
        shell = session.shell
        _ = try await session.open("https://a.example/")
        session.end()
    }
    for _ in 0..<200 where essentials != nil || shell != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(essentials == nil)
    #expect(shell == nil)
}
