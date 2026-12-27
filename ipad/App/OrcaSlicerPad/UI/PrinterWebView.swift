import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The Device tab's page as `device.state` gives it (2.5.1 MainFrame::load_printer_url, Plater::update_ui_from_settings):
/// the selected host's web address, the API key its requests carry, and the connection text when there is no address.
struct DevicePage: Equatable {
    var url = "", apikey = "", hostType = -1
    var bblTab = false      // Bambu's own Device page (its network plug-in, not on iPad)
    var devTools = false
    var messages = false    // the page talks to the core (Elegoo)
    var printHost = ""      // the address prints are sent to; the page may be on another port of the same printer
    var noTitle = "", noMessage = ""
    var known = false       // false: the engine gave no page (the mock)

    init() {}
    init(_ r: [String: Any]) {
        guard let p = r["page"] as? [String: Any] else { return }
        known = true
        url = JSON.string(r, "url"); apikey = JSON.string(r, "apikey"); hostType = JSON.int(p, "host_type", -1)
        bblTab = JSON.bool(p, "bbl_tab"); devTools = JSON.bool(p, "dev_tools"); messages = JSON.bool(p, "messages")
        printHost = JSON.string(p, "print_host")
        let none = p["no_connection"] as? [String: Any] ?? [:]
        noTitle = JSON.string(none, "title"); noMessage = JSON.string(none, "message")
    }

    /// The address to show: scheme, host and port only (the rest can carry an access code); "" for a page in the app.
    var address: String {
        guard let u = URLComponents(string: url), let host = u.host, !host.isEmpty else { return "" }
        return "\(u.scheme ?? "http")://\(host)" + (u.port.map { ":\($0)" } ?? "")
    }

    /// PrinterWebView::load_url loads again only when one of these changed.
    func sameAddress(as o: DevicePage) -> Bool { url == o.url && apikey == o.apikey && hostType == o.hostType && printHost == o.printHost }
}

/// 2.5.1 PrinterWebView: the printer's own web page inside the Device tab. One per window; it keeps the web view, so a
/// tab change does not load the page again.
@MainActor
final class PrinterPageModel: NSObject, ObservableObject {
    enum Phase: Equatable { case empty, loading, loaded, failed(String) }
    @Published private(set) var web: WKWebView?
    @Published private(set) var phase: Phase = .empty
    private(set) var page = DevicePage()
    private weak var app: AppModel?
    private var scripts: AnyCancellable?
    private var lastCrash = Date.distantPast
    private var pick: (id: Any, method: String)?

    /// The flow's checks: pages asked for, the last link handed to the browser, the last file picker's types.
    private(set) var loads = 0
    private(set) var lastOpened: URL?
    private(set) var lastPickTypes: [UTType] = []

    /// The Device tab shows `p`: loaded once, again when its address, key or host type changed, or after a failed load.
    func show(_ p: DevicePage, app: AppModel) {
        self.app = app
        if scripts == nil { scripts = app.devicePageScript.sink { [weak self] s in self?.run([s]) } }
        guard !p.url.isEmpty, !p.bblTab else { page = p; drop(); return }
        if web != nil, p.sameAddress(as: page) {
            page = p
            web?.isInspectable = p.devTools
            if case .failed = phase { load() }
            return
        }
        page = p
        build()
        load()
    }

    /// The Reload button and the reload_device_page shortcut (F5): the connection is read again, then the page loads.
    func reload() async {
        guard let app else { return }
        let old = page
        await app.refreshPrintActions(reload: true)
        let p = app.devicePage
        guard web != nil, p.sameAddress(as: old), page.sameAddress(as: old) else { return show(p, app: app) }
        if case .loaded = phase, web?.url != nil { phase = .loading; loads += 1; web?.reload() } else { load() }
    }

    private func drop() {
        web?.stopLoading()
        web?.navigationDelegate = nil
        web?.uiDelegate = nil
        web?.configuration.userContentController.removeAllUserScripts()
        web = nil
        phase = .empty
    }

