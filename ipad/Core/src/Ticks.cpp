// The custom G-code of the preview's layer slider (IMSlider: pause, custom G-code, custom template, filament change)
// with upstream's TickCodeInfo (slic3r/GUI/TickCode.cpp, compiled unchanged), stored per plate in
// Model::plates_custom_gcodes like Plater's EVT_CUSTOMEVT_TICKSCHANGED handler does.
#include "Core.hpp"
#include "Host.hpp"
#include "Plater.hpp"
#include "Preview.hpp"
#include "PrimeTower.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/TickCode.hpp"

using namespace Slic3r;
using namespace Slic3r::GUI;
using namespace Slic3r::CustomGCode;

namespace orca {

namespace {

// IMSlider's static gcode(type)
std::string gcode(Type type)
{
    const DynamicPrintConfig &config = Core::get().full_config();
    switch (type) {
    case Template: return config.opt_string("template_custom_gcode");
    case PausePrint: return config.opt_string("machine_pause_gcode");
    default: return "";
    }
}

struct Ctx
{
    int                      plate;
    std::vector<double>      zs;       // IMSlider::m_values: the layers' print_z
    std::vector<std::string> colors;   // m_extruder_colors
    TickCodeInfo             ticks;
    Mode                     mode = SingleExtruder;   // IMSlider::m_mode
    int                      only_extruder = -1;      // m_only_extruder
    bool                     can_change_color = true; // m_can_change_color
    bool                     sequential = false;      // m_draw_mode == dmSequentialFffPrint
    bool                     dropped = false;         // SetTicksValues erased ticks (its post_ticks_changed_event())
};

// PartPlate::get_extruders_without_support(): the extruders of the volumes of the objects wholly on the plate
// (mixed filament slots are not expanded)
std::vector<int> plate_extruders(int plate)
{
    Plater &p = Plater::get();
    std::vector<int> out;
    if (plate < 0 || plate >= int(p.plates.size())) return out;
    PlateTower pt(plate);
    for (int i = 0; i < int(p.model().objects.size()); ++i) {
        if (!pt.contain_any_instance_totally(i)) continue;
        for (const ModelVolume *v : p.model().objects[i]->volumes) {
            const std::vector<int> e = v->get_extruders();
            out.insert(out.end(), e.begin(), e.end());
        }
    }
    std::sort(out.begin(), out.end());
    out.erase(std::unique(out.begin(), out.end()), out.end());
    return out;
}

} // namespace

// PartPlate::get_real_print_seq() == ByObject (also Preview::load's IMSlider::SetDrawMode, T33 by-object labels)
bool sequential_plate(int plate)
{
    Plater &p = Plater::get();
    PrintSequence seq = Core::get().full_config().opt_enum<PrintSequence>("print_sequence");
    if (plate >= 0 && plate < int(p.plates.size()) && p.plates[plate].config.has("print_sequence")) {
        const PrintSequence ps = p.plates[plate].config.opt_enum<PrintSequence>("print_sequence");
        if (ps != PrintSequence::ByDefault) seq = ps;
    }
    return seq == PrintSequence::ByObject;
}

namespace {

// Preview::update_layers_slider_mode + IMSlider::SetModeAndOnlyExtruder, SetDrawMode and SetTicksValues for the
// plate's sliced layers. The slider's static spiral-vase memory (clear every tick when spiral mode flips) is not kept.
void load(Ctx &c, const json &a)
{
    Plater &p = Plater::get();
    const DynamicPrintConfig &cfg = Core::get().full_config();
    c.plate = a.value("plate", p.current_plate);
    for (auto &z : a.at("layers")) c.zs.push_back(z.get<double>());
    if (auto *fc = cfg.option<ConfigOptionStrings>("filament_colour")) c.colors = fc->values;
    c.ticks.set_extruder_colors(&c.colors);
    c.ticks.set_pause_print_msg(_u8L("Pause:"));
    if (c.colors.size() > 1) {   // BBS: one filament on the plate's objects, or Change Filament is off
        const std::vector<int> ex = plate_extruders(c.plate);
        for (int e : ex)
            if (e != ex[0]) c.can_change_color = false;
        if (!ex.empty()) c.only_extruder = ex[0];
    }
    c.mode = c.only_extruder < 0 ? SingleExtruder : MultiAsSingle;   // BBS: one_extruder_printed_model is always true
    c.can_change_color = c.can_change_color && !cfg.opt_bool("spiral_mode");
    c.ticks.set_default_colors(c.mode == SingleExtruder);   // UseDefaultColors
    c.ticks.mode = c.mode;
    c.sequential = sequential_plate(c.plate);
    c.can_change_color = c.can_change_color && !c.sequential;
    Info &info = p.model().plates_custom_gcodes[c.plate];
    auto tick_of = [&](double z) {   // get_tick_from_value(z, true)
        auto it = std::lower_bound(c.zs.begin(), c.zs.end(), z - EPSILON);
        return it == c.zs.end() ? -1 : int(it - c.zs.begin());
    };
    for (const Item &h : info.gcodes)
        if (int t = tick_of(h.print_z); t >= 0) c.ticks.ticks.emplace(TickCode{t, h.type, h.extruder, h.color, h.extra});
    if (c.ticks.has_tick_with_code(ToolChange) && !c.can_change_color) {
        c.ticks.erase_all_ticks_with_code(ToolChange);
        c.dropped = true;
    }
    if (!c.ticks.ticks.empty() && c.sequential) {   // by-object printing keeps no tick
        c.ticks.ticks.clear();
        c.dropped = true;
    }
    if (info.mode != Undef && !info.gcodes.empty()) c.ticks.mode = info.mode;
}

// IMSlider::check_ticks_changed_event (its dialog is commented out upstream: a mode clash just refuses)
bool mode_allows(Ctx &c, Type type)
{
    const Mode tm = c.ticks.mode, m = c.mode;
    if (tm == m || (type != ColorChange && type != ToolChange) || (tm == SingleExtruder && m == MultiAsSingle) ||
        (tm == MultiExtruder && m == MultiAsSingle))
        return true;
    if ((tm == SingleExtruder && m == MultiExtruder) || (tm == MultiExtruder && m == SingleExtruder)) return !c.ticks.has_tick_with_code(ColorChange);
    return true;
}

// GetTicksValues + Plater's EVT_CUSTOMEVT_TICKSCHANGED handler: store; a pause, custom code, template or filament
// change sets the plate's slice to invalid only. (Upstream takes no undo snapshot; the core's slider changes take one.)
json store(Ctx &c, Type changed, bool snapshot = true)
{
    Plater &p = Plater::get();
    Info info;
    info.mode = c.ticks.mode;
    for (const TickCode &t : c.ticks.ticks)
        if (t.tick < int(c.zs.size())) info.gcodes.push_back(Item{c.zs[t.tick], t.type, t.extruder, t.color, t.extra});
    if (snapshot) p.take_snapshot("Custom G-code");
    p.model().plates_custom_gcodes[c.plate] = info;
    // "set to invalid state only", so the toolpaths and the slider stay for the next tick
    const bool invalidates = changed == ToolChange || changed == Custom || changed == Template || changed == PausePrint;
    if (invalidates && c.plate < int(p.plates.size())) p.invalidate_slices(c.plate, true);
    p.dirty = true;
    json st = p.state();
    Host::event("project", st);
    return {{"changed", true}, {"type", int(changed)}};
}

json state(const json &a)
{
    Ctx c;
    load(c, a);
    if (c.dropped) store(c, Unknown, false);   // SetTicksValues' post_ticks_changed_event(): stored, the slice stays valid
    json ticks = json::array();
    for (const TickCode &t : c.ticks.ticks)
        ticks.push_back({{"layer", t.tick}, {"z", t.tick < int(c.zs.size()) ? c.zs[t.tick] : 0.}, {"type", int(t.type)},
                         {"extruder", t.extruder}, {"color", t.color}, {"extra", t.extra}});
    // IMSlider::render_add_menu / render_edit_menu for the given layer
    json menu = json::array();
    const int layer = a.value("layer", -1);
    auto it = c.ticks.ticks.find(TickCode{layer});
    const bool sequential = c.sequential;
    // "Change Filament": one item per filament (only with more than one), off unless m_can_change_color
    auto filaments = [&]() {
        json sub = json::array();
        for (size_t i = 0; i < c.colors.size(); ++i)
            sub.push_back({{"label", (boost::format(_u8L("Filament %d")) % (i + 1)).str()}, {"id", "tool:" + std::to_string(i + 1)}, {"enabled", true},
                           {"color", c.colors[i]}, {"tooltip", _u8L("Change filament at the beginning of this layer.")}});
        return json{{"label", _u8L("Change Filament")}, {"enabled", c.can_change_color}, {"children", sub}};
    };
    if (layer >= 0 && it == c.ticks.ticks.end()) {
        menu.push_back({{"label", _u8L("Add Pause")}, {"id", "pause"}, {"enabled", !sequential}, {"tooltip", _u8L("Insert a pause command at the beginning of this layer.")}});
        menu.push_back({{"label", _u8L("Add Custom G-code")}, {"id", "custom"}, {"enabled", !sequential}, {"tooltip", _u8L("Insert custom G-code at the beginning of this layer.")}});
        if (!gcode(Template).empty())
            menu.push_back({{"label", _u8L("Add Custom Template")}, {"id", "template"}, {"enabled", !sequential},
                            {"tooltip", _u8L("Insert template custom G-code at the beginning of this layer.")}});
        menu.push_back({{"label", _u8L("Jump to layer")}, {"id", "jump"}, {"enabled", true}});
        if (c.colors.size() > 1) menu.push_back(filaments());
    } else if (it != c.ticks.ticks.end()) {
        switch (it->type) {
        case PausePrint: menu.push_back({{"label", _u8L("Delete Pause")}, {"id", "delete"}, {"enabled", true}}); break;
        case Template:
            if (!gcode(Template).empty()) menu.push_back({{"label", _u8L("Delete Custom Template")}, {"id", "delete"}, {"enabled", true}});
            break;
        case Custom:
            menu.push_back({{"label", _u8L("Edit Custom G-code")}, {"id", "edit"}, {"enabled", true}});
            menu.push_back({{"label", _u8L("Delete Custom G-code")}, {"id", "delete"}, {"enabled", true}});
            break;
        case ToolChange:   // switch the filament or delete, only with more than one filament
            if (c.colors.size() > 1) {
                menu.push_back(filaments());
                menu.push_back({{"label", _u8L("Delete Filament Change")}, {"id", "delete"}, {"enabled", true}});
            }
            break;
        default: break;   // ColorChange and Unknown: no menu
        }
    }
    return {{"ticks", ticks}, {"menu", menu}, {"layer", layer}, {"custom", it != c.ticks.ticks.end() && it->type == Custom ? it->extra : ""},
            {"labels", {{"custom_title", _u8L("Custom G-code")}, {"custom_prompt", _u8L("Enter Custom G-code used on current layer:")},
                        {"jump_title", _u8L("Jump to layer")}, {"jump_prompt", _u8L("Please enter the layer number.")}}}};
}

// IMSlider::add_code_as_tick / add_custom_gcode / delete_tick / edit
json change(const json &a)
{
    Ctx c;
    load(c, a);
    if (c.dropped) store(c, Unknown, false);
    const int layer = a.at("layer");
    const std::string what = str_arg(a, "what");
    if (layer < 0 || layer >= int(c.zs.size())) return nullptr;
    auto it = c.ticks.ticks.find(TickCode{layer});
    if (what == "delete") {
        if (it == c.ticks.ticks.end()) return nullptr;
        Type t = it->type;
        c.ticks.ticks.erase(it);
        return store(c, t);
    }
    const bool tool = what.rfind("tool:", 0) == 0;
    // the menu items' enabled state: by-object printing turns the add items off, m_can_change_color the filaments
    if (tool ? !c.can_change_color || c.colors.size() < 2 : c.sequential && what != "edit") return nullptr;
    if (what == "custom" || what == "edit") {   // add_custom_gcode
        if (it != c.ticks.ticks.end()) c.ticks.ticks.erase(it);
        c.ticks.ticks.emplace(TickCode{layer, Custom, std::max<int>(1, c.only_extruder), "", a.value("gcode", std::string())});
        return store(c, Custom);
    }
    // add_code_as_tick
    Type type = what == "pause" ? PausePrint : what == "template" ? Template : tool ? ToolChange : ColorChange;
    if (!mode_allows(c, type)) return nullptr;
    const int extruder = tool ? std::stoi(what.substr(5)) : std::max<int>(1, c.only_extruder);
    if (tool && (extruder < 1 || extruder > int(c.colors.size()))) return nullptr;
    if (it == c.ticks.ticks.end()) {
        if (!c.ticks.add_tick(layer, type, extruder, c.zs[layer])) return nullptr;
    } else if (type == ToolChange || type == ColorChange) {
        if (!c.ticks.switch_code_for_tick(it, type, extruder)) return nullptr;
    } else
        return nullptr;
    return store(c, type);
}

} // namespace

static Commands reg({
    {"ticks.get", state},
    {"ticks.change", change},
});

} // namespace orca
