@testable import AppShell
import BrowserCore
import EngineKit
import Foundation

/// The manager, its store and engine, with a clock the tests move by hand.
@MainActor
final class TabManagerClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(minutes: Double) { now = now.addingTimeInterval(minutes * 60) }
}

@MainActor
struct TabManagerHarness {
    let store: BrowserStore
    let engine = FakeEngine()
    let clock: TabManagerClock
    let tabs: TabManager

    init(store: BrowserStore? = nil, clock: TabManagerClock = TabManagerClock()) throws {
        self.clock = clock
        self.store = try store ?? BrowserStore.inMemory()
        tabs = TabManager(store: self.store, engine: engine, engineStorageRoot: URL(fileURLWithPath: "/tmp/ks-test"),
                          now: { clock.now })
    }

    func fake(_ id: SidebarItemID?) -> FakeTab? {
        id.flatMap { tabs.liveTab(for: $0) as? FakeTab }
    }
}

/// Lets state streams and observation deliver.
@MainActor
func settle() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(30))
    for _ in 0..<20 { await Task.yield() }
}

let siteA = URL(string: "https://a.example/")!
let siteB = URL(string: "https://b.example/")!
let siteC = URL(string: "https://c.example/")!
