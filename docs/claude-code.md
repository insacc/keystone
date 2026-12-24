# Let Claude control Keystone

Claude Code can open pages, read them, click, type and take screenshots in
Keystone. It does this through the Chrome DevTools protocol and Google's
[Chrome DevTools MCP server](https://github.com/ChromeDevTools/chrome-devtools-mcp).

The **Claude** Chrome extension doesn't work in Keystone. It can be installed,
but Keystone's tabs are invisible to Chromium's extension APIs, so its first
action fails. If Keystone finds the extension installed, Settings › Extensions
shows a hint that points here.

## Before you turn it on

The DevTools protocol has **no authentication**. While remote control is on,
any app on your Mac can read and control every page you're signed in to,
without asking. So Keystone:

- keeps it off until you turn it on;
- listens on `127.0.0.1` only, so other computers can't reach it;
- shows an orange badge in the URL bar for as long as it's on.

Turn it on when you need it, and off afterwards.

## Set up

1. **Settings › Remote Control** (or "Remote Control…" in the command bar).
   Turn on **Allow Claude Code to control Keystone** and confirm.
2. **Quit and reopen Keystone.** Chromium only opens the port while it starts.
   The badge appears in the URL bar.
3. **Add Keystone to Claude Code, once.** Copy the command from the same pane
   and run it in Terminal. Node.js is required.

   ```sh
   claude mcp add keystone -- npx chrome-devtools-mcp@latest --browser-url=http://127.0.0.1:9222
   ```

   For other MCP clients, or a project's `.mcp.json`, the pane also has the
   JSON form:

   ```json
   {
     "mcpServers": {
       "keystone": {
         "command": "npx",
         "args": ["chrome-devtools-mcp@latest", "--browser-url=http://127.0.0.1:9222"]
       }
     }
   }
   ```

4. In Claude Code, run `/mcp` to check that `keystone` is connected, then ask
   it to do something in the browser, for example "open news.ycombinator.com
   in Keystone and summarise the top story".

Keystone never edits Claude Code's configuration itself.

## Port

The port is `9222` by default. Change it in the pane if something else uses
9222 (any port from 1024 to 65535). The copyable commands follow the port you
choose, and the change applies after a restart. If the port is taken when
Keystone starts, Chromium can't open it and Claude Code won't connect.

## Turning it off

Turn the switch off and restart Keystone. The badge disappears once the port
is closed. You can leave the MCP server in Claude Code; it reports that it
can't connect until you turn remote control back on.

## Troubleshooting

- **Claude Code can't connect.** Check that the badge is showing, then open
  `http://127.0.0.1:9222/json/version` in another browser: it should show
  Keystone's Chromium version.
- **Claude works on a different tab than you expect.** It sees every page
  Keystone has loaded, in every window and space, not just the one in front.
  Ask it to list pages first, then pick one.
