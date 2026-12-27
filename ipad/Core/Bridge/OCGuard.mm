// The crash guard's classification (C++ exception -> OCErrorCode) and the commands the iOS bridge adds to the core's
// table: core.info, preview.info, and slice.cancel as a pure command.
#include "OCGuard.hpp"

#include <cxxabi.h>
#include <ios>
#include <mutex>
#include <new>
#include <typeinfo>

#include <boost/filesystem.hpp>

#include "android/log.h"
#include "Core.hpp"
#include "Host.hpp"
#include "Plater.hpp"
#include "Preview.hpp"
#include "Slicer.hpp"
#include "libslic3r/Config.hpp"
#include "libslic3r/Exception.hpp"
#include "libslic3r/PrintBase.hpp"

#import "OrcaCore.h"

namespace orca {

static std::string demangle(const char *name)
{
    if (!name) return "?";
    int   status = 0;
    char *d = abi::__cxa_demangle(name, nullptr, nullptr, &status);
    std::string out = (status == 0 && d) ? d : name;
    free(d);
    return out;
}

static GuardFailure failure(OCErrorCode code, const char *kind, const std::string &type, const std::string &message)
{
    GuardFailure f;
    f.code = int(code);
    f.kind = kind;
    f.type = type;
    f.message = message;
    return f;
}

GuardFailure guard(const std::function<void()> &fn) noexcept
{
    try {
        try {
            fn();
            return {};
        } catch (const Slic3r::CanceledException &e) {
            return failure(OCErrorCanceled, "canceled", "Slic3r::CanceledException", "canceled");
        } catch (const CommandError &e) {
            return failure(OCErrorUsage, "usage", demangle(typeid(e).name()), e.what());
        } catch (const nlohmann::json::exception &e) {   // an argument of the wrong type (a["x"].get<std::string>())
            return failure(OCErrorUsage, "usage", demangle(typeid(e).name()), e.what());
        } catch (const Slic3r::InvalidArgument &e) {
            return failure(OCErrorUsage, "usage", demangle(typeid(e).name()), e.what());
        } catch (const Slic3r::SlicingError &e) {
            return failure(OCErrorSlicing, "slicing", demangle(typeid(e).name()), e.what());
        } catch (const Slic3r::SlicingErrors &e) {
            return failure(OCErrorSlicing, "slicing", demangle(typeid(e).name()), e.what());
        } catch (const Slic3r::ExportError &e) {
            return failure(OCErrorSlicing, "slicing", demangle(typeid(e).name()), e.what());
        } catch (const Slic3r::ConfigurationError &e) {   // BadOptionValueException, UnknownOptionException, ...
            return failure(OCErrorInvalidConfig, "invalidConfig", demangle(typeid(e).name()), e.what());
        } catch (const Slic3r::IOError &e) {              // FileIOError, ...
            return failure(OCErrorIO, "io", demangle(typeid(e).name()), e.what());
        } catch (const boost::filesystem::filesystem_error &e) {
            return failure(OCErrorIO, "io", demangle(typeid(e).name()), e.what());
        } catch (const std::ios_base::failure &e) {
            return failure(OCErrorIO, "io", demangle(typeid(e).name()), e.what());
        } catch (const std::bad_alloc &e) {
            return failure(OCErrorOutOfMemory, "outOfMemory", demangle(typeid(e).name()), e.what());
        } catch (const std::exception &e) {
            return failure(OCErrorInternal, "internal", demangle(typeid(e).name()), e.what());
        } catch (...) {
            std::type_info *t = abi::__cxa_current_exception_type();
            return failure(OCErrorInternal, "internal", t ? demangle(t->name()) : "...", "unknown C++ exception");
        }
    } catch (...) {   // building the failure itself threw (bad_alloc while copying the message)
        GuardFailure f;
        f.code = int(OCErrorInternal);
        return f;
    }
}

void report_failure(const std::string &where, const GuardFailure &f) noexcept
{
    try {
        __android_log_print(ANDROID_LOG_ERROR, "guard", "%s: %s (%s)", where.c_str(), f.message.c_str(), f.type.c_str());
        Host::event("error", {{"where", where}, {"kind", f.kind}, {"type", f.type}, {"message", f.message}});
    } catch (...) {
    }
}

static std::mutex     s_info_mutex;
static nlohmann::json s_info = nlohmann::json::object();
void set_init_info(const nlohmann::json &info)
{
    std::lock_guard<std::mutex> l(s_info_mutex);
    s_info = info;
}
nlohmann::json init_info()
{
    std::lock_guard<std::mutex> l(s_info_mutex);
    return s_info;
}

// --- iOS commands (documented in Docs/contracts/commands.md)
static Commands reg_ios({
    {"core.info", [](const json &) { return init_info(); }},
    // the preview's legend / slider state without a frame: loads the plate's result when needed
    {"preview.info", [](const json &a) {
        Preview &pv = Preview::get();
        pv.ensure_viewer();
        if (a.contains("plate")) pv.show_plate(a["plate"].get<int>());
        pv.update();
        return pv.info_locked();
    }},
});

static PureCommands reg_ios_pure({
    {"slice.cancel", [](const json &) { Slicer::get().cancel(); return json(true); }},
});

} // namespace orca
