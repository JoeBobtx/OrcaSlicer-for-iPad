// The object context menus (GUI_Factories.cpp MenuFactory: create_default_menu, create_extra_object_menu +
// object_menu(), create_bbl_part_menu + part_menu(), text / svg part menus, multi_selection_menu) as a JSON tree with
// the desktop's labels, order, separators and enable / check conditions, and the actions behind them. The app shows
// the tree as a popup (3D view long press and the object list), so menu changes upstream are a diff of this file.
//
// A node: {"label", "id", "enabled", "checked"?, "shortcut"?, "icon"?, "children"?} or {"separator": true}.
// "menu.run" {"id", ...} runs an action; actions the app has to finish (dialogs, file pickers) answer {"ui": ...}.
#include <boost/filesystem.hpp>

#include "Core.hpp"
#include "Menu.hpp"
#include "Edit.hpp"
#include "Host.hpp"
#include "Plater.hpp"
#include "Slicer.hpp"
#include "PrimeTower.hpp"
#include "Viewport.hpp"
#include "libslic3r/BuildVolume.hpp"
#include "libslic3r/Geometry.hpp"
#include "libslic3r/MeshRepair.hpp"
#include "libslic3r/Orient.hpp"
#include "libslic3r/TriangleMeshDeal.hpp"
#include "libslic3r/LocalesUtils.hpp"
#include "slic3r/GUI/Field.hpp"
#include "slic3r/GUI/I18N.hpp"
#include <boost/algorithm/string/classification.hpp>
#include <boost/algorithm/string/split.hpp>
#include "slic3r/GUI/Shortcuts.hpp"

using namespace Slic3r;
namespace fs = boost::filesystem;

