# Claude DevTools: let Claude Code control Keystone

The task asked for the Claude Chrome extension to control Keystone. It can't:
Keystone's tabs are Alloy-style CEF browsers, which Chromium's extension
`tabs`/`debugger` APIs don't see, so the extension connects and then fails at
its first tool call. Instead, Keystone opens Chromium's DevTools protocol port
on request, and Claude Code drives it through Google's Chrome DevTools MCP
server (option B of the spec). The user guide is [docs/claude-code.md](../claude-code.md).

## What was built (Packages/Protection, App/Sources/main.swift)

- **`RemoteControlSettings` / `RemoteControlStore`** (`RemoteControl.swift`):
  on/off and port, saved as `<data directory>/RemoteControl.json`. Off by
  default; port `9222`, editable within 1024–65535. An unreadable file is off.
  It also builds the copyable `claude mcp add …` command and the
  `mcpServers` JSON.
- **`main.swift`** reads the store before the engine starts and passes
  `launchPort` as `EngineConfig.remoteDebuggingPort`. That field already
  existed (Phase 2), so **no EngineKit API change and no request**. Chromium
  binds the DevTools HTTP server to `127.0.0.1` (its default when
  `--remote-debugging-address` is not set, which Keystone never sets).
- **Settings › Remote Control** (`RemoteControlSettingsView`, order 27, next to
  Extensions): a warning, the switch (turning it on asks for confirmation),
  the port, the current status ("On: listening on …" / "Off"), a restart
  note when the saved settings differ from what Chromium is running, and
  both setup snippets with Copy buttons.
- **URL bar badge** (`RemoteControlBadge`, trailing accessory
  `protection.remoteControl`): an orange radio-waves icon whenever this run has
  the port open. Clicking it opens the pane.
- **Command** "Remote Control…" (command bar; keywords claude, devtools, mcp).
- **Claude extension hint:** when an installed extension is Claude (Web Store
  id `fcoeoabgfenejglbffodgkkbkcdhcgfn`, or "Claude" in its name), Settings ›
  Extensions shows a note with a button to the Remote Control pane.
- Lives in Protection because Protection already owns extensions and site
  security, and `main.swift` already reads its `ExtensionLibrary` before
  launch. A separate module would have needed a `project.yml` change.

## How to test

- `swift test` in `Packages/Protection` (`RemoteControlTests`: storage,
  defaults, port validation, snippets, extension matching, controller restart
  state, feature registration). `scripts/check.sh` for everything.
- Manual, with a scratch profile:
  1. `KEYSTONE_DATA_DIR=/tmp/ks-remote make run`.
  2. Settings › Remote Control: turn on, confirm. The pane says to restart.
  3. Quit, run again. The orange badge shows in the URL bar; the pane says
     "On: listening on http://127.0.0.1:9222".
  4. `curl http://127.0.0.1:9222/json/version` returns Keystone's Chromium
     version; `curl http://<this Mac's LAN IP>:9222/json/version` is refused.
  5. Run the copied `claude mcp add …` command, start Claude Code, `/mcp`
     shows `keystone` connected. Ask it to navigate, click, type and take a
     screenshot in the current tab.
  6. Install the Claude extension (Settings › Extensions); the hint appears.
  7. Turn remote control off, restart: no badge, `curl` is refused.

## Left to do / untested

- Steps 3–7 above were not run in this session: they need the app on screen
  and a real Claude Code session.
- **New tabs from Claude** (`new_page` → `Target.createTarget`) are untested.
  CEF may open a bare Chromium window that Keystone doesn't manage, or
  refuse. Navigating and working in tabs Keystone already has open is the
  supported path. Making created targets become Keystone tabs would need an
  EngineKit hook (a delegate for browsers created outside Keystone), which
  belongs in a request if wanted.
- If the port is already taken at launch, Chromium logs it and carries on;
  the badge still shows, because Keystone can't tell. A check that reads
  `<root cache>/DevToolsActivePort` after start would fix that.
