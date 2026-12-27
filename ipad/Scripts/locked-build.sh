#!/bin/bash
# Run one long build step under a build lock, so that two never run at once.
#
#   Scripts/locked-build.sh <step-name> <command> [args...]
#
# Start it detached so it survives a cut-off session:
#   nohup Scripts/locked-build.sh deps-sim cmake --build ... >/dev/null 2>&1 &
#
# - waits for build/.build.lock, or $ORCA_BUILD_LOCK (mkdir is atomic), then holds it
# - writes pid + step + start time into the lock dir
# - logs to DepsBuild/logs/<step>.log, writes DepsBuild/logs/<step>.exit
# - releases the lock in a trap, even on error or kill
set -u
# Detach into a new session: a closing tool shell sends SIGHUP to its process group, and
# ninja installs its own SIGHUP handler, so nohup alone does not protect the build.
if [ -z "${LOCKED_BUILD_DETACHED:-}" ]; then
  export LOCKED_BUILD_DETACHED=1
  exec perl -MPOSIX=setsid -e 'setsid(); exec @ARGV or die "exec: $!"' -- "$0" "$@"
fi
STEP="$1"; shift
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOGDIR="$ROOT/DepsBuild/logs"
LOCK="${ORCA_BUILD_LOCK:-$ROOT/build/.build.lock}"
mkdir -p "$LOGDIR" "$(dirname "$LOCK")"
LOG="$LOGDIR/$STEP.log"
EXITF="$LOGDIR/$STEP.exit"
rm -f "$EXITF"

echo "[locked-build] $STEP waiting for lock $(date '+%F %T')" >"$LOG"
until mkdir "$LOCK" 2>/dev/null; do
  # Stale lock: holder pid recorded and no longer alive -> take it over.
  if [ -f "$LOCK/pid" ] && ! kill -0 "$(cat "$LOCK/pid" 2>/dev/null)" 2>/dev/null; then
    echo "[locked-build] removing stale lock from pid $(cat "$LOCK/pid")" >>"$LOG"
    rm -rf "$LOCK"
    continue
  fi
  sleep 20
done

release() {
  code=$?
  echo "$code" >"$EXITF"
  echo "[locked-build] $STEP exit $code $(date '+%F %T')" >>"$LOG"
  rm -rf "$LOCK"
}
trap release EXIT
trap 'exit 130' INT TERM HUP

echo $$ >"$LOCK/pid"
echo "OrcaSlicerPad:$STEP" >"$LOCK/step"
date '+%F %T' >"$LOCK/started"
echo "[locked-build] $STEP start $(date '+%F %T') pid $$: $*" >>"$LOG"
START=$(date +%s)
"$@" >>"$LOG" 2>&1
code=$?
echo "[locked-build] $STEP took $(( $(date +%s) - START ))s" >>"$LOG"
exit $code
