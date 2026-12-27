// Stand-in for slic3r/GUI/Tab.hpp: the settings tabs follow a preset reload (the app reloads its pages from the
// "presets" event); a plugin's preset writes and selections (PluginHostPresets) run the core's own commands
// (PluginPresets.cpp).
#pragma once
#include <string>
#include <utility>
#include <vector>
#include "libslic3r/Preset.hpp"

namespace Slic3r { namespace GUI {

class TabPresetComboBox;

class Tab
{
public:
    explicit Tab(Preset::Type t = Preset::TYPE_INVALID) : m_type(t) {}
    Preset::Type       type() const { return m_type; }
    void               reload_config() {}
    void               update_changed_ui() {}
    bool               supports_printer_technology(PrinterTechnology t) const { return t == ptFFF; }
    TabPresetComboBox *get_combo_box();
    bool               select_preset(const std::string &name);   // false: the unsaved-changes question was canceled
    void               apply_preset_config_values(const std::vector<std::pair<std::string, std::string>> &values);

private:
    Preset::Type m_type;
};

}} // namespace Slic3r::GUI
