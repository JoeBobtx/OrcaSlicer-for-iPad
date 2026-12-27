import UIKit
import UniformTypeIdentifiers
import WebKit

/// The 2.5.1 dialogs upstream draws as web pages (WebViewHostDialog): File > Preset Bundle (PresetBundleDialog) and
/// File > Export > Export Preset Bundle (ExportPresetBundleDialog), 820 × 660 as on the desktop. `webdialog.open {name}`
/// gives the page (a file URL in OrcaCoreResources), its title and the document-start script (host theme, strings, as
/// register_theme_user_scripts); each `window.wx.postMessage` goes to `webdialog.message {name, message}` and the
/// `scripts` it returns run back in the page (call_web_handler). `closed` closes the sheet, `open` opens another dialog
/// over it ("Export Presets" in the bundle list), `save {path, name}` hands the file the dialog wrote to the system's
/// save sheet (the desktop's wxFileDialog "Save preset bundle"). Closing the sheet ourselves sends `webdialog.close`.
final class WebDialogController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate, UIDocumentPickerDelegate {
    let app: AppModel
    let name: String
    private let page: [String: Any]
    private var web: WKWebView!
    private var closed = false
    /// T78 plugins_config: the preset's overrides, when the page saves and when it closes.
    private var onResult: ((String) -> Void)?
    private var pending: [String] = []            // the core's scripts from before the page was there
    private(set) var loaded = false
    private weak var main: MainViewController?

    /// Opens `name` from the core and presents it over what is on top of `main`, its sheet marked `id` for the scripted flow.
    @MainActor static func present(_ name: String, app: AppModel, over main: MainViewController, id: String,
                                   args: [String: Any] = [:], onResult: ((String) -> Void)? = nil) async {
        guard let r = await app.run(Cmd.webdialogOpen, args.merging(["name": name]) { $1 }) else { return }
        let vc = WebDialogController(app: app, name: name, page: r)
        vc.onResult = onResult
        vc.main = main
        if name == "speed_dial" {
            // T25 SpeedDialWebDialog: a borderless 540 pt panel over the window that follows the page height and
            // hides when it loses focus (a tap outside the popover; presentationControllerDidDismiss closes it)
            vc.modalPresentationStyle = .popover
            vc.preferredContentSize = CGSize(width: 540, height: 420)
            if let pop = vc.popoverPresentationController {
                let v: UIView = main.topPresenter.view
                pop.sourceView = v
                pop.sourceRect = CGRect(x: v.bounds.midX, y: v.safeAreaInsets.top + 72, width: 1, height: 1)
                pop.permittedArrowDirections = []
                pop.delegate = vc
            }
            vc.view.accessibilityIdentifier = id
            main.presentWhenFree(vc, dropped: { vc.close() })
            return
        }
        let nav = UINavigationController(rootViewController: vc)
        nav.modalPresentationStyle = .formSheet
        nav.preferredContentSize = name == "plugins" ? CGSize(width: 900, height: 820) : CGSize(width: 820, height: name == "terminal" ? 600 : 660)
        nav.view.accessibilityIdentifier = id
        nav.presentationController?.delegate = vc
        // An alert that was just answered may still be leaving: UIKit would drop the window without a word.
        main.presentWhenFree(nav, dropped: { vc.close() })
    }

