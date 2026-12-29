// Device tab and print hosts: the printer's web UI (MainFrame::load_printer_url), the connection settings
// (PhysicalPrinterDialog), "Print" for third-party printers (Plater::send_gcode_legacy + PrintHostSendDialog) and the
// upload queue (PrintHostJobQueue with PrintHostQueueDialog's events). The print host clients are upstream's
// slic3r/Utils files compiled unchanged (CMakeLists.txt).
#include <atomic>
#include <iomanip>
#include <mutex>
#include <sstream>
#include <thread>
#include <boost/algorithm/string/predicate.hpp>
#include <boost/filesystem.hpp>
#include <boost/log/trivial.hpp>
#include <nlohmann/json.hpp>
#include "wx/arrstr.h"
#include "wx/utils.h"
#include "slic3r/GUI/PostProcessor.hpp"
#include "slic3r/GUI/Jobs/OAuthJob.hpp"

#include "Core.hpp"
#include "Host.hpp"
#include "DevicePage.hpp"
#include "Plater.hpp"
#include "Slicer.hpp"
#include "SendDialogs.hpp"
#include "slic3r/Utils/ASCIIFolding.hpp"
#include "libslic3r/Format/bbs_3mf.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/Utils.hpp"
#include "slic3r/GUI/format.hpp"
#include "slic3r/GUI/GUI.hpp"
#include "I18n.hpp"
#include "slic3r/GUI/GUI_App.hpp"
#include "slic3r/GUI/MainFrame.hpp"
#include "slic3r/GUI/MsgDialog.hpp"
#include "slic3r/GUI/PrintHostDialogs.hpp"
#include "slic3r/Utils/3DPrinterOS.hpp"
#include "slic3r/Utils/PrintHost.hpp"

namespace fs = boost::filesystem;
using namespace Slic3r;
using namespace Slic3r::GUI;

wxEventType wxNewEventType()
{
    static std::atomic<int> next{10000};
    return ++next;
}

namespace Slic3r { namespace GUI {

const wxEventType EVT_PRINTHOST_PROGRESS = wxNewEventType();
const wxEventType EVT_PRINTHOST_ERROR    = wxNewEventType();
const wxEventType EVT_PRINTHOST_CANCEL   = wxNewEventType();
const wxEventType EVT_PRINTHOST_INFO     = wxNewEventType();

wxString GUI_App::current_language_code() const
{
    const std::string &l = orca::current_language();
    return l.empty() ? wxString("en") : wxString(l.substr(0, 2));
}

void MainFrame::request_select_tab(const std::string &name) { orca::Host::event("select_tab", {{"tab", name}}); }
void MainFrame::load_printer_url(const std::string &url, const std::string &apikey)
{
    orca::Host::event("printer_url", {{"url", url}, {"apikey", apikey}});
}

#include "slic3r/GUI/OAuthJobFns.inc"

}} // namespace Slic3r::GUI

// iOS: "login" while the login page hands a third-party sign-in to the browser (Cloud.cpp): the app opens it in an
// ASWebAuthenticationSession
namespace orca { std::string g_open_url_purpose; }

bool wxLaunchDefaultBrowser(const wxString &url, int)
{
    orca::json data = {{"url", url}};
    if (!orca::g_open_url_purpose.empty()) data["purpose"] = orca::g_open_url_purpose;
    orca::Host::event("open_url", data);
    return true;
}


namespace Slic3r { namespace GUI {

}} // namespace Slic3r::GUI

