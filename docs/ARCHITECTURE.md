# Keystone architecture

Keystone is a native Swift app that owns every pixel of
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
3. **EngineKit.** The only module that touches CEF. It ships two products:
   - `EngineKit`: pure Swift protocols and models (`Engine`, `EngineProfile`,
     `EngineTab`, `EngineTabDelegate`, `RequestFilter`, `PermissionStore`,
     `TabState`…) plus `FakeEngine`, an in-memory implementation with
     scriptable events. Features and AppShell depend on this product only, and
     test against `FakeEngine`.
   - `EngineKitCEF`: the real engine (`CEFEngine`, `CEFProfile`, `CEFTab`),
     Swift adapters over the Objective-C++ `CEFBridge` target, which owns the
     `CefApp`, `CefClient` and `CefBrowser` objects. Only app targets link it.
   Nothing outside EngineKit includes a CEF header or knows Chromium exists;
   `check.sh` fails if another module imports `EngineKitCEF`.
4. **CEF.** The pinned binary distribution in `cef.version`. Chromium runs its
   renderer, GPU and utility processes in helper app bundles inside
   `Keystone.app/Contents/Frameworks` (helpers come from the `CEFHelper`
   template in `project.yml`, built from `Packages/EngineKit/Helper`, and are
   embedded and signed by `scripts/embed-cef.sh`). Renderers run in Chromium's
   sandbox. `App/Sources/main.swift` installs CEF's NSApplication subclass,
   starts the engine and runs CEF's message loop, which runs NSApplication.

## Modules and dependency rules

Each module is a local Swift package under `Packages/`, with its own tests.

| Module | Role | May depend on |
|---|---|---|
| EngineKit | engine protocols + FakeEngine; `EngineKitCEF`: CEF bridge | nothing in Keystone (CEF only) |
| BrowserCore | data and state | nothing in Keystone (GRDB) |
| DesignSystem | colours, metrics, shared controls and components, the favicon cache | nothing in Keystone |
| AppShell | window, TabManager, registries | BrowserCore, EngineKit, DesignSystem |
| Feature modules | one product area each | BrowserCore, EngineKit (public protocols), AppShell (registries), DesignSystem |
| App (target) | entry point, composition root | everything |

Feature modules: Sidebar, CommandBar, Spaces, Archive, Essentials, SplitView,
QuickWindow, Theming, Protection, Importers, Routing, Media, Extras.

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

At launch the app creates the `Shell` (store, engine, TabManager, window) and
installs each feature into `shell.registry`. From `register(in:)` a feature uses:

- `registry.commands`: `Command(id:title:keywords:shortcut:menu:action:)`. Feeds
  the command bar and, when `menu` is set, the menu bar (`registry.shortcuts`
  builds the NSMenu, so every shortcut is a menu item).
- `registry.settingsPanes`: a card (section) on one of the five Settings tabs.
- `registry.sidebarSections`: a SwiftUI section above or below the tabs, or a
  bottom-bar button.
- `registry.overlays`: `OverlayHost.show(_:at:content:)` puts SwiftUI in a child
  panel anchored to the window or the page area.
- `registry.shell?.tabManager`: tabs, spaces, navigation (`TabManager`).

Phase 3 decisions: data lives in `~/Library/Application Support/Keystone`
(`KEYSTONE_DATA_DIR` overrides it): `Keystone.sqlite`, `Favicons/` (saved site
icons) and `Engine/` (CEF root), with each profile's site data in
`Engine/Profiles/<storage_dir>`.

## Floating UI is native windows

Web content is drawn by Chromium into its own layer-hosting view. Any AppKit
view placed over it within the same window fights for z-order, focus and
hit-testing with Chromium, and loses in edge cases (video, fullscreen, GPU
compositing changes).

So **every piece of UI that floats over web content is a native child window
or panel**, never a subview layered on the page:

- the command bar
- Peek previews
- the find bar
- menus, popovers, hover cards, toasts, permission prompts

These are `NSPanel`/`NSWindow` instances attached with `addChildWindow(_:ordered:)`
to the browser window, so they move with it and always sit above web content.
The sidebar and toolbars are not floating: they sit beside the web view, not over it.

## Concurrency

Swift 6 language mode with strict concurrency everywhere. UI types and
registries are `@MainActor`. CEF callbacks arrive on CEF's UI thread, which is
the main thread on macOS; every EngineKit type is `@MainActor` and delegates are
called on it. The one exception is `RequestFilter.decide(_:)`, which runs on
CEF's network (IO) thread for every request and must be fast and thread-safe.
BrowserCore does I/O off the main actor and delivers state on it.

## Build

- `project.yml` is the XcodeGen spec; `Keystone.xcodeproj` is generated
  (`make project`) and gitignored so no one ever merges a `.pbxproj`.
- `scripts/fetch-cef.sh` downloads the pinned CEF distribution, checks its
  SHA1 against the official index, unpacks it to `Vendor/cef/` and builds
  `libcef_dll_wrapper`. Archives are cached in `~/Library/Caches/Keystone/cef`
  so extra worktrees do not download again.
- `scripts/check.sh` is the single gate: dependency rules, project generation,
  app build, the EngineKit integration test (`scripts/engine-test.sh`: the
  EngineKitDemo app driving real Chromium against a local fixture; needs a GUI
  session, skip with `KEYSTONE_SKIP_ENGINE_TEST=1`), every package's tests,
  SwiftLint.
- The `CEFBridge` SwiftPM target finds CEF through `Vendor/cef/current`
  relative to its `Package.swift` and links `libcef_dll_wrapper.a`; the CEF
  framework itself is loaded at runtime.

## Open questions (owned by the phases named)

- Release signing: Developer ID, hardened runtime entitlements for the helpers,
  notarization, and the real keychain (apps use a mock keychain until then).

Schema and migrations: see docs/phases/04-data-model.md. Migrations are
numbered and append-only (`Schema.migrationNames`).
