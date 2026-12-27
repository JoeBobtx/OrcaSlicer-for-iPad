// The G-code preview of the current plate: libvgcode (Orca's G-code viewer library), fed with the slice result.
#pragma once
#include <array>
#include <atomic>
#include <memory>
#include <mutex>
#include <vector>

#include <Eigen/Geometry>
#include <nlohmann/json.hpp>

#include "libslic3r/BoundingBox.hpp"
#include "libslic3r/CustomGCode.hpp"
#include "libslic3r/GCode/GCodeProcessor.hpp"

namespace libvgcode { class Viewer; }

namespace orca {

class Preview
{
public:
    static Preview &get();
    void gl_created();
    // iOS: the viewer without a GL context (the Metal renderer draws its data); idempotent
    void ensure_viewer();
    // iOS: info() under the preview mutex, for the preview.info command (any thread)
    nlohmann::json info_locked();
    // iOS: the loaded viewer for the Metal backend (call with the lock from lock_viewer())
    libvgcode::Viewer *viewer() { return m_has_data ? m_viewer.get() : nullptr; }
    std::unique_lock<std::mutex> lock_viewer() { return std::unique_lock<std::mutex>(m_mutex); }
    // GL thread: (re)load when the result changed, then draw. true: needs another frame
    bool render(const Eigen::Matrix4f &view, const Eigen::Matrix4f &proj);
    // GL thread: the pending result / changes, loaded before the frame draws anything
    void update();
    // Realistic View: the toolpaths as shadow casters (their box up to the top shown layer, and what changes them)
    bool shadow_casters(Slic3r::BoundingBoxf3 &bb, size_t &signature);
    // SequentialView::Marker: where the tool is once the moves slider has left the end (m_show_marker, kept until the
    // next load), the result's z offset, and whether the Filament view colours the toolpaths (GL thread)
    // T65: nozzle_axis = Marker::set_nozzle_axis, tilted in the designed view of a belt printer
    bool tool_marker(Slic3r::Vec3f &pos, float &z_offset, bool &color_by_filament, Slic3r::Vec3d &nozzle_axis);
    // T65, belt printers (GCodeViewer): is_belt_view(), and what the designed view did to the toolpaths, for the masses
    // (GL thread, like layers_view_range)
    size_t loads() const { return m_loads; }   // other toolpaths with the same counts (a belt toggle, a moved object)
    // GCodeViewer::load's m_paths_bounding_box, once per load: get_extrusion_bounding_box walks the whole print
    const std::array<std::array<float, 3>, 2> &extrusions_box();   // a libvgcode::AABox
    bool is_belt_view() const { return m_belt_view && m_has_data; }
    const Slic3r::Transform3d &belt_transform() const { return m_belt_transform; }
    // GCodeViewer::set_clipping_plane: the section view; cuts away where dot(plane, (x, y, z, 1)) < 0
    void set_clipping_plane(const std::array<float, 4> &plane);
    void render_shadow_casters(const Eigen::Matrix4f &light_view, const Eigen::Matrix4f &light_proj, const Slic3r::Vec3d &eye);
    void result_changed(int plate) { m_pending = true; m_plate = plate; }
    // round 5b (Plater::invalidate_slices, any thread): a change made the plates' slices stale. The next frame drops
    // the shown toolpaths (GLCanvas3D::reset_gcode_toolpaths); a stale result is never loaded (GUI_Preview's
    // load_print_as_fff: the G-code preview only while the plate's slice result is valid, or a G-code file is shown)
    void slice_invalidated();
    bool pending() const { return m_pending; }   // iOS: a result waits to be loaded
    // GCodeViewer::get_layers_z_range: the shown layer ids (GL thread)
    std::array<size_t, 2> layers_view_range() const;
    void show_plate(int plate) { if (plate != m_plate) { m_plate = plate; m_pending = true; } }
    int plate() const { return m_plate; }   // iOS: the plate whose result is shown (MetalRenderer offsets by its origin)

    // the legend / slider state (GL thread; sent to the app as "preview" events)
    nlohmann::json info();
    // queue a change for the GL thread (the caller requests a frame)
    void set(const nlohmann::json &a);

    // the G-code window's lines around the current move (GCodeViewer::SequentialView::GCodeWindow)
    nlohmann::json gcode_lines(int count);
    // the 3D scene benchmark (GL thread): what is loaded, and the top of the shown layers as the layer slider moves it
    bool   has_data() const { return m_has_data; }
    size_t layers_count() const;
    size_t vertices_count() const;
    void   set_top_layer(size_t top);
    // the slider follows (a "preview" event)
    void   notify();

    // GCodeViewer::export_toolpaths_to_obj (the visible toolpaths); false when nothing is loaded
    bool export_toolpaths_to_obj(const std::string &path);

    // GCodeViewer::default_view_type_choices: (config value, translated label) pairs of the Preferences' "Default view
    // type" combo (preview_default_view_type)
    static std::vector<std::pair<std::string, std::string>> default_view_type_choices();

