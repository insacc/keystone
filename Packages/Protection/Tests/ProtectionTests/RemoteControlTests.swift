import AppShell
import BrowserCore
import EngineKit
import Foundation
@testable import Protection
import Testing

@Suite("Remote control")
struct RemoteControlTests {
    @Test func isOffByDefault() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = RemoteControlStore(dataDirectory: directory).load()
        #expect(settings == RemoteControlSettings(isEnabled: false, port: 9222))
        #expect(settings.launchPort == nil)
    }

    @Test func savesAndLoads() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RemoteControlStore(dataDirectory: directory)
        try store.save(RemoteControlSettings(isEnabled: true, port: 9333))
        #expect(store.load() == RemoteControlSettings(isEnabled: true, port: 9333))
        #expect(store.load().launchPort == 9333)
    }

    @Test func unreadableFileIsOff() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RemoteControlStore(dataDirectory: directory)
        try Data("not json".utf8).write(to: store.file)
        #expect(store.load().launchPort == nil)
    }

    @Test func unusablePortDoesNotLaunch() {
        #expect(RemoteControlSettings(isEnabled: true, port: 80).launchPort == nil)
        #expect(RemoteControlSettings(isEnabled: true, port: 70000).launchPort == nil)
        #expect(RemoteControlSettings(isEnabled: false, port: 9222).launchPort == nil)
    }

    @Test func snippetsPointAtLocalPort() throws {
        #expect(RemoteControlSettings.claudeCodeCommand(port: 9333)
            == "claude mcp add keystone -- npx chrome-devtools-mcp@latest --browser-url=http://127.0.0.1:9333")
        let json = RemoteControlSettings.mcpConfiguration(port: 9333)
        let parsed = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let servers = try #require(parsed["mcpServers"] as? [String: Any])
        let keystone = try #require(servers["keystone"] as? [String: Any])
        #expect(keystone["command"] as? String == "npx")
        #expect(keystone["args"] as? [String] == ["chrome-devtools-mcp@latest", "--browser-url=http://127.0.0.1:9333"])
    }

    @Test func recognisesClaudeExtension() {
        let byID = InstalledExtension(id: ClaudeExtension.webStoreID, name: "Something", version: "1", isEnabled: true)
        let byName = InstalledExtension(id: String(repeating: "a", count: 32), name: "Claude", version: "1", isEnabled: false)
        let other = InstalledExtension(id: String(repeating: "b", count: 32), name: "uBlock", version: "1", isEnabled: true)
        #expect(ClaudeExtension.matches(byID))
        #expect(ClaudeExtension.matches(byName))
        #expect(!ClaudeExtension.matches(other))
    }

    @Test @MainActor func controllerSavesAndTracksRestart() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RemoteControlStore(dataDirectory: directory)
        let controller = RemoteControlController(store: store, runningPort: nil)
        #expect(!controller.isRunning)
        #expect(!controller.needsRestart)

        controller.setEnabled(true)
        #expect(store.load().isEnabled)
        #expect(controller.needsRestart)

        #expect(!controller.setPort(80))
        #expect(controller.errorMessage != nil)
        #expect(store.load().port == 9222)

        #expect(controller.setPort(9333))
        #expect(controller.errorMessage == nil)
        #expect(store.load().port == 9333)

        controller.resetPort()
        controller.setEnabled(false)
        #expect(!controller.needsRestart)
    }

    @Test @MainActor func runningControllerNeedsRestartAfterTurningOff() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RemoteControlStore(dataDirectory: directory)
        try store.save(RemoteControlSettings(isEnabled: true))
        let controller = RemoteControlController(store: store, runningPort: store.load().launchPort)
        #expect(controller.runningPort == 9222)
        #expect(!controller.needsRestart)
        controller.setEnabled(false)
        #expect(controller.needsRestart)
    }
}

@MainActor
@Test func remoteControlInstallsPaneCommandAndBadge() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let shell = Shell(store: try BrowserStore.inMemory(), engine: FakeEngine(),
                      engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-protection"))
    let controller = RemoteControlController(store: RemoteControlStore(dataDirectory: directory), runningPort: 9222)
    ProtectionFeature.installRemoteControl(controller, shell: shell)
    #expect(shell.registry.commands.command("remoteControl.show")?.title == "Remote Control…")
    #expect(shell.registry.settingsPanes.sections.contains { $0.id == "remoteControl" && $0.tab == .advanced })
    #expect(shell.registry.urlBarAccessories.accessories(in: .trailing).map(\.id) == ["protection.remoteControl"])
}
