#!/bin/bash
# Assemble OrcaCoreResources/: what the core reads from its resources folder, trimmed for round 2.
#   Scripts/assemble-orcacore-resources.sh <out-dir> [metallib ...]
# - profiles: Custom, Qidi and OrcaFilamentLibrary only (every shipped vendor counts as installed on iOS)
# - images (Orca's icons), handy_models, info, printers, cert, data, flush, filament_mixing
# - profiles_template (round 6 T38): Create printer's "Create from Template" presets (CreatePresetsDialog reads them)
# - Shaders/OrcaCore.metal (the renderer's fallback) and the given precompiled metallibs
# - settings_layout.json: the settings pages generated from upstream Tab.cpp (Core/tools/gen_settings_layout.py)
# - fonts/HarmonyOS_Sans_SC_Regular.ttf: ImGuiWrapper's font for the core's ImGui overlays (navigator, Assembly view, Return,
#   center of mass); without it ImGui falls back to its 13 px bitmap font and Return shrinks to a third (IP.1)
# - textures/displacement (round 6 T12): the texture displacement gizmo's shipped library (texture_library scans it; without
#   it the library popup was empty)
# Left out in round 2: the other fonts, web, hms, calib, other textures, tooltip, shaders (GLSL), i18n (English).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
R="$ROOT/Vendor/OrcaSlicer/resources"
OUT="$1"; shift
# every vendor (round 3: the printer selection installs and enables them as the desktop does)
rsync -a --delete "$R/profiles/" "$OUT/profiles/"
for d in images handy_models calib info printers cert data flush filament_mixing profiles_template; do
  rsync -a --delete "$R/$d/" "$OUT/$d/"
done
mkdir -p "$OUT/textures"
rsync -a --delete "$R/textures/displacement/" "$OUT/textures/displacement/"
# round 6 (T25): the web pages of the dialogs WebDialogs.cpp opens (Preset Bundle, Export Preset Bundle, Flushing, Speed Dial), shown by the app
mkdir -p "$OUT/web/dialog"
rsync -a --delete "$R/web/include/" "$OUT/web/include/"
rsync -a --delete "$R/web/flush/" "$OUT/web/flush/"   # the Flushing volumes dialog
rsync -a --delete "$R/web/model/" "$OUT/web/model/"   # the Project tab page (T44, ProjectInfo.cpp projectinfo.open)
rsync -a --delete "$R/web/elegoolink/" "$OUT/web/elegoolink/"   # the Device tab page of an Elegoo Centauri Carbon 2 (T27, ElegooLink::get_print_host_webui)
rsync -a --delete "$R/web/guide/" "$OUT/web/guide/"   # the Setup Wizard's pages (T43, Guide.cpp guide.open)
rsync -a --delete "$R/web/image/" "$OUT/web/image/"   # the pages' printer and logo pictures
for d in css js PresetBundleDialog ExportPresetDialog SpeedDial PluginsDialog PluginsConfigDialog TerminalDialog; do   # SpeedDial: Speed Dial (T25), Plugins: T78
  rsync -a --delete "$R/web/dialog/$d/" "$OUT/web/dialog/$d/"
done
# the app's one name is "OrcaSlicer"; two of upstream's pages write "Orca Slicer" (I18n.cpp does the same for texts)
find "$OUT/web" -name '*.html' -exec grep -q 'Orca Slicer' {} \; -exec sed -i '' 's/Orca Slicer/OrcaSlicer/g' {} \;
mkdir -p "$OUT/fonts"
cp "$R/fonts/HarmonyOS_Sans_SC_Regular.ttf" "$OUT/fonts/"
cp "$ROOT/Core/Shaders/OrcaCore.metal" "$OUT/"
# the settings pages, generated from upstream's Tab.cpp (fails on a construct the parser does not know)
python3 "$ROOT/Core/tools/gen_settings_layout.py" "$ROOT/Vendor/OrcaSlicer" "$OUT/settings_layout.json" \
  "$ROOT/Core/layout/layout_overrides.json"
for m in "$@"; do cp "$m" "$OUT/"; done
du -sh "$OUT" | awk '{print "[resources] " $1 " in '"$OUT"'"}'
