// See PlateWarnings.hpp. PartPlate's checks are compiled from upstream (tools/extract_functions.py -> PlateWarnings.inc).
#include "PlateWarnings.hpp"

#include <algorithm>
#include <map>
#include <mutex>
#include <set>
#include <sstream>
#include <boost/format.hpp>
#include <boost/log/trivial.hpp>

#include "Core.hpp"
#include "FilamentMap.hpp"
#include "Host.hpp"
#include "Plater.hpp"
#include "Preview.hpp"
#include "PrimeTower.hpp"
#include "Slicer.hpp"
#include "libslic3r/BuildVolume.hpp"
#include "libslic3r/ClipperUtils.hpp"
#include "libslic3r/FilamentMixer.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/Print.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "slic3r/GUI/GUI.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/format.hpp"

using namespace Slic3r;
using namespace Slic3r::GUI;

namespace orca {

bool should_show_semm_buttons();   // Filaments.cpp (Sidebar::should_show_SEMM_buttons)

// the members of PartPlate its checks read
struct PlateWarn : PlateTower
{
    using PlateTower::PlateTower;
    using PlateTower::get_extruders;
    std::vector<int> get_extruders(bool conside_custom_gcode) const
    {
        return PlateTower::get_extruders(conside_custom_gcode, Core::get().full_config(), Core::get().preset_bundle->project_config);
    }
    bool check_filament_printable(const DynamicPrintConfig &config, wxString &error_message);
    bool check_single_extruder_mixed_filament_risk(const DynamicPrintConfig &config, std::string &warning_text) const;
    bool check_mixture_of_pla_and_petg(const DynamicPrintConfig &config);
    bool check_mixture_filament_compatible(const DynamicPrintConfig &config, std::string &error_msg);
    bool check_compatible_of_nozzle_and_filament(const DynamicPrintConfig &config, const std::vector<std::string> &filament_presets, std::string &error_msg);
};

#include "slic3r/GUI/PlateWarnings.inc"

nlohmann::json notices_json(const std::vector<PlateNotice> &notices)
{
    json out = json::array();
    for (const PlateNotice &n : notices)
        out.push_back({{"text", n.text}, {"error", n.error}, {"link", n.link}, {"link_text", n.link_text}, {"object", n.object}, {"instance", n.instance}});
    return out;
}

// GLCanvas3D::is_flushing_matrix_error
static bool flushing_matrix_error(const std::vector<int> &plate_extruders)
{
    if (!should_show_semm_buttons() || plate_extruders.size() < 2) return false;
    const DynamicPrintConfig &project_config = Core::get().preset_bundle->project_config;
    return has_zero_flush_volume_for_used_filaments(project_config.option<ConfigOptionFloats>("flush_volumes_matrix")->values,
                                                    project_config.option<ConfigOptionFloats>("flush_multiplier")->values, plate_extruders);
}

// GLVolumeCollection::check_wipe_tower_outside_state, for the tower of a sliced plate (false: outside)
static bool prime_tower_inside(int plate, const DynamicPrintConfig &config)
{
    Plater &p = Plater::get();
    const Vec3d origin = p.plate_origin(plate);
    auto to_poly = [&](Pointfs points) {
        for (Vec2d &s : points) s += Vec2d(origin.x(), origin.y());
        return Polygon::new_scale(points);
    };
    Polygon printable = to_poly(p.bed_shape());
    if (const auto *areas = config.option<ConfigOptionPointsGroups>("extruder_printable_area"); areas && !areas->values.empty()) {
        Polygons all;
        for (const Vec2ds &a : areas->values)
            if (!a.empty()) all.emplace_back(to_poly(a));
        all = union_(all);
        if (!all.empty()) printable = all.front();
    }
    for (const TowerVolume &t : wipe_tower_volumes())
        if (t.plate == plate) return diff(Polygons{t.bbox.polygon(true)}, Polygons{printable}).empty();
    return true;
}

std::vector<PlateNotice> plate_notices(int plate)
{
    std::vector<PlateNotice> out;
    Plater &p = Plater::get();
    PresetBundle *bundle = Core::get().preset_bundle.get();
    if (!bundle || plate < 0 || plate >= int(p.plates.size()) || p.only_gcode || p.model().objects.empty()) return out;
    const DynamicPrintConfig config = Core::get().full_config();
    PlateWarn pw(plate);
    out = missing_plugin_notices();
    // the desktop starts these programs on the exported G-code; iOS starts none
    if (const auto *scripts = config.option<ConfigOptionStrings>("post_process");
        scripts && std::any_of(scripts->values.begin(), scripts->values.end(), [](const std::string &v) { return v.find_first_not_of(" \t\r\n") != std::string::npos; }))
        out.push_back({"Post-processing scripts cannot run on iPad. The G-code will be exported without them."});

    if (PlateSlice *ps = Slicer::get().current(plate); ps && ps->print && ps->print->is_step_done(psWipeTower) && !prime_tower_inside(plate, config))
        out.push_back({_u8L("The prime tower extends beyond the plate boundary.")});
    if (flushing_matrix_error(pw.get_extruders(true)))
        out.push_back({_u8L("Partial flushing volume set to 0. Multi-color printing may cause color mixing in models. Please readjust flushing settings."),
                       false, false, "flushing", _u8L("Flushing Volume")});
    if (wxString error; !pw.check_filament_printable(config, error))
        out.push_back({std::string(error.ToUTF8()), true, true, bundle->is_bbl_vendor() ? "regroup" : "", _u8L("Click here to regroup")});
    if (!pw.check_mixture_of_pla_and_petg(config))
        out.push_back({_u8L("PLA and PETG filaments detected in the mixture. Adjust parameters according to the Wiki to ensure print quality."), false, false,
                       "https://wiki.bambulab.com/en/filament-acc/filament/h2d-pla-and-petg-mutual-support", _u8L("Click Wiki for help.")});
    std::string text;
    if (pw.check_single_extruder_mixed_filament_risk(config, text)) out.push_back({text});
    text.clear();
    if (!pw.check_compatible_of_nozzle_and_filament(config, bundle->filament_presets, text)) out.push_back({text});
    text.clear();
    if (!pw.check_mixture_filament_compatible(config, text)) out.push_back({text});
    for (PlateNotice &n : out)
        while (!n.text.empty() && n.text.back() == '\n') n.text.pop_back();
    return out;
}

// the multi-extruder checks' text: which filaments leave the area (or the height) their nozzle reaches
static std::string beyond_nozzle_text(const std::map<int, std::vector<std::pair<int, int>>> &infos, bool height, bool bbl, std::set<int> &labels)
{
    std::string text;
    for (const auto &[extruder, errors] : infos) {
        std::set<int> ids;
        for (const auto &[filament, label] : errors) {
            ids.insert(filament + 1);
            labels.insert(label);
        }
        std::string filaments;
        for (int id : ids) filaments += (filaments.empty() ? "" : ", ") + std::to_string(id);
        const std::string name = bbl && extruder < 2 ? (extruder == 0 ? _u8L("left nozzle") : _u8L("right nozzle"))
                                                     : (boost::format(_u8L("Tool %d")) % (extruder + 1)).str();
        if (!text.empty()) text += "\n";
        text += height ? GUI::format(_L_PLURAL("Filament %1% is placed in the %2%, but the generated G-code path exceeds the printable height of the %2%.",
                                               "Filaments %1% are placed in the %2%, but the generated G-code path exceeds the printable height of the %2%.", ids.size()),
                                     filaments, name)
                       : GUI::format(_L_PLURAL("Filament %1% is placed in the %2%, but the generated G-code path exceeds the printable range of the %2%.",
                                               "Filaments %1% are placed in the %2%, but the generated G-code path exceeds the printable range of the %2%.", ids.size()),
                                     filaments, name);
    }
    return text;
}

std::vector<PlateNotice> slice_notices(int plate, PlateSlice &ps)
{
    std::vector<PlateNotice> out;
    GCodeProcessorResult &result = ps.result;
    if (result.moves.empty()) return out;
    Plater &p = Plater::get();
    BuildVolume volume;
    bool bbl = false;
    {
        std::lock_guard<std::recursive_mutex> lock(Core::get().mutex);
        if (plate < 0 || plate >= int(p.plates.size())) return out;
        const Vec3d origin = p.plate_origin(plate);
        Pointfs shape = p.bed_shape();
        for (Vec2d &s : shape) s += Vec2d(origin.x(), origin.y());
        volume = BuildVolume(shape, p.printable_height(), {}, {});
        bbl = Core::get().preset_bundle && Core::get().preset_bundle->is_bbl_vendor();
    }

    // the layers' Z as the preview numbers them (libvgcode::Layers) and the box of the extrusions
    const bool belt = ps.print && ps.print->config().belt_printer.value;
    Transform3d belt_inv = Transform3d::Identity();
    const bool upright = belt && belt_back_transform(*ps.print, result, belt_inv);
    std::vector<float> zs;
    BoundingBoxf3 box;
    for (const GCodeProcessorResult::MoveVertex &m : result.moves) {
        if (m.type != EMoveType::Extrude || m.extrusion_role == erCustom) continue;
        if (m.layer_id >= zs.size()) zs.resize(m.layer_id + 1, m.position.z());
        zs[m.layer_id] = m.position.z();
        if (m.width != 0.f && m.height != 0.f) box.merge(belt ? Vec3d(belt_inv * m.position.cast<double>()) : Vec3d(m.position.cast<double>()));
    }
    if (zs.empty()) return out;
    bool inside = true;
    if (belt && !upright) {   // the machine's own frame: nothing to compare with the plate
    } else if (belt) {
        BoundingBoxf3 bed = volume.bounding_volume();
        bed.offset(1.);
        inside = !box.defined || (bed.contains(box.min) && bed.contains(box.max));
    } else
        inside = volume.all_paths_inside(result, box);
    const double over = double(zs.back()) - double(result.printable_height);
    // a belt's layer Z is the travel of the belt, not a height above the plate
    if (!belt && over >= 1e-6) out.push_back({_u8L("A G-code path goes beyond the max print height."), true});
    if (!inside && (belt || -over >= 1e-6)) out.push_back({_u8L("A G-code path goes beyond plate boundaries."), true});

    // where the texts' objects are now
    auto locate = [&](PlateNotice &n, auto &&is_it) {
        std::lock_guard<std::recursive_mutex> lock(Core::get().mutex);
        const ModelObjectPtrs &objects = p.model().objects;
        for (int oi = 0; oi < int(objects.size()) && n.object < 0; ++oi)
            for (int ii = 0; ii < int(objects[oi]->instances.size()); ++ii)
                if (is_it(*objects[oi]->instances[ii])) {
                    n.object = oi;
                    n.instance = ii;
                    break;
                }
    };
    if (inside && result.conflict_result) {
        const ConflictResult &c = *result.conflict_result;
        const int layer = int(std::upper_bound(zs.begin(), zs.end(), float(c._height)) - zs.begin());
        PlateNotice n{(boost::format(_u8L("Conflicts of G-code paths have been found at layer %d, Z = %.2lfmm. Please separate the conflicted objects farther (%s <-> %s).")) %
                       layer % c._height % c._objName1 % c._objName2).str()};
        if (const auto *inst = reinterpret_cast<const PrintInstance *>(c._obj2); inst && inst->model_instance) {
            const ObjectID id = inst->model_instance->id();
            locate(n, [&](const ModelInstance &mi) { return mi.id() == id; });
        }
        out.push_back(std::move(n));
    }
    for (const bool height : {false, true}) {
        if (!(result.gcode_check_result.error_code & (height ? 2 : 1))) continue;
        std::set<int> labels;
        PlateNotice n{beyond_nozzle_text(height ? result.gcode_check_result.print_height_error_infos : result.gcode_check_result.print_area_error_infos, height, bbl, labels), true};
        if (n.text.empty()) continue;
        if (!height && bbl) {
            n.link = "regroup";
            n.link_text = _u8L("Click here to regroup");
        }
        locate(n, [&](const ModelInstance &mi) { return labels.count(int(mi.get_labeled_id())) > 0; });
        out.push_back(std::move(n));
    }
    if (result.filament_printable_reuslt.has_value()) {
        const std::vector<int> &conflict = result.filament_printable_reuslt.conflict_filament;
        std::string ids;
        for (int f : conflict) ids += (ids.empty() ? "" : " ") + std::to_string(f + 1);
        out.push_back({(boost::format(into_u8(_L_PLURAL("Filament %s cannot be printed directly on the surface of this plate.",
                                                        "Filaments %s cannot be printed directly on the surface of this plate.", conflict.size()))) % ids).str(), true, false,
                       "https://wiki.bambulab.com/en/general/filament-guide-material-table", _u8L("Click for more.")});
    }
    std::lock_guard<std::mutex> l(Slicer::get().result_mutex);
    result.toolpath_outside = !inside;
    return out;
}

} // namespace orca
