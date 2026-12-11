# Keystone architecture

Keystone is built the way Arc is built: a native Swift app owns every pixel of
browser UI, and Chromium renders only web pages, through the Chromium Embedded
Framework (CEF), behind a bridge module.

## The four layers

```
┌──────────────────────────────────────────────────────────────────────┐
│ 1. App UI            AppKit + SwiftUI                                │
│    App/ (thin target) · AppShell · DesignSystem · feature modules    │
├──────────────────────────────────────────────────────────────────────┤
│ 2. BrowserCore       data and state, persisted with GRDB / SQLite    │
│    tabs, spaces, profiles, history, archive · no AppKit, no engine   │
├──────────────────────────────────────────────────────────────────────┤
│ 3. EngineKit         the bridge                                      │
│    Swift protocols  ──►  Objective-C++ wrapper over the CEF C++ API  │
├──────────────────────────────────────────────────────────────────────┤
│ 4. CEF               Chromium, multi-process (browser + helper apps) │
│    Vendor/cef/current, fetched by scripts/fetch-cef.sh               │
└──────────────────────────────────────────────────────────────────────┘
```

1. **App UI.** AppKit for windows, panels, the responder chain and anything
   performance-sensitive (the sidebar, the tab strip, drag and drop); SwiftUI
   for self-contained views (settings, onboarding, popovers, list rows) hosted
   in AppKit. All UI runs on the main actor.
2. **BrowserCore.** The model: what tabs and spaces exist, their order, their
   archive state, history, profiles. It persists with GRDB on SQLite (added in
   Phase 4) and publishes changes the UI observes. It must build and test
   without a window server and without Chromium.
3. **EngineKit.** The only module that touches CEF. Its public API is Swift
   protocols (engine lifecycle, a page/view handle, navigation, delegates for
   title, favicon, loading, permissions, downloads). Underneath, an
   Objective-C++ layer owns the `CefApp`, `CefClient` and `CefBrowser`
   objects and translates between CEF's C++ types and Swift. Nothing outside
   EngineKit includes a CEF header or knows Chromium exists.
4. **CEF.** The pinned binary distribution in `cef.version`. Chromium runs its
   renderer, GPU and utility processes in helper app bundles inside
   `Keystone.app/Contents/Frameworks` (set up in Phase 1). On macOS the CEF
   message loop is pumped from the main thread.

## Modules and dependency rules

Each module is a local Swift package under `Packages/`, with its own tests.

| Module | Role | May depend on |
|---|---|---|
| EngineKit | CEF bridge | nothing in Keystone (CEF only) |
| BrowserCore | data and state | nothing in Keystone (GRDB) |
| DesignSystem | colours, type, metrics, shared components | nothing in Keystone |
| AppShell | window, TabManager, registries | BrowserCore, EngineKit, DesignSystem |
| Feature modules | one product area each | BrowserCore, EngineKit (public protocols), AppShell (registries), DesignSystem |
| App (target) | entry point, composition root | everything |

Feature modules: Sidebar, CommandBar, Spaces, Archive, Essentials, SplitView,
LittleArc, Theming, Protection, Importers, Routing, Media, Extras.

The rules:

- **Feature modules never depend on each other.** If two features need to
  cooperate, the shared piece belongs in BrowserCore (state), AppShell (a
  registry or a hook) or DesignSystem (a component), added through a request
  (see below).
- **BrowserCore imports no AppKit, SwiftUI or EngineKit.** It is pure data.
- **Only EngineKit touches CEF.** Features use EngineKit's public protocols,
  never its internals.
- **AppShell never imports a feature.** Features plug into AppShell's
  registries. Because features depend on AppShell, AppShell cannot list them;
  the app target does, in `App/Sources/Features.swift`, one line per feature.
- `scripts/check.sh` enforces the mechanical part of these rules.

### How a feature plugs in

Every feature package exposes one `KeystoneFeature` (declared in AppShell):

```swift
@MainActor
public struct SidebarFeature: KeystoneFeature {
    public static let id = "sidebar"
    public init() {}
    public func register(in registry: FeatureRegistry) { /* hook into AppShell */ }
}
```

At launch the app installs each feature into the `FeatureRegistry`. As phases
land, AppShell grows specific registries (commands, keyboard shortcuts, sidebar
sections, settings panes, URL handlers) that features register into from
`register(in:)`.

## Floating UI is native windows

Web content is drawn by Chromium into its own layer-hosting view. Any AppKit
view placed over it within the same window fights for z-order, focus and
hit-testing with Chromium, and loses in edge cases (video, fullscreen, GPU
compositing changes).

So **every piece of UI that floats over web content is a native child window
or panel**, never a subview layered on the page:

- the command bar
- Peek and Little Arc previews
- the find bar
- menus, popovers, hover cards, toasts, permission prompts

These are `NSPanel`/`NSWindow` instances attached with `addChildWindow(_:ordered:)`
to the browser window, so they move with it and always sit above web content.
The sidebar and toolbars are not floating: they sit beside the web view, not over it.

## Concurrency

Swift 6 language mode with strict concurrency everywhere. UI types and
registries are `@MainActor`. CEF callbacks arrive on CEF's UI thread, which is
the main thread on macOS; EngineKit hops to the main actor before calling any
Swift delegate. BrowserCore does I/O off the main actor and delivers state on it.

## Build

- `project.yml` is the XcodeGen spec; `Keystone.xcodeproj` is generated
  (`make project`) and gitignored so no one ever merges a `.pbxproj`.
- `scripts/fetch-cef.sh` downloads the pinned CEF distribution, checks its
  SHA1 against the official index, unpacks it to `Vendor/cef/` and builds
  `libcef_dll_wrapper`. Archives are cached in `~/Library/Caches/Keystone/cef`
  so extra worktrees do not download again.
- `scripts/check.sh` is the single gate: dependency rules, project generation,
  app build, every package's tests, SwiftLint.

## Open questions (owned by the phases named)

- Phase 1: whether the Objective-C++ bridge lives in a SwiftPM target inside
  EngineKit or in an Xcode framework target in `project.yml` (linking the CEF
  framework and building the helper bundles is easier from Xcode).
- Phase 1: helper app bundles, their entitlements and code signing.
- Phase 4: database location, schema, migration strategy.
