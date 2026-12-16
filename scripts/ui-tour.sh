#!/bin/zsh
# Visual review without touching the screen's focus: launches Keystone on a fresh
# scratch profile with made-up data, lets it step through its screens
# (App/Sources/UITour.swift) and captures only Keystone's windows at each step.
#
#   scripts/ui-tour.sh [output-folder]     # default: build/ui-tour
#
#   KEYSTONE_UI_TOUR_STEPS=sidebar,note    only these steps (names in UITour.swift)
#   KEYSTONE_UI_TOUR_DATA=<folder>         keep the profile there between runs
#                                          (a second run starts as a relaunch)
#
# Build first (`make build`). Keystone never activates itself during the tour,
# so keyboard focus stays where it is; its window does appear on screen.
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/DerivedData/Build/Products/Debug/Keystone.app
OUT=${1:-build/ui-tour}
KEEP_DATA=${KEYSTONE_UI_TOUR_DATA:-}
DATA=${KEEP_DATA:-$(mktemp -d -t keystone-ui-tour)}
mkdir -p "$DATA"
rm -rf "$OUT"
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)

# The tour never comes to the front, so other windows can cover it. Chromium stops
# drawing pages in covered windows, which would leave the page area blank in captures.
#
# ApplePersistenceIgnoreState skips macOS's "reopen windows?" alert, which appears
# after an earlier copy was killed and blocks launch until someone answers it.
KEYSTONE_DATA_DIR="$DATA" KEYSTONE_UI_TOUR="$OUT" "$APP/Contents/MacOS/Keystone" \
    -ApplePersistenceIgnoreState YES \
    --disable-backgrounding-occluded-windows >"$OUT/app.log" 2>&1 &
PID=$!

deadline=$((SECONDS + 300))
while kill -0 $PID 2>/dev/null && [[ ! -f "$OUT/finished" ]] && (( SECONDS < deadline )); do
    for ready in "$OUT"/*.ready(N); do
        step=${ready:t:r}
        [[ -f "$OUT/$step.done" ]] && continue
        for id in $(<"$ready"); do
            screencapture -o -x -l "$id" "$OUT/$step-$id.png" || true
        done
        touch "$OUT/$step.done"
        echo "captured $step"
    done
    sleep 0.3
done

if [[ -f "$OUT/finished" ]]; then
    wait $PID 2>/dev/null || true
    echo "tour finished: $OUT"
else
    kill $PID 2>/dev/null || true
    echo "tour did not finish (see $OUT/app.log)" >&2
    [[ -z "$KEEP_DATA" ]] && rm -rf "$DATA"
    exit 1
fi
[[ -z "$KEEP_DATA" ]] && rm -rf "$DATA"
exit 0
