import SwiftUI

/// A section of the Library (the sidebar's browse mode).
@MainActor
public struct LibrarySection: Identifiable {
    public let id: String
    public var title: String
    /// SF Symbol.
    public var icon: String
    /// Lower comes first.
    public var order: Int
    public var makeView: @MainActor () -> AnyView

    public init<Content: View>(id: String, title: String, icon: String, order: Int,
                               @ViewBuilder content: @escaping @MainActor () -> Content) {
        self.id = id
        self.title = title
        self.icon = icon
        self.order = order
        makeView = { AnyView(content()) }
    }
}

/// The Library's sections, and whether it is open. The sidebar draws it; the
/// window makes room for it; features add sections and open or close it.
@MainActor
@Observable
public final class LibraryRegistry {
    public private(set) var sections: [LibrarySection] = []
    public private(set) var isPresented = false
    /// Remembered while the app runs.
    public private(set) var selectedID: String?

    public init() {}

    /// Adds or replaces (same id) a section.
    public func register(_ section: LibrarySection) {
        sections.removeAll { $0.id == section.id }
        sections.append(section)
        sections.sort { $0.order < $1.order }
    }

    /// Opens the Library on a section; does nothing for an unknown id.
    public func show(_ id: String) {
        guard sections.contains(where: { $0.id == id }) else { return }
        selectedID = id
        isPresented = true
    }

    public func close() {
        guard isPresented else { return }
        isPresented = false
    }
}
