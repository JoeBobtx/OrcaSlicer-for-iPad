// The OrcaCloud account: GUI_App::on_init_network's NetworkAgent with the OrcaCloud service agent, the login dialog
// (ZUserLogin's page commands, compiled from upstream), the loopback server of the browser sign-in (HttpServer), the
// login handling (on_user_login_handle), logout, the user preset folder and the user preset / subscribed bundle sync
// (GUI_App's functions compiled from upstream on a stand-in app, CloudApp).
#include <array>
#include <atomic>
#include <chrono>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <regex>
#include <set>
#include <string>
#include <thread>
#include <unordered_set>
#include <vector>

#include <boost/algorithm/string.hpp>
#include <boost/asio.hpp>
#include <boost/filesystem.hpp>
#include <boost/log/trivial.hpp>
#include <boost/nowide/cstdio.hpp>
#include <boost/optional/optional_io.hpp>
#include <boost/nowide/fstream.hpp>
#include <boost/thread.hpp>

#include "Core.hpp"
#include "Host.hpp"
#include "wx/msgdlg.h"
#include "Plater.hpp"
#include "libslic3r/AppConfig.hpp"
#include "libslic3r/InstanceLock.hpp"
#include "libslic3r/Preset.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/Semver.hpp"
#include "libslic3r/Thread.hpp"
#include "libslic3r/Utils.hpp"
#include "libslic3r/format.hpp"
#include "slic3r/GUI/GUI.hpp"
#include "slic3r/GUI/GUI_App.hpp"
#include "slic3r/GUI/HttpServer.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/MsgDialog.hpp"
#include "slic3r/Utils/CloudDeleteQueue.hpp"
#include "slic3r/Utils/CloudProvider.hpp"
#include "slic3r/Utils/Http.hpp"
#include "slic3r/Utils/NetworkAgent.hpp"
#include "slic3r/Utils/OrcaCloudServiceAgent.hpp"
#include "wx/utils.h"

namespace orca {
std::string preferred_language(const std::string &device);
extern std::string g_open_url_purpose;   // iOS: Device.cpp's wxLaunchDefaultBrowser adds it to open_url
std::string login_failure_text();         // iOS: the reason a sign-in failed (below)
}

namespace Slic3r { namespace GUI {

namespace fs = boost::filesystem;
using json = nlohmann::json;
using namespace std::chrono_literals;

namespace cloud {

// ---- wx and GUI stand-ins the extracted bodies use
struct wxEvtHandler {};
struct wxCommandEvent;
// EVT_UPDATE_BUNDLE_COMPLETE to the bundle dialog: the app's page re-reads its list on its own
inline void wxQueueEvent(void *, wxCommandEvent *evt);
template<class... A> wxString format_wxstr(const wxString &f, A &&...a) { return wxString(Slic3r::format(f.ToStdString(), std::forward<A>(a)...)); }
inline void show_error(void *, const wxString &msg)
{
    orca::Host::event("info_dialog", {{"title", _u8L("Error")}, {"text", msg.ToStdString()}});
}
enum { EVT_HTTP_ERROR = 1, EVT_UPDATE_BUNDLE_COMPLETE, EVT_UPDATE_PRESET_BUNDLE };
struct wxCommandEvent
{
    explicit wxCommandEvent(int type = 0) : type(type) {}
    int      type, m_int{0};
    wxString m_str;
    int      GetInt() const { return m_int; }
    wxString GetString() const { return m_str; }
    void     SetInt(int i) { m_int = i; }
    void     SetString(const wxString &s) { m_str = s; }
};

// wxProgressDialog of a manual sync: the app's progress line
inline void wxQueueEvent(void *, wxCommandEvent *evt) { delete evt; }

struct ProgressDialog
{
    ProgressDialog(const wxString &title, const wxString &msg, int, void *, int) { Update(0, msg); }
    bool Update(int percent, const wxString &msg = wxString())
    {
        orca::Host::event("progress", {{"text", msg.ToStdString()}, {"percent", percent}});
        return true;
    }
    bool WasCanceled() const { return false; }
    void Destroy() { orca::Host::event("progress", {{"text", ""}, {"percent", 100}}); delete this; }
};
enum { wxPD_AUTO_HIDE = 1, wxPD_APP_MODAL = 2, wxPD_CAN_ABORT = 4 };
struct wxBusyCursor {};

// iOS: the core has no ask API (a YES/NO dialog gets No). The app confirms a force push itself before cloud.conflict,
// and the core's own question then takes that answer.
int g_preanswer = 0;
struct MessageDialog : Slic3r::GUI::MessageDialog
{
    using Slic3r::GUI::MessageDialog::MessageDialog;
    int ShowModal()
    {
        if (const int answer = std::exchange(g_preanswer, 0)) return answer;
        return Slic3r::GUI::MessageDialog::ShowModal();
    }
};

enum class NotificationType { CustomNotification, BBLUserPresetExceedLimit };
struct NotificationManager
{
    enum class NotificationLevel { RegularNotificationLevel };
    void push_notification(NotificationType, NotificationLevel, const std::string &text) { orca::Host::event("toast", {{"text", text}}); }
    void push_notification(NotificationType type)
    {
        if (type == NotificationType::BBLUserPresetExceedLimit)
            orca::Host::event("toast", {{"text", _u8L("The number of user presets cached in the cloud has exceeded the upper limit, newly created user presets can only be used locally.")}});
    }
    void push_notification(const std::string &text) { orca::Host::event("toast", {{"text", text}}); }
    void close_notification_of_type(NotificationType) {}
    void push_hint_notification(bool) {}
    // a sync conflict: the app shows the text with Pull / Force push (Delete for a tombstone)
    template<class Pull, class Push> void push_orca_sync_conflict_notification(const std::string &text, int code, Pull pull, Push push);
};

struct Sidebar { void update_all_preset_comboboxes() {} void update_presets(Preset::Type) {} };
struct CloudPlater
{
    NotificationManager  m_notifications;
    Sidebar              m_sidebar;
    NotificationManager *get_notification_manager() { return &m_notifications; }
    Sidebar             &sidebar() { return m_sidebar; }
    void                 normalize_bed_types(bool) {}
};
void emit_bundles_if_changed();   // iOS: cloud_bundles once per change of the subscribed bundles (below)
struct CloudMainFrame
{
    // MainFrame::update_side_preset_ui: the sidebar and the tabs follow the presets. iOS: a bundle update or removal
    // ends here too (on the engine thread, after the sync thread's pass), so the bundle list is checked as well
    void update_side_preset_ui()
    {
        orca::Host::event("presets", orca::Core::get().call("presets.state", json::object()));
        emit_bundles_if_changed();
    }
};
struct CloudTab { void reload_config() {} void update_changed_ui() {} };
struct ImGuiState { bool display_initialized() const { return true; } };

struct PluginManager
{
    static PluginManager &instance() { static PluginManager m; return m; }
    void unload_cloud_plugins() {}
    void clear_cloud_plugin_metadata() {}
    void set_cloud_user(const std::string &) {}
    void fetch_plugins_from_cloud(std::vector<std::string> * = nullptr, std::vector<std::string> * = nullptr) {}
};
// WebViewPanel: the home page gets its scripts through run_script; its OrcaCloud pane is the app's
bool g_cloud_pane_open = false;
struct WebViewPanel
{
    static WebViewPanel *if_built() { static WebViewPanel p; return &p; }
    void SetLoginPanelVisibility(bool) {}
    // an explicit sign-out ends the pane's own web session (the sign-out page, then its stored data)
    void cloud_signed_out(const wxString &url) { orca::Host::event("cloud_pane", {{"signout", url.ToStdString()}}); }
    bool cloud_mode_active() const { return g_cloud_pane_open; }
    void set_cloud_mode(bool on, const wxString &url = wxString(), const wxString & = wxString())
    {
        if (on) orca::Host::event("cloud_pane", {{"seed", url.ToStdString()}});
    }
};
struct DeviceManager { void clean_user_info(bool) {} };
struct PluginsDialog { void update_plugin_dialog_ui() {} };

enum ActionButtons { KEEP = 1, SAVE = 2 };

static std::mutex conflict_ids_mutex;
static std::mutex mutex_delete_cache_presets;

// the GUI_App the extracted bodies run on
struct CloudApp
{
    NetworkAgent                                      *m_agent{nullptr};
    PresetBundle                                      *preset_bundle{nullptr};
    AppConfig                                         *app_config{nullptr};
    CloudMainFrame                                     m_mainframe;
    CloudMainFrame                                    *mainframe{&m_mainframe};
    CloudPlater                                        m_plater;
    CloudPlater                                       *plater_{&m_plater};
    CloudPlater                                       *plater() { return plater_; }
    std::vector<CloudTab *>                            tabs_list;
    ImGuiState                                         m_imgui;
    ImGuiState                                        *imgui() { return &m_imgui; }
    void                                              *m_preset_bundle_dlg{nullptr};
    PluginsDialog                                     *m_plugins_dlg{nullptr};
    DeviceManager                                     *m_device_manager{nullptr};

