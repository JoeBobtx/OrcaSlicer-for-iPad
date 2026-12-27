// Preset commands: listing, selection, editing, saving and deleting printer / filament / process presets.
// The logic follows the desktop Tab (slic3r/GUI/Tab.cpp: select_preset, may_discard_current_dirty_preset, save_preset,
// delete_preset) and SavePresetDialog; the function names below match the upstream ones they mirror.
#include <boost/algorithm/string.hpp>
#include <boost/filesystem.hpp>
#include <boost/format.hpp>
#include <boost/log/trivial.hpp>
#include <algorithm>
#include <climits>
#include <set>
#include <functional>
#include <sstream>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <optional>
#include <sstream>
#include <unistd.h>

#include "Arrange.hpp"
#include "Core.hpp"
#include "Painter.hpp"
#include "Viewport.hpp"
#include "Slicer.hpp"
#include "Host.hpp"
#include "Plater.hpp"
#include "PrimeTower.hpp"
#include "I18n.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/ConfigValueFormatter.hpp"
#include "slic3r/GUI/Field.hpp"
#include "slic3r/GUI/DeviceCore/DevConfigUtil.h"
#include "Settings.hpp"
#include "libslic3r/Exception.hpp"
#include "libslic3r/LocalesUtils.hpp"
#include "libslic3r/ParameterUtils.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/format.hpp"

using namespace Slic3r;
namespace fs = boost::filesystem;

// get_string_value's helpers (double_to_string, get_thumbnails_string) live in Core/src/PublishDialog.cpp (its PublishDialog.inc.field)

namespace orca {

std::string shared_profiles_url(const std::string &printer_name);   // Cloud.cpp

void cloud_delete_preset(const std::string &setting_id, const std::string &file);   // Cloud.cpp

static const char *type_name(Preset::Type t)
{
    return t == Preset::TYPE_PRINT ? "print" : t == Preset::TYPE_FILAMENT ? "filament" : "printer";
}

// Tab::m_cache_config / m_cache_options: changes carried over to the next selected preset ("Transfer").
static std::map<Preset::Type, std::pair<DynamicPrintConfig, std::vector<std::string>>> g_cache;

static json preset_json(const PresetCollection &presets, const Preset &p)
{
    json j = {{"name", p.name},
              {"label", p.label(false)},
              {"alias", p.alias},
              {"system", p.is_system},
              {"default", p.is_default},
              {"user", p.is_user()},
              {"project", p.is_project_embedded},
              {"bundle", p.is_from_bundle()},
              {"compatible", p.is_compatible},
              {"visible", p.is_visible},
              {"dirty", p.is_dirty},
              {"inherits", p.inherits()}};
    if (const VendorProfile *v = presets.get_preset_with_vendor_profile(p).vendor)
        j["vendor"] = v->name;
    if (presets.type() == Preset::TYPE_FILAMENT) {
        if (auto *t = p.config.option<ConfigOptionStrings>("filament_type"); t && !t->values.empty()) j["filament_type"] = t->values.front();
        if (auto *c = p.config.option<ConfigOptionStrings>("filament_colour"); c && !c->values.empty()) j["color"] = c->values.front();
        if (auto *v = p.config.option<ConfigOptionStrings>("filament_vendor"); v && !v->values.empty()) j["filament_vendor"] = v->values.front();
    }
    if (presets.type() == Preset::TYPE_PRINTER)
        if (auto *m = p.config.option<ConfigOptionString>("printer_model")) j["printer_model"] = m->value;
    return j;
}

// Plater preset combos + Tab combos: everything visible, with flags the app groups by.
static json list_presets(const json &a)
{
    PresetCollection &presets = collection(preset_type(str_arg(a, "type")));
    const bool        all     = a.value("all", false);   // incompatible ones too ("Show incompatible presets")
    json              out     = json::array();
    const size_t sel = presets.get_selected_idx();
    for (size_t i = 0; i < presets.get_presets().size(); ++i) {
        const Preset &p = presets.get_presets()[i];
        const bool selected = i == sel;
        if (!p.is_visible || (!all && !p.is_compatible && !selected)) continue;
        if (p.is_default && presets.size() > presets.num_default_presets() && !selected) continue;
        json j = preset_json(presets, p);
        j["selected"] = selected;
        out.push_back(std::move(j));
    }
    return out;
}

// 2.5.1 PlaterPresetComboBox::update (PresetComboBoxes.cpp 1173-1510): the sidebar combo's groups and rows.
// Groups in order: Project-inside / User (filament sub-menus by group_filament_presets) / Bundle (by_bundle) /
// System (filament_orders, first_vendors, first_types sort; printers by printer_model) / Unsupported (only with
// show_unsupported_presets; rows disabled, " template" skipped). Not ported: the AMS flag of the selected row.
static json combo_presets(const json &a)
{
    Core             &core   = Core::get();
    PresetBundle     &b      = *core.preset_bundle;
    const Preset::Type type  = preset_type(str_arg(a, "type"));
    PresetCollection &coll   = collection(type);
    const size_t       slot  = a.value("slot", 0);
    json               out   = {{"type", type_name(type)}, {"groups", json::array()}, {"tooltip", ""}};
    if (type == Preset::TYPE_FILAMENT) {
        out["slot"] = slot;
        if (b.printers.get_edited_preset().printer_technology() == ptSLA || b.filament_presets.size() <= slot) return out;
    }
    const Preset *selected_filament = type == Preset::TYPE_FILAMENT ? coll.find_preset(b.filament_presets[slot]) : nullptr;
    if (type == Preset::TYPE_FILAMENT && !selected_filament) return out;   // project embedded: updated later

    using Map = std::map<std::string, bool>;   // name -> present (2.5.1 keeps a bitmap)
    Map nonsys, project_embedded, bundle_presets, system_presets, uncompatible;
    std::set<std::string> system_printer_models;
    std::map<std::string, std::string> descriptions, vendors, types, aliases, bundle_ids, bundle_names;
    std::string sel_system, sel_user, sel_bundle, tooltip;
    auto tooltip_of = [&](const Preset &p) {   // PresetComboBox::get_tooltip
        std::string t = p.name;
        if (type == Preset::TYPE_FILAMENT) {
            const DynamicConfig *config = &p.config;
            if (coll.get_edited_preset().is_dirty && coll.get_selected_preset().name == p.name) config = &coll.get_edited_preset().config;
            if (auto *n = config->option<ConfigOptionStrings>("filament_notes"); n && !n->values.empty() && !n->values[0].empty()) {
                std::string notes = n->values[0];
                if (notes.length() > 200) notes = notes.substr(0, 197) + "...";
                t += "\n" + notes;
            }
        }
        return t;
    };
    const auto &presets = coll.get_presets();
    for (size_t i = presets.front().is_visible ? 0 : coll.num_default_presets(); i < presets.size(); ++i) {
        const Preset &preset = presets[i];
        const bool is_selected = type == Preset::TYPE_FILAMENT ? b.filament_presets[slot] == preset.name
                               : type == Preset::TYPE_PRINTER && b.physical_printers.has_selection() ? false
                               : i == coll.get_selected_idx();
        if (!is_selected && !preset.is_visible) continue;
        std::string name = preset.name;
        aliases[name]    = preset.label(false);   // PlaterPresetComboBox::get_preset_name
        if (preset.is_from_bundle()) {
            b.bundles.ReadLock();
            auto it = b.bundles.m_bundles.find(preset.bundle_id);
            if (it != b.bundles.m_bundles.end()) bundle_ids[name] = it->second.id, bundle_names[name] = it->second.name;
            b.bundles.ReadUnlock();
        }
        if (type == Preset::TYPE_FILAMENT) {
            if (!preset.is_compatible && vendors.count(name) > 0) continue;
            else if (preset.is_compatible && vendors.count(name) > 0) uncompatible.erase(name);
            auto *v = preset.config.option<ConfigOptionStrings>("filament_vendor");
            auto *t = preset.config.option<ConfigOptionStrings>("filament_type");
            vendors[name] = v && !v->values.empty() ? v->values.at(0) : "";
            if (vendors[name] == "Bambu Lab") vendors[name] = "Bambu";
            types[name] = t && !t->values.empty() ? t->values.at(0) : "";
        }
        descriptions.emplace(name, preset.description);
        if (!preset.is_compatible) {
            if (boost::ends_with(name, " template")) continue;
            uncompatible.emplace(name, true);
        } else if (preset.is_default || preset.is_system) {
            if (type == Preset::TYPE_PRINTER) {
                const std::string model = preset.config.opt_string("printer_model");
                const std::string &mod  = PresetCollection::get_suffix_modified();
                name = is_selected && preset.is_dirty ? mod + model : model;
                if (system_printer_models.count(model) == 0) {
                    aliases[name] = name;
                    system_presets.emplace(name, true);
                    system_printer_models.insert(model);
                } else if (is_selected) {
                    const std::string alternate = preset.is_dirty ? model : mod + model;
                    if (system_presets.erase(alternate)) system_presets.emplace(name, true);
                    aliases.erase(alternate);
                    aliases[name] = name;
                }
            } else
                system_presets.emplace(name, true);
            if (is_selected) tooltip = tooltip_of(preset), sel_system = name;
        } else if (preset.is_project_embedded) {
            project_embedded.emplace(name, true);
            if (is_selected) sel_user = name, tooltip = preset.name;
        } else if (preset.is_from_bundle()) {
            bundle_presets.emplace(name, true);
            if (is_selected) sel_bundle = name, tooltip = tooltip_of(preset);
        } else {
            nonsys.emplace(name, true);
            if (is_selected) sel_user = name, tooltip = tooltip_of(preset);
        }
    }
    static const std::vector<std::string> filament_orders = {"Bambu PLA Basic", "Bambu PLA Matte", "Bambu PETG HF", "Bambu ABS",
        "Bambu PLA Silk", "Bambu PLA-CF", "Bambu PLA Galaxy", "Bambu PLA Metal", "Bambu PLA Marble", "Bambu PETG-CF",
        "Bambu PETG Translucent", "Bambu ABS-GF"};
    static const std::vector<std::string> first_vendors = {"", "Bambu", "Generic"};
    static const std::vector<std::string> first_types   = {"PLA", "PETG", "ABS", "TPU"};
    auto pos = [](const std::vector<std::string> &v, const std::string &s) { return std::find(v.begin(), v.end(), s) - v.begin(); };
    auto add = [&](const Map &group_presets, const std::string &selected, const std::string &group, const std::string &group_name) {
        if (group_presets.empty()) return;
        json g = {{"key", group}, {"title", translate(group)}, {"items", json::array()}};
        std::vector<std::string> list;
        for (auto &kv : group_presets) list.push_back(kv.first);
        if (type == Preset::TYPE_FILAMENT || type == Preset::TYPE_PRINTER) {
            const bool by_group = group != "System presets";
            if (type == Preset::TYPE_FILAMENT && (group == "System presets" || group == "Unsupported presets"))
                std::sort(list.begin(), list.end(), [&](const std::string &l, const std::string &r) {
                    if (auto i1 = pos(filament_orders, l), i2 = pos(filament_orders, r); i1 != i2) return i1 < i2;
                    if (auto i1 = pos(first_vendors, vendors[l]), i2 = pos(first_vendors, vendors[r]); i1 != i2) return i1 < i2;
                    if (auto i1 = pos(first_types, types[l]), i2 = pos(first_types, types[r]); i1 != i2) return i1 < i2;
                    return l < r;
                });
            if (group_name == "by_bundle" || group_name == "by_vendor" || group_name == "by_type" || group_name.empty()) {
                const auto by = group_name == "by_bundle" ? bundle_names : group_name == "by_vendor" ? vendors
                              : group_name == "by_type" ? types : aliases;
                std::sort(list.begin(), list.end(), [&by](const std::string &l, const std::string &r) {
                    auto key = [&](const std::string &item) {
                        std::string s = by.count(item) ? by.at(item) : "";
                        std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) { return std::tolower(c); });
                        return std::make_pair(!s.empty(), s);
                    };
                    auto [lv, ll] = key(l);
                    auto [rv, rl] = key(r);
                    return lv != rv ? lv > rv : ll != rl ? ll < rl : l < r;
                });
            }
            const bool unsupported = group == "Unsupported presets";
            for (const std::string &n : list) {
                auto or_unspecified = [](const std::string &s) { return s.empty() ? translate("Unspecified") : s; };
                std::string sub = group_name == "by_bundle" ? or_unspecified(bundle_names[n])
                                : group_name == "by_type"   ? or_unspecified(types[n])
                                : group_name == "by_vendor" ? or_unspecified(vendors[n])
                                : by_group                  ? group_name
                                                            : vendors[n];
                json item = {{"name", n}, {"label", aliases[n]}, {"submenu", sub}, {"disabled", unsupported},
                             {"printer_models", !unsupported && type == Preset::TYPE_PRINTER && group == "System presets"},
                             {"tooltip", descriptions[n]}, {"selected", n == selected}};
                if (group_name == "by_bundle") item["bundle_id"] = bundle_ids[n];
                g["items"].push_back(std::move(item));
            }
        } else
            for (const std::string &n : list)
                g["items"].push_back({{"name", n}, {"label", aliases[n]}, {"submenu", ""}, {"disabled", false},
                                      {"printer_models", group == "System presets"}, {"tooltip", descriptions[n]},
                                      {"selected", n == selected}});
        out["groups"].push_back(std::move(g));
    };
    add(project_embedded, sel_user, "Project-inside presets", translate("Project") + " ");
    const std::string grouping = core.app_config->get("group_filament_presets");
    const std::string by       = grouping == "0" ? translate("Custom") + " " : grouping == "2" ? "by_type" : grouping == "3" ? "by_vendor" : "";
    add(nonsys, sel_user, "User presets", type == Preset::TYPE_FILAMENT ? by : "");
    add(bundle_presets, sel_bundle, "Bundle presets", type == Preset::TYPE_FILAMENT || type == Preset::TYPE_PRINTER ? "by_bundle" : "");
    add(system_presets, sel_system, "System presets", translate("System"));
    if (core.app_config->get_bool("show_unsupported_presets"))
        add(uncompatible, {}, "Unsupported presets", translate("Unsupported") + " ");
    out["tooltip"]  = tooltip;
    out["selected"] = !sel_user.empty() ? sel_user : !sel_bundle.empty() ? sel_bundle : sel_system;
    return out;
}

