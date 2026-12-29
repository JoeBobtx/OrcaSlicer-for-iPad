#!/bin/bash
# Copies Orca's own toolbar/sidebar/tab icons (AGPL-3.0, Vendor/OrcaSlicer/resources/images) into
# the app's asset catalog as vector imagesets with a dark-appearance variant.
#   - Dark variant: upstream's "<name>_dark.svg" when it exists, else the light file.
#   - Both variants get upstream's colour replacements (BitmapCache::load_svg): the light map for
#     light, the dark map for dark, so the icons look exactly as on the desktop in each theme.
# Re-run after a Vendor update; the generated catalog is committed so builds don't need Vendor.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Vendor/OrcaSlicer/resources/images"
DST="$ROOT/App/OrcaSlicerPad/Assets.xcassets/OrcaIcons"

ICONS=(
  # Canvas main toolbar (GLCanvas3D::_init_main_toolbar), in upstream order
  toolbar_open toolbar_add_plate toolbar_orient toolbar_arrange
  instance_add instance_remove split_objects split_parts toolbar_variable_layer_height
  # Gizmo bar (GLGizmosManager::init), in upstream order
  toolbar_move toolbar_rotate toolbar_scale toolbar_flatten toolbar_cut toolbar_meshboolean
  toolbar_support toolbar_seam toolbar_fuzzy_skin_paint mmu_segmentation toolbar_texture_displacement
  toolbar_text svg_part toolbar_measure toolbar_assembly reduce_triangles toolbar_brimears
  # Assembly view toolbar
  toolbar_assemble
  # Main tabs (MainFrame: Home, Prepare, Preview, Device, Project)
  tab_home_active tab_3d_active tab_preview_active tab_monitor_active tab_auxiliary_active
  # Top bar
  topbar_undo topbar_redo topbar_save topbar_open
  # Sidebar (Plater.cpp, ParamsPanel.cpp, Tab.cpp)
  flush_mode_panel_icon match_mode_panel_icon switch_filament_maps
  printer filament process settings edit ams_fila_sync add_filament delete_filament advanced collapse search
  monitor_signal_strong
  custom-gcode_quality custom-gcode_strength custom-gcode_speed custom-gcode_support
  custom-gcode_multi_material custom-gcode_other
  # Move panel's align section (GizmoObjectManipulation: align_* and distribute_*)
  align_x_min align_x_center align_x_max align_y_min align_y_center align_y_max
  align_z_min align_z_center align_z_max distribute_x distribute_y distribute_z
  # the canvas toolbar's Fit button (GLCanvas3D: IC_CANVAS_ZOOM, show_canvas_zoom_button)
  canvas_zoom
  # the canvas toolbar's Section view button (IC_CANVAS_SECTION, IC_CANVAS_SECTION_ACTIVE)
  canvas_section canvas_section_active
  # the painting gizmos' tool types (GLGizmoPainterBase: circle, sphere, triangles, height range, fill, gap fill)
  circle_paint toolbar_modifier_sphere triangle_paint height_range fill_paint gap_fill
  # the flow ratio calibration's Top Surface Pattern list (FlowRateCalibrationDialog)
  param_archimedeanchords param_monotonic
  # the Texture displacement panel (GLGizmoTextureDisplacement::on_render_input_window's image buttons)
  texture_displacement_add texture_displacement_add_negative texture_displacement_brush texture_displacement_face
  texture_displacement_connected_area texture_displacement_select_all texture_displacement_erase_all
  texture_displacement_real_preview texture_displacement_fast_preview texture_displacement_checker
  texture_displacement_distortion texture_displacement_wireframe texture_displacement_move_up texture_displacement_move_down
  texture_displacement_cross texture_displacement_tile_repeat texture_displacement_adjust texture_displacement_map_unwrap
  texture_displacement_map_view texture_displacement_map_model_uv menu_obj_cube menu_obj_cylinder menu_obj_sphere
  menu_mirror_x cog
  # the texture UV editor (GLGizmoTextureDisplacement::render_uv_editor)
  texture_displacement_uv_avg_scale texture_displacement_uv_bg_height texture_displacement_uv_clear_edits
  texture_displacement_uv_cut texture_displacement_uv_frame texture_displacement_uv_join texture_displacement_uv_path
  texture_displacement_uv_seam texture_displacement_uv_select_edge texture_displacement_uv_select_island
  texture_displacement_uv_select_vertex texture_displacement_uv_snap texture_displacement_uv_unjoin
  # the Text tool (GLGizmoEmboss::init_icons) and the menus' Text / SVG items (append_menu_item_add_text / add_svg)
  edit_button delete add_copies save undo make_bold make_unbold make_italic make_unitalic lock_closed lock_open
  align_horizontal_left align_horizontal_center align_horizontal_right align_vertical_top align_vertical_center
  align_vertical_bottom menu_obj_text menu_obj_svg
  # the settings pages' section headings (Tab.cpp new_optgroup icons)
  fuzzy_skin note param_acceleration param_accessory param_adaptive_mesh param_adhension param_advanced
  param_bed_temp param_bridge param_chamber_temp param_cooling_aux_fan param_cooling_exhaust param_cooling_fan
  param_cooling_part_fan param_cooling_specific_layer param_dependencies_presets param_dependencies_printers
  param_extruder_clearance param_extruder_lift_enforcement param_extruder_temp param_filament_for_features
  param_flow_ratio_and_pressure_advance param_flush param_gcode param_infill param_information param_ironing
  param_jerk param_junction_deviation param_layer_height param_line_width param_multi_material
  param_ooze_prevention param_overhang param_overhang_speed param_position param_precision param_printable_space
  param_raft param_resonance_avoidance param_retraction param_retraction_material_change param_seam
  param_settings param_shell param_skirt param_special param_speed param_speed_first param_support
  param_support_filament param_support_tree param_toolchange param_toolchange_multi_extruder param_tower
  param_travel_speed param_volumetric_speed param_wall param_wall_generator param_wall_surface
  param_z_contouring
  # the SVG tool (GLGizmoSVG init_icons: refresh, change file, bake, warning, mirror)
  refresh open burn obj_warning reflection_x reflection_y
  # the object list's icon columns (ObjectDataViewModelNode: variable height, support / colour paint, sinking, editing)
  obj_variable_layer_height objlist_support_painting objlist_color_painting objlist_sinking lock_normal dot
  # the filament panel, flushing volumes, variant switch, Cut connectors and the layer slider's one layer button
  delete_all_filaments menu_filament flush_volumes multi_extruder extruder_sync cut_connectors one_layer_on one_layer_off
  # the Project tab's editor (Auxiliary.cpp: Return, Add File, delete, the file cards' type pictures)
  assemble_return auxiliary_add_file auxiliary_delete_file placeholder_excel placeholder_pdf placeholder_txt
    # T72: the Design tab and its tools
    tab_design_active
    design_arc3pt design_arc_center design_array design_bed design_boolean design_bspline design_c_angle
    design_c_coincident design_c_collinear design_c_concentric design_c_diameter design_c_dist_x design_c_dist_y
    design_c_equal design_c_equal_radius design_c_fix design_c_horizontal design_c_midpoint design_c_parallel
    design_c_perpendicular design_c_radius design_c_sym_h design_c_sym_v design_c_symmetric design_c_tangent
    design_c_vertical design_chamfer design_check design_circle design_circle2pt design_circle3pt design_constrain
    design_construction design_crect design_cut design_delete design_dimension design_draft design_dressup design_edit
    design_ellipse design_ellipse_arc design_export design_extend design_extrude design_eye design_eye_off
    design_filletedge design_hole design_import_mesh design_line design_loft design_mirror design_move design_movedown
    design_moveup design_new design_new_sketch design_offset design_pattern design_plane design_point
    design_polararray design_polygon design_polyline design_rect design_rect_oblique design_rect_rounded
    design_revolve design_rib design_rotate design_scale design_select design_shell design_sketch design_slot
    design_slot_arc design_step design_surface design_svg design_sweep design_tangentarc design_text design_thicken
    design_thread design_trim design_zoom
)

