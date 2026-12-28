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

## Neighbouring history entry

- Module: EngineKit
- Needed by: 05-sidebar. ⌘-clicking Back or Forward opens the previous or next page in a background tab while the current tab stays put. `EngineTab` can move through history but could not report the URL of the neighbouring entry without going there.
- Proposed API:

  ```swift
  /// A step through a tab's history.
  public enum HistoryDirection: Sendable {
      case back, forward
  }

  // EngineTab
  /// The page `goBack()` or `goForward()` would lead to, without going there. Nil when there is none.
  func historyURL(_ direction: HistoryDirection) -> URL?
  ```

  Backed by `-[KSBrowserView historyURLAtOffset:]` in CEFBridge (reads `GetNavigationEntries`). AppShell gained `TabManager.openHistoryPage(_:of:)`, which opens that URL in a background tab below the current one.

- Workaround in place: none needed.
- Status: done (added with the feature as an approved exception, like `tabDidRequestActivation` in `17-media.md`)

## Load a favorite's page in the background

- Module: AppShell
- Needed by: 05-sidebar. Unread badges and the time to the next meeting are read from a favorite's loaded page. They should appear after launch without clicking each favorite, as in Arc.
- Proposed API:

  ```swift
  // TabManager
  /// Registers and loads a favorite's page hidden (`startsHidden: true`), without activating it.
  /// Returns the item it runs as; nil when the favorite cannot be opened in the active space.
  @discardableResult
  public func preloadFavorite(_ favorite: Favorite) async -> SidebarItemID?
  ```

- Workaround in place: badges and meetings appear once the favorite's page has been opened since launch.
- Status: open
