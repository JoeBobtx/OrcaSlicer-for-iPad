import Combine
import QuickLook
import SwiftUI
import UIKit
import WebKit

// T43: the Help menu's windows of 2.5.1: Daily Tips (DailyTips.cpp), Open Network Test (NetworkTestDialog.cpp),
// Troubleshoot Center (TroubleshootDialog.cpp), Benchmark 3D Scene (SceneBenchmark.cpp) and the configuration folder.

// MARK: Daily Tips

/// The Daily Tips window over the 3D view: the tip, its picture, the Wiki line, and the page arrows.
struct DailyTipsPanel: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @ObservedObject var help: HelpModel

    var body: some View {
        if let t = help.tip, win.isCanvasTab {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(JSON.string(JSON.dict(t, "strings"), "daily_tips", "Daily Tips")).font(.headline)
                    Spacer()
                    Button { help.tip = nil } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }
                        .keyboardShortcut(.cancelAction).accessibilityLabel("Close").flowTarget("tip-close") { help.tip = nil }
                }
                if let img = UIImage(contentsOfFile: JSON.string(t, "image")) {
                    Image(uiImage: img).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(Self.marked(JSON.string(t, "title"))).font(.subheadline.weight(.semibold))
                        Text(Self.marked(JSON.string(t, "text"))).font(.subheadline)
                        if JSON.bool(t, "has_action") {
                            Button(JSON.string(t, "hypertext")) { app.act(Cmd.tipsAction) }.font(.subheadline)
                        }
                        if !JSON.string(t, "follow_text").isEmpty { Text(Self.marked(JSON.string(t, "follow_text"))).font(.subheadline) }
                        if let u = URL(string: JSON.string(t, "wiki")), u.scheme != nil {
                            Link(JSON.string(t, "wiki_line"), destination: u).font(.footnote)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Spacer()
                    Text("\(JSON.int(t, "page"))/\(JSON.int(t, "pages"))").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    arrow("chevron.left", "prev", "Previous")
                    arrow("chevron.right", "next", "Next")
                }
            }
            .padding(16)
            .frame(width: 340)
            .canvasGlass(RoundedRectangle(cornerRadius: 18))
            .flowFrame("daily-tips")
        }
    }

    private func arrow(_ icon: String, _ nav: String, _ label: String) -> some View {
        Button { help.showTip(nav) } label: { Image(systemName: icon).frame(width: 36, height: 32) }
            .accessibilityLabel(label).flowTarget("tip-\(nav)") { help.showTip(nav) }
    }

    /// ImGui's highlight marks (ColorMarkerStart 0x2, ColorMarkerEnd 0x3) as coloured text.
    static func marked(_ s: String) -> AttributedString {
        var out = AttributedString(), on = false
        for part in s.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\u{2}" || $0 == "\u{3}" }) {
            var a = AttributedString(String(part))
            if on { a.foregroundColor = Theme.accent }
            out += a
            on.toggle()
        }
        return out
    }
}

// MARK: Network test

struct NetworkTestSheet: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var help: HelpModel
    @Environment(\.dismiss) private var dismiss
    @State private var d: [String: Any] = [:]
    #if DEBUG
    static var loaded: [String: Any] = [:]
    #endif

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        run(JSON.string(d, "start"), "all")
                        run(JSON.string(d, "start_sequence"), "sequence")
                    }
                }
                Section(JSON.string(d, "basic_info")) {
                    LabeledContent(JSON.string(d, "version_title"), value: JSON.string(d, "version"))
                    LabeledContent(JSON.string(d, "sys_title"), value: JSON.string(d, "sys"))
                }
                Section {
                    ForEach(JSON.array(d, "tests").indices, id: \.self) { i in
                        let t = JSON.array(d, "tests")[i], job = JSON.int(t, "job")
                        HStack(spacing: 12) {
                            run(JSON.string(t, "button"), i == 0 ? "github" : "bing")
                            Text(JSON.string(t, "title"))
                            Spacer()
                            Text(help.netTexts[job] ?? JSON.string(d, "na")).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        }
                    }
                }
                Section(JSON.string(d, "log_title")) {
                    Text(help.netLog.isEmpty ? " " : help.netLog).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                }
            }
            .navigationTitle(JSON.string(d, "title")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) } }
        }
        .task {
            help.netTexts = [:]; help.netLog = ""
            d = await app.run(Cmd.nettestOpen) ?? [:]
            #if DEBUG
            Self.loaded = d
            #endif
        }
        .onDisappear { app.act(Cmd.nettestClose) }
    }

    private func run(_ title: String, _ what: String) -> some View {
        Button(title) { app.act(Cmd.nettestStart, ["what": what]) }
            .buttonStyle(.bordered).flowTarget("nettest-\(what)") { app.act(Cmd.nettestStart, ["what": what]) }
    }
}

