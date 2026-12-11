import AdblockFFI
import EngineKit
import Foundation

/// Swift face of adblock-rust (via AdblockFFI). Immutable after creation and
/// thread-safe: `shouldBlock` is called from the engine's IO threads.
public final class AdblockEngine: @unchecked Sendable {
    public struct Cosmetics: Sendable, Equatable, Decodable {
        /// Site-specific hide selectors.
        public var hide: [String]
        /// Generic selectors this site opts out of (pass to `hiddenSelectors`).
        public var exceptions: [String]
        /// The site disables generic hiding.
        public var generichide: Bool
    }

    private let handle: OpaquePointer

    /// Compiles rules (EasyList syntax, newline separated).
    public init(rules: String) {
        handle = rules.withCString { ab_engine_new($0) }
    }

    /// Restores a serialized engine; nil when the data is not one.
    public init?(serialized: Data) {
        let restored = serialized.withUnsafeBytes { buffer -> OpaquePointer? in
            guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return ab_engine_deserialize(base, buffer.count)
        }
        guard let restored else { return nil }
        handle = restored
    }

    deinit { ab_engine_free(handle) }

    public func serialized() -> Data {
        var length = 0
        guard let bytes = ab_engine_serialize(handle, &length) else { return Data() }
        defer { ab_bytes_free(bytes, length) }
        return Data(bytes: bytes, count: length)
    }

    /// Network filters loaded (approximate; for display).
    public var filterCount: Int { ab_engine_filter_count(handle) }

    public func shouldBlock(_ url: String, source: String, type: ResourceType) -> Bool {
        url.withCString { url in
            source.withCString { source in
                Self.typeName(type).withCString { ab_engine_check(handle, url, source, $0) }
            }
        }
    }

    public func cosmetics(for url: String) -> Cosmetics {
        let empty = Cosmetics(hide: [], exceptions: [], generichide: false)
        guard let json = url.withCString({ ab_engine_cosmetic(handle, $0) }) else { return empty }
        defer { ab_string_free(json) }
        return (try? JSONDecoder().decode(Cosmetics.self, from: Data(String(cString: json).utf8))) ?? empty
    }

    /// Generic hide selectors that match the page's classes and ids.
    public func hiddenSelectors(classes: [String], ids: [String], exceptions: [String]) -> [String] {
        let encode = { (values: [String]) in
            String(data: (try? JSONEncoder().encode(values)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        }
        let result = encode(classes).withCString { classes in
            encode(ids).withCString { ids in
                encode(exceptions).withCString { ab_engine_hidden_selectors(handle, classes, ids, $0) }
            }
        }
        guard let result else { return [] }
        defer { ab_string_free(result) }
        return (try? JSONDecoder().decode([String].self, from: Data(String(cString: result).utf8))) ?? []
    }

    /// adblock-rust's request type names.
    private static let typeNames: [ResourceType: String] = [
        .mainFrame: "main_frame",
        .subFrame: "sub_frame",
        .stylesheet: "stylesheet",
        .script: "script",
        .image: "image",
        .favicon: "image",
        .font: "font",
        .object: "object",
        .media: "media",
        .xhr: "xmlhttprequest",
        .ping: "ping",
        .cspReport: "csp_report",
    ]

    static func typeName(_ type: ResourceType) -> String { typeNames[type] ?? "other" }
}
