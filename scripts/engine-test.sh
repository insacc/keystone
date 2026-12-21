#!/usr/bin/env bash
# Builds EngineKitDemo and runs its --integration-test against the bundled
# fixture page (real Chromium, no network). Exits with the test's status.
# Expects Keystone.xcodeproj to exist (make project).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
DERIVED=build/DerivedData
APP="$DERIVED/Build/Products/Debug/EngineKitDemo.app"
LOG="$DERIVED/engine-test.log"
TIMEOUT=180

xcodebuild -project Keystone.xcodeproj -scheme EngineKitDemo -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" -quiet build

mkdir -p "$(dirname "$LOG")"
# --test-type: Chromium (chrome/browser/shutdown_watchdog_mac.cc) otherwise kills the
# browser process with exit 2 when teardown takes over 10 s, which happens on a
# loaded machine. Chromium skips that watchdog for test runs; real hangs are still
# caught by TIMEOUT below.
"$APP/Contents/MacOS/EngineKitDemo" --integration-test --test-type >"$LOG" 2>&1 &
pid=$!
# macOS has no `timeout`; poll instead.
for ((i = 0; i < TIMEOUT; i++)); do
  kill -0 "$pid" 2>/dev/null || break
  sleep 1
done
if kill -0 "$pid" 2>/dev/null; then
  kill "$pid" 2>/dev/null || true
  grep 'integration:' "$LOG" || true
  echo "error: EngineKit integration test timed out after ${TIMEOUT}s (log: $LOG)" >&2
  exit 1
fi
status=0
wait "$pid" || status=$?
grep 'integration:' "$LOG" || true
if [[ $status -ne 0 ]]; then
  echo "error: EngineKit integration test failed (exit $status, log: $LOG)" >&2
  exit 1
fi
