// Settings editing: the option schema, the edited preset's values, value changes and the enable/visible state of
// every option. Print options go through upstream ConfigManipulation (compiled unchanged); the printer and filament
// rules are ports of TabPrinter / TabFilament (slic3r/GUI/Tab.cpp), named after the functions they mirror.
#include "libslic3r/BuildVolume.hpp"
#include <boost/algorithm/string.hpp>
#include <boost/log/trivial.hpp>
#include <cfloat>
#include <boost/format.hpp>

#include "Core.hpp"
#include "Viewport.hpp"
#include "Slicer.hpp"
#include "Host.hpp"
#include "I18n.hpp"
#include "Plater.hpp"
#include "Settings.hpp"
#include "slic3r/plugin/PluginConfig.hpp"
#include "libslic3r/BeltTransform.hpp"
#include "libslic3r/IMEXHelpers.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "libslic3r/PublishSettings.hpp"
#include "slic3r/GUI/ConfigManipulation.hpp"
#include "slic3r/GUI/DeviceCore/DevConfigUtil.h"
#include "slic3r/GUI/MsgDialog.hpp"
#include "slic3r/GUI/I18N.hpp"

using namespace Slic3r;

namespace orca {

static const char *type_str(ConfigOptionType t)
{
    switch (t) {
    case coFloat: return "float"; case coFloats: return "floats";
    case coInt: return "int"; case coInts: return "ints";
    case coString: return "string"; case coStrings: return "strings";
    case coPercent: return "percent"; case coPercents: return "percents";
    case coFloatOrPercent: return "float_or_percent"; case coFloatsOrPercents: return "floats_or_percents";
    case coPoint: return "point"; case coPoints: return "points"; case coPoint3: return "point3";
    case coBool: return "bool"; case coBools: return "bools";
    case coEnum: return "enum"; case coEnums: return "enums";
    case coIntsGroups: return "ints_groups"; case coPointsGroups: return "points_groups";
    default: return "none";
    }
}

static const char *gui_type_str(ConfigOptionDef::GUIType t)
{
    using G = ConfigOptionDef::GUIType;
    switch (t) {
    case G::i_enum_open: return "i_enum_open"; case G::f_enum_open: return "f_enum_open";
    case G::color: return "color"; case G::select_open: return "select_open"; case G::slider: return "slider";
    case G::legend: return "legend"; case G::one_string: return "one_string"; case G::plugin_picker: return "plugin_picker";
    case G::plugin_config: return "plugin_config"; case G::printer_agent_select: return "printer_agent_select";
    default: return "";
    }
}

// T17: 2.5.1 TabPrinter::build_unregular_pages inserts the "Motion ability" page only for a Marlin-like flavor
// (config.get pages_hidden; gcode.placeholders leaves the page out of the Presets group too)
std::vector<std::string> hidden_pages(Preset::Type type, const DynamicPrintConfig &config)
{
    std::vector<std::string> out;
    if (type == Preset::TYPE_PRINTER) {
        auto *fl = config.option<ConfigOptionEnum<GCodeFlavor>>("gcode_flavor");
        const GCodeFlavor f = fl ? fl->value : gcfMarlinLegacy;
        if (!(f == gcfMarlinLegacy || f == gcfMarlinFirmware || f == gcfKlipper || f == gcfRepRapFirmware || f == gcfRepetier))
            out.push_back("Motion ability");
    }
    return out;
}

// every option of print_config_def, translated: what the generated settings pages render
static json schema(const json &)
{
    json out = json::object();
    for (const auto &[key, def] : print_config_def.options) {
        json j = {{"type", type_str(def.type)},
                  {"label", translate(def.label)},
                  {"full_label", translate(def.full_label)},
                  {"category", translate(def.category)},
                  {"tooltip", translate(def.tooltip)},
                  {"sidetext", translate(def.sidetext)},
                  {"mode", def.mode == comSimple ? "simple" : def.mode == comAdvanced ? "advanced" : def.mode == comExpert ? "expert" : "develop"}};
        if (def.min > -FLT_MAX) j["min"] = def.min;
        if (def.max < FLT_MAX) j["max"] = def.max;
        if (def.max_literal != 1) j["max_literal"] = def.max_literal;
        if (def.nullable) j["nullable"] = true;
        if (def.multiline) j["multiline"] = true;
        if (def.full_width) j["full_width"] = true;
        if (def.is_code) j["is_code"] = true;
        if (def.readonly) j["readonly"] = true;
        if (def.height > 0) j["height"] = def.height;
        if (def.gui_type != ConfigOptionDef::GUIType::undefined) j["gui_type"] = gui_type_str(def.gui_type);
        if (key == "printer_agent") {   // TabPrinter::build_fff gives the option its field and its tooltip
            j["gui_type"] = gui_type_str(ConfigOptionDef::GUIType::printer_agent_select);
            j["tooltip"]  = _u8L("Select the network agent implementation for printer communication. Available agents are registered at startup.");
        }
        if (!def.gui_flags.empty()) j["gui_flags"] = def.gui_flags;
        if (!def.ratio_over.empty()) j["ratio_over"] = def.ratio_over;
        if (!def.enum_values.empty()) j["enum_values"] = def.enum_values;
        if (!def.enum_labels.empty()) {
            json labels = json::array();
            for (auto &l : def.enum_labels) labels.push_back(translate(l));
            j["enum_labels"] = labels;
        }
        if (def.default_value) j["default"] = def.default_value->serialize();
        out[key] = std::move(j);
    }
    return out;
}

// value of one option: a string for scalars, a list of element strings for vectors
static json value_json(const ConfigOption *opt)
{
    if (!opt) return nullptr;
    if (opt->is_vector()) return static_cast<const ConfigOptionVectorBase *>(opt)->vserialize();
    // a string as its Field shows it (multi-line G-code with real line breaks), not C-escaped like serialize()
    if (opt->type() == coString) return static_cast<const ConfigOptionString *>(opt)->value;
    return opt->serialize();
}

// -------------------------------------------------------------------------------------------------------------------
// enable / visible state collected from upstream-style toggle_option / toggle_line calls

struct Toggles
{
    json enabled = json::object();   // key or key#idx -> bool
    json visible = json::object();
    json labels  = json::object();
    // iOS (v2.5.0-rc API): upstream's toggles carry why a field is off ("reason", shown as the field's tooltip)
    json reasons = json::object();
    json override_enabled = json::object();   // 2.5.1 Setting Overrides: the check box's own Enable(), per filament override key
    json hidden = json::object();   // OptionStateRegistry::description of a hidden option, shown by the search
    static std::string id(const std::string &key, int idx) { return idx >= 0 && idx < 256 ? key + "#" + std::to_string(idx) : key; }
    // OptionStateRegistry: the last toggle of an option decides; the hidden reason comes before the disabled one
    void field(const std::string &key, bool on, int idx = -1, const std::string &reason = {})
    {
        const std::string k = id(key, idx);
        enabled[k] = on;
        m_off[k]   = on ? std::string() : reason;
        describe(k);
    }
    void line(const std::string &key, bool on, int idx = -1, const std::string &reason = {})
    {
        const std::string k = id(key, idx);
        visible[k]  = on;
        m_hidden[k] = on ? std::string() : reason;
        if (on) hidden.erase(k);
        else hidden[k] = reason.empty() ? _u8L("Hidden by the current configuration.") : (boost::format(_u8L("Hidden: %1%")) % reason).str();
        describe(k);
    }

private:
    std::map<std::string, std::string> m_off, m_hidden;
    void describe(const std::string &k)
    {
        std::string why = m_hidden[k];
        if (const std::string &off = m_off[k]; !off.empty() && off != why) why += (why.empty() ? "" : "\n\n") + off;
        if (why.empty()) reasons.erase(k); else reasons[k] = why;
    }
};

static GUI::ConfigManipulation make_manipulation(Toggles &t, DynamicPrintConfig *config)
{
    return GUI::ConfigManipulation(
        nullptr, [&t](const std::string &k, bool on, int idx, const wxString &why) { t.field(k, on, idx, std::string(why)); },
        [&t](const std::string &k, bool on, int idx, const wxString &why) { t.line(k, on, idx, std::string(why)); }, nullptr, nullptr, nullptr,
        [&t](const std::string &k, const wxString &label, int) { t.labels[k] = std::string(label); });
}

static void reset_option(DynamicPrintConfig &cfg, const char *key, ConfigOption *opt) { cfg.set_key_value(key, opt); }

// ConfigManipulation::show_spiral_mode_settings_dialog for the plate settings (PartPlate::set_spiral_vase_mode)
int show_spiral_mode_settings_dialog(bool is_object_config)
{
    Toggles t;
    return make_manipulation(t, nullptr).show_spiral_mode_settings_dialog(is_object_config);
}

int settings_variant_index(Preset::Type type);   // SettingsVariant.cpp: the column the tab's switch selects

// TabFilament::toggle_options (all pages)
static void toggle_filament(Toggles &t, DynamicPrintConfig *m_config)
{
    PresetBundle *bundle = Core::get().preset_bundle.get();
    const unsigned int variant_index = settings_variant_index(Preset::TYPE_FILAMENT);   // TabFilament::selected_variant_index
    const bool is_BBL_printer = bundle->is_bbl_vendor();
    auto printer_cfg = bundle->printers.get_edited_preset().config;
    auto toggle_option = [&](const std::string &k, bool on, int idx = -1, const wxString &why = {}) { t.field(k, on, idx, std::string(why)); };
    auto toggle_line   = [&](const std::string &k, bool on, int idx = -1, const wxString &why = {}) { t.line(k, on, idx, std::string(why)); };

    // Cooling
    bool has_enable_overhang_bridge_fan = m_config->opt_bool("enable_overhang_bridge_fan", 0);
    for (auto el : {"overhang_fan_speed", "overhang_fan_threshold", "internal_bridge_fan_speed"})
        toggle_option(el, has_enable_overhang_bridge_fan, -1,
                    _L("Enable cooling for overhangs and bridges to edit this setting."));
    toggle_option("dont_slow_down_outer_wall", m_config->opt_bool("slow_down_for_layer_cooling", 0), -1,
                    _L("Enable slowing down for layer cooling to use this setting."));
    const bool initial_layer_fan_speed_enabled = m_config->opt_int("close_fan_the_first_x_layers", 0) <= 0;
    toggle_line("initial_layer_fan_speed", initial_layer_fan_speed_enabled, -1,
                    _L("Set the number of initial layers without cooling to zero to override the first layer fan speed."));
    if (!initial_layer_fan_speed_enabled)
        if (auto *opt = dynamic_cast<const ConfigOptionInts *>(m_config->option("initial_layer_fan_speed")))
            if (std::any_of(opt->values.begin(), opt->values.end(), [](int v) { return v != -1; }))
                reset_option(*m_config, "initial_layer_fan_speed", new ConfigOptionInts(std::vector<int>(opt->values.size(), -1)));
    toggle_line("additional_cooling_fan_speed", printer_cfg.opt_bool("auxiliary_fan"), 256 + variant_index,
                    _L("Enable the auxiliary fan in the printer profile to use this setting."));
    bool support_air_filtration = printer_cfg.opt_bool("support_air_filtration");
    for (auto el : {"activate_air_filtration", "during_print_exhaust_fan_speed", "complete_print_exhaust_fan_speed"})
        toggle_line(el, support_air_filtration, -1,
                    _L("The selected printer does not support air filtration."));
    if (support_air_filtration) {
        bool activate_air_filtration = m_config->opt_bool("activate_air_filtration", 0);
        const wxString air_filtration_reason = _L("Activate air filtration to edit this setting.");
        toggle_option("activate_air_filtration_during_print", activate_air_filtration, -1,
                    air_filtration_reason);
        toggle_option("during_print_exhaust_fan_speed", activate_air_filtration && m_config->opt_bool("activate_air_filtration_during_print", 0), -1,
                    _L("Activate air filtration and enable it during printing to edit the exhaust fan speed."));
        toggle_option("activate_air_filtration_on_completion", activate_air_filtration, -1,
                    air_filtration_reason);
        toggle_option("complete_print_exhaust_fan_speed", activate_air_filtration && m_config->opt_bool("activate_air_filtration_on_completion", 0), -1,
                    _L("Activate air filtration and enable it on completion to edit the exhaust fan speed."));
    }

    // Filament
    bool pa = m_config->opt_bool("enable_pressure_advance", variant_index);
    const wxString pressure_advance_reason = _L("Enable pressure advance to use this setting.");
    toggle_option("pressure_advance", pa, 256 + variant_index,
                    pressure_advance_reason);
    DynamicConfig &proj_cfg = bundle->project_config;
    std::string bed_temp_1st_layer_key;
    if (proj_cfg.has("curr_bed_type"))
        bed_temp_1st_layer_key = get_bed_temp_1st_layer_key(proj_cfg.opt_enum<BedType>("curr_bed_type"));
    const std::vector<std::string> bed_temp_keys = {"supertack_plate_temp_initial_layer", "cool_plate_temp_initial_layer",
                                                    "textured_cool_plate_temp_initial_layer", "eng_plate_temp_initial_layer",
                                                    "textured_plate_temp_initial_layer", "hot_plate_temp_initial_layer"};
    bool support_multi_bed_types = std::find(bed_temp_keys.begin(), bed_temp_keys.end(), bed_temp_1st_layer_key) == bed_temp_keys.end() ||
                                   is_BBL_printer || printer_cfg.opt_bool("support_multi_bed_types");
    for (const auto &key : bed_temp_keys)
        toggle_line(key, support_multi_bed_types || bed_temp_1st_layer_key == key, -1,
                    _L("Select this bed type or enable support for multiple bed types in the printer profile to show its temperature settings."));
    toggle_option("adaptive_pressure_advance", pa, 0,
                    pressure_advance_reason);
    toggle_option("adaptive_pressure_advance_overhangs", pa, 0,
                    pressure_advance_reason);
    bool has_adaptive_pa = m_config->opt_bool("adaptive_pressure_advance", variant_index);
    const wxString adaptive_pressure_advance_reason = _L("Enable pressure advance and adaptive pressure advance to use this setting.");
    toggle_line("adaptive_pressure_advance_overhangs", has_adaptive_pa && pa, 0,
                    adaptive_pressure_advance_reason);
    toggle_line("adaptive_pressure_advance_model", has_adaptive_pa && pa, 0,
                    adaptive_pressure_advance_reason);
    toggle_line("adaptive_pressure_advance_bridges", has_adaptive_pa && pa, 0,
                    adaptive_pressure_advance_reason);
    bool is_pellet_printer = printer_cfg.opt_bool("pellet_modded_printer");
    toggle_line("pellet_flow_coefficient", is_pellet_printer, -1,
                    _L("Enable the pellet printer option in the printer profile to use this setting."));
    toggle_line("filament_diameter", !is_pellet_printer, -1,
                    _L("Filament diameter is unavailable for pellet printers."));
    toggle_line("activate_chamber_temp_control", printer_cfg.opt_bool("support_chamber_temp_control"), -1,
                    _L("The selected printer does not support chamber temperature control."));
    if (m_config->has("volumetric_speed_coefficients"))
        toggle_option("filament_adaptive_volumetric_speed", m_config->opt_string("volumetric_speed_coefficients", variant_index) != "0 0 0 0 0 0", 256 + variant_index,
                    _L("Set nonzero volumetric speed coefficients before enabling adaptive volumetric speed."));

    // Setting Overrides: 2.5.1 TabFilament::update_filament_overrides_page. A box is ticked when its dependency allows it and
    // the filament holds a value (not nil); an unticked field is off with no reason (intentional), a dependency says why.
    // `override_enabled` carries the boxes' own Enable() (m_overrides_options[key]->Enable).
    {
        auto nil_at = [&](const std::string &k, int idx) {
            auto *v = dynamic_cast<const ConfigOptionVectorBase *>(m_config->option(k));
            return !v || v->is_nil(idx < int(v->size()) ? idx : 0);
        };
        auto *len_opt = dynamic_cast<const ConfigOptionVectorBase *>(m_config->option("filament_retraction_length"));
        const int extruder_idx = !len_opt || int(variant_index) >= int(len_opt->size()) ? 0 : int(variant_index);
        const bool have_retract_length = nil_at("filament_retraction_length", extruder_idx) ||
                                         m_config->opt_float("filament_retraction_length", extruder_idx) > 0;
        const std::string retraction_reason = translate("Set the filament retraction length above zero, or use the printer's value, to edit this setting.");
        for (const std::string opt_key : {"filament_retraction_length", "filament_z_hop", "filament_z_hop_types", "filament_retract_lift_above",
                                          "filament_retract_lift_below", "filament_retract_lift_enforce", "filament_retraction_speed",
                                          "filament_deretraction_speed", "filament_retract_restart_extra", "filament_retract_length_toolchange",
                                          "filament_retract_restart_extra_toolchange", "filament_retraction_minimum_travel",
                                          "filament_retract_when_changing_layer", "filament_wipe", "filament_wipe_distance",
                                          "filament_retract_before_wipe", "filament_retract_after_wipe", "filament_long_retractions_when_cut",
                                          "filament_retraction_distances_when_cut"}) {
            if (!m_config->has(opt_key)) continue;
            const bool dependency_enabled = have_retract_length || opt_key == "filament_retraction_length" ||
                                            opt_key == "filament_retract_length_toolchange" || opt_key == "filament_retract_restart_extra_toolchange";
            t.override_enabled[opt_key] = dependency_enabled;
            const bool is_checked = dependency_enabled && !nil_at(opt_key, extruder_idx);
            std::string hidden_reason;
            if (opt_key == "filament_long_retractions_when_cut" || opt_key == "filament_retraction_distances_when_cut") {
                const bool machine_enabled = printer_cfg.has("enable_long_retraction_when_cut") &&
                                             printer_cfg.opt_int("enable_long_retraction_when_cut") == LongRectrationLevel::EnableFilament;
                bool shown = machine_enabled;
                if (opt_key == "filament_long_retractions_when_cut")
                    hidden_reason = translate("The printer profile must allow filament overrides for long retraction when cutting.");
                else {
                    auto *cut = m_config->option<ConfigOptionBools>("filament_long_retractions_when_cut");
                    const bool filament_enabled = cut && extruder_idx < int(cut->values.size()) && cut->values[extruder_idx] == 1;
                    shown = filament_enabled && machine_enabled;
                    hidden_reason = translate("Allow long retraction when cutting in the printer profile and enable it in the filament profile to use this setting.");
                }
                toggle_line(opt_key, shown, extruder_idx + 256, wxString(hidden_reason));
                if (shown) hidden_reason.clear();
                toggle_option(opt_key, is_checked && shown);
            } else
                toggle_option(opt_key, is_checked);
            // OptionStateRegistry::description: the hidden reason, then the disabled one
            std::string why = hidden_reason;
            if (!dependency_enabled) why += (why.empty() ? "" : "\n\n") + retraction_reason;
            if (!why.empty()) t.reasons[opt_key] = why; else t.reasons.erase(opt_key);
        }
        for (const std::string opt_key : {"filament_ironing_flow", "filament_ironing_spacing", "filament_ironing_inset", "filament_ironing_speed"}) {
            if (!m_config->has(opt_key)) continue;
            t.override_enabled[opt_key] = true;
            toggle_option(opt_key, !nil_at(opt_key, extruder_idx));
        }
    }

    // Multimaterial
    const wxString bambu_printer_reason = _L("This setting is unavailable for Bambu Lab printers.");
    toggle_option("filament_minimal_purge_on_wipe_tower", !is_BBL_printer, 256 + variant_index,
                    bambu_printer_reason);
    // 2.5.4: only the Type 1 prime tower reads the filaments' prime volumes, and the hotend change volume only where an
    // extruder holds several nozzles
    const bool  type1_tower         = is_BBL_printer || printer_cfg.opt_enum<WipeTowerType>("wipe_tower_type") == WipeTowerType::Type1;
    const auto *max_nozzle_counts   = printer_cfg.option<ConfigOptionIntsNullable>("extruder_max_nozzle_count");
    const bool  has_multiple_nozzle = max_nozzle_counts != nullptr &&
        std::any_of(max_nozzle_counts->values.begin(), max_nozzle_counts->values.end(),
                    [](int v) { return v > 1 && v != ConfigOptionIntsNullable::nil_value(); });
    toggle_line("filament_prime_volume", type1_tower, -1, _L("Select wipe tower Type 1 in the printer settings to use this setting."));
    toggle_line("filament_prime_volume_nc", type1_tower && has_multiple_nozzle, -1,
                _L("Select wipe tower Type 1 on a printer whose extruder holds more than one nozzle to use this setting."));
    for (auto el : {"filament_loading_speed_start", "filament_loading_speed", "filament_unloading_speed_start", "filament_unloading_speed",
                    "filament_toolchange_delay", "filament_cooling_moves", "filament_cooling_initial_speed", "filament_cooling_final_speed"})
        toggle_option(el, !is_BBL_printer, -1,
                    bambu_printer_reason);
    bool multitool_ramming = m_config->opt_bool("filament_multitool_ramming", variant_index);
    const wxString multitool_ramming_reason = _L("Enable multitool ramming to edit this setting.");
    toggle_option("filament_multitool_ramming_volume", multitool_ramming, 256 + variant_index,
                    multitool_ramming_reason);
    toggle_option("filament_multitool_ramming_flow", multitool_ramming, 256 + variant_index,
                    multitool_ramming_reason);
    bool is_BBL_multi_extruder = is_BBL_printer && printer_cfg.option<ConfigOptionFloats>("nozzle_diameter")->size() > 1;
    toggle_line("long_retractions_when_ec", is_BBL_multi_extruder, 256 + variant_index,
                    _L("This setting requires a Bambu Lab printer with multiple extruders."));
    toggle_line("retraction_distances_when_ec", is_BBL_multi_extruder && m_config->opt_bool("long_retractions_when_ec", variant_index), 256 + variant_index,
                    _L("Use a Bambu Lab printer with multiple extruders and enable long retraction when the extruder changes."));
}

// TabPrinter::toggle_options (FFF, all pages; the Extruder page is reported per extruder as key#<extruder>)
static void toggle_printer(Toggles &t, DynamicPrintConfig *m_config, int mode)
{
    PresetBundle *bundle = Core::get().preset_bundle.get();
    const bool is_BBL_printer = bundle->is_bbl_vendor();
    auto toggle_option = [&](const std::string &k, bool on, int idx = -1, const wxString &why = {}) { t.field(k, on, idx, std::string(why)); };
    auto toggle_line   = [&](const std::string &k, bool on, int idx = -1, const wxString &why = {}) { t.line(k, on, idx, std::string(why)); };
    const bool have_multiple_extruders = true;

    // Basic information
    {
        const auto &printer_cfg = *m_config;
        for (auto el : {"scan_first_layer", "bbl_calib_mark_logo", "bbl_use_printhost"}) toggle_line(el, is_BBL_printer, -1,
                    _L("This setting requires a Bambu Lab printer."));
        for (auto el : {"use_firmware_retraction", "use_relative_e_distances", "support_multi_bed_types", "pellet_modded_printer", "bed_mesh_max",
                        "bed_mesh_min", "bed_mesh_probe_distance", "adaptive_bed_mesh_margin", "thumbnails"})
            toggle_line(el, !is_BBL_printer, -1,
                    _L("This setting is unavailable for Bambu Lab printers."));
        bool gcf_is_marlin_firmware = m_config->option<ConfigOptionEnum<GCodeFlavor>>("gcode_flavor")->value == GCodeFlavor::gcfMarlinFirmware;
        toggle_line("enable_power_loss_recovery", is_BBL_printer || gcf_is_marlin_firmware, -1,
                    _L("Power loss recovery requires a Bambu Lab printer or the Marlin firmware G-code flavor."));
        bool is_belt = m_config->opt_bool("belt_printer");
        const wxString belt_plate_tilt_reason = _L("Build plate tilt is derived from the belt tilt on belt printers.");
        const wxString belt_printer_reason    = _L("Enable belt printer mode to use this setting.");
        toggle_option("build_plate_tilt_x", !is_belt, -1,
                    belt_plate_tilt_reason);
        toggle_option("build_plate_tilt_y", !is_belt, -1,
                    belt_plate_tilt_reason);
        bool expert_or_above = mode >= comExpert;
        toggle_line("belt_printer_infinite_y", is_belt, -1,
                    belt_printer_reason);
        toggle_line("belt_slice_rotation_angle", is_belt, -1,
                    belt_printer_reason);
        toggle_line("belt_slice_rotation", is_belt, -1,
                    belt_printer_reason);
        for (auto el : {"gcode_remap_x", "gcode_remap_y", "gcode_remap_z"}) toggle_line(el, is_belt, -1,
                    belt_printer_reason);
        auto rot_axis = m_config->option<ConfigOptionEnum<BeltRotationAxis>>("belt_slice_rotation")->value;
        toggle_option("belt_slice_rotation_angle", is_belt && rot_axis != BeltRotationAxis::None, -1,
                    _L("Enable belt printer mode and select a belt rotation axis to edit its angle."));
        toggle_line("belt_frame_tilt_decouple", is_belt && expert_or_above, -1,
                    _L("Enable belt printer mode and select Expert or Developer settings visibility to use this setting."));
        toggle_line("belt_frame_tilt_angle", is_belt && expert_or_above && m_config->opt_bool("belt_frame_tilt_decouple"), -1,
                    _L("Enable belt printer mode, select Expert or Developer settings visibility, and decouple the machine frame tilt to edit its angle."));
        toggle_line("belt_support_floor_offset", is_belt, -1,
                    belt_printer_reason);
        toggle_line("parallel_printheads_count", printer_cfg.opt_bool("support_parallel_printheads"), -1,
                    _L("Enable support for parallel printheads to edit their count."));
        const size_t exclusion_extruder_count = bundle->get_printer_extruder_count();
        const BedExcludeVolumeMode exclusion_mode = m_config->opt_enum<BedExcludeVolumeMode>("bed_exclude_volume_mode");
        toggle_option("bed_exclude_area", true);
        toggle_line("bed_exclude_volume_mode", exclusion_extruder_count > 1, -1, _L("Collision volume mode selection requires multiple extruders."));
        toggle_line("bed_exclude_volumes", exclusion_extruder_count <= 1 || exclusion_mode != BedExcludeVolumeMode::PerExtruder, -1,
                    _L("Select a shared collision volume mode or use a single-extruder printer to edit this setting."));
        toggle_line("fan_direction", m_config->opt_bool("auxiliary_fan"), -1, _L("Enable the auxiliary fan to edit its direction."));
        toggle_line("support_air_filtration", !m_config->opt_bool("support_cooling_filter"), -1,
                    _L("Air filtration and the cooling filter are alternative accessories; disable cooling filter support to use air filtration."));
        toggle_line("cooling_filter_enabled", m_config->opt_bool("support_cooling_filter"), -1,
                    _L("Enable cooling filter support in the printer profile to use this setting."));
    }
    // Machine G-code
    {
        std::string printer_type = bundle->printers.get_edited_preset().get_printer_type(bundle);
        toggle_line("wrapping_detection_gcode", DevPrinterConfigUtil::support_wrapping_detection(printer_type), -1,
                    _L("The selected printer does not support wrapping detection."));
    }
    // Multimaterial
    {
        const bool is_belt_printer = m_config->opt_bool("belt_printer");
        toggle_line("enable_belt_purge_tower", is_belt_printer, -1,
                    _L("Enable belt printer mode to use the belt purge tower."));
        const bool supports_wipe_tower_2 = !is_BBL_printer && m_config->opt_enum<WipeTowerType>("wipe_tower_type") == WipeTowerType::Type2;
        toggle_line("wipe_tower_type", !is_BBL_printer && !is_belt_printer, -1,
                    _L("Wipe tower type selection is unavailable for Bambu Lab printers and belt printers."));
        for (auto el : {"enable_filament_ramming", "cooling_tube_retraction", "cooling_tube_length", "parking_pos_retraction", "extra_loading_move",
                        "high_current_on_filament_swap"})
            toggle_option(el, supports_wipe_tower_2, -1,
                    _L("Select wipe tower Type 2 on a non-Bambu printer to use this setting."));
        auto bSEMM = m_config->opt_bool("single_extruder_multi_material");
        if (!bSEMM && m_config->opt_bool("manual_filament_change"))
            reset_option(*m_config, "manual_filament_change", new ConfigOptionBool(false));
        toggle_option("extruders_count", !bSEMM, -1,
                    _L("Extruder count cannot be edited in single extruder multimaterial mode."));
        toggle_option("manual_filament_change", bSEMM, -1,
                    _L("Enable single extruder multimaterial mode to use manual filament changes."));
        toggle_option("purge_in_prime_tower", bSEMM && supports_wipe_tower_2, -1,
                    _L("Enable single extruder multimaterial mode with wipe tower Type 2 on a non-Bambu printer to use this setting."));
        bool is_imex = m_config->opt_bool("is_imex");
        for (auto el : {"imex_gantry_count", "imex_tools_per_gantry", "imex_nozzle_clearance_x", "imex_nozzle_clearance_y", "imex_carriage_margin",
                        "imex_tool_layout", "imex_viz_theme", "imex_firmware_managed_zones"})
            toggle_option(el, is_imex, -1,
                    _L("Enable IDEX/IQEX printer mode to use this setting."));
        t.visible["imex_modes"] = is_imex;   // IMEXModesCtrl::set_applicable: the Modes editor is hidden without IDEX/IQEX
        const size_t extruders_count = m_config->option<ConfigOptionFloats>("nozzle_diameter")->size();
        const wxString tool_change_tower_reason =
            _L("Use multiple extruders with wipe tower Type 2 on a non-Bambu printer and disable single extruder multimaterial mode.");
        toggle_option("tool_change_on_wipe_tower", !bSEMM && supports_wipe_tower_2 && extruders_count > 1, -1,
                    tool_change_tower_reason);
        toggle_option("wait_for_temp_on_wipe_tower", !bSEMM && supports_wipe_tower_2 && extruders_count > 1, -1,
                    tool_change_tower_reason);
    }
    // Extruder pages: one per extruder; i is the extruder (the variant index equals it for single-variant printers)
    const size_t extruders = m_config->option<ConfigOptionFloats>("nozzle_diameter")->size();
    const wxString retraction_reason         = _L("Set retraction length above zero or enable firmware retraction to use this setting.");
    const wxString extruder_geometry_reason  = _L("The extruder printable area and height are fixed by the printer profile.");
    const wxString dual_extruder_reason      = _L("This setting is shown for printers with exactly two extruders.");
    const bool     per_extruder_exclusions   = m_config->opt_enum<BedExcludeVolumeMode>("bed_exclude_volume_mode") == BedExcludeVolumeMode::PerExtruder;
    for (size_t i = 0; i < extruders; ++i) {
        const int variant_index = int(i);
        bool have_retract_length = m_config->opt_float("retraction_length", variant_index) > 0;
        toggle_option("extruder_printable_area", false, i,
                    extruder_geometry_reason);
        toggle_line("extruder_printable_area", bundle->get_printer_extruder_count() == 2, i,
                    dual_extruder_reason);
        toggle_line("extruder_bed_exclude_volumes", bundle->get_printer_extruder_count() > 1 && per_extruder_exclusions, i,
                    _L("Select per-extruder collision volumes on a printer with multiple extruders to edit this setting."));
        toggle_option("extruder_printable_height", false, i, extruder_geometry_reason);
        toggle_line("extruder_printable_height", bundle->get_printer_extruder_count() == 2, i,
                    dual_extruder_reason);
        bool use_firmware_retraction = m_config->opt_bool("use_firmware_retraction");
        toggle_option("retract_length", !use_firmware_retraction, i,
                    _L("Retraction length is controlled by the firmware while firmware retraction is enabled."));
        toggle_option("retraction_minimum_travel", have_retract_length || use_firmware_retraction, i,
                    retraction_reason);
        bool retraction = have_retract_length || use_firmware_retraction;
        for (auto el : {"z_hop", "retract_when_changing_layer"}) toggle_option(el, retraction, i,
                    retraction_reason);
        for (auto el : {"retract_lift_above", "retract_lift_below", "retract_lift_enforce"})
            toggle_option(el, retraction && (m_config->opt_float("z_hop", variant_index) > 0), i,
                    _L("Enable retraction and set Z hop above zero to use this setting."));
        for (auto el : {"retraction_speed", "deretraction_speed", "retract_before_wipe", "retract_after_wipe", "retract_length",
                        "retract_restart_extra", "wipe_distance"})
            toggle_option(el, retraction && !use_firmware_retraction, i,
                    _L("Set retraction length above zero and disable firmware retraction to edit this setting."));
        bool   wipe                = retraction && m_config->opt_bool("wipe", variant_index);
        double retract_before_wipe = m_config->option<ConfigOptionPercents>("retract_before_wipe")->get_at(variant_index);
        double retract_after_wipe  = m_config->option<ConfigOptionPercents>("retract_after_wipe")->get_at(variant_index);
        toggle_option("retract_before_wipe", wipe && !is_approx(retract_after_wipe, 100.), i,
                    _L("Enable retraction and wiping, and set retract after wipe below 100% to edit retract before wipe."));
        toggle_option("retract_after_wipe", wipe && !is_approx(retract_before_wipe, 100.), i,
                    _L("Enable retraction and wiping, and set retract before wipe below 100% to edit retract after wipe."));
        if (use_firmware_retraction && wipe && retract_before_wipe < 100.0) {
            GUI::MessageDialog dialog(nullptr,
                _L("The Retract before wipe option could be only 100% when using the Firmware Retraction mode.\n"
                   "\nShall I set it to 100% in order to enable Firmware Retraction?"),
                _L("Firmware Retraction"), wxICON_WARNING | wxYES | wxNO);
            if (dialog.ShowModal() == wxID_YES) {
                auto w   = static_cast<ConfigOptionBools *>(m_config->option("wipe")->clone());
                auto rbw = static_cast<ConfigOptionPercents *>(m_config->option("retract_before_wipe")->clone());
                for (size_t k = 0; k < w->values.size(); k++) { w->values[k] = false; rbw->values[k] = 100.0; }
                m_config->set_key_value("wipe", w);
                m_config->set_key_value("retract_before_wipe", rbw);
            } else
                m_config->set_key_value("use_firmware_retraction", new ConfigOptionBool(false));
        }
        toggle_option("wipe_distance", wipe, i,
                    _L("Enable retraction and wiping to edit wipe distance."));
        toggle_option("retract_length_toolchange", have_multiple_extruders, i,
                    _L("This setting requires multiple extruders."));
        bool toolchange_retraction = m_config->opt_float("retract_length_toolchange", variant_index) > 0;
        toggle_option("retract_restart_extra_toolchange", have_multiple_extruders && toolchange_retraction, i,
                    _L("Use multiple extruders and set tool change retraction length above zero to edit this setting."));
        toggle_option("long_retractions_when_cut", !use_firmware_retraction && m_config->opt_int("enable_long_retraction_when_cut"), i,
                    _L("Disable firmware retraction and allow long retraction when cutting to use this setting."));
        toggle_line("retraction_distances_when_cut", m_config->opt_bool("long_retractions_when_cut", variant_index), i,
                    _L("Enable long retraction when cutting to edit the retraction distance."));
        toggle_option("travel_slope", m_config->opt_enum("z_hop_types", variant_index) != ZHopType::zhtNormal, i,
                    _L("Select a Z hop type other than Normal to edit travel slope."));
    }
    // Motion ability
    {
        auto gcf = m_config->option<ConfigOptionEnum<GCodeFlavor>>("gcode_flavor")->value;
        const bool gcf_is_marlin_legacy = gcf == GCodeFlavor::gcfMarlinLegacy, gcf_is_marlin_firmware = gcf == GCodeFlavor::gcfMarlinFirmware;
        const bool gcf_is_klipper = gcf == GCodeFlavor::gcfKlipper, gcf_is_reprap_firmware = gcf == GCodeFlavor::gcfRepRapFirmware;
        // 2.5.1: "Keep unsupported motion limits visible so their disabled tooltips explain the firmware requirement."
        toggle_option("machine_max_acceleration_travel", !gcf_is_marlin_legacy && !gcf_is_klipper, 0,
                      _L("Travel acceleration limits are unavailable for the Marlin legacy and Klipper G-code flavors."));
        toggle_option("machine_max_junction_deviation", gcf_is_marlin_firmware, 0, _L("This setting requires the Marlin firmware G-code flavor."));
        bool enable_jerk = !gcf_is_marlin_firmware;
        if (gcf_is_marlin_firmware) {
            const auto *jd = m_config->option<ConfigOptionFloats>("machine_max_junction_deviation");
            enable_jerk = !jd || std::all_of(jd->values.begin(), jd->values.end(), [](double v) { return v == 0.0; });
        }
        for (auto el : {"machine_max_jerk_x", "machine_max_jerk_y", "machine_max_jerk_z", "machine_max_jerk_e"})
            toggle_option(el, enable_jerk, 0, _L("Jerk limits are unavailable while Marlin uses nonzero junction deviation."));
        toggle_option("emit_machine_limits_to_gcode", gcf_is_marlin_legacy || gcf_is_marlin_firmware || gcf_is_reprap_firmware, -1,
                    _L("Emitting machine limits requires the Marlin legacy, Marlin or RepRapFirmware G-code flavor."));
        bool resonance_avoidance = m_config->opt_bool("resonance_avoidance");
        toggle_option("min_resonance_avoidance_speed", resonance_avoidance, -1,
                    _L("Enable resonance avoidance to edit its speed range."));
        toggle_option("max_resonance_avoidance_speed", resonance_avoidance, -1,
                    _L("Enable resonance avoidance to edit its speed range."));
        bool input_shaping_compatible = gcf_is_marlin_firmware || gcf_is_reprap_firmware;
        for (auto is : {"input_shaping_emit", "input_shaping_type", "input_shaping_freq_x", "input_shaping_freq_y", "input_shaping_damp_x", "input_shaping_damp_y"})
            toggle_line(is, input_shaping_compatible, -1,
                    _L("This input shaping setting requires the Marlin or RepRapFirmware G-code flavor."));
        if (input_shaping_compatible) {
            bool emit = m_config->opt_bool("emit_machine_limits_to_gcode");
            toggle_option("input_shaping_emit", emit, -1,
                    _L("Enable emitting machine limits to G-code to emit input shaping settings."));
            bool ise = emit && m_config->opt_bool("input_shaping_emit");
            const wxString input_shaping_reason   = _L("Enable emitting machine limits and input shaping to G-code to edit this setting.");
            const wxString input_shaping_y_reason = _L("Enable emitting machine limits and input shaping to G-code with the Marlin firmware G-code flavor to edit separate Y-axis values.");
            toggle_option("input_shaping_type", ise, -1,
                    input_shaping_reason);
            toggle_option("input_shaping_freq_x", ise, -1,
                    input_shaping_reason);
            toggle_option("input_shaping_freq_y", ise && !gcf_is_reprap_firmware, -1,
                    input_shaping_y_reason);
            toggle_option("input_shaping_damp_x", ise, -1,
                    input_shaping_reason);
            toggle_option("input_shaping_damp_y", ise && !gcf_is_reprap_firmware, -1,
                    input_shaping_y_reason);
        }
    }
}

// TabPrinter::update_fff: values derived from others
static void update_printer_fff(DynamicPrintConfig *m_config)
{
    if (m_config->opt_bool("belt_printer")) {
        auto rot_axis = m_config->option<ConfigOptionEnum<BeltRotationAxis>>("belt_slice_rotation")->value;
        const auto tilt = BeltTransformPipeline::physical_tilt(rot_axis, m_config->opt_float("belt_slice_rotation_angle"));
        if (m_config->opt_float("build_plate_tilt_x") != tilt.tilt_x_deg) m_config->set_key_value("build_plate_tilt_x", new ConfigOptionFloat(tilt.tilt_x_deg));
        if (m_config->opt_float("build_plate_tilt_y") != tilt.tilt_y_deg) m_config->set_key_value("build_plate_tilt_y", new ConfigOptionFloat(tilt.tilt_y_deg));
    }
}

// TabPrint::toggle_options: enum lists that depend on other values
static json enum_restrictions(DynamicPrintConfig *m_config)
{
    json out = json::object();
    PresetBundle *bundle = Core::get().preset_bundle.get();
    auto restrict = [&](const char *key, const std::vector<int> &set) {
        const ConfigOptionDef *def = print_config_def.get(key);
        json vals = json::array();
        for (int i : set) if (i < int(def->enum_values.size())) vals.push_back(def->enum_values[i]);
        out[key] = vals;
    };
    if (m_config->has("support_type")) {
        auto support_type = m_config->opt_enum<SupportType>("support_type");
        restrict("support_style", is_tree(support_type) ? std::vector<int>{smsDefault, smsTreeSlim, smsTreeStrong, smsTreeHybrid, smsTreeOrganic}
                                                        : std::vector<int>{smsDefault, smsGrid, smsSnug});
    }
    if (m_config->has("brim_type")) {
        const auto *belt_opt = bundle->printers.get_edited_preset().config.option<ConfigOptionBool>("belt_printer");
        bool offer = (belt_opt && belt_opt->value) || m_config->opt_enum<BrimType>("brim_type") == btLeadingEdgeOnly;
        const ConfigOptionDef *def = print_config_def.get("brim_type");
        json vals = json::array();
        for (auto &v : def->enum_values) if (v != "leading_edge_only" || offer) vals.push_back(v);
        out["brim_type"] = vals;
    }
    if (m_config->has("wipe_tower_wall_type"))
        restrict("wipe_tower_wall_type", bundle->is_bbl_vendor() ? std::vector<int>{wtwRectangle, wtwRib} : std::vector<int>{wtwRectangle, wtwCone, wtwRib});
    return out;
}

// GUI/Tab.cpp input_shaper_types_for_flavor
static std::vector<InputShaperType> input_shaper_types_for_flavor(GCodeFlavor flavor)
{
    switch (flavor) {
    case GCodeFlavor::gcfKlipper:
        return {InputShaperType::Default, InputShaperType::ZV, InputShaperType::MZV, InputShaperType::ZVD, InputShaperType::EI,
                InputShaperType::TwoHumpEI, InputShaperType::ThreeHumpEI, InputShaperType::Disable};
    case GCodeFlavor::gcfRepRapFirmware:
        return {InputShaperType::Default, InputShaperType::MZV, InputShaperType::ZVD, InputShaperType::ZVDD, InputShaperType::ZVDDD,
                InputShaperType::EI2, InputShaperType::EI3, InputShaperType::DAA, InputShaperType::Disable};
    case GCodeFlavor::gcfMarlinFirmware: return {InputShaperType::ZV, InputShaperType::Disable};
    default: return {InputShaperType::Default, InputShaperType::Disable};
    }
}

// TabPrinter::toggle_options and update_input_shaper_menu: the values two of the printer's lists offer, and the IDEX corner
// names of a one-gantry printer
// PrinterAgentChoice::reload_rows: the built-in agents of NetworkAgentFactory::register_all_agents, in the registry's order
// (by id). The vendor's default agent is stored as "" (GUI_App::canonical_printer_agent_id), so its row carries "", unless
// the preset names it outright.
static void printer_agent_rows(const DynamicPrintConfig &config, json &enums, json &labels)
{
    static const std::pair<const char *, const char *> agents[] = {{"bbl", "Bambu Lab"}, {"crealityprint", "CrealityPrint"},
        {"moonraker", "Moonraker"}, {"orca", "Orca"}, {"qidi", "Qidi"}, {"snapmaker", "Snapmaker"}};
    const std::string stored = config.has("printer_agent") ? config.opt_string("printer_agent") : std::string();
    const std::string fallback = Core::get().preset_bundle->is_bbl_vendor() ? "bbl" : "orca";
    json ids = json::array(), names = json::array();
    for (const auto &[id, name] : agents) {
        ids.push_back(id == fallback && stored != fallback ? "" : id);
        names.push_back(name);
    }
    enums["printer_agent"]  = ids;
    labels["printer_agent"] = names;
}

static void printer_enum_restrictions(DynamicPrintConfig *m_config, json &enums, json &labels)
{
    const ConfigOptionDef *def = print_config_def.get("input_shaping_type");
    json vals = json::array();
    for (InputShaperType is : input_shaper_types_for_flavor(m_config->option<ConfigOptionEnum<GCodeFlavor>>("gcode_flavor")->value))
        if (size_t(is) < def->enum_values.size()) vals.push_back(def->enum_values[size_t(is)]);
    enums["input_shaping_type"] = vals;
    if (m_config->opt_bool("is_imex") && std::max(1, imex_cfg_int(*m_config, "imex_gantry_count")) < 2) {
        enums["imex_tool_layout"]  = {"front-left", "front-right"};
        labels["imex_tool_layout"] = {_u8L("Left"), _u8L("Right")};
    }
}

// The same functions' corrections of a value its list does not offer. The desktop makes them when the page is shown; here
// they come with an edit of that page, so that looking at a printer never marks it as modified.
static void normalize_printer_enums(DynamicPrintConfig *m_config, const std::string &key)
{
    if (key == "gcode_flavor" || key == "emit_machine_limits_to_gcode" || boost::starts_with(key, "input_shaping_")) {
        const auto allowed = input_shaper_types_for_flavor(m_config->option<ConfigOptionEnum<GCodeFlavor>>("gcode_flavor")->value);
        if (std::find(allowed.begin(), allowed.end(), m_config->opt_enum<InputShaperType>("input_shaping_type")) == allowed.end())
            reset_option(*m_config, "input_shaping_type", new ConfigOptionEnum<InputShaperType>(allowed.front()));
    }
    if ((key == "is_imex" || boost::starts_with(key, "imex_")) && m_config->opt_bool("is_imex") &&
        std::max(1, imex_cfg_int(*m_config, "imex_gantry_count")) == 1) {
        const auto corner = imex_cfg_enum<ImexToolLayout>(*m_config, "imex_tool_layout");
        if (corner == ImexToolLayout::RearLeft || corner == ImexToolLayout::RearRight)
            reset_option(*m_config, "imex_tool_layout",
                         new ConfigOptionEnum<ImexToolLayout>(corner == ImexToolLayout::RearLeft ? ImexToolLayout::FrontLeft : ImexToolLayout::FrontRight));
    }
}

// -------------------------------------------------------------------------------------------------------------------

static int current_mode()
{
    const std::string m = Core::get().app_config->get("user_mode");
    return m == "simple" ? comSimple : m == "advanced" ? comAdvanced : m == "develop" ? comDevelop : comExpert;
}

static json config_state(Preset::Type type)
{
    Core &core = Core::get();
    PresetCollection &presets = collection(type);
    Preset &edited = presets.get_edited_preset();
    DynamicPrintConfig *config = &edited.config;

    Toggles t;
    if (type == Preset::TYPE_PRINT) {
        auto cm = make_manipulation(t, config);
        cm.set_is_BBL_Printer(core.preset_bundle->is_bbl_vendor());
        cm.toggle_print_fff_options(config, settings_variant_index(type), true);   // the switch's client data
    } else if (type == Preset::TYPE_FILAMENT)
        toggle_filament(t, config);
    else
        toggle_printer(t, config, current_mode());

    json values = json::object();
    for (const std::string &key : config->keys()) values[key] = value_json(config->option(key));

    json sys_diff = json::array(), dirty = json::array();
    for (auto &k : presets.current_dirty_options(true))
        if (!nozzle_stats_key(k)) dirty.push_back(k);   // T19: session-only, no field (2.5.1 Tab marks nothing)
    for (auto &k : presets.current_different_from_parent_options(true)) sys_diff.push_back(k);
    if (type == Preset::TYPE_PRINTER) {
        // TabPrinter's synthetic "extruders_count": the number of nozzles, dirty / not system like the Tab marks it
        auto count = [](const DynamicPrintConfig &c) { auto *nd = c.option<ConfigOptionFloats>("nozzle_diameter"); return nd ? nd->values.size() : size_t(0); };
        const size_t n = count(*config);
        values["extruders_count"] = std::to_string(n);
        if (n != count(presets.get_selected_preset().config)) dirty.push_back("extruders_count");
        if (const Preset *par = presets.get_selected_preset_parent(); par && n != count(par->config)) sys_diff.push_back("extruders_count");
    }
    const Preset *parent = presets.get_selected_preset_parent();
    json st = {{"type", type == Preset::TYPE_PRINT ? "print" : type == Preset::TYPE_FILAMENT ? "filament" : "printer"},
               {"preset", edited.name},
               {"label", edited.label(false)},
               {"is_system", edited.is_system},
               {"is_default", edited.is_default},
               {"is_user", edited.is_user()},
               {"can_overwrite", edited.can_overwrite()},   // T39: Tab::update_btns_enabling shows Delete for these
               {"project", edited.is_project_embedded},       // T39: SavePresetDialog's initial "Preset Inside Project"
               {"has_parent", parent != nullptr},
               {"parent", parent ? parent->name : ""},
               {"dirty", dirty},
               {"sys_diff", sys_diff},
               {"enabled", t.enabled},
               {"visible", t.visible},
               {"labels", t.labels}, {"reasons", t.reasons}, {"override_enabled", t.override_enabled},
               {"values", values},
               {"mode", current_mode()},
               {"extruders", core.preset_bundle->printers.get_edited_preset().config.option<ConfigOptionFloats>("nozzle_diameter")->size()}};
    st["pages_hidden"] = hidden_pages(type, *config);
    st["hidden"] = t.hidden;   // T50: why a setting is not on its page, for the search
    if (type == Preset::TYPE_PRINT) st["enums"] = enum_restrictions(config);
    if (type == Preset::TYPE_PRINTER) {
        json enums = json::object(), labels = json::object();
        printer_enum_restrictions(config, enums, labels);
        printer_agent_rows(*config, enums, labels);
        st["enums"]       = enums;
        st["enum_labels"] = labels;
    }
    return st;
}

// GUI.cpp change_opt_value, from a string: whole option, or one element of a vector option
// round 6 (Field::get_value): a number field takes a whole number only, "Invalid numeric input." otherwise; a percent
// field a trailing % too; the comma decimal separator is read as a point, as the desktop's fields do
static bool numeric_type(ConfigOptionType t)
{
    switch (t) {
    case coFloat: case coFloats: case coInt: case coInts: case coPercent: case coPercents: case coFloatOrPercent: case coFloatsOrPercents: return true;
    default: return false;
    }
}
static std::string checked_number(std::string s, ConfigOptionType t)
{
    boost::algorithm::trim(s);
    std::replace(s.begin(), s.end(), ',', '.');
    if (s == "nil") return s;   // a nullable option's nil
    std::string n = s;
    const bool pct = t == coPercent || t == coPercents || t == coFloatOrPercent || t == coFloatsOrPercents;
    if (pct && !n.empty() && n.back() == '%') n.pop_back();
    char *end = nullptr;
    if (t == coInt || t == coInts) std::strtol(n.c_str(), &end, 10);
    else std::strtod(n.c_str(), &end);
    // a bad option value: the guard reports it as OCErrorInvalidConfig (contract: guard 5)
    if (n.empty() || !end || end == n.c_str() || *end != '\0') throw BadOptionValueException(_u8L("Invalid numeric input."));
    return s;
}

static void set_value(DynamicPrintConfig &config, const std::string &key, const json &value, int idx)
{
    ConfigSubstitutionContext ctx(ForwardCompatibilitySubstitutionRule::Disable);
    ConfigOption *opt = config.option(key);
    if (!opt) throw CommandError("unknown option " + key);
    const bool numeric = numeric_type(opt->type());
    if (value.is_array()) {   // a whole vector as elements
        std::vector<std::string> v;
        for (auto &e : value) v.push_back(numeric ? checked_number(e.get<std::string>(), opt->type()) : e.get<std::string>());
        std::string s = opt->type() == coStrings ? escape_strings_cstyle(v) : boost::algorithm::join(v, ",");
        config.set_deserialize_strict(key, s);
    } else if (opt->is_vector() && idx >= 0) {
        auto *vec = static_cast<ConfigOptionVectorBase *>(opt);
        std::vector<std::string> v = vec->vserialize();
        if (size_t(idx) >= v.size()) v.resize(idx + 1, v.empty() ? std::string() : v.back());
        v[idx] = numeric ? checked_number(value.get<std::string>(), opt->type()) : value.get<std::string>();
        std::string s = opt->type() == coStrings ? escape_strings_cstyle(v) : boost::algorithm::join(v, ",");
        config.set_deserialize_strict(key, s);
    } else if (opt->type() == coString)
        static_cast<ConfigOptionString *>(opt)->value = value.get<std::string>();   // as the Field gives it
    else
        config.set_deserialize_strict(key, numeric && !opt->is_vector() ? checked_number(value.get<std::string>(), opt->type()) : value.get<std::string>());
}

static json config_get(const json &a) { return config_state(preset_type(str_arg(a, "type"))); }

// TabPrinter::extruders_count_changed + on_value_change("extruders_count"): the printer's per-extruder options resized,
// one extruder left clears the plates' filament maps (PartPlate::on_extruder_count_changed), and on a multi-tool printer
// the filament list follows (one filament per extruder)
static void change_extruders_count(int n)
{
    PresetBundle &bundle = *Core::get().preset_bundle;
    const DynamicPrintConfig &printer = bundle.printers.get_edited_preset().config;
    if (n == int(printer.option<ConfigOptionFloats>("nozzle_diameter")->values.size())) {
        if (n == 1 && bundle.project_config.option<ConfigOptionFloats>("flush_volumes_matrix")->values.size() > 1)
            bundle.update_multi_material_filament_presets();
        return;
    }
    bundle.on_extruders_count_changed(n);
    if (n < 2) {
        if (auto *map = bundle.project_config.option<ConfigOptionInts>("filament_map")) std::fill(map->values.begin(), map->values.end(), 1);
        for (auto &plate : Plater::get().plates) {
            plate.config.erase("filament_map");
            plate.config.option<ConfigOptionEnum<FilamentMapMode>>("filament_map_mode", true)->value = FilamentMapMode::fmmAutoForFlush;
        }
    }
    Plater::get().changed();
    if (printer.opt_bool("single_extruder_multi_material")) return;
    size_t physical = bundle.num_physical_filaments();
    while (physical != size_t(n)) {
        bundle.set_num_filaments(unsigned(physical < size_t(n) ? physical + 1 : physical - 1),
                                 physical < size_t(n) ? next_filament_color() : std::string());
        const size_t updated = bundle.num_physical_filaments();
        if (updated == physical) break;
        physical = updated;
    }
}

// Field change -> Tab::on_value_change -> Tab::update (TabPrint / TabFilament / TabPrinter)
static json config_set(const json &a)
{
    Core &core = Core::get();
    Preset::Type type = preset_type(str_arg(a, "type"));
    PresetCollection &presets = collection(type);
    DynamicPrintConfig *m_config = &presets.get_edited_preset().config;
    const std::string key = str_arg(a, "key");
    const int idx = a.value("index", -1);
    if (type == Preset::TYPE_PRINTER && key == "extruders_count") {
        change_extruders_count(std::clamp(std::stoi(a["value"].is_string() ? a["value"].get<std::string>() : a["value"].dump()), 1, int(MAXIMUM_EXTRUDER_NUMBER)));
        presets.update_dirty();
        core.invalidate_full_config();
        presets_changed();
        Host::event("presets", presets_state());
        return config_state(type);
    }
    if (type == Preset::TYPE_PRINTER && a["value"].is_string() &&
        (key == "bed_exclude_area" || key == "bed_exclude_volumes" || key == "extruder_bed_exclude_volumes")) {
        // TextCtrl::get_value_by_opt_type (Field.cpp) and Tab::on_value_change: collision volume syntax
        const std::string definition = a["value"].get<std::string>();
        const std::string invalid = "Invalid collision volume format. Use XxY, XxY, ... or ZMIN..ZMAX;XxY, XxY, ... and separate multiple volumes with |.";
        if (key != "bed_exclude_area") {
            if (!is_valid_bed_exclude_volumes_string(definition, std::numeric_limits<double>::max())) throw CommandError(translate(invalid));
        } else if (is_bed_exclusion_volume_syntax(definition)) {
            // the bed area's points can't store it: offer to add it to the collision volumes, the area keeps its value
            if (!is_valid_bed_exclude_volumes_string(definition, m_config->opt_float("printable_height"))) throw CommandError(translate(invalid));
            GUI::MessageDialog dlg(nullptr, translate("This definition contains collision-volume syntax. Add it to the toolhead collision volumes for G-code checking and travel avoidance? The existing excluded bed area will be preserved."),
                                   translate("Add collision volumes"), wxICON_QUESTION | wxYES | wxNO);
            if (dlg.ShowModal() != wxID_YES) return config_state(type);
            append_bed_exclude_volumes(*m_config, definition);
            presets.update_dirty();
            core.invalidate_full_config();
            invalidate_plate_slices();
            presets_changed();
            Host::event("presets", presets_state());
            schedule_auto_reslice_if_needed();
            return config_state(type);
        }
    }
    if (!a.value("saved_value", false)) set_value(*m_config, key, a["value"], idx);   // true: a plugin's write, in place already

    if (type == Preset::TYPE_PRINTER && key == "bed_exclude_volume_mode" &&
        m_config->opt_enum<BedExcludeVolumeMode>(key) == BedExcludeVolumeMode::PerExtruder) {
        // every nozzle starts from the shared definition
        const auto  *per_extruder = m_config->option<ConfigOptionStrings>("extruder_bed_exclude_volumes");
        const auto  *shared       = m_config->option<ConfigOptionString>("bed_exclude_volumes");
        const size_t count        = m_config->option<ConfigOptionFloats>("nozzle_diameter")->size();
        const bool   empty        = !per_extruder || std::all_of(per_extruder->values.begin(), per_extruder->values.end(),
                                                                 [](const std::string &e) { return e.empty(); });
        if (empty && shared && count > 0) {
            const bool valid = is_valid_bed_exclude_volumes_string(shared->value, std::numeric_limits<double>::max());
            m_config->set_key_value("extruder_bed_exclude_volumes", new ConfigOptionStrings(std::vector<std::string>(count, valid ? shared->value : std::string())));
        }
    }

    Toggles t;
    auto cm = make_manipulation(t, m_config);
    cm.set_is_BBL_Printer(core.preset_bundle->is_bbl_vendor());

    // Tab::on_value_change (the parts that change values)
    // the preset's "plugins" manifest follows a plugin picker, so full_config() and save_to_json() find resolved
    // "name;uuid;capability" references; the overrides of a capability no longer referenced are dropped
    if (const ConfigOptionDef *opt_def = m_config->def()->get(key); opt_def && opt_def->is_plugin_backed()) {
        m_config->update_plugin_manifest();
        prune_stale_plugin_overrides(*m_config, Preset::plugin_overrides_key(type));
    }
    bool presets_follow = false;
    if (type == Preset::TYPE_PRINTER && key == "single_extruder_multi_material") {
        // TabPrinter::build_fff: with it on, one extruder is left; off drops "Purge in prime tower"
        const bool semm = m_config->opt_bool(key);
        if (!semm) m_config->set_key_value("purge_in_prime_tower", new ConfigOptionBool(false));
        const int count = int(m_config->option<ConfigOptionFloats>("nozzle_diameter")->values.size());
        change_extruders_count(semm ? 1 : count);
        core.preset_bundle->update_compatible(PresetSelectCompatibleType::Never);
        presets_follow = true;
    }
    if (type == Preset::TYPE_PRINTER && key == "nozzle_diameter" && idx >= 0 && m_config->opt_bool("single_extruder_multi_material") &&
        !core.preset_bundle->is_bbl_vendor()) {
        // TabPrinter::build_unregular_pages: the filaments share one nozzle, so its diameter is the same in every column
        std::vector<double> &diameters = m_config->option<ConfigOptionFloats>("nozzle_diameter")->values;
        const size_t other = idx == 0 ? 1 : 0;
        if (diameters.size() > 1 && size_t(idx) < diameters.size() && std::fabs(diameters[other] - diameters[idx]) > EPSILON) {
            GUI::MessageDialog dlg(nullptr, translate("This is a single extruder multi-material printer, diameters of all extruders will be set to the new value. Do you want to proceed?"),
                                   translate("Nozzle diameter"), wxICON_WARNING | wxYES_NO);
            if (dlg.ShowModal() == wxID_YES) std::fill(diameters.begin(), diameters.end(), double(diameters[idx]));
            else diameters[idx] = diameters[other];
        }
    }
    if (type == Preset::TYPE_PRINTER && idx >= 0 && (key == "min_layer_height" || key == "max_layer_height") && core.preset_bundle->is_bbl_vendor() &&
        core.preset_bundle->get_printer_extruder_count() > 1) {
        // a Bambu Lab printer's nozzles keep one layer height range
        std::vector<double> &heights = m_config->option<ConfigOptionFloats>(key)->values;
        if (size_t(idx) < heights.size()) std::fill(heights.begin(), heights.end(), double(heights[idx]));
    }
    if ((key == "parallel_printheads_count" || key == "parallel_printheads_bed_exclude_areas") && m_config->opt_bool("support_parallel_printheads"))
        if (const int count = m_config->opt_int("parallel_printheads_count"); count > 0) {
            // the excluded bed area follows the number of printheads
            const auto *areas = m_config->option<ConfigOptionStrings>("parallel_printheads_bed_exclude_areas");
            const std::string area = areas && size_t(count - 1) < areas->values.size() ? areas->values[size_t(count - 1)] : std::string();
            if (auto *exclude = m_config->option("bed_exclude_area")) exclude->deserialize(area);
        } else if (auto *exclude = m_config->option("bed_exclude_area"))
            exclude->deserialize("");
    if (key == "pellet_flow_coefficient")
        m_config->set_key_value("filament_diameter", new ConfigOptionFloats{Preset::convert_pellet_flow_to_filament_diameter(m_config->opt_float("pellet_flow_coefficient", 0))});
    if (key == "filament_diameter")
        m_config->set_key_value("pellet_flow_coefficient", new ConfigOptionFloats{Preset::convert_filament_diameter_to_pellet_flow(m_config->opt_float("filament_diameter", 0))});
    auto ask_keep = [&](const char *msg, const char *opt, bool restore) {
        GUI::MessageDialog dlg(nullptr, translate(msg), translate("Warning"), wxICON_WARNING | wxYES | wxNO);
        if (dlg.ShowModal() == wxID_NO) m_config->set_key_value(opt, new ConfigOptionBool(restore));
    };
    if (key == "enable_prime_tower" && m_config->has("timelapse_type")) {
        const bool on = m_config->opt_bool("enable_prime_tower");
        bool timelapse_enabled = m_config->opt_enum<TimelapseType>("timelapse_type") == TimelapseType::tlSmooth;
        bool enable_wrapping = m_config->opt_bool("enable_wrapping_detection");
        if (!on) {
            auto *mnc = core.preset_bundle->printers.get_edited_preset().config.option<ConfigOptionIntsNullable>("extruder_max_nozzle_count");
            if (mnc && std::any_of(mnc->values.begin(), mnc->values.end(), [](int v) { return v > 1 && v != ConfigOptionIntsNullable::nil_value(); }))
                ask_keep("Prime tower is required for nozzle changing. There may be flaws on the model without prime tower. Are you sure you want to disable prime tower?", "enable_prime_tower", true);
        }
        if (!m_config->opt_bool("enable_prime_tower") && (timelapse_enabled || enable_wrapping)) {
            if (timelapse_enabled)
                ask_keep("A prime tower is required for smooth timelapse mode. There may be flaws on the model without a prime tower. Are you sure you want to disable the prime tower?", "enable_prime_tower", true);
            if (enable_wrapping && !m_config->opt_bool("enable_prime_tower"))
                ask_keep("A prime tower is required for clumping detection. There may be flaws on the model without prime tower. Are you sure you want to disable prime tower?", "enable_prime_tower", true);
        }
        if (m_config->opt_bool("enable_prime_tower") && on && m_config->opt_bool("precise_z_height"))
            ask_keep("Enabling both precise Z height and the prime tower may cause slicing errors. Do you still want to enable?", "enable_prime_tower", false);
    }
    if (key == "enable_wrapping_detection" && m_config->opt_bool("enable_wrapping_detection") && !m_config->opt_bool("enable_prime_tower"))
        ask_keep("A prime tower is required for clumping detection. There may be flaws on the model without prime tower. Do you still want to enable clumping detection?", "enable_wrapping_detection", false);
    if (key == "precise_z_height" && m_config->opt_bool("precise_z_height") && m_config->has("enable_prime_tower") && m_config->opt_bool("enable_prime_tower"))
        ask_keep("Enabling both precise Z height and the prime tower may cause slicing errors. Do you still want to enable precise Z height?", "precise_z_height", false);

    // TabPrinter / TabFilament::on_value_change: retract before + after wipe <= 100 %
    if (idx >= 0 && (key == "retract_after_wipe" || key == "retract_before_wipe" || key == "filament_retract_after_wipe" || key == "filament_retract_before_wipe")) {
        const std::string prefix = boost::starts_with(key, "filament_") ? "filament_" : "";
        auto *before = m_config->option<ConfigOptionPercents>(prefix + "retract_before_wipe");
        auto *after  = m_config->option<ConfigOptionPercents>(prefix + "retract_after_wipe");
        if (before && after && !before->is_nil(idx) && !after->is_nil(idx)) {
            before->values[idx] = std::clamp(before->values[idx], 0., 100.);
            after->values[idx]  = std::clamp(after->values[idx], 0., 100.);
            if (after->values[idx] > 100. - before->values[idx]) after->values[idx] = 100. - before->values[idx];
        }
    }

    // Tab::update
    if (type == Preset::TYPE_PRINT) {
        if (!cm.is_initialized_support_material_overhangs_queried()) {
            const Preset &sel = presets.get_selected_preset();
            cm.initialize_support_material_overhangs_queried(!sel.is_system && !sel.is_dirty && m_config->opt_bool("enable_support") &&
                                                             !m_config->opt_bool("detect_overhang_wall"));
        }
        cm.update_print_fff_config(m_config, true, false);
    } else if (type == Preset::TYPE_FILAMENT) {
        cm.check_filament_max_volumetric_speed(m_config);
        cm.check_filament_ironing_spacing(m_config);
        if (key == "nozzle_temperature" || key == "nozzle_temperature_range_low" || key == "nozzle_temperature_range_high")
            cm.check_nozzle_temperature_range(m_config, settings_variant_index(type));
        if (key == "nozzle_temperature_initial_layer")
            cm.check_nozzle_temperature_initial_layer_range(m_config, settings_variant_index(type));
        if (key == "chamber_temperatures" || key == "chamber_temperature")
            cm.check_chamber_temperature(m_config);
        if (key == "adaptive_pressure_advance_model")
            cm.check_adaptive_pressure_advance_model(m_config, settings_variant_index(type));   // selected_variant_index
    } else {
        normalize_printer_enums(m_config, key);
        update_printer_fff(m_config);
    }

    presets.update_dirty();
    core.invalidate_full_config();
    // round 5b: the plates need a new slice, except for a printer's connection (PhysicalPrinterDialog's keys), which
    // leaves the G-code as it is (Print::apply ignores it on the desktop)
    static const std::set<std::string> connection = {"host_type", "print_host", "print_host_webui", "printhost_apikey",
        "printhost_authorization_type", "printhost_cafile", "printhost_password", "printhost_port", "printhost_user",
        "bbl_use_print_host_webui", "flashforge_serial_number", "printhost_ssl_ignore_revoke", "printer_agent"};
    if (!connection.count(key)) invalidate_plate_slices();
    if (presets_follow) presets_changed();   // sends "presets"
    else if (type == Preset::TYPE_PRINTER && (key == "nozzle_diameter" || key == "printer_agent"))   // T69: the sync button follows the agent
        Host::event("presets", presets_state());
    schedule_auto_reslice_if_needed();   // Plater::on_config_change
    // the overhang tint's angle follows the edited preset (GLVolumeCollection::render re-reads it every frame)
    if (key == "support_threshold_angle" || key == "support_type") Viewport::get().update_view_presets();
    return config_state(type);
}

// the "reset to system value" / "reset to saved value" buttons of a row (Tab::on_roll_back_value)
static json config_reset(const json &a)
{
    Preset::Type type = preset_type(str_arg(a, "type"));
    PresetCollection &presets = collection(type);
    const std::string key = str_arg(a, "key");
    const bool to_system = a.value("to", "saved") == "system";
    const Preset *ref = to_system ? presets.get_selected_preset_parent() : &presets.get_selected_preset();
    if (!ref) throw CommandError("no reference preset");
    std::string base = key.substr(0, key.find('#'));
    DynamicPrintConfig &cfg = presets.get_edited_preset().config;
    if (const ConfigOption *src = ref->config.option(base)) {
        if (key.find('#') != std::string::npos && src->is_vector()) {
            int idx = std::stoi(key.substr(key.find('#') + 1));
            static_cast<ConfigOptionVectorBase *>(cfg.option(base))->set_at(src, idx, idx);
        } else
            cfg.set_key_value(base, src->clone());
    }
    presets.update_dirty();
    Core::get().invalidate_full_config();
    invalidate_plate_slices();   // round 5b
    return config_state(type);
}

static json set_mode(const json &a)
{
    Core::get().app_config->set("user_mode", str_arg(a, "mode"));
    Core::get().app_config->save();
    return true;
}

// lists the generated layout expands at run time (gen_settings_layout.py RUNTIME_LISTS)
static json layout_lists(const json &)
{
    auto keys = [](const std::vector<PublishablePrinterOption> &v) {
        json a = json::array();
        for (auto &o : v) a.push_back(o.key);
        return a;
    };
    return {{"publishable_printer_retraction_options", keys(publishable_printer_retraction_options())},
            {"publishable_printer_z_hop_options", keys(publishable_printer_z_hop_options())}};
}

// ---------------------------------------------------------------------------------------------------------------
// Objects mode: the settings of one object / part / modifier (TabPrintObject / TabPrintPart, TabPrintModel): the
// process config with the item's overrides applied, limited to the keys such an item can override; a change is
// stored in the item's ModelConfig, "reset to system value" removes the override.

// a height range of an object ({"obj", "range": [min, max]}): TabPrintLayer
static bool is_layer_item(const json &a) { return a.contains("range") && a["range"].is_array(); }
static t_layer_height_range layer_range(const json &a) { return {a["range"][0].get<double>(), a["range"][1].get<double>()}; }

static ModelConfig *item_config(const json &a, bool &is_part)
{
    Model &m = Plater::get().model();
    int o = a.at("obj"), v = a.value("vol", -1);
    if (o < 0 || o >= int(m.objects.size())) throw CommandError("bad object");
    if (is_layer_item(a)) {
        is_part = true;   // a layer range overrides region options like a part
        auto &ranges = m.objects[o]->layer_config_ranges;
        auto it = ranges.find(layer_range(a));
        if (it == ranges.end()) throw CommandError("bad height range");
        return &it->second;
    }
    is_part = v >= 0;
    if (is_part) return &m.objects[o]->volumes.at(v)->config;
    return &m.objects[o]->config;
}

// D61: the items a settings command is for: one ({"obj", "vol"?, "range"?}), or several chosen together ("items": a list of
// those) as ObjectSettings::update_settings_list allows them: objects, or parts / height ranges of one object
struct ItemSelection
{
    std::vector<json>          at;    // each item's own arguments
    std::vector<ModelConfig *> own;   // each item's own values, in the same order
    bool is_part = false, is_layer = false;
};

static ItemSelection selected_items(const json &a)
{
    ItemSelection s;
    auto add = [&s](const json &at) {
        bool is_part = false;
        ModelConfig *own = item_config(at, is_part);
        const bool is_layer = is_layer_item(at);
        if (s.own.empty()) {
            s.is_part = is_part;
            s.is_layer = is_layer;
        } else if (is_part != s.is_part || is_layer != s.is_layer)
            throw CommandError("the items are not of one kind");
        else if (is_part && at.at("obj") != s.at.front().at("obj"))
            throw CommandError("the items are not of one object");
        if (std::find(s.own.begin(), s.own.end(), own) != s.own.end()) return;
        s.at.push_back(at);
        s.own.push_back(own);
    };
    if (a.contains("items") && a["items"].is_array() && !a["items"].empty())
        for (const json &at : a["items"]) add(at);
    else
        add(a);
    return s;
}

static std::vector<std::string> item_keys(bool is_part, bool is_layer = false)
{
    // TabPrintModel: intersect(Preset::print_options(), keys); TabPrintLayer: layer_height + the region keys
    std::vector<std::string> keys = PrintRegionConfig().keys();
    if (is_layer) keys.push_back("layer_height");
    if (!is_part) { auto ok = PrintObjectConfig().keys(); keys.insert(keys.end(), ok.begin(), ok.end()); }
    const auto &po = Preset::print_options();
    std::vector<std::string> out;
    for (auto &k : keys) if (std::find(po.begin(), po.end(), k) != po.end()) out.push_back(k);
    std::sort(out.begin(), out.end());
    return out;
}

// round 6: ObjectList's setting categories, GUI_Factories.cpp's SettingsFactory tables and get_all_visible_options copied
// unchanged from upstream (ObjSettings.inc, regenerated on every sync)
struct SimpleSettingData
{
    std::string name;
    std::string label;
    int         priority;
};
class SettingsFactory
{
public:
    static std::map<std::string, std::vector<SimpleSettingData>> OBJECT_CATEGORY_SETTINGS;
    static std::map<std::string, std::vector<SimpleSettingData>> PART_CATEGORY_SETTINGS;
    static std::map<std::string, std::vector<SimpleSettingData>> get_all_visible_options(const bool is_part);
};
#include "slic3r/GUI/ObjSettings.inc"

// one value for each nozzle variant (print_options_with_variant): an item may override it for some nozzles only
static const ConfigOptionVectorBase *variant_vector(const std::string &key, const ConfigOption *opt)
{
    return print_options_with_variant.count(key) ? dynamic_cast<const ConfigOptionVectorBase *>(opt) : nullptr;
}

// the column of an item's per-nozzle value that covers nozzle i: a value with one column covers every nozzle
// (set_variant_override), a nil column none (-1)
static int own_column(const ConfigOptionVectorBase &own, size_t i)
{
    const size_t c = own.size() == 1 ? 0 : i;
    return c < own.size() && !own.is_nil(c) ? int(c) : -1;
}

// TabPrintModel::update_model_config: an item's own values over its parent's, nozzle by nozzle for the per-nozzle ones
static void apply_item_config(DynamicPrintConfig &config, const ModelConfig &own)
{
    for (const std::string &k : own.keys()) {
        const auto *from = variant_vector(k, own.option(k));
        auto       *to   = from ? dynamic_cast<ConfigOptionVectorBase *>(config.option(k)) : nullptr;
        if (!to || to->empty()) {
            config.apply_only(own.get(), {k}, true);
            continue;
        }
        for (size_t i = 0; i < to->size(); ++i)
            if (const int c = own_column(*from, i); c >= 0) to->set_at(from, i, size_t(c));
    }
}

// the values an item starts from: the process preset's, for a part or a range with its object's over them
static DynamicPrintConfig item_parent_config(const json &a, bool is_part)
{
    DynamicPrintConfig config = Core::get().preset_bundle->prints.get_edited_preset().config;
    if (is_part) apply_item_config(config, Plater::get().model().objects[a.at("obj").get<int>()]->config);
    return config;
}

// TabPrintModel::update_model_config: the parent tab's config, then the items' own values (a part shows its object's values
// as its defaults). Where several items do not all print with the same value (m_null_keys, here "mixed": "key", or "key#i"
// for one nozzle), it is that of the last item that differs from the parent (diff_config), so that the checks and the
// options depending on it see a value in use; apply_null_fff_config then has its own for a few keys
static DynamicPrintConfig items_config(const ItemSelection &s, const std::vector<std::string> &keys, std::vector<std::string> *mixed = nullptr)
{
    const DynamicPrintConfig parent = item_parent_config(s.at.front(), s.is_part);
    DynamicPrintConfig config = parent;
    apply_item_config(config, *s.own.front());
    if (s.own.size() < 2) return config;
    const DynamicPrintConfig first = config;
    DynamicPrintConfig diff = parent;                       // diff_config over the parent
    std::set<std::string> plain;                            // the mixed keys without a nozzle
    std::set<std::pair<std::string, size_t>> columns;       // the mixed nozzles of the others
    for (const ModelConfig *local : s.own) {
        DynamicPrintConfig item = parent;
        apply_item_config(item, *local);
        for (const std::string &k : keys) {
            const ConfigOption *x = first.option(k), *y = item.option(k), *up = parent.option(k);
            if (!x || !y || !up) continue;
            const auto *vx = variant_vector(k, x), *vy = variant_vector(k, y), *vp = variant_vector(k, up);
            if (vx && vy && vp && vx->nullable() && vx->size() == vy->size() && vx->size() == vp->size()) {
                if (*x == *y && *y == *up) continue;
                const std::vector<std::string> sx = vx->vserialize(), sy = vy->vserialize(), sp = vp->vserialize();
                for (size_t i = 0; i < sy.size(); ++i) {
                    if (sy[i] != sp[i]) static_cast<ConfigOptionVectorBase *>(diff.option(k))->set_at(vy, i, i);
                    if (sy[i] != sx[i]) columns.emplace(k, i);
                }
            } else {
                if (*y != *up) diff.apply_only(item, {k}, true);
                if (*y != *x) plain.insert(k);
            }
        }
    }
    const std::vector<std::string> null_keys(plain.begin(), plain.end());
    config.apply_only(diff, null_keys, true);
    for (const auto &[k, i] : columns) static_cast<ConfigOptionVectorBase *>(config.option(k))->set_at(diff.option(k), i, i);
    std::map<ObjectBase *, ModelConfig *> own;   // only the values are read (update_settings_list casts a range the same way)
    for (ModelConfig *c : s.own) own.emplace(reinterpret_cast<ObjectBase *>(c), c);
    Toggles t;
    make_manipulation(t, &config).apply_null_fff_config(&config, null_keys, own);
    if (mixed) {
        *mixed = null_keys;
        for (const auto &[k, i] : columns) mixed->push_back(k + "#" + std::to_string(i));
        std::sort(mixed->begin(), mixed->end());
    }
    return config;
}

// TabPrintModel::on_value_change / on_roll_back_value for one nozzle: only column idx of the item's own value is set
// from columns, or goes back to nil (inherited); the key goes once no column is left
static void set_own_column(ModelConfig &own, const std::string &key, const ConfigOptionVectorBase &columns, size_t idx, bool set)
{
    const auto *old = own.has(key) ? variant_vector(key, own.option(key)) : nullptr;
    std::unique_ptr<ConfigOptionVectorBase> vec(static_cast<ConfigOptionVectorBase *>((old && !old->empty() ? *old : columns).clone()));
    if (old && !old->empty())
        vec->resize(columns.size());
    else
        for (size_t i = 0; i < vec->size(); ++i) vec->set_at_to_nil(i);
    if (set)
        vec->set_at(&columns, idx, idx);
    else
        vec->set_at_to_nil(idx);
    if (vec->is_nil())
        own.erase(key);
    else
        own.set_key_value(key, vec.release());
}

static json item_state(const json &a)
{
    Core &core = Core::get();
    const ItemSelection items = selected_items(a);
    const std::vector<std::string> keys = item_keys(items.is_part, items.is_layer);
    std::vector<std::string> mixed;
    DynamicPrintConfig config = items_config(items, keys, &mixed);
    Toggles t;
    auto cm = make_manipulation(t, &config);
    cm.set_is_BBL_Printer(core.preset_bundle->is_bbl_vendor());
    cm.toggle_print_fff_options(&config, settings_variant_index(Preset::TYPE_PRINT), false);
    json values = json::object(), overridden = json::array();
    for (const std::string &k : keys)
        if (const ConfigOption *opt = config.option(k)) values[k] = value_json(opt);
    json overrides = json::array();   // round 6: the item's own keys with their labels (the object list's settings item)
    std::set<std::string> own_keys, own_ids;   // m_all_keys: what any of the items has its own value for
    for (const ModelConfig *local : items.own)
        for (const std::string &k : local->keys()) {
            if (!std::binary_search(keys.begin(), keys.end(), k)) continue;
            const auto *own = variant_vector(k, local->option(k)), *all = own ? variant_vector(k, config.option(k)) : nullptr;
            if (all && own->nullable()) {   // variant_keys: "key#i" for each nozzle the item has its own value for
                for (size_t i = 0; i < all->size(); ++i)
                    if (const std::string id = k + "#" + std::to_string(i); own_column(*own, i) >= 0 && own_ids.insert(id).second)
                        overridden.push_back(id);
            } else if (own_ids.insert(k).second)
                overridden.push_back(k);
            if (!own_keys.insert(k).second) continue;
            const ConfigOptionDef *def = print_config_def.get(k);
            overrides.push_back({{"key", k}, {"label", def ? translate(def->label.empty() ? def->full_label : def->label) : k},
                                 {"category", def ? translate(def->category) : std::string()}});
        }
    return {{"type", "print"},
            {"preset", core.preset_bundle->prints.get_edited_preset().name},
            {"label", core.preset_bundle->prints.get_edited_preset().label(false)},
            {"item", items.is_layer ? "layer" : items.is_part ? "part" : "object"},
            {"items", items.own.size()},
            {"mixed", mixed},
            {"dirty", json::array()},
            {"sys_diff", overridden},
            {"overrides", overrides},
            {"has_parent", true},
            {"enabled", t.enabled},
            {"visible", t.visible},
            {"labels", t.labels}, {"reasons", t.reasons},
            {"values", values},
            {"mode", current_mode()},
            {"enums", enum_restrictions(&config)},
            {"extruders", core.preset_bundle->printers.get_edited_preset().config.option<ConfigOptionFloats>("nozzle_diameter")->size()}};
}

// TabPrintModel::on_value_change: the value goes to the item (to each of several), then TabPrint's checks run on what the item prints with
// ("checks": false leaves them out, for the object table). What they change besides is stored where it belongs, as
// TabPrintModel::reload_config does: with the item (each of several), else with its object, else in the process preset
static json item_set(const json &a)
{
    Core &core = Core::get();
    Plater &p = Plater::get();
    const ItemSelection items = selected_items(a);
    const std::string key = str_arg(a, "key");
    const std::vector<std::string> keys = item_keys(items.is_part, items.is_layer);
    if (!std::binary_search(keys.begin(), keys.end(), key)) throw CommandError("not an object setting: " + key);
    const int idx = a.value("index", -1);
    DynamicPrintConfig config = items_config(items, keys);
    set_value(config, key, a.at("value"), idx);   // throws on a bad value, before anything changes
    p.take_snapshot((boost::format("Change Option %s") % key).str());

    const DynamicPrintConfig entered = config;
    if (a.value("checks", true)) {
        Toggles t;
        auto cm = make_manipulation(t, &config);
        cm.set_is_BBL_Printer(core.preset_bundle->is_bbl_vendor());
        if (key == "layer_height") cm.check_layer_height(&config);   // Tab::on_value_change
        cm.update_print_fff_config(&config, false, false);
    }

    const auto *columns = variant_vector(key, config.option(key));
    for (ModelConfig *local : items.own)
        if (columns && columns->nullable() && idx >= 0 && size_t(idx) < columns->size())
            set_own_column(*local, key, *columns, size_t(idx), true);
        else
            local->apply_only(config, {key});
    bool preset_changed = false;
    const std::vector<std::string> object_keys = item_keys(false);
    for (const std::string &k : config.diff(entered)) {
        if (k == key) continue;
        if (std::binary_search(keys.begin(), keys.end(), k))
            for (ModelConfig *local : items.own) local->apply_only(config, {k});
        else if (items.is_part && std::binary_search(object_keys.begin(), object_keys.end(), k)) {
            ModelConfig &object = p.model().objects[items.at.front().at("obj").get<int>()]->config;
            object.apply_only(config, {k});
            object.touch();
        } else {
            core.preset_bundle->prints.get_edited_preset().config.apply_only(config, {k});
            preset_changed = true;
        }
    }
    for (ModelConfig *local : items.own) local->touch();
    p.changed();
    if (preset_changed) {
        core.preset_bundle->prints.update_dirty();
        core.invalidate_full_config();
        invalidate_plate_slices();
        Host::event("presets", presets_state());
    }
    return item_state(a);
}

// round 6: the categories and keys an object, a part or a height range may override (SettingsFactory::get_all_visible_options:
// a part or a range gets the part categories, an object the object ones too), each key marked when the item has it
static json item_categories(const json &a)
{
    bool is_part = false;
    ModelConfig *local = item_config(a, is_part);
    const bool is_layer = is_layer_item(a);
    const std::vector<std::string> keys = item_keys(is_part, is_layer);
    json out = json::array();
    for (const auto &[cat, opts] : SettingsFactory::get_all_visible_options(is_part || is_layer)) {
        json list = json::array();
        for (const SimpleSettingData &d : opts) {
            if (!std::binary_search(keys.begin(), keys.end(), d.name)) continue;
            const ConfigOptionDef *def = print_config_def.get(d.name);
            const std::string label = !d.label.empty() ? translate(d.label) : def ? translate(def->label.empty() ? def->full_label : def->label) : d.name;
            list.push_back({{"key", d.name}, {"label", label}, {"set", local->has(d.name)}});
        }
        if (!list.empty()) out.push_back({{"category", translate(cat)}, {"keys", list}});
    }
    return {{"item", is_layer ? "layer" : is_part ? "part" : "object"}, {"categories", out}};
}

// round 6: the chosen keys become the item's own, at the values it has now (its object's for a part or a range, else the
// process preset's); one undo step
static json item_add(const json &a)
{
    Core &core = Core::get();
    Plater &p = Plater::get();
    bool is_part = false;
    ModelConfig *local = item_config(a, is_part);
    const bool is_layer = is_layer_item(a);
    const std::vector<std::string> keys = item_keys(is_part, is_layer);
    const DynamicPrintConfig config = item_parent_config(a, is_part);
    std::vector<std::string> add;
    for (const auto &k : a.at("keys")) {
        const std::string key = k.get<std::string>();
        if (!std::binary_search(keys.begin(), keys.end(), key)) throw CommandError("not an object setting: " + key);
        if (!local->has(key) && config.has(key)) add.push_back(key);
    }
    // round 6 (T36): "remove", keys unticked in the Add Settings choice, go in the same step (get_settings_choice)
    std::vector<std::string> del;
    for (const auto &k : a.value("remove", json::array())) {
        const std::string key = k.get<std::string>();
        if (local->has(key) && !(is_layer && key == "layer_height")) del.push_back(key);
    }
    if (add.empty() && del.empty()) return item_state(a);
    p.take_snapshot("Add Settings");
    local->apply_only(config, add);
    for (const std::string &key : del) local->erase(key);
    local->touch();
    p.changed();
    return item_state(a);
}

// round 6: ObjectList::del_settings_from_config: the keys go back to the inherited values (a range keeps its layer
// height); one undo step "Delete Settings"
static json item_delete(const json &a)
{
    Plater &p = Plater::get();
    bool is_part = false;
    ModelConfig *local = item_config(a, is_part);
    std::vector<std::string> del;
    for (const auto &k : a.at("keys")) {
        const std::string key = k.get<std::string>().substr(0, k.get<std::string>().find('#'));
        if (local->has(key) && !(is_layer_item(a) && key == "layer_height")) del.push_back(key);
    }
    if (del.empty()) return item_state(a);
    p.take_snapshot("Delete Settings");
    for (const std::string &key : del) local->erase(key);
    local->touch();
    p.changed();
    return item_state(a);
}

// one item's part of item_reset
static void reset_item(const json &at, ModelConfig &local, bool is_part, const std::string &key, bool all)
{
    if (all) {   // TabPrintModel::reset_model_config
        for (auto &k : item_keys(is_part, is_layer_item(at))) if (local.has(k)) local.erase(k);
    } else {
        const size_t      hash  = key.find('#');
        const std::string plain = key.substr(0, hash);
        const DynamicPrintConfig parent = item_parent_config(at, is_part);
        const auto *own = hash == std::string::npos || !local.has(plain) ? nullptr : variant_vector(plain, local.option(plain));
        const auto *columns = own && own->nullable() ? variant_vector(plain, parent.option(plain)) : nullptr;
        const int   idx = columns ? std::atoi(key.c_str() + hash + 1) : -1;
        if (columns && idx >= 0 && size_t(idx) < columns->size())
            set_own_column(local, plain, *columns, size_t(idx), false);   // this nozzle's value only
        else
            local.erase(plain);
    }
    if (is_layer_item(at) && !local.has("layer_height")) {
        // TabPrintLayer::notify_changed: a range always has its layer height, the object's by default
        const ModelObject *mo = Plater::get().model().objects[at.at("obj").get<int>()];
        const double lh = mo->config.has("layer_height") ? mo->config.opt_float("layer_height")
                                                          : Core::get().preset_bundle->prints.get_edited_preset().config.opt_float("layer_height");
        local.set_key_value("layer_height", new ConfigOptionFloat(lh));
    }
}

static json item_reset(const json &a)
{
    Plater &p = Plater::get();
    const ItemSelection items = selected_items(a);
    const std::string key = str_arg(a, "key");
    p.take_snapshot(std::string("Reset Options"));
    for (size_t n = 0; n < items.own.size(); ++n) reset_item(items.at[n], *items.own[n], items.is_part, key, a.value("all", false));
    p.changed();
    return item_state(a);
}

// BedShapePanel::load_stl: the STL projected onto the XY plane, its one outline as the bed shape
static json bedshape_load_stl(const json &a)
{
    const std::string file_name = str_arg(a, "path");
    if (!boost::algorithm::iends_with(a.value("name", file_name), ".stl")) throw CommandError(_u8L("Invalid file format."));
    Model model;
    try {
        model = Model::read_from_file(file_name);
    } catch (std::exception &) {
        throw CommandError(_u8L("Error: invalid model"));
    }
    auto mesh = model.mesh();
    auto expolygons = mesh.horizontal_projection();
    if (expolygons.size() == 0) throw CommandError(_u8L("The selected file contains no geometry."));
    if (expolygons.size() > 1) throw CommandError(_u8L("The selected file contains several disjointed areas. This is not supported."));
    auto polygon = expolygons[0].contour;
    polygon.make_counter_clockwise();
    json points = json::array();
    for (auto pt : polygon.points) {
        const Vec2d p = unscale(pt);
        points.push_back({p.x(), p.y()});
    }
    return points;
}

// the strings of BedShapeDialog
static json bedshape_strings(const json &)
{
    return {{"title", _u8L("Bed Shape")}, {"shape", _u8L("Shape")}, {"settings", _u8L("Settings")},
            {"rectangle", _u8L("Rectangular")}, {"circle", _u8L("Circular")}, {"custom", _u8L("Custom")},
            {"load_shape", _u8L("Load shape from STL...")}, {"texture", _u8L("Texture")}, {"model", _u8L("Model")},
            {"load", _u8L("Load...")}, {"remove", _u8L("Remove")}, {"none", _u8L("None")}, {"not_found", _u8L("Not found:")},
            {"invalid", _u8L("Invalid file format.")}};
}

// round 6 (VERIFY settings.printer.basic.printable_space): the printer's Printable space as the desktop's Bed Shape dialog
// edits it. BedShape: the shape from BuildVolume's type, a rectangle's size and origin (minus its bounding box min), a
// circle's diameter; BedShapePanel::update_shape: the points from them (a circle as 72 edges, which BuildVolume detects)
static json bed_shape_get(const json &)
{
    const DynamicPrintConfig &cfg = Core::get().preset_bundle->printers.get_edited_preset().config;
    const Pointfs pts = cfg.option<ConfigOptionPoints>("printable_area")->values;
    const BuildVolume bv(pts, 0., {}, {});
    const bool circle = bv.type() == BuildVolume_Type::Circle;
    const bool custom = bv.type() == BuildVolume_Type::Convex || bv.type() == BuildVolume_Type::Custom;
    json points = json::array();
    for (const Vec2d &p : pts) points.push_back({p.x(), p.y()});
    json j = {{"type", circle ? "circle" : custom ? "custom" : "rectangle"}, {"points", points},
              {"texture", cfg.opt_string("bed_custom_texture")}, {"model", cfg.opt_string("bed_custom_model")}};
    if (circle) j["diameter"] = 2. * unscaled<double>(bv.circle().radius);
    else {
        const Vec2d size = to_2d(bv.bounding_volume().size()), origin = -to_2d(bv.bounding_volume().min);
        j["size"] = {size.x(), size.y()};
        j["origin"] = {origin.x(), origin.y()};
    }
    return j;
}

static json bed_shape_set(const json &a)
{
    const std::string type = str_arg(a, "type");
    Pointfs pts;
    if (type == "rectangle") {
        const Vec2d size(a.at("size")[0].get<double>(), a.at("size")[1].get<double>());
        const Vec2d origin = a.contains("origin") ? Vec2d(a["origin"][0].get<double>(), a["origin"][1].get<double>()) : Vec2d::Zero();
        if (size.x() <= 0 || size.y() <= 0) throw CommandError("the size must be above 0");
        const double x0 = -origin.x(), y0 = -origin.y(), x1 = size.x() - origin.x(), y1 = size.y() - origin.y();
        pts = {Vec2d(x0, y0), Vec2d(x1, y0), Vec2d(x1, y1), Vec2d(x0, y1)};
    } else if (type == "circle") {
        const double d = a.at("diameter").get<double>();
        if (d <= 0) throw CommandError("the diameter must be above 0");
        const int edges = 72;   // BedShapePanel::update_shape: BuildVolume detects a circle from these
        for (int i = 1; i <= edges; ++i) pts.push_back(Vec2d(d / 2 * std::cos(i * 2 * PI / edges), d / 2 * std::sin(i * 2 * PI / edges)));
    } else if (type == "custom") {
        for (const auto &p : a.at("points")) pts.push_back(Vec2d(p[0].get<double>(), p[1].get<double>()));
        if (pts.size() < 3) throw CommandError("a custom shape needs 3 points or more");
    } else
        throw CommandError("unknown bed shape " + type);
    Core::get().call("config.set", {{"type", "printer"}, {"key", "printable_area"}, {"value", ConfigOptionPoints(pts).serialize()}});
    return bed_shape_get({});
}

static Commands reg({
    {"printer.bed_shape", bed_shape_get},
    {"printer.bed_shape_set", bed_shape_set},
    {"objconfig.get", item_state},
    {"objconfig.set", item_set},
    {"objconfig.reset", item_reset},
    {"objconfig.categories", item_categories},
    {"objconfig.add", item_add},
    {"objconfig.delete", item_delete},
    {"layout.lists", layout_lists},
    {"bedshape.load_stl", bedshape_load_stl},
    {"bedshape.strings", bedshape_strings},
    {"config.schema", schema},
    {"config.get", config_get},
    {"config.set", config_set},
    {"config.reset", config_reset},
    {"config.set_mode", set_mode},
});

} // namespace orca