    // the sync thread's state (GUI_App members)
    std::shared_ptr<int>                               m_user_sync_token;
    boost::thread                                      m_sync_update_thread;
    std::atomic<bool>                                  m_user_preset_pull_pending{false};
    std::atomic<bool>                                  m_sync_user_presets_now{false};
    bool                                               m_sync_user_preset_dlg_active{false};
    std::atomic<bool>                                  m_restart_sync_pending{false};
    std::vector<std::string>                           m_pending_conflict_setting_ids;
    std::array<bool, 6>                                m_create_preset_blocked{false, false, false, false, false, false};
    std::chrono::steady_clock::time_point              m_last_401_error_time{};
    bool                                               m_show_http_error_msgdlg{false};
    std::atomic<bool>                                  m_migration_retry_pending{false};
    bool                                               m_legacy_filament_check_due{false};
    std::map<std::string, std::string>                 need_delete_presets;
    std::map<std::string, std::map<std::string, std::set<std::string>>> need_add_vendors;
    std::map<std::string, std::string>                 need_add_filaments;
    struct { std::string version_str, description, url; bool force_upgrade{false}; } privacy_version_info;
    uint64_t                                           m_cloud_handoff_gen{0};
    std::string                                        m_cloud_handoff_state;
    CloudDeleteQueue                                   m_cloud_delete_queue;                 // iOS: GUI_App's since 2.5.0-rc
    boost::thread                                      m_startup_cloud_plugin_fetch_thread;  // iOS: never started (no plugins)

    bool m_is_closing{false};
    bool is_closing() const { return m_is_closing; }
    NetworkAgent *getAgent() { return m_agent; }
    void start_http_server(int port, const std::string &provider) { GUI::wxGetApp().start_http_server(port, provider); }
    void handle_script_message(std::string msg, const std::string &provider) { GUI::wxGetApp().handle_script_message(msg, provider); }
    void request_user_login(int online_login, const std::string &provider) { GUI::wxGetApp().request_user_login(online_login, provider); }
    void CallAfter(std::function<void()> fn) { orca::Core::call_after(std::move(fn)); }
    template<class... A> void Bind(A &&...) {}
    void run_script(const wxString &js) { orca::Host::event("home_script", {{"script", js.ToStdString()}}); }
    std::string get_printer_cloud_provider() const { return ORCA_CLOUD_PROVIDER; }
    void check_legacy_user_filament_presets(bool by_user) { orca::Core::get().call("presets.migrate_legacy", {{"by_user", by_user}}); }
    bool check_and_keep_current_preset_changes(const wxString &, const wxString &, int, bool *transfer = nullptr)
    {
        if (transfer) *transfer = false;
        return true;
    }
    void on_check_privacy_update(wxCommandEvent &) {}

    // compiled from upstream (GUI_App.cpp)
    void on_http_error(wxCommandEvent &evt);
    void enable_user_preset_folder(bool enable);
    bool check_privacy_update();
    bool reload_settings();
    void remove_user_presets();
    bool maybe_migrate_user_presets_on_login();
    bool check_preset_parent_available(const std::pair<std::string, std::map<std::string, std::string>> &preset_data);
    void add_pending_vendor_preset(const std::pair<std::string, std::map<std::string, std::string>> &preset_data);
    void load_pending_vendors();
    void sync_preset(Preset *preset, bool force = false);
    void update_single_bundle(wxCommandEvent &evt);
    int  sync_bundle(std::string bundle_id, std::string version);
    void check_bundle_updates();
    bool unsubscribe_bundle(const std::string &id);
    void start_sync_user_preset(bool with_progress_dlg = false);
    void stop_sync_user_preset();
    void restart_sync_user_preset();
    void force_push_conflicting_preset(const std::string &setting_id);
    void process_delete_presets();
    void delete_preset_from_cloud(const Preset &preset);   // iOS: 2.5.0-rc signature (CloudDeleteQueue)
    void scan_orphaned_info_files();
    void request_user_logout(const std::string &provider = ORCA_CLOUD_PROVIDER, bool user_initiated = false);
    void get_login_info(const std::string &provider = ORCA_CLOUD_PROVIDER);
    void post_logout_to_webview(const std::string &provider);

    // iOS: the sync's gates and state, called from the extracted bodies (AndroidCoreGenerated.cmake --sub): the
    // pull-only mode skips every upload and cloud delete; cloud.sync_status and cloud_sync report the phase and counts
    void sync_phase(const char *phase);
    void sync_tick();
    void note_pulled(const std::map<std::string, std::string> &info);
    void sync_pulled(bool ok);
    void sync_preset_gated(Preset *preset, bool force);
    void process_delete_presets_gated();
    void hold_back_cloud(std::map<std::string, std::map<std::string, std::string>> &cloud);   // iOS: before the pulled presets are merged
    bool force_push_local(const std::string &type, const std::string &name, const std::string &setting_id);
    void after_logout();   // iOS: every logout, the user's or the core's own (expired login, 401): reset and tell the app
};

CloudApp &app()
{
    static CloudApp a;
    return a;
}
NetworkAgent *g_agent_ptr();   // iOS: the shared agent (defined after namespace cloud)
// the extracted bodies reach the app through wxGetApp() too
inline CloudApp &wxGetApp() { return app(); }

// the OrcaCloud agent behind the shared NetworkAgent (GUI_App.cpp)
static std::shared_ptr<OrcaCloudServiceAgent> get_orca_cloud_agent(NetworkAgent *agent)
{
    return agent ? std::dynamic_pointer_cast<OrcaCloudServiceAgent>(agent->get_cloud_agent()) : nullptr;
}

// iOS: the open sync conflicts (cloud.sync_status), and the preset name of the 409 being handled
struct ConflictInfo
{
    int         code{0};
    std::string name, text;
    json        actions;
    unsigned    run{0};                   // the sync run that last told the app
    std::string keep_key, keep_version;   // Download only: the cloud version a "keep" answer covers
};
std::map<int, ConflictInfo> g_conflicts;
std::string                 g_conflict_name;
std::atomic<unsigned>       g_sync_run{0};
std::atomic<bool>           g_restart_dropped{false};   // the sync was turned off while a restart waits for the old thread: it must not start
std::atomic<bool>           g_merged{false};   // this run's pull is merged: cloud deletes wait for it (hold_back_cloud drops some)
// iOS: presets whose conflict was answered Pull (take the cloud copy) or Delete, for the next pull only
std::set<std::string>       g_take_cloud, g_delete_local;

json conflict_json(int id, const ConflictInfo &c)
{
    return {{"id", id}, {"code", c.code}, {"name", c.name}, {"text", c.text}, {"actions", c.actions}};
}

// iOS: one open conflict per preset, since the pull and a push can both find it. The app hears of it once per sync run,
// or when its choices change
void open_conflict(ConflictInfo c, std::function<bool(void *)> pull, std::function<bool(void *)> push);

// GUI_App::handle_http_error: the error is handled on the UI thread
void handle_http_error(unsigned int status, std::string body, const std::string &provider)
{
    json evt_data;
    evt_data["body"]     = body;
    evt_data["provider"] = provider;
    // iOS: a body that is not UTF-8 (a proxy's error page) must not throw here, on the request's thread
    const std::string s  = evt_data.dump(-1, ' ', false, json::error_handler_t::replace);
    orca::Core::call_after([status, s, body] {
        // iOS: the name sync_push adds to a conflict's body, for cloud.sync_status
        const json j = json::parse(body, nullptr, false);
        g_conflict_name = j.is_object() && j.contains("name") && j["name"].is_string() ? j["name"].get<std::string>() : std::string();
        wxCommandEvent evt(EVT_HTTP_ERROR);
        evt.SetInt(int(status));
        evt.SetString(wxString(s));
        app().on_http_error(evt);
    });
}

// the sync conflict notification's two actions, run when the app answers ("cloud.conflict")
std::map<int, std::pair<std::function<bool(void *)>, std::function<bool(void *)>>> &conflict_actions()
{
    static std::map<int, std::pair<std::function<bool(void *)>, std::function<bool(void *)>>> m;
    return m;
}

template<class Pull, class Push>
void NotificationManager::push_orca_sync_conflict_notification(const std::string &text, int code, Pull pull, Push push)
{
    open_conflict({code, g_conflict_name, text, {code == -3 ? "delete" : "pull", "force_push"}},
                  [pull](void *h) { return pull(static_cast<wxEvtHandler *>(h)); }, [push](void *h) { return push(static_cast<wxEvtHandler *>(h)); });
}

void open_conflict(ConflictInfo c, std::function<bool(void *)> pull, std::function<bool(void *)> push)
{
    static int next_id = 0;
    auto       it      = std::find_if(g_conflicts.begin(), g_conflicts.end(), [&](const auto &o) { return !c.name.empty() && o.second.name == c.name; });
    const bool known   = it != g_conflicts.end();
    const int  id      = known ? it->first : ++next_id;
    c.run              = g_sync_run;
    const bool tell    = !known || it->second.run != c.run || it->second.actions != c.actions;
    conflict_actions()[id] = {std::move(pull), std::move(push)};
    g_conflicts[id]        = c;
    if (tell) orca::Host::event("cloud_conflict", conflict_json(id, c));
}

#include "slic3r/GUI/Cloud.inc"

// ---- the login dialog (ZUserLogin) on a stand-in: its page commands, the scripts it answers with, closed or not
#include "slic3r/GUI/Cloud.inc.fn"

struct wxWebViewEvent
{
    wxString m_str;
    wxString GetString() const { return m_str; }
};

struct ZUserLogin
{
    std::shared_ptr<ICloudServiceAgent> m_cloud_agent;
    std::string                         m_AutotestToken;
    int                                 m_loopback_port{0};
    std::vector<std::string>            m_scripts;
    bool                                m_closed{false};

