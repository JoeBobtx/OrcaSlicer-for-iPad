// Arrange and auto-orient: ports of the desktop ArrangeJob / OrientJob (slic3r/GUI/Jobs) and the PartPlateList
// pre/post-processing they use. They run on the engine thread, reporting progress events.
#include <algorithm>
#include <numeric>
#include <set>

#include <boost/format.hpp>

#include "Arrange.hpp"
#include "Core.hpp"
#include "Host.hpp"
#include "Plater.hpp"
#include "PrimeTower.hpp"
#include "ImexPlate.hpp"
#include "Slicer.hpp"
#include "libslic3r/Arrange.hpp"
#include "libslic3r/BuildVolume.hpp"
#include "libslic3r/ExclusionVolumeGeometry.hpp"
#include "libslic3r/GCode/WipeTower.hpp"
#include "libslic3r/IMEXArrange.hpp"
#include "libslic3r/ClipperUtils.hpp"
#include "libslic3r/LocalesUtils.hpp"
#include "libslic3r/ModelArrange.hpp"
#include "libslic3r/Orient.hpp"
#include "libslic3r/Print.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/format.hpp"

using namespace Slic3r;
using namespace Slic3r::arrangement;

namespace orca {

static constexpr int MAX_PLATES = 36;   // PartPlateList::MAX_PLATES_COUNT

static void notify(const std::string &text) { Host::event("toast", {{"text", text}}); }

// PartPlate::get_real_print_seq: the plate's print_sequence, the global one when it has none (or "default")
static PrintSequence plate_real_print_seq(int plate, bool *same_as_global = nullptr)
{
    const DynamicPrintConfig &cfg = Core::get().preset_bundle->prints.get_edited_preset().config;
    const PrintSequence global = cfg.has("print_sequence") ? cfg.option<ConfigOptionEnum<PrintSequence>>("print_sequence")->value : PrintSequence::ByDefault;
    const Plate &pl = Plater::get().plates[plate];
    PrintSequence seq = pl.config.has("print_sequence") ? pl.config.opt_enum<PrintSequence>("print_sequence") : PrintSequence::ByDefault;
    if (seq == PrintSequence::ByDefault) seq = global;
    if (same_as_global) *same_as_global = seq == global;
    return seq;
}

// ---- GLCanvas3D::ArrangeSettings (2.5.1): the Arrange options popup (_render_arrange_menu) without its drawing

static ArrangeSettings g_settings_fff, g_settings_fff_seq_print;
static bool            g_settings_loaded = false;
static std::string     g_settings_printer;   // the printer arrange_settings_printer_changed last saw

// GLCanvas3D::load_arrange_settings: the keys _render_arrange_menu writes, with their per-mode postfix
static void load_arrange_settings()
{
    AppConfig &cfg = *Core::get().app_config;
    auto load_float = [&](const char *key, float &out) {
        std::string value = cfg.get("arrange", key);
        size_t parsed = 0;
        double number = string_to_double_decimal_point(value, &parsed);
        if (parsed > 0) out = float(number);
    };
    auto load_bool = [&](const char *key, bool &out) {
        std::string value = cfg.get("arrange", key);
        if (!value.empty()) out = (value == "1" || value == "true");
    };
    load_float("min_object_distance_fff", g_settings_fff.distance);
    load_float("min_object_distance_fff_seq_print", g_settings_fff_seq_print.distance);
    load_bool("enable_rotation_fff", g_settings_fff.enable_rotation);
    load_bool("enable_rotation_fff_seq_print", g_settings_fff_seq_print.enable_rotation);
    // these two keys carry no postfix, so the one stored value covers both FFF modes
    load_bool("allow_multi_materials_on_same_plate", g_settings_fff.allow_multi_materials_on_same_plate);
    load_bool("allow_multi_materials_on_same_plate", g_settings_fff_seq_print.allow_multi_materials_on_same_plate);
    load_bool("avoid_extrusion_cali_region", g_settings_fff.avoid_extrusion_cali_region);
    load_bool("avoid_extrusion_cali_region", g_settings_fff_seq_print.avoid_extrusion_cali_region);
    g_settings_fff_seq_print.is_seq_print = true;
    g_settings_loaded = true;
}

// GUI_App::global_print_sequence() == ByObject
static bool global_seq_print()
{
    const DynamicPrintConfig &cfg = Core::get().preset_bundle->prints.get_edited_preset().config;
    return cfg.has("print_sequence") && cfg.option<ConfigOptionEnum<PrintSequence>>("print_sequence")->value == PrintSequence::ByObject;
}

ArrangeSettings &arrange_settings()
{
    if (!g_settings_loaded) load_arrange_settings();
    return global_seq_print() ? g_settings_fff_seq_print : g_settings_fff;
}

// the edited printer's printer_structure is i3 (Sidebar::update_presets and the popup's Reset)
static bool printer_is_i3()
{
    const auto *opt = Core::get().preset_bundle->printers.get_edited_preset().config.option<ConfigOptionEnum<PrinterStructure>>("printer_structure");
    return opt && opt->value == PrinterStructure::psI3;
}

void arrange_settings_printer_changed()
{
    arrange_settings().align_to_y_axis = printer_is_i3();
    g_settings_printer = Core::get().preset_bundle->printers.get_edited_preset().name;
}

void arrange_settings_check_printer()
{
    if (!Core::get().preset_bundle) return;
    if (Core::get().preset_bundle->printers.get_edited_preset().name != g_settings_printer) arrange_settings_printer_changed();
}

// the popup shows "Avoid extrusion calibration region" only for a BBL printer with first layer scan (micro Lidar)
static bool shows_avoid_cali_region()
{
    Core &core = Core::get();
    const ConfigOption *op = core.preset_bundle->printers.get_edited_preset().config.option("scan_first_layer");
    return core.preset_bundle->is_bbl_vendor() && op && op->getBool();
}

// what every drawn frame of the popup does to the settings besides drawing: the hidden calibration option is off, and
// Align to Y axis is off (and disabled) while auto rotation is on
static void popup_frame_rules(ArrangeSettings &s)
{
    if (!shows_avoid_cali_region()) s.avoid_extrusion_cali_region = false;
    if (s.enable_rotation) s.align_to_y_axis = false;
}

static json options_state()
{
    ArrangeSettings &s = arrange_settings();
    popup_frame_rules(s);
    const bool seq = global_seq_print();
    return {{"title", _u8L("Arrange options")},
            {"mode", seq ? "fff_seq_print" : "fff"},
            {"distance", s.distance},
            {"distance_slider", {{"min", 0.0}, {"max", 100.0}, {"format", "%5.2f"}, {"step", 0.05}}},   // the slider's range; typed values may pass 100
            {"enable_rotation", s.enable_rotation},
            {"allow_multi_materials_on_same_plate", s.allow_multi_materials_on_same_plate},
            {"avoid_extrusion_cali_region", s.avoid_extrusion_cali_region},
            {"show_avoid_extrusion_cali_region", shows_avoid_cali_region()},
            {"align_to_y_axis", s.align_to_y_axis},
            {"align_to_y_axis_enabled", !s.enable_rotation},
            {"labels", {{"spacing", _u8L("Spacing")},
                        {"auto_spacing", _u8L("0 means auto spacing.")},
                        {"enable_rotation", _u8L("Auto rotate for arrangement")},
                        {"allow_multi_materials_on_same_plate", _u8L("Allow multiple materials on same plate")},
                        {"avoid_extrusion_cali_region", _u8L("Avoid extrusion calibration region")},
                        {"align_to_y_axis", _u8L("Align to Y axis")},
                        {"arrange", _u8L("Arrange")},
                        {"reset", _u8L("Reset")}}}};
}

static std::string postfix() { return global_seq_print() ? "_fff_seq_print" : "_fff"; }

// the popup's controls, in its order (a set of both auto rotate and align to Y turns rotation on first, so align stays off)
static json options_set(const json &a)
{
    AppConfig &cfg = *Core::get().app_config;
    ArrangeSettings &s = arrange_settings();
    if (a.contains("distance")) {   // Spacing slider and its input box: no upper limit, at least 0
        s.distance = std::max(0.f, a["distance"].get<float>());
        cfg.set("arrange", "min_object_distance" + postfix(), float_to_string_decimal_point(s.distance));
    }
    if (a.contains("enable_rotation")) {
        s.enable_rotation = a["enable_rotation"].get<bool>();
        cfg.set("arrange", "enable_rotation" + postfix(), s.enable_rotation);
    }
    if (a.contains("allow_multi_materials_on_same_plate")) {
        s.allow_multi_materials_on_same_plate = a["allow_multi_materials_on_same_plate"].get<bool>();
        cfg.set("arrange", "allow_multi_materials_on_same_plate", s.allow_multi_materials_on_same_plate);
    }
    if (a.contains("avoid_extrusion_cali_region") && shows_avoid_cali_region()) {
        s.avoid_extrusion_cali_region = a["avoid_extrusion_cali_region"].get<bool>();
        cfg.set("arrange", "avoid_extrusion_cali_region", s.avoid_extrusion_cali_region);
    }
    popup_frame_rules(s);
    if (a.contains("align_to_y_axis") && !s.enable_rotation)   // not stored: the printer sets it (printer_structure i3)
        s.align_to_y_axis = a["align_to_y_axis"].get<bool>();
    cfg.save();
    return options_state();
}

// the popup's Reset button: defaults, align to Y for an i3 printer, the stored keys erased
static json options_reset(const json &)
{
    AppConfig &cfg = *Core::get().app_config;
    ArrangeSettings &s = arrange_settings();
    const bool seq = global_seq_print();
    s = ArrangeSettings{};
    if (seq) s.is_seq_print = true;
    s.align_to_y_axis = printer_is_i3();
    cfg.erase("arrange", "min_object_distance" + postfix());
    cfg.erase("arrange", "enable_rotation" + postfix());
    cfg.erase("arrange", "allow_multi_materials_on_same_plate");
    cfg.erase("arrange", "avoid_extrusion_cali_region");
    cfg.save();
    return options_state();
}

// ArrangeJob.cpp init_arrange_params (2.5.4), from the current mode's ArrangeSettings; with only_plate the plate's own
// print sequence as PREPARE_STATE_MENU (PartPlate::get_real_print_seq)
static ArrangeParams init_arrange_params(const DynamicPrintConfig &full, bool only_plate, int plate)
{
    Plater &p = Plater::get();
    const ArrangeSettings &settings = arrange_settings();
    ArrangeParams params;
    PrintConfig pc;
    pc.apply(full, true);
    // Print::object_skirt_offset of the plate's print (zero until it has been applied once)
    double object_skirt_offset = 0;
    if (PlateSlice *ps = Slicer::get().slice(only_plate ? plate : p.current_plate); ps && ps->print && !ps->print->objects().empty())
        object_skirt_offset = std::get<0>(ps->print->object_skirt_offset());
    params.clearance_height_to_rod = pc.extruder_clearance_height_to_rod.value;
    params.clearance_height_to_lid = pc.extruder_clearance_height_to_lid.value;
    params.clearance_dist_to_rod = pc.extruder_clearance_dist_to_rod.value;
    params.clearance_radius = pc.extruder_clearance_radius.value + object_skirt_offset * 2;
    params.object_skirt_offset = object_skirt_offset;
    params.printable_height = pc.printable_height.value;
    params.allow_rotations = settings.enable_rotation;
    params.nozzle_height = pc.nozzle_height.value;
    params.align_center = pc.best_object_pos.value;
    params.allow_multi_materials_on_same_plate = settings.allow_multi_materials_on_same_plate;
    params.avoid_extrusion_cali_region = settings.avoid_extrusion_cali_region;
    params.is_seq_print = settings.is_seq_print;
    params.min_obj_distance = scaled(settings.distance);
    params.align_to_y_axis = settings.align_to_y_axis;
    if (pc.belt_printer.value) {
        const BeltRotationAxis axis = pc.belt_slice_rotation.value;
        const double angle = pc.belt_slice_rotation_angle.value;
        const bool tilted = (axis == BeltRotationAxis::X || axis == BeltRotationAxis::Y) && std::abs(angle) > EPSILON;
        params.is_belt = true;
        params.belt_axis = axis == BeltRotationAxis::Y ? 0 : 1;
        params.belt_reversed = tilted && ((axis == BeltRotationAxis::Y) != (angle < 0.));
        params.belt_tilt_slope = tilted ? float(1. / std::tan(Geometry::deg2rad(std::clamp(std::abs(angle), 5., 90.)))) : 0.f;
    }
    if (only_plate) {
        bool same_as_global = true;
        params.is_seq_print = plate_real_print_seq(plate, &same_as_global) == PrintSequence::ByObject;
        // the plate's own sequence makes the spacing setting invalid: auto
        if (!same_as_global) params.min_obj_distance = 0;
    }
    if (params.is_seq_print) { params.bed_shrink_x = BED_SHRINK_SEQ_PRINT; params.bed_shrink_y = BED_SHRINK_SEQ_PRINT; }
    params.compacted_tower = !params.is_seq_print && wipe_tower_sparse_layers_skipped(pc);
    return params;
}

// set_arrange_polygon_bed_exclusion_extruders (ArrangeJob.cpp): the nozzles that print an item on a plate, so only their
// own collision volumes keep it out; none listed means every volume counts
static void set_exclusion_extruders(ArrangePolygon &polygon, const ModelObject &object, int plate, const DynamicPrintConfig &config)
{
    polygon.bed_exclusion_extruder_ids.clear();
    if (active_bed_exclude_volume_mode(config) == BedExcludeVolumeMode::Shared) return;
    auto *nozzles = config.option<ConfigOptionFloats>("nozzle_diameter");
    const size_t extruder_count = nozzles ? nozzles->size() : 0;
    if (extruder_count == 0) return;
    auto &bundle = *Core::get().preset_bundle;
    const PlateTower tower(plate);
    if (bundle.is_bbl_vendor() && is_auto_filament_map_mode(tower.get_real_filament_map_mode(bundle.project_config))) return;
    std::set<int> ids;
    for (const auto &m : tower.get_object_filament_extruders(object, bundle.project_config, extruder_count)) ids.insert(int(m.second));
    polygon.bed_exclusion_extruder_ids.assign(ids.begin(), ids.end());
}

// set_arrange_polygon_bed_exclusion_extruders_for_all_plates: an item that may land on any plate
static void set_exclusion_extruders_all_plates(ArrangePolygon &polygon, const ModelObject &object, const DynamicPrintConfig &config)
{
    std::set<int> ids;
    for (int i = 0; i < int(Plater::get().plates.size()); ++i) {
        set_exclusion_extruders(polygon, object, i, config);
        if (polygon.bed_exclusion_extruder_ids.empty()) return;
        ids.insert(polygon.bed_exclusion_extruder_ids.begin(), polygon.bed_exclusion_extruder_ids.end());
    }
    polygon.bed_exclusion_extruder_ids.assign(ids.begin(), ids.end());
}

// ArrangeJob::prepare_belt_regions: the belt purge prism's strip and the brim's edges stay free on every plate
static void belt_regions(ArrangePolygons &unselected, const ArrangePolygons &selected, const DynamicPrintConfig &config,
                         const ArrangeParams &params, int num_plates)
{
    if (!params.is_belt || params.is_seq_print) return;
    const BoundingBoxf bed = get_extents(config.option<ConfigOptionPoints>("printable_area")->values);
    std::vector<BoundingBoxf> regions;
    std::set<int> filaments;
    for (const ArrangePolygons *items : {&selected, static_cast<const ArrangePolygons *>(&unselected)})
        for (const ArrangePolygon &ap : *items)
            if (!ap.is_virt_object) filaments.insert(ap.extrude_ids.begin(), ap.extrude_ids.end());
    if (config.opt_bool("enable_belt_purge_tower") && filaments.size() > 1) {
        const int islands = int(filaments.size()) - 1;
        const double width = std::max(config.opt_float("belt_purge_tower_width"), 2. * islands - 1.) + 1.;
        BoundingBoxf strip = bed;
        if (params.belt_axis == 1) strip.min.x() = std::max(bed.min.x(), bed.max.x() - width);
        else strip.min.y() = std::max(bed.min.y(), bed.max.y() - width);
        regions.push_back(strip);
    }
    const double brim = config.opt_enum<BrimType>("brim_type") == btNoBrim ? 0. :
        config.opt_float("brim_width") + config.opt_float("brim_object_gap") + config.opt_float("extra_brim_width") - 1.;
    if (brim > 0.) {
        regions.emplace_back(bed.min, Vec2d(bed.min.x() + brim, bed.max.y()));
        regions.emplace_back(Vec2d(bed.max.x() - brim, bed.min.y()), bed.max);
        regions.emplace_back(bed.min, Vec2d(bed.max.x(), bed.min.y() + brim));
        regions.emplace_back(Vec2d(bed.min.x(), bed.max.y() - brim), bed.max);
    }
    for (int j = 0; j < num_plates; ++j)
        for (size_t i = 0; i < regions.size(); ++i) {
            ArrangePolygon ap;
            ap.poly.contour = scaled(regions[i]).polygon();
            ap.translation = Vec2crd(0, 0);
            ap.rotation = 0.f;
            ap.is_virt_object = true;
            ap.bed_idx = j;
            ap.height = 1;
            ap.name = "BeltRegion" + std::to_string(i);
            unselected.emplace_back(std::move(ap));
        }
}

// is_belt_purge_prism: made from the arranged parts, so arrange neither moves it nor packs around it
static bool is_belt_purge_prism(const ModelObject &mo)
{
    const ConfigOption *opt = mo.config.option("belt_purge_tower_object");
    return opt && opt->getBool();
}

// PartPlateList::preprocess_exclude_areas: the wrapping detection area, the collision volumes (per nozzle or shared) and
// the excluded bed areas as fixed items on every plate
static void exclude_areas(ArrangePolygons &unselected, const DynamicPrintConfig &config, int num_plates, float inflation = 0)
{
    auto *wrapping_on = config.option<ConfigOptionBool>("enable_wrapping_detection");
    auto *wrapping = config.option<ConfigOptionPoints>("wrapping_exclude_area");
    if (wrapping_on && wrapping_on->value && wrapping && !wrapping->values.empty()) {
        Polygon poly;
        for (const Vec2d &v : wrapping->values) poly.append({scale_(v.x()), scale_(v.y())});
        for (int j = 0; j < num_plates; ++j) {
            ArrangePolygon ret;
            ret.poly.contour = poly;
            ret.translation = Vec2crd(0, 0);
            ret.rotation = 0.f;
            ret.is_virt_object = true;
            ret.bed_idx = j;
            ret.height = 1;
            ret.name = "WrappingRegion";
            ret.inflation = inflation;
            unselected.emplace_back(std::move(ret));
        }
    }
    if (has_bed_exclude_volumes(config)) {
        const bool shared = active_bed_exclude_volume_mode(config) == BedExcludeVolumeMode::Shared;
        const auto by_extruder = get_bed_excluded_regions_by_extruder(config);
        for (size_t e = 0; e < (shared ? std::min<size_t>(1, by_extruder.size()) : by_extruder.size()); ++e)
            for (size_t r = 0; r < by_extruder[e].size(); ++r) {
                const BedExcludeRegion &region = by_extruder[e][r];
                if (!region.is_collision_volume() || region.polygon.points.size() < 3 ||
                    (region.has_z_range && region.z_max <= region.z_min + EPSILON)) continue;
                for (int j = 0; j < num_plates; ++j) {
                    ArrangePolygon ret;
                    ret.poly.contour = bed_exclusion_arrange_polygon(region.polygon);
                    ret.translation = Vec2crd::Zero();
                    ret.rotation = 0.;
                    ret.is_virt_object = true;
                    ret.is_bed_exclusion = true;
                    ret.bed_exclusion_extruder_id = shared ? -1 : int(e);
                    ret.bed_idx = j;
                    ret.height = std::max(0., region.z_max - region.z_min);
                    ret.z_min = region.z_min;
                    ret.z_max = region.z_max;
                    ret.has_z_range = region.has_z_range;
                    ret.name = "BedExclusionVolume" + std::to_string(e) + "_" + std::to_string(r);
                    ret.inflation = inflation;
                    unselected.emplace_back(std::move(ret));
                }
            }
    }
    auto *ex = Core::get().preset_bundle->printers.get_edited_preset().config.option<ConfigOptionPoints>("bed_exclude_area");
    if (!ex) return;
    // iOS (r3-core fix): bed_exclude_area is a list of rectangles, four points each, and a trailing partial group is
    // ignored (PartPlate::calc_bounding_boxes -> m_exclude_bounding_box). One box around all the points covered the
    // whole bed for printers with several zones (the Qidi Plus4 has two), so arrange put every object on its own plate.
    std::vector<BoundingBoxf> boxes;
    BoundingBoxf group;
    for (size_t i = 0; i < ex->values.size(); ++i) {
        if (i % 4 == 0) group = BoundingBoxf();
        group.merge(ex->values[i]);
        if (i % 4 == 3) boxes.push_back(group);
    }
    for (size_t index = 0; index < boxes.size(); ++index) {
        const BoundingBoxf &bb = boxes[index];
        Polygon ap({{scaled(bb.min.x()), scaled(bb.min.y())}, {scaled(bb.max.x()), scaled(bb.min.y())},
                    {scaled(bb.max.x()), scaled(bb.max.y())}, {scaled(bb.min.x()), scaled(bb.max.y())}});
        for (int j = 0; j < num_plates; j++) {
            ArrangePolygon ret;
            ret.poly.contour = ap;
            ret.translation = Vec2crd(0, 0);
            ret.rotation = 0.f;
            ret.is_virt_object = true;
            ret.bed_idx = j;
            ret.height = 1;
            ret.name = "ExcludedRegion" + std::to_string(index);
            ret.inflation = inflation;
            unselected.emplace_back(std::move(ret));
        }
    }
}

// PartPlateList::preprocess_arrange_polygon: an item's plate as the arranger's bed index, in plate-local coordinates
static void to_plate_local(Plater &p, ArrangePolygon &ap, int plate)
{
    const int cols = p.plate_cols();
    ap.bed_idx = plate;
    ap.row = plate / cols;
    ap.col = plate % cols;
    ap.translation(X) -= scaled<double>(p.plate_stride_x() * ap.col);
    ap.translation(Y) += scaled<double>(p.plate_stride_y() * ap.row);
}

static json arrange(const json &a)
{
    Core &core = Core::get();
    Plater &p = Plater::get();
    Model &model = p.model();
    const bool only_plate = a.contains("plate");
    const int cur = a.value("plate", p.current_plate);
    p.update_plates();
    const DynamicPrintConfig &config = core.full_config();
    ArrangePolygons selected, unselected, unprintable, locked_items;
    std::vector<ModelInstance *> sel_inst, unsel_inst, unprint_inst, locked_inst;

    if (only_plate && p.plates[cur].locked) {
        notify(_u8L("This plate is locked.\nCannot auto-arrange on this plate."));
        return p.state();
    }
    p.take_snapshot("Arrange");   // Plater::arrange, before the job locks anything
    // ArrangeJob::prepare_all: a plate whose own print sequence is not the global one stays as it is, locked for the
    // arrange and unlocked in finalize (m_uncompatible_plates)
    std::vector<int> uncompatible;
    if (!only_plate)
        for (int i = 0; i < int(p.plates.size()); ++i) {
            bool same_as_global = true;
            plate_real_print_seq(i, &same_as_global);
            if (!p.plates[i].locked && !same_as_global) { p.plates[i].locked = true; uncompatible.push_back(i); }
        }
    struct Unlock {
        Plater &p; std::vector<int> &plates;
        void release() { for (int i : plates) if (i < int(p.plates.size())) p.plates[i].locked = false; plates.clear(); }
        ~Unlock() { release(); }
    } unlock{p, uncompatible};
    Model::setExtruderParams(config, int(core.preset_bundle->filament_presets.size()));
    { PrintConfig pc; pc.apply(config, true); Model::setPrintSpeedTable(config, pc); }
    ArrangeParams params = init_arrange_params(config, only_plate, cur);

    bool selected_is_locked = false;
    for (int oi = 0; oi < int(model.objects.size()); ++oi) {
        ModelObject *mo = model.objects[oi];
        if (is_belt_purge_prism(*mo)) continue;
        for (int ii = 0; ii < int(mo->instances.size()); ++ii) {
            ModelInstance *mi = mo->instances[ii];
            ArrangePolygon ap = get_instance_arrange_poly(mi, config);
            if (only_plate) set_exclusion_extruders(ap, *mo, cur, config);
            else set_exclusion_extruders_all_plates(ap, *mo, config);
            int plate = p.plate_of(oi, ii);
            if (only_plate) {
                // ArrangeJob::prepare_partplate + preprocess_arrange_polygon_other_locked
                bool in_plate = plate == cur;
                if (in_plate || !mi->printable) {
                    auto &cont = mi->printable ? selected : unprintable;
                    (mi->printable ? sel_inst : unprint_inst).push_back(mi);
                    ap.itemid = int(cont.size());
                    cont.emplace_back(std::move(ap));
                } else {
                    if (plate >= 0) to_plate_local(p, ap, plate); else ap.bed_idx = MAX_PLATES;
                    ap.itemid = int(locked_items.size());
                    locked_items.emplace_back(std::move(ap));
                    locked_inst.push_back(mi);
                }
            } else {
                // ArrangeJob::prepare_all + preprocess_arrange_polygon
                bool locked = plate >= 0 && p.plates[plate].locked;
                if (locked) {
                    selected_is_locked = true;
                    to_plate_local(p, ap, plate);
                    ap.itemid = int(locked_items.size());
                    locked_items.emplace_back(std::move(ap));
                    locked_inst.push_back(mi);
                } else {
                    auto &cont = mi->printable ? selected : unprintable;
                    (mi->printable ? sel_inst : unprint_inst).push_back(mi);
                    ap.itemid = int(cont.size());
                    cont.emplace_back(std::move(ap));
                }
            }
        }
    }
    if (selected.empty()) {
        notify(selected_is_locked ? _u8L("All the selected objects are on a locked plate.\nCannot auto-arrange these objects.")
                                  : _u8L("No arrangeable objects are selected."));
        unlock.release();
        return p.state();
    }
    const int region_plates = only_plate ? 1 : MAX_PLATES;
    add_wipe_towers_for_arrange(unselected, selected, only_plate, cur, params);   // ArrangeJob::prepare_wipe_tower
    exclude_areas(unselected, config, region_plates);
    belt_regions(unselected, selected, config, params, region_plates);
    // ArrangeJob::prepare_imex_zones: the primary carriage's zone and the collision strips of each plate's mode
    ImexArrangeInput imex_input;
    if (only_plate) imex_input.beds.push_back(imex_arrange_zones(cur));
    else
        for (int i = 0; i < int(p.plates.size()); ++i)
            if (!p.plates[i].locked) imex_input.beds.push_back(imex_arrange_zones(i));
    imex_input.adds_plates = !only_plate;
    imex_input.read_config(config);

    // ArrangeJob::check_unprintable
    for (size_t k = 0; k < selected.size();) {
        if (selected[k].poly.area() < 0.001 || selected[k].height > params.printable_height + BuildVolume::SceneEpsilon) {
            if (selected[k].poly.area() < 0.001) notify((boost::format(_u8L("Object %s has zero size and can't be arranged.")) % selected[k].name).str());
            unprintable.push_back(selected[k]);
            unprint_inst.push_back(sel_inst[k]);
            selected.erase(selected.begin() + k);
            sel_inst.erase(sel_inst.begin() + k);
        } else
            ++k;
    }
    for (size_t k = 0; k < selected.size(); ++k) selected[k].itemid = int(k);
    // ArrangeJob::process
    const DynamicPrintConfig *cfg = &config;
    update_arrange_items(selected, unselected, cfg, params);
    Points bedpts = get_shrink_bedpts(cfg, params);
    const ImexArranger imex(imex_input, params, bedpts);
    bedpts = imex.bed_shape();
    imex.add_keep_outs(unselected);
    // process: preprocess_exclude_areas(params.excluded_regions, ..., 1, scale_(1)), the excluded areas once more as the
    // arranger's fixed regions
    exclude_areas(params.excluded_regions, config, 1, scale_(1));
    const size_t total = selected.size();
    params.progressind = [total](unsigned n, std::string name) {
        Host::event("progress", {{"text", GUI::format(_u8L("Arranging %1%"), name)}, {"percent", total ? int(n * 100 / total) : 100}});
    };
    const ArrangePolygons before = imex.active() ? selected : ArrangePolygons();
    arrangement::arrange(selected, unselected, bedpts, params);
    imex.finish(selected, before, unselected, params);
    // arrangement::arrange writes each result back at its item's index and sets itemid to the packing order (libnest2d's
    // first-fit renumbers it), so a result belongs to the instance at the same index; the desktop binds each item to its
    // instance with ArrangePolygon::setter. Round 5b: round 5a looked the instance up by itemid, so objects of different
    // sizes took each other's places and overlapped (a G-code path conflict on the slice).
    std::vector<std::pair<ArrangePolygon, ModelInstance *>> sel;
    for (size_t k = 0; k < selected.size(); ++k) sel.push_back({selected[k], sel_inst[k]});

    // ArrangeJob::finalize: bed index -> plate (skipping locked plates, creating plates as needed), then plate offsets
    int beds = 0;
    bool unpackable = false;
    std::vector<int> plate_of_bed;
    for (auto &[ap, mi] : sel) {
        if (ap.bed_idx < 0) { unpackable = true; continue; }
        if (only_plate) {
            // postprocess_bed_index_for_current_plate
            ap.bed_idx = ap.bed_idx == 0 ? cur : int(p.plates.size());
        } else {
            // postprocess_bed_index_for_selected
            for (size_t i = 0; i < p.plates.size(); ++i) {
                if (p.plates[i].locked) ap.bed_idx += 1;
                else if (ap.bed_idx <= int(i)) break;
            }
        }
        beds = std::max(beds, ap.bed_idx);
    }
    // create plates for the beds beyond the last one (PartPlateList::create_plate keeps existing objects in place)
    if (beds >= int(p.plates.size())) p.resize_plates(std::min(beds + 1, MAX_PLATES));
    const int cols = p.plate_cols();
    auto post = [&](ArrangePolygon &ap) {   // PartPlateList::postprocess_arrange_polygon
        if (ap.bed_idx == -1) {
            ap.bed_idx = int(p.plates.size());
            BoundingBox apbox = get_extents(ap.transformed_poly());
            ap.translation(X) = 0.5 * apbox.size()[0];
            ap.translation(Y) = scaled<double>(p.bed_box().size().y()) - 0.5 * apbox.size()[1];
        }
        ap.row = ap.bed_idx / cols;
        ap.col = ap.bed_idx % cols;
        ap.translation(X) += scaled<double>(p.plate_stride_x() * ap.col);
        ap.translation(Y) -= scaled<double>(p.plate_stride_y() * ap.row);
    };
    for (auto &[ap, mi] : sel) {
        post(ap);
        int bed = ap.bed_idx;
        ap.bed_idx = 0;   // the translation already holds the plate offset
        mi->apply_arrange_result(ap.translation.cast<double>(), ap.rotation);   // scaled, it unscales
        mi->arrange_order = ap.itemid;
        (void) bed;
    }
    // unprintable items go past the last plate
    for (size_t k = 0; k < unprintable.size(); ++k) {
        ArrangePolygon ap = unprintable[k];
        ap.bed_idx = beds + 1;
        post(ap);
        unprint_inst[k]->apply_arrange_result(ap.translation.cast<double>(), ap.rotation);
    }
    for (ModelObject *mo : model.objects) { mo->invalidate_bounding_box(); mo->ensure_on_bed(); }
    // rebuild_plates_after_arrangement: drop trailing empty, unlocked plates
    p.update_plates();
    if (!only_plate)
        while (p.plates.size() > 1 && p.plates.back().instances.empty() && !p.plates.back().locked) p.resize_plates(p.plates.size() - 1);
    Host::event("progress", {{"text", ""}, {"percent", 100}});
    if (unpackable) notify(_u8L("Arranging complete, but some items were not able to be arranged. Reduce spacing and try again."));
    unlock.release();   // finalize: unlock the plates prepare_all locked
    p.changed();
    return p.state();
}

// OrientJob: selected objects (or the current plate's)
static json orient(const json &a)
{
    Core &core = Core::get();
    Plater &p = Plater::get();
    Model &model = p.model();
    const DynamicPrintConfig &config = core.full_config();
    std::set<int> objs;
    if (a.contains("plate")) {
        for (auto &[o, i] : p.plates[a["plate"].get<int>()].instances) objs.insert(o);
    } else
        for (auto &s : p.selection) objs.insert(s.obj);
    if (objs.empty()) for (int o = 0; o < int(model.objects.size()); ++o) objs.insert(o);
    p.take_snapshot("Orient");
    orientation::OrientMeshs selected, unselected;
    for (int oi : objs) {
        ModelObject *obj = model.objects[oi];
        for (int ii = 0; ii < int(obj->instances.size()); ++ii) {
            int plate = p.plate_of(oi, ii);
            if (plate >= 0 && p.plates[plate].locked) continue;
            ModelInstance *instance = obj->instances[ii];
            orientation::OrientMesh om;
            om.name = obj->name;
            om.mesh = obj->mesh();
            om.overhang_angle = obj->config.has("support_threshold_angle") ? obj->config.opt_int("support_threshold_angle") : config.opt_int("support_threshold_angle");
            if (config.has("fan_direction") && config.has("auxiliary_fan")) {
                FanDirection dir = config.option<ConfigOptionEnum<FanDirection>>("fan_direction")->value;
                if (dir == FanDirection::fdUndefine || !config.opt_bool("auxiliary_fan")) om.cooling_direction = {0, 0, 0};
                else if (dir == FanDirection::fdRight) { om.cooling_direction = {1, 0, 0}; om.has_cooling_fan = true; }
                else { om.cooling_direction = {-1, 0, 0}; om.has_cooling_fan = true; }
            }
            om.setter = [instance](const orientation::OrientMesh &r) {
                instance->rotate(r.rotation_matrix);
                instance->rotate(r.rotation_matrix_vertical);
                instance->get_object()->invalidate_bounding_box();
                instance->get_object()->ensure_on_bed();
            };
            (obj->printable ? selected : unselected).emplace_back(std::move(om));
        }
    }
    orientation::OrientParams params;
    params.min_volume = core.app_config->get("orient", "min_area") != "1";
    const size_t count = selected.size();
    params.progressind = [count](unsigned st, std::string name) {
        Host::event("progress", {{"text", GUI::format(_u8L("Orienting %1%"), name)}, {"percent", count ? int(st * 100 / count) : 100}});
    };
    orientation::orient(selected, unselected, params);
    for (auto &m : selected) m.apply();
    Host::event("progress", {{"text", ""}, {"percent", 100}});
    p.changed();
    return p.state();
}

// Plater::center_selection / "Center" in the object menu: the object to its plate's centre
static json center(const json &a)
{
    Plater &p = Plater::get();
    ModelObject *mo = p.model().objects.at(a.at("obj").get<int>());
    p.take_snapshot("Center");
    for (int ii = 0; ii < int(mo->instances.size()); ++ii) {
        int plate = std::max(0, p.plate_of(a["obj"].get<int>(), ii));
        BoundingBoxf3 pb = p.plate_box(plate), bb = mo->instance_bounding_box(ii);
        Vec3d d = pb.center() - bb.center();
        mo->instances[ii]->set_offset(mo->instances[ii]->get_offset() + Vec3d(d.x(), d.y(), 0));
    }
    mo->invalidate_bounding_box();
    p.changed();
    return p.state();
}

// FillBedJob::process for more than 100 items: the copies go to the empty cells of a grid, what is placed stays put
static void fill_grid(ArrangePolygons &m_selected, const ArrangePolygons &m_unselected, int plate)
{
    Plater &p = Plater::get();
    const Vec3d o3 = p.plate_origin(plate);
    const Vec2d origin(o3.x(), o3.y());
    std::vector<BoundingBoxf> occupied;   // world coordinates
    auto occupy = [&](const ArrangePolygon &ap, const Vec2d &shift) {
        BoundingBox bbox = get_extents(ap.transformed_poly());
        bbox.offset(std::max<coord_t>(0, ap.inflation));
        BoundingBoxf box(unscale(bbox.min), unscale(bbox.max));
        box.translate(shift);
        occupied.push_back(box);
    };
    for (const ArrangePolygon &fixed : m_unselected) {
        if (fixed.bed_idx != 0 || fixed.is_extrusion_cali_object) continue;
        if (fixed.is_bed_exclusion && std::none_of(m_selected.begin(), m_selected.end(),
                                                   [&](const ArrangePolygon &item) { return bed_exclusion_applies(item, fixed); })) continue;
        occupy(fixed, origin);
    }
    for (const ArrangePolygon &existing : m_selected)
        if (existing.priority != 0 && existing.bed_idx == 0) occupy(existing, Vec2d::Zero());

    // Plater::get_empty_cells
    const Vec2f step = unscaled<float>(get_extents(m_selected.front().poly).size()) +
                       Vec2f(m_selected.front().brim_width, m_selected.front().brim_width);
    const BoundingBoxf3 volume = p.plate_box(plate);
    const double eps = BuildVolume::SceneEpsilon;
    const BoundingBoxf bbox(Vec2d(volume.min.x() - eps, volume.min.y() - eps), Vec2d(volume.max.x() + eps, volume.max.y() + eps));
    std::vector<Vec2f> cells;
    for (float x = step(0) / 2 + bbox.min.x(); x < bbox.max.x() - step(0) / 2; x += step(0))
        for (float y = step(1) / 2 + bbox.min.y(); y < bbox.max.y() - step(1) / 2; y += step(1)) {
            const BoundingBoxf cell(Vec2d(x - step(0) / 2, y - step(1) / 2), Vec2d(x + step(0) / 2, y + step(1) / 2));
            if (std::none_of(occupied.begin(), occupied.end(), [&](const BoundingBoxf &box) { return box.overlap(cell); })) cells.emplace_back(x, y);
        }
    size_t next = 0;
    for (ArrangePolygon &item : m_selected) {
        if (item.priority != 0) continue;
        if (next < cells.size()) {
            item.translation = scaled<coord_t>(cells[next++]);
            item.bed_idx = 0;
        } else
            item.bed_idx = arrangement::UNARRANGED;
    }
}

// FillBedJob (instances): copies of the selected object fill the free area of its plate, then the plate is arranged
static json fill_bed(const json &a)
{
    Core &core = Core::get();
    Plater &p = Plater::get();
    Model &model = p.model();
    int obj_idx = -1, sel_id = 0;
    for (const SelItem &s : p.selection) { obj_idx = s.obj; sel_id = std::max(0, s.inst); break; }
    if (obj_idx < 0 || obj_idx >= int(model.objects.size())) return p.state();
    ModelObject *model_object = model.objects[obj_idx];
    if (model_object->instances.empty()) return p.state();
    p.update_plates();
    const int cur_plate = std::max(0, p.plate_of(obj_idx, sel_id));
    p.current_plate = cur_plate;   // select_plate_by_obj
    const DynamicPrintConfig &global_config = core.full_config();
    Model::setExtruderParams(global_config, int(core.preset_bundle->filament_presets.size()));
    ArrangeParams params = init_arrange_params(global_config, true, cur_plate);
    const BoundingBoxf3 pb3 = p.plate_box(cur_plate);
    const BoundingBox plate_bb(Point(scaled(pb3.min.x()), scaled(pb3.min.y())), Point(scaled(pb3.max.x()), scaled(pb3.max.y())));

    ArrangePolygons m_selected, m_unselected, m_locked;
    std::vector<ModelInstance *> sel_inst;
    for (size_t oidx = 0; oidx < model.objects.size(); ++oidx) {
        ModelObject *mo = model.objects[oidx];
        for (size_t inst_idx = 0; inst_idx < mo->instances.size(); ++inst_idx) {
            const bool selected = int(oidx) == obj_idx;
            ArrangePolygon ap = get_instance_arrange_poly(mo->instances[inst_idx], global_config);
            set_exclusion_extruders(ap, *mo, cur_plate, global_config);
            const BoundingBox ap_bb = ap.transformed_poly().contour.bounding_box();
            ap.name = mo->name;
            if (selected && mo->instances[inst_idx]->printable) {
                ++ap.priority;
                ap.itemid = int(m_selected.size());
                m_selected.emplace_back(ap);
                sel_inst.push_back(mo->instances[inst_idx]);
            } else if (plate_bb.contains(ap_bb)) {
                to_plate_local(p, ap, cur_plate);
                ap.bed_idx = 0;
                ap.itemid = int(m_unselected.size());
                m_unselected.emplace_back(ap);
            } else {
                ap.bed_idx = MAX_PLATES;
                ap.itemid = int(m_locked.size());
                m_locked.emplace_back(ap);
            }
        }
    }
    if (m_selected.empty()) return p.state();
    exclude_areas(params.excluded_regions, global_config, 1, scale_(1));
    exclude_areas(m_unselected, global_config, 1);
    add_wipe_towers_for_arrange(m_unselected, m_selected, true, cur_plate, params);
    Points bedpts = get_bed_shape(global_config);

    const double sc = scaled<double>(1.) * scaled(1.);
    auto polys = offset_ex(m_selected.front().poly, params.min_obj_distance / 2);
    ExPolygon poly = polys.empty() ? m_selected.front().poly : polys.front();
    const double poly_area = poly.area() / sc;
    const double unsel_area = std::accumulate(m_unselected.begin(), m_unselected.end(), 0.,
                                              [&](double s, const auto &ap) {
        // a volume of another nozzle takes no room from these copies
        const bool counts = ap.bed_idx == 0 && (!ap.is_bed_exclusion || bed_exclusion_applies(m_selected.front(), ap));
        return s + counts * ap.poly.area(); }) / sc;
    const double fixed_area = unsel_area + m_selected.size() * poly_area;
    const double bed_area = Slic3r::Polygon{bedpts}.area() / sc;
    const int needed_items = poly_area > 0 ? int((bed_area - fixed_area) / poly_area) : 0;
    ArrangePolygon template_ap = get_instance_arrange_poly(model_object->instances[sel_id], global_config);
    set_exclusion_extruders(template_ap, *model_object, cur_plate, global_config);
    for (int i = 0; i < needed_items; ++i) {
        ArrangePolygon ap = template_ap;
        ap.poly = m_selected.front().poly;
        ap.bed_idx = MAX_PLATES;
        ap.itemid = -1;
        m_selected.emplace_back(ap);
    }
    p.take_snapshot("Fill bed");

    // process
    update_arrange_params(params, &global_config, m_selected);
    update_selected_items_inflation(m_selected, &global_config, params);
    update_unselected_items_inflation(m_unselected, &global_config, params);
    bedpts = get_shrink_bedpts(&global_config, params);   // after the inflation, which may give back part of the bed margin
    bool do_stop = false;
    params.stopcondition = [&do_stop]() { return do_stop; };
    const size_t status_range = m_selected.size();
    params.progressind = [status_range](unsigned st, std::string str) {
        if (st > 0) Host::event("progress", {{"text", GUI::format(_u8L("Filling %1%"), str)}, {"percent", int(st * 100 / status_range)}});
    };
    params.on_packed = [&do_stop](const ArrangePolygon &ap) { do_stop = ap.bed_idx > 0 && ap.priority == 0; };
    params.do_final_align = !core.preset_bundle->is_bbl_vendor();
    if (m_selected.size() > 100) fill_grid(m_selected, m_unselected, cur_plate);   // too many for the arranger
    else arrangement::arrange(m_selected, m_unselected, bedpts, params);

    // finalize: the copies that found room become instances
    const int added_cnt = std::accumulate(m_selected.begin(), m_selected.end(), 0, [](int s, auto &ap) { return s + int(ap.priority == 0 && ap.bed_idx == 0); });
    if (added_cnt > 0) {
        const int cols = p.plate_cols();
        const double offset_base = 0.05 * std::max(p.bed_box().size().x(), p.bed_box().size().y());   // get_size_proportional_to_max_bed_size
        double offset = offset_base;
        for (size_t k = 0; k < m_selected.size(); ++k) {
            ArrangePolygon &ap = m_selected[k];
            if (ap.bed_idx != 0) continue;
            ap.bed_idx = cur_plate;
            ap.row = ap.bed_idx / cols;
            ap.col = ap.bed_idx % cols;
            if (m_selected.size() <= 100) {   // the grid's cells are already in the scene's coordinates
                ap.translation(X) += scaled<double>(p.plate_stride_x() * ap.col);
                ap.translation(Y) -= scaled<double>(p.plate_stride_y() * ap.row);
            }
            if (k < sel_inst.size()) {   // an existing instance, at its index (itemid is the packing order now, see arrange)
                sel_inst[k]->apply_arrange_result(ap.translation.cast<double>(), ap.rotation);
            } else {
                ModelInstance *model_instance = model_object->instances.back();
                const Vec3d offset_vec = model_instance->get_offset() + Vec3d(offset, offset, 0.0);
                ModelInstance *ni = model_object->add_instance(offset_vec, model_instance->get_scaling_factor(), model_instance->get_rotation(),
                                                               model_instance->get_mirror());
                ni->apply_arrange_result(ap.translation.cast<double>(), ap.rotation);
                offset += offset_base;
            }
        }
        model_object->invalidate_bounding_box();
        model_object->ensure_on_bed();
        p.changed();
        Host::event("progress", {{"text", ""}, {"percent", 100}});
        return p.state();   // the positions are final (2.5.4): the desktop no longer arranges the plate again
    }
    Host::event("progress", {{"text", ""}, {"percent", 100}});
    p.changed();
    return p.state();
}

// iOS (round 5b, a check for the tests and the app): instances whose footprints (the 2D convex hull, as the arranger
// sees it, without brim) overlap, with the overlap's area in mm2; each pair once
static json overlaps(const json &)
{
    Plater &p = Plater::get();
    const Model &m = p.model();
    struct Item { int obj, inst; Polygon hull; };
    std::vector<Item> items;
    for (int o = 0; o < int(m.objects.size()); ++o)
        for (int i = 0; i < int(m.objects[o]->instances.size()); ++i)
            items.push_back({o, i, m.objects[o]->instances[i]->convex_hull_2d()});
    json out = json::array();
    for (size_t a = 0; a < items.size(); ++a)
        for (size_t b = a + 1; b < items.size(); ++b) {
            const double mm2 = unscaled(unscaled(Slic3r::area(intersection(Polygons{items[a].hull}, Polygons{items[b].hull}))));
            if (mm2 > 0.01)
                out.push_back({{"a", {items[a].obj, items[a].inst}}, {"b", {items[b].obj, items[b].inst}}, {"area", mm2}});
        }
    return {{"overlaps", out}, {"instances", items.size()}};
}

static Commands reg({
    {"arrange.overlaps", overlaps},   // iOS, round 5b
    {"arrange.options", [](const json &) { return options_state(); }},   // round 6 T30: the Arrange options popup
    {"arrange.options.get", [](const json &) { return options_state(); }},
    {"arrange.options.set", options_set},
    {"arrange.options.reset", options_reset},
    {"arrange", arrange},
    {"fill_bed", fill_bed},
    {"orient", orient},
    {"object.center", center},
});

} // namespace orca