    private func build() {
        guard let app else { return }
        drop()
        let dark = UITraitCollection.current.userInterfaceStyle == .dark
        let config = WebDialogController.pageConfiguration(app: app, dark: dark, script: "", handler: self)
        if let js = Self.keyScript(page) {
            config.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        config.allowsInlineMediaPlayback = true              // the printer's camera view
        config.mediaTypesRequiringUserActionForPlayback = []
        let w = WKWebView(frame: .zero, configuration: config)
        w.navigationDelegate = self
        w.uiDelegate = self
        w.isInspectable = page.devTools
        w.allowsBackForwardNavigationGestures = true
        w.accessibilityIdentifier = "device-web"
        web = w
    }

    /// The "host:port" pairs that may see the key: the page's own, and the print host's when it is the same machine
    /// (a web interface on port 80 that calls Moonraker on 7125). Another service on that machine gets none.
    static func keyAddresses(_ p: DevicePage) -> [String] {
        func parts(_ s: String) -> (scheme: String, host: String, port: Int)? {
            guard let u = URLComponents(string: s.contains("://") ? s : "http://" + s), let scheme = u.scheme?.lowercased(), PageTrust.web.contains(scheme),
                  var host = u.host?.lowercased(), !host.isEmpty else { return nil }
            if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }   // IPv6, as location.hostname has it
            return (scheme, host, u.port ?? PageTrust.standardPort(scheme))
        }
        guard let page = parts(p.url) else { return [] }
        var list = ["\(page.host):\(page.port)"]
        if page.scheme == "http", page.port == 80 { list.append("\(page.host):443") }   // the printer's own move to https
        if let api = parts(p.printHost), api.host == page.host { list.append("\(api.host):\(api.port)") }
        return list
    }

    /// PrinterWebView::SendAPIKey: the page's requests carry the key. Only pages of the printer's own addresses get it, and
    /// only for requests to them (2.5.1 adds it to every request, also those to other sites).
    static func keyScript(_ p: DevicePage) -> String? {
        let own = keyAddresses(p)
        guard !p.apikey.isEmpty, !own.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: [own, p.apikey]), let args = String(data: data, encoding: .utf8) else { return nil }
        return """
            (function (a) {
                const mine = function (u) { return a[0].includes(u.hostname + ':' + (u.port || (u.protocol === 'https:' ? 443 : 80))); };
                if (!mine(location) || !window.fetch) return;
                const send = window.fetch;
                window.fetch = function (input, init) {
                    try {
                        const to = new URL(input instanceof Request ? input.url : String(input), document.baseURI);
                        if (mine(to)) {
                            const h = new Headers((init && init.headers) || (input instanceof Request ? input.headers : undefined));
                            h.set('X-API-Key', a[1]);
                            init = Object.assign({}, init, { headers: h });
                        }
                    } catch (e) {}
                    return send.call(this, input, init);
                };
            })(\(args));
            """
    }

    private func load() {
        guard let web else { return }
        guard let url = URL(string: page.url) else { phase = .failed("The printer's address is not valid."); return }
        // The flow's presets hold a real printer's address: a test opens only the mock hosts on this Mac.
        if ScriptedFlow.isRequested, !url.isFileURL, url.host != "127.0.0.1" { phase = .failed("Not opened in a test."); return }
        phase = .loading
        loads += 1
        if url.isFileURL { WebDialogController.load(page.url, in: web) } else { web.load(URLRequest(url: url, timeoutInterval: 30)) }
    }

    private func run(_ list: [String]) {
        guard let web, page.messages else { return }
        for js in list where !js.isEmpty { web.evaluateJavaScript(js) { _, e in if let e { log("device page script: \(e.localizedDescription)") } } }
    }

    private func failed(_ error: Error) {
        let e = error as NSError
        // a load the next one replaced, or a link the policy sent elsewhere, is no failure
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) {
            if phase == .loading, web?.isLoading == false { phase = web?.url == nil ? .empty : .loaded }
            return
        }
        log("device page: \(e.domain) \(e.code)")
        phase = .failed(e.localizedDescription)
    }

    private func openOutside(_ url: URL?) {
        guard let url else { return }
        lastOpened = url
        #if DEBUG
        if CloudModel.testSuppressBrowser { return }
        #endif
        UIApplication.shared.open(url)
    }

    private var presenter: UIViewController? {
        guard var p = web?.window?.rootViewController else { return nil }
        while let next = p.presentedViewController { p = next }
        return p is UIAlertController ? nil : p
    }
}

