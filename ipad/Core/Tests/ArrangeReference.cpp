// Core test helper (round 6 T30): desktop OrcaSlicer 2.5.1's arrange of all plates, written from
// slic3r/GUI/Jobs/ArrangeJob.cpp (prepare_all, init_arrange_params, process, finalize) and GLCanvas3D::ArrangeSettings,
// for the simple scenes the tests use (no locked plates, one filament or no prime tower, nothing unprintable). It runs
// on a copy of the core's model taken before the core arranged, so a test can compare the core's result with 2.5.1's.
#include <cmath>
#include <memory>
#include <mutex>
#include <string>

#include "Core.hpp"
#include "Plater.hpp"
#include "libslic3r/Arrange.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/ModelArrange.hpp"
#include "libslic3r/Print.hpp"

using namespace Slic3r;
using namespace Slic3r::arrangement;

namespace arrange_ref {

struct Settings
{
    float distance        = 0.f;
    bool  enable_rotation = false;
    bool  allow_multi     = true;
    bool  align_to_y      = false;
};

static std::unique_ptr<Model> g_before;

// the model as it is now (before the core's arrange)
void snapshot()
{
    std::lock_guard<std::recursive_mutex> l(orca::Core::get().mutex);
    g_before = std::make_unique<Model>(orca::Plater::get().model());
}

// PartPlateList::preprocess_exclude_areas: the legacy bed_exclude_area boxes (PartPlate::m_exclude_bounding_box, four
// points each) as fixed items on num_plates beds
static void exclude_areas(ArrangePolygons &out, const DynamicPrintConfig &config, int num_plates, float inflation)
{
    const auto *ex = config.option<ConfigOptionPoints>("bed_exclude_area");
    if (!ex) return;
    std::vector<BoundingBoxf> boxes;
    BoundingBoxf group;
    for (size_t i = 0; i < ex->values.size(); ++i) {
        if (i % 4 == 0) group = BoundingBoxf();
        group.merge(ex->values[i]);
        if (i % 4 == 3) boxes.push_back(group);
    }
    for (size_t index = 0; index < boxes.size(); ++index)
        for (int j = 0; j < num_plates; ++j) {
            const BoundingBoxf &bb = boxes[index];
            ArrangePolygon ret;
            ret.poly.contour = Polygon({{scaled(bb.min.x()), scaled(bb.min.y())}, {scaled(bb.max.x()), scaled(bb.min.y())},
                                        {scaled(bb.max.x()), scaled(bb.max.y())}, {scaled(bb.min.x()), scaled(bb.max.y())}});
            ret.translation = Vec2crd(0, 0);
            ret.rotation = 0.f;
            ret.is_virt_object = true;
            ret.bed_idx = j;
            ret.height = 1;
            ret.name = "ExcludedRegion" + std::to_string(index);
            ret.inflation = inflation;
            out.emplace_back(std::move(ret));
        }
}

// 2.5.1's arrange of the snapshot with settings s; returns JSON: per instance the expected and the core's {x, y, rz, bed},
// and the largest differences (mm, degrees)
std::string compare(const Settings &s)
{
    std::lock_guard<std::recursive_mutex> l(orca::Core::get().mutex);
    if (!g_before) return "{\"error\":\"no snapshot\"}";
    orca::Core &core = orca::Core::get();
    orca::Plater &p = orca::Plater::get();
    const DynamicPrintConfig &config = core.full_config();
    PrintConfig print_config;
    print_config.apply(config, true);
    const DynamicPrintConfig &print_preset = core.preset_bundle->prints.get_edited_preset().config;
    const bool seq = print_preset.has("print_sequence") &&
                     print_preset.option<ConfigOptionEnum<PrintSequence>>("print_sequence")->value == PrintSequence::ByObject;

    // init_arrange_params (Print::object_skirt_offset is zero for a plate that was never sliced)
    ArrangeParams params;
    params.clearance_height_to_rod = print_config.extruder_clearance_height_to_rod.value;
    params.clearance_height_to_lid = print_config.extruder_clearance_height_to_lid.value;
    params.clearance_radius = print_config.extruder_clearance_radius.value;
    params.object_skirt_offset = 0;
    params.printable_height = print_config.printable_height.value;
    params.allow_rotations = s.enable_rotation;
    params.nozzle_height = print_config.nozzle_height.value;
    params.align_center = print_config.best_object_pos.value;
    params.allow_multi_materials_on_same_plate = s.allow_multi;
    params.avoid_extrusion_cali_region = false;   // the popup turns it off without a BBL first layer scan
    params.is_seq_print = seq;
    params.min_obj_distance = scaled(s.distance);
    params.align_to_y_axis = s.enable_rotation ? false : s.align_to_y;   // the popup disables it under auto rotation
    if (params.is_seq_print) { params.bed_shrink_x = BED_SHRINK_SEQ_PRINT; params.bed_shrink_y = BED_SHRINK_SEQ_PRINT; }

    // prepare: extruder params and speed table, then prepare_all
    Model::setExtruderParams(config, int(core.preset_bundle->filament_presets.size()));
    Model::setPrintSpeedTable(config, print_config);
    Model model(*g_before);
    ArrangePolygons selected, unselected;
    std::vector<ModelInstance *> inst;
    for (ModelObject *mo : model.objects)
        for (ModelInstance *mi : mo->instances) {
            ArrangePolygon ap = get_instance_arrange_poly(mi, config);
            ap.itemid = int(selected.size());
            selected.emplace_back(std::move(ap));
            inst.push_back(mi);
        }
    exclude_areas(unselected, config, 36, 0);   // MAX_NUM_PLATES

    // process
    update_arrange_params(params, &config, selected);
    update_selected_items_inflation(selected, &config, params);
    update_unselected_items_inflation(unselected, &config, params);
    update_selected_items_axis_align(selected, &config, params);
    Points bedpts = get_shrink_bedpts(&config, params);
    exclude_areas(params.excluded_regions, config, 1, scale_(1));
    params.progressind = [](unsigned, std::string) {};
    arrangement::arrange(selected, unselected, bedpts, params);

    // finalize (no locked plates: the bed index is the plate) with postprocess_arrange_polygon's plate offsets
    const int cols = p.plate_cols();
    std::string out = "{\"items\":[";
    double max_dxy = 0, max_drot = 0;
    int max_bed = 0;
    const Model &actual = p.model();
    for (size_t k = 0; k < selected.size(); ++k) {
        ArrangePolygon &ap = selected[k];
        const int bed = ap.bed_idx;
        max_bed = std::max(max_bed, bed);
        if (bed >= 0) {
            ap.translation(X) += scaled<double>(p.plate_stride_x() * (bed % cols));
            ap.translation(Y) -= scaled<double>(p.plate_stride_y() * (bed / cols));
        }
        inst[k]->apply_arrange_result(ap.translation.cast<double>(), ap.rotation);
        const Vec3d e = inst[k]->get_offset();
        const double erz = inst[k]->get_rotation().z();
        // the same instance in the core's model (objects keep their order there)
        size_t n = 0;
        const ModelInstance *a = nullptr;
        for (const ModelObject *mo : actual.objects)
            for (const ModelInstance *mi : mo->instances) { if (n == k) a = mi; ++n; }
        if (!a) return "{\"error\":\"the core's model has fewer instances\"}";
        const Vec3d c = a->get_offset();
        const double crz = a->get_rotation().z();
        double drot = std::fmod(std::abs(erz - crz), 2 * M_PI);
        drot = std::min(drot, 2 * M_PI - drot) * 180. / M_PI;
        max_dxy = std::max({max_dxy, std::abs(e.x() - c.x()), std::abs(e.y() - c.y())});
        max_drot = std::max(max_drot, drot);
        char buf[256];
        snprintf(buf, sizeof buf, "%s{\"expected\":[%.4f,%.4f,%.3f,%d],\"core\":[%.4f,%.4f,%.3f]}", k ? "," : "", e.x(), e.y(),
                 erz * 180. / M_PI, bed, c.x(), c.y(), crz * 180. / M_PI);
        out += buf;
    }
    char tail[160];
    snprintf(tail, sizeof tail, "],\"max_dxy\":%.5f,\"max_drot\":%.4f,\"beds\":%d,\"min_obj_distance\":%.3f}", max_dxy, max_drot, max_bed + 1,
             unscale<double>(params.min_obj_distance));
    return out + tail;
}

} // namespace arrange_ref
