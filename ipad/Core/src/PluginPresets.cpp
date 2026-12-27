// The presets as plugins see them (T78): the settings tabs and preset lists that slic3r/plugin/host/PluginHostPresets.cpp
// drives, over the core's own preset commands; and the plugins a preset needs but the app has not got
// (Plater::refresh_missing_plugin_block, GUI/Plater.cpp 23033-23222), as notices of the plate that keep it from slicing.
#include <atomic>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <boost/format.hpp>

#include "Core.hpp"
#include "Host.hpp"
#include "PlateWarnings.hpp"
#include "Plater.hpp"
#include "Settings.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "slic3r/GUI/GUI_App.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/PresetComboBoxes.hpp"
#include "slic3r/GUI/Tab.hpp"
#include "slic3r/plugin/PluginResolver.hpp"
#include "wx/progdlg.h"
#include "wx/timer.h"

namespace orca {
void filament_sync_clear_badge(int slot);   // FilamentSync.cpp
bool filament_is_support(int idx);          // Filaments.cpp
void filaments_auto_flush(int idx);
void reset_plate_validation();              // Validation.cpp
} // namespace orca

// the queue the bridge drains on the engine thread (the print hosts post their results through it too)
void Slic3r::GUI::GUI_App::CallAfter(std::function<void()> fn) { orca::Core::call_after(std::move(fn)); }

void wxYield() { orca::Core::pump_call_after(0); }

