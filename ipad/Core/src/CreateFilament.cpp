// "Create Filament" (CreateFilamentPresetDialog, opened by Plater::priv::on_create_filament from the filament set's custom
// tab and the guide's "Create"): a custom filament (vendor, type, serial) cloned from an existing filament for the
// printers ticked, or from one preset per printer ("Copy Current Filament Preset").
// The vendor table, the preset lists per type and printer and the sorting by nozzle are compiled from upstream
// CreatePresetsDialog.cpp; the dialog's combo boxes, text fields and check boxes are stand-ins the app's sheet fills.
#include <algorithm>
#include <any>
#include <cmath>
#include <ctime>
#include <deque>
#include <iomanip>
#include <set>
#include <sstream>
#include <unordered_map>
#include <unordered_set>
#include <boost/algorithm/string.hpp>
#include <boost/filesystem.hpp>
#include <boost/log/trivial.hpp>
#include <openssl/evp.h>
#include <openssl/md5.h>

#include "Core.hpp"
#include "libslic3r/LocalesUtils.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/Utils.hpp"
#include "libslic3r_version.h"
#include "wx/arrstr.h"
#include "slic3r/GUI/GUI.hpp"
#include "slic3r/GUI/GUI_App.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/MsgDialog.hpp"
#include "slic3r/Utils/FileHelp.hpp"

// m_public_name_to_filament_id_map is keyed by wxString
template<> struct std::hash<wxString>
{
    size_t operator()(const wxString &s) const { return std::hash<std::string>()(s); }
};

using namespace Slic3r;
using namespace Slic3r::GUI;

namespace orca {

void presets_changed(bool invalidates_slice = true);   // Presets.cpp

namespace {

#include "slic3r/GUI/CreatePresetsHelpers.inc"
#include "slic3r/GUI/CreatePrinterTables.inc"
#include "slic3r/GUI/CreateFilamentTables.inc"

// the dialog's widgets, as far as the compiled methods read them
using wxColour = int;
#define DEFAULT_PROMPT_TEXT_COLOUR 0
const int  black_  = 0;
const int *wxBLACK = &black_;
constexpr int wxEXPAND = 0, wxALL = 0;
// ComboBox: GetLabel() is the prompt ("Select Type") until an item is chosen, then the item
struct Combo
{
    wxArrayString items;
    int           sel{-1};
    wxString      label;
    bool          shown{true};
    wxString GetLabel() const { return label; }
    void     SetLabel(const wxString &s) { label = s; }
    wxString GetStringSelection() const { return sel >= 0 && sel < int(items.size()) ? items[sel] : wxString(); }
    void     Set(const wxArrayString &a) { items = a; sel = -1; }
    void     SetLabelColor(wxColour) {}
    void     Show() { shown = true; }
    void     Hide() { shown = false; }
    bool     select(const wxString &s)
    {
        sel = items.Index(s);
        if (sel >= 0) label = items[sel];
        return sel >= 0;
    }
};
struct Text { wxString value; wxString GetValue() const { return value; } };
struct Input { Text text; Text *GetTextCtrl() { return &text; } };
struct Check { bool value{false}; bool GetValue() const { return value; } };
struct Label { wxString label; void SetLabel(const wxString &s) { label = s; } };
struct RadioBox
{
    bool value{false};
    bool GetValue() const { return value; }
    void SetValue(bool v) { value = v; }
};
// one row of the printer list: a check box with the printer (create_checkbox), or a check box with the printer's
// filament preset combo (create_select_filament_preset_checkbox)
struct Entry
{
    Check                 check;
    std::string           printer;
    Preset               *preset{nullptr};
    std::vector<Preset *> presets;
    Combo                 combo;
    bool                  machine{false};
};
// m_filament_preset_panel and its sizer: the rows in the order they were added; Clear(true) destroys them
struct Panel
{
    std::deque<Entry> entries;
    void Freeze() {}
    void Thaw() {}
    template<class S> void SetSizerAndFit(S *) {}
};
struct Sizer
{
    Panel *panel;
    template<class T> void Add(T *, int = 0, int = 0, int = 0) {}
    void Clear(bool) { panel->entries.clear(); }
};
using CheckPresetMap = std::unordered_map<Check *, std::pair<std::string, Preset *>>;

Entry *create_checkbox(Panel *parent, std::string &compatible_printer, Preset *preset, CheckPresetMap &ptinter_compatible_filament_preset)
{
    Entry &e  = parent->entries.emplace_back();
    e.printer = compatible_printer;
    e.preset  = preset;
    ptinter_compatible_filament_preset[&e.check] = std::make_pair(compatible_printer, preset);
    return &e;
}
Entry *create_select_filament_preset_checkbox(Panel *parent, std::string &compatible_printer, std::vector<Preset *> presets, CheckPresetMap &)
{
    Entry &e  = parent->entries.emplace_back();
    e.machine = true;
    e.printer = compatible_printer;
    e.presets = presets;
    e.combo.SetLabel(_L("Select filament preset"));
    wxArrayString choices;
    for (Preset *preset : presets) choices.Add(wxString::FromUTF8(preset->name));
    e.combo.Set(choices);
    return &e;
}
// that combo's wxEVT_COMBOBOX
void select_machine_preset(Entry &e, const wxString &preset_name, CheckPresetMap &machine_filament_preset)
{
    if (!e.combo.select(preset_name)) throw CommandError("not a preset of that printer");
    e.check.value = true;
    for (Preset *preset : e.presets)
        if (preset_name == wxString::FromUTF8(preset->name)) machine_filament_preset[&e.check] = std::make_pair(e.printer, preset);
}

struct CreateFilament
{
    struct CreateType { wxString base_filament, base_filament_preset; } m_create_type;
    Combo   vendor_, type_, preset_;
    Combo  *m_filament_vendor_combobox{&vendor_}, *m_filament_type_combobox{&type_}, *m_filament_preset_combobox{&preset_};
    Check   can_not_find_vendor_;
    Check  *m_can_not_find_vendor_checkbox{&can_not_find_vendor_};
    Input   custom_vendor_, serial_;
    Input  *m_filament_custom_vendor_input{&custom_vendor_}, *m_filament_serial_input{&serial_};
    Label   preset_text_;
    Label  *m_filament_preset_text{&preset_text_};
    Panel   panel_;
    Panel  *m_filament_preset_panel{&panel_}, *m_scrolled_preset_panel{&panel_};
    Sizer   sizer_{&panel_};
    Sizer  *m_filament_presets_sizer{&sizer_}, *m_scrolled_sizer{&sizer_};
    RadioBox base_filament_, base_filament_preset_;
    std::vector<std::pair<RadioBox *, wxString>> m_create_type_btns;