    void RunScript(const wxString &js) { m_scripts.push_back(js.ToStdString()); }
    void EndModal(int) { m_closed = true; }
    void Close() { m_closed = true; }
    // the dialog's own CallAfter: after the current page command (its answer goes out with this message's scripts)
    void CallAfter(std::function<void()> fn) { fn(); }
    int  ensure_loopback_port();
    void OnScriptMessage(wxWebViewEvent &evt);
};

#include "slic3r/GUI/Cloud.inc.login"

} // namespace cloud

using cloud::app;

// ---- the GUI_App members upstream code outside this file reaches (HttpServer, the shim)
static std::unique_ptr<NetworkAgent> g_agent;
static HttpServer                    g_http_server;
static std::unique_ptr<cloud::ZUserLogin> g_login;

NetworkAgent *GUI_App::getAgent() { return g_agent.get(); }
NetworkAgent *cloud::g_agent_ptr() { return g_agent.get(); }
bool          GUI_App::is_user_login(const std::string &provider) { return g_agent && g_agent->is_user_login(provider); }
// iOS: GUI_App::CallAfter is defined in Core/src/PluginPresets.cpp
void          GUI_App::ShowUserLogin(bool show, const std::string &)
{
    // ZUserLogin::EndModal from the loopback server: the app closes the login page
    if (!show) orca::Host::event("cloud_login", {{"closed", true}, {"logged_in", GUI_App::is_user_login(ORCA_CLOUD_PROVIDER)}});
    else orca::Host::event("cloud_login", {{"open", true}});
}

// GUI_App::start_http_server
static void start_http_server(int port, const std::string &provider)
{
    static std::atomic<int> starts{0};
    const int this_start = ++starts;
    auto handler = [provider, this_start](const std::string &url) {
        auto response = HttpServer::auth_handle_request(url, provider);
        if (url_get_param(url, "code").empty()) return response;
        // iOS: a code that did not sign in (state mismatch, a failed exchange) ends the login too
        if (!(g_agent && g_agent->is_user_login(provider)))
            orca::Host::event("cloud_login", {{"closed", true}, {"logged_in", false}, {"error", orca::login_failure_text()}});
        else   // signed in: the server stops once the browser has its page (stop() waits for this thread, so not from here)
            std::thread([this_start] {
                std::this_thread::sleep_for(std::chrono::seconds(1));
                orca::Core::call_after([this_start] {
                    if (starts == this_start && g_http_server.is_started()) g_http_server.stop();
                });
            }).detach();
        return response;
    };
    g_http_server.set_request_handler(handler);
    if (port <= 0) {
        if (!g_http_server.is_started()) g_http_server.start();
        return;
    }
    if (g_http_server.is_started()) {
        if (g_http_server.get_port() == static_cast<boost::asio::ip::port_type>(port)) return;
        g_http_server.stop();
    }
    g_http_server.set_port(static_cast<boost::asio::ip::port_type>(port));
    g_http_server.start();
}

void GUI_App::start_http_server(int port, const std::string &provider) { GUI::start_http_server(port, provider); }

// GUI_App::handle_script_message: the login page's "user_login" (its session payload)
void GUI_App::handle_script_message(std::string msg, const std::string &provider)
{
    try {
        json j = json::parse(msg);
        if (j.contains("command") && j["command"] == "user_login" && g_agent) {
            g_agent->change_user(j.dump(), provider);
            if (g_agent->is_user_login(provider)) request_user_login(1, provider);
            else orca::Host::event("cloud_login", {{"closed", true}, {"logged_in", false}, {"error", orca::login_failure_text()}});   // iOS
        }
    } catch (...) {
    }
}

}} // namespace Slic3r::GUI