json filaments_state();                 // Filaments.cpp
bool ensure_belt_purge_tower();         // BeltPurge.cpp
void plates_filament_count(int count);
void filaments_auto_flush(int idx);
void filaments_auto_flush_extruder(int extruder_id);   // Filaments.cpp: auto_calc_flushing_volumes(-1, extruder_id)
int  filaments_editing_slot();   // Filaments.cpp: Sidebar::p->editing_filament (the slot the Filament tab edits)
void filaments_refresh_mixed();

// What the plater sidebar shows: the selected printer / process and one filament per extruder slot.
// round 5 (item B): the desktop sidebar's plate type picker (Sidebar combo_printer_bed, Plater::priv::on_select_bed_type).
// The types the printer supports, filtered by its model's not_support_bed_types as the plate settings dialog does.
static std::vector<int> supported_bed_types()
{
    PresetBundle &b = *Core::get().preset_bundle;
    const ConfigOptionDef *def = print_config_def.get("curr_bed_type");
    const VendorProfile::PrinterModel *pm = PresetUtils::system_printer_model(b.printers.get_selected_preset());
    if (!pm)
        if (const Preset *parent = b.printers.get_selected_preset_parent()) pm = PresetUtils::system_printer_model(*parent);
    std::vector<int> out;
    for (int t = int(btDefault) + 1; t < int(btCount) && size_t(t) <= def->enum_labels.size(); ++t) {
        const std::string &label = def->enum_labels[size_t(t) - 1];
        if (pm && std::find(pm->not_support_bed_types.begin(), pm->not_support_bed_types.end(), label) != pm->not_support_bed_types.end())
            continue;
        out.push_back(t);
    }
    return out;
}

static int current_bed_type()
{
    const auto &proj = Core::get().preset_bundle->project_config;
    return proj.has("curr_bed_type") ? int(proj.opt_enum<BedType>("curr_bed_type")) : int(btDefault);
}

static void add_bed_types(json &printer)
{
    PresetBundle &b = *Core::get().preset_bundle;
    const ConfigOptionDef *def = print_config_def.get("curr_bed_type");
    const int cur = current_bed_type();
    json types = json::array();
    for (int t : supported_bed_types())
        types.push_back({{"name", def->enum_values[size_t(t) - 1]}, {"label", translate(def->enum_labels[size_t(t) - 1])}, {"selected", t == cur}});
    printer["bed_type"] = cur > int(btDefault) && size_t(cur) <= def->enum_values.size() ? def->enum_values[size_t(cur) - 1] : std::string();
    printer["bed_types"] = types;
    const auto &pc = b.printers.get_edited_preset().config;
    printer["bed_type_enabled"] = b.is_bbl_vendor() || (pc.has("support_multi_bed_types") && pc.opt_bool("support_multi_bed_types"));
}

// Plater.cpp get_diameter_string: "0.4", "0.25", "1.0"
static std::string diameter_string(float diameter)
{
    std::ostringstream stream;
    stream << std::fixed << std::setprecision(2) << diameter;
    std::string s = stream.str();
    if (s.find('.') != std::string::npos) {
        s.erase(s.find_last_not_of('0') + 1);
        if (s.back() == '.') s += '0';
    }
    return s;
}

// T19 (prepare.sidebar.nozzle): Sidebar::update_presets(TYPE_PRINTER)'s nozzle part (Plater.cpp 2.5.1). The "Variant" box
// (combo_nozzle_dia) lists the variants of the printer's model (PresetCollection::diameters_of_selected_printer, padded as
// update_extruder_diameter pads that same list) and selects the preset's printer_variant, else the first extruder's
// diameter; the nozzle type label under it reads full_config's nozzle_type[0]. A Bambu dual-extruder printer
// (extruder_variant_list of 2) hides the box and shows its left / right cards instead (Sidebar::priv::layout_printer):
// each with its title (DevPrinterConfigUtil::get_toolhead_display_name: UI left = DEPUTY_EXTRUDER_ID, right = MAIN),
// diameter combo, Flow combo (update_extruder_variant) and AMS counts (AMSCountPopupWindow::UpdateAMSCount). Any other
// printer has the single "Nozzle" card under the box, shown with flow variants or a multi-extruder printer's mixed
// diameters, one row per tool ("T1".. when more than one) with its diameter and Flow combo.
static json nozzle_state()
{
    nozzle_stats_preset_loaded();   // TabPrinter::update: the first state after startup sees seeded counts
    Core         &core = Core::get();
    PresetBundle &b    = *core.preset_bundle;
    const Preset &pp   = b.printers.get_edited_preset();
    const auto   *nd   = pp.config.option<ConfigOptionFloats>("nozzle_diameter");
    const auto   *ev   = pp.config.option<ConfigOptionStrings>("extruder_variant_list");
    const bool    bbl  = b.is_bbl_vendor();
    const bool    dual = bbl && ev && ev->values.size() == 2;
    int extruder_count = 0;
    const bool has_flow_variant = pp.config.support_different_extruders(extruder_count);   // PresetBundle::support_different_extruders
    const bool multi_rows = !bbl && extruder_count > 1;   // ORCA: one nozzle row per tool on a non-Bambu multi-extruder printer
    std::vector<std::string> diameters = b.printers.diameters_of_selected_printer();
    const std::string variant = pp.config.opt_string("printer_variant");
    // update_extruder_diameter(extruder_index, card)
    auto card = [&](int idx) {
        json c = {{"choices", json::array()}, {"selected", -1}, {"diameter", ""}};
        if (!nd || idx >= int(nd->values.size())) return c;
        const std::string dia = diameter_string(float(nd->values[idx]));
        // named variants ("0.4 High Flow") share a diameter: kept unless the diameter was customised
        const bool keep_variant = variant.substr(0, variant.find_first_not_of("0123456789.")) == dia &&
                                  std::find(diameters.begin(), diameters.end(), variant) != diameters.end();
        const std::string selected_variant = keep_variant ? variant : dia;
        if (!diameters.empty() && diameters[0].empty() && !dia.empty()) diameters[0] = dia;   // a preset with no variant
        if (std::find(diameters.begin(), diameters.end(), dia) == diameters.end() && !dia.empty()) diameters.push_back(dia);
        int select = -1;
        for (size_t i = 0; i < diameters.size(); ++i) {
            if (diameters[i] == selected_variant) select = int(i);
            c["choices"].push_back(diameters[i]);
        }
        c["selected"] = select;
        c["diameter"] = dia;
        return c;
    };
    // update_extruder_variant(extruder, row, index): the Flow combo lists the volume types the extruder's variant names
    // ("<extruder type> <volume>"), Hybrid on a multi-nozzle extruder; E3D only at 0.4 / 0.6, High Flow not at 0.2 nor on
    // an X1E. It selects the project's nozzle_volume_type[index], else the last; shown with flow variants. `value` is the
    // enum value presets.nozzle_flow takes.
    const ConfigOptionDef *extruders_def = pp.config.def()->get("extruder_type");
    const auto            *extruders     = pp.config.option<ConfigOptionEnumsGeneric>("extruder_type");
    const ConfigOptionDef *volumes_def   = b.project_config.def()->get("nozzle_volume_type");
    const auto            *volumes       = b.project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type");
    const auto            *max_nozzles   = pp.config.option<ConfigOptionIntsNullable>("extruder_max_nozzle_count");
    const std::string      printer_model = pp.config.opt_string("printer_model");
    auto flow = [&](int index) {
        json f = {{"shown", false}, {"choices", json::array()}, {"selected", -1}};
        if (!ev || !extruders || !volumes || !extruders_def || !volumes_def || index >= int(ev->values.size()) ||
            index >= int(extruders->values.size()) || index >= int(volumes->values.size()))
            return f;
        const std::string type = extruders_def->enum_labels[size_t(extruders->values[size_t(index)])];
        const int max_nozzle = max_nozzles && !max_nozzles->values.empty() ? max_nozzles->get_at(size_t(index)) : 1;
        int select = -1;
        for (size_t i = 0; i < volumes_def->enum_labels.size(); ++i) {
            const auto cur = NozzleVolumeType(volumes_def->enum_keys_map->at(volumes_def->enum_values[i]));
            if (boost::algorithm::contains(ev->values[size_t(index)], type + " " + volumes_def->enum_labels[i]) ||
                (max_nozzle > 1 && max_nozzle != ConfigOptionIntsNullable::nil_value() && cur == nvtHybrid)) {
                if (cur == nvtE3DHighFlow && variant != "0.4" && variant != "0.6") continue;
                if (cur == nvtHighFlow && (variant == "0.2" || printer_model == "Bambu Lab X1E")) continue;   // is_skip_high_flow_printer
                if (volumes->values[size_t(index)] == int(cur)) select = int(f["choices"].size());
                f["choices"].push_back({{"label", translate(volumes_def->enum_labels[i])}, {"value", volumes_def->enum_values[i]}});
            }
        }
        if (select == -1) select = int(f["choices"].size()) - 1;
        f["selected"] = select;
        f["shown"]    = has_flow_variant && !f["choices"].empty();
        return f;
    };
    json out = {{"shown", !dual}, {"title", _u8L("Variant")}, {"choices", json::array()}, {"selected", -1}, {"value", ""},
                {"type", "-"}, {"dual", nullptr}, {"card", nullptr}, {"extruders", json::array()}};
    if (nd)
        for (double v : nd->values) out["extruders"].push_back(diameter_string(float(v)));
    if (dual) {
        // AMSCountPopupWindow::UpdateAMSCount: a missing count reads 0; the popup's spins stop at 4 AMS(4 slots) and 8 AMS(1 slot)
        // over both nozzles; no AMS at all shows "Not installed"
        auto &ams_counts = b.extruder_ams_counts;
        ams_counts.resize(2);
        for (auto &m : ams_counts) { m.emplace(4, 0); m.emplace(1, 0); }
        const std::string printer_type = b.printers.get_edited_preset().get_printer_type(&b);   // Preset::get_printer_type is not const
        auto side = [&](int idx, int toolhead) {
            json c = card(idx);
            c["extruder"] = idx;
            c["title"]    = translate(DevPrinterConfigUtil::get_toolhead_display_name(printer_type, toolhead, ToolHeadComponent::Nozzle,
                                                                                    ToolHeadNameCase::TitleCase));
            c["flow"]     = flow(idx);
            auto &m = ams_counts[size_t(idx)], &o = ams_counts[size_t(1 - idx)];
            c["ams"] = {{"n4", m[4]}, {"n1", m[1]}, {"max4", 4 - o[4]}, {"max1", 8 - o[1]}, {"not_installed", m[4] == 0 && m[1] == 0}};
            return c;
        };
        json left = side(0, DEPUTY_EXTRUDER_ID), right = side(1, MAIN_EXTRUDER_ID);
        // Sidebar::set_extruder_nozzle_count(0 left, 1 right) + enable_nozzle_count_edit
        left["nozzle_count"]  = nozzle_count_badge(0, true);
        right["nozzle_count"] = nozzle_count_badge(1, true);
        out["dual"] = {{"left", left}, {"right", right}};
        return out;
    }
    const json single = card(0);
    if (multi_rows) { card(0); card(1); }   // the hidden left / right cards still pad the list
    // layout_printer: the single card lists the nozzles when there are flow variants to choose or extruders of different
    // diameters (SetNozzleRowCount, SetRowDiameters); otherwise the box says it all
    const bool mixed_diameters = nd && std::any_of(nd->values.begin(), nd->values.end(), [nd](double v) {
                                     return diameter_string(float(v)) != diameter_string(float(nd->values.front()));
                                 });
    const size_t row_count = std::min(multi_rows ? size_t(extruder_count) : size_t(1), size_t(MAXIMUM_EXTRUDER_NUMBER));
    json rows = json::array();
    for (size_t row = 0; row < row_count; ++row)
        rows.push_back({{"prefix", row_count > 1 ? "T" + std::to_string(row + 1) : std::string()},
                        {"diameter", nd && row < nd->values.size() ? diameter_string(float(nd->values[row])) : std::string()},
                        {"flow", flow(int(row))}});
    out["card"] = {{"shown", has_flow_variant || (multi_rows && mixed_diameters)}, {"title", _u8L("Nozzle")}, {"rows", rows},
                   {"nozzle_count", nozzle_count_badge(0, false)}};   // set_extruder_nozzle_count(0): no edit icon
    int select = -1;
    for (size_t i = 0; i < diameters.size(); ++i) {
        out["choices"].push_back(diameters[i]);
        if (diameters[i] == variant && select < 0) select = int(i);   // FindString: a mixed machine reads "0.4+0.6"
    }
    if (select < 0) select = single["selected"].get<int>();
    out["selected"] = select;
    out["value"] = select >= 0 && size_t(select) < diameters.size() ? diameters[size_t(select)] : std::string();
    if (const auto *t = core.full_config().option<ConfigOptionEnumsGenericNullable>("nozzle_type"); t && t->size() > 0) {
        const NozzleType nt = NozzleType(t->values[0]);
        out["type"] = nt == ntHardenedSteel ? _u8L("Hardened Steel") : nt == ntStainlessSteel ? _u8L("Stainless Steel") :
                      nt == ntTungstenCarbide ? _u8L("Tungsten Carbide") : nt == ntBrass ? _u8L("Brass") : std::string("-");
    }
    return out;
}

