#!/bin/bash
# Run OrcaCoreTests (Core/Tests) in the iPad Simulator: the round-2 flow, the crash-guard cases, offscreen Metal frames
# and memory. Build it first: Scripts/locked-build.sh core-tests Scripts/build-orcacore.sh sim orcacore_tests
# Results: build/core-tests/core-results.json and console.log (both from this run only); screenshots: build/screens/*.jpg.
# Exit status: 0 only when the results file exists and every test passed; 1 when a test failed, 3 when there are no
# results (a crash or a timeout), 2 when another Simulator is booted.
# Extra arguments go to the app (-parity: slices the parity models only).
# Test presets come from build/testdata/user, models from build/testdata/models (never committed; see BUILDING.md).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MAIN="$ROOT"; mkdir -p "$ROOT/build/testdata/user" "$ROOT/build/testdata/models"
SIM="${ORCA_SIM:-$(xcrun simctl list devices available | awk -F'[()]' '/iPad Pro 11-inch/ && !n { for (i = 1; i <= NF; i++) if (length($i) == 36) { print $i; n = 1 } }')}"   # ORCA_SIM=<id>: another iPad
BID=dev.orcaslicerpad.coretests
APP="$ROOT/build/core-sim/OrcaCoreTests.app"
OUT="$ROOT/build/core-tests"; SCREENS="$ROOT/build/screens"
# simctl launch --stdout fails ("No such process") on a path with spaces: use a space-free folder, linked from build/.
case "$OUT" in
  *" "*)
    REAL_OUT="${ORCA_CACHE:-$HOME/Library/Caches/orcaslicer-ipad}/flow/$(basename "$ROOT")-core-tests"
    mkdir -p "$REAL_OUT" "$(dirname "$OUT")"
    [ -e "$OUT" ] || [ -L "$OUT" ] || ln -s "$REAL_OUT" "$OUT"
    OUT="$REAL_OUT"
    ;;
esac
mkdir -p "$OUT" "$SCREENS"
# this run's results only: a stale file from an earlier run must not pass for this one (console.log no longer accumulates)
rm -f "$OUT/core-results.json" "$OUT/console.log"
[ -x "$APP/OrcaCoreTests" ] || { echo "no $APP: build orcacore_tests first"; exit 1; }
"$ROOT/Scripts/assemble-orcacore-resources.sh" "$APP/OrcaCoreResources" "$ROOT/build/core-sim/OrcaCore-simulator.metallib"
"$ROOT/Scripts/install-python.sh" "$APP" sim "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")"   # T78
codesign --force -s - "$APP" >/dev/null   # Simulator entitlements are linked in (Core/Tests/Simulator.entitlements)
if xcrun simctl list devices booted | grep -q Booted; then
  echo "a Simulator is already booted (one at a time): not starting"; exit 2
