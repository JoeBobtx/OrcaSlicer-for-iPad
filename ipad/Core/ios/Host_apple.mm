// iOS side of the core's Host (replaces the Android port's JNI Host.cpp): events go to the Objective-C++ bridge,
// questions wait for the app's answer once it opts in (round 5, below), logs go to os_log.
// host_message_dialog is the Android port's (Host.cpp, LucasCoraca/orcaslicer-android, AGPL-3.0), unchanged.
#include "Host.hpp"

#include <atomic>
#include <condition_variable>
#include <map>
#include <mutex>
#include <optional>
#include <pthread.h>

#include <boost/log/trivial.hpp>

#include "android/log.h"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/MsgDialog.hpp"

namespace orca {

static std::mutex      g_sink_mutex;
static Host::EventSink g_sink;

void Host::set_event_sink(EventSink sink)
{
    std::lock_guard<std::mutex> l(g_sink_mutex);
    g_sink = std::move(sink);
}

void Host::event(const std::string &kind, const json &data)
{
    EventSink sink;
    {
        std::lock_guard<std::mutex> l(g_sink_mutex);
        sink = g_sink;
    }
    if (sink) sink(kind, data);
}

// Questions (round 5, item F). Android (Host.cpp + Host.kt onAsk) blocks the asking thread until the UI answers; iOS
// does the same once the app opts in (setAnswersQuestions:). The question goes out as an "ask" event with an id and
// wait: true; answerQuestion:answer: wakes the asker. Without the opt-in (the core tests, the app until it adopts the
// call), or on the main thread (the one that answers: it must never wait), the question gets {} at once (wait: false,
// answered: {}), and upstream code takes the dialog's default button.
static std::mutex                                       g_ask_mutex;
static std::condition_variable                          g_ask_cv;
static bool                                             g_answers = false;
static long long                                        g_next_id = 1;
static std::map<long long, std::optional<json>>         g_waiting;   // id -> the answer, once given
static std::atomic<int>                                 g_waiting_count{0};
static std::function<void()>                            g_on_idle;

void Host::set_answers_questions(bool on)
{
    std::lock_guard<std::mutex> l(g_ask_mutex);
    g_answers = on;
    if (!on) {
        for (auto &w : g_waiting)
            if (!w.second) w.second = json::object();
        g_ask_cv.notify_all();
    }
}

bool Host::answer(long long id, const json &a)
{
    std::lock_guard<std::mutex> l(g_ask_mutex);
    auto it = g_waiting.find(id);
    if (it == g_waiting.end() || it->second) return false;
    it->second = a.is_object() ? a : json::object();
    g_ask_cv.notify_all();
    return true;
}

int Host::questions_waiting() { return g_waiting_count.load(); }

void Host::set_idle_callback(std::function<void()> cb)
{
    std::lock_guard<std::mutex> l(g_ask_mutex);
    g_on_idle = std::move(cb);
}

json Host::ask(const json &request)
{
    json ev = request.is_object() ? request : json{{"request", request}};
    std::unique_lock<std::mutex> l(g_ask_mutex);
    const long long id = g_next_id++;
    ev["id"] = id;
    if (!g_answers || pthread_main_np()) {
        l.unlock();
        ev["wait"] = false;
        ev["answered"] = json::object();
        event("ask", ev);
        return json::object();
    }
    g_waiting[id];   // no answer yet
    ++g_waiting_count;
    l.unlock();
    ev["wait"] = true;
    BOOST_LOG_TRIVIAL(info) << "question " << id << " (" << ev.value("kind", std::string()) << ") waits for the app's answer";
    event("ask", ev);
    l.lock();
    g_ask_cv.wait(l, [id] { return bool(g_waiting[id]); });
    json a = std::move(*g_waiting[id]);
    g_waiting.erase(id);
    std::function<void()> idle = --g_waiting_count == 0 ? g_on_idle : nullptr;
    l.unlock();
    if (idle) idle();
    return a;
}

void Host::log(const std::string &msg) { __android_log_write(ANDROID_LOG_INFO, "orcacore", msg.c_str()); }

} // namespace orca

namespace Slic3r { namespace GUI {

int host_message_dialog(const std::string &message, const std::string &caption, long style, const std::string &yes_label,
                        const std::string &no_label, const std::string &ok_label, bool dsa_button, bool *dsa_checked,
                        const std::string &dsa_label)
{
    orca::json buttons = orca::json::array();
    if (style & wxYES) buttons.push_back({{"id", wxID_YES}, {"label", yes_label.empty() ? I18N::translate_utf8("Yes") : yes_label}});
    if (style & wxNO) buttons.push_back({{"id", wxID_NO}, {"label", no_label.empty() ? I18N::translate_utf8("No") : no_label}});
    if (style & wxOK) buttons.push_back({{"id", wxID_OK}, {"label", ok_label.empty() ? I18N::translate_utf8("OK") : ok_label}});
    if (style & wxCANCEL) buttons.push_back({{"id", wxID_CANCEL}, {"label", I18N::translate_utf8("Cancel")}});
    const char *icon = (style & wxICON_ERROR) ? "error" : (style & wxICON_WARNING) ? "warning" : (style & wxICON_QUESTION) ? "question" : "info";
    orca::json ans = orca::Host::ask({{"kind", "message"}, {"message", message}, {"caption", caption}, {"icon", icon},
                                      {"buttons", buttons}, {"dsa", dsa_button}, {"dsa_label", dsa_label}});
    if (dsa_checked)
        *dsa_checked = ans.value("dsa", false);
    int def = (style & wxNO) ? wxID_NO : (style & wxCANCEL) ? wxID_CANCEL : wxID_OK;
    return ans.value("id", def);
}

}} // namespace Slic3r::GUI
