// T19 (prepare.sidebar.nozzle): the multi-nozzle count of 2.5.1 (Widgets/MultiNozzleSync.cpp, TabPrinter::update,
// Sidebar::set_extruder_nozzle_count / enable_nozzle_count_edit). A multi-nozzle printer (any extruder_max_nozzle_count
// entry > 1 and not nil: the Bambu Lab H2C) keeps per extruder how many physical nozzles of each flow type it carries in
// the edited printer's `extruder_nozzle_stats` (one encoded map per extruder; session only, saved presets never carry it).
// The card titles show the count with an edit icon that opens ManualNozzleCountDialog ("Set nozzle count").
// MultiNozzleSync.cpp itself needs wx widgets and the device's nozzle rack, so its config helpers are ported here; the
// dialog's combo boxes are state the app's sheet shows. 2.5.1's s_nozzle_stats_from_machine (counts synced from the
// printer's rack by MultiNozzleSyncDialog) is always false: the core has no nozzle-rack sync.
#include <algorithm>
#include <map>
#include <optional>
#include <set>
#include <vector>

#include <boost/format.hpp>

#include "Core.hpp"
#include "FilamentMap.hpp"
#include "I18n.hpp"
#include "Settings.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "slic3r/GUI/I18N.hpp"

using namespace Slic3r;

namespace orca {
namespace {

PresetBundle &bundle() { return *Core::get().preset_bundle; }

// the multi-nozzle gate of TabPrinter::update / updateNozzleCountDisplay / manuallySetNozzleCount: a nullable-int nil is
// INT_MAX (> 1) and must not pass
bool multi_nozzle(const ConfigOptionIntsNullable *max_nozzle_count)
{
    return max_nozzle_count && std::any_of(max_nozzle_count->values.begin(), max_nozzle_count->values.end(),
                                           [](int v) { return v > 1 && v != ConfigOptionIntsNullable::nil_value(); });
}

bool edited_multi_nozzle()
{
    return multi_nozzle(bundle().printers.get_edited_preset().config.option<ConfigOptionIntsNullable>("extruder_max_nozzle_count"));
}

std::vector<std::map<NozzleVolumeType, int>> nozzle_stats()
{
    const auto *opt = bundle().printers.get_edited_preset().config.option<ConfigOptionStrings>("extruder_nozzle_stats");
    return opt ? get_extruder_nozzle_stats(opt->values) : std::vector<std::map<NozzleVolumeType, int>>();
}

// getExtruderNozzleCount
int nozzle_count(int extruder_id, NozzleVolumeType volume_type)
{
    const auto stats = nozzle_stats();
    if (extruder_id < 0 || extruder_id >= int(stats.size())) return 0;
    const auto it = stats[size_t(extruder_id)].find(volume_type);
    return it == stats[size_t(extruder_id)].end() ? 0 : it->second;
}

// getExtruderNozzleCountTotal
int nozzle_count_total(int extruder_id)
{
    const auto stats = nozzle_stats();
    if (extruder_id < 0 || extruder_id >= int(stats.size())) return 0;
    int sum = 0;
    for (const auto &kv : stats[size_t(extruder_id)]) sum += kv.second;
    return sum;
}

// setExtruderNozzleCount: Hybrid is a mix marker, never a stats key
void set_nozzle_count(int extruder_id, NozzleVolumeType volume_type, int count, bool clear_all)
{
    if (volume_type == nvtHybrid) return;
    PresetBundle &b   = bundle();
    auto         *opt = b.printers.get_edited_preset().config.option<ConfigOptionStrings>("extruder_nozzle_stats", true);
    if (!opt) return;
    const int extruder_count = b.get_printer_extruder_count();
    auto      stats          = get_extruder_nozzle_stats(opt->values);
    if (int(stats.size()) < extruder_count) stats.resize(size_t(extruder_count));
    if (extruder_id < 0 || extruder_id >= int(stats.size())) return;
    if (clear_all) stats[size_t(extruder_id)].clear();
    stats[size_t(extruder_id)][volume_type] = count;
    opt->values = save_extruder_nozzle_stats_to_string(stats);
    Core::get().invalidate_full_config();
}

// seedExtruderNozzleStats: each extruder gets extruder_max_nozzle_count nozzles (1 when nil) of its selected flow type;
// a fresh seed has no per-type breakdown, so a Hybrid extruder starts as all Standard
void seed_nozzle_stats()
{
    PresetBundle &b                = bundle();
    const auto   *max_nozzle_count = b.printers.get_edited_preset().config.option<ConfigOptionIntsNullable>("extruder_max_nozzle_count");
    const auto   *volume_types     = b.project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type");
    const int     extruder_count   = b.get_printer_extruder_count();
    for (int eid = 0; eid < extruder_count; ++eid) {
        NozzleVolumeType type = nvtStandard;
        if (volume_types && eid < int(volume_types->values.size())) type = NozzleVolumeType(volume_types->values[size_t(eid)]);
        if (type == nvtHybrid) type = nvtStandard;
        int count = 1;
        if (max_nozzle_count && eid < int(max_nozzle_count->values.size()) &&
            max_nozzle_count->values[size_t(eid)] != ConfigOptionIntsNullable::nil_value())
            count = max_nozzle_count->values[size_t(eid)];
        set_nozzle_count(eid, type, count, true);
    }
}

// ManualNozzleCountDialog: one count combo per row ("0".."max"), the error label and the Confirm button's state
struct Row
{
    NozzleVolumeType type;
    int              count;   // the combo's selection; -1 when the count was above max (no item selected)
};
struct Dialog
{
    int              extruder = 0;
    NozzleVolumeType volume_type = nvtStandard;
    int              max = 0;
    bool             force_no_zero = false;
    std::vector<Row> rows;
    bool             error_shown = false;
    std::string      error;
    bool             confirm_enabled = true;

