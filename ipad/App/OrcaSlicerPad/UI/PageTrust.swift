import UIKit
import WebKit

/// What a web page inside the app may do. A page's messages reach the engine (sign-in tokens, presets, plug-ins), so
/// only the page the app opened may send them: not a frame inside it, and not another site the view was led to.
enum PageTrust {
    /// True when `m` comes from the main frame of `web` while that shows `page`'s site. `page` nil or not on the web:
    /// a page of the app itself (a file, or HTML the engine gave).
    @MainActor static func accepts(_ m: WKScriptMessage, in web: WKWebView?, page: URL?) -> Bool {
        let o = m.frameInfo.securityOrigin
        let ok = m.webView != nil && m.webView === web && m.frameInfo.isMainFrame
            && sameSite(page: page, scheme: o.protocol, host: o.host, port: o.port)
        if !ok { log("a web page's message was refused: it does not come from the page the app opened") }
        return ok
    }

    /// `port` 0: the scheme's own, as WKSecurityOrigin says it.
    nonisolated static func sameSite(page: URL?, scheme: String, host: String, port: Int) -> Bool {
        let scheme = scheme.lowercased(), host = host.lowercased()
        guard let page, let want = page.scheme?.lowercased(), web.contains(want) else { return !web.contains(scheme) && host.isEmpty }
        guard web.contains(scheme), let own = page.host?.lowercased(), !own.isEmpty else { return false }
        // Orca Cloud signs in on its own subdomains (cloud., auth.)
        if own.hasSuffix(".orcaslicer.com"), host.hasSuffix(".orcaslicer.com") { return scheme == "https" }
        guard host == own else { return false }
        if want == "http", scheme == "https" { return true }   // the server's own move to https
        return scheme == want && (port == 0 ? standardPort(scheme) : port) == (page.port ?? standardPort(want))
    }

    nonisolated static let web: Set<String> = ["http", "https"]
    nonisolated static func standardPort(_ scheme: String) -> Int { scheme == "https" ? 443 : 80 }

    /// Links that leave a page open in the browser or in Mail. Any other scheme would start another app on the page's word.
    nonisolated static func opensOutside(_ u: URL?) -> Bool { web.union(["mailto"]).contains(u?.scheme?.lowercased() ?? "") }

    @MainActor static func openOutside(_ u: URL?) async {
        guard let u, opensOutside(u) else { return }
        #if DEBUG
        lastOpened = u
        if CloudModel.testSuppressBrowser { return }
        #endif
        await UIApplication.shared.open(u)
    }
    #if DEBUG
    @MainActor static var lastOpened: URL?
    #endif

    /// The rule for a page of the app itself: its links open outside, and the view never leaves the app's pages.
    @MainActor static func localPage(_ action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let u = action.request.url, !["file", "about", "data", "blob"].contains(u.scheme?.lowercased() ?? "about") else { return .allow }
        if action.navigationType == .linkActivated || action.targetFrame == nil {
            await openOutside(u)
            return .cancel
        }
        return action.targetFrame?.isMainFrame == true ? .cancel : .allow
    }

    /// The rule for a sign-in page: it may move between sites, a new window opens outside.
    @MainActor static func signInPage(_ action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame == nil else { return .allow }
        await openOutside(action.request.url)
        return .cancel
    }
}
