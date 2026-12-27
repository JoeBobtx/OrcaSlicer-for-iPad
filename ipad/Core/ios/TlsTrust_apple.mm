// iOS (round 4): HTTPS certificate checks for every libcurl handle the core makes (Slic3r::Http, Patches/0005).
// libcurl was built with a CA file path (/etc/ssl/cert.pem) that doesn't exist on iOS, so on a real iPad every verified
// request failed with error 77 (the Simulator could read the Mac's file and hid it). Here:
//   - verification is always on (VERIFYPEER 1, VERIFYHOST 2); nothing in the core turns it off;
//   - without a CA file of its own, a handle has no CAINFO / CAPATH, and OpenSSL's chain check is replaced by the iOS
//     trust store: the peer's chain goes to SecTrust with an SSL policy for the host, SecTrustEvaluateWithError decides;
//   - with a print host's own CA file (printhost_cafile, Http::ca_file), OpenSSL checks the chain against that file.
// libcurl then checks the host name itself (VERIFYHOST 2). The Simulator and the device take the same path.
#import <Foundation/Foundation.h>
#import <Security/Security.h>

#include <string>

#include <boost/log/trivial.hpp>
#include <curl/curl.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>
#include <openssl/x509_vfy.h>

namespace orca {
namespace {

struct VerifyArg
{
    CURL *curl;
    bool  user_ca;   // the handle has its own CA file: OpenSSL against it, not SecTrust
};

void free_arg(void *, void *ptr, CRYPTO_EX_DATA *, int, long, void *) { delete static_cast<VerifyArg *>(ptr); }

int arg_index()
{
    static const int index = SSL_CTX_get_ex_new_index(0, nullptr, nullptr, nullptr, free_arg);
    return index;
}

// the host of the connection being verified (the handle's current URL); an IPv6 literal without its brackets
std::string host_of(CURL *curl)
{
    char *url = nullptr;
    if (!curl || curl_easy_getinfo(curl, CURLINFO_EFFECTIVE_URL, &url) != CURLE_OK || !url) return {};
    std::string host;
    if (CURLU *u = curl_url()) {
        char *h = nullptr;
        if (curl_url_set(u, CURLUPART_URL, url, 0) == CURLUE_OK && curl_url_get(u, CURLUPART_HOST, &h, 0) == CURLUE_OK && h) {
            host = h;
            curl_free(h);
        }
        curl_url_cleanup(u);
    }
    if (host.size() > 2 && host.front() == '[' && host.back() == ']') host = host.substr(1, host.size() - 2);
    return host;
}

int verify_chain(X509_STORE_CTX *sctx, void *argp)
{
    const VerifyArg *arg = static_cast<const VerifyArg *>(argp);
    if (arg && arg->user_ca) return X509_verify_cert(sctx);   // the print host's own CA file (loaded by libcurl)
    @autoreleasepool {
        NSMutableArray *certs = [NSMutableArray array];
        auto add = [&](X509 *x) {
            unsigned char *der = nullptr;
            const int len = i2d_X509(x, &der);
            if (len > 0) {
                SecCertificateRef c = SecCertificateCreateWithData(nullptr, (__bridge CFDataRef)[NSData dataWithBytes:der length:NSUInteger(len)]);
                if (c) [certs addObject:(__bridge_transfer id) c];
            }
            OPENSSL_free(der);
        };
        X509 *leaf = X509_STORE_CTX_get0_cert(sctx);
        if (leaf) add(leaf);
        if (STACK_OF(X509) *chain = X509_STORE_CTX_get0_untrusted(sctx))
            for (int i = 0; i < sk_X509_num(chain); ++i) {
                X509 *x = sk_X509_value(chain, i);
                if (x && (!leaf || X509_cmp(x, leaf) != 0)) add(x);
            }
        if (certs.count == 0) {
            X509_STORE_CTX_set_error(sctx, X509_V_ERR_UNSPECIFIED);
            return 0;
        }
        const std::string host = arg ? host_of(arg->curl) : std::string();
        NSString *name = host.empty() ? nil : [NSString stringWithUTF8String:host.c_str()];
        SecPolicyRef policy = SecPolicyCreateSSL(true, (__bridge CFStringRef) name);
        SecTrustRef  trust  = nullptr;
        const OSStatus st = SecTrustCreateWithCertificates((__bridge CFArrayRef) certs, policy, &trust);
        CFRelease(policy);
        CFErrorRef err = nullptr;
        const bool ok = st == errSecSuccess && trust && SecTrustEvaluateWithError(trust, &err);
        if (!ok) {
            // the reason, not the certificate or the URL
            NSString *why = err ? CFBridgingRelease(CFErrorCopyDescription(err)) : [NSString stringWithFormat:@"OSStatus %d", int(st)];
            BOOST_LOG_TRIVIAL(warning) << "TLS: the system trust store rejected the server certificate: " << (why.UTF8String ?: "?");
            X509_STORE_CTX_set_error(sctx, X509_V_ERR_CERT_UNTRUSTED);
        }
        if (err) CFRelease(err);
        if (trust) CFRelease(trust);
        return ok ? 1 : 0;
    }
}

// CURLOPT_SSL_CTX_FUNCTION: libcurl calls it for each new connection's SSL_CTX, after loading a CA file if one is set
CURLcode ssl_ctx_setup(CURL *curl, void *ssl_ctx, void *userptr)
{
    SSL_CTX *ctx = static_cast<SSL_CTX *>(ssl_ctx);
    auto    *arg = new VerifyArg{curl, userptr != nullptr};
    SSL_CTX_set_ex_data(ctx, arg_index(), arg);   // freed with the SSL_CTX
    SSL_CTX_set_cert_verify_callback(ctx, verify_chain, arg);
    return CURLE_OK;
}

} // namespace

// Http::priv::priv (no CA file) and Http::ca_file (a print host's own file), Patches/0005-ios-http-tls-trust.patch
void ios_tls_setup(void *handle, const char *user_ca_file)
{
    CURL      *curl    = static_cast<CURL *>(handle);
    const bool user_ca = user_ca_file && *user_ca_file;
    curl_easy_setopt(curl, CURLOPT_SSL_VERIFYPEER, 1L);
    curl_easy_setopt(curl, CURLOPT_SSL_VERIFYHOST, 2L);
    curl_easy_setopt(curl, CURLOPT_CAINFO, user_ca ? user_ca_file : nullptr);   // never the built-in /etc/ssl/cert.pem
    curl_easy_setopt(curl, CURLOPT_CAPATH, nullptr);
    curl_easy_setopt(curl, CURLOPT_SSL_CTX_FUNCTION, ssl_ctx_setup);
    curl_easy_setopt(curl, CURLOPT_SSL_CTX_DATA, user_ca ? reinterpret_cast<void *>(1) : nullptr);
}

} // namespace orca
