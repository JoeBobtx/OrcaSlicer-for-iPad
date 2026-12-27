import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// T44: the Project tab's state (2.5.1 ProjectPanel, Project.cpp): upstream's own page (resources/web/model/index.html, on
/// the core's `projectinfo.*`) and, behind its "Edit Project Info" button, the editor of the project's texts and attached
/// files (AuxiliaryPanel, Auxiliary.cpp). Each showing of the tab, a load, a save and the editor's Return show the page
/// again with fresh data (ProjectPanel::update_model_data).
@MainActor
final class ProjectInfoModel: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler, UIDocumentPickerDelegate {
    enum Text: String, CaseIterable { case designer, model_name, description, license }

    @Published private(set) var web: WKWebView?
    @Published private(set) var editing = false
    @Published private(set) var aux: [String: Any] = [:]   // `projectinfo.aux`
    @Published var texts: [Text: String] = [:]
    @Published var folder: String?                         // nil: Basic Info
    @Published private(set) var unavailable = false
    private(set) weak var app: AppModel?
    private weak var actions: WindowActions?
    private var epoch = -1
    private var dark = false
    private var unsent: [Text: String] = [:]
    private var sending = false
    private var pickFolder = ""
    private var previewURL: URL?

    #if DEBUG
    static weak var shown: ProjectInfoModel?   // the flow step's way to the page and the editor
    private(set) var loads = 0                 // `request_3mf_info` answers and reloads run in the page
    private(set) weak var preview: QLPreviewController?
    #endif

    /// The tab is shown, the theme changed, or the project was loaded or saved.
    func show(app: AppModel, actions: WindowActions, dark: Bool) async {
        self.app = app
        self.actions = actions
        #if DEBUG
        Self.shown = self
        #endif
        editing = false
        if web != nil, dark == self.dark {
            if epoch != app.projectInfoEpoch { await reload() }
            return
        }
        self.dark = dark
        epoch = app.projectInfoEpoch
        guard let page = try? await app.engine.call(Cmd.projectInfoOpen) as [String: Any], !JSON.string(page, "url").isEmpty else {
            unavailable = true
            return
        }
        let w = WKWebView(frame: .zero, configuration: WebDialogController.pageConfiguration(app: app, dark: dark, script: JSON.string(page, "script"), handler: self))
        w.isOpaque = false
        w.backgroundColor = .clear
        w.navigationDelegate = self
        #if DEBUG
        w.isInspectable = true
        #endif
        web = w
        WebDialogController.load(JSON.string(page, "url"), in: w)
    }

    /// ProjectPanel::update_model_data: the page with the project's data as it is now.
    func reload() async {
        guard let app, let web else { return }
        editing = false
        epoch = app.projectInfoEpoch
        if let r = try? await app.engine.call(Cmd.projectInfoReload) as [String: Any] { await run(r, in: web) }
    }

    private func run(_ r: [String: Any], in web: WKWebView) async {
        for js in r["scripts"] as? [String] ?? [] { _ = try? await web.evaluateJavaScript(js) }
        #if DEBUG
        loads += 1
        #endif
    }

