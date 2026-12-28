# Media

Feature module for picture in picture, media controls, a developer toolbar
for local sites and a fallback for protected (DRM) media.

## What it does

- **Automatic picture in picture.** Leaving a tab whose video plays with sound
  (for another tab or another app) pops the video out. Coming back puts it
  back. Muted videos are skipped, and so are sites on the exception list.
- **Floating video window.** After a drag or resize it springs to the nearest
  screen corner. Its corners are rounded, Chromium's site label is covered,
  and the video's name is shown instead. Clicking the name, or "Back to tab",
  shows the video's tab, switching space if needed.
- **Sidebar media card.** A card at the bottom of the sidebar shows the media
  playing in any tab of any space: title, artist, play/pause, mute and go to
  tab. Its close button (or right-click › Stop and Dismiss) stops the media
  and hides the card until the tab plays again. Silent videos without a media
  session, such as muted looping page backgrounds, don't show the card.
- **Now Playing and media keys.** macOS Now Playing shows the title, artist,
  artwork and state. Media keys and Control Center handle play, pause and
  toggle. Next and previous are disabled for now.
- **Developer toolbar.** Off by default. When on, pages on localhost,
  `*.localhost`, 127.0.0.1, ::1, 0.0.0.0 or `*.local` get a slim toolbar with
  the host and port, hard reload, clear site data, DevTools and the console
  error count since the last navigation.
- **Protected media fallback.** Keystone can't play DRM media (Netflix, Spotify
  Web). On pages that need it, a URL bar button opens the page in Safari, or in
  another installed browser from its right-click menu.

## Main types

- `MediaFeature`: the `KeystoneFeature` (id `media`). It registers:
  - commands `media.pictureInPicture` ("Picture in Picture", View menu, no
    shortcut), `media.autoPiPSite` ("Turn Off Auto Picture in Picture for
    This Site", toggles), `media.playPause` ("Play / Pause Media") and
    `media.openInSafari` ("Open Page in Safari", DRM pages only);
  - the URL bar accessory `media.protectedMedia` (trailing);
  - the sidebar section `media.card` (bottom);
  - the settings pane `media` ("Media": the auto PiP switch, the exception
    list and the developer toolbar switch);
  - the `TabEventHooks` `mediaSessionChanged`, `consoleMessage`, `tabClosed`
    and `activationRequested`.
- `MediaCenter`: media across every live tab, built from tab state and media
  session events. Drives the card and Now Playing.
- `AutoPictureInPicture`: pops videos out and back in, and keeps the switch
  and exceptions (settings `media.autoPiP`, `media.autoPiPExceptions`).
- `NowPlayingBridge` and `SystemNowPlaying`: publish to `MPNowPlayingInfoCenter`
  and handle `MPRemoteCommandCenter` commands.
- `PictureInPictureCorners`, `PictureInPictureShape`, `PictureInPictureTitleMask`,
  `PictureInPictureTitle`, `PictureInPictureLiveSeek`: corner snapping, rounded
  corners, the band over Chromium's label, the video title panel and the
  10-second seek buttons for live video. They find Chromium's window by
  its class name, so recheck them when `cef.version` changes.
- `DevToolbarModel` and `DevToolbarView`: the developer toolbar, shown through
  `OverlayHost` (setting `media.devToolbar`).
- `ProtectedMediaModel` and `ProtectedMediaButton`: spot pages that need DRM (a
  site list, or a rejected key system request) and open them in another browser.
- `MediaCard`, `MediaSettingsView`: the SwiftUI views.

## Dependencies

- May import BrowserCore, EngineKit (public protocols only), AppShell and
  DesignSystem, plus Apple frameworks (AppKit, SwiftUI, MediaPlayer).
- Must not import any other feature module, or `EngineKitCEF`.
- Floating UI (toolbar, title panel, mask) is native child panels, never
  views over the page.

## Tests

```sh
cd Packages/Media && swift test
```

The tests use `FakeEngine`. They cover registration, the card and Now Playing
across tabs, paused and dismissed entries, artwork off the main thread, auto
PiP on tab and app switches, the corner a dropped window goes to, "Back to
tab", the floating title, local-site detection, and console error counting
and clear site data, and the protected media detection, button and command.

## More

- [Phase 17: Picture-in-picture, media, developer mode](../../docs/phases/17-media.md)
- [Requests from Phase 17](../../docs/requests/17-media.md)
- [Architecture](../../docs/ARCHITECTURE.md)
