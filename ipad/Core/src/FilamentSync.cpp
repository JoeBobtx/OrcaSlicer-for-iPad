// The filament sync from the printer (matrix T69): the sidebar's "Synchronize filament list from AMS" button for printers
// whose agent reads the loaded filaments on request (Moonraker, Qidi, Snapmaker, CrealityPrint). The agents' reading and
// parsing is compiled from upstream (FilamentSync.inc*, AndroidCoreGenerated.cmake) on the stand-in classes below; the
// printer is asked on a worker thread, everything about presets happens on the engine thread. The dialog
// (SyncAmsInfoDialog) is the app's; what it shows and what its buttons do is here. Contract: Docs/contracts/filament-sync.md
#include <algorithm>
#include <array>
#include <atomic>
#include <cfloat>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <vector>
#include <boost/algorithm/string.hpp>
#include <boost/algorithm/string/case_conv.hpp>
#include <boost/algorithm/string/predicate.hpp>
#include <boost/algorithm/string/trim.hpp>
#include <boost/beast/core/detail/base64.hpp>
#include <boost/log/trivial.hpp>
#include <nlohmann/json.hpp>

#include "Core.hpp"
#include "Host.hpp"
#include "Plater.hpp"
#include "Thumbnails.hpp"
#include "libslic3r/AppConfig.hpp"
#include "libslic3r/FilamentMixer.hpp"
#include "libslic3r/Preset.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "libslic3r/miniz_extension.hpp"
#include "slic3r/GUI/GUI_App.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/Utils/CrealityCfs.hpp"
#include "slic3r/Utils/CrealityPrint.hpp"
#include "slic3r/Utils/Http.hpp"
#include "slic3r/Utils/MoonrakerFilamentSources.hpp"
#include "slic3r/Utils/PrintHost.hpp"

namespace Slic3r { namespace fsync {

// IPrinterAgent.hpp
enum class FilamentSyncMode { none = 0, subscription, pull };

// MoonrakerPrinterAgent without the printing, the websocket and the machine list: what reads the filaments
class FsMoonraker
{
public:
    struct MoonrakerDeviceInfo
    {
        std::string dev_id, dev_ip, api_key, base_url, model_id, model_name, dev_name, version, klippy_state;
        bool        use_ssl = false;
    } device_info;

    struct AmsTrayData
    {
        int                      slot_index   = 0;
        bool                     has_filament = false;
        std::string              tray_type;
        std::string              tray_color;
        std::vector<std::string> tray_colors;
        bool                     colors_gradient = false;
        std::string              tray_info_idx;
        int                      bed_temp    = 0;
        int                      nozzle_temp = 0;
    };

    // what build_ams_payload got: upstream feeds it to the machine object as a push message, here it is read directly
    int                        ams_count      = 0;
    int                        max_lane_index = -1;
    std::vector<AmsTrayData>   trays;
    std::optional<AmsTrayData> external_spool;

    virtual ~FsMoonraker() = default;
    virtual bool fetch_filament_info(std::string dev_id, FilamentSyncMode sync_mode = FilamentSyncMode::pull);
    virtual bool reachable() { return false; }   // another way than Moonraker to reach the printer

    static bool        is_numeric(const std::string &value);
    std::string        normalize_base_url(bool use_ssl, const std::string &host, const std::string &port);
    std::string        join_url(const std::string &base_url, const std::string &path) const;
    static std::string trim_and_upper(const std::string &input);
    static std::string map_filament_type_to_generic_id(const std::string &filament_type);
    static std::string safe_json_string(const nlohmann::json &obj, const char *key);
    static int         safe_json_int(const nlohmann::json &obj, const char *key);
    static std::string safe_array_string(const nlohmann::json &arr, int idx);
    static int         safe_array_int(const nlohmann::json &arr, int idx);
    static std::string normalize_color_value(const std::string &color);

    bool fetch_hh_filament_info(std::vector<AmsTrayData> &trays, int &max_lane_index);
    bool fetch_moonraker_filament_data(std::vector<AmsTrayData> &trays, int &max_lane_index);
    bool fetch_creality_cfs_data(std::vector<AmsTrayData> &trays, int &max_lane_index);

    bool get_json(const std::string &url, const std::string &api_key, const std::function<bool()> &cancelled, nlohmann::json &json,
                  std::string &error) const;
    bool fetch_device_info(const std::string &base_url, const std::string &api_key, MoonrakerDeviceInfo &info, std::string &error,
                           const std::function<bool()> &cancelled = {}) const;

protected:
    void build_ams_payload(int count, int max_lane, const std::vector<AmsTrayData> &list, const AmsTrayData *external = nullptr)
    {
        ams_count      = count;
        max_lane_index = max_lane;
        trays          = list;
        external_spool.reset();
        if (external) external_spool = *external;
    }
};

class FsQidi : public FsMoonraker
{
public:
    struct ExternalSpool
    {
        std::string              name;
        std::string              type;
        std::vector<std::string> colors;
    };
    struct QidiFilamentDict
    {
        std::map<int, std::string> colors;
        std::map<int, std::string> filaments;
    };
    bool fetch_filament_info(std::string dev_id, FilamentSyncMode sync_mode = FilamentSyncMode::pull) override;

