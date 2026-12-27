#include "Preview.hpp"

#include <GLES3/gl3.h>
#include <android/log.h>
#include <cstring>

#include "Core.hpp"
#include "Host.hpp"
#include "Plater.hpp"
#include "PrimeTower.hpp"
#include "Realistic.hpp"
#include "Slicer.hpp"
#include "libvgcode/include/Viewer.hpp"
#include "slic3r/GUI/LibVGCode/LibVGCodeWrapper.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/format.hpp"
#include "libslic3r/BeltTransform.hpp"
#include "libslic3r/Color.hpp"
#include "libslic3r/Print.hpp"
#include "libslic3r/Utils.hpp"
#include <boost/nowide/cstdio.hpp>
#include <boost/filesystem.hpp>
#include <boost/log/trivial.hpp>
#include <fstream>

using namespace Slic3r;
using json = nlohmann::json;

namespace orca {

Preview &Preview::get()
{
    static Preview p;
    return p;
}

static std::string view_type_string(libvgcode::EViewType view_type);

// ORCA (GCodeViewer.cpp view_type_config_map): stable, locale independent names used to persist a view type in the
// application config
static const std::vector<std::pair<std::string, libvgcode::EViewType>> &view_type_config_map()
{
    using V = libvgcode::EViewType;
    static const std::vector<std::pair<std::string, V>> map = {
        {"summary", V::Summary},
        {"feature_type", V::FeatureType},
        {"color_print", V::ColorPrint},
        {"speed", V::Speed},
        {"actual_speed", V::ActualSpeed},
        {"acceleration", V::Acceleration},
        {"jerk", V::Jerk},
        {"height", V::Height},
        {"width", V::Width},
        {"volumetric_flow_rate", V::VolumetricFlowRate},
        {"actual_volumetric_flow_rate", V::ActualVolumetricFlowRate},
        {"layer_time_linear", V::LayerTimeLinear},
        {"layer_time_logarithmic", V::LayerTimeLogarithmic},
        {"fan_speed", V::FanSpeed},
        {"temperature", V::Temperature},
        {"pressure_advance", V::PressureAdvance},
    };
    return map;
}

static std::string view_type_to_config_name(libvgcode::EViewType type)
{
    for (const auto &[name, value] : view_type_config_map())
        if (value == type) return name;
    return std::string();
}

static bool view_type_from_config_name(const std::string &name, libvgcode::EViewType &type)
{
    for (const auto &[config_name, value] : view_type_config_map())
        if (config_name == name) { type = value; return true; }
    return false;
}

std::vector<std::pair<std::string, std::string>> Preview::default_view_type_choices()
{
    std::vector<std::pair<std::string, std::string>> choices = {{"auto", _u8L("Automatic")}, {"last", _u8L("Last used")}};
    for (const auto &[name, type] : view_type_config_map()) choices.push_back({name, view_type_string(type)});
    return choices;
}

// GCodeViewer::apply_default_view_type: a fixed view type, the one picked last ("last"), or the automatic choice ("auto",
// the default): Filament for multi material prints, Line Type for single material ones. Only (re)applied when it
// actually changes, so a view type picked by hand survives a reslice. select_view_type: set_view_type only.
void Preview::apply_default_view_type(const std::string &preference, const std::string &last)
{
    std::string key = preference;
    libvgcode::EViewType type = libvgcode::EViewType::FeatureType;
    if (preference == "last") {
        if (!view_type_from_config_name(last, type)) type = libvgcode::EViewType::FeatureType;
    } else if (!view_type_from_config_name(preference, type)) {
        // "auto", or an unknown value written by a newer version
        const bool multi_material = m_viewer->get_used_extruders_count() > 1;
        type = multi_material ? libvgcode::EViewType::ColorPrint : libvgcode::EViewType::FeatureType;
        key = multi_material ? "auto_multi_material" : "auto_single_material";
    }
    if (m_applied_default_view_type_key == key) return;
    m_applied_default_view_type_key = key;
    m_viewer->set_view_type(type);
}

// iOS: libvgcode applies its pending updates (the colours and the colour ranges after a view type, time mode, role or
// option change: update_colors / update_color_ranges) only when it renders. The Metal renderer draws from its data
// without rendering it, so the legend's scales and the toolpaths' colours stayed those of the load (T32: a shown Travel
// left the Speed scale without the travel feedrates). Render once through the null GL: no GL work, the updates applied.
// Android draws with libvgcode's render() every frame (Preview::render), which applies them there.
void Preview::apply_viewer_updates()
{
#if defined(__APPLE__)
    if (!m_viewer || m_viewer->get_vertices_count() == 0) return;
    static const libvgcode::Mat4x4 identity = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
    m_viewer->render(identity, identity);
#endif
}

void Preview::gl_created()
{
    std::lock_guard<std::mutex> l(m_mutex);
    m_viewer = std::make_unique<libvgcode::Viewer>();
    try {
        m_viewer->init(reinterpret_cast<const char *>(glGetString(GL_VERSION)));
    } catch (const std::exception &ex) {
        __android_log_print(ANDROID_LOG_ERROR, "orcacore", "libvgcode init: %s", ex.what());
    }
    m_loaded_id = ~0u;
    m_loaded_plate = -1;
    m_has_data = false;
    m_pending = true;
    m_applied_default_view_type_key.clear();   // GCodeViewer::init applies the default view type again
}

// iOS: the viewer without a GL context. libvgcode's init only creates GL objects (null GL on iOS, Core/ios/nullgl);
// its data and layer logic then work as on Android, and the Metal backend draws from them.
void Preview::ensure_viewer()
{
    std::lock_guard<std::mutex> l(m_mutex);
    if (m_viewer) return;
    m_viewer = std::make_unique<libvgcode::Viewer>();
    try {
        m_viewer->init("OpenGL ES 3.0");
    } catch (const std::exception &ex) {
        __android_log_print(ANDROID_LOG_ERROR, "orcacore", "libvgcode init: %s", ex.what());
    }
    m_loaded_id = ~0u;
    m_loaded_plate = -1;
    m_has_data = false;
    m_pending = true;
    m_applied_default_view_type_key.clear();   // GCodeViewer::init applies the default view type again
}

json Preview::info_locked()
{
    std::lock_guard<std::mutex> l(m_mutex);
    return info();
}

void Preview::slice_invalidated()
{
    m_invalidated = true;
    m_pending = true;
    if (m_has_data) Host::event("redraw", json::object());   // the app's display link may be paused
}

// T65, GCodeViewer::load_as_gcode for belt printers: the designed (upright) view takes the toolpaths back into model space
// with the belt's inverse (mesh rotation, shear, axis remap). false: the machine's own frame is shown.
bool belt_back_transform(const Print &print, const GCodeProcessorResult &result, Transform3d &belt_inv)
{
    belt_inv = BeltTransformPipeline::build_gcode_back_transform(print.config());
    // positions are stored as gcode Z + belt_z_origin (the purge advance the start G-code's G92 Z0 bakes in): taken off
    // before the linear inverse, which would mix it into the designed Y
    if (result.belt_z_origin != 0.0f)
        belt_inv = belt_inv * Transform3d(Eigen::Translation3d(Vec3d(0.0, 0.0, -double(result.belt_z_origin))));
    if (belt_inv.matrix().isApprox(Transform3d::Identity().matrix())) return false;
    // The inverse has the shape and the orientation, not the object's place on the belt or the slicing lift: the object
    // body's box is anchored by its min corner onto the upright model's box (the space the shells are drawn in).
    BoundingBoxf3 model_bb;
    for (const PrintObject *po : print.objects())
        for (const ModelInstance *mi : po->model_object()->instances)
            model_bb.merge(po->model_object()->instance_bounding_box(*mi));
    // moves mapped clearly outside the model (bridges over the chevron gap, a belt entry purge) do not count, as long as
    // the rest keeps half of the moves
    constexpr double ANCHOR_CLIP_MARGIN_MM = 10.0;
    constexpr double ANCHOR_CLIP_MIN_KEEP  = 0.5;
    BoundingBoxf3 tp_bb_clip, tp_bb_full;
    size_t n_filtered = 0, n_clip = 0;
    const double y_lo = model_bb.defined ? model_bb.min.y() - ANCHOR_CLIP_MARGIN_MM : -1e30;
    const double y_hi = model_bb.defined ? model_bb.max.y() + ANCHOR_CLIP_MARGIN_MM :  1e30;
    // supports, skirt, brim and wipe tower are not part of the model and reach past it
    auto is_object_body = [](ExtrusionRole r) {
        return r != erSupportMaterial && r != erSupportMaterialInterface && r != erSupportTransition && r != erSkirt && r != erBrim &&
               r != erWipeTower;
    };
    auto accumulate = [&](bool body_only) {
        tp_bb_clip = BoundingBoxf3();
        tp_bb_full = BoundingBoxf3();
        n_filtered = n_clip = 0;
        for (const GCodeProcessorResult::MoveVertex &mv : result.moves)
            if (mv.type == EMoveType::Extrude && mv.layer_id >= 1 && (!body_only || is_object_body(mv.extrusion_role))) {
                ++n_filtered;
                const Vec3d p = belt_inv * mv.position.cast<double>();
                tp_bb_full.merge(p);
                if (p.y() >= y_lo && p.y() <= y_hi) {
                    tp_bb_clip.merge(p);
                    ++n_clip;
                }
            }
    };
    accumulate(true);
    if (n_filtered == 0) accumulate(false);   // a support-only plate
    const BoundingBoxf3 &tp_bb =
        tp_bb_clip.defined && n_filtered > 0 && double(n_clip) >= ANCHOR_CLIP_MIN_KEEP * double(n_filtered) ? tp_bb_clip : tp_bb_full;
    if (model_bb.defined && tp_bb.defined) belt_inv = Transform3d(Eigen::Translation3d(model_bb.min - tp_bb.min)) * belt_inv;
    return true;
}

// GCodeViewer::get_layers_zs: on a belt the slicer's layer Z, not the height a tilted layer's last extrusion ended at
std::vector<float> Preview::layers_zs() const { return m_belt_layer_zs.empty() ? m_viewer->get_layers_zs() : m_belt_layer_zs; }

// GCodeViewer::load: tool colors from the filaments, color print colors, then the converted result
void Preview::load()
{
    int plate = m_plate;
    std::lock_guard<std::mutex> rl(Slicer::get().result_mutex);
    // the draw thread (main) only tries the engine lock: a command or a question waiting for the app's answer may
    // hold it (round 5), and the main thread is the one that answers. Busy: load on a later frame.
    std::unique_lock<std::recursive_mutex> lock(Core::get().mutex, std::try_to_lock);
    if (!lock.owns_lock()) { m_pending = true; return; }
    PlateSlice *ps = Slicer::get().slice(plate);
    // round 5b: GUI_Preview::load_print_as_fff loads the G-code preview only while the plate's slice result is valid
    // (or a G-code file is previewed), and an invalidating change resets the shown toolpaths (reset_gcode_toolpaths).
    // A tick change only marks the result invalid, so toolpaths already loaded stay. Round 5a showed a changed plate's
    // old toolpaths (deleted objects, no skirt) until the next slice.
    const Plater &p = Plater::get();
    const bool current = ps && ps->valid && (p.only_gcode || (plate < int(p.plates.size()) && p.plates[plate].slice_valid));
    const bool reset = m_invalidated.exchange(false);
    // T65: the belt's designed view is baked into the loaded toolpaths, so a toggle converts the result again
    const bool same_result = ps && m_loaded_plate == plate && m_loaded_id == ps->result_id && m_has_data;
    const bool same = same_result && (!m_belt_view || m_last_belt_designed == m_belt_designed);
    if (!ps || !ps->valid || (!current && (reset || !same_result))) {
        lock.unlock();
        const bool had = m_has_data;
        if (m_has_data) m_viewer->reset();
        m_has_data = false;
        m_belt_view = false;
        m_belt_layer_zs.clear();
        m_loaded_plate = plate;
        if (had) Host::event("preview", info());   // the legend goes with the toolpaths (GCodeViewer::reset)
        return;
    }
    if (same) return;
    std::vector<std::string> tool_colors, color_print_colors;
    std::string default_view_type, last_view_type;
    bool top_layer_only = true;
    {
        if (auto *fc = Core::get().full_config().option<ConfigOptionStrings>("filament_colour")) tool_colors = fc->values;
        // GCodeViewer::load: what the legend needs besides the viewer
        LegendData &d = m_legend;
        d.custom_gcodes.clear();
        auto &pcg = Plater::get().model().plates_custom_gcodes;
        if (auto it = pcg.find(plate); it != pcg.end()) d.custom_gcodes = it->second.gcodes;   // get_curr_plate_custom_gcodes
        d.nozzles = int(Core::get().full_config().option<ConfigOptionFloats>("nozzle_diameter")->size());
        d.only_gcode = p.only_gcode;
        // GUI_Preview::load_print_as_fff: with custom G-codes on the plate, the colour print colours are the filament
        // colours, the ColorChange colours (Plater::get_colors_for_color_print) and grey for pause print / custom G-code
        if (!d.custom_gcodes.empty()) {
            color_print_colors = tool_colors;
            for (const CustomGCode::Item &code : d.custom_gcodes)
                if (code.type == CustomGCode::ColorChange) color_print_colors.emplace_back(code.color);
            color_print_colors.push_back("#808080");
        }
        // T32: GCodeViewer::apply_default_view_type's preferences
        default_view_type = Core::get().app_config->get("preview_default_view_type");
        last_view_type = Core::get().app_config->get("preview_last_view_type");
        // T34: GCodeViewer::load's "seq_top_layer_only" (AppConfig default "1"): the moves slider runs over the top shown
        // layer only, the layers below it greyed while the slider is short of the end
        top_layer_only = Core::get().app_config->get_bool("seq_top_layer_only");
        // T33: Preview::update_layers_slider -> IMSlider::SetDrawMode(curr_plate->get_real_print_seq() == ByObject)
        m_sequential = sequential_plate(plate);
    }
    lock.unlock();
    {
        LegendData &d = m_legend;
        const GCodeProcessorResult &r = ps->result;
        d.stats = r.print_statistics;
        d.diameters = r.filament_diameters;
        d.densities = r.filament_densities;
        d.extruders_count = r.filaments_count;
        d.filename = ps->gcode_path.empty() ? r.filename : ps->gcode_path;
        d.lines_ends = r.lines_ends;
        d.counts.fill(0);
        for (auto &t : d.times) t.fill(0.f);
        d.distances.fill(0.f);
        for (const GCodeProcessorResult::MoveVertex &move : r.moves) {
            if (move.internal_only) continue;
            const size_t move_type = size_t(move.type);
            if (move_type < d.counts.size()) {
                ++d.counts[move_type];
                for (size_t mode = 0; mode < move.time.size() && mode < d.times[move_type].size(); ++mode) d.times[move_type][mode] += move.time[mode];
                if (move.type == EMoveType::Retract || move.type == EMoveType::Unretract) d.distances[move_type] += std::fabs(move.delta_extruder);
                else d.distances[move_type] += move.travel_dist;
            }
        }
        if (ps->print) {
            const PrintStatistics &st = ps->print->print_statistics();
            d.total_weight = st.total_weight;
            d.total_used_filament = st.total_used_filament;
            d.total_cost = st.total_cost;
        }
        d.settings_ids = r.settings_ids;   // m_settings_ids
    }
    if (tool_colors.empty()) tool_colors.push_back("#FFFFFF");
    // T65: the belt view; a toggle keeps the layers slider's span by index (Preview::refresh_belt_view), as the layers' Z
    // values differ between the two views
    const libvgcode::Interval old_layers = m_viewer->get_layers_view_range();
    m_belt_view = ps->result.belt_tilt_angle > 0.f;
    const bool is_belt = m_belt_view && ps->print && ps->print->config().belt_printer.value;
    Transform3d belt_inv = Transform3d::Identity();
    const bool apply_belt = is_belt && m_belt_designed && belt_back_transform(*ps->print, ps->result, belt_inv);
    m_belt_transform = apply_belt ? belt_inv : Transform3d::Identity();
    m_nozzle_axis = apply_belt ? Vec3d(BeltTransformPipeline::build_rotation_matrix(ps->print->config()).row(2).transpose()) : Vec3d(Vec3d::UnitZ());
    libvgcode::GCodeInputData data = libvgcode::convert(ps->result, tool_colors, color_print_colors, *m_viewer, apply_belt ? &belt_inv : nullptr);
    m_viewer->reset_default_extrusion_roles_colors();
    m_viewer->load(std::move(data));
    // the layers' print Z, numbered as libvgcode::convert numbers the layers
    m_belt_layer_zs.clear();
    if (is_belt) {
        unsigned int src_layer_id = std::numeric_limits<unsigned int>::max();
        for (size_t i = 1; i < ps->result.moves.size(); ++i) {
            const GCodeProcessorResult::MoveVertex &mv = ps->result.moves[i];
            if (mv.layer_id != src_layer_id) {
                src_layer_id = mv.layer_id;
                m_belt_layer_zs.emplace_back(float(mv.print_z));
            }
        }
        if (m_belt_layer_zs.size() != m_viewer->get_layers_count()) m_belt_layer_zs.clear();
    }
    if (m_viewer->is_top_layer_only_view_range() != top_layer_only) m_viewer->toggle_top_layer_only_view_range();
#if defined(__APPLE__)
    // libvgcode 2.5.1, GLES build: reset() keeps m_settings_used_for_ranges (that line sits in the #else branch of
    // ENABLE_OPENGL_ES), so update_color_ranges kept the first loaded result's colour scales for every later result while
    // the role and option visibility stayed the same (T32: a reslice showed the previous slice's Speed / Width / Layer Time
    // scales). A visibility change makes it recompute: flip role None, apply, flip it back (applied by the
    // apply_viewer_updates below). The desktop (GL build) resets the cache in GCodeViewer::load_as_gcode's reset().
    m_viewer->toggle_extrusion_role_visibility(libvgcode::EGCodeExtrusionRole::None);
    apply_viewer_updates();
    m_viewer->toggle_extrusion_role_visibility(libvgcode::EGCodeExtrusionRole::None);
#endif
    {
        LegendData &d = m_legend;
        // ORCA: the default view type now that the used tools are known
        apply_default_view_type(default_view_type, last_view_type);
        // BBS: data for rendering the colour arrangement recommendation (the Filament Grouping panel)
        d.left_filaments.clear();
        d.right_filaments.clear();
        d.nozzle_nums = 1;
        if (ps->print) {
            const Print &print = *ps->print;
            const PrintConfig &pc = print.config();
            d.nozzle_nums = int(pc.nozzle_diameter.values.size());
            if (!print.is_BBL_printer()) d.nozzle_nums = 1;   // Orca hack: hide filament group for non-bbl printers
            const std::vector<int> filament_maps = print.get_filament_maps();
            const std::vector<std::string> &color_opt = pc.filament_colour.values, &type_opt = pc.filament_type.values;
            const std::vector<unsigned char> &support_opt = pc.filament_is_support.values;
            for (auto extruder_id : m_viewer->get_used_extruders_ids()) {
                if (extruder_id >= filament_maps.size() || extruder_id >= color_opt.size() || extruder_id >= type_opt.size()) continue;
                LegendData::ExtruderFilament f{type_opt[extruder_id], color_opt[extruder_id], extruder_id,
                                               extruder_id < support_opt.size() && support_opt[extruder_id]};
                (filament_maps[extruder_id] == 1 ? d.left_filaments : d.right_filaments).push_back(f);
            }
            const StatisticsByExtruderCount st = print.statistics_by_extruder();
            d.flush_weight_single = st.stats_by_single_extruder.filament_flush_weight;
            d.flush_weight_best = st.stats_by_multi_extruder_best.filament_flush_weight;
            d.flush_weight_curr = st.stats_by_multi_extruder_curr.filament_flush_weight;
            d.flush_changes_single = st.stats_by_single_extruder.flush_filament_change_count;
            d.flush_changes_best = st.stats_by_multi_extruder_best.flush_filament_change_count;
            d.flush_changes_curr = st.stats_by_multi_extruder_curr.flush_filament_change_count;
        }
        // the time mode falls back to Normal when the other one has no time or shows the same
        if (m_viewer->get_time_mode() != libvgcode::ETimeMode::Normal) {
            const float time = d.stats.modes[size_t(m_viewer->get_time_mode())].time;
            const float normal = d.stats.modes[size_t(PrintEstimatedStatistics::ETimeMode::Normal)].time;
            if (time == 0.0f || short_time(get_time_dhms(time)) == short_time(get_time_dhms(normal)))
                m_viewer->set_time_mode(libvgcode::ETimeMode::Normal);
        }
    }
    m_show_marker = false;
    m_z_offset = ps->result.z_offset;
    m_loaded_id = ps->result_id;
    ++m_loads;
    m_loaded_plate = plate;
    m_has_data = true;
    m_last_belt_designed = m_belt_designed;
    // all layers visible, like a fresh preview
    const size_t top_layer = std::max<size_t>(1, m_viewer->get_layers_count()) - 1;
    if (same_result && old_layers[1] <= top_layer) m_viewer->set_layers_view_range(old_layers[0], old_layers[1]);
    else m_viewer->set_layers_view_range(0, top_layer);
    // T34: the moves slider over the new result, its thumb at the end (GLCanvas3D::load_gcode_preview's
    // SetHigherValue(GetMaxValue()), then set_layers_z_range's update_moves_slider(true))
    m_moves = MovesSlider();
    update_moves_slider(false);
    set_moves_higher(m_moves.max);
    apply_viewer_updates();
    Host::event("preview", info());
}

void Preview::update()
{
    std::lock_guard<std::mutex> l(m_mutex);
    if (!m_viewer) return;
    if (m_pending.exchange(false)) {
        try { load(); } catch (const std::exception &ex) { __android_log_print(ANDROID_LOG_ERROR, "orcacore", "preview load: %s", ex.what()); }
    }
    if (m_pending_set.is_array() && !m_pending_set.empty()) {
        json list = std::move(m_pending_set);
        m_pending_set = json::array();
        for (auto &a : list) apply(a);
        apply_viewer_updates();
        update_marker_flag();
        Host::event("preview", info());
    }
    if (m_has_data) update_marker_flag();
    // ORCA: remember the legend's pick so the "Last used" preview default can restore it (app_config "preview_last_view_type");
    // the draw thread only tries the engine lock, a busy engine saves it on a later frame
    if (!m_save_last_view_type.empty()) {
        std::unique_lock<std::recursive_mutex> lock(Core::get().mutex, std::try_to_lock);
        if (lock.owns_lock()) {
            Core::get().app_config->set("preview_last_view_type", m_save_last_view_type);
            Core::get().app_config->save();
            m_save_last_view_type.clear();
        }
    }
}

// GLCanvas3D::_render_shadows' toolpath casters: the paths' box cut at the top shown layer, and
// GCodeViewer::shadow_casters_signature
const libvgcode::AABox &Preview::extrusions_box()
{
    if (m_extrusions_box_load != m_loads) {
        using R = libvgcode::EGCodeExtrusionRole;
        m_extrusions_box = m_viewer->get_extrusion_bounding_box({
            R::Perimeter, R::ExternalPerimeter, R::OverhangPerimeter, R::InternalInfill, R::SolidInfill, R::TopSolidInfill, R::Ironing,
            R::BridgeInfill, R::GapFill, R::Skirt, R::SupportMaterial, R::SupportMaterialInterface, R::WipeTower, R::BottomSurface,
            R::InternalBridgeInfill, R::Brim, R::SupportTransition, R::Mixed});
        m_extrusions_box_load = m_loads;
    }
    return m_extrusions_box;
}

bool Preview::shadow_casters(BoundingBoxf3 &bb, size_t &signature)
{
    std::lock_guard<std::mutex> l(m_mutex);
    if (!m_viewer || !m_has_data) return false;
    const libvgcode::AABox &box = extrusions_box();
    const Vec3d mn(box[0][0], box[0][1], box[0][2]), mx(box[1][0], box[1][1], box[1][2]);
    bb = BoundingBoxf3();
    // Merged corner by corner: a single layer print has zero Z extent
    if ((mn.array() <= mx.array()).all()) { bb.merge(mn); bb.merge(mx); }
    const std::vector<float> zs = m_viewer->get_layers_zs();
    if (!zs.empty() && !m_belt_view) {   // a belt's layers are tilted: their Z is no top
        const size_t top = std::min<size_t>(m_viewer->get_layers_view_range()[1], zs.size() - 1);
        bb.max.z() = std::max(bb.min.z(), std::min(bb.max.z(), double(zs[top])));
    }
    size_t hash = m_viewer->get_vertices_count();
    auto combine = [&hash](size_t v) { hash ^= v + 0x9e3779b9 + (hash << 6) + (hash >> 2); };
    const libvgcode::Interval &visible = m_viewer->get_view_visible_range();
    const libvgcode::Interval &layers  = m_viewer->get_layers_view_range();
    for (size_t v : {size_t(visible[0]), size_t(visible[1]), size_t(layers[0]), size_t(layers[1])}) combine(v);
    for (double v : {mn.x(), mn.y(), mn.z(), mx.x(), mx.y(), mx.z()}) combine(std::hash<double>()(v));
    combine(m_viewer->is_top_layer_only_view_range());
    for (size_t i = 0; i < libvgcode::GCODE_EXTRUSION_ROLES_COUNT; ++i) combine(m_viewer->is_extrusion_role_visible(libvgcode::EGCodeExtrusionRole(i)));
    combine(m_viewer->is_option_visible(libvgcode::EOptionType::Travels));
    combine(m_viewer->is_option_visible(libvgcode::EOptionType::Wipes));
    signature = hash;
    return bb.defined;
}

bool Preview::tool_marker(Vec3f &pos, float &z_offset, bool &color_by_filament, Vec3d &nozzle_axis)
{
    std::lock_guard<std::mutex> l(m_mutex);
    if (!m_viewer || !m_has_data || !m_show_marker) return false;
    const auto &p = m_viewer->get_current_vertex().position;
    pos = Vec3f(p[0], p[1], p[2]);
    z_offset = m_z_offset;
    nozzle_axis = m_nozzle_axis;
    color_by_filament = m_viewer->get_view_type() == libvgcode::EViewType::ColorPrint;
    return true;
}

void Preview::set_clipping_plane(const std::array<float, 4> &plane)
{
    std::lock_guard<std::mutex> l(m_mutex);
    if (m_viewer) m_viewer->set_clipping_plane(plane);
}

void Preview::render_shadow_casters(const Eigen::Matrix4f &light_view, const Eigen::Matrix4f &light_proj, const Vec3d &eye)
{
    std::lock_guard<std::mutex> l(m_mutex);
    if (!m_viewer || !m_has_data) return;
    libvgcode::Mat4x4 v, p;
    std::memcpy(v.data(), light_view.data(), 64);
    std::memcpy(p.data(), light_proj.data(), 64);
    m_viewer->render_shadow_casters(v, p, {float(eye.x()), float(eye.y()), float(eye.z())});
}

bool Preview::render(const Eigen::Matrix4f &view, const Eigen::Matrix4f &proj)
{
    update();
    std::lock_guard<std::mutex> l(m_mutex);
    if (!m_viewer || !m_has_data) return false;
    // GLCanvas3D::_render_gcode: the toolpaths receive the shadow map they were drawn into, and the tone
    Realistic &rv = Realistic::get();
    libvgcode::Mat4x4 lvp;
    std::memcpy(lvp.data(), rv.light_vp().data(), 64);
    const bool receive = rv.shadow_valid() && rv.texture() != 0;
    if (receive) {
        glActiveTexture(GL_TEXTURE4);
        glBindTexture(GL_TEXTURE_2D, rv.texture());
        glActiveTexture(GL_TEXTURE0);
        m_viewer->set_shadow_map(4, lvp, 0.35f, rv.texel());
    } else {
        libvgcode::Mat4x4 id;
        const Eigen::Matrix4f e = Eigen::Matrix4f::Identity();
        std::memcpy(id.data(), e.data(), 64);
        m_viewer->set_shadow_map(4, id, 0.f, 0.f);
    }
    // the lighting term leaves the print duller than the legend: saturation always, brightness with a lossy pass
    const bool lossy = rv.enabled(true) && (rv.shadow_mode(true) != 0 || rv.ssao(true));
    m_viewer->set_tone(lossy ? 1.1f : 1.0f, 1.15f);
    Vec3f light(-0.4574957f, 0.4574957f, 0.7624929f);
    rv.static_light_eye(true, view, light);
    m_viewer->set_light_top_dir({light.x(), light.y(), light.z()});
    libvgcode::Mat4x4 v, p;
    std::memcpy(v.data(), view.data(), 64);
    std::memcpy(p.data(), proj.data(), 64);
    m_viewer->render(v, p);
    update_marker_flag();
    if (receive) {
        glActiveTexture(GL_TEXTURE4);
        glBindTexture(GL_TEXTURE_2D, 0);
        glActiveTexture(GL_TEXTURE0);
    }
    return false;
}

static json position_window(const libvgcode::Viewer &viewer);

// IMSlider.cpp's short_and_splitted_time: the layer slider's estimated time label (get_time_dhms text as "1h2m3s")
static std::string short_and_splitted_time(const std::string &time)
{
    int days = 0, hours = 0, minutes = 0, seconds = 0;
    if (time.find('d') != std::string::npos)
        ::sscanf(time.c_str(), "%dd %dh %dm %ds", &days, &hours, &minutes, &seconds);
    else if (time.find('h') != std::string::npos)
        ::sscanf(time.c_str(), "%dh %dm %ds", &hours, &minutes, &seconds);
    else if (time.find('m') != std::string::npos)
        ::sscanf(time.c_str(), "%dm %ds", &minutes, &seconds);
    else if (time.find('s') != std::string::npos)
        ::sscanf(time.c_str(), "%ds", &seconds);
    char buffer[64];   // every branch of 2.5.1's hours / minutes cases prints the same format
    if (days > 0)
        ::snprintf(buffer, sizeof buffer, "%dd%dh%dm", days, hours, minutes);
    else if (hours > 0)
        ::snprintf(buffer, sizeof buffer, "%dh%dm%ds", hours, minutes, seconds);
    else if (minutes > 0)
        ::snprintf(buffer, sizeof buffer, "%dm%ds", minutes, seconds);
    else
        ::snprintf(buffer, sizeof buffer, "%ds", seconds);
    return std::string(buffer);
}

// T33: the layer slider's labels as 2.5.1 draws them. Preview::update_layers_slider gives IMSlider the layer Zs in print
// order (SetSliderValues(get_layers_zs())), SetDrawMode(by object) and SetLayersTimes (cumulative); IMSlider::render draws
// get_label(thumb) = ltHeightWithLayer "%5s\n%5s" (layer number, "%.2f" Z), the tick hover / tooltip get_label(tick,
// ltEstimatedTime). By object, the Zs drop back to the bed at each object's first layer while the numbers keep counting
// (dmSequentialFffPrint: value + 1). Regular mode gives value + 1 too: the wipe tower branch's m_layers_values is filled only
// when the times and Zs differ in count, and libvgcode gives one time per layer. 2.5.1 draws no object name or boundary
// on the slider.
static json slider_labels(const std::vector<float> &zs, const std::vector<float> &layer_times, bool sequential)
{
    json numbers = json::array(), heights = json::array(), times = json::array();
    double cumulative = 0.0;   // m_layers_times: double running sum of the float layer times
    for (size_t i = 0; i < zs.size(); ++i) {
        numbers.push_back(i + 1);
        char h[64];
        ::snprintf(h, sizeof h, "%.2f", double(zs[i]));
        heights.push_back(h);
        if (i < layer_times.size()) {
            cumulative += double(layer_times[i]);
            times.push_back(short_and_splitted_time(get_time_dhms(float(cumulative))));
        } else
            times.push_back("");
    }
    return {{"sequential", sequential}, {"numbers", numbers}, {"heights", heights}, {"times", times}};
}

json Preview::info()
{
    if (!m_viewer || !m_has_data) return {{"loaded", false}};
    const auto &lr = m_viewer->get_layers_view_range();
    const auto &vr = m_viewer->get_view_visible_range();
    const auto &fr = m_viewer->get_view_full_range();
    json zs = json::array();
    for (float z : layers_zs()) zs.push_back(z);
    json roles = json::array();
    for (auto r : m_viewer->get_extrusion_roles()) {
        const auto &c = m_viewer->get_extrusion_role_color(r);
        roles.push_back({{"role", int(r)}, {"visible", m_viewer->is_extrusion_role_visible(r)}, {"color", {c[0], c[1], c[2]}},
                         {"time", m_viewer->get_extrusion_role_estimated_time(r)}});
    }
    json options = json::array();
    for (auto o : m_viewer->get_options()) options.push_back({{"option", int(o)}, {"visible", m_viewer->is_option_visible(o)}});
    json range = nullptr;
    auto vt = m_viewer->get_view_type();
    if (vt != libvgcode::EViewType::FeatureType && vt != libvgcode::EViewType::ColorPrint && vt != libvgcode::EViewType::Tool && vt != libvgcode::EViewType::Summary) {
        const auto &cr = m_viewer->get_color_range(vt);
        json values = json::array(), colors = json::array();
        for (float x : cr.get_values()) { values.push_back(x); auto c = cr.get_color_at(x); colors.push_back({c[0], c[1], c[2]}); }
        range = {{"min", cr.get_range()[0]}, {"max", cr.get_range()[1]}, {"values", values}, {"colors", colors}};
    }
    json tools = json::array();
    for (auto &c : m_viewer->get_tool_colors()) tools.push_back({c[0], c[1], c[2]});
    json used = json::array();
    for (auto e : m_viewer->get_used_extruders_ids()) used.push_back(e);
    // T34: the moves slider (one thumb at `high`; its label is the G-code line, alternate[high]) and the tool marker
    json moves = nullptr;
    if (!m_moves.values.empty()) {
        const auto &en = m_viewer->get_view_enabled_range();
        const size_t h = size_t(std::clamp(m_moves.high, 0, int(m_moves.values.size()) - 1));
        moves = {{"count", m_moves.values.size()}, {"low", m_moves.low}, {"high", m_moves.high}, {"enabled", en[1] > en[0]},
                 {"line", m_moves.alternate[h]}, {"vertex", m_moves.values[h] - 1}};
    }
    json marker = nullptr;
    if (m_show_marker) {
        const auto &mp = m_viewer->get_current_vertex().position;
        marker = {{"x", mp[0]}, {"y", mp[1]}, {"z", mp[2]}};
    }
    return {{"loaded", true},
            {"plate", m_loaded_plate},
            {"layers", zs},
            {"layer_range", {lr[0], lr[1]}},
            {"view_range", {vr[0], vr[1]}},
            {"full_range", {fr[0], fr[1]}},
            {"view_type", int(vt)},
            {"roles", roles},
            {"options", options},
            {"range", range},
            {"tool_colors", tools},
            {"used_extruders", used},
            {"time", m_viewer->get_estimated_time()},
            {"travel_time", m_viewer->get_travels_estimated_time()},
            {"layer_times", m_viewer->get_layers_estimated_times()},
            {"slider", slider_labels(layers_zs(), m_viewer->get_layers_estimated_times(), m_sequential)},
            {"top_layer_only", m_viewer->is_top_layer_only_view_range()},
            {"current_line", m_viewer->get_current_vertex().gcode_id},
            // m_show_marker: once the moves slider leaves the end
            {"position", vr[1] != fr[1] ? position_window(*m_viewer) : json(nullptr)},
            {"moves", moves},
            {"marker", marker},
            // T65: is_belt_view() and is_belt_show_designed(), null for other printers
            {"belt", m_belt_view ? json{{"designed", m_belt_designed}} : json(nullptr)},
            {"legend", legend()}};
}


// ---------------------------------------------------------------------------------------------------------------------
// GCodeViewer::render_legend as data: the view type list, then sections the app lays out like the ImGui window
// (headers, coloured rows with an eye toggle, titled ranges, label: value pairs)

static const double in_to_mm = 25.4, oz_to_g = 28.34952;   // GizmoObjectManipulation

static std::string format_compact_weight(double value_in_grams, bool imperial_units)
{
    char buffer[64];
    if (imperial_units) {
        ::sprintf(buffer, "%.2f oz", value_in_grams / oz_to_g);
        return buffer;
    }
    const double abs_value = value_in_grams < 0.0 ? -value_in_grams : value_in_grams;
    const char *unit = "g";
    double scaled_value = abs_value;
    if (scaled_value >= 1000000.0) { scaled_value /= 1000000.0; unit = "t"; }
    else if (scaled_value >= 1000.0) { scaled_value /= 1000.0; unit = "kg"; }
    ::sprintf(buffer, "%s%.2f%s", value_in_grams < 0.0 ? "-" : "", scaled_value, unit);
    return buffer;
}

static std::string view_type_string(libvgcode::EViewType view_type)
{
    using V = libvgcode::EViewType;
    switch (view_type) {
    case V::Summary: return _u8L("Summary");
    case V::FeatureType: return _u8L("Line Type");
    case V::Height: return _u8L("Layer Height");
    case V::Width: return _u8L("Line Width");
    case V::Speed: return _u8L("Speed");
    case V::ActualSpeed: return _u8L("Actual Speed");
    case V::Acceleration: return _u8L("Acceleration");
    case V::Jerk: return _u8L("Jerk");
    case V::FanSpeed: return _u8L("Fan Speed");
    case V::Temperature: return _u8L("Temperature");
    case V::VolumetricFlowRate: return _u8L("Flow");
    case V::ActualVolumetricFlowRate: return _u8L("Actual Flow");
    case V::Tool: return _u8L("Tool");
    case V::ColorPrint: return _u8L("Filament");
    case V::LayerTimeLinear: return _u8L("Layer Time");
    case V::LayerTimeLogarithmic: return _u8L("Layer Time (log)");
    case V::PressureAdvance: return _u8L("Pressure Advance");
    default: return "";
    }
}

static json rgb(const libvgcode::Color &c) { return json::array({c[0], c[1], c[2]}); }
// iOS (v2.5.0-rc API): libvgcode's tool colours carry alpha now
static json rgb(const libvgcode::ColorWithAlpha &c) { return json::array({c[0], c[1], c[2]}); }


// SequentialView::Marker::render_position_window: the current move's position, speed and the view's detail, and the
// properties table behind the fold button
static std::string move_type_string(libvgcode::EMoveType type)
{
    using M = libvgcode::EMoveType;
    switch (type) {
    case M::Noop: return _u8L("Noop");
    case M::Retract: return _u8L("Retract");
    case M::Unretract: return _u8L("Unretract");
    case M::Seam: return _u8L("Seam");
    case M::ToolChange: return _u8L("Tool Change");
    case M::ColorChange: return _u8L("Color Change");
    case M::PausePrint: return _u8L("Pause Print");
    case M::CustomGCode: return _u8L("Custom G-code");
    case M::Travel: return _u8L("Travel");
    case M::Wipe: return _u8L("Wipe");
    case M::Extrude: return _u8L("Extrude");
    default: return _u8L("Unknown");
    }
}

static std::string role_string(libvgcode::EGCodeExtrusionRole role)
{
    using R = libvgcode::EGCodeExtrusionRole;
    switch (role) {
    case R::None: return _u8L("Unknown");
    case R::Perimeter: return _u8L("Inner wall");
    case R::ExternalPerimeter: return _u8L("Outer wall");
    case R::OverhangPerimeter: return _u8L("Overhang wall");
    case R::InternalInfill: return _u8L("Sparse infill");
    case R::SolidInfill: return _u8L("Internal solid infill");
    case R::TopSolidInfill: return _u8L("Top surface");
    case R::Ironing: return _u8L("Ironing");
    case R::BridgeInfill: return _u8L("Bridge");
    case R::GapFill: return _u8L("Gap infill");
    case R::Skirt: return _u8L("Skirt");
    case R::SupportMaterial: return _u8L("Support");
    case R::SupportMaterialInterface: return _u8L("Support interface");
    case R::WipeTower: return _u8L("Prime tower");
    case R::Custom: return _u8L("Custom");
    case R::BottomSurface: return _u8L("Bottom surface");
    case R::InternalBridgeInfill: return _u8L("Internal bridge");
    case R::Brim: return _u8L("Brim");
    case R::SupportTransition: return _u8L("Support transition");
    case R::Mixed: return _u8L("Mixed");
    default: return _u8L("Unknown");
    }
}

static json position_window(const libvgcode::Viewer &viewer)
{
    using V = libvgcode::EViewType;
    const std::string NA_TXT = _u8L("N/A");
    const V view_type = viewer.get_view_type();
    libvgcode::PathVertex vertex = viewer.get_current_vertex();
    size_t vertex_id = viewer.get_current_vertex_id();
    if (view_type != V::FeatureType && vertex.type == libvgcode::EMoveType::Seam) {
        const libvgcode::Interval &visible_range = viewer.get_view_visible_range();
        if (visible_range[1] > 0) { vertex_id = size_t(visible_range[1]) - 1; vertex = viewer.get_vertex_at(vertex_id); }
    }
    const bool is_extrusion = vertex.is_extrusion();
    char detail[256] = "";
    switch (view_type) {
    case V::FeatureType:
        snprintf(detail, sizeof detail, "%s", is_extrusion ? role_string(vertex.role).c_str() : vertex.type != libvgcode::EMoveType::Noop ? move_type_string(vertex.type).c_str() : NA_TXT.c_str());
        break;
    case V::Height: is_extrusion ? snprintf(detail, sizeof detail, "%s%.2f", _u8L("Height: ").c_str(), vertex.height) : snprintf(detail, sizeof detail, "%s%s", _u8L("Height: ").c_str(), NA_TXT.c_str()); break;
    case V::Width: is_extrusion ? snprintf(detail, sizeof detail, "%s%.2f", _u8L("Width: ").c_str(), vertex.width) : snprintf(detail, sizeof detail, "%s%s", _u8L("Width: ").c_str(), NA_TXT.c_str()); break;
    case V::VolumetricFlowRate: is_extrusion ? snprintf(detail, sizeof detail, "%s%.2f", _u8L("Flow: ").c_str(), vertex.volumetric_rate()) : snprintf(detail, sizeof detail, "%s%s", _u8L("Flow: ").c_str(), NA_TXT.c_str()); break;
    case V::FanSpeed: snprintf(detail, sizeof detail, "%s%.0f", _u8L("Fan: ").c_str(), vertex.fan_speed); break;
    case V::Temperature: snprintf(detail, sizeof detail, "%s%.0f", _u8L("Temperature: ").c_str(), vertex.temperature); break;
    case V::LayerTimeLinear:
    case V::LayerTimeLogarithmic: snprintf(detail, sizeof detail, "%s%.1f", _u8L("Layer Time: ").c_str(), vertex.layer_duration); break;
    case V::Tool: snprintf(detail, sizeof detail, "%s%d", _u8L("Tool: ").c_str(), vertex.extruder_id + 1); break;
    case V::ColorPrint: snprintf(detail, sizeof detail, "%s%d", _u8L("Color: ").c_str(), vertex.color_id + 1); break;
    case V::Acceleration: snprintf(detail, sizeof detail, "%s%.0f", _u8L("Acceleration: ").c_str(), vertex.acceleration); break;
    case V::Jerk: snprintf(detail, sizeof detail, "%s%.1f", _u8L("Jerk: ").c_str(), vertex.jerk); break;
    case V::PressureAdvance: snprintf(detail, sizeof detail, "%s%.4f", _u8L("PA: ").c_str(), vertex.pressure_advance); break;
    default: break;
    }
    // the properties table
    json rows = json::array();
    auto add = [&rows](const std::string &l, const std::string &v) { rows.push_back({l, v}); };
    char buff[256];
    add(_u8L("Type"), move_type_string(vertex.type));
    add(_u8L("Line Type"), is_extrusion ? role_string(vertex.role) : NA_TXT);
    if (is_extrusion) snprintf(buff, sizeof buff, ("%.3f " + _u8L("mm")).c_str(), vertex.width); else snprintf(buff, sizeof buff, "%s", NA_TXT.c_str());
    add(_u8L("Width"), buff);
    if (is_extrusion) snprintf(buff, sizeof buff, ("%.3f " + _u8L("mm")).c_str(), vertex.height); else snprintf(buff, sizeof buff, "%s", NA_TXT.c_str());
    add(_u8L("Height"), buff);
    if (vertex_id > 0 && (is_extrusion || vertex.is_travel() || vertex.is_wipe())) {
        const size_t vertices_count = viewer.get_vertices_count();
        size_t first_id = vertex_id, last_id = vertex_id;
        while (first_id > 0 && viewer.get_vertex_at(first_id - 1).gcode_id == vertex.gcode_id) --first_id;
        while (last_id + 1 < vertices_count && viewer.get_vertex_at(last_id + 1).gcode_id == vertex.gcode_id) ++last_id;
        float length = 0.0f;
        for (size_t i = std::max<size_t>(first_id, 1); i <= last_id; ++i) {
            const auto &a = viewer.get_vertex_at(i).position, &b = viewer.get_vertex_at(i - 1).position;
            length += std::sqrt(sqr(a[0] - b[0]) + sqr(a[1] - b[1]) + sqr(a[2] - b[2]));
        }
        snprintf(buff, sizeof buff, ("%.3f " + _u8L("mm")).c_str(), length);
    } else snprintf(buff, sizeof buff, "%s", NA_TXT.c_str());
    add(_u8L("Length"), buff);
    add(_u8L("Layer"), std::to_string(vertex.layer_id + 1));
    snprintf(buff, sizeof buff, ("%.1f " + _u8L("mm/s")).c_str(), vertex.feedrate); add(_u8L("Speed"), buff);
    snprintf(buff, sizeof buff, ("%.0f " + _u8L("mm/s²")).c_str(), vertex.acceleration); add(_u8L("Acceleration"), buff);
    snprintf(buff, sizeof buff, ("%.1f " + _u8L("mm/s")).c_str(), vertex.jerk); add(_u8L("Jerk"), buff);
    if (is_extrusion) snprintf(buff, sizeof buff, ("%.3f " + _u8L("mm³/s")).c_str(), vertex.volumetric_rate()); else snprintf(buff, sizeof buff, "%s", NA_TXT.c_str());
    add(_u8L("Flow rate"), buff);
    snprintf(buff, sizeof buff, "%.0f %%", vertex.fan_speed); add(_u8L("Fan speed"), buff);
    snprintf(buff, sizeof buff, ("%.0f " + _u8L("℃")).c_str(), vertex.temperature); add(_u8L("Temperature"), buff);
    snprintf(buff, sizeof buff, "%.4f", vertex.pressure_advance); add(_u8L("Pressure Advance"), buff);
    snprintf(buff, sizeof buff, "%s (%.3fs)", get_time_dhms(viewer.get_estimated_time_at(vertex_id)).c_str(), vertex.times[size_t(viewer.get_time_mode())]);
    add(_u8L("Time"), buff);
    // the axes, with less precision on big prints
    const auto &p = vertex.position;
    const int max_value = int(std::round(std::max(std::max(p[0], p[1]), p[2])));
    const char *precision = max_value > 9999 ? "%.1f" : max_value > 999 ? "%.2f" : "%.3f";
    char x[32], y[32], z[32];
    snprintf(x, sizeof x, precision, p[0]); snprintf(y, sizeof y, precision, p[1]); snprintf(z, sizeof z, precision, p[2]);
    char speed[64];
    snprintf(speed, sizeof speed, "%s%.0f", _u8L("Speed: ").c_str(), vertex.feedrate);
    return {{"x", x}, {"y", y}, {"z", z}, {"speed", speed}, {"detail", detail}, {"properties", rows}};
}

json Preview::legend()
{
    using V = libvgcode::EViewType;
    const LegendData &d = m_legend;
    const bool imperial_units = Core::get().app_config->get("use_inches") == "1";
    const auto &time_mode = d.stats.modes[size_t(m_viewer->get_time_mode())];
    const V curr_view_type = m_viewer->get_view_type();
    const size_t current_time_mode = size_t(m_viewer->get_time_mode());
    const float total_estimated_time = time_mode.time > 0.0f ? time_mode.time : m_viewer->get_estimated_time();

    json out;
    // update_by_mode: the view types of the combo, in the desktop's order
    json types = json::array();
    for (V v : {V::Summary, V::FeatureType, V::ColorPrint, V::Speed, V::ActualSpeed, V::Acceleration, V::Jerk, V::Height, V::Width,
                V::VolumetricFlowRate, V::ActualVolumetricFlowRate, V::LayerTimeLinear, V::LayerTimeLogarithmic, V::FanSpeed, V::Temperature,
                V::PressureAdvance})
        types.push_back({{"id", int(v)}, {"name", view_type_string(v)}});
    out["view_types"] = types;
    out["view_type"] = int(curr_view_type);
    json sections = json::array();
    auto headers = [&](std::vector<std::string> h) { sections.push_back({{"headers", h}}); };
    auto title = [&](const std::string &t) { sections.push_back({{"title", t}}); };
    json rows = json::array();
    auto flush_rows = [&]() { if (!rows.empty()) { sections.push_back({{"rows", rows}}); rows = json::array(); } };
    auto row = [&](const json &color, std::vector<std::string> cols, json toggle = nullptr, json visible = nullptr) {
        rows.push_back({{"color", color}, {"cols", cols}, {"toggle", toggle}, {"visible", visible}});
    };
    json pairs = json::array();
    auto flush_pairs = [&]() { if (!pairs.empty()) { sections.push_back({{"pairs", pairs}}); pairs = json::array(); } };

    auto format_compact_count = [](unsigned long long value) {
        static constexpr const char *suffixes[] = {"", "K", "M", "B", "T", "P", "E"};
        if (value < 1000) return std::to_string(value);
        size_t suffix_index = 0;
        unsigned long long divisor = 1;
        while (suffix_index + 1 < 7 && value / divisor >= 1000) { divisor *= 1000; ++suffix_index; }
        const unsigned long long whole = value / divisor, tenths = (value % divisor) * 10 / divisor;
        std::string ret = std::to_string(whole);
        if (tenths != 0) ret += "." + std::to_string(tenths);
        return ret + suffixes[suffix_index];
    };
    auto format_percent = [](float percent) {
        if (percent == 0.0f) return std::string("0");
        char buffer[64];
        percent > 0.001f ? ::sprintf(buffer, "%.1f", percent * 100.0f) : ::sprintf(buffer, "<0.1");
        return std::string(buffer);
    };
    auto format_distance = [imperial_units](float distance_mm) {
        char buffer[64];
        if (imperial_units) ::sprintf(buffer, "%.2fin", distance_mm / in_to_mm);
        else if (std::fabs(distance_mm) < 1000.0f) ::sprintf(buffer, "%.0fmm", distance_mm);
        else ::sprintf(buffer, "%.2fm", distance_mm / 1000.0f);
        return std::string(buffer);
    };
    auto used_filament_per_role = [&](ExtrusionRole role) {
        auto it = d.stats.used_filaments_per_role.find(role);
        if (it == d.stats.used_filaments_per_role.end()) return std::make_pair(0.0, 0.0);
        double koef = imperial_units ? in_to_mm / 1000.0 : 1.0, unit_conver = imperial_units ? oz_to_g : 1;
        return std::make_pair(it->second.first / koef, it->second.second / unit_conver);
    };
    auto get_used_filament_from_volume = [&](double volume, int extruder_id) {
        double koef = imperial_units ? 1.0 / in_to_mm : 0.001;
        const double dia = extruder_id < int(d.diameters.size()) ? d.diameters[extruder_id] : 1.75;
        const double den = extruder_id < int(d.densities.size()) ? d.densities[extruder_id] : 1.24;
        return std::make_pair(koef * volume / (PI * sqr(0.5 * dia)), volume * den * 0.001);
    };
    auto dhms = [](float t) { return short_time(get_time_dhms(t)); };

    // used filament statistics
    std::vector<double> model_m, model_g, flushed_m, flushed_g, tower_m, tower_g, support_m, support_g;
    double total_model_m = 0, total_model_g = 0, total_flushed_m = 0, total_flushed_g = 0, total_tower_m = 0, total_tower_g = 0,
           total_support_m = 0, total_support_g = 0;
    enum { Model = 1, Flushed = 2, WipeTower = 4, Support = 8 };
    int displayed_columns = 0;
    auto collect = [&](const std::map<size_t, double> &volumes, std::vector<double> &m, std::vector<double> &g, double &tm, double &tg, int flag) {
        for (size_t extruder_id : m_viewer->get_used_extruders_ids()) {
            auto it = volumes.find(extruder_id);
            if (it == volumes.end()) { m.push_back(0.0); g.push_back(0.0); continue; }
            auto [um, ug] = get_used_filament_from_volume(it->second, int(extruder_id));
            m.push_back(um); g.push_back(ug); tm += um; tg += ug;
            displayed_columns |= flag;
        }
    };
    collect(d.stats.model_volumes_per_extruder, model_m, model_g, total_model_m, total_model_g, Model);
    collect(d.stats.wipe_tower_volumes_per_extruder, tower_m, tower_g, total_tower_m, total_tower_g, WipeTower);
    collect(d.stats.flush_per_filament, flushed_m, flushed_g, total_flushed_m, total_flushed_g, Flushed);
    collect(d.stats.support_volumes_per_extruder, support_m, support_g, total_support_m, total_support_g, Support);
    const double koef = imperial_units ? in_to_mm : 1000.0;

    auto append_range = [&](V type, int decimals) {
        const libvgcode::ColorRange &range = m_viewer->get_color_range(type);
        auto item = [&](int i, float value) {
            char buf[64];
            ::sprintf(buf, "%.*f", decimals, value);
            row(rgb(range.get_palette()[i]), {buf});
        };
        const std::vector<float> values = range.get_values();
        if (values.size() == 1) item(0, values.front());
        else if (values.size() == 2) { item(int(range.get_palette().size()) - 1, values.back()); item(0, values.front()); }
        else for (int i = int(range.get_palette().size()) - 1; i >= 0 && i < int(values.size()); --i) item(i, values[i]);
        flush_rows();
    };
    // append_option_item: the option rows with their time / % / distance / count
    auto option_row = [&](libvgcode::EOptionType type, bool full_layout) {
        std::string label;
        libvgcode::EMoveType move_type = libvgcode::EMoveType::Noop;
        bool has_move_type = true;
        switch (type) {
        case libvgcode::EOptionType::Travels: label = _u8L("Travel"); has_move_type = false; break;
        case libvgcode::EOptionType::Seams: label = _u8L("Seams"); move_type = libvgcode::EMoveType::Seam; break;
        case libvgcode::EOptionType::Retractions: label = _u8L("Retract"); move_type = libvgcode::EMoveType::Retract; break;
        case libvgcode::EOptionType::Unretractions: label = _u8L("Unretract"); move_type = libvgcode::EMoveType::Unretract; break;
        case libvgcode::EOptionType::ToolChanges: label = _u8L("Filament changes"); move_type = libvgcode::EMoveType::ToolChange; break;
        case libvgcode::EOptionType::Wipes: label = _u8L("Wipe"); move_type = libvgcode::EMoveType::Wipe; break;
        default: return;
        }
        std::vector<std::string> cols{label};
        if (has_move_type && full_layout) {
            const size_t idx = size_t(move_type);
            float time = d.times[idx][current_time_mode];
            if (type == libvgcode::EOptionType::ToolChanges)
                time = d.stats.total_filament_load_time + d.stats.total_filament_unload_time + d.stats.total_tool_change_time;
            const float seam_distance = d.stats.total_seam_gap_distance + d.stats.total_seam_scarf_distance;
            const float distance = (type == libvgcode::EOptionType::Seams && seam_distance > 0.0f) ? seam_distance : d.distances[idx];
            const bool has_distance = type == libvgcode::EOptionType::Wipes || type == libvgcode::EOptionType::Retractions ||
                                      type == libvgcode::EOptionType::Unretractions || type == libvgcode::EOptionType::Seams;
            cols.push_back(time > 0.0f ? dhms(time) : "");
            cols.push_back(total_estimated_time > 0.0f ? format_percent(time / total_estimated_time) : "");
            cols.push_back(has_distance ? format_distance(distance) : "");
            cols.push_back(format_compact_count(d.counts[idx]));
        }
        row(rgb(m_viewer->get_option_color(type)), cols, {{"option", int(type)}}, m_viewer->is_option_visible(type));
    };
    auto travel_options = [&]() {   // the Options / Travel block of the speed / acceleration / jerk views
        headers({_u8L("Options")});
        row(rgb(m_viewer->get_option_color(libvgcode::EOptionType::Travels)), {_u8L("Travel")}, {{"option", int(libvgcode::EOptionType::Travels)}},
            m_viewer->is_option_visible(libvgcode::EOptionType::Travels));
        flush_rows();
    };

    switch (curr_view_type) {
    case V::FeatureType: {
        headers({_u8L("Line Type"), _u8L("Time"), "%", _u8L("Usage"), ""});
        for (libvgcode::EGCodeExtrusionRole role : m_viewer->get_extrusion_roles()) {
            if (size_t(role) >= libvgcode::GCODE_EXTRUSION_ROLES_COUNT) continue;
            const float time = m_viewer->get_extrusion_role_estimated_time(role);
            const float percent = total_estimated_time > 0.0f ? time / total_estimated_time : 0.0f;
            char buffer[64];
            if (percent == 0) ::sprintf(buffer, "0");
            else percent > 0.001 ? ::sprintf(buffer, "%.1f", percent * 100) : ::sprintf(buffer, "<0.1");
            auto [um, ug] = used_filament_per_role(convert(role));
            char len[64];
            ::sprintf(len, imperial_units ? "%.2fin" : "%.2fm", um);
            row(rgb(m_viewer->get_extrusion_role_color(role)),
                {_u8L(ExtrusionEntity::role_to_string(convert(role))), time > 0.0f ? dhms(time) : "", buffer, len, format_compact_weight(ug, imperial_units)},
                {{"role", int(role)}}, m_viewer->is_extrusion_role_visible(role));
        }
        for (libvgcode::EOptionType item : m_viewer->get_options()) {
            if (item != libvgcode::EOptionType::Travels) option_row(item, true);
            else {   // the travel time in the Line Type view
                const float time = m_viewer->get_travels_estimated_time();
                const float percent = total_estimated_time > 0.0f ? time / total_estimated_time : 0.0f;
                char buffer[64];
                if (percent == 0) ::sprintf(buffer, "0");
                else percent > 0.001 ? ::sprintf(buffer, "%.1f", percent * 100) : ::sprintf(buffer, "<0.1");
                row(rgb(m_viewer->get_option_color(item)),
                    {_u8L("Travel"), time > 0.0f ? dhms(time) : "", buffer, format_distance(d.stats.total_travel_distance), format_compact_count(d.stats.total_travel_moves)},
                    {{"option", int(item)}}, m_viewer->is_option_visible(item));
            }
        }
        flush_rows();
        break;
    }
    case V::Height: title(_u8L("Layer height (mm)")); append_range(V::Height, 2); break;
    case V::Width: title(_u8L("Line width (mm)")); append_range(V::Width, 2); break;
    case V::Speed: title(_u8L("Speed (mm/s)")); append_range(V::Speed, 0); travel_options(); break;
    case V::ActualSpeed: title(_u8L("Actual Speed (mm/s)")); append_range(V::ActualSpeed, 0); travel_options(); break;
    case V::Acceleration: title(_u8L("Acceleration (mm/s²)")); append_range(V::Acceleration, 0); travel_options(); break;
    case V::Jerk: title(_u8L("Jerk (mm/s)")); append_range(V::Jerk, 1); travel_options(); break;
    case V::FanSpeed: title(_u8L("Fan speed (%)")); append_range(V::FanSpeed, 0); break;
    case V::Temperature: title(_u8L("Temperature (℃)")); append_range(V::Temperature, 0); break;
    case V::PressureAdvance: title(_u8L("Pressure Advance")); append_range(V::PressureAdvance, 3); break;
    case V::VolumetricFlowRate: title(_u8L("Volumetric flow rate (mm³/s)")); append_range(V::VolumetricFlowRate, 2); break;
    case V::ActualVolumetricFlowRate: title(_u8L("Actual volumetric flow rate (mm³/s)")); append_range(V::ActualVolumetricFlowRate, 2); break;
    case V::LayerTimeLinear: title(_u8L("Layer Time")); append_range(V::LayerTimeLinear, 1); break;
    case V::LayerTimeLogarithmic: title(_u8L("Layer Time (log)")); append_range(V::LayerTimeLogarithmic, 1); break;
    case V::Tool: {
        headers({_u8L("Filament"), _u8L("Usage")});
        size_t i = 0;
        for (uint8_t extruder_id : m_viewer->get_used_extruders_ids()) {
            char buf[64];
            ::sprintf(buf, imperial_units ? "%.2f in    %s" : "%.2f m    %s", i < model_m.size() ? model_m[i] : 0.,
                      format_compact_weight(i < model_g.size() ? model_g[i] : 0., imperial_units).c_str());
            row(rgb(m_viewer->get_tool_colors()[extruder_id]), {_u8L("Extruder") + " " + std::to_string(extruder_id + 1), buf});
            ++i;
        }
        flush_rows();
        break;
    }
    case V::Summary: {
        char buf[64];
        ::sprintf(buf, imperial_units ? "%.2f in / %s" : "%.2f m / %s", d.total_used_filament / koef, format_compact_weight(d.total_weight, imperial_units).c_str());
        pairs.push_back({_u8L("Total") + ":", buf});
        ::sprintf(buf, "%.2f", d.total_cost);
        pairs.push_back({_u8L("Cost") + ":", buf});
        pairs.push_back({_u8L("Total time") + ":", dhms(time_mode.time)});
        flush_pairs();
        break;
    }
    case V::ColorPrint: {
        std::vector<std::string> h{_u8L("Filament")};
        if (displayed_columns & Model) h.push_back(_u8L("Model"));
        if (displayed_columns & Support) h.push_back(_u8L("Support"));
        if (displayed_columns & Flushed) h.push_back(_u8L("Flushed"));
        if (displayed_columns & WipeTower) h.push_back(_u8L("Tower"));
        if ((displayed_columns & ~Model) > 0) h.push_back(_u8L("Total"));
        headers(h);
        const bool multi = (displayed_columns & ~Model) > 0;
        auto cell = [&](double m, double g, bool two_lines) {
            char buf[64];
            ::sprintf(buf, imperial_units ? (two_lines ? "%.2f in\n%s" : "%.2f in    %s") : (two_lines ? "%.2f m\n%s" : "%.2f m    %s"), m,
                      format_compact_weight(g, imperial_units).c_str());
            return std::string(buf);
        };
        size_t i = 0;
        const auto &used = m_viewer->get_used_extruders_ids();
        const auto &tool_colors = m_viewer->get_tool_colors();
        for (auto extruder_idx : used) {
            if (i < model_m.size()) {
                std::vector<std::string> cols{std::to_string(extruder_idx + 1)};
                double sm = 0, sg = 0;
                if (displayed_columns & Model) { cols.push_back(cell(model_m[i], model_g[i], multi)); sm += model_m[i]; sg += model_g[i]; }
                if (displayed_columns & Support) { cols.push_back(cell(support_m[i], support_g[i], true)); sm += support_m[i]; sg += support_g[i]; }
                if (displayed_columns & Flushed) { cols.push_back(cell(flushed_m[i], flushed_g[i], true)); sm += flushed_m[i]; sg += flushed_g[i]; }
                if (displayed_columns & WipeTower) { cols.push_back(cell(tower_m[i], tower_g[i], true)); sm += tower_m[i]; sg += tower_g[i]; }
                if (multi) cols.push_back(cell(sm, sg, true));
                row(rgb(tool_colors[extruder_idx]), cols);
            }
            ++i;
        }
        if (used.size() > 1) {   // the sum of all rows
            std::vector<std::string> cols{_u8L("Total")};
            if (displayed_columns & Model) cols.push_back(cell(total_model_m, total_model_g, multi));
            if (displayed_columns & Support) cols.push_back(cell(total_support_m, total_support_g, true));
            if (displayed_columns & Flushed) cols.push_back(cell(total_flushed_m, total_flushed_g, true));
            if (displayed_columns & WipeTower) cols.push_back(cell(total_tower_m, total_tower_g, true));
            if (multi) cols.push_back(cell(total_model_m + total_support_m + total_flushed_m + total_tower_m, total_model_g + total_support_g + total_flushed_g + total_tower_g, true));
            row(nullptr, cols);
        }
        flush_rows();
        pairs.push_back({_u8L("Filament change times") + ":", format_compact_count(d.stats.total_filament_changes)});
        pairs.push_back({_u8L("Tool changes") + ":", format_compact_count(d.stats.total_extruder_changes)});
        char buf[64];
        ::sprintf(buf, "%.2f", d.total_cost);
        pairs.push_back({_u8L("Cost") + ":", buf});
        flush_pairs();
        break;
    }
    default: break;
    }

    // the settings section: the preset names a G-code file was sliced with (G-code preview only, Line Type and Tool views)
    {
        bool has_settings = !d.settings_ids.print.empty() || !d.settings_ids.printer.empty();
        bool has_filament_settings = !d.settings_ids.filament.empty();
        for (const std::string &fs : d.settings_ids.filament) has_filament_settings &= !fs.empty();
        has_settings |= has_filament_settings;
        if (d.only_gcode && (curr_view_type == V::FeatureType || curr_view_type == V::Tool) && has_settings) {
            title(_u8L("Settings"));
            if (!d.settings_ids.printer.empty()) pairs.push_back({_u8L("Printer") + ":", d.settings_ids.printer});
            if (!d.settings_ids.print.empty()) pairs.push_back({_u8L("Print settings") + ":", d.settings_ids.print});
            if (!d.settings_ids.filament.empty())
                for (unsigned char i : m_viewer->get_used_extruders_ids())
                    if (i < d.settings_ids.filament.size() && !d.settings_ids.filament[i].empty()) {
                        std::string txt = _u8L("Filament");
                        txt += (m_viewer->get_used_extruders_count() == 1) ? ":" : " " + std::to_string(i + 1);
                        pairs.push_back({txt, d.settings_ids.filament[i]});
                    }
            flush_pairs();
        }
    }

    // the plate's custom G-codes with their layer and time
    if (!d.custom_gcodes.empty()) {
        headers({_u8L("Custom G-code"), _u8L("Layer"), _u8L("Time")});
        std::vector<double> zs;   // get_layers_zs
        for (float z : layers_zs()) zs.push_back(double(z));
        const std::vector<float> layer_times = m_viewer->get_layers_estimated_times();
        // find_close_layer_idx: the layer whose Z is the nearest within IMSlider's epsilon() (0.0011), else -1
        auto find_close_layer_idx = [](const std::vector<double> &zs, double z, double eps) {
            if (zs.empty()) return -1;
            auto it_h = std::lower_bound(zs.begin(), zs.end(), z);
            if (it_h == zs.end()) {
                auto it_l = it_h;
                --it_l;
                if (z - *it_l < eps) return int(zs.size() - 1);
            } else if (it_h == zs.begin()) {
                if (*it_h - z < eps) return 0;
            } else {
                auto it_l = it_h;
                --it_l;
                const double dist_l = z - *it_l, dist_h = *it_h - z;
                if (std::min(dist_l, dist_h) < eps) return (dist_l < dist_h) ? int(it_l - zs.begin()) : int(it_h - zs.begin());
            }
            return -1;
        };
        for (const CustomGCode::Item &item : d.custom_gcodes) {
            std::string name;
            switch (item.type) {
            case CustomGCode::PausePrint: name = _u8L("Pause"); break;
            case CustomGCode::Template: name = _u8L("Template"); break;
            case CustomGCode::ToolChange: name = _u8L("Tool Change"); break;
            case CustomGCode::Custom: name = _u8L("Custom"); break;
            default: name = _u8L("Unknown"); break;
            }
            const int layer = find_close_layer_idx(zs, item.print_z, 0.0011);
            float t = 0;
            for (int k = 0; k < layer && k < int(layer_times.size()); ++k) t += layer_times[k];
            row(nullptr, {name, std::to_string(layer + 1), dhms(t)});
        }
        flush_rows();
    }

    // the time estimation block
    std::string time_title = curr_view_type == V::FeatureType ? _u8L("Total estimation") : _u8L("Time Estimation");
    std::vector<std::string> time_strs;
    for (const auto &m : d.stats.modes)
        if (m.time > 0.0f && std::find(time_strs.begin(), time_strs.end(), dhms(m.time)) == time_strs.end()) time_strs.push_back(dhms(m.time));
    const bool can_show_mode_button = time_strs.size() > 1;
    if (can_show_mode_button && m_viewer->get_time_mode() == libvgcode::ETimeMode::Normal) time_title += " [" + _u8L("Normal mode") + "]";
    title(time_title);
    if (curr_view_type == V::FeatureType) {
        char buf[64];
        ::sprintf(buf, imperial_units ? "%.2f in" : "%.2f m", d.total_used_filament / koef);
        pairs.push_back({_u8L("Total Filament") + ":", std::string(buf) + "  " + format_compact_weight(d.total_weight, imperial_units)});
        const double exclude_m = total_support_m + total_flushed_m + total_tower_m, exclude_g = total_support_g + total_flushed_g + total_tower_g;
        ::sprintf(buf, imperial_units ? "%.2f in" : "%.2f m", d.total_used_filament / koef - exclude_m);
        pairs.push_back({_u8L("Model Filament") + ":", std::string(buf) + "  " + format_compact_weight(d.total_weight - exclude_g, imperial_units)});
        ::sprintf(buf, "%.2f", d.total_cost);
        pairs.push_back({_u8L("Cost") + ":", buf});
    }
    if (time_mode.prepare_time != 0.0f) pairs.push_back({_u8L("Prepare time") + ":", dhms(time_mode.prepare_time)});
    pairs.push_back({_u8L("Model printing time") + ":", dhms(time_mode.time - time_mode.prepare_time)});
    pairs.push_back({_u8L("Total time") + ":", dhms(time_mode.time)});
    flush_pairs();
    if (can_show_mode_button)
        sections.push_back({{"button", m_viewer->get_time_mode() == libvgcode::ETimeMode::Normal ? _u8L("Show stealth mode") : _u8L("Show normal mode")},
                            {"time_mode", m_viewer->get_time_mode() == libvgcode::ETimeMode::Normal ? 1 : 0}});
    if (curr_view_type == V::ColorPrint) {
        headers({_u8L("Options")});
        for (auto item : m_viewer->get_options()) option_row(item, false);
        flush_rows();
    }
    // ORCA: the Filament Grouping panel only on the Summary and Filament views (render_legend_color_arr_recommen)
    if (d.nozzle_nums > 1 && (curr_view_type == V::Summary || curr_view_type == V::ColorPrint))
        sections.push_back({{"grouping", filament_grouping()}});
    out["sections"] = sections;
    return out;
}

// GCodeViewer::render_legend_color_arr_recommen as data: the filaments per nozzle, the tips against the optimal grouping
// or a one-nozzle printer, and the panel's links
json Preview::filament_grouping()
{
    const LegendData &d = m_legend;
    const float delta_weight_to_single_ext = float(d.flush_weight_single - d.flush_weight_curr);
    const float delta_weight_to_best = float(d.flush_weight_curr - d.flush_weight_best);
    const int delta_change_to_single_ext = d.flush_changes_single - d.flush_changes_curr;
    const int delta_change_to_best = d.flush_changes_curr - d.flush_changes_best;
    const bool any_less_to_single_ext = delta_weight_to_single_ext > EPSILON || delta_change_to_single_ext > 0;
    const bool any_more_to_best = delta_weight_to_best > EPSILON || delta_change_to_best > 0;
    auto display_type = [](const LegendData::ExtruderFilament &f) {
        if (f.is_support_filament && (f.type == "PLA" || f.type == "PA" || f.type == "ABS")) return "Sup." + f.type;
        return f.type;
    };
    auto nozzle = [&](const std::string &title, const std::vector<LegendData::ExtruderFilament> &list) {
        json fs = json::array();
        for (const auto &f : list) fs.push_back({{"type", display_type(f)}, {"color", f.hex_color}, {"id", int(f.filament_id) + 1}});
        return json{{"title", title}, {"filaments", fs}};
    };
    auto number_format = [](float num) {
        if (num > 1000) {
            std::string number_str = std::to_string(num);
            return std::stoi(number_str.substr(0, 3));
        }
        return static_cast<int>(num);
    };
    json tips = json::array();
    bool is_optimal_group = true;
    if (any_more_to_best) {
        is_optimal_group = false;
        tips.push_back(_u8L("Tips:"));
        tips.push_back(_u8L("Current grouping of slice result is not optimal."));
        std::string tip;
        if (delta_weight_to_best >= 0 && delta_change_to_best >= 0)
            tip = GUI::format(_L_PLURAL("Increase %1%g filament and %2% change compared to optimal grouping.",
                                        "Increase %1%g filament and %2% changes compared to optimal grouping.", delta_change_to_best),
                              number_format(delta_weight_to_best), delta_change_to_best);
        else if (delta_weight_to_best >= 0 && delta_change_to_best < 0)
            tip = GUI::format(_L_PLURAL("Increase %1%g filament and save %2% change compared to optimal grouping.",
                                        "Increase %1%g filament and save %2% changes compared to optimal grouping.", std::abs(delta_change_to_best)),
                              number_format(delta_weight_to_best), std::abs(delta_change_to_best));
        else if (delta_weight_to_best < 0 && delta_change_to_best >= 0)
            tip = GUI::format(_L_PLURAL("Save %1%g filament and increase %2% change compared to optimal grouping.",
                                        "Save %1%g filament and increase %2% changes compared to optimal grouping.", delta_change_to_best),
                              number_format(std::abs(delta_weight_to_best)), delta_change_to_best);
        tips.push_back(tip);
    } else if (any_less_to_single_ext) {
        std::string tip;
        if (delta_weight_to_single_ext >= 0 && delta_change_to_single_ext >= 0)
            tip = GUI::format(_L_PLURAL("Save %1%g filament and %2% change compared to a printer with one nozzle.",
                                        "Save %1%g filament and %2% changes compared to a printer with one nozzle.", delta_change_to_single_ext),
                              number_format(delta_weight_to_single_ext), delta_change_to_single_ext);
        else if (delta_weight_to_single_ext >= 0 && delta_change_to_single_ext < 0)
            tip = GUI::format(_L_PLURAL("Save %1%g filament and increase %2% change compared to a printer with one nozzle.",
                                        "Save %1%g filament and increase %2% changes compared to a printer with one nozzle.", std::abs(delta_change_to_single_ext)),
                              number_format(delta_weight_to_single_ext), std::abs(delta_change_to_single_ext));
        else if (delta_weight_to_single_ext < 0 && delta_change_to_single_ext >= 0)
            tip = GUI::format(_L_PLURAL("Increase %1%g filament and save %2% change compared to a printer with one nozzle.",
                                        "Increase %1%g filament and save %2% changes compared to a printer with one nozzle.", delta_change_to_single_ext),
                              number_format(std::abs(delta_weight_to_single_ext)), delta_change_to_single_ext);
        tips.push_back(tip);
    }
    json links = json::array();
    if (!is_optimal_group) links.push_back({{"id", "set_optimal"}, {"label", _u8L("Set to Optimal")}});
    links.push_back({{"id", "regroup"}, {"label", _u8L("Regroup filament")}});
    return {{"title", _u8L("Filament Grouping")},
            {"left", nozzle(_u8L("Left nozzle"), d.left_filaments)},
            {"right", nozzle(_u8L("Right nozzle"), d.right_filaments)},
            {"note", _u8L("Please place filaments on the printer based on grouping result.")},
            {"tips", tips},
            {"optimal", is_optimal_group},
            {"wiki", "https://e.bambulab.com/t?c=mOkvsXkJ9pldGYp9"},
            {"links", links}};
}

// GCodeWindow::render's lines: `count` lines centred on the current move's G-code line
json Preview::gcode_lines(int count)
{
    std::lock_guard<std::mutex> l(m_mutex);
    const LegendData &d = m_legend;
    if (!m_viewer || !m_has_data || d.lines_ends.empty() || count <= 0) return nullptr;
    const uint64_t curr_line_id = m_viewer->get_current_vertex().gcode_id;
    if (curr_line_id == 0) return nullptr;
    const uint64_t lines_count = uint64_t(count), half = lines_count / 2;
    uint64_t start_id = curr_line_id >= half ? curr_line_id - half : 0;
    uint64_t end_id = start_id + lines_count - 1;
    if (end_id >= uint64_t(d.lines_ends.size())) {
        end_id = uint64_t(d.lines_ends.size()) - 1;
        start_id = end_id >= lines_count - 1 ? end_id - lines_count + 1 : 0;
    }
    std::ifstream f(d.filename, std::ios::binary);
    if (!f) return nullptr;
    json lines = json::array();
    for (uint64_t id = std::max<uint64_t>(start_id, 1); id <= end_id; ++id) {
        const size_t start = id == 1 ? 0 : d.lines_ends[id - 2], end = d.lines_ends[id - 1];
        const size_t original_len = end > start ? end - start : 0, len = std::min(original_len, size_t(55 * 4));
        std::string gline(len, '\0');
        f.seekg(std::streamoff(start));
        f.read(gline.data(), std::streamsize(len));
        while (!gline.empty() && (gline.back() == '\n' || gline.back() == '\r')) gline.pop_back();
        if (gline.size() > 55) gline = gline.substr(0, 52) + "...";   // Orca: truncate long lines
        std::string command, parameters, comment;
        const size_t comment_start = gline.find(';');
        if (comment_start == std::string::npos) command = gline;
        else { command = gline.substr(0, comment_start); comment = gline.substr(comment_start); }
        if (!command.empty()) {
            const size_t sp = command.find(' ');
            if (sp != std::string::npos) { parameters = command.substr(sp); command = command.substr(0, sp); }
        }
        lines.push_back({{"id", id}, {"command", command}, {"parameters", parameters}, {"comment", comment}, {"current", id == curr_line_id}});
    }
    return lines;
}

void Preview::set(const json &a)
{
    std::lock_guard<std::mutex> l(m_mutex);
    if (!m_pending_set.is_array()) m_pending_set = json::array();
    m_pending_set.push_back(a);
}

// layer range / move range / view type / role and option visibility (the legend and the sliders); GL thread
void Preview::apply(const json &a)
{
    if (!m_viewer || !m_has_data) return;
    // T65: "Show raw G-code (belt only)" (toggle_belt_show_designed, then refresh_belt_view)
    if (a.contains("belt_raw") && m_belt_view && a["belt_raw"].get<bool>() == m_belt_designed) {
        m_belt_designed = !m_belt_designed;
        try { load(); } catch (const std::exception &ex) { __android_log_print(ANDROID_LOG_ERROR, "orcacore", "preview load: %s", ex.what()); }
        if (!m_has_data) return;
    }
    bool layers_changed = false;
    if (a.contains("layer_range")) {
        size_t n = m_viewer->get_layers_count();
        if (n > 0) m_viewer->set_layers_view_range(std::min(a["layer_range"][0].get<size_t>(), n - 1), std::min(a["layer_range"][1].get<size_t>(), n - 1));
        layers_changed = n > 0;
    }
    if (a.contains("view_range")) {
        const auto &en = m_viewer->get_view_enabled_range();
        size_t lo = std::clamp(a["view_range"][0].get<size_t>(), en[0], en[1]), hi = std::clamp(a["view_range"][1].get<size_t>(), en[0], en[1]);
        m_viewer->set_view_visible_range(lo, std::max(lo, hi));
    }
    if (a.contains("view_type")) m_viewer->set_view_type(libvgcode::EViewType(a["view_type"].get<int>()));
    if (a.contains("toggle_role")) m_viewer->toggle_extrusion_role_visibility(libvgcode::EGCodeExtrusionRole(a["toggle_role"].get<int>()));
    if (a.contains("toggle_option")) m_viewer->toggle_option_visibility(libvgcode::EOptionType(a["toggle_option"].get<int>()));
    if (a.contains("top_layer_only") && a["top_layer_only"].get<bool>() != m_viewer->is_top_layer_only_view_range())
        m_viewer->toggle_top_layer_only_view_range();
    if (a.contains("time_mode")) m_viewer->set_time_mode(libvgcode::ETimeMode(a["time_mode"].get<int>()));
    if (a.contains("view_type") && libvgcode::EViewType(a["view_type"].get<int>()) == libvgcode::EViewType::FeatureType)
        for (auto role : m_viewer->get_extrusion_roles())   // reset_visible
            if (!m_viewer->is_extrusion_role_visible(role)) m_viewer->toggle_extrusion_role_visibility(role);
    if (a.contains("view_type")) {   // the legend combo's pick (saved by update())
        const std::string name = view_type_to_config_name(libvgcode::EViewType(a["view_type"].get<int>()));
        if (!name.empty()) m_save_last_view_type = name;
    }
    // T34, the moves slider as 2.5.1 rebuilds it: set_layers_z_range -> update_moves_slider(true) (the thumb to the end,
    // or kept at the start when it was there); a legend pick / toggle -> update_moves_slider() (the thumb stays on its
    // G-code line); then the slider's change sets the visible range (update_sequential_view_current)
    const bool rebuilt = a.contains("view_type") || a.contains("toggle_role") || a.contains("toggle_option") || a.contains("top_layer_only");
    if (layers_changed) { update_moves_slider(true); apply_moves_slider(); }
    else if (rebuilt) { update_moves_slider(false); apply_moves_slider(); }
    else if (a.contains("view_range")) update_moves_slider(false);   // a vertex range set directly: the thumb follows, no snap
    if (a.contains("moves") && a["moves"].is_number()) {   // IMSlider::SetHigherValue (the thumb dragged to an index)
        set_moves_higher(a["moves"].get<int>());
        apply_moves_slider();
    }
    if (a.contains("moves_step") && a["moves_step"].is_string()) {
        // GLCanvas3D::handle_shortcut MovesSliderLeft / Right / Start / End (step_slider: increment 5 while the key is held)
        const std::string step = a["moves_step"].get<std::string>();
        const int increment = std::max(1, a.value("increment", 1));
        const bool one_layer = a.value("one_layer", false);
        const auto &lr = m_viewer->get_layers_view_range();
        const int layer_high = int(lr[1]), layer_max = int(std::max<size_t>(1, m_viewer->get_layers_count())) - 1;
        if (step == "left") {
            if (m_moves.high == 0 && layer_high > 0) {
                set_moves_higher(m_moves.max);
                step_layers_higher(-1, one_layer);
            } else
                set_moves_higher(m_moves.high - increment);
        } else if (step == "right") {
            if (m_moves.high == m_moves.max && layer_high < layer_max) {
                set_moves_higher(0);
                step_layers_higher(1, one_layer);
            } else
                set_moves_higher(m_moves.high + increment);
        } else if (step == "start")
            set_moves_higher(0);
        else if (step == "end")
            set_moves_higher(m_moves.max);
        apply_moves_slider();
    }
}

// GCodeViewer::update_moves_slider: the slider's values over the enabled range (the vertex ids + 1, the moves of one G-code
// line, as G2 / G3 arcs give, merged to the last one), the G-code line ids as the alternate values, the selection span at
// the visible range's lines, and with set_to_max the thumb to the end, or to the start when it was at the start
void Preview::update_moves_slider(bool set_to_max)
{
    if (!m_viewer || m_viewer->get_vertices_count() == 0) return;
    const libvgcode::Interval &range = m_viewer->get_view_enabled_range();
    const libvgcode::Interval &visible_range = m_viewer->get_view_visible_range();
    uint32_t last_gcode_id = m_viewer->get_vertex_at(range[0]).gcode_id;
    const uint32_t gcode_id_min = m_viewer->get_vertex_at(visible_range[0]).gcode_id;
    const uint32_t gcode_id_max = m_viewer->get_vertex_at(visible_range[1]).gcode_id;
    std::vector<uint32_t> values, alternate_values;
    const size_t range_size = range[1] >= range[0] ? range[1] - range[0] + 1 : 0;
    values.reserve(range_size);
    alternate_values.reserve(range_size);
    int visible_range_min_id = -1, visible_range_max_id = -1, counter = 0;
    for (size_t i = range[0]; i <= range[1]; ++i) {
        const uint32_t gcode_id = m_viewer->get_vertex_at(i).gcode_id;
        bool skip = false;
        if (i > range[0]) {
            // skip consecutive moves with same gcode id (resulting from processing G2 and G3 lines)
            if (last_gcode_id == gcode_id) {
                values.back() = uint32_t(i + 1);
                skip = true;
            } else
                last_gcode_id = gcode_id;
        }
        if (!skip) {
            values.emplace_back(uint32_t(i + 1));
            alternate_values.emplace_back(gcode_id);
            if (alternate_values.back() == gcode_id_min) visible_range_min_id = counter;
            else if (alternate_values.back() == gcode_id_max) visible_range_max_id = counter;
            ++counter;
        }
    }
    if (values.empty()) { m_moves = MovesSlider(); return; }
    const int span_min_id = visible_range_min_id >= 0 ? visible_range_min_id : 0;
    const int span_max_id = visible_range_max_id >= 0 ? visible_range_max_id : int(values.size()) - 1;
    const bool keep_min = m_moves.high == 0;   // GetActiveValue() == GetMinValue(): the thumb is the higher one, min 0
    m_moves.values = std::move(values);
    m_moves.alternate = std::move(alternate_values);
    m_moves.max = int(m_moves.values.size()) - 1;
    // SetSelectionSpan
    m_moves.low = std::max(span_min_id, 0);
    m_moves.high = std::max(std::min(span_max_id, m_moves.max), m_moves.low);
    if (set_to_max) set_moves_higher(keep_min ? 0 : m_moves.max);
}

void Preview::set_moves_higher(int value)
{
    m_moves.high = std::clamp(value, 0, std::max(0, m_moves.max));
    if (m_moves.high <= m_moves.low) m_moves.low = m_moves.high;   // correct_higher_value
}

void Preview::apply_moves_slider()
{
    if (!m_viewer || m_moves.values.empty()) return;
    const size_t n = m_moves.values.size();
    const uint32_t first = m_moves.values[size_t(std::clamp(m_moves.low, 0, int(n) - 1))] - 1;
    const uint32_t last = m_moves.values[size_t(std::clamp(m_moves.high, 0, int(n) - 1))] - 1;
    m_viewer->set_view_visible_range(first, std::max(first, last));
}

void Preview::step_layers_higher(int delta, bool one_layer)
{
    const size_t n = m_viewer->get_layers_count();
    if (n == 0) return;
    const auto &lr = m_viewer->get_layers_view_range();
    int low = int(lr[0]), high = std::clamp(int(lr[1]) + delta, 0, int(n) - 1);
    if (high <= low || one_layer) low = high;   // correct_higher_value; step_slider's one layer mode
    m_viewer->set_layers_view_range(uint32_t(low), uint32_t(high));
    update_moves_slider(true);
}

void Preview::update_marker_flag()
{
    if (!m_viewer || !m_has_data) return;
    m_show_marker = m_show_marker || m_viewer->get_view_visible_range()[1] != m_viewer->get_view_full_range()[1];
}

} // namespace orca

