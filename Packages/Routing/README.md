# Routing

Air Traffic Control: rules that send links to a chosen space or to a Quick Window. It is a feature module.

## What it does

- Keeps an ordered list of rules. Each rule has a match type, a pattern, a target space, where to open
  (a tab or a Quick Window) and an enabled flag.
- Match types:
  - **Domain is**: the host is the pattern or one of its subdomains, ignoring `www.`. A pasted URL counts as
    its domain, so `figma.com` matches `www.figma.com` but not `notfigma.com`.
  - **URL contains**: case-insensitive.
  - **URL matches regex**: case-insensitive. An invalid expression never matches, and the editor refuses it.
- The first enabled rule, in order, whose space still exists wins.
- Links from other apps: a matching rule opens the link as a tab in that rule's space, or in a Quick Window.
  With no match, the link falls through to Settings → Links.
- Links clicked inside Keystone (opt-in, off by default): a new-tab link whose rule targets a different space
  opens there. Links whose rule targets the opener's own space open as usual.
- "Always Open Current Site in <Space>" creates a domain rule for the active tab's host, or retargets the
  existing rule for that host.

## Main types

- `RoutingFeature` (`id = "routing"`): the `KeystoneFeature`. It registers:
  - an external-link route `"air-traffic-control"` at order 10 in `registry.externalLinks`, ahead of the
    Quick Window default at order 1000;
  - the AppShell hook `TabEventHooks.newTab`, for in-app routing;
  - the settings pane "Air Traffic Control" (`id "routing"`, icon `airplane`): the rule list with drag to
    reorder, enable, edit and delete; an add/edit sheet; a "Test a URL" field; and the in-app toggle;
  - one command per space, `routing.always.<space id>`, titled "Always Open Current Site in <Space>". No
    shortcut. The commands are kept in step as spaces are added or removed.
- `RouteRule` (internal): one rule, stored as the JSON payload of a BrowserCore `routing_rules` row. The row's
  sort key is the rule's order.
- `RuleMatcher` (internal): picks the first matching rule.
- `RoutingController` (internal): loads and observes the rules, answers routing questions, and edits rules.

The in-app setting is stored under the settings key `routing.inApp`.

## Dependencies

- May depend on BrowserCore, EngineKit (public protocols only), AppShell (registries) and DesignSystem.
- Never depends on another feature module. It reaches the Quick Window only through AppShell's
  `ExternalLinkRouter`.
- No third-party dependencies of its own (GRDB comes in through BrowserCore).

## Tests

```sh
cd Packages/Routing && swift test
```

The tests cover registration, rule storage, matching by domain, substring and regex, first-match ordering,
external links routed by rules with their order persisted, and in-app routing being opt-in.

## More

- [Phase 16: Air Traffic Control](../../docs/phases/16-air-traffic-control.md)
- [Phase 11: Quick Window](../../docs/phases/11-quick-window.md) (the external-link router)
- [Architecture](../../docs/ARCHITECTURE.md)
