// View > Show all collision volumes (Plater::show_collision_volumes) and PartPlate's exclusion volume previews
// (PartPlate::update_exclusion_volume_preview_models): the collision volumes' prisms and the parts of objects inside a
// keep-out region, as world triangles for the renderer.
#include "Viewport.hpp"

#include "Core.hpp"
#include "Plater.hpp"
#include "libslic3r/AppConfig.hpp"
#include "libslic3r/ClipperUtils.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "libslic3r/Tesselate.hpp"

using namespace Slic3r;

namespace orca {

// init_exclusion_volume_prism_model: the walls and the top of one prism (no bottom: it stands on the floor preview)
static void add_prism(std::vector<float> &out, const Polygon &footprint, double z_min, double z_max)
{
    const float z0 = float(z_min), z1 = float(z_max);
    const Points &pts = footprint.points;
    for (size_t i = 0; i < pts.size(); ++i) {
        const Point &p0 = pts[i], &p1 = pts[(i + 1) % pts.size()];
        const float x0 = unscale<float>(p0.x()), y0 = unscale<float>(p0.y()), x1 = unscale<float>(p1.x()), y1 = unscale<float>(p1.y());
        out.insert(out.end(), {x0, y0, z0, x1, y1, z0, x1, y1, z1, x0, y0, z0, x1, y1, z1, x0, y0, z1});
    }
    for (const Vec2f &v : triangulate_expolygon_2f(ExPolygon(footprint), NORMALS_UP))
        out.insert(out.end(), {v.x(), v.y(), z1});
}

static bool meets(const Polygon &a, const Polygon &b) { return !intersection(Polygons{a}, Polygons{b}).empty(); }

void Viewport::collision_previews(std::vector<float> &prisms, std::vector<float> &hits)
{
    prisms.clear();
    hits.clear();
    Core &core = Core::get();
    if (!core.preset_bundle) return;
    const bool show_all = core.app_config->get_bool("show_collision_volumes");
    const std::vector<BedExcludeRegion> regions = get_bed_excluded_regions(core.full_config());
    if (regions.empty()) return;
    Plater &p = Plater::get();
    Model &model = p.model();
    for (size_t pi = 0; pi < p.plates.size(); ++pi) {
        // each plate's own copy of the regions, at its origin
        const Vec3d o = p.plate_origin(int(pi));
        std::vector<BedExcludeRegion> local = regions;
        for (BedExcludeRegion &r : local) {
            r.polygon.translate(Point(scale_(o.x()), scale_(o.y())));
            r.polygon.make_counter_clockwise();
        }
        struct Inst { ModelObject *mo; ModelInstance *mi; int inst; Polygon hull; };
        std::vector<Inst> insts;
        for (const auto &[oi, ii] : p.plates[pi].instances) {
            if (oi < 0 || oi >= int(model.objects.size())) continue;
            ModelObject *mo = model.objects[oi];
            if (ii < 0 || ii >= int(mo->instances.size()) || !mo->instances[ii]->printable) continue;
            insts.push_back({mo, mo->instances[ii], ii, mo->instances[ii]->convex_hull_2d()});
        }
        // max_broad_phase_intersecting_object_height: the automatic preview reaches the tallest object near a region
        double height = 0.;
        for (const Inst &in : insts)
            for (const BedExcludeRegion &r : local)
                if (meets(r.polygon, in.hull)) {
                    height = std::max(height, in.mo->instance_convex_hull_bounding_box(in.inst).max.z());
                    break;
                }
        if (show_all || height > EPSILON)
            for (const BedExcludeRegion &r : local) {
                if (!r.is_collision_volume()) continue;
                const double z_min = r.has_z_range ? r.z_min : 0.;
                const double z_max = show_all ? r.z_max : std::min(r.z_max, height);
                if (r.polygon.points.size() >= 3 && z_max > z_min + EPSILON) add_prism(prisms, r.polygon, z_min, z_max);
            }
        // the parts of objects inside a region (ModelInstance::intersects_bed_exclude_region's clipped mesh)
        for (const Inst &in : insts) {
            const BoundingBoxf3 box = in.mo->instance_convex_hull_bounding_box(in.inst);
            for (const BedExcludeRegion &r : local) {
                if (!meets(r.polygon, in.hull) || box.max.z() < r.z_min || box.min.z() > r.z_max) continue;
                indexed_triangle_set its;
                if (!in.mi->intersects_bed_exclude_region(r, &its)) continue;
                for (const auto &f : its.indices)
                    for (int k = 0; k < 3; ++k) {
                        const Vec3f &v = its.vertices[f[k]];
                        hits.insert(hits.end(), {v.x(), v.y(), v.z()});
                    }
            }
        }
    }
}

} // namespace orca
