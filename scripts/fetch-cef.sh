#!/usr/bin/env bash
# Fetch the pinned CEF binary distribution and build libcef_dll_wrapper.
#
#   scripts/fetch-cef.sh            # fetch (or reuse) and build
#   scripts/fetch-cef.sh --force    # re-extract and rebuild even if present
#
# The version comes from cef.version. The archive is looked up in the official
# CEF builds index, its SHA1 is checked against the index, and it is cached in
# $KEYSTONE_CEF_CACHE (default ~/Library/Caches/Keystone/cef) so additional git
# worktrees do not download it again.
#
# KEYSTONE_CEF_ARCHIVE=<file> installs a locally built archive of the same
# version instead (scripts/codecs.sh makes one with H.264/AAC). It stays until
# --force is used without that variable.
#
# Result:
#   Vendor/cef/<distribution>/                      unpacked distribution
#   Vendor/cef/current -> <distribution>            stable path for the build
#   Vendor/cef/current/build/libcef_dll_wrapper/libcef_dll_wrapper.a
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLATFORM="macosarm64"
TYPE="standard"
CDN="https://cef-builds.spotifycdn.com"
CACHE="${KEYSTONE_CEF_CACHE:-$HOME/Library/Caches/Keystone/cef}"
VENDOR="$ROOT/Vendor/cef"
LOCAL_ARCHIVE="${KEYSTONE_CEF_ARCHIVE:-}"
FORCE=0
[[ "${1:-}" == "--force" || -n "$LOCAL_ARCHIVE" ]] && FORCE=1

log() { printf '\033[1m==> %s\033[0m\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

for tool in curl shasum tar cmake python3; do
  command -v "$tool" >/dev/null || die "$tool not found (brew install cmake ninja)"
done
[[ "$(uname -m)" == "arm64" ]] || die "Keystone builds on Apple silicon only"
[[ -z "$LOCAL_ARCHIVE" || -f "$LOCAL_ARCHIVE" ]] || die "no archive at $LOCAL_ARCHIVE"

VERSION="$(tr -d '[:space:]' < "$ROOT/cef.version")"
[[ -n "$VERSION" ]] || die "cef.version is empty"
DIST="cef_binary_${VERSION}_${PLATFORM}"
DIST_DIR="$VENDOR/$DIST"
WRAPPER="$DIST_DIR/build/libcef_dll_wrapper/libcef_dll_wrapper.a"

mkdir -p "$CACHE" "$VENDOR"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Unpacks an archive of the pinned version, replacing the installed one only once it checks out.
extract() {
  log "Extracting into Vendor/cef"
  mkdir -p "$TMP/extract"
  tar -xf "$1" -C "$TMP/extract"
  [[ -d "$TMP/extract/$DIST" ]] || die "archive did not contain $DIST/"
  rm -rf "$DIST_DIR"
  mv "$TMP/extract/$DIST" "$DIST_DIR"
  printf '%s\n' "$1" > "$DIST_DIR/.keystone-extracted"
}

if [[ -n "$LOCAL_ARCHIVE" ]]; then
  log "Using local build $LOCAL_ARCHIVE"
  extract "$LOCAL_ARCHIVE"
elif [[ $FORCE -eq 1 || ! -f "$DIST_DIR/.keystone-extracted" ]]; then
  log "Looking up CEF $VERSION ($PLATFORM, $TYPE) in the builds index"
  curl -fsSL --retry 3 "$CDN/index.json" -o "$TMP/index.json"

  # Prints "<file name> <sha1>" for the pinned version, or exits non-zero.
  read -r FILE SHA1 < <(python3 -I - "$TMP/index.json" "$VERSION" "$PLATFORM" "$TYPE" <<'PY'
import json, sys
index_path, version, platform, kind = sys.argv[1:5]
with open(index_path) as f:
    index = json.load(f)
for entry in index.get(platform, {}).get("versions", []):
    if entry.get("cef_version") != version:
        continue
    for item in entry.get("files", []):
        if item.get("type") == kind:
            print(item["name"], item["sha1"])
            sys.exit(0)
sys.exit(1)
PY
  ) || die "CEF $VERSION ($PLATFORM/$TYPE) is not in the builds index; check cef.version"

  ARCHIVE="$CACHE/$FILE"
  if [[ -f "$ARCHIVE" ]] && [[ "$(shasum -a 1 "$ARCHIVE" | cut -d' ' -f1)" == "$SHA1" ]]; then
    log "Using cached $FILE"
  else
    log "Downloading $FILE"
    curl -fL --retry 3 --progress-bar "$CDN/${FILE//+/%2B}" -o "$TMP/$FILE"
    ACTUAL="$(shasum -a 1 "$TMP/$FILE" | cut -d' ' -f1)"
    [[ "$ACTUAL" == "$SHA1" ]] || die "SHA1 mismatch for $FILE: expected $SHA1, got $ACTUAL"
    mv "$TMP/$FILE" "$ARCHIVE"
  fi
  log "SHA1 verified ($SHA1)"

  extract "$ARCHIVE"
else
  ORIGIN="$(cat "$DIST_DIR/.keystone-extracted")"  # empty in folders unpacked by older versions
  log "CEF $VERSION already extracted${ORIGIN:+ from $ORIGIN}"
fi

ln -sfn "$DIST" "$VENDOR/current"

if [[ $FORCE -eq 1 || ! -f "$WRAPPER" ]]; then
  log "Building libcef_dll_wrapper (Release)"
  GENERATOR=()
  command -v ninja >/dev/null && GENERATOR=(-G Ninja)
  cmake -S "$DIST_DIR" -B "$DIST_DIR/build" "${GENERATOR[@]}" \
    -DPROJECT_ARCH=arm64 \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 >"$DIST_DIR/build-configure.log" 2>&1 \
    || { tail -40 "$DIST_DIR/build-configure.log"; die "cmake configure failed"; }
  cmake --build "$DIST_DIR/build" --target libcef_dll_wrapper --config Release \
    || die "libcef_dll_wrapper build failed"
fi

[[ -f "$WRAPPER" ]] || die "expected $WRAPPER after build"
[[ -d "$DIST_DIR/Release/Chromium Embedded Framework.framework" ]] \
  || die "Chromium Embedded Framework.framework missing from $DIST"

log "CEF ready: Vendor/cef/current -> $DIST"
