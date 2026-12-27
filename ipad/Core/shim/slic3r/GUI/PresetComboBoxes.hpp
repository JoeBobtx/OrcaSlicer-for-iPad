// Stand-in for slic3r/GUI/PresetComboBoxes.hpp: the rows of the app's preset lists, as the plugin host functions read
// them (PluginHostPresets.cpp); filled from presets.list and presets.combo (PluginPresets.cpp).
#pragma once
#include <string>
#include <vector>
#include "libslic3r/Preset.hpp"
#include "wx/string.h"
#include "slic3r/GUI/Tab.hpp"

namespace Slic3r { namespace GUI {

class PresetComboBox
{
public:
    enum LabelItemType { LABEL_ITEM_DISABLED = 1, LABEL_ITEM_MARKER, LABEL_ITEM_MAX };
    enum class FilamentAMSType { NOT_FROM_AMS = 0, FROM_AMS };

    PresetComboBox(Preset::Type type, int slot) : m_type(type), m_slot(slot) {}
    virtual ~PresetComboBox() = default;
    virtual void update();

    int      GetCount() const { return int(m_rows.size()); }
    void    *GetClientData(int i) const { return reinterpret_cast<void *>(size_t(m_rows.at(size_t(i)).disabled ? LABEL_ITEM_DISABLED : 0)); }
    wxString GetItemAlias(int i) const { return wxString::FromUTF8(m_rows.at(size_t(i)).name.c_str()); }
    wxString GetString(int i) const { return wxString::FromUTF8(m_rows.at(size_t(i)).label.c_str()); }
    int      GetFlag(int) const { return int(FilamentAMSType::NOT_FROM_AMS); }
    void     set_sync_badge(bool on);
    void     set_filament_idx(int) {}

protected:
    struct Row { std::string name, label; bool disabled; };
    Preset::Type     m_type;
    int              m_slot;
    std::vector<Row> m_rows;
};

class TabPresetComboBox : public PresetComboBox
{
public:
    explicit TabPresetComboBox(Preset::Type type) : PresetComboBox(type, -1) {}
    void update() override;
};

class PlaterPresetComboBox : public PresetComboBox
{
public:
    PlaterPresetComboBox(Preset::Type type, int slot) : PresetComboBox(type, slot) {}
};

bool is_support_filament(int extruder_id);

}} // namespace Slic3r::GUI
