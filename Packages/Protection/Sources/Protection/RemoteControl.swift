import Foundation

/// Remote control: Chromium's DevTools protocol on a local port, so Claude Code
/// (through a DevTools MCP server) can drive Keystone's tabs.
///
/// The protocol has no authentication: while the port is open, any process on
/// this Mac can read and drive every signed-in session. So it is off by default,
/// Chromium binds it to 127.0.0.1 only, and the URL bar shows a badge while it is on.
public struct RemoteControlSettings: Codable, Sendable, Equatable {
    public static let defaultPort = 9222
    /// Ports below 1024 need root; Chromium takes any other.
    public static let allowedPorts = 1024...65535

    public var isEnabled: Bool
    public var port: Int

    public init(isEnabled: Bool = false, port: Int = Self.defaultPort) {
        self.isEnabled = isEnabled
        self.port = port
    }

    /// The port to hand Chromium at launch, `nil` when remote control is off or the port is unusable.
    public var launchPort: Int? {
        isEnabled && Self.allowedPorts.contains(port) ? port : nil
    }

    /// Where the DevTools endpoint listens on `port`.
    public static func browserURL(port: Int) -> String {
        "http://127.0.0.1:\(port)"
    }

    /// The Terminal command that adds Keystone to Claude Code as an MCP server.
    public static func claudeCodeCommand(port: Int) -> String {
        "claude mcp add keystone -- npx chrome-devtools-mcp@latest --browser-url=\(browserURL(port: port))"
    }

    /// The same server as an `mcpServers` entry, for `.mcp.json` or other MCP clients.
    public static func mcpConfiguration(port: Int) -> String {
        """
        {
          "mcpServers": {
            "keystone": {
              "command": "npx",
              "args": [
                "chrome-devtools-mcp@latest",
                "--browser-url=\(browserURL(port: port))"
              ]
            }
          }
        }
        """
    }
}

/// `RemoteControl.json` in the data directory. Read before the engine starts,
/// because Chromium opens the port only while starting.
public struct RemoteControlStore: Sendable {
    public let file: URL

    public init(dataDirectory: URL) {
        file = dataDirectory.appendingPathComponent("RemoteControl.json")
    }

    /// The saved settings; the defaults (off) when there are none or they can't be read.
    public func load() -> RemoteControlSettings {
        guard let data = try? Data(contentsOf: file),
              let settings = try? JSONDecoder().decode(RemoteControlSettings.self, from: data) else {
            return RemoteControlSettings()
        }
        return settings
    }

    public func save(_ settings: RemoteControlSettings) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: file, options: .atomic)
    }
}

/// Anthropic's "Claude" Chrome extension, which can't drive Keystone's tabs:
/// they are invisible to Chromium's extension tab APIs. Seeing it installed is
/// the cue to point the person at remote control instead.
enum ClaudeExtension {
    /// Chrome Web Store id of Claude (formerly "Claude in Chrome").
    static let webStoreID = "fcoeoabgfenejglbffodgkkbkcdhcgfn"

    static func matches(_ item: InstalledExtension) -> Bool {
        item.id == webStoreID || item.name.range(of: "Claude", options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}
