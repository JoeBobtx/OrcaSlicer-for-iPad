import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

/// T64: the smaller dialogs the core asks for: a print host's login page (`cloud_auth`), 3DPrinterOS's upload options
/// (`3dprinteros_upload`) and a file dialog of the core (`open_file`).
/// CoreQuestions.swift presents them.

/// UploadOptionsDialog (3DPrinterOS.cpp): a single file or a project of the cloud account, and the cloud's printer type.
@MainActor final class PrinterOSUploadModel: ObservableObject {
    static weak var current: PrinterOSUploadModel?
    let q: [String: Any]
    let projects: [String], types: [String]
    @Published var asProject = false
    @Published var project: String
    @Published var type: Int

    init(question: [String: Any]) {
        q = question
        projects = question["projects"] as? [String] ?? []
        types = question["printer_types"] as? [String] ?? []
        project = projects.first ?? ""
        type = JSON.int(question, "selected", -1)
    }
    func text(_ key: String) -> String { JSON.string(q, key) }
    var canConfirm: Bool { types.indices.contains(type) }
    var answer: [String: Any] {
        canConfirm ? ["ok": true, "project": asProject ? project : "", "printer_type": types[type]] : [:]
    }
}

struct PrinterOSUploadView: View {
    @EnvironmentObject var density: DensityModel
    @ObservedObject var model: PrinterOSUploadModel
    let done: ([String: Any]) -> Void

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 10) {
            Text(model.text("title")).font(.system(size: d.font + 2, weight: .semibold))
            radio(model.text("single"), on: !model.asProject, "printeros-single", d) { model.asProject = false }
            radio(model.text("project_file"), on: model.asProject, "printeros-project", d) { model.asProject = true }
            if model.asProject {
                Text(model.text("project_label")).font(.system(size: d.font))
                HStack(spacing: 6) {   // the desktop's combo box takes a new name too
                    TextField("", text: $model.project).textFieldStyle(.roundedBorder).font(.system(size: d.font))
                        .autocorrectionDisabled().accessibilityLabel(model.text("project_label"))
                    if !model.projects.isEmpty {
                        Menu { ForEach(model.projects, id: \.self) { p in Button(p) { model.project = p } } } label: {
                            Image(systemName: "chevron.down").frame(width: d.tool, height: d.row).hitArea(d)
                        }
                    }
                }
            }
            Text(model.text("printer_label")).font(.system(size: d.font))
            Picker("", selection: $model.type) {
                if model.type < 0 { Text(" ").tag(-1) }
                ForEach(model.types.indices, id: \.self) { Text(model.types[$0]).tag($0) }
            }
            .pickerStyle(.menu).labelsHidden().accessibilityLabel(model.text("printer_label")).flowFrame("printeros-type")
            if !model.text("warning").isEmpty {
                Text(model.text("warning")).font(.system(size: d.smallFont)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            HStack {
                Spacer()
                Button("OK") { ok() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!model.canConfirm).flowTarget("printeros-ok") { ok() }
                Button("Cancel") { done([:]) }.keyboardShortcut(.cancelAction).buttonStyle(.bordered).flowTarget("printeros-cancel") { done([:]) }
            }
        }
        .padding(16)
        .onAppear { PrinterOSUploadModel.current = model }
    }

    private func ok() { if model.canConfirm { done(model.answer) } }

    private func radio(_ title: String, on: Bool, _ id: String, _ d: Density, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 8) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Theme.accent : Color.secondary)
                Text(title).font(.system(size: d.font))
            }
            .frame(minHeight: d.row).contentShape(Rectangle())
        }
        .buttonStyle(.pointer).flowTarget(id, act)
    }
}

/// A question answered by the system's file picker: the document is copied to the caches, where the core can read it.
@MainActor final class QuestionFilePicker: NSObject, UIDocumentPickerDelegate {
    #if DEBUG
    static var testPick: URL?
    #endif
    private let done: ([String: Any]) -> Void
    private var answered = false
    let controller: UIDocumentPickerViewController

    init(question q: [String: Any], done: @escaping ([String: Any]) -> Void) {
        self.done = done
        controller = UIDocumentPickerViewController(forOpeningContentTypes: PrinterPageModel.types(filter: JSON.string(q, "wildcard")), asCopy: true)
        super.init()
        controller.title = JSON.string(q, "title")
        controller.delegate = self
    }
    private func answer(_ r: [String: Any]) {
        guard !answered else { return }
        answered = true
        done(r)
    }
    func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        answer(urls.first.flatMap { SvgFilePicker.cacheCopy($0) }.map { ["path": $0.path] } ?? [:])
    }
    func documentPickerWasCancelled(_ c: UIDocumentPickerViewController) { answer([:]) }
}

/// PrinterCloudAuthDialog: the print host's login page. The page's `login_token` message carries the API key and closes
/// the dialog; any other command closes it without one.
final class HostLoginController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
    private let url: URL
    private let done: ([String: Any]) -> Void
    private var web: WKWebView!
    private var answered = false

    init(url: URL, title: String, done: @escaping ([String: Any]) -> Void) {
        self.url = url
        self.done = done
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }
    required init?(coder: NSCoder) { fatalError() }

    #if DEBUG
    static weak var current: HostLoginController?
    func evaluate(_ js: String) async -> Any? { try? await web.evaluateJavaScript(js) }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        #if DEBUG
        Self.current = self
        #endif
        view.backgroundColor = .systemBackground
        let config = WKWebViewConfiguration()
        let bridge = """
            window.wx = { postMessage: function (m) {
                window.webkit.messageHandlers.wx.postMessage(typeof m === 'string' ? m : JSON.stringify(m));
            } };
            """
        config.userContentController.addUserScript(WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(WeakHandler(self), name: "wx")
        web = WKWebView(frame: view.bounds, configuration: config)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.navigationDelegate = self
        view.addSubview(web)
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.finish([:]) })
        if url.isFileURL { web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) } else { web.load(URLRequest(url: url)) }
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String, PageTrust.accepts(message, in: web, page: url) else { return }
        guard let m = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            log("cloud_auth: the page's message is not JSON")
            return finish([:])
        }
        let token = JSON.string(m, "command") == "login_token" ? JSON.string(JSON.dict(m, "data"), "token") : ""
        finish(token.isEmpty ? [:] : ["token": token])
    }

    /// Links that leave the login page open in the browser.
    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        await PageTrust.signInPage(action)
    }

    private func finish(_ r: [String: Any]) {
        guard !answered else { return }
        answered = true
        done(r)
    }

    /// The content controller retains its handlers: a weak hop avoids a cycle.
    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?
        init(_ t: WKScriptMessageHandler) { target = t }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
    }
}
