// "Edit Filament" (EditFilamentPresetDialog, opened by Plater::priv::on_modify_filament from the filament set's custom tab
// and the guide's "modify_custom_filament"): a custom filament's presets per printer, with "Edit Preset", "Delete Preset",
// "+ Add Preset" (CreatePresetForPrinterDialog) and "Delete" (the whole filament).
// The preset lists, the deletes with their questions and refusals, delete_filament_preset_by_name, the "Add Preset" clone
// and Tab::delete_preset (for the selected preset) are compiled from upstream CreatePresetsDialog.cpp and Tab.cpp; the
// widgets (tree rows, buttons, combo boxes) are stand-ins the app's sheet fills.
#include <algorithm>
#include <deque>
#include <functional>
#include <memory>
#include <set>
#include <unordered_map>
#include <boost/format.hpp>
#include <boost/log/trivial.hpp>

#include "Core.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/Utils.hpp"
#include "libslic3r_version.h"
#include "wx/arrstr.h"
#include "wx/window.h"
#include "slic3r/GUI/GUI.hpp"
#include "slic3r/GUI/GUI_App.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/MsgDialog.hpp"
#include "slic3r/GUI/format.hpp"

// filament_choice_to_filament_preset is keyed by wxString
template<> struct std::hash<wxString>
{
    size_t operator()(const wxString &s) const { return std::hash<std::string>()(s); }
};

using namespace Slic3r;
using namespace Slic3r::GUI;

namespace orca {

void presets_changed(bool invalidates_slice = true);                                  // Presets.cpp
void cloud_delete_preset(const std::string &setting_id, const std::string &file);     // Cloud.cpp
json presets_state();                                                                 // Presets.cpp

namespace {

#include "slic3r/GUI/CreatePresetsHelpers.inc"
#include "slic3r/GUI/EditFilamentTables.inc"

constexpr int wxID_EDIT    = 5030;
constexpr int wxEVT_BUTTON = 0;
struct wxCommandEvent { void Skip() {} };
// a dialog button: Bind keeps the handler, click() runs it as a tap would
struct Button
{
    std::function<void(wxCommandEvent &)> fn;
    template<class F> void Bind(int, F f) { fn = f; }
    void click() { wxCommandEvent e; if (fn) fn(e); }
};
// DialogButtons: the labels in order; GetOK/GetCANCEL by their standard label, GetFIRST the left-aligned first one
struct DialogButtons : wxWindow
{
    std::vector<wxString> labels;
    std::deque<Button>    btns;
    DialogButtons(const void *, const std::vector<wxString> &l, const wxString & = wxString(), int = 0) : labels(l), btns(l.size()) {}
    Button *by_label(const char *s)
    {
        for (size_t i = 0; i < labels.size(); ++i) if (labels[i] == wxString(s)) return &btns[i];
        return nullptr;
    }
    Button *GetOK() { return by_label("OK"); }
    Button *GetCANCEL() { return by_label("Cancel"); }
    Button *GetFIRST() { return btns.empty() ? nullptr : &btns.front(); }
};
// DeleteConfirmDialog (Tab::delete_preset, a custom printer with attached presets): Cancel / "Delete" (wxID_OK)
struct DeleteConfirmDialog
{
    wxString title, msg;
    DeleteConfirmDialog(const void *, const wxString &t, const wxString &m) : title(t), msg(m) {}
    int ShowModal()
    {
        bool dsa = false;
        return host_message_dialog(msg, title, wxOK | wxCANCEL | wxICON_WARNING, "", "", _u8L("Delete"), false, &dsa, {});
    }
};
struct Combo
{
    wxArrayString items;
    int           sel{-1};
    wxString GetStringSelection() const { return sel >= 0 && sel < int(items.size()) ? items[sel] : wxString(); }
    void     Set(const wxArrayString &a) { items = a; sel = -1; }
    void     SetSelection(int i) { sel = i; }
};

const char *type_name(Preset::Type t)
{
    return t == Preset::TYPE_FILAMENT ? "filament" : t == Preset::TYPE_PRINTER ? "printer" : "print";
}

// the Tab of a preset type, as far as Tab::delete_preset reads it; select_preset is the core's presets.select (the
// delete itself is presets.delete, which is Tab::select_preset("", true))
struct PresetTab
{
    struct Choice { bool is_selected_physical_printer() const { return false; } };
    Preset::Type      m_type;
    PresetBundle     *m_preset_bundle;
    PresetCollection *m_presets;
    Choice            choice_;
    Choice           *m_presets_choice{&choice_};
    explicit PresetTab(Preset::Type t) : m_type(t), m_preset_bundle(wxGetApp().preset_bundle), m_presets(&collection(t)) {}
    const void *parent() const { return nullptr; }
    void select_preset(std::string name, bool delete_current = false)
    {
        if (delete_current) Core::get().call("presets.delete", {{"type", type_name(m_type)}});
        else Core::get().call("presets.select", {{"type", type_name(m_type)}, {"name", name}});
    }
    void delete_preset();
};
#include "slic3r/GUI/EditFilamentTab.inc"

struct EditFilament;
struct PresetTree
{
    EditFilament *m_parent_dialog = nullptr;
    explicit PresetTree(EditFilament *d) : m_parent_dialog(d) {}
    void delete_preset(std::string printer_name, int need_delete_preset_index);
    void edit_preset(std::string printer_name, int need_edit_preset_index);
};

struct EditFilament
{
    std::string                                                           m_filament_id;
    std::string                                                           m_filament_name;
    std::string                                                           m_vendor_name;
    std::string                                                           m_filament_type;
    std::string                                                           m_filament_serial;
    int                                                                   m_need_delete_preset_index = -1;
    int                                                                   m_need_edit_preset_index   = -1;
    std::shared_ptr<Preset>                                               m_need_edit_preset;
    std::string                                                           m_selected_printer = "";
    std::unordered_map<std::string, std::vector<std::shared_ptr<Preset>>> m_printer_compatible_presets;
    // ParamsDialog::set_editing_filament_id: the settings sheet reopens this dialog when it closes
    std::string                    m_editing_filament_id;
    PresetTree                     tree{this};
    bool                           note_shown{false};
    bool                           ended{false};
    int                            end_result{0};
    std::unique_ptr<DialogButtons> buttons_;

