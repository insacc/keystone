# Requests from Phase 8 (Archive)

## Whether a tab is using the camera or microphone

- Module: EngineKit
- Needed by: 08-archive. Auto-archive must never archive a tab in a call. A muted call with the camera on is not audible, so `isAudible` does not cover it.
- Proposed API: `TabState.isCapturingMedia: Bool`. It is true while the page holds a camera, microphone or screen-capture stream, fed by Chromium's media stream capture indicator (`MediaStreamCaptureIndicator`, or CEF's `OnMediaAccessChange` on `CefDisplayHandler`).
- Workaround in place: such tabs are protected only while audible (and always when active).
- Status: open

## Done in owning phases (no request needed)

- Command bar results hook: `FeatureRegistry.commandBarProviders` (Phase 3 09b7ef0, used by Phase 6 53b69a2).
- `TabManager.archive(_:reason:)` and `archivesStaleTabsAutomatically` (Phase 3 09b7ef0).
- Default archive window 24 hours (Phase 4 e0dfccf).