    // MARK: The page

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let text = m.body as? String, PageTrust.accepts(m, in: web, page: nil) else { return }
        Task { await message(text) }
    }

    /// ProjectPanel::OnScriptMessage: request_3mf_info, edit_project_info, open_3mf_accessory.
    private func message(_ text: String) async {
        guard let app, let web, let r = await app.run(Cmd.projectInfoMessage, ["message": text], busy: false) else { return }
        if r["scripts"] != nil { await run(r, in: web) }
        if JSON.bool(r, "edit") { await edit() }
        let path = JSON.string(r, "open")
        if !path.isEmpty { open(URL(fileURLWithPath: path)) }
    }

    /// The page's web links (a description may hold some) open in the browser, as wxLaunchDefaultBrowser does.
    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        await PageTrust.localPage(action)
    }

    // MARK: The editor

    func label(_ k: String) -> String { JSON.string(JSON.dict(aux, "labels"), k) }

    func edit() async {
        guard let app, let r = await app.run(Cmd.projectInfoAux, busy: false) else { return }
        aux = r
        for t in Text.allCases { texts[t] = JSON.string(r, t.rawValue) }
        // DesignerPanel: the read-only combo shows its first entry while the project names no license
        if texts[.license]?.isEmpty ?? true { texts[.license] = (r["licenses"] as? [String])?.first ?? "" }
        folder = nil
        editing = true
    }

    /// DesignerPanel::on_input_enter_*: every change goes to the project; typing faster than the core answers sends the
    /// last text only.
    func set(_ t: Text, _ value: String) {
        guard texts[t] != value else { return }
        texts[t] = value
        unsent[t] = value
        guard !sending else { return }
        sending = true
        Task {
            while let (k, v) = unsent.first {
                unsent[k] = nil
                await send(["what": k.rawValue, "value": v])
            }
            sending = false
        }
    }

    @discardableResult
    private func send(_ args: [String: Any]) async -> [String: Any]? {
        guard let app, let r = await app.run(Cmd.projectInfoAuxSet, args, busy: false) else { return nil }
        aux = r
        _ = await app.run(Cmd.projectState, busy: false)   // the "*" of the title and the save question
        return r
    }

    func files(_ folder: String) -> [[String: Any]] {
        JSON.array(aux, "folders").first { JSON.string($0, "folder") == folder }.map { JSON.array($0, "files") } ?? []
    }

    /// AuFolderPanel::on_add: the file types of each folder.
    static func types(_ folder: String) -> [UTType] {
        let ext: [String]
        switch folder {
        case "Model Pictures": ext = ["png", "jpg", "jpeg", "bmp"]
        case "Bill of Materials": ext = ["xls", "xlsx", "pdf"]
        case "Assembly Guide": ext = ["pdf"]
        default: ext = ["txt"]
        }
        var seen = Set<UTType>()
        return ext.compactMap { UTType(filenameExtension: $0) }.filter { seen.insert($0).inserted }
    }

    func pick(_ folder: String) {
        pickFolder = folder
        let p = UIDocumentPickerViewController(forOpeningContentTypes: Self.types(folder), asCopy: true)
        p.allowsMultipleSelection = true
        p.delegate = self
        actions?.present(p)
    }

    func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let folder = pickFolder
        Task { await add(urls, to: folder) }
    }

    /// AuxiliaryPanel::on_import_file: copied into the folder; a name already there gets the time after it.
    func add(_ urls: [URL], to folder: String) async {
        var taken = Set(files(folder).map { JSON.string($0, "name").lowercased() })
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH_mm_ss"
        let names = urls.map { u -> String in
            var name = u.lastPathComponent, n = 1
            let stem = u.deletingPathExtension().lastPathComponent + "_" + f.string(from: Date()), ext = "." + u.pathExtension
            while taken.contains(name.lowercased()) {
                name = stem + (n == 1 ? "" : "_\(n)") + ext
                n += 1
            }
            taken.insert(name.lowercased())
            return name
        }
        await send(["what": "add", "folder": folder, "paths": urls.map(\.path), "names": names])
    }

    func delete(_ path: String) async { await send(["what": "delete", "path": path]) }

    /// AuFile::on_input_enter; false with the reason shown when the name is refused.
    func rename(_ path: String, to name: String) async -> Bool {
        guard let r = await send(["what": "rename", "path": path, "name": name]) else { return false }
        let notice = JSON.string(r, "notice")
        if !notice.isEmpty { app?.alert = AlertInfo(title: "Error", message: notice) }
        return notice.isEmpty
    }

    /// AuFile::on_set_cover: the picture is the project's cover, and its three thumbnails are made from it.
    func setCover(_ path: String) async {
        guard let r = await send(["what": "cover", "path": path]), let image = UIImage(contentsOfFile: JSON.string(r, "source")) else { return }
        for t in JSON.array(r, "thumbnails") {
            let size = CGSize(width: JSON.int(t, "width"), height: JSON.int(t, "height"))
            guard size.width > 0, size.height > 0 else { continue }
            do { try Self.thumbnail(image, size).write(to: URL(fileURLWithPath: JSON.string(t, "path"))) }
            catch { app?.toast(error.localizedDescription, error: true) }
        }
    }

    /// GERNERATE_IMAGE_RESIZE: fills the size, centred, the rest cut off.
    static func thumbnail(_ image: UIImage, _ size: CGSize) -> Data {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).pngData { _ in
            let s = max(size.width / image.size.width, size.height / image.size.height)
            let w = image.size.width * s, h = image.size.height * s
            image.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        }
    }

    /// AuFile::on_dclick: the same way as an accessory on the page (the core checks the path and asks about other types).
    func openFile(_ path: String) async {
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "/._-"))) ?? path
        guard let d = try? JSONSerialization.data(withJSONObject: ["command": "open_3mf_accessory", "accessory_path": encoded]) else { return }
        await message(String(decoding: d, as: UTF8.self))
    }

    /// desktop_open_project_attachment: the system's viewer, with its share button for other apps.
    private func open(_ url: URL) {
        previewURL = url
        let p = QLPreviewController()
        p.dataSource = self
        #if DEBUG
        preview = p
        #endif
        actions?.present(p)
    }
}

