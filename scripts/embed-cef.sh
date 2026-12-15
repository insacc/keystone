#!/usr/bin/env bash
# Xcode post-build phase for every app that embeds CEF (Keystone, EngineKitDemo,
# CEFSpike): copy the CEF framework and the five "<App> Helper*.app" bundles into
# Contents/Frameworks, then ad-hoc sign everything inside-out. Uses Xcode's
# PRODUCT_NAME, SRCROOT and BUILT_PRODUCTS_DIR.
#
# CEF ships its framework flat (binary, Libraries/ and Resources/ at the top).
# Xcode's product validation rejects that ("did not contain an Info.plist"), so
# we embed it in the standard versioned macOS layout:
#   Versions/A/{Chromium Embedded Framework,Libraries,Resources}
#   Versions/Current -> A, and top-level symlinks to Current.
# Xcode signing is off for the target; the outer app is signed here, last.
set -euo pipefail

: "${PRODUCT_NAME:?run from an Xcode build phase}"
FW_NAME="Chromium Embedded Framework"
CEF_FW="${SRCROOT}/Vendor/cef/current/Release/${FW_NAME}.framework"
APP="${BUILT_PRODUCTS_DIR}/${PRODUCT_NAME}.app"
FRAMEWORKS="${APP}/Contents/Frameworks"
DEST="${FRAMEWORKS}/${FW_NAME}.framework"
mkdir -p "$FRAMEWORKS"

rm -rf "$DEST"
mkdir -p "$DEST/Versions/A"
rsync -a "$CEF_FW/${FW_NAME}" "$CEF_FW/Libraries" "$CEF_FW/Resources" "$DEST/Versions/A/"
ln -s A "$DEST/Versions/Current"
for item in "$FW_NAME" Libraries Resources; do
  ln -s "Versions/Current/$item" "$DEST/$item"
done

for suffix in "" " (GPU)" " (Renderer)" " (Plugin)" " (Alerts)"; do
  helper="${PRODUCT_NAME} Helper${suffix}.app"
  [[ -d "${BUILT_PRODUCTS_DIR}/${helper}" ]] || { echo "error: missing ${helper}"; exit 1; }
  rsync -a --delete "${BUILT_PRODUCTS_DIR}/${helper}" "$FRAMEWORKS/"
done

codesign --force --sign - "$DEST"
for helper in "$FRAMEWORKS"/*Helper*.app; do
  codesign --force --sign - "$helper"
done
codesign --force --sign - "$APP"

# Rebuilding in place leaves the bundle folder's date unchanged, and macOS caches
# app icons by that date: without this, the Dock can keep showing an old icon.
touch "$APP"
