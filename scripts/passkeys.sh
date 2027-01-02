#!/bin/bash
# Prepare only the outer app. Helpers never receive the managed entitlement.
set -euo pipefail
APP=$1
IDENTITY=$2
OUTPUT=$3
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BASE="$ROOT/App/Release/Keystone.entitlements"
PROFILE=${KEYSTONE_PASSKEY_PROFILE:-"$ROOT/App/Release/Keystone.provisionprofile"}
if [[ ! -e "$PROFILE" ]]; then
  cp "$BASE" "$OUTPUT"
  echo 'passkeys: off (no provisioning profile)'
  exit 0
fi

TEMP=$(mktemp -d "${TMPDIR:-/tmp}/keystone-passkeys.XXXXXXXX")
trap 'rm -rf "$TEMP"' EXIT
cp "$PROFILE" "$TEMP/profile"
security cms -D -i "$TEMP/profile" > "$TEMP/decoded.plist" || {
  echo 'passkeys: cannot decode provisioning profile' >&2
  exit 1
}
BUDDY=/usr/libexec/PlistBuddy
BUNDLE=$("$BUDDY" -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")
TEAM=$(/usr/bin/python3 - "$TEMP/decoded.plist" "$BUNDLE" "$IDENTITY" <<'PY'
import datetime
import hashlib
import plistlib
import re
import subprocess
import sys


def fail(reason):
    sys.exit('passkeys: ' + reason)


path, bundle, identity = sys.argv[1:]
with open(path, 'rb') as source:
    profile = plistlib.load(source)
teams = profile.get('TeamIdentifier')
if not teams or not re.fullmatch('[A-Z0-9]+', teams[0]):
    fail('missing or invalid TeamIdentifier')
team = teams[0]
entitlements = profile.get('Entitlements', {})
actual = entitlements.get('com.apple.application-identifier')
expected = team + '.' + bundle
if actual != expected:
    fail(f'wrong App ID {actual}; expected {expected}')
if entitlements.get('com.apple.developer.web-browser.public-key-credential') is not True:
    fail('profile lacks the browser passkey entitlement')
if profile.get('ProvisionsAllDevices') is not True:
    fail('not a Developer ID profile (ProvisionsAllDevices)')
expiration = profile.get('ExpirationDate')
if not expiration or expiration <= datetime.datetime.utcnow():
    fail('expired or missing ExpirationDate')
listing = subprocess.check_output(['security', 'find-identity', '-v', '-p', 'codesigning'], text=True)
entries = re.findall(r'^\s*\d+\)\s+([0-9a-fA-F]{40})\s+"([^"]+)"', listing, re.MULTILINE)
matches = {digest.upper() for digest, name in entries if identity == name or digest.upper() == identity.upper()}
if len(matches) != 1:
    fail('signing identity missing or ambiguous; specify its SHA-1')
if not any(hashlib.sha1(cert).hexdigest().upper() in matches for cert in profile.get('DeveloperCertificates', [])):
    fail('profile does not include the signing certificate')
print(team)
PY
)
cp "$BASE" "$OUTPUT"
"$BUDDY" -c "Add :com.apple.application-identifier string $TEAM.$BUNDLE" "$OUTPUT"
"$BUDDY" -c "Add :com.apple.developer.team-identifier string $TEAM" "$OUTPUT"
"$BUDDY" -c 'Add :com.apple.developer.web-browser.public-key-credential bool true' "$OUTPUT"
cp "$TEMP/profile" "$APP/Contents/embedded.provisionprofile"
echo 'passkeys: on (Developer ID profile)'