    explicit EditFilament(const std::string &filament_id);
    void EndModal(int r) { ended = true; end_result = r; }
    void set_printer_name(const std::string &printer_name) { m_selected_printer = printer_name; }
    void set_need_delete_preset_index(int i) { m_need_delete_preset_index = i; }
    void set_need_edit_preset_index(int i) { m_need_edit_preset_index = i; }
    std::shared_ptr<Preset> get_need_edit_preset() { return m_need_edit_preset; }
    // update_preset_tree: the tree is the app's; the note shows for a filament with one preset left
    void update_preset_tree()
    {
        note_shown = m_printer_compatible_presets.size() == 1 && m_printer_compatible_presets.begin()->second.size() == 1;
    }
    bool      get_same_filament_id_presets(std::string filament_id);
    void      delete_preset();
    void      edit_preset();
    wxWindow *create_dialog_buttons();
};
#include "slic3r/GUI/EditFilament.inc"
#include "slic3r/GUI/EditFilamentTree.inc"

// the constructor's non-drawing part
EditFilament::EditFilament(const std::string &filament_id)
{
    m_filament_id = filament_id;
    bool get_filament_presets = get_same_filament_id_presets(m_filament_id);
    // get filament vendor, type, serial, and name
    if (get_filament_presets && !m_printer_compatible_presets.empty()) {
        std::shared_ptr<Preset> preset;
        for (std::pair<std::string, std::vector<std::shared_ptr<Preset>>> pair : m_printer_compatible_presets) {
            for (std::shared_ptr<Preset> fialment_preset : pair.second) {
                if (fialment_preset->inherits().empty()) {
                    preset = fialment_preset;
                    break;
                }
            }
        }
        if (!preset.get()) preset = m_printer_compatible_presets.begin()->second[0];
        m_filament_name   = get_filament_name(preset->name);
        auto vendor_names = dynamic_cast<ConfigOptionStrings *>(preset->config.option("filament_vendor"));
        if (vendor_names && !vendor_names->values.empty()) m_vendor_name = vendor_names->values[0];
        auto filament_types = dynamic_cast<ConfigOptionStrings *>(preset->config.option("filament_type"));
        if (filament_types && !filament_types->values.empty()) m_filament_type = filament_types->values[0];
        std::string filament_type = m_filament_type == "PLA-AERO" ? "PLA Aero" : m_filament_type;
        size_t      index         = m_filament_name.find(filament_type);
        if (std::string::npos != index && index + filament_type.size() < m_filament_name.size()) {
            m_filament_serial = m_filament_name.substr(index + filament_type.size());
            if (m_filament_serial.size() > 2 && m_filament_serial[0] == ' ') m_filament_serial = m_filament_serial.substr(1);
        }
    }
    update_preset_tree();
    buttons_.reset(static_cast<DialogButtons *>(create_dialog_buttons()));
}

// CreatePresetForPrinterDialog ("+ Add Preset"): a printer that has none of this filament's presets yet, and the preset
// of the same type to copy for it
struct AddPreset
{
    std::string                                                           m_filament_id;
    std::string                                                           m_filament_name;
    std::string                                                           m_filament_vendor;
    std::string                                                           m_filament_type;
    std::shared_ptr<PresetBundle>                                         m_preset_bundle;
    Combo                                                                 printer_, filament_;
    Combo                                                                *m_selected_printer{&printer_};
    Combo                                                                *m_selected_filament{&filament_};
    std::unordered_map<wxString, std::shared_ptr<Preset>>                 filament_choice_to_filament_preset;
    std::unordered_map<std::string, std::vector<std::shared_ptr<Preset>>> m_printer_compatible_filament_presets;
    bool                           ended{false};
    int                            end_result{0};
    std::unique_ptr<DialogButtons> buttons_;