json filament_sync_badge(size_t slot);   // FilamentSync.cpp
bool filament_sync_available();
void filament_sync_clear_badge(int slot);

static json filament_color_value(size_t slot);

json presets_state()
{
    Core         &core = Core::get();
    PresetBundle &b    = *core.preset_bundle;
    json filaments = json::array();
    const auto *colors = core.full_config().option<ConfigOptionStrings>("filament_colour");
    for (size_t i = 0; i < b.filament_presets.size(); ++i) {
        const Preset *p = b.filaments.find_preset(b.filament_presets[i], false, true);
        const auto *mixed = b.project_config.option<ConfigOptionBools>("filament_is_mixed");
        filaments.push_back({{"mixed", mixed && i < mixed->values.size() && mixed->values[i]},
                             {"name", b.filament_presets[i]},
                             {"label", p ? p->label(false) : b.filament_presets[i]},
                             {"color", colors && i < colors->values.size() ? colors->values[i] : "#FFFFFF"},
                             {"type", p && p->config.has("filament_type") ? p->config.opt_string("filament_type", 0u) : ""},
                             {"compatible", p ? p->is_compatible : false},
                             {"synced", filament_sync_badge(i)}});   // the tooltip of the "read from the printer" badge
        if (const json c = filament_color_value(i); c["colors"].size() > 1) {   // the swatch of a multi-colour filament
            filaments.back()["colors"]   = c["colors"];
            filaments.back()["gradient"] = c["gradient"];
        }
    }
    auto sel = [&](PresetCollection &c) {
        json j = preset_json(c, c.get_edited_preset());
        j["dirty"] = c.current_is_dirty();
        return j;
    };
    // Sidebar printer card: the model's cover picture and its variants (the nozzle diameters of the same model)
    json printer = sel(b.printers);
    const Preset &pp = b.printers.get_edited_preset();
    std::string model = pp.config.opt_string("printer_model"), variant = pp.config.opt_string("printer_variant");
    json variants = json::array();
    if (const VendorProfile *vp = b.printers.get_preset_with_vendor_profile(pp).vendor) {
        fs::path cover = fs::path(resources_dir()) / "profiles" / vp->id / (model + "_cover.png");
        if (!fs::exists(cover)) cover = fs::path(resources_dir()) / "web/image/printer" / (model + "_cover.png");
        if (fs::exists(cover)) printer["cover"] = cover.string();
    }
    for (const Preset &p : b.printers.get_presets())
        if (p.is_visible && p.config.opt_string("printer_model") == model && !model.empty())
            variants.push_back({{"name", p.name}, {"variant", p.config.opt_string("printer_variant")}, {"selected", p.name == pp.name}});
    printer["model"] = model;
    printer["variant"] = variant;
    printer["variants"] = variants;
    add_bed_types(printer);
    const auto *nd = pp.config.option<ConfigOptionFloats>("nozzle_diameter");
    printer["nozzle_diameter"] = nd && !nd->values.empty() ? nd->values[0] : 0.4;
    printer["nozzle"] = nozzle_state();
    return {{"printer", printer},
            {"print", sel(b.prints)},
            {"filament", sel(b.filaments)},
            {"filaments", filaments},
            {"filament_sync", filament_sync_available()},
            {"filament_area", filaments_state()},
            {"technology", b.printers.get_edited_preset().printer_technology() == ptSLA ? "SLA" : "FFF"},
            {"extruders", b.printers.get_edited_preset().config.option<ConfigOptionFloats>("nozzle_diameter")->size()},
            {"bbl", b.is_bbl_vendor()}};
}

// GUI_App::load_current_presets + Plater::on_config_change: everything that follows a preset change.
// round 5b: a setting change leaves no plate sliced (the desktop's print is invalidated and its preview drops the
// result); a project event says so. Round 5a kept "sliced", so after Skirt loops 0 -> 3 the old slice looked current.
void invalidate_plate_slices()
{
    if (Plater::get().invalidate_slices()) Host::event("project", Plater::get().state());   // plates[].sliced changed
}

// TabPrinter::m_base_preset_name: the system printer the selected one derives from (itself when none); a flow pick is
// remembered under it (AppConfig::save_nozzle_volume_types_to_config)
static std::string g_base_printer_name;
static std::string base_printer_name()
{
    PresetBundle &b    = *Core::get().preset_bundle;
    const Preset &cur  = b.printers.get_selected_preset();
    const Preset *base = b.printers.get_preset_base(cur);
    return (base ? base : &cur)->name;
}

// the printer tab's first load: the base printer it starts on (before a project load replaces the printer)
void remember_printer_base()
{
    if (g_base_printer_name.empty()) g_base_printer_name = base_printer_name();
}

// TabPrinter::on_preset_loaded's nozzle part: another base printer takes the flow types remembered for it, else its
// default_nozzle_volume_type, and drops the previous printer's Filament Track Switch flags. Also run after a project
// load (GUI_App::load_current_presets): a 3MF on the same base printer keeps its own flow types.
void printer_preset_loaded()
{
    Core         &core      = Core::get();
    PresetBundle &b         = *core.preset_bundle;
    const std::string base_name = base_printer_name();
    if (base_name == g_base_printer_name) return;
    g_base_printer_name = base_name;
    auto *volumes = b.project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type");
    if (volumes == nullptr) return;
    bool use_default = true;
    const std::string prev = core.app_config->get_nozzle_volume_types_from_config(base_name);
    if (!prev.empty() && volumes->deserialize(prev)) use_default = false;
    if (use_default)
        if (const auto *def = b.printers.get_selected_preset().config.option<ConfigOptionEnumsGeneric>("default_nozzle_volume_type"))
            volumes->values = def->values;
    if (auto *has_switcher = b.project_config.opt<ConfigOptionBool>("has_filament_switcher")) has_switcher->value = false;
    if (auto *dynamic_map = b.project_config.opt<ConfigOptionBool>("enable_filament_dynamic_map")) dynamic_map->value = false;
}

// Tab.cpp add_selected_process_columns_for_new_tools: the process gets the columns of the tools its profile lacks, and so
// do the copies it is compared with, so they do not show as changes
static void add_process_columns_for_tools(PresetBundle &bundle)
{
    PresetCollection         &prints  = bundle.prints;
    const DynamicPrintConfig &printer = bundle.printers.get_edited_preset().config;
    const bool                saved   = !prints.saved_is_dirty();
    add_process_columns_for_new_tools(prints.get_selected_preset().config, printer);
    if (const Preset *parent = prints.get_selected_preset_parent())
        if (Preset *preset = prints.find_preset(parent->name)) add_process_columns_for_new_tools(preset->config, printer);
    if (add_process_columns_for_new_tools(prints.get_edited_preset().config, printer) && saved) prints.update_saved_preset_from_current_preset();
}

void presets_changed(bool invalidates_slice)
{
    Core &core = Core::get();
    add_process_columns_for_tools(*core.preset_bundle);   // Tab::load_current_preset (process), extruders_count_changed
    nozzle_stats_preset_loaded();   // TabPrinter::update re-baselines the counts a preset switch dropped
    core.invalidate_full_config();
    remember_printer_base();

    core.preset_bundle->export_selections(*core.app_config);
    core.app_config->save();
    ensure_belt_purge_tower();   // a belt printer's purge prism follows the printer / filaments
    arrange_settings_check_printer();   // another printer (a project, a new printer): Align to Y axis as update_presets
    settings_variants_presets_changed();   // the loaded tabs' load_current_preset -> update_extruder_variants(-1)
    ++Plater::get().revision;   // the 3D view reloads (filament colours, prime tower)
    Painter::get().filaments_changed();
    Viewport::get().update_view_presets();   // the overhang angle and plate tilt of the view
    Host::event("presets", presets_state());
    if (invalidates_slice) invalidate_plate_slices();
    schedule_auto_reslice_if_needed();
}

// Tab::may_discard_current_dirty_preset: asks the user what to do with unsaved changes (UnsavedChangesDialog).
static json validate_name(const json &a);
static json suggest_name(const json &a);

static void bed_type_for_selected_printer(const std::string &remembered);

// ---- T23: UnsavedChangesDialog's rows as 2.5.1 builds them (UnsavedChangesDialog::update_tree + update_list) ----
// The settings pages' search index (Search::SettingsIndex, filled by OptionsGroup / TabPrinter::build_extruder_pages):
// every option of a tab with its page ("category") and option group, read from settings_layout.json, the pages
// generated from 2.5.1's Tab.cpp. `order` = build_tab_order_map (the tabs in PRESET_TYPE_ORDER: printer, filament, print).
struct IndexEntry
{
    std::string page, group;
    bool        extruder_page = false;   // the printer's Extruder page: registered per extruder as "Extruder N"
    bool        all_indices   = false;   // a machine-limits line (#0 / #1 registered)
};
struct SettingsIndexPort
{
    std::map<Preset::Type, std::map<std::string, IndexEntry>> entries;
    std::map<std::string, int>                                order;
};
static const SettingsIndexPort &settings_index()
{
    static SettingsIndexPort idx;
    static bool              loaded = false;
    if (loaded) return idx;
    loaded = true;
    try {
        std::ifstream f((fs::path(resources_dir()) / "settings_layout.json").string());
        const json    layout = json::parse(f);
        for (const auto &[name, type] : std::vector<std::pair<std::string, Preset::Type>>{
                 {"printer", Preset::TYPE_PRINTER}, {"filament", Preset::TYPE_FILAMENT}, {"print", Preset::TYPE_PRINT}}) {
            if (!layout.contains(name)) continue;
            auto &map = idx.entries[type];
            for (const json &page : layout[name])
                for (const json &group : page.value("groups", json::array()))
                    for (const json &line : group.value("lines", json::array())) {
                        std::vector<std::string> keys;
                        if (line.contains("option")) keys.push_back(line["option"].get<std::string>());
                        if (line.contains("custom") && line["custom"].is_string()) keys.push_back(line["custom"].get<std::string>());
                        for (const json &o : line.value("options", json::array()))
                            if (o.contains("key")) keys.push_back(o["key"].get<std::string>());
                        for (const std::string &k : keys) {
                            if (!print_config_def.get(k) && k != "extruders_count") continue;
                            idx.order.emplace(k, int(idx.order.size()));
                            if (map.count(k)) continue;
                            IndexEntry e{page.value("title", ""), group.value("title", "")};
                            e.extruder_page = line.value("idx", json()).is_string();
                            e.all_indices   = line.value("all_indices", false);
                            map.emplace(k, e);
                        }
                    }
        }
    } catch (const std::exception &ex) {
        BOOST_LOG_TRIVIAL(error) << "settings_layout.json: " << ex.what();
    }
    return idx;
}

// T19 (SettingsVariant.cpp): every option of a tab's pages with its page title and whether it is on the printer's
// Extruder page (the layout's "idx": "extruder_idx" lines), for the extruder variant switch
void settings_tab_keys(Preset::Type type, const std::function<void(const std::string &key, const std::string &page, bool extruder_page)> &fn)
{
    const SettingsIndexPort &idx = settings_index();
    auto t = idx.entries.find(type);
    if (t == idx.entries.end()) return;
    for (const auto &[key, e] : t->second) fn(key, e.page, e.extruder_page);
}

// Tab::translate_category
std::string translate_category(const std::string &title, Preset::Type type)
{
    PresetBundle &b = *Core::get().preset_bundle;
    if (type == Preset::TYPE_PRINTER && title.rfind("Extruder ", 0) == 0) {
        if (b.is_bbl_vendor()) {
            if (title == "Extruder 1") return _u8L("Left Extruder");
            if (title == "Extruder 2") return _u8L("Right Extruder");
        }
        return _u8L("Extruder") + title.substr(8);
    }
    if (type == Preset::TYPE_PRINTER && title == "Extruder" && b.get_printer_extruder_count() > 1) return _u8L("Extruders");
    return translate(title);
}

// T39 (SettingsVariant.cpp, the "Copy parameters" dialog): UnsavedChangesDialog::update_tree(type, config)'s heading of one
// option row: label, category (the page) and group from the settings index; an option the index lacks keeps its
// definition's label and category, else "Others". order = the tab order update_list sorts the rows by.
void settings_option_heading(Preset::Type type, const std::string &key, std::string &label, std::string &category, std::string &group, int &order)
{
    const SettingsIndexPort &idx = settings_index();
    const ConfigOptionDef   *def = print_config_def.get(key);
    const std::string        l   = def ? (def->full_label.empty() ? def->label : def->full_label) : std::string();
    label = l.empty() ? key : translate(l);
    auto o = idx.order.find(key);
    order  = o == idx.order.end() ? INT_MAX : o->second;
    group.clear();
    auto t = idx.entries.find(type);
    if (t != idx.entries.end())
        if (auto it = t->second.find(key); it != t->second.end()) {
            category = translate_category(it->second.page, type);
            group    = translate(it->second.group);
            return;
        }
    category = def && !def->category.empty() ? translate_category(def->category, type) : _u8L("Others");
}

