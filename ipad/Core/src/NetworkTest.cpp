// Help > Network Test (NetworkTestDialog): the dialog's tests are compiled from upstream on a stand-in dialog whose
// update_status sends the result labels and log lines to the app as "network_test" events.
#include <atomic>
#include <cstdio>
#include <ctime>
#include <iomanip>
#include <memory>
#include <sstream>
#include <string>
#include <boost/format.hpp>
#include <boost/thread.hpp>
#ifndef ORCA_IOS
#include <sys/system_properties.h>
#endif
#include <sys/utsname.h>

#include "Core.hpp"
#include "Host.hpp"
#include "libslic3r_version.h"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/Utils/Http.hpp"
#include "wx/string.h"
#include "wx/utils.h"

#ifdef ORCA_IOS
namespace orca {   // Core/ios/Platform.mm
std::string ios_version_text();
void        ios_version(int &major, int &minor, int &patch);
}
// as wxWidgets answers on macOS: "macOS Version 26.3 (Build 25D125)"
wxString wxGetOsDescription() { return wxString("iPadOS " + orca::ios_version_text()); }
int wxGetOsVersion(int *major, int *minor, int *micro)
{
    int a = 0, b = 0, c = 0;
    orca::ios_version(a, b, c);
    if (major) *major = a;
    if (minor) *minor = b;
    if (micro) *micro = c;
    return 0;
}
#else
// wxGetOsDescription / wxGetOsVersion of wxUniv on Linux: uname's system, release and machine
wxString wxGetOsDescription()
{
    char release[PROP_VALUE_MAX] = "", sdk[PROP_VALUE_MAX] = "";
    __system_property_get("ro.build.version.release", release);
    __system_property_get("ro.build.version.sdk", sdk);
    utsname u{};
    uname(&u);
    return wxString::Format("Android %s (API %s), %s %s %s ", release, sdk, u.sysname, u.release, u.machine);
}
int wxGetOsVersion(int *major, int *minor, int *micro)
{
    utsname u{};
    uname(&u);
    int a = 0, b = 0, c = 0;
    std::sscanf(u.release, "%d.%d.%d", &a, &b, &c);
    if (major) *major = a;
    if (minor) *minor = b;
    if (micro) *micro = c;
    return 0;
}
#endif

namespace orca { namespace nettest {
using namespace Slic3r;

#include "slic3r/GUI/NetworkTestTypes.inc"

static wxString NA_STR = _L("N/A");

struct NetworkTestDialog
{
    boost::thread    *test_job[TEST_JOB_MAX]{};
    boost::thread    *m_sequence_job{nullptr};
    std::atomic<bool> m_in_testing[TEST_JOB_MAX]{};
    bool              m_download_cancel = false;
    std::atomic<bool> m_closing{false};

    wxString get_studio_version();
    wxString get_os_info();
    wxString get_dns_info();
    void     start_all_job();
    void     start_all_job_sequence();
    void     start_test_bing_thread();
    void     start_test_github_thread();
    void     start_test_ping_thread();
    void     start_test_url(TestJob job, wxString name, wxString url);

    // EVT_UPDATE_RESULT's handler (init_bind): the job's result label, and the line of the log with its time
    void update_status(int job_id, wxString info)
    {
        if (m_closing) return;   // the sheet is gone: nothing shows the result, and a new sheet must not get it
        std::time_t       t        = std::time(0);
        std::tm          *now_time = std::localtime(&t);
        std::stringstream buf;
        buf << std::put_time(now_time, "%a %b %d %H:%M:%S");
        Host::event("network_test", {{"job", job_id}, {"text", info.ToStdString()}, {"log", buf.str() + ":" + info.ToStdString() + "\n"}});
    }

    // on_close: the running tests are waited for
    void join()
    {
        for (int i = 0; i < TEST_JOB_MAX; i++)
            if (test_job[i]) {
                test_job[i]->join();
                delete test_job[i];
                test_job[i] = nullptr;
            }
        if (m_sequence_job) {
            m_sequence_job->join();
            delete m_sequence_job;
            m_sequence_job = nullptr;
        }
    }
};

#include "slic3r/GUI/NetworkTest.inc"

// used on the engine thread only
static std::unique_ptr<NetworkTestDialog> g_dialog;
NetworkTestDialog &dialog()
{
    if (!g_dialog) g_dialog = std::make_unique<NetworkTestDialog>();
    return *g_dialog;
}

// iOS: the old dialog's tests may still wait for the network (up to 10 s each). They end in the background, without a
// word, so the engine does not wait for them (the desktop's on_close joins them on its UI thread).
static void retire_dialog()
{
    if (!g_dialog) return;
    NetworkTestDialog *old = g_dialog.release();
    old->m_download_cancel = true;
    old->m_closing         = true;
    boost::thread([old] {
        old->join();
        delete old;
    }).detach();
}

// whether the thread still works; one that ended is let go
static bool still_running(boost::thread *&t)
{
    if (!t) return false;
    if (!t->try_join_for(boost::chrono::milliseconds(0))) return true;
    delete t;
    t = nullptr;
    return false;
}

// the dialog opens: set_default and the static texts of the sizers
json open(const json &)
{
    retire_dialog();
    NetworkTestDialog &d = dialog();
    return {{"title", _u8L("Network Test")},
            {"start", _u8L("Start Test Multi-Thread")},
            {"start_sequence", _u8L("Start Test Single-Thread")},
            {"basic_info", _u8L("Basic Info")},
            {"version_title", _u8L("OrcaSlicer Version:")},
            {"version", d.get_studio_version().ToStdString()},
            {"sys_title", _u8L("System Version:")},
            {"sys", d.get_os_info().ToStdString()},
            {"tests", {{{"job", int(TEST_ORCA_JOB)}, {"button", _u8L("Test OrcaSlicer (GitHub)")}, {"title", _u8L("Test OrcaSlicer (GitHub):")}},
                       {{"job", int(TEST_BING_JOB)}, {"button", _u8L("Test bing.com")}, {"title", _u8L("Test bing.com:")}}}},
            {"na", NA_STR.ToStdString()},
            {"log_title", _u8L("Log Info")}};
}

json start(const json &a)
{
    NetworkTestDialog &d = dialog();
    const std::string what = a.value("what", "all");
    // a test that still runs is not started a second time ("all" = the desktop's start_all_job)
    if ((what == "all" || what == "github") && !still_running(d.test_job[TEST_ORCA_JOB])) d.start_test_github_thread();
    if ((what == "all" || what == "bing") && !still_running(d.test_job[TEST_BING_JOB])) d.start_test_bing_thread();
    if (what == "sequence" && !still_running(d.m_sequence_job)) d.start_all_job_sequence();
    return nullptr;
}

json close(const json &)
{
    dialog().m_download_cancel = true;
    dialog().m_closing = true;
    return nullptr;
}

}} // namespace orca::nettest

namespace orca {
static Commands reg({
    {"nettest.open", nettest::open},
    {"nettest.start", nettest::start},
    {"nettest.close", nettest::close},
});
} // namespace orca
