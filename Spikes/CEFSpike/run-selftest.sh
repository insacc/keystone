#!/usr/bin/env bash
# Runs the spike's automated self-test with a hard time limit and prints the
# SPIKE: result lines. Extra arguments go to the app (e.g. --tabs-only).
#   Spikes/CEFSpike/run-selftest.sh [--tabs-only] [--with-chrome-window] [--slow-tabs]
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="$ROOT/build/DerivedData/Build/Products/Debug/CEFSpike.app/Contents/MacOS/CEFSpike"
LOG="${SPIKE_LOG:-$(mktemp -t cefspike).log}"
LIMIT="${SPIKE_TIMEOUT:-300}"

"$APP" --selftest "$@" >"$LOG" 2>&1 &
pid=$!
for _ in $(seq 1 "$LIMIT"); do
  kill -0 "$pid" 2>/dev/null || break
  sleep 1
done
if kill -0 "$pid" 2>/dev/null; then
  echo "SPIKE:timeout after ${LIMIT}s, killing"
  kill "$pid"
fi
wait "$pid"
code=$?
grep -E '^SPIKE:' "$LOG"
echo "SPIKE:exit $code (full log: $LOG)"