// SettingsIndex::get_option: the indexed option of a dirty key ("key" or "key#n"). Returns false when the key is not on
// a settings page (printer_settings_id, inherits, ...: the dialog skips it). variant_index as upstream: -1 = none.
static bool index_option(const std::string &opt_key, Preset::Type type, std::string &category, std::string &group, int &variant_index)
{
    const SettingsIndexPort &idx = settings_index();
    variant_index      = -1;
    std::string pure   = opt_key;
    if (size_t n = opt_key.find('#'); n != std::string::npos) {
        variant_index = std::atoi(opt_key.c_str() + n + 1);
        pure          = opt_key.substr(0, n);
    }
    auto t = idx.entries.find(type);
    if (t == idx.entries.end()) return false;
    auto it = t->second.find(pure);
    if (it == t->second.end()) return false;
    const IndexEntry &e = it->second;
    group = e.group;
    category = e.page;
    // how the tab appended the option: plain, or with an index (the Extruder page per extruder, machine limits #0/#1,
    // and the print / filament options with variants at index 0)
    const bool has_mode    = type == Preset::TYPE_PRINTER && printer_options_with_variant_2.count(pure) > 0;
    const bool has_variant = (type == Preset::TYPE_PRINT && print_options_with_variant.count(pure) > 0) ||
                             (type == Preset::TYPE_FILAMENT && filament_options_with_variant.count(pure) > 0) ||
                             (type == Preset::TYPE_PRINTER && printer_options_with_variant_1.count(pure) > 0) || has_mode;
    const bool indexed = e.extruder_page || e.all_indices || (has_variant && type != Preset::TYPE_PRINTER);
    const int  extruders = Core::get().preset_bundle->get_printer_extruder_count();
    auto extruder_category = [&](int i) { return extruders > 1 ? "Extruder " + std::to_string(i + 1) : std::string("Extruder"); };
    if (!indexed) {   // the exact key is registered: no variant
        variant_index = -1;
        return true;
    }
    if (variant_index < 0) {   // the base key: the first registered index
        if (e.extruder_page) category = extruder_category(0);
        return true;
    }
    if (!has_variant || has_mode) {
        const int i = has_mode ? variant_index % 2 : variant_index;
        if (e.extruder_page) {
            if (i >= std::max(extruders, 1)) return false;
            category = extruder_category(i);
        } else if (e.all_indices ? i > 1 : i > 0)
            return false;
        if (!has_variant) variant_index = -1;
        return true;
    }
    if (e.extruder_page) category = extruder_category(0);   // the first registered entry
    return true;
}

// UnsavedChangesDialog::update_tree for one preset + update_list's order: every change as the dialog shows it, the old
// and new value formatted by get_string_value (ConfigValueFormatter, compiled unchanged), rows in the settings pages'
// order grouped by category, then option group (first met first).
// T39: the same rows for any two configs (DiffPresetDialog::update_tree compares two saved presets): old = left, new = right.
static json diff_rows(const PresetCollection &presets, const DynamicPrintConfig &old_config, const DynamicPrintConfig &new_config,
                      std::vector<std::string> dirty_options)
{
    PresetBundle             &bundle     = *Core::get().preset_bundle;
    const Preset::Type        type       = presets.type();
    const bool multiple_extruders = bundle.get_printer_extruder_count() > 1;
    struct Row { json j; int order; int extruder_id; };
    std::vector<Row> rows;
    const SettingsIndexPort &idx = settings_index();
    auto order_of = [&](const std::string &k) { auto it = idx.order.find(k.substr(0, k.find('#'))); return it == idx.order.end() ? INT_MAX : it->second; };
    auto value_json = [](const wxString &v) { return std::string(v); };

    dirty_options.erase(std::remove_if(dirty_options.begin(), dirty_options.end(), nozzle_stats_key), dirty_options.end());   // T19: session-only, no row in 2.5.1's dialog (no label)
    // process changes of extruders count
    if (type == Preset::TYPE_PRINTER && presets.get_selected_preset().printer_technology() == ptFFF) {
        const auto *o = old_config.opt<ConfigOptionFloats>("nozzle_diameter"), *n = new_config.opt<ConfigOptionFloats>("nozzle_diameter");
        if (o && n && o->values.size() != n->values.size())
            rows.push_back({{{"key", "extruders_count"}, {"label", _u8L("Extruder count")}, {"category", _u8L("General")},
                             {"group", _u8L("Capabilities")}, {"old", std::to_string(o->values.size())}, {"new", std::to_string(n->values.size())},
                             {"checkbox", false}},
                            order_of("extruders_count"), 0});
    }
    const std::string iot = Preset::get_iot_type_string(type);
    const auto *extruder_variant = dynamic_cast<const ConfigOptionStrings *>(new_config.option(iot + "_extruder_variant"));
    const auto *extruder_id      = dynamic_cast<const ConfigOptionInts *>(new_config.option(iot + "_extruder_id"));
    auto extruder_variant_of = [type](const std::string &pure, int index) {
        return type == Preset::TYPE_PRINTER && printer_options_with_variant_2.count(pure) > 0 ? index / 2 : index;
    };
    std::map<std::string, int>                 dirty_variants_per_option;
    std::map<std::pair<std::string, int>, int> dirty_variants_per_extruder;
    for (const std::string &opt_key : dirty_options) {
        const std::string pure = opt_key.substr(0, opt_key.find('#'));
        ++dirty_variants_per_option[pure];
        const size_t hash = opt_key.find('#');
        const int variant = hash == std::string::npos ? -1 : extruder_variant_of(pure, std::atoi(opt_key.c_str() + hash + 1));
        if (extruder_id && variant >= 0 && variant < int(extruder_id->size())) ++dirty_variants_per_extruder[{pure, extruder_id->values[variant]}];
    }
    for (const std::string &opt_key : dirty_options) {
        std::string page, group;
        int         variant_index = -1;
        if (!index_option(opt_key, type, page, group, variant_index)) continue;
        const std::string       pure = opt_key.substr(0, opt_key.find('#'));
        const ConfigOptionDef  *def  = print_config_def.get(pure);
        if (!def) continue;
        std::string category = translate_category(page, type);
        const std::string label = translate(def->full_label.empty() ? def->label : def->full_label);
        // a multi-extruder printer registers its per-extruder options under "Extruder N"
        const bool on_extruder_page = page.rfind("Extruder ", 0) == 0;
        int row_extruder_id = on_extruder_page ? std::atoi(page.c_str() + 9) : 0;
        if (variant_index >= 0) variant_index = extruder_variant_of(pure, variant_index);
        if (variant_index >= 0 && extruder_variant && variant_index < int(extruder_variant->size())) {
            if (on_extruder_page) category = _u8L("Extruder");
            const bool  ambiguous     = dirty_variants_per_option[pure] > 1;
            std::string variant_label = extruder_variant->values[variant_index];
            const bool  named_extruder = multiple_extruders && extruder_id && variant_index < int(extruder_id->size()) && extruder_id->values[variant_index] > 0;
            if (named_extruder) {
                const int         id   = extruder_id->values[variant_index];
                const std::string name = translate_category("Extruder " + std::to_string(id), Preset::TYPE_PRINTER);
                variant_label = dirty_variants_per_extruder[{pure, id}] > 1 ? name + " (" + variant_label + ")" : name;
                if (on_extruder_page) row_extruder_id = id;
            }
            if (on_extruder_page && named_extruder) category = variant_label;
            else if (ambiguous) category = variant_label + ": " + category;
        }
        json j = {{"key", opt_key}, {"label", label}, {"category", category}, {"group", translate(group)},
                  {"old", value_json(GUI::get_string_value(opt_key, old_config))}, {"new", value_json(GUI::get_string_value(opt_key, new_config))}};
        // value_clips: a value with line breaks gets the compare button (the app also checks the column width)
        if (j["old"].get<std::string>().find('\n') != std::string::npos || j["new"].get<std::string>().find('\n') != std::string::npos) j["multiline"] = true;
        if (row_extruder_id > 0) j["extruder"] = row_extruder_id;
        if (def->gui_type == ConfigOptionDef::GUIType::color) j["color"] = true;
        rows.push_back({std::move(j), order_of(opt_key), row_extruder_id});
    }
    // update_list: the tab order, each type's extruder block anchored at its first slot
    int anchor = INT_MAX;
    for (const Row &r : rows) if (r.extruder_id > 0) anchor = std::min(anchor, r.order);
    std::stable_sort(rows.begin(), rows.end(), [anchor](const Row &a, const Row &b) {
        const int sa = a.extruder_id > 0 ? anchor : a.order, sb = b.extruder_id > 0 ? anchor : b.order;
        if (sa != sb) return sa < sb;
        if (a.extruder_id != b.extruder_id) return a.extruder_id < b.extruder_id;
        return a.order < b.order;
    });
    // grouped by category, then group, in first-encounter order (sections and groups never repeat)
    std::vector<std::string>                                    section_order;
    std::map<std::string, std::vector<std::string>>             groups_of;
    std::map<std::pair<std::string, std::string>, json>         rows_of;
    for (const Row &r : rows) {
        const std::string c = r.j["category"], g = r.j["group"];
        if (!groups_of.count(c)) section_order.push_back(c);
        auto &gs = groups_of[c];
        if (std::find(gs.begin(), gs.end(), g) == gs.end()) gs.push_back(g);
        rows_of[{c, g}].push_back(r.j);
    }
    json out = json::array();
    for (const std::string &c : section_order)
        for (const std::string &g : groups_of[c])
            for (const json &r : rows_of[{c, g}]) out.push_back(r);
    return out;
}

static json unsaved_rows(const PresetCollection &presets)
{
    return diff_rows(presets, presets.get_selected_preset().config, presets.get_edited_preset().config, presets.current_dirty_options(true));
}

// T39: 2.5.1 DiffPresetDialog::update_tree for one preset type (ParamsPanel's "Compare presets"): the options that differ
// between two presets, as rows like the unsaved-changes dialog's (old = left, new = right), its title and its notes.
static json compare_presets(const json &a)
{
    const Preset::Type      type    = preset_type(str_arg(a, "type"));
    const PresetCollection &presets = collection(type);
    const Preset *left  = presets.find_preset(str_arg(a, "left"));
    const Preset *right = presets.find_preset(str_arg(a, "right"));
    json out = {{"rows", json::array()}, {"equal", false}, {"info", ""}, {"title", ""},
                {"settings", _u8L("Settings")}, {"left_title", _u8L("Left Preset Value")}, {"right_title", _u8L("Right Preset Value")}};
    if (!left || !right) { out["info"] = _u8L("One of the presets does not exist"); return out; }
    if (left->printer_technology() != right->printer_technology()) { out["info"] = _u8L("Compared presets has different printer technology"); return out; }
    const bool deep = type == Preset::TYPE_PRINTER || type == Preset::TYPE_FILAMENT;
    const auto *lc = left->config.opt<ConfigOptionStrings>("extruder_colour"), *rc = right->config.opt<ConfigOptionStrings>("extruder_colour");
    const bool swap = type == Preset::TYPE_PRINTER && left->printer_technology() == ptFFF && lc && rc && lc->values.size() < rc->values.size();
    std::vector<std::string> dirty = swap ? PresetCollection::dirty_options(right, left, deep) : PresetCollection::dirty_options(left, right, deep);
    out["equal"] = dirty.empty();
    if (dirty.empty()) return out;
    out["title"] = Slic3r::format(_u8L("\"%1%\" vs \"%2%\""), left->name, right->name);
    out["rows"]  = diff_rows(presets, left->config, right->config, std::move(dirty));
    return out;
}

// the rows' keys that carry a check box (DiffViewCtrl's options: extruders_count has none)
static std::vector<std::string> row_keys(const json &rows)
{
    std::vector<std::string> keys;
    for (const json &r : rows)
        if (r.value("checkbox", true)) keys.push_back(r["key"].get<std::string>());
    return keys;
}

// UnsavedChangesDialog's header line (update) and column titles (build)
static json unsaved_strings()
{
    return {{"settings", _u8L("Settings")}, {"old_value", _u8L("Old Value")}, {"new_value", _u8L("New Value")},
            {"remember", _u8L("Remember my choice.")}, {"transfer", _u8L("Transfer")}, {"discard", _u8L("Discard")},
            {"save", _u8L("Save")}, {"dont_save", _u8L("Don't save")}, {"compare", _u8L("Compare the full values")}};
}

// Tab::m_options_list (Tab / TabFilament / TabPrinter::init_options_list): does the tab list `base` under its own name?
// A vector option edited per extruder is listed as "base#0", a filament option with variants likewise.
static bool options_list_has_plain_key(const PresetCollection &presets, const std::string &base)
{
    const DynamicPrintConfig &config = presets.get_edited_preset().config;
    if (presets.type() == Preset::TYPE_PRINTER && base == "extruders_count") return true;
    if (!config.has(base)) return false;
    if (presets.type() == Preset::TYPE_FILAMENT) return filament_options_with_variant.count(base) == 0;
    const ConfigOption *opt = config.option(base);
    return opt == nullptr || !opt->is_vector() || is_edited_as_whole_list(config.def(), base);
}