    static bool        preset_matches_slot(const std::string &preset_name, const std::string &preset_type, const std::string &slot_name,
                                           const std::string &slot_type);
    static std::string find_filament_id(const PresetCollection &filaments, const std::string &filament_name, const std::string &raw_type,
                                        const std::string &type, const std::string &setting_id);
    static bool        parse_external_spool(const nlohmann::json &status, ExternalSpool &spool);
    bool               fetch_slot_info(const std::string &base_url, const std::string &api_key, const QidiFilamentDict &dict,
                                       const std::string &series_id, std::vector<AmsTrayData> &trays, std::optional<AmsTrayData> &external_spool,
                                       int &box_count, std::string &error);
    std::string        resolve_filament_id(const std::string &filament_name, const std::string &raw_type, const std::string &type,
                                           const std::string &setting_id) const;
    bool               fetch_filament_dict(const std::string &base_url, const std::string &api_key, QidiFilamentDict &dict, std::string &error) const;
    std::string        normalize_filament_type(const std::string &filament_type);
    std::string        infer_series_id(const std::string &model_id, const std::string &dev_name);
    std::string        normalize_model_key(std::string value);
    static void        parse_ini_section(const std::string &content, const std::string &section_name, std::map<int, std::string> &result);
    static void        parse_filament_sections(const std::string &content, std::map<int, std::string> &result);
    static std::string map_filament_type_to_setting_id(const std::string &filament_type);
};

class FsSnapmaker : public FsMoonraker
{
public:
    bool               fetch_filament_info(std::string dev_id, FilamentSyncMode sync_mode = FilamentSyncMode::pull) override;
    static std::string combine_filament_type(const std::string &type, const std::string &sub_type);
};

class FsCreality : public FsMoonraker
{
public:
    struct CFSSlot
    {
        int         box_id  = 0;
        int         slot_id = 0;
        std::string color_hex, filament_type, brand_name, vendor;
    };
    bool               fetch_filament_info(std::string dev_id, FilamentSyncMode sync_mode = FilamentSyncMode::pull) override;
    bool               reachable() override;
    static bool        parse_cfs_response(const std::string &response, std::vector<CFSSlot> &slots, int &box_count, std::string &error);
    static std::string normalize_filament_type(const std::string &filament_type);
    static std::string match_filament_preset(const PresetCollection &filaments, const std::string &vendor, const std::string &brand_name,
                                             const std::string &base_type);
};

// SnapmakerPrinterAgent.cpp's helper template
template<typename T> static T safe_at(const std::vector<T> &vec, int index, const T &fallback)
{
    return (index >= 0 && index < static_cast<int>(vec.size())) ? vec[index] : fallback;
}

// the agents read the presets on the worker thread: under the core's lock, taken only after the printer has answered
#define FS_CORE_LOCK std::lock_guard<std::recursive_mutex> core_lock(orca::Core::get().mutex);

} // namespace fsync: CrealityCfs.hpp's functions are Slic3r's
#include "slic3r/GUI/FilamentSync.inc.cfsfn"
namespace fsync {
using json = nlohmann::json;
#include "slic3r/GUI/FilamentSync.inc"
namespace {
#include "slic3r/GUI/FilamentSync.inc.qidifn"
}
#include "slic3r/GUI/FilamentSync.inc.qidi"
namespace {
#include "slic3r/GUI/FilamentSync.inc.snapfn"
}
#include "slic3r/GUI/FilamentSync.inc.snap"
namespace {
#include "slic3r/GUI/FilamentSync.inc.crefn"
}
#include "slic3r/GUI/FilamentSync.inc.cre"

bool FsMoonraker::get_json(const std::string &url, const std::string &api_key, const std::function<bool()> &cancelled, nlohmann::json &json,
                           std::string &error) const
{
    bool        ok = false;
    std::string body;
    auto        http = Http::get(url);
    if (!api_key.empty()) http.header("X-Api-Key", api_key);
    http.timeout_connect(5)
        .timeout_max(10)
        .on_complete([&](std::string text, unsigned status) {
            if (status == 200) {
                body = std::move(text);
                ok   = true;
            } else
                error = "HTTP error: " + std::to_string(status);
        })
        .on_error([&](std::string, std::string err, unsigned status) {
            error = err.empty() ? "Connection failed" : err;
            if (status > 0) error += " (HTTP " + std::to_string(status) + ")";
        })
        .on_progress([&](Http::Progress, bool &cancel) { cancel = cancelled && cancelled(); })
        .perform_sync();
    if (!ok) return false;
    json = nlohmann::json::parse(body, nullptr, false, true);
    if (json.is_discarded()) {
        error = "Invalid JSON response";
        return false;
    }
    return true;
}

bool FsMoonraker::fetch_device_info(const std::string &base_url, const std::string &api_key, MoonrakerDeviceInfo &info, std::string &error,
                                    const std::function<bool()> &cancelled) const
{
    nlohmann::json json;
    if (!get_json(join_url(base_url, "/server/info"), api_key, cancelled, json, error)) return false;
    if (!json.is_object()) {
        error = "Invalid JSON response";
        return false;
    }
    const nlohmann::json result = json.contains("result") && json["result"].is_object() ? json["result"] : json;
    info.dev_name = safe_json_string(result, "machine_name");
    if (info.dev_name.empty()) info.dev_name = safe_json_string(result, "hostname");
    info.version      = safe_json_string(result, "moonraker_version");
    info.klippy_state = safe_json_string(result, "klippy_state");
    return true;
}

bool FsMoonraker::fetch_filament_info(std::string, FilamentSyncMode)
{
    std::vector<AmsTrayData> list;
    int                      max_lane = 0;
    const auto source = select_moonraker_filament_data(
        list, max_lane, [this](auto &t, int &m) { return fetch_moonraker_filament_data(t, m); },
        [this](auto &t, int &m) { return fetch_hh_filament_info(t, m); }, [this](auto &t, int &m) { return fetch_creality_cfs_data(t, m); });
    if (source == MoonrakerFilamentSource::None) {
        build_ams_payload(0, 0, {});
        return false;
    }
    build_ams_payload((max_lane + 4) / 4, max_lane, list);
    return true;
}

bool FsQidi::fetch_filament_info(std::string, FilamentSyncMode)
{
    std::string         error, series_id;
    MoonrakerDeviceInfo info;
    if (fetch_device_info(device_info.base_url, device_info.api_key, info, error)) series_id = infer_series_id(info.model_id, info.dev_name);
    if (series_id.empty()) series_id = infer_series_id(device_info.model_id, device_info.model_name);
    QidiFilamentDict dict;
    if (!fetch_filament_dict(device_info.base_url, device_info.api_key, dict, error))
        BOOST_LOG_TRIVIAL(warning) << "filament sync: no Qidi filament list: " << error;
    std::vector<AmsTrayData>   list;
    std::optional<AmsTrayData> external;
    int                        boxes = 0;
    try {
        if (!fetch_slot_info(device_info.base_url, device_info.api_key, dict, series_id, list, external, boxes, error)) {
            BOOST_LOG_TRIVIAL(warning) << "filament sync: Qidi slots not read: " << error;
            return false;
        }
    } catch (const nlohmann::json::exception &e) {
        BOOST_LOG_TRIVIAL(warning) << "filament sync: Qidi slots not read: " << e.what();
        return false;
    }
    build_ams_payload(boxes, boxes * 4 - 1, list, external ? &*external : nullptr);
    return true;
}

bool FsCreality::reachable()
{
    return !device_info.dev_ip.empty() && make_creality_host("http://" + device_info.dev_ip, device_info.api_key)->read_printer_info().reachable;
}

}} // namespace Slic3r::fsync

