# Requests from Phase 17 (Media)

## Media session actions

- Module: EngineKit
- Needed by: 17-media. Media keys and Control Center next/previous (and seek) should call the page's
  `navigator.mediaSession` action handlers, as Chrome does. Page JavaScript cannot invoke them.
- Proposed API:

  ```swift
  public enum MediaAction: String, Sendable { case play, pause, previousTrack, nextTrack, seekBackward, seekForward, stop }
  // EngineTab
  func performMediaAction(_ action: MediaAction)   // content::MediaSession::DidReceiveAction
  ```

- Workaround in place: play / pause act on the page's media elements through JavaScript. Next and previous are disabled in `MPRemoteCommandCenter`.
- Status: open

## Whether a tab's video is in picture-in-picture

- Module: EngineKit
- Needed by: 17-media. Arc ends picture-in-picture when you return to the tab. Today Media tracks only the windows it opened itself, so it misses PiP the user started from the page.
- Proposed API: `TabState.isPictureInPicture: Bool`, fed by the `enterpictureinpicture` and `leavepictureinpicture` events.
- Workaround in place: Media remembers the tabs it popped out and exits PiP only for those.
- Status: open