    init(app: AppModel, name: String, page: [String: Any]) {
        self.app = app
        self.name = name
        self.page = page
        super.init(nibName: nil, bundle: nil)
        title = JSON.string(page, "title")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The open dialogs by name (the scripted flow reads them; Speed Dial opens once).
    static let open = NSMapTable<NSString, WebDialogController>.strongToWeakObjects()
    static func isOpen(_ name: String) -> Bool { open.object(forKey: name as NSString).map { !$0.closed } ?? false }
    #if DEBUG
    private(set) var messages: [String] = []      // the commands the page sent
    private(set) var lastSave: [String: Any]?      // the last `save` answer
    private(set) weak var savePicker: UIDocumentPickerViewController?
    func evaluate(_ js: String) async -> Any? { try? await web.evaluateJavaScript(js) }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        Self.open.setObject(self, forKey: name as NSString)
        view.backgroundColor = .systemBackground
        let config = Self.pageConfiguration(app: app, dark: traitCollection.userInterfaceStyle == .dark, script: JSON.string(page, "script"), handler: self)
        web = WKWebView(frame: view.bounds, configuration: config)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.navigationDelegate = self
        web.isOpaque = false
        view.addSubview(web)
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.close() })
        Self.load(JSON.string(page, "url"), in: web)
    }

    /// What upstream's pages need from their host (also the Project tab): the user agent of 2.5.1 WebView::BuildUserAgent
    /// (they post to wx only when it says BBL-Slicer, IsInSlicer), wxWebView's script message handler "wx", then the
    /// page's own document-start script.
    static func pageConfiguration(app: AppModel, dark: Bool, script: String, handler: WKScriptMessageHandler) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.applicationNameForUserAgent = "BBL-Slicer/v\(app.coreVersion) (\(dark ? "dark" : "light")) BBL-Language/\(Locale.current.language.languageCode?.identifier ?? "en")"
        let bridge = """
            window.wx = { postMessage: function (m) {
                window.webkit.messageHandlers.wx.postMessage(typeof m === 'string' ? m : JSON.stringify(m));
            } };
            """
        for source in [bridge, script] where !source.isEmpty {
            config.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        config.userContentController.add(WeakHandler(handler), name: "wx")
        return config
    }

    /// A core page's file URL, with read access to the resources folder (it loads ../../include, ../css, ../js).
    static func load(_ page: String, in web: WKWebView) {
        guard let url = URL(string: page), url.isFileURL else { return }
        let path = url.path
        let root = path.range(of: "/web/").map { URL(fileURLWithPath: String(path[..<$0.lowerBound]), isDirectory: true) }
            ?? url.deletingLastPathComponent()
        web.loadFileURL(url, allowingReadAccessTo: root)
    }

    func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        pending.forEach { web.evaluateJavaScript($0) }
        pending = []
    }

    /// Links that leave the page (a bundle on OrcaCloud) open in the browser.
    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        await PageTrust.localPage(action)
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        // a page that already closed (a Speed Dial run hides it first) has nothing more to say to the core
        guard let text = message.body as? String, !closed, PageTrust.accepts(message, in: web, page: nil) else { return }
        #if DEBUG
        if let d = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] { messages.append(JSON.string(d, "command")) }
        #endif
        Task { @MainActor in
            // a message racing the core's own close (the dial hides as it runs) finds no dialog: log it, no alert
            let r: [String: Any]
            do { r = try await app.engine.call(Cmd.webdialogMessage, ["name": name, "message": text]) }
            catch { log("webdialog \(name): \(error.localizedDescription)"); return }
            for js in (r["scripts"] as? [String]) ?? [] { _ = try? await web.evaluateJavaScript(js) }
            if let s = r["save"] as? [String: Any] { save(s) }
            if name == "speed_dial", let h = (r["height"] as? NSNumber)?.doubleValue, h > 0 {   // the page's resize
                preferredContentSize = CGSize(width: 540, height: min(max(h, 60), 720))
            }
            if let o = r["overrides"] as? String { onResult?(o) }
            if JSON.bool(r, "closed") { closed = true; dismissSheet() }
            if let other = r["open"] as? String, !other.isEmpty, let main {
                await Self.present(other, app: app, over: main, id: other)
            }
        }
    }

    /// The bundle the core wrote to its temporary folder, under the dialog's name, to the system's save sheet
    /// (opening in OrcaSlicer for iPad/Presets backup).
    private func save(_ s: [String: Any]) {
        #if DEBUG
        lastSave = s
        #endif
        let src = URL(fileURLWithPath: JSON.string(s, "path"))
        let name = JSON.string(s, "name", src.lastPathComponent)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WebDialogSave", isDirectory: true)
        let copy = dir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: src, to: copy)
        } catch { app.report(EngineError(kind: "Export", message: error.localizedDescription)); return }
        let p = UIDocumentPickerViewController(forExporting: [copy], asCopy: true)
        p.directoryURL = app.drive.folder(.presets)
        p.delegate = self
        #if DEBUG
        savePicker = p
        #endif
        (navigationController ?? self).present(p, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let u = urls.first { app.toast("Exported to \(u.lastPathComponent)") }
    }

    /// The close button (and the scripted flow): webdialog.close, then the sheet goes.
    func close() {
        tellClosed()
        dismissSheet()
    }

    /// The core closes the dialog; plugins_config answers with the edited overrides.
    private func tellClosed() {
        guard !closed else { return }
        closed = true
        guard let onResult else { app.act(Cmd.webdialogClose, ["name": name]); return }
        Task { [app, name] in if let o = await app.run(Cmd.webdialogClose, ["name": name])?["overrides"] as? String { onResult(o) } }
    }

    /// `webdialog_run`: what the core's dialog does to its page outside an answer (RunScript, LoadURL, EndModal).
    func run(_ d: [String: Any]) {
        if JSON.bool(d, "close") { closed = true; dismissSheet() }
        else if let url = d["url"] as? String { loaded = false; Self.load(url, in: web) }
        else if loaded { web.evaluateJavaScript(JSON.string(d, "script")) }
        else { pending.append(JSON.string(d, "script")) }
    }

    private func dismissSheet() { (navigationController ?? self).dismiss(animated: true) }

    /// The content controller retains its handlers: a weak hop avoids a cycle.
    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?
        init(_ t: WKScriptMessageHandler) { target = t }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
    }
}

extension WebDialogController: UIPopoverPresentationControllerDelegate {
    /// The Speed Dial stays a floating panel in every size class.
    func adaptivePresentationStyle(for c: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

    /// Swiped away: the same as the close button.
    func presentationControllerDidDismiss(_ p: UIPresentationController) {
        tellClosed()
    }
}
