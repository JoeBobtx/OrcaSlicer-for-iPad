// T19 / T39 (settings.tab.extruder_switch): the settings tabs' extruder variant switch of 2.5.1 (Tab.cpp). The Printer and
// Process tabs have a MultiSwitchButton (m_extruder_switch) with one tag per extruder (a Hybrid extruder: one per
// sub-nozzle type); the Filament tab a variant combo (m_variant_combo) with one tag per filament_extruder_variant entry.
// The selected tag picks the column every per-variant option of the tab edits (switch_excluder: get_index_for_extruder).
// update_all_extruder_variants rebuilds every tab's switch after a nozzle_volume_type or extruder-count change
// (Tab::update_extruder_variants). The switch is wx; its state here is what the app's settings editor draws:
// `settings.variant {type, page?}` and `settings.variant.select {type, selection, page?}`.
#include <algorithm>
#include <climits>
#include <functional>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

#include <boost/format.hpp>

#include "Core.hpp"
#include "Host.hpp"
#include "I18n.hpp"
#include "Settings.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "libslic3r/format.hpp"
#include "slic3r/GUI/ConfigValueFormatter.hpp"
#include "slic3r/GUI/DeviceCore/DevConfigUtil.h"
#include "slic3r/GUI/DeviceCore/DevDefs.h"
#include "slic3r/GUI/I18N.hpp"

using namespace Slic3r;

