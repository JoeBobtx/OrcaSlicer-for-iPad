import SwiftUI
import UIKit
import WebKit

/// The account picture: the cloud avatar, else the initials, else a person icon.
struct AccountAvatar: View {
    @ObservedObject var cloud: CloudModel
    var size: CGFloat

    var body: some View {
        ZStack {
            if cloud.loggedIn, let url = cloud.avatar {
                AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { initials }
            } else if cloud.loggedIn {
                initials
            } else {
                Image(systemName: "person.crop.circle").resizable().scaledToFit().foregroundStyle(Theme.topBarText.opacity(0.85))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var initials: some View {
        Circle().fill(Theme.accent).overlay(Text(cloud.initials.isEmpty ? "?" : cloud.initials)
            .font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white))
    }
}

/// The top bar's account control: "Log in" when signed out, the avatar with the account menu when
/// signed in (the desktop's login and avatar).
struct AccountButton: View {
    @ObservedObject var cloud: CloudModel
    @EnvironmentObject var actions: WindowActions
    @EnvironmentObject var win: WindowModel
    let d: Density
    /// The compact top bar: the icon only.
    var compact = false

    var body: some View {
        Group {
            if cloud.loggedIn {
                Menu {
                    Section(cloud.name.isEmpty ? "Orca Cloud" : cloud.name) {
                        Button { Task { await cloud.syncPresets() } } label: { Label("Sync Presets", systemImage: "arrow.triangle.2.circlepath") }
                        Button { actions.perform(.presetBundle) } label: { Label("Preset Bundle…", systemImage: "shippingbox") }
                    }
                    Button(role: .destructive) { Task { await cloud.logOut() } } label: { Label("Log Out", systemImage: "rectangle.portrait.and.arrow.right") }
                } label: {
                    AccountAvatar(cloud: cloud, size: d.tool * 0.8).overlay(alignment: .bottomTrailing) {
                        if cloud.syncing { ProgressView().controlSize(.mini).tint(.white) }
                    }
                }
                .accessibilityIdentifier("account-menu")
            } else {
                Button { Task { await cloud.logIn() } } label: {
                    HStack(spacing: 6) {
                        AccountAvatar(cloud: cloud, size: d.smallIcon + 4)
                        if !d.isMac && !compact { Text("Log in").font(.system(size: d.font)) }
                    }
                    .foregroundStyle(Theme.topBarText.opacity(0.85))
                }
                .disabled(cloud.stealth)
                .accessibilityLabel("Log in")
                .accessibilityIdentifier("account-login")
                .flowFrame(cloud.stealth ? "account-login-off" : "account-login")
            }
        }
        .frame(height: d.tool)
        .padding(.horizontal, compact ? 2 : 4)
        .onAppear { DispatchQueue.main.async { win.accountControls += 1 } }
        .onDisappear { DispatchQueue.main.async { win.accountControls -= 1 } }
    }
}

/// Home's account card: who is signed in, the sync state, and the account actions.
struct HomeAccountCard: View {
    @ObservedObject var cloud: CloudModel
    @EnvironmentObject var actions: WindowActions
    let d: Density

    var body: some View {
        HStack(spacing: 12) {
            AccountAvatar(cloud: cloud, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(cloud.loggedIn ? (cloud.name.isEmpty ? "Orca Cloud" : cloud.name) : "Orca Cloud")
                    .font(.system(size: d.font + 1, weight: .semibold))
                Text(statusText).font(.system(size: d.smallFont)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            if cloud.loggedIn {
                if let next = cloud.conflicts.first ?? cloud.lastConflict {
                    Button("Resolve…") { cloud.conflict.send(next) }.buttonStyle(.borderedProminent).tint(.orange)
                        .accessibilityIdentifier("home-resolve-conflict")
                }
                Button("Sync Presets") { Task { await cloud.syncPresets() } }.buttonStyle(.bordered).disabled(cloud.syncing)
                Button("Log Out") { Task { await cloud.logOut() } }.buttonStyle(.bordered)
            } else {
                Button("Log in") { Task { await cloud.logIn() } }
                    .buttonStyle(.borderedProminent).tint(Theme.accent).disabled(cloud.stealth)
                    .accessibilityIdentifier("home-login")
            }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("home-account")
    }

    private var statusText: String {
        if cloud.stealth { return "Stealth mode is on: no cloud features (Preferences ▸ Online)." }
        guard cloud.loggedIn else { return "Log in to sync your presets with OrcaSlicer on your computer." }
        if cloud.syncing { return cloud.phase == "pulling" ? "Downloading presets…" : cloud.phase == "pushing" ? "Uploading presets…" : "Syncing…" }
        if !cloud.syncOn { return cloud.downloadOnly ? "Automatic sync is off. Sync Presets downloads your presets now." : "Automatic sync is off." }
        let mode = cloud.pullOnly ? " Download only." : ""
        let n = cloud.conflicts.count
        if n > 0 { return "\(n) conflict\(n == 1 ? "" : "s") to resolve.\(mode)" }
        if let t = cloud.status["last_pull"] as? Int ?? (cloud.status["last_pull"] as? NSNumber)?.intValue {
            return "Presets synced \(Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .omitted, time: .shortened)).\(mode)"
        }
        return "Preset sync is on.\(mode)"
    }
}

/// File ▸ Preset Bundle: the subscribed bundles (the desktop's Preset Bundle dialog, Subscribed).
struct PresetBundleView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirm: [String: Any]?

    var body: some View {
        NavigationStack {
            BundleList(cloud: app.cloud, confirm: $confirm)
                .navigationTitle("Preset Bundle")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Check for Updates") { Task { await app.cloud.checkBundles() } }.disabled(!app.cloud.loggedIn)
                    }
                }
        }
        .task { await app.cloud.refreshBundles() }
        .confirmationDialog("Unsubscribe?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            presenting: confirm) { b in
            Button("Unsubscribe", role: .destructive) { Task { await app.cloud.unsubscribe(JSON.string(b, "id")) } }
        } message: { b in
            Text("“\(JSON.string(b, "name"))” leaves your subscriptions in Orca Cloud, and its presets are removed from this iPad.")
        }
    }
}

private struct BundleList: View {
    @ObservedObject var cloud: CloudModel
    @Binding var confirm: [String: Any]?

    var body: some View {
        List {
            Section {
                if !cloud.loggedIn {
                    Text("Log in to Orca Cloud to use your subscribed bundles.").foregroundStyle(.secondary)
                } else if cloud.bundles.isEmpty {
                    Text("No subscribed bundles. Subscribe to bundles on cloud.orcaslicer.com.").foregroundStyle(.secondary)
                }
                ForEach(cloud.bundles.indices, id: \.self) { i in
                    let b = cloud.bundles[i]
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(JSON.string(b, "name")).font(.headline)
                            Text("Version \(JSON.string(b, "version"))\(JSON.string(b, "author").isEmpty ? "" : " · \(JSON.string(b, "author"))")")
                                .font(.caption).foregroundStyle(.secondary)
                            let n = ["printers", "filaments", "prints"].reduce(0) { $0 + ((b[$1] as? [Any])?.count ?? 0) }
                            if n > 0 { Text("\(n) preset\(n == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary) }
                            if JSON.bool(b, "not_found") { Text("No longer in Orca Cloud.").font(.caption).foregroundStyle(.orange) }
                            if JSON.bool(b, "unauthorized") { Text("No access any more.").font(.caption).foregroundStyle(.orange) }
                        }
                        Spacer()
                        if JSON.bool(b, "update_available") {
                            Button("Update") { Task { await cloud.updateBundle(JSON.string(b, "id")) } }.buttonStyle(.borderedProminent).tint(Theme.accent)
                        }
                        Button("Unsubscribe") { confirm = b }.buttonStyle(.bordered).disabled(cloud.downloadOnly)
                    }
                    .accessibilityIdentifier("bundle-\(i)")
                }
            } header: { Text("Subscribed") } footer: {
                if cloud.downloadOnly && !cloud.bundles.isEmpty {
                    Text("Unsubscribe is off while Download only is on (Preferences): it would change your Orca Cloud account.")
                }
            }
        }
    }
}

/// The login page in a web sheet with the desktop's `window.wx.postMessage` bridge: each message
/// goes to `cloud.login_message`, and the scripts it returns run in the page. Closing the sheet
/// cancels the login. A page that does not load says why, with Try Again (ZUserLogin::ShowErrorPage).
final class CloudLoginController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
    private let app: AppModel
    private var cloud: CloudModel { app.cloud }
    private let url: URL
    private var web: WKWebView!
    /// Set when the login ended or the core closed the sheet: dismissal then doesn't cancel.
    var finished = false
    /// The page is there (the desktop's m_networkOk); until then a slow or failed load shows the notice.
    private(set) var pageLoaded = false
    private(set) var loadError: String?
    private var slow: Task<Void, Never>?
    private var notice: UIContentUnavailableView?

    init(app: AppModel, url: URL) {
        self.app = app
        self.url = url
        super.init(nibName: nil, bundle: nil)
        title = "Log in to Orca Cloud"
    }
    required init?(coder: NSCoder) { fatalError() }

    #if DEBUG
    /// The scripted flow drives the page through the real bridge (test builds only).
    static weak var current: CloudLoginController?
    func evaluate(_ js: String) async -> Any? { try? await web.evaluateJavaScript(js) }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        #if DEBUG
        Self.current = self
        #endif
        view.backgroundColor = .systemBackground
        // the user agent and the "wx" bridge of every upstream page (WebView::CreateWebView, as ZUserLogin does)
        let config = WebDialogController.pageConfiguration(app: app, dark: traitCollection.userInterfaceStyle == .dark, script: "", handler: self)
        web = WKWebView(frame: view.bounds, configuration: config)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.navigationDelegate = self
        view.addSubview(web)
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancel() })
        load()
    }

    // MARK: Loading

    private func load() {
        pageLoaded = false
        loadError = nil
        show(notice: .loading())
        slow?.cancel()
        // the desktop's NETWORK_OFFLINE_TIMER: no page after 8 s. The load goes on, and a late page still shows.
        slow = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, !self.pageLoaded, self.loadError == nil else { return }
            self.showLoadError("Orca Cloud is not answering. Check the internet connection.")
        }
        if url.scheme == "data", let html = url.absoluteString.split(separator: ",", maxSplits: 1).last?.removingPercentEncoding {
            web.loadHTMLString(html, baseURL: nil)   // the mock engine's local page
        } else {
            web.load(URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData))
        }
    }

    private func showLoadError(_ why: String) {
        loadError = why
        var c = UIContentUnavailableConfiguration.empty()
        c.image = UIImage(systemName: "wifi.exclamationmark")
        c.text = "The sign-in page could not be loaded"
        c.secondaryText = why
        c.button = .borderedProminent()
        c.button.title = "Try Again"
        c.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.load() }
        show(notice: c)
    }

    /// The waiting or error page over the web view's place; nil: the web page shows.
    private func show(notice c: UIContentUnavailableConfiguration?) {
        notice?.removeFromSuperview()
        notice = nil
        web.isHidden = c != nil
        guard let c else { return }
        let v = UIContentUnavailableView(configuration: c)
        v.frame = view.bounds
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(v)
        notice = v
    }

    func webView(_ w: WKWebView, didCommit navigation: WKNavigation!) {
        slow?.cancel()
        pageLoaded = true
        loadError = nil
        show(notice: nil)
    }

    func webView(_ w: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ w: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }

    private func failed(_ error: Error) {
        let e = error as NSError
        // a load replaced by another one, or one the policy below refused (it has shown its own reason)
        if e.domain == NSURLErrorDomain, e.code == NSURLErrorCancelled { return }
        if e.domain == "WebKitErrorDomain", e.code == 102 { return }
        guard !pageLoaded else { return }   // a page that is there stays, as on the desktop
        slow?.cancel()
        log("cloud sign-in page: \(e.domain) \(e.code)")
        showLoadError(e.localizedDescription)
    }

    /// An error answer from the server is not the sign-in page.
    func webView(_ w: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame, !pageLoaded, let code = (response.response as? HTTPURLResponse)?.statusCode, code >= 400 else { return .allow }
        slow?.cancel()
        log("cloud sign-in page: HTTP \(code)")
        showLoadError("Orca Cloud answered with error \(code). Try again later.")
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
        guard !finished else { return }
        pageLoaded = false
        showLoadError("The page stopped.")
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String, PageTrust.accepts(message, in: web, page: url) else { return }
        Task { @MainActor in
            let r = await cloud.pageMessage(text)
            for js in r.scripts { _ = try? await web.evaluateJavaScript(js) }
            if r.closed { finished = true; dismiss(animated: true) }
        }
    }

    /// Links that leave the login site (terms, privacy) open in the browser.
    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        await PageTrust.signInPage(action)
    }

    private func cancel() {
        finished = true
        Task { await cloud.cancelLogin() }
        dismiss(animated: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Swiped away: the same as Cancel, unless the login finished.
        if isBeingDismissed || navigationController?.isBeingDismissed == true, !finished {
            finished = true
            Task { await cloud.cancelLogin() }
        }
    }
}
