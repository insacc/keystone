#!/bin/zsh
# Visual review that never shows on screen: launches Keystone on a fresh scratch
# profile with made-up data, lets it step through its screens
# (App/Sources/UITour.swift) and captures only Keystone's windows at each step.
#
#   scripts/ui-tour.sh [output-folder]     # default: build/ui-tour
#
#   KEYSTONE_UI_TOUR_STEPS=sidebar,note    only these steps (names in UITour.swift)
#   KEYSTONE_UI_TOUR_DATA=<folder>         keep the profile there between runs
#                                          (a second run starts as a relaunch)
#   KEYSTONE_UI_TOUR_SHOW=1                show the windows on screen (debugging only)
#
# Build first (`make build`). By default the tour is hidden: every Keystone window
# sits under the desktop picture, where it is still drawn and captured but nobody
# sees it; it ignores the mouse, there is no Dock icon or menu bar, and Keystone
# never activates, so it does not disturb whoever is using the Mac. Several tours
# can run at once if each has its own output folder.
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/DerivedData/Build/Products/Debug/Keystone.app
OUT=${1:-build/ui-tour}
KEEP_DATA=${KEYSTONE_UI_TOUR_DATA:-}
DATA=${KEEP_DATA:-$(mktemp -d -t keystone-ui-tour)}
mkdir -p "$DATA"
if [[ -f "$OUT/tour.pid" ]] && kill -0 "$(<"$OUT/tour.pid")" 2>/dev/null; then
    echo "another tour is writing to $OUT; pass a different output folder" >&2
    [[ -z "$KEEP_DATA" ]] && rm -rf "$DATA"
    exit 1
fi
rm -rf "$OUT"
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
HIDDEN=1
[[ "${KEYSTONE_UI_TOUR_SHOW:-}" == 1 ]] && HIDDEN=

# Only the automated policy probes need silent playback.
audioArgs=()
[[ -n "${KEYSTONE_POLICY_PROBE:-}" ]] && audioArgs=(--mute-audio)

# The tour never comes to the front, so its windows are covered: by the desktop
# picture in hidden mode, by other windows in show mode. Chromium stops drawing pages
# in covered windows; --disable-backgrounding-occluded-windows keeps it drawing, or
# the page area would be blank in captures.
#
# ApplePersistenceIgnoreState skips macOS's "reopen windows?" alert, which appears
# after an earlier copy was killed and blocks launch until someone answers it.
KEYSTONE_DATA_DIR="$DATA" KEYSTONE_UI_TOUR="$OUT" KEYSTONE_UI_TOUR_HIDDEN="$HIDDEN" "$APP/Contents/MacOS/Keystone" \
    -ApplePersistenceIgnoreState YES \
    "${audioArgs[@]}" --disable-backgrounding-occluded-windows >"$OUT/app.log" 2>&1 &
PID=$!
echo $PID > "$OUT/tour.pid"
trap 'rm -f "$OUT/tour.pid"' EXIT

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
    if [[ -s "$OUT/hidden-violations.txt" ]]; then
        echo "tour windows left hidden mode (see $OUT/hidden-violations.txt)" >&2
        [[ -z "$KEEP_DATA" ]] && rm -rf "$DATA"
        exit 1
    fi
    echo "tour finished: $OUT"
else
    kill $PID 2>/dev/null || true
    echo "tour did not finish (see $OUT/app.log)" >&2
    [[ -z "$KEEP_DATA" ]] && rm -rf "$DATA"
    exit 1
fi
[[ -z "$KEEP_DATA" ]] && rm -rf "$DATA"
exit 0
