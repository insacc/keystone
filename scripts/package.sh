#!/usr/bin/env bash
# Builds a Keystone you can hand to another Mac: Release (Apple silicon), signed
# with a Developer ID under the hardened runtime, notarized by Apple, stapled,
# in a DMG.
#
#   scripts/package.sh              dist/Keystone-<version>-<build>.dmg
#   NOTARIZE=0 scripts/package.sh   signed only (other Macs will warn on open)
#   SIGN_IDENTITY=<sha1|name>       a specific identity (default: the first
#                                   "Developer ID Application" in the keychain)
#
# Notarizing uses an App Store Connect API key: ASC_KEY_PATH, ASC_KEY_ID and
# ASC_ISSUER_ID in the environment.
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application/ { print $2; exit }')}
[[ -n "$IDENTITY" ]] || { echo "error: no Developer ID Application identity in the keychain" >&2; exit 1; }
NOTARIZE=${NOTARIZE:-1}
if [[ "$NOTARIZE" == 1 ]]; then
  : "${ASC_KEY_PATH:?set ASC_KEY_PATH (or NOTARIZE=0)}" "${ASC_KEY_ID:?set ASC_KEY_ID}" "${ASC_ISSUER_ID:?set ASC_ISSUER_ID}"
fi

DERIVED=build/ReleaseData
BUILD=$(date +%Y%m%d%H%M)
STAGE=$(mktemp -d -t keystone-package)
trap 'rm -rf "$STAGE"' EXIT

echo "==> Building Release ($BUILD)"
make --no-print-directory project
xcodebuild -project Keystone.xcodeproj -scheme Keystone -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" -quiet \
  CURRENT_PROJECT_VERSION="$BUILD" build

APP="$STAGE/dmg/Keystone.app"
mkdir -p "$STAGE/dmg"
ditto "$DERIVED/Build/Products/Release/Keystone.app" "$APP"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")

echo "==> Signing (hardened runtime)"
sign() { codesign --force --timestamp --options runtime --sign "$IDENTITY" "$@"; }
FW="$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
# Inside-out: the framework's libraries, the framework, each helper, the app.
find "$FW/Versions/A/Libraries" -name '*.dylib' -print0 | while IFS= read -r -d '' lib; do sign "$lib"; done
sign "$FW"
for helper in "$APP"/Contents/Frameworks/*Helper*.app; do
  sign --entitlements App/Release/Helper.entitlements "$helper"
done
# Sparkle (auto-update): its XPC services, installer tool and UI app, then the framework.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
sign "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
sign "$SPARKLE/Versions/B/Autoupdate"
sign "$SPARKLE/Versions/B/Updater.app"
sign "$SPARKLE"
scripts/passkeys.sh "$APP" "$IDENTITY" "$STAGE/Keystone.entitlements"
sign --entitlements "$STAGE/Keystone.entitlements" "$APP"
codesign --verify --deep --strict "$APP"

# Submits a file, waits, and stops with Apple's log unless it was accepted.
notarize() {
  local result id status
  result=$(xcrun notarytool submit "$1" --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" \
    --issuer "$ASC_ISSUER_ID" --wait --output-format json)
  id=$(plutil -extract id raw -o - - <<<"$result")
  status=$(plutil -extract status raw -o - - <<<"$result")
  echo "    $status ($id)"
  if [[ "$status" != "Accepted" ]]; then
    xcrun notarytool log "$id" --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" >&2
    exit 1
  fi
}

if [[ "$NOTARIZE" == 1 ]]; then
  echo "==> Notarizing the app"
  ditto -c -k --keepParent "$APP" "$STAGE/Keystone.zip"
  notarize "$STAGE/Keystone.zip"
  xcrun stapler staple -q "$APP"
fi

echo "==> Making the DMG"
mkdir -p dist
DMG="dist/Keystone-$VERSION-$BUILD.dmg"
ln -s /Applications "$STAGE/dmg/Applications"
# The installer window: artwork from scripts/render-artwork.swift, the app on the left and
# Applications on the right (where the art leaves room), large icons, no toolbar.
mkdir "$STAGE/dmg/.background"
tiffutil -cathidpicheck App/Release/dmg-background.png App/Release/dmg-background@2x.png \
  -out "$STAGE/dmg/.background/background.tiff" 2>/dev/null
VOLUME="Keystone Installer"  # also the window's title; Finder addresses the disk by it
[[ ! -e "/Volumes/$VOLUME" ]] || { echo "error: eject the mounted $VOLUME volume first" >&2; exit 1; }
hdiutil create -quiet -volname "$VOLUME" -srcfolder "$STAGE/dmg" -ov -format UDRW "$STAGE/rw.dmg"
hdiutil attach -quiet -readwrite -noverify -noautoopen "$STAGE/rw.dmg"
[[ -d "/Volumes/$VOLUME" ]] || { echo "error: the installer volume did not mount" >&2; exit 1; }
osascript - "$VOLUME" <<'APPLESCRIPT'
on run argv
tell application "Finder"
  tell disk (item 1 of argv)
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 840, 548}
    set options to the icon view options of container window
    set arrangement of options to not arranged
    set icon size of options to 128
    set text size of options to 13
    set background picture of options to file ".background:background.tiff"
    set position of item "Keystone.app" of container window to {170, 205}
    set position of item "Applications" of container window to {470, 205}
    update without registering applications
    delay 1
    close
  end tell
end tell
end run
APPLESCRIPT
# The volume icon. Added after Finder's layout pass, which removes it.
cp "$APP/Contents/Resources/AppIcon.icns" "/Volumes/$VOLUME/.VolumeIcon.icns"
xcrun SetFile -a C "/Volumes/$VOLUME"
sync
hdiutil detach -quiet "/Volumes/$VOLUME"
hdiutil convert -quiet "$STAGE/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
if [[ "$NOTARIZE" == 1 ]]; then
  echo "==> Notarizing the DMG"
  notarize "$DMG"
  xcrun stapler staple -q "$DMG"
  spctl --assess --type open --context context:primary-signature "$DMG"
fi
echo "$DMG" > dist/latest
echo "==> $DMG"