# BitmapCache::load_svg colour replacements (light: always; dark: dark_mode branch).
light_map() {
  sed -e 's/"#0x00AE42"/"#009688"/g' -e 's/"#00FF00"/"#52c7b8"/g'
}
dark_map() {
  sed -e 's/"#0x00AE42"/"#009688"/g' \
      -e 's/"#262E30"/"#EFEFF0"/g' -e 's/"#323A3D"/"#B3B3B5"/g' -e 's/"#808080"/"#818183"/g' \
      -e 's/"#CECECE"/"#54545B"/g' -e 's/"#6B6B6B"/"#818182"/g' -e 's/"#909090"/"#FFFFFF"/g' \
      -e 's/"#00FF00"/"#FF0000"/g' -e 's/"#009688"/"#00675b"/g' -e 's/"#F1F1F1"/"#36363B"/g' \
      -e 's/#DBDBDB/#4A4A51/g' -e 's/#F0F0F1/#333337/g' -e 's/#262E30/#EFEFF0/g' -e 's/#949494/#7C8282/g'
}

[ -d "$SRC" ] || { echo "missing $SRC (symlink Vendor/OrcaSlicer from the main checkout)"; exit 1; }
rm -rf "$DST"
mkdir -p "$DST"
cat > "$DST/Contents.json" <<'EOF'
{
  "info" : { "author" : "xcode", "version" : 1 }
}
EOF
cat > "$ROOT/App/OrcaSlicerPad/Assets.xcassets/Contents.json" <<'EOF'
{
  "info" : { "author" : "xcode", "version" : 1 }
}
EOF

