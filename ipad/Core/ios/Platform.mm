// iOS platform layer of OrcaCore: logging (os_log) for the lifted core's __android_log_* calls.
#import <Foundation/Foundation.h>
#include <os/log.h>
#include <sys/sysctl.h>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <mutex>
#include <string>
#include <unordered_map>

#include "android/log.h"

static os_log_t category_log(const char *tag)
{
    static std::mutex m;
    static std::unordered_map<std::string, os_log_t> logs;
    std::lock_guard<std::mutex> l(m);
    const std::string key = tag ? tag : "core";
    auto it = logs.find(key);
    if (it == logs.end()) it = logs.emplace(key, os_log_create("dev.orcaslicerpad.core", key.c_str())).first;
    return it->second;
}

static os_log_type_t log_type(int prio)
{
    if (prio >= ANDROID_LOG_FATAL) return OS_LOG_TYPE_FAULT;
    if (prio >= ANDROID_LOG_ERROR) return OS_LOG_TYPE_ERROR;
    if (prio >= ANDROID_LOG_INFO) return OS_LOG_TYPE_DEFAULT;
    return OS_LOG_TYPE_DEBUG;
}

extern "C" int __android_log_write(int prio, const char *tag, const char *text)
{
    os_log_with_type(category_log(tag), log_type(prio), "%{public}s", text ? text : "");
    return 1;
}

extern "C" int __android_log_print(int prio, const char *tag, const char *fmt, ...)
{
    char buf[2048];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    return __android_log_write(prio, tag, buf);
}

// T43: what the Help menu's dialogs tell about the iPad (NetworkTest.cpp, Troubleshoot.cpp; any thread)
static std::string sysctl_text(const char *name)
{
    char   buf[256] = "";
    size_t n = sizeof buf - 1;
    return sysctlbyname(name, buf, &n, nullptr, 0) == 0 ? std::string(buf) : std::string();
}

namespace orca {
// "Version 27.2 (Build 24C55)", as wxGetOsDescription ends on macOS
std::string ios_version_text()
{
    @autoreleasepool { return NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String ?: ""; }
}
void ios_version(int &major, int &minor, int &patch)
{
    const NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    major = int(v.majorVersion), minor = int(v.minorVersion), patch = int(v.patchVersion);
}
// "iPad17,1"
std::string ios_model()
{
    if (const char *sim = getenv("SIMULATOR_MODEL_IDENTIFIER")) return sim;
    return sysctl_text("hw.machine");
}
// "Apple M5"; an iPadOS that keeps the name to itself: the model
std::string ios_cpu()
{
    const std::string brand = sysctl_text("machdep.cpu.brand_string");
    return brand.empty() ? ios_model() : brand;
}
} // namespace orca