// Returns false when cancelled. no_transfer_variant (Tab::select_preset of a printer whose extruder variants differ):
// transferred options that belong to an extruder variant are dropped, with 2.5.1's message.
static bool may_discard_current_dirty_preset(PresetCollection &presets, const std::string &new_name, bool no_transfer,
                                             bool no_transfer_variant = false)
{
    // T23: the rows as 2.5.1 shows them; options on no settings page are not listed, so neither ticked nor unticked
    const Preset &edited = presets.get_edited_preset();
    json options = unsaved_rows(presets);
    const std::vector<std::string> dirty = row_keys(options);
    // UnsavedChangesDialog::save: a system, default or external preset can't be overwritten, so Save asks for a new name
    // first (SavePresetDialog, which proposes one); round 5b: the question says so and carries the proposal
    const bool needs_name = !edited.can_overwrite();
    const std::string suggested = needs_name ? suggest_name({{"type", type_name(presets.type())}}).get<std::string>() : edited.name;
    // UnsavedChangesDialog::update: the action line
    std::string message = Slic3r::format(_u8L("You have changed some settings of preset \"%1%\"."), edited.name);
    message += no_transfer ? _u8L("\nYou can save or discard the preset values you have modified.")
                           : _u8L("\nYou can save or discard the preset values you have modified, or choose to transfer the values you have modified to the new preset.");
    json ans = Host::ask({{"kind", "unsaved_changes"},
                          {"type", type_name(presets.type())},
                          {"preset", edited.name},
                          {"new_preset", new_name},
                          {"title", _u8L("Transfer or discard changes")},
                          {"message", message},
                          {"strings", unsaved_strings()},
                          {"options", options},
                          {"can_transfer", !no_transfer},
                          {"can_save", !edited.is_default},
                          {"needs_name", needs_name},
                          {"suggested_name", suggested}});
    const std::string action = ans.value("action", "cancel");
    if (action == "cancel")
        return false;
    std::vector<std::string> selected;
    for (auto &k : ans.value("selected", json::array())) selected.push_back(k.get<std::string>());
    if (!ans.contains("selected")) selected = dirty;
    if (action == "save") {
        // SavePresetDialog only saves under a name it accepts. A name it would refuse (above all a system preset's own
        // name: upstream save_current_preset then returns without saving) cancels the switch, so the edits stay, and a
        // toast gives the dialog's reason. Round 5a went on and discarded them with no message.
        std::string name = ans.value("name", std::string());
        if (name.empty() && !needs_name) name = edited.name;
        const json check = validate_name({{"type", type_name(presets.type())}, {"name", name}});
        if (check.value("level", "") == "error") {
            Host::event("toast", {{"text", check.value("info", std::string())}, {"kind", "error"}});
            return false;
        }
        ans["name"] = name;
        std::vector<std::string> unselected;
        for (auto &k : dirty) if (std::find(selected.begin(), selected.end(), k) == selected.end()) unselected.push_back(k);
        Core::get().preset_bundle->save_changes_for_preset(str_arg(ans, "name"), presets.type(), unselected, ans.value("to_project", false));
    } else if (action == "transfer") {
        if (!no_transfer && no_transfer_variant) {
            bool has_variants = false;
            for (std::string &opt : selected)
                if (size_t n = opt.find('#'); n != std::string::npos && !options_list_has_plain_key(presets, opt.substr(0, n))) {
                    has_variants = true;
                    opt.clear();
                }
            if (has_variants) {
                Host::ask({{"kind", "message"},
                           {"message", _u8L("Switching to a printer with different extruder types or numbers will discard or reset changes to extruder or multi-nozzle-related parameters.")},
                           {"caption", _u8L("Use Modified Value")},
                           {"icon", "warning"},
                           {"buttons", json::array({{{"id", 5100 /* wxID_OK */}, {"label", _u8L("OK")}}})}});
                selected.erase(std::remove(selected.begin(), selected.end(), std::string()), selected.end());
            }
        }
        // Tab::cache_config_diff
        auto &c = g_cache[presets.type()];
        c.first.apply_only(edited.config, selected);
        c.second = selected;
    }
    return true;
}

// Tab::apply_config_from_cache
static void apply_config_from_cache(PresetCollection &presets)
{
    auto it = g_cache.find(presets.type());
    if (it == g_cache.end() || it->second.second.empty()) return;
    presets.get_edited_preset().config.apply_only(it->second.first, it->second.second);
    presets.get_edited_preset().set_dirty(presets.get_selected_preset().config.diff(presets.get_edited_preset().config).size() > 0);
    g_cache.erase(it);
}

// Tab::select_preset (without the SLA paths and the cloud sync)
static json select_preset(const json &a)
{
    Core             &core   = Core::get();
    PresetBundle     &bundle = *core.preset_bundle;
    Preset::Type      type   = preset_type(str_arg(a, "type"));
    PresetCollection &presets = collection(type);
    std::string       preset_name = str_arg(a, "name");
    const bool        delete_current = a.value("delete_current", false);
    const bool        force_select   = a.value("force", false);
    // the new printer's remembered plate type, read before anything changes: update_selections and the flush update
    // below save the selections (export_selections), which would first copy the old printer's type over it
    const std::string remembered_bed_type =
        type == Preset::TYPE_PRINTER ? core.app_config->get_printer_setting(preset_name, "curr_bed_type") : std::string();

    // the plater's filament combo of slot N (PlaterPresetComboBox::on_select): only that slot changes
    if (type == Preset::TYPE_FILAMENT && a.contains("slot")) {
        size_t slot = a["slot"].get<size_t>();
        if (slot >= bundle.filament_presets.size()) throw CommandError("bad filament slot");
        bundle.set_filament_preset(slot, preset_name);
        filament_sync_clear_badge(int(slot));   // on_select_preset: picked by hand, no longer the printer's filament
        if (slot == 0 || presets.get_edited_preset().name != preset_name) {
            // the Filament tab shows the first filament (Sidebar::on_select_preset -> select_preset of the tab)
            if (!presets.current_is_dirty() || may_discard_current_dirty_preset(presets, preset_name, true)) {
                if (presets.current_is_dirty()) presets.discard_current_changes();
                presets.select_preset_by_name(preset_name, true);
            }
        }
        bundle.update_compatible(PresetSelectCompatibleType::Never);
        // Plater::priv::on_select_preset: with "all", the slot's flushing volumes (whether or not it changed to / from a
        // support filament, which upstream checks first under the same setting)
        if (core.app_config->get("auto_calculate_flush") == "all") filaments_auto_flush(int(slot));
        presets_changed();
        return presets_state();
    }

    if (preset_name.empty() && delete_current) {
        const std::deque<Preset> &list = presets.get_presets();
        size_t idx_current = presets.get_idx_selected();
        preset_name = list[idx_current].inherits();
        if (preset_name.empty()) {
            size_t idx_new = idx_current + 1;
            if (idx_new < list.size())
                for (; idx_new < list.size() && !list[idx_new].is_visible; ++idx_new);
            if (idx_new == list.size())
                for (idx_new = idx_current - 1; idx_new > 0 && !list[idx_new].is_visible; --idx_new);
            preset_name = list[idx_new].name;
        }
    }

    bool current_dirty = !delete_current && presets.current_is_dirty();
    bool print_tab     = type == Preset::TYPE_PRINT;
    bool printer_tab   = type == Preset::TYPE_PRINTER;
    bool canceled      = false;
    bool no_transfer   = printer_tab;
    bool technology_changed = false;
    const std::string old_printer = bundle.printers.get_edited_preset().name;

    if (type == Preset::TYPE_FILAMENT) {
        if (Preset *to = presets.find_preset(preset_name, false, true)) {
            auto *cur_t = presets.get_edited_preset().config.option<ConfigOptionStrings>("filament_type");
            auto *to_t  = to->config.option<ConfigOptionStrings>("filament_type");
            if ((cur_t && !cur_t->values.empty() ? cur_t->values[0] : "") != (to_t && !to_t->values.empty() ? to_t->values[0] : ""))
                no_transfer = true;
        }
    }

    if (current_dirty && !may_discard_current_dirty_preset(presets, preset_name, no_transfer) && !force_select)
        canceled = true;
    else if (print_tab) {
        PresetWithVendorProfile printer_profile = bundle.printers.get_edited_preset_with_vendor_profile();
        PresetCollection       &dependent       = bundle.filaments;
        const Preset           *to_select       = presets.find_preset(preset_name, true);
        bool old_preset_dirty      = dependent.current_is_dirty();
        bool new_preset_compatible = is_compatible_with_print(dependent.get_edited_preset_with_vendor_profile(),
                                                              presets.get_preset_with_vendor_profile(*to_select), printer_profile);
        if (!canceled)
            canceled = old_preset_dirty && !may_discard_current_dirty_preset(dependent, preset_name, false) && !new_preset_compatible && !force_select;
        if (!canceled && old_preset_dirty && !new_preset_compatible)
            dependent.discard_current_changes();
    } else if (printer_tab) {
        const Preset &new_printer = *presets.find_preset(preset_name, true);
        const PresetWithVendorProfile new_printer_vp = presets.get_preset_with_vendor_profile(new_printer);
        PrinterTechnology old_tech = presets.get_edited_preset().printer_technology();
        PrinterTechnology new_tech = new_printer.printer_technology();
        // a printer with other extruder variants (printer_extruder_variant) takes no transferred variant options
        const auto *cur_ev = presets.get_edited_preset().config.option<ConfigOptionStrings>("printer_extruder_variant");
        const auto *new_ev = new_printer.config.option<ConfigOptionStrings>("printer_extruder_variant");
        const bool no_transfer_variant = (cur_ev ? cur_ev->values : std::vector<std::string>()) != (new_ev ? new_ev->values : std::vector<std::string>());
        struct PresetUpdate { PresetCollection *presets; bool old_dirty, compatible; };
        std::vector<PresetUpdate> updates;
        for (PresetCollection *pc : {&bundle.prints, &bundle.filaments}) {
            PresetUpdate pu{pc, old_tech == ptFFF && pc->current_is_dirty(),
                            new_tech == ptFFF && is_compatible_with_printer(pc->get_edited_preset_with_vendor_profile(), new_printer_vp)};
            if (!canceled)
                canceled = pu.old_dirty && !may_discard_current_dirty_preset(*pc, preset_name, false, no_transfer_variant) && !pu.compatible && !force_select;
            updates.push_back(pu);
        }
        // only once nothing was cancelled (2.5.1: a second loop)
        if (!canceled)
            for (const PresetUpdate &pu : updates)
                if (pu.old_dirty && !pu.compatible) pu.presets->discard_current_changes();
        if (!canceled)
            technology_changed = old_tech != new_tech;
    }

    if (!canceled && delete_current) {
        // iOS: the cloud delete is queued only once the local file is gone; a file left behind is an io error (the preset
        // would come back on the next launch)
        const Preset &current    = presets.get_selected_preset();
        const std::string setting_id = current.setting_id, file = current.file, deleted_name = current.name;
        try {
            presets.delete_current_preset();
        } catch (const std::exception &ex) {
            canceled = true;
            BOOST_LOG_TRIVIAL(error) << "delete preset: " << ex.what();
        }
        boost::system::error_code ec;
        if (!canceled && !file.empty() && fs::exists(file, ec))
            throw Slic3r::IOError(Slic3r::format(_u8L("The preset \"%1%\" could not be deleted: its file could not be removed."), deleted_name));
        // Tab::delete_preset: a synced preset leaves OrcaCloud too (GUI_App::delete_preset_from_cloud)
        if (!canceled && !setting_id.empty()) cloud_delete_preset(setting_id, file);
    }

    if (!canceled) {
        if (current_dirty)
            presets.discard_current_changes();
        presets.select_preset_by_name(preset_name, false);
        auto update_compatible_type = [delete_current](bool technology_changed, bool on_page, bool show_incompatible) {
            return (delete_current || technology_changed) ? PresetSelectCompatibleType::Always :
                   on_page                                ? PresetSelectCompatibleType::Never :
                   show_incompatible                      ? PresetSelectCompatibleType::OnlyIfWasCompatible : PresetSelectCompatibleType::Always;
        };
        if (current_dirty || delete_current || print_tab || printer_tab)
            bundle.update_compatible(update_compatible_type(technology_changed, print_tab, false),
                                     update_compatible_type(technology_changed, false, false));
        apply_config_from_cache(presets);
        if (printer_tab && core.app_config->get_bool("remember_printer_config"))
            bundle.update_selections(*core.app_config);
            plates_filament_count(int(bundle.filament_presets.size()));
        // Tab::on_presets_changed: the dependent tabs (a print's filament; a printer's print and filament) take the options
        // their "Transfer" cached onto the preset they now show
        if (print_tab) apply_config_from_cache(bundle.filaments);
        if (printer_tab && !technology_changed) {
            apply_config_from_cache(bundle.prints);
            apply_config_from_cache(bundle.filaments);
        }
        // Sidebar::update_presets(TYPE_FILAMENT): the slot the tab was opened for (the slot's edit button / menu Edit, else
        // the printer's: 0) takes the preset; with no slot bound, only a single filament follows (a compatible preset)
        if (type == Preset::TYPE_FILAMENT && !bundle.filament_presets.empty()) {
            const std::string &name    = presets.get_selected_preset_name();
            const int          editing = filaments_editing_slot();
            const size_t       physical = bundle.num_physical_filaments();
            if (editing >= 0 && size_t(editing) < bundle.filament_presets.size()) bundle.set_filament_preset(size_t(editing), name);
            else if (physical == 1)
                if (const Preset *fp = presets.find_preset(name, false); fp && fp->is_compatible) bundle.set_filament_preset(0, name);
        }
        if (printer_tab) printer_preset_loaded();   // Tab::load_current_preset -> TabPrinter::on_preset_loaded
        // Plater::priv::on_select_preset: another printer recalculates every flushing volume with "all"
        if (printer_tab && old_printer != preset_name && core.app_config->get("auto_calculate_flush") == "all") filaments_auto_flush(-1);
        if (printer_tab) bed_type_for_selected_printer(remembered_bed_type);
        // SidebarPrinter::update_sync_status: another printer than the one the filaments were read from
        if (printer_tab && old_printer != preset_name) filament_sync_clear_badge(-1);
        if (printer_tab) arrange_settings_printer_changed();   // Sidebar::update_presets(TYPE_PRINTER)
    }
    presets_changed();
    // Plater::priv::update_objects_position_when_select_preset: re-clamp the prime towers to the new bed
    if (!canceled && printer_tab) set_default_wipe_tower_pos_all();
    // T29 (d) 2.5.1 Plater::priv::on_select_preset (the sidebar printer combo, not the Tab's; Plater.cpp 13113-13131): with
    // Preferences "Show shared profiles notification" the newly selected printer gets a notification with a link to the
    // OrcaCloud page of shared profiles for its base preset (NotificationManager.cpp 2482-2489 push_shared_profiles_notification,
    // replacing the previous one; "Browse shared profiles" opens the page, "Don't show again" sets the option false, 2396)
    if (!canceled && printer_tab && !a.value("tab", false) && core.app_config->get_bool("show_shared_profiles_notification")) {
        const std::string printer_name = bundle.printers.get_selected_preset_base().name;
        Host::event("shared_profiles", {{"text", _u8L("Shared profiles may be available for this printer.")},
                                        {"hypertext", _u8L("Browse shared profiles")}, {"dont_show", _u8L("Don't show again")},
                                        {"url", shared_profiles_url(printer_name)}, {"printer", printer_name}});
    }
    json st = presets_state();
    st["canceled"] = canceled;
    return st;
}