    CheckPresetMap                                         m_filament_preset, m_machint_filament_preset;
    std::unordered_map<std::string, std::vector<Preset *>> m_filament_choice_map;
    std::unordered_map<wxString, std::string>              m_public_name_to_filament_id_map;
    std::unordered_map<std::string, Preset *>              m_all_presets_map;
    std::unordered_set<std::string>                        m_system_filament_types_set;
    std::set<std::string>                                  m_visible_printers;

    CreateFilament()
    {
        m_create_type.base_filament        = _L("Create Based on Current Filament");
        m_create_type.base_filament_preset = _L("Copy Current Filament Preset ");
        get_all_filament_presets();
        // create_vendor_item: the vendor table, sorted ignoring case
        std::vector<std::string> string_vendors(filament_vendors.begin(), filament_vendors.end());
        std::sort(string_vendors.begin(), string_vendors.end(), caseInsensitiveCompare);
        wxArrayString choices;
        for (const std::string &vendor : string_vendors) choices.push_back(wxString(vendor));
        vendor_.SetLabel(_L("Select Vendor"));
        vendor_.Set(choices);
        // create_type_item: the types of the loaded filaments, sorted
        wxArrayString filament_type;
        for (const wxString filament : m_system_filament_types_set) filament_type.Add(filament);
        std::sort(filament_type.begin(), filament_type.end());
        type_.SetLabel(_L("Select Type"));
        type_.Set(filament_type);
        // create_filament_preset_item
        m_create_type_btns = {{&base_filament_, m_create_type.base_filament}, {&base_filament_preset_, m_create_type.base_filament_preset}};
        preset_.SetLabel(_L("Select Filament Preset"));
        preset_text_.SetLabel(_L("We could create the filament presets for your following printer:"));
        get_all_visible_printer_name();
        select_curr_radiobox(m_create_type_btns, 0);
    }
    ~CreateFilament()
    {
        for (std::pair<std::string, Preset *> preset : m_all_presets_map) delete preset.second;
    }
    void Freeze() {}
    void Thaw() {}
    void update_dialog_size() {}
    int  FromDIP(int v) const { return v; }