extension PrinterPageModel: WKNavigationDelegate {
    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        if ["http", "https", "file", "about", "blob", "data"].contains(url?.scheme?.lowercased() ?? "about") { return decisionHandler(.allow) }
        if action.navigationType == .linkActivated { openOutside(url) }   // mailto: and the like
        decisionHandler(.cancel)
    }
    func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { if w === web { phase = .loading } }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { if w === web { phase = .loaded } }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError error: Error) { if w === web { failed(error) } }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError error: Error) { if w === web { failed(error) } }

    /// The page's process ended (iPadOS took its memory): on screen it loads again at once, but not over and over.
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
        guard w === web else { return }
        phase = .failed("The page stopped.")
        if w.window != nil, Date().timeIntervalSince(lastCrash) > 60 { load() }
        lastCrash = Date()
    }
}

extension PrinterPageModel: WKUIDelegate {
    /// PrinterWebView::OnNewWindow: a link that asks for a new window opens in the browser.
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = action.request.url, ["http", "https"].contains(u.scheme?.lowercased() ?? "") { openOutside(u) }
        return nil
    }

    // The page's own alert(), confirm() and prompt() (Mainsail and Fluidd ask with them): WebKit shows none by itself.
    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler done: @escaping @MainActor () -> Void) {
        ask(m, field: nil, cancel: false) { _ in done() }
    }
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler done: @escaping @MainActor (Bool) -> Void) {
        ask(m, field: nil, cancel: true) { done($0 != nil) }
    }
    func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt m: String, defaultText: String?, initiatedByFrame f: WKFrameInfo, completionHandler done: @escaping @MainActor (String?) -> Void) {
        ask(m, field: defaultText ?? "", cancel: true, done)
    }
    private func ask(_ message: String, field: String?, cancel: Bool, _ done: @escaping @MainActor (String?) -> Void) {
        guard let presenter else { return done(nil) }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        if let field { a.addTextField { $0.text = field } }
        if cancel { a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done(nil) }) }
        a.addAction(UIAlertAction(title: "OK", style: .default) { [weak a] _ in done(a?.textFields?.first?.text ?? "") })
        presenter.present(a, animated: true)
    }
}

/// ElegooPrinterWebViewHandler: the page's messages go to the core, its answers run in the page; "open a file" shows the
/// file picker, and the core accepts only the file picked there.
extension PrinterPageModel: WKScriptMessageHandler, UIDocumentPickerDelegate {
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard page.messages, m.webView === web, m.frameInfo.isMainFrame, let text = m.body as? String, let app else { return }
        Task {
            let r: [String: Any]
            do { r = try await app.engine.call(Cmd.devicePageMessage, ["message": text]) }
            catch { return log("device page message: \(error.localizedDescription)") }
            run(r["scripts"] as? [String] ?? [])
            if let p = r["pick"] as? [String: Any] { openPicker(p) }
        }
    }

    private func openPicker(_ p: [String: Any]) {
        let id = p["id"] ?? NSNull(), method = JSON.string(p, "method")
        lastPickTypes = Self.types(filter: JSON.string(p, "filter"))
        guard let presenter else { return picked(id, method, nil) }
        pick = (id, method)
        let c = UIDocumentPickerViewController(forOpeningContentTypes: lastPickTypes, asCopy: true)
        c.title = JSON.string(p, "title")
        c.delegate = self
        presenter.present(c, animated: true)
    }

    /// A wx filter ("G-code (*.gcode;*.gco)|*.gcode;*.gco|All files|*.*") as document types.
    static func types(filter: String) -> [UTType] {
        let parts = filter.components(separatedBy: "|")
        var exts: [String] = []
        for i in stride(from: 1, to: parts.count, by: 2) { exts += parts[i].components(separatedBy: ";") }
        exts = exts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if exts.isEmpty || exts.contains("*.*") || exts.contains("*") { return [.item] }
        let types = DriveFolder.types(for: exts.map { $0.replacingOccurrences(of: "*.", with: "") })
        return types.isEmpty ? [.item] : types
    }

    private func picked(_ id: Any, _ method: String, _ path: String?) {
        guard let app else { return }
        var a: [String: Any] = ["id": id, "method": method]
        if let path { a["path"] = path }
        Task { if let r = try? await app.engine.call(Cmd.devicePagePicked, a) { run(r["scripts"] as? [String] ?? []) } }
    }
    func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let p = pick else { return }
        pick = nil
        picked(p.id, p.method, urls.first?.path)
    }
    func documentPickerWasCancelled(_ c: UIDocumentPickerViewController) {
        guard let p = pick else { return }
        pick = nil
        picked(p.id, p.method, nil)
    }
}