# The canvas toolbar's round buttons (canvas_zoom, canvas_section*) are drawn on the 3D view with their
# own disc. As bar items on the iPad's glass the disc goes and the view box crops to the glyph, so it
# reads at the bar's glyph size; the active state is the glyph in Orca's teal instead of a teal disc.
bar_crop() {
  sed -E -e 's#<circle cx="17(\.5)?" cy="17(\.5)?" r="17(\.5)?"[^>]*/>##' \
         -e 's#width="36" height="36" viewBox="0 0 36 36"#width="24" height="24" viewBox="5 5.5 24 24"#'
}
is_bar_icon() { case "$1" in canvas_zoom|canvas_section|canvas_section_active) return 0 ;; esac; return 1; }
active_teal() { if [ "$1" = canvas_section_active ]; then sed -e 's/#ffffff/#009688/g'; else cat; fi; }

# Contrast on the iPad (T80). Upstream's dark icons are mid-grey (#b6b6b6) and dark teal, drawn for a mouse user close to
# the screen: here the grey becomes the desktop's dark-mode text colour and the teal upstream's own light teal.
# The line icons' idle grey (#949494, 3:1 on white and less on a header) goes darker on light and lighter on dark.
light_contrast() { sed -e 's/#949494/#6B6B6B/g'; }
dark_contrast() { sed -e 's/#b6b6b6/#EFEFF0/g' -e 's/#7C8282/#C8C8CA/g' -e 's/#009688/#52c7b8/g' -e 's/#00675b/#52c7b8/g'; }
# The canvas toolbar's glyphs are hairlines (1 unit of a 40-unit box, half a point at the bar's size): an outline in the
# glyph's own colour makes them about 0.9 pt, in light and dark mode.
is_tool_icon() { case "$1" in toolbar_*|split_*|mmu_segmentation) return 0 ;; esac; return 1; }
bolder() {
  if is_tool_icon "$1"; then sed -E -e '/none/!s/fill:(#[0-9a-fA-F]{6})/fill:\1;stroke:\1;stroke-width:.8/g'; else cat; fi
}

for n in "${ICONS[@]}"; do
  [ -f "$SRC/$n.svg" ] || { echo "missing icon $n.svg"; exit 1; }
  set_dir="$DST/$n.imageset"
  mkdir -p "$set_dir"
  dark_src="$SRC/$n.svg"; [ -f "$SRC/${n}_dark.svg" ] && dark_src="$SRC/${n}_dark.svg"
  if is_bar_icon "$n"; then
    active_teal "$n" < "$SRC/$n.svg" | light_map | bar_crop > "$set_dir/$n.svg"
    active_teal "$n" < "$dark_src" | dark_map | dark_contrast | bar_crop > "$set_dir/${n}_dark.svg"
  else
    light_map < "$SRC/$n.svg" | light_contrast | bolder "$n" > "$set_dir/$n.svg"
    dark_map < "$dark_src" | dark_contrast | bolder "$n" > "$set_dir/${n}_dark.svg"
  fi
  cat > "$set_dir/Contents.json" <<EOF
{
  "images" : [
    { "filename" : "$n.svg", "idiom" : "universal" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ], "filename" : "${n}_dark.svg", "idiom" : "universal" }
  ],
  "info" : { "author" : "xcode", "version" : 1 },
  "properties" : { "preserves-vector-representation" : true }
}
EOF
done
echo "imported ${#ICONS[@]} icons into ${DST#$ROOT/}"
