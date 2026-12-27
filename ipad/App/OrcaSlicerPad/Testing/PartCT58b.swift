import UIKit

/// FLOW_ONLY=t58b (feature list T58): the Orca Cloud sign-in sheet with the real core, as far as it goes without an
/// account. The mock cloud's login page speaks the real page's bridge (Scripts/mock-hosts/mock_cloud.py, LOGIN_PAGE).
/// - t58-page-down: a page that does not load says why; Try Again, tapped, loads it.
/// - t58-page: the desktop's user agent, and the page got its login_config (backend, PKCE) from the core.
/// - t58-email: the page's own email sign-in signs in; the sheet closes itself and the sync question comes.
/// - t58-provider: a provider's sign-in, started by the page, comes back through the core's local redirect.
/// - t58-cancel: Cancel closes the sheet, nobody is signed in, and it opens again.
extension ScriptedFlow {
    static let t58bSteps = ["t58-page-down", "t58-page", "t58-email", "t58-provider", "t58-cancel"]

    static func partCT58b(_ vc: MainViewController) async {
        let app = vc.app
        #if DEBUG
        guard !app.engine.isMock, let cloud = app.cloud else {
            for s in t58bSteps where want(s) { check(s, app.engine.isMock, "mock engine: cloud-login covers its page") }
            return
        }
        let ep = (try? await app.engine.call(Cmd.cloudSetEndpoints)) ?? [:]
        guard mockCloud != nil, JSON.bool(ep, "local_only") else {
            for s in t58bSteps where want(s) { check(s, false, "the core is not pointed at the local mock cloud: stopped before any cloud call") }
            return
        }
        func allViews(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(allViews) }
        func id() -> String { vc.topPresenter.view.accessibilityIdentifier ?? "" }
        func js(_ s: String) async -> Any? { await CloudLoginController.current?.evaluate(s) }
        func text() async -> String { await js("document.getElementById('status').textContent") as? String ?? "" }
        func openPage() async -> Bool {
            await cloud.logIn()
            return await wait(6) { id() == "cloudLogin" }
        }
        func ready() async -> Bool {
            for _ in 0..<40 {
                if await text() == "ready" { return true }
                try? await Task.sleep(for: .milliseconds(200))
            }
            return false
        }
        /// Signed in, the sheet gone by itself, and the sync question up; dismissed unanswered, then signed out.
        func signedIn() async -> (Bool, String) {
            let gone = await wait(15) { id() != "cloudLogin" && cloud.loginPage == nil }
            let logged = await wait(15) { cloud.loggedIn }
            let asked = await wait(6) { id() == "cloudAskSync" }
            return (gone && logged && asked && !cloud.name.isEmpty, "sheet closed itself \(gone), signed in \(logged) as \"\(cloud.name)\", sync question \(asked)")
        }
        func signOut() async -> Bool {
            if id() == "cloudAskSync" { vc.topPresenter.dismiss(animated: false); _ = await wait(3) { id() != "cloudAskSync" } }
            await cloud.logOut()
            return await wait(10) { !cloud.loggedIn }
        }
        if cloud.loggedIn { _ = await signOut() }
        vc.win.tab = .home
        defer { CloudModel.testSuppressBrowser = false }

        _ = await mockCloudCall("/__mock/seed", ["login_down": true])
        let shown = await openPage()
        let down = await wait(10) { CloudLoginController.current?.loadError != nil }
        let why = CloudLoginController.current?.loadError ?? ""
        try? await Task.sleep(for: .milliseconds(600))
        await screen("t58-page-down")
        _ = await mockCloudCall("/__mock/seed", ["login_down": false])
        // The empty-state view is UIKit's own, so its button is found by its name, as VoiceOver finds it.
        func named(_ name: String, _ o: NSObject, _ depth: Int = 0) -> NSObject? {
            if depth > 60 { return nil }
            if let b = o as? UIButton, [b.configuration?.title, b.currentTitle, b.titleLabel?.text].contains(name) { return b }
            if !(o is UIView) || o.isAccessibilityElement, o.accessibilityLabel == name { return o }
            var kids: [NSObject] = (o as? UIView)?.subviews ?? []
            if let els = o.accessibilityElements as? [NSObject] { kids += els } else {
                let n = o.accessibilityElementCount()
                if n != NSNotFound, n > 0 { kids += (0..<n).compactMap { o.accessibilityElement(at: $0) as? NSObject } }
            }
            for k in kids { if let f = named(name, k, depth + 1) { return f } }
            return nil
        }
        let root = CloudLoginController.current?.view.window
        let again = root.flatMap { named("Try Again", $0) }
        var how = "not found"
        if let v = again as? UIView {
            how = "touch on \(type(of: v))"
            await SyntheticTouch(v).tap(at: CGPoint(x: v.bounds.midX, y: v.bounds.midY))
            if !(await wait(3) { CloudLoginController.current?.pageLoaded == true }) { how += ", then activated \(v.accessibilityActivate())" }
        } else if let o = again { how = "activated \(type(of: o)) \(o.accessibilityActivate())" }
        else if let c = CloudLoginController.current {
            how += "; controller's view: \(c.view.subviews.map { "\(type(of: $0))" }), above it: \(sequence(first: c.view!, next: { $0.superview }).prefix(6).map { "\(type(of: $0))[\($0.subviews.map { "\(type(of: $0))" }.joined(separator: " "))]" })"
        }
        let loaded = await wait(10) { CloudLoginController.current?.pageLoaded == true && CloudLoginController.current?.loadError == nil }
        if want("t58-page-down") {
            check("t58-page-down", shown && down && why.contains("503") && again != nil && loaded,
                  "sheet \(shown), error \(down) \"\(why)\", Try Again there \(again != nil) (\(how)), page loaded after it \(loaded)")
        }

        let got = await ready()
        if want("t58-page") {
            let agent = await js("navigator.userAgent") as? String ?? ""
            let backend = await js("config ? config.backend_url : ''") as? String ?? ""
            let pkce = await js("config ? config.pkce.code_challenge_method + ' ' + config.pkce.redirect_uri : ''") as? String ?? ""
            await screen("t58-page")
            check("t58-page", got && agent.contains("BBL-Slicer/") && backend == mockCloud && pkce.hasPrefix("S256 http://"),
                  "login_config \(got), backend the mock's \(backend == mockCloud), PKCE \(pkce); user agent \(agent)")
        }
        if want("t58-email") {
            if id() != "cloudLogin" { _ = await openPage(); _ = await ready() }
            _ = await js("document.getElementById('email').click()")
            let r = await signedIn()
            await screen("t58-email")
            let out = await signOut()
            check("t58-email", r.0 && out, r.1 + ", signed out \(out)")
        }
        if want("t58-provider") {
            CloudModel.testSuppressBrowser = true   // the system's sign-in window asks first: the flow takes the browser's part
            if id() != "cloudLogin" { _ = await openPage() }
            let up = await ready()
            _ = await js("document.getElementById('github').click()")
            var url = ""
            for _ in 0..<20 where url.isEmpty {
                try? await Task.sleep(for: .milliseconds(200))
                if await text() == "Browser opened." { url = await js("authorizeURL") as? String ?? "" }
            }
            try? await Task.sleep(for: .milliseconds(500))   // the core's listener is up
            var status = 0
            if let u = URL(string: url), url.hasPrefix(mockCloud ?? "-"), let (_, resp) = try? await URLSession.shared.data(from: u) {
                status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            }
            let r = await signedIn()
            let out = await signOut()
            CloudModel.testSuppressBrowser = false
            check("t58-provider", up && status == 200 && r.0 && out,
                  "page ready \(up), redirect answered \(status), \(r.1), signed out \(out)")
        }
        if want("t58-cancel") {
            var one = await openPage()
            one = await ready() && one   // the sheet is up and its page there, as when a user presses Cancel
            (CloudLoginController.current?.navigationItem.leftBarButtonItem?.primaryAction).map { a in
                UIButton(primaryAction: a).sendActions(for: .primaryActionTriggered)
            }
            let closed = await wait(5) { id() != "cloudLogin" && cloud.loginPage == nil }
            let two = await openPage()
            let up = await ready()
            await cloud.cancelLogin()
            let closed2 = await wait(5) { id() != "cloudLogin" }
            check("t58-cancel", one && closed && !cloud.loggedIn && two && up && closed2,
                  "opened \(one), Cancel closed it \(closed), signed in \(cloud.loggedIn); opened again \(two), ready \(up), closed \(closed2)")
        }
        #else
        for s in t58bSteps where want(s) { check(s, false, "debug builds only") }
        #endif
    }
}