namespace Slic3r { namespace GUI {

static const char *command_type(Preset::Type t)
{
    return t == Preset::TYPE_PRINT ? "print" : t == Preset::TYPE_FILAMENT ? "filament" : "printer";
}

// ---- the preset lists
void PresetComboBox::update()
{
    m_rows.clear();
    const orca::json combo = orca::Core::get().call("presets.combo", {{"type", command_type(m_type)}, {"slot", std::max(0, m_slot)}});
    for (const orca::json &group : combo.value("groups", orca::json::array()))
        for (const orca::json &item : group.value("items", orca::json::array()))
            m_rows.push_back({item.value("name", ""), item.value("label", ""), item.value("disabled", false)});
}

void TabPresetComboBox::update()
{
    m_rows.clear();
    for (const orca::json &p : orca::Core::get().call("presets.list", {{"type", command_type(m_type)}}))
        m_rows.push_back({p.value("name", ""), p.value("label", p.value("name", "")), false});
}

void PresetComboBox::set_sync_badge(bool on) { if (!on && m_slot >= 0) orca::filament_sync_clear_badge(m_slot); }

bool is_support_filament(int extruder_id) { return orca::filament_is_support(extruder_id); }

std::vector<PlaterPresetComboBox *> &Sidebar::combos_filament()
{
    static std::vector<std::unique_ptr<PlaterPresetComboBox>> combos;
    static std::vector<PlaterPresetComboBox *>                list;
    const size_t n = orca::Core::get().preset_bundle->filament_presets.size();
    while (combos.size() < n) combos.push_back(std::make_unique<PlaterPresetComboBox>(Preset::TYPE_FILAMENT, int(combos.size())));
    list.clear();
    for (size_t i = 0; i < n; ++i) {
        combos[i]->update();
        list.push_back(combos[i].get());
    }
    return list;
}

void Sidebar::update_dynamic_filament_list() {}   // the app builds its filament lists from "presets"
void Sidebar::auto_calc_flushing_volumes(int slot) { orca::filaments_auto_flush(slot); }

// Plater::update_project_dirty_from_presets, on_filament_change: the project and everything that follows the filaments
void Plater::update_project_dirty_from_presets() {}
void Plater::on_filament_change(size_t)
{
    orca::Core::get().preset_bundle->update_compatible(PresetSelectCompatibleType::Never);
    orca::presets_changed();
}

// ---- the settings tabs
Tab *GUI_App::get_tab(Preset::Type type)
{
    static Tab print(Preset::TYPE_PRINT), filament(Preset::TYPE_FILAMENT), printer(Preset::TYPE_PRINTER);
    switch (type) {
    case Preset::TYPE_PRINT:    return &print;
    case Preset::TYPE_FILAMENT: return &filament;
    case Preset::TYPE_PRINTER:  return &printer;
    default:                    return nullptr;
    }
}

TabPresetComboBox *Tab::get_combo_box()
{
    static std::map<Preset::Type, std::unique_ptr<TabPresetComboBox>> combos;
    auto &c = combos[m_type];
    if (!c) c = std::make_unique<TabPresetComboBox>(m_type);
    c->update();
    return c.get();
}

static PresetCollection &tab_presets(Preset::Type t)
{
    PresetBundle &b = *orca::Core::get().preset_bundle;
    if (t == Preset::TYPE_PRINT) return b.prints;
    if (t == Preset::TYPE_FILAMENT) return b.filaments;
    return b.printers;
}

bool Tab::select_preset(const std::string &name)
{
    orca::Core::get().call("presets.select", {{"type", command_type(m_type)}, {"name", name}});
    return tab_presets(m_type).get_edited_preset().name == name;
}

// Tab.cpp 1655-1676
static const std::vector<std::string> &preset_type_options(Preset::Type type)
{
    static const std::vector<std::string> none;
    switch (type) {
    case Preset::TYPE_PRINT:    return Preset::print_options();
    case Preset::TYPE_FILAMENT: return Preset::filament_options();
    case Preset::TYPE_PRINTER:  return Preset::printer_options();
    default:                    return none;
    }
}

static const char *preset_type_name(Preset::Type type)
{
    return type == Preset::TYPE_PRINT ? "process" : type == Preset::TYPE_FILAMENT ? "filament" : type == Preset::TYPE_PRINTER ? "printer" : "preset";
}

// Tab.cpp 1710-1781: everything is checked on a copy first; a failure while the settings follow each other restores the
// whole preset
void Tab::apply_preset_config_values(const std::vector<std::pair<std::string, std::string>> &values)
{
    if (values.empty()) return;
    PresetCollection   &presets = tab_presets(m_type);
    DynamicPrintConfig &config  = presets.get_edited_preset().config;
    const std::vector<std::string> &options = preset_type_options(m_type);

    std::set<std::string> seen;
    DynamicPrintConfig    scratch(config);
    for (const auto &[key, value] : values) {
        if (std::find(options.begin(), options.end(), key) == options.end())
            throw std::invalid_argument((boost::format("Unknown %1% preset setting \"%2%\"") % preset_type_name(m_type) % key).str());
        if (!seen.insert(key).second)
            throw std::invalid_argument((boost::format("%1% preset setting \"%2%\" is set more than once in the same update") % preset_type_name(m_type) % key).str());
        try {
            scratch.set_deserialize_strict(key, value);
        } catch (const ConfigurationError &err) {
            throw std::invalid_argument(err.what());
        }
    }

    const DynamicPrintConfig before(config);
    try {
        for (const auto &[key, value] : values) {
            config.set_deserialize_strict(key, value);
            // the path of a hand edit, the value being in place already
            orca::Core::get().call("config.set", {{"type", command_type(m_type)}, {"key", key}, {"value", value}, {"saved_value", true}});
        }
    } catch (...) {
        config = before;
        orca::Core::get().preset_bundle->update_compatible(PresetSelectCompatibleType::Never);
        presets.update_dirty();
        orca::presets_changed();
        throw;
    }
    presets.update_dirty();
    orca::presets_changed();
}

// ---- the plugins the presets need
bool Plater::plugins_block_slicing() const { return has_missing_plugins() || has_inactive_plugins() || has_broken_plugins(); }

void Plater::refresh_missing_plugin_notifications()
{
    const bool was_blocked = plugins_block_slicing();
    refresh_missing_plugins(*orca::Core::get().preset_bundle);
    // the notices are the plate's (plate_notices below): the app shows them with the project's state
    if (was_blocked || plugins_block_slicing()) {
        orca::reset_plate_validation();
        orca::Host::event("project", orca::Plater::get().state());
    }
}

// only while such a notice is up, so that not every plugin loaded at the start validates the plate
void Plater::revalidate_current_plate_if_plugins_missing() { if (plugins_block_slicing()) refresh_missing_plugin_notifications(); }

// Plater::install_missing_cloud_plugins
static void install_missing_cloud_plugins(const std::vector<std::string> &refs)
{
    if (refs.empty()) return;
    struct State
    {
        std::atomic<bool> cancel{false}, finished{false};
        std::mutex        mtx;
        std::string       message;
    };
    auto state     = std::make_shared<State>();
    state->message = _u8L("Preparing to install plugins...");
    auto *dialog = new wxProgressDialog(_L("Installing plugins"), wxString::FromUTF8(state->message.c_str()), 100, nullptr, wxPD_APP_MODAL | wxPD_CAN_ABORT);
    dialog->Pulse();
    auto *timer = new wxTimer();
    timer->Bind(wxEVT_TIMER, [dialog, timer, state, done = false](wxTimerEvent &) mutable {
        if (done) return;
        std::string msg;
        {
            std::lock_guard<std::mutex> lock(state->mtx);
            msg = state->message;
        }
        if (state->cancel) msg = _u8L("Cancelling — finishing the current plugin...");
        if (!dialog->Pulse(wxString::FromUTF8(msg.c_str()))) state->cancel = true;
        if (!state->finished) return;
        done = true;
        timer->Stop();
        dialog->Destroy();
        orca::Core::call_after([timer] {
            delete timer;
            if (Plater *plater = wxGetApp().plater()) plater->revalidate_current_plate_if_plugins_missing();
        });
    });
    timer->Start(100);

    PluginInstallProgress progress;
    progress.on_plugin_begin = [state](const std::string &name, size_t, size_t) {
        std::lock_guard<std::mutex> lock(state->mtx);
        state->message = (boost::format(_u8L("Installing %1%...")) % name).str();
    };
    progress.is_cancelled = [state] { return state->cancel.load(); };
    progress.on_finished  = [state] { state->finished = true; };
    resolve_missing_plugins(refs, std::move(progress));
}

}} // namespace Slic3r::GUI