namespace orca {

std::string shortcut_display(Slic3r::GUI::Shortcut s);   // KeyShortcuts.cpp: the current key, for menu labels
bool can_reload_from_disk();
bool can_replace_with_stl();
// ObjectList.cpp: Copy / Paste Process Settings (vol < 0: the object)
void object_list_copy_settings(int obj, int vol);
bool object_list_can_paste_settings(bool parts);
void object_list_paste_settings(const std::vector<std::pair<int, int>> &items);

namespace {

struct Menu
{
    json items = json::array();
    void item(const std::string &label, const std::string &id, bool enabled = true, const char *shortcut = nullptr, const char *icon = nullptr)
    {
        json n = {{"label", label}, {"id", id}, {"enabled", enabled}};
        if (shortcut && *shortcut) n["shortcut"] = shortcut;   // round 6: an unbound shortcut (empty) shows no key
        if (icon) n["icon"] = icon;
        items.push_back(n);
    }
    void check(const std::string &label, const std::string &id, bool checked, bool enabled = true, const char *shortcut = nullptr)
    {
        json n = {{"label", label}, {"id", id}, {"enabled", enabled}, {"checked", checked}};
        if (shortcut) n["shortcut"] = shortcut;
        items.push_back(n);
    }
    void sub(const std::string &label, const Menu &m, bool enabled = true, const char *icon = nullptr)
    {
        json n = {{"label", label}, {"enabled", enabled}, {"children", m.items}};
        if (icon) n["icon"] = icon;
        items.push_back(n);
    }
    void sep()
    {
        // MenuWithSeparators: no leading or doubled separators
        if (!items.empty() && !items.back().value("separator", false)) items.push_back({{"separator", true}});
    }
};

// ---------------------------------------------------------------------------------------------------------------
// the selection, as MenuFactory sees it (Selection / ObjectList)

struct Sel
{
    std::vector<int> objs;                 // distinct selected objects
    std::vector<std::pair<int, int>> vols; // (obj, vol) of selected parts
    bool full_objects{false};              // only whole objects / instances
    int  obj() const { return objs.size() == 1 ? objs[0] : -1; }
};

Sel selection()
{
    Plater &p = Plater::get();
    Sel s;
    std::set<int> o;
    bool any_vol = false, any_obj = false;
    for (const SelItem &it : p.selection) {
        o.insert(it.obj);
        if (it.vol >= 0) { s.vols.push_back({it.obj, it.vol}); any_vol = true; } else any_obj = true;
    }
    s.objs.assign(o.begin(), o.end());
    s.full_objects = any_obj && !any_vol;
    return s;
}

ModelObject *object(int i)
{
    Model &m = Plater::get().model();
    return i >= 0 && i < int(m.objects.size()) ? m.objects[i] : nullptr;
}

int filaments_count() { return int(Core::get().preset_bundle->filament_presets.size()); }

// Plater::priv::can_split / ObjectList::is_splittable
bool can_split(const Sel &s, bool to_objects)
{
    ModelObject *mo = object(s.obj());
    if (!mo) return false;
    if (to_objects) {
        if (!s.vols.empty()) return false;
        return mo->volumes.size() == 1 ? mo->volumes[0]->is_splittable() : mo->volumes.size() > 1 || mo->is_multiparts();
    }
    if (s.vols.size() == 1) return mo->volumes[s.vols[0].second]->is_splittable();
    return mo->volumes.size() == 1 && mo->volumes[0]->is_splittable();
}

bool can_drop(const Sel &s)
{
    if (s.objs.empty()) return false;
    BoundingBoxf3 b = selection_world_box();
    return b.defined && std::abs(b.min.z()) > EPSILON;
}

bool at_plate_center(const Sel &s)
{
    Plater &p = Plater::get();
    BoundingBoxf3 b = selection_world_box();
    BoundingBoxf3 pb = p.plate_box(p.current_plate);
    return b.defined && b.center().x() == pb.center().x() && b.center().y() == pb.center().y();
}

// ---------------------------------------------------------------------------------------------------------------
// menu pieces (MenuFactory::append_*)

void add_generic(Menu &m, const std::string &type)   // append_submenu_add_generic
{
    if (type != "invalid") {
        m.item(_u8L("Load..."), "add:" + type + ":load", true, nullptr, "menu_load");
        m.sep();
    }
    for (auto [label, key, icon] : std::initializer_list<std::tuple<const char *, const char *, const char *>>{
             {L("Cube"), "Cube", "menu_obj_cube"}, {L("Cylinder"), "Cylinder", "menu_obj_cylinder"}, {L("Sphere"), "Sphere", "menu_obj_sphere"},
             {L("Cone"), "Cone", "menu_obj_cone"}, {L("Disc"), "Disc", "menu_obj_disc"}, {L("Torus"), "Torus", "menu_obj_torus"}})
        m.item(_u8L(label), "add:" + type + ":" + key, true, nullptr, icon);
    // append_menu_item_add_text / add_svg: parts, negative parts, modifiers and new objects only
    if (type == "part" || type == "negative" || type == "modifier" || type == "invalid") {
        m.sep();
        m.item(_u8L("Text"), "add:" + type + ":text", true, nullptr, "menu_obj_text");
        m.sep();
        m.item(_u8L("SVG"), "add:" + type + ":svg", true, nullptr, "menu_obj_svg");
    }
}

} // namespace

// MenuFactory::handy_models (also the Speed Dial's "Add Handy models" commands)
const std::vector<HandyModel> &handy_models()
{
    static const std::vector<HandyModel> models = {
        {"orca_cube", L("Orca Cube"), {"OrcaCube_v2.drc", "OrcaPlug_v2.drc"}, true},
        {"orcasliced_combo", L("OrcaSliced Combo"), {"OrcaSliced.3mf", "OrcaCube_v2.drc", "OrcaPlug_v2.drc"}, true},
        {"orca_badge", L("Orca Badge"), {"OrcaBadge.3mf"}, false},
        {"orca_tolerance_test", L("Orca Tolerance Test"), {"OrcaToleranceTest.drc"}, false},
        {"3dbenchy", L("3DBenchy"), {"3DBenchy.drc"}, false},
        {"cali_cat", L("Cali Cat"), {"calicat.drc"}, false},
        {"autodesk_fdm_test", L("Autodesk FDM Test"), {"ksr_fdmtest_v4.drc"}, false},
        {"voron_cube", L("Voron Cube"), {"Voron_Design_Cube_v7.drc"}, false},
        {"stanford_bunny", L("Stanford Bunny"), {"Stanford_Bunny.drc"}, false},
        {"orca_string_hell", L("Orca String Hell"), {"Orca_stringhell.drc"}, false},
    };
    return models;
}

namespace {

void instance_manipulation(Menu &m, const Sel &s)   // append_menu_items_instance_manipulation
{
    ModelObject *mo = object(s.obj());
    const bool inc = mo != nullptr, dec = mo && mo->instances.size() > 1;
    m.item(_u8L("Add instance"), "instance_add", inc, "+");
    m.item(_u8L("Remove instance"), "instance_remove", dec, "-");
    m.item(_u8L("Set number of instances") + "...", "instances_set", inc);
    m.item(_u8L("Fill bed with instances") + "...", "fill_bed", inc);
}

// GLGizmoAlignment::AlignType, the numbers align.state / align.run use
int align_type(const std::string &id)
{
    static const std::map<std::string, int> types{
        {"align:x_center", 0}, {"align:y_center", 1}, {"align:z_center", 2}, {"align:y_max", 3}, {"align:y_min", 4}, {"align:x_max", 5},
        {"align:x_min", 6}, {"align:z_max", 7}, {"align:z_min", 8}, {"distribute:x", 9}, {"distribute:y", 10}, {"distribute:z", 11}};
    auto it = types.find(id);
    if (it == types.end()) throw CommandError("bad align item " + id);
    return it->second;
}

void align_distribute(Menu &m)   // append_menu_item_align_distribute (GLGizmoAlignment::can_align / can_distribute)
{
    const json st = Core::get().call("align.state", json::object());
    auto can = [&st](const std::string &id) {   // "parent": the selection itself can't be aligned, only to the plate or object
        return !st.value("parent", true) && st["buttons"][std::to_string(align_type(id))].value("enabled", false);
    };
    Menu am;
    auto add = [&](const std::string &label, const std::string &id, const char *icon) { am.item(label, id, can(id), nullptr, icon); };
    add(_u8L("Distribute left-right") + " (X)", "distribute:x", "distribute_x_dark");
    add(_u8L("Distribute front-back") + " (Y)", "distribute:y", "distribute_y_dark");
    add(_u8L("Distribute top-bottom") + " (Z)", "distribute:z", "distribute_z_dark");
    am.sep();
    add(_u8L("Align left") + " (-X)", "align:x_min", "align_x_min_dark");
    add(_u8L("Align left-right center") + " (X)", "align:x_center", "align_x_center_dark");
    add(_u8L("Align right") + " (+X)", "align:x_max", "align_x_max_dark");
    am.sep();
    add(_u8L("Align front") + " (-Y)", "align:y_min", "align_y_min_dark");
    add(_u8L("Align front-back center") + " (Y)", "align:y_center", "align_y_center_dark");
    add(_u8L("Align back") + " (+Y)", "align:y_max", "align_y_max_dark");
    am.sep();
    add(_u8L("Align bottom") + " (-Z)", "align:z_min", "align_z_min_dark");
    add(_u8L("Align top-bottom center") + " (Z)", "align:z_center", "align_z_center_dark");
    add(_u8L("Align top") + " (+Z)", "align:z_max", "align_z_max_dark");
    m.sub(_u8L("Align/Distribute"), am, can("align:x_min"));
}

// ObjectList::toggle_printable_state: the first selected item decides (a whole object by its first copy)
bool first_printable()
{
    const Plater &p = Plater::get();
    if (p.selection.empty()) return false;
    const SelItem &it = *p.selection.begin();
    const ModelObject *mo = object(it.obj);
    const int k = std::max(0, it.inst);
    return mo && k < int(mo->instances.size()) && mo->instances[k]->printable;
}

void per_object_process(Menu &m, const Sel &s)
{
    const bool any = !s.objs.empty();
    m.item(_u8L("Edit Process Settings"), "edit_process", any);
    const bool single = s.objs.size() == 1 && (s.vols.size() <= 1);
    m.item(_u8L("Copy Process Settings"), "copy_settings", single);
    m.item(_u8L("Paste Process Settings"), "paste_settings", any && object_list_can_paste_settings(!s.vols.empty()));
}

void per_object_settings(Menu &m, const Sel &s)
{
    m.item(_u8L("Edit in Parameter Table"), "edit_table", s.objs.size() == 1 && s.vols.size() <= 1);
}

// FREQ_SETTINGS_BUNDLE_FFF["Flush options"] (GUI_Factories.cpp)
const char *const flush_keys[] = {"flush_into_infill", "flush_into_objects", "flush_into_support"};

// PartPlate::contains(bb) of the current plate: the objects may protrude below the bed; a belt printer with an infinite Y is open in Y
bool current_plate_contains(const BoundingBoxf3 &bb)
{
    Plater &p = Plater::get();
    const BoundingBoxf3 box = p.plate_box(p.current_plate);
    BoundingBoxf3 print_volume(Vec3d(box.min(0), box.min(1), 0.0), Vec3d(box.max(0), box.max(1), 1e3));
    print_volume.min(2) = -1e10;
    print_volume.min(0) -= BuildVolume::BedEpsilon;
    print_volume.min(1) -= BuildVolume::BedEpsilon;
    print_volume.max(0) += BuildVolume::BedEpsilon;
    print_volume.max(1) += BuildVolume::BedEpsilon;
    const DynamicPrintConfig &printer = Core::get().preset_bundle->printers.get_edited_preset().config;   // PartPlate::open_belt_y
    const auto *belt = printer.option<ConfigOptionBool>("belt_printer");
    const auto *infinite_y = printer.option<ConfigOptionBool>("belt_printer_infinite_y");
    if (belt && belt->value && infinite_y && infinite_y->value) { print_volume.min.y() = -1e5; print_volume.max.y() = 1e5; }
    return print_volume.contains(bb);
}

// the object's own value, else the print preset's (the menu's checks and toggles)
bool flush_value(const ModelObject &mo, int i)
{
    const ConfigOption *option = mo.config.option(flush_keys[i]);
    if (!option) option = Core::get().preset_bundle->prints.get_edited_preset().config.option(flush_keys[i]);
    return option && option->getBool();
}

// MenuFactory::append_menu_items_flush_options: only for one object on the current plate when the plate uses more than one filament;
// the checks are enabled with the prime tower
void flush_options(Menu &m, const Sel &s)
{
    Plater &p = Plater::get();
    ModelObject *mo = object(s.obj());
    if (!mo) return;
    bool show = false;
    if (current_plate_contains(selection_world_box())) {
        const PresetBundle &pb = *Core::get().preset_bundle;
        const std::vector<int> plate_extruders = PlateTower(p.current_plate).get_extruders(false, pb.prints.get_edited_preset().config, pb.project_config, true, true);
        for (int extruder : plate_extruders)
            if (extruder != plate_extruders[0]) show = true;
    }
    if (!show) return;
    const ConfigOption *tower = Core::get().preset_bundle->prints.get_edited_preset().config.option("enable_prime_tower");
    const bool can_flush = tower && tower->getBool();
    Menu fm;
    const char *labels[] = {L("Flush into objects' infill"), L("Flush into this object"), L("Flush into objects' support")};
    for (int i = 0; i < 3; ++i) fm.check(_u8L(labels[i]), "flush:" + std::to_string(i), flush_value(*mo, i), can_flush);
    m.sub(_u8L("Flush Options"), fm);
}

void change_filament(Menu &m, const Sel &s)   // append_menu_item_change_filament
{
    const int cnt = filaments_count();
    if (cnt <= 1 || s.objs.empty()) return;
    ModelObject *mo = object(s.objs.front());
    const bool single = s.objs.size() == 1 && s.vols.size() <= 1;
    const ModelVolume *vol = (single && s.vols.size() == 1 && mo) ? mo->volumes[s.vols[0].second] : nullptr;
    if (vol && vol->type() != ModelVolumeType::MODEL_PART && vol->type() != ModelVolumeType::PARAMETER_MODIFIER) return;
    bool has_modifier = false;
    for (auto &[o, v] : s.vols)
        if (object(o) && object(o)->volumes[v]->type() == ModelVolumeType::PARAMETER_MODIFIER) has_modifier = true;
    Menu fm;
    PresetBundle &pb = *Core::get().preset_bundle;
    auto *colours = Core::get().full_config().option<ConfigOptionStrings>("filament_colour");
    for (int i = has_modifier ? 0 : 1; i <= cnt; ++i) {
        std::string name = _u8L("Default");
        if (i > 0) {
            const Preset *preset = pb.filaments.find_preset(pb.filament_presets[i - 1]);
            name = preset ? preset->label(false) : (boost::format(_u8L("Filament %d")) % i).str();
        }
        json n = {{"label", name}, {"id", "filament:" + std::to_string(i)}, {"enabled", true}};
        if (i > 0 && colours && i - 1 < int(colours->values.size())) n["color"] = colours->values[i - 1];
        fm.items.push_back(n);
    }
    m.sub(single ? _u8L("Change Filament") : _u8L("Set Filament for selected items"), fm);
}

void convert_unit(Menu &m, const Sel &s)   // append_menu_items_convert_unit
{
    if (s.objs.empty()) return;
    auto respects = [](const ModelVolume *v, ConversionType t) {
        return (t == ConversionType::CONV_FROM_INCH && v->source.is_converted_from_inches) ||
               (t == ConversionType::CONV_TO_INCH && !v->source.is_converted_from_inches) ||
               (t == ConversionType::CONV_FROM_METER && v->source.is_converted_from_meters) ||
               (t == ConversionType::CONV_TO_METER && !v->source.is_converted_from_meters);
    };
    auto can = [&](ConversionType t) {
        for (int o : s.objs) {
            ModelObject *mo = object(o);
            if (s.vols.empty()) { for (auto *v : mo->volumes) if (respects(v, t)) return false; }
            else for (auto &[oo, vi] : s.vols) if (oo == o && respects(mo->volumes[vi], t)) return false;
        }
        return true;
    };
    const std::pair<ConversionType, const char *> items[] = {{ConversionType::CONV_FROM_INCH, L("Convert from Inches")},
                                                             {ConversionType::CONV_TO_INCH, L("Restore to Inch")},
                                                             {ConversionType::CONV_FROM_METER, L("Convert from Meters")},
                                                             {ConversionType::CONV_TO_METER, L("Restore to Meter")}};
    for (auto &[t, label] : items)
        if (can(t)) m.item(_u8L(label), "convert:" + std::to_string(int(t)));
}

void change_type(Menu &m, const Sel &s)   // append_menu_item_change_type
{
    std::set<ModelVolumeType> present;
    bool text_or_svg = false;
    for (auto &[o, v] : s.vols) {
        const ModelVolume *mv = object(o)->volumes[v];
        present.insert(mv->is_precise_seam() ? ModelVolumeType::PRECISE_SEAM_CENTER : mv->type());
        text_or_svg |= mv->is_text() || mv->is_svg();
    }
    Menu tm;
    const std::pair<ModelVolumeType, const char *> types[] = {
        {ModelVolumeType::MODEL_PART, L("Part")}, {ModelVolumeType::NEGATIVE_VOLUME, L("Negative Part")},
        {ModelVolumeType::PARAMETER_MODIFIER, L("Modifier")}, {ModelVolumeType::SUPPORT_BLOCKER, L("Support Blocker")},
        {ModelVolumeType::SUPPORT_ENFORCER, L("Support Enforcer")}, {ModelVolumeType::PRECISE_SEAM_CENTER, L("Precise Seam")}};
    for (auto &[t, label] : types) {
        const bool blocked = text_or_svg && (t == ModelVolumeType::SUPPORT_BLOCKER || t == ModelVolumeType::SUPPORT_ENFORCER || t == ModelVolumeType::PRECISE_SEAM_CENTER);
        tm.check(_u8L(label), "type:" + std::to_string(int(t)), present.count(t) > 0, !blocked);
    }
    m.sub(_u8L("Change Type"), tm);
}

void precise_seam_submenu(Menu &m, const Sel &s)   // append_menu_item_precise_seam_submenu
{
    if (s.vols.empty()) return;
    std::set<ModelVolumeType> present;
    for (auto &[o, v] : s.vols) {
        const ModelVolume *mv = object(o)->volumes[v];
        if (!mv->is_precise_seam()) return;
        present.insert(mv->type());
    }
    Menu pm;
    const std::pair<const char *, ModelVolumeType> ps[] = {
        {L("Seam Center"), ModelVolumeType::PRECISE_SEAM_CENTER}, {L("Seam Left"), ModelVolumeType::PRECISE_SEAM_LEFT},
        {L("Seam Right"), ModelVolumeType::PRECISE_SEAM_RIGHT}, {L("Seam Enforced"), ModelVolumeType::PRECISE_SEAM_ENFORCED},
        {L("Seam Blocked"), ModelVolumeType::PRECISE_SEAM_BLOCKED}, {L("Seam Neutral"), ModelVolumeType::PRECISE_SEAM_NEUTRAL}};
    for (auto &[label, t] : ps) pm.check(_u8L(label), "pstype:" + std::to_string(int(t)), present.count(t) > 0);
    m.sub(_u8L("Precise Seam Type"), pm, true, "menu_precise_seam_type");
}

void export_items(Menu &m, const Sel &s, bool multi)
{
    const bool single_ok = s.full_objects && s.objs.size() == 1, multi_ok = s.full_objects && s.objs.size() > 1;
    m.item(_u8L("Export as one STL") + "...", "export_stl", multi ? multi_ok : single_ok);
    if (multi) m.item(_u8L("Export as STLs") + "...", "export_stls", multi_ok);
    m.item(_u8L("Export as one DRC") + "...", "export_drc", multi ? multi_ok : single_ok);
    if (multi) m.item(_u8L("Export as DRCs") + "...", "export_drcs", multi_ok);
}

bool any_text(const Sel &s, bool svg)
{
    if (s.vols.size() != 1) return false;
    const ModelVolume *v = object(s.vols[0].first)->volumes[s.vols[0].second];
    return svg ? v->is_svg() : v->is_text();
}

bool any_cut(const Sel &s)
{
    for (int o : s.objs)
        if (object(o) && object(o)->is_cut()) return true;
    return false;
}

// can_edit_text / can_edit_svg on an object selection: Selection::volumes_count() == 1, i.e. one selected instance of an
// object with a single volume; that volume, else null
const ModelVolume *single_selected_volume(const Sel &s)
{
    ModelObject *mo = object(s.obj());
    if (!mo || mo->volumes.size() != 1 || !s.vols.empty()) return nullptr;
    size_t insts = 0;
    for (const SelItem &it : Plater::get().selection)
        if (it.obj == s.obj() && it.vol < 0) insts += it.inst < 0 ? mo->instances.size() : 1;
    return insts == 1 ? mo->volumes[0] : nullptr;
}

// Plater::can_scale_to_print_volume: whole objects only, none of them cut, on a rectangular or round bed
bool can_scale_to_fit(const Sel &s)
{
    if (s.objs.empty() || !s.vols.empty() || any_cut(s)) return false;
    const BuildVolume_Type type = BuildVolume(Plater::get().bed_shape(), Plater::get().printable_height(), {}, {}).type();
    return type == BuildVolume_Type::Rectangle || type == BuildVolume_Type::Circle;
}

// append_menu_item_transform(mirror, scalable): the "Mirror:" header and its three axes, then Scale to build volume;
// the object menus append the unit conversions after it
Menu transform_menu(const Sel &s, bool with_mirror, bool scalable)
{
    Menu tr;
    if (with_mirror) {
        tr.item(_u8L("Mirror") + ":", "header:mirror", false);
        tr.item(_u8L("Along X Axis"), "mirror:x", true, nullptr, "menu_mirror_x");
        tr.item(_u8L("Along Y Axis"), "mirror:y", true, nullptr, "menu_mirror_y");
        tr.item(_u8L("Along Z Axis"), "mirror:z", true, nullptr, "menu_mirror_z");
    }
    if (scalable) {
        tr.sep();
        tr.item(_u8L("Scale to build volume"), "scale_to_fit", can_scale_to_fit(s));
        tr.sep();
    }
    return tr;
}

// append_menu_item_modify(multi, splittable, mesh, mesh_boolean): Split (header, To Objects, To Parts), Mesh boolean,
// Simplify and Subdivision (single selections), Fix Model
Menu modify_menu(const Sel &s, bool splittable, bool boolean, bool simplify)
{
    ModelObject *mo = object(s.obj());
    Menu md;
    if (splittable) {
        md.item(_u8L("Split") + ":", "header:split", false);
        md.item(_u8L("To Objects"), "split:objects", can_split(s, true), nullptr, "menu_split_objects");
        md.item(_u8L("To Parts"), "split:parts", can_split(s, false), nullptr, "menu_split_parts");
        md.sep();
    }
    if (boolean) {
        md.item(_u8L("Mesh boolean"), "mesh_boolean", mo && mo->volumes.size() > 1);
        md.sep();
    }
    if (simplify) {
        md.item(_u8L("Simplify Model"), "simplify", mo != nullptr);
        // a part: its own mesh must be closed; an object: all of it
        const bool closed = s.vols.size() == 1 && mo ? mo->volumes[s.vols[0].second]->mesh().stats().open_edges == 0
                                                     : mo && mo->get_object_stl_stats().open_edges == 0;
        md.item(_u8L("Subdivision mesh") + _u8L("(Lost color)"), "smooth", closed);
        md.sep();
    }
    md.item(_u8L("Fix Model"), "fix", true);
    return md;
}

// append_menu_item_more(multi, export_op): Reload from disk, Replace 3D file (single), Replace all, then the exports
Menu more_menu(const Sel &s, bool multi, bool export_op)
{
    Menu more;
    more.item(_u8L("Reload from disk"), "reload", can_reload_from_disk(), shortcut_display(GUI::Shortcut::ReloadFromDisk).c_str());
    more.sep();
    if (!multi) more.item(_u8L("Replace 3D file") + "...", "replace", can_replace_with_stl());
    more.item(_u8L("Replace all with 3D files") + "...", "replace_all", true);
    if (export_op) {
        more.sep();
        export_items(more, s, multi);
    }
    return more;
}

// the auto-drop and printable checks of the multi-selection menus: checked when every selected object has it
bool all_auto_drop(const Sel &s)
{
    for (int o : s.objs)
        if (!object(o)->auto_drop) return false;
    return !s.objs.empty();
}

// append_menu_item_change_extruder (the Assembly view's menus): Default, then each filament; for one item its current
// filament is marked "(current)" and disabled
void change_extruder(Menu &m, const Sel &s)
{
    const int cnt = filaments_count();
    if (cnt <= 1 || s.objs.empty()) return;
    const bool single = s.objs.size() == 1 && s.vols.size() <= 1;
    int current = -1;
    if (single) {
        ModelObject *mo = object(s.objs.front());
        const ModelConfigObject &cfg = s.vols.empty() ? mo->config : mo->volumes[s.vols[0].second]->config;
        current = cfg.has("extruder") ? cfg.extruder() : 1;
    }
    Menu fm;
    PresetBundle &pb = *Core::get().preset_bundle;
    auto *colours = Core::get().full_config().option<ConfigOptionStrings>("filament_colour");
    for (int i = 0; i <= cnt; ++i) {
        std::string name = _u8L("Default");
        if (i > 0) {
            const Preset *preset = pb.filaments.find_preset(pb.filament_presets[i - 1]);
            name = preset ? preset->label(false) : (boost::format(_u8L("Filament %d")) % i).str();
        }
        if (i == current) name += " (" + _u8L("current") + ")";
        json n = {{"label", name}, {"id", "filament:" + std::to_string(i)}, {"enabled", i != current}};
        if (i > 0 && colours && i - 1 < int(colours->values.size())) n["color"] = colours->values[i - 1];
        fm.items.push_back(n);
    }
    m.sub(single ? _u8L("Change filament") : _u8L("Set filament for selected items"), fm);
}

// the (ModelVolume id, ModelInstance id) pairs the selection covers in the Assembly view, which draws model parts only
std::vector<std::pair<size_t, size_t>> assembly_volumes()
{
    std::vector<std::pair<size_t, size_t>> out;
    for (const SelItem &it : Plater::get().selection) {
        ModelObject *mo = object(it.obj);
        if (!mo) continue;
        for (size_t i = 0; i < mo->instances.size(); ++i) {
            if (it.inst >= 0 && int(i) != it.inst) continue;
            for (size_t v = 0; v < mo->volumes.size(); ++v)
                if (it.vol >= 0 ? int(v) == it.vol : mo->volumes[v]->is_model_part())
                    out.push_back({mo->volumes[v]->id().id, mo->instances[i]->id().id});
        }
    }
    return out;
}

// ---------------------------------------------------------------------------------------------------------------
// the menus

json default_menu()   // create_default_menu
{
    Menu m, prim, handy;
    add_generic(prim, "invalid");
    for (auto &h : handy_models()) handy.item(_u8L(h.label), std::string("handy:") + h.key);
    m.sub(_u8L("Add Primitive"), prim, true, "menu_add_part");
    m.sub(_u8L("Add Handy models"), handy, true, "menu_add_part");
    m.item(_u8L("Add Models"), "add_models", !Slicer::get().running(), nullptr, "menu_add_part");   // Plater::can_add_model
    m.sep();
    // the canvas' flag (are_view3D_labels_shown); off in the Assembly view (is_view3D_shown)
    m.check(_u8L("Show Labels"), "show_labels", Viewport::get().labels_shown(), !Plater::get().assemble_view);
    return m.items;
}

// PartPlate's right-click menu (MenuFactory::create_plate_menu, plate_menu's Edit Plate Name / Lock / Delete Plate): for
// the current plate, which menu.get {plate} selects first as the desktop does (select_plate_by_hover_id)
static json plate_menu(int i)
{
    Plater &p = Plater::get();
    const bool has = !p.plates[i].instances.empty(), any = !p.model().objects.empty(), many = p.plates.size() > 1;
    Menu m, order, order_all, modify, prim, handy;
    m.item(_u8L("Select All"), "plate:select_all", has);
    m.item(_u8L("Select All Plates"), "plate:select_all_plates", any && many);
    m.item(_u8L("Delete All"), "plate:delete_all", has);
    m.item(_u8L("Arrange"), "plate:arrange", has);
    m.item(_u8L("Auto Rotate"), "plate:orient", has);
    static const std::pair<const char *, const char *> orders[] = {{"name", "Name"}, {"filament", "Filament"}, {"height", "Height"}, {"size", "Size"}};
    for (auto &[key, label] : orders) {
        order.item(_u8L(label), std::string("order:") + key, has);
        order_all.item(_u8L(label), std::string("order_all:") + key, true);
    }
    order.sep();
    order.sub(_u8L("All Plates"), order_all, many);
    m.sub(_u8L("Order By"), order, any);
    modify.item(_u8L("Fix All"), "plate:fix_all", has);
    modify.item(_u8L("Fix All Plates"), "plate:fix_all_plates", any);
    m.sub(_u8L("Modify"), modify, any);
    m.sep();
    m.item(_u8L("Edit Plate Name"), "plate:rename");
    m.item(p.plates[i].locked ? _u8L("Unlock") : _u8L("Lock"), "plate:lock");
    m.item(_u8L("Delete Plate"), "plate:delete", many);   // Plater::can_delete_plate
    m.sep();
    add_generic(prim, "invalid");
    for (auto &h : handy_models()) handy.item(_u8L(h.label), std::string("handy:") + h.key);
    m.sub(_u8L("Add Primitive"), prim, true, "menu_add_part");
    m.sub(_u8L("Add Handy models"), handy, true, "menu_add_part");
    m.item(_u8L("Add Models"), "add_models", !Slicer::get().running(), nullptr, "menu_add_part");   // Plater::can_add_model
    m.sep();
    m.item(_u8L("Reload All"), "plate:reload_all", has);
    m.sep();
    m.item(_u8L("Replace all with 3D files") + "...", "replace_all", any);
    return m.items;
}

// wxCmpNatural: digit runs compare as numbers, the rest without case
static bool natural_less(const std::string &a, const std::string &b)
{
    size_t i = 0, j = 0;
    auto digit = [](char c) { return std::isdigit((unsigned char) c) != 0; };
    while (i < a.size() && j < b.size()) {
        if (digit(a[i]) && digit(b[j])) {
            size_t i2 = i, j2 = j;
            while (i2 < a.size() && digit(a[i2])) ++i2;
            while (j2 < b.size() && digit(b[j2])) ++j2;
            std::string x = a.substr(i, i2 - i), y = b.substr(j, j2 - j);
            x.erase(0, std::min(x.find_first_not_of('0'), x.size() - 1));
            y.erase(0, std::min(y.find_first_not_of('0'), y.size() - 1));
            if (x.size() != y.size()) return x.size() < y.size();
            if (x != y) return x < y;
            i = i2, j = j2;
        } else {
            const int ca = std::tolower((unsigned char) a[i]), cb = std::tolower((unsigned char) b[j]);
            if (ca != cb) return ca < cb;
            ++i, ++j;
        }
    }
    return a.size() - i < b.size() - j;
}

// ObjectList::order_objects / sort_objects: the objects of the plate (or of every plate) sorted within the list slots
// that plate holds; choosing the order they already have reverses it
static json order_objects(const std::string &order, bool all_plates)
{
    Plater &p = Plater::get();
    Model &m = p.model();
    if (order != "name" && order != "filament" && order != "height" && order != "size") throw CommandError("unknown order " + order);
    auto sorted = [&](bool descending) {
        std::vector<ModelObject *> objs = m.objects;
        for (int pl = 0; pl < int(p.plates.size()); ++pl) {
            if (!all_plates && pl != p.current_plate) continue;
            struct Entry { std::string name; double value; ModelObject *object; };
            std::vector<size_t> slots;
            std::vector<Entry> entries;
            for (size_t o = 0; o < objs.size(); ++o) {
                if (p.plate_of(int(o), 0) != pl) continue;
                ModelObject *mo = objs[o];
                double v = 0.;
                if (order == "filament") v = mo->config.has("extruder") ? mo->config.extruder() : 1;
                else if (order != "name") {
                    const BoundingBoxf3 b = mo->instance_convex_hull_bounding_box(size_t(0));
                    v = order == "height" ? b.max.z() : b.size().prod();
                }
                slots.push_back(o);
                entries.push_back({order == "name" ? mo->name : std::string(), v, mo});
            }
            std::stable_sort(entries.begin(), entries.end(), [&](const Entry &l, const Entry &r) {
                const Entry &x = descending ? r : l, &y = descending ? l : r;
                return order == "name" ? natural_less(x.name, y.name) : x.value < y.value;
            });
            for (size_t k = 0; k < slots.size(); ++k) objs[slots[k]] = entries[k].object;
        }
        return objs;
    };
    std::vector<ModelObject *> objs = sorted(false);
    if (objs == m.objects) objs = sorted(true);
    if (objs != m.objects) {
        p.take_snapshot(_u8L("Object order changed"));
        // the plates and the selection keep their instances: their object indices follow the new order
        std::map<const ModelObject *, int> was;
        for (size_t o = 0; o < m.objects.size(); ++o) was[m.objects[o]] = int(o);
        std::vector<int> to(m.objects.size());
        for (size_t o = 0; o < objs.size(); ++o) to[was[objs[o]]] = int(o);
        auto remap = [&](std::set<std::pair<int, int>> &s) {
            std::set<std::pair<int, int>> r;
            for (auto [o, i] : s) r.insert({o >= 0 && o < int(to.size()) ? to[o] : o, i});
            s = r;
        };
        for (auto &pl : p.plates) remap(pl.instances), remap(pl.outside);
        decltype(p.selection) sel;
        for (auto e : p.selection) { if (e.obj >= 0 && e.obj < int(to.size())) e.obj = to[e.obj]; sel.insert(e); }
        p.selection = sel;
        m.objects = objs;
        p.changed();
    }
    return p.state();
}

json object_menu(const Sel &s)   // 2.5.1: create_extra_object_menu + object_menu()
{
    ModelObject *mo = object(s.obj());
    Menu m;
    // object_menu(): Invalidate cut info, then Edit text, then Edit SVG each insert themselves at the top, each with a
    // separator after it (append_menu_item_invalidate_cut_info / _edit_text / _edit_svg at pos 0)
    if (const ModelVolume *v = single_selected_volume(s); v && (v->is_svg() || v->is_text())) {
        m.item(v->is_svg() ? _u8L("Edit SVG") : _u8L("Edit text"), v->is_svg() ? "edit_svg" : "edit_text", true, nullptr, "cog");
        m.sep();
    }
    if (mo && mo->is_cut()) {
        m.item(_u8L("Invalidate cut info"), "invalidate_cut", true, nullptr, "cut_");
        m.sep();
    }
    m.item(_u8L("Clone"), "clone", true, shortcut_display(GUI::Shortcut::CloneSelected).c_str());   // append_menu_item_clone
    Menu inst;   // "Instances": append_menu_items_instance_manipulation + append_menu_item_instance_to_object
    instance_manipulation(inst, s);
    inst.sep();
    inst.item(mo && mo->instances.size() > 1 ? _u8L("Set as Individual Objects") : _u8L("Set as An Individual Object"), "instance_to_object",
              mo && mo->instances.size() > 1);
    m.sub(_u8L("Instances"), inst);
    m.sep();
    m.item(_u8L("Center"), "center", !at_plate_center(s));
    m.item(_u8L("Drop"), "drop", can_drop(s));
    Menu tr = transform_menu(s, true, true);   // + object_menu()'s append_menu_items_convert_unit
    convert_unit(tr, s);
    m.sub(_u8L("Transform"), tr);
    align_distribute(m);
    m.sub(_u8L("Modify"), modify_menu(s, true, true, true));
    m.sep();
    m.item(_u8L("Delete"), "delete", true, "Backspace");
    m.sep();
    // append_menu_items_add_volume
    const std::pair<const char *, const char *> add[] = {{"part", L("Add Part")}, {"negative", L("Add Negative Part")}, {"modifier", L("Add Modifier")},
                                                         {"support_blocker", L("Add Support Blocker")}, {"support_enforcer", L("Add Support Enforcer")},
                                                         {"precise_seam", L("Add Precise Seam")}};
    const char *icons[] = {"menu_add_part", "menu_add_negative", "menu_add_modifier", "menu_support_blocker", "menu_support_enforcer", "menu_precise_seam_add"};
    int k = 0;
    for (auto &[type, label] : add) {
        Menu sm;
        add_generic(sm, type);
        m.sub(_u8L(label), sm, mo != nullptr, icons[k++]);
    }
    m.item(_u8L("Height Range Modifier"), "height_range", mo != nullptr, nullptr, "height_range_modifier");
    m.sep();   // props marker: object_menu() puts the filament item right after it, then the flush options
    change_filament(m, s);
    flush_options(m, s);
    m.check(_u8L("Printable"), "printable", first_printable(), true, "V");
    m.check(_u8L("Auto Drop"), "auto_drop", mo && mo->auto_drop);
    m.sep();
    per_object_process(m, s);
    per_object_settings(m, s);
    m.sep();
    m.sub(_u8L("More"), more_menu(s, false, true));   // append_menu_item_more(disk_op, export_op)
    return m.items;
}

// create_bbl_part_menu + part_menu(); a text or SVG part has its own menu (create_text_part_menu / create_svg_part_menu)
json part_menu(const Sel &s)
{
    Menu m;
    const bool text = any_text(s, false), svg = any_text(s, true);
    if (text || svg) {
        m.item(text ? _u8L("Edit text") : _u8L("Edit SVG"), text ? "edit_text" : "edit_svg", true, nullptr, "cog");
        m.item(_u8L("Center"), "center", !at_plate_center(s));
        align_distribute(m);
        m.sub(_u8L("Transform"), transform_menu(s, true, false));
        m.sub(_u8L("Modify"), modify_menu(s, false, false, true));
        m.sep();
        m.item(_u8L("Delete"), "delete", true, "Backspace");
        m.sep();
        change_type(m, s);
        change_filament(m, s);
        m.sep();
        per_object_process(m, s);
        per_object_settings(m, s);
        return m.items;
    }
    m.item(_u8L("Center"), "center", !at_plate_center(s));
    m.item(_u8L("Drop"), "drop", can_drop(s));
    Menu tr = transform_menu(s, true, true);
    convert_unit(tr, s);
    m.sub(_u8L("Transform"), tr);
    align_distribute(m);
    m.sub(_u8L("Modify"), modify_menu(s, true, false, true));
    m.sep();
    m.item(_u8L("Delete"), "delete", true, "Backspace");
    m.sep();
    change_type(m, s);
    precise_seam_submenu(m, s);
    change_filament(m, s);
    m.sep();
    per_object_process(m, s);
    per_object_settings(m, s);
    m.sep();
    m.sub(_u8L("More"), more_menu(s, false, false));
    return m.items;
}

// multi_selection_menu: whole objects (objects_menu) or parts (parts_menu)
json multi_menu(const Sel &s)
{
    Menu m;
    if (s.full_objects) {
        if (!any_cut(s)) {
            m.item(_u8L("Assemble"), "assemble", s.objs.size() > 1);
            m.sep();
        }
        m.item(_u8L("Center"), "center", !at_plate_center(s));
        m.item(_u8L("Drop"), "drop", can_drop(s));
        Menu tr = transform_menu(s, false, true);
        convert_unit(tr, s);
        m.sub(_u8L("Transform"), tr);
        align_distribute(m);
        m.item(_u8L("Fix Model"), "fix");
        m.sep();
        m.item(_u8L("Delete"), "delete", true, "Backspace");
        m.sep();
        change_filament(m, s);
        m.check(_u8L("Printable"), "set_printable", first_printable(), true, "V");
        m.check(_u8L("Auto Drop"), "set_auto_drop", all_auto_drop(s));
        m.sep();
        per_object_process(m, s);
        m.sep();
        m.sub(_u8L("More"), more_menu(s, true, true));
    } else {
        m.item(_u8L("Center"), "center", !at_plate_center(s));
        m.item(_u8L("Drop"), "drop", can_drop(s));
        Menu tr = transform_menu(s, false, true);
        convert_unit(tr, s);
        m.sub(_u8L("Transform"), tr);
        align_distribute(m);
        m.sub(_u8L("Modify"), modify_menu(s, true, false, false));
        m.sep();
        m.item(_u8L("Delete"), "delete", true, "Backspace");
        m.sep();
        change_filament(m, s);
        change_type(m, s);
        precise_seam_submenu(m, s);
        m.check(_u8L("Auto Drop"), "set_auto_drop", all_auto_drop(s));
        m.sep();
        per_object_process(m, s);
        m.sep();
        m.sub(_u8L("More"), more_menu(s, true, false));
    }
    return m.items;
}

// the Assembly view's menus (assemble_object_menu / assemble_part_menu / assemble_multi_selection_menu): Hide or Show,
// Delete, the filament
json assembly_menu(const Sel &s)
{
    Menu m;
    bool one_shown = false;   // append_menu_item_set_visible: "Hide" while any selected volume is shown
    const auto &hidden = Plater::get().assemble_hidden;
    for (auto &v : assembly_volumes()) one_shown |= !hidden.count(v);
    m.item(one_shown ? _u8L("Hide") : _u8L("Show"), one_shown ? "hide" : "show");
    m.sep();
    m.item(_u8L("Delete"), "delete", true, "Backspace");
    m.sep();
    change_extruder(m, s);
    return m.items;
}

// ObjectList::show_context_menu for a row that has no 3D view menu: an instance (only "Set as An Individual Object"),
// a height range (Add Settings, by category: create_add_settings_popupmenu), all plates (Replace all)
json row_menu(const std::string &row, const json &a, const Sel &s)
{
    Menu m;
    if (row == "instance") {   // append_menu_item_instance_to_object
        ModelObject *mo = object(s.obj());
        int picked = 0;
        for (const SelItem &it : Plater::get().selection) picked += it.inst >= 0 && it.vol < 0;
        m.item(picked == 1 ? _u8L("Set as An Individual Object") : _u8L("Set as Individual Objects"), "instance_to_object",
               mo && mo->instances.size() > 1);
    } else if (row == "layer") {
        json q = {{"obj", a.at("obj")}, {"range", a.at("range")}};
        const json c = Core::get().call("objconfig.categories", q);
        Menu sm;
        for (const json &cat : c.at("categories")) sm.item(cat.at("category").get<std::string>(), "settings:" + cat.at("category").get<std::string>());
        m.sub(_u8L("Add Settings"), sm, true, "cog");
    } else if (row == "plates") {
        m.item(_u8L("Replace all with 3D files") + "...", "replace_all", true);
    } else
        throw CommandError("no row menu " + row);
    return m.items;
}

// Sidebar's filament edit button on a multi material SEMM / BBL printer (MenuFactory::create_filament_action_menu): Edit,
// "Merge with" (the other slots, mixed ones too, with their colours), Decompose Color, then Delete after a separator
json filament_menu(int slot)
{
    PresetBundle &pb = *Core::get().preset_bundle;
    const auto   &pc = pb.project_config;
    const size_t physical = pb.num_physical_filaments();
    if (slot < 0 || size_t(slot) >= physical || size_t(slot) >= pb.filament_presets.size()) throw CommandError("bad filament slot");
    const bool semm = pb.is_bbl_vendor() || pb.printers.get_edited_preset().config.opt_bool("single_extruder_multi_material");
    // get_extruder_color_icons(true): one icon per filament_multi_colour entry, none when filament_colour_type does not match
    const auto *packs = pc.option<ConfigOptionStrings>("filament_multi_colour");
    const auto *ctype = pc.option<ConfigOptionStrings>("filament_colour_type");
    const size_t n_packs = packs ? packs->values.size() : 0;
    const size_t n_type  = ctype ? std::max(ctype->values.size(), n_packs) : 0;
    const int icons = (n_packs > 0 && n_type == n_packs) ? int(n_packs) : 0;
    const int filaments_cnt = semm ? icons : 0;
    const auto *colours = pc.option<ConfigOptionStrings>("filament_colour");
    Menu m, merge;
    m.item(_u8L("Edit"), "filament_edit:" + std::to_string(slot));
    for (int i = 0; i < filaments_cnt; ++i) {
        if (i == slot) continue;
        const Preset *preset = i < int(pb.filament_presets.size()) ? pb.filaments.find_preset(pb.filament_presets[i]) : nullptr;
        json n = {{"label", preset ? preset->label(false) : (boost::format(_u8L("Filament %d")) % (i + 1)).str()},
                  {"id", "filament_merge:" + std::to_string(slot) + ":" + std::to_string(i)}, {"enabled", true}, {"slot", i}};
        if (colours && i < int(colours->values.size())) n["color"] = colours->values[i];
        if (packs && i < int(packs->values.size())) n["colors"] = packs->values[i];
        merge.items.push_back(n);
    }
    m.sub(_u8L("Merge with"), merge, filaments_cnt > 1);
    m.item(_u8L("Decompose Color"), "filament_decompose:" + std::to_string(slot), physical >= 2);
    m.sep();
    m.item(_u8L("Delete"), "filament_delete:" + std::to_string(slot), physical > 1 && semm);
    m.items.back()["tooltip"] = _u8L("Delete this filament");
    return m.items;
}

// the preset combos' last entries (PlaterPresetComboBox::update, the edit_preset_list icon): the filament combo's
// "Add/Remove filament" (the setup guide's filament page), the printer combo's "Select/Remove printers (system presets)"
// (its printer page) and "Create printer" (CreatePrinterPresetDialog)
json combo_extras(const std::string &type)
{
    Menu m;
    if (type == "filament") m.item(_u8L("Add/Remove filament"), "combo:filaments", true, nullptr, "edit_preset_list");
    else if (type == "printer") {
        m.item(_u8L("Select/Remove printers (system presets)"), "combo:printers", true, nullptr, "edit_preset_list");
        m.item(_u8L("Create printer"), "combo:create_printer", true, nullptr, "edit_preset_list");
    } else if (type != "print") throw CommandError("unknown combo " + type);
    return m.items;
}

json build(const json &a)
{
    if (a.contains("filament")) {
        const int slot = a.at("filament").get<int>();
        PresetBundle &pb = *Core::get().preset_bundle;
        const bool semm = pb.is_bbl_vendor() || pb.printers.get_edited_preset().config.opt_bool("single_extruder_multi_material");
        // init_filament_combo's edit button: no menu on a single material / multi extruder printer (the slot's settings)
        if (!(semm && pb.num_physical_filaments() > 1)) {
            if (slot < 0 || size_t(slot) >= pb.num_physical_filaments()) throw CommandError("bad filament slot");
            return {{"kind", "none"}, {"slot", slot}, {"items", json::array()}, {"edit", "filament_edit:" + std::to_string(slot)}};
        }
        return {{"kind", "filament"}, {"slot", slot}, {"items", filament_menu(slot)}};
    }
    if (a.contains("combo")) return {{"kind", "combo"}, {"type", a["combo"]}, {"items", combo_extras(a["combo"].get<std::string>())}};
    if (a.contains("plate")) {
        Plater &p = Plater::get();
        const int i = a.at("plate").get<int>();
        if (i < 0 || i >= int(p.plates.size())) throw CommandError("no plate " + std::to_string(i));
        if (i != p.current_plate) Core::get().call("plate.select", {{"plate", i}});
        return {{"kind", "plate"}, {"plate", i}, {"items", plate_menu(i)}};
    }
    Sel s = selection();
    if (const std::string row = a.value("row", ""); !row.empty()) {
        // ObjectList::show_context_menu: the list shows no menu while Preview is shown
        if (Viewport::get().preview()) return {{"kind", "none"}, {"items", json::array()}};
        if (row != "list") return {{"kind", row}, {"items", row_menu(row, a, s)}};
        // "list": a right-click on an object / part row, on the list's current selection. Several instances of one
        // object (selected_instances_of_same_object) give the instance menu; otherwise the 3D view's menu for the
        // same selection (object, part / text / SVG part, multi), never the Assembly view's.
        const auto &sel = Plater::get().selection;
        const bool insts = sel.size() > 1 && s.objs.size() == 1 &&
                           std::all_of(sel.begin(), sel.end(), [](const SelItem &it) { return it.inst >= 0 && it.vol < 0; });
        if (insts) return {{"kind", "instance"}, {"items", row_menu("instance", a, s)}};
        if (s.objs.empty()) return {{"kind", "default"}, {"items", default_menu()}};
        if (s.objs.size() == 1 && s.vols.empty()) return {{"kind", "object"}, {"items", object_menu(s)}};
        if (s.objs.size() == 1 && s.vols.size() == 1) return {{"kind", "part"}, {"items", part_menu(s)}};
        return {{"kind", "multi"}, {"items", multi_menu(s)}};
    }
    if (Plater::get().assemble_view && !s.objs.empty()) return {{"kind", "assemble"}, {"items", assembly_menu(s)}};
    if (s.objs.empty()) return {{"kind", "default"}, {"items", default_menu()}};
    if (s.objs.size() == 1 && s.vols.empty()) return {{"kind", "object"}, {"items", object_menu(s)}};
    if (s.objs.size() == 1 && s.vols.size() == 1) return {{"kind", "part"}, {"items", part_menu(s)}};
    return {{"kind", "multi"}, {"items", multi_menu(s)}};
}

// ---------------------------------------------------------------------------------------------------------------
// actions

ModelVolumeType volume_type(const std::string &t)
{
    if (t == "part") return ModelVolumeType::MODEL_PART;
    if (t == "negative") return ModelVolumeType::NEGATIVE_VOLUME;
    if (t == "modifier") return ModelVolumeType::PARAMETER_MODIFIER;
    if (t == "support_blocker") return ModelVolumeType::SUPPORT_BLOCKER;
    if (t == "support_enforcer") return ModelVolumeType::SUPPORT_ENFORCER;
    if (t == "precise_seam") return ModelVolumeType::PRECISE_SEAM_CENTER;
    return ModelVolumeType::INVALID;
}

// GUI_ObjectList.cpp create_mesh
// round 6: the shape's canonical name (the menu's ids are "Cube", "Cylinder", ...), whatever its case; empty when unknown
static std::string shape_name(const std::string &name)
{
    for (const char *n : {"Cube", "Cylinder", "Sphere", "Slab", "Cone", "Disc", "Torus"})
        if (boost::iequals(name, n)) return n;
    return {};
}

// T29 (2.5.1 GUI_ObjectList.cpp 2513-2612): the primitive size dialog (enable_primitive_size_dialog) and 2.5.1's meshes
struct PrimitiveField { std::string label; double value; };

// primitive_size_fields: the dimensions the size dialog asks for, filled with the default size of the primitive
static std::vector<PrimitiveField> primitive_size_fields(const std::string &type_name)
{
    BoundingBoxf bed = Plater::get().bed_box();
    const double side = 0.1 * std::max(bed.size().x(), bed.size().y());   // get_size_proportional_to_max_bed_size(0.1)
    if (type_name == "Cube") return {{_u8L("X"), side}, {_u8L("Y"), side}, {_u8L("Z"), side}};
    if (type_name == "Cylinder" || type_name == "Cone") return {{_u8L("Diameter"), side}, {_u8L("Height"), side}};
    if (type_name == "Sphere") return {{_u8L("Diameter"), side}};
    if (type_name == "Disc") return {{_u8L("Diameter"), side}, {_u8L("Height"), 0.2}};
    if (type_name == "Torus") return {{_u8L("Inner diameter"), 0.75 * side}, {_u8L("Tube diameter"), 0.25 * side}};
    return {};
}

// apply_saved_primitive_size: the size the user saved (app config section "primitive_size", key = the shape), space
// separated, replaces the defaults only when the count matches and every value is > 0
static void apply_saved_primitive_size(std::vector<PrimitiveField> &fields, const std::string &saved)
{
    std::vector<std::string> tokens;
    boost::split(tokens, saved, boost::is_space(), boost::token_compress_on);
    if (tokens.size() != fields.size()) return;
    std::vector<double> values;
    for (const std::string &token : tokens) {
        const double value = string_to_double_decimal_point(token);
        if (!std::isfinite(value) || value <= 0.) return;
        values.push_back(value);
    }
    for (size_t i = 0; i < fields.size(); ++i) fields[i].value = values[i];
}

// primitive_size: interactive (default; false from the calibration plater as 2.5.1 Plater.cpp 17010) starts from the saved
// size; the dialog's answer arrives from the app as size (PrimitiveSizeDialog::get_values, checked as read_values),
// save_as_default and dont_show_again. Otherwise the built-in default size.
static std::vector<double> primitive_size(const std::string &type_name, const json &a)
{
    std::vector<PrimitiveField> fields = primitive_size_fields(type_name);
    AppConfig *cfg = Core::get().app_config.get();
    const bool interactive = !a.contains("interactive") || a["interactive"].is_null() || a["interactive"].get<bool>();
    if (interactive && !fields.empty()) {
        apply_saved_primitive_size(fields, cfg->get("primitive_size", type_name));
        if (a.contains("size") && !a["size"].is_null()) {
            const json &sz = a["size"];
            if (!sz.is_array() || sz.size() != fields.size())
                throw CommandError(type_name + " takes " + std::to_string(fields.size()) + " size values");
            std::vector<double> values;
            for (const json &v : sz) {
                const double value = v.is_number() ? v.get<double>() : NAN;
                if (!std::isfinite(value)) throw CommandError(_u8L("Invalid numeric input."));
                if (value <= 0.) throw CommandError(_u8L("The size must be greater than zero"));
                values.push_back(value);
            }
            if (a.value("dont_show_again", false)) cfg->set_bool("enable_primitive_size_dialog", false);
            if (a.value("save_as_default", false)) {
                std::string saved;
                for (double value : values) saved += (saved.empty() ? "" : " ") + float_to_string_decimal_point(value);
                cfg->set_str("primitive_size", type_name, saved);
            }
            return values;
        }
    }
    std::vector<double> size;
    for (const PrimitiveField &f : fields) size.push_back(f.value);
    return size;
}

// primitive_angle_step: keeps the facets of a circle of this radius within 0.002 mm of it, in 16 to 720 segments
static double primitive_angle_step(double radius)
{
    const double step = 2. * std::acos(1. - std::min(1., 0.002 / radius));
    return std::clamp(step, 2. * PI / 720., 2. * PI / 16.);
}

// create_mesh (2.5.1): size holds the values of primitive_size_fields(type_name)
TriangleMesh create_mesh(const std::string &type_name, const std::vector<double> &size, const BoundingBoxf3 &bb)
{
    if (type_name == "Cube") return TriangleMesh(its_make_cube(size[0], size[1], size[2]));
    if (type_name == "Cylinder" || type_name == "Disc")
        return TriangleMesh(its_make_cylinder(0.5 * size[0], size[1], primitive_angle_step(0.5 * size[0])));
    if (type_name == "Sphere") return TriangleMesh(its_make_sphere(0.5 * size[0], primitive_angle_step(0.5 * size[0])));
    if (type_name == "Slab") return TriangleMesh(its_make_cube(bb.size().x() * 1.5, bb.size().y() * 1.5, bb.size().z() * 0.5));
    if (type_name == "Cone") return TriangleMesh(its_make_cone(0.5 * size[0], size[1], primitive_angle_step(0.5 * size[0])));
    if (type_name == "Torus") {
        const double tube_radius = 0.5 * size[1];
        const double radius      = 0.5 * size[0] + tube_radius;
        return TriangleMesh(its_make_torus(radius, tube_radius, primitive_angle_step(radius + tube_radius), primitive_angle_step(tube_radius)));
    }
    return {};
}

// object.shape_size: what PrimitiveSizeDialog shows for the shape (the app draws it when dialog is true): title, fields
// (saved size applied, text = double_to_string(value, 2)), the Uniform scale box with 2+ fields, texts
json shape_size(const json &a)
{
    const std::string type_name = shape_name(str_arg(a, "shape"));
    if (type_name.empty()) throw CommandError("unknown shape " + str_arg(a, "shape"));
    AppConfig *cfg = Core::get().app_config.get();
    std::vector<PrimitiveField> fields = primitive_size_fields(type_name);
    apply_saved_primitive_size(fields, cfg->get("primitive_size", type_name));
    json f = json::array();
    for (const PrimitiveField &x : fields)
        f.push_back({{"label", x.label}, {"value", x.value}, {"text", GUI::double_to_string(x.value, 2).ToStdString()}});
    return {{"dialog", !fields.empty() && cfg->get_bool("enable_primitive_size_dialog")},
            {"title", _u8L(type_name.c_str())}, {"fields", f}, {"uniform", fields.size() > 1}, {"unit", _u8L("mm")},
            {"texts", {{"uniform", _u8L("Uniform scale")},
                       {"uniform_tooltip", _u8L("Changing one dimension changes the others in proportion.")},
                       {"save_as_default", _u8L("Save these settings as default")},
                       {"save_as_default_tooltip", _u8L("If enabled, these dimensions are used for this shape from now on, also when this dialog is not shown.")},
                       {"dont_show_again", _u8L("Don't show again")},
                       {"dont_show_again_tooltip", _u8L("If enabled, shapes are added at their default size without asking. The dialog can be turned back on in Preferences.")},
                       {"not_positive", _u8L("The size must be greater than zero")},
                       {"invalid", _u8L("Invalid numeric input.")}}}};
}

// ObjectList::load_generic_subobject (a part / modifier / ... on the selected object)
json add_generic_volume(const std::string &shape, ModelVolumeType type, const json &a)
{
    // round 6: an unknown shape made an empty volume without a convex hull, and project.state then crashed reading it
    const std::string type_name = shape_name(shape);
    if (type_name.empty()) throw CommandError("unknown shape " + shape);
    if (type == ModelVolumeType::INVALID) throw CommandError("unknown part type");
    Plater &p = Plater::get();
    Sel s = selection();
    ModelObject *mo = object(s.obj());
    if (!mo) throw CommandError("no object selected");
    int inst = 0;
    for (auto &it : p.selection) if (it.obj == s.obj() && it.inst >= 0) inst = it.inst;
    const std::vector<double> size = primitive_size(type_name, a);   // before the snapshot, as 2.5.1 (a bad size adds nothing)
    p.take_snapshot(_u8L("Add primitive"));
    BoundingBoxf3 instance_bb = mo->instance_bounding_box(inst);
    TriangleMesh mesh = create_mesh(type_name, size, instance_bb);
    ModelVolume *nv = mo->add_volume(std::move(mesh), type);
    const Geometry::Transformation &it = mo->instances[inst]->get_transformation();
    nv->set_transformation(it.get_matrix_no_offset().inverse());
    const BoundingBoxf3 mesh_bb = nv->mesh().bounding_box();
    Vec3d offset = type_name == "Slab" ? Vec3d(0., 0., 0.5 * mesh_bb.size().z() + instance_bb.min.z() - it.get_offset().z())
                                       : Vec3d(instance_bb.max.x(), instance_bb.min.y(), instance_bb.min.z()) + 0.5 * mesh_bb.size() - it.get_offset();
    nv->set_offset(it.get_matrix_no_offset().inverse() * offset);
    nv->name = _u8L("Generic") + "-" + _u8L(type_name.c_str());
    int extruder_id = 0;
    if (nv->type() == ModelVolumeType::MODEL_PART && mo->config.has("extruder")) extruder_id = mo->config.opt_int("extruder");
    nv->config.set_key_value("extruder", new ConfigOptionInt(extruder_id));
    nv->source.is_from_builtin_objects = true;
    // ModelObject::sort_volumes, then select the new volume (reorder_volumes_and_get_selection)
    mo->sort_volumes(true);
    int vi = int(std::find(mo->volumes.begin(), mo->volumes.end(), nv) - mo->volumes.begin());
    mo->invalidate_bounding_box();
    p.selection = {{s.obj(), -1, vi}};
    p.changed();
    json st = p.state();
    st["switch_to_objects"] = true;   // params_panel()->switch_to_object(true)
    if (Core::get().app_config->get("do_not_show_modifer_tips").empty())
        st["tip"] = {{"title", _u8L("Add Modifier")}, {"text", _u8L("Switch to per-object setting mode to edit modifier settings.")}, {"key", "do_not_show_modifer_tips"}};
    return st;
}

// ObjectList::load_shape_object / load_mesh_object (a new object)
json add_shape_object(const std::string &shape, const json &a)
{
    const std::string type_name = shape_name(shape);   // round 6: as add_generic_volume
    if (type_name.empty()) throw CommandError("unknown shape " + shape);
    Plater &p = Plater::get();
    const std::vector<double> size = primitive_size(type_name, a);
    p.take_snapshot(_u8L("Add Primitive"));
    TriangleMesh mesh = create_mesh(type_name, size, BoundingBoxf3());
    const DynamicPrintConfig &cfg = Core::get().full_config();
    if (type_name != "Cube" && cfg.has("fan_direction") && cfg.has("auxiliary_fan"))
        orientation::orient_for_cooling(mesh, cfg.option<ConfigOptionEnum<FanDirection>>("fan_direction")->value);
    Model &model = p.model();
    BoundingBoxf3 bb = mesh.bounding_box();
    ModelObject *no = model.add_object();
    no->name = _u8L(type_name.c_str());
    no->add_instance();
    ModelVolume *nv = no->add_volume(mesh);
    nv->name = no->name;
    no->sort_volumes(true);
    no->config.set_key_value("extruder", new ConfigOptionInt(1));
    no->invalidate_bounding_box();
    no->translate(-bb.center());
    // the nearest empty cell from the bed centre (Plater::get_empty_cells)
    json r = Core::get().call("project.nearest_empty_cell", json::object());
    Vec2d cell(r.at(0).get<double>(), r.at(1).get<double>());
    no->instances[0]->set_offset(to_3d(cell, -no->origin_translation.z()));
    no->ensure_on_bed();
    Geometry::Transformation t = no->instances[0]->get_transformation();
    no->instances[0]->set_assemble_transformation(t);
    p.selection = {{int(model.objects.size()) - 1, -1, -1}};
    p.changed();
    return p.state();
}

// MenuFactory::load_handy_model
json load_handy(const std::string &key)
{
    for (auto &h : handy_models()) {
        if (key != h.key) continue;
        json paths = json::array();
        for (const char *f : h.files) paths.push_back((fs::path(resources_dir()) / "handy_models" / f).string());
        json st = Core::get().call("project.load", {{"paths", paths}, {"load_config", false}});
        if (h.arrange) st = Core::get().call("arrange", {{"plate", Plater::get().current_plate}});
        return st;
    }
    throw CommandError("unknown model");
}

// ObjectList::split_instances
json instance_to_object()
{
    Plater &p = Plater::get();
    Model &m = p.model();
    Sel s = selection();
    int obj = s.obj();
    if (!object(obj)) return nullptr;
    p.take_snapshot(_u8L("Instances to Separated Objects"));
    std::set<int> insts;
    bool whole = false;
    for (auto &it : p.selection) { if (it.obj != obj) continue; if (it.inst < 0) whole = true; else insts.insert(it.inst); }
    ModelObject *mo = m.objects[obj];
    if (whole || insts.size() == mo->instances.size()) {
        // instances_to_separated_objects: every instance but the first becomes its own object
        for (int i = int(mo->instances.size()) - 1; i > 0; --i) {
            ModelObject *copy = m.add_object(*m.objects[obj]);
            for (int k = int(copy->instances.size()) - 1; k >= 0; --k) if (k != i) copy->delete_instance(k);
            m.objects[obj]->delete_instance(i);
        }
    } else {
        ModelObject *copy = m.add_object(*mo);
        for (int k = int(copy->instances.size()) - 1; k >= 0; --k) if (!insts.count(k)) copy->delete_instance(k);
        for (auto it = insts.rbegin(); it != insts.rend(); ++it) m.objects[obj]->delete_instance(*it);
    }
    p.selection.clear();
    p.changed();
    return p.state();
}

// ObjectList::fix_through_cgal: ModelVolume::repair with progress, then a summary
json fix(const json &a)
{
    Plater &p = Plater::get();
    Sel s = selection();
    std::vector<std::pair<ModelObject *, std::vector<ModelVolume *>>> work;
    if (a.contains("objs")) {   // the plate menu's Fix All / Fix All Plates (ObjectList::fix_all_through_cgal)
        for (int o : a.at("objs")) if (object(o)) work.push_back({object(o), object(o)->volumes});
    } else if (s.vols.empty()) for (int o : s.objs) work.push_back({object(o), object(o)->volumes});
    else for (auto &[o, v] : s.vols) work.push_back({object(o), {object(o)->volumes[v]}});
    if (work.empty()) return nullptr;
    p.take_snapshot(_u8L("Repairing model object"));
    const bool keep_painting = Core::get().app_config->get_bool("keep_painting");
    std::vector<std::string> ok, unchanged;
    std::vector<std::pair<std::string, std::string>> failed;
    size_t n = 0, total = 0;
    for (auto &w : work) total += w.second.size();
    for (auto &[mo, vols] : work) {
        bool modified = false;
        std::string errors;
        for (ModelVolume *v : vols) {
            Host::event("progress", {{"text", _u8L("Repairing model object") + ": " + mo->name}, {"percent", int(100 * n / std::max<size_t>(1, total))}});
            MeshRepairStats stats;
            std::string error;
            if (!v->repair(keep_painting, &stats, &error, [](int) {})) errors += (errors.empty() ? "" : "\n") + error;
            modified |= stats.modified;
            ++n;
        }
        mo->invalidate_bounding_box();
        if (modified) mo->ensure_on_bed();
        const std::string name = s.vols.empty() ? mo->name : vols.front()->name;
        if (!errors.empty()) failed.push_back({name, errors});
        else if (modified) ok.push_back(name);
        else unchanged.push_back(name);
    }
    Host::event("progress", {{"text", ""}, {"percent", -1}});
    // the summary notification (CgalFinished)
    std::string msg;
    auto plural = [](const char *one, const char *many, size_t k) { return k == 1 ? _u8L(one) : _u8L(many); };
    if (!ok.empty()) {
        msg += plural("The following model object has been repaired", "The following model objects have been repaired", ok.size()) + ":";
        for (auto &x : ok) msg += "\n   - " + x;
    }
    if (!failed.empty()) {
        msg += (msg.empty() ? "" : "\n\n") + plural("Failed to repair the following model object", "Failed to repair the following model objects", failed.size()) + ":";
        for (auto &x : failed) msg += "\n   - " + x.first + ": " + x.second;
    }
    if (!unchanged.empty())
        msg += (msg.empty() ? "" : "\n\n") +
               (boost::format(plural("%1$d model object needed no repair.", "%1$d model objects needed no repair.", unchanged.size())) % unchanged.size()).str();
    p.changed();
    json st = p.state();
    st["notice"] = msg;
    return st;
}

// ObjectList::smooth_mesh
json smooth(const json &a)
{
    Plater &p = Plater::get();
    Sel s = selection();
    ModelObject *mo = object(s.objs.empty() ? -1 : s.objs.front());
    if (!mo) return nullptr;
    std::vector<ModelVolume *> vols;
    if (s.vols.empty()) vols = mo->volumes; else for (auto &[o, v] : s.vols) vols.push_back(object(o)->volumes[v]);
    size_t future = 0;
    for (auto *v : vols) future += v->mesh().facets_count() * 4;
    if (future > 1000000 && !a.value("confirmed", false)) {
        const std::string name = s.vols.empty() ? mo->name : vols.front()->name;
        std::string content = (boost::format(_u8L("\"%s\" will exceed 1 million faces after this subdivision, which may increase slicing time. Do you want to continue?")) % name).str();
        return {{"ui", "confirm"}, {"text", (s.vols.empty() ? _u8L("Object") : _u8L("Part")) + " " + content}, {"id", "smooth"}};
    }
    p.take_snapshot("smooth_mesh");
    const bool keep_painting = Core::get().app_config->get_bool("keep_painting");
    std::string error_part;
    for (ModelVolume *mv : vols) {
        bool ok;
        TriangleMesh result = TriangleMeshDeal::smooth_triangle_mesh(mv->mesh(), ok);
        if (!ok) { if (error_part.empty()) error_part = mv->name; continue; }
        auto saved = keep_painting ? mv->save_painting() : std::optional<TriangleSelector::SavedPainting>{};
        mv->set_mesh(result);
        mv->restore_painting(saved);
        mv->calculate_convex_hull();
        mv->invalidate_convex_hull_2d();
        mv->set_new_unique_id();
    }
    mo->invalidate_bounding_box();
    mo->ensure_on_bed();
    p.changed();
    json st = p.state();
    if (!error_part.empty()) st["notice"] = (boost::format(_u8L("\"%s\" part's mesh contains errors. Please repair it first.")) % error_part).str();
    return st;
}

// ObjectList::set_volume_type
json set_type(ModelVolumeType nt, bool preserve_ps)
{
    Plater &p = Plater::get();
    Sel s = selection();
    std::vector<std::pair<int, ModelVolume *>> vols;
    std::map<const ModelVolume *, int> inst_of;   // each picked part's instance, to reselect it after the sort
    for (auto &[o, v] : s.vols) vols.push_back({o, object(o)->volumes[v]});
    for (const SelItem &it : p.selection)
        if (it.vol >= 0 && it.obj >= 0) inst_of[object(it.obj)->volumes[it.vol]] = it.inst;
    if (vols.empty()) return nullptr;
    // 2.5.1's guard (#5070): text / SVG parts never become support or Precise Seam volumes
    if ((nt == ModelVolumeType::SUPPORT_BLOCKER || nt == ModelVolumeType::SUPPORT_ENFORCER || is_precise_seam(nt)) &&
        std::any_of(vols.begin(), vols.end(), [](auto &x) { return x.second->is_text() || x.second->is_svg(); }))
        return nullptr;
    auto effective = [&](const ModelVolume *v) { return (preserve_ps && nt == ModelVolumeType::PRECISE_SEAM_CENTER && v->is_precise_seam()) ? v->type() : nt; };
    if (std::none_of(vols.begin(), vols.end(), [&](auto &x) { return x.second->type() != effective(x.second); })) return nullptr;
    if (nt != ModelVolumeType::MODEL_PART) {
        std::map<int, int> total, selected;
        for (auto &[o, v] : vols) {
            if (!total.count(o)) { int c = 0; for (auto *x : object(o)->volumes) if (x->type() == ModelVolumeType::MODEL_PART) ++c; total[o] = c; }
            if (v->type() == ModelVolumeType::MODEL_PART) ++selected[o];
        }
        for (auto &[o, c] : selected)
            if (total[o] > 0 && c == total[o]) throw CommandError(_u8L("The type of the last solid object part cannot be changed."));
    }
    p.take_snapshot(_u8L("Change part type"));
    std::set<int> touched;
    for (auto &[o, v] : vols) {
        const ModelVolumeType old_type = v->type(), target = effective(v);
        touched.insert(o);
        if (old_type == target) continue;   // a Precise Seam subtype kept: still reselected
        v->set_type(target);
        // precise_seam_group_changed + move_volume_to_end: the stable sort then puts it last in its new group
        const bool group = is_precise_seam(old_type) != is_precise_seam(target) ||
                           (is_precise_seam(old_type) && is_precise_seam_strong(old_type) != is_precise_seam_strong(target));
        if (group) {
            auto &vs = object(o)->volumes;
            vs.erase(std::find(vs.begin(), vs.end(), v));
            vs.push_back(v);
        }
    }
    // reorder_volumes_and_get_selection: sort each touched object's volumes and select the changed ones again
    p.selection.clear();
    for (int o : touched) {
        ModelObject *mo = object(o);
        if (mo->volumes.size() > 1) mo->sort_volumes(true);
        mo->invalidate_bounding_box();
        for (auto &[vo, v] : vols)
            if (vo == o) {
                const int vi = int(std::find(mo->volumes.begin(), mo->volumes.end(), v) - mo->volumes.begin());
                p.selection.insert({o, inst_of.count(v) ? inst_of[v] : -1, vi});
            }
    }
    p.changed();
    return p.state();
}

// Plater::convert_unit
json convert(ConversionType t)
{
    Plater &p = Plater::get();
    Model &m = p.model();
    Sel s = selection();
    std::vector<int> vol_idxs;
    for (auto &[o, v] : s.vols) vol_idxs.push_back(v);
    p.take_snapshot(t == ConversionType::CONV_FROM_INCH ? "Convert from imperial units" : t == ConversionType::CONV_TO_INCH ? "Revert conversion from imperial units" :
                    t == ConversionType::CONV_FROM_METER ? "Convert from meters" : "Revert conversion from meters");
    ModelObjectPtrs objects;
    std::vector<int> objs = s.objs;
    std::sort(objs.rbegin(), objs.rend());
    for (int o : objs) {
        m.objects[o]->convert_units(objects, t, vol_idxs);
        m.delete_object(size_t(o));
    }
    std::reverse(objects.begin(), objects.end());
    for (ModelObject *no : objects) m.add_object(*no);   // copies, as Plater::priv::load_model_objects does
    p.selection.clear();
    for (size_t i = 0; i < objects.size(); ++i) p.selection.insert({int(m.objects.size() - 1 - i), -1, -1});
    p.changed();
    return p.state();
}

// GLCanvas3D::mirror_selection: a world mirror around the selection centre, then do_mirror (drop to the bed)
json mirror_axis(int axis)
{
    BoundingBoxf3 b = selection_world_box();
    Vec3d sc = Vec3d::Ones();
    sc[axis] = -1;
    Transform3d T = Geometry::translation_transform(b.center()) * Geometry::scale_transform(sc) * Geometry::translation_transform(-b.center());
    return apply_world(T, "Mirror");
}

// GLCanvas3D::drop_selected / Selection::drop
json drop()
{
    BoundingBoxf3 b = selection_world_box();
    return apply_world(Geometry::translation_transform(Vec3d(0, 0, -b.min.z())), "Drop");
}

// Selection::scale_to_fit_print_volume: fit_rectangle, or fit_circle on a round bed
json scale_to_fit()
{
    Plater &p = Plater::get();
    const BoundingBoxf3 b = selection_world_box();
    const Vec3d center = b.center();
    BoundingBoxf3 pv = p.plate_box(p.current_plate);
    pv.max.z() = p.printable_height();
    double s = 0.;
    Vec3d  move = pv.center() - center;   // the scaled selection's way to the middle of the plate
    const BuildVolume volume(p.bed_shape(), p.printable_height(), {}, {});
    if (volume.type() == BuildVolume_Type::Circle) {
        const Geometry::Circled &print_circle = volume.circle();
        const double print_radius = unscale<double>(print_circle.radius);
        Points points;
        double max_z = 0.;
        for (const SelItem &it : p.selection) {
            const ModelObject *mo = object(it.obj);
            if (!mo) continue;
            for (int k = 0; k < int(mo->instances.size()); ++k) {
                if (it.inst >= 0 && it.inst != k) continue;
                for (const ModelVolume *v : mo->volumes) {
                    TriangleMesh hull_3d = v->get_convex_hull();
                    hull_3d.transform(mo->instances[k]->get_matrix() * v->get_matrix());
                    max_z = std::max(max_z, hull_3d.bounding_box().size().z());
                    const Polygon hull_2d = hull_3d.convex_hull();
                    points.insert(points.end(), hull_2d.begin(), hull_2d.end());
                }
            }
        }
        if (print_radius == 0. || points.empty() || max_z == 0.) return nullptr;
        const Geometry::Circled circle = Geometry::smallest_enclosing_circle_welzl(points);
        s = std::min(print_radius / (unscale<double>(circle.radius) + 0.01), p.printable_height() / max_z);
        const Vec3d offset = s * (Vec3d(unscale<double>(circle.center.x()), unscale<double>(circle.center.y()), 0.5 * max_z) - center);
        // the current plate's bed is the same circle, moved with the plate
        const Vec3d print_center = Vec3d(unscale<double>(print_circle.center.x()), unscale<double>(print_circle.center.y()), 0.5 * p.printable_height()) +
                                   p.plate_origin(p.current_plate) - p.plate_origin(0);
        move = print_center - (center + offset);
    } else {
        const Vec3d ps = pv.size(), bs = b.size() + 0.02 * Vec3d::Ones();
        s = std::min({ps.x() / bs.x(), ps.y() / bs.y(), ps.z() / bs.z()});
    }
    if (s <= 0.0 || s == 1.0) return nullptr;
    apply_world(Geometry::translation_transform(center) * Geometry::scale_transform(s) * Geometry::translation_transform(-center), "Scale To Fit");
    move.z() = -selection_world_box().min.z();
    return apply_world(Geometry::translation_transform(move), "");
}

// ObjectList::merge(true): the selected objects (every selected instance) become the parts of one "Assembly" object
json merge()
{
    Plater &p = Plater::get();
    Model &m = p.model();
    std::map<int, std::set<int>> sel;
    for (auto &si : p.selection) {
        ModelObject *mo = object(si.obj);
        if (!mo || si.vol >= 0) continue;
        for (int k = 0; k < int(mo->instances.size()); ++k) if (si.inst < 0 || si.inst == k) sel[si.obj].insert(k);
    }
    if (sel.size() < 2 && (sel.empty() || sel.begin()->second.size() < 2)) return nullptr;
    p.take_snapshot(_u8L("Assemble"));
    ModelObject *no = m.add_object();
    no->name = _u8L("Assembly");
    ModelConfig &config = no->config;
    no->add_instance();
    for (auto &[obj_idx, insts] : sel) {
        ModelObject *object = m.objects[obj_idx];
        for (int inst : insts) {
            const Transform3d &tm = object->instances[inst]->get_transformation().get_matrix();
            for (const ModelVolume *volume : object->volumes) {
                ModelVolume *nv = no->add_volume(*volume);
                nv->set_transformation(Geometry::Transformation(tm * nv->get_matrix()));
                if (object->volumes.size() > 1) nv->config.assign_config(volume->config);
                if (!nv->config.option("extruder"))
                    if (auto *opt = object->config.option("extruder")) nv->config.set_key_value("extruder", new ConfigOptionInt(opt->getInt()));
            }
            no->sort_volumes(true);
            auto new_keys = config.keys();
            for (auto &k : object->config.keys())
                if (std::find(new_keys.begin(), new_keys.end(), k) == new_keys.end()) config.set_key_value(k, object->config.option(k)->clone());
            if (!object->instances[inst]->printable) { no->printable = false; no->instances[0]->printable = false; }
            if (!object->auto_drop) no->auto_drop = false;
            for (const auto &range : object->layer_config_ranges) no->layer_config_ranges.emplace(range);
            BrimPoints bp = object->brim_points;
            for (auto &pt : bp) { pt.set_transform(tm); no->brim_points.push_back(pt); }
        }
    }
    no->ensure_on_bed();
    no->center_around_origin();
    no->translate_instances(-no->origin_translation);
    no->origin_translation = Vec3d::Zero();
    Geometry::Transformation t = no->instances[0]->get_transformation();
    no->instances[0]->set_assemble_transformation(t);
    // the sources go away (back to front keeps the indices valid)
    for (auto it = sel.rbegin(); it != sel.rend(); ++it) m.delete_object(size_t(it->first));
    p.selection = {{int(m.objects.size()) - 1, -1, -1}};
    p.changed();
    return p.state();
}

json run(const json &a)
{
    Plater &p = Plater::get();
    Core &core = Core::get();
    const std::string id = str_arg(a, "id");
    Sel s = selection();
    auto first = [&](const char *pfx) { return id.rfind(pfx, 0) == 0; };
    auto rest = [&](const char *pfx) { return id.substr(strlen(pfx)); };

    if (first("plate:")) {   // the plate menu (create_plate_menu), on the current plate
        const std::string what = rest("plate:");
        const int pl = p.current_plate;
        if (what == "select_all") return core.call("selection.all", json::object());          // select_curr_plate_all
        if (what == "select_all_plates") return core.call("selection.all", {{"all_plates", true}});
        if (what == "delete_all") {                                                             // remove_curr_plate_all
            p.selection.clear();
            for (auto &[o, i] : p.plates[pl].instances) p.selection.insert({o, i, -1});
            return core.call("selection.delete", json::object());
        }
        if (what == "arrange") return core.call("arrange", {{"plate", pl}});
        if (what == "orient") return core.call("orient", {{"plate", pl}});
        if (what == "fix_all" || what == "fix_all_plates") {
            std::set<int> os;
            if (what == "fix_all") for (auto &[o, i] : p.plates[pl].instances) os.insert(o);
            else for (int o = 0; o < int(p.model().objects.size()); ++o) os.insert(o);
            return fix({{"objs", json(std::vector<int>(os.begin(), os.end()))}});
        }
        if (what == "rename") return {{"ui", "plate_rename"}, {"plate", pl}, {"name", p.plates[pl].name}};   // then plate.set {name}
        if (what == "lock") return core.call("plate.set", {{"plate", pl}, {"locked", !p.plates[pl].locked}});
        if (what == "delete") return core.call("plate.delete", {{"plate", pl}});
        if (what == "reload_all") return {{"ui", "reload_all"}};   // the app refreshes its copies, then object.reload_all
        throw CommandError("unknown plate menu item " + what);
    }
    // the sidebar's filament menu and the combos' last entries
    if (first("filament_edit:")) {
        json r = core.call("filaments.edit", {{"slot", std::stoi(rest("filament_edit:"))}});
        if (r.value("edit", false)) r["ui"] = "filament_settings";
        return r;
    }
    if (first("filament_merge:")) {   // Sidebar::change_filament(-2, i)
        const std::string r = rest("filament_merge:");
        const size_t colon = r.find(':');
        if (colon == std::string::npos) throw CommandError("bad merge item " + id);
        return core.call("filaments.merge", {{"from", std::stoi(r.substr(0, colon))}, {"to", std::stoi(r.substr(colon + 1))}});
    }
    if (first("filament_decompose:")) return core.call("filaments.decompose", {{"index", std::stoi(rest("filament_decompose:"))}});
    if (first("filament_delete:")) return core.call("filaments.delete", {{"index", std::stoi(rest("filament_delete:"))}});
    if (id == "combo:filaments") return {{"ui", "filament_set"}};          // filaments.set.list / .save
    if (id == "combo:printers") return {{"ui", "printer_wizard"}};         // vendors.* (the guide's printer page)
    if (id == "combo:create_printer") return {{"ui", "create_printer"}};   // create_printer.open
    if (first("order:")) return order_objects(rest("order:"), false);
    if (first("order_all:")) return order_objects(rest("order_all:"), true);
    if (id == "instance_add") return core.call("objects.instances", {{"delta", 1}});
    if (id == "instance_remove") return core.call("objects.instances", {{"delta", -1}});
    if (id == "instances_set") {
        ModelObject *mo = object(s.obj());
        if (!mo) return nullptr;
        if (!a.contains("value"))   // GetNumberFromUser
            return {{"ui", "number"}, {"title", _u8L("Copies of the selected object")}, {"label", _u8L("Number of copies:")},
                    {"value", mo->instances.size()}, {"min", 0}, {"max", 1000}, {"id", id}};
        int diff = a["value"].get<int>() - int(mo->instances.size());
        return diff == 0 ? p.state() : core.call("objects.instances", {{"delta", diff}});
    }
    if (id == "instance_to_object") return instance_to_object();
    if (id == "clone") {   // CloneDialog: copies 1..1000, the arrange box starts from app config "auto_arrange", "Fill bed" button
        const bool auto_arrange = Core::get().app_config->get("auto_arrange") == "true";
        if (!a.contains("value"))
            return {{"ui", "clone"}, {"title", _u8L("Clone")}, {"label", _u8L("Number of copies:")}, {"value", 1}, {"min", 1}, {"max", 1000},
                    {"arrange_label", _u8L("Auto arrange plate after cloning") + ":"}, {"arrange", auto_arrange},
                    {"first", {{"label", _u8L("Fill bed with instances")}, {"id", "fill_bed"}}}, {"id", id}};
        json st = core.call("objects.clone", {{"copies", a["value"]}});
        if (a.value("arrange", auto_arrange)) st = core.call("arrange", {{"plate", p.current_plate}});
        return st;
    }
    if (id == "fix") return fix(a);
    if (id == "smooth") return smooth(a);
    if (id == "center") {   // Selection::center: the whole selection to the middle of the current plate
        const BoundingBoxf3 b = selection_world_box();
        if (!b.defined) return nullptr;
        Vec3d d = p.plate_box(p.current_plate).center() - b.center();
        d.z() = 0.;
        return apply_world(Geometry::translation_transform(d), "Move object");
    }
    if (id == "drop") return drop();
    if (id == "scale_to_fit") return scale_to_fit();
    if (id == "delete") return core.call("selection.delete", json::object());
    if (id == "split:objects") return core.call("object.split", {{"obj", s.obj()}});
    if (id == "split:parts") return core.call("object.split", {{"obj", s.obj()}, {"to_parts", true}, {"vol", s.vols.empty() ? 0 : s.vols[0].second}});
    if (first("mirror:")) return mirror_axis(rest("mirror:") == "x" ? 0 : rest("mirror:") == "y" ? 1 : 2);
    if (first("align:") || first("distribute:")) return core.call("align.run", {{"type", align_type(id)}});
    if (first("filament:")) {
        // ObjectList::set_extruder_for_selected_items: 0 gives an object filament 1 and a part its object's; volumes
        // other than parts and modifiers keep theirs
        int e = std::stoi(rest("filament:"));
        if (list_selection_has_info_row()) return list_set_extruder_for_selected_items(e);   // the Cut connectors row
        p.take_snapshot("Change Filaments");
        if (s.vols.empty())
            for (int o : s.objs) {   // the object's parts follow it: their own filament goes
                object(o)->config.set("extruder", e == 0 ? 1 : e);
                for (ModelVolume *mv : object(o)->volumes)
                    if (mv->type() == ModelVolumeType::MODEL_PART && mv->config.has("extruder")) mv->config.erase("extruder");
            }
        else
            for (auto &[o, v] : s.vols) {
                ModelObject *mo = object(o);
                ModelVolume *mv = mo->volumes[v];
                if (mv->type() != ModelVolumeType::MODEL_PART && mv->type() != ModelVolumeType::PARAMETER_MODIFIER) continue;
                int ve = e;
                if (e == 0 && mv->type() == ModelVolumeType::MODEL_PART)
                    ve = mo->config.has("extruder") ? std::max(1, mo->config.opt_int("extruder")) : 1;
                mv->config.set("extruder", ve);
            }
        p.changed();
        return p.state();
    }
    if (first("convert:")) return convert(ConversionType(std::stoi(rest("convert:"))));
    if (first("type:")) return set_type(ModelVolumeType(std::stoi(rest("type:"))), true);
    if (first("pstype:")) return set_type(ModelVolumeType(std::stoi(rest("pstype:"))), false);
    if (first("flush:")) {   // the Flush Options checks: the object's value turned over, no undo step (2.5.1)
        const int i = std::stoi(rest("flush:"));
        ModelObject *mo = object(s.obj());
        if (!mo || i < 0 || i > 2) throw CommandError("bad flush item " + id);
        mo->config.set_key_value(flush_keys[i], new ConfigOptionBool(!flush_value(*mo, i)));
        p.changed();
        return p.state();
    }
    if (id == "printable" || id == "set_printable") {
        const bool printable = !first_printable();
        p.take_snapshot("Set Printable");
        for (const SelItem &it : p.selection)
            if (ModelObject *mo = object(it.obj); mo && it.vol < 0)
                for (int k = 0; k < int(mo->instances.size()); ++k)
                    if (it.inst < 0 || it.inst == k) mo->instances[k]->printable = printable;
        p.changed();
        return p.state();
    }
    if (id == "auto_drop" || id == "set_auto_drop") {   // ObjectList::toggle_auto_drop
        bool all = true;
        for (int o : s.objs) all &= object(o)->auto_drop;
        p.take_snapshot("");
        for (int o : s.objs) { object(o)->auto_drop = !all; if (all == false) object(o)->ensure_on_bed(); }
        p.changed();
        return p.state();
    }
    if (id == "assemble") return merge();
    if (id == "copy_settings") {   // ObjectList::copy_settings_to_clipboard
        if (!object(s.obj())) throw CommandError("no object selected");
        object_list_copy_settings(s.obj(), s.vols.empty() ? -1 : s.vols[0].second);
        return nullptr;
    }
    if (id == "paste_settings") {   // ObjectList::paste_settings_into_list
        if (!object_list_can_paste_settings(!s.vols.empty())) return nullptr;
        std::vector<std::pair<int, int>> items = s.vols;
        if (items.empty()) for (int o : s.objs) items.push_back({o, -1});
        p.take_snapshot("Paste settings");
        object_list_paste_settings(items);
        p.changed();
        return p.state();
    }
    if (first("add:")) {   // add:<type>:<shape>
        std::string r = rest("add:");
        std::string type = r.substr(0, r.find(':')), shape = r.substr(r.find(':') + 1);
        if (shape == "load") return {{"ui", "load_part"}, {"type", type}};
        if (shape == "text" || shape == "svg") return {{"ui", "gizmo"}, {"gizmo", shape == "text" ? "Text shape" : "SVG"}, {"type", type}};
        if (type == "invalid") return add_shape_object(shape, a);   // T29: a carries size / save_as_default / dont_show_again
        return add_generic_volume(shape, volume_type(type), a);
    }
    if (first("handy:")) return load_handy(rest("handy:"));
    if (id == "show_labels") {
        // GUI_Factories: show_view3D_labels(!are_view3D_labels_shown()). Round 5 flipped only the app config key, which the
        // canvas never reads, so nothing showed; now the canvas' flag (view.set labels), the key kept in step
        const bool on = !Viewport::get().labels_shown();
        Viewport::get().set_view_option("labels", on);
        core.app_config->set_bool("show_labels", on);
        return {{"ui", "labels"}};
    }
    if (id == "invalidate_cut") {
        // ObjectList::invalidate_cut_info_for_selection / _for_object: the cut objects sharing its cut_id are ordinary
        // objects again (no lock icon, connectors no longer kept together); one undo step, the print is not invalidated
        Plater &p = Plater::get();
        Model &mdl = p.model();
        int obj = -1;
        for (const SelItem &it : p.selection) { obj = it.obj; break; }
        if (obj < 0 || obj >= int(mdl.objects.size()) || !mdl.objects[obj]->is_cut()) throw CommandError("no cut object selected");
        p.take_snapshot(_u8L("Invalidate cut info"));
        const CutObjectBase cut_id = mdl.objects[obj]->cut_id;
        for (ModelObject *mo : mdl.objects)
            if (mo->cut_id.is_equal(cut_id)) mo->invalidate_cut();
        p.put_other_changes();
        json st = p.state();
        Host::event("project", st);
        return st;
    }
    if (id == "hide" || id == "show") {
        // Plater::set_selected_visible -> GLCanvas3D::set_selected_visible: the Assembly view only; the selected volumes are
        // drawn see-through in black (MODEL_HIDDEN_COL) or normally again. A view state: the slices stay valid
        if (!p.assemble_view) throw CommandError("not in the Assembly view");
        p.take_snapshot("Set Selected Objects Visible in AssembleView");
        for (auto &v : assembly_volumes()) {
            if (id == "hide") p.assemble_hidden.insert(v);
            else p.assemble_hidden.erase(v);
        }
        p.revision++;
        json st = p.state();
        Host::event("project", st);
        return st;
    }
    if (first("settings:")) {
        // a height range's Add Settings > <category> (ObjectList::get_settings_choice): without "value" the choice to show
        // ("Select settings", the keys already set ticked); with "value" (the ticked keys) the new ones are added and the
        // unticked ones removed, in one undo step "Add Settings"
        const std::string cat = rest("settings:");
        json q = {{"obj", a.at("obj")}};
        if (a.contains("range")) q["range"] = a.at("range");
        const json c = core.call("objconfig.categories", q);
        json keys;
        for (const json &x : c.at("categories"))
            if (x.at("category") == cat) keys = x.at("keys");
        if (keys.is_null()) throw CommandError("no settings category " + cat);
        if (!a.contains("value")) {
            json spec = q;
            spec.update({{"ui", "settings_choice"}, {"title", _u8L("Select settings")}, {"category", cat}, {"keys", keys}, {"id", id}});
            return spec;
        }
        std::set<std::string> want;
        for (const json &k : a.at("value")) want.insert(k.get<std::string>());
        json add = json::array(), remove = json::array();
        for (const json &k : keys) {
            const std::string key = k.at("key").get<std::string>();
            const bool set = k.value("set", false);
            if (want.count(key) && !set) add.push_back(key);
            else if (!want.count(key) && set) remove.push_back(key);
        }
        q["keys"] = add;
        q["remove"] = remove;
        return core.call("objconfig.add", q);
    }
    if (id == "reload") return {{"ui", "reload"}};   // the app refreshes its copies of the documents, then object.reload
    if (id == "replace") return {{"ui", "replace"}};
    if (id == "replace_all") return {{"ui", "replace_all"}, {"title", _u8L("Select folder to replace from") + ":"}};
    if (id == "fill_bed") return core.call("fill_bed", json::object());   // Plater::fill_bed_with_instances
    if (id == "height_range") {   // ObjectList::layers_editing, then the app shows the Layers item
        int obj = -1;
        for (const SelItem &it : Plater::get().selection) { obj = it.obj; break; }
        if (obj < 0) throw CommandError("no object");
        json st = core.call("layers.add", {{"obj", obj}});
        st["ui"] = "layers";
        st["obj"] = obj;
        return st;
    }
    // the rest is handled by the app: dialogs, pickers, gizmos, switching panels
    static const std::map<std::string, json> ui = {
        {"rename", {{"ui", "rename"}}}, {"add_models", {{"ui", "import"}}},
        {"simplify", {{"ui", "gizmo"}, {"gizmo", "Simplify"}}}, {"mesh_boolean", {{"ui", "gizmo"}, {"gizmo", "Mesh boolean"}}},
        {"edit_text", {{"ui", "gizmo"}, {"gizmo", "Text shape"}}}, {"edit_svg", {{"ui", "gizmo"}, {"gizmo", "SVG"}}},
        {"edit_process", {{"ui", "objects_mode"}}}, {"edit_table", {{"ui", "object_table"}}},
        {"export_stl", {{"ui", "export"}, {"what", "stl"}}}, {"export_drc", {{"ui", "export"}, {"what", "drc"}}},
        {"export_stls", {{"ui", "export"}, {"what", "stls"}}}, {"export_drcs", {{"ui", "export"}, {"what", "drcs"}}}};
    if (auto it = ui.find(id); it != ui.end()) return it->second;
    throw CommandError("not available: " + id);
}

} // namespace

static Commands reg({
    {"menu.get", build},
    {"menu.run", run},
    {"object.scale_to_fit", [](const json &) { return scale_to_fit(); }},
    {"object.add_shape", [](const json &a) { return add_shape_object(str_arg(a, "shape"), a); }},
    {"object.shape_size", shape_size},
});

} // namespace orca
