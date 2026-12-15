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
sign --entitlements App/Release/Keystone.entitlements "$APP"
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
hdiutil create -quiet -volname Keystone -srcfolder "$STAGE/dmg" -ov -format UDZO "$DMG"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
if [[ "$NOTARIZE" == 1 ]]; then
  echo "==> Notarizing the DMG"
  notarize "$DMG"
  xcrun stapler staple -q "$DMG"
  spctl --assess --type open --context context:primary-signature "$DMG"
fi
echo "$DMG" > dist/latest
echo "==> $DMG"
