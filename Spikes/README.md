# Spikes

Throwaway experiments kept for reference. Nothing here ships in Keystone, and
the app does not depend on it.

## CEFSpike

The Phase 1 engine spike: a small native Swift app that hosts Chromium
through CEF, to decide whether CEF could be Keystone's engine. It tried
several browsers as child views in one window, isolated profiles, DevTools,
downloads, permissions, popups, extensions and memory with 20 tabs. The
answer was yes; EngineKit (`Packages/EngineKit`) is the production version of
what it proved.

The findings, and the gaps that later phases closed, are in
[docs/ENGINE_SPIKE.md](../docs/ENGINE_SPIKE.md).

```sh
make spike            # build and open the spike window
make spike-selftest   # automated probes; prints SPIKE: result lines (about 2.5 minutes)
```

Both need the CEF distribution first (`scripts/fetch-cef.sh`).