extension ProjectInfoModel: QLPreviewControllerDataSource {
    nonisolated func numberOfPreviewItems(in c: QLPreviewController) -> Int { 1 }
    nonisolated func previewController(_ c: QLPreviewController, previewItemAt i: Int) -> QLPreviewItem {
        MainActor.assumeIsolated { (previewURL ?? URL(fileURLWithPath: "/")) as NSURL }
    }
}

private struct ProjectPage: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

/// T44: the Project tab.
struct ProjectTabView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var actions: WindowActions
    @Environment(\.colorScheme) private var scheme
    @StateObject private var model = ProjectInfoModel()

    var body: some View {
        ZStack {
            Color(.systemBackground)
            if let web = model.web {
                ProjectPage(web: web).id(ObjectIdentifier(web)).opacity(model.editing ? 0 : 1).accessibilityHidden(model.editing)
            } else if model.unavailable {
                Text("Project information is not available.").foregroundStyle(.secondary)
            }
            if model.editing { ProjectInfoEditor(model: model) }
        }
        .task(id: "\(app.projectInfoEpoch)-\(scheme == .dark)") { await model.show(app: app, actions: actions, dark: scheme == .dark) }
    }
}

/// AuxiliaryPanel: Return and the pages at the left (a row on top in a narrow window), the page's content at the right.
struct ProjectInfoEditor: View {
    @ObservedObject var model: ProjectInfoModel
    @EnvironmentObject var density: DensityModel

    /// The pages: label key and folder (nil: Basic Info).
    static let pages: [(label: String, folder: String?)] = [
        ("basic", nil), ("pictures", "Model Pictures"), ("bom", "Bill of Materials"), ("assembly", "Assembly Guide"), ("others", "Others"),
    ]

    var body: some View {
        let d = density.current
        GeometryReader { g in
            let narrow = g.size.width < 700
            let layout = narrow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                if narrow {
                    VStack(spacing: 0) {
                        back(d)
                        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 0) { tabs(d) } }
                    }
                    .background(Color(.secondarySystemBackground))
                } else {
                    VStack(spacing: 0) {
                        back(d)
                        tabs(d)
                        Spacer(minLength: 0)
                    }
                    .frame(width: 220)
                    .background(Color(.secondarySystemBackground))
                }
                ScrollView {
                    if let folder = model.folder { folderPage(folder, d) } else { basic(d) }
                }
                .scrollDismissesKeyboard(.interactively)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.systemBackground))
    }

    private func back(_ d: Density) -> some View {
        Button { Task { await model.reload() } } label: {
            HStack(spacing: 8) {
                OrcaIcon("assemble_return", size: 18)
                Text(model.label("return")).font(.system(size: d.font, weight: .medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).frame(height: 44)
            .background(Theme.accent).contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .flowTarget("project-return") { Task { await model.reload() } }
    }

    @ViewBuilder private func tabs(_ d: Density) -> some View {
        ForEach(Self.pages, id: \.label) { p in
            let on = model.folder == p.folder
            Button { model.folder = p.folder } label: {
                Text(model.label(p.label)).font(.system(size: d.font, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Theme.accent : Color.primary)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(on ? Theme.accent.opacity(0.12) : .clear).contentShape(Rectangle())
            }
            .buttonStyle(.pointer)
            .accessibilityAddTraits(on ? .isSelected : [])
            .flowTarget("project-page-\(p.label)") { model.folder = p.folder }
        }
    }

    // MARK: Basic Info (DesignerPanel)

    private func text(_ t: ProjectInfoModel.Text) -> Binding<String> {
        Binding(get: { model.texts[t] ?? "" }, set: { model.set(t, $0) })
    }

    private func basic(_ d: Density) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            row("author", d) { TextField("", text: text(.designer)).textFieldStyle(.roundedBorder).accessibilityIdentifier("project-designer") }
            row("model_name", d) { TextField("", text: text(.model_name)).textFieldStyle(.roundedBorder).accessibilityIdentifier("project-model-name") }
            row("license", d) {
                Picker("", selection: text(.license)) {
                    let known = model.aux["licenses"] as? [String] ?? [], now = model.texts[.license] ?? ""
                    ForEach(known.contains(now) ? known : known + [now], id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("project-license")
            }
            row("description", d) {
                TextEditor(text: text(.description)).frame(height: 300)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(.separator)))
                    .accessibilityIdentifier("project-description")
            }
        }
        .font(.system(size: d.font))
        .frame(maxWidth: 640, alignment: .leading)
        .padding(30)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row<V: View>(_ key: String, _ d: Density, @ViewBuilder _ field: () -> V) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 10) {
                Text(model.label(key)).frame(width: 130, alignment: .leading).padding(.top, 7)
                field().frame(minWidth: 300, maxWidth: 450)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(model.label(key))
                field()
            }
        }
    }

    // MARK: A folder's files (AuFolderPanel)

    private func folderPage(_ folder: String, _ d: Density) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
            Button { model.pick(folder) } label: {
                VStack(spacing: 10) {
                    OrcaIcon("auxiliary_add_file", size: 40)
                    Text(model.label("add")).font(.system(size: d.font))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).aspectRatio(1, contentMode: .fit)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            }
            .buttonStyle(.pointer)
            .flowTarget("project-add") { model.pick(folder) }
            ForEach(model.files(folder), id: \.flowPath) { ProjectFileCard(model: model, file: $0, picture: folder == "Model Pictures", d: d) }
        }
        .padding(20)
    }
}