/// The model's web view in the tab.
struct PrinterPageView: UIViewRepresentable {
    @ObservedObject var model: PrinterPageModel

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .systemBackground
        v.clipsToBounds = true
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {
        for s in v.subviews where s !== model.web { s.removeFromSuperview() }
        guard let w = model.web, w.superview !== v else { return }
        w.frame = v.bounds
        w.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        v.addSubview(w)
    }
}

/// The Device tab: the selected printer's own web page (2.5.1 PrinterWebView), with a line above it for what the desktop
/// has in its menus and sidebar: reload, the connection dialog, the printer's status and the upload queue.
struct DeviceTabView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    var body: some View { DeviceTab(model: win.printerPage) }
}

private struct DeviceTab: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject var model: PrinterPageModel
    @State private var status: [String: Any] = [:]
    @State private var statusID = 0   // the check whose answer is awaited (0: none)
    @State private var editing = false
    @State private var showStatus = false

    var body: some View {
        let d = density.current, page = app.devicePage
        Group {
            if page.known ? page.url.isEmpty && !page.bblTab : app.currentPhysicalPrinter == nil {
                ContentUnavailableView {
                    Label(page.noTitle.isEmpty ? "Printer Connection" : page.noTitle, systemImage: "printer")
                } description: {
                    Text(page.noMessage.isEmpty ? "Please set up your printer connection to view the device." : page.noMessage)
                } actions: {
                    Button("Add Physical Printer…") { editing = true }.buttonStyle(.borderedProminent).tint(Theme.accent)
                        .flowTarget("device-add") { editing = true }
                }
            } else {
                VStack(spacing: 0) {
                    header(d, page)
                    Divider()
                    if !page.known { ScrollView { cards(d).padding(20) } }   // the mock engine has no page
                    else if page.bblTab { bambu } else { web(page) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $editing) { PhysicalPrinterView().environmentObject(app) }
        .task {
            await app.refreshPhysicalPrinters()
            await app.refreshPrintActions()
        }
        .onAppear { model.show(app.devicePage, app: app) }
        .onChange(of: app.devicePage) { model.show(app.devicePage, app: app) }
        .onChange(of: connectionKey) { status = [:]; statusID = 0 }
        .onChange(of: JSON.int(app.deviceStatus, "id")) { takeStatus() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deviceTab")
    }

    private func header(_ d: Density, _ page: DevicePage) -> some View {
        let p = app.currentPhysicalPrinter ?? [:]
        let detail = [hostLabel(JSON.string(p, "host_type")), page.address].filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(JSON.string(p, "name").isEmpty ? app.printer?.name ?? "" : JSON.string(p, "name")).font(.system(size: d.font, weight: .semibold)).lineLimit(1)
                Text(detail).font(.system(size: d.smallFont)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if page.known && !page.bblTab {
                Button { Task { await model.reload() } } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Reload").tip("Reload")
                    .flowTarget("device-reload") { Task { await model.reload() } }
            }
            if page.known {
                Button("Status") { showStatus = true }
                    .flowTarget("device-show-status") { showStatus = true }
                    .popover(isPresented: $showStatus) {
                        ScrollView { cards(d).padding(16) }.frame(minWidth: 380, minHeight: 260)
                            .task { if status.isEmpty && app.printerIsUser { await refresh() } }
                    }
            }
            Button("Connection…") { editing = true }.flowTarget("device-edit") { editing = true }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
        .padding(.vertical, 4)
    }

    private func web(_ page: DevicePage) -> some View {
        PrinterPageView(model: model)
            .ignoresSafeArea(.container, edges: .bottom)
            .overlay(alignment: .top) { if model.phase == .loading { ProgressView().padding(20) } }
            .overlay {
                if case .failed(let why) = model.phase {
                    ContentUnavailableView {
                        Label("The printer's page could not be loaded", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(page.address.isEmpty ? why : "\(page.address)\n\(why)")
                    } actions: {
                        Button("Reload") { Task { await model.reload() } }.buttonStyle(.borderedProminent).tint(Theme.accent)
                            .flowTarget("device-error-reload") { Task { await model.reload() } }
                    }
                    .background(Color(uiColor: .systemBackground))
                }
            }
    }

    private var bambu: some View {
        ContentUnavailableView {
            Label("No Device page", systemImage: "printer")
        } description: {
            Text("Bambu Lab's Device page needs the Bambu network plug-in, which does not exist for iPad. To see a print host's web page here, turn on “Use 3rd-party print host” in the printer settings and enter a Device UI address in the connection.")
                .frame(maxWidth: 520)
        } actions: {
            Button("Connection…") { editing = true }.buttonStyle(.borderedProminent).tint(Theme.accent)
        }
        .flowFrame("device-bambu")
    }

    private var connectionKey: String {
        let p = app.currentPhysicalPrinter ?? [:]
        return [JSON.string(p, "name"), JSON.string(p, "host"), JSON.string(p, "host_type")].joined(separator: "|")
    }

    private func cards(_ d: Density) -> some View {
        VStack(alignment: .leading, spacing: 14) { statusCard(d); uploadsCard(d) }
            .frame(maxWidth: 720, alignment: .leading)
    }

    /// `device.status`, asked when the card shows: by itself only for a user preset's connection (a system preset's host is
    /// the vendor profile's default address).
    private func statusCard(_ d: Density) -> some View {
        let online = JSON.bool(status, "online"), checked = !status.isEmpty, checking = statusID != 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(!checked ? Color.secondary : online ? Theme.accent : Color.red).frame(width: 10, height: 10)
                Text(checking ? "Checking…" : !checked ? "Not checked" : online ? "Online" : "Offline")
                    .font(.system(size: d.font, weight: .semibold))
                Spacer()
                if checking {
                    ProgressView().controlSize(.small)
                } else if checked {
                    Button { Task { await refresh() } } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Refresh")
                } else {
                    Button("Check status") { Task { await refresh() } }.accessibilityIdentifier("device-check")
                }
            }
            if !checked && !app.printerIsUser {
                Text("This is the printer profile's default address. Check it only if it is your printer's.")
                    .font(.system(size: d.smallFont)).foregroundStyle(.secondary)
            }
            Text(JSON.string(status, "message")).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("device-status")
    }

    private func uploadsCard(_ d: Density) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Upload queue").font(.system(size: d.font, weight: .semibold))
            if app.uploads.isEmpty {
                Text("No uploads.").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
            }
            ForEach(app.uploads.indices, id: \.self) { i in
                let j = app.uploads[i]
                HStack {
                    Text(JSON.string(j, "file")).lineLimit(1)
                    Spacer()
                    Text(JSON.string(j, "status", JSON.string(j, "state"))).foregroundStyle(.secondary)
                    if JSON.string(j, "state") == "progress" { Text("\(JSON.int(j, "progress"))%").monospacedDigit() }
                }
                .font(.system(size: d.smallFont))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("device-uploads")
    }

    private func hostLabel(_ id: String) -> String {
        app.hostTypes.first { JSON.string($0, "id") == id }.map { JSON.string($0, "label") } ?? id
    }

    private func refresh() async {
        guard app.hasPhysicalPrinter else { status = [:]; return }
        // A printer that is off takes 10 seconds to say so: the engine does not wait for it (`device_status` event).
        guard let r = await app.run(Cmd.deviceStatus, ["async": true]) else { return }
        guard JSON.bool(r, "pending") else { status = r; return }
        statusID = JSON.int(r, "id")
        takeStatus()   // it may be there already
    }

    /// The answer of an older check, or of a printer that is no longer selected, is dropped.
    private func takeStatus() {
        guard statusID != 0, JSON.int(app.deviceStatus, "id") == statusID else { return }
        status = app.deviceStatus
        statusID = 0
    }
}