    // GetNozzleCount: a missing row reads 0; Hybrid = the sum over every row on screen
    int get(NozzleVolumeType type) const
    {
        int sum = 0;
        for (const Row &r : rows)
            if (type == nvtHybrid || r.type == type) sum += r.count;
        return sum;
    }
};
std::optional<Dialog> dlg;

json dialog_state()
{
    const Dialog &d = *dlg;
    json choices = json::array(), rows = json::array();
    for (int i = 0; i <= d.max; ++i) choices.push_back(std::to_string(i));
    for (const Row &r : d.rows)
        rows.push_back({{"type", get_nozzle_volume_type_string(r.type)}, {"label", translate(get_nozzle_volume_type_string(r.type))},
                        {"count", r.count}});
    return {{"open", true},
            {"extruder", d.extruder},
            {"title", _u8L("Set nozzle count")},
            {"label", _u8L("Please set nozzle count")},
            {"volume_type", get_nozzle_volume_type_string(d.volume_type)},
            {"max", d.max},
            {"choices", choices},
            {"rows", rows},
            {"force_no_zero", d.force_no_zero},
            {"error", d.error_shown ? d.error : std::string()},
            {"confirm_enabled", d.confirm_enabled},
            {"confirm", _u8L("Confirm")}};
}

// manuallySetNozzleCount(extruder_id): the dialog for one extruder of a multi-nozzle printer
json open(const json &a)
{
    PresetBundle            &b           = bundle();
    const int                extruder_id = a.value("extruder", 0);
    const DynamicPrintConfig full_config = Core::get().full_config();
    const auto *max_nozzle_count = full_config.option<ConfigOptionIntsNullable>("extruder_max_nozzle_count");
    const auto *volume_types     = full_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type");
    dlg.reset();
    if (!multi_nozzle(max_nozzle_count) || !volume_types || extruder_id < 0 || extruder_id >= int(volume_types->values.size()) ||
        extruder_id >= int(max_nozzle_count->values.size()))
        return {{"open", false}};
    Dialog d;
    d.extruder    = extruder_id;
    d.volume_type = NozzleVolumeType(volume_types->values[size_t(extruder_id)]);
    d.max         = max_nozzle_count->values[size_t(extruder_id)];
    // at least one nozzle on a Hybrid extruder (an empty mix means nothing), and when the other extruder has none
    d.force_no_zero = d.volume_type == nvtHybrid;
    if (volume_types->values.size() > 1) d.force_no_zero |= nozzle_count_total(1 - extruder_id) == 0;
    // the profile's variant list says which flow types the extruder has; an empty set skips the filter
    const std::set<NozzleVolumeType> supported =
        get_extruder_supported_nozzle_volume_types(b.printers.get_edited_preset().config, extruder_id);
    auto shows = [&](NozzleVolumeType type) {
        return d.volume_type == type || (d.volume_type == nvtHybrid && (supported.empty() || supported.count(type) > 0));
    };
    for (NozzleVolumeType type : {nvtStandard, nvtHighFlow, nvtE3DHighFlow})
        if (shows(type)) {
            const int count = nozzle_count(extruder_id, type);
            d.rows.push_back({type, count >= 0 && count <= d.max ? count : -1});   // ComboBox::SetSelection out of range
        }
    dlg = d;
    return dialog_state();
}

Dialog &open_dialog()
{
    if (!dlg) throw CommandError("the Set nozzle count dialog is not open");
    return *dlg;
}

// a row's combo (update_nozzle_error)
json set(const json &a)
{
    Dialog    &d   = open_dialog();
    const auto keys = ConfigOptionEnum<NozzleVolumeType>::get_enum_values();
    const auto it   = keys.find(str_arg(a, "type"));
    Row       *row  = nullptr;
    for (Row &r : d.rows)
        if (it != keys.end() && int(r.type) == it->second) row = &r;
    if (!row) throw CommandError("no nozzle count row for \"" + str_arg(a, "type") + "\"");
    const int count = a.value("count", -1);
    if (count < 0 || count > d.max) throw CommandError("bad nozzle count");
    row->count = count;
    const int total = d.get(nvtHybrid);
    if (0 < total && total <= d.max && d.error_shown) {
        d.error_shown     = false;
        d.confirm_enabled = true;
    } else if ((total == 0 && d.force_no_zero) || total > d.max) {
        d.error = total == 0 ? _u8L("Error: Can not set both nozzle count to zero.")
                             : (boost::format(_u8L("Error: Nozzle count can not exceed %d.")) % d.max).str();
        d.error_shown     = true;
        d.confirm_enabled = false;
    }
    return dialog_state();
}

// wxID_OK: Hybrid sets every type (Standard clears the rest first), any other type just its own; then the badges and
// the plater update
json confirm(const json &)
{
    const Dialog d = open_dialog();
    if (!d.confirm_enabled) throw CommandError("Confirm is disabled");
    if (d.volume_type == nvtHybrid) {
        set_nozzle_count(d.extruder, nvtStandard, d.get(nvtStandard), true);
        set_nozzle_count(d.extruder, nvtHighFlow, d.get(nvtHighFlow), false);
        set_nozzle_count(d.extruder, nvtE3DHighFlow, d.get(nvtE3DHighFlow), false);
    } else {
        set_nozzle_count(d.extruder, d.volume_type, d.get(d.volume_type), true);
    }
    dlg.reset();
    presets_changed();
    return presets_state();
}

static Commands reg({
    {"nozzle_count.open", open},
    {"nozzle_count.set", set},
    {"nozzle_count.confirm", confirm},
    {"nozzle_count.close", [](const json &) -> json { dlg.reset(); return nullptr; }},
});

} // namespace

// TabPrinter::update: re-baseline the counts whenever they are missing (any printer, as 2.5.1); idempotent
void nozzle_stats_preset_loaded()
{
    const auto *stats = bundle().printers.get_edited_preset().config.option<ConfigOptionStrings>("extruder_nozzle_stats");
    if (stats == nullptr || stats->values.empty()) seed_nozzle_stats();
}

// after save_current_preset: the saved printer as 2.5.1 reads it back (Preset::save's diff never carries the key); the
// edited copy keeps its counts, so the printer never shows as modified from them
void nozzle_stats_preset_saved(PresetCollection &printers, const std::string &name)
{
    if (printers.type() != Preset::TYPE_PRINTER) return;
    if (Preset *saved = printers.find_preset(name, false, true)) saved->config.erase("extruder_nozzle_stats");
    printers.update_dirty();
}

// onNozzleVolumeTypeSwitch: the extruder's total moves to the new flow type (not for Hybrid, a mix); every printer, as
// 2.5.1 (a single nozzle stays {type: 1}, the slicer's own fallback)
void nozzle_stats_volume_switched(int extruder_id, int volume_type)
{
    const auto type = NozzleVolumeType(volume_type);
    if (type == nvtHybrid) return;
    set_nozzle_count(extruder_id, type, nozzle_count_total(extruder_id), true);
}

// updateNozzleCountDisplay + enable_nozzle_count_edit: count -1 hides the badge; Hybrid shows the extruder's total
json nozzle_count_badge(int extruder_id, bool editable_card)
{
    const bool  multi        = edited_multi_nozzle();
    const auto *volume_types = bundle().project_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type");
    int         count        = -1;
    if (multi && volume_types && extruder_id >= 0 && extruder_id < int(volume_types->values.size())) {
        const auto type = NozzleVolumeType(volume_types->values[size_t(extruder_id)]);
        count           = type == nvtHybrid ? nozzle_count_total(extruder_id) : nozzle_count(extruder_id, type);
    }
    return {{"count", count}, {"edit", editable_card && multi}};
}

bool nozzle_count_multi() { return edited_multi_nozzle(); }
int  nozzle_count_of(int extruder, NozzleVolumeType type) { return nozzle_count(extruder, type); }
int  nozzle_count_all(int extruder) { return nozzle_count_total(extruder); }

} // namespace orca