    // m_filament_type_combobox's wxEVT_COMBOBOX
    void on_type_selected()
    {
        const wxString &curr_create_type = curr_create_filament_type();
        clear_filament_preset_map();
        if (curr_create_type == m_create_type.base_filament) {
            wxArrayString filament_preset_choice = get_filament_preset_choices();
            m_filament_preset_combobox->Set(filament_preset_choice);
            m_filament_preset_combobox->SetLabel(_L("Select Filament Preset"));
        } else if (curr_create_type == m_create_type.base_filament_preset) {
            get_filament_presets_by_machine();
        }
    }
    // m_filament_preset_combobox's wxEVT_COMBOBOX: the chosen filament's printers, as check boxes
    void on_preset_selected()
    {
        wxString filament_type = m_filament_preset_combobox->GetStringSelection();
        std::unordered_map<std::string, std::vector<Preset *>>::iterator iter = m_filament_choice_map.find(m_public_name_to_filament_id_map[filament_type]);
        m_filament_presets_sizer->Clear(true);
        m_filament_preset.clear();
        std::vector<std::pair<std::string, Preset *>> printer_name_to_filament_preset;
        if (iter != m_filament_choice_map.end()) {
            std::unordered_map<std::string, float> nozzle_diameter = nozzle_diameter_map;
            for (Preset *preset : iter->second) {
                auto compatible_printers = preset->config.option<ConfigOptionStrings>("compatible_printers", true);
                if (!compatible_printers || compatible_printers->values.empty()) {
                    // If no compatible printers are defined, add all visible printers
                    for (const std::string &visible_printer : m_visible_printers) {
                        std::string nozzle = get_printer_nozzle_diameter(visible_printer);
                        if (nozzle_diameter[nozzle] == 0) continue;
                        printer_name_to_filament_preset.push_back(std::make_pair(visible_printer, preset));
                    }
                    continue;
                }
                for (std::string &compatible_printer_name : compatible_printers->values) {
                    if (m_visible_printers.find(compatible_printer_name) == m_visible_printers.end()) continue;
                    std::string nozzle = get_printer_nozzle_diameter(compatible_printer_name);
                    if (nozzle_diameter[nozzle] == 0) continue;
                    printer_name_to_filament_preset.push_back(std::make_pair(compatible_printer_name, preset));
                }
            }
        }
        sort_printer_by_nozzle(printer_name_to_filament_preset);
        for (std::pair<std::string, Preset *> printer_to_preset : printer_name_to_filament_preset)
            m_filament_presets_sizer->Add(create_checkbox(m_filament_preset_panel, printer_to_preset.first, printer_to_preset.second, m_filament_preset), 0,
                                          wxEXPAND, FromDIP(5));
    }

