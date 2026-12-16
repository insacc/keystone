#!/usr/bin/env bash
# Build the pinned CEF version from source with H.264 and AAC, which the official
# builds leave out. YouTube live streams need it (docs/ENGINE_SPIKE.md).
#
#   bash scripts/codecs.sh <work-folder>
#
# Takes several hours and about 150 GB in <work-folder>, which must be outside
# this repository and have no spaces in its path. Needs full Xcode. Running it
# again with the same folder continues from what is already there.
#
# It installs nothing: it ends by printing the scripts/fetch-cef.sh command that
# does. Check the H.264/AAC patent licensing before distributing an app made with it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
log() { printf '\033[1m==> %s\033[0m\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

[[ $# -eq 1 ]] || die "usage: bash scripts/codecs.sh <work-folder>"
[[ "$(uname -m)" == "arm64" ]] || die "Keystone builds on Apple silicon only"
for tool in curl git python3 xcodebuild; do
  command -v "$tool" >/dev/null || die "$tool not found"
done

mkdir -p "$1"
WORK="$(cd "$1" && pwd)"
[[ "$WORK" != *[[:space:]]* ]] || die "the work folder's path must not contain spaces: $WORK"
[[ "$WORK/" != "$ROOT/"* ]] || die "the work folder must be outside the repository"

# <cef>+g<commit>+chromium-<major>.<minor>.<build>.<patch>; CEF's branch is <build>.
VERSION="$(tr -d '[:space:]' < "$ROOT/cef.version")"
[[ "$VERSION" =~ \+g([0-9a-f]+)\+chromium-[0-9]+\.[0-9]+\.([0-9]+)\.[0-9]+$ ]] \
  || die "cannot read the commit and branch from cef.version: $VERSION"
SHORT_COMMIT="${BASH_REMATCH[1]}"
BRANCH="${BASH_REMATCH[2]}"

# The installed distribution of the same version records the full commit.
HEADER="$ROOT/Vendor/cef/current/include/cef_version.h"
[[ -f "$HEADER" ]] || die "run scripts/fetch-cef.sh first"
COMMIT="$(sed -n 's/^#define CEF_COMMIT_HASH "\([0-9a-f]*\)"$/\1/p' "$HEADER")"
[[ -n "$COMMIT" && "$COMMIT" == "$SHORT_COMMIT"* ]] \
  || die "Vendor/cef/current does not match cef.version; run scripts/fetch-cef.sh"

log "Building CEF $VERSION with H.264/AAC in $WORK"
mkdir -p "$WORK/automate"
curl -fsSL --retry 3 \
  "https://raw.githubusercontent.com/chromiumembedded/cef/$COMMIT/tools/automate/automate-git.py" \
  -o "$WORK/automate/automate-git.py"

export CEF_ENABLE_ARM64=1
export CEF_ARCHIVE_FORMAT=tar.bz2
export GN_DEFINES="is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome"
# --force-build: without it, a run after a failed build finds no source changes and skips building.
python3 "$WORK/automate/automate-git.py" \
  --download-dir="$WORK" --branch="$BRANCH" --checkout="$COMMIT" \
  --arm64-build --no-debug-build --force-build --no-chromium-history --with-pgo-profiles

ARCHIVE="$WORK/chromium/src/cef/binary_distrib/cef_binary_${VERSION}_macosarm64.tar.bz2"
[[ -f "$ARCHIVE" ]] || die "the build finished without $ARCHIVE"

log "Built $ARCHIVE"
echo "Install it in this worktree, then rebuild the app:"
echo "  KEYSTONE_CEF_ARCHIVE=$ARCHIVE scripts/fetch-cef.sh && make build"