namespace Slic3r { namespace GUI {

// GUI_App::on_user_login_handle for OrcaCloud: migrate, switch to the user's preset folder, load the user presets, ask
// whether to sync (MainFrame::on_select_default_preset), then the sync thread
static void on_user_login_handle(int online_login, const std::string &provider)
{
    cloud::CloudApp &a = app();
    if (!g_agent || a.app_config->get_stealth_mode()) return;
    a.m_last_401_error_time = std::chrono::steady_clock::now();
    g_agent->connect_server();
    if (online_login && provider == ORCA_CLOUD_PROVIDER) {
        cloud::ProgressDialog *dlg = new cloud::ProgressDialog(_L("Loading"), _L("Syncing your account…"), 100, nullptr, 0);
        dlg->Update(10, _L("Migrating presets…"));
        a.maybe_migrate_user_presets_on_login();
        a.remove_user_presets();
        a.enable_user_preset_folder(true);
        dlg->Update(70, _L("Loading user presets…"));
        a.preset_bundle->load_user_presets(g_agent->get_user_id(provider), ForwardCompatibilitySubstitutionRule::Enable);
        orca::Core::get().invalidate_full_config();
        a.mainframe->update_side_preset_ui();
        dlg->Update(100);
        dlg->Destroy();
        // MainFrame::show_sync_dialog -> on_select_default_preset. iOS: the core has no ask API, so the app shows the
        // question on cloud_login {ask_sync} and answers with cloud.set_sync; the sync starts with that answer.
        orca::Host::event("cloud_login", {{"ask_sync", true}});
    } else if (a.app_config->get("sync_user_preset") == "true")
        a.start_sync_user_preset();
    // re-seed the open OrcaCloud pane with the new session (a new Start URL)
    ++a.m_cloud_handoff_gen;
    a.m_cloud_handoff_state.clear();
    if (cloud::g_cloud_pane_open)
        if (auto orca = cloud::get_orca_cloud_agent(g_agent.get()))
            orca::Host::event("cloud_pane", {{"seed", orca->build_web_session_start_url("")}});
    // the home page shows the account
    a.get_login_info(provider);
    orca::Host::event("cloud", orca::Core::get().call("cloud.state", json::object()));
}

// GUI_App::check_privacy_version: the privacy policy of the account's region, confirmed once per version
static void check_privacy_version(int online_login, const std::string &provider)
{
    cloud::CloudApp &a = app();
    if (a.app_config->get_stealth_mode()) {
        orca::Core::call_after([online_login, provider] { on_user_login_handle(online_login, provider); });
        return;
    }
    // the OrcaCloud account has no Bambu privacy policy to confirm: on to the login
    orca::Core::call_after([online_login, provider] { on_user_login_handle(online_login, provider); });
}

// ---- iOS: the sync's state, gates and status (cloud.sync_status, cloud_sync, cloud_bundles; pull-only mode)
namespace cloud {
struct SyncStatus
{
    std::mutex            mutex;
    std::string           phase{"idle"};
    long long             last_pull{0}, last_push{0};
    int                   pulled{0}, pushed{0}, deleted{0};
    std::set<std::string> skipped_push;   // presets a pull-only pass left unpushed
    size_t                skipped_delete{0};
    bool                  bundles_dirty{false};
    bool                  stopped{false};   // turned off: the thread, on its way out, reports no more phases
    std::string           bundles_sent;   // the bundle list last sent as cloud_bundles
};
static SyncStatus        g_sync;
static std::atomic<bool> g_pull_only{true};   // iOS: pull-only unless the app turns it off
static std::atomic<bool> g_sync_enabled{false};   // app config sync_user_preset, mirrored for the sync thread (no AppConfig reads there)

static long long now_epoch() { return std::chrono::duration_cast<std::chrono::seconds>(std::chrono::system_clock::now().time_since_epoch()).count(); }

json bundles_json()
{
    json list = json::array();
    PresetBundle *pb = app().preset_bundle;
    if (!pb) return {{"bundles", list}};
    auto orca = get_orca_cloud_agent(g_agent_ptr());
    pb->bundles.ReadLock();
    for (const auto &[id, b] : pb->bundles.m_bundles) {
        if (b.bundle_type != BundleType::Subscribed) continue;
        list.push_back({{"id", id}, {"name", b.name}, {"version", b.version}, {"author", b.author}, {"description", b.description},
                        {"updated_time", b.updated_time}, {"update_available", b.update_available}, {"not_found", b.not_found},
                        {"unauthorized", b.unauthorized}, {"printers", b.printer_presets}, {"filaments", b.filament_presets},
                        {"prints", b.print_presets}, {"url", orca ? orca->get_bundle_url(id) : std::string()}});
    }
    pb->bundles.ReadUnlock();
    std::sort(list.begin(), list.end(), [](const json &x, const json &y) { return x["name"].get<std::string>() < y["name"].get<std::string>(); });
    return {{"bundles", list}};
}

// on_engine: the engine thread may read the sync token (the sync thread only holds a weak pointer to it)
json sync_status_json(bool on_engine)
{
    CloudApp &a = app();
    NetworkAgent *agent = a.m_agent;
    json conflicts = json::array();
    if (on_engine)
        for (const auto &[id, c] : g_conflicts)
            conflicts.push_back(conflict_json(id, c));
    std::lock_guard<std::mutex> l(g_sync.mutex);
    // AppConfig is read on the engine thread only; the sync thread reports the mirrored value
    if (on_engine && a.app_config) g_sync_enabled = a.app_config->get("sync_user_preset") == "true";
    json j = {{"logged_in", agent && agent->is_user_login()}, {"enabled", g_sync_enabled.load()},
              {"pull_only", g_pull_only.load()}, {"running", on_engine ? bool(a.m_user_sync_token) : true}, {"phase", g_sync.phase},
              {"pulled", g_sync.pulled}, {"pushed", g_sync.pushed}, {"deleted", g_sync.deleted},
              {"skipped_push", int(g_sync.skipped_push.size())}, {"skipped_delete", int(g_sync.skipped_delete)}, {"conflicts", conflicts}};
    if (g_sync.last_pull) j["last_pull"] = g_sync.last_pull;
    if (g_sync.last_push) j["last_push"] = g_sync.last_push;
    return j;
}

static void emit_sync(bool on_engine) { orca::Host::event("cloud_sync", sync_status_json(on_engine)); }

void reset_sync_status()
{
    {
        std::lock_guard<std::mutex> l(g_sync.mutex);
        g_sync.phase = "idle";
        g_sync.stopped = true;
        g_sync.last_pull = g_sync.last_push = 0;
        g_sync.pulled = g_sync.pushed = g_sync.deleted = 0;
        g_sync.skipped_push.clear();
        g_sync.skipped_delete = 0;
    }
    g_conflicts.clear();
    conflict_actions().clear();
    g_take_cloud.clear();
    g_delete_local.clear();
}

// the sync was turned off, maybe in the middle of a pass: the thread ends after its request, with no tick to say idle
static void sync_turned_off()
{
    app().stop_sync_user_preset();
    {
        std::lock_guard<std::mutex> l(g_sync.mutex);
        g_sync.phase   = "idle";
        g_sync.stopped = true;
    }
    emit_sync(true);
}

void CloudApp::after_logout()
{
    reset_sync_status();
    orca::Host::event("cloud", orca::Core::get().call("cloud.state", json::object()));
    emit_sync(true);
}

void CloudApp::sync_phase(const char *phase)
{
    if (std::string(phase) == "pulling") ++g_sync_run;
    {
        std::lock_guard<std::mutex> l(g_sync.mutex);
        if (std::string(phase) == "pulling") g_sync.stopped = false;   // each run's first phase; sync_pulled always ends it
        else if (g_sync.stopped) return;
        if (g_sync.phase == phase) return;
        g_sync.phase = phase;
        if (std::string(phase) == "bundles") g_sync.bundles_dirty = true;
    }
    emit_sync(false);
}

void CloudApp::sync_tick()
{
    sync_phase("idle");
    bool dirty = false;
    {
        std::lock_guard<std::mutex> l(g_sync.mutex);
        dirty = std::exchange(g_sync.bundles_dirty, false);
    }
    if (dirty) emit_bundles_if_changed();   // after a bundles pass
}

void emit_bundles_if_changed()
{
    const json list = bundles_json();
    const std::string dump = list.dump();
    {
        std::lock_guard<std::mutex> l(g_sync.mutex);
        if (dump == g_sync.bundles_sent) return;
        g_sync.bundles_sent = dump;
    }
    orca::Host::event("cloud_bundles", list);
}

void CloudApp::note_pulled(const std::map<std::string, std::string> &info)
{
    auto it = info.find("deleted");
    if (it != info.end() && it->second == "true") return;
    std::lock_guard<std::mutex> l(g_sync.mutex);
    ++g_sync.pulled;
}

void CloudApp::sync_pulled(bool ok)
{
    {
        std::lock_guard<std::mutex> l(g_sync.mutex);
        if (ok) g_sync.last_pull = now_epoch();
        g_sync.phase = "idle";
    }
    emit_sync(false);
}

// sync_preset uploads only a user preset marked "create" / "update" (or new, without .info): those are counted, and
// skipped in pull-only mode; any other preset goes straight through (upstream returns at once)
static std::string sync_key(const Preset &p) { return std::to_string(int(p.type)) + "/" + p.name; }

// a push pass would upload it
static bool uploads(const Preset &p)
{
    return p.is_user() && (p.sync_info == "create" || p.sync_info == "update" || (p.setting_id.empty() && p.sync_info.empty()));
}

// saved here and not in the cloud: waiting, refused ("hold") or too large
static bool unsent(const Preset &p) { return uploads(p) || (p.is_user() && (p.sync_info == "hold" || p.sync_info == "will_not_sync")); }

static std::array<std::pair<const char *, PresetCollection *>, 3> collections(PresetBundle &b)
{
    return {{{PRESET_IOT_PRINT_TYPE, &b.prints}, {PRESET_IOT_FILAMENT_TYPE, &b.filaments}, {PRESET_IOT_PRINTER_TYPE, &b.printers}}};
}

static PresetCollection *collection_of(PresetBundle &b, const std::string &type)
{
    for (const auto &[t, coll] : collections(b))
        if (type == t) return coll;
    return nullptr;
}

static std::string value_of(const std::map<std::string, std::string> &values, const char *key)
{
    auto it = values.find(key);
    return it == values.end() ? std::string() : it->second;
}

// Preset::save_info writes "hold" as in sync, so after an app restart a refused upload would look uploaded and the next
// newer cloud copy would replace it. Its .info says "not uploaded" instead
static void keep_unsent_on_disk(PresetBundle &b)
{
    for (const auto &[type, coll] : collections(b)) {
        std::lock_guard<PresetCollection> l(*coll);
        for (const Preset &p : coll->get_presets())
            if (p.is_user() && p.sync_info == "hold") {
                Preset copy    = p;
                copy.sync_info = p.setting_id.empty() ? "create" : "update";
                copy.save_info();
            }
    }
}

// the same settings on both sides, whatever their versions and ids
static bool same_settings(PresetCollection &coll, Preset &p, std::map<std::string, std::string> cloud)
{
    std::map<std::string, std::string> local;
    if (coll.get_differed_values_to_update(p, local) != 0) return false;
    for (const char *key : {ORCA_JSON_KEY_UPDATE_TIME, BBL_JSON_KEY_SETTING_ID, BBL_JSON_KEY_USER_ID, BBL_JSON_KEY_VERSION, BBL_JSON_KEY_NAME,
                            BBL_JSON_KEY_TYPE, BBL_JSON_KEY_BASE_ID, BBL_JSON_KEY_FILAMENT_ID}) {
        local.erase(key);
        cloud.erase(key);
    }
    return local == cloud;
}

// iOS: runs on the engine thread between a pull and its merge. The merge takes every newer cloud copy without asking, brings
// back what was deleted here but not in the cloud, and clears the "not uploaded" mark of a change whose cloud copy is
// unchanged. Here such an entry loses its version: the merge then skips it, and still sees that the cloud has the preset
void CloudApp::hold_back_cloud(std::map<std::string, std::map<std::string, std::string>> &cloud)
{
    if (!preset_bundle || !app_config || !m_agent) return;
    const auto hold_back = [](std::map<std::string, std::string> &values) { values.erase(BBL_JSON_KEY_VERSION); };

    // deleted here, not in the cloud yet
    const auto queued = m_cloud_delete_queue.due(CloudDeleteQueue::Clock::time_point::max());
    for (const CloudDeleteQueue::Entry &entry : queued.entries) {
        auto it = std::find_if(cloud.begin(), cloud.end(), [&](const auto &c) { return value_of(c.second, BBL_JSON_KEY_SETTING_ID) == entry.setting_id; });
        if (it == cloud.end()) continue;
        Preset info(Preset::TYPE_INVALID, "");
        if (boost::filesystem::exists(entry.info_path)) info.load_info(entry.info_path);
        const bool newer = info.setting_id == entry.setting_id && info.updated_time > 0 &&
                           std::atoll(value_of(it->second, ORCA_JSON_KEY_UPDATE_TIME).c_str()) > info.updated_time;
        if (!newer) {
            hold_back(it->second);
            continue;
        }
        // changed on another device since: that change wins over the delete
        if (auto info_path = m_cloud_delete_queue.finish(queued.generation, entry.setting_id, true, CloudDeleteQueue::Clock::now()))
            remove_info_file(*info_path);
        plater()->get_notification_manager()->push_notification(NotificationType::CustomNotification,
            NotificationManager::NotificationLevel::RegularNotificationLevel,
            format(_u8L("\"%s\" was changed on another device after you deleted it here, so it is back."), it->first));
    }

    const auto settle = [](const Preset &p) {   // nothing left to upload
        std::lock_guard<std::mutex> l(g_sync.mutex);
        g_sync.skipped_push.erase(sync_key(p));
    };
    std::set<std::string> open;
    for (auto &[name, values] : cloud) {
        const std::string type = value_of(values, BBL_JSON_KEY_TYPE);
        PresetCollection *coll = collection_of(*preset_bundle, type);
        if (!coll || !values.count(BBL_JSON_KEY_VERSION)) continue;
        ConflictInfo      c;
        const std::string id = value_of(values, BBL_JSON_KEY_SETTING_ID), version = value_of(values, ORCA_JSON_KEY_UPDATE_TIME);
        {
            std::lock_guard<PresetCollection> l(*coll);
            Preset *p = coll->find_preset(name, false, true);
            if (!p || p->name != name || !unsent(*p)) continue;
            if (p->setting_id == id && std::atoll(version.c_str()) <= p->updated_time) {   // the version this change was made from
                if (p->sync_info == "hold") p->sync_info = "update";   // refused earlier: try again
                p->save_info();
                hold_back(values);
                continue;
            }
            if (g_take_cloud.count(name) || same_settings(*coll, *p, values)) {
                p->updated_time = 0;   // the merge takes the cloud copy whatever this one's version
                settle(*p);
                continue;
            }
            hold_back(values);
            c.code = p->setting_id.empty() ? -2 : -1;
        }
        c.name         = name;
        c.keep_key     = app_config->get("preset_folder") + "/" + type + "/" + name;
        c.keep_version = version;
        open.insert(name);
        const std::string header = format(_u8L("Cloud sync conflict for preset \"%s\":"), name) + " ";
        if (g_pull_only) {
            if (app_config->get("ios_sync_keep", c.keep_key) == version) continue;   // Keep was the answer for this version
            c.actions = {"pull", "keep"};
            c.text    = header + (c.code == -2 ?
                _u8L("A preset with this name already exists in OrcaCloud.\nPull replaces the preset on this iPad with the cloud copy. Keep leaves it as it is.") :
                _u8L("This preset has a newer version in OrcaCloud, and it was also changed on this iPad.\nPull replaces the changes made here with the cloud copy. Keep leaves the preset on this iPad as it is."));
        } else {
            c.actions = {"pull", "force_push"};
            c.text    = header + (c.code == -2 ?
                _u8L("A preset with this name already exists in OrcaCloud.\nPull downloads the cloud copy. Force push overwrites it with your local preset.") :
                _u8L("This preset has a newer version in OrcaCloud.\nPull downloads the cloud copy. Force push overwrites it with your local preset."));
        }
        open_conflict(std::move(c), [this](void *) { restart_sync_user_preset(); return true; },
                      [this, type, name = name, id](void *) { return force_push_local(type, name, id); });
    }

    // Delete, chosen for a preset deleted in the cloud: the merge removes a preset the cloud does not list once nothing is unsent
    for (const std::string &name : g_delete_local)
        if (!cloud.count(name))
            for (const auto &[type, coll] : collections(*preset_bundle)) {
                std::lock_guard<PresetCollection> l(*coll);
                Preset *p = coll->find_preset(name, false, true);
                if (!p || p->name != name || !unsent(*p)) continue;
                settle(*p);
                p->sync_info.clear();
                if (p->setting_id.empty()) p->setting_id = "deleted";
                if (p->user_id.empty()) p->user_id = app_config->get("preset_folder");
            }
    g_take_cloud.clear();
    g_delete_local.clear();

    // conflicts of an earlier run that are gone (deleted, renamed or resolved elsewhere)
    for (auto it = g_conflicts.begin(); it != g_conflicts.end();)
        if ((it->second.code == -1 || it->second.code == -2) && it->second.run != g_sync_run && !open.count(it->second.name)) {
            conflict_actions().erase(it->first);
            it = g_conflicts.erase(it);
        } else
            ++it;
    keep_unsent_on_disk(*preset_bundle);
    g_merged = true;
    if (!g_pull_only && m_cloud_delete_queue.size() > 0) m_sync_user_presets_now = true;   // the deletes that waited
}

// Force push for a conflict found by a pull; upstream's own only finds presets a refused push left on "hold"
bool CloudApp::force_push_local(const std::string &type, const std::string &name, const std::string &setting_id)
{
    PresetCollection *coll = preset_bundle ? collection_of(*preset_bundle, type) : nullptr;
    const Preset     *p    = coll ? coll->find_preset(name, false, true) : nullptr;
    if (!p || p->name != name || !m_agent) return false;
    {
        std::lock_guard<std::mutex> l(conflict_ids_mutex);
        m_pending_conflict_setting_ids.push_back(setting_id);
    }
    coll->set_sync_info_and_save(name, setting_id, "update", 0, m_agent->get_user_id());
    m_sync_user_presets_now = true;
    return true;
}

void CloudApp::sync_preset_gated(Preset *preset, bool force)
{
    if (!uploads(*preset)) {
        sync_preset(preset, force);
        return;
    }
    const std::string key = sync_key(*preset);
    if (g_pull_only) {
        std::lock_guard<std::mutex> l(g_sync.mutex);
        g_sync.skipped_push.insert(key);
        return;
    }
    sync_phase("pushing");
    sync_preset(preset, force);
    CallAfter([this] {
        if (preset_bundle) keep_unsent_on_disk(*preset_bundle);
    });
    std::lock_guard<std::mutex> l(g_sync.mutex);
    ++g_sync.pushed;
    g_sync.last_push = now_epoch();
    g_sync.skipped_push.erase(key);
}

void CloudApp::process_delete_presets_gated()
{
    const size_t before = m_cloud_delete_queue.size();
    if (g_pull_only || !g_merged) {
        std::lock_guard<std::mutex> l(g_sync.mutex);
        g_sync.skipped_delete = before;
        return;
    }
    if (before == 0) return;   // nothing queued: no request (process_delete_presets would send nothing)
    sync_phase("deleting");
    process_delete_presets();
    const size_t after = m_cloud_delete_queue.size();
    std::lock_guard<std::mutex> l(g_sync.mutex);
    g_sync.deleted += int(before > after ? before - after : 0);
    g_sync.skipped_delete = 0;
}
} // namespace cloud

void GUI_App::request_user_login(int online_login, const std::string &provider)
{
    // GUI_App::on_user_login: check_privacy_version, check_track_enable (telemetry is off on Orca)
    orca::Core::call_after([online_login, provider] { check_privacy_version(online_login, provider); });
}

}} // namespace Slic3r::GUI

