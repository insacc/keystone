import EngineKit
import Foundation
import os

/// EngineKit's request filter: blocks ads and trackers with adblock-rust,
/// honours the per-site allowlist and counts what it blocked per tab.
///
/// `decide` runs on the engine's IO threads, concurrently. State lives behind an
/// unfair lock held only to copy a snapshot or bump a counter; matching runs
/// outside the lock on an immutable engine.
public final class ContentBlocker: RequestFilter, @unchecked Sendable {
    struct State {
        var engine: AdblockEngine?
        var enabled = true
        var allowlist: Set<String> = []
        var blocked: [TabID: Int] = [:]
        /// Site (host without www.) of each tab's current page.
        var pageSite: [TabID: String] = [:]
        var notifyScheduled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Called on the main actor (coalesced) after blocked counts change.
    let onCountsChanged: (@MainActor @Sendable () -> Void)?

    public init(onCountsChanged: (@MainActor @Sendable () -> Void)? = nil) {
        self.onCountsChanged = onCountsChanged
    }

    // MARK: Configuration (any thread)

    public var engine: AdblockEngine? {
        get { state.withLock { $0.engine } }
        set { state.withLock { $0.engine = newValue } }
    }

    public var isEnabled: Bool {
        get { state.withLock { $0.enabled } }
        set { state.withLock { $0.enabled = newValue } }
    }

    public var allowlist: Set<String> {
        get { state.withLock { $0.allowlist } }
        set { state.withLock { $0.allowlist = newValue } }
    }

    public func blockedCount(for tab: TabID) -> Int {
        state.withLock { $0.blocked[tab] ?? 0 }
    }

    public func isBlocking(site: String?) -> Bool {
        state.withLock { $0.enabled && $0.engine != nil && !(site.map($0.allowlist.contains) ?? false) }
    }

    // MARK: RequestFilter (IO threads)

    public func decide(_ request: FilterRequest) -> FilterDecision {
        let url = request.url
        if request.resourceType == .mainFrame {
            let site = Self.site(of: url)
            state.withLock { state in
                guard let tab = request.tabID else { return }
                state.blocked[tab] = 0
                state.pageSite[tab] = site
            }
            scheduleNotify()
            return .allow
        }
        guard let scheme = url.scheme, scheme == "http" || scheme == "https" || scheme == "ws" || scheme == "wss" else {
            return .allow
        }
        let snapshot = state.withLock { state -> (AdblockEngine, String?)? in
            guard state.enabled, let engine = state.engine else { return nil }
            let site = request.tabID.flatMap { state.pageSite[$0] }
                ?? request.initiator.flatMap(URL.init(string:)).flatMap(Self.site(of:))
            if let site, state.allowlist.contains(site) { return nil }
            return (engine, site)
        }
        guard let (engine, _) = snapshot else { return .allow }
        let source = request.initiator ?? ""
        guard engine.shouldBlock(url.absoluteString, source: source, type: request.resourceType) else { return .allow }
        if let tab = request.tabID {
            state.withLock { $0.blocked[tab, default: 0] += 1 }
            scheduleNotify()
        }
        return .block
    }

    public func tabClosed(_ tab: TabID) {
        state.withLock { state in
            state.blocked[tab] = nil
            state.pageSite[tab] = nil
        }
    }

    private func scheduleNotify() {
        guard let onCountsChanged else { return }
        let shouldSchedule = state.withLock { state -> Bool in
            guard !state.notifyScheduled else { return false }
            state.notifyScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.state.withLock { $0.notifyScheduled = false }
            onCountsChanged()
        }
    }

    /// Host without "www.", lowercased.
    public static func site(of url: URL?) -> String? {
        guard let host = url?.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