namespace orca {

void export_3mf_file(const std::string &path, SaveStrategy strategy, int export_plate_idx);

// ---- the upload queue: PrintHostJobQueue (upstream) reporting to PrintHostQueueDialog, whose job list and the
// upload notifications are the app's (T20: the dialog's rows and buttons, the notification's text, the error popup)
struct UploadJob
{
    std::string host, file, size, status, error;
    float       size_mb{0};        // the notification's "of %.2fMB"
    int         progress{0};
    std::string state{"queued"};   // queued / progress / completed / error / cancelled
};
static std::mutex             g_jobs_mutex;
static std::vector<UploadJob> g_jobs;

// PrintHostQueueDialog::on_list_select: "Cancel selected" for a state below ST_ERROR (ST_CANCELLING is never set),
// "Show error message" for ST_ERROR; the notification's cancel button goes with set_percentage / cancel() / error()
static bool job_can_cancel(const UploadJob &j) { return j.state == "queued" || j.state == "progress"; }

// PrintHostUploadNotification::render_bar: PB_PROGRESS (from the start: set_percentage only for progress > 0) or
// the final word
static std::string notification_bar(const UploadJob &j)
{
    if (j.state == "completed") return _u8L("COMPLETED");
    if (j.state == "error") return _u8L("ERROR");
    if (j.state == "cancelled") return _u8L("CANCELED");
    const float pct = j.progress / 100.f;
    char buf[256];
    snprintf(buf, sizeof(buf), _u8L("%d%% - %.2f of %.2fMB uploaded").c_str(), (int) (pct * 100), j.size_mb * pct, j.size_mb);
    return buf;
}

static json jobs_json()
{
    json a = json::array();
    for (size_t i = 0; i < g_jobs.size(); ++i) {
        const UploadJob &j = g_jobs[i];
        const bool can_cancel = job_can_cancel(j);
        a.push_back({{"id", i}, {"number", std::to_string(i + 1)}, {"host", j.host}, {"file", j.file}, {"size", j.size},
                     {"status", j.status}, {"error", j.error}, {"message", j.error}, {"progress", j.progress}, {"state", j.state},
                     {"can_cancel", can_cancel}, {"can_show_error", j.state == "error"},
                     // PrintHostUploadNotification::get_upload_job_text, render_bar, render_cancel_button's tooltip
                     {"notification", {{"text", j.file + " -> " + j.host}, {"bar", notification_bar(j)}, {"cancel", can_cancel},
                                       {"cancel_tip", _u8L("Cancel upload") + " " + Slic3r::GUI::shortkey_ctrl_prefix() + "T"}}}});
    }
    return a;
}

// GUI::show_error = ErrorDialog: "<app> error" title, "<app> has encountered an error" heading, the bare message
static json error_dialog_json(const std::string &message)
{
    return {{"title", (boost::format(_u8L("%s error")) % SLIC3R_APP_FULL_NAME).str()},
            {"heading", (boost::format(_u8L("%s has encountered an error")) % SLIC3R_APP_FULL_NAME).str()},
            {"message", message}};
}

// `error_message`: PrintHostQueueDialog::on_error's show_error popup, once, with the job's error transition
static void jobs_changed(size_t id, const std::string &error_message = {})
{
    json e;
    {
        std::lock_guard<std::mutex> l(g_jobs_mutex);
        e = {{"jobs", jobs_json()}, {"id", id}};
    }
    if (!error_message.empty()) e["error_dialog"] = error_dialog_json(error_message);
    Host::event("upload_queue", e);
}

static PrintHostQueueDialog &queue_dialog()
{
    static PrintHostQueueDialog dlg;
    return dlg;
}

static PrintHostJobQueue &job_queue()
{
    static PrintHostJobQueue queue(&queue_dialog());
    return queue;
}

} // namespace orca