namespace orca {

using namespace Slic3r;
using namespace Slic3r::GUI;

// GUI_App::on_init_network for the OrcaCloud agent, then the startup login state (GUI_App::on_init_inner)
void cloud_init()
{
    Core &core = Core::get();
    cloud::CloudApp &a = app();
    a.preset_bundle = core.preset_bundle.get();
    a.app_config    = core.app_config.get();
    // iOS: no setup wizard (Guide.cpp is not compiled; the app's first-run printer selection replaces it). Upstream counts
    // an install as in stealth mode until the wizard's Finish sets firstguide/finish (AppConfig::get_stealth_mode), so
    // the core sets it: Stealth Mode is then the Preferences setting (stealth_mode, default off), as after the wizard.
    if (!a.app_config->get_bool("firstguide", "finish")) a.app_config->set("firstguide", "finish", true);
    const std::string data_directory = data_dir();
    auto orca_agent = std::make_shared<OrcaCloudServiceAgent>(data_directory);
    g_agent = std::make_unique<NetworkAgent>(orca_agent, nullptr);
    orca_agent->configure_urls(a.app_config);
    a.m_agent = g_agent.get();
    g_agent->set_config_dir(data_directory);
    g_agent->init_log();
    g_agent->set_cert_file(resources_dir() + "/cert", "slicer_base64.cer");
    g_agent->set_on_server_connected_fn([](CloudEvent event, int return_code, int) {
        if (return_code == 5)
            Core::call_after([provider = event.provider] {
                app().request_user_logout(provider, /*user_initiated=*/false);
                MessageDialog msg_dlg(nullptr, _L("Login information expired. Please login again."), "", wxAPPLY | wxOK);
                msg_dlg.ShowModal();
            });
    });
    g_agent->set_on_http_error_fn([](CloudEvent event, unsigned int status, std::string body) {
        cloud::handle_http_error(status, body, event.provider);
    });
    g_agent->set_country_code(a.app_config->get_country_code());
    // iOS: the pull-only mode survives a restart; never set means ON (no upload or delete until the app turns it off)
    cloud::g_pull_only = a.app_config->get("ios_sync_pull_only").empty() || a.app_config->get_bool("ios_sync_pull_only");
    cloud::g_sync_enabled = a.app_config->get("sync_user_preset") == "true";
    g_agent->start();
    if (g_agent->is_user_login()) a.enable_user_preset_folder(true);
    else a.enable_user_preset_folder(false);
    // GUI_App::on_init_inner: the sync starts after startup
    if (a.app_config->get("sync_user_preset") == "true") a.start_sync_user_preset();
}

// iOS: the endpoint guard for tests (cloud.set_endpoints local_only): every cloud request must go to this machine
static bool g_local_only = false;
static const char *kDefaultApi = "https://api.orcaslicer.com", *kDefaultAuth = "https://auth.orcaslicer.com",
                  *kDefaultCloud = "https://cloud.orcaslicer.com";   // OrcaCloudServiceAgent's defaults

static std::string endpoint(const char *key, const char *fallback)
{
    const std::string v = Core::get().app_config->get(key);
    return v.empty() ? std::string(fallback) : v;
}
static bool is_loopback_url(const std::string &url)
{
    static const std::regex re(R"(^https?://(127\.0\.0\.1|localhost|\[::1\])(:[0-9]+)?(/.*)?$)", std::regex::icase);
    return std::regex_match(url, re);
}
static bool endpoints_local()
{
    return is_loopback_url(endpoint("orca_api_url", kDefaultApi)) && is_loopback_url(endpoint("orca_auth_url", kDefaultAuth)) &&
           is_loopback_url(endpoint("orca_cloud_url", kDefaultCloud));
}
// every command that can reach the cloud
static void require_cloud(bool needs_login = false)
{
    if (!g_agent) throw CommandError("the cloud agent is not available");
    if (g_local_only && !endpoints_local()) throw CommandError("cloud endpoints are not local (local_only)");
    if (Core::get().app_config->get_stealth_mode()) throw CommandError(_u8L("Stealth mode is enabled. Login is disabled."));
    if (needs_login && !g_agent->is_user_login()) throw CommandError(_u8L("You must be logged in to sync presets from cloud."));
}

json tls_check(const std::string &url);   // HostCommands.cpp

// iOS: why a sign-in's code exchange failed, in a few words for the app (no token or URL): one request to the auth host
// tells a certificate problem from no network; when it answers, the server refused the sign-in
std::string login_failure_text()
{
    const json c = tls_check(endpoint("orca_auth_url", kDefaultAuth));
    const std::string kind = c.value("kind", std::string());
    if (kind == "certificate") return _u8L("Login failed: the server's certificate could not be verified.");
    if (kind == "network") return _u8L("Login failed: the server could not be reached. Check the network connection.");
    return _u8L("Login failed: the server rejected the sign-in. Please try again.");
}

// iOS: no user ID, email or token: the display name, the Orca handle and the avatar, shown by the app, never logged
static json cloud_state()
{
    AppConfig &cfg = *Core::get().app_config;
    json j = {{"logged_in", false}, {"stealth", cfg.get_stealth_mode()}, {"sync", cfg.get("sync_user_preset") == "true"},
              {"pull_only", cloud::g_pull_only.load()}, {"local_only", g_local_only}};
    if (g_agent && g_agent->is_user_login()) {
        j["logged_in"] = true;
        if (auto orca = cloud::get_orca_cloud_agent(g_agent.get())) {
            j["name"]    = orca->get_user_nickname();
            j["account"] = orca->get_user_name();
            j["avatar"]  = orca->get_user_avatar();
        }
    }
    return j;
}

// the login page (ZUserLogin): its URL, then each window.wx.postMessage
json cloud_login_open()
{
    require_cloud();
    if (g_agent->is_user_login()) throw CommandError("already logged in");
    g_login = std::make_unique<cloud::ZUserLogin>();
    g_login->m_cloud_agent = g_agent->get_cloud_agent(ORCA_CLOUD_PROVIDER);
    if (!g_login->m_cloud_agent) throw CommandError(_u8L("Cloud agent is not available. Please restart OrcaSlicer and try again."));
    wxString strlang = wxString(preferred_language(""));
    if (strlang.empty()) strlang = "en";
    boost::replace_all(strlang, "_", "-");
    const std::string url = g_login->m_cloud_agent->get_cloud_login_url(strlang.ToStdString());
    return {{"name", "login"}, {"url", url}, {"title", _u8L("Login")}, {"script", ""}, {"remote", true}};
}

json cloud_login_message(const json &a)
{
    if (!g_login) throw CommandError("the dialog is not open");
    require_cloud();
    g_login->m_scripts.clear();
    const std::string message = a.value("message", std::string("{}"));
    const json parsed = json::parse(message, nullptr, false);
    // iOS: a third-party sign-in leaves the page: open_url with purpose "login" (ASWebAuthenticationSession)
    const bool handoff = parsed.is_object() && parsed.value("command", std::string()) == "thirdparty_login";
    if (handoff) g_open_url_purpose = "login";   // wxLaunchDefaultBrowser (Device.cpp) runs inside OnScriptMessage
    cloud::wxWebViewEvent evt{wxString(message)};
    g_login->OnScriptMessage(evt);
    g_open_url_purpose.clear();
    json r = {{"scripts", g_login->m_scripts}, {"closed", g_login->m_closed}, {"save", nullptr}};
    if (g_login->m_closed) g_login.reset();
    return r;
}

// iOS: the redirect the app caught itself, handled as the loopback would
static json cloud_login_callback(const json &a)
{
    require_cloud();
    if (!g_login && !g_http_server.is_started()) throw CommandError("no login in progress");
    const std::string url = str_arg(a, "url");
    if (url_get_param(url, "code").empty()) throw CommandError("not a sign-in redirect");
    HttpServer::auth_handle_request(url, ORCA_CLOUD_PROVIDER);
    const bool ok = g_agent->is_user_login();
    if (!ok) Host::event("cloud_login", {{"closed", true}, {"logged_in", false}, {"error", login_failure_text()}});
    // the sign-in is done: nothing is left for the loopback server to answer
    if (ok && g_http_server.is_started()) g_http_server.stop();
    g_login.reset();
    return {{"ok", ok}};
}

// iOS: the sheet was closed: no loopback, a fresh PKCE bundle (a late redirect fails the state check)
static json cloud_login_cancel(const json &)
{
    g_login.reset();
    if (g_http_server.is_started()) g_http_server.stop();
    if (auto orca = cloud::get_orca_cloud_agent(g_agent.get()); orca && !orca->is_user_login()) orca->regenerate_pkce();
    return cloud_state();
}

// the Preset Bundle dialog's cloud actions: update one subscribed bundle (EVT_UPDATE_PRESET_BUNDLE), unsubscribe
void cloud_update_bundle(const std::string &id)
{
    cloud::wxCommandEvent evt(cloud::EVT_UPDATE_PRESET_BUNDLE);
    evt.SetString(wxString(id));
    app().update_single_bundle(evt);
}
bool cloud_unsubscribe_bundle(const std::string &id) { return g_agent && app().unsubscribe_bundle(id); }

// GUI_App::open_orca_cloud: the pane's Start URL (cloud_webview_handoff), or the plain cloud page without an agent
static json cloud_open_pane(const json &a)
{
    cloud::g_cloud_pane_open = true;
    const std::string next = a.value("next", std::string());
    auto orca = cloud::get_orca_cloud_agent(g_agent.get());
    std::string start = orca ? orca->build_web_session_start_url(next) : std::string();
    std::string page;
    if (orca && !next.empty()) {
        std::string base = orca->get_cloud_base_url();
        while (!base.empty() && base.back() == '/') base.pop_back();
        if (!base.empty()) page = base + next;
    }
    if (start.empty()) start = "https://cloud.orcaslicer.com";   // kCloudUrl
    return {{"url", start}, {"page", page}};
}

// WebViewPanel::on_cloud_script_message -> GUI_App::request_cloud_web_session: only the newest request counts; signed
// out, the login page opens; signed in, the handoff token is minted off the engine thread and the pane loads the
// Complete URL (on_cloud_web_session_minted)
static json cloud_pane_message(const json &a)
{
    const json msg = json::parse(a.value("message", std::string()), nullptr, false);
    if (msg.is_discarded() || !msg.is_object() || msg.value("command", std::string()) != "request_web_session") return nullptr;
    std::string state;
    if (msg.contains("data") && msg["data"].is_object()) state = msg["data"].value("state", std::string());
    if (state.empty()) return nullptr;
    cloud::CloudApp &ca = app();
    ca.m_cloud_handoff_state = state;
    const uint64_t gen = ++ca.m_cloud_handoff_gen;
    auto orca = cloud::get_orca_cloud_agent(g_agent.get());
    if (!orca || !orca->is_user_login()) {
        Host::event("cloud_login", {{"open", true}});
        return nullptr;
    }
    boost::thread([orca, state, gen]() {
        std::string  token_hash, error_code;
        unsigned int http_code = 0;
        orca->request_web_session_handoff(token_hash, error_code, http_code);
        if (token_hash.empty()) {
            BOOST_LOG_TRIVIAL(warning) << "cloud web session handoff not minted - http_code=" << http_code << " error_code=" << error_code;
            return;
        }
        Core::call_after([orca, state, gen, token_hash] {
            cloud::CloudApp &ca = app();
            if (gen != ca.m_cloud_handoff_gen || state != ca.m_cloud_handoff_state) return;
            Host::event("cloud_pane", {{"load", orca->build_web_session_complete_url(token_hash, state)}});
        });
    }).detach();
    return nullptr;
}

// GUI_App::delete_preset_from_cloud: queued for the sync thread. iOS: 2.5.0-rc takes the preset; the callers
// (Presets.cpp) pass its cloud id and file
void cloud_delete_preset(const std::string &setting_id, const std::string &file)
{
    Preset preset(Preset::TYPE_PRINT, "", false);   // a user preset: not default, system, project or bundle
    preset.setting_id = setting_id;
    preset.file       = file;
    app().delete_preset_from_cloud(preset);
}

// GUI_App::get_login_info: what the home page's account row shows
std::vector<std::string> cloud_login_info_scripts()
{
    std::vector<std::string> out;
    if (!g_agent) return out;
    const std::string cmd = g_agent->is_user_login() ? g_agent->build_login_cmd(ORCA_CLOUD_PROVIDER) : g_agent->build_logout_cmd(ORCA_CLOUD_PROVIDER);
    if (!cmd.empty()) out.push_back("window.postMessage(" + cmd + ")");
    return out;
}

// MainFrame "Sync Presets": restart the sync (deletes due, pull, reload); it starts the sync thread when none runs
static json cloud_sync_pull(const json &)
{
    require_cloud(true);
    Host::event("toast", {{"text", _u8L("Syncing presets from cloud…")}});
    app().restart_sync_user_preset();
    return cloud::sync_status_json(true);
}

// iOS: Download only turned off while the sync runs: it starts again with a pull, so nothing is uploaded or deleted
// against a view of the cloud that is up to an app run old
static void set_pull_only(bool on, bool sync)
{
    const bool off = cloud::g_pull_only && !on;
    if (off) cloud::g_merged = false;
    cloud::g_pull_only = on;
    Core::get().app_config->set_bool("ios_sync_pull_only", on);
    if (off && sync && app().m_user_sync_token) app().restart_sync_user_preset();
}

// iOS: the answer to the sync prompt (cloud_login ask_sync); pull_only pulls but never uploads or deletes
static json cloud_set_sync(const json &a)
{
    AppConfig &cfg = *Core::get().app_config;
    const bool enabled = a.at("enabled").get<bool>();
    if (enabled) require_cloud(true);
    set_pull_only(a.value("pull_only", true), enabled);   // iOS: uploads only when the app says pull_only: false
    cfg.set_bool("sync_user_preset", enabled);
    cfg.save();
    cloud::g_sync_enabled = enabled;
    cloud::g_restart_dropped = !enabled;
    if (!enabled)
        cloud::sync_turned_off();
    else if (!app().m_restart_sync_pending)   // a restart under way starts it
        app().start_sync_user_preset(true);
    Host::event("cloud", cloud_state());
    return cloud_state();
}

// iOS: the app's Download only switch, at any time (signed in or not, sync on or off); persisted
static json cloud_set_pull_only(const json &a)
{
    AppConfig &cfg = *Core::get().app_config;
    set_pull_only(a.at("enabled").get<bool>(), true);
    cfg.save();
    Host::event("cloud", cloud_state());
    Host::event("cloud_sync", cloud::sync_status_json(true));
    return cloud_state();
}

// iOS: Preferences > Stealth Mode: no cloud requests while it is on
static json cloud_set_stealth(const json &a)
{
    AppConfig &cfg = *Core::get().app_config;
    const bool enabled = a.at("enabled").get<bool>();
    cfg.set_bool("stealth_mode", enabled);
    cfg.save();
    if (enabled) {
        cloud::sync_turned_off();
        g_login.reset();
        if (g_http_server.is_started()) g_http_server.stop();
    } else if (g_agent && g_agent->is_user_login() && cfg.get("sync_user_preset") == "true")
        app().start_sync_user_preset();
    Host::event("cloud", cloud_state());
    return cloud_state();
}

// iOS: the AppConfig URL overrides (orca_api_url, orca_auth_url, orca_cloud_url), applied to the live agent
static json cloud_set_endpoints(const json &a)
{
    AppConfig &cfg = *Core::get().app_config;
    if (a.value("reset", false))
        for (const char *k : {"orca_api_url", "orca_auth_url", "orca_cloud_url"}) cfg.set(k, "");
    for (const auto &[arg, key] : {std::pair<const char *, const char *>{"api", "orca_api_url"}, {"auth", "orca_auth_url"}, {"cloud", "orca_cloud_url"}})
        if (a.contains(arg)) cfg.set(key, a.at(arg).get<std::string>());
    if (a.contains("local_only")) g_local_only = a.at("local_only").get<bool>();
    if (auto orca = cloud::get_orca_cloud_agent(g_agent.get())) {
        orca->set_api_base_url(endpoint("orca_api_url", kDefaultApi));
        orca->set_auth_base_url(endpoint("orca_auth_url", kDefaultAuth));
        orca->set_cloud_base_url(endpoint("orca_cloud_url", kDefaultCloud));
        orca->configure_urls(&cfg);
    }
    cfg.save();
    return {{"api", endpoint("orca_api_url", kDefaultApi)}, {"auth", endpoint("orca_auth_url", kDefaultAuth)},
            {"cloud", endpoint("orca_cloud_url", kDefaultCloud)}, {"local_only", g_local_only}};
}

// iOS: the subscribed bundles (the desktop's Preset Bundles > Subscribed)
static json cloud_bundle_check(const json &)
{
    require_cloud(true);
    if (app().m_user_sync_token) app().m_sync_user_presets_now = true;   // the sync loop's bundle pass, now
    else app().check_bundle_updates();
    return cloud::bundles_json();
}

static json cloud_bundle_update(const json &a)
{
    require_cloud(true);
    cloud_update_bundle(str_arg(a, "id"));
    const json list = cloud::bundles_json();
    Host::event("cloud_bundles", list);
    return list;
}

// PresetBundleDialog::UnsubscribeBundle: unsubscribed in the cloud; the sync loop's next bundle pass removes the
// bundle's presets (as on the desktop)
static json cloud_bundle_unsubscribe(const json &a)
{
    require_cloud(true);
    // iOS: unsubscribing writes to the account (a cloud DELETE): not while pull-only is on
    if (cloud::g_pull_only) throw CommandError(_u8L("Unsubscribing changes your Orca Cloud account. Turn off Download only first."));
    if (!app().unsubscribe_bundle(str_arg(a, "id"))) throw CommandError(_u8L("Failed to unsubscribe bundle."));
    if (app().m_user_sync_token) app().m_sync_user_presets_now = true;
    return cloud::bundles_json();
}

// iOS: what the next push would upload and delete, listed before Download only goes off
static json cloud_pending_changes(const json &)
{
    auto &a = cloud::app();
    json uploads = json::array(), deletes = json::array();
    if (a.preset_bundle && a.m_agent && a.m_agent->is_user_login()) {
        for (const auto &[type, coll] : cloud::collections(*a.preset_bundle)) {
            std::vector<Preset> waiting;
            coll->get_user_presets(a.preset_bundle, waiting);
            for (const Preset &p : waiting)
                if (cloud::uploads(p)) uploads.push_back({{"type", type}, {"name", p.name}, {"new", p.setting_id.empty()}});
        }
        a.scan_orphaned_info_files();   // deletes left from an earlier run of the app
        for (const auto &entry : a.m_cloud_delete_queue.due(CloudDeleteQueue::Clock::time_point::max()).entries)
            deletes.push_back({{"name", boost::filesystem::path(entry.info_path).stem().string()}});
    }
    return {{"uploads", uploads}, {"deletes", deletes}};
}

// the sync conflict notification's buttons. iOS: the app has confirmed a force push already
static json cloud_conflict(const json &a)
{
    auto &m = cloud::conflict_actions();
    const int id = a.at("id").get<int>();
    const json &act = a.contains("action") ? a.at("action") : json(0);
    const bool push = act.is_string() ? act.get<std::string>() == "force_push" : act.get<int>() == 1;
    const bool keep = act.is_string() && act.get<std::string>() == "keep";
    // iOS: a force push uploads; refused while pull-only is on (the gated pass would skip it and the conflict be lost)
    if (push && cloud::g_pull_only) throw CommandError(_u8L("Force push uploads to your Orca Cloud account. Turn off Download only first."));
    auto it = m.find(id);
    if (it == m.end()) return {{"done", false}};
    const cloud::ConflictInfo c = cloud::g_conflicts[id];
    if (keep) {   // Download only: not asked again until the cloud has yet another version
        if (c.keep_key.empty()) return {{"done", false}};
        AppConfig &cfg = *Core::get().app_config;
        cfg.set("ios_sync_keep", c.keep_key, c.keep_version);
        cfg.save();
        m.erase(it);
        cloud::g_conflicts.erase(id);
        return {{"done", true}};
    }
    if (push) cloud::g_preanswer = wxID_YES;
    else if (!c.name.empty()) (c.code == -3 ? cloud::g_delete_local : cloud::g_take_cloud).insert(c.name);
    const bool done = push ? it->second.second(nullptr) : it->second.first(nullptr);
    cloud::g_preanswer = 0;
    if (done) {
        m.erase(it);
        cloud::g_conflicts.erase(id);
    }
    return {{"done", done}};
}

static json cloud_logout(const json &)
{
    if (!g_agent) throw CommandError("the cloud agent is not available");
    if (g_local_only && !endpoints_local()) throw CommandError("cloud endpoints are not local (local_only)");
    app().request_user_logout(ORCA_CLOUD_PROVIDER, /*user_initiated=*/true);
    cloud::reset_sync_status();
    Core::get().invalidate_full_config();
    Host::event("cloud", cloud_state());
    return cloud_state();
}

static Commands reg({
    {"cloud.state", [](const json &) -> json { return cloud_state(); }},
    {"cloud.open_pane", cloud_open_pane},
    {"cloud.close_pane", [](const json &) -> json { cloud::g_cloud_pane_open = false; return nullptr; }},
    {"cloud.pane_message", cloud_pane_message},
    {"cloud.login_start", [](const json &) -> json { const json r = cloud_login_open(); return {{"url", r["url"]}, {"title", r["title"]}}; }},
    {"cloud.login_message", cloud_login_message},
    {"cloud.login_callback", cloud_login_callback},
    {"cloud.login_cancel", cloud_login_cancel},
    {"cloud.logout", cloud_logout},
    {"cloud.set_stealth", cloud_set_stealth},
    {"cloud.set_sync", cloud_set_sync},
    {"cloud.set_pull_only", cloud_set_pull_only},
    {"cloud.pending_changes", cloud_pending_changes},
    {"cloud.sync", cloud_sync_pull},
    {"cloud.sync_pull", cloud_sync_pull},
    {"cloud.sync_push", [](const json &) -> json {
         require_cloud(true);
         app().m_sync_user_presets_now = true;   // the next tick (500 ms) pushes instead of the 60 s round
         return cloud::sync_status_json(true);
     }},
    {"cloud.sync_status", [](const json &) -> json { return cloud::sync_status_json(true); }},
    {"cloud.conflict", cloud_conflict},
    {"cloud.bundles", [](const json &) -> json { return cloud::bundles_json(); }},
    {"cloud.bundle_check", cloud_bundle_check},
    {"cloud.bundle_update", cloud_bundle_update},
    {"cloud.bundle_unsubscribe", cloud_bundle_unsubscribe},
    {"cloud.set_endpoints", cloud_set_endpoints},
    // a preset deleted while logged in leaves the cloud too (Tab::delete_preset -> delete_preset_from_cloud)
    {"cloud.delete_preset", [](const json &a) -> json {
         if (g_agent && g_agent->is_user_login()) cloud_delete_preset(str_arg(a, "setting_id"), str_arg(a, "file"));
         return nullptr;
     }},
});

// T29 (d) 2.5.1 Plater.cpp 13116-13128: the shared profiles page for a printer (the OrcaCloud agent's base URL, else
// https://cloud.orcaslicer.com) + /app/bundles/explore?printers=<url-encoded base preset name>
std::string shared_profiles_url(const std::string &printer_name)
{
    std::string cloud_url;
    if (auto orca = cloud::get_orca_cloud_agent(g_agent.get())) cloud_url = orca->get_cloud_base_url();
    if (cloud_url.empty()) cloud_url = "https://cloud.orcaslicer.com";
    return cloud_url + "/app/bundles/explore?printers=" + Http::url_encode(printer_name);
}

} // namespace orca
