// Plater::priv::update_background_process: after every change the desktop applies the current plate to the background
// Print and validates it, before and without slicing. Its error is the red validate notification, its warnings the
// yellow ones; with by-object printing (or a compacted prime tower) a collision also returns the clashing hulls, which
// the canvas fills (set_sequential_print_clearance_render_fill(true)). Here the plate goes to a Print of its own, so the
// slicer's Print (Slicer.cpp) is left alone; the set-up is Slicer.cpp's.
#include "Validation.hpp"

#include <algorithm>
#include <memory>
#include <mutex>

#include "Core.hpp"
#include "FilamentMap.hpp"
#include "PlateWarnings.hpp"
#include "Gizmos.hpp"
#include "Plater.hpp"
#include "Viewport.hpp"
#include "libslic3r/ClipperUtils.hpp"
#include "libslic3r/Geometry/ConvexHull.hpp"
#include "libslic3r/Tesselate.hpp"
#include "slic3r/GUI/SequentialPrintClearance.hpp"
#include "libslic3r/BuildVolume.hpp"
#include "libslic3r/GCode/WipeTower.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/Print.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/format.hpp"

namespace Slic3r { namespace GUI {
struct ValidationText { void post_process_string_object_exception(StringObjectException &err); };
#include "slic3r/GUI/Publish.inc.validation"
}}

using namespace Slic3r;