namespace Slic3r { namespace GUI {

// PrintHostQueueDialog::append_job
void PrintHostQueueDialog::append_job(const PrintHostJob &job)
{
    orca::UploadJob j;
    j.host   = job.printhost->get_host();
    j.file   = job.upload_data.upload_path.string();
    j.status = _u8L("Queued");
    boost::system::error_code ec;
    boost::uintmax_t size_i = boost::filesystem::file_size(job.upload_data.source_path, ec);
    std::stringstream stream;
    if (ec)
        stream << "unknown";
    else
        stream << std::fixed << std::setprecision(2) << ((float)size_i / 1024 / 1024) << "MB";
    j.size    = stream.str();
    j.size_mb = ec ? 0.f : (float) size_i / 1024 / 1024;
    size_t id;
    {
        std::lock_guard<std::mutex> l(orca::g_jobs_mutex);
        orca::g_jobs.push_back(j);
        id = orca::g_jobs.size() - 1;
    }
    orca::jobs_changed(id);
}

// on_progress / on_error / on_cancel (on_info is commented out upstream)
void PrintHostQueueDialog::ProcessEvent(wxEvent &event)
{
    auto &evt = static_cast<Event &>(event);
    std::string error_message;
    {
        std::lock_guard<std::mutex> l(orca::g_jobs_mutex);
        if (evt.job_id >= orca::g_jobs.size()) return;
        orca::UploadJob &j = orca::g_jobs[evt.job_id];
        if (evt.GetEventType() == EVT_PRINTHOST_PROGRESS) {
            if (evt.progress < 100) {
                j.state    = "progress";
                j.status   = _u8L("Uploading");
                j.progress = evt.progress;
            } else {
                j.state    = "completed";
                j.status   = _u8L("Completed");
                j.progress = 100;
            }
        } else if (evt.GetEventType() == EVT_PRINTHOST_ERROR) {
            j.state    = "error";
            j.status   = _u8L("Error");
            j.progress = 0;
            j.error    = format_wxstr("%1%\n%2%", _L("Error uploading to print host") + ":", evt.status);
            error_message = j.error;
        } else if (evt.GetEventType() == EVT_PRINTHOST_CANCEL) {
            j.state    = "cancelled";
            j.status   = _u8L("Canceled");
            j.progress = 0;
        } else
            return;
    }
    orca::jobs_changed(evt.job_id, error_message);
}

}} // namespace Slic3r::GUI