// SavePresetDialog::Item::update: is a name usable for saving the edited preset?
static json validate_name(const json &a)
{
    PresetCollection &presets = collection(preset_type(str_arg(a, "type")));
    const std::string name    = str_arg(a, "name");
    const char *unusable_symbols = "<>[]:/\\|?*\"";
    std::string info, level = "ok";
    for (const char *c = unusable_symbols; *c; ++c)
        if (name.find(*c) != std::string::npos) {
            info = translate("Name is invalid;") + "\n" + translate("illegal characters:") + " " + unusable_symbols;
            level = "error";
            break;
        }
    if (level == "ok" && name.find(PresetCollection::get_suffix_modified()) != std::string::npos)
        info = translate("Name is invalid;") + "\n" + translate("illegal suffix:") + "\n\t" + PresetCollection::get_suffix_modified(), level = "error";
    if (level == "ok" && (name == "Default Setting" || name == PresetBundle::ORCA_DEFAULT_FILAMENT_PLACEHOLDER || name == "Default Printer"))
        info = translate("Name is unavailable."), level = "error";
    const Preset *existing = presets.find_preset(name, false);
    if (level == "ok" && existing && !existing->can_overwrite())
        info = translate("Overwriting a system profile is not allowed."), level = "error";
    if (level == "ok" && existing && name != presets.get_selected_preset_name()) {
        info = (boost::format(existing->is_compatible ? translate("Preset \"%1%\" already exists.")
                                                      : translate("Preset \"%1%\" already exists and is incompatible with the current printer.")) % name).str();
        info += "\n" + translate("Please note that saving will overwrite the current preset.");
        level = "warning";
    }
    if (level == "ok" && name.empty()) info = translate("The name field is not allowed to be empty."), level = "error";
    if (level == "ok" && name.find_first_of(' ') == 0) info = translate("The name is not allowed to start with a space."), level = "error";
    if (level == "ok" && name.find_last_of(' ') == name.length() - 1) info = translate("The name is not allowed to end with a space."), level = "error";
    if (level == "ok" && presets.get_preset_name_by_alias(name) != name) info = translate("The name cannot be the same as a preset alias name."), level = "error";
    return {{"level", level}, {"info", info}, {"existing_project", existing && existing->is_project_embedded}};
}

// SavePresetDialog::Item::Item: the proposed name
static json suggest_name(const json &a)
{
    PresetCollection &presets = collection(preset_type(str_arg(a, "type")));
    const Preset &sel = presets.get_selected_preset();
    std::string suffix = a.value("detach", false) ? translate("Detached") : translate_ctx("Copy", "PresetName");
    std::string name = sel.is_default ? translate("Untitled") :
                       sel.is_system ? (boost::format("%1% - %2%") % sel.name % suffix).str() :
                       sel.is_from_bundle() && !sel.alias.empty() ? sel.alias : sel.name;
    if (boost::iends_with(name, ".ini")) name.resize(name.size() - 4);
    return name;
}

// Tab::save_preset
// iOS (round 4): a preset write that fails is an io error, never a silent success. Upstream logs a failed
// write_file_atomically and goes on (save_current_preset ignores Preset::save's result, save_info returns nothing), so a
// preset saved into a read-only or full folder looked saved and was gone on the next launch. The folder is checked
// before anything changes, the files after the save.
static bool folder_writable(const fs::path &dir)
{
    fs::path d = dir;
    boost::system::error_code ec;
    while (!d.empty() && !fs::exists(d, ec)) d = d.parent_path();   // not created yet: its nearest existing parent
    return !d.empty() && ::access(d.string().c_str(), W_OK) == 0;
}
static std::string not_writable(const std::string &name)
{
    return Slic3r::format(_u8L("The preset \"%1%\" could not be saved: the presets folder is not writable."), name);
}
void require_presets_folder_writable(const std::string &file, const std::string &name)   // also HostCommands.cpp
{
    if (!file.empty() && !folder_writable(fs::path(file).parent_path())) throw Slic3r::IOError(not_writable(name));
}
static bool written_since(const std::string &file, std::filesystem::file_time_type t0)
{
    std::error_code ec;
    const auto t = std::filesystem::last_write_time(file, ec);
    return !ec && t >= t0;
}

static json save_preset(const json &a)
{
    Core             &core    = Core::get();
    Preset::Type      type    = preset_type(str_arg(a, "type"));
    PresetCollection &presets = collection(type);
    const std::string name    = str_arg(a, "name");
    const bool detach = a.value("detach", false), save_to_project = a.value("to_project", false);

    if (!save_to_project) require_presets_folder_writable(presets.path_from_name(name, detach), name);   // iOS: before any change
    // iOS: an existing preset of that name is overwritten in place by save_current_preset, as the desktop's Save dialog
    // does after its overwrite warning (the Android core deleted it first, so a failed write lost it too). Its saved
    // state, the selection and the unsaved edits are kept to be put back if the write fails.
    Preset *existing = presets.find_preset(name, false, true);
    std::optional<Preset> backup;
    if (existing) backup = *existing;

    Preset &edited = presets.get_edited_preset();
    if (type == Preset::TYPE_FILAMENT && !existing && edited.is_system) {
        const Preset *printer = &core.preset_bundle->printers.get_selected_preset_base();
        auto *compatible_printers = edited.config.option<ConfigOptionStrings>("compatible_printers");
        if (printer && compatible_printers && compatible_printers->values.empty())
            compatible_printers->values.push_back(printer->name);
    }
    const std::string old_name = presets.get_selected_preset_name();
    const DynamicPrintConfig unsaved = edited.config;
    const auto t0 = std::filesystem::file_time_type::clock::now();
    presets.save_current_preset(name, detach, save_to_project, nullptr);
    nozzle_stats_preset_saved(presets, name);   // T19: the session-only counts stay out of the saved printer
    Preset *new_preset = presets.find_preset(name, false, true);
    if (!new_preset) throw CommandError("saving the preset failed");
    new_preset->sync_info = existing ? "update" : "create";
    new_preset->save_info();
    // iOS: the .json and its .info must have been written now (a full disk); a new preset that wasn't is taken back
    if (!save_to_project && !new_preset->file.empty()) {
        fs::path info(new_preset->file);
        info.replace_extension(".info");
        if (!written_since(new_preset->file, t0) || !written_since(info.string(), t0)) {
            // put everything back: the overwritten or re-saved preset as it was (or the new one gone), the selection,
            // the unsaved edits and the dirty state
            if (backup) {
                if (Preset *p = presets.find_preset(name, false, true)) *p = *backup;
            }
            if (presets.get_selected_preset_name() != old_name) presets.select_preset_by_name(old_name, true);
            if (!backup && presets.find_preset(name, false, true)) presets.delete_preset(name);
            presets.get_edited_preset().config = unsaved;
            presets.update_dirty();
            core.preset_bundle->update_compatible(PresetSelectCompatibleType::Never);
            presets_changed();
            throw Slic3r::IOError(Slic3r::format(_u8L("The preset \"%1%\" could not be saved: writing its file failed."), name));
        }
    }
    core.preset_bundle->update_compatible(PresetSelectCompatibleType::Never);
    if (type == Preset::TYPE_FILAMENT)   // Sidebar::update_presets_from_to
        for (auto &f : core.preset_bundle->filament_presets) if (f == old_name) f = name;
    presets_changed();
    return presets_state();
}

// Tab::delete_preset (the confirmation is asked by the app)
static json delete_preset(const json &a)
{
    // iOS: a file that can't be removed would bring the preset back on the next launch
    const Preset &current = collection(preset_type(str_arg(a, "type"))).get_selected_preset();
    if (!current.file.empty() && !folder_writable(fs::path(current.file).parent_path()))
        throw Slic3r::IOError(Slic3r::format(_u8L("The preset \"%1%\" could not be deleted: the presets folder is not writable."), current.name));
    json args = a;
    args["name"] = "";
    args["delete_current"] = true;
    args["force"] = true;
    return select_preset(args);
}

static json discard_changes(const json &a)
{
    PresetCollection &presets = collection(preset_type(str_arg(a, "type")));
    presets.discard_current_changes();
    presets_changed();
    return presets_state();
}

// Plater::get_next_color_for_filament: the colours new filament slots get, in turn
std::string next_filament_color()
{
    static int curr = 0;
    static const char *colors[] = {"#00C1AE", "#F4E2C1", "#ED1C24", "#00FF7F", "#F26722", "#FFEB31", "#7841CE", "#115877", "#ED1E79",
                                   "#2EBDEF", "#345B2F", "#800080", "#FA8173", "#800000", "#F7B763", "#A4C41E"};
    return colors[curr++ % (sizeof(colors) / sizeof(colors[0]))];
}

// Sidebar add / remove filament (PresetBundle::set_num_filaments)
static json filament_count(const json &a)
{
    PresetBundle &b = *Core::get().preset_bundle;
    int n = std::clamp(int(b.filament_presets.size()) + a.value("delta", 1), 1, int(MAXIMUM_EXTRUDER_NUMBER));
    b.set_num_filaments(unsigned(n), a.value("delta", 1) > 0 ? next_filament_color() : std::string());
    for (int slot = n; slot < int(MAXIMUM_EXTRUDER_NUMBER); ++slot) filament_sync_clear_badge(slot);   // the rows that went
    presets_changed();
    return presets_state();
}

// the colour picker of a filament slot (T38). 2.5.1 PresetComboBoxes.cpp filament_color_picker_value: the slot's
// filament_colour, its filament_multi_colour list (the primary alone when empty), gradient = 2+ colours and type "0"
static json filament_color_value(size_t slot)
{
    const DynamicPrintConfig &cfg = Core::get().preset_bundle->project_config;
    std::string primary;
    std::vector<std::string> colors;
    bool gradient = false;
    if (const auto *p = cfg.option<ConfigOptionStrings>("filament_colour"); p && slot < p->values.size()) primary = p->values[slot];
    if (const auto *m = cfg.option<ConfigOptionStrings>("filament_multi_colour"); m && slot < m->values.size()) {
        std::istringstream stream(m->values[slot]);
        for (std::string c; stream >> c;) colors.push_back(c);
    }
    if (colors.empty() && !primary.empty()) colors.push_back(primary);
    if (const auto *t = cfg.option<ConfigOptionStrings>("filament_colour_type"); t && slot < t->values.size())
        gradient = colors.size() > 1 && t->values[slot] == "0";
    return {{"slot", slot}, {"primary", primary}, {"colors", colors}, {"gradient", gradient}};
}

// ColorPickerDialog filament_color_picker_result: upper-case "#RRGGBB", "#RRGGBBAA" only when not opaque
static std::string canonical_filament_hex(std::string s)
{
    if (!s.empty() && s[0] != '#') s.insert(0, "#");
    for (auto &c : s) c = char(std::toupper((unsigned char) c));
    if (s.size() == 4) s = {'#', s[1], s[1], s[2], s[2], s[3], s[3]};
    if ((s.size() != 7 && s.size() != 9) || s.find_first_not_of("0123456789ABCDEF", 1) != std::string::npos)
        throw CommandError("bad colour \"" + s + "\"");
    if (s.size() == 9 && s.compare(7, 2, "FF") == 0) s.resize(7);
    return s;
}