    // T34: GCodeViewer::render_all_plates_stats as data (the "Statistics of All Plates" window) and the plate toolbar's
    // stats item (GLCanvas3D::_update_select_plate_toolbar_stats_item / _render_imgui_select_plate_toolbar); engine lock held
    nlohmann::json all_plates_stats();

private:
    // what GCodeViewer::load keeps from the result for the legend (render_legend) and the G-code window
    struct LegendData
    {
        Slic3r::PrintEstimatedStatistics stats;
        double total_weight{0}, total_used_filament{0}, total_cost{0};   // PrintStatistics of the plate's print
        std::vector<float> diameters, densities;
        std::array<unsigned, size_t(Slic3r::EMoveType::Count)> counts{};
        std::array<std::array<float, size_t(Slic3r::PrintEstimatedStatistics::ETimeMode::Count)>, size_t(Slic3r::EMoveType::Count)> times{};
        std::array<float, size_t(Slic3r::EMoveType::Count)> distances{};
        std::vector<Slic3r::CustomGCode::Item> custom_gcodes;
        size_t extruders_count{1};
        int nozzles{1};
        std::string filename;
        std::vector<size_t> lines_ends;
        // T32: the settings section (G-code file preview only) and the Filament Grouping panel (BBL multi-nozzle)
        Slic3r::GCodeProcessorResult::SettingsIds settings_ids;
        bool only_gcode{false};
        struct ExtruderFilament { std::string type, hex_color; unsigned char filament_id{0}; bool is_support_filament{false}; };
        int nozzle_nums{1};
        std::vector<ExtruderFilament> left_filaments, right_filaments;
        int flush_weight_single{0}, flush_weight_best{0}, flush_weight_curr{0};
        int flush_changes_single{0}, flush_changes_best{0}, flush_changes_curr{0};
    };
    nlohmann::json legend();
    nlohmann::json filament_grouping();
    LegendData m_legend;
    // GCodeViewer::apply_default_view_type with the preference values read under the engine lock
    void apply_default_view_type(const std::string &preference, const std::string &last);
    void apply_viewer_updates();   // iOS: libvgcode's pending colour / range updates (it applies them when it renders)
    std::string m_applied_default_view_type_key;   // GCodeViewer::m_applied_default_view_type_key
    std::string m_save_last_view_type;             // a legend pick for preview_last_view_type, saved once the engine is free
    void load();
    void apply(const nlohmann::json &a);
    // T34: the moves slider (GCodeViewer's horizontal IMSlider, one thumb): the enabled moves collapsed as
    // update_moves_slider collapses them, the thumb's low / high index, and its rules (GL thread, under m_mutex)
    struct MovesSlider
    {
        std::vector<uint32_t> values;      // vertex id + 1, consecutive moves of one G-code line merged to the last
        std::vector<uint32_t> alternate;   // the G-code line ids
        int low{0}, high{0}, max{0};
    };
    MovesSlider m_moves;
    void update_moves_slider(bool set_to_max);   // GCodeViewer::update_moves_slider
    void set_moves_higher(int value);            // IMSlider::SetHigherValue + correct_higher_value
    void apply_moves_slider();                   // GLCanvas3D: update_sequential_view_current(values[low] - 1, values[high] - 1)
    void step_layers_higher(int delta, bool one_layer);   // the layers slider's SetHigherValue in handle_shortcut, then set_layers_z_range
    void update_marker_flag();                   // m_show_marker: once the moves slider leaves the end, until the next load
    std::unique_ptr<libvgcode::Viewer> m_viewer;
    std::mutex                         m_mutex;
    std::atomic<bool>                  m_pending{false};
    std::atomic<bool>                  m_invalidated{false};   // round 5b: drop the shown toolpaths on the next load
    std::atomic<int>                   m_plate{0};
    unsigned                           m_loaded_id{~0u};
    size_t                             m_loads{0};
    size_t                             m_extrusions_box_load{0};
    std::array<std::array<float, 3>, 2> m_extrusions_box{};
    int                                m_loaded_plate{-1};
    std::atomic<bool>                  m_has_data{false};   // round 5b: atomic, slice_invalidated reads it
    bool                               m_show_marker{false};
    float                              m_z_offset{0.f};
    bool                               m_sequential{false};   // T33: IMSlider::SetDrawMode(by object) at the last load
    nlohmann::json                     m_pending_set;
    // T65: GCodeViewer's m_belt_view_enabled, m_belt_show_designed (kept between results), m_last_belt_show_designed and
    // m_belt_layer_zs; the transform and the marker axis the loaded toolpaths were converted with
    bool                               m_belt_view{false};
    bool                               m_belt_designed{true};
    bool                               m_last_belt_designed{true};
    std::vector<float>                 m_belt_layer_zs;
    Slic3r::Transform3d                m_belt_transform{Slic3r::Transform3d::Identity()};
    Slic3r::Vec3d                      m_nozzle_axis{Slic3r::Vec3d::UnitZ()};
    std::vector<float> layers_zs() const;   // GCodeViewer::get_layers_zs
};

// Ticks.cpp: PartPlate::get_real_print_seq() == ByObject (the plate's own print_sequence, else the global one); call it
// under the engine lock
bool sequential_plate(int plate);
// Preview.cpp: a belt printer's toolpaths back in the upright view (GCodeViewer::load_as_gcode); false: no such view
bool belt_back_transform(const Slic3r::Print &print, const Slic3r::GCodeProcessorResult &result, Slic3r::Transform3d &belt_inv);

} // namespace orca
