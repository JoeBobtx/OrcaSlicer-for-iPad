#include <condition_variable>
#include <chrono>
#include "Arrange.hpp"
#include "Core.hpp"
#include "slic3r/GUI/MainFrame.hpp"

#include <cctype>
#include <cstdlib>
#include <fstream>
#include <iterator>
#include <boost/filesystem.hpp>
#include <boost/log/trivial.hpp>

#include "Host.hpp"
#include "Viewport.hpp"
#include "I18n.hpp"
#include "libslic3r/Thread.hpp"
#include "libslic3r/Utils.hpp"
#include "libslic3r_version.h"

namespace fs = boost::filesystem;
using namespace Slic3r;

namespace Slic3r { namespace GUI {
// what upstream GUI logic compiled into the core reaches through wxGetApp() (shim GUI_App.hpp)
GUI_App &wxGetApp()
{
    static GUI_App app;
    return app;
}
}} // namespace Slic3r::GUI

namespace orca {

Core &Core::get()
{
    static Core core;
    return core;
}

std::map<std::string, Core::Command> &Core::commands()
{
    static std::map<std::string, Command> map;
    return map;
}

void Core::add_command(const std::string &name, Command fn) { commands()[name] = std::move(fn); }
std::map<std::string, Core::Command> &Core::pure_commands()
{
    static std::map<std::string, Command> c;
    return c;
}
void Core::add_pure_command(const std::string &name, Command fn) { pure_commands()[name] = std::move(fn); }
json Core::call_pure(const std::string &cmd, const json &args)
{
    auto it = pure_commands().find(cmd);
    if (it == pure_commands().end()) throw CommandError("unknown command " + cmd);
    return it->second(args);
}

static std::mutex                         s_after_mutex;
static std::condition_variable            s_after_cv;
static std::vector<std::function<void()>> s_after;

void Core::call_after(std::function<void()> fn)
{
    {
        std::lock_guard<std::mutex> l(s_after_mutex);
        s_after.push_back(std::move(fn));
    }
    s_after_cv.notify_all();
    Host::event("call_after", json::object());
}

void Core::pump_call_after(int timeout_ms)
{
    std::vector<std::function<void()>> fns;
    {
        std::unique_lock<std::mutex> l(s_after_mutex);
        s_after_cv.wait_for(l, std::chrono::milliseconds(timeout_ms), [] { return !s_after.empty(); });
        fns.swap(s_after);
    }
    for (auto &fn : fns) {
        try { fn(); } catch (const std::exception &ex) { BOOST_LOG_TRIVIAL(error) << "call_after: " << ex.what(); }
    }
}

static json run_call_after(const json &)
{
    std::vector<std::function<void()>> fns;
    {
        std::lock_guard<std::mutex> l(s_after_mutex);
        fns.swap(s_after);
    }
    for (auto &fn : fns) {
        try { fn(); } catch (const std::exception &ex) { BOOST_LOG_TRIVIAL(error) << "call_after: " << ex.what(); }
    }
    return nullptr;
}
static Commands reg_after({{"core.call_after", run_call_after}});

Preset::Type preset_type(const std::string &name)
{
    if (name == "print") return Preset::TYPE_PRINT;
    if (name == "filament") return Preset::TYPE_FILAMENT;
    if (name == "printer") return Preset::TYPE_PRINTER;
    throw CommandError("unknown preset type " + name);
}

PresetCollection &collection(Preset::Type type)
{
    PresetBundle &b = *Core::get().preset_bundle;
    switch (type) {
    case Preset::TYPE_PRINT: return b.prints;
    case Preset::TYPE_FILAMENT: return b.filaments;
    case Preset::TYPE_PRINTER: return b.printers;
    default: throw CommandError("unsupported preset type");
    }
}

// Orca: copy/update the vendor profiles from resources to the system folder
// (upstream: PresetUpdater::priv::check_installed_vendor_profiles, slic3r/Utils/PresetUpdater.cpp).
static void check_installed_vendor_profiles(AppConfig &app_config)
{
    const auto            enabled_vendors = app_config.vendors();
    std::set<std::string> bundles;
    for (const std::string &vendor_name : vendor_names_in(fs::path(resources_dir()) / "profiles")) {
        // the desktop's rule (round 3: every vendor ships, and the printer selection enables them, vendors.*)
        const bool is_vendor_enabled = vendor_name == PresetBundle::ORCA_DEFAULT_BUNDLE || vendor_name == PresetBundle::ORCA_FILAMENT_LIBRARY ||
                                       enabled_vendors.find(vendor_name) != enabled_vendors.end();
        if (is_vendor_installed(vendor_name)) {
            if (is_vendor_enabled) {
                if (installed_vendor_version(vendor_name) < resource_vendor_version(vendor_name))
                    bundles.insert(vendor_name);
            } else
                remove_installed_vendor(vendor_name);
        } else if (is_vendor_enabled)
            bundles.insert(vendor_name);
    }
    if (!bundles.empty())
        install_vendor_bundles_from_resources(std::vector<std::string>(bundles.begin(), bundles.end()));
}

// iOS (round 3): the desktop's printer selection (ConfigWizard's vendor pages) as commands (Docs/contracts/commands.md)
static const VendorProfile &vendor_profile(const std::string &name)
{
    static std::map<std::string, VendorProfile> cache;
    if (auto it = cache.find(name); it != cache.end()) return it->second;
    PresetBundle b;
    b.load_vendor_configs_from_json((fs::path(resources_dir()) / "profiles").string(), name,
                                    PresetBundle::LoadSystem | PresetBundle::LoadVendorOnly, ForwardCompatibilitySubstitutionRule::EnableSilent);
    auto it = b.vendors.find(name);
    return cache.emplace(name, it != b.vendors.end() ? it->second : VendorProfile(name)).first->second;
}
static AppConfig::VendorMap g_staged;   // the pages' selection until vendors.apply
static bool                 g_staged_valid = false;
static AppConfig::VendorMap &staged_vendors()
{
    if (!g_staged_valid) { g_staged = Core::get().app_config->vendors(); g_staged_valid = true; }
    return g_staged;
}
static json vendors_list(const json &)
{
    json out = json::array();
    for (const std::string &name : vendor_names_in(fs::path(resources_dir()) / "profiles")) {
        const VendorProfile &v = vendor_profile(name);
        auto it = staged_vendors().find(name);
        out.push_back({{"id", name}, {"name", v.name.empty() ? name : v.name}, {"installed", is_vendor_installed(name)},
                       {"enabled", it != staged_vendors().end() && !it->second.empty()}, {"models", v.models.size()}});
    }
    return {{"vendors", out}};
}
static json vendors_models(const json &a)
{
    const std::string name = a.at("vendor").get<std::string>();
    const VendorProfile &v = vendor_profile(name);
    json models = json::array();
    for (const auto &m : v.models) {
        json nozzles = json::array();
        for (const auto &var : m.variants) {
            const auto &vm = staged_vendors()[name];
            auto mit = vm.find(m.id);
            nozzles.push_back({{"diameter", var.name}, {"enabled", mit != vm.end() && mit->second.count(var.name) > 0}});
        }
        models.push_back({{"id", m.id}, {"name", m.name}, {"family", m.family}, {"technology", m.technology == ptSLA ? "SLA" : "FFF"},
                          {"nozzles", nozzles}});
    }
    return {{"vendor", name}, {"models", models}};
}
static json vendors_set_enabled(const json &a)
{
    const std::string vendor = a.at("vendor").get<std::string>(), model = a.at("model").get<std::string>();
    const bool enabled = a.at("enabled").get<bool>();
    std::vector<std::string> nozzles;
    if (a.contains("nozzle")) nozzles.push_back(a["nozzle"].get<std::string>());
    else for (const auto &m : vendor_profile(vendor).models) if (m.id == model) for (const auto &var : m.variants) nozzles.push_back(var.name);
    auto &vm = staged_vendors()[vendor];
    for (const auto &n : nozzles) { if (enabled) vm[model].insert(n); else if (vm.count(model)) vm[model].erase(n); }
    if (vm.count(model) && vm[model].empty()) vm.erase(model);
    if (vm.empty()) staged_vendors().erase(vendor);
    return vendors_models({{"vendor", vendor}});
}
// the wizard's Finish: store the selection, install or remove vendor bundles, reload the presets
static json vendors_apply(const json &)
{
    Core &c = Core::get();
    {
        std::lock_guard<std::recursive_mutex> lock(c.mutex);
        c.app_config->set_vendors(staged_vendors());
        g_staged_valid = false;
        check_installed_vendor_profiles(*c.app_config);
        c.preset_bundle->load_presets(*c.app_config, ForwardCompatibilitySubstitutionRule::EnableSystemSilent);
        c.invalidate_full_config();
        c.plater.set_config(&c.full_config());
        Viewport::get().update_view_presets();
    }
    Host::event("vendors", vendors_list(json::object()));
    return c.call("presets.state", json::object());
}
static Commands reg_vendors({
    {"vendors.list", vendors_list},
    {"vendors.models", vendors_models},
    {"vendors.set_enabled", vendors_set_enabled},
    {"vendors.apply", vendors_apply},
});

// libcurl wants one PEM bundle (the desktop's distro file); Android keeps its trust store as a directory of PEM files
// (the updatable APEX one first). Concatenated at each start; Http hands it to curl as SSL_CERT_FILE.
static void build_ca_bundle(const fs::path &out)
{
#ifdef ORCA_IOS
    // iOS: no CA bundle file. Every HTTPS request is verified against the system trust store (SecTrust), or against a
    // print host's own CA file (Core/ios/TlsTrust_apple.mm, Patches/0005)
    (void) out;
    BOOST_LOG_TRIVIAL(info) << "TLS: server certificates are verified with the iOS trust store (SecTrust); a print host's own CA file when set";
    return;
#endif
    for (const char *d : {"/apex/com.android.conscrypt/cacerts", "/system/etc/security/cacerts"}) {
        boost::system::error_code ec;
        if (!fs::is_directory(d, ec)) continue;
        std::string pem;
        for (fs::directory_iterator it(d, ec), end; !ec && it != end; it.increment(ec)) {
            std::ifstream in(it->path().string(), std::ios::binary);
            if (in) pem += std::string(std::istreambuf_iterator<char>(in), {}) + "\n";
        }
        if (pem.empty()) continue;
        std::ofstream(out.string(), std::ios::binary | std::ios::trunc) << pem;
        ::setenv("SSL_CERT_FILE", out.string().c_str(), 1);
        return;
    }
    BOOST_LOG_TRIVIAL(error) << "no system CA store: HTTPS with certificate checks will fail";
}

void backup_init();
void cloud_init();
void plugins_init();
std::string preferred_language(const std::string &device);

// iPadOS moves the app's data to a new container folder (.../Containers/Data/Application/<UUID>/) with every update or
// reinstall, so an absolute path stored by an earlier install names a folder that is gone. The same file in this install's
// container, when it is there; any other path as it is (another app's document also lies in a container of its own).
std::string in_current_container(const std::string &path)
{
    static const std::string key = "/Containers/Data/Application/";
    auto root_end = [](const std::string &p) {   // the position after <UUID>, or npos
        const size_t at = p.find(key);
        return at == std::string::npos ? at : p.find('/', at + key.size());
    };
    const std::string &now = data_dir();
    const size_t old_end = root_end(path), now_end = root_end(now);
    if (old_end == std::string::npos || now_end == std::string::npos) return path;
    const std::string moved = now.substr(0, now_end) + path.substr(old_end);
    boost::system::error_code ec;
    return moved != path && !fs::exists(path, ec) && fs::exists(moved, ec) ? moved : path;
}

// the stored paths: the last session's backup, the recent projects, the last folders
static void move_paths_to_current_container(AppConfig &cfg)
{
    for (const char *section : {"app", "recent", "recent_projects"}) {
        if (!cfg.has_section(section)) continue;
        std::map<std::string, std::string> values = cfg.get_section(section);
        bool changed = false;
        for (auto &[name, value] : values)
            if (std::string moved = in_current_container(value); moved != value) { value = std::move(moved); changed = true; }
        if (changed) cfg.set_section(section, values);
    }
}

json Core::init(const std::string &resources, const std::string &data, const std::string &language)
{
    std::lock_guard<std::recursive_mutex> lock(mutex);
    // the engine thread plays the desktop's UI thread: AppConfig::save() and others only run there
    save_main_thread_id();
    set_resources_dir(resources);
    set_var_dir((fs::path(resources) / "images").string());
    set_local_dir((fs::path(resources) / "i18n").string());
    set_sys_shapes_dir((fs::path(resources) / "shapes").string());
    set_custom_gcodes_dir((fs::path(resources) / "custom_gcodes").string());
    fs::create_directories(data);
    set_data_dir(data);
    fs::create_directories(fs::path(data) / "tmp");
    set_temporary_dir((fs::path(data) / "tmp").string());
    fs::create_directories(fs::path(data) / "log");
    set_log_path_and_level("debug", 3);
    build_ca_bundle(fs::path(data) / "cacert.pem");

    app_config = std::make_unique<AppConfig>();
    const bool app_conf_exists = app_config->exists();
    if (app_conf_exists) {
        std::string error = app_config->load();
        if (!error.empty())
            BOOST_LOG_TRIVIAL(error) << "app config: " << error;
        move_paths_to_current_container(*app_config);
    }
    // GUI_App::on_init_inner: the stored log level (earlier app versions stored its index)
    if (std::string lvl = app_config->get("log_severity_level"); lvl.size() == 1 && std::isdigit((unsigned char) lvl[0]))
        app_config->set("log_severity_level", get_string_logging_level(unsigned(lvl[0] - '0')));
    set_logging_level(level_string_to_boost(app_config->get("log_severity_level")));

    // the language chosen in Preferences, else the device's
    install_translate_callback();
    std::string lang = preferred_language(language);
    // a full locale ("de_DE", as the desktop stores it) falls back to its language's catalog ("de") like wxLocale does
    if (!lang.empty() && !fs::exists(resources + "/i18n/" + lang) && lang.find('_') != std::string::npos)
        lang = lang.substr(0, lang.find('_'));
    if (!lang.empty() && lang != "en")
        load_catalog(resources + "/i18n/" + lang + "/OrcaSlicer_" + lang + ".po", lang);
    // the mobile app opens with the orthographic camera; the user's later choice (View menu) is kept in Orca's own key
    if (app_config->get("mobile_camera_default").empty()) {
        app_config->set_bool("use_perspective_camera", false);
        app_config->set("mobile_camera_default", "1");
    }
    // AppConfig.cpp:363-372, compiled only with the desktop's SLIC3R_CAD
    if (app_config->get("enable_cad_feature").empty()) app_config->set_bool("enable_cad_feature", false);
    if (app_config->get("design_connector_face_glyph").empty()) app_config->set_bool("design_connector_face_glyph", true);
    if (app_config->get("design_show_bed").empty()) app_config->set_bool("design_show_bed", true);
    if (app_config->get("auto_close_sketch_loops").empty()) app_config->set_bool("auto_close_sketch_loops", true);

    preset_bundle = std::make_unique<PresetBundle>();
    preset_bundle->setup_directories();
    check_installed_vendor_profiles(*app_config);
    PresetsConfigSubstitutions subs;
    std::string                load_error;
    try {
        subs = preset_bundle->load_presets(*app_config, ForwardCompatibilitySubstitutionRule::EnableSystemSilent);
    } catch (const std::exception &ex) {
        load_error = ex.what();
    }

    auto &app = GUI::wxGetApp();
    app.preset_bundle = preset_bundle.get();
    app.app_config    = app_config.get();
    app.plater_       = &plater;
    static GUI::MainFrame mainframe;   // the app's main window, as upstream logic checks for it
    app.mainframe     = &mainframe;
    app.model_        = &model;
    invalidate_full_config();
    plater.set_config(&full_config());
    arrange_settings_printer_changed();   // Sidebar::update_presets(TYPE_PRINTER) at startup: Align to Y axis for an i3 printer
    backup_init();
    Viewport::get().update_view_presets();
    cloud_init();     // GUI_App::on_init_network: the OrcaCloud agent, a stored login comes back
    plugins_init();   // GUI_App::on_init_inner: "Loading Plugins" (Plugins.cpp, once the app drains the queue)

    return {{"version", SoftFever_VERSION},
            {"first_run", !app_conf_exists || preset_bundle->printers.only_default_printers()},
            {"error", load_error}};
}

const DynamicPrintConfig &Core::full_config()
{
    if (!m_full_config_valid) {
        m_full_config       = preset_bundle->full_config();
        m_full_config_valid = true;
    }
    return m_full_config;
}

json Core::call(const std::string &cmd, const json &args)
{
    auto it = commands().find(cmd);
    if (it == commands().end())
        throw CommandError("unknown command " + cmd);
    std::lock_guard<std::recursive_mutex> lock(mutex);
    return it->second(args);
}

// app config keys (AppConfig::get / set), e.g. the "do not show again" flags of tip dialogs
static Commands reg({
    // round 6: with section, a key of that app config section (e.g. "arrange": min_object_distance, enable_rotation,
    // allow_multi_materials_on_same_plate, align_to_y_axis, the desktop's arrange dialog settings)
    {"app.get", [](const json &a) {
        AppConfig &c = *Core::get().app_config;
        return json(a.contains("section") ? c.get(str_arg(a, "section"), str_arg(a, "key")) : c.get(str_arg(a, "key")));
    }},
    {"app.set", [](const json &a) {
        AppConfig &c = *Core::get().app_config;
        if (a.contains("section")) c.set(str_arg(a, "section"), str_arg(a, "key"), str_arg(a, "value"));
        else c.set(str_arg(a, "key"), str_arg(a, "value"));
        return json(nullptr);
    }},
});

} // namespace orca