// MARK: Troubleshoot Center

struct TroubleshootSheet: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var d: [String: Any] = [:]
    @State private var full = true
    @State private var folder = false
    @StateObject private var saver = ExportPicker()
    #if DEBUG
    static var loaded: [String: Any] = [:]
    static var lastSaved: URL?
    #endif

    private func s(_ k: String) -> String { JSON.string(d, k) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            if !s("logo").isEmpty { SVGLogo(path: s("logo")).frame(width: 160, height: 60) }
                            Text(s("version")).font(.headline)
                            if let u = URL(string: s("build_url")) { Link(s("build"), destination: u).font(.caption) }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            ForEach(lines, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                            HStack {
                                Button(full ? s("hide") : s("show")) { full.toggle() }.tip(s("hide_tip"))
                                Button(s("copy")) { act("copy") }.tip(s("copy_tip")).flowTarget("trouble-copy") { act("copy") }
                            }
                            .font(.caption).buttonStyle(.bordered)
                        }
                    }
                }
                Section {
                    ForEach(d["info"] as? [String] ?? [], id: \.self) { Text($0).font(.subheadline) }
                    HStack {
                        Button(s("report")) { act("report") }
                        Spacer()
                        Button(s("pack")) { act("pack") }.flowTarget("trouble-pack") { act("pack") }
                    }
                    .buttonStyle(.bordered)
                } header: {
                    HStack(spacing: 14) {
                        Text(s("information"))
                        Spacer()
                        if let u = URL(string: s("wiki_url")) { Link(destination: u) { Image(systemName: "book") }.accessibilityLabel("Wiki") }
                        if let u = URL(string: s("video_url")) { Link(destination: u) { Image(systemName: "play.rectangle") }.accessibilityLabel("Video") }
                    }
                }
                Section(s("profiles")) {
                    LabeledContent(s("clean_cache")) { Button(s("clean")) { act("clean") }.buttonStyle(.bordered) }.tip(s("clean_cache_tip"))
                    LabeledContent(s("loaded")) {
                        Button(s("export")) { act("export_profiles") }.buttonStyle(.bordered).tip(s("export_tip"))
                            .flowTarget("trouble-export") { act("export_profiles") }
                    }
                    .tip(s("loaded_tip"))
                    Grid(alignment: .trailing, horizontalSpacing: 28, verticalSpacing: 6) {
                        GridRow {
                            Text("")
                            ForEach(d["columns"] as? [String] ?? [], id: \.self) { Text($0).foregroundStyle(.secondary) }
                        }
                        ForEach((d["rows"] as? [[Any]] ?? []).indices, id: \.self) { r in
                            GridRow {
                                let row = (d["rows"] as? [[Any]] ?? [])[r]
                                ForEach(row.indices, id: \.self) { c in Text("\(row[c])").gridColumnAlignment(c == 0 ? .leading : .trailing) }
                            }
                        }
                    }
                    .font(.subheadline)
                }
                Section(s("more")) {
                    LabeledContent(s("cfg_folder")) {
                        Button(s("browse")) { folder = true }.buttonStyle(.bordered).tip(s("browse_tip")).flowTarget("trouble-browse") { folder = true }
                    }
                    Picker(s("log_level"), selection: Binding(get: { JSON.int(d, "level", -1) }, set: { act("log_level", ["index": $0]) })) {
                        if JSON.int(d, "level", -1) < 0 { Text("-").tag(-1) }
                        ForEach((d["levels"] as? [String] ?? []).indices, id: \.self) { Text((d["levels"] as? [String] ?? [])[$0]).tag($0) }
                    }
                    LabeledContent(s("stored_logs")) {
                        HStack {
                            Text(s("logs_storage")).foregroundStyle(.secondary)
                            Button(s("clear")) { act("clear_logs") }
                            Button(s("pack")) { act("pack_logs") }.tip(s("stored_logs_tip"))
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .navigationTitle(s("title")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) } }
            .sheet(isPresented: $folder) { ConfigFolderView(root: app.drive.dataDir) }
        }
        .task { set(await app.run(Cmd.troubleshootOpen, Self.device()) ?? [:]) }
    }

    private var lines: [String] { d[full ? "sys_full" : "sys_short"] as? [String] ?? [] }

    private func set(_ r: [String: Any]) {
        d = r
        #if DEBUG
        Self.loaded = r
        #endif
    }

    private func act(_ what: String, _ extra: [String: Any] = [:]) {
        Task {
            guard let r = await app.run(Cmd.troubleshootAction, extra.merging(["what": what]) { a, _ in a }) else { return }
            switch what {
            case "copy": UIPasteboard.general.string = JSON.string(r, "result")
            case "report": if let u = URL(string: JSON.string(r, "url")) { await UIApplication.shared.open(u) }
            default:
                set(r)
                if let save = r["save"] as? [String: Any] { await write(save) }
                if JSON.bool(r, "close") { dismiss() }
            }
        }
    }

    /// The desktop's save dialog: the core writes the file into a temporary folder, the system's save sheet places it,
    /// then the desktop's message follows.
    private func write(_ save: [String: Any]) async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Troubleshoot", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(JSON.string(save, "name", "OrcaSlicer"))
        guard let r = await app.run(Cmd.troubleshootWrite, ["export": save, "path": file.path]) else { return }
        #if DEBUG
        Self.lastSaved = file
        #endif
        saver.save(file) { app.alert = AlertInfo(title: s("title"), message: JSON.string(r, "result")) }
    }

    /// What the desktop reads from OpenGL and wxDisplay.
    static func device() -> [String: Any] {
        let gpu = MTLCreateSystemDefaultDevice()
        let screens = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }
        var seen = Set<ObjectIdentifier>()
        // MTLGPUFamilyMetal4: the Simulator's SDK doesn't name it
        let metal4 = MTLGPUFamily(rawValue: 5002).map { gpu?.supportsFamily($0) == true } ?? false
        return ["gpu": gpu?.name ?? "", "glsl": metal4 ? "Metal 4" : "Metal 3", "package": "iPadOS app",
                "displays": screens.filter { seen.insert(ObjectIdentifier($0)).inserted }.map {
                    ["width": Int($0.nativeBounds.height), "height": Int($0.nativeBounds.width), "scale": Double($0.nativeScale)] as [String: Any] }]
    }
}

