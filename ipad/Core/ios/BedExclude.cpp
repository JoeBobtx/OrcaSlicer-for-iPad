// iOS (round 4): bed.exclude (Docs/contracts/commands.md): the printer's bed exclusions as upstream parses them
// (get_bed_excluded_regions_by_extruder: the legacy bed_exclude_area keep-outs and 2.5.0's collision volumes), in
// plate coordinates. The Metal renderer draws the same regions (MetalRenderer::Impl::update_bed).
#include "Core.hpp"
#include "libslic3r/PrintConfig.hpp"

namespace orca {
using namespace Slic3r;

static json polygon_json(const Polygon &poly)
{
    json pts = json::array();
    for (const Point &p : poly.points) pts.push_back({unscale<double>(p.x()), unscale<double>(p.y())});
    return pts;
}

static json bed_exclude(const json &)
{
    const DynamicPrintConfig &cfg = Core::get().full_config();
    const BedExcludeVolumeMode mode = active_bed_exclude_volume_mode(cfg);
    std::string mode_key;
    for (const auto &[k, v] : ConfigOptionEnum<BedExcludeVolumeMode>::get_enum_values())
        if (v == int(mode)) mode_key = k;
    json areas = json::array(), volumes = json::array();
    for (const BedExcludeRegion &r : get_bed_excluded_regions(cfg))
        if (!r.is_collision_volume()) areas.push_back(polygon_json(r.polygon));
    // collision volumes: shared ones once, otherwise per extruder (1 based)
    const auto by_extruder = get_bed_excluded_regions_by_extruder(cfg);
    for (size_t e = 0; e < by_extruder.size(); ++e) {
        if (mode == BedExcludeVolumeMode::Shared && e > 0) break;
        for (const BedExcludeRegion &r : by_extruder[e]) {
            if (!r.is_collision_volume()) continue;
            const BoundingBox bb = get_extents(r.polygon);
            json v = {{"polygon", polygon_json(r.polygon)},
                      {"min", {unscale<double>(bb.min.x()), unscale<double>(bb.min.y()), r.has_z_range ? r.z_min : 0.0}},
                      {"max", {unscale<double>(bb.max.x()), unscale<double>(bb.max.y()), r.z_max}}};
            if (mode != BedExcludeVolumeMode::Shared) v["extruder"] = int(e + 1);
            volumes.push_back(v);
        }
    }
    return {{"areas", areas}, {"volumes", volumes}, {"mode", mode_key}};
}

static Commands reg({{"bed.exclude", bed_exclude}});

} // namespace orca
