// The crash guard of the OrcaCore bridge: every Objective-C++ entry point and every job thread runs its C++ inside
// guard(), which catches everything and classifies it for OCErrorCode. Nothing C++ ever reaches Swift.
#pragma once
#include <functional>
#include <string>

#include <nlohmann/json.hpp>

namespace orca {

struct GuardFailure
{
    int         code{0};      // OCErrorCode; 0 = no failure
    std::string kind;         // "usage", "invalidConfig", "io", "slicing", "canceled", "outOfMemory", "internal"
    std::string type;         // demangled C++ type name
    std::string message;      // what()
    explicit operator bool() const { return code != 0; }
};

// Runs fn; returns the failure (code 0 on success). noexcept: an escape would stop right here in the debugger.
GuardFailure guard(const std::function<void()> &fn) noexcept;

// Reports a failure caught outside a call (job threads, viewport methods) as an "error" event and to os_log.
void report_failure(const std::string &where, const GuardFailure &f) noexcept;

// The JSON results of Core::init, kept for the "core.info" command.
void            set_init_info(const nlohmann::json &info);
nlohmann::json  init_info();

} // namespace orca
