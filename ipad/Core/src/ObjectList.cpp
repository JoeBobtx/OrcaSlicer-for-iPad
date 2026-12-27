// round 6 (T37): the object list's own selection, as 2.5.1 GUI_ObjectList.cpp keeps it. A click on a row changes the
// list's selection (wxDataViewCtrl: plain, Ctrl/Cmd toggle, Shift range; the app computes that set), then
// ObjectList::selection_changed fixes it (check_last_selection, fix_multiselection_conflicts, fix_cut_selection) and
// sends it to the canvas (update_selections_on_canvas). The other way, a canvas selection is shown as list rows
// (ObjectList::update_selections): project.state's list_selection.
#include "Core.hpp"
#include "Gizmos.hpp"
#include "Host.hpp"
#include "I18n.hpp"
#include "Plater.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "slic3r/GUI/GUI.hpp"
#include "slic3r/GUI/GUI_App.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/KeyChord.hpp"
#include "slic3r/GUI/MsgDialog.hpp"
#include "slic3r/GUI/Shortcuts.hpp"
#include "wx/event.h"

#include <boost/format.hpp>

#include <memory>
#include <optional>

using namespace Slic3r;
using GUI::MessageDialog;

namespace orca {

namespace {

// ItemType / SELECTION_MODE (ObjectDataViewModel.hpp, GUI_ObjectList.hpp), the rows the list selects
enum ItemType { itObject = 1, itVolume = 2, itInstanceRoot = 4, itInstance = 8, itLayerRoot = 16, itLayer = 32, itSettings = 64,
               itInfo = 128 /* round 6 (T37): the CutConnectors info row (InfoItemType::CutConnectors) */ };
enum SelMode { smUndef = 0, smVolume = 1, smInstance = 2, smLayer = 4, smSettings = 8, smLayerRoot = 16 };

struct Row
{
    ItemType type{itObject};
    int obj{-1}, vol{-1}, inst{-1};
    bool has_range{false};          // a layer row, or the settings row of one
    t_layer_height_range range{0, 0};
    bool operator==(const Row &o) const
    {
        return type == o.type && obj == o.obj && vol == o.vol && inst == o.inst && has_range == o.has_range && (!has_range || range == o.range);
    }
};

struct ListState
{
    std::vector<Row>     rows;     // the list's selection, in row order
    int                  mode{smUndef};
    std::optional<Row>   last;     // m_last_selected_item
    std::set<SelItem>    canvas;   // Plater::selection these rows gave (or were made from)
    bool                 valid{false};
};
ListState g_list;

const char *kind_name(ItemType t)
{
    switch (t) {
    case itVolume: return "part";
    case itInstanceRoot: return "instance_root";
    case itInstance: return "instance";
    case itLayerRoot: return "layer_root";
    case itLayer: return "layer";
    case itSettings: return "settings";
    case itInfo: return "info";
    default: return "object";
    }
}

Row object_row(int o) { Row r; r.obj = o; return r; }

// ObjectDataViewModel::GetParent: the plate (none here) for an object
std::optional<Row> parent_of(const Row &r)
{
    Row p = object_row(r.obj);
    switch (r.type) {
    case itObject: return std::nullopt;
    case itInstance: p.type = itInstanceRoot; return p;
    case itLayer: p.type = itLayerRoot; return p;
    case itSettings:
        if (r.vol >= 0) { p.type = itVolume; p.vol = r.vol; }
        else if (r.has_range) { p.type = itLayer; p.has_range = true; p.range = r.range; }
        return p;
    default: return p;   // part, instance root, layer root
    }
}

bool is_descendant(const Row &r, const Row &ancestor)
{
    for (std::optional<Row> p = parent_of(r); p; p = parent_of(*p))
        if (*p == ancestor) return true;
    return false;
}

bool row_exists(const Row &r)
{
    Model &m = Plater::get().model();
    if (r.obj < 0 || r.obj >= int(m.objects.size())) return false;
    const ModelObject *mo = m.objects[r.obj];
    if (r.vol >= int(mo->volumes.size()) || r.inst >= int(mo->instances.size())) return false;
    // ObjectList::update_info_items: the CutConnectors row shows for a cut part with connectors and two or more volumes
    if (r.type == itInfo && !(mo->is_cut() && mo->has_connectors() && mo->volumes.size() > 1)) return false;
    return !r.has_range || mo->layer_config_ranges.count(r.range) > 0;
}

Row parse_row(const json &j)
{
    Row r;
    r.obj = j.value("obj", -1);
    r.vol = j.value("vol", -1);
    r.inst = j.value("inst", -1);
    if (j.contains("range") && j["range"].is_array() && j["range"].size() == 2) {
        r.has_range = true;
        r.range = {j["range"][0].get<double>(), j["range"][1].get<double>()};
    }
    std::string kind = j.value("kind", "");
    if (kind.empty())
        kind = j.value("settings", false) ? "settings" : r.has_range ? "layer" : r.vol >= 0 ? "part" : r.inst >= 0 ? "instance" : "object";
    static const std::map<std::string, ItemType> kinds = {{"object", itObject}, {"part", itVolume}, {"instance_root", itInstanceRoot},
                                                          {"instance", itInstance}, {"layer_root", itLayerRoot}, {"layer", itLayer},
                                                          {"settings", itSettings}, {"info", itInfo}};
    auto k = kinds.find(kind);
    if (k == kinds.end()) throw CommandError("bad row kind " + kind);
    r.type = k->second;
    // only the fields that name this row
    if (r.type != itVolume && r.type != itSettings) r.vol = -1;
    if (r.type != itInstance) r.inst = -1;
    if (r.type != itLayer && r.type != itSettings) r.has_range = false;
    if (r.type == itSettings && r.vol >= 0) r.has_range = false;
    if (!r.has_range) r.range = {0, 0};
    if ((r.type == itVolume && r.vol < 0) || (r.type == itInstance && r.inst < 0) || (r.type == itLayer && !r.has_range) || !row_exists(r))
        throw CommandError("bad row");
    return r;
}

json row_json(const Row &r)
{
    json j = {{"kind", kind_name(r.type)}, {"obj", r.obj}};
    if (r.vol >= 0) j["vol"] = r.vol;
    if (r.inst >= 0) j["inst"] = r.inst;
    if (r.has_range) j["range"] = {r.range.first, r.range.second};
    return j;
}

bool contains(const std::vector<Row> &v, const Row &r) { return std::find(v.begin(), v.end(), r) != v.end(); }
void add_unique(std::vector<Row> &v, const Row &r) { if (!contains(v, r)) v.push_back(r); }

// Selection::get_content: object -> its selected instances
std::map<int, std::set<int>> content(const std::set<SelItem> &sel)
{
    Model &m = Plater::get().model();
    std::map<int, std::set<int>> c;
    for (const SelItem &s : sel) {
        if (s.obj < 0 || s.obj >= int(m.objects.size())) continue;
        if (s.inst >= 0 || s.vol >= 0) c[s.obj].insert(std::max(0, s.inst));
        else for (int i = 0; i < int(m.objects[s.obj]->instances.size()); ++i) c[s.obj].insert(i);
    }
    return c;
}

// ObjectList::update_selections: the canvas selection as list rows (the list did not make it)
ListState from_canvas(const ListState &prev)
{
    Plater &p = Plater::get();
    Model &m = p.model();
    ListState s;
    s.canvas = p.selection;
    s.valid = true;
    // the mode follows the canvas (2.5.1 keeps an older parts/layers mode in its whole-object branch, so that a later
    // Ctrl+click on an object row can empty the list: not copied)
    if (p.selection.empty()) { s.mode = smUndef; return s; }
    std::vector<SelItem> vols, whole;
    for (const SelItem &it : p.selection)
        if (it.obj >= 0 && it.obj < int(m.objects.size())) (it.vol >= 0 ? vols : whole).push_back(it);
    const auto c = content(p.selection);
    const bool single_full_object = vols.empty() && c.size() == 1 && c.begin()->second.size() == m.objects[c.begin()->first]->instances.size();
    // a settings or layer row of the object (or part) still selected on the canvas stays
    if (prev.valid && prev.rows.size() == 1 && (prev.rows[0].type & (itSettings | itLayerRoot | itLayer)) && row_exists(prev.rows[0])) {
        const Row &r = prev.rows[0];
        std::optional<Row> par = parent_of(r);
        if (single_full_object && par && par->type == itObject && r.obj == c.begin()->first) { s.rows = prev.rows; s.mode = prev.mode; return s; }
        if (whole.empty() && vols.size() == 1 && par && par->type == itVolume && par->obj == vols[0].obj && par->vol == vols[0].vol) {
            s.rows = prev.rows; s.mode = prev.mode; return s;
        }
        ListState cleared;   // otherwise unselect it and take the canvas selection as it is
        return from_canvas(cleared);
    }
    auto add_volume = [&](const SelItem &it) {
        Row r = object_row(it.obj);
        if (m.objects[it.obj]->volumes.size() > 1) { r.type = itVolume; r.vol = it.vol; }   // a one-part object shows no part rows
        // round 6 (T37): a cut object's connector shows as its CutConnectors row
        Row info = object_row(it.obj);
        info.type = itInfo;
        if (it.vol < int(m.objects[it.obj]->volumes.size()) && m.objects[it.obj]->volumes[it.vol]->is_cut_connector() && row_exists(info)) r = info;
        add_unique(s.rows, r);
    };
    if (!vols.empty() && whole.empty()) {
        for (const SelItem &it : vols) add_volume(it);
        s.mode = smVolume;
        return s;
    }
    for (const auto &[o, insts] : c) {
        bool has_whole = false;
        for (const SelItem &it : whole) has_whole |= it.obj == o;
        if (!has_whole) continue;
        const ModelObject *mo = m.objects[o];
        if (mo->instances.size() == 1) { add_unique(s.rows, object_row(o)); continue; }
        // several instances: the object (or its Instances row) when the list had it selected, else one row per instance
        std::optional<Row> root;
        if (insts.size() == mo->instances.size())
            for (const Row &r : prev.rows)
                if (r.obj == o && (r.type == itObject || r.type == itInstanceRoot)) { root = r; break; }
        if (root) { add_unique(s.rows, *root); continue; }
        for (int i : insts) {
            Row r = object_row(o);
            r.type = itInstance;
            r.inst = i;
            add_unique(s.rows, r);
        }
    }
    for (const SelItem &it : vols) add_volume(it);   // mixed: the parts after the instances
    s.mode = smInstance;
    return s;
}

// the GLVolumes a selection holds: {obj, -1, -1} and {obj, 0, -1} are the same selection for a one-instance object, so a
// canvas tap on the object the list selected changes nothing (GLCanvas3D posts no selection change then)
std::set<SelItem> volumes_of(const std::set<SelItem> &sel)
{
    Model &m = Plater::get().model();
    std::set<SelItem> out;
    for (const SelItem &s : sel) {
        if (s.obj < 0 || s.obj >= int(m.objects.size())) continue;
        if (s.vol >= 0) out.insert({s.obj, std::max(0, s.inst), s.vol});
        else if (s.inst >= 0) out.insert(s);
        else for (int i = 0; i < int(m.objects[s.obj]->instances.size()); ++i) out.insert({s.obj, i, -1});
    }
    return out;
}

const ListState &current()
{
    Plater &p = Plater::get();
    bool ok = g_list.valid && volumes_of(g_list.canvas) == volumes_of(p.selection);
    for (const Row &r : g_list.rows) ok = ok && row_exists(r);
    if (!ok) g_list = from_canvas(g_list);
    return g_list;
}

// ObjectList::check_last_selection: may the clicked row join the others?
bool check_last_selection(std::vector<Row> &sels, int mode, const std::optional<Row> &last, bool shift, std::string &msg)
{
    if (!last) return true;
    const int type = last->type;
    auto impossible_multi_selection = [&](int item_type, int selection_mode) {
        if (!((type & item_type) && (mode & selection_mode))) return false;
        for (const Row &s : sels)
            if (!(s == *last) && s.obj != last->obj) return true;
        return false;
    };
    if (impossible_multi_selection(itVolume, smVolume) || impossible_multi_selection(itLayer, smLayer) || (type & itSettings) ||
        ((type & itVolume) && !(mode & smVolume)) || ((type & itLayer) && !(mode & smLayer)) || ((type & itInstance) && !(mode & smInstance))) {
        // BBS: "Object or Instance" became "Object"
        msg = _u8L("Selection conflicts") + "\n\n" +
              (mode == smInstance ? _u8L("If the first selected item is an object, the second should also be an object.")
                                  : _u8L("If the first selected item is a part, the second should be a part in the same object.")) +
              "\n";
        if (!shift) sels.erase(std::remove(sels.begin(), sels.end(), *last), sels.end());   // without SHIFT the click is undone
        return shift;
    }
    return true;
}

// ObjectList::fix_multiselection_conflicts (with update_selection_mode for a single row)
void fix_multiselection_conflicts(std::vector<Row> &sels, int &mode, std::optional<Row> &last, bool shift, std::string &msg)
{
    if (sels.size() <= 1) {
        if (sels.empty()) { last.reset(); mode = smUndef; }
        else mode = sels[0].type & itSettings ? smUndef : sels[0].type & itLayer ? smLayer : sels[0].type & itVolume ? smVolume : smInstance;
        return;
    }
    if (!check_last_selection(sels, mode, last, shift, msg)) return;
    if (mode & (smVolume | smLayer)) {
        // only the parts (layers) of the first selected row's object stay, in row order
        const Row &initial = last && *last == sels.front() ? sels.back() : sels.front();
        const std::optional<Row> parent = parent_of(initial);
        const int item_type = mode & smVolume ? itVolume : itLayer;
        std::vector<Row> kept;
        if (parent)
            for (const Row &r : sels)
                if ((r.type & item_type) && parent_of(r) == parent) kept.push_back(r);
        std::sort(kept.begin(), kept.end(), [](const Row &a, const Row &b) { return std::tie(a.vol, a.range) < std::tie(b.vol, b.range); });
        sels = kept;
    } else {
        const std::vector<Row> order = sels;
        auto unselect = [&](const Row &r) { sels.erase(std::remove(sels.begin(), sels.end(), r), sels.end()); };
        for (const Row &item : order) {
            if (!contains(sels, item)) continue;   // unselected by an earlier row
            if (item.type & itSettings) { unselect(item); continue; }
            const std::optional<Row> parent = parent_of(item);
            if (parent && contains(sels, *parent)) unselect(*parent);
            else for (const Row &r : std::vector<Row>(sels)) if (is_descendant(r, item)) unselect(r);
            if (item.type & itVolume) unselect(item);
            mode = smInstance;
        }
    }
    if (last && !contains(sels, *last)) last.reset();
}

// ObjectList::fix_cut_selection: with the Scale tool open, a cut object brings every part of its cut
void fix_cut_selection(std::vector<Row> &sels)
{
    if (Gizmos::get().active() != "scale") return;
    Model &m = Plater::get().model();
    for (const Row &item : sels) {
        const std::optional<Row> par = parent_of(item);
        if (!((item.type & (itInstance | itObject)) || ((item.type & itSettings) && par && par->type == itObject))) continue;
        const bool is_instance = item.type & itInstance;
        const int inst = is_instance ? item.inst : 0;
        const ModelObject *obj = m.objects[item.obj];
        if (!obj->is_cut()) continue;
        std::vector<Row> out;
        for (int o = 0; o < int(m.objects.size()); ++o)
            if (m.objects[o]->is_cut() && m.objects[o]->cut_id.has_same_id(obj->cut_id)) {
                Row r = object_row(o);
                if (is_instance && inst < int(m.objects[o]->instances.size())) { r.type = itInstance; r.inst = inst; }
                out.push_back(r);
            }
        sels = out;
        return;
    }
}

// ObjectList::update_selections_on_canvas
std::set<SelItem> canvas_selection(const std::vector<Row> &sels)
{
    Plater &p = Plater::get();
    std::set<SelItem> out;
    if (sels.empty()) return out;
    // Selection::get_instance_idx before the selection is cleared: a part row selects the part in that instance
    const auto c = content(p.selection);
    const int instance_idx = c.size() == 1 && c.begin()->second.size() == 1 ? *c.begin()->second.begin() : -1;
    auto add = [&](const Row &r) {
        if (r.type == itVolume) out.insert({r.obj, std::max(instance_idx, 0), r.vol});
        else if (r.type == itInfo) {   // the CutConnectors row: every connector volume of the object (Selection::Volume)
            const ModelObject *mo = p.model().objects[r.obj];
            for (int v = 0; v < int(mo->volumes.size()); ++v)
                if (mo->volumes[v]->is_cut_connector()) out.insert({r.obj, std::max(instance_idx, 0), v});
        } else if (r.type == itInstance) out.insert({r.obj, r.inst, -1});
        else out.insert({r.obj, -1, -1});   // Selection::get_volume_idxs_from_object: every instance
    };
    if (sels.size() == 1) {
        Row item = sels[0];
        if (item.type & (itSettings | itInstanceRoot | itLayerRoot | itLayer)) item = *parent_of(item);
        add(item);
    } else
        for (const Row &r : sels) add(r);
    return out;
}

// ObjectList::selection_changed after the list's rows changed (a tap, Select All, an arrow key)
json apply_selection(std::vector<Row> sels, int mode, std::optional<Row> last, bool shift)
{
    Plater &p = Plater::get();
    std::string msg;
    fix_multiselection_conflicts(sels, mode, last, shift, msg);
    fix_cut_selection(sels);
    p.selection = canvas_selection(sels);
    ++p.revision;
    g_list = {sels, mode, last, p.selection, true};
    if (!msg.empty()) MessageDialog(nullptr, msg, _u8L("Info"), wxOK | wxICON_INFORMATION).ShowModal();
    json out = p.state();
    if (!msg.empty()) out["message"] = msg;
    Host::event("project", out);
    return out;
}

json list_select(const json &a)
{
    ListState st = current();   // the mode and the last clicked row before this click
    std::vector<Row> sels;
    for (const json &j : a.value("rows", json::array())) add_unique(sels, parse_row(j));
    const bool shift = a.value("shift", false);
    std::optional<Row> last;
    if (a.contains("last") && !a["last"].is_null()) last = parse_row(a["last"]);
    else if (!sels.empty()) last = sels.back();
    // with SHIFT wx reports the range's first row: the other end is the clicked one when the range starts at the last
    if (shift && !sels.empty() && st.last && sels.front() == *st.last) last = sels.back();
    return apply_selection(sels, st.mode, last, shift);
}

// ---- round 6 (T26): the list's keys, the Fila. column ------------------------------------------------------------

int filaments_count() { return Core::get().preset_bundle ? int(Core::get().preset_bundle->filament_presets.size()) : 1; }

bool is_part_or_modifier(const ModelVolume *mv)
{
    return mv->type() == ModelVolumeType::MODEL_PART || mv->type() == ModelVolumeType::PARAMETER_MODIFIER;
}

// ObjectList::get_item_config: a part's or a range's own config, else the object's (also for a settings row, the
// Instances and Layers rows)
ModelConfig &row_config(const Row &r)
{
    ModelObject *mo = Plater::get().model().objects[r.obj];
    if (r.type == itVolume) return mo->volumes[r.vol]->config;
    if (r.type == itLayer) return mo->layer_config_ranges[r.range];
    return mo->config;
}

// the rows chosen here, without selection_changed's checks (select_item after a change of the model)
void select_rows_quiet(const std::vector<Row> &rows)
{
    Plater &p = Plater::get();
    p.selection = canvas_selection(rows);
    int mode = smUndef;
    if (!rows.empty()) mode = rows[0].type & itSettings ? smUndef : rows[0].type & itLayer ? smLayer : rows[0].type & itVolume ? smVolume : smInstance;
    g_list = {rows, mode, rows.empty() ? std::optional<Row>() : std::optional<Row>(rows.back()), p.selection, true};
}

// GLGizmosManager::is_allow_select_all
bool gizmo_allows_select_all()
{
    const std::string a = Gizmos::get().active();
    if (a == "move" || a == "rotate" || a == "scale") return true;
    return a.empty() && !Gizmos::get().any_open();
}

// ObjectList::set_extruder_for_selected_items (the keys 1-9, the menu's filament items): every selected row gets the
// filament; an object row's solid parts drop their own; the Cut connectors row sets it on each connector volume (0 stays 0)
json set_extruder_for_rows(int extruder)
{
    Plater &p = Plater::get();
    Model &m = p.model();
    if (extruder > filaments_count()) return nullptr;
    const std::vector<Row> rows = current().rows;
    if (rows.empty()) return nullptr;
    p.take_snapshot(_u8L("Change Filaments"));
    for (const Row &sel : rows) {
        const Row item = sel.type == itInstance ? object_row(sel.obj) : sel;
        if (item.type == itVolume && !is_part_or_modifier(m.objects[item.obj]->volumes[item.vol])) continue;
        if (item.type == itLayerRoot) continue;
        int e = extruder;
        if (extruder == 0) {
            if (item.type == itObject) e = 1;
            else if (item.type == itVolume && m.objects[item.obj]->volumes[item.vol]->type() == ModelVolumeType::MODEL_PART)
                e = m.objects[item.obj]->config.has("extruder") ? m.objects[item.obj]->config.opt_int("extruder") : 1;
        }
        if (item.type == itInfo) {   // InfoItemType::CutConnectors
            for (ModelVolume *mv : m.objects[item.obj]->volumes)
                if (mv->is_cut_connector()) mv->config.set("extruder", e);
            continue;
        }
        row_config(item).set("extruder", e);
        if (item.type == itObject)
            for (ModelVolume *mv : m.objects[item.obj]->volumes)
                if (mv->type() == ModelVolumeType::MODEL_PART && mv->config.has("extruder")) mv->config.erase("extruder");
    }
    p.changed();
    return p.state();
}

// ObjectList::ItemValueChanged (colFilament) -> update_filament_in_config: the Fila. cell's editor picked a filament
// (0 = "default", offered for modifiers and height ranges only)
json list_set_filament(const json &a)
{
    Plater &p = Plater::get();
    Model &m = p.model();
    const Row r = parse_row(a.at("row"));
    const int e = a.at("filament").get<int>();
    if (!(r.type & (itObject | itVolume | itLayer))) throw CommandError("this row has no filament");
    bool has_default = r.type == itLayer;
    if (r.type == itVolume) {
        const ModelVolume *mv = m.objects[r.obj]->volumes[r.vol];
        if (!is_part_or_modifier(mv)) throw CommandError("this part has no filament");
        has_default = mv->type() == ModelVolumeType::PARAMETER_MODIFIER;
    }
    if (e < (has_default ? 0 : 1) || e > filaments_count()) throw CommandError("bad filament");
    p.take_snapshot(_u8L("Change Filament"));
    row_config(r).set("extruder", e);
    if (r.type == itObject)
        for (ModelVolume *mv : m.objects[r.obj]->volumes)
            if (mv->config.has("extruder")) mv->config.erase("extruder");
    p.changed();
    return p.state();
}

// Selection::get_object_idx: the one object the selection is in
int selected_object_idx()
{
    const auto c = content(Plater::get().selection);
    return c.size() == 1 ? c.begin()->first : -1;
}

// ObjectList::has_selected_cut_object
bool has_selected_cut_object()
{
    Model &m = Plater::get().model();
    for (const Row &r : current().rows)
        if (r.obj >= 0 && r.obj < int(m.objects.size()) && m.objects[r.obj]->is_cut()) return true;
    return false;
}

// Plater::increase_instances: copies 5 % of the bed's larger side apart from the last instance, diagonally; the new one
// is selected alone
json increase_instances(size_t num)
{
    Plater &p = Plater::get();
    Model &m = p.model();
    const int o = selected_object_idx();
    if (o < 0 || o >= int(m.objects.size()) || has_selected_cut_object()) return nullptr;
    ModelObject *mo = m.objects[o];
    if (!std::all_of(mo->instances.begin(), mo->instances.end(), [](const ModelInstance *i) { return i->printable; })) return nullptr;
    p.take_snapshot("Increase Instances");
    const ModelInstance *mi = mo->instances.back();
    const BoundingBoxf bed = p.bed_box();   // get_size_proportional_to_max_bed_size(0.05)
    const double base = 0.05 * std::max(bed.size().x(), bed.size().y());
    const Vec3d offset = mi->get_offset(), scaling = mi->get_scaling_factor(), rotation = mi->get_rotation(), mirror = mi->get_mirror();
    double off = base;
    for (size_t i = 0; i < num; ++i, off += base) mo->add_instance(offset + Vec3d(off, off, 0.0), scaling, rotation, mirror);
    mo->invalidate_bounding_box();
    p.selection = {SelItem{o, int(mo->instances.size()) - 1, -1}};
    p.changed();
    return p.state();
}

// Plater::decrease_instances: the last instances go (the object, when no instance would stay); the last one left is
// selected
json decrease_instances(size_t num)
{
    Plater &p = Plater::get();
    Model &m = p.model();
    const int o = selected_object_idx();
    if (o < 0 || o >= int(m.objects.size()) || m.objects[o]->instances.size() <= 1 || has_selected_cut_object()) return nullptr;
    p.take_snapshot("Decrease Instances");
    ModelObject *mo = m.objects[o];
    p.selection.clear();
    if (mo->instances.size() > num) {
        for (size_t i = 0; i < num; ++i) mo->delete_last_instance();
        mo->invalidate_bounding_box();
        p.selection.insert(SelItem{o, int(mo->instances.size()) - 1, -1});
    } else
        m.delete_object(size_t(o));
    p.changed();
    return p.state();
}

// ObjectList::toggle_printable_state: the first row's instance decides, object rows set every instance
json toggle_printable_rows()
{
    Plater &p = Plater::get();
    Model &m = p.model();
    const std::vector<Row> rows = current().rows;
    if (rows.empty() || !(rows[0].type & (itObject | itInstance))) return nullptr;
    const bool printable = !m.objects[rows[0].obj]->instances[rows[0].type == itObject ? 0 : rows[0].inst]->printable;
    p.take_snapshot("");
    for (const Row &r : rows) {
        if (!(r.type & (itObject | itInstance))) continue;
        ModelObject *mo = m.objects[r.obj];
        if (r.type == itInstance) mo->instances[r.inst]->printable = printable;
        else for (ModelInstance *mi : mo->instances) mi->printable = printable;
        mo->printable = std::any_of(mo->instances.begin(), mo->instances.end(), [](const ModelInstance *i) { return i->printable; });
    }
    p.changed();
    return p.state();
}

// ObjectList::toggle_auto_drop: object and instance rows only; off for all when every selected object has it on
json toggle_auto_drop_rows()
{
    Plater &p = Plater::get();
    Model &m = p.model();
    const std::vector<Row> rows = current().rows;
    if (rows.empty()) return nullptr;
    for (const Row &r : rows) if (!(r.type & (itObject | itInstance))) return nullptr;
    bool current_auto_drop = true;   // Selection::get_auto_drop
    for (const auto &[o, insts] : content(p.selection)) current_auto_drop &= m.objects[o]->auto_drop;
    p.take_snapshot("");
    for (const Row &r : rows) {
        m.objects[r.obj]->auto_drop = !current_auto_drop;
        if (!current_auto_drop) m.objects[r.obj]->ensure_on_bed();
    }
    p.changed();
    return p.state();
}

// ObjectList::select_item_all_children (Ctrl/Cmd+A in the list)
json list_select_all()
{
    if (!gizmo_allows_select_all()) return nullptr;
    Model &m = Plater::get().model();
    const ListState st = current();
    std::vector<Row> sels;
    int mode = smInstance;
    // GetSelection() is no row with none or several selected: then every object
    if (st.rows.size() != 1 || st.rows[0].type == itObject) {
        for (int o = 0; o < int(m.objects.size()); ++o) sels.push_back(object_row(o));
    } else {
        const Row &item = st.rows[0];
        const ModelObject *mo = m.objects[item.obj];
        // the parts, instances or ranges of the row's parent (its other children are dropped by the mode)
        if (item.type == itVolume)
            for (int v = 0; v < int(mo->volumes.size()); ++v) { Row r = object_row(item.obj); r.type = itVolume; r.vol = v; sels.push_back(r); }
        else if (item.type == itInstance)
            for (int i = 0; i < int(mo->instances.size()); ++i) { Row r = object_row(item.obj); r.type = itInstance; r.inst = i; sels.push_back(r); }
        else if (item.type == itLayer)
            for (const auto &[range, cfg] : mo->layer_config_ranges) { Row r = object_row(item.obj); r.type = itLayer; r.has_range = true; r.range = range; sels.push_back(r); }
        mode = item.type == itVolume ? smVolume : item.type == itLayer ? smLayer : smInstance;
    }
    return apply_selection(sels, mode, st.last, false);
}

// ObjectList::remove (Delete in the list): objects, parts, instances, a settings row (the item's overrides), the
// Instances row (all but the first instance), the Layers row (every range), height ranges; then the parent row is selected
json list_remove()
{
    Plater &p = Plater::get();
    Model &m = p.model();
    std::vector<Row> rows = current().rows;
    if (rows.empty()) return nullptr;
    bool snapped = false;
    auto snap = [&](const std::string &name) { if (!snapped) { p.take_snapshot(name); snapped = true; } };
    if (rows.size() > 1) snap(_u8L("Delete selected"));
    // highest indices first, so the others keep theirs
    std::stable_sort(rows.begin(), rows.end(), [](const Row &a, const Row &b) { return std::tie(a.obj, a.inst, a.vol) > std::tie(b.obj, b.inst, b.vol); });
    std::optional<Row> parent;
    std::set<int> deleted_objects;
    for (const Row &item : rows) {
        if (deleted_objects.count(item.obj) || !row_exists(item)) continue;
        ModelObject *mo = m.objects[item.obj];
        std::optional<Row> par = parent_of(item);
        if (item.type == itLayer && mo->layer_config_ranges.size() == 1) par = object_row(item.obj);
        if (item.type == itInstance && mo->instances.size() == 2) par = object_row(item.obj);
        switch (item.type) {
        case itObject:   // delete_from_model_and_list(itObject)
            snap(_u8L("Delete selected"));
            m.delete_object(size_t(item.obj));
            deleted_objects.insert(item.obj);
            par.reset();
            break;
        case itVolume: {   // del_subobject_from_object(itVolume)
            const ModelVolume *mv = mo->volumes[item.vol];
            int solid = 0;
            for (const ModelVolume *v : mo->volumes) solid += v->is_model_part();
            if (mv->is_model_part() && solid == 1) {
                MessageDialog(nullptr, _u8L("Deleting the last solid part is not allowed."), _u8L("Error"), wxOK | wxICON_ERROR).ShowModal();
                continue;
            }
            if (mo->is_cut() && (mv->is_model_part() || mv->is_negative_volume())) {   // del_from_cut_object: never deletes
                MessageDialog(nullptr, _u8L("This action will break a cut correspondence.\nAfter that, model consistency can't be guaranteed.\n\n"
                                            "To manipulate with solid parts or negative volumes you have to invalidate cut information first."),
                              mv->is_model_part() ? _u8L("Delete solid part from object which is a part of cut") : _u8L("Delete negative volume from object which is a part of cut"),
                              wxOK | wxICON_WARNING).ShowModal();
                continue;
            }
            snap(_u8L("Delete part"));
            mo->delete_volume(size_t(item.vol));
            if (mo->volumes.size() == 1 && !mo->volumes[0]->config.empty()) {   // the last part's settings go to the object
                ModelVolume *last_volume = mo->volumes[0];
                mo->config.apply(last_volume->config);
                last_volume->config.reset();
            }
            mo->invalidate_bounding_box();
            if (mo->auto_drop) mo->ensure_on_bed();
            break;
        }
        case itInstance:   // del_subobject_from_object(itInstance)
            if (mo->instances.size() == 1) continue;
            snap("");
            mo->delete_instance(size_t(item.inst));
            mo->invalidate_bounding_box();
            break;
        case itSettings: {   // del_settings_from_config
            Row owner = *par;
            ModelConfig &cfg = row_config(owner);
            const bool is_layer = owner.type == itLayer;
            const size_t n = cfg.keys().size();
            if ((n == 1 && cfg.has("extruder")) || (is_layer && n == 2 && cfg.has("extruder") && cfg.has("layer_height"))) continue;
            snap(_u8L("Delete Settings"));
            const int extruder = cfg.has("extruder") ? cfg.opt_int("extruder") : -1;
            const double layer_height = is_layer && cfg.has("layer_height") ? cfg.opt_float("layer_height") : 0.;
            cfg.reset();
            if (extruder >= 0) cfg.set("extruder", extruder);
            if (is_layer) cfg.set("layer_height", layer_height);
            break;
        }
        case itInstanceRoot:   // del_instances_from_object
            if (mo->instances.size() <= 1) continue;
            snap("");
            while (mo->instances.size() > 1) mo->delete_last_instance();
            mo->invalidate_bounding_box();
            break;
        case itLayerRoot:   // del_layers_from_object (no undo step in 2.5.1)
            mo->layer_config_ranges.clear();
            break;
        case itLayer:   // del_layer_from_object
            snap(_u8L("Remove height range"));
            mo->layer_config_ranges.erase(item.range);
            break;
        case itInfo: {   // round 6 (T37): del_info_item(CutConnectors) -> del_from_cut_object(true)
            MessageDialog dialog(nullptr,
                                 _u8L("This action will break a cut correspondence.\nAfter that, model consistency can't be guaranteed.\n\n"
                                      "To manipulate with solid parts or negative volumes you have to invalidate cut information first.") +
                                     "\n" + _u8L("To save cut correspondence you can delete all connectors from all related objects."),
                                 _u8L("Delete connector from object which is a part of cut"),
                                 wxYES | wxNO | wxCANCEL | wxCANCEL_DEFAULT | wxICON_WARNING);
            dialog.SetButtonLabel(wxID_YES, _u8L("Invalidate cut info"));
            dialog.SetButtonLabel(wxID_NO, _u8L("Delete all connectors"));
            const int answer = dialog.ShowModal();
            if (answer != wxID_YES && answer != wxID_NO) continue;
            const CutObjectBase cut_id = mo->cut_id;
            if (answer == wxID_YES) {   // invalidate_cut_info_for_object
                snap(_u8L("Invalidate cut info"));
                for (ModelObject *o : m.objects)
                    if (o->cut_id.is_equal(cut_id)) o->invalidate_cut();
            } else {   // delete_all_connectors_for_object: an object left with no solid mesh goes
                snap(_u8L("Delete all connectors"));
                for (int idx = int(m.objects.size()) - 1; idx >= 0; --idx) {
                    ModelObject *o = m.objects[idx];
                    if (!o->cut_id.is_equal(cut_id)) continue;
                    o->delete_connectors();
                    o->invalidate_bounding_box();
                    if (o->volumes.empty() || !o->has_solid_mesh()) {
                        m.delete_object(size_t(idx));
                        deleted_objects.insert(idx);
                        if (par && par->obj == idx) par.reset();
                        else if (par && par->obj > idx) --par->obj;
                    }
                }
            }
            break;
        }
        }
        parent = par;
        // indices of later objects moved down
        if (item.type == itObject && parent && parent->obj > item.obj) --parent->obj;
    }
    std::vector<Row> sel;
    if (parent && row_exists(*parent)) sel.push_back(*parent);
    select_rows_quiet(sel);
    p.changed();
    return p.state();
}

// ObjectList's clipboard (m_clipboard): settings and height ranges copied from list rows
struct ListClipboard
{
    int                   type{0};       // the copied rows' type (| itSettings for settings)
    DynamicPrintConfig    config;        // copy_settings_to_clipboard
    t_layer_config_ranges ranges;        // copy_layers_to_clipboard
};
ListClipboard g_clip;

// ObjectList::copy_settings_to_clipboard: the item's config over its object's
void copy_settings_of(const Row &item)
{
    g_clip.config.clear();
    g_clip.config.apply(Plater::get().model().objects[item.obj]->config.get());
    if (item.type != itObject) g_clip.config.apply(row_config(item).get());
    g_clip.type = item.type | itSettings;
}

// ObjectList::copy_to_clipboard: false (and the list's clipboard emptied) unless settings or height ranges are selected
bool list_copy_to_clipboard()
{
    Model &m = Plater::get().model();
    const std::vector<Row> rows = current().rows;
    if (rows.empty()) return false;
    const int type = rows.front().type;
    if (!(type & (itSettings | itLayer | itLayerRoot))) { g_clip = ListClipboard(); return false; }
    if (type & itSettings) { copy_settings_of(*parent_of(rows.front())); return true; }
    // copy_layers_to_clipboard: the Layers row copies every range anew, range rows add to what is there
    const t_layer_config_ranges &ranges = m.objects[rows.front().obj]->layer_config_ranges;
    if (rows.size() == 1 && type == itLayerRoot) g_clip.ranges = ranges;
    else
        for (const Row &r : rows)
            if (r.type == itLayer)
                if (auto it = ranges.find(r.range); it != ranges.end()) g_clip.ranges[it->first] = it->second;
    g_clip.type = type;
    return true;
}

// ObjectList::paste_settings_into_list
void paste_settings_into(const std::vector<Row> &rows)
{
    Core &core = Core::get();
    Model &m = Plater::get().model();
    std::unique_ptr<t_config_option_keys> global_keys;
    const t_config_option_keys part_options = PrintRegionConfig().keys();   // SettingsFactory::get_options(true)
    const DynamicPrintConfig &print = core.preset_bundle->prints.get_edited_preset().config;
    for (Row item : rows) {
        if (item.type & itSettings) item = *parent_of(item);
        if (!(item.type & (itObject | itVolume | itLayer))) return;
        t_config_option_keys keys = g_clip.config.keys();
        ModelConfig &config = row_config(item);
        std::unique_ptr<ConfigOption> extruder(config.option("extruder") ? config.option("extruder")->clone() : nullptr);
        // kept: a range's own layer height (2.5.1 resets it with the rest, and layer_height is no part option)
        std::unique_ptr<ConfigOption> layer_height(item.type == itLayer && config.option("layer_height") ? config.option("layer_height")->clone() : nullptr);
        config.reset();
        if (item.type & (itVolume | itLayer)) {
            if (!global_keys) {
                const ModelConfig &object_config = m.objects[item.obj]->config;
                DynamicPrintConfig cfg;
                cfg.apply_only(print, keys);
                cfg.apply_only(object_config.get(), keys);
                const t_config_option_keys equals = cfg.equal(g_clip.config);
                global_keys = std::make_unique<t_config_option_keys>();
                for (const std::string &k : object_config.keys())
                    if (std::find(equals.begin(), equals.end(), k) == equals.end()) global_keys->push_back(k);
                keys.erase(std::remove_if(keys.begin(), keys.end(), [&](const std::string &k) { return std::find(equals.begin(), equals.end(), k) != equals.end(); }), keys.end());
            }
            DynamicPrintConfig globals;
            globals.apply_only(print, *global_keys);
            config.apply(globals);
        }
        for (const std::string &k : keys) {
            if ((item.type & (itVolume | itLayer)) && std::find(part_options.begin(), part_options.end(), k) == part_options.end()) continue;
            if (const ConfigOption *opt = g_clip.config.option(k)) config.set_key_value(k, opt->clone());
        }
        if (extruder) config.set_key_value("extruder", extruder.release());
        else config.erase("extruder");
        if (layer_height) config.set_key_value("layer_height", layer_height.release());
    }
}

// ObjectList::paste_from_clipboard (the caller took the "Paste From Clipboard" step)
bool list_paste_from_clipboard()
{
    Model &m = Plater::get().model();
    if (!(g_clip.type & (itSettings | itLayer | itLayerRoot))) { g_clip = ListClipboard(); return false; }
    const std::vector<Row> rows = current().rows;
    if (g_clip.type & itSettings) { paste_settings_into(rows); return true; }
    // paste_layers_into_list: into the one selected row's object, new ranges only; the Layers row is selected
    if (rows.size() != 1 || g_clip.ranges.empty()) return true;
    const int o = rows[0].obj;
    for (const auto &range : g_clip.ranges) m.objects[o]->layer_config_ranges.emplace(range);
    Row root = object_row(o);
    root.type = itLayerRoot;
    select_rows_quiet({root});
    return true;
}

// the list's Copy / Cut / Paste (ObjectList::copy / cut / paste) are Plater::copy_selection_to_clipboard,
// cut_selection_to_clipboard, paste_from_clipboard: clipboard.* try the list's clipboard first, else the 3D view's
json list_copy() { return Core::get().call("clipboard.copy", json::object()); }
json list_cut() { return Core::get().call("clipboard.cut", json::object()); }
json list_paste() { return Core::get().call("clipboard.paste", json::object()); }

// the wxDataViewCtrl's own Up / Down (Shift: the range from the other end of the selection), in the rows the app shows
json list_arrow(bool down, bool shift, const json &visible)
{
    if (!visible.is_array() || visible.empty()) return json();
    const ListState st = current();
    // where the list's current row is in what is shown
    auto same = [&](const json &v, const Row &r) {
        if (v.value("kind", "") == "plate") return false;
        try { return parse_row(v) == r; } catch (...) { return false; }
    };
    int cur = -1;
    const std::optional<Row> focus = st.last ? st.last : (st.rows.empty() ? std::optional<Row>() : std::optional<Row>(st.rows.back()));
    if (focus)
        for (int i = 0; i < int(visible.size()); ++i) if (same(visible[i], *focus)) { cur = i; break; }
    const int next = cur < 0 ? (down ? 0 : int(visible.size()) - 1) : std::clamp(cur + (down ? 1 : -1), 0, int(visible.size()) - 1);
    const json &target = visible[next];
    if (target.value("kind", "") == "plate") {   // a plate row: select_plate, deselect_all
        Plater &p = Plater::get();
        p.selection.clear();
        g_list = ListState();
        return Core::get().call("plate.select", {{"plate", target.value("plate", 0)}});
    }
    const Row to = parse_row(target);
    std::vector<Row> sels{to};
    if (shift && cur >= 0 && !st.rows.empty()) {
        // the anchor: the end of the selection away from the current row
        const Row anchor = st.rows.front() == *focus ? st.rows.back() : st.rows.front();
        int ia = -1;
        for (int i = 0; i < int(visible.size()); ++i) if (same(visible[i], anchor)) { ia = i; break; }
        if (ia >= 0) {
            sels.clear();
            for (int i = std::min(ia, next); i <= std::max(ia, next); ++i)
                if (visible[i].value("kind", "") != "plate") add_unique(sels, parse_row(visible[i]));
        }
    }
    return apply_selection(sels, st.mode, to, shift);
}

// the list's keys: ObjectList::key_event / the macOS accelerators (ShortcutContext::ObjectList, digits 1-9 set the
// filament when there are several), plus the control's own Up / Down and F2 (rename)
json list_key(const json &a)
{
    using namespace Slic3r::GUI;
    const int key = a.value("key", 0), mods = a.value("mods", 0);
    const wxKeyEvent evt(a.value("char", false) ? wxEVT_CHAR : wxEVT_KEY_DOWN, key, mods);
    const KeyChord chord = KeyChord::from_event(evt);
    Core &core = Core::get();
    auto out = [](const std::string &action, json result) {
        return json{{"handled", true}, {"action", action}, {"result", result}};
    };
    if (chord.valid())
        if (const std::optional<Shortcut> sc = wxGetApp().shortcuts().lookup(ShortcutContext::ObjectList, chord)) {
            const std::string name = shortcut_info(*sc).key;
            switch (*sc) {   // ObjectList::dispatch_shortcut
            case Shortcut::DeleteSelected: return out(name, list_remove());
            case Shortcut::SelectAll: return out(name, list_select_all());
            case Shortcut::Copy: return out(name, list_copy());
            case Shortcut::Paste: return out(name, list_paste());
            case Shortcut::Cut: return out(name, list_cut());
            case Shortcut::Undo: return out(name, core.call("project.undo", json::object()));
            case Shortcut::Redo: return out(name, core.call("project.redo", json::object()));
            case Shortcut::CloneSelected: return out(name, core.call("menu.run", {{"id", "clone"}}));
            case Shortcut::AddInstance: return out(name, increase_instances(1));
            case Shortcut::RemoveInstance: return out(name, decrease_instances(1));
            case Shortcut::TogglePrintable: return out(name, toggle_printable_rows());
            case Shortcut::ToggleAutoDrop: return out(name, toggle_auto_drop_rows());
            case Shortcut::ReloadFromDisk:   // not while a tool is open (it keeps references to the meshes)
                return out(name, Gizmos::get().any_open() || !Gizmos::get().active().empty() ? json() : core.call("menu.run", {{"id", "reload"}}));
            default: break;
            }
        }
    // the accelerators '1'..'9' and the keypad's (no modifier)
    if (mods == wxMOD_NONE) {
        int digit = 0;
        if (key >= '1' && key <= '9') digit = key - '0';
        else if (key >= WXK_NUMPAD1 && key <= WXK_NUMPAD9) digit = key - WXK_NUMPAD0;
        if (digit > 0) {
            json r;
            if (filaments_count() > 1 && digit <= filaments_count()) r = set_extruder_for_rows(digit);
            return out("filament", r);
        }
    }
    if ((key == WXK_UP || key == WXK_DOWN) && (mods & ~wxMOD_SHIFT) == 0) {
        json r = list_arrow(key == WXK_DOWN, (mods & wxMOD_SHIFT) != 0, a.value("visible", json()));
        if (!r.is_null()) return out(key == WXK_DOWN ? "down" : "up", r);
        return {{"handled", false}};
    }
    // F2, or Space as 2.5.1's Keyboard Shortcuts dialog lists it ("press space to change the name": the macOS
    // wxDataViewCtrl starts its in-place editor on Space): the name column's editor (rename_item's rows: objects and parts)
    if ((key == WXK_F2 || key == WXK_SPACE) && mods == wxMOD_NONE) {
        const std::vector<Row> rows = current().rows;
        if (rows.size() != 1 || !(rows[0].type & (itObject | itVolume))) return out("rename", nullptr);
        const ModelObject *mo = Plater::get().model().objects[rows[0].obj];
        const std::string name = rows[0].type == itVolume ? mo->volumes[rows[0].vol]->name : mo->name;
        return out("rename", {{"ui", "rename"}, {"row", row_json(rows[0])}, {"name", name}, {"title", _u8L("Renaming")},
                              {"label", _u8L("Enter new name") + ":"}});
    }
    return {{"handled", false}};
}

// ---- round 6 (T37, 2026-12-01): drag and drop of object and part rows (ObjectList::OnBeginDrag / can_drop / OnDrop) ----

// can_add_volumes_to_object: whether the object shows part rows
bool shows_volume_rows(const ModelObject *mo)
{
    bool can = mo->volumes.size() > 1;
    if (can && mo->is_cut()) {
        int no_connectors_cnt = 0;
        for (const ModelVolume *v : mo->volumes)
            if (!v->is_cut_connector()) {
                if (!v->is_model_part()) return true;
                ++no_connectors_cnt;
            }
        can = no_connectors_cnt > 1;
    }
    return can;
}

// the model indices of the part rows in row order (add_volumes_to_object_in_list: only a cut object's connectors are
// hidden); the list's volume ids are places in this order
std::vector<int> visible_volumes(const ModelObject *mo)
{
    std::vector<int> v;
    for (int i = 0; i < int(mo->volumes.size()); ++i)
        if (!(mo->is_cut() && mo->volumes[i]->is_cut_connector())) v.push_back(i);
    return v;
}

struct DropRows
{
    Row from, to;
    int from_ui{-1}, to_ui{-1};   // part rows: their places among the object's part rows
};

// OnBeginDrag (a row of a multiple selection does not drag; only objects and parts) + can_drop
bool can_drop_rows(const json &a, DropRows &d)
{
    try {
        d.from = parse_row(a.at("from"));
        d.to = parse_row(a.at("to"));
    } catch (const std::exception &) {
        return false;   // !item.IsOk()
    }
    const ListState &st = current();
    if (st.rows.size() > 1 && contains(st.rows, d.from)) return false;
    if (d.from.type != d.to.type || !(d.from.type & (itVolume | itObject))) return false;
    Plater &p = Plater::get();
    if (d.from.type == itObject) {
        const int from_plate = p.plate_of(d.from.obj, 0);
        if (from_plate == -1) return false;
        const int to_plate = p.plate_of(d.to.obj, 0);
        return to_plate != -1 && from_plate == to_plate;
    }
    // volumes inside one object only
    if (d.from.obj != d.to.obj) return false;
    const ModelObject *mo = p.model().objects[d.from.obj];
    if (!shows_volume_rows(mo)) return false;
    const std::vector<int> vis = visible_volumes(mo);
    d.from_ui = int(std::find(vis.begin(), vis.end(), d.from.vol) - vis.begin());
    d.to_ui = int(std::find(vis.begin(), vis.end(), d.to.vol) - vis.begin());
    if (d.from_ui >= int(vis.size()) || d.to_ui >= int(vis.size())) return false;   // a hidden cut connector
    const ModelVolumeType item_v_type = mo->volumes[d.to.vol]->type(), dragged_item_v_type = mo->volumes[d.from.vol]->type();
    if (dragged_item_v_type == item_v_type && dragged_item_v_type != ModelVolumeType::MODEL_PART) return true;
    if (is_precise_seam(dragged_item_v_type) && is_precise_seam(item_v_type))   // only within the strong or weak group
        return is_precise_seam_strong(dragged_item_v_type) == is_precise_seam_strong(item_v_type);
    if (dragged_item_v_type != item_v_type || item_v_type >= ModelVolumeType::SUPPORT_BLOCKER) return false;
    // what is left: a solid part onto a solid part (2.5.1 indexes `volumes` with the list's ids here)
    const auto &volumes = mo->volumes;
    int solid = 0;
    for (const ModelVolume *v : volumes) solid += v->type() == ModelVolumeType::MODEL_PART;
    if (solid < 2) return false;
    return d.to_ui == 0 || (d.from_ui == 0 && volumes[1]->type() == ModelVolumeType::MODEL_PART) ||
           (d.from_ui != 0 && volumes[0]->type() == ModelVolumeType::MODEL_PART);
}

json list_can_drop(const json &a)
{
    DropRows d;
    return can_drop_rows(a, d);
}

json list_drop(const json &a)
{
    Plater &p = Plater::get();
    Model &m = p.model();
    DropRows d;
    if (!can_drop_rows(a, d)) {
        json out = p.state();
        out["dropped"] = false;
        return out;
    }
    p.take_snapshot(_u8L("Object order changed"));   // also for a row dropped onto itself, as 2.5.1
    std::optional<Row> moved;
    if (d.from.type == itObject) {
        const int src = d.from.obj, dest = d.to.obj, delta = dest < src ? -1 : 1;
        // the swap chain also moves the objects of other plates between the two by one place
        std::vector<ModelObject *> objs = m.objects;
        for (int id = src, cnt = 0; cnt < std::abs(src - dest); id += delta, ++cnt) std::swap(objs[id], objs[id + delta]);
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
        if (src != dest) moved = object_row(dest);   // select_item(ReorganizeObjects): nothing for the same row
    } else {
        ModelObject *mo = m.objects[d.from.obj];
        const std::vector<int> vis = visible_volumes(mo);
        const int delta = d.to_ui < d.from_ui ? -1 : 1;
        // through the part rows only: hidden cut connectors keep their places
        for (int id = d.from_ui; id != d.to_ui; id += delta) std::swap(mo->volumes[vis[id]], mo->volumes[vis[id + delta]]);
        if (d.from_ui != d.to_ui) {   // select_item(ReorganizeChildren)
            Row r = object_row(d.from.obj);
            r.type = itVolume;
            r.vol = vis[d.to_ui];
            moved = r;
        }
    }
    if (moved) select_rows_quiet({*moved});
    p.changed();
    json out = p.state();
    out["dropped"] = true;
    return out;
}

// ---- round 6 (T37, 2026-12-12): the list's search (2.5.1 Sidebar m_search_item -> Search::SearchObjectDialog) ----

struct SearchNode
{
    std::string        path;    // "<parent path>:<name>", a plate: its own name
    std::optional<Row> row;     // none for a plate node
    int                plate{-1};
};

// ObjectDataViewModel::assembly_name: every node of the list, depth first in the list's order (plates, then "Outside";
// under an object: the info row (AddInfoChild), the part rows (AddVolumeChild), "Layers" (AddLayersRoot, before the
// instances root), "Instances"). NEW_OBJECT_SETTING is 1 in 2.5.1, so there are no settings nodes.
std::vector<SearchNode> search_nodes()
{
    Plater &p = Plater::get();
    Model &m = p.model();
    std::vector<SearchNode> out;
    // ObjectDataViewModel::AddObject: the plate that holds the first instance wholly, else Outside (project.state's group)
    auto group_of = [&](int oi) {
        if (m.objects[oi]->instances.empty()) return -1;
        const int p0 = p.plate_of(oi, 0);
        return p0 >= 0 && p.plates[p0].outside.count({oi, 0}) == 0 ? p0 : -1;
    };
    auto add_object = [&](const std::string &plate_path, int oi) {
        const ModelObject *mo = m.objects[oi];
        const std::string op = plate_path + ":" + mo->name;
        out.push_back({op, object_row(oi)});
        Row info = object_row(oi);
        info.type = itInfo;
        if (row_exists(info)) out.push_back({op + ":" + _u8L("Cut connectors"), info});
        if (shows_volume_rows(mo))
            for (int v : visible_volumes(mo)) {
                Row r = object_row(oi);
                r.type = itVolume;
                r.vol = v;
                out.push_back({op + ":" + mo->volumes[v]->name, r});
            }
        if (!mo->layer_config_ranges.empty()) {
            Row root = object_row(oi);
            root.type = itLayerRoot;
            const std::string lp = op + ":" + _u8L("Layers");
            out.push_back({lp, root});
            for (const auto &rc : mo->layer_config_ranges) {
                Row r = object_row(oi);
                r.type = itLayer;
                r.has_range = true;
                r.range = rc.first;
                // ObjectDataViewModelNode(layer_range): "Range" + " %.2f-%.2f " + "(mm)"
                const std::string label = (boost::format(" %.2f-%.2f ") % rc.first.first % rc.first.second).str();
                out.push_back({lp + ":" + _u8L("Range") + label + "(" + _u8L("mm") + ")", r});
            }
        }
        if (mo->instances.size() > 1) {
            Row root = object_row(oi);
            root.type = itInstanceRoot;
            const std::string ip = op + ":" + _u8L("Instances");
            out.push_back({ip, root});
            for (int i = 0; i < int(mo->instances.size()); ++i) {
                Row r = object_row(oi);
                r.type = itInstance;
                r.inst = i;
                out.push_back({ip + ":" + (boost::format(_u8L("Instance %d")) % (i + 1)).str(), r});
            }
        }
    };
    for (int pi = 0; pi < int(p.plates.size()); ++pi) {
        // ObjectDataViewModel::AddPlate: "Plate N", " (name)" when the plate has one
        std::string name = _u8L("Plate") + " " + std::to_string(pi + 1);
        if (!p.plates[pi].name.empty()) name += " (" + p.plates[pi].name + ")";
        out.push_back({name, std::nullopt, pi});
        for (int oi = 0; oi < int(m.objects.size()); ++oi)
            if (group_of(oi) == pi) add_object(name, oi);
    }
    const std::string outside = _u8L("Outside");   // AddOutsidePlate, always the last plate node
    out.push_back({outside, std::nullopt, -1});
    for (int oi = 0; oi < int(m.objects.size()); ++oi)
        if (group_of(oi) < 0) add_object(outside, oi);
    return out;
}

// wxString::MakeLower on the text and each path (ASCII letters here: a UTF-8 needle can only match at character starts)
std::string ascii_lower(std::string s)
{
    for (char &c : s)
        if (c >= 'A' && c <= 'Z') c = char(c - 'A' + 'a');
    return s;
}

// ObjectDataViewModel::search_object: every hit of the lower-cased text, left to right, wrapped in <b>..</b> with the
// path's own letters; empty when there is none
std::string search_hits(const std::string &path, const std::string &needle)
{
    if (needle.empty()) return path;
    const std::string low = ascii_lower(path);
    std::string out;
    size_t from = 0;
    for (size_t pos = low.find(needle); pos != std::string::npos; pos = low.find(needle, from)) {
        out += path.substr(from, pos - from) + "<b>" + path.substr(pos, needle.size()) + "</b>";
        from = pos + needle.size();
    }
    return from == 0 ? std::string() : out + path.substr(from);
}

// list.search {text, pick?}: the results, or the tapped result selected as SearchItem's click does (Die() +
// wxCUSTOMEVT_JUMP_TO_OBJECT -> Sidebar::jump_to_object -> ObjectList::selected_object: select_item(node),
// ensure_current_item_visible, selection_changed)
json list_search(const json &a)
{
    const std::string text = a.value("text", "");
    const std::string needle = ascii_lower(text);
    std::vector<SearchNode> found;
    json items = json::array();
    for (SearchNode &n : search_nodes()) {
        const std::string name = search_hits(n.path, needle);
        if (name.empty()) continue;
        json it = {{"name", name}, {"tip", n.path}};
        if (n.row) it["row"] = row_json(*n.row);
        else it["plate"] = n.plate;
        items.push_back(std::move(it));
        found.push_back(std::move(n));
    }
    if (!a.contains("pick") || a["pick"].is_null()) return {{"text", text}, {"items", items}};
    if (!a["pick"].is_number_integer()) throw CommandError("bad pick");
    const int pick = a["pick"].get<int>();
    if (pick < 0 || pick >= int(found.size())) throw CommandError("bad pick");
    const SearchNode &n = found[size_t(pick)];
    if (n.row) {
        // select_item: UnselectAll + Select(node); selection_changed: the fix-ups and the canvas, as a tap on the row
        json out = apply_selection({*n.row}, current().mode, *n.row, false);
        out["search_pick"] = {{"row", row_json(*n.row)}};
        return out;
    }
    // a plate node: the list selects the plate row; update_selections_on_canvas finds no volumes for it, so the
    // canvas keeps its selection
    Plater &p = Plater::get();
    g_list = {{}, smUndef, std::nullopt, p.selection, true};
    ++p.revision;
    json out = p.state();
    Host::event("project", out);
    out["search_pick"] = {{"plate", n.plate}};
    return out;
}

} // namespace

// for Clipboard.cpp: ObjectList::copy_to_clipboard / paste_from_clipboard / clipboard_is_empty
bool object_list_copy_to_clipboard() { return list_copy_to_clipboard(); }
bool object_list_paste_from_clipboard() { return list_paste_from_clipboard(); }
bool object_list_clipboard_is_empty() { return g_clip.type == 0; }

// for Menu.cpp: Copy / Paste Process Settings of an object (vol < 0) or a part; ObjectList::can_paste_settings_into_list
static Row settings_row(int obj, int vol)
{
    Row r = object_row(obj);
    if (vol >= 0) { r.type = itVolume; r.vol = vol; }
    return r;
}
void object_list_copy_settings(int obj, int vol) { copy_settings_of(settings_row(obj, vol)); }
bool object_list_can_paste_settings(bool parts) { return g_clip.type == ((parts ? itVolume : itObject) | itSettings); }
void object_list_paste_settings(const std::vector<std::pair<int, int>> &items)
{
    std::vector<Row> rows;
    for (auto &[obj, vol] : items) rows.push_back(settings_row(obj, vol));
    paste_settings_into(rows);
}

bool list_selection_has_info_row()
{
    for (const Row &r : current().rows) if (r.type == itInfo) return true;
    return false;
}

json list_set_extruder_for_selected_items(int extruder)
{
    json r = set_extruder_for_rows(extruder);
    return r.is_null() ? Plater::get().state() : r;
}

json list_selection_json()
{
    json rows = json::array();
    for (const Row &r : current().rows) rows.push_back(row_json(r));
    return rows;
}

// round 6 (T26): ObjectDataViewModel's Fila. column for one row (ObjectDataViewModelNode::UpdateExtruderAndColorIcon,
// BitmapChoiceRenderer): `icon` is the swatch the cell draws (a filament number; 0 the "default" icon), `value` the
// editor's current entry (0 = "default"), `default` whether the editor offers "default" first (modifiers and height
// ranges). Null: no cell (negative volumes, support blockers / enforcers; instance rows draw none either).
json list_filament_cell(const ModelObject &mo, int vol, const ModelConfig *range_config)
{
    const int obj_e = mo.config.has("extruder") ? mo.config.opt_int("extruder") : 1;
    if (range_config) {
        const int own = range_config->has("extruder") ? range_config->opt_int("extruder") : 0;
        return {{"icon", own}, {"value", own}, {"default", true}};
    }
    if (vol < 0) return {{"icon", obj_e}, {"value", obj_e}, {"default", false}};
    const ModelVolume *mv = mo.volumes[vol];
    const int own = mv->config.has("extruder") ? mv->config.opt_int("extruder") : 0;
    if (mv->type() == ModelVolumeType::MODEL_PART) {
        const int e = own > 0 ? own : obj_e;
        return {{"icon", e}, {"value", e}, {"default", false}};
    }
    if (mv->type() == ModelVolumeType::PARAMETER_MODIFIER) return {{"icon", own}, {"value", own}, {"default", true}};
    return nullptr;
}

static Commands reg({
    {"list.select", list_select},
    {"list.key", list_key},
    {"list.set_filament", list_set_filament},
    {"list.can_drop", list_can_drop},
    {"list.drop", list_drop},
    {"list.search", list_search},
    {"objects.increase_instances", [](const json &a) -> json { json r = increase_instances(size_t(std::max(1, a.value("num", 1)))); return r.is_null() ? Plater::get().state() : r; }},
    {"objects.decrease_instances", [](const json &a) -> json { json r = decrease_instances(size_t(std::max(1, a.value("num", 1)))); return r.is_null() ? Plater::get().state() : r; }},
});

} // namespace orca