namespace orca {

using namespace Slic3r;
using fsync::FsMoonraker;

// Filaments.cpp / Presets.cpp
json  presets_state();
void  presets_changed(bool invalidates_slice = true);
void  filaments_auto_flush(int idx);
void  filaments_refresh_mixed();
void  filaments_count_changed(size_t count);
void  filaments_merge(size_t from, size_t to);
void  filaments_colors_changed();
bool  filament_is_support(int idx);
float filament_color_distance(const std::array<int, 3> &a, const std::array<int, 3> &b);

static std::atomic<int>    g_run{0};         // the running read; a new one or a cancel makes the older ones void
static std::string         g_device;         // Sidebar's ams_list_device: which printer filament_ams_list is from
static std::string         g_machine_name;
static std::map<int, bool> g_badges;         // filament slot -> badge "colour only"

static Preset &printer_preset() { return Core::get().preset_bundle->printers.get_edited_preset(); }

static std::string printer_string(const char *key)
{
    const auto &cfg = printer_preset().config;
    return cfg.has(key) ? cfg.opt_string(key) : std::string();
}

// GUI_App::resolve_printer_agent_id
static std::string agent_id()
{
    std::string id = printer_string("printer_agent");
    if (id.empty()) id = Core::get().preset_bundle->is_bbl_vendor() ? "bbl" : "orca";
    return id;
}

std::string printer_agent_id() { return agent_id(); }

// MachineObject::dev_id_from_address
static std::string device_address(const std::string &host, const std::string &port)
{
    std::string result = host;
    if (boost::istarts_with(result, "http://")) result = result.substr(7);
    else if (boost::istarts_with(result, "https://")) result = result.substr(8);
    result = result.substr(0, result.find('/'));
    if (!port.empty()) result = result.substr(0, result.find(':')) + ":" + port;
    return result;
}

static std::unique_ptr<FsMoonraker> make_agent(const std::string &id)
{
    if (id == "moonraker") return std::make_unique<FsMoonraker>();
    if (id == "qidi") return std::make_unique<fsync::FsQidi>();
    if (id == "snapmaker") return std::make_unique<fsync::FsSnapmaker>();
    if (id == "crealityprint") return std::make_unique<fsync::FsCreality>();
    return nullptr;   // orca: nothing to read; bbl: needs Bambu's network plug-in
}

// the sidebar's sync button shows for a printer whose filaments can be read
bool filament_sync_available()
{
    const std::string id = printer_string("printer_agent");
    return id == "moonraker" || id == "qidi" || id == "snapmaker" || id == "crealityprint";
}

// the sidebar's badges, drawn by the app on the filament rows; a filament chosen by hand loses its badge
json filament_sync_badge(size_t slot)
{
    auto it = g_badges.find(int(slot));
    if (it == g_badges.end()) return nullptr;
    return it->second ? _u8L("Only filament color information has been synchronized from printer.") :
                        _u8L("Filament type and color information have been synchronized, but slot information is not included.");
}
void filament_sync_clear_badge(int slot)
{
    if (slot < 0) g_badges.clear();
    else g_badges.erase(slot);
}

void filament_sync_removed(int slot)
{
    std::map<int, bool> moved;
    for (auto &b : g_badges)
        if (b.first != slot) moved[b.first > slot ? b.first - 1 : b.first] = b.second;
    g_badges = std::move(moved);
}

// Tray colours as the machine object keeps them: RRGGBBAA
static std::string html(const std::string &rgba) { return "#" + (rgba.size() >= 6 ? rgba.substr(0, 6) : std::string("CECECE")); }

// MachineObject's trays (DevFilaSystem) -> Sidebar::build_filament_ams_list's entry
static DynamicPrintConfig tray_config(const FsMoonraker::AmsTrayData *tray, int ams_id, int slot_id, const std::string &name)
{
    PresetBundle &bundle   = *Core::get().preset_bundle;
    const bool    external = name == "Ext";
    std::string   id, type, color = "00000000";
    std::vector<std::string> cols;
    int  ctype  = 1;
    bool exists = tray && tray->has_filament;
    if (exists) {
        id   = tray->tray_info_idx;
        type = tray->tray_type;
        for (Preset &p : bundle.filaments)
            if (p.is_system && !id.empty() && p.filament_id == id) {
                std::string display;
                p.config.get_filament_type(display);
                if (!display.empty()) type = display;
                break;
            }
        if (id == "GFS00") type = "PLA-S";
        else if (id == "GFS01") type = "PA-S";
        color = FsMoonraker::normalize_color_value(tray->tray_color);
        if (tray->tray_colors.size() >= 2) {
            for (const std::string &c : tray->tray_colors) cols.push_back(FsMoonraker::normalize_color_value(c));
            if (tray->colors_gradient) ctype = 0;
        }
    }
    if (cols.empty()) cols = {color};
    for (std::string &c : cols) c = html(c);
    bool support = false;
    if (auto info = bundle.get_filament_by_filament_id(id)) support = info->is_support;
    DynamicPrintConfig cfg;
    cfg.set_key_value("filament_id", new ConfigOptionStrings{id});
    cfg.set_key_value("tag_uid", new ConfigOptionStrings{external && !exists ? "0" : "0000000000000000"});
    cfg.set_key_value("ams_id", new ConfigOptionStrings{std::to_string(ams_id)});
    cfg.set_key_value("slot_id", new ConfigOptionStrings{std::to_string(slot_id)});
    cfg.set_key_value("filament_type", new ConfigOptionStrings{type});
    cfg.set_key_value("tray_name", new ConfigOptionStrings{name});
    cfg.set_key_value("filament_colour", new ConfigOptionStrings{html(color)});
    cfg.set_key_value("filament_multi_colour", new ConfigOptionStrings(cols));
    cfg.set_key_value("filament_colour_type", new ConfigOptionStrings{std::to_string(ctype)});
    cfg.set_key_value("filament_exist", new ConfigOptionBools{exists});
    cfg.set_key_value("filament_slot_placeholder", new ConfigOptionBools{!exists && !external});
    cfg.set_key_value("filament_is_support", new ConfigOptionBools{support});
    return cfg;
}

// Sidebar::build_filament_ams_list for a printer with one extruder side: the units' slots in order, then the outside spool
static std::map<int, DynamicPrintConfig> build_list(const FsMoonraker &agent)
{
    std::map<int, DynamicPrintConfig> list;
    for (int ams = 0; ams < agent.ams_count; ++ams)
        for (int slot = 0; slot <= std::min(3, agent.max_lane_index - ams * 4); ++slot) {
            const FsMoonraker::AmsTrayData *found = nullptr;
            for (const auto &t : agent.trays)
                if (t.slot_index == ams * 4 + slot) { found = &t; break; }
            const std::string name = std::string(1, char('A' + ams)) + char('1' + slot);
            list.emplace(0x10000 + ams * 4 + slot, tray_config(found, ams, slot, name));
        }
    // VIRTUAL_TRAY_MAIN_ID
    list.emplace(0x10000 + 255 * 4, tray_config(agent.external_spool ? &*agent.external_spool : nullptr, 255, 0, "Ext"));
    return list;
}

static std::string first(const DynamicPrintConfig &c, const char *key) { return c.has(key) ? c.opt_string(key, 0u) : std::string(); }

struct MapItem
{
    int         index = 0;   // the project's filament, or the tray's position in filament_ams_list
    std::string type, filament_id, color;   // RRGGBBAA
};

// DevMappingUtil::ams_filament_mapping: for each filament the tray of its type with the nearest colour, each tray once
// while there are enough of them. Returns the tray's position, -1 for none.
static std::vector<int> auto_map(const std::vector<MapItem> &filaments, const std::vector<MapItem> &trays, bool only_external)
{
    const size_t n = filaments.size(), m = trays.size();
    auto rgb = [](const std::string &c) {
        std::array<int, 3> v{0, 0, 0};
        for (int i = 0; i < 3; ++i)
            if (c.size() >= size_t(i * 2 + 2)) v[i] = int(std::strtol(c.substr(i * 2, 2).c_str(), nullptr, 16));
        return v;
    };
    auto alpha = [](const std::string &c) { return c.size() >= 8 ? boost::to_upper_copy(c.substr(6, 2)) : std::string("FF"); };
    struct Cell { float dist = 999999.f; bool match = false; };
    std::vector<std::vector<Cell>> cells(n, std::vector<Cell>(m));
    for (size_t i = 0; i < n; ++i)
        for (size_t j = 0; j < m; ++j) {
            Cell &c = cells[i][j];
            if (filaments[i].type != trays[j].type) continue;
            c.match = true;
            if (alpha(filaments[i].color) == alpha(trays[j].color)) c.dist = filament_color_distance(rgb(filaments[i].color), rgb(trays[j].color));
        }
    std::vector<int>  result(n, -1);
    std::vector<bool> src(n, false), tar(m, false);
    for (size_t k = 0; k < n; ++k) {
        float min_val = FLT_MAX;
        int   ps = -1, pt = -1;
        auto  consider = [&](size_t i, size_t j) {
            const Cell &c = cells[i][j];
            if (!c.match) return;
            bool take = min_val > c.dist;
            if (!take && min_val == c.dist && ps >= 0)
                take = filaments[ps].filament_id != trays[pt].filament_id && filaments[i].filament_id == trays[j].filament_id;
            if (take) { min_val = c.dist; ps = int(i); pt = int(j); }
        };
        for (size_t i = 0; i < n; ++i) {
            if (src[i]) continue;
            for (size_t j = 0; j < m; ++j) {
                if (tar[j]) {
                    if (cells[i][j].match && cells[i][j].dist < 0.0001f) { min_val = cells[i][j].dist; ps = int(i); pt = int(j); }
                    continue;
                }
                consider(i, j);
            }
            if (ps < 0)
                for (size_t j = 0; j < m; ++j) consider(i, j);
        }
        if (ps < 0) break;
        result[ps] = pt;
        src[ps] = tar[pt] = true;
    }
    if (m == 1 && only_external)
        for (int &r : result) if (r < 0) r = 0;
    return result;
}

static bool project_empty()
{
    return Core::get().model.objects.empty();
}

// what SyncAmsInfoDialog shows: the printer's slots, the project's filaments (the mixed ones follow by themselves), the
// automatic mapping and the options
static std::vector<int> plates_with_objects()
{
    Plater       &p = Plater::get();
    std::set<int> plates;
    for (size_t oi = 0; oi < p.model().objects.size(); ++oi)
        for (size_t ii = 0; ii < p.model().objects[oi]->instances.size(); ++ii)
            if (int plate = p.plate_of(int(oi), int(ii)); plate >= 0) plates.insert(plate);
    return {plates.begin(), plates.end()};
}

static json dialog_state()
{
    Core         &core   = Core::get();
    PresetBundle &bundle = *core.preset_bundle;
    AppConfig    &app    = *core.app_config;
    json                 slots = json::array(), filaments = json::array();
    std::vector<MapItem> trays, items;
    std::vector<int>     tray_slot;
    int                  units = 0, pos = 0;
    for (auto &entry : bundle.filament_ams_list)
        if (first(entry.second, "tray_name") != "Ext") ++units;
    const bool ignore_ext = !app.get_bool("ams_sync_match_full_use_color_dist");
    for (auto &entry : bundle.filament_ams_list) {
        const DynamicPrintConfig &c = entry.second;
        const std::string name = first(c, "tray_name"), colour = first(c, "filament_colour");
        const bool exists = c.opt_bool("filament_exist", 0u);
        slots.push_back({{"name", name}, {"ams_id", first(c, "ams_id")}, {"slot_id", first(c, "slot_id")}, {"colour", colour},
                         {"colours", c.option<ConfigOptionStrings>("filament_multi_colour")->values}, {"type", first(c, "filament_type")},
                         {"filament_id", first(c, "filament_id")}, {"exists", exists}});
        if (name != "Ext" || units == 0 || !ignore_ext) {
            trays.push_back({pos, first(c, "filament_type"), first(c, "filament_id"), exists ? colour.substr(1) + "FF" : "00000000"});
            tray_slot.push_back(pos);
        }
        ++pos;
    }
    const auto *mixed   = bundle.project_config.option<ConfigOptionBools>("filament_is_mixed");
    const auto *colours = bundle.project_config.option<ConfigOptionStrings>("filament_colour");
    for (size_t i = 0; i < bundle.filament_presets.size(); ++i) {
        if (mixed && i < mixed->values.size() && mixed->values[i]) continue;
        Preset *p = bundle.filaments.find_preset(bundle.filament_presets[i]);
        if (!p) continue;
        std::string display, colour = colours && i < colours->values.size() ? colours->values[i] : "#CECECE";
        std::string type = p->config.get_filament_type(display);
        filaments.push_back({{"id", i}, {"name", p->label(false)}, {"type", type}, {"display_type", display}, {"colour", colour}});
        items.push_back({int(i), type, p->filament_id, colour.size() == 9 ? colour.substr(1) : colour.size() == 7 ? colour.substr(1) + "FF" : "CECECEFF"});
    }
    const std::vector<int> map = auto_map(items, trays, units == 0);
    for (size_t i = 0; i < map.size(); ++i) filaments[i]["slot"] = map[i] < 0 ? json(nullptr) : json(tray_slot[map[i]]);
    AMSComboInfo combo;
    bundle.get_ams_cobox_infos(combo);
    return {{"machine", g_machine_name},
            {"needed", !project_empty() || bundle.filaments.current_is_dirty()},
            {"slots", slots},
            {"filaments", filaments},
            {"overwrite", {{"colours", combo.ams_filament_colors}, {"names", combo.ams_names}}},
            {"color_only", app.get("sync_ams_filament_mode") == "1"},
            {"append", app.get_bool("enable_append_color_by_sync_ams")},
            {"merge", app.get_bool("enable_merge_color_by_sync_ams")},
            {"plates", plates_with_objects()}};
}

// FilamentBitmapUtils' recompute_mixed_slot_colors on "#RRGGBB" strings: the mixed slots follow their components
static void recompute_mixed(std::vector<std::string> &colours, const DynamicPrintConfig &cfg)
{
    const auto *mixed  = cfg.option<ConfigOptionBools>("filament_is_mixed");
    const auto *comps  = cfg.option<ConfigOptionStrings>("filament_mixed_components");
    const auto *ratios = cfg.option<ConfigOptionStrings>("filament_mixed_sublayer_ratios");
    const auto *grad   = cfg.option<ConfigOptionBools>("filament_mixed_gradient");
    if (!mixed || !comps) return;
    if (colours.size() < mixed->values.size()) colours.resize(mixed->values.size(), "#808080");
    for (size_t i = 0; i < mixed->values.size(); ++i) {
        if (!mixed->values[i]) continue;
        std::vector<unsigned int> ids = i < comps->values.size() ? parse_mixed_components(comps->values[i]) : std::vector<unsigned int>{};
        std::vector<int>          weights;
        if (grad && i < grad->values.size() && grad->values[i] && ids.size() >= 2) {
            ids     = {ids.front(), ids.back()};
            weights = {5000, 5000};
        } else
            for (double r : parse_mixed_ratios(ratios && i < ratios->values.size() ? ratios->values[i] : std::string(), ids.size()))
                weights.push_back(int(std::lround(r * 10000.0)));
        std::vector<std::string> hex;
        for (unsigned int id : ids)
            if (id > 0 && id <= colours.size()) hex.push_back(colours[id - 1].substr(0, 7));
        colours[i] = ids.empty() || hex.size() != ids.size() ? std::string("#808080") : blend_color_multi(hex, weights);
    }
}

static json png_url(const ThumbnailData &data)
{
    if (!data.is_valid()) return nullptr;
    size_t size = 0;
    void  *png  = tdefl_write_image_to_png_file_in_memory_ex(data.pixels.data(), data.width, data.height, 4, &size, MZ_DEFAULT_LEVEL, 1);
    if (!png) return nullptr;
    std::string out(boost::beast::detail::base64::encoded_size(size), '\0');
    out.resize(boost::beast::detail::base64::encode(out.data(), png, size));
    mz_free(png);
    return "data:image/png;base64," + out;
}

// SyncAmsInfoDialog's two thumbnails of a plate: "Original", and with the colours the synchronisation would give (the
// desktop recolours the pixels of the first; here the plate is drawn again in the new colours)
static json thumbnails(const json &a)
{
    const int plate = a.value("plate", -1);
    if (plate < 0 || plate >= int(Plater::get().plates.size())) throw CommandError("bad plate");
    const unsigned size  = unsigned(std::clamp(a.value("size", 256), 32, 1024));
    ThumbScene     scene = thumb_scene(plate);
    json           out   = {{"plate", plate}};
    if (a.value("before", true)) out["before"] = png_url(render_thumbnail(scene, size, size));
    const auto *now = Core::get().preset_bundle->project_config.option<ConfigOptionStrings>("filament_colour");
    std::vector<std::string> colours = now ? now->values : std::vector<std::string>();
    if (auto it = a.find("colours"); it != a.end() && it->is_array())
        for (size_t i = 0; i < it->size(); ++i) {
            if (!(*it)[i].is_string()) continue;   // null: the slot keeps its colour
            const std::string hex = (*it)[i].get<std::string>();
            ColorRGBA         c;
            if (!decode_color(hex, c)) throw CommandError("bad colour \"" + hex + "\"");
            if (i >= colours.size()) colours.resize(i + 1, "#808080");
            colours[i] = hex;
        }
    recompute_mixed(colours, Core::get().preset_bundle->project_config);
    for (ThumbScene::Item &item : scene.items)
        if (ColorRGBA c; item.extruder >= 1 && item.extruder <= int(colours.size()) && decode_color(colours[item.extruder - 1], c)) item.color = c;
    out["after"]   = png_url(render_thumbnail(scene, size, size));
    out["colours"] = colours;
    return out;
}

static json sync_state()
{
    const std::string id = agent_id();
    json badges = json::object();
    for (auto &b : g_badges) badges[std::to_string(b.first)] = filament_sync_badge(size_t(b.first));
    return {{"available", make_agent(id) != nullptr}, {"agent", id}, {"host_set", !printer_string("print_host").empty()}, {"badges", badges}};
}

static json warning(const char *status, const std::string &text)
{
    return {{"status", status}, {"title", _u8L("Sync printer information")}, {"text", text}};
}
static std::string with_name(std::string text, const std::string &name)
{
    boost::replace_all(text, "%s", name);
    return text;
}

// Sidebar::sync_ams_list up to its dialog, once the printer has answered (engine thread)
static json fetched(const FsMoonraker &agent, bool connected, bool found)
{
    PresetBundle     &bundle  = *Core::get().preset_bundle;
    const std::string printer = agent.device_info.model_name;
    if (!connected) {
        bundle.filament_ams_list.clear();
        return warning("not_connected", with_name(_u8L("OrcaSlicer can't connect to %s. Please check if the printer is powered on and connected to the network."), printer));
    }
    if (!found) {
        bundle.filament_ams_list.clear();
        return warning("no_filament_system", with_name(_u8L("%s is connected, but no filament system (AMS, CFS or other multi-material unit) was found on it, so there are no filaments to synchronize."), g_machine_name));
    }
    std::map<int, DynamicPrintConfig> list = build_list(agent);
    // Sidebar::load_ams_list
    for (auto &entry : list) {
        auto it = bundle.filament_ams_list.find(entry.first);
        if (g_device == agent.device_info.dev_id && it != bundle.filament_ams_list.end() && it->second.has("filament_changed") &&
            first(it->second, "filament_id") == first(entry.second, "filament_id"))
            entry.second.set_key_value("filament_changed", it->second.option("filament_changed")->clone());
    }
    bundle.filament_ams_list = list;
    g_device                 = agent.device_info.dev_id;
    const bool any = std::any_of(list.begin(), list.end(), [](auto &e) {
        return !first(e.second, "filament_type").empty() || e.second.opt_bool("filament_exist", 0u);
    });
    if (!any) return warning("no_filaments", _u8L("There are no filaments on the printer. Please load the filaments on the printer first."));
    return {{"status", "ready"}, {"dialog", dialog_state()}};
}

static json fetch(const json &)
{
    std::shared_ptr<FsMoonraker> agent = make_agent(agent_id());
    if (!agent) throw CommandError("this printer cannot report its filaments");
    PresetBundle &bundle = *Core::get().preset_bundle;
    auto         &info   = agent->device_info;
    // MachineObject::connect: the host without protocol, path and port; the port from the address, else from its own setting
    const std::string host = boost::trim_copy(printer_string("print_host"));
    if (!host.empty()) {
        std::string port;
        info.dev_id = device_address(host, printer_string("printhost_port"));
        info.dev_ip = Http::get_host_from_url("http://" + info.dev_id, &port);
        if (info.dev_ip.empty()) info.dev_ip = info.dev_id;
        info.use_ssl  = boost::istarts_with(host, "https://");
        info.api_key  = printer_string("printhost_apikey");
        info.base_url = agent->normalize_base_url(info.use_ssl, info.dev_ip, port);
    }
    info.model_name = printer_string("printer_model");
    info.model_id   = printer_preset().get_printer_type(&bundle);
    const int run   = ++g_run;
    std::thread([agent, run] {
        bool        connected = false, found = false;
        std::string error;
        auto       &info = agent->device_info;
        try {
            if (!info.base_url.empty()) {
                FsMoonraker::MoonrakerDeviceInfo answer;
                connected = agent->fetch_device_info(info.base_url, info.api_key, answer, error, [run] { return g_run != run; });
                if (!answer.dev_name.empty()) info.dev_name = answer.dev_name;
                if (!connected) connected = agent->reachable();
                if (connected && g_run == run) found = agent->fetch_filament_info(info.dev_id);
            }
        } catch (const std::exception &e) {
            BOOST_LOG_TRIVIAL(warning) << "filament sync: " << e.what();
        }
        Core::call_after([agent, run, connected, found] {
            if (g_run != run) return;   // cancelled, or asked again
            g_machine_name = agent->device_info.dev_name.empty() ? agent->device_info.model_name : agent->device_info.dev_name;
            json res;
            try {
                res = fetched(*agent, connected, found);
            } catch (const std::exception &e) {
                res = {{"status", "error"}, {"title", _u8L("Sync printer information")}, {"text", e.what()}};
            }
            Host::event("filament_sync", res);
        });
    }).detach();
    return {{"started", true}};
}

static void set_option(AppConfig &app, const json &a, const char *name, const char *key)
{
    if (a.contains(name)) app.set_bool(key, a[name].get<bool>());
}

// Sidebar::sync_ams_list from the dialog's answer on. mode "map": the slots in "map" ({"<filament>": slot position});
// "overwrite": the printer's list replaces the project's (direct_sync, also when no dialog was needed)
static json apply(const json &a)
{
    Core         &core   = Core::get();
    PresetBundle &bundle = *core.preset_bundle;
    AppConfig    &app    = *core.app_config;
    auto         &list   = bundle.filament_ams_list;
    if (list.empty()) throw CommandError("the printer's filaments have not been read");
    set_option(app, a, "append", "enable_append_color_by_sync_ams");
    set_option(app, a, "merge", "enable_merge_color_by_sync_ams");
    const bool        direct = str_arg(a, "mode") != "map";
    const std::string title  = _u8L("Sync filaments with AMS");
    std::map<int, AMSMapInfo> maps;
    if (!direct) {
        std::vector<const DynamicPrintConfig *> by_pos;
        for (auto &e : list) by_pos.push_back(&e.second);
        for (auto &m : a.at("map").items()) {
            if (m.value().is_null()) continue;
            const size_t pos = m.value().get<size_t>();
            if (pos >= by_pos.size()) throw CommandError("bad printer slot");
            maps[std::stoi(m.key())] = {first(*by_pos[pos], "ams_id"), first(*by_pos[pos], "slot_id")};
        }
    }
    if (bundle.filaments.current_is_dirty()) {
        json res = core.call("presets.select", {{"type", "filament"}, {"name", bundle.filament_presets[0]}});
        if (bundle.filaments.current_is_dirty()) return {{"cancelled", true}, {"messages", json::array()}};
    }
    std::vector<std::string> ids;
    for (auto &e : list) {
        e.second.set_key_value("filament_changed", new ConfigOptionBool{true});
        ids.push_back(first(e.second, "filament_id"));
    }
    auto colour_of = [&](size_t i) {
        const auto *c = bundle.project_config.option<ConfigOptionStrings>("filament_colour");
        return c && i < c->values.size() ? c->values[i] : std::string();
    };
    std::vector<std::string> color_before;
    std::vector<bool>        support_before;
    for (size_t i = 0; i < bundle.filament_presets.size(); ++i) {
        color_before.push_back(colour_of(i));
        support_before.push_back(filament_is_support(int(i)));
    }
    std::vector<std::pair<DynamicPrintConfig *, std::string>> unknowns;
    MergeFilamentInfo merge_info;
    const bool        color_only = app.get("sync_ams_filament_mode") == "1";
    const unsigned    n = bundle.sync_ams_list(unknowns, !direct, maps, app.get_bool("enable_append_color_by_sync_ams"), merge_info, color_only);
    std::string detail;
    for (auto &u : unknowns)
        detail += "\n- " + first(*u.first, "tray_name") + "(" + first(*u.first, "filament_type") + ") " + _u8L(u.second.c_str());
    json messages = json::array();
    if (n == 0) {
        messages.push_back({{"title", title}, {"text", _u8L("There are no compatible filaments, and sync is not performed.") + detail}});
        return {{"count", 0}, {"messages", messages}};
    }
    for (size_t i = 0; i < ids.size() && i < bundle.filament_presets.size(); ++i)
        if (ids[i] == UNKNOWN_FILAMENT_ID)
            if (const Preset *p = bundle.filaments.find_preset(bundle.filament_presets[i])) ids[i] = p->filament_id;
    app.set("ams_filament_ids", g_device, boost::algorithm::join(ids, ","));
    if (!unknowns.empty())
        messages.push_back({{"title", title},
                            {"text", _u8L("There are some unknown or incompatible filaments mapped to generic preset.\nPlease update Orca Slicer or restart Orca Slicer to check if there is an update to system presets.") + detail}});
    if (!color_only) filaments_count_changed(n);

    const std::string auto_flush = app.get("auto_calculate_flush");
    for (size_t i = 0; i < bundle.filament_presets.size(); ++i) {
        const bool added = i >= color_before.size();
        if (added || (colour_of(i) != color_before[i] && auto_flush != "disabled") ||
            (auto_flush == "all" && filament_is_support(int(i)) != support_before[i]))
            filaments_auto_flush(int(i));
    }
    if (!color_only) {
        bundle.install_slot_filaments(app);
        core.call("presets.select", {{"type", "filament"}, {"name", bundle.filament_presets[0]}});
        bundle.export_selections(app);
    } else
        filaments_colors_changed();

    // the badges: which rows now follow a slot of the printer
    g_badges.clear();
    if (direct) {
        int combo = 0;
        for (auto &e : list) {
            const bool placeholder = e.second.opt_bool("filament_slot_placeholder", 0u);
            if (first(e.second, "filament_id").empty() && !placeholder) continue;
            if (combo >= int(bundle.filament_presets.size())) break;
            if (!placeholder) g_badges[combo] = color_only;
            ++combo;
        }
    } else
        for (auto &m : maps)
            if (!m.second.ams_id.empty() && !m.second.slot_id.empty() && m.first < int(bundle.filament_presets.size())) g_badges[m.first] = color_only;

    if (!merge_info.is_empty() && app.get_bool("enable_merge_color_by_sync_ams")) {
        for (size_t i = 0; i < merge_info.merges.size(); ++i)
            for (size_t j = merge_info.merges[i].size(); j-- > 1;) {
                const int from = merge_info.merges[i][j], to = merge_info.merges[i][0];
                filaments_merge(size_t(from), size_t(to));
                merge_info.merges[i].erase(merge_info.merges[i].begin() + j);
                filament_sync_removed(from);
                for (auto &group : merge_info.merges)
                    for (int &v : group)
                        if (v > from) --v;
            }
    }
    filaments_refresh_mixed();
    core.invalidate_full_config();
    presets_changed();
    ++Plater::get().revision;
    return {{"count", n}, {"messages", messages}, {"presets", presets_state()}, {"project", Plater::get().state()}};
}

static Commands reg({
    {"filament_sync.state", [](const json &) { return sync_state(); }},
    // reads the printer in the background; the answer is the event "filament_sync"
    {"filament_sync.fetch", fetch},
    {"filament_sync.cancel", [](const json &) { ++g_run; return json{{"cancelled", true}}; }},
    {"filament_sync.dialog", [](const json &) { return dialog_state(); }},
    {"filament_sync.thumbnails", thumbnails},
    {"filament_sync.apply", apply},
});

} // namespace orca