private extension Dictionary where Key == String, Value == Any {
    var flowPath: String { JSON.string(self, "path") }
}

/// AuFile: a tap opens the file (2.5.1: a double click); the buttons the desktop shows under the pointer are always there.
struct ProjectFileCard: View {
    @ObservedObject var model: ProjectInfoModel
    let file: [String: Any]
    let picture: Bool
    let d: Density
    @State private var image: UIImage?
    @State private var newName: String?
    @FocusState private var focused: Bool

    private var placeholder: String {
        switch (JSON.string(file, "name") as NSString).pathExtension.lowercased() {
        case "xls", "xlsx": "placeholder_excel"
        case "pdf": "placeholder_pdf"
        default: "placeholder_txt"
        }
    }

    var body: some View {
        let path = JSON.string(file, "path"), name = JSON.string(file, "name"), cover = JSON.bool(file, "cover")
        let open = { Task { await model.openFile(path) } }
        let rename = { newName = JSON.string(file, "stem"); focused = true }
        VStack(alignment: .leading, spacing: 6) {
            Button { _ = open() } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground))
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit().padding(6)
                    } else if !JSON.bool(file, "image") {
                        OrcaIcon(placeholder, size: 90)
                    }
                }
                .aspectRatio(1, contentMode: .fit).contentShape(Rectangle())
            }
            .buttonStyle(.pointer)
            .accessibilityLabel(name)
            .flowTarget("project-open-\(name)") { _ = open() }
            .overlay(alignment: .topLeading) {
                if cover {
                    Text("Cover").font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Theme.accent, in: Capsule()).padding(8)
                        .flowFrame("project-cover-\(name)")
                }
            }
            .overlay(alignment: .topTrailing) {
                Button { Task { await model.delete(path) } } label: { OrcaIcon("auxiliary_delete_file", size: 24).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.pointer).accessibilityLabel(model.label("delete"))
                    .flowTarget("project-delete-\(name)") { Task { await model.delete(path) } }
            }
            if let newName {
                HStack(spacing: 4) {
                    TextField("", text: Binding(get: { newName }, set: { self.newName = $0 })).textFieldStyle(.roundedBorder).focused($focused)
                        .onSubmit { Task { if await model.rename(path, to: newName) { self.newName = nil } } }
                    Button { self.newName = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 32, height: 32) }
                        .buttonStyle(.pointer).accessibilityLabel("Cancel")
                }
            } else {
                Text(name).font(.system(size: d.font)).lineLimit(1).truncationMode(.middle)
            }
            HStack(spacing: 6) {
                if picture {
                    Button(model.label("cover")) { Task { await model.setCover(path) } }.disabled(cover)
                        .flowTarget("project-set-cover-\(name)") { Task { await model.setCover(path) } }
                }
                Button(model.label("rename")) { rename() }.flowTarget("project-rename-\(name)") { rename() }
            }
            .font(.system(size: d.smallFont)).buttonStyle(.bordered).lineLimit(1)
        }
        .task(id: path) {
            guard JSON.bool(file, "image") else { return }
            image = await UIImage(contentsOfFile: path)?.byPreparingThumbnail(ofSize: CGSize(width: 600, height: 600))
        }
    }
}
