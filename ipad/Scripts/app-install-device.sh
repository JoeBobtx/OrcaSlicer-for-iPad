#!/bin/bash
# Build OrcaSlicer for iPad with the real core (ORCA_CORE=1, the xcframework's device slice) for an
# iPad, sign it with the team and the bundle id in App/Config/Signing.xcconfig (a free personal team works,
# also for the increased-memory-limit entitlement), install it and launch it.
#   Scripts/app-install-device.sh              build, install, launch
#   Scripts/app-install-device.sh --build-only stop after the signed build (no iPad needed)
#   Scripts/app-install-device.sh --link-check unsigned build: proves it compiles and links
# Needs for install: Xcode ▸ Settings ▸ Accounts signed in with your Apple ID; the iPad
# connected and unlocked, Developer Mode on, the developer trusted on the iPad (Settings ▸
# General ▸ VPN & Device Management) after the first install.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-install}"
BID="$(sed -n 's/^PRODUCT_BUNDLE_IDENTIFIER = //p' "$ROOT/App/Config/Signing.xcconfig")"
SYM="$ROOT/build/app/device"; OBJ="$ROOT/build/app/device-obj"
APP="$SYM/Release-iphoneos/OrcaSlicerPad.app"
"$ROOT/Scripts/app-gen-core-xcconfig.sh" >/dev/null
"$ROOT/Scripts/app-stamp.sh"

DEV="$(xcrun devicectl list devices 2>/dev/null | grep 'iPad' | grep -E 'available|connected' | grep -oE '[0-9A-F]{8}-[0-9A-F]{16}' | head -1 || true)"
SIGN=(-allowProvisioningUpdates)
TARGET=(-project "$ROOT/App/OrcaSlicerPad.xcodeproj" -scheme OrcaSlicerPad)
if [ "$MODE" = "--link-check" ]; then
  SIGN=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
  DEST=(-destination "generic/platform=iOS")
elif [ -n "$DEV" ]; then
  # With the iPad as destination, Xcode registers it with the free team's provisioning profile.
  DEST=(-destination "id=$DEV" -allowProvisioningDeviceRegistration)
else
  DEST=(-destination "generic/platform=iOS")
fi
STEP="app-device"; [ "$MODE" = "--link-check" ] && STEP="app-device-linkcheck"
"$ROOT/Scripts/locked-build.sh" "$STEP" xcodebuild "${TARGET[@]}" -configuration Release "${DEST[@]}" "${SIGN[@]}" \
  ORCA_CORE=1 SYMROOT="$SYM" OBJROOT="$OBJ" build \
  || { grep -iE "error|entitlement|provision|account|signing" "$ROOT/DepsBuild/logs/$STEP.log" | grep -v warning | sort -u | tail -15; exit 1; }
echo "built: $APP ($(du -sh "$APP" | cut -f1))"
if [ "$MODE" != "--link-check" ]; then
  codesign -d --entitlements - "$APP" 2>/dev/null | grep -iE "memory|team-identifier|application-identifier" || true
fi
[ "$MODE" = "install" ] || exit 0
[ -n "$DEV" ] || { xcrun devicectl list devices; echo "No connected iPad found (connect it by cable, unlock it, trust this Mac)."; exit 1; }
xcrun devicectl device install app --device "$DEV" "$APP"
xcrun devicectl device process launch --device "$DEV" --terminate-existing "$BID"
echo "OrcaSlicer for iPad is running on the iPad."
