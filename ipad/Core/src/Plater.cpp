#include "Plater.hpp"
#include "Published.hpp"
#include "Validation.hpp"
#include "PlateWarnings.hpp"
#include "Slicer.hpp"

#include <boost/filesystem.hpp>
#include <boost/log/trivial.hpp>
#include <cmath>

#include "Core.hpp"
#include "Host.hpp"
#include "PrimeTower.hpp"
#include "Preview.hpp"
#include "I18n.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "libslic3r/BuildVolume.hpp"
#include "libslic3r/ClipperUtils.hpp"
#include "libslic3r/Format/bbs_3mf.hpp"

using namespace Slic3r;

namespace orca {

void offer_backup_folder(const std::string &dir);   // Backup.cpp

// PartPlate.cpp
static const double LOGICAL_PART_PLATE_GAP = 1. / 5.;
static const size_t MAX_UNDO = 50;

// PartPlate.hpp compute_colum_count
static int compute_colum_count(int count)
{
    float value = std::sqrt((float) count);
    float round_value = std::round(value);
    return value > round_value ? int(round_value) + 1 : int(round_value);
}

Plater &Plater::get()
{
    static Plater p;
    if (p.plates.empty()) p.plates.emplace_back();
    return p;
}

Model &Plater::model() { return Core::get().model; }

static const DynamicPrintConfig &printer_config() { return Core::get().preset_bundle->printers.get_edited_preset().config; }

Pointfs Plater::bed_shape() const
{
    if (auto *o = printer_config().option<ConfigOptionPoints>("printable_area"); o && o->values.size() >= 3)
        return o->values;
    return {Vec2d(0, 0), Vec2d(200, 0), Vec2d(200, 200), Vec2d(0, 200)};
}

BoundingBoxf Plater::bed_box() const { return BoundingBoxf(bed_shape()); }

double Plater::printable_height() const
{
    auto *o = printer_config().option<ConfigOptionFloat>("printable_height");
    return o ? o->value : 250.;
}

int    Plater::plate_cols() const { return compute_colum_count(int(plates.size())); }
double Plater::plate_stride_x() const { return bed_box().size().x() * (1. + LOGICAL_PART_PLATE_GAP); }
double Plater::plate_stride_y() const { return bed_box().size().y() * (1. + LOGICAL_PART_PLATE_GAP); }

// PartPlateList::compute_shape_position
Vec3d Plater::plate_origin(int i) const
{
    const int cols = plate_cols();
    return Vec3d((i % cols) * plate_stride_x(), -(i / cols) * plate_stride_y(), 0.);
}

BoundingBoxf3 Plater::plate_box(int i) const
{
    BoundingBoxf b = bed_box();
    Vec3d        o = plate_origin(i);
    return BoundingBoxf3(Vec3d(b.min.x() + o.x(), b.min.y() + o.y(), 0.), Vec3d(b.max.x() + o.x(), b.max.y() + o.y(), printable_height()));
}

int Plater::plate_of(int obj, int inst) const
{
    for (size_t i = 0; i < plates.size(); ++i)
        if (plates[i].instances.count({obj, inst})) return int(i);
    return -1;
}

// PartPlateList::notify_instance_update / PartPlate::check_outside: an instance stays on its plate while it touches
// it, otherwise it moves to the first plate it touches; "outside" when it is not fully inside the printable volume
// or it touches an excluded area.
void Plater::update_plates()
{
    Model &m = model();
    std::vector<std::set<std::pair<int, int>>> old(plates.size());
    for (size_t i = 0; i < plates.size(); ++i) old[i] = plates[i].instances, plates[i].instances.clear(), plates[i].outside.clear();
    Polygons exclude;
    if (auto *ex = printer_config().option<ConfigOptionPoints>("bed_exclude_area"); ex && ex->values.size() >= 3) {
        Polygon p;
        for (auto &v : ex->values) p.points.push_back(Point::new_scale(v.x(), v.y()));
        exclude.push_back(p);
    }
    for (int oi = 0; oi < int(m.objects.size()); ++oi)
        for (int ii = 0; ii < int(m.objects[oi]->instances.size()); ++ii) {
            BoundingBoxf3 box = m.objects[oi]->instance_convex_hull_bounding_box(ii);
            int found = -1;
            for (size_t p = 0; p < plates.size() && found < 0; ++p)
                if (old[p].count({oi, ii}) && plate_box(int(p)).intersects(box)) found = int(p);
            for (size_t p = 0; p < plates.size() && found < 0; ++p)
                if (plate_box(int(p)).intersects(box)) found = int(p);
            if (found < 0) continue;
            Plate &plate = plates[found];
            plate.instances.insert({oi, ii});
            BoundingBoxf3 pb = plate_box(found);
            if (box.min.z() < 0) pb.min.z() = box.min.z();   // sinking objects: the part below the bed is not "outside"
            bool outside = !pb.contains(box);
            if (!outside && !exclude.empty()) {
                Vec3d o = plate_origin(found);
                Polygon hull = m.objects[oi]->instances[ii]->convex_hull_2d();
                hull.translate(Point::new_scale(-o.x(), -o.y()));
                outside = !intersection(exclude, Polygons{hull}).empty();
            }
            if (outside) plate.outside.insert({oi, ii});
        }
}

// Plater::priv::take_snapshot / undo_redo_to: the prime towers' positions (the project's wipe_tower_x / y) go with the
// model, so Undo after a tower drag puts the tower back (round 5b)
static std::vector<double> tower_values(const char *key)
{
    if (!Core::get().preset_bundle) return {};
    auto *o = Core::get().preset_bundle->project_config.option<ConfigOptionFloats>(key);
    return o ? o->values : std::vector<double>();
}
static void restore_towers(const std::vector<double> &x, const std::vector<double> &y)
{
    if (x.empty() || y.empty() || !Core::get().preset_bundle) return;
    DynamicPrintConfig &c = Core::get().preset_bundle->project_config;
    if (auto *o = c.option<ConfigOptionFloats>("wipe_tower_x")) o->values = x;
    if (auto *o = c.option<ConfigOptionFloats>("wipe_tower_y")) o->values = y;
    Core::get().invalidate_full_config();
}

void Plater::take_snapshot(const std::string &name)
{
    // round 6: an undoable change starts here: the revision moves now, not only at changed(), so a pick on another
    // thread while the change runs under the engine lock sees its scene copy as old (Viewport::pick_lock)
    ++revision;
    m_undo.push_back({name, Model::make_copy(model()), plates, current_plate, selection, tower_values("wipe_tower_x"), tower_values("wipe_tower_y")});
    if (m_undo.size() > MAX_UNDO) m_undo.erase(m_undo.begin());
    m_redo.clear();
}

// UndoRedo::StackImpl::load_snapshot fills the live model with the snapshot's materials, objects and settings only: the
// project information, the backup folder and the objects' numbers in it stay. A mesh the backup folder does not hold as it
// is now (a deleted object, a changed part) is written there again, as ModelObject / ModelVolume::load do
static void load_snapshot_model(Model &&snapshot)
{
    using Parts = std::vector<std::pair<size_t, std::shared_ptr<const TriangleMesh>>>;
    auto parts_of = [](const ModelObject &o) {
        Parts parts;
        for (const ModelVolume *v : o.volumes) parts.emplace_back(v->id().id, v->mesh_ptr());
        return parts;
    };
    Model &m = Plater::get().model();
    std::map<size_t, Parts> before;
    for (const ModelObject *o : m.objects) before.emplace(o->id().id, parts_of(*o));
    Model keep;
    keep.load_from(m);
    keep.cad_recipe = m.cad_recipe;   // the Design tool has its own undo; its recipe is no part of a plate's step
    m.assign_copy(std::move(snapshot));
    m.load_from(keep);
    m.cad_recipe = keep.cad_recipe;
    for (ModelObject *o : m.objects)
        if (auto it = before.find(o->id().id); it == before.end() || it->second != parts_of(*o)) Slic3r::save_object_mesh(*o);
}

std::vector<size_t> Plater::plate_ids() const
{
    std::vector<size_t> ids;
    for (const Plate &pl : plates) ids.push_back(pl.id);
    return ids;
}

void Plater::remap_custom_gcodes(const std::vector<size_t> &ids_before)
{
    std::map<int, CustomGCode::Info> remapped;
    for (auto &[idx, info] : model().plates_custom_gcodes) {
        if (idx >= 0 && idx < int(ids_before.size())) m_custom_gcodes_by_plate_id[ids_before[idx]] = std::move(info);
        else remapped[idx] = std::move(info);   // entries without a plate keep their index
    }
    for (size_t k = 0; k < plates.size(); ++k)
        if (auto it = m_custom_gcodes_by_plate_id.find(plates[k].id); it != m_custom_gcodes_by_plate_id.end()) {
            remapped[int(k)] = std::move(it->second);
            m_custom_gcodes_by_plate_id.erase(it);
        }
    model().plates_custom_gcodes = std::move(remapped);
}

bool Plater::undo()
{
    if (m_undo.empty()) return false;
    ++revision;   // the change starts (take_snapshot's note); changed() bumps it again when it is done
    Snapshot s = std::move(m_undo.back());
    m_undo.pop_back();
    m_redo.push_back({s.name, Model::make_copy(model()), plates, current_plate, selection, tower_values("wipe_tower_x"), tower_values("wipe_tower_y")});
    // custom G-codes are no part of an undo step: they stay as they are and go with their plate
    const std::vector<size_t> ids_before = plate_ids();
    auto                      gcodes     = model().plates_custom_gcodes;
    load_snapshot_model(std::move(s.model));
    model().plates_custom_gcodes = std::move(gcodes);
    plates = std::move(s.plates); current_plate = s.current_plate; selection = std::move(s.selection);
    remap_custom_gcodes(ids_before);
    restore_towers(s.tower_x, s.tower_y);
    changed();
    return true;
}

bool Plater::redo()
{
    if (m_redo.empty()) return false;
    ++revision;   // the change starts (take_snapshot's note)
    Snapshot s = std::move(m_redo.back());
    m_redo.pop_back();
    m_undo.push_back({s.name, Model::make_copy(model()), plates, current_plate, selection, tower_values("wipe_tower_x"), tower_values("wipe_tower_y")});
    // custom G-codes are no part of an undo step: they stay as they are and go with their plate
    const std::vector<size_t> ids_before = plate_ids();
    auto                      gcodes     = model().plates_custom_gcodes;
    load_snapshot_model(std::move(s.model));
    model().plates_custom_gcodes = std::move(gcodes);
    plates = std::move(s.plates); current_plate = s.current_plate; selection = std::move(s.selection);
    remap_custom_gcodes(ids_before);
    restore_towers(s.tower_x, s.tower_y);
    changed();
    return true;
}

void Plater::resize_plates(size_t n)
{
    n = std::max<size_t>(1, n);
    update_plates();
    std::vector<Vec3d> old_origins;
    for (size_t i = 0; i < plates.size(); ++i) old_origins.push_back(plate_origin(int(i)));
    std::vector<std::set<std::pair<int, int>>> members;
    for (auto &pl : plates) members.push_back(pl.instances);
    const std::vector<size_t> ids_before = plate_ids();
    plates.resize(n);
    if (n < ids_before.size()) remap_custom_gcodes(ids_before);   // delete_plate for each plate that goes
    Model &m = model();
    for (size_t i = 0; i < std::min(n, old_origins.size()); ++i) {
        Vec3d d = plate_origin(int(i)) - old_origins[i];
        if (d.norm() < EPSILON) continue;
        for (auto &[o, inst] : members[i]) m.objects[o]->instances[inst]->set_offset(m.objects[o]->instances[inst]->get_offset() + d);
        for (auto &[o, inst] : members[i]) m.objects[o]->invalidate_bounding_box();
    }
    if (current_plate >= int(n)) current_plate = int(n) - 1;
    update_plates();
    // PartPlateList::create_plate: a new plate's prime tower starts at the default place
    for (size_t i = old_origins.size(); i < n; ++i) set_default_wipe_tower_pos(int(i), true);
}

void Plater::reset_project()
{
    model().clear_objects();
    model().clear_materials();
    // Plater::priv::reset (BBS): a new project drops the plates' layer slider ticks and the PA pattern; they stayed and
    // showed in the next project's Preview legend (T32)
    model().calib_pa_pattern.reset();
    model().plates_custom_gcodes.clear();
    m_custom_gcodes_by_plate_id.clear();
    // Plater::new_project: the project information and the attached files (Project tab) go, and the backup folder is a
    // new one, the one offered for restoring if the app is ended
    {
        Model m;
        model().load_from(m);
        offer_backup_folder(model().get_backup_path());
    }
    plates.assign(1, Plate());
    current_plate = 0;
    only_gcode = false;
    selection.clear();
    set_default_wipe_tower_pos(0, true);   // PartPlateList::reinit
    m_undo.clear();
    m_redo.clear();
    project_name.clear();
    project_path.clear();
    project_document.clear();
    pending_published() = {};
    set_cad_recipe({});   // Plater::priv::reset (2.5.4): the recipe and the Design tool's document go
    changed();
    dirty = false;   // a new project has nothing to save (up_to_date)
    Host::event("project", state());
}

bool ensure_belt_purge_tower();   // BeltPurge.cpp

bool Plater::has_item(const SelItem &i)
{
    const Model &m = model();
    return i.obj >= 0 && i.obj < int(m.objects.size()) && i.inst < int(m.objects[i.obj]->instances.size()) &&
           i.vol < int(m.objects[i.obj]->volumes.size());
}

void Plater::changed(bool)
{
    // drop selection entries that no longer exist
    for (auto it = selection.begin(); it != selection.end();) it = has_item(*it) ? std::next(it) : selection.erase(it);
    if (current_plate >= int(plates.size())) current_plate = int(plates.size()) - 1;
    update_plates();
    ensure_belt_purge_tower();   // a belt printer's purge prism follows the plates' contents
    {
        // round 6 T56: a change that leaves a plate untouched (plate.add) keeps that plate's result, as 2.5.1 keeps each
        // PartPlate's print and G-code result until an apply on that plate changes it
        std::vector<bool> keep, was;
        keep.swap(keep_slices_once);
        for (const auto &pl : plates) was.push_back(pl.slice_valid);
        invalidate_slices();
        for (size_t i = 0; i < plates.size() && i < keep.size(); ++i)
            if (keep[i]) plates[i].slice_valid = was[i];
    }
    dirty = true;
    ++revision;
    Host::event("project", state());
}

bool Plater::invalidate_slices(int plate, bool keep_toolpaths)
{
    bool was_sliced = false;
    for (int i = 0; i < int(plates.size()); ++i)
        if (plate < 0 || i == plate) { was_sliced |= plates[i].slice_valid; plates[i].slice_valid = false; }
    ++slice_generation;
    if (!keep_toolpaths) Preview::get().slice_invalidated();
    return was_sliced;
}

static const char *volume_type(ModelVolumeType t)
{
    switch (t) {
    case ModelVolumeType::MODEL_PART: return "part";
    case ModelVolumeType::NEGATIVE_VOLUME: return "negative";
    case ModelVolumeType::PARAMETER_MODIFIER: return "modifier";
    case ModelVolumeType::SUPPORT_BLOCKER: return "support_blocker";
    case ModelVolumeType::SUPPORT_ENFORCER: return "support_enforcer";
    // T16: the six Precise Seam subtypes (2.5.1 object list names them; they were "unknown")
    case ModelVolumeType::PRECISE_SEAM_CENTER: return "precise_seam_center";
    case ModelVolumeType::PRECISE_SEAM_LEFT: return "precise_seam_left";
    case ModelVolumeType::PRECISE_SEAM_RIGHT: return "precise_seam_right";
    case ModelVolumeType::PRECISE_SEAM_ENFORCED: return "precise_seam_enforced";
    case ModelVolumeType::PRECISE_SEAM_BLOCKED: return "precise_seam_blocked";
    case ModelVolumeType::PRECISE_SEAM_NEUTRAL: return "precise_seam_neutral";
    default: return "unknown";
    }
}

// GLCanvas3D object info: the volume of the first instance (model parts only)
static double object_volume(const ModelObject &o)
{
    if (o.instances.empty()) return 0.;
    const double inst = std::abs(o.instances[0]->get_matrix().matrix().block<3, 3>(0, 0).determinant());
    double v = 0;
    for (const ModelVolume *mv : o.volumes)
        if (mv->is_model_part()) v += std::abs(its_volume(mv->mesh().its)) * std::abs(mv->get_matrix().matrix().block<3, 3>(0, 0).determinant());
    return v * inst;
}

// the categories of the overridden settings (ObjectDataViewModel settings digest), "extruder" not counted
static json settings_categories(const DynamicPrintConfig &cfg)
{
    std::vector<std::string> cats;
    for (const std::string &k : cfg.keys()) {
        if (k == "extruder") continue;
        const ConfigOptionDef *def = print_config_def.get(k);
        std::string c = def ? def->category : std::string();
        if (!c.empty() && std::find(cats.begin(), cats.end(), c) == cats.end()) cats.push_back(c);
    }
    json out = json::array();
    for (auto &c : cats) out.push_back(_u8L(c.c_str()));
    return out;
}

Transform3d Plater::shown_instance_matrix(const ModelInstance &mi) const
{
    return assemble_view ? mi.get_assemble_transformation().get_matrix() : mi.get_matrix();
}

// Plater::show_object_info: the selected single instance's (or part's) name, size, volume, triangles and the
// ObjectList::get_mesh_errors_info sidebar line, in upstream's words; null when the box is hidden
// round 6 (T26): Selection::update_type on the project's selection (its GLVolumes: one per model volume of each
// selected instance), for show_object_info
struct SelectionType
{
    enum Type { Empty, SingleModifier, SingleFullObject, SingleFullInstance, SingleVolume, MultipleVolume, MultipleModifier,
                MultipleFullInstance, MultipleFullObject, Mixed };
    Type                         type{Empty};
    bool                         volume_mode{false};   // Selection::Volume
    size_t                       count{0};             // get_volume_idxs().size()
    std::map<int, std::set<int>> content;              // object -> its selected instances
    SelItem                      first;                // the first GLVolume (obj, inst, vol)
};

static SelectionType selection_type(Plater &p)
{
    Model &m = p.model();
    SelectionType t;
    std::set<SelItem> list;
    for (const SelItem &s : p.selection) {
        if (s.obj < 0 || s.obj >= int(m.objects.size())) continue;
        const ModelObject *mo = m.objects[s.obj];
        t.volume_mode |= s.vol >= 0;
        for (int i = 0; i < int(mo->instances.size()); ++i) {
            if (s.inst >= 0 && s.inst != i) continue;
            for (int v = 0; v < int(mo->volumes.size()); ++v)
                if (s.vol < 0 || s.vol == v) list.insert({s.obj, i, v});
        }
    }
    t.count = list.size();
    for (const SelItem &g : list) t.content[g.obj].insert(g.inst);
    if (list.empty()) return t;
    t.first = *list.begin();
    t.type = SelectionType::Mixed;
    auto full = [&](SelectionType::Type ty) { t.type = ty; t.volume_mode = false; };   // "ensures the correct mode"
    if (list.size() == 1) {
        const ModelObject *mo = m.objects[t.first.obj];
        if (!mo->volumes[t.first.vol]->is_model_part()) t.type = SelectionType::SingleModifier;   // GLVolume::is_modifier
        else if (mo->volumes.size() * mo->instances.size() == 1) full(SelectionType::SingleFullObject);
        else if (mo->volumes.size() == 1) full(SelectionType::SingleFullInstance);
        else t.type = SelectionType::SingleVolume;
    } else if (t.content.size() == 1) {
        const ModelObject *mo = m.objects[t.content.begin()->first];
        const size_t vols = mo->volumes.size(), insts = mo->instances.size(), sel_insts = t.content.begin()->second.size();
        if (vols * insts == list.size()) full(SelectionType::SingleFullObject);
        else if (sel_insts == 1) {
            if (vols == list.size()) full(SelectionType::SingleFullInstance);
            else {
                size_t modifiers = 0;
                for (const SelItem &g : list) modifiers += !mo->volumes[g.vol]->is_model_part();
                if (modifiers == 0) t.type = SelectionType::MultipleVolume;
                else if (modifiers == list.size()) t.type = SelectionType::MultipleModifier;
            }
        } else if (sel_insts > 1 && sel_insts * vols == list.size()) full(SelectionType::MultipleFullInstance);
    } else {
        size_t n = 0;
        for (const auto &[o, insts] : t.content) n += m.objects[o]->volumes.size() * m.objects[o]->instances.size();
        if (n == list.size()) full(SelectionType::MultipleFullObject);
    }
    return t;
}

static json object_info(Plater &p)
{
    Model &m = p.model();
    // Plater::show_object_info: several GLVolumes (not one whole object): only their number
    const SelectionType st = selection_type(p);
    if (st.count > 1 && st.type != SelectionType::SingleFullObject) {
        const std::string text = st.volume_mode ? (boost::format(_u8L("Number of currently selected parts: %1%\n")) % st.count).str()
                                                : (boost::format(_u8L("Number of currently selected objects: %1%\n")) % st.content.size()).str();
        return {{"text", text}, {"errors", ""}, {"warning", false}, {"multi", true}};
    }
    const int obj_idx = st.content.size() == 1 ? st.content.begin()->first : -1;
    const bool single_full_instance = st.type == SelectionType::SingleFullInstance ||
                                      (st.type == SelectionType::SingleFullObject && st.content.begin()->second.size() == 1);
    if (obj_idx < 0 || obj_idx >= int(m.objects.size()) || m.objects[obj_idx]->volumes.empty() ||
        (st.type == SelectionType::SingleFullObject && m.objects[obj_idx]->instances.size() > 1) ||
        !(single_full_instance || st.type == SelectionType::SingleVolume))
        return nullptr;
    const SelItem s{obj_idx, *st.content.begin()->second.begin(), st.type == SelectionType::SingleVolume ? st.first.vol : -1};
    const ModelObject *model_object = m.objects[s.obj];
    const int inst_idx = s.inst;
    if (inst_idx < 0 || inst_idx >= int(model_object->instances.size())) return nullptr;
    const AppConfig *cfg = Core::get().app_config.get();
    const bool   imperial_units = cfg != nullptr && cfg->get("use_inches") == "1";
    const double koef = imperial_units ? 0.0393700787 : 1.0;   // GizmoObjectManipulation::mm_to_in
    const ModelVolume *vol = nullptr;
    Transform3d t;
    int   face_count;
    Vec3d size;
    std::string info_text;
    if (s.vol >= 0 && s.vol < int(model_object->volumes.size())) {
        vol = model_object->volumes[s.vol];
        t = model_object->instances[inst_idx]->get_matrix() * vol->get_matrix();
        info_text += (boost::format(_u8L("Part name: %1%\n")) % vol->name).str();
        face_count = static_cast<int>(vol->mesh().facets_count());
        size = vol->get_convex_hull().transformed_bounding_box(t).size();
    } else {
        info_text += (boost::format(_u8L("Object name: %1%\n")) % model_object->name).str();
        face_count = static_cast<int>(model_object->facets_count());
        size = model_object->instance_convex_hull_bounding_box(inst_idx).size();
    }
    if (imperial_units)
        info_text += (boost::format(_u8L("Size: %1% x %2% x %3% in\n")) % (size(0) * koef) % (size(1) * koef) % (size(2) * koef)).str();
    else
        info_text += (boost::format(_u8L("Size: %1% x %2% x %3% mm\n")) % size(0) % size(1) % size(2)).str();
    const TriangleMeshStats &stats = vol ? vol->mesh().stats() : model_object->get_object_stl_stats();
    double volume_val = stats.volume;
    if (vol) volume_val *= std::fabs(t.matrix().block(0, 0, 3, 3).determinant());
    volume_val = volume_val * std::pow(koef, 3);
    if (imperial_units)
        info_text += (boost::format(_u8L("Volume: %1% in³\n")) % volume_val).str();
    else
        info_text += (boost::format(_u8L("Volume: %1% mm³\n")) % volume_val).str();
    info_text += (boost::format(_u8L("Triangles: %1%\n")) % face_count).str();
    // ObjectList::get_mesh_errors_info(sidebar_info)
    std::string info_manifold;
    if (stats.repaired() || !stats.manifold()) {
        std::string auto_repaired_info, remaining_info;
        if (stats.repaired()) {
            const int errors = model_object->get_repaired_errors_count(s.vol);
            auto_repaired_info = (boost::format(_L_PLURAL("%1$d error repaired", "%1$d errors repaired", errors)) % errors).str();
        }
        if (!stats.manifold())
            remaining_info = (boost::format(_L_PLURAL("Error: %1$d non-manifold edge.", "Error: %1$d non-manifold edges.", stats.open_edges)) % stats.open_edges).str();
        info_manifold = stats.manifold() ? auto_repaired_info : (remaining_info + (stats.repaired() ? ("\n" + auto_repaired_info) : ""));
        if (stats.open_edges > 0) info_manifold += "\n" + _u8L("Tips:") + "\n" + _u8L("Use \"Fix Model\" to repair the mesh.");
    }
    // bbl_show_objectsinfo_notification(text, is_warning = non-manifold edges, hidden outside the 3D view)
    return {{"text", info_text}, {"errors", info_manifold}, {"warning", stats.open_edges > 0}, {"multi", false}};
}

// round 6 (T26): GLVolumeCollection::check_outside_state's partly outside objects on the current plate and
// construct_error_string: the canvas' ObjectClashed error ("Following objects are laid over the boundary of plate or
// exceeds the height limit: ..."). A printable instance's solid parts are tested against the current plate's build
// volume (rectangle: the transformed convex hull's box, sinking parts by their box above the bed); a part colliding with
// it, or an instance with parts inside and outside, makes its object partly outside. Null when none is.
static json outside_warning(Plater &p)
{
    Model &m = p.model();
    if (p.current_plate < 0 || p.current_plate >= int(p.plates.size()) || p.assemble_view) return nullptr;
    const Vec3d origin = p.plate_origin(p.current_plate);
    Pointfs shape = p.bed_shape();
    for (Vec2d &v : shape) v += Vec2d(origin.x(), origin.y());
    const BuildVolume bv(shape, p.printable_height(), {}, {});
    std::vector<int> partly;
    for (int oi = 0; oi < int(m.objects.size()); ++oi) {
        const ModelObject *mo = m.objects[oi];
        bool out = false;
        for (int ii = 0; ii < int(mo->instances.size()) && !out; ++ii) {
            const ModelInstance *mi = mo->instances[ii];
            if (!mi->printable) continue;
            int inside = 0, outside = 0;
            for (const ModelVolume *mv : mo->volumes) {
                if (!mv->is_model_part()) continue;   // GLVolume::is_modifier
                const Transform3d t = mi->get_matrix() * mv->get_matrix();
                const BoundingBoxf3 hull_box = mv->get_convex_hull().transformed_bounding_box(t);
                if (hull_box.max.z() < 0.0) continue;   // is_below_printbed: ignored
                const bool sinking = hull_box.min.z() < SINKING_Z_THRESHOLD && hull_box.max.z() >= SINKING_Z_THRESHOLD;
                BuildVolume::ObjectState state;
                if (bv.type() == BuildVolume_Type::Rectangle) {
                    BoundingBoxf3 bb = hull_box;
                    if (sinking) { bb = mv->mesh().transformed_bounding_box(t, 0.0); }   // transformed_non_sinking_bounding_box
                    state = bv.volume_state_bbox(bb);
                } else
                    state = bv.object_state(sinking ? mv->mesh().its : mv->get_convex_hull().its, t.cast<float>(), sinking);
                if (state == BuildVolume::ObjectState::Colliding) { out = true; break; }
                (state == BuildVolume::ObjectState::Inside ? inside : outside)++;
            }
            out |= inside > 0 && outside > 0;
        }
        if (out) partly.push_back(oi);
    }
    if (partly.empty()) return nullptr;
    std::string text = _u8L("Following objects are laid over the boundary of plate or exceeds the height limit:\n");
    for (int o : partly) text += m.objects[o]->name + "\n";
    text += _u8L("Please solve the problem by moving it totally on or off the plate, and confirming that the height is within the build volume.\n");
    return {{"text", text}, {"objects", partly}, {"level", "error"}};
}

// round 6 (T37): ObjectList::get_mesh_errors_info / get_warning_icon_name: a row's warning icon and its tooltip
static json mesh_warning(const TriangleMeshStats &stats, int repaired_count)
{
    if (!stats.repaired() && stats.manifold()) return {{"icon", ""}, {"tooltip", ""}};
    std::string tooltip;
    if (stats.repaired())
        tooltip += (boost::format(_L_PLURAL("%1$d error repaired", "%1$d errors repaired", repaired_count)) % repaired_count).str() + "\n";
    if (!stats.manifold()) {
        tooltip += _u8L("Remaining errors") + ":\n";
        tooltip += "\t" + (boost::format(_L_PLURAL("%1$d non-manifold edge", "%1$d non-manifold edges", stats.open_edges)) % stats.open_edges).str() + "\n";
    }
    tooltip += "\n" + _u8L("Click the icon to repair model object");
    return {{"icon", "obj_warning"}, {"tooltip", tooltip}};
}

// round 6: an item's own settings as the object list counts them (the extruder is its filament column, not a setting)
static size_t own_settings(const ModelConfig &cfg)
{
    size_t n = 0;
    for (const std::string &k : cfg.keys()) n += k != "extruder";
    return n;
}

// round 6 (T37): GLCanvas3D::is_object_sinking: some instance's solid volume (GLVolume::is_modifier is !is_model_part)
// crosses the bed (GLVolume::is_sinking) or lies wholly under it (is_below_printbed), by its transformed convex hull box
static bool is_object_sinking(const ModelObject &mo)
{
    for (const ModelInstance *mi : mo.instances)
        for (const ModelVolume *mv : mo.volumes) {
            if (!mv->is_model_part()) continue;
            const Transform3d t = mi->get_matrix() * mv->get_matrix();
            const BoundingBoxf3 box = mv->get_convex_hull().empty() ? mv->mesh().transformed_bounding_box(t)
                                                                     : mv->get_convex_hull().transformed_bounding_box(t);
            if ((box.min.z() < SINKING_Z_THRESHOLD && box.max.z() >= SINKING_Z_THRESHOLD) || box.max.z() < 0.0) return true;
        }
    return false;
}

// round 6 (T37): ObjectList::update_info_items' CutConnectors row (the connectors have no part rows of their own)
static json info_items(const ModelObject &mo)
{
    json items = json::array();
    if (mo.is_cut() && mo.has_connectors() && mo.volumes.size() > 1)
        items.push_back({{"type", "cut_connectors"}, {"label", _u8L("Cut connectors")}, {"icon", "cut_connectors"}});
    return items;
}

// round 6 (T37): update_info_items' column rules (FFF only): support paint / colour paint when any object's volume has
// that painting, sinking when any object sinks
static json list_columns(const Model &m)
{
    bool support = false, color = false, sinking = false;
    for (const ModelObject *mo : m.objects) {
        for (const ModelVolume *mv : mo->volumes) {
            support |= !mv->supported_facets.empty();
            color |= !mv->mmu_segmentation_facets.empty();
        }
        sinking = sinking || is_object_sinking(*mo);
    }
    return {{"support_paint", support}, {"color_paint", color}, {"sinking", sinking}};
}

int Plater::plate_settings_count(const Plate &pl)
{
    int n = 0;
    for (const char *k : PLATE_SETTING_KEYS)
        if (std::string(k) != "other_layers_print_sequence_nums" && pl.config.has(k)) ++n;   // the count belongs to the sequence before it
    return n;
}

json Plater::state()
{
    Model &m = model();
    json objects = json::array();
    for (int oi = 0; oi < int(m.objects.size()); ++oi) {
        const ModelObject *o = m.objects[oi];
        json vols = json::array(), insts = json::array();
        for (int vi = 0; vi < int(o->volumes.size()); ++vi) {
            const ModelVolume *v = o->volumes[vi];
            vols.push_back({{"name", v->name}, {"type", volume_type(v->type())}, {"extruder", v->extruder_id()},
                            {"filament", list_filament_cell(*o, vi, nullptr)},
                            {"settings", own_settings(v->config)}, {"categories", settings_categories(v->config.get())},
                            {"text", v->is_text()}, {"svg", v->is_svg()},
                            {"errors", v->get_repaired_errors_count()}, {"open_edges", v->mesh().stats().open_edges},
                            {"warning", mesh_warning(v->mesh().stats(), v->get_repaired_errors_count())}});
        }
        for (int ii = 0; ii < int(o->instances.size()); ++ii) {
            const ModelInstance *in = o->instances[ii];
            int p = plate_of(oi, ii);
            Vec3d off = in->get_offset();
            // round 6 (T37): the instance row's name (ObjectDataViewModelNode itInstance)
            insts.push_back({{"plate", p}, {"outside", p >= 0 && plates[p].outside.count({oi, ii}) > 0}, {"printable", in->printable},
                             {"offset", {off.x(), off.y(), off.z()}}, {"name", (boost::format(_u8L("Instance %d")) % (ii + 1)).str()}});
        }
        // round 6 (T37): the list's plate group (ObjectDataViewModel::AddObject / update_plate_values_for_items): the plate
        // that holds the first instance wholly (PartPlate::contain_instance_totally), else -1, the "Outside" group
        int group = -1;
        if (!o->instances.empty())
            if (const int p0 = plate_of(oi, 0); p0 >= 0 && plates[p0].outside.count({oi, 0}) == 0) group = p0;
        BoundingBoxf3 bb = o->instance_bounding_box(0);
        json layers = json::array();
        // round 6: {min, max, extruder (0: the object's), override_count (keys besides layer_height and extruder)}
        for (const auto &[range, cfg] : o->layer_config_ranges) {
            size_t n = 0;
            for (const std::string &k : cfg.keys()) n += k != "layer_height" && k != "extruder";
            json row = {{"min", range.first}, {"max", range.second}, {"extruder", cfg.has("extruder") ? cfg.opt_int("extruder") : 0}, {"override_count", n},
                        {"filament", list_filament_cell(*o, -1, &cfg)}};
            row.update(layer_range_add_button(*o, range));   // T35: add_enabled, add_tooltip
            layers.push_back(std::move(row));
        }
        objects.push_back({{"name", o->name},
                           {"volumes", vols},
                           {"instances", insts},
                           // ObjectDataViewModel::UpdateObjectPrintable: printable when any instance is (round 5b: was
                           // ModelObject::printable, which the Printable toggle never changes)
                           {"printable", std::any_of(o->instances.begin(), o->instances.end(), [](const ModelInstance *i) { return i->printable; })},
                           {"settings", own_settings(o->config)},
                           {"extruder", o->config.has("extruder") ? o->config.opt_int("extruder") : 0},
                           {"filament", list_filament_cell(*o, -1, nullptr)},
                           {"layer_ranges", layers},
                           {"variable_layer_height", o->layer_height_profile.get().size() > 4},
                           {"supports_painted", o->is_fdm_support_painted()},
                           {"seam_painted", o->is_seam_painted()},
                           {"mm_painted", o->is_mm_painted()},
                           {"fuzzy_painted", o->is_fuzzy_skin_painted()},
                           {"sinking", is_object_sinking(*o)},
                           {"info_items", info_items(*o)},
                           {"cut", o->is_cut()},
                           {"categories", settings_categories(o->config.get())},
                           {"open_edges", o->get_object_stl_stats().open_edges},
                           {"repaired_errors", o->get_repaired_errors_count()},
                           {"warning", mesh_warning(o->get_object_stl_stats(), o->get_repaired_errors_count())},
                           {"group", group},
                           {"size", {bb.size().x(), bb.size().y(), bb.size().z()}},
                           {"facets", o->facets_count()},
                           {"volume", object_volume(*o)}});
    }
    json pl = json::array();
    for (size_t i = 0; i < plates.size(); ++i) {
        // round 6 (T37): the plate group's row label (ObjectDataViewModel::AddPlate)
        std::string list_name = _u8L("Plate") + " " + std::to_string(i + 1);
        if (!plates[i].name.empty()) list_name += " (" + plates[i].name + ")";
        pl.push_back({{"name", plates[i].name}, {"locked", plates[i].locked}, {"count", plates[i].instances.size()},
                      {"outside", !plates[i].outside.empty()}, {"sliced", plates[i].slice_valid}, {"list_name", list_name},
                      {"settings", plate_settings_count(plates[i])}});
    }
    {   // round 5b: each plate's prime tower origin (wipe_tower_x / y, mm, plate coordinates)
        const std::vector<double> tx = tower_values("wipe_tower_x"), ty = tower_values("wipe_tower_y");
        for (size_t i = 0; i < pl.size() && !tx.empty() && !ty.empty(); ++i)
            pl[i]["wipe_tower"] = {tx[std::min(i, tx.size() - 1)], ty[std::min(i, ty.size() - 1)]};
        for (size_t i = 0; i < pl.size(); ++i) {   // each plate's origin in world mm (moving an object to another plate)
            const Vec3d o = plate_origin(int(i));
            pl[i]["origin"] = {o.x(), o.y()};
        }
    }
    json sel = json::array();
    for (auto &s : selection) sel.push_back({{"obj", s.obj}, {"inst", s.inst}, {"vol", s.vol}});
    const PlateSlice *sliced = Slicer::get().current(current_plate);   // the toolpaths' notices of the shown plate (T73)
    return {{"objects", objects},
            {"object_info", object_info(*this)},
            {"plates", pl},
            {"current_plate", current_plate},
            {"selection", sel},
            {"list_selection", list_selection_json()},
            {"list_strings", {{"instances", _u8L("Instances")}, {"outside", _u8L("Outside")}, {"filament_column", _u8L("Fila.")},
                              {"default_filament", _u8L("default")}, {"cut_connectors_info", _u8L("Cut Connectors information")}}},
            {"list_columns", list_columns(m)},
            // round 6 (T26): ObjectList::update_objects_list_filament_column: the Fila. column shows with two or more filaments
            {"filament_column", Core::get().preset_bundle && Core::get().preset_bundle->filament_presets.size() > 1},
            {"outside_warning", outside_warning(*this)},
            {"can_undo", !m_undo.empty()},
            {"can_redo", !m_redo.empty()},
            {"undo_name", m_undo.empty() ? "" : m_undo.back().name},
            {"redo_name", m_redo.empty() ? "" : m_redo.back().name},
            {"project", project_name},
            {"dirty", dirty}, {"only_gcode", only_gcode},
            {"plates_max", MAX_PLATES}, {"validation", validation_json()}, {"slice_notices", notices_json(sliced ? sliced->notices : std::vector<PlateNotice>())}};
}

// round 6: the current plate's Print::validate (Validation.cpp), the desktop's validate notifications
json Plater::validation_json()
{
    const PlateValidation &v = plate_validation();
    json w = json::array();
    json items = json::array();
    for (const std::string &s : v.warnings) w.push_back(s);
    for (const PlateValidation::Warning &it : v.warning_items)
        items.push_back({{"text", it.text}, {"opt_key", it.opt_key}, {"object", it.object}, {"instance", it.instance}, {"link", it.link},
                         {"link_text", it.link_text}, {"error", it.error}});
    return {{"plate", v.plate}, {"empty", v.empty}, {"error", v.error}, {"link", v.link}, {"link_text", v.link_text}, {"type", v.type}, {"object", v.object},
            {"instance", v.instance}, {"opt_key", v.opt_key}, {"warnings", w}, {"warning_items", items},
            {"collision", !v.polygons.empty() || !v.heights.empty()}};
}

} // namespace orca
