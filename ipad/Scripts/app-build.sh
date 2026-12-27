#!/bin/bash
# Build the iPad app for the Simulator under the machine-wide build lock.
#   Scripts/app-build.sh [mock|core]
# mock (default): ORCA_CORE=0, MockEngine/MockViewport.
# core: ORCA_CORE=1, links DepsBuild/OrcaCore.xcframework (Scripts/app-gen-core-xcconfig.sh first).
# Output: build/app/xcode/Debug-iphonesimulator/OrcaSlicerPad.app; log: DepsBuild/logs/app-sim-<mode>.log
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-mock}"
CORE=0
if [ "$MODE" = core ]; then CORE=1; "$ROOT/Scripts/app-gen-core-xcconfig.sh"; fi
"$ROOT/Scripts/app-stamp.sh"
code=0
"$ROOT/Scripts/locked-build.sh" "app-sim-$MODE" xcodebuild -project "$ROOT/App/OrcaSlicerPad.xcodeproj" \
  -target OrcaSlicerPad -configuration Debug -sdk iphonesimulator ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  SYMROOT="$ROOT/build/app/xcode" OBJROOT="$ROOT/build/app/obj" ORCA_CORE=$CORE build || code=$?
LOG="$ROOT/DepsBuild/logs/app-sim-$MODE.log"
grep -E "error:|warning: .*(OrcaSlicerPad/|Scripts/)" "$LOG" | grep -v "^ld: warning" | sort -u | head -60 || true
tail -3 "$LOG"
exit $code
