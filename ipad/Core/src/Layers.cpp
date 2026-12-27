// Height range modifiers (ObjectList::layers_editing / add_layer_range_after_current / del_layer_range /
// edit_layer_range and the ObjectLayers panel): an object's layer_config_ranges, each with its own layer height,
// filament and region settings.
#include "Core.hpp"
#include "Plater.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "libslic3r_version.h"

#include <boost/format.hpp>
#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <optional>

using namespace Slic3r;

namespace orca {

namespace {

ModelObject *object_of(const json &a)
{
    Model &m = Plater::get().model();
    const int o = a.at("obj");
    if (o < 0 || o >= int(m.objects.size())) throw CommandError("bad object");
    return m.objects[o];
}

t_layer_height_range range_of(const json &r) { return {r[0].get<double>(), r[1].get<double>()}; }

const DynamicPrintConfig &print_config() { return Core::get().preset_bundle->prints.get_edited_preset().config; }
const DynamicPrintConfig &printer_config() { return Core::get().preset_bundle->printers.get_edited_preset().config; }

// ObjectList::get_default_layer_config
DynamicPrintConfig default_layer_config(const ModelObject *mo)
{
    DynamicPrintConfig config;
    const coordf_t layer_height = mo->config.has("layer_height") ? mo->config.opt_float("layer_height") : print_config().opt_float("layer_height");
    config.set_key_value("layer_height", new ConfigOptionFloat(layer_height));
    config.set_key_value("extruder", new ConfigOptionInt(0));
    return config;
}

double get_min_layer_height(const int extruder_idx) { return printer_config().opt_float("min_layer_height", std::max(0, extruder_idx - 1)); }

double get_max_layer_height(const int extruder_idx)
{
    const int extruder_idx_zero_based = std::max(0, extruder_idx - 1);
    double max_layer_height = printer_config().opt_float("max_layer_height", extruder_idx_zero_based);
    // In case max_layer_height is set to zero, it should default to 75 % of nozzle diameter:
    if (max_layer_height < EPSILON) max_layer_height = 0.75 * printer_config().opt_float("nozzle_diameter", extruder_idx_zero_based);
    return max_layer_height;
}

// ObjectList::can_add_new_range_after_current: "" when a range may be added after current_range, else the error
// tooltip. 2.5.1 (BBS: "remove all layer range message") never gives one for a range of the object: the add button is
// always enabled, and add_layer_range_after_current then changes nothing when no range fits after it.
std::string can_add_new_range_after_current(const ModelObject &mo, const t_layer_height_range &current_range)
{
    const auto &ranges = mo.layer_config_ranges;
    auto it_range = ranges.find(current_range);
    if (it_range == ranges.end())
        // This shoudl not happen.
        return "ObjectList assert";
    auto it_next_range = it_range;
    if (++it_next_range == ranges.end())
        // Adding a layer after the last layer is always possible.
        return "";
    // BBS: remove all layer range message
    // All right, new layer height range could be inserted.
    return "";
}

// LayerRangeEditor::get_value: the editor's text (or a number) as a Z / layer height, nullopt for 2.5.1's
// show_error(_L("Invalid numeric.")): the first ',' read as '.', "." as 0, else a whole number >= 0
std::optional<double> editor_value(const json &v)
{
    if (v.is_number()) {
        const double d = v.get<double>();
        if (std::isfinite(d) && d >= 0.) return d;
        return std::nullopt;
    }
    if (!v.is_string()) return std::nullopt;
    std::string str = v.get<std::string>();
    // Replace the first incorrect separator in decimal number.
    if (const size_t k = str.find(','); k != std::string::npos) str[k] = '.';
    if (str == ".") return 0.;
    const char *start = str.c_str();
    char *end = nullptr;
    errno = 0;
    const double d = std::strtod(start, &end);
    // wxString::ToDouble: something parsed, no range error, the whole text used
    if (end == start || errno == ERANGE || *end != '\0' || !std::isfinite(d) || d < 0.) return std::nullopt;
    return d;
}

// the ObjectLayers panel: one row per range
json layers_state(const json &a)
{
    ModelObject *mo = object_of(a);
    json ranges = json::array();
    for (const auto &[range, cfg] : mo->layer_config_ranges) {
        json row = {{"min", range.first}, {"max", range.second},
                    {"layer_height", cfg.has("layer_height") ? cfg.opt_float("layer_height") : print_config().opt_float("layer_height")},
                    {"extruder", cfg.has("extruder") ? cfg.opt_int("extruder") : 0}};
        row.update(layer_range_add_button(*mo, range));
        ranges.push_back(std::move(row));
    }
    json st = Plater::get().state();
    st["layers"] = {{"obj", a.at("obj")}, {"ranges", ranges},
                    {"labels", {{"title", _u8L("Height ranges")}, {"start", _u8L("Start height")}, {"end", _u8L("End height")},
                                {"layer_height", _u8L("Layer height")}, {"add", _u8L("Add height range")}, {"delete", _u8L("Remove height range")},
                                {"layers", _u8L("Layers")}}}};
    return st;
}

// ObjectList::layers_editing: a first range 0-2 mm when there is none
json layers_add(const json &a)
{
    ModelObject *mo = object_of(a);
    Plater &p = Plater::get();
    if (print_config().opt_bool("enable_mixed_color_sublayer") && Core::get().app_config->get("no_warn_mixed_sublayer_variable_layer") != "1") {
        json st = layers_state(a);
        st["notice"] = _u8L("Using variable layer height together with mixed color sublayer may result in poor color mixing quality.");
        if (mo->layer_config_ranges.empty()) {
            p.take_snapshot(_u8L("Add layers"));
            mo->layer_config_ranges[{0.0f, 2.0f}].assign_config(default_layer_config(mo));
            p.changed();
            st = layers_state(a);
        }
        return st;
    }
    if (mo->layer_config_ranges.empty()) {
        p.take_snapshot(_u8L("Add layers"));
        mo->layer_config_ranges[{0.0f, 2.0f}].assign_config(default_layer_config(mo));
        p.changed();
    }
    return layers_state(a);
}

// ObjectList::add_layer_range_after_current
json layers_add_after(const json &a)
{
    ModelObject *mo = object_of(a);
    Plater &p = Plater::get();
    const t_layer_height_range current_range = range_of(a.at("range"));
    auto &ranges = mo->layer_config_ranges;
    auto it_range = ranges.find(current_range);
    if (it_range == ranges.end()) return layers_state(a);
    auto it_next_range = it_range;
    bool changed = false;
    if (++it_next_range == ranges.end()) {
        // Adding a new layer height range after the last one.
        p.take_snapshot("");   // BBS: remove snapshot name "Add Height Range"
        changed = true;
        const t_layer_height_range new_range = {current_range.second, current_range.second + 2.};
        ranges[new_range].assign_config(default_layer_config(mo));
    } else if (const std::pair<coordf_t, coordf_t> next_range = it_next_range->first; current_range.second <= next_range.first) {
        if (current_range.second == next_range.first) {
            // Splitting the next layer height range to two.
            const auto old_config = ranges.at(next_range);
            const coordf_t delta = next_range.second - next_range.first;
            const coordf_t old_min_layer_height = get_min_layer_height(old_config.opt_int("extruder"));
            const coordf_t new_min_layer_height = get_min_layer_height(0);
            if (delta >= old_min_layer_height + new_min_layer_height - EPSILON) {
                const coordf_t middle_layer_z = (new_min_layer_height > 0.5 * delta) ? next_range.second - new_min_layer_height
                                                                                     : next_range.first + std::max(old_min_layer_height, 0.5 * delta);
                p.take_snapshot("");   // BBS: remove snapshot name "Add Height Range"
                changed = true;
                ranges.erase(next_range);
                ranges[{middle_layer_z, next_range.second}] = old_config;
                ranges[{current_range.second, middle_layer_z}].assign_config(default_layer_config(mo));
            }
        } else if (next_range.first - current_range.second >= get_min_layer_height(0) - EPSILON) {
            // Filling in a gap between the current and a new layer height range with a new one.
            p.take_snapshot("");   // BBS: remove snapshot name "Add Height Range"
            changed = true;
            ranges[{current_range.second, next_range.first}].assign_config(default_layer_config(mo));
        }
    }
    if (changed) p.changed();
    return layers_state(a);
}

// ObjectList::del_layer_range -> del_layer_from_object
json layers_delete(const json &a)
{
    ModelObject *mo = object_of(a);
    Plater &p = Plater::get();
    const auto del_range = mo->layer_config_ranges.find(range_of(a.at("range")));
    if (del_range == mo->layer_config_ranges.end()) return layers_state(a);
    p.take_snapshot(_u8L("Remove height range"));
    mo->layer_config_ranges.erase(del_range);
    p.changed();
    return layers_state(a);
}

// ObjectLayers::create_layer / LayerRangeEditor: a new start / end (edit_layer_range(range, new_range)) or layer height
json layers_edit(const json &a)
{
    ModelObject *mo = object_of(a);
    Plater &p = Plater::get();
    const t_layer_height_range range = range_of(a.at("range"));
    auto &ranges = mo->layer_config_ranges;
    auto it = ranges.find(range);
    if (it == ranges.end()) return layers_state(a);
    // LayerRangeEditor::get_value: a value that is not a number >= 0 shows "Invalid numeric." and puts the editor's old
    // text back; nothing changes (2.5.1 then still applies a negative or "1abc"-style number: not ported)
    std::optional<double> min_z, max_z, layer_height_v;
    for (auto [key, out] : {std::pair{"min", &min_z}, std::pair{"max", &max_z}, std::pair{"layer_height", &layer_height_v}})
        if (a.contains(key) && !(*out = editor_value(a[key]))) {
            json st = layers_state(a);
            st["error"] = _u8L("Invalid numeric.");
            st["error_title"] = (boost::format(_u8L("%s error")) % SLIC3R_APP_FULL_NAME).str();
            st["error_heading"] = (boost::format(_u8L("%s has encountered an error")) % SLIC3R_APP_FULL_NAME).str();
            return st;
        }
    if (layer_height_v) {
        const double layer_height = *layer_height_v;
        ModelConfig &config = it->second;
        const int extruder_idx = config.has("extruder") ? config.opt_int("extruder") : 0;
        if (std::abs(layer_height - config.opt_float("layer_height")) >= EPSILON) {
            if (layer_height >= get_min_layer_height(extruder_idx) && layer_height <= get_max_layer_height(extruder_idx)) {
                p.take_snapshot("Edit Height Range");
                config.set_key_value("layer_height", new ConfigOptionFloat(layer_height));
                p.changed();
            } else {
                json st = layers_state(a);
                st["notice"] = _u8L("Layer height is out of the range allowed by the printer.");
                return st;
            }
        }
    }
    if (min_z || max_z) {
        // ObjectLayers::create_layer's Min Z / Max Z editors, then edit_layer_range(range, new_range): a new start keeps
        // the end, or puts it 0.5 mm above a start at or past it; a new end below the start is refused; no overlap check
        t_layer_height_range new_range = range;
        if (min_z) {
            const coordf_t z = *min_z;
            if (std::abs(z - range.first) >= EPSILON) new_range = {z, z < range.second ? range.second : z + 0.5};
        }
        if (max_z) {
            const coordf_t z = *max_z;
            if (std::abs(z - new_range.second) >= EPSILON && !(new_range.first > z)) new_range.second = z;
        }
        if (new_range != range) {
            p.take_snapshot("");   // BBS: remove snapshot name "Edit Height Range"
            ModelConfig config = std::move(it->second);
            ranges.erase(it);
            ranges[new_range] = std::move(config);
            p.changed();
            it = ranges.find(new_range);
        }
    }
    if (a.contains("extruder")) {
        p.take_snapshot("Change Extruder");
        if (it != ranges.end()) it->second.set_key_value("extruder", new ConfigOptionInt(a["extruder"].get<int>()));
        p.changed();
    }
    return layers_state(a);
}

} // namespace

// ObjectLayers::create_layers_list: add_btn->SetToolTip(tooltip.IsEmpty() ? _L("Add height range") : tooltip),
// add_btn->Enable(tooltip.IsEmpty())
json layer_range_add_button(const ModelObject &mo, const t_layer_height_range &range)
{
    const std::string tooltip = can_add_new_range_after_current(mo, range);
    return {{"add_enabled", tooltip.empty()}, {"add_tooltip", tooltip.empty() ? _u8L("Add height range") : tooltip}};
}

static Commands reg({
    {"layers.state", layers_state},
    {"layers.add", layers_add},
    {"layers.add_after", layers_add_after},
    {"layers.delete", layers_delete},
    {"layers.edit", layers_edit},
});

} // namespace orca