namespace orca {

// MainFrame::available_print_actions for third-party printers (the Bambu network actions are not part of the app)
static std::vector<std::pair<std::string, std::string>> print_actions(const DynamicPrintConfig &cfg)
{
    std::vector<std::pair<std::string, std::string>> actions;
    actions.push_back({"send_gcode", _u8L_CONTEXT("Print", "Verb")});
    const auto *use_3mf_opt = cfg.option<ConfigOptionBool>("use_3mf");
    if (use_3mf_opt != nullptr && use_3mf_opt->value)
        actions.push_back({"export_sliced_file", _u8L("Export plate sliced file")});
    actions.push_back({"export_gcode", _u8L("Export G-code file")});
    return actions;
}

// Plater::on_config_change (third-party branch) -> MainFrame::set_print_button_to_default: Export plate sliced file with
// "Support 3MF as gcode" (use_3mf), else Export G-code file; Print (send_gcode) once the printer has a host
static std::string default_print_action(DynamicPrintConfig &cfg)
{
    const auto *use_3mf_opt = cfg.option<ConfigOptionBool>("use_3mf");
    std::string type = use_3mf_opt != nullptr && use_3mf_opt->value ? "export_sliced_file" : "export_gcode";
    if (!PrintHost::get_print_host_webui(&cfg).empty()) type = "send_gcode";
    return type;
}

// MainFrame::get_remembered_print_select: only with the "Remember last print action" preference, and only an action the
// current printer offers
static std::string remembered_print_action(const DynamicPrintConfig &cfg)
{
    AppConfig &ac = *Core::get().app_config;
    if (!ac.get_bool("remember_print_action")) return {};
    const std::string saved = ac.get("last_print_action");
    if (saved.empty()) return {};
    for (const auto &[key, label] : print_actions(cfg))
        if (key == saved) return saved;
    return {};
}

// MainFrame::load_printer_url: the web UI of the printer's host for the Device tab
static json device_state(const json &a)
{
    Core &core = Core::get();
    PresetBundle &preset_bundle = *core.preset_bundle;
    auto cfg = preset_bundle.printers.get_edited_preset().config;
    std::string url = device_page_url(cfg, a.value("reload", false));
    std::string apikey;
    const auto host_type = cfg.option<ConfigOptionEnum<PrintHostType>>("host_type")->value;
    if (cfg.has("printhost_apikey") && host_type != htSimplyPrint)
        apikey = cfg.opt_string("printhost_apikey");

    json actions = json::array();
    for (const auto &[key, label] : print_actions(cfg)) actions.push_back({{"key", key}, {"label", label}});
    // MainFrame::set_print_button_to_default: the remembered action wins over the computed default
    const std::string def = default_print_action(cfg), remembered = remembered_print_action(cfg);
    json info = device_page_info(cfg);
    std::lock_guard<std::mutex> l(g_jobs_mutex);
    return {{"url", url}, {"apikey", apikey}, {"page", info}, {"actions", actions}, {"jobs", jobs_json()},
            {"default", def}, {"selected", remembered.empty() ? def : remembered}, {"remembered", !remembered.empty()},
            {"no_url", _u8L("Please set the printer's host in the connection settings (the button next to the printer) to see its web interface here.")}};
}

// MainFrame::select_print_action: a pick from the print button's dropdown; remember_print_select stores it when the
// "Remember last print action" preference is on (saved now: the desktop's autosave has no counterpart on a tablet)
static json print_action_select(const json &a)
{
    auto cfg = Core::get().preset_bundle->printers.get_edited_preset().config;
    const std::string key = a.at("key").get<std::string>();
    std::string label;
    for (const auto &[k, l] : print_actions(cfg))
        if (k == key) label = l;
    if (label.empty()) throw CommandError("print action not offered for this printer: " + key);
    AppConfig &ac = *Core::get().app_config;
    const bool remember = ac.get_bool("remember_print_action");
    if (remember) {
        ac.set("last_print_action", key);
        ac.save();
    }
    return {{"selected", key}, {"label", label}, {"stored", remember}};
}

// PrintHostSendDialog::m_valid_suffix of the last send_prepare: printhost.send checks the filename against it (2.5.1
// validate_path); a queued send clears it (the host tests send without a prepare)
static std::string g_send_valid_suffix;

// The storage the send dialog opens on. Not as the desktop, which takes the remembered one from any printer, else the first
// the printer lists: Moonraker lists its writable `config` folder before `gcodes`, and Klipper prints from `gcodes` only.
// So a Moonraker printer always opens on `gcodes`, and a remembered storage counts only where this printer has it.
static std::string default_storage(const wxArrayString &names, const std::string &recent, bool moonraker)
{
    const auto listed = [&names](const std::string &n) { return names.Index(n) >= 0; };
    if (moonraker && listed("gcodes")) return "gcodes";
    return !recent.empty() && listed(recent) ? recent : std::string(names.front());
}

// Plater::send_gcode_legacy, up to the dialog: the default name, Repetier's groups, PrusaLink's storages. The host
// queries run in a thread (the desktop blocks with a busy cursor); the dialog's data comes as "printhost_send".
static json send_prepare(const json &a)
{
    Core &core = Core::get();
    Plater &p = Plater::get();
    DynamicPrintConfig *physical_printer_config = &core.preset_bundle->printers.get_edited_preset().config;
    if (p.model().objects.empty()) return nullptr;
    auto printhost = std::shared_ptr<PrintHost>(PrintHost::get_print_host(physical_printer_config));
    if (!printhost) return nullptr;

    const int  plate   = a.value("plate", p.current_plate);
    const auto *use_3mf_opt = physical_printer_config->option<ConfigOptionBool>("use_3mf");
    const bool use_3mf = use_3mf_opt != nullptr && use_3mf_opt->value;
    PlateSlice *ps = Slicer::get().current(plate);   // round 5b: never a result older than the plate's last change
    if (!ps) throw CommandError(_u8L("The plate is not sliced"));

    // output_filepath_for_project: the project name through the filename format
    fs::path default_output_file;
    try {
        const std::string project = p.project_name.empty() ? std::string("Untitled") : p.project_name;
        default_output_file = ps->print->output_filepath("", project);
    } catch (const std::exception &ex) {
        throw CommandError(ex.what());
    }
    default_output_file = fs::path(Slic3r::fold_utf8_to_ascii(default_output_file.filename().string()));
    if (use_3mf) default_output_file.replace_extension(".gcode.3mf");

    AppConfig *app_config = core.app_config.get();
    const std::string recent_path0 = app_config->get("recent", "printhost_path");
    const std::string recent_group = app_config->get("recent", "printhost_group");
    const std::string recent_storage = app_config->get("recent", "printhost_storage");
    const bool switch_tab = app_config->get_bool("open_device_tab_post_upload");
    const PrintHostPostUploadActions post_actions = printhost->get_post_upload_actions();
    const SendExtrasInput extras_in = send_extras_input(physical_printer_config, plate);

    // PrintHostSendDialog::init: the recent folder + the default name, and its suffix
    std::string recent_path = recent_path0;
    if (!recent_path.empty() && recent_path.back() != '/') recent_path += '/';
    recent_path += default_output_file.filename().string();
    std::string valid_suffix;
    if (size_t extension_start = recent_path.find_last_of('.'); extension_start != std::string::npos)
        valid_suffix = recent_path.substr(extension_start);
    g_send_valid_suffix = valid_suffix;

    std::thread([printhost, recent_path, valid_suffix, recent_group, recent_storage, switch_tab, post_actions, plate, extras_in]() {
        json e;
        try {
            wxArrayString groups;
            printhost->get_groups(groups);
            wxArrayString storage_paths, storage_names;
            printhost->get_storage(storage_paths, storage_names);

            e = {{"plate", plate},
                 {"title", _u8L("Send G-code to printer host")},
                 {"message", _u8L("Upload to Printer Host with the following filename:")},
                 {"filename", recent_path},
                 {"dir_hint", _u8L("Use forward slashes ( / ) as a directory separator if needed.")},
                 {"valid_suffix", valid_suffix},
                 {"switch_label", _u8L("Switch to Device tab after upload.")},
                 {"switch", switch_tab},
                 {"upload", _u8L("Upload")},
                 {"cancel", _u8L("Cancel")}};
            if (!groups.empty()) {
                e["group_label"] = _u8L("Group");
                e["groups"]      = json(std::vector<std::string>(groups.begin(), groups.end()));
                e["group"]       = recent_group.empty() ? std::string(groups.front()) : recent_group;
            }
            if (storage_names.size() > 1) {
                e["storage_label"] = _u8L("Upload to storage") + ":";
                e["storage_names"] = json(std::vector<std::string>(storage_names.begin(), storage_names.end()));
                e["storage_paths"] = json(std::vector<std::string>(storage_paths.begin(), storage_paths.end()));
                e["storage"]       = default_storage(storage_names, recent_storage, extras_in.host_type == int(htMoonraker));
            } else if (storage_names.size() == 1) {
                e["storage_info"]   = _u8L("Upload to storage") + ": " + std::string(storage_names.front());
                e["storage_preset"] = std::string(storage_paths.front());
            }
            // Elegoo / Creality / Flashforge: their dialog's own options
            const json extras = send_extras(extras_in, printhost.get());
            if (!extras.empty()) e["extras"] = extras;
            // the Upload and Print button; ElegooPrintHostSendDialog has only its check box
            if (post_actions.has(PrintHostPostUploadAction::StartPrint) && !extras.contains("elegoo")) e["upload_print"] = _u8L("Upload and Print");
        } catch (const std::exception &ex) {
            e = {{"error", ex.what()}};
        }
        Host::event("printhost_send", e);
    }).detach();
    // CrealityPrintHostSendDialog shows this until the read of the printer ends (the event above)
    if (extras_in.host_type == int(htCrealityPrint))
        return {{"started", true}, {"reading", _u8L("Reading the printer's filament slots...")}};
    return {{"started", true}};
}

// the dialog's OK (PrintHostSendDialog::EndModal + the rest of send_gcode_legacy) and
// BackgroundSlicingProcess::prepare_upload: a copy of the plate's G-code (or the plate's .gcode.3mf) is queued
static json send(const json &a)
{
    Core &core = Core::get();
    Plater &p = Plater::get();
    DynamicPrintConfig *physical_printer_config = &core.preset_bundle->printers.get_edited_preset().config;
    PrintHostJob upload_job(physical_printer_config);
    if (upload_job.empty()) return nullptr;
    const auto *use_3mf_opt = physical_printer_config->option<ConfigOptionBool>("use_3mf");
    const bool  use_3mf = use_3mf_opt != nullptr && use_3mf_opt->value;
    const int   plate = a.value("plate", p.current_plate);
    PlateSlice *ps = Slicer::get().current(plate);   // round 5b: never a result older than the plate's last change
    if (!ps) throw CommandError(_u8L("The plate is not sliced"));

    const std::string filename = str_arg(a, "filename");
    // PrintHostSendDialog's Upload button: validate_path (case ignored); No keeps the dialog open
    if (!boost::algorithm::iends_with(filename, g_send_valid_suffix)) {
        Slic3r::GUI::MessageDialog msg_wingow(nullptr, from_u8(Slic3r::format(_u8L("Upload filename doesn't end with \"%s\". Do you wish to continue?"), g_send_valid_suffix)),
                                              wxString(SLIC3R_APP_NAME), wxYES | wxNO);
        if (msg_wingow.ShowModal() == wxID_NO) return {{"cancelled", true}, {"keep_open", true}};
    }
    // FlashforgePrintHostSendDialog::validate_before_close (show_error); the dialog stays open
    if (const std::string err = send_extras_check(a); !err.empty()) {
        Slic3r::GUI::MessageDialog msg(nullptr, from_u8(err), from_u8(error_dialog_json("")["title"].get<std::string>()), wxOK | wxICON_ERROR);
        msg.ShowModal();
        return {{"cancelled", true}, {"keep_open", true}};
    }
    // PrintHostSendDialog::EndModal: the recent folder, group and storage
    AppConfig *app_config = core.app_config.get();
    {
        std::string path = filename;
        const size_t last_slash = path.rfind('/');
        path = last_slash == std::string::npos ? std::string() : path.substr(0, last_slash + 1);
        app_config->set("recent", "printhost_path", path);
        if (a.contains("group")) app_config->set("recent", "printhost_group", a.value("group", ""));
        if (a.contains("storage_name")) app_config->set("recent", "printhost_storage", a.value("storage_name", ""));
    }
    const bool switch_tab = a.value("switch", false);
    app_config->set_bool("open_device_tab_post_upload", switch_tab);
    upload_job.switch_to_device_tab    = switch_tab;
    upload_job.upload_data.upload_path = filename;
    const std::string action = a.value("action", "upload");
    upload_job.upload_data.post_action = action == "print" ? PrintHostPostUploadAction::StartPrint : PrintHostPostUploadAction::None;
    upload_job.upload_data.group       = a.value("group", "");
    upload_job.upload_data.storage     = a.value("storage", "");
    upload_job.upload_data.use_3mf     = use_3mf;
    bool start_print = upload_job.upload_data.post_action == PrintHostPostUploadAction::StartPrint;
    send_extras_apply(a, upload_job.upload_data.extended_info, start_print);
    upload_job.upload_data.post_action = start_print ? PrintHostPostUploadAction::StartPrint : PrintHostPostUploadAction::None;
    if (use_3mf) upload_job.upload_data.extended_info["plateindex"] = std::to_string(plate + 1);

    // Show "Is printer clean" dialog for PrusaConnect - Upload and print.
    if (std::string(upload_job.printhost->get_name()) == "PrusaConnect" && upload_job.upload_data.post_action == PrintHostPostUploadAction::StartPrint) {
        Slic3r::GUI::MessageDialog dlg(nullptr, _L("Is the printer ready? Is the print sheet in place, empty and clean?"), _L("Upload and Print"), wxOK | wxCANCEL);
        if (dlg.ShowModal() != wxID_OK) return {{"cancelled", true}};
    }

    fs::path source_path = fs::path(temporary_dir()) / fs::unique_path("." SLIC3R_APP_KEY ".upload.%%%%-%%%%-%%%%-%%%%");
    if (use_3mf) {
        // Plater::send_gcode: the plate as a .gcode.3mf
        source_path.replace_extension(".3mf");
        export_3mf_file(source_path.string(), SaveStrategy::Silence | SaveStrategy::SkipModel | SaveStrategy::WithGcode | SaveStrategy::SkipAuxiliary, plate);
    } else {
        std::string error_message;
        if (copy_file(ps->gcode_path, source_path.string(), error_message) != SUCCESS)
            throw CommandError(_u8L("Copying of the temporary G-code to the output G-code failed."));
        upload_job.upload_data.upload_path = ps->print->print_statistics().finalize_output_path(upload_job.upload_data.upload_path.string());
        // T78, as BackgroundSlicingProcess::prepare_upload: the plugins edit this copy in place (BBL printers: done when slicing)
        if (!ps->print->is_BBL_printer()) {
            std::string copy = source_path.string(), name = upload_job.upload_data.upload_path.string();
            if (run_post_process_scripts(copy, false, upload_job.printhost->get_name(), name, ps->print->full_print_config()))
                upload_job.upload_data.upload_path = name;
        }
    }
    upload_job.upload_data.source_path = source_path;
    const std::string host = upload_job.printhost->get_host();
    job_queue().enqueue(std::move(upload_job));
    g_send_valid_suffix.clear();
    return {{"status", (boost::format(_utf8(L("Scheduling upload to `%1%`. See Window -> Print Host Upload Queue"))) % host).str()}};
}

// the dialog's "Cancel selected" and the notification's cancel button: only a queued or uploading job
static json upload_cancel(const json &a)
{
    const size_t id = a.at("id").get<size_t>();
    {
        std::lock_guard<std::mutex> l(g_jobs_mutex);
        if (id >= g_jobs.size() || !job_can_cancel(g_jobs[id])) return {{"result", false}};
    }
    job_queue().cancel(id);
    return {{"result", true}};
}

// PrintHostQueueDialog (Window -> Print Host Upload Queue, shortcut print_host_queue): its title, columns and buttons;
// "Show error message" shows the row's `message` with error_title / error_heading (GUI::show_error)
static json upload_dialog(const json &)
{
    const json err = error_dialog_json("");
    json r = {{"title", _u8L("Print host upload queue")},
              {"columns", {_u8L("ID"), _u8L("Progress"), _u8L("Status"), _u8L("Host"), _u8L_CONTEXT("Size", "OfFile"), _u8L("Filename"), _u8L("Message")}},
              {"buttons", {{"cancel", _u8L("Cancel selected")}, {"show_error", _u8L("Show error message")}, {"close", _u8L("Close")}}},
              {"error_title", err["title"]}, {"error_heading", err["heading"]}};
    std::lock_guard<std::mutex> l(g_jobs_mutex);
    r["jobs"] = jobs_json();
    return r;
}

static json upload_jobs(const json &)
{
    std::lock_guard<std::mutex> l(g_jobs_mutex);
    return jobs_json();
}

static Commands reg({
    {"device.state", device_state},
    {"print_action.select", print_action_select},
    {"printhost.send_prepare", send_prepare},
    {"printhost.send", send},
    {"upload.cancel", upload_cancel},
    {"upload.jobs", upload_jobs},
    {"upload.dialog", upload_dialog},
});

} // namespace orca