    bool          is_check_box_selected();
    wxArrayString get_filament_preset_choices();
    void          select_curr_radiobox(std::vector<std::pair<RadioBox *, wxString>> &radiobox_list, int btn_idx);
    wxString      curr_create_filament_type();
    void          get_filament_presets_by_machine();
    void          get_all_filament_presets();
    void          get_all_visible_printer_name();
    template<typename T> void sort_printer_by_nozzle(std::vector<std::pair<std::string, T>> &printer_name_to_filament_preset);
    void          clear_filament_preset_map();
};

#include "slic3r/GUI/CreateFilament.inc"

std::unique_ptr<CreateFilament> dlg;

CreateFilament &current()
{
    if (!dlg) throw CommandError("the Create filament dialog is not open");
    return *dlg;
}

json strings(const wxArrayString &a)
{
    json out = json::array();
    for (const wxString &s : a) out.push_back(s.ToStdString());
    return out;
}

// the text controls' SetMaxLength(50), in characters
wxString max_50(const std::string &s)
{
    size_t chars = 0, i = 0;
    for (; i < s.size(); ++i)
        if ((static_cast<unsigned char>(s[i]) & 0xC0) != 0x80 && ++chars > 50) break;
    return wxString(s.substr(0, i));
}

json state()
{
    CreateFilament &d = current();
    json printers = json::array();
    for (Entry &e : d.panel_.entries) {
        json p = {{"printer", e.printer}, {"checked", e.check.value}};
        if (e.machine) {
            p["presets"] = strings(e.combo.items);
            p["preset"]  = e.combo.GetStringSelection().ToStdString();
            p["label"]   = e.combo.GetLabel().ToStdString();
        } else
            p["preset"] = e.preset ? e.preset->name : std::string();
        printers.push_back(std::move(p));
    }
    std::string disallowed;   // the vendor and serial fields' wxEVT_CHAR refuses these keys
    for (int key : cannot_input_key) disallowed.push_back(char(key));
    return {
        {"title", _L("Create Filament").ToStdString()},
        {"strings", {{"basic", _L("Basic Information").ToStdString()},
                     {"vendor", _L("Vendor").ToStdString()},
                     {"custom_vendor", _L("Can't find vendor I want").ToStdString()},
                     {"custom_vendor_hint", _L("Input Custom Vendor").ToStdString()},
                     {"type", _L("Type").ToStdString()},
                     {"serial", _L("Serial").ToStdString()},
                     {"serial_hint", _L("e.g. Basic, Matte, Silk, Marble").ToStdString()},
                     {"presets", _L("Add Filament Preset under this filament").ToStdString()},
                     {"preset", _L("Filament Preset").ToStdString()}}},
        {"vendors", strings(d.vendor_.items)},
        {"vendor", d.vendor_.GetLabel().ToStdString()},
        {"custom_vendor", d.can_not_find_vendor_.value},
        {"custom_vendor_name", d.custom_vendor_.text.value.ToStdString()},
        {"types", strings(d.type_.items)},
        {"type", d.type_.GetLabel().ToStdString()},
        {"serial", d.serial_.text.value.ToStdString()},
        {"modes", {d.m_create_type.base_filament.ToStdString(), d.m_create_type.base_filament_preset.ToStdString()}},
        {"mode", d.base_filament_preset_.value ? 1 : 0},
        {"preset_text", d.preset_text_.label.ToStdString()},
        {"presets", strings(d.preset_.items)},
        {"preset", d.preset_.GetLabel().ToStdString()},
        {"presets_shown", d.preset_.shown},
        {"printers", std::move(printers)},
        {"disallowed", disallowed},
        {"max_length", 50},
    };
}

json open(const json &)
{
    dlg = std::make_unique<CreateFilament>();
    return state();
}

// one call per change the dialog sees, applied in this order: mode (the two radio boxes), custom_vendor (the "Can't find
// vendor I want" box), vendor, custom_vendor_name, type, serial, preset, printers [{index, checked?, preset?}]
json set(const json &a)
{
    CreateFilament &d = current();
    if (a.contains("mode")) {
        const int mode = a["mode"].get<int>();
        if (mode < 0 || mode > 1) throw CommandError("mode is 0 (based on a filament) or 1 (copy a preset per printer)");
        d.select_curr_radiobox(d.m_create_type_btns, mode);
    }
    if (a.contains("custom_vendor")) {
        d.can_not_find_vendor_.value = a["custom_vendor"].get<bool>();
        d.can_not_find_vendor_.value ? d.vendor_.Hide() : d.vendor_.Show();
    }
    if (a.contains("vendor") && !d.vendor_.select(str_arg(a, "vendor"))) throw CommandError("not a vendor of the list");
    if (a.contains("custom_vendor_name")) d.custom_vendor_.text.value = max_50(str_arg(a, "custom_vendor_name"));
    if (a.contains("type")) {
        if (!d.type_.select(str_arg(a, "type"))) throw CommandError("not a type of the list");
        d.on_type_selected();
    }
    if (a.contains("serial")) d.serial_.text.value = max_50(str_arg(a, "serial"));
    if (a.contains("preset")) {
        if (!d.preset_.select(str_arg(a, "preset"))) throw CommandError("not a filament of the list");
        d.on_preset_selected();
    }
    if (a.contains("printers"))
        for (const json &p : a["printers"]) {
            const size_t i = p.value("index", size_t(-1));
            if (i >= d.panel_.entries.size()) throw CommandError("no printer row " + std::to_string(i));
            Entry &e = d.panel_.entries[i];
            if (p.contains("preset")) {
                if (!e.machine) throw CommandError("that printer row has no preset list");
                select_machine_preset(e, str_arg(p, "preset"), d.m_machint_filament_preset);
            }
            if (p.contains("checked")) e.check.value = p["checked"].get<bool>();
        }
    return state();
}

// btn_ok's wxEVT_BUTTON, then Plater::priv::on_create_filament
json create(const json &)
{
    CreateFilament &d    = current();
    auto            info = [](const wxString &text) { MessageDialog(nullptr, text, wxString(SLIC3R_APP_FULL_NAME) + " - " + _L("Info"), wxOK | wxCENTRE).ShowModal(); };
    const json      refused = {{"ok", false}};
    //get vendor name
    wxString    vendor_str = d.m_filament_vendor_combobox->GetLabel();
    std::string vendor_name;
    if (!d.m_can_not_find_vendor_checkbox->GetValue()) {
        if (_L("Select Vendor") == vendor_str) {
            info(_L("Vendor is not selected; please reselect vendor."));
            return refused;
        } else {
            vendor_name = into_u8(vendor_str);
        }
    } else {
        if (d.m_filament_custom_vendor_input->GetTextCtrl()->GetValue().empty()) {
            info(_L("Custom vendor missing; please input custom vendor."));
            return refused;
        } else {
            vendor_name = into_u8(d.m_filament_custom_vendor_input->GetTextCtrl()->GetValue());
            if (vendor_name == "Bambu" || vendor_name == "Generic") {
                info(_L("\"Bambu\" or \"Generic\" cannot be used as a Vendor for custom filaments."));
                return refused;
            }
        }
    }
    //get fialment type name
    wxString    type_str = d.m_filament_type_combobox->GetLabel();
    std::string type_name;
    if (_L("Select Type") == type_str) {
        info(_L("Filament type is not selected, please reselect type."));
        return refused;
    } else {
        type_name = into_u8(type_str);
    }
    //get filament serial
    wxString    serial_str = d.m_filament_serial_input->GetTextCtrl()->GetValue();
    std::string serial_name;
    if (serial_str.empty()) {
        info(_L("Filament serial missing; please input serial."));
        return refused;
    } else {
        serial_name = into_u8(serial_str);
    }
    vendor_name = remove_special_key(vendor_name);
    serial_name = remove_special_key(serial_name);
    if (vendor_name.empty() || serial_name.empty()) {
        info(_L("There may be disallowed characters in the vendor or serial input of the filament. Please delete and re-enter."));
        return refused;
    }
    boost::algorithm::trim(vendor_name);
    boost::algorithm::trim(serial_name);
    if (vendor_name.empty() || serial_name.empty()) {
        info(_L("All inputs in the custom vendor or serial are spaces. Please re-enter."));
        return refused;
    }
    if (d.m_can_not_find_vendor_checkbox->GetValue() && str_is_all_digit(vendor_name)) {
        info(_L("The vendor cannot be a number; please re-enter."));
        return refused;
    }
    if (!d.is_check_box_selected()) {
        info(_L("You have not selected a printer or preset yet. Please select at least one."));
        return refused;
    }

    std::string   filament_preset_name = vendor_name + " " + (type_name == "PLA-AERO" ? "PLA Aero" : type_name) + " " + serial_name;
    PresetBundle *preset_bundle        = wxGetApp().preset_bundle;
    if (preset_bundle->filaments.is_alias_exist(filament_preset_name)) {
        MessageDialog dlg(nullptr,
                          wxString::Format(_L("The Filament name %s you created already exists.\nIf you continue, the preset created will be displayed with its full name. Do you want to continue\?"),
                                           from_u8(filament_preset_name)),
                          wxString(SLIC3R_APP_FULL_NAME) + " - " + _L("Info"), wxYES_NO | wxYES_DEFAULT | wxCENTRE);
        if (wxID_YES != dlg.ShowModal()) return refused;
    }

    PresetBundle filament_id_sources;
    load_filament_id_sources(filament_id_sources);
    std::string user_filament_id = get_filament_id(filament_preset_name, filament_id_sources);

    const wxString &curr_create_type = d.curr_create_filament_type();
    json            created          = json::array();
    // the two modes clone the same way, from m_filament_preset or from m_machint_filament_preset
    const CheckPresetMap *checked = curr_create_type == d.m_create_type.base_filament        ? &d.m_filament_preset :
                                    curr_create_type == d.m_create_type.base_filament_preset ? &d.m_machint_filament_preset : nullptr;
    // the maps are unordered upstream; clone in the list's order
    for (Entry &e : d.panel_.entries) {
        auto checkbox_preset = checked ? checked->find(&e.check) : CheckPresetMap::const_iterator();
        if (!checked || checkbox_preset == checked->end() || !checkbox_preset->first->GetValue()) continue;
        std::string              compatible_printer_name = checkbox_preset->second.first;
        std::vector<std::string> failures;
        Preset const *const      checked_preset = checkbox_preset->second.second;
        DynamicConfig            dynamic_config;
        dynamic_config.set_key_value("filament_vendor", new ConfigOptionStrings({vendor_name}));
        dynamic_config.set_key_value("compatible_printers", new ConfigOptionStrings({compatible_printer_name}));
        dynamic_config.set_key_value("filament_type", new ConfigOptionStrings({type_name}));
        bool res = preset_bundle->filaments.clone_presets_for_filament(checked_preset, failures, filament_preset_name, user_filament_id, dynamic_config,
                                                                       compatible_printer_name);
        if (!res) {
            std::string failure_names;
            for (std::string &failure : failures) { failure_names += failure + "\n"; }
            MessageDialog dlg(nullptr, _L("Some existing presets have failed to be created, as follows:\n") + from_u8(failure_names) + _L("\nDo you want to rewrite it?"),
                              wxString(SLIC3R_APP_FULL_NAME) + " - " + _L("Info"), wxYES_NO | wxYES_DEFAULT | wxCENTRE);
            if (dlg.ShowModal() == wxID_YES) {
                res = preset_bundle->filaments.clone_presets_for_filament(checked_preset, failures, filament_preset_name, user_filament_id, dynamic_config,
                                                                          compatible_printer_name, true);
            }
        }
        if (res) created.push_back(filament_preset_name + " @" + compatible_printer_name);
    }
    preset_bundle->update_compatible(PresetSelectCompatibleType::Always);
    dlg.reset();
    presets_changed();   // on_create_filament: update_side_preset_ui, update_ui_from_settings, update_all_preset_comboboxes

    // CreatePresetSuccessfulDialog(FILAMENT)
    const bool sync_user_preset_need_enabled = wxGetApp().getAgent() && wxGetApp().app_config->get("sync_user_preset") == "false";
    wxString   prompt_text = _L("Please go to filament settings to edit your presets if you need to.\nPlease note that nozzle temperature, hot bed temperature, and maximum volumetric speed each have a significant impact on printing quality. Please set them carefully.");
    wxString   sync_text   = sync_user_preset_need_enabled ? _L("\n\nOrca has detected that your user presets synchronization function is not enabled, "
                                                                "which may result in unsuccessful Filament settings on the Device page.\n"
                                                                "Click \"Sync user presets\" to enable the synchronization function.") : "";
    MessageDialog done(nullptr, _L("Filament Created") + "\n\n" + prompt_text + sync_text, _L("Filament Created Successfully"),
                       sync_user_preset_need_enabled ? wxOK | wxCANCEL | wxCENTRE : wxOK | wxCENTRE);
    if (sync_user_preset_need_enabled) done.SetButtonLabel(wxID_OK, _L("Sync user presets"));
    if (done.ShowModal() == wxID_OK && sync_user_preset_need_enabled) wxGetApp().app_config->set("sync_user_preset", "true");
    return {{"ok", true}, {"name", filament_preset_name}, {"filament_id", user_filament_id}, {"created", std::move(created)}};
}

} // namespace

static Commands reg({
    {"filament_create.open", open},
    {"filament_create.set", set},
    {"filament_create.create", create},
    {"filament_create.close", [](const json &) -> json { dlg.reset(); return nullptr; }},
});

} // namespace orca
