// Round 3 commands for printers and hosts (Docs/contracts/commands.md, "Round 3 additions"): the host types as upstream's
// PrintHost clients report them, the physical printers, and the device status through PrintHost::test. All data comes
// from upstream (PrintHostType, PrintHost::get_print_host), so a new upstream host type appears without app changes.
#include <algorithm>
#include <atomic>
#include <memory>
#include <thread>

#include "Core.hpp"
#include "Host.hpp"
#include "Settings.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "slic3r/Utils/Http.hpp"
#include "slic3r/Utils/PrintHost.hpp"

namespace orca {
using namespace Slic3r;

void require_presets_folder_writable(const std::string &file, const std::string &name);   // Presets.cpp

static json host_types(const json &)
{
    json types = json::array();
    for (const auto &[key, value] : ConfigOptionEnum<PrintHostType>::get_enum_values()) {
        // a full printer config: some clients read options in their constructor (3DPrinterOS dereferences them)
        DynamicPrintConfig cfg = Core::get().preset_bundle->printers.get_edited_preset().config;
        cfg.set_key_value("host_type", new ConfigOptionEnum<PrintHostType>(PrintHostType(value)));
        cfg.set_key_value("print_host", new ConfigOptionString("127.0.0.1"));
        std::unique_ptr<PrintHost> host(PrintHost::get_print_host(&cfg));
        if (!host) continue;
        const PrintHostPostUploadActions actions = host->get_post_upload_actions();
        types.push_back({{"id", key}, {"label", host->get_name()}, {"can_test", host->can_test()},
                         {"can_start_print", bool(actions & PrintHostPostUploadAction::StartPrint)},
                         // upstream browses with Bonjour("octoprint") for every type with auto discovery
                         {"bonjour", host->has_auto_discovery() ? json("_octoprint._tcp") : json(nullptr)},
                         {"fields", {"print_host", "printhost_apikey", "printhost_cafile", "printhost_user", "printhost_password"}}});
    }
    return {{"types", types}};
}

// The desktop (2.5.0-rc) keeps no list of saved printers: a connection is the print_host and related keys of the
// selected printer preset, read from the edited config (MainFrame can_send_gcode, the Device tab, send, device status).
// The PhysicalPrinterCollection is built but never loaded upstream (load_printers_from_presets is #if 0), so the core
// does not read it.
static std::string str_opt(const DynamicPrintConfig &cfg, const char *key)
{
    const auto *o = cfg.option<ConfigOptionString>(key);
    return o ? o->value : std::string();
}

static json printer_entry(const std::string &name, const DynamicPrintConfig &cfg, bool selected)
{
    const auto *type = cfg.option<ConfigOptionEnum<PrintHostType>>("host_type");
    std::string type_key;
    for (const auto &[k, v] : ConfigOptionEnum<PrintHostType>::get_enum_values())
        if (type && v == int(type->value)) type_key = k;
    // no keys or passwords: the host address only
    return {{"name", name}, {"host_type", type_key}, {"host", str_opt(cfg, "print_host")}, {"presets", json::array({name})},
            {"selected", selected}, {"preset", true}};
}

static json physical_printers(const json &)
{
    PresetCollection &printers = Core::get().preset_bundle->printers;   // non-const: find_preset(..., real = true)
    const std::string selected = printers.get_selected_preset_name();
    json out = json::array();
    // first: the selected printer, from its edited config, a vendor default host included (as the desktop sends to it)
    const DynamicPrintConfig &edited = printers.get_edited_preset().config;
    if (!str_opt(edited, "print_host").empty()) out.push_back(printer_entry(selected, edited, true));
    // then the user's other printer presets that carry their own host: a host inherited from the vendor profile is a
    // placeholder (56 profiles ship one), not a printer the user connected
    for (const Preset &p : printers.get_presets()) {
        if (p.name == selected || !p.is_visible || !p.is_user() || p.is_external) continue;
        const std::string host = str_opt(p.config, "print_host");
        if (host.empty()) continue;
        // the parent's saved config (real = true): for the selected parent, get_preset_parent returns its edited copy
        const Preset *parent = p.inherits().empty() ? nullptr : printers.find_preset(p.inherits(), false, true);
        if (parent && parent != &p && str_opt(parent->config, "print_host") == host) continue;
        out.push_back(printer_entry(p.name, p.config, false));
    }
    return {{"printers", out}};
}

// the connection keys the desktop's dialog manages (PhysicalPrinterDialog::check_host_key_valid)
static bool clear_connection(DynamicPrintConfig &cfg)
{
    bool changed = false;
    for (const char *k : {"print_host", "print_host_webui", "printhost_apikey", "flashforge_serial_number", "printhost_cafile",
                          "printhost_user", "printhost_password", "printhost_port"})
        if (auto *o = cfg.option<ConfigOptionString>(k); o && !o->value.empty()) { o->value.clear(); changed = true; }
    return changed;
}

// Removes the selected printer preset's connection. Only the connection is saved: a copy of the saved preset with the
// connection cleared is saved (save_current_preset with that preset), and the clear is mirrored into the edited config,
// so other unsaved edits stay unsaved. One presets event follows, with the real edited config in place.
static json physical_delete(const json &a)
{
    PresetBundle     &bundle   = *Core::get().preset_bundle;
    PresetCollection &printers = bundle.printers;
    const std::string name     = str_arg(a, "name");
    if (printers.get_selected_preset_name() != name)
        throw CommandError(printers.find_preset(name, false) ? "select the printer first: " + name : "no printer preset named " + name);
    if (str_opt(printers.get_edited_preset().config, "print_host").empty()) throw CommandError("no connection on printer " + name);
    // system, default and bundle presets are never overwritten (save_current_preset would skip it silently)
    if (!printers.get_selected_preset().can_overwrite())
        throw CommandError("the connection of " + name + " comes from its system preset: save the printer as your own preset first");
    Preset copy = printers.get_selected_preset();
    require_presets_folder_writable(copy.file, name);   // Presets.cpp: an io error before anything changes
    if (clear_connection(copy.config)) {
        // save_current_preset re-selects the saved preset, which resets the edited preset: the unsaved edits go back
        // afterwards, also when the save throws
        const DynamicPrintConfig unsaved = printers.get_edited_preset().config;
        struct Restore {
            PresetCollection         &c;
            const DynamicPrintConfig &cfg;
            ~Restore() { c.get_edited_preset().config = cfg; }
        } restore{printers, unsaved};
        copy.config.erase("extruder_nozzle_stats");   // T19: session-only, never in the saved printer (2.5.1 Preset::save)
        printers.save_current_preset(name, false, false, &copy);
        // the presets.save bookkeeping: the change syncs as an update of the existing preset
        if (Preset *saved = printers.find_preset(name, false, true)) {
            saved->sync_info = "update";
            saved->save_info();
        }
    }
    clear_connection(printers.get_edited_preset().config);
    nozzle_stats_preset_saved(printers, name);   // also a saved preset that already held the key (an earlier save)
    printers.update_dirty();
    bundle.update_compatible(PresetSelectCompatibleType::Never);
    presets_changed();
    return physical_printers(json::object());
}

// PrintHost::test on the selected printer preset's connection (its edited config, as the desktop's device status)
// {async: true}: a printer that is off takes 10 s to say so, and the engine must not wait for it. The answer is
// {id, pending: true} at once; the result follows as the event device_status {id, online, host_type, message}.
static json device_status(const json &a)
{
    auto cfg = std::make_shared<DynamicPrintConfig>(Core::get().preset_bundle->printers.get_edited_preset().config);
    std::shared_ptr<PrintHost> host(PrintHost::get_print_host(cfg.get()));
    if (!host) return {{"online", false}, {"message", "no print host"}};
    auto test = [cfg, host]() -> json {
        wxString   msg;
        const bool ok = host->test(msg);
        return {{"online", ok}, {"host_type", host->get_name()},
                {"message", ok ? host->get_test_ok_msg().ToStdString() : host->get_test_failed_msg(msg).ToStdString()}};
    };
    if (!a.value("async", false)) return test();
    static std::atomic<int> last_id{0};
    const int id = ++last_id;
    std::thread([id, test] {
        json r;
        try {
            r = test();
        } catch (const std::exception &ex) {
            r = {{"online", false}, {"message", ex.what()}};
        }
        r["id"] = id;
        Host::event("device_status", r);
    }).detach();
    return {{"id", id}, {"pending", true}, {"host_type", host->get_name()}};
}

// iOS (round 4): one HTTPS request through Slic3r::Http, so the same certificate checks as every core request
// (Core/ios/TlsTrust_apple.mm). kind: "ok" (the server answered, any HTTP status), "certificate" (the TLS check
// failed), "network" (no connection). For diagnostics and the sign-in error; it sends no account data.
json tls_check(const std::string &url)
{
    bool        answered = false;
    unsigned    status   = 0;
    std::string error;
    Http::get(url)
        .timeout_connect(10)
        .timeout_max(20)
        .on_complete([&](std::string, unsigned st) { answered = true; status = st; })
        .on_error([&](std::string, std::string err, unsigned st) {
            status = st;
            answered = st > 0;   // an HTTP error still means a verified TLS connection
            error = err;
        })
        .perform_sync();
    std::string lower = error;
    std::transform(lower.begin(), lower.end(), lower.begin(), ::tolower);
    const std::string kind = answered ? "ok" : (lower.find("ssl") != std::string::npos || lower.find("certificate") != std::string::npos) ? "certificate" : "network";
    json r = {{"ok", answered}, {"kind", kind}};
    if (status) r["status"] = status;
    if (!answered) r["error"] = error;
    return r;
}

static Commands reg_hosts({
    {"net.tls_check", [](const json &a) -> json { return tls_check(str_arg(a, "url")); }},
    {"printhost.types", host_types},
    {"printers.physical", physical_printers},
    {"printers.physical_delete", physical_delete},
    {"device.status", device_status},
});

} // namespace orca
