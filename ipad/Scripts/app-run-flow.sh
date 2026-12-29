#!/bin/bash
# Run the app's scripted flow in the iPad Simulator and collect small JPEG screenshots.
#   Scripts/app-run-flow.sh [mock|core] [--no-build]
#   FLOW_ONLY=<group or step>[,...] runs only those on the two fixtures (App/OrcaSlicerPad/Testing/FlowOnly.swift).
# - builds first (Scripts/app-build.sh, under the build lock) unless --no-build;
# - waits until no Simulator is booted, boots the iPad, and shuts it
#   down at the end, even on failure;
# - answers the app's screenshot handshake (Documents/flow/<name>.ready -> build/screens/<mode>-<name>.jpg);
# - copies results.json and the console log to build/app/flow-<mode>/ (or $FLOW_OUT: negative runs use their own folder).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-mock}"
SIM="${ORCA_SIM:-$(xcrun simctl list devices available | awk -F'[()]' '/iPad Pro 11-inch/ && !n { for (i = 1; i <= NF; i++) if (length($i) == 36) { print $i; n = 1 } }')}"   # ORCA_SIM=<id>: another iPad
BID="$(sed -n 's/^PRODUCT_BUNDLE_IDENTIFIER = //p' "$ROOT/App/Config/Signing.xcconfig")"
APP="$ROOT/build/app/xcode/Debug-iphonesimulator/OrcaSlicerPad.app"
OUT="${FLOW_OUT:-$ROOT/build/app/flow-$MODE}"; SHOTS="$ROOT/build/screens"
case "$OUT" in /*) ;; *) OUT="$ROOT/$OUT" ;; esac   # simctl launch --stdout needs an absolute path (a relative one: "No such process")
# simctl launch --stdout also fails ("No such process") on a path with spaces: keep the output in a
# space-free cache folder and link it from the usual place when that place is free.
case "$OUT" in
  *" "*)
    REAL_OUT="${ORCA_CACHE:-$HOME/Library/Caches/orcaslicer-ipad}/flow/$(basename "$ROOT")-$(basename "$OUT")"
    mkdir -p "$REAL_OUT" "$(dirname "$OUT")"
    [ -e "$OUT" ] || [ -L "$OUT" ] || ln -s "$REAL_OUT" "$OUT"
    OUT="$REAL_OUT"
    echo "[flow] output in $OUT (space-free for simctl)"
    ;;
esac
mkdir -p "$OUT" "$SHOTS"

if [ "${2:-}" != "--no-build" ]; then "$ROOT/Scripts/app-build.sh" "$MODE" || exit 1; fi
[ -d "$APP" ] || { echo "no app at $APP"; exit 1; }

# The Simulator lock, then no booted Simulator.
SIMLOCK="${ORCA_SIM_LOCK:-$ROOT/build/.sim.lock}"
# The holder writes its pid into the lock: a lock without one may be a live run that
# has only just taken it, so a waiter never deletes it. Release only a lock that holds our pid.
until mkdir "$SIMLOCK" 2>/dev/null; do
  echo "[flow] the Simulator lock is held (pid $(cat "$SIMLOCK/pid" 2>/dev/null || echo none)); waiting $(date +%T)"; sleep 30
done
echo $$ > "$SIMLOCK/pid"
release_simlock() { [ "$(cat "$SIMLOCK/pid" 2>/dev/null)" = "$$" ] && rm -f "$SIMLOCK/pid" && rmdir "$SIMLOCK" 2>/dev/null; }
trap release_simlock EXIT
while xcrun simctl list devices booted | grep -q "(Booted)"; do
  echo "[flow] a Simulator is booted: shut it down; waiting $(date +%T)"; sleep 30
done
CLOUD_PID=""; HOSTS_PID=""
cleanup() {
  [ -n "$CLOUD_PID" ] && kill "$CLOUD_PID" 2>/dev/null
  [ -n "$HOSTS_PID" ] && kill "$HOSTS_PID" 2>/dev/null
  xcrun simctl terminate "$SIM" "$BID" >/dev/null 2>&1; xcrun simctl shutdown "$SIM" >/dev/null 2>&1; echo "[flow] Simulator shut down"
  [ -n "${FLOW_AFTER:-}" ] && "$FLOW_AFTER"   # a step of its own while this run still holds the Simulator (Scripts/window-drag)
  release_simlock
}
trap cleanup EXIT
xcrun simctl boot "$SIM" 2>/dev/null; xcrun simctl bootstatus "$SIM" -b >/dev/null
# The Simulator's wallpaper service (PosterBoard) redraws its whole gallery after each boot: every core at 100 % for minutes
# (load over 100) and GBs of snapshots, which made timed checks fail. Stopped for this boot only; nothing here needs it.
xcrun simctl spawn "$SIM" launchctl bootout user/foreground/com.apple.PosterBoard >/dev/null 2>&1 || true
xcrun simctl install "$SIM" "$APP"
DATA="$(xcrun simctl get_app_container "$SIM" "$BID" data)"
rm -rf "$DATA/Documents/flow"
# Core mode: your own test presets, when there are any in build/testdata/user (never committed), go into the core's
# data folder.
TESTUSER="$ROOT/build/testdata/user"
if [ "$MODE" = core ] && [ -d "$TESTUSER" ]; then
  mkdir -p "$DATA/Library/Application Support/OrcaSlicerPad/Data/user"
  # Without the desktop's .info files (they carry its account ID), and writable: the source copies
  # are read-only, and a read-only user/ makes the core's saves fail ("Permission denied" in
  # Data/log/debug.0) while presets.save still reports success. --delete: the same set every run.
  chmod -R u+w "$DATA/Library/Application Support/OrcaSlicerPad/Data/user"   # earlier runs left read-only copies
  rsync -a --chmod=u+w --delete --delete-excluded --exclude '*.info' "$TESTUSER/" "$DATA/Library/Application Support/OrcaSlicerPad/Data/user/"
  chmod -R u+w "$DATA/Library/Application Support/OrcaSlicerPad/Data/user"   # openrsync ignores --chmod
fi
# T78: two of upstream's sample plugins and our own UI test, installed by the flow through the Plugins window.
if [ "$MODE" = core ]; then
  mkdir -p "$DATA/Documents/plugins"
  cp "$ROOT/Vendor/OrcaSlicer/sandboxes/"orca_{gcode_stamp,dock_panel}_plugin_any.py "$ROOT/Core/Tests/plugins/"*.py "$DATA/Documents/plugins/"
fi
rm -f "$SHOTS/$MODE-"*.jpg
# Core mode: Orca Cloud talks to a local mock (Scripts/mock-hosts/mock_cloud.py), never the real cloud.
# The proxy variables send any non-local libcurl request to the mock, which refuses it and counts a leak.
CLOUD_ARGS=()
if [ "$MODE" = core ]; then
  CLOUD_PORT=${MOCK_CLOUD_PORT:-17140}
  mkdir -p "$ROOT/build/app/mock-cloud"
  python3 -I "$ROOT/Scripts/mock-hosts/mock_cloud.py" "$ROOT/build/app/mock-cloud" --port "$CLOUD_PORT" > "$ROOT/build/app/mock-cloud.log" 2>&1 &
  CLOUD_PID=$!
  # The printer hosts (Moonraker and the others) on 127.0.0.1:17125+: the host steps connect only here.
  if ! nc -z 127.0.0.1 17125 2>/dev/null; then
    python3 -I "$ROOT/Scripts/mock-hosts/mock_hosts.py" "$ROOT/build/app/mock-uploads" --base-port 17125 > "$ROOT/build/app/mock-hosts.log" 2>&1 &
    HOSTS_PID=$!
  fi
  sleep 1
  rm -rf "$DATA/Library/Application Support/OrcaSlicerPad/Data/user/mock-user-0001"   # the mock account's folder from earlier runs
  export SIMCTL_CHILD_http_proxy="http://127.0.0.1:$CLOUD_PORT" SIMCTL_CHILD_https_proxy="http://127.0.0.1:$CLOUD_PORT" \
         SIMCTL_CHILD_NO_PROXY="127.0.0.1,localhost"
  CLOUD_ARGS=(-orcaMockCloud "http://127.0.0.1:$CLOUD_PORT")
fi
: > "$OUT/console.log"   # simctl appends: each run starts with an empty log
xcrun simctl launch --terminate-running-process --stdout="$OUT/console.log" --stderr="$OUT/console.log" \
  "$SIM" "$BID" -orcaScriptedFlow YES -orcaFlowScreens YES -orcaFlowOnly "${FLOW_ONLY:-}" ${CLOUD_ARGS[@]+"${CLOUD_ARGS[@]}"} >/dev/null

# ~0.5 s per tick plus screenshots; the flow grew past 900 ticks in round 6 Part C (FLOW_TICKS overrides)
for i in $(seq 1 "${FLOW_TICKS:-1800}"); do
  for r in "$DATA/Documents/flow/"*.ready; do
    [ -e "$r" ] || continue
    name="$(basename "$r" .ready)"
    tmp="$OUT/$name.full.jpg"
    xcrun simctl io "$SIM" screenshot --type=jpeg "$tmp" >/dev/null 2>&1
    # simctl captures the portrait framebuffer: turn landscape screens upright.
    orient="$(cat "$r" 2>/dev/null || true)"
    w=$(sips -g pixelWidth "$tmp" | awk '/pixelWidth/{print $2}'); h=$(sips -g pixelHeight "$tmp" | awk '/pixelHeight/{print $2}')
    if [ "$h" -gt "$w" ]; then
      case "$orient" in
        landscapeRight) sips -r ${LANDSCAPE_RIGHT_ROTATION:-90} "$tmp" >/dev/null 2>&1 ;;
        landscapeLeft)  sips -r ${LANDSCAPE_LEFT_ROTATION:-270} "$tmp" >/dev/null 2>&1 ;;
        emulatedLandscape) sips -r 270 "$tmp" >/dev/null 2>&1 ;;   # the test frame turns the content 90° clockwise
      esac
    fi
    sips -Z 1280 -s formatOptions 60 "$tmp" --out "$SHOTS/$MODE-$name.jpg" >/dev/null 2>&1
    # the app reads it back for pixel counts on what the Simulator showed (ScriptedFlow.shot)
    cp "$SHOTS/$MODE-$name.jpg" "$DATA/Documents/flow/$name.jpg" 2>/dev/null || true
    rm -f "$tmp" "$r"; touch "$DATA/Documents/flow/$name.done"
    echo "[flow] screen $MODE-$name.jpg"
  done
  [ -f "$DATA/Documents/flow/results.json" ] && break
  sleep 0.5
done
cp "$DATA/Documents/flow/results.json" "$OUT/" 2>/dev/null || echo "[flow] no results.json (timeout or crash)"
grep "\[orca\] FLOW" "$OUT/console.log" | cut -c1-300
# Log redaction: the host typed into the Connection sheet (the mock's 127.0.0.1:17125) must not
# appear in any logged command, and the printhost.set calls must show <redacted>.
LEAKS=$(grep "\[orca\] call " "$OUT/console.log" | grep -c "127\.0\.0\.1:17125")
REDACTED=$(grep "\[orca\] call printhost.set" "$OUT/console.log" | grep -c "<redacted>")
HOSTSETS=$(grep -c "\[orca\] call printhost.set" "$OUT/console.log")
REDACT_OK=0   # PASS, or SKIP when this run made no printhost.set call (a FLOW_ONLY run without the connection steps)
if [ "$LEAKS" -eq 0 ] && [ "$HOSTSETS" -eq 0 ]; then
  REDACT_OK=1
  echo "[flow] SKIP log-redaction: no printhost.set call in this run (FLOW_ONLY=${FLOW_ONLY:-})"
elif [ "$LEAKS" -eq 0 ] && [ "$REDACTED" -gt 0 ]; then
  REDACT_OK=1
  echo "[flow] PASS log-redaction: the typed host is in no call line; $REDACTED printhost.set call(s) redacted"
else
  echo "[flow] FAIL log-redaction: $LEAKS call line(s) carry the typed host; $REDACTED redacted printhost.set call(s)"
fi
# The mock cloud's tripwire: no request may have left the machine.
CLOUD_OK=1
if [ -n "$CLOUD_PID" ]; then
  STATE="$(curl -s "http://127.0.0.1:$CLOUD_PORT/__mock/state")"
  kill "$CLOUD_PID" 2>/dev/null; wait "$CLOUD_PID" 2>/dev/null; CLOUD_PID=""
  # Help > Open Network Test asks www.bing.com, as the desktop does (t43-network presses it): that one GET, refused
  # by the mock like any other, is no leak. Any further request to it is.
  read -r CL CW HOSTS < <(python3 -I -c 'import json,sys
s = json.loads(sys.argv[1]) if sys.argv[1] else None
l = [x["method"] + " " + x["host"] for x in s["leaks"]] if s else []
if "GET www.bing.com" in l: l.remove("GET www.bing.com")
print(len(l) if s else -1, len(s["writes"]) if s else 0, ", ".join(l))' "$STATE")
  if [ "$CL" -eq 0 ]; then echo "[flow] PASS cloud-tripwire: no request left the machine; $CW write(s) to the mock cloud"
  else echo "[flow] FAIL cloud-tripwire: $CL leak(s) (-1: the mock cloud did not answer): $HOSTS"; CLOUD_OK=0; fi
fi
grep -q "FLOW DONE PASS" "$OUT/console.log" && [ "$REDACT_OK" -eq 1 ] && [ "$CLOUD_OK" -eq 1 ]