static json filament_color_get(const json &a)
{
    const size_t slot = a.at("slot");
    if (slot >= Core::get().preset_bundle->filament_presets.size()) throw CommandError("bad filament slot");
    return filament_color_value(slot);
}

// PlaterPresetComboBox::show_default_color_picker + sync_colour_config + Plater::priv::on_filament_color_changed:
// {slot, color} or {slot, colors[], gradient?}. Unchanged (filament_color_picker_changed compares the canonical
// selection): nothing written. Else filament_multi_colour = the colours joined by spaces, filament_colour = the first,
// filament_colour_type "0" gradient / "1"; the AMS multi colour of the slot cleared; flushing volumes recalculated
// unless auto_calculate_flush is "disabled"; mixed slots' colours follow. A mixed slot has no colour picker.
static json filament_color(const json &a)
{
    PresetBundle &b = *Core::get().preset_bundle;
    const size_t slot = a.at("slot");
    auto *colors = b.project_config.option<ConfigOptionStrings>("filament_colour");
    if (!colors || slot >= colors->values.size() || slot >= b.filament_presets.size()) throw CommandError("bad filament slot");
    if (const auto *mixed = b.project_config.option<ConfigOptionBools>("filament_is_mixed"); mixed && slot < mixed->values.size() && mixed->values[slot])
        throw CommandError("a mixed filament's colour follows its components");
    std::vector<std::string> clrs;
    if (a.contains("colors"))
        for (const auto &c : a.at("colors")) clrs.push_back(canonical_filament_hex(c.get<std::string>()));
    else
        clrs.push_back(canonical_filament_hex(str_arg(a, "color")));
    if (clrs.empty()) throw CommandError("no colour");
    const bool gradient = a.value("gradient", false);
    json initial = filament_color_value(slot), canon = initial;
    canon["colors"] = json::array();
    for (const auto &c : initial["colors"]) {
        try { canon["colors"].push_back(canonical_filament_hex(c.get<std::string>())); } catch (const CommandError &) { canon["colors"].push_back(c); }
    }
    if (canon["colors"] == json(clrs) && canon["gradient"].get<bool>() == (gradient && clrs.size() > 1)) {
        json r = presets_state();
        r["changed"] = false;
        r["color"] = initial;
        return r;
    }
    auto *multi = b.project_config.option<ConfigOptionStrings>("filament_multi_colour", true);
    auto *types = b.project_config.option<ConfigOptionStrings>("filament_colour_type", true);
    if (slot >= multi->values.size()) multi->values.resize(slot + 1);
    if (slot >= types->values.size()) types->values.resize(slot + 1);
    std::string joined;
    for (const auto &c : clrs) joined += (joined.empty() ? "" : " ") + c;
    multi->values[slot]  = joined;
    colors->values[slot] = clrs[0];
    types->values[slot]  = gradient ? "0" : "1";
    b.export_selections(*Core::get().app_config);
    if (slot < b.ams_multi_color_filment.size()) b.ams_multi_color_filment[slot].clear();
    // Plater::priv::on_filament_color_changed
    if (Core::get().app_config->get("auto_calculate_flush") != "disabled") filaments_auto_flush(int(slot));
    else filaments_refresh_mixed();
    presets_changed();
    json r = presets_state();
    r["changed"] = true;
    r["color"] = filament_color_value(slot);
    return r;
}

// iOS: the user preset files, for the app's one-way copy in the iCloud folder (round 4). Loaded user presets only
// (not system, default, bundle, project or external), Orca Cloud pulls included; never the .info sync files.
static json user_files(const json &)
{
    PresetBundle &bundle = *Core::get().preset_bundle;
    const std::pair<const char *, const PresetCollection *> collections[] = {
        {"printer", &bundle.printers}, {"print", &bundle.prints}, {"filament", &bundle.filaments}};
    json files = json::array();
    for (const auto &[type, collection] : collections)
        for (const Preset &p : collection->get_presets()) {
            boost::system::error_code ec;
            if (p.is_user() && !p.is_external && !p.file.empty() && fs::is_regular_file(p.file, ec))
                files.push_back({{"type", type}, {"name", p.name}, {"path", p.file}});
        }
    return {{"files", files}};
}

// project.set_bed_type {bed_type}: Plater::priv::on_select_bed_type
static bool apply_bed_type(int t);

static json set_bed_type(const json &a)
{
    const ConfigOptionDef *def = print_config_def.get("curr_bed_type");
    int t = -1;
    if (a.contains("bed_type") && a["bed_type"].is_number_integer()) t = a["bed_type"].get<int>();
    else {
        const std::string name = str_arg(a, "bed_type");
        for (size_t i = 0; i < def->enum_values.size(); ++i)
            if (def->enum_values[i] == name) t = int(i) + 1;
    }
    const std::vector<int> ok = supported_bed_types();
    if (std::find(ok.begin(), ok.end(), t) == ok.end()) throw CommandError("this printer has no such plate type");
    if (apply_bed_type(t)) {
        presets_changed();   // the full config, the view, the presets event, auto re-slice
        Host::event("project", Plater::get().state());
    }
    return presets_state();
}

// Plater::priv::on_select_bed_type: the project's plate type, remembered for the printer; false when unchanged
static bool apply_bed_type(int t)
{
    Core &core = Core::get();
    PresetBundle &b = *core.preset_bundle;
    if (t != current_bed_type()) {
        b.project_config.set_key_value("curr_bed_type", new ConfigOptionEnum<BedType>(BedType(t)));
        core.app_config->set("curr_bed_type", std::to_string(t));
        core.app_config->set_printer_setting(b.printers.get_selected_preset_name(), "curr_bed_type", std::to_string(t));
        Plater &p = Plater::get();
        p.dirty = true;   // update_project_dirty_from_presets
        for (auto &pl : p.plates)   // the plates that use the global type need a new slice
            if (!pl.config.has("curr_bed_type") || pl.config.opt_enum<BedType>("curr_bed_type") == btDefault) pl.slice_valid = false;
        return true;
    }
    return false;
}

// Sidebar::update_presets (printer): the new printer's remembered plate type, or its default_bed_type when it has none,
// or always when it has no plate type picker; set_bed_type_accord_combox takes the first listed type when the printer
// does not list it. Round 5a kept the old printer's type, and export_selections then saved it under the new printer.
static void bed_type_for_selected_printer(const std::string &remembered)
{
    Core &core = Core::get();
    PresetBundle &b = *core.preset_bundle;
    Preset &printer = b.printers.get_edited_preset();
    const auto &cfg = printer.config;
    const bool picker = b.is_bbl_vendor() || (cfg.has("support_multi_bed_types") && cfg.opt_bool("support_multi_bed_types"));
    int t = int(printer.get_default_bed_type(&b));
    if (picker) {
        if (!remembered.empty()) {
            const int v = atoi(remembered.c_str());
            if (v > int(btDefault) && v < int(btCount)) t = v;
        }
    }
    const std::vector<int> ok = supported_bed_types();
    if (!ok.empty() && std::find(ok.begin(), ok.end(), t) == ok.end()) t = ok.front();
    apply_bed_type(t);
}

// T19 (prepare.sidebar.nozzle): Sidebar::priv::switch_diameter_to, the Variant box's pick ({diameter}), and
// switch_diameter(false), a Bambu dual printer's left / right cards ({left, right}). A variant switch selects the
// similar printer preset of the same model (PresetBundle::get_similar_printer_preset), forced visible, through
// Tab::select_preset: unsaved printer changes ask (Save / Discard, no Transfer), a dirty print or filament asks too and
// is discarded only when it does not fit the new printer, and the filaments follow update_compatible (same alias first).
static json switch_nozzle(const json &a)
{
    Core         &core = Core::get();
    PresetBundle &b    = *core.preset_bundle;
    auto state = [](bool switched, bool canceled) {
        json st = presets_state();
        st["switched"] = switched;
        st["canceled"] = canceled;
        return st;
    };
    std::string diameter;
    if (a.contains("left") || a.contains("right")) {
        const std::string left = str_arg(a, "left"), right = str_arg(a, "right");
        if (left != right) {
            // the nozzles set apart without leaving the preset: Tab::load_config of the edited config with both diameters
            char *end = nullptr;
            const double lv = std::strtod(left.c_str(), &end);
            if (end == left.c_str()) return state(false, false);
            const double rv = std::strtod(right.c_str(), &end);
            if (end == right.c_str()) return state(false, false);
            const auto *nd = b.printers.get_edited_preset().config.option<ConfigOptionFloats>("nozzle_diameter");
            if (nd == nullptr || nd->size() < 2) return state(false, false);
            core.call("config.set", {{"type", "printer"}, {"key", "nozzle_diameter"}, {"index", 0}, {"value", float_to_string_decimal_point(lv)}});
            core.call("config.set", {{"type", "printer"}, {"key", "nozzle_diameter"}, {"index", 1}, {"value", float_to_string_decimal_point(rv)}});
            return state(true, false);
        }
        diameter = left;
    } else
        diameter = str_arg(a, "diameter");

    const Preset &pp = b.printers.get_edited_preset();
    const auto   *nd = pp.config.option<ConfigOptionFloats>("nozzle_diameter");
    // the left / right combos of a Bambu multi-nozzle printer set the nozzles apart without leaving the preset, so there
    // the preset is only kept while every nozzle matches
    const bool nozzles_apart = nd && nd->size() > 1 && b.is_bbl_vendor() &&
                               std::any_of(nd->values.begin(), nd->values.end(), [&](double v) { return diameter_string(float(v)) != diameter; });
    const std::string &printer_variant = pp.config.opt_string("printer_variant");
    if (printer_variant == diameter && !nozzles_apart) return state(false, false);
    // a named variant shares its diameter with the standard profile, so only a preset naming no variant is kept by its diameter
    if (printer_variant.empty() && nd && nd->size() > 0 && diameter_string(float(nd->values[0])) == diameter) return state(false, false);
    Preset *preset = b.get_similar_printer_preset({}, diameter);
    if (preset == nullptr) {
        // ORCA: the preset has no inherited or compatible preset of that variant
        Host::ask({{"kind", "message"},
                   {"message", _u8L("Configuration incompatible")},
                   {"caption", _u8L("Warning")},
                   {"icon", "warning"},
                   {"buttons", json::array({{{"id", 5100 /* wxID_OK */}, {"label", _u8L("OK")}}})}});
        json st = state(false, false);
        st["error"] = _u8L("Configuration incompatible");
        return st;
    }
    preset->is_visible = true;   // force visible
    json st = select_preset({{"type", "printer"}, {"name", preset->name}});
    st["switched"] = !st.value("canceled", false);
    return st;
}

// T19 (prepare.sidebar.nozzle): a card row's Flow combo ({extruder, type}: extruder -1 = 0, type a nozzle_volume_type
// enum value). TabPrinter::set_extruder_volume_type sets the project's nozzle_volume_type[extruder], recalculates that
// extruder's flushing volumes with "all" (Tab::on_value_change) and remembers the types for the base printer, Hybrid as
// Standard; Plater::update_filament_volume_map then gives the plates' filaments on that extruder the new volume.
static json nozzle_flow(const json &a)
{
    Core         &core = Core::get();
    PresetBundle &b    = *core.preset_bundle;
    int extruder_id = a.value("extruder", -1);
    if (extruder_id == -1) extruder_id = 0;   // -1 means single extruder
    const auto &keys = ConfigOptionEnum<NozzleVolumeType>::get_enum_values();
    const auto  it   = keys.find(str_arg(a, "type"));
    if (it == keys.end()) throw CommandError("bad nozzle volume type \"" + str_arg(a, "type") + "\"");
    const auto type    = NozzleVolumeType(it->second);
    auto      *volumes = b.project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type");
    if (volumes == nullptr || extruder_id < 0 || size_t(extruder_id) >= volumes->values.size()) throw CommandError("bad extruder");
    volumes->values[size_t(extruder_id)] = int(type);
    nozzle_stats_volume_switched(extruder_id, int(type));   // onNozzleVolumeTypeSwitch (the badge follows in the state)
    if (core.app_config->get("auto_calculate_flush") == "all") filaments_auto_flush_extruder(extruder_id);
    ConfigOptionEnumsGeneric remembered = *volumes;
    for (int &v : remembered.values)
        if (v == int(nvtHybrid)) v = int(nvtStandard);   // depends on the nozzles installed on the connected printer
    core.app_config->save_nozzle_volume_types_to_config(base_printer_name(), remembered.serialize());
    // Plater::update_filament_volume_map
    const int selected = type == nvtHybrid ? int(nvtStandard) : int(type);
    for (Plate &plate : Plater::get().plates) {
        const auto *maps = plate.config.option<ConfigOptionInts>("filament_map");
        auto       *vmaps = plate.config.option<ConfigOptionInts>("filament_volume_map");
        if (!maps || maps->values.empty() || !vmaps || vmaps->values.empty()) continue;
        std::vector<int> v = vmaps->values;
        if (v.size() < maps->values.size()) v.resize(maps->values.size(), int(nvtStandard));
        for (size_t i = 0; i < maps->values.size(); ++i)
            if (maps->values[i] == extruder_id + 1) v[i] = selected;
        plate.config.option<ConfigOptionInts>("filament_volume_map", true)->values = v;
    }
    settings_variants_update(extruder_id);   // Tab::on_value_change("nozzle_volume_type#i") -> update_all_extruder_variants(i)
    presets_changed();
    return presets_state();
}

