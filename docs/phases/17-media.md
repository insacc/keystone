# Phase 17: Picture-in-picture, media, developer mode

## What was built (Packages/Media)

**Automatic picture-in-picture** (`AutoPictureInPicture`)
- When you switch away from a tab whose video is playing with sound, Media asks the page for picture-in-picture (`EngineTab.requestPictureInPicture`). That picks the largest playing video.
- Switching to another app does the same for the active tab.
- Returning to the tab (or to the browser window) ends it. A video the user popped out by hand is left alone.
- Closing the floating window with X, or with Minimize, leaves the current tab alone. If another app is in front, that app stays in front. The hook is in EngineKit (`KSEngine.mm`), because the window belongs to Chromium.
- "Back to tab" on the floating window shows the video's tab, switching space if needed, and brings its window to the front. The video keeps playing in the page.
  - CEF has no callback for the floating window's buttons. The bridge recognises the click by the button's accessibility label (Chromium's own localized string), and the page's `leavepictureinpicture` event says which tab it was. Both are needed: the event also fires for X, for Keystone ending it, and for another video taking over.
  - Not covered: pressing the button with the keyboard, and possibly videos in cross-origin iframes. There it only closes the window.
- The floating window shows the video's name (the media session title, else the page title) with its favicon where Chromium shows the site (e.g. `youtube.com`). Clicking it works like "Back to tab": picture-in-picture ends, the tab is shown (switching space if needed) and Keystone comes forward (`PictureInPictureTitle`). The panel has no visible background of its own; it sits on the band (`PictureInPictureTitleMask`) and fades with Chromium's controls. While shown it catches the pointer across its whole frame and keeps the band up while the pointer rests on it. While hidden it stays attached but click-through. Ordering it out would detach it, breaking hover detection and letting the floating window cover it when raised. The click keeps its target tab even if picture-in-picture ends before release. Its position is kept from the last accessibility frame found, relative to the window, so a brief miss in Chromium's accessibility tree doesn't hide it.
  - Chromium draws that label itself and CEF can't change it, so this is a native child panel over it whose click activates Keystone, like Chromium's own window, shown while the pointer is over the window. It is placed with the frames from Chromium's accessibility tree (the site's static text, its favicon, and the buttons to its right, which it never covers). Recheck this whenever `cef.version` changes, as with the window class name: if the label is no longer found, the title stays hidden but the band still covers Chromium's site name.
  - The tab is found by asking candidate tabs for `document.pictureInPictureElement` each time the pointer enters the window. If no tab can be identified (cross-origin iframe, Quick Window, Peek, popup) or there is no title, the title panel stays hidden and click-through.
- Live video gets 10-second rewind and forward buttons (`PictureInPictureLiveSeek`). Chromium draws its own 10 s buttons but hides them whenever the media is live (`is_live_ = duration.is_max()` in `video_overlay_window_views.cc`), and CEF has no switch for it. So for a live video (`duration` is `Infinity`) whose seekable (DVR) range is longer than 1 s, Keystone puts two native non-activating child panels where Chromium would put its own, either side of play/pause (mirrored in right-to-left locales). They seek the page's `document.pictureInPictureElement` by ±10 s, clamped to `video.seekable`, and fade in and out with the controls. The tab comes from `PictureInPictureTitle`; liveness is checked when the pointer enters, when that tab changes, and every second while the controls show.
  - The layout uses Chromium's `kTopControlsHeight` (34), `kBottomControlsHeight` (64), `kCenterButtonSize` (48), `kCenterControlMargin` (16) and `kActionButtonSize` (28). Recheck them whenever `cef.version` changes. If the middle row gets shorter than a button, they stay hidden.
  - Not covered: the ←/→ keys in the floating window (Chromium handles them only when it draws its own buttons), videos in iframes (no top-level `pictureInPictureElement`), and a live page that reports a finite duration through `mediaSession.setPositionState`, where Chromium's buttons and Keystone's could both show.
