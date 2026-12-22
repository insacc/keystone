# Phase 16: Air Traffic Control

## What was built

**Rules** (`RouteRule`, the JSON payload of a `routing_rules` row; the row's
sort key is the order). Each rule has:
- a match type:
  - **domain**: the host is the pattern or one of its subdomains, ignoring
    `www.`. A pasted URL counts as its domain, so `figma.com` matches
    `www.figma.com` and `embed.figma.com`, but not `notfigma.com`.
  - **URL contains**: case-insensitive.
  - **regex**: case-insensitive. An invalid expression never matches, and
    the editor refuses it.
- a pattern;
- a target space;
- where to open: a tab, or a Quick Window;
- an enabled flag.

`RuleMatcher.firstMatch` returns the first enabled rule, in order, whose
space still exists.

**Routing hook.** `RoutingController` registers rule "air-traffic-control"
at order 10 in Phase 11's `registry.externalLinks`, ahead of Quick Window's
setting at order 1000.
- A link from another app that matches a rule opens in that rule's space:
  Keystone switches to the space and opens a new Today tab there.
- A rule set to Quick Window opens the link in a Quick Window. (Saved rules
  store this choice as `littleArc`, its earlier name.)
- No match falls through to Settings → Links.

**In-app routing** (Settings, off by default): "Also route links clicked
inside other spaces".
- It uses the new AppShell hook `TabEventHooks.newTab`, which sees each
  page's new-tab requests (`target=_blank`, ⌘-click).
- A matching rule for a *different* space opens the link there.
- Links whose rule targets the opener's own space open as usual.

**Settings → Air Traffic Control:**
- the rules list, with drag to reorder, an enabled checkbox, edit and
  delete;
- an add/edit sheet with match type, pattern, open in, space and enabled;
- a "Test a URL" field that shows which rule matches, or that none does;
- the in-app toggle.

**Commands:** "Always Open Current Site in <Space>", one per space, from
the command bar. It creates a domain rule for the active tab's host, or
retargets an existing rule for that host.

AppShell support (Phase 3 commit): `TabEventHooks.newTab`.

## How to test

```sh
cd Packages/Routing && swift test     # matching, ordering, router fallback, in-app opt-in
scripts/check.sh
```

Manual (acceptance):

1. Make Keystone the default browser (Settings → General).
2. With a "Work" space, open a figma.com tab and run "Always Open Current
   Site in Work" from the command bar. Alternatively, add the rule in
   Settings → Air Traffic Control.
3. Click a figma.com link in Slack: Keystone opens it as a tab in Work.
4. Type a URL into "Test a URL" to see which rule matches; drag rules to
   change precedence.

## What is left

- A rule set to Quick Window opens it in a Quick Window without its space (⌘O
  in a Quick Window moves the page to the current space). Choosing the space
  would need `ExternalLinkDestination.quickWindow` to carry one.
- The app-to-space acceptance check needs real Slack and default-browser
  setup, which has not been done here.
