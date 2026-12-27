// T71: filament grouping for two-nozzle printers. The desktop's mode list at the Slice button (FilamentGroupPopup), its
// "Filament grouping" dialog (FilamentMapDialog / FilamentMapPanel) and PartPlate's map settings, without the wx windows:
// the core keeps the maps and the rules, the app draws the list and the dialog.
#include <algorithm>
#include <map>

#include <boost/format.hpp>

#include "Core.hpp"
#include "FilamentMap.hpp"
#include "I18n.hpp"
#include "Plater.hpp"
#include "PrimeTower.hpp"
#include "libslic3r/BuildVolume.hpp"
#include "libslic3r/FilamentMixer.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/Print.hpp"
#include "slic3r/GUI/I18N.hpp"

using namespace Slic3r;

namespace orca {
// the grouping is offered for Bambu's printers with two nozzles (FilamentGroupPopup, try_pop_up_before_slice)
bool grouping_available()
{
    if (!Core::get().preset_bundle || Core::get().preset_bundle->printers.get_edited_preset().printer_technology() != ptFFF) return false;
    const auto *nozzles = Core::get().preset_bundle->printers.get_edited_preset().config.option<ConfigOptionFloats>("nozzle_diameter");
    return nozzles && nozzles->values.size() == 2 && Core::get().preset_bundle->is_bbl_vendor();
}

namespace {

PresetBundle &bundle() { return *Core::get().preset_bundle; }

NozzleVolumeType nozzle_flow(int extruder)
{
    const auto *o = bundle().project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type");
    return o && extruder < int(o->values.size()) ? NozzleVolumeType(o->values[size_t(extruder)]) : nvtStandard;
}

const char *mode_name(FilamentMapMode m)
{
    switch (m) {
    case fmmAutoForFlush: return "flush";
    case fmmAutoForMatch: return "match";
    case fmmManual:       return "manual";
    case fmmNozzleManual: return "nozzle_manual";
    default:              return "default";
    }
}

FilamentMapMode mode_from(const std::string &s)
{
    if (s == "flush") return fmmAutoForFlush;
    if (s == "manual") return fmmManual;
    if (s == "default") return fmmDefault;
    // "match" groups by the filaments loaded in the printer, which only Bambu's network plug-in reads
    throw CommandError("not a filament grouping mode: " + s);
}

std::vector<int> int_option(const DynamicPrintConfig &cfg, const char *key)
{
    const auto *o = cfg.option<ConfigOptionInts>(key);
    return o ? o->values : std::vector<int>();
}

// PartPlate::set_filament_map_mode; true when the plate's effective mode changed
bool set_mode(Plate &pl, FilamentMapMode mode)
{
    const auto *project = bundle().project_config.option<ConfigOptionEnum<FilamentMapMode>>("filament_map_mode");
    const FilamentMapMode global = project ? project->value : fmmAutoForFlush;
    const auto *own = pl.config.option<ConfigOptionEnum<FilamentMapMode>>("filament_map_mode");
    const FilamentMapMode was = own && own->value != fmmDefault ? own->value : global;
    const FilamentMapMode now = mode == fmmDefault ? global : mode;
    if (was != now) pl.config.erase("filament_map");
    if (mode == fmmDefault) pl.config.erase("filament_map_mode");
    else pl.config.set_key_value("filament_map_mode", new ConfigOptionEnum<FilamentMapMode>(mode));
    return was != now;
}

// the filaments a plate's grouping is about: slicing all plates lists every physical filament, one plate those it uses
std::vector<int> grouped_filaments(int plate, bool all)
{
    std::vector<int> ids;
    if (all) {
        for (size_t i = 0; i < bundle().filament_presets.size(); ++i)
            if (!bundle().is_mixed_filament(i)) ids.push_back(int(i) + 1);
        return ids;
    }
    ids = PlateTower(plate).get_extruders(true, Core::get().full_config(), bundle().project_config);
    std::sort(ids.begin(), ids.end());
    ids.erase(std::unique(ids.begin(), ids.end()), ids.end());
    return ids;
}

// FilamentMapManualPanel::GetFilamentMaps / GetFilamentVolumeMaps: what the dialog's columns mean
struct Groups { std::vector<int> map, volume; };

Groups maps_from(const json &a, int plate)
{
    const size_t n = bundle().filament_presets.size();
    Groups g{plate_filament_maps(plate), std::vector<int>(n, int(nvtStandard))};
    auto ids = [&](const char *key) {
        std::vector<int> out;
        if (!a.contains(key)) return out;
        for (const json &v : a.at(key)) {
            const int id = v.get<int>();
            if (id < 1 || id > int(n)) throw CommandError("no such filament: " + std::to_string(id));
            out.push_back(id);
        }
        return out;
    };
    const bool split = nozzle_flow(1) == nvtHybrid;
    for (int id : ids("left")) {
        g.map[size_t(id - 1)] = 1;
        g.volume[size_t(id - 1)] = int(nozzle_flow(0) == nvtHybrid ? nvtStandard : nozzle_flow(0));
    }
    for (int id : ids("right")) {
        g.map[size_t(id - 1)] = 2;
        g.volume[size_t(id - 1)] = int(split ? nvtStandard : nozzle_flow(1));
    }
    for (int id : ids("right_high_flow")) {
        g.map[size_t(id - 1)] = 2;
        g.volume[size_t(id - 1)] = int(split ? nvtHighFlow : nozzle_flow(1));
    }
    return g;
}

// FilamentMapPanel::UpdateNozzleCountDisplay / the validation of its timer: only printers with several physical nozzles
// per extruder can lack the nozzle a filament is grouped to
std::string count_error(const std::vector<int> &filaments, const Groups &g)
{
    if (!nozzle_count_multi()) return {};
    for (int eid = 0; eid < 2; ++eid) {
        auto used = [&](NozzleVolumeType t) {
            return std::any_of(filaments.begin(), filaments.end(), [&](int id) {
                return g.map[size_t(id - 1)] == eid + 1 && g.volume[size_t(id - 1)] == int(t); });
        };
        if (std::none_of(filaments.begin(), filaments.end(), [&](int id) { return g.map[size_t(id - 1)] == eid + 1; })) continue;
        const NozzleVolumeType flow = nozzle_flow(eid);
        bool standard = false, high = false;   // the nozzle that is missing
        if (flow == nvtHybrid) {
            standard = used(nvtStandard) && nozzle_count_of(eid, nvtStandard) == 0;
            high = !standard && used(nvtHighFlow) && nozzle_count_of(eid, nvtHighFlow) == 0;
        } else if (nozzle_count_of(eid, flow) == 0)
            (flow == nvtStandard ? standard : high) = true;
        if (!standard && !high) continue;
        if (eid == 0)
            return standard ? _u8L("Error: Left extruder has no available Standard nozzle, current group result is invalid.")
                            : _u8L("Error: Left extruder has no available High Flow nozzle, current group result is invalid.");
        return standard ? _u8L("Error: Right extruder has no available Standard nozzle, current group result is invalid.")
                        : _u8L("Error: Right extruder has no available High Flow nozzle, current group result is invalid.");
    }
    return {};
}

int plate_arg(const json &a)
{
    Plater &p = Plater::get();
    const int plate = a.value("plate", p.current_plate);
    if (plate < 0 || plate >= int(p.plates.size())) throw CommandError("no such plate");
    return plate;
}

json state(const json &a)
{
    if (!grouping_available()) return {{"available", false}};
    const int  plate = plate_arg(a);
    const bool all   = a.value("all", false);
    PlateTower pt(plate);
    const std::vector<int> ids = grouped_filaments(plate, all);
    const DynamicPrintConfig &full = Core::get().full_config();

    // the dialog's draft (the app moves a filament and asks again), else the plate's maps
    const bool draft = a.contains("left") || a.contains("right") || a.contains("right_high_flow");
    Groups g;
    if (draft) g = maps_from(a, plate);
    else {
        g.map = plate_filament_maps(plate);
        g.volume = int_option(Plater::get().plates[size_t(plate)].config, "filament_volume_map");
        g.volume.resize(g.map.size(), int(nvtStandard));
    }
    const bool split = nozzle_flow(1) == nvtHybrid, multi = nozzle_count_multi();
    const auto *types  = full.option<ConfigOptionStrings>("filament_type");
    const auto *colors = bundle().project_config.option<ConfigOptionStrings>("filament_colour");
    json filaments = json::array();
    for (int id : ids) {
        const size_t i = size_t(id - 1);
        if (i >= g.map.size()) continue;
        const bool left = g.map[i] == 1;
        filaments.push_back({{"id", id}, {"type", types && i < types->values.size() ? types->values[i] : ""},
                             {"color", colors && i < colors->values.size() ? colors->values[i] : ""},
                             {"nozzle", left ? "left" : split && g.volume[i] == int(nvtHighFlow) ? "right_high_flow" : "right"}});
    }
    std::string left_title = _u8L("Left Nozzle"), right_title = _u8L("Right Nozzle");
    if (multi) {
        left_title += "(" + std::to_string(nozzle_count_all(0)) + ")";
        if (split) {
            std::string f = _u8L("(Std: %d, HF: %d)");
            try { f = (boost::format(f) % nozzle_count_of(1, nvtStandard) % nozzle_count_of(1, nvtHighFlow)).str(); } catch (const boost::io::format_error &) {}
            right_title += f;
        } else
            right_title += "(" + std::to_string(nozzle_count_all(1)) + ")";
    }
    const std::string sync = _u8L("(Sync with printer)");
    json modes = json::array({
        {{"id", "flush"}, {"name", _u8L("Filament-Saving Mode")}, {"enabled", true}, {"note", ""},
         {"text", _u8L("Generates filament grouping for the left and right nozzles based on the most filament-saving principles to minimize waste.")}},
        // Convenience Mode reads the filaments loaded in the printer; without that connection the desktop greys it out
        {{"id", "match"}, {"name", _u8L("Convenience Mode")}, {"enabled", false}, {"note", sync},
         {"text", _u8L("Generates filament grouping for the left and right nozzles based on the printer's actual filament status, reducing the need for manual filament adjustment.")}},
        {{"id", "manual"}, {"name", _u8L("Custom Mode")}, {"enabled", true}, {"note", ""},
         {"text", _u8L("Manually assign filament to the left or right nozzle")}}});
    const std::string error = count_error(ids, g);
    const auto *own = Plater::get().plates[size_t(plate)].config.option<ConfigOptionEnum<FilamentMapMode>>("filament_map_mode");
    return {{"available", true}, {"plate", plate}, {"all", all},
            {"mode", mode_name(pt.get_real_filament_map_mode(bundle().project_config))},
            {"plate_mode", mode_name(own ? own->value : fmmDefault)}, {"modes", modes}, {"filaments", filaments},
            {"left_title", left_title}, {"right_title", right_title}, {"split", split}, {"multi_nozzle", multi},
            {"error", error}};
}

json set(const json &a)
{
    if (!grouping_available()) throw CommandError("this printer has no filament grouping");
    const int  plate = plate_arg(a);
    const bool all   = a.value("all", false);
    const FilamentMapMode mode = mode_from(str_arg(a, "mode"));
    Plater &p = Plater::get();
    const bool grouped = mode == fmmManual && (a.contains("left") || a.contains("right") || a.contains("right_high_flow"));
    Groups g;
    if (grouped) {
        g = maps_from(a, plate);
        if (const std::string err = count_error(grouped_filaments(plate, all), g); !err.empty()) throw CommandError(err);
    }
    json changed = json::array();
    for (int i = all ? 0 : plate; i < (all ? int(p.plates.size()) : plate + 1); ++i) {
        Plate &pl = p.plates[size_t(i)];
        // what the dialog's callers compare (need_invalidate): the mode, the map and the flow types
        const std::vector<int> map = plate_filament_maps(i), volume = int_option(pl.config, "filament_volume_map");
        bool diff = set_mode(pl, mode);
        if (grouped) {
            pl.config.set_key_value("filament_map", new ConfigOptionInts(g.map));
            pl.config.set_key_value("filament_volume_map", new ConfigOptionInts(g.volume));
            diff |= map != g.map || volume != g.volume;
        }
        if (diff) changed.push_back(i);
    }
    if (!changed.empty()) {
        // other plates keep their results: only the plates named above are sliced again
        p.keep_slices_once.assign(p.plates.size(), true);
        for (const json &i : changed) p.keep_slices_once[size_t(i.get<int>())] = false;
        p.changed(false);
    }
    json out = state({{"plate", plate}, {"all", all}});
    out["changed"] = changed;
    return out;
}

} // namespace

std::vector<int> plate_filament_maps(int plate)
{
    Plater &p = Plater::get();
    std::vector<int> maps;
    if (plate >= 0 && plate < int(p.plates.size())) maps = int_option(p.plates[size_t(plate)].config, "filament_map");
    if (maps.empty()) maps = int_option(bundle().project_config, "filament_map");
    maps.resize(bundle().filament_presets.size(), 1);
    return maps;
}

void blank_printer_serial(DynamicPrintConfig &config)
{
    if (auto *serial = config.option<ConfigOptionString>("flashforge_serial_number")) serial->value.clear();
}

DynamicPrintConfig plate_full_config(int plate)
{
    PresetBundle &b = bundle();
    const DynamicPrintConfig &own = Plater::get().plates.at(size_t(plate)).config;
    DynamicPrintConfig config;
    if (b.get_printer_extruder_count() > 1) {
        std::vector<int> maps = plate_filament_maps(plate), volumes = int_option(own, "filament_volume_map");
        if (volumes.empty()) volumes = b.get_default_nozzle_volume_types_for_filaments(maps);
        volumes.resize(maps.size(), int(nvtStandard));
        config = b.full_config(false, maps, volumes);
    } else
        config = b.full_config(false);
    config.apply(own);
    blank_printer_serial(config);
    return config;
}

void keep_sliced_filament_maps(int plate, const Print &print)
{
    PresetBundle &b = bundle();
    if (b.get_printer_extruder_count() <= 1) return;
    Plate &pl = Plater::get().plates.at(size_t(plate));
    const FilamentMapMode mode = PlateTower(plate).get_real_filament_map_mode(b.project_config);
    if (mode < fmmManual) {
        pl.config.set_key_value("filament_map", new ConfigOptionInts(print.get_filament_maps()));
        pl.config.set_key_value("filament_volume_map", new ConfigOptionInts(print.get_filament_volume_maps()));
    }
    if (mode != fmmNozzleManual)
        pl.config.set_key_value("filament_nozzle_map", new ConfigOptionInts(print.get_filament_nozzle_maps()));
}

NozzleReach nozzle_reach(int plate)
{
    NozzleReach out;
    Plater &p = Plater::get();
    PresetBundle &b = bundle();
    const DynamicPrintConfig &printer = b.printers.get_edited_preset().config;
    const auto *areas_opt = printer.option<ConfigOptionPointsGroups>("extruder_printable_area");
    const auto *heights_opt = printer.option<ConfigOptionFloatsNullable>("extruder_printable_height");
    if (!areas_opt || areas_opt->values.size() < 2 || !heights_opt) return out;
    const Vec3d origin = p.plate_origin(plate);
    Pointfs shape = p.bed_shape();
    for (Vec2d &v : shape) v += Vec2d(origin.x(), origin.y());
    std::vector<Pointfs> areas = areas_opt->values;
    for (Pointfs &area : areas) {
        if (area.size() < 3) return out;
        for (Vec2d &v : area) v += Vec2d(origin.x(), origin.y());
    }
    const BuildVolume volume(shape, p.printable_height(), areas, heights_opt->values);
    const int extruders = volume.get_extruder_area_count();
    if (extruders < 2) return out;

    Model &model = p.model();
    std::vector<std::set<int>> unprintable((size_t(extruders)));
    std::map<int, std::map<int, std::set<int>>> per_object;   // object -> 1-based extruder -> filaments it cannot print there
    for (const auto &[oi, ii] : p.plates.at(size_t(plate)).instances) {
        const ModelObject *mo = model.objects.at(size_t(oi));
        const ModelInstance *mi = mo->instances.at(size_t(ii));
        if (!mo->printable || !mi->printable) continue;
        for (const ModelVolume *mv : mo->volumes) {
            if (!mv->is_model_part() || mv->mesh().empty()) continue;
            const Transform3d matrix = mi->get_matrix() * mv->get_matrix();
            std::vector<bool> inside;
            BuildVolume::ObjectState st;
            if (volume.type() == BuildVolume_Type::Rectangle) {
                const BoundingBoxf3 bb = mv->get_convex_hull().transformed_bounding_box(matrix);
                st = volume.volume_state_bbox(bb);
                if (st == BuildVolume::ObjectState::Inside) st = volume.check_volume_bbox_state_with_extruder_areas(bb, inside);
            } else {
                st = volume.object_state(mv->mesh().its, matrix.cast<float>(), mi->get_offset(Z) < 0);
                if (st == BuildVolume::ObjectState::Inside) st = volume.check_object_state_with_extruder_areas(mv->mesh().its, matrix.cast<float>(), inside);
            }
            if (st != BuildVolume::ObjectState::Limited) continue;
            const std::vector<int> filaments = expand_mixed_filament_ids(mv->get_extruders(), b.project_config);
            for (int e = 0; e < extruders && e < int(inside.size()); ++e)
                if (!inside[size_t(e)]) {
                    unprintable[size_t(e)].insert(filaments.begin(), filaments.end());
                    per_object[oi][e + 1].insert(filaments.begin(), filaments.end());
                }
        }
    }
    if (per_object.empty()) return out;

    // which of them are assigned to a nozzle that cannot reach them
    PlateTower pt(plate);
    FilamentMapMode mode = pt.get_real_filament_map_mode(b.project_config);
    std::vector<int> maps = plate_filament_maps(plate);
    if (!b.is_bbl_vendor() && mode < fmmManual) {   // only Bambu's printers are grouped by the engine
        maps = pt.get_effective_exclusion_filament_maps(b.project_config, b.filament_presets.size(), size_t(extruders));
        mode = fmmManual;
    }
    std::vector<int> left, right;
    if (mode < fmmManual) {
        out.filaments = unprintable[0];
        for (int e = 1; e < extruders; ++e)
            for (auto it = out.filaments.begin(); it != out.filaments.end();)
                it = unprintable[size_t(e)].count(*it) ? std::next(it) : out.filaments.erase(it);
        for (const auto &[oi, by_extruder] : per_object)
            if (std::any_of(by_extruder.begin(), by_extruder.end(), [&](const auto &kv) {
                    return std::any_of(kv.second.begin(), kv.second.end(), [&](int f) { return out.filaments.count(f) > 0; }); })) {
                left.push_back(oi);
                right.push_back(oi);
            }
    } else
        for (const auto &[oi, by_extruder] : per_object)
            for (const auto &[eid, filaments] : by_extruder) {
                bool hit = false;
                for (int f : filaments)
                    if (f >= 1 && f <= int(maps.size()) && maps[size_t(f - 1)] == eid) { out.filaments.insert(f); hit = true; }
                if (hit && eid == 1) left.push_back(oi);
                if (hit && eid == 2) right.push_back(oi);
            }
    if (out.filaments.empty()) return out;

    // construct_extruder_unprintable_error
    auto text = [&](const std::vector<int> &objects, int e) -> std::string {
        if (objects.empty()) return {};
        const std::string nozzle = e == 0 ? _u8L("left nozzle") : _u8L("right nozzle");
        std::string s;
        if (objects.size() > 1)
            s = (boost::format(_u8L("The position or size of some models exceeds the %s's printable range.")) % nozzle).str();
        else
            s = (boost::format(_u8L("The position or size of the model %s exceeds the %s's printable range.")) %
                 model.objects.at(size_t(objects.front()))->name % nozzle).str();
        s += _u8L(" Please check and adjust the part's position or size to fit the printable range:\n");
        const Pointfs &area = areas_opt->values[size_t(e)];
        const double top = e < int(heights_opt->values.size()) ? heights_opt->values[size_t(e)] : 0.;
        s += (boost::format(e == 0 ? _u8L("Left nozzle: X:%1%-%2%, Y:%3%-%4%, Z:%5%-%6%\n") : _u8L("Right nozzle: X:%1%-%2%, Y:%3%-%4%, Z:%5%-%6%")) %
              area[0].x() % area[2].x() % area[0].y() % area[2].y() % 0 % top).str();
        while (!s.empty() && s.back() == '\n') s.pop_back();
        return s;
    };
    out.left = text(left, 0);
    out.right = text(right, 1);
    if (left.empty() && right.empty())
        out.left = _u8L("The position or size of some models exceeds the assigned extruder's printable range. Please check and adjust the part's position or size to fit the printable range.");
    out.objects = left;
    for (int oi : right) if (std::find(out.objects.begin(), out.objects.end(), oi) == out.objects.end()) out.objects.push_back(oi);
    out.can_regroup = grouping_available();
    return out;
}

static Commands reg({
    {"filament_map.state", [](const json &a) -> json { return state(a); }},
    {"filament_map.set", [](const json &a) -> json { return set(a); }},
});

} // namespace orca