fi
# local mock print hosts (never a real printer); the Simulator reaches them on 127.0.0.1
python3 -I "$ROOT/Scripts/mock-hosts/mock_hosts.py" "$ROOT/build/mock-hosts" >"$OUT/mock-hosts.log" 2>&1 &
MOCK=$!
# round 4: the mock Orca Cloud (never the real orcaslicer.com), also the proxy tripwire set below
python3 -I "$ROOT/Scripts/mock-hosts/mock_cloud.py" "$ROOT/build/mock-cloud" --port 7140 >"$OUT/mock-cloud.log" 2>&1 &
MOCK_CLOUD=$!
# round 4: a local HTTPS server with a fresh self-signed certificate (the TLS tests: refused without it as the CA file)
TLS="$OUT/tls"; mkdir -p "$TLS"
printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=127.0.0.1\n[ext]\nsubjectAltName=IP:127.0.0.1\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,digitalSignature,keyCertSign\nextendedKeyUsage=serverAuth\n' >"$TLS/san.cnf"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout "$TLS/key.pem" -out "$TLS/cert.pem" -config "$TLS/san.cnf" >/dev/null 2>&1
python3 -I "$ROOT/Scripts/mock-hosts/mock_tls.py" "$TLS/cert.pem" "$TLS/key.pem" --port 7443 >"$OUT/mock-tls.log" 2>&1 &
MOCK_TLS=$!
xcrun simctl boot "$SIM"
trap 'kill $MOCK $MOCK_CLOUD $MOCK_TLS 2>/dev/null; xcrun simctl shutdown "$SIM" >/dev/null 2>&1 || true' EXIT
xcrun simctl bootstatus "$SIM" -b >/dev/null
# The Simulator's wallpaper service (PosterBoard) redraws its whole gallery after each boot: every core at 100 % for minutes
# (load over 100) and GBs of snapshots, which made timed checks fail. Stopped for this boot only; nothing here needs it.
xcrun simctl spawn "$SIM" launchctl bootout user/foreground/com.apple.PosterBoard >/dev/null 2>&1 || true
xcrun simctl uninstall "$SIM" "$BID" >/dev/null 2>&1 || true   # a fresh data folder: the first-run path
xcrun simctl install "$SIM" "$APP"
DATA="$(xcrun simctl get_app_container "$SIM" "$BID" data)"
mkdir -p "$DATA/Documents/models" "$DATA/Documents/orca-data/user"
cp "$MAIN/build/testdata/models/"* "$DATA/Documents/models/" 2>/dev/null || true
# T78: the desktop's own sample plugins
mkdir -p "$DATA/Documents/plugins"
cp "$ROOT/Vendor/OrcaSlicer/sandboxes/"orca_{gcode_stamp,dock_panel}_plugin_any.py "$DATA/Documents/plugins/"
# round 5b: more meshes for the arrange test from build/testdata-bug (never committed); the test is skipped without them
[ -d "$ROOT/build/testdata-bug" ] && cp "$ROOT/build/testdata-bug/"*.stl "$DATA/Documents/models/" 2>/dev/null || true
# round 5: a STEP file from upstream's own test data (the STEP import's mesh question)
cp "$MAIN/Vendor/OrcaSlicer/tests/data/cone_tilted_seam_pcurve.step" "$DATA/Documents/models/"
# the presets only: their .info sync files carry the desktop account's IDs, which the iPad never has (its preset copy
# drops them) and which would keep them loaded and pushed after a cloud login (round 4)
rsync -a --exclude '*.info' "$MAIN/build/testdata/user/" "$DATA/Documents/orca-data/user/"
cp "$TLS/cert.pem" "$DATA/Documents/tls-test-ca.pem"   # the TLS test's printhost_cafile
# the tripwire: libcurl sends any request for a non-local host to the mock cloud, which refuses it and counts a leak;
# www.apple.com alone goes direct, for the one public TLS check (net.tls_check), apart from the cloud tests
export SIMCTL_CHILD_http_proxy=http://127.0.0.1:7140 SIMCTL_CHILD_https_proxy=http://127.0.0.1:7140 \
       SIMCTL_CHILD_HTTPS_PROXY=http://127.0.0.1:7140 SIMCTL_CHILD_ALL_PROXY=http://127.0.0.1:7140 \
       SIMCTL_CHILD_no_proxy=127.0.0.1,localhost,www.apple.com SIMCTL_CHILD_NO_PROXY=127.0.0.1,localhost,www.apple.com
xcrun simctl launch --terminate-running-process --stdout="$OUT/console.log" --stderr="$OUT/console.log" "$SIM" "$BID" -autorun "$@" >/dev/null
T0=$(date +%s)
while [ ! -f "$DATA/Documents/core-results.json" ]; do
  sleep 3
  # the app may write its results and exit during the sleep: look for the file again before calling it a crash
  if ! pgrep -f "OrcaCoreTests.app/OrcaCoreTests" >/dev/null; then
    [ -f "$DATA/Documents/core-results.json" ] || echo "OrcaCoreTests exited without results (crash?)"; break
  fi
  [ $(( $(date +%s) - T0 )) -gt 2400 ] && { echo "timeout"; break; }
done
cp "$DATA/Documents/core-results.json" "$OUT/" 2>/dev/null || true
cp "$DATA/Documents/flow.gcode" "$OUT/" 2>/dev/null || true
cp "$DATA/Documents/screens/"*.jpg "$SCREENS/" 2>/dev/null || true
[ -d "$DATA/Documents/parity" ] && { mkdir -p "$ROOT/build/parity/core"; cp "$DATA/Documents/parity/"* "$ROOT/build/parity/core/"; }
ls "$HOME/Library/Logs/DiagnosticReports/" 2>/dev/null | grep -i OrcaCoreTests | tail -2 || true
grep "^\[core\]" "$OUT/console.log" | cut -c1-300 || true
xcrun simctl terminate "$SIM" "$BID" >/dev/null 2>&1 || true
# the exit status from the results: every test passed, or the run failed (round 4: failures used to exit 0)
if python3 -I "$ROOT/Scripts/core-results-status.py" "$OUT/core-results.json"; then exit 0; else exit $?; fi