namespace orca {
void        settings_tab_keys(Preset::Type type, const std::function<void(const std::string &, const std::string &, bool)> &fn);   // Presets.cpp
std::string translate_category(const std::string &title, Preset::Type type);                                                  // Presets.cpp
void settings_option_heading(Preset::Type type, const std::string &key, std::string &label, std::string &category, std::string &group,
                             int &order);                                                                                      // Presets.cpp

namespace {

PresetBundle &bundle() { return *Core::get().preset_bundle; }

// one tab's switch: the selected tag and m_actual_nozzle_volumes (the sub-nozzle a Hybrid extruder's tag picked)
struct VariantTab
{
    int                           selection = 0;
    std::vector<NozzleVolumeType> actual;
};
VariantTab g_print, g_filament, g_printer;

VariantTab &tab(Preset::Type type)
{
    switch (type) {
    case Preset::TYPE_PRINT: return g_print;
    case Preset::TYPE_FILAMENT: return g_filament;
    case Preset::TYPE_PRINTER: return g_printer;
    default: throw CommandError("bad type");
    }
}

// extruder_variant_keys
std::pair<std::string, std::string> variant_keys(Preset::Type type)
{
    if (type == Preset::TYPE_PRINT) return {"print_extruder_id", "print_extruder_variant"};
    if (type == Preset::TYPE_FILAMENT) return {"", "filament_extruder_variant"};
    return {"printer_extruder_id", "printer_extruder_variant"};
}

DynamicPrintConfig &edited_config(Preset::Type type)
{
    PresetBundle &b = bundle();
    return type == Preset::TYPE_PRINT ? b.prints.get_edited_preset().config :
           type == Preset::TYPE_FILAMENT ? b.filaments.get_edited_preset().config : b.printers.get_edited_preset().config;
}

int extruder_count() { return bundle().get_printer_extruder_count(); }

NozzleVolumeType volume_at(int i)
{
    const auto *v = bundle().project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type");
    return v && i >= 0 && i < int(v->values.size()) ? NozzleVolumeType(v->values[size_t(i)]) : nvtStandard;
}

// Tab::parse_extruder_selection
void parse_extruder_selection(int selection, int &extruder_id, NozzleVolumeType &nozzle_type)
{
    int current_index = 0;
    for (int i = 0; i < extruder_count(); ++i) {
        const NozzleVolumeType volume_type = volume_at(i);
        if (volume_type == nvtHybrid) {
            if (selection == current_index) { extruder_id = i; nozzle_type = nvtStandard; return; }
            if (selection == current_index + 1) { extruder_id = i; nozzle_type = nvtHighFlow; return; }
            current_index += 2;
        } else {
            if (selection == current_index) { extruder_id = i; nozzle_type = volume_type; return; }
            current_index += 1;
        }
    }
    extruder_id = 0;
    nozzle_type = nvtStandard;
}

// Tab::calculate_selection_index_for_extruder
int calculate_selection_index_for_extruder(int extruder_id, NozzleVolumeType nozzle_type)
{
    int index = 0;
    for (int i = 0; i < extruder_count(); ++i) {
        const NozzleVolumeType volume_type = volume_at(i);
        if (i == extruder_id) return volume_type == nvtHybrid && nozzle_type == nvtHighFlow ? index + 1 : index;
        index += volume_type == nvtHybrid ? 2 : 1;
    }
    return 0;
}

// m_extruder_switch_variants (Tab::update_extruder_variants)
bool switch_variants() { return extruder_count() >= 2 && bundle().support_different_extruders(); }

// short_nozzle_volume_name: the switch tags abbreviate the volume type
std::string short_nozzle_volume_name(const std::string &volume_name)
{
    if (volume_name == "Standard") return translate_ctx("SF", "Nozzle flow type");
    if (volume_name == "High Flow") return translate_ctx("HF", "Nozzle flow type");
    if (volume_name == "TPU High Flow") return translate_ctx("TPU HF", "Nozzle flow type");
    if (volume_name == "E3D High Flow") return translate_ctx("E3D HF", "Nozzle flow type");
    if (volume_name == "Extra High Flow") return translate_ctx("XHF", "Nozzle flow type");
    return volume_name;
}

// Tab.cpp has_toolhead_names: a Bambu two-nozzle printer names its nozzles
bool has_toolhead_names() { return bundle().get_printer_extruder_count() == 2 && bundle().is_bbl_vendor(); }

// Tab.cpp extruder_display_name (the switch tags: short, title case)
std::string extruder_display_name(int extruder, ToolHeadNameCase name_case = ToolHeadNameCase::TitleCase, bool short_name = true)
{
    PresetBundle &b = bundle();
    if (!has_toolhead_names()) return "T" + std::to_string(extruder + 1);
    const std::string pt = b.printers.get_edited_preset().get_printer_type(&b);
    return translate(DevPrinterConfigUtil::get_toolhead_display_name(pt, extruder == 0 ? DEPUTY_EXTRUDER_ID : MAIN_EXTRUDER_ID,
                                                                     ToolHeadComponent::Nozzle, name_case, short_name));
}

// Tab::generate_extruder_options
std::vector<std::string> generate_extruder_options(Preset::Type type)
{
    std::vector<std::string> options;
    if (type == Preset::TYPE_FILAMENT) {
        const auto *variants = edited_config(type).option<ConfigOptionStrings>("filament_extruder_variant");
        if (!variants) return options;
        std::vector<std::string> known_nozzle_types;
        for (auto nvt : get_valid_nozzle_volume_type()) known_nozzle_types.push_back(get_nozzle_volume_type_string(nvt));
        std::sort(known_nozzle_types.begin(), known_nozzle_types.end(), [](const std::string &a, const std::string &b) { return a.size() > b.size(); });
        for (const std::string &v : variants->values) {
            std::string drive, nozzle;
            bool        found = false;
            for (const std::string &nozzle_type : known_nozzle_types)
                if (v.size() > nozzle_type.size() && v.compare(v.size() - nozzle_type.size(), nozzle_type.size(), nozzle_type) == 0 &&
                    v[v.size() - nozzle_type.size() - 1] == ' ') {
                    drive  = v.substr(0, v.size() - nozzle_type.size() - 1);
                    nozzle = nozzle_type;
                    found  = true;
                    break;
                }
            if (!found) {
                const size_t pos = v.rfind(' ');
                drive  = pos == std::string::npos ? v : v.substr(0, pos);
                nozzle = pos == std::string::npos ? std::string() : v.substr(pos + 1);
            }
            options.push_back(translate(drive) + " " + short_nozzle_volume_name(nozzle));
        }
        return options;
    }
    const int n = extruder_count();
    if (bundle().project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type") == nullptr || n <= 0) return options;
    if (type == Preset::TYPE_PRINTER) {
        const bool variants = switch_variants();
        for (int i = 0; i < n; ++i) {
            std::string name = translate_category("Extruder " + std::to_string(i + 1), type);
            const NozzleVolumeType volume_type = volume_at(i);
            if (variants && volume_type != nvtHybrid)
                name = (boost::format(translate("%s: %s")) % name % short_nozzle_volume_name(get_nozzle_volume_type_string(volume_type))).str();
            options.push_back(name);
        }
        return options;
    }
    for (int i = 0; i < n; ++i) {
        const std::string      extruder_name = extruder_display_name(i);
        const NozzleVolumeType volume_type   = volume_at(i);
        if (volume_type == nvtHybrid) {
            options.push_back(extruder_name + " " + short_nozzle_volume_name(get_nozzle_volume_type_string(nvtStandard)));
            options.push_back(extruder_name + " " + short_nozzle_volume_name(get_nozzle_volume_type_string(nvtHighFlow)));
        } else
            options.push_back(extruder_name + " " + short_nozzle_volume_name(get_nozzle_volume_type_string(volume_type)));
    }
    return options;
}

// IsThisEnabled() of the tab's switch: the Printer / Process switch as update_extruder_variants enables it, the Filament
// combo with more than one variant
bool switch_enabled(Preset::Type type)
{
    if (type == Preset::TYPE_FILAMENT) return generate_extruder_options(type).size() > 1;
    return switch_variants() || (type == Preset::TYPE_PRINTER && extruder_count() >= 2);
}

// Tab::get_current_active_extruder (the Printer / Process switch)
int current_active_extruder(Preset::Type type)
{
    if (type != Preset::TYPE_FILAMENT && switch_enabled(type)) {
        int              extruder_id;
        NozzleVolumeType nozzle_type;
        parse_extruder_selection(tab(type).selection, extruder_id, nozzle_type);
        return extruder_id;
    }
    return 0;
}

// Tab::get_actual_nozzle_volume_type
NozzleVolumeType actual_nozzle_volume_type(Preset::Type type, int extruder_id)
{
    const int n = extruder_count();
    if (n == 1) return extruder_id < 0 ? nvtStandard : volume_at(extruder_id);
    if (extruder_id < 0 || extruder_id >= n) return nvtStandard;
    auto &actual = tab(type).actual;
    if (actual.size() != size_t(n)) actual.resize(size_t(n), nvtStandard);
    return actual[size_t(extruder_id)];
}

// switch_excluder's get_index_for_extruder: the column of the tab's per-variant options for an extruder; a config without
// that extruder's variant uses the extruder's first variant, as slicing does
int index_for_extruder(Preset::Type type, int extruder_id, int stride = 1)
{
    const DynamicPrintConfig &cfg       = edited_config(type);
    const auto               *extruders = bundle().printers.get_edited_preset().config.option<ConfigOptionEnumsGeneric>("extruder_type");
    if (!extruders || extruder_id < 0 || extruder_id >= int(extruders->size())) return -1;
    const auto             keys          = variant_keys(type);
    const ExtruderType     extruder_type = ExtruderType(extruders->values[size_t(extruder_id)]);
    const NozzleVolumeType volume_type   = actual_nozzle_volume_type(type, extruder_id);
    const int index = cfg.get_index_for_extruder(extruder_id + 1, keys.first, extruder_type, volume_type, keys.second, stride);
    if (index >= 0) return index;
    const std::string variant  = get_extruder_variant_string(extruder_type, volume_type);
    const auto       *variants = cfg.option<ConfigOptionStrings>(keys.second);
    const auto       *ids      = keys.first.empty() ? nullptr : cfg.option<ConfigOptionInts>(keys.first);
    const int fallback = std::max(find_variant_index(variant, extruder_id + 1, variants ? variants->values : std::vector<std::string>(),
                                                     ids ? ids->values : std::vector<int>()),
                                  0);
    return fallback * stride;
}

// switch_excluder: the extruder the tab's pages edit (the filament: its variant) and the column of its per-variant options
struct Target
{
    int extruder = 0, index = 0, motion_index = -1;
};
Target switch_target(Preset::Type type)
{
    Target t;
    if (type == Preset::TYPE_FILAMENT) {
        t.extruder = t.index = std::max(0, tab(type).selection);
        return t;
    }
    PresetBundle &b         = bundle();
    const auto   *volumes   = b.project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type");
    const auto   *extruders = b.printers.get_edited_preset().config.option<ConfigOptionEnumsGeneric>("extruder_type");
    int extruder_id = current_active_extruder(type);
    if (!volumes || !extruders || extruder_id >= int(volumes->size()) || extruder_id >= int(extruders->size())) extruder_id = 0;
    t.extruder = extruder_id;
    t.index    = std::max(index_for_extruder(type, extruder_id), 0);
    if (type == Preset::TYPE_PRINTER) t.motion_index = std::max(index_for_extruder(type, extruder_id, 2), 0);
    return t;
}

// the column switch_excluder gives one option of the tab (m_opt_id_map): -1 = the option takes no column. The printer's
// Extruder page indexes its per-variant options by the variant, the others (nozzle_diameter, extruder_offset, ...) by the
// extruder; Motion ability's limits hold a (normal, silent) pair per variant (stride 2: the normal one here)
int option_column(Preset::Type type, const std::string &key, bool extruder_page, const Target &t)
{
    if (type == Preset::TYPE_PRINT) return print_options_with_variant.count(key) ? t.index : -1;
    if (type == Preset::TYPE_FILAMENT) return filament_options_with_variant.count(key) ? t.index : -1;
    if (extruder_page) return printer_options_with_variant_1.count(key) ? t.index : t.extruder;
    if (printer_options_with_variant_2.count(key)) return t.motion_index;
    return -1;
}

// the keys of one page that take a column (the page shows the switch when it has any: update_variant_sizer_visibility)
struct PageKey
{
    std::string key;
    bool        extruder_page;
};
std::vector<PageKey> indexed_keys(Preset::Type type, const std::string &page)
{
    std::vector<PageKey> out;
    Target t;   // columns only matter for >= 0
    t.motion_index = 0;
    settings_tab_keys(type, [&](const std::string &key, const std::string &p, bool extruder_page) {
        if ((page.empty() || p == page) && option_column(type, key, extruder_page, t) >= 0) out.push_back({key, extruder_page});
    });
    return out;
}

bool is_printer_extruder_page(Preset::Type type, const std::string &page) { return type == Preset::TYPE_PRINTER && page == "Extruder"; }

// Tab::get_extruder_sync_targets
std::vector<int> extruder_sync_targets(Preset::Type type, int extruder_id)
{
    const auto *volumes   = bundle().project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type");
    const auto *extruders = bundle().printers.get_edited_preset().config.option<ConfigOptionEnumsGeneric>("extruder_type");
    std::vector<int> targets;
    if (!volumes || !extruders) return targets;
    const int count = int(std::min(volumes->size(), extruders->size()));
    if (extruder_id < 0 || extruder_id >= count) return targets;
    const NozzleVolumeType nozzle = actual_nozzle_volume_type(type, extruder_id);
    for (int i = 0; i < count; ++i) {
        const auto volume = NozzleVolumeType(volumes->values[size_t(i)]);
        if (i != extruder_id && extruders->values[size_t(i)] == extruders->values[size_t(extruder_id)] && (volume == nozzle || volume == nvtHybrid))
            targets.push_back(i);
    }
    return targets;
}

// Tab::extruder_sync_enabled (page = the active page)
bool extruder_sync_enabled(Preset::Type type, const std::string &page)
{
    if (type == Preset::TYPE_FILAMENT) return switch_enabled(type);
    if (is_printer_extruder_page(type, page)) return extruder_count() >= 2;
    return switch_variants() && !extruder_sync_targets(type, current_active_extruder(type)).empty();
}

// update_extruder_switch_colors + check_extruder_options_status: a tag is marked modified when an option of the active
// page (Speed, Motion ability, Filament, Setting Overrides, Multimaterial or the printer's Extruder page) differs from the
// saved preset in that tag's column
std::vector<bool> modified_tags(Preset::Type type, const std::string &page, size_t tags)
{
    std::vector<bool> out(tags, false);
    if (!(page == "Speed" || page == "Motion ability" || page == "Filament" || page == "Setting Overrides" || page == "Multimaterial" ||
          is_printer_extruder_page(type, page)))
        return out;
    PresetCollection &presets = type == Preset::TYPE_PRINT ? bundle().prints : type == Preset::TYPE_FILAMENT ? bundle().filaments : bundle().printers;
    const std::vector<std::string> dirty_list = presets.current_dirty_options(true);
    const std::set<std::string>    dirty(dirty_list.begin(), dirty_list.end());
    const auto *extruders = bundle().printers.get_edited_preset().config.option<ConfigOptionEnumsGeneric>("extruder_type");
    const std::vector<PageKey> keys = indexed_keys(type, page);
    for (size_t tag = 0; tag < tags; ++tag) {
        int config_index = int(tag), extruder_id = int(tag);
        if (type != Preset::TYPE_FILAMENT) {
            NozzleVolumeType nozzle_type;
            parse_extruder_selection(int(tag), extruder_id, nozzle_type);
            const auto vk = variant_keys(type);
            config_index  = extruders && extruder_id < int(extruders->size()) ?
                                edited_config(type).get_index_for_extruder(extruder_id + 1, vk.first, ExtruderType(extruders->values[size_t(extruder_id)]),
                                                                           nozzle_type, vk.second) :
                                -1;
        }
        for (const PageKey &k : keys) {
            const int stride = printer_options_with_variant_2.count(k.key) ? 2 : 1;
            std::string target = k.key + "#" + std::to_string(config_index * stride);
            if (is_printer_extruder_page(type, page) && printer_options_with_variant_1.count(k.key) == 0)
                target = k.key + "#" + std::to_string(extruder_id);
            if (dirty.count(target)) { out[tag] = true; break; }
        }
    }
    return out;
}

// Tab::update_extruder_variants for one tab. The Printer / Process switch gets new options (MultiSwitchButton::SetOptions
// drops its selection), so with no extruder given it selects the first tag; SetSelection's event then gives the tag's
// extruder the tag's sub-nozzle. The Filament combo keeps its selection.
void update_extruder_variants(Preset::Type type, int extruder_id)
{
    VariantTab &t = tab(type);
    const int   n = extruder_count();
    if (type == Preset::TYPE_FILAMENT) {
        if (extruder_id >= 0) return;
        const size_t options = generate_extruder_options(type).size();
        if (options) t.selection = t.selection < 0 || t.selection >= int(options) ? 0 : t.selection;
        return;
    }
    if (auto *volumes = bundle().project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type")) {
        volumes->values.resize(size_t(std::max(n, 0)));
        t.actual.assign(size_t(std::max(n, 0)), nvtStandard);
        for (int i = 0; i < n; ++i) t.actual[size_t(i)] = NozzleVolumeType(volumes->values[size_t(i)]);
    }
    if (!switch_enabled(type)) return;
    t.selection = extruder_id >= 0 ? calculate_selection_index_for_extruder(extruder_id, actual_nozzle_volume_type(type, extruder_id)) : 0;
    int              selected_extruder;
    NozzleVolumeType nozzle_type;
    parse_extruder_selection(t.selection, selected_extruder, nozzle_type);
    if (selected_extruder >= 0 && selected_extruder < n) t.actual[size_t(selected_extruder)] = nozzle_type;
}

json variant_state(Preset::Type type, const std::string &page)
{
    const std::vector<std::string> options = generate_extruder_options(type);
    const bool                     enabled = switch_enabled(type);
    const Target                   target  = switch_target(type);
    json keys = json::object(), pages = json::array();
    std::set<std::string> page_set;
    settings_tab_keys(type, [&](const std::string &key, const std::string &p, bool extruder_page) {
        const int column = option_column(type, key, extruder_page, target);
        if (column < 0) return;
        keys[key] = column;
        page_set.insert(p);
    });
    for (const std::string &p : page_set) pages.push_back(p);
    const bool page_has_keys = page.empty() ? !page_set.empty() : page_set.count(page) > 0;
    const bool shown         = enabled && page_has_keys;   // update_variant_sizer_visibility
    json modified = json::array();
    for (bool m : modified_tags(type, page, options.size())) modified.push_back(m);
    json st = {{"type", type == Preset::TYPE_PRINT ? "print" : type == Preset::TYPE_FILAMENT ? "filament" : "printer"},
               {"kind", type == Preset::TYPE_FILAMENT ? "combo" : "switch"},
               {"options", options},
               {"selection", options.empty() ? -1 : tab(type).selection < int(options.size()) ? std::max(0, tab(type).selection) : 0},
               {"enabled", enabled},
               {"shown", shown},
               {"extruder", target.extruder},
               {"index", target.index},
               {"keys", keys},
               {"pages", pages},
               {"modified", modified},
               {"tooltip", translate("Parameters with this icon can be configured per nozzle.")},
               {"sync", {{"shown", shown}, {"enabled", extruder_sync_enabled(type, page)}}}};
    if (type == Preset::TYPE_PRINTER) st["motion_index"] = target.motion_index;
    return st;
}

Preset::Type variant_type(const json &a)
{
    const Preset::Type type = preset_type(str_arg(a, "type"));
    if (type != Preset::TYPE_PRINT && type != Preset::TYPE_FILAMENT && type != Preset::TYPE_PRINTER) throw CommandError("bad type");
    return type;
}

json state(const json &a) { return variant_state(variant_type(a), a.value("page", std::string())); }

// the switch's wxCUSTOMEVT_MULTISWITCH_SELECTION (Printer / Process: the tag's extruder takes the tag's sub-nozzle) or the
// Filament combo's, then switch_excluder (the columns follow)
json select(const json &a)
{
    const Preset::Type type      = variant_type(a);
    const int          selection = a.value("selection", 0);
    const size_t       options   = generate_extruder_options(type).size();
    if (selection < 0 || size_t(selection) >= options) throw CommandError("bad selection");
    VariantTab &t = tab(type);
    t.selection   = selection;
    if (type != Preset::TYPE_FILAMENT) {
        int              extruder_id;
        NozzleVolumeType nozzle_type;
        parse_extruder_selection(selection, extruder_id, nozzle_type);
        const int n = extruder_count();
        t.actual.resize(size_t(std::max(n, 0)), nvtStandard);
        if (extruder_id >= 0 && extruder_id < n) t.actual[size_t(extruder_id)] = nozzle_type;
    }
    return variant_state(type, a.value("page", std::string()));
}

// T39 (settings.tab.extruder_sync): Tab::sync_excluder, the copy button next to the switch. The modified values of the open
// page in the selected tag's column go to the extruders that can take them (same drive, the tag's nozzle flow or Hybrid),
// on the printer's Extruder page to every extruder, on the Filament tab to the filament's other nozzle variants. 2.5.1
// asks with the "Copy parameters" UnsavedChangesDialog in sync mode (a value column per extruder, a box on each target
// cell whose value differs, ticked); here that is the question `copy_parameters`. Nothing to copy: 2.5.1's information
// "No modifications need to be copied." as the reply's `info`.
json sync(const json &a)
{
    const Preset::Type type          = variant_type(a);
    const std::string  page          = a.value("page", std::string());
    const bool         filament      = type == Preset::TYPE_FILAMENT;   // m_variant_combo
    const bool         extruder_page = is_printer_extruder_page(type, page);
    // Motion ability options hold a (normal, silent) pair per variant
    const int           stride    = page.rfind("Motion ability", 0) == 0 ? 2 : 1;
    PresetCollection   &presets   = type == Preset::TYPE_PRINT ? bundle().prints : filament ? bundle().filaments : bundle().printers;
    DynamicPrintConfig &cfg       = edited_config(type);
    const auto         *extruders = bundle().printers.get_edited_preset().config.option<ConfigOptionEnumsGeneric>("extruder_type");
    const int              source        = filament ? std::max(0, tab(type).selection) : current_active_extruder(type);
    const NozzleVolumeType active_nozzle = filament ? nvtStandard : actual_nozzle_volume_type(type, source);
    const std::vector<int> targets       = filament ? std::vector<int>() : extruder_sync_targets(type, source);
    const auto             vk            = variant_keys(type);
    auto position = [&](const std::string &key, int column) -> int {
        if (filament) return filament_options_with_variant.count(key) > 0 ? column : -1;
        if (extruder_page && printer_options_with_variant_1.count(key) == 0) return column;
        // a per-variant option goes only to an extruder with the same drive and the active nozzle's variant
        if (column != source && std::find(targets.begin(), targets.end(), column) == targets.end()) return -1;
        if (!extruders || column < 0 || column >= int(extruders->size())) return -1;
        return cfg.get_index_for_extruder(column + 1, vk.first, ExtruderType(extruders->values[size_t(column)]), active_nozzle, vk.second, stride);
    };
    json reply = variant_state(type, page);
    reply["copied"] = json::array();

    // extruders, or a filament's nozzle variants, in order
    std::vector<int> columns;
    if (filament) {
        const auto *variants = cfg.option<ConfigOptionStrings>("filament_extruder_variant");
        for (int variant = 0; variants != nullptr && variant < int(variants->size()); ++variant) columns.push_back(variant);
    } else if (extruder_page) {
        for (int extruder = 0; extruder < extruder_count(); ++extruder) columns.push_back(extruder);
    } else {
        if (position("", source) < 0) return reply;
        columns.push_back(source);
        for (int extruder : targets)
            if (position("", extruder) >= 0) columns.push_back(extruder);
        std::sort(columns.begin(), columns.end());
    }
    if (columns.size() < 2) return reply;

    // the open page's options that take a column (m_active_page->get_field(key, from + 256))
    std::set<std::string> page_keys;
    for (const PageKey &k : indexed_keys(type, page)) page_keys.insert(k.key);
    // dirty "key#slot" entries per option
    std::map<std::string, std::vector<int>> dirty_slots;
    for (const std::string &opt : presets.current_dirty_options(true))
        if (const size_t n = opt.find('#'); n != std::string::npos) dirty_slots[opt.substr(0, n)].push_back(std::atoi(opt.c_str() + n + 1));
    struct Positions
    {
        std::vector<int> index;   // per column: the option's position, -1 = no value there
    };
    std::map<std::string, Positions>                        positions;
    std::map<std::string, std::unique_ptr<ConfigOptionVectorBase>> origin_of;   // config_origin
    for (const auto &[key, slots] : dirty_slots) {
        const int from = position(key, source);
        if (from < 0 || page_keys.count(key) == 0 || !cfg.has(key)) continue;
        bool dirty = false;
        for (int slot : slots) dirty |= slot >= from && slot < from + stride;
        if (!dirty) continue;
        Positions pos;
        size_t    width = 0;   // values the option needs to hold one for every column
        for (int column : columns) {
            pos.index.push_back(position(key, column));
            if (pos.index.back() >= 0) width = std::max(width, size_t(pos.index.back() + stride));
        }
        std::unique_ptr<ConfigOptionVectorBase> origin(dynamic_cast<ConfigOptionVectorBase *>(cfg.option(key)->clone()));
        if (!origin) continue;
        // a vector shorter than the columns gives the missing ones its first value
        if (origin->size() < width) origin->set_at(origin.get(), width - 1, width - 1);
        const std::vector<std::string> values = origin->vserialize();
        bool changes = false;
        for (int index : pos.index)
            for (int s = 0; index >= 0 && s < stride; ++s) changes |= values[size_t(index + s)] != values[size_t(from + s)];
        if (changes) {
            origin_of[key] = std::move(origin);
            positions[key] = std::move(pos);
        }
    }
    if (origin_of.empty()) {
        reply["info"]       = translate("No modifications need to be copied.");
        reply["info_title"] = translate("Copy parameters");
        return reply;
    }

    // the columns are named by this tab's switch tags; a Bambu dual-nozzle printer's message names its nozzles in a sentence
    const std::vector<std::string> tags = generate_extruder_options(type);
    auto tag_name = [&](int column) {
        const size_t tag = filament ? size_t(column) : size_t(calculate_selection_index_for_extruder(column, active_nozzle));
        return tag < tags.size() ? tags[tag] : "T" + std::to_string(column + 1);
    };
    const bool toolheads    = !filament && has_toolhead_names();
    auto       message_name = [&](int column) { return toolheads ? extruder_display_name(column, ToolHeadNameCase::LowerCase, false) : tag_name(column); };
    int         source_column = 0;
    std::string to_names;
    json        titles = json::array();
    for (int column : columns) {
        if (column == source) source_column = int(titles.size());
        else to_names += (to_names.empty() ? "" : ", ") + message_name(column);
        titles.push_back(tag_name(column));
    }
    const std::string from_name = message_name(source);
    const std::string title     = Slic3r::format(_u8L("Modify parameters of %s"), to_names);
    const std::string header    = toolheads ? Slic3r::format(_u8L("Do you want to modify the following parameters of the %s to that of the %s?"), to_names, from_name)
                                            : Slic3r::format(_u8L("Do you want to copy the following parameters of %1% to %2%?"), from_name, to_names);

    // update_tree(type, config) + update_list(params): one row per option in tab order, grouped by category then group
    struct Row
    {
        json j;
        int  order;
    };
    std::vector<Row> rows;
    for (const auto &[key, origin] : origin_of) {
        std::string label, category, group;
        int         order = INT_MAX;
        settings_option_heading(type, key, label, category, group, order);
        DynamicPrintConfig value_config;
        value_config.set_key_value(key, origin->clone());
        const std::vector<std::string> values = origin->vserialize();
        const Positions               &pos    = positions[key];
        const int                      from   = pos.index[size_t(source_column)];
        json cells     = json::array();
        bool multiline = false;
        for (size_t i = 0; i < columns.size(); ++i) {
            const int index   = pos.index[i];
            bool      differs = false;
            for (int s = 0; index >= 0 && s < stride; ++s) differs |= values[size_t(from + s)] != values[size_t(index + s)];
            json cell = {{"column", int(i)}, {"index", index}};
            if (index >= 0) {
                cell["value"] = std::string(GUI::get_string_value(key + "#" + std::to_string(index), value_config));
                multiline |= cell["value"].get<std::string>().find('\n') != std::string::npos;
            }
            // a target whose value differs gets a ticked box; one that already has the value keeps no box
            if (int(i) != source_column) cell["check"] = differs;
            cells.push_back(std::move(cell));
        }
        json j = {{"key", key}, {"label", label}, {"category", category}, {"group", group}, {"cells", std::move(cells)}};
        if (multiline) j["multiline"] = true;
        if (const ConfigOptionDef *def = print_config_def.get(key); def && def->gui_type == ConfigOptionDef::GUIType::color) j["color"] = true;
        rows.push_back({std::move(j), order});
    }
    std::stable_sort(rows.begin(), rows.end(), [](const Row &x, const Row &y) { return x.order < y.order; });
    std::vector<std::string>                            section_order;
    std::map<std::string, std::vector<std::string>>     groups_of;
    std::map<std::pair<std::string, std::string>, json> rows_of;
    for (const Row &r : rows) {
        const std::string c = r.j["category"], g = r.j["group"];
        if (!groups_of.count(c)) section_order.push_back(c);
        auto &gs = groups_of[c];
        if (std::find(gs.begin(), gs.end(), g) == gs.end()) gs.push_back(g);
        rows_of[{c, g}].push_back(r.j);
    }
    json options = json::array();
    for (const std::string &c : section_order)
        for (const std::string &g : groups_of[c])
            for (const json &r : rows_of[{c, g}]) options.push_back(r);

    json ans = Host::ask({{"kind", "copy_parameters"},
                          {"type", reply["type"]},
                          {"page", page},
                          {"title", title},
                          {"message", header},
                          {"columns", titles},
                          {"source", source_column},
                          {"column_boxes", columns.size() > 2},   // with a single target its column box would repeat the row boxes
                          {"options", options},
                          {"strings", {{"settings", _u8L("Settings")}, {"yes", _u8L("Yes")}, {"no", _u8L("No")}, {"compare", _u8L("Compare the full values")}}}});
    if (ans.value("action", std::string("no")) != "yes") return reply;
    // get_sync_selection: the ticked target cells; no list = every box as the dialog opened (all ticked)
    std::vector<std::pair<std::string, int>> selection;
    if (ans.contains("selected") && ans["selected"].is_array()) {
        for (const json &c : ans["selected"]) {
            const std::string key    = c.value("key", std::string());
            const int         column = c.value("column", -1);
            auto it = positions.find(key);
            if (it == positions.end() || column < 0 || column >= int(columns.size()) || column == source_column) continue;
            const int index = it->second.index[size_t(column)], from = it->second.index[size_t(source_column)];
            bool differs = false;
            const std::vector<std::string> values = origin_of[key]->vserialize();
            for (int s = 0; index >= 0 && s < stride; ++s) differs |= values[size_t(from + s)] != values[size_t(index + s)];
            if (differs) selection.emplace_back(key, index);
        }
    } else {
        for (const json &r : options)
            for (const json &c : r["cells"])
                if (c.value("check", false)) selection.emplace_back(r["key"].get<std::string>(), c["index"].get<int>());
    }
    // config_to_apply: the source's values set at each ticked position, applied as the tab's edits (on_value_change)
    std::map<std::string, std::unique_ptr<ConfigOptionVectorBase>> to_apply;
    for (const auto &[key, index] : selection) {
        const int from = positions[key].index[size_t(source_column)];
        auto     &opt  = to_apply[key];
        if (!opt) opt.reset(dynamic_cast<ConfigOptionVectorBase *>(cfg.option(key)->clone()));
        for (int s = 0; s < stride; ++s) opt->set_at(cfg.option(key), size_t(index + s), size_t(from + s));
    }
    json copied = json::array();
    for (const auto &[key, opt] : to_apply) {
        Core::get().call("config.set", {{"type", reply["type"]}, {"key", key}, {"value", opt->serialize()}});
        copied.push_back(key);
    }
    json out      = variant_state(type, page);
    out["copied"] = copied;
    return out;
}

} // namespace

// the Process tab's switch for the Publish dialog (PublishDialog.cpp's TabPrint stand-in, namespace orca::pub)
namespace pub {
std::vector<std::string> variant_extruder_options(Preset::Type type) { return generate_extruder_options(type); }
void variant_parse_selection(int selection, int &extruder_id, NozzleVolumeType &nozzle_type) { parse_extruder_selection(selection, extruder_id, nozzle_type); }
NozzleVolumeType variant_actual_nozzle_volume_type(Preset::Type type, int extruder_id) { return actual_nozzle_volume_type(type, extruder_id); }
} // namespace pub

// update_all_extruder_variants: every tab's switch (the core has no plate or object tabs with a switch)
void settings_variants_update(int extruder_idx)
{
    for (Preset::Type type : {Preset::TYPE_PRINT, Preset::TYPE_FILAMENT, Preset::TYPE_PRINTER}) update_extruder_variants(type, extruder_idx);
}

// presets_changed: a tab whose preset was loaded rebuilds its switch (Tab::load_current_preset -> update_extruder_variants(-1));
// another printer or extruder count reloads every tab. A nozzle flow change alone reloads nothing (set_extruder_volume_type)
void settings_variants_presets_changed()
{
    PresetBundle &b = bundle();
    static std::string printer, print, filament;
    static int         extruders = -1;
    const std::string  pr = b.printers.get_edited_preset().name, pp = b.prints.get_edited_preset().name, pf = b.filaments.get_edited_preset().name;
    const int          n  = extruder_count();
    if (pr != printer || n != extruders)
        settings_variants_update(-1);
    else {
        if (pp != print) update_extruder_variants(Preset::TYPE_PRINT, -1);
        if (pf != filament) update_extruder_variants(Preset::TYPE_FILAMENT, -1);
    }
    printer = pr, print = pp, filament = pf, extruders = n;
}

// the column a tab's toggles and checks read (TabPrint: the switch's client data; TabFilament::selected_variant_index)
int settings_variant_index(Preset::Type type)
{
    if (type == Preset::TYPE_FILAMENT) return std::max(0, g_filament.selection);
    if (type == Preset::TYPE_PRINT) return switch_target(type).index;
    return 0;
}

static Commands reg({
    {"settings.variant", state},
    {"settings.variant.select", select},
    {"settings.variant.sync", sync},
});

} // namespace orca