- Muted or silent autoplaying videos are skipped.
- Settings › Media has a switch, and a list of sites where it never happens. Add the current site with the command "Turn Off Auto Picture in Picture for This Site" (it toggles).
- "Picture in Picture" (View menu and command bar) toggles it by hand.
- After the floating window is dragged or resized, it springs to the nearest corner of its screen (`PictureInPictureCorners`). The snap starts as soon as the mouse button comes up. Moves Chromium makes itself wait for 80 ms of quiet first. The snap is a critically damped spring (0.32 s response, no overshoot) driven by the window's `CADisplayLink`. It starts at the release speed, measured over the last 100 ms of the drag and capped at 4000 pt/s, and stays inside the screen's visible frame. The window's own moves during the snap are ignored, so a main-thread stall cannot restart it. Grabbing the window mid-snap stops the spring, and the display link is invalidated once the spring settles or after 1 s, whichever comes first. If Chromium resizes the window mid-snap, it snaps once more to the corner for the new size. With Reduce Motion on, the window jumps straight to the corner. Chromium owns that window and CEF doesn't expose it, so it is recognised by Chromium's window class name, `NativeWidgetMacFramelessNSWindow`. Recheck the name whenever `cef.version` changes: if it no longer matches, the window just stays where it is dropped.
- The floating window's corners are rounded to the page-card radius (`PictureInPictureShape`, `CornerRadius.card`). Like corner snapping, it finds Chromium's window by class name; if that stops matching, the window stays square.
- Chromium's own site icon and title at the top-left of the floating window are covered (`PictureInPictureTitleMask`), so on hover it shows only the controls and, when the tab is known, Keystone's video name (`PictureInPictureTitle`, which sits above the band). CEF can't turn them off, so a borderless, click-through child panel covers that strip with black that fades softly into Chromium's scrim. It becomes opaque immediately on hover or click. When the pointer leaves or the controls time out after 2.5 s, the band stays opaque through Chromium's 250 ms fade-out, then fades away over 250 ms (instantly after the wait with Reduce Motion). Returning cancels the hide. It stays up while the pointer is over a shown title; a hidden or fading-out title doesn't count. The buttons at the top right stay uncovered.
  - EngineKit (`KSEngine.mm`) turns on the Chromium feature `VideoPipForceTrustedForMediaPlaybackForTesting`, so the title shows only together with the controls, not when the window opens or on sites with little media history.
  - The band's size comes from Chromium's layout in `video_overlay_window_views.cc`: `kTopControlsHeight` (34) and `kOriginRightMargin` (80). Recheck both, and that the feature still exists, whenever `cef.version` changes. If they drift, the band no longer lines up; nothing breaks.
  - Not covered: when Chromium shows its controls without the mouse (keyboard focus), the band stays hidden and the title shows. The window opens without becoming key, so this is rare.

