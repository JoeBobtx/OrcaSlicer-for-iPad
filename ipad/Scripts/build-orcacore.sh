#!/bin/bash
# Build OrcaCore (Core/) for iOS against round 1's libslic3r build and deps prefix.
#   Scripts/build-orcacore.sh sim|device [cmake targets...]     (default target: orcacore_linkcheck)
#   Scripts/build-orcacore.sh package                            (xcframework + resources into DepsBuild/; first brings
#                                                                 both kinds' existing builds up to date)
# Run it through the lock, detached:
#   Scripts/locked-build.sh core-sim Scripts/build-orcacore.sh sim
# Output: build/core-<kind>/ (ignored). JOBS (default 5) sets the parallel compile jobs.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIND="${1:-sim}"; shift || true
ORCA_SRC="$(cd "$ROOT/Vendor/OrcaSlicer" && pwd -P)"
if [ "$KIND" = package ]; then
  # An iPad install once carried an old engine: only the Simulator kind had been rebuilt after a fix, and the package
  # took the device kind as it was. So build each kind here; a kind never built is package-orcacore.sh's error.
  for kind in ${ORCA_KINDS:-device sim}; do
    [ ! -f "$ROOT/build/core-$kind/liborcacore.a" ] || "$0" "$kind"
  done
  exec "$ROOT/Scripts/package-orcacore.sh"
fi
case "$KIND" in sim) SYSROOT=iphonesimulator ;; device) SYSROOT=iphoneos ;; *) echo "usage: $0 sim|device|package [targets]" >&2; exit 2 ;; esac
B="$ROOT/build/core-$KIND"
mkdir -p "$B"
python3 "$ROOT/Scripts/gen-core-flags.py" "$KIND" "$B/engine-flags.cmake"
cmake -S "$ROOT/Core" -B "$B" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64 -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_SYSROOT=$SYSROOT -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DCMAKE_MACOSX_BUNDLE=OFF \
  -DENGINE_FLAGS="$B/engine-flags.cmake" -DORCA_SRC="$ORCA_SRC" -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
TARGETS=("$@"); [ ${#TARGETS[@]} -eq 0 ] && TARGETS=(orcacore_linkcheck)
cmake --build "$B" --target "${TARGETS[@]}" -- -k 0 -j "${JOBS:-5}"