/// The system's save sheet for one file.
@MainActor
final class ExportPicker: NSObject, ObservableObject, UIDocumentPickerDelegate {
    private(set) static weak var shown: UIDocumentPickerViewController?
    private var done: (() -> Void)?

    func save(_ file: URL, done: @escaping () -> Void) {
        self.done = done
        let p = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        p.delegate = self
        Self.shown = p
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.rootViewController
        while let n = top?.presentedViewController, !n.isBeingDismissed { top = n }
        top?.present(p, animated: true)
    }
    func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done?() }
}

/// An SVG of the core's resources (UIKit draws none from a file): a small still web view.
struct SVGLogo: UIViewRepresentable {
    let path: String
    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView()
        w.isOpaque = false
        w.backgroundColor = .clear
        w.isUserInteractionEnabled = false
        w.accessibilityElementsHidden = true
        return w
    }
    func updateUIView(_ w: WKWebView, context: Context) {
        guard context.coordinator.path != path, let svg = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return }
        context.coordinator.path = path
        w.loadHTMLString("""
        <meta name="viewport" content="width=device-width, initial-scale=1"><style>html,body{margin:0;height:100%;background:transparent}
        img{height:100%;max-width:100%;object-fit:contain;object-position:left}</style><img src="data:image/svg+xml;base64,\(svg.base64EncodedString())">
        """, baseURL: nil)
    }
    final class Coordinator { var path = "" }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

// MARK: Configuration folder

