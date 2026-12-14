import AppShell
import BrowserCore
import Foundation
import Observation

/// Drives the import screen: find browsers, read one, preview, import.
@MainActor
@Observable
final class ImportController {
    enum Phase: Equatable {
        case idle
        case reading
        case preview
        case importing
        case done(ImportSummary)
        case failed(String)
    }

    let tabs: TabManager
    var sources: BrowserSources
    private(set) var available: [BrowserSource] = []
    var selected: BrowserSource?
    private(set) var plan: BrowserImport?
    var choices = ImportChoices(spaces: [])
    private(set) var phase: Phase = .idle

    init(tabs: TabManager, sources: BrowserSources = BrowserSources()) {
        self.tabs = tabs
        self.sources = sources
    }

    /// Looks for browsers; selects the first one found.
    func refresh() {
        available = sources.available()
        if selected == nil || !available.contains(where: { $0.id == selected?.id }) { selected = available.first }
    }

    /// A folder the user picked (a copy of another Mac's profile, say).
    @discardableResult
    func useFolder(_ folder: URL) -> Bool {
        guard let kind = BrowserSources.kind(ofFolder: folder) else {
            phase = .failed("That folder has no Arc, Zen or Chrome data in it.")
            return false
        }
        let source = BrowserSource(kind: kind, profile: folder.lastPathComponent, folder: folder)
        available.removeAll { $0.id == source.id }
        available.append(source)
        selected = source
        return true
    }

    /// Reads the selected browser off the main thread, then shows the preview.
    func read() async {
        guard let source = selected else { return }
        phase = .reading
        let sources = sources
        let plan = await Task.detached(priority: .userInitiated) { sources.read(source) }.value
        self.plan = plan
        choices = ImportChoices.all(plan)
        phase = plan.isEmpty && !plan.warnings.isEmpty ? .failed(plan.warnings.joined(separator: "\n")) : .preview
    }

    func runImport() async {
        guard let plan else { return }
        phase = .importing
        do {
            let summary = try await ImportWriter(store: tabs.store).write(plan, choices: choices)
            phase = .done(summary)
            // Show what came across: imported tabs often land in a new space.
            if let space = summary.spaceToShow, space != tabs.activeSpaceID { await tabs.switchToSpace(space) }
        } catch {
            phase = .failed("The import stopped: \(error)")
        }
    }

    func reset() {
        plan = nil
        phase = .idle
    }

    /// Spaces the bookmarks can go to: the ones being imported, then the existing ones.
    var bookmarkTargets: [(target: ImportChoices.BookmarksTarget, name: String)] {
        let imported = (plan?.spaces ?? []).filter { choices.spaces.contains($0.id) }
            .map { (ImportChoices.BookmarksTarget.imported($0.id), $0.name) }
        let names = Set(imported.map(\.1))
        let existing = tabs.spaces.filter { !names.contains($0.name) }.map { (ImportChoices.BookmarksTarget.existing($0.id), $0.name) }
        return imported + existing
    }
}
