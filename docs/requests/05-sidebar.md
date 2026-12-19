# Requests from Phase 5 (Sidebar)

## Library sections

- Module: AppShell
- Needed by: 05-sidebar. The Library inside the sidebar shows sections that belong to Essentials, Extras, Spaces and Archive, and feature modules can't import each other. The window also has to know when it is open, to make room for it.
- Proposed API:

  ```swift
  // FeatureRegistry
  public let library: LibraryRegistry

  public struct LibrarySection: Identifiable {
      public init<Content: View>(id: String, title: String, icon: String, order: Int,
                                 @ViewBuilder content: @escaping @MainActor () -> Content)
  }

  public final class LibraryRegistry {  // @Observable
      public private(set) var sections: [LibrarySection]
      public private(set) var isPresented: Bool
      public private(set) var selectedID: String?
      public func register(_ section: LibrarySection)
      public func show(_ id: String)
      public func close()
  }
  ```

- Workaround in place: none needed.
- Status: done (added to AppShell together with the Library, as a cross-module task rather than a phase)
