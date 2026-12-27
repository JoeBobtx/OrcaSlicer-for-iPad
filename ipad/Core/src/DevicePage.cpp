// The Device tab's printer page (T27): the target of GUI/PrinterWebView.cpp's load_url and the page's message handler of
// GUI/PrinterWebViewHandler.cpp (2.5.1: ElegooLink printers only). The web view itself is the app's.
#include <atomic>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <boost/filesystem.hpp>
#include <nlohmann/json.hpp>
#include "wx/utils.h"

#include "Core.hpp"
#include "Host.hpp"
#include "DevicePage.hpp"
#include "I18n.hpp"
#include "libslic3r/AppConfig.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "slic3r/Utils/PrintHost.hpp"

namespace fs = boost::filesystem;
using namespace Slic3r;

namespace orca {

static PrintHostType active_host_type(const DynamicPrintConfig &cfg)
{
    return cfg.option<ConfigOptionEnum<PrintHostType>>("host_type")->value;
}

// PrintHost::get_print_host_webui, kept until something it is made of changes: an Elegoo Centauri Carbon 2 asks the
// printer for its serial number there (up to 5 s), and device.state is read far more often than the desktop's
// load_printer_url. `reload` asks again (the page's Reload).
std::string device_page_url(DynamicPrintConfig &cfg, bool reload)
{
    static std::string last_key, last_url;
    std::string key = std::to_string(int(active_host_type(cfg)));
    for (const char *opt : {"print_host", "print_host_webui", "printhost_apikey", "printer_model"})
        key += "\n" + (cfg.has(opt) ? cfg.opt_string(opt) : std::string());
    key += "\n" + current_language() + (Core::get().app_config->get_bool("developer_mode") ? "\ndev" : "");
    if (reload || key != last_key) {
        last_url = PrintHost::get_print_host_webui(&cfg);
        last_key = key;
    }
    return last_url;
}

json device_page_info(const DynamicPrintConfig &cfg)
{
    Core &core = Core::get();
    return {{"host_type", int(active_host_type(cfg))},
            // MainFrame::load_printer_url: the native Bambu monitor is shown instead of the page
            {"bbl_tab", core.preset_bundle->use_bbl_device_tab()},
            // PrinterWebView::update_mode
            {"dev_tools", core.app_config->get_bool("developer_mode")},
            // create_printer_webview_handler: the page's window.wx messages go to device.page_message
            {"messages", active_host_type(cfg) == htElegooLink},
            // the page's API key also goes to this address when it is the same machine on another port
            {"print_host", cfg.has("print_host") ? cfg.opt_string("print_host") : std::string()},
            // resources/web/orca/missing_connection.html
            {"no_connection", {{"title", _u8L("Printer Connection")},
                               {"message", _u8L("Please set up your printer connection to view the device.")}}}};
}

// ---- ElegooPrinterWebViewHandler
static std::atomic<bool>     g_upload_in_progress{false};
static std::set<std::string> g_picked;   // the files the page's own file dialog returned (engine thread)

static std::string json_string(const json &node, const char *key)
{
    auto it = node.find(key);
    return it != node.end() && it->is_string() ? it->get<std::string>() : std::string();
}

// send_ipc_message: the script the page runs
static std::string ipc_script(const char *type, const std::string &id, const std::string &method, int code,
                              const std::string &message, json data = json::object())
{
    json body = {{"type", type}, {"data", std::move(data)}};
    if (!id.empty()) body["id"] = id;
    if (!method.empty()) body["method"] = method;
    if (std::string(type) == "response") {
        body["code"]    = code;
        body["message"] = message;
    }
    const std::string payload = body.dump(-1, ' ', false, json::error_handler_t::replace);
    return "if (typeof HandleStudio === 'function') { HandleStudio(" + payload + "); } else { window.postMessage(" + payload + ", '*'); }";
}

static json script_reply(const std::string &script) { return {{"scripts", json::array({script})}}; }

static json upload_file(const std::string &id, const std::string &method, const json &params)
{
    if (g_upload_in_progress.exchange(true)) return script_reply(ipc_script("response", id, method, 1, "Upload already in progress"));
    auto fail = [&](const std::string &message) {
        g_upload_in_progress = false;
        return script_reply(ipc_script("response", id, method, 1, message));
    };
    const std::string file_path = json_string(params, "filePath");
    std::string       file_name = json_string(params, "fileName");
    if (file_path.empty()) return fail("Missing filePath");
    // iPad: the page comes from a printer on the network, so it gets only files the user picked in its file dialog
    if (!g_picked.count(file_path)) return fail("Upload failed");
    if (file_name.empty()) file_name = fs::path(file_path).filename().string();
    DynamicPrintConfig        *config = &Core::get().preset_bundle->printers.get_edited_preset().config;
    std::shared_ptr<PrintHost> host(PrintHost::get_print_host(config));
    if (!host) return fail("Could not get a valid Printer Host reference");
    std::thread([=]() {
        auto        send = [](const std::string &script) { Host::event("device_page", {{"script", script}}); };
        std::string error_message;
        bool        success = false;
        try {
            PrintHostUpload upload_data;
            upload_data.use_3mf     = false;
            upload_data.post_action = PrintHostPostUploadAction::None;
            upload_data.source_path = file_path;
            upload_data.upload_path = file_name;
            success = host->upload(
                std::move(upload_data),
                [&](Http::Progress progress, bool &) {
                    send(ipc_script("event", id, "upload_progress", 0, "",
                                    {{"uploadedBytes", uint64_t(progress.ulnow)}, {"totalBytes", uint64_t(progress.ultotal)}}));
                },
                [&](wxString error) { error_message = error; },
                [&](wxString tag, wxString status) {
                    send(ipc_script("event", id, "upload_info", 0, "", {{"tag", std::string(tag)}, {"status", std::string(status)}}));
                });
        } catch (const std::exception &e) {
            error_message = e.what();
        }
        g_upload_in_progress = false;
        if (success)
            send(ipc_script("response", id, method, 0, "success", {{"success", true}, {"filePath", file_path}, {"fileName", file_name}}));
        else
            send(ipc_script("response", id, method, 1, error_message.empty() ? "Upload failed" : error_message));
    }).detach();
    return {{"scripts", json::array()}};
}

// on_script_message: {scripts} to run in the page, or {pick} for the app's file picker (answered by device.page_picked)
static json page_message(const json &a)
{
    const json nothing = {{"scripts", json::array()}};
    DynamicPrintConfig *config = &Core::get().preset_bundle->printers.get_edited_preset().config;
    if (active_host_type(*config) != htElegooLink) return nothing;
    const json root = json::parse(a.at("message").get<std::string>(), nullptr, false);
    if (root.is_discarded() || !root.is_object()) return nothing;

    const std::string id     = json_string(root, "id");
    std::string       method = json_string(root, "method");
    json params = root.contains("params") && root["params"].is_object() ? root["params"] : json::object();
    if (method.empty()) {
        method = json_string(root, "command");
        if (params.empty() && root.contains("data") && root["data"].is_object()) params = root["data"];
    }
    if (method == "open" || method == "common_openurl") {
        const std::string url = json_string(params, "url").empty() ? json_string(root, "url") : json_string(params, "url");
        if (!url.empty()) wxLaunchDefaultBrowser(url);
        return id.empty() ? nothing : script_reply(ipc_script("response", id, method, 0, "success"));
    }
    if (method == "upload_file") return upload_file(id, method, params);
    if (method == "open_file_dialog") {
        const std::string filter = json_string(params, "filter");
        return {{"scripts", json::array()},
                {"pick", {{"id", id}, {"method", method}, {"title", _u8L("Open File")},
                          {"filter", filter.empty() ? _u8L("All files (*.*)|*.*") : filter}}}};
    }
    if (method == "get_sn") {
        const std::unique_ptr<PrintHost> host(PrintHost::get_print_host(config));
        return script_reply(ipc_script("response", id, method, 0, "success", {{"sn", host ? host->get_sn() : std::string()}}));
    }
    return nothing;
}

// handle_open_file_dialog_request after the dialog: no file = canceled
static json page_picked(const json &a)
{
    json files = json::array();
    if (const std::string path = json_string(a, "path"); !path.empty()) {
        g_picked.insert(path);
        files.push_back(path);
    }
    return script_reply(ipc_script("response", json_string(a, "id"), json_string(a, "method"), 0, "success", {{"files", files}}));
}

static Commands reg({
    {"device.page_message", page_message},
    {"device.page_picked", page_picked},
});

} // namespace orca
