#!/bin/bash
# Configure and build OrcaSlicer's dependency superbuild for iOS (static, arm64).
#   Scripts/build-deps-ios.sh sim|device [ninja targets...]   (default target: all = deps)
# Run it detached through the lock:
#   nohup Scripts/locked-build.sh deps-sim Scripts/build-deps-ios.sh sim >/dev/null 2>&1 &
# Prefix: DepsBuild/ios-<sim|device>; tree: DepsBuild/build-<kind> (see TREE below); tarballs: DepsBuild/dl-cache.
# With targets (dep_OpenSSL dep_CURL) only those are built and the rest of the prefix stays as it is.
#   ORCA_DEPS_DIR: another DepsBuild folder, by a path without spaces (a worktree with its own prefixes)
#   ORCA_DEPS_SOURCE: another copy of upstream's deps/ folder (with cmake/ beside it), to try a recipe
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIND="${1:-sim}"; shift || true
case "$KIND" in sim) SYSROOT=iphonesimulator ;; device) SYSROOT=iphoneos ;; *) echo "usage: $0 sim|device" >&2; exit 2 ;; esac
DEPS="$ROOT/DepsBuild"; TREE="$DEPS"
# GMP and MPFR (autotools, libtool) refuse a path with spaces, also behind a link. For a checkout in such a path
# they are made in the cache folder and the prefix is copied over at the end. Delete TREE afterwards.
case "$(cd "$ROOT" && pwd -P)" in *" "*)
  DEPS="${ORCA_DEPS_DIR:-$(readlink "$ROOT/DepsBuild" || true)}"; [ -n "$DEPS" ] || { mkdir -p "${ORCA_CACHE:-$HOME/Library/Caches/orcaslicer-ipad}"; ln -sfn "$ROOT/DepsBuild" "${ORCA_CACHE:-$HOME/Library/Caches/orcaslicer-ipad}/DepsBuild"; DEPS="${ORCA_CACHE:-$HOME/Library/Caches/orcaslicer-ipad}/DepsBuild"; }
  TREE="${ORCA_CACHE:-$HOME/Library/Caches/orcaslicer-ipad}/deps" ;;
esac
case "$DEPS$TREE" in *" "*) echo "no space-free path to $ROOT/DepsBuild" >&2; exit 2 ;; esac
B="${DEPS_BUILD_DIR:-$TREE/build-$KIND}"   # DEPS_BUILD_DIR: a separate tree (one configured elsewhere)
# The build tree sits inside this repo; stop git there so upstream's `git apply --directory`
# patch commands treat each dependency source dir as a plain folder.
export GIT_CEILING_DIRECTORIES="$TREE"
# On a Mac with 16 GB, 2 deps x 10 jobs pushed swap to 8 GB (and ate disk). Each dep reads this.
export CMAKE_BUILD_PARALLEL_LEVEL="${DEP_JOBS:-6}"
export LIBTOOLIZE=glibtoolize   # Homebrew's GNU libtool is g-prefixed (MPFR runs autoreconf)
# Run cmake from inside the build tree: upstream checks `git rev-parse` in the cwd (IN_GIT_REPO).
mkdir -p "$B" && cd "$B"
cmake -S "${ORCA_DEPS_SOURCE:-$ROOT/Vendor/OrcaSlicer/deps}" -B "$B" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64 -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_SYSROOT=$SYSROOT -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
  -DDESTDIR="$TREE/ios-$KIND" -DDEP_DOWNLOAD_DIR="$DEPS/dl-cache"
# -k 0: keep building independent deps after a failure; one dep at a time by default.
cmake --build "$B" -- -k 0 -j "${TOP_JOBS:-1}" "$@"
if [ "$TREE" != "$DEPS" ]; then
  if [ $# = 0 ]; then
    rsync -a --delete "$TREE/ios-$KIND/" "$DEPS/ios-$KIND/"
  else
    # some of the libraries: take out what an older release of them left, then add the new files to the others
    [ ! -L "$DEPS/ios-$KIND" ] || { echo "$DEPS/ios-$KIND is a link: make it a copy first" >&2; exit 2; }
    P="$DEPS/ios-$KIND/usr/local"
    for t in "$@"; do case "$t" in
      dep_OpenSSL) rm -rf "$P/include/openssl" "$P/lib/cmake/openssl" "$P"/lib/lib{ssl,crypto}.a "$P"/lib/pkgconfig/{openssl,libssl,libcrypto}.pc ;;
      dep_CURL) rm -rf "$P/include/curl" "$P/lib/cmake/CURL" "$P/lib/libcurl.a" "$P/lib/pkgconfig/libcurl.pc" "$P/bin/curl-config" ;;
    esac; done
    rsync -a "$TREE/ios-$KIND/" "$DEPS/ios-$KIND/"
  fi
  # the package files name the prefix
  { grep -rlF "$TREE/ios-$KIND" "$DEPS/ios-$KIND/" --include='*.cmake' --include='*.pc' --include='*.la' --include='*-config' || true; } |
    while IFS= read -r f; do sed -i '' "s|$TREE/ios-$KIND|$DEPS/ios-$KIND|g" "$f"; done
fi
