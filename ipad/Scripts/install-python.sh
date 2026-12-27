#!/bin/bash
# T78: puts CPython 3.12 for iOS (BeeWare's Python.xcframework, BUILDING.md) into an app bundle:
#   <app>/python/lib/python3.12          the standard library (PythonInterpreter.cpp find_bundled_python_home)
#   <app>/Frameworks/Python.framework    the interpreter
#   <app>/Frameworks/<module>.framework  each extension module: iOS loads binaries only from signed frameworks; a
#                                        "<module>.fwork" file in lib-dynload names it (importlib's AppleFrameworkLoader)
# The same steps as install_python in the package's build/utils.sh, which breaks on a path with spaces.
# usage: install-python.sh <app folder> sim|device <bundle id> [signing identity, default ad hoc]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$1"; KIND="$2"; BUNDLE="$3"; IDENTITY="${4:--}"
X="$ROOT/DepsBuild/PythonIOS/Python.xcframework"
case "$KIND" in sim) S="$X/ios-arm64_x86_64-simulator" ;; device) S="$X/ios-arm64" ;; *) echo "sim or device?" >&2; exit 2 ;; esac
[ -d "$S/Python.framework" ] || { echo "no Python for iOS in $S (see BUILDING.md)" >&2; exit 1; }
STAMP="$KIND $BUNDLE $IDENTITY $(stat -f %m "$S/Python.framework/Python") $(stat -f %m "$ROOT/Scripts/install-python.sh")"
P="$APP/python"; F="$APP/Frameworks"
[ -d "$F/Python.framework" ] && [ "$(cat "$P/.stamp" 2>/dev/null)" = "$STAMP" ] && exit 0
rm -rf "$P"; mkdir -p "$P/lib" "$F"
# left out: the tests, the parts that need Tk or a second process, and pip's own wheel
rsync -a --exclude 'libpython*.dylib' --exclude __pycache__ --exclude /python3.12/test --exclude /python3.12/idlelib \
  --exclude /python3.12/lib2to3 --exclude /python3.12/tkinter --exclude /python3.12/turtledemo --exclude /python3.12/turtle.py \
  --exclude /python3.12/ensurepip --exclude /python3.12/pydoc_data "$X/lib/" "$P/lib/"
rsync -a "$S/lib-arm64/" "$P/lib/"
sign() { codesign --force --sign "$IDENTITY" --timestamp=none --preserve-metadata=identifier,entitlements,flags "$1" 2>&1 | grep -v "replacing existing signature" >&2 || [ "${PIPESTATUS[0]}" = 0 ]; }
rm -rf "$F/Python.framework"; rsync -a --exclude Headers "$S/Python.framework" "$F/"
[ "$KIND" = sim ] && lipo "$S/Python.framework/Python" -thin arm64 -output "$F/Python.framework/Python"
sign "$F/Python.framework"
n=0
while IFS= read -r so; do
  rel="${so#"$P/lib/python3.12/lib-dynload/"}"; mod="$(printf %s "${rel%%.*}" | tr / .)"
  fw="$F/$mod.framework"; rm -rf "$fw"; mkdir -p "$fw"
  cp "$X/build/iOS-dylib-Info-template.plist" "$fw/Info.plist"
  plutil -replace CFBundleExecutable -string "$mod" "$fw/Info.plist"
  plutil -replace CFBundleIdentifier -string "$BUNDLE.$(printf %s "$mod" | tr _ -)" "$fw/Info.plist"
  [ "$KIND" = sim ] && plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "$fw/Info.plist"
  mv "$so" "$fw/$mod"
  printf '%s\n' "Frameworks/$mod.framework/$mod" > "${so%.so}.fwork"
  printf '%s\n' "python/lib/python3.12/lib-dynload/${rel%.so}.fwork" > "$fw/$mod.origin"
  [ -f "${so%.so}.xcprivacy" ] && mv "${so%.so}.xcprivacy" "$fw/PrivacyInfo.xcprivacy"
  sign "$fw"; n=$((n + 1))
done < <(find "$P/lib/python3.12/lib-dynload" -name '*.so')
printf '%s\n' "$STAMP" > "$P/.stamp"
echo "Python for $KIND in $APP: $n extension modules, $(du -sh "$P" | cut -f1) library"
