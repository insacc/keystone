# Phase 17: Picture-in-picture, media, developer mode

## What was built (Packages/Media)

**Automatic picture-in-picture** (`AutoPictureInPicture`)
- When you switch away from a tab whose video is playing with sound, Media asks the page for picture-in-picture (`EngineTab.requestPictureInPicture`). That picks the largest playing video.
- Switching to another app does the same for the active tab.
- Returning to the tab (or to the browser window) ends it. A video the user popped out by hand is left alone.
- Muted or silent autoplaying videos are skipped.
- Settings › Media has a switch, and a list of sites where it never happens. Add the current site with the command "Turn Off Auto Picture in Picture for This Site" (it toggles).
- "Picture in Picture" (View menu and command bar) toggles it by hand.
- After the floating window is dragged or resized, it slides to the nearest corner of its screen (`PictureInPictureCorners`). Chromium owns that window and CEF doesn't expose it, so it is recognised by Chromium's window class name, `NativeWidgetMacFramelessNSWindow`. Recheck the name whenever `cef.version` changes: if it no longer matches, the window just stays where it is dropped.

**Media controls** (`MediaCenter`, `MediaCard`, `NowPlayingBridge`)
- Fed by tab state (audible, video playing, muted) and EngineKit's media session events. These come through a new AppShell hook, `TabEventHooks.mediaSessionChanged` (Phase 3 commit 923f5fb).
- Covers every live tab in every space.
- A small card at the bottom of the sidebar shows the most recently started playing media, or a paused one if nothing plays.
  - It has the favicon, title and artist, play/pause, mute and go to tab (switching space if needed).
  - Right-click › Stop and Dismiss.
  - A paused tab stays on the card until it closes or leaves the site.
- macOS Now Playing (`MPNowPlayingInfoCenter`) gets the title, artist, artwork (fetched from the media session) and playing state.
- Media keys and Control Center (`MPRemoteCommandCenter`) handle play, pause and toggle on the current entry. Next and previous wait on an EngineKit request.
- Command "Play / Pause Media".

**Developer mode** (`DevToolbarModel`)
- When the toolbar is turned on, tabs on localhost, *.localhost, 127.0.0.1, ::1, 0.0.0.0 or *.local get a slim native toolbar over the page's top-left corner. It is an OverlayHost panel, so it doesn't steal focus.
- The toolbar shows:
  - The host and port.
  - Hard reload (no cache).
  - Clear site data: the site's cookies, local/session storage, Cache Storage, IndexedDB and service workers, then a hard reload.
  - A DevTools button.
  - The console error count since the last navigation. Hovering shows the last error, and clicking opens DevTools.
- Console messages come through the new `TabEventHooks.consoleMessage` hook.
- It is off by default. Turn it on in Settings › Media › Developer.

## How to test

```sh
cd Packages/Media && swift test   # 9 tests
scripts/check.sh
```

The tests cover:
- Registration, with no shortcut conflicts.
- Media from two tabs: the card picks the latest, Now Playing is published, media keys pause, mute works, and closing removes the entry.
- A paused entry stays, then leaves when the tab navigates elsewhere, and Now Playing clears.
- Auto PiP: switching away pops out, returning restores, and muted video, site exceptions and the global switch are all skipped.
- The corner the floating window goes to, from each quarter of the screen and from the exact middle.
- Local-site detection and the port label.
- Console error counting, clear site data, DevTools and hiding on remote pages.

Manual acceptance (real window):
1. Play a YouTube video and switch to another tab: the video pops out. Switch back: it returns.
2. Play Spotify Web: the sidebar card appears and Control Center shows the track. Play/pause media keys pause and resume it.
3. Turn the developer toolbar on in Settings › Media › Developer, then open a local dev server (for example `python3 -m http.server 8000`, then http://localhost:8000): the toolbar shows `localhost:8000`. Errors logged in the console bump the count.
4. Drag the floating video window to the middle of the screen and release: it slides to the nearest corner.

## Left for later / requests

Filed in `docs/requests/17-media.md`:
- Media session actions (next/previous/seek from media keys).
- A PiP state in `TabState`.

Other notes:
- The dev toolbar floats over the page rather than pushing it down. Reserving space above the page would need an AppShell page-inset API.
- DevTools opens; there is no close or "toggle" because EngineKit has no API to close it.
