#!/bin/bash
# Xcode build phase of App/OrcaSlicerPad.xcodeproj ("Copy fixtures and core resources").
# - Copies the scripted-flow fixture (an upstream calibration STL, AGPL like the rest) into
#   the bundle's Fixtures/ folder, so Vendor/ files never get committed under App/.
# - With ORCA_CORE=1, copies DepsBuild/OrcaCoreResources (OrcaCore.metallib + profiles/) into
#   the bundle's OrcaCoreResources/ folder, the "resources" path passed to +[OCCore engineWithResources:].
set -euo pipefail
ROOT="$PROJECT_DIR/.."
DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
# One block of upstream's belt temperature tower (40×50×36 mm; the whole belt tower is 349 mm long
# and cannot fit the 305 mm Plus4 plate).
FIXTURE="$ROOT/Vendor/OrcaSlicer/resources/calib/temperature_tower/belt_temp_provino_unit.stl"
mkdir -p "$DEST/Fixtures"
# Upstream's Benchy (handy_models, AGPL) for the device run's slicing measurement.
BENCHY="$ROOT/Vendor/OrcaSlicer/resources/handy_models/3DBenchy.drc"
[ -f "$BENCHY" ] && cp -f "$BENCHY" "$DEST/Fixtures/3DBenchy.drc"
# A small STEP file from upstream's tests (AGPL) for the STEP import step.
OBJ="$ROOT/Vendor/OrcaSlicer/tests/data/20mm_cube.obj"
[ -f "$OBJ" ] && cp -f "$OBJ" "$DEST/Fixtures/cube.obj"
STEP="$ROOT/Vendor/OrcaSlicer/tests/data/utf8_part_names.step"
[ -f "$STEP" ] && cp -f "$STEP" "$DEST/Fixtures/part.step"
if [ -f "$FIXTURE" ]; then
  rm -f "$DEST/Fixtures/calibration-tower.stl"; cp -f "$FIXTURE" "$DEST/Fixtures/calibration-block.stl"
else
  echo "warning: fixture STL not found at $FIXTURE (link Vendor/OrcaSlicer from the main checkout)"
fi
if [ "${ORCA_CORE:-0}" = "1" ]; then
  SRC="$ROOT/DepsBuild/OrcaCoreResources"
  [ -d "$SRC" ] || { echo "error: ORCA_CORE=1 but $SRC is missing"; exit 1; }
  rsync -a --delete "$SRC/" "$DEST/OrcaCoreResources/"
  # Python for the engine's plugins: python/ and one framework per extension module, each signed as the app is
  case "$PLATFORM_NAME" in iphoneos) PYS=device ;; *) PYS=sim ;; esac
  "$ROOT/Scripts/install-python.sh" "$TARGET_BUILD_DIR/$WRAPPER_NAME" "$PYS" "$PRODUCT_BUNDLE_IDENTIFIER" "${EXPANDED_CODE_SIGN_IDENTITY:--}"
else
  rm -rf "$DEST/OrcaCoreResources"
fi
# Debug only: the mock shader source, for `-orcaRuntimeShaders YES` (the app normally loads the
# precompiled default.metallib).
if [ "${CONFIGURATION:-Debug}" = "Debug" ]; then
  mkdir -p "$DEST/DebugShaders"
  cp -f "$PROJECT_DIR/OrcaSlicerPad/Mock/MockShaders.metal" "$DEST/DebugShaders/MockShaders.metal"
else
  rm -rf "$DEST/DebugShaders"
fi
# Settings editor data for the mock engine (core mode has both in OrcaCoreResources): upstream's
# generated page layout and a config.schema-shaped file parsed from upstream's PrintConfig.cpp.
if [ "${ORCA_CORE:-0}" != "1" ]; then
  mkdir -p "$DEST/MockData"
  LAYOUT="$ROOT/DepsBuild/OrcaCoreResources/settings_layout.json"
  [ -f "$LAYOUT" ] && cp -f "$LAYOUT" "$DEST/MockData/settings_layout.json" || echo "warning: no $LAYOUT"
  PC="$ROOT/Vendor/OrcaSlicer/src/libslic3r/PrintConfig.cpp"
  if [ -f "$PC" ]; then
    /usr/bin/python3 -I "$ROOT/Scripts/app-gen-mock-schema.py" "$PC" "$DEST/MockData/schema.json"
  fi
  PROFILES="$ROOT/Vendor/OrcaSlicer/resources/profiles"
  if [ -d "$PROFILES" ]; then
    /usr/bin/python3 -I "$ROOT/Scripts/app-gen-mock-vendors.py" "$PROFILES" "$DEST/MockData/vendors.json"
  fi
else
  rm -rf "$DEST/MockData"
fi
