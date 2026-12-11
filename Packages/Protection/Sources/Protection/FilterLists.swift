import Foundation

/// Downloads EasyList and EasyPrivacy, compiles them into an `AdblockEngine`,
/// caches the compiled engine on disk and refreshes the lists weekly.
public actor FilterLists {
    public struct List: Sendable, Equatable {
        public var name: String
        public var url: URL
        public init(name: String, url: URL) {
            self.name = name
            self.url = url
        }
    }

    public struct Status: Sendable, Equatable {
        public var filterCount = 0
        public var updatedAt: Date?
        public var lastError: String?
    }

    public static let defaultLists = [
        List(name: "easylist", url: URL(string: "https://easylist.to/easylist/easylist.txt")!),
        List(name: "easyprivacy", url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!),
    ]
    public static let refreshInterval: TimeInterval = 7 * 24 * 3600

    public let directory: URL
    let lists: [List]
    /// Downloads a list. Replaced in tests.
    let fetch: @Sendable (URL) async throws -> Data
    let now: @Sendable () -> Date
    public private(set) var status = Status()

    public init(directory: URL, lists: [List] = FilterLists.defaultLists,
                fetch: (@Sendable (URL) async throws -> Data)? = nil,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.lists = lists
        self.fetch = fetch ?? { url in
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            request.setValue("Keystone", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            return data
        }
        self.now = now
    }

    /// The default cache location: ~/Library/Caches/Keystone/Protection.
    public static var defaultDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches.appendingPathComponent("Keystone/Protection", isDirectory: true)
    }

    var engineFile: URL { directory.appendingPathComponent("engine.dat") }
    func listFile(_ list: List) -> URL { directory.appendingPathComponent("\(list.name).txt") }

    /// Oldest list download, nil when any list is missing.
    var listsDate: Date? {
        let dates = lists.map { modificationDate(listFile($0)) }
        guard dates.allSatisfy({ $0 != nil }) else { return nil }
        return dates.compactMap { $0 }.min()
    }

    var needsRefresh: Bool {
        guard let date = listsDate else { return true }
        return now().timeIntervalSince(date) > Self.refreshInterval
    }

    /// The fastest engine available: the cached compiled one, else compiled from
    /// cached lists, else downloaded. nil only when nothing could be obtained.
    public func load() async -> AdblockEngine? {
        if let data = try? Data(contentsOf: engineFile), let engine = AdblockEngine(serialized: data) {
            status.filterCount = engine.filterCount
            status.updatedAt = listsDate
            return engine
        }
        if listsDate != nil, let engine = compileCachedLists() { return engine }
        return await refresh()
    }

    /// Downloads every list and rebuilds the engine; nil (and the old files kept) on failure.
    public func refresh() async -> AdblockEngine? {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var downloaded: [(List, Data)] = []
            for list in lists { downloaded.append((list, try await fetch(list.url))) }
            for (list, data) in downloaded { try data.write(to: listFile(list), options: .atomic) }
            status.lastError = nil
            return compileCachedLists()
        } catch {
            status.lastError = error.localizedDescription
            return nil
        }
    }

    /// Refreshes when the lists are older than a week.
    public func refreshIfStale() async -> AdblockEngine? {
        needsRefresh ? await refresh() : nil
    }

    private func compileCachedLists() -> AdblockEngine? {
        let texts = lists.compactMap { try? String(contentsOf: listFile($0), encoding: .utf8) }
        guard texts.count == lists.count else { return nil }
        let engine = AdblockEngine(rules: texts.joined(separator: "\n"))
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? engine.serialized().write(to: engineFile, options: .atomic)
        status.filterCount = engine.filterCount
        status.updatedAt = listsDate
        return engine
    }

    private func modificationDate(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }
}