**Media controls** (`MediaCenter`, `MediaCard`, `NowPlayingBridge`)
- Fed by tab state (audible, video playing, muted) and EngineKit's media session events. These come through a new AppShell hook, `TabEventHooks.mediaSessionChanged` (Phase 3 commit 923f5fb).
- Covers every live tab in every space.
- A small card at the bottom of the sidebar shows the most recently started playing media, or a paused one if nothing plays.
  - It has the favicon, title and artist, play/pause, mute and go to tab (switching space if needed).
  - Close button (a round × at the card's top-right corner, shown while the pointer is over the card): stops the media, exits picture-in-picture and hides the card until the tab plays again. Right-click › Stop and Dismiss does the same.
  - A paused tab stays on the card until it closes or leaves the site.
  - The card's controls stay fully visible down to the 200 pt minimum sidebar width; the title and artist truncate first.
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

**Protected media (DRM) fallback** (`ProtectedMediaModel`, `ProtectedMediaButton`)
- Netflix, Disney+, Prime Video, Spotify Web and other DRM services can't play in Keystone. CEF is built with Widevine support, but Keystone ships without Google's decryption module (CDM) and without the Verified Media Path (VMP) signature that services require on macOS. Both need a Widevine licence agreement with Google. FairPlay, Safari's DRM, is WebKit-only. So the engine rejects `com.widevine.alpha` with `NotSupportedError`.
- When the active page needs DRM, a `play.slash` button named after a browser ("Safari") shows at the right of the URL bar. A click opens the page there; the Keystone tab stays as it is. Right-click lists every installed browser. If opening fails, a popover says so. The command "Open Page in Safari" does the same as a click and is enabled only on these pages.
- The button shows the browser's name only when the URL bar has room for it and a long domain (a sidebar of roughly 300 pt, depending on the shield count). In narrower sidebars, the default 240 pt included, it is the icon alone; the tooltip and accessibility label still name the browser. The shield's blocked count (Protection) keeps its own width, so only the address shrinks.
- Browsers offered, in order: Safari, Google Chrome, Microsoft Edge, Firefox, Brave, Arc. Only installed ones show, and the first is the button's action. With none installed, the button is hidden. The page is always opened with a named app, so it never comes back to Keystone when Keystone is the default browser.
- A page needs DRM when either holds:
  - It is `https` and on the built-in list (`knownDomains`, subdomains included): Netflix, Disney+, Prime Video, Hulu, Max, Peacock, Paramount+, Crunchyroll, Apple TV, Apple Music, Spotify (`open.spotify.com` only) and Tidal (`listen.tidal.com` and the root of `https://tidal.com/`, whether opened directly or reached by redirect), plus `/gp/video` on amazon.com, amazon.co.uk and amazon.de.
  - It called `navigator.requestMediaKeySystemAccess` for something other than `org.w3.clearkey`, was rejected, and had a `<video>` or `<audio>` element. A script added after the page loads (`watchScript`) wraps the call and reports through a console warning; the page still gets the original rejection. The flag lasts while the tab stays on that host.
- Limits of the runtime detection: it misses requests made before the page finishes loading (the next one, usually on play, is caught), players inside iframes, and media elements that aren't in the document or sit in a shadow root. Only the active tab gets the script, so a tab that reloads in the background isn't watched again until it goes to another URL or reloads while active.
- Playing DRM inside Keystone needs the Widevine licence, VMP signing in `make release`, and CDM loading in EngineKit.

## How to test

```sh
cd Packages/Media && swift test
scripts/check.sh
```

The tests cover:
- Registration, with no shortcut conflicts.
- Media from two tabs: the card picks the latest, Now Playing is published, media keys pause, mute works, and closing removes the entry.
- A paused entry stays, then leaves when the tab navigates elsewhere, and Now Playing clears.
- Auto PiP: switching away pops out, returning restores, and muted video, site exceptions and the global switch are all skipped.
- The corner the floating window goes to, from each quarter of the screen and from the exact middle.
- "Back to tab": the video's tab is shown from another space, and leaving it again pops the video out.
- Clicking the video title on the floating window ends picture-in-picture (as a user gesture) and shows its tab from another space.
- Local-site detection and the port label.
- Console error counting, clear site data, DevTools and hiding on remote pages.
- Protected media: the known-site list, the watch script (run in JavaScriptCore against a stub page), flagging and its end on another host or tab close, re-injection after a reload, the button showing and hiding, its icon-only form in a tight URL bar, the installed browsers and their order, opening and failing, and the command. No test opens a real browser.

Manual acceptance (real window):
1. Play a YouTube video and switch to another tab: the video pops out. Switch back: it returns.
   Pop it out again and click "Back to tab" on the floating window: its tab is shown and the video keeps playing. Click X instead: the current tab stays.
2. Play Spotify Web: the sidebar card appears and Control Center shows the track. Play/pause media keys pause and resume it.
3. Turn the developer toolbar on in Settings › Media › Developer, then open a local dev server (for example `python3 -m http.server 8000`, then http://localhost:8000): the toolbar shows `localhost:8000`. Errors logged in the console bump the count.
4. Drag the floating video window to the middle of the screen and release: it starts toward the nearest corner straight away (no visible pause) and slows into it without overshooting or stuttering. Fling it quickly toward a corner: it carries that speed into the corner. Grab it again mid-glide: it stays under the cursor, with no tug back toward the corner. With Reduce Motion on, a dropped window jumps straight to its corner. To check that the display link stops, put a temporary `print` in `step(_:)`: it stops printing once the window is in its corner.
5. Pop out a video, put another app in front and click X on the floating window once: it closes, the other app stays in front and typing goes to it, and Keystone's selected tab is unchanged. Repeat with "Back to tab": Keystone comes forward. With Keystone in front, X closes the window as before.
6. Pop out a video, put another app in front and click Minimize on the floating window once: it closes, the other app stays in front and typing goes to it, and Keystone's selected tab is unchanged. With Keystone in front, Minimize closes the window as before.
7. Play a YouTube video, hover over the card and click the round × at its top-right corner: the video pauses and the card disappears, and it stays gone after about 3 seconds. Go to the tab and press play: the card returns.
8. Play a video, switch to another tab so it pops out, then click the card's close button: the floating window closes, the video is paused and the card is gone. Right-click › Stop and Dismiss behaves the same.
9. With music in one tab and a video in another, close the card: only the current entry goes and the card shows the other tab's media. Close the last one: Control Center no longer shows Keystone's media.
10. Pop out a YouTube video and hover over the floating window: the video's title shows at top-left instead of `youtube.com`, and doesn't overlap "Back to tab" or X. Rest on the title for 5 seconds, then leave: it must not flicker or let the site name show through during either fade. Click the title once: picture-in-picture ends, the video keeps playing in its tab, and that tab is shown (also from another space, and with another app in front). Repeat after clicking the floating video itself and after dragging it to another corner: the title stays aligned and one click opens the tab.
11. Pop out a video: the floating window has rounded corners like the page card, with transparent corners and a shadow that follows the curve. Resize it and drag it to a corner: it stays rounded. Hover it: the title overlay is a rounded rectangle, not a pill.
12. Open a YouTube live stream with DVR, start playback and pop it out. Hover the floating window: ⟲10 shows left of play/pause and ⟳10 right of it, and they fade in and out with the controls. ⟲10 jumps back about 10 s; ⟳10 moves forward again and stops at the live edge. Pop out a regular (non-live) video: only Chromium's own 10 s buttons show, with no duplicates. Pop out a live stream with no seekable window: no seek buttons show. Resize the live window and snap it to each corner: the buttons stay centred either side of play/pause. Click a seek button with another app in front: Keystone doesn't come forward. Close the window: no seek panel is left on screen.
13. Open https://www.netflix.com/browse: a button with a slashed play icon shows at the right of the URL bar, with the name "Safari" once the sidebar is wide enough. In the narrowest sidebar the blocked count next to the shield stays whole. Hover it: the tooltip reads "Keystone can't play protected video or music (DRM) yet. Open this page in Safari to play it." Click it: Safari opens the page and the Keystone tab stays where it is. Right-click it: every installed browser is listed ("Open in Google Chrome" only if Chrome is installed), and each opens the page.
14. The button also shows on https://www.disneyplus.com, https://open.spotify.com, https://www.primevideo.com and https://www.amazon.com/gp/video/storefront. It doesn't show on https://www.spotify.com, https://www.amazon.com, https://www.youtube.com or https://en.wikipedia.org. Switch between a Netflix tab and a Wikipedia tab: it comes and goes with the tab.
15. On the Netflix tab, run "Open Page in Safari" from the command bar: Safari opens the page. On a Wikipedia tab the command is disabled or not offered.
16. On a page with a `<video>` that isn't on the list (for example a YouTube video), run this in the DevTools console: `navigator.requestMediaKeySystemAccess('com.widevine.alpha', [{initDataTypes: ['cenc'], videoCapabilities: [{contentType: 'video/webm; codecs="vp9"'}]}])`. It rejects with `NotSupportedError` and the button appears. Go to another site: it disappears. With the developer toolbar on and the same steps on a local page, the toolbar's error count doesn't count the detection message. (The unhandled rejection from typing the call in the console may count as an error of its own; add `.catch(() => {})` to rule it out.)

## Left for later / requests

Filed in `docs/requests/17-media.md`:
- Media session actions (next/previous/seek from media keys).
- A PiP state in `TabState`.

Other notes:
- Real DRM playback (Widevine) needs a licence agreement with Google (https://www.widevine.com/contact), VMP signing in `make release` and CDM loading in EngineKit. Until then, DRM pages get the "Safari" button.
- The dev toolbar floats over the page rather than pushing it down. Reserving space above the page would need an AppShell page-inset API.
- DevTools opens; there is no close or "toggle" because EngineKit has no API to close it.
