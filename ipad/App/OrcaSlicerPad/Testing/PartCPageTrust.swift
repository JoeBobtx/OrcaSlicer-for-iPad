import UIKit
import WebKit

/// What a web page inside the app may do (security audit 2026-12-26). FLOW_ONLY=page-trust.
/// - page-trust-rules: which site's messages count as the opened page's, which links leave the app, and which addresses of
///   a printer get its key.
/// - page-trust-live: in a real web view a frame's message is refused and the page's own is taken; a page of the app that
///   another site replaced is not listened to; a link opens outside, a script cannot lead the view to another site.
extension ScriptedFlow {
    static let pageTrustSteps = ["page-trust-rules", "page-trust-live"]

    @MainActor private final class Listener: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var page: URL?
        weak var web: WKWebView?
        private(set) var taken: [String] = [], refused: [String] = []
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            let text = m.body as? String ?? "?"
            if PageTrust.accepts(m, in: web, page: page) { taken.append(text) } else { refused.append(text) }
        }
        func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            await PageTrust.localPage(action)
        }
        func reset() { taken = []; refused = [] }
    }

    static func partCPageTrust(_ vc: MainViewController) async {
        if want("page-trust-rules") {
            func site(_ page: String?, _ scheme: String, _ host: String, _ port: Int = 0) -> Bool {
                PageTrust.sameSite(page: page.flatMap { URL(string: $0) }, scheme: scheme, host: host, port: port)
            }
            let same = [site("https://a.com/x", "https", "a.com"), site("https://A.com", "https", "a.com", 443), site("http://a.com", "https", "a.com"),
                        site("http://1.2.3.4:81", "http", "1.2.3.4", 81), site("https://cloud.orcaslicer.com/l", "https", "auth.orcaslicer.com"),
                        site(nil, "file", ""), site("file:///p.html", "file", ""), site(nil, "", "")]
            let other = [site("https://a.com", "https", "b.com"), site("https://a.com", "http", "a.com"), site("https://a.com", "https", "a.com.b.com"),
                         site("https://a.com", "https", "a.com", 8443), site("http://1.2.3.4:81", "http", "1.2.3.4"), site("https://a.com", "file", ""),
                         site("https://cloud.orcaslicer.com", "http", "auth.orcaslicer.com"), site("https://cloud.orcaslicer.com", "https", "evilorcaslicer.com"),
                         site(nil, "https", "a.com"), site("file:///p.html", "http", "a.com")]
            let out = ["https://a.com", "HTTP://a.com", "mailto:a@b.c"].allSatisfy { PageTrust.opensOutside(URL(string: $0)) }
            let stays = ["tel:1", "file:///etc", "orcaslicer://open?file=x", "itms-services://x", "javascript:1"].allSatisfy { !PageTrust.opensOutside(URL(string: $0)) }
                && !PageTrust.opensOutside(nil)
            func keys(_ url: String, _ api: String) -> [String] {
                var p = DevicePage(); p.url = url; p.printHost = api; p.apikey = "k"
                return PrinterPageModel.keyAddresses(p)
            }
            let own = keys("http://1.2.3.4", "1.2.3.4:7125") == ["1.2.3.4:80", "1.2.3.4:443", "1.2.3.4:7125"]
            let apart = keys("http://ui.com:8080", "1.2.3.4") == ["ui.com:8080"]
            let six = keys("http://[fe80::1]:81/a", "") == ["[fe80::1]:81"]
            let none = keys("", "1.2.3.4").isEmpty && keys("file:///p.html", "1.2.3.4").isEmpty
            check("page-trust-rules", same.allSatisfy { $0 } && !other.contains(true) && out && stays && own && apart && six && none,
                  "same site \(same); another \(other); links out \(out), kept \(stays); key: own \(own), UI on another host \(apart), IPv6 \(six), none \(none)")
        }

        if want("page-trust-live") {
            #if DEBUG
            let old = CloudModel.testSuppressBrowser
            CloudModel.testSuppressBrowser = true
            defer { CloudModel.testSuppressBrowser = old }
            #endif
            let l = Listener(), config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.userContentController.add(l, name: "t")
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), configuration: config)
            l.web = web
            web.navigationDelegate = l
            vc.view.addSubview(web)
            defer { config.userContentController.removeAllScriptMessageHandlers(); web.removeFromSuperview() }
            func js(_ s: String) async { _ = try? await web.evaluateJavaScript(s + "; 1") }
            let html = """
                <a id="out" href="https://example.com/help">x</a><a id="app" href="orcaslicer://open?file=x">y</a>
                <iframe srcdoc="<script>window.webkit.messageHandlers.t.postMessage('frame')</script>"></iframe>
                <script>window.webkit.messageHandlers.t.postMessage('page')</script>
                """
            web.loadHTMLString(html, baseURL: nil)
            let first = await wait(10) { l.taken.count + l.refused.count >= 2 }
            let frame = first && l.taken == ["page"] && l.refused == ["frame"]
            // the app expects a site, this page is not on it
            l.reset(); l.page = URL(string: "https://cloud.orcaslicer.com/login")
            await js("window.webkit.messageHandlers.t.postMessage('late')")
            let site = await wait(5) { l.refused == ["late"] } && l.taken.isEmpty
            // another view's message
            l.reset(); l.page = nil; l.web = nil
            await js("window.webkit.messageHandlers.t.postMessage('view')")
            let view = await wait(5) { l.refused == ["view"] } && l.taken.isEmpty
            l.web = web
            var link = true, scheme = true
            #if DEBUG
            PageTrust.lastOpened = nil
            await js("document.getElementById('app').click()")
            try? await Task.sleep(for: .milliseconds(600))
            scheme = PageTrust.lastOpened == nil
            await js("document.getElementById('out').click()")
            link = await wait(5) { PageTrust.lastOpened?.absoluteString == "https://example.com/help" }
            PageTrust.lastOpened = nil
            #endif
            await js("location.href = 'http://127.0.0.1:17125/'")
            try? await Task.sleep(for: .milliseconds(1200))
            let kept = web.url?.host == nil
            #if DEBUG
            let quiet = PageTrust.lastOpened == nil
            #else
            let quiet = true
            #endif
            check("page-trust-live", frame && site && view && link && scheme && kept && quiet,
                  "frame refused, page taken \(frame); another site's page \(site); another view \(view); link outside \(link), an app's scheme not opened \(scheme); "
                  + "a script cannot lead the view away \(kept), nor open the browser \(quiet)")
        }
    }
}
