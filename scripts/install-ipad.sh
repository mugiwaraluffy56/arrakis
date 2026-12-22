#!/usr/bin/env bash
# Builds, signs and installs the Arrakis iPad app on a USB-connected iPad.
#   scripts/install-ipad.sh <TEAM_ID> [DEVICE_UDID]
# TEAM_ID: Xcode → Settings → Accounts → your team (a free Personal Team works; its builds expire after 7 days,
# rerun this script to renew). DEVICE_UDID defaults to the first connected physical iPad.
set -euo pipefail

TEAM="${1:?usage: scripts/install-ipad.sh <TEAM_ID> [DEVICE_UDID]}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

DEVICE="${2:-}"
if [ -z "$DEVICE" ]; then
  DEVICE="$(xcrun devicectl list devices 2>/dev/null | awk '/iPad/ && /connected/ { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) { print $i; exit } }')"
fi
[ -n "$DEVICE" ] || { echo "no connected iPad found; plug it in, unlock it and trust this Mac" >&2; exit 1; }

echo "==> Building ArrakisPad for $DEVICE"
xcodegen generate >/dev/null
xcodebuild -project Arrakis.xcodeproj -scheme ArrakisPad -configuration Release \
  -destination "id=$DEVICE" -derivedDataPath .build/xc-device \
  DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" \
  -allowProvisioningUpdates build >/dev/null
APP=".build/xc-device/Build/Products/Release-iphoneos/Arrakis.app"
[ -d "$APP" ] || { echo "build produced no app at $APP" >&2; exit 1; }

echo "==> Installing"
xcrun devicectl device install app --device "$DEVICE" "$APP" >/dev/null
if ! xcrun devicectl device process launch --device "$DEVICE" dev.arrakis.pad >/dev/null 2>&1; then
  echo "Installed. First install: on the iPad open Settings → General → VPN & Device Management," >&2
  echo "trust your Apple Development profile, then open Arrakis." >&2
  exit 0
fi
echo "Done. Arrakis is running on the iPad."
