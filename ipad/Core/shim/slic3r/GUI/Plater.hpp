// Stand-in for slic3r/GUI/Plater.hpp: the project config, as upstream GUI logic reads it, and what the plugin system
// asks of the plater (Plugins.cpp: the core's project, the app's dock panes and notifications)
#pragma once
#include <functional>
#include <string>
#include <vector>
#include <boost/filesystem/path.hpp>
#include "libslic3r/BoundingBox.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "wx/string.h"
#include "wx/gdicmn.h"
#include "wx/window.h"

namespace Slic3r {
class Model;
namespace GUI {

class NotificationManager;
class DockPanel;
struct Camera;

class PlaterPresetComboBox;

class Sidebar
{
public:
    void update_all_preset_comboboxes();
    // for a plugin's preset writes (PluginPresets.cpp)
    std::vector<PlaterPresetComboBox *> &combos_filament();
    void update_dynamic_filament_list();
    void auto_calc_flushing_volumes(int slot);
};

class Plater : public wxWindow
{
public:
    // The full config of the selected presets (PresetBundle::full_config()), refreshed by the core.
    const DynamicPrintConfig *config() const { return m_config; }
    void set_config(const DynamicPrintConfig *config) { m_config = config; }

    Model               &model();
    bool                 is_project_dirty() const;
    bool                 is_presets_dirty() const;
    bool                 inside_snapshot_capture();
    wxString             get_project_filename(const wxString &extension = wxString()) const;
    bool                 export_3mf_copy(const boost::filesystem::path &path);
    NotificationManager *get_notification_manager();
    Sidebar             &sidebar();
    const Camera        &get_camera() const;   // the Design view's camera (CadSketch.cpp)
    struct BedOutline { BoundingBoxf box; BoundingBoxf bounding_volume2d() const { return box; } };
    BedOutline           build_volume() const; // plate 0's printable area (CadSketch.cpp)
    // the plugin dock panes (Plugins.cpp: the app's side panels)
    void add_dock_pane(DockPanel *panel, const std::string &name, const wxString &title, const std::string &dock, const wxSize &size,
                       std::function<void()> on_close);
    void show_dock_pane(DockPanel *panel, bool show);
    void revalidate_current_plate_if_plugins_missing();
    void refresh_missing_plugin_notifications();
    bool plugins_block_slicing() const;
    void update_project_dirty_from_presets();
    void on_filament_change(size_t slot);

private:
    const DynamicPrintConfig *m_config{nullptr};
};

}} // namespace Slic3r::GUI
