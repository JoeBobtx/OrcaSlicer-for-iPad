#!/bin/bash
# Configure and build upstream libslic3r (static, engine only) for iOS against DepsBuild/ios-<kind>.
#   Scripts/build-libslic3r-ios.sh sim|device
# Run detached through the lock:
#   nohup Scripts/locked-build.sh slicer-sim Scripts/build-libslic3r-ios.sh sim >/dev/null 2>&1 &
# Output: DepsBuild/slicer-<kind>/src/libslic3r/*.a and the deps_src static libs.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIND="${1:-sim}"
case "$KIND" in sim) SYSROOT=iphonesimulator ;; device) SYSROOT=iphoneos ;; *) echo "usage: $0 sim|device" >&2; exit 2 ;; esac
PREFIX="$ROOT/DepsBuild/ios-$KIND/usr/local"
B="$ROOT/DepsBuild/slicer-$KIND"
cmake -S "$ROOT/Vendor/OrcaSlicer" -B "$B" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64 -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_SYSROOT=$SYSROOT -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
  -DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_FIND_ROOT_PATH="$PREFIX" -DCMAKE_MACOSX_BUNDLE=OFF \
  -DSLIC3R_STATIC=ON -DSLIC3R_GUI=OFF -DSLIC3R_CAD=OFF -DSLIC3R_ENC_CHECK=OFF \
  -DBUILD_TESTS=OFF -DORCA_TOOLS=OFF -DSLIC3R_BUILD_SANDBOXES=OFF -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
[ -n "${CONFIGURE_ONLY:-}" ] && exit 0
cmake --build "$B" --target libslic3r libslic3r_cgal -- -k 0 -j "${JOBS:-6}"  # CGAL units take 1-2 GB each