/// Help > Show Configuration Folder: the desktop opens its data folder in Finder. This one is inside the app, where
/// Files can't look, so the app lists it itself: folders open, a file opens in Quick Look (which shares it too).
struct ConfigFolderView: View {
    let root: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FolderList(folder: root)
                .navigationDestination(for: URL.self) { FolderList(folder: $0) }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) } }
        }
    }

    struct FolderList: View {
        let folder: URL
        @State private var items: [Item] = []
        @State private var preview: URL?
        struct Item: Identifiable { let url: URL, dir: Bool, size: Int, date: Date?; var id: URL { url } }
        #if DEBUG
        static var shown: [String: [String]] = [:]   // folder name: its items (the scripted flow)
        #endif

        var body: some View {
            List(items) { i in
                if i.dir {
                    NavigationLink(value: i.url) { Label(i.url.lastPathComponent, systemImage: "folder") }
                } else {
                    Button { preview = i.url } label: {
                        HStack {
                            Label(i.url.lastPathComponent, systemImage: "doc")
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text(ByteCountFormatter.string(fromByteCount: Int64(i.size), countStyle: .file))
                                if let d = i.date { Text(d, format: .dateTime) }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
            .overlay { if items.isEmpty { ContentUnavailableView("Empty Folder", systemImage: "folder") } }
            .navigationTitle(folder.lastPathComponent).navigationBarTitleDisplayMode(.inline)
            .quickLookPreview($preview)
            .task { load() }
        }

        private func load() {
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
            let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
            items = all.map { u in
                let v = try? u.resourceValues(forKeys: Set(keys))
                return Item(url: u, dir: v?.isDirectory == true, size: v?.fileSize ?? 0, date: v?.contentModificationDate)
            }
            .sorted { $0.dir != $1.dir ? $0.dir : $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
            #if DEBUG
            Self.shown[folder.lastPathComponent] = items.map { $0.url.lastPathComponent }
            #endif
        }
    }
}

// MARK: Benchmark

/// The benchmark's dialog at the bottom left of the window; the rest of the window takes no touches meanwhile
/// (wxWindowDisabler), and the 3D view keeps drawing.
struct BenchmarkOverlay: View {
    @ObservedObject var help: HelpModel
    /// The 3D view's visible left edge: the canvas runs on under the sidebar, whose width is in its safe area.
    let left: () -> CGFloat

    var body: some View {
        if let b = help.benchmark {
            ZStack(alignment: .bottomLeading) {
                Color.black.opacity(0.001).ignoresSafeArea().contentShape(Rectangle())
                VStack(alignment: .leading, spacing: 10) {
                    Text(b.title).font(.headline)
                    Text(b.status).font(.subheadline)
                    ProgressView(value: Double(min(max(b.progress, 0), 100)), total: 100)
                    HStack {
                        Spacer()
                        Button(b.cancel) { help.cancelBenchmark() }.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                            .flowTarget("benchmark-cancel") { help.cancelBenchmark() }
                    }
                }
                .padding(16)
                .frame(width: 360)
                .background(.background, in: RoundedRectangle(cornerRadius: 14))
                .shadow(radius: 12)
                .padding(20)   // SceneBenchmark places it 20 px from the 3D view's bottom left corner
                .padding(.leading, left())
                .flowFrame("benchmark-card")
            }
        }
    }
}

struct BenchmarkReportView: View {
    let report: HelpModel.Report
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if !report.error.isEmpty { Text(report.error) }
                if !report.text.isEmpty {
                    ScrollView([.vertical, .horizontal]) {
                        Text(report.text).font(.footnote.monospaced()).textSelection(.enabled).fixedSize().padding(10)
                    }
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle(report.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !report.text.isEmpty {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(report.copy) { copy() }.tip(report.copyTip).flowTarget("benchmark-copy") { copy() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button(report.ok) { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
    }
    private func copy() { UIPasteboard.general.string = report.text }
}

// MARK: The menu items

extension MainViewController {
    func observeHelp() {
        let help = app.help!
        help.$benchmark.map { $0 != nil }.removeDuplicates().sink { [weak self] in self?.showBenchmark($0) }.store(in: &cloudBag)
        help.$report.compactMap { $0 }.sink { [weak self] in
            self?.showSheet(BenchmarkReportView(report: $0), id: "benchmarkReport", style: .pageSheet)
        }.store(in: &cloudBag)
        help.firstStart.sink { [weak self] in self?.showSetupWizard() }.store(in: &cloudBag)
        help.restart.sink { [weak self] in self?.askRestart() }.store(in: &cloudBag)
        help.tipAction.sink { [weak self] in self?.tipAction($0) }.store(in: &cloudBag)
    }

    private func showBenchmark(_ on: Bool) {
        if on, benchmarkHost == nil {
            let h = hosting(BenchmarkOverlay(help: app.help, left: { [weak self] in
                guard let self, let c = canvasController?.view else { return 0 }
                return c.convert(c.safeAreaLayoutGuide.layoutFrame, to: view).minX
            }))
            addChild(h)
            h.view.frame = view.bounds
            h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            h.view.accessibilityViewIsModal = true
            view.addSubview(h.view)
            h.didMove(toParent: self)
            benchmarkHost = h
        } else if !on, let h = benchmarkHost {
            h.willMove(toParent: nil); h.view.removeFromSuperview(); h.removeFromParent()
            benchmarkHost = nil
        }
    }

    /// The desktop closes and opens itself (RestartApplication). An iPad app can only close.
    private func askRestart() {
        let a = UIAlertController(title: "Restart Required", message: "Close OrcaSlicer, then open it again: the system profiles are installed again at the next start.", preferredStyle: .alert)
        a.view.accessibilityIdentifier = "restartApp"
        a.addAction(UIAlertAction(title: "Later", style: .cancel))
        a.addAction(UIAlertAction(title: "Close App", style: .default) { _ in exit(0) })
        topPresenter.present(a, animated: true)
    }

    /// A hint's link (HintNotification's hypertext types). The hints of 2.5.1 have none switched on.
    private func tipAction(_ d: [String: Any]) {
        if d["settings"] != nil {
            Task { await jumpToOption(JSON.string(d, "settings"), object: -1, kind: nil) }
        } else if d["preferences"] != nil { showPreferences() }
    }

    /// Help > Setup Wizard (GUI_App::run_wizard, GuideFrame), also at the first start.
    func showSetupWizard() {
        Task {
            guard let page = await app.run(Cmd.guideOpen, ["page": "welcome"]) else { return }
            let c = SetupWizardController(app: app, page: page) { [weak self] close, filament in
                guard let self else { return }
                switch close {
                case "create_printer": actions.openCreatePrinter()
                case "create_filament": actions.openCreateFilament()
                case "modify_filament": actions.openEditFilament(filament)
                default: break
                }
            }
            let nav = UINavigationController(rootViewController: c)
            nav.modalPresentationStyle = .formSheet
            nav.preferredContentSize = CGSize(width: 820, height: 660)
            nav.view.accessibilityIdentifier = "setupWizard"
            nav.presentationController?.delegate = c
            topPresenter.present(nav, animated: true)
        }
    }
}

/// GuideFrame: upstream's own pages (resources/web/guide) in a web view; the core answers their messages.
final class SetupWizardController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate, UIAdaptivePresentationControllerDelegate {
    private let app: AppModel
    private let page: [String: Any]
    private let finished: (String, String) -> Void
    private(set) var web: WKWebView!
    private var closed = false
    #if DEBUG
    private(set) static weak var current: SetupWizardController?
    private(set) var messages: [String] = []
    func evaluate(_ js: String) async -> Any? { try? await web.evaluateJavaScript(js) }
    #endif

    init(app: AppModel, page: [String: Any], finished: @escaping (String, String) -> Void) {
        self.app = app; self.page = page; self.finished = finished
        super.init(nibName: nil, bundle: nil)
        title = "Setup Wizard"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        #if DEBUG
        Self.current = self
        #endif
        view.backgroundColor = .systemBackground
        web = WKWebView(frame: view.bounds, configuration: WebDialogController.pageConfiguration(
            app: app, dark: traitCollection.userInterfaceStyle == .dark, script: JSON.string(page, "script"), handler: self))
        // The pages stop at the desktop dialog's 820 × 660, on grey: here they fill the sheet.
        web.configuration.userContentController.addUserScript(WKUserScript(source: """
            document.head.insertAdjacentHTML('beforeend', '<style>body{max-width:none!important;max-height:none!important}</style>');
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.navigationDelegate = self
        web.isOpaque = false
        view.addSubview(web)
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.finish("cancel") })
        WebDialogController.load(JSON.string(page, "url"), in: web)
    }

    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        await PageTrust.localPage(action)
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String, !closed, PageTrust.accepts(message, in: web, page: nil) else { return }
        #if DEBUG
        if let d = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] { messages.append(JSON.string(d, "command")) }
        #endif
        Task { @MainActor in
            guard let r = await app.run(Cmd.guideMessage, ["message": text]) else { return }
            for js in (r["scripts"] as? [String]) ?? [] { _ = try? await web.evaluateJavaScript(js) }
            if let c = r["close"] as? String { finish(c, filament: JSON.string(r, "filament_id")) }
        }
    }

    /// The page closed the dialog, or the close button did.
    func finish(_ how: String, filament: String = "", dismissed: Bool = false) {
        guard !closed else { return }
        closed = true
        Task { @MainActor in
            if how == "cancel" { _ = await app.run(Cmd.guideCancelled) }
            await app.refreshPresets()
            if !dismissed { await withCheckedContinuation { k in (navigationController ?? self).dismiss(animated: true) { k.resume() } } }
            finished(how, filament)
        }
    }

    func presentationControllerDidDismiss(_ p: UIPresentationController) { finish("cancel", dismissed: true) }
}
