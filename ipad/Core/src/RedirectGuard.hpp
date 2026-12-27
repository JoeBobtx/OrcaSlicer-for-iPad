#pragma once
// Keeps a printer's key on the printer (security audit 2026-12-26, finding 18).
//
// When a server answers "that is at another address", libcurl repeats the request there. It leaves out
// "Authorization" and "Cookie" on another host, but it repeats every other header, and the print hosts' keys are
// in such headers (X-Api-Key, X-Token, serialNumber, checkCode). This stops the repeated request before it is sent.
// Still followed: the same host (also from http to https), and, for a printer reached by plain http, another name
// for the same IP address (octopi.local to 192.168.1.20). Used by upstream's Http.cpp (Core/CMakeLists.txt, ios_cut).
#include <cstring>
#include <string>
#include <strings.h>

#include <curl/curl.h>

namespace orca {

class RedirectGuard
{
public:
    // before curl_easy_perform; the guard must outlive the request
    void watch(CURL* curl, const curl_slist* headers)
    {
        m_curl = curl;
        m_first = Target{};
        m_blocked.clear();
        const bool secret = has_secret(headers);
        ::curl_easy_setopt(curl, CURLOPT_PREREQFUNCTION, secret ? &RedirectGuard::before_request : nullptr);
        ::curl_easy_setopt(curl, CURLOPT_PREREQDATA, secret ? this : nullptr);
    }

    // why the request was stopped; empty when it was not
    const std::string& blocked() const { return m_blocked; }

private:
    struct Target { std::string host, ip; bool https = false, proxied = false; };

    static bool has_secret(const curl_slist* headers)
    {
        for (; headers != nullptr; headers = headers->next)
            for (const char* name : { "X-Api-Key", "X-Token", "serialNumber", "checkCode" }) {
                const size_t n = std::strlen(name);
                if (headers->data != nullptr && ::strncasecmp(headers->data, name, n) == 0 && headers->data[n] == ':')
                    return true;
            }
        return false;
    }

    static int before_request(void* self, char* ip, char*, int, int)
    {
        return static_cast<RedirectGuard*>(self)->allowed(ip != nullptr ? ip : "") ? CURL_PREREQFUNC_OK : CURL_PREREQFUNC_ABORT;
    }

    bool allowed(const std::string& ip)
    {
        long  redirects = 0;
        char* url       = nullptr;
        ::curl_easy_getinfo(m_curl, CURLINFO_REDIRECT_COUNT, &redirects);
        ::curl_easy_getinfo(m_curl, CURLINFO_EFFECTIVE_URL, &url);
        Target now = parse(url);
        now.ip = ip;
        long proxy = 0;   // behind a proxy every host has the proxy's IP address
        ::curl_easy_getinfo(m_curl, CURLINFO_USED_PROXY, &proxy);
        now.proxied = proxy != 0;
        if (redirects == 0) { m_first = now; return true; }
        const bool same_host = !now.host.empty() && ::strcasecmp(now.host.c_str(), m_first.host.c_str()) == 0;
        const bool same_ip   = !m_first.https && !m_first.proxied && !now.proxied && !ip.empty() && ip == m_first.ip;
        if ((same_host || same_ip) && (now.https || !m_first.https)) return true;
        m_blocked = "The address sends OrcaSlicer on to another one (" + (now.https ? std::string("https://") : std::string("http://")) + now.host +
                    "). The printer's key was not sent there. If that is your printer, enter its address in the connection settings.";
        return false;
    }

    static Target parse(const char* url)
    {
        Target  t;
        CURLU*  u = ::curl_url();
        char*   part = nullptr;
        if (u == nullptr) return t;
        if (url != nullptr && ::curl_url_set(u, CURLUPART_URL, url, CURLU_GUESS_SCHEME) == CURLUE_OK) {
            if (::curl_url_get(u, CURLUPART_HOST, &part, 0) == CURLUE_OK) { t.host = part; ::curl_free(part); part = nullptr; }
            if (::curl_url_get(u, CURLUPART_SCHEME, &part, 0) == CURLUE_OK) { t.https = ::strcasecmp(part, "https") == 0; ::curl_free(part); }
        }
        ::curl_url_cleanup(u);
        return t;
    }

    CURL*       m_curl = nullptr;
    Target      m_first;
    std::string m_blocked;
};

} // namespace orca