namespace orca {
using namespace Slic3r;

static std::vector<std::string> full_refs(const std::vector<MissingPlugin> &missing)
{
    std::vector<std::string> refs;
    for (const MissingPlugin &m : missing) refs.push_back(create_full_ref(m.ref));
    return refs;
}

// Plater::refresh_missing_plugin_block's four notices; each lists its capabilities with the setting that names them
std::vector<PlateNotice> missing_plugin_notices()
{
    std::vector<PlateNotice> out;
    PresetBundle *bundle = Core::get().preset_bundle.get();
    if (!bundle) return out;
    refresh_missing_plugins(*bundle);
    auto add = [&out](const char *kind, const std::vector<MissingPlugin> &missing, const std::string &header, const std::string &label) {
        if (missing.empty()) return;
        PlateNotice n;
        n.text = header;
        for (const MissingPlugin &m : missing) {
            n.text += "\n" + m.ref.capability_name;
            if (const ConfigOptionDef *def = print_config_def.get(m.opt); def && !def->label.empty()) n.text += " (" + _u8L(def->label) + ")";
        }
        n.error = n.blocks = true;
        n.link      = std::string("plugins:") + kind;
        n.link_text = label;
        out.push_back(std::move(n));
    };
    add("cloud", get_missing_cloud_plugins(), _u8L("OrcaCloud plugins required by the current preset are not installed:"), _u8L("Install Plugins"));
    add("local", get_missing_local_plugins(), _u8L("Local plugins required by the current preset are missing:"), _u8L("Find on OrcaCloud"));
    add("inactive", get_inactive_plugins(), _u8L("Plugins required by the current preset are not activated:"), _u8L("Activate Now"));
    add("broken", get_broken_plugins(), _u8L("The installed plugin does not provide the required capability — it may be outdated:"), _u8L("Find on OrcaCloud"));
    return out;
}

static Commands reg({
    // a notice's link: "plugins:<kind>"
    {"plugins.resolve", [](const json &a) -> json {
         const std::string kind = str_arg(a, "kind");
         if (kind == "cloud") Slic3r::GUI::install_missing_cloud_plugins(full_refs(get_missing_cloud_plugins()));
         else if (kind == "local") open_missing_plugins_on_cloud(full_refs(get_missing_local_plugins()));
         else if (kind == "broken") open_missing_plugins_on_cloud(full_refs(get_broken_plugins()));
         else if (kind == "inactive") {
             resolve_inactive_plugins(full_refs(get_inactive_plugins()));   // the load callback checks the plate again
             if (auto *plater = Slic3r::GUI::wxGetApp().plater()) plater->refresh_missing_plugin_notifications();
         } else throw CommandError("bad kind");
         return nullptr;
     }},
});

} // namespace orca
