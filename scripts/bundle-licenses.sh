#!/usr/bin/env bash
# Xcode post-build phase for Keystone: put the open-source licenses in
# Contents/Resources/Acknowledgements, which Help › Open-Source Licenses opens.
# Runs before embed-cef.sh, which signs the app last.
#
#   App/Licenses/*                    the index page and the licenses we keep in the repo
#   LICENSE                           Keystone's own license (MPL-2.0)
#   Vendor/cef/current/LICENSE.txt    CEF's license
#   Vendor/cef/current/CREDITS.html   every Chromium component's notice
set -euo pipefail

: "${PRODUCT_NAME:?run from an Xcode build phase}"
APP="${BUILT_PRODUCTS_DIR}/${PRODUCT_NAME}.app"
CEF="${SRCROOT}/Vendor/cef/current"
DEST="${APP}/Contents/Resources/Acknowledgements"

for file in "$CEF/LICENSE.txt" "$CEF/CREDITS.html" "$SRCROOT/LICENSE"; do
  [[ -f "$file" ]] || { echo "error: missing $file (run scripts/fetch-cef.sh)"; exit 1; }
done

rm -rf "$DEST"
mkdir -p "$DEST"
cp "$SRCROOT"/App/Licenses/* "$DEST/"
cp "$SRCROOT/LICENSE" "$DEST/Keystone (MPL-2.0).txt"
cp "$CEF/LICENSE.txt" "$DEST/CEF.txt"
cp "$CEF/CREDITS.html" "$DEST/Chromium Credits.html"