// T19 (prepare.sidebar.nozzle): a dual card's AMS count popup ({extruder: 0 left / 1 right, n4, n1}).
// AMSCountPopupWindow::SetAMSCount within its spins' ranges (0..4 AMS(4 slots), 0..8 AMS(1 slot) over both nozzles),
// remembered in the app config's presets/extruder_ams_count; Plater::update.
static json ams_count(const json &a)
{
    Core         &core  = Core::get();
    PresetBundle &b     = *core.preset_bundle;
    const int     index = a.value("extruder", 0);
    if (index != 0 && index != 1) throw CommandError("bad extruder");
    b.extruder_ams_counts.resize(2);
    auto &other = b.extruder_ams_counts[size_t(1 - index)];
    const int n4 = std::clamp(a.value("n4", 0), 0, std::max(0, 4 - (other.count(4) ? other[4] : 0)));
    const int n1 = std::clamp(a.value("n1", 0), 0, std::max(0, 8 - (other.count(1) ? other[1] : 0)));
    auto &ams_map = b.extruder_ams_counts[size_t(index)];
    ams_map[4] = n4;
    ams_map[1] = n1;
    core.app_config->set("presets", "extruder_ams_count", boost::algorithm::join(save_extruder_ams_count_to_string(b.extruder_ams_counts), ","));
    presets_changed();   // update slice status
    return presets_state();
}

// The UnsavedChangesDialog for every dirty preset (UnsavedChangesDialog(caption, header, "", act_buttons)): one
// `unsaved_presets` question. Buttons from "transfer" (KEEP), "discard", "save", "dont_save", "remember"
// (REMEMBER_CHOISE). Fills `ans` and the shown keys per type; returns false when cancelled. no_need_change: nothing to
// show (getUpdateItemCount() == 0), so the dialog is not shown.
static bool ask_unsaved_presets(const std::string &caption, const std::string &header, const std::vector<std::string> &buttons,
                                std::vector<PresetCollection *> &dirty, std::map<Preset::Type, std::vector<std::string>> &keys,
                                json &ans, std::string &action, bool &no_need_change)
{
    Core         &core = Core::get();
    PresetBundle &b    = *core.preset_bundle;
    auto has = [&](const char *btn) { return std::find(buttons.begin(), buttons.end(), btn) != buttons.end(); };
    // PRESET_TYPE_ORDER: printer, filament, print (update_list sorts the rows so)
    for (PresetCollection *pc : {static_cast<PresetCollection *>(&b.printers), static_cast<PresetCollection *>(&b.filaments), static_cast<PresetCollection *>(&b.prints)})
        if (pc->current_is_dirty()) dirty.push_back(pc);
    json   presets = json::array();
    size_t items   = 0;
    for (PresetCollection *pc : dirty) {
        const Preset &edited     = pc->get_edited_preset();
        const bool    needs_name = !edited.can_overwrite();
        json opts = unsaved_rows(*pc);
        keys[pc->type()] = row_keys(opts);
        items += opts.size();
        const Preset::Type t = pc->type();
        presets.push_back({{"type", type_name(t)},
                           {"title", t == Preset::TYPE_PRINT ? _u8L("Process settings") : t == Preset::TYPE_FILAMENT ? _u8L("Material settings") : _u8L("Printer settings")},
                           {"preset", edited.name},
                           {"options", opts},
                           {"can_save", !edited.is_default},
                           {"needs_name", needs_name},
                           {"project", edited.is_project_embedded},
                           {"suggested_name", needs_name ? suggest_name({{"type", type_name(t)}}).get<std::string>() : edited.name}});
    }
    no_need_change = items == 0;
    if (no_need_change) { action = "discard"; return true; }
    // UnsavedChangesDialog::ShowModal: a remembered choice ("save_preset_choise", an Action: 1 Transfer, 2 Discard,
    // 3 Save) answers without the dialog when (1 << choice) & (buttons | DONT_SAVE), as upstream tests it
    const int bits = (has("transfer") ? 2 : 0) | (has("save") ? 4 : 0) | 8;
    const std::string choice = core.app_config->get("save_preset_choise");
    if (has("remember") && !choice.empty()) {
        const int c = std::atoi(choice.c_str());
        if (c >= 1 && c <= 3 && ((1 << c) & bits)) {
            action = c == 1 ? "transfer" : c == 2 ? "discard" : "save";
            ans    = {{"action", action}, {"remembered", true}};   // names_and_types stay empty (save() is not called)
            return true;
        }
    }
    // UnsavedChangesDialog::update: the action line (no dependent preset)
    std::string message = _u8L("You have previously modified your settings.");
    message += has("transfer") ? _u8L("\nYou can discard the preset values you have modified, or choose to transfer the modified values to the new project")
                               : _u8L("\nYou can save or discard the preset values you have modified.");
    json strings = unsaved_strings();
    if (has("dont_save")) strings["discard"] = strings["dont_save"];
    ans = Host::ask({{"kind", "unsaved_presets"}, {"caption", caption}, {"header", header},
                     {"title", caption + ": " + _u8L("unsaved changes")}, {"message", message}, {"strings", strings},
                     {"buttons", buttons}, {"remember", has("remember")}, {"presets", presets}});
    action = ans.value("action", "cancel");
    if (action == "dont_save") action = "discard";
    if (action == "cancel" || (action != "discard" && action != "save" && action != "transfer")) return false;
    if ((action == "save" && !has("save")) || (action == "transfer" && !has("transfer"))) return false;
    if (has("remember") && ans.value("remember", false))
        core.app_config->set("save_preset_choise", std::to_string(action == "transfer" ? 1 : action == "discard" ? 2 : 3));
    return true;
}

// the ticked keys of one type (all shown keys when the answer has none for it)
static std::vector<std::string> selected_of(const json &ans, PresetCollection *pc, std::map<Preset::Type, std::vector<std::string>> &keys)
{
    const char *t = type_name(pc->type());
    if (!ans.contains("selected") || !ans["selected"].is_object() || !ans["selected"].contains(t)) return keys[pc->type()];
    std::vector<std::string> sel;
    for (auto &k : ans["selected"][t]) sel.push_back(k.get<std::string>());
    return sel;
}

// UnsavedChangesDialog::save (no dependent preset) + save_changes_for_preset for every dirty preset; false when a name
// is refused (a toast says why). A remembered Save has no names (upstream: nothing is saved).
static bool save_unsaved_presets(const json &ans, std::vector<PresetCollection *> &dirty, std::map<Preset::Type, std::vector<std::string>> &keys)
{
    if (ans.value("remembered", false)) return true;
    PresetBundle &b = *Core::get().preset_bundle;
    std::vector<std::pair<PresetCollection *, std::string>> names;
    for (PresetCollection *pc : dirty) {
        const char  *t    = type_name(pc->type());
        std::string  name = ans.contains("names") && ans["names"].is_object() ? ans["names"].value(t, std::string()) : std::string();
        if (name.empty() && pc->get_edited_preset().can_overwrite()) name = pc->get_edited_preset().name;
        const json check = validate_name({{"type", t}, {"name", name}});
        if (check.value("level", "") == "error") {
            Host::event("toast", {{"text", check.value("info", std::string())}, {"kind", "error"}});
            return false;
        }
        names.emplace_back(pc, name);
    }
    for (auto &[pc, name] : names) {
        const std::vector<std::string> sel = selected_of(ans, pc, keys);
        std::vector<std::string> unselected;
        for (const std::string &k : keys[pc->type()])
            if (std::find(sel.begin(), sel.end(), k) == sel.end()) unselected.push_back(k);
        // PresetData::save_to_project: the edited preset's own (a project preset stays in the project) unless the
        // SavePresetDialog's choice came with the answer
        const bool to_project = ans.value("to_project", pc->get_edited_preset().is_project_embedded);
        b.save_changes_for_preset(name, pc->type(), unselected, to_project);
    }
    return true;
}

// GUI_App::check_and_keep_current_preset_changes: what to do with unsaved preset changes before the presets reload
// (the setup wizard / filament wizard closing; a new project). Transfer keeps the ticked options, Save saves them (a
// system preset under a new name), Discard drops them. postponed (the wizard, a new project): kept changes are cached
// and applied by the caller (apply_keeped_preset_modifications). Returns false when cancelled.
bool check_and_keep_current_preset_changes(const std::string &caption, const std::string &header,
                                           const std::vector<std::string> &buttons, bool *postponed)
{
    Core         &core = Core::get();
    PresetBundle &b    = *core.preset_bundle;
    std::vector<PresetCollection *>                   dirty;
    std::map<Preset::Type, std::vector<std::string>>  keys;
    json        ans;
    std::string action;
    bool        no_need_change = false;
    if (!b.prints.current_is_dirty() && !b.filaments.current_is_dirty() && !b.printers.current_is_dirty()) return true;   // has_current_preset_changes
    if (!ask_unsaved_presets(caption, header, buttons, dirty, keys, ans, action, no_need_change)) return false;
    auto reset_modifications = [&]() {
        for (PresetCollection *pc : dirty)
            if (pc->current_is_dirty()) pc->discard_current_changes();
        presets_changed();   // load_current_presets(false)
    };
    if (action == "discard" || no_need_change) {
        reset_modifications();
    } else if (action == "save") {
        if (!save_unsaved_presets(ans, dirty, keys)) return false;
        b.export_selections(*core.app_config);
        reset_modifications();
    } else {   // transfer ("Keep")
        if (ans.value("remembered", false)) {   // names_and_types empty: nothing cached, nothing discarded
            if (postponed) *postponed = true;
            else apply_keeped_preset_modifications();
            return true;
        }
        bool has_unselected = false;
        for (PresetCollection *pc : dirty) has_unselected |= selected_of(ans, pc, keys).size() < keys[pc->type()].size();
        if (has_unselected || postponed) {
            for (PresetCollection *pc : dirty) {
                std::vector<std::string> sel = selected_of(ans, pc, keys);
                if (pc->type() == Preset::TYPE_PRINTER) sel.erase(std::remove(sel.begin(), sel.end(), "extruders_count"), sel.end());
                for (std::string &o : sel) o = o.substr(0, o.find('#'));
                std::sort(sel.begin(), sel.end());
                sel.erase(std::unique(sel.begin(), sel.end()), sel.end());
                auto &c = g_cache[pc->type()];   // Tab::cache_config_diff
                c.first.apply_only(pc->get_edited_preset().config, sel);
                c.second = sel;
                if (!postponed) pc->discard_current_changes();
            }
            if (postponed) *postponed = true;
            else apply_keeped_preset_modifications();
        }
    }
    return true;
}

// GUI_App::check_and_save_current_preset_changes: before a project is loaded (or a config file), "Discard / Save /
// Cancel" (dont_save: "Don't save"). Save saves the ticked options; Discard leaves the presets as they are (what is
// loaded next replaces them). Returns false when cancelled.
bool check_and_save_current_preset_changes(const std::string &caption, const std::string &header, bool remember_choice, bool dont_save)
{
    Core         &core = Core::get();
    PresetBundle &b    = *core.preset_bundle;
    if (!b.prints.current_is_dirty() && !b.filaments.current_is_dirty() && !b.printers.current_is_dirty()) return true;
    std::vector<std::string> buttons{"save"};
    buttons.push_back(dont_save ? "dont_save" : "discard");
    if (remember_choice) buttons.push_back("remember");
    std::vector<PresetCollection *>                  dirty;
    std::map<Preset::Type, std::vector<std::string>> keys;
    json        ans;
    std::string action;
    bool        no_need_change = false;
    if (!ask_unsaved_presets(caption, header, buttons, dirty, keys, ans, action, no_need_change)) return false;
    if (!no_need_change && action == "save") {
        if (!save_unsaved_presets(ans, dirty, keys)) return false;
        presets_changed();   // load_current_presets(false)
        b.export_selections(*core.app_config);
    }
    return true;
}

// GUI_App::apply_keeped_preset_modifications: every tab takes its cached options, then the presets reload
void apply_keeped_preset_modifications()
{
    PresetBundle &b = *Core::get().preset_bundle;
    for (PresetCollection *pc : {static_cast<PresetCollection *>(&b.prints), static_cast<PresetCollection *>(&b.filaments), static_cast<PresetCollection *>(&b.printers)}) apply_config_from_cache(*pc);
    presets_changed();
}

static Commands reg({
    {"presets.nozzle", [](const json &) { return nozzle_state(); }},
    {"presets.switch_nozzle", switch_nozzle},
    {"presets.nozzle_flow", nozzle_flow},
    {"presets.ams_count", ams_count},
    {"presets.filament_count", filament_count},
    {"presets.filament_color", filament_color},
    {"presets.filament_color_get", filament_color_get},
    {"presets.list", list_presets},
    {"presets.combo", combo_presets},   // 2.5.1 PlaterPresetComboBox::update (T29)
    {"presets.state", [](const json &) { return presets_state(); }},
    {"presets.select", select_preset},
    {"presets.validate_name", validate_name},
    {"presets.suggest_name", suggest_name},
    {"presets.save", save_preset},
    {"presets.delete", delete_preset},
    {"presets.compare", compare_presets},
    {"presets.discard", discard_changes},
    {"presets.user_files", user_files},   // iOS: round 4
    {"project.set_bed_type", set_bed_type},   // iOS: round 5
});

} // namespace orca
