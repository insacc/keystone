#!/usr/bin/env bash
# Publishes a Keystone update: packages a notarized DMG (scripts/package.sh),
# signs it for Sparkle with the EdDSA key in the login keychain (account
# "keystone"), writes an appcast for it, and creates a GitHub release holding
# both. Installed copies read releases/latest/download/appcast.xml (Info.plist's
# SUFeedURL, Release only), so they pick the update up on their next check.
# Finally it tags the source commit with the release's tag. Steps: RELEASE.md.
#
#   scripts/release.sh                 package and publish
#   SKIP_PACKAGE=1 scripts/release.sh  publish the DMG named in dist/latest
#   RELEASES_REPO=owner/name           where to publish (default insacc/keystone-releases)
#
# The signing key was made with Sparkle's generate_keys --account keystone. Back
# it up: without it, installed copies cannot be updated.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO=${RELEASES_REPO:-insacc/keystone-releases}
SPARKLE_BIN=build/ReleaseData/SourcePackages/artifacts/sparkle/Sparkle/bin

# Without it, "Report a Bug" falls back to a GitHub page that needs an account.
grep -qE '^ +KEYSTONE_FEEDBACK_PROJECT: "?[A-Za-z0-9_-]+' project.yml \
  || { echo "error: set KEYSTONE_FEEDBACK_PROJECT (the Orbit project id) for Release in project.yml" >&2; exit 1; }

# Every release is a new version (MARKETING_VERSION in project.yml), built from
# a clean commit that is already on origin/main; the commit gets the release's tag.
SHIPPING=$(sed -nE 's/^ +MARKETING_VERSION: "?([0-9]+\.[0-9]+\.[0-9]+)"?$/\1/p' project.yml | head -1)
[[ -n "$SHIPPING" ]] || { echo "error: no MARKETING_VERSION in project.yml" >&2; exit 1; }
[[ -z "$(git status --porcelain --untracked-files=no)" ]] \
  || { echo "error: uncommitted changes; release from a clean checkout" >&2; exit 1; }
git fetch -q --tags origin main
git merge-base --is-ancestor HEAD origin/main \
  || { echo "error: HEAD is not on origin/main; merge and push it first" >&2; exit 1; }
[[ -z "$(git tag -l "v$SHIPPING-*")" ]] \
  || { echo "error: $SHIPPING already shipped ($(git tag -l "v$SHIPPING-*" | tr '\n' ' ')); bump MARKETING_VERSION (RELEASE.md)" >&2; exit 1; }

[[ "${SKIP_PACKAGE:-0}" == 1 ]] || scripts/package.sh
DMG=$(cat dist/latest)
[[ -f "$DMG" ]] || { echo "error: no DMG at $DMG" >&2; exit 1; }
NAME=$(basename "$DMG")
# Keystone-<version>-<build>.dmg
STEM=${NAME%.dmg}
BUILD=${STEM##*-}
VERSION=${STEM#Keystone-}
VERSION=${VERSION%-"$BUILD"}
TAG="v$VERSION-$BUILD"
[[ "$VERSION" == "$SHIPPING" ]] \
  || { echo "error: $NAME is not version $SHIPPING; package it again" >&2; exit 1; }
COMMIT=$(git rev-parse HEAD)

echo "==> Signing the update"
SIGNATURE=$("$SPARKLE_BIN/sign_update" --account keystone "$DMG")  # sparkle:edSignature="…" length="…"

APPCAST=$(mktemp -d -t keystone-release)/appcast.xml
trap 'rm -rf "$(dirname "$APPCAST")"' EXIT
cat > "$APPCAST" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Keystone</title>
    <item>
      <title>Keystone $VERSION ($BUILD)</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/$REPO/releases/download/$TAG/$NAME"
                 type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
EOF
xmllint --noout "$APPCAST"

echo "==> Publishing $TAG to $REPO"
gh release create "$TAG" "$DMG" "$APPCAST" --repo "$REPO" --latest \
  --title "Keystone $VERSION ($BUILD)" \
  --notes "Signed and notarized build for Apple silicon Macs (macOS 14+). Installed copies update themselves. Source: ${COMMIT:0:7} (tag $TAG)."

echo "==> Tagging ${COMMIT:0:7} as $TAG"
git tag -a "$TAG" -m "Keystone $VERSION ($BUILD)" "$COMMIT"
git push -q origin "refs/tags/$TAG"
echo "==> https://github.com/$REPO/releases/tag/$TAG"