namespace orca {

void post_process_validation(StringObjectException &err) { GUI::ValidationText().post_process_string_object_exception(err); }


static std::unique_ptr<Print> g_print;
static PlateValidation        g_last;
static std::mutex             g_mutex;   // g_last: the renderer copies it

void reset_plate_validation() { std::lock_guard<std::mutex> l(g_mutex); g_last.plate = -2; }   // the plugins changed

const PlateValidation &plate_validation()
{
    Plater &p = Plater::get();
    Core &core = Core::get();
    const unsigned rev = p.revision, gen = p.slice_generation;
    const int plate = p.current_plate;
    if (g_last.rev == rev && g_last.gen == gen && g_last.plate == plate) return g_last;
    PlateValidation v;
    v.rev = rev;
    v.gen = gen;
    v.plate = plate;
    if (core.preset_bundle && plate >= 0 && plate < int(p.plates.size()) && !p.only_gcode &&
        core.preset_bundle->printers.get_edited_preset().printer_technology() == ptFFF) {
        try {
            if (!g_print) g_print = std::make_unique<Print>();
            Print &print = *g_print;
            Model &model = p.model();
            const Vec3d origin = p.plate_origin(plate);
            Pointfs shape = p.bed_shape();
            for (Vec2d &s : shape) s += Vec2d(origin.x(), origin.y());
            model.update_print_volume_state(BuildVolume(shape, p.printable_height(), {}, {}));
            for (int oi = 0; oi < int(model.objects.size()); ++oi)
                for (int ii = 0; ii < int(model.objects[oi]->instances.size()); ++ii)
                    if (!p.plates[plate].instances.count({oi, ii})) model.objects[oi]->instances[ii]->print_volume_state = ModelInstancePVS_Fully_Outside;
            model.curr_plate_index = plate;
            print.set_plate_origin(origin);
            DynamicPrintConfig config = plate_full_config(plate);
            print.apply(model, config);
            print.is_BBL_printer() = core.preset_bundle->is_bbl_vendor();
            const PrintConfig &pc = print.config();
            v.by_object = pc.print_sequence == PrintSequence::ByObject;
            // by object, or by layer with a prime tower compacted by "No sparse layers" (the nozzle comes back down to the
            // plate at every toolchange, so the rod and the lid limit a neighbouring object as in sequential printing)
            v.height_limits = v.by_object || (pc.print_sequence == PrintSequence::ByLayer && wipe_tower_sparse_layers_skipped(pc) && print.has_wipe_tower());
            v.printable_height = pc.printable_height;
            v.height_to_lid = pc.extruder_clearance_height_to_lid;
            v.height_to_rod = pc.extruder_clearance_height_to_rod;
            const BoundingBoxf3 pb = p.plate_box(plate);
            v.plate_box = BoundingBox(Point(scale_(pb.min.x()), scale_(pb.min.y())), Point(scale_(pb.max.x()), scale_(pb.max.y())));
            v.empty = print.empty();
            if (!v.empty) {
                // update_sequential_clearance's hull offset: half the clearance radius (or the nozzle for short objects)
                // and the per-object skirt, a tiny bit less so an arrangement exactly at the limit does not collide
                const float skirt = std::get<0>(print.object_skirt_offset());
                v.shrink = print.is_all_objects_are_short() ? scale_(std::max(0.5f * MAX_OUTER_NOZZLE_DIAMETER, skirt) - 0.1)
                                                            : scale_(0.5 * pc.extruder_clearance_radius.value + skirt - 0.1);
                std::vector<StringObjectException> warnings;
                StringObjectException err = print.validate(&warnings, &v.polygons, &v.heights);
                post_process_validation(err);
                for (StringObjectException &w : warnings) post_process_validation(w);
                v.error = err.string;
                v.opt_key = err.opt_key;
                v.type = int(err.type);
                // the error names an object of the Print's own copy of the model (copies keep their ObjectIDs): a ModelInstance
                // (a by-object collision, sequential_print_clearance_valid), a PrintObject or a ModelObject / ModelVolume
                // (process_validation_warning maps the warnings' objects the same way)
                auto locate = [&](const ObjectBase *o, int &object, int &instance) {
                    object = instance = -1;
                    if (o == nullptr) return;
                    ObjectID          obj_id, inst_id;
                    int               inst_pos = -1;   // the instance's place in its object, if its id is not found
                    if (auto *mi = dynamic_cast<const ModelInstance *>(o)) {
                        inst_id = mi->id();
                        obj_id  = mi->get_object()->id();
                        const ModelInstancePtrs &all = mi->get_object()->instances;
                        inst_pos = int(std::find(all.begin(), all.end(), mi) - all.begin());
                    } else if (auto *po = dynamic_cast<const PrintObject *>(o))
                        obj_id = po->model_object()->id();
                    else if (auto *mv = dynamic_cast<const ModelVolume *>(o))
                        obj_id = mv->get_object()->id();
                    else
                        obj_id = o->id();
                    for (int oi = 0; oi < int(model.objects.size()); ++oi)
                        if (model.objects[oi]->id() == obj_id) {
                            object = oi;
                            const ModelInstancePtrs &insts = model.objects[oi]->instances;
                            for (int ii = 0; ii < int(insts.size()); ++ii)
                                if (insts[ii]->id() == inst_id) instance = ii;
                            if (instance < 0 && inst_pos >= 0 && inst_pos < int(insts.size())) instance = inst_pos;
                        }
                };
                locate(err.object, v.object, v.instance);
                for (const StringObjectException &w : warnings) {
                    v.warnings.push_back(w.string);
                    PlateValidation::Warning item{w.string, w.opt_key};
                    locate(w.object, item.object, item.instance);
                    v.warning_items.push_back(std::move(item));
                }
                if (v.error.empty()) { v.polygons.clear(); v.heights.clear(); }   // reset_sequential_print_clearance
                // a nozzle that cannot reach an object it should print (LeftExtruderPrintableError / RightExtruderPrintableError)
                if (const NozzleReach reach = nozzle_reach(plate); !reach.ok()) {
                    v.error = reach.text();
                    v.link = reach.can_regroup ? "regroup" : "";
                    v.opt_key.clear();
                    v.type = 0;
                    v.object = reach.objects.empty() ? -1 : reach.objects.front();
                    v.instance = -1;
                }
                // the plate's filaments against each other, the nozzles and the prime tower (GLCanvas3D::reload_scene)
                for (PlateNotice &n : plate_notices(plate)) {
                    if (n.blocks && v.error.empty()) {
                        v.error = n.text;
                        v.link = n.link;
                        v.link_text = n.link_text;
                        v.object = v.instance = -1;
                        continue;
                    }
                    v.warnings.push_back(n.text);
                    v.warning_items.push_back({n.text, "", n.object, n.instance, n.link, n.link_text, n.error});
                }
            }
        } catch (const std::exception &e) {
            v.error = e.what();
        }
    }
    std::lock_guard<std::mutex> l(g_mutex);
    g_last = std::move(v);
    return g_last;
}

PlateValidation plate_validation_copy()
{
    std::lock_guard<std::mutex> l(g_mutex);
    return g_last;
}

// GLCanvas3D::update_sequential_clearance (an object dragged, by-object printing): each instance's 2D hull on the
// current plate, grown by the clearance, the dragged ones where the finger has them, as grey outlines with the height
// polygons; at rest the validation's clashing hulls, filled (Plater::priv::update_background_process). Nothing while a
// gizmo grabber is dragged, nor with a tool other than Move / Rotate / Scale open (_render_sequential_clearance).
void Viewport::sequential_clearance(const std::vector<RenderVolume> &vols, unsigned revision, const Transform3d &gizmo, std::vector<float> &fill,
                                    std::vector<float> &lines, std::vector<float> &heights, bool &filled)
{
    fill.clear();
    lines.clear();
    heights.clear();
    filled = false;
    const std::string tool = Gizmos::get().active();
    if (m_gizmo_drag || (Gizmos::get().any_open() && tool != "move" && tool != "rotate" && tool != "scale")) return;
    const PlateValidation v = plate_validation_copy();
    Polygons polygons;
    std::vector<std::pair<Polygon, float>> height_polygons;
    if (m_dragging) {
        if (!v.by_object) return;
        // the instances' hulls as committed, cached per scene revision (the hull of every model part's vertices)
        if (m_clear_rev != revision) {
            m_clear_rev = revision;
            m_clear_hulls.clear();
            std::map<std::pair<int, int>, Points> pts;
            std::map<std::pair<int, int>, double> top;
            for (const RenderVolume &r : vols) {
                if (!r.model_part || r.wipe_tower || !r.mesh) continue;
                Points &ps = pts[{r.obj, r.inst}];
                for (const Vec3f &q : r.mesh->its.vertices) {
                    const Vec3d w = r.matrix * q.cast<double>();
                    ps.emplace_back(scale_(w.x()), scale_(w.y()));
                }
                top[{r.obj, r.inst}] = std::max(top[{r.obj, r.inst}], r.bbox.max.z());
            }
            for (auto &[k, ps] : pts) m_clear_hulls[k] = {Geometry::convex_hull(ps), top[k]};
        }
        // the dragged instances moved as drawn (drawn_matrix relative to the committed matrix)
        std::map<std::pair<int, int>, Transform3d> moved;
        for (const RenderVolume &r : vols)
            if (r.selected && !r.wipe_tower && !moved.count({r.obj, r.inst})) moved[{r.obj, r.inst}] = drawn_matrix(r, revision, gizmo) * r.matrix.inverse();
        std::vector<GUI::SequentialClearanceInstance> insts;
        for (const auto &[k, hz] : m_clear_hulls) {
            Polygon hull = hz.first;
            double height = hz.second;
            if (auto it = moved.find(k); it != moved.end()) {
                for (Point &pt : hull.points) {
                    const Vec3d w = it->second * Vec3d(unscale<double>(pt.x()), unscale<double>(pt.y()), 0.);
                    pt = Point(scale_(w.x()), scale_(w.y()));
                }
                height += it->second.translation().z();
            }
            const Polygons grown = offset(hull, float(v.shrink), jtRound, scale_(0.1));
            const Polygon h = grown.empty() ? hull : grown.front();   // tmp may be empty due to clipper's bug
            const BoundingBox bb = h.bounding_box();
            if (!v.plate_box.overlap(bb)) continue;   // only the current plate's instances
            insts.push_back({height, bb, h, ObjectID()});
            polygons.push_back(h);
        }
        height_polygons = GUI::sequential_clearance_height_polygons(insts, v.printable_height, v.height_to_lid, v.height_to_rod);
    } else {
        if (v.error.empty() || (v.polygons.empty() && v.heights.empty())) return;
        polygons = v.polygons;
        height_polygons = v.heights;
        filled = true;
    }
    // SequentialPrintClearance::set_polygons: the fill (z 0.0125), the perimeter (z 0.025), the height polygons
    if (filled)
        for (const ExPolygon &ex : union_ex(polygons))
            for (const Vec3d &t : triangulate_expolygon_3d(ex)) fill.insert(fill.end(), {float(t.x()), float(t.y()), 0.0125f});
    for (const Polygon &pg : polygons)
        for (size_t i = 0; i < pg.points.size(); ++i) {
            const Point &a = pg.points[i], &b = pg.points[(i + 1) % pg.points.size()];
            lines.insert(lines.end(), {unscale<float>(a.x()), unscale<float>(a.y()), 0.025f, unscale<float>(b.x()), unscale<float>(b.y()), 0.025f});
        }
    for (const auto &[pg, h] : height_polygons)
        for (const Vec3d &t : triangulate_expolygon_3d(ExPolygon(pg))) heights.insert(heights.end(), {float(t.x()), float(t.y()), h});
}

} // namespace orca
