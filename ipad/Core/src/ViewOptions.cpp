// The view toggles of the canvas menu (GLCanvas3D::_render_canvas_toolbar) and the View menu: overhang highlight,
// labels, wireframe, X-Ray (Plater::priv state) and the app config ones (axes, gridlines, focus mode, navigator, ...).
#include <cstdlib>

#include "Core.hpp"
#include "Viewport.hpp"
#include "Realistic.hpp"
#include "libslic3r/AppConfig.hpp"
#include "libslic3r/Geometry.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "slic3r/GUI/GUI_App.hpp"

using namespace Slic3r;

namespace orca {

Vec3f tilt_up_direction();

namespace {
// GLVolumeCollection::get_selection_support_normal_z (upstream 3DScene.cpp)
struct GLVolumeCollection
{
    float get_selection_support_normal_z() const;
};
#include "slic3r/GUI/SupportNormalZ.inc"

// the app config keys of the toggles, with upstream's defaults (AppConfig::set_defaults)
const std::vector<std::string> &config_keys()
{
    static const std::vector<std::string> keys = {"show_axes", "show_plate_gridlines", "focus_mode", "show_3d_navigator",
                                                  "show_canvas_zoom_button", "use_perspective_camera", "auto_perspective",
                                                  "show_gcode_window", "show_outline", "show_center_of_mass",
                                                  "opengl_realistic_mode", "show_imex_toolhead_boxes",
                                                  "show_collision_volumes"};
    return keys;
}
} // namespace

void Viewport::update_view_presets()
{
    m_overhang_normal_z = GLVolumeCollection().get_selection_support_normal_z();
    m_up_direction      = tilt_up_direction();
    AppConfig &cfg      = *Core::get().app_config;
    m_show_axes         = cfg.get_bool("show_axes");
    m_show_gridlines    = cfg.get_bool("show_plate_gridlines");
    m_focus_mode        = cfg.get_bool("focus_mode");
    m_auto_perspective  = cfg.get_bool("auto_perspective");
    m_show_navigator    = cfg.get_bool("show_3d_navigator");
    m_show_outline      = cfg.get_bool("show_outline");
    m_show_labels       = cfg.get_bool("show_labels");     // GLCanvas3D::GLCanvas3D: the labels and overhang toggles
    m_show_overhang     = cfg.get_bool("show_overhang");   // come back at launch (Plater saves them on change)
    Realistic::get().update();
    m_show_toolhead_boxes = cfg.get("show_imex_toolhead_boxes") != "false";
    m_free_camera         = cfg.get_bool("use_free_camera");   // GLCanvas3D::on_mouse reads it on every drag
    m_fxaa                = cfg.get_bool("opengl_fxaa_enabled");
    m_dirty             = true;
}

nlohmann::json Viewport::view_options()
{
    nlohmann::json j = {{"overhang", bool(m_show_overhang)}, {"labels", bool(m_show_labels)},
                        {"wireframe", bool(m_show_wireframe)}, {"xray", bool(m_show_xray)}};
    for (const std::string &k : config_keys()) j[k] = Core::get().app_config->get_bool(k);
    // MainFrame's "Show IDEX/IQEX Toolhead": on unless set off, offered on an IDEX/IQEX printer
    j["show_imex_toolhead_boxes"] = Core::get().app_config->get("show_imex_toolhead_boxes") != "false";
    auto *imex = Core::get().preset_bundle->printers.get_edited_preset().config.option<ConfigOptionBool>("is_imex");
    j["is_imex"] = imex && imex->value;
    // View > Show all collision volumes (Plater::are_collision_volumes_shown), also by the app's name for it
    j["collision_volumes"] = Core::get().app_config->get_bool("show_collision_volumes");
    // T7: Preferences > Control's mouse rows for an attached mouse / trackpad (GLCanvas3D::on_mouse, Mouse3DController):
    // drag actions 0 none, 1 pan, 2 rotate; navigation style 0 Default, 1 Touchpad (AppConfig::set_defaults' values)
    {
        AppConfig *cfg = Core::get().app_config.get();
        auto num = [cfg](const char *key, int def) {
            const std::string v = cfg->get(key);
            return v.empty() ? def : std::atoi(v.c_str());
        };
        j["mouse"] = {{"left_mouse_drag_action", num("left_mouse_drag_action", 2)},
                      {"middle_mouse_drag_action", num("middle_mouse_drag_action", 1)},
                      {"right_mouse_drag_action", num("right_mouse_drag_action", 1)},
                      {"camera_navigation_style", num("camera_navigation_style", 0)},
                      {"reverse_mouse_wheel_zoom", cfg->get_bool("reverse_mouse_wheel_zoom")},
                      {"zoom_to_mouse", cfg->get_bool("zoom_to_mouse")}};
    }
    // T29: Preferences > Graphics rows the app's display link and overlay follow (GLCanvas3D::_get_effective_fps_cap:
    // 0 = no cap, at most 240; _is_fps_overlay_enabled, _is_render_timings_enabled)
    {
        const AppConfig *cfg = Core::get().app_config.get();
        int cap = 0;
        try { cap = std::stoi(cfg->get("opengl_fps_cap")); } catch (...) { cap = 0; }
        j["graphics"] = {{"fps_cap", std::max(0, std::min(cap, 240))}, {"fps_overlay", cfg->get_bool("opengl_show_fps_overlay")},
                         {"render_timings", cfg->get_bool("opengl_show_render_timings")}, {"fxaa", cfg->get_bool("opengl_fxaa_enabled")}};
    }
    return j;
}

void Viewport::set_view_option(const std::string &key, bool on)
{
    if (key == "overhang") Core::get().app_config->set_bool("show_overhang", on);   // Plater::priv::show_view3D_overhang
    else if (key == "labels") Core::get().app_config->set_bool("show_labels", on);
    else if (key == "wireframe") m_show_wireframe = on;
    else if (key == "xray") m_show_xray = on;
    else if (key == "collision_volumes") Core::get().app_config->set_bool("show_collision_volumes", on);
    else if (std::find(config_keys().begin(), config_keys().end(), key) != config_keys().end()) {
        Core::get().app_config->set_bool(key, on);
        if (key == "use_perspective_camera") set_view(on ? "perspective" : "ortho");
        if (key == "focus_mode" && on) zoom_to("plate", true);   // the canvas menu's Focus mode: zoom_to_plate(REQUIRES_ZOOM_TO_CUR_PLATE)
        if (key == "auto_perspective") m_auto_perspective = on;
    } else
        throw CommandError("unknown view option " + key);
    Core::get().app_config->save();   // the app config keys persist like the desktop's (AppConfig::save on change)
    update_view_presets();
}

static Commands reg({
    {"view.options", [](const json &) -> json { return Viewport::get().view_options(); }},
    {"view.set", [](const json &a) -> json {
         Viewport::get().set_view_option(str_arg(a, "key"), a.at("on").get<bool>());
         return Viewport::get().view_options();
     }},
});

} // namespace orca