    AddPreset(std::string filament_type, std::string filament_id, std::string filament_vendor, std::string filament_name)
        : m_filament_id(filament_id), m_filament_name(filament_name), m_filament_vendor(filament_vendor), m_filament_type(filament_type)
    {
        m_preset_bundle = std::make_shared<PresetBundle>(*(wxGetApp().preset_bundle));
        get_visible_printer_and_compatible_filament_presets();
        // create_selected_printer_preset_sizer
        wxArrayString printer_choices;
        for (std::pair<std::string, std::vector<std::shared_ptr<Preset>>> printer_to_filament_presets : m_printer_compatible_filament_presets) {
            auto compatible_printer_name = printer_to_filament_presets.first;
            if (compatible_printer_name.empty()) continue;
            printer_choices.push_back(from_u8(compatible_printer_name));
        }
        m_selected_printer->Set(printer_choices);
        buttons_.reset(static_cast<DialogButtons *>(create_dialog_buttons()));
    }
    void EndModal(int r) { ended = true; end_result = r; }
    // the printer combo's wxEVT_COMBOBOX handler (create_selected_filament_preset_sizer)
    void on_printer_selected()
    {
        wxString printer_name = m_selected_printer->GetStringSelection();
        auto     filament_iter = m_printer_compatible_filament_presets.find(into_u8(printer_name));
        if (m_printer_compatible_filament_presets.end() != filament_iter) {
            filament_choice_to_filament_preset.clear();
            wxArrayString filament_choices;
            for (std::shared_ptr<Preset> filament_preset : filament_iter->second) {
                wxString filament_name                            = wxString::FromUTF8(filament_preset->name);
                filament_choice_to_filament_preset[filament_name] = filament_preset;
                filament_choices.push_back(filament_name);
            }
            m_selected_filament->Set(filament_choices);
            if (filament_choices.size()) m_selected_filament->SetSelection(0);
        }
    }
    void      get_visible_printer_and_compatible_filament_presets();
    wxWindow *create_dialog_buttons();
};
#include "slic3r/GUI/EditFilamentAddPreset.inc"

std::unique_ptr<EditFilament> dlg;
std::unique_ptr<AddPreset>    add_dlg;

EditFilament &current()
{
    if (!dlg) throw CommandError("the Edit filament dialog is not open");
    return *dlg;
}

AddPreset &current_add()
{
    current();
    if (!add_dlg) throw CommandError("the Add preset dialog is not open");
    return *add_dlg;
}

json strings(const wxArrayString &a)
{
    json out = json::array();
    for (const wxString &s : a) out.push_back(s.ToStdString());
    return out;
}

json state()
{
    EditFilament &d        = current();
    const std::string sel  = wxGetApp().preset_bundle->filaments.get_selected_preset_name();
    json          printers = json::array();
    for (auto &[printer, presets] : d.m_printer_compatible_presets) {
        json list = json::array();
        for (const std::shared_ptr<Preset> &p : presets)
            list.push_back({{"name", p->name},
                            // PresetTree::get_child_item: a base preset with a cloud base id must be deleted
                            {"delete_required", p->inherits().empty() && !p->base_id.empty()},
                            {"selected", p->name == sel}});
        printers.push_back({{"printer", printer}, {"presets", std::move(list)}});
    }
    // create_filament_basic_info: a serial longer than 40 bytes shows its first 20 and "..."
    std::string serial = d.m_filament_serial.size() > 40 ? d.m_filament_serial.substr(0, 20) + "..." : d.m_filament_serial;
    return {{"title", _u8L("Edit Filament")},
            {"strings", {{"basic", _u8L("Basic Information")}, {"vendor", _u8L("Vendor")}, {"type", _u8L("Type")},
                         {"serial", _u8L("Serial")}, {"presets", _u8L("Filament presets under this filament")},
                         {"add", _u8L("+ Add Preset")}, {"edit", _u8L("Edit Preset")}, {"delete", _u8L("Delete Preset")},
                         {"delete_required", _u8L("[Delete Required]")},
                         {"note", _u8L("Note: If the only preset under this filament is deleted, the filament will be deleted after exiting the dialog.")}}},
            {"buttons", {{"delete", _u8L("Delete")}, {"ok", _u8L("OK")}}},
            {"delete_required_url", "https://wiki.bambulab.com/en/software/bambu-studio/custom-filament-issue"},
            {"filament_id", d.m_filament_id},
            {"name", d.m_filament_name},
            {"vendor", d.m_vendor_name},
            {"type", d.m_filament_type},
            {"serial", serial},
            {"serial_full", d.m_filament_serial},
            {"printers", std::move(printers)},
            {"note_shown", d.note_shown},
            {"add_open", add_dlg != nullptr}};
}

json add_state()
{
    AddPreset &a = current_add();
    return {{"title", _u8L("Add Preset")},
            {"strings", {{"heading", _u8L("Add preset for new printer")}, {"printer", _u8L("Printer")},
                         {"filament", _u8L("Copy preset from filament")}}},
            {"buttons", {{"ok", _u8L("OK")}, {"cancel", _u8L("Cancel")}}},
            {"printers", strings(a.printer_.items)},
            {"printer", a.printer_.GetStringSelection().ToStdString()},
            {"filaments", strings(a.filament_.items)},
            {"filament", a.filament_.GetStringSelection().ToStdString()}};
}

void close_dialog()
{
    if (!dlg) return;
    add_dlg.reset();
    dlg.reset();
    // on_modify_filament after the dialog: update_side_preset_ui, update_ui_from_settings, update_all_preset_comboboxes
    presets_changed();
}

// filament_edit.open {filament_id}
json open(const json &a)
{
    add_dlg.reset();
    dlg = std::make_unique<EditFilament>(str_arg(a, "filament_id"));
    return state();
}

int index_arg(const json &a)
{
    if (!a.contains("index") || !a["index"].is_number_integer()) throw CommandError("missing index");
    return a["index"].get<int>();
}

std::string preset_at(EditFilament &d, const std::string &printer, int index)
{
    auto it = d.m_printer_compatible_presets.find(printer);
    if (it == d.m_printer_compatible_presets.end() || index < 0 || index >= int(it->second.size())) return {};
    return it->second[index]->name;
}

// filament_edit.delete_preset {printer, index}: the row's "Delete Preset"
json delete_preset(const json &a)
{
    EditFilament     &d       = current();
    const std::string printer = str_arg(a, "printer");
    const int         index   = index_arg(a);
    const std::string name    = preset_at(d, printer, index);
    d.tree.delete_preset(printer, index);
    json out       = state();
    out["deleted"] = !name.empty() && wxGetApp().preset_bundle->filaments.find_preset(name, false) == nullptr;
    return out;
}

// filament_edit.edit_preset {printer, index}: the row's "Edit Preset"; the dialog ends with wxID_EDIT and the Filament
// tab selects the preset (on_modify_filament)
json edit_preset(const json &a)
{
    EditFilament &d = current();
    d.tree.edit_preset(str_arg(a, "printer"), index_arg(a));
    if (!d.ended || d.end_result != wxID_EDIT) return {{"ok", false}, {"state", state()}};
    std::shared_ptr<Preset> need_edit_preset = d.get_need_edit_preset();
    const std::string       editing_id       = d.m_editing_filament_id;
    close_dialog();
    json presets = Core::get().call("presets.select", {{"type", "filament"}, {"name", need_edit_preset->name}});
    // when the printer is not compatible with it, the selection jumps to another preset: select again
    if (!need_edit_preset->is_compatible) presets = Core::get().call("presets.select", {{"type", "filament"}, {"name", need_edit_preset->name}});
    return {{"ok", true}, {"closed", true}, {"edit", need_edit_preset->name}, {"just_edit", true},
            {"editing_filament_id", editing_id}, {"presets", std::move(presets)}};
}

// filament_edit.delete_filament {}: "Delete", every preset of the filament after the warning
json delete_filament(const json &)
{
    EditFilament &d = current();
    d.buttons_->GetFIRST()->click();
    if (!d.ended) return {{"ok", false}, {"state", state()}};
    close_dialog();
    return {{"ok", true}, {"closed", true}};
}

// filament_edit.add_preset.open {}: "+ Add Preset"
json add_open(const json &)
{
    EditFilament &d = current();
    add_dlg = std::make_unique<AddPreset>(d.m_filament_type, d.m_filament_id, d.m_vendor_name, d.m_filament_name);
    return add_state();
}

// filament_edit.add_preset.set {printer?, filament?}: the combo boxes
json add_set(const json &a)
{
    AddPreset &p = current_add();
    if (a.contains("printer")) {
        const int i = p.printer_.items.Index(wxString(str_arg(a, "printer")));
        if (i < 0) throw CommandError("unknown printer");
        p.printer_.SetSelection(i);
        p.on_printer_selected();
    }
    if (a.contains("filament")) {
        const int i = p.filament_.items.Index(wxString(str_arg(a, "filament")));
        if (i < 0) throw CommandError("unknown filament preset");
        p.filament_.SetSelection(i);
    }
    return add_state();
}

// filament_edit.add_preset.ok {}: the clone; on success the Edit dialog reloads its presets (create_add_filament_btn)
json add_ok(const json &)
{
    EditFilament &d = current();
    AddPreset    &p = current_add();
    p.buttons_->GetOK()->click();
    if (!p.ended) return {{"ok", false}, {"add", add_state()}};
    const bool created = p.end_result == wxID_OK;
    add_dlg.reset();
    if (created && d.get_same_filament_id_presets(d.m_filament_id)) d.update_preset_tree();
    json out = state();
    out["ok"] = created;
    return out;
}

} // namespace

static Commands reg({
    // T39: the settings tab's Delete button (2.5.1 Tab::m_btn_delete_preset -> Tab::delete_preset, compiled above as
    // PresetTab): the refusal for a preset others inherit, a custom printer's attached-presets question and the Yes/No
    // confirmation are `message` questions; the delete itself is presets.delete (Tab::select_preset("", true)).
    {"presets.delete_ask", [](const json &a) -> json {
         PresetTab(preset_type(str_arg(a, "type"))).delete_preset();
         return presets_state();
     }},
    {"filament_edit.open", open},
    {"filament_edit.state", [](const json &) -> json { return state(); }},
    {"filament_edit.delete_preset", delete_preset},
    {"filament_edit.edit_preset", edit_preset},
    {"filament_edit.delete_filament", delete_filament},
    {"filament_edit.close", [](const json &) -> json {
         if (dlg) dlg->buttons_->GetOK()->click();   // "OK" and the close box end the dialog the same way
         close_dialog();
         return nullptr;
     }},
    {"filament_edit.add_preset.open", add_open},
    {"filament_edit.add_preset.set", add_set},
    {"filament_edit.add_preset.ok", add_ok},
    {"filament_edit.add_preset.close", [](const json &) -> json {
         if (add_dlg) add_dlg->buttons_->GetCANCEL()->click();
         add_dlg.reset();
         return dlg ? state() : json(nullptr);
     }},
});

} // namespace orca
