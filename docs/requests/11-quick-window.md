# Requests from Phase 11 (Quick Window, Peek)

## Peek for links that ask for a new tab

- Module: AppShell
- Needed by: 11-quick-window. `target=_blank` and ⇧-click links never reach `shouldNavigate`, so Peek missed
  most links in web apps. `newTab` cannot be shared: it holds one closure, which Air Traffic Control owns.
- Proposed API:

  ```swift
  // TabEventHooks
  /// A click asked for a new tab (target=_blank, ⇧-click) and `newTab` did not
  /// take it. Return true when the feature showed the page itself (Peek);
  /// false lets AppShell open the tab.
  public var peek: ((URL, any EngineTab, NewTabDisposition) -> Bool)?
  ```

  `TabManager.openRequested` calls it after `newTab`, and only for user gestures.

- Workaround in place: none needed; the change that filed this request implements it.
- Status: done (same change as this request)
