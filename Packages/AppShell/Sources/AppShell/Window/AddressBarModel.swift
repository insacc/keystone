import Observation

/// State of the temporary address field in the sidebar (the command bar replaces it in Phase 6).
@MainActor
@Observable
public final class AddressBarModel {
    public var text = ""
    /// Submitting opens a new tab instead of loading in the active one.
    public var opensNewTab = false
    /// Incremented to ask the field to take focus.
    public private(set) var focusRequest = 0

    public init() {}

    /// Focuses the field; `newTab` clears it for a fresh entry.
    public func focus(newTab: Bool) {
        opensNewTab = newTab
        if newTab { text = "" }
        focusRequest += 1
    }
}
