#!/bin/bash
# Package OrcaCore for the app: DepsBuild/OrcaCore.xcframework (iOS device arm64 + Simulator arm64, static) and
# DepsBuild/OrcaCoreResources/. Run after both kinds are built (Scripts/build-orcacore.sh sim|device), through
# Scripts/build-orcacore.sh package, under the build lock.
# ORCA_KINDS=sim packages the Simulator alone (a branch tested only there; not for the iPad).
#
# Each slice is one static library, libOrcaCore.a:
#   1. the core's own archives (orcacore, imgui, md4c, vgcode, mdns, cad, slvs) prelinked with `ld -r -all_load -keep_private_externs`
#      (hidden symbols stay resolvable by libslic3r, which calls back into the core: RGB2HSV, nsvg*) into one object, so
#      the command tables that register themselves from static initializers survive without -force_load in the app;
#   2. that object plus the engine's archives (libslic3r, boost, CGAL deps, OCCT, OpenCV, ...) merged by libtool.
# The app links libOrcaCore.a plus: -lc++ -liconv -lz -lexpat and the frameworks Foundation, Metal, QuartzCore,
# CoreGraphics, ModelIO, Accelerate, CoreFoundation, Security, UIKit, ImageIO, CoreText.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/DepsBuild"
STAGE="$ROOT/build/package"
rm -rf "$STAGE"; mkdir -p "$STAGE"
KINDS="${ORCA_KINDS:-device sim}"
args=()
metal=()
for kind in $KINDS; do
  B="$ROOT/build/core-$kind"
  [ -f "$B/liborcacore.a" ] || { echo "missing $B/liborcacore.a: build $kind first"; exit 1; }
  if [ $kind = sim ]; then sdk=iphonesimulator; plat=ios-simulator; else sdk=iphoneos; plat=ios; fi
  S="$STAGE/$kind"; mkdir -p "$S"
  sdkver=$(xcrun -sdk $sdk --show-sdk-version)
  xcrun -sdk $sdk ld -r -keep_private_externs -arch arm64 -platform_version $plat 26.0 "$sdkver" -all_load \
    "$B/liborcacore.a" "$B/liborcacore_imgui.a" "$B/liborcacore_md4c.a" "$B/liborcacore_vgcode.a" \
    "$B/liborcacore_mdns.a" "$B/liborcacore_cad.a" "$B/liborcacore_slvs.a" -o "$S/OrcaCore.o"
  # the engine archives, as the CMake build links them (Scripts/gen-core-flags.py)
  # one path per array entry: an unquoted $libs split every path at its spaces
  libs=()
  while IFS= read -r lib; do libs+=("$lib"); done < <(sed -n '/^set(ORCA_ENGINE_LIBS/,/)/p' "$B/engine-flags.cmake" | grep -o '"[^"]*\.a"' | tr -d '"')
  [ ${#libs[@]} -gt 0 ] || { echo "[package] $kind: no engine archives in $B/engine-flags.cmake"; exit 1; }
  xcrun -sdk $sdk libtool -static -no_warning_for_no_symbols -o "$S/libOrcaCore.a" "$S/OrcaCore.o" "${libs[@]}" 2>"$S/libtool.log" \
    || { tail -20 "$S/libtool.log"; exit 1; }
  echo "[package] $kind: $(du -h "$S/libOrcaCore.a" | cut -f1) libOrcaCore.a"
  # the app's link: the public symbols must be external, and a program using the bridge must link without -force_load
  exported=$(nm -gU "$S/OrcaCore.o" | awk '{print $NF}')   # captured first: grep -q would SIGPIPE nm under pipefail
  for sym in '_OBJC_CLASS_$_OCCore' _OCErrorDomain _OCErrorCxxTypeKey _OCErrorCommandKey; do
    grep -qxF -- "$sym" <<<"$exported" || { echo "[package] $kind: $sym is not exported"; exit 1; }
  done
  if [ $kind = sim ]; then target=arm64-apple-ios26.0-simulator; pys=ios-arm64_x86_64-simulator; else target=arm64-apple-ios26.0; pys=ios-arm64; fi
  py=(-F "$ROOT/DepsBuild/PythonIOS/Python.xcframework/$pys" -framework Python)   # T78: CPython stays a framework
  xcrun -sdk $sdk clang++ -target $target -fobjc-arc -I"$ROOT/Core/Bridge/include" "$ROOT/Core/ios/linkcheck/main.mm" \
    "$S/libOrcaCore.a" -lc++ -liconv -lz -lexpat -framework Foundation -framework Metal -framework QuartzCore \
    -framework CoreGraphics -framework ModelIO -framework Accelerate -framework CoreFoundation -framework Security \
    -framework UIKit -framework ImageIO -framework CoreText "${py[@]}" -o "$S/linkcheck" 2>"$S/linkcheck.log" \
    || { grep -v '^ld: warning' "$S/linkcheck.log" | head -20; echo "[package] $kind: the app-style link failed"; exit 1; }
  echo "[package] $kind: app-style link OK (no -force_load); $(nm "$S/linkcheck" | grep -c '__GLOBAL__sub_I_') static initializers in the program"
  args+=(-library "$S/libOrcaCore.a" -headers "$ROOT/Core/Bridge/include")
  if [ $kind = sim ]; then metal+=("$B/OrcaCore-simulator.metallib"); else metal+=("$B/OrcaCore.metallib"); fi
done
rm -rf "$DEST/OrcaCore.xcframework"
xcodebuild -create-xcframework "${args[@]}" -output "$DEST/OrcaCore.xcframework"
"$ROOT/Scripts/assemble-orcacore-resources.sh" "$DEST/OrcaCoreResources" "${metal[@]}"
du -sh "$DEST/OrcaCore.xcframework" "$DEST/OrcaCoreResources"
