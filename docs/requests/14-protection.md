# EngineKit: native extension actions

Alloy loads extensions but the pinned CEF API does not expose action dispatch. Please add `@MainActor func performExtensionAction(id: String, on activeTab: any EngineTab) async throws -> ExtensionActionResult` on `EngineProfile`. Reject a tab from another profile. Let Chromium evaluate the effective per-tab action, dispatch `chrome.action.onClicked` or return its popup browser for native hosting, and apply normal user-gesture and activeTab rules. Report unavailable actions explicitly.

Until then Protection opens only validated Manifest V3 `action.default_popup` pages in a detached browser in the current space. It cannot resolve dynamic overrides, grant activeTab, or simulate native clicks. Actions without a static popup explain this limitation.