namespace orca {
static Commands reg({
    {"preview.gcode_lines", [](const json &a) { return Preview::get().gcode_lines(a.value("count", 20)); }},
});
namespace {
using namespace Slic3r;
#include "slic3r/GUI/ToolpathsObjExporter.inc"
const float ToolpathsObjExporter::Cap_Rounding_Factor = 0.25f;
} // namespace

bool Preview::export_toolpaths_to_obj(const std::string &path)
{
    std::lock_guard<std::mutex> l(m_mutex);
    if (!m_viewer || !m_has_data) return false;
    ToolpathsObjExporter exporter(*m_viewer);
    exporter.export_to(path);
    return true;
}

static Commands reg_export({
    {"preview.export_obj", [](const json &a) {
        if (!Preview::get().export_toolpaths_to_obj(str_arg(a, "path"))) throw CommandError("no toolpaths");
        return json(nullptr);
    }},
});

// T34: GCodeViewer::render_all_plates_stats as data, and the plate toolbar's stats item as GLCanvas3D sets it
// (_update_select_plate_toolbar_stats_item: shown with more than one non-empty plate; _render_imgui_select_plate_toolbar:
// percent of the non-empty plates sliced and ready for print, its slice state, and gcode_result_valid). `stats` is the
// window's content, only when the desktop would draw it (every non-empty plate sliced, every result with moves).
json Preview::all_plates_stats()
{
    Core &core = Core::get();
    Plater &p = Plater::get();
    std::vector<int> nonempty;   // PartPlateList::get_nonempty_plate_list (a failed slice counts: the plate has models)
    for (int i = 0; i < int(p.plates.size()); ++i)
        if (!p.plates[i].instances.empty()) nonempty.push_back(i);
    std::lock_guard<std::mutex> rl(Slicer::get().result_mutex);
    auto ready_for_print = [&](int i) -> const PlateSlice * {   // is_slice_result_valid && is_slice_result_ready_for_print
        const PlateSlice *ps = Slicer::get().current(i);
        if (!ps) return nullptr;
        const GCodeProcessorResult &r = ps->result;
        return !r.toolpath_outside && r.gcode_check_result.error_code == 0 && !const_cast<GCodeProcessorResult &>(r).filament_printable_reuslt.has_value() ? ps : nullptr;
    };
    size_t sliced_plates_cnt = 0;
    bool failed = false, gcode_result_valid = true;
    for (int i : nonempty) {
        if (ready_for_print(i)) ++sliced_plates_cnt;
        else if (Slicer::get().current(i)) failed = true;   // a valid result that is not ready for print: SLICE_FAILED
        const PlateSlice *ps = Slicer::get().slice(i);
        if (!ps || ps->result.moves.empty()) gcode_result_valid = false;
    }
    const float percent = nonempty.empty() ? 0.f : float(sliced_plates_cnt) / float(nonempty.size()) * 100.0f;
    std::string state = "slicing";
    if (percent == 0.0f) state = "unsliced";
    else if (sliced_plates_cnt == nonempty.size()) state = "sliced";
    if (failed) state = "failed";
    json out = {{"show_item", nonempty.size() > 1}, {"percent", percent}, {"state", state}, {"valid", gcode_result_valid},
                {"plates", nonempty}, {"stats", nullptr}};
    if (nonempty.size() < 2 || state != "sliced" || !gcode_result_valid) return out;

    const bool imperial_units = core.app_config->get("use_inches") == "1";
    const GCodeProcessorResult &front = Slicer::get().slice(nonempty.front())->result;
    const std::vector<float> &filament_diameters = front.filament_diameters, &filament_densities = front.filament_densities;
    std::vector<std::string> colour_strings;   // Plater::get_extruder_colors_from_plater_config
    if (auto *fc = core.full_config().option<ConfigOptionStrings>("filament_colour")) colour_strings = fc->values;
    const size_t max_extruders_colors = colour_strings.size();
    libvgcode::ETimeMode time_mode = libvgcode::ETimeMode::Normal;
    {
        std::lock_guard<std::mutex> l(m_mutex);
        if (m_viewer) time_mode = m_viewer->get_time_mode();
    }
    std::map<int, double> model_volume, flushed_volume, wipe_tower_volume, support_volume;   // per extruder, all plates
    float total_time_all_plates = 0.0f, total_cost_all_plates = 0.0f;
    for (int i : nonempty) {
        const PlateSlice *ps = Slicer::get().slice(i);
        const PrintEstimatedStatistics &st = ps->result.print_statistics;
        for (int e : PlateTower(i).get_extruders(true, core.full_config(), core.preset_bundle->project_config)) {
            const int extruder_id = e - 1;
            // Skip stale/overflow extruder indices (BambuStudio STUDIO-15763)
            if (extruder_id < 0 || size_t(extruder_id) >= max_extruders_colors) continue;
            auto add = [extruder_id](std::map<int, double> &to, const std::map<size_t, double> &from) {
                auto it = from.find(size_t(extruder_id));
                to[extruder_id] += it == from.end() ? 0.0 : it->second;
            };
            add(model_volume, st.model_volumes_per_extruder);
            add(flushed_volume, st.flush_per_filament);
            add(wipe_tower_volume, st.wipe_tower_volumes_per_extruder);
            add(support_volume, st.support_volumes_per_extruder);
        }
        total_time_all_plates += st.modes[size_t(time_mode)].time;
        if (ps->print) total_cost_all_plates += float(ps->print->print_statistics().total_cost);
    }
    auto get_used_filament_from_volume = [&](double volume, int extruder_id) {
        const double koef = imperial_units ? 1.0 / in_to_mm : 0.001;
        const double d = size_t(extruder_id) < filament_diameters.size() ? filament_diameters[extruder_id] : 1.75;
        const double rho = size_t(extruder_id) < filament_densities.size() ? filament_densities[extruder_id] : 1.0;
        return std::pair<double, double>{koef * volume / (PI * sqr(0.5 * d)), volume * rho * 0.001};
    };
    enum { Model = 1, Flushed = 2, WipeTower = 4, Support = 8 };
    int displayed_columns = 0;
    struct Use { double m{0}, g{0}; };
    struct Row { int id; Use model, flushed, tower, support; };
    std::vector<Row> rows;
    for (const auto &[id, vol] : model_volume) {
        Row r{id};
        auto use = [&](const std::map<int, double> &from, int column) {
            auto it = from.find(id);
            const auto [m, g] = get_used_filament_from_volume(it == from.end() ? 0.0 : it->second, id);
            if (m != 0.0 || g != 0.0) displayed_columns |= column;
            return Use{m, g};
        };
        r.model = use(model_volume, Model);
        r.flushed = use(flushed_volume, Flushed);
        r.tower = use(wipe_tower_volume, WipeTower);
        r.support = use(support_volume, Support);
        rows.push_back(r);
    }
    json columns = json::array();
    if (displayed_columns & Model) { columns.push_back(_u8L("Filament")); columns.push_back(_u8L("Model")); }
    if (displayed_columns & Support) columns.push_back(_u8L("Support"));
    if (displayed_columns & Flushed) columns.push_back(_u8L("Flushed"));
    if (displayed_columns & WipeTower) columns.push_back(_u8L("Tower"));
    const bool others = (displayed_columns & ~Model) > 0;
    if (others) columns.push_back(_u8L("Total"));
    auto text = [&](const Use &u, bool one_line) {
        char buf[64];
        const std::string weight_text = format_compact_weight(u.g, imperial_units);
        ::sprintf(buf, one_line ? (imperial_units ? "%.2f in    %s" : "%.2f m    %s") : (imperial_units ? "%.2f in\n%s" : "%.2f m\n%s"), u.m,
                  weight_text.c_str());
        return std::string(buf);
    };
    auto use_json = [](const Use &u) { return json{{"m", u.m}, {"g", u.g}}; };
    json jrows = json::array();
    for (const Row &r : rows) {
        ColorRGBA c = ColorRGBA::WHITE();
        if (size_t(r.id) < colour_strings.size()) decode_color(colour_strings[r.id], c);
        // adjust_color_for_rendering (3DScene.cpp, 2.5.1): black lifted, a clear colour at the least opacity that shows it
        const float alpha = std::max(c.a(), 0.1f);
        if (c.r() < 0.18f && c.g() < 0.18f && c.b() < 0.18f) { const float grey = 0.18f + 0.3f * (1.0f - alpha); c = ColorRGBA(grey, grey, grey, alpha); }
        else c.a(alpha);
        json cells = json::array({std::to_string(r.id + 1)});
        Use sum;
        if (displayed_columns & Model) { cells.push_back(text(r.model, !others)); sum.m += r.model.m; sum.g += r.model.g; }
        if (displayed_columns & Support) { cells.push_back(text(r.support, false)); sum.m += r.support.m; sum.g += r.support.g; }
        if (displayed_columns & Flushed) { cells.push_back(text(r.flushed, false)); sum.m += r.flushed.m; sum.g += r.flushed.g; }
        if (displayed_columns & WipeTower) { cells.push_back(text(r.tower, false)); sum.m += r.tower.m; sum.g += r.tower.g; }
        if (others) cells.push_back(text(sum, false));
        jrows.push_back({{"filament", r.id}, {"color", {c.r(), c.g(), c.b(), c.a()}}, {"cells", cells}, {"model", use_json(r.model)},
                         {"support", use_json(r.support)}, {"flushed", use_json(r.flushed)}, {"tower", use_json(r.tower)},
                         {"total", use_json(sum)}});
    }
    char cost[64];
    ::sprintf(cost, "%.2f", total_cost_all_plates);
    out["stats"] = {{"title", _u8L("Statistics of All Plates")},
                    {"columns", columns},
                    {"rows", jrows},
                    {"estimation_title", _u8L("Total estimation")},
                    {"time_label", _u8L("Total time") + ":"},
                    {"time", total_time_all_plates},
                    {"time_text", short_time(get_time_dhms(total_time_all_plates))},
                    {"cost_label", _u8L("Total cost") + ":"},
                    {"cost", total_cost_all_plates},
                    {"cost_text", std::string(cost)},
                    {"imperial", imperial_units}};
    return out;
}

static Commands reg_stats({
    {"preview.all_plates_stats", [](const json &) { return Preview::get().all_plates_stats(); }},
});

size_t Preview::layers_count() const { return m_viewer && m_has_data ? m_viewer->get_layers_count() : 0; }
size_t Preview::vertices_count() const { return m_viewer && m_has_data ? m_viewer->get_vertices_count() : 0; }
void Preview::set_top_layer(size_t top)
{
    if (!m_viewer || !m_has_data) return;
    m_viewer->set_layers_view_range(m_viewer->get_layers_view_range()[0], top);
}
void Preview::notify()
{
    if (m_viewer && m_has_data) Host::event("preview", info());
}

std::array<size_t, 2> Preview::layers_view_range() const
{
    if (!m_viewer || !m_has_data) return {0, 0};
    const auto &r = m_viewer->get_layers_view_range();
    return {size_t(r[0]), size_t(r[1])};
}

} // namespace orca
