import SwiftUI
import WebKit

/// Help ▸ Keyboard Shortcuts (T25): 2.5.1 KBShortcutsDialog from the core's `shortcuts.pages`: its tabs (Global,
/// Prepare, Objects list, Preview, ...), each tab's caption, the rows under their section headings with the keys as
/// key caps; a customized row in the accent colour, a fixed row with the lock ("Not customizable"), a mouse row with
/// the dialog's Preferences button. The mock engine has no shortcut table: the menus' own keys show instead.
/// T46: a customizable row has Edit (ShortcutCaptureSheet) and, once customized, Reset (shortcuts.reset), as
/// KBShortcutsDialog's edit / undo icons; the rows reload after either.
struct ShortcutsSheet: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    var openPreferences: () -> Void = {}
    @State private var info: [String: Any]?
    @State private var tab = 0
    @State private var capture: CaptureTarget?
    /// What the last sheet loaded (page titles, row count, the Search row's keys), for the flow step.
    static var loaded: (pages: [String], rows: Int, search: [String]?) = ([], 0, nil)
    /// T46, for the flow step: each customizable row as last loaded (by shortcut id), how many loads, and the rows'
    /// Edit / Reset actions (a List builds only the rows on screen, so the flow reaches them here).
    static var rowsDrawn: [Int: [String: Any]] = [:]
    static var loads = 0
    static var flowEdit: ((Int) -> Void)?
    static var flowReset: ((Int) -> Void)?

    struct CaptureTarget: Identifiable { let id: Int }

    var body: some View {
        NavigationStack {
            Group {
                if let info, let pages = info["pages"] as? [[String: Any]], !pages.isEmpty {
                    coreBody(info, pages)
                } else {
                    menuList
                }
            }
            .navigationTitle(info.map { JSON.string($0, "title") } ?? "Keyboard Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .task {
            Self.flowEdit = { capture = CaptureTarget(id: $0) }
            Self.flowReset = { reset($0) }
            await load()
        }
        .onDisappear { Self.flowEdit = nil; Self.flowReset = nil }
        .sheet(item: $capture) { t in
            ShortcutCaptureSheet(shortcut: t.id, applied: { Task { await load() } }).environmentObject(app)
        }
    }

    /// Reset (KBShortcutsDialog::reset_shortcut): the default chord back; the core asks when another shortcut holds it.
    private func reset(_ id: Int) {
        Task { @MainActor in
            _ = await app.run(Cmd.shortcutsReset, ["shortcut": id])
            await app.loadShortcutTable()
            await load()
        }
    }

    private func load() async {
        guard !app.engine.isMock, let r = await app.run(Cmd.shortcutsPages) else { return }
        let pages = r["pages"] as? [[String: Any]] ?? []
        let rows = pages.flatMap { $0["rows"] as? [[String: Any]] ?? [] }
        let search = rows.first { JSON.string($0, "description") == "Search" }?["keys"] as? [String]
        Self.loaded = (pages.map { JSON.string($0, "title") }, rows.count, search)
        var drawn: [Int: [String: Any]] = [:]
        for row in rows where JSON.string(row, "kind") == "shortcut" && drawn[JSON.int(row, "shortcut", -1)] == nil {
            drawn[JSON.int(row, "shortcut", -1)] = row
        }
        Self.rowsDrawn = drawn
        Self.loads += 1
        info = r
    }

    private func coreBody(_ info: [String: Any], _ pages: [[String: Any]]) -> some View {
        let page = pages[min(tab, pages.count - 1)]
        let rows = page["rows"] as? [[String: Any]] ?? []
        var sections: [String] = []   // in the order the dialog lists them
        for r in rows where !sections.contains(JSON.string(r, "section")) { sections.append(JSON.string(r, "section")) }
        let caption = JSON.string(page, "caption")
        return VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(pages.indices, id: \.self) { i in tabButton(JSON.string(pages[i], "title"), i) }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            List {
                if !caption.isEmpty { Text(caption).font(.footnote).foregroundStyle(.secondary) }
                ForEach(sections, id: \.self) { s in
                    Section(s) {
                        ForEach(Array(rows.enumerated()).filter { JSON.string($0.element, "section") == s }, id: \.offset) { e in
                            row(e.element, info)
                        }
                    }
                }
            }
        }
    }

    private func tabButton(_ title: String, _ i: Int) -> some View {
        let on = i == tab
        let fill: Color = on ? Theme.accent.opacity(0.18) : Color(uiColor: .tertiarySystemFill)
        return Button { tab = i } label: {
            Text(title).font(.subheadline.weight(on ? .semibold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(fill, in: Capsule())
        }
        .buttonStyle(.pointer)
        .accessibilityIdentifier("shortcuts-tab-\(i)")
    }

    private func row(_ r: [String: Any], _ info: [String: Any]) -> some View {
        let kind = JSON.string(r, "kind")
        let keys = r["keys"] as? [String] ?? []
        return HStack(spacing: 6) {
            Text(JSON.string(r, "description")).foregroundStyle(JSON.bool(r, "customized") ? Theme.accent : .primary)
            Spacer(minLength: 8)
            ForEach(Array(keys.enumerated()), id: \.offset) { k in
                Text(k.element).font(.system(.callout, design: .monospaced))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 4))
            }
            if kind == "fixed" {
                Image(systemName: "lock").foregroundStyle(.secondary)
                    .accessibilityLabel(JSON.string(info, "locked"))
            } else if kind == "mouse", !JSON.string(r, "preference").isEmpty {
                Button(JSON.string(info, "preferences")) { dismiss(); openPreferences() }
                    .buttonStyle(.bordered).smallControl()
            } else if kind == "shortcut" {
                let id = JSON.int(r, "shortcut", -1), customized = JSON.bool(r, "customized")
                let edit = JSON.string(info, "edit", "Edit"), undo = JSON.string(info, "reset", "Reset")
                Button { capture = CaptureTarget(id: id) } label: { Image(systemName: "pencil").frame(width: 28, height: 28) }
                    .buttonStyle(.borderless).tip(edit).accessibilityLabel(edit)
                    .flowTarget("shortcuts-edit-\(id)") { capture = CaptureTarget(id: id) }
                Button { reset(id) } label: { Image(systemName: "arrow.uturn.backward").frame(width: 28, height: 28) }
                    .buttonStyle(.borderless).tip(undo).accessibilityLabel(undo)
                    .opacity(customized ? 1 : 0).disabled(!customized)   // its space kept while hidden (wxRESERVE_SPACE_EVEN_IF_HIDDEN)
            }
        }
    }

    /// The mock engine: the menus' keys (MenuSpec) and the canvas keys.
    private var menuList: some View {
        List {
            ForEach([MenuSpec.file, MenuSpec.edit, MenuSpec.view], id: \.title) { g in
                Section(g.title) {
                    ForEach(Self.flatten(g.items), id: \.rawValue) { a in
                        if let k = Self.label(a) {
                            HStack { Text(a.title); Spacer(); Text(k).monospaced().foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            Section("Canvas (no modifier)") {
                ForEach([("Arrange all objects", "A"), ("Auto orient", "Q"), ("Printable", "V"),
                         ("Gizmo move", "M"), ("Gizmo rotate", "R"), ("Gizmo scale", "S"), ("Move selection 10 mm", "← → ↑ ↓"),
                         ("Layer up / down (Preview)", "↑ ↓"), ("Zoom in / out", "I / O"),
                         ("Switch Prepare/Preview", "Tab"), ("Collapse/Expand the sidebar", "⇧Tab"),
                         ("Snap while dragging", "⇧ (hold)"), ("Deselect All", "Esc")], id: \.0) { r in
                    HStack { Text(r.0); Spacer(); Text(r.1).monospaced().foregroundStyle(.secondary) }
                }
            }
        }
    }

    static func flatten(_ e: [MenuSpec.Entry]) -> [MenuAction] {
        e.flatMap { x -> [MenuAction] in
            switch x {
            case .item(let a): return [a]
            case .separator: return []
            case .submenu(_, let c): return flatten(c)
            case .recent: return []
            }
        }
    }

    static func label(_ a: MenuAction) -> String? { ShortcutKeys.menuLabel(a) }
}

/// ShortcutCaptureDialog (T46) from the core: the shortcut's name as the title, "Press the new shortcut for ...", the
/// capture box with the keys of the last press, the status line (the hint, a conflict, or in red why the key cannot be
/// used) and Unbind / OK / Cancel. Each press goes to shortcuts.capture; Esc cancels and Return confirms as its on_key
/// does; OK applies the chord through shortcuts.apply, which asks the reassign question itself; Unbind applies none.
struct ShortcutCaptureSheet: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let shortcut: Int
    var applied: () -> Void = {}
    @State private var st: [String: Any] = [:]
    /// What the sheet shows (title, prompt, label, status, error, ok, chord) and how many presses the core answered,
    /// for the flow step.
    static var drawn: [String: Any] = [:]
    static var answered = 0
    /// The focused-input colour of 2.5.1's box (#009688), which always has the focus.
    private static let focusColour = Color(red: 0, green: 0x96 / 255.0, blue: 0x88 / 255.0)

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(JSON.string(st, "prompt"))
                ZStack {
                    RoundedRectangle(cornerRadius: 4).fill(Color(uiColor: .systemBackground))
                    RoundedRectangle(cornerRadius: 4).stroke(Self.focusColour, lineWidth: 1.5)
                    KeyCaptureField { c, s, m in press(c, s, m) }
                    Text(JSON.string(st, "label")).font(.system(size: 17, weight: .semibold)).allowsHitTesting(false)
                }
                .frame(height: 60)
                Text(JSON.string(st, "status")).font(.callout)
                    .foregroundStyle(JSON.bool(st, "error") ? Color.red : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 66, alignment: .topLeading)   // three lines: the sheet keeps its size
                HStack {
                    Button(JSON.string(st, "unbind", "Unbind")) { finish("") }.buttonStyle(.bordered)
                        .flowTarget("capture-unbind") { finish("") }
                    Spacer()
                    Button("OK") { ok() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!JSON.bool(st, "ok"))
                        .flowTarget("capture-ok") { ok() }
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered)
                        .flowTarget("capture-cancel") { dismiss() }
                }
            }
            .padding(20)
            .frame(maxHeight: .infinity, alignment: .top)
            .navigationTitle(JSON.string(st, "title"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await open() }
        .onDisappear { Self.drawn = [:] }
    }

    private func show(_ s: [String: Any]) { st = s; Self.drawn = s }

    private func open() async {
        if let r = await app.run(Cmd.shortcutsCaptureOpen, ["shortcut": shortcut]) { show(r) }
    }

    /// One key press in the box (KeyCaptureView, or the flow's synthetic one through it).
    private func press(_ code: UIKeyboardHIDUsage, _ chars: String, _ mods: UIKeyModifierFlags) {
        let plain = mods.intersection([.command, .control, .alternate, .shift]).isEmpty
        if plain && code == .keyboardEscape { return dismiss() }
        if plain && (code == .keyboardReturnOrEnter || code == .keypadEnter) {
            if JSON.bool(st, "ok") { ok() }
            return
        }
        guard let k = MainViewController.wxKey(keyCode: code, chars: chars, mods: mods) else { return }   // a modifier alone
        Task { @MainActor in
            guard let r = await app.run(Cmd.shortcutsCapture, ["shortcut": shortcut, "key": k.key, "mods": k.mods, "char": k.char]) else { return }
            var s = st
            for (key, v) in r { s[key] = v }
            show(s)
            Self.answered += 1
        }
    }

    private func ok() { finish(JSON.string(st, "chord")) }

    private func finish(_ chord: String) {
        dismiss()
        let id = shortcut, app = app, done = applied
        Task { @MainActor in
            _ = await app.run(Cmd.shortcutsApply, ["shortcut": id, "chord": chord])
            await app.loadShortcutTable()
            done()
        }
    }
}

/// The capture box's key input (ShortcutCaptureDialog keeps the focus on the box, so the buttons never get the keys):
/// a first responder that takes every press. Menu key commands find no target while it has the focus, so ⌘ chords
/// reach it as presses too.
final class KeyCaptureView: UIView {
    static weak var current: KeyCaptureView?
    var onPress: (UIKeyboardHIDUsage, String, UIKeyModifierFlags) -> Void = { _, _, _ in }
    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand]? { [] }
    override func target(forAction action: Selector, withSender sender: Any?) -> Any? { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        Self.current = self
        DispatchQueue.main.async { [weak self] in _ = self?.becomeFirstResponder() }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var took = false
        for p in presses {
            guard let k = p.key else { continue }
            press(k.keyCode, k.charactersIgnoringModifiers, k.modifierFlags)
            took = true
        }
        if !took { super.pressesBegan(presses, with: event) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}

    func press(_ code: UIKeyboardHIDUsage, _ chars: String, _ mods: UIKeyModifierFlags) { onPress(code, chars, mods) }
}

struct KeyCaptureField: UIViewRepresentable {
    var onPress: (UIKeyboardHIDUsage, String, UIKeyModifierFlags) -> Void
    func makeUIView(context: Context) -> KeyCaptureView {
        let v = KeyCaptureView()
        v.accessibilityIdentifier = "shortcut-capture"
        v.onPress = onPress
        return v
    }
    func updateUIView(_ v: KeyCaptureView, context: Context) { v.onPress = onPress }
}

/// Help ▸ About (T25): 2.5.1 AboutDialog from the core's `app.about`: the logo, version and build, its three
/// paragraphs, the copyright and site, and License Info (CopyrightsDialog: the AGPL line, "based on", and the
/// libraries with their links). The port's own line (OrcaCore version, AGPL source) follows.
struct AboutSheet: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var info: [String: Any]?
    /// The last app.about reply, for the flow step.
    static var loaded: [String: Any]?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let info { coreBody(info) }
                    Divider()
                    Text(Self.portLine(app)).font(.footnote).foregroundStyle(.secondary)
                }
                .padding(24)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(info.map { JSON.string($0, "title") } ?? "About OrcaSlicer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .task {
            guard !app.engine.isMock, let r = await app.run(Cmd.appAbout) else { return }
            Self.loaded = r
            info = r
        }
    }

    static func portLine(_ app: AppModel) -> String {
        let mode = app.engine.isMock ? "Mock engine (round 2 test pattern)" : "OrcaCore \(app.coreVersion)"
        return "\(mode)\n\nAn unofficial iPad port of the desktop OrcaSlicer, licensed under the GNU AGPL-3.0. Source: github.com/JoeBobtx/OrcaSlicer-for-iPad"
    }

    @ViewBuilder private func coreBody(_ info: [String: Any]) -> some View {
        let logo = JSON.string(info, "logo")
        if !logo.isEmpty, FileManager.default.fileExists(atPath: logo) {
            SVGFileView(path: logo).frame(height: 80).frame(maxWidth: .infinity).accessibilityIdentifier("about-logo")
        }
        HStack(alignment: .firstTextBaseline) {
            Text(JSON.string(info, "version")).font(.title3.weight(.semibold))
            Spacer()
            Text(JSON.string(info, "build")).font(.footnote).foregroundStyle(.secondary)
        }
        ForEach(Array((info["text"] as? [String] ?? []).enumerated()), id: \.offset) { p in
            Text(p.element).fixedSize(horizontal: false, vertical: true)
        }
        Text(JSON.string(info, "copyright")).font(.footnote)
        let site = JSON.string(info, "site")
        if let u = URL(string: site) { Link(site, destination: u).font(.footnote) }
        NavigationLink(JSON.string(info, "license_button")) {
            LicenseInfoView(license: info["license"] as? [String: Any] ?? [:])
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("about-license")
    }
}

/// About ▸ License Info (2.5.1 CopyrightsDialog::get_html_text): the license line with its link, "based on", and the
/// libraries the build uses, each linking to its site.
struct LicenseInfoView: View {
    let license: [String: Any]

    var body: some View {
        List {
            Section(JSON.string(license, "title")) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(JSON.string(license, "licensed"))
                    if let u = URL(string: JSON.string(license, "gpl_link")) { Link(JSON.string(license, "gpl"), destination: u) }
                }
                Text(JSON.string(license, "based"))
            }
            Section(JSON.string(license, "libraries")) {
                Text(JSON.string(license, "uses")).font(.footnote).foregroundStyle(.secondary)
                ForEach(Array((license["entries"] as? [[String: Any]] ?? []).enumerated()), id: \.offset) { e in
                    let name = JSON.string(e.element, "name")
                    if let u = URL(string: JSON.string(e.element, "link")), !JSON.string(e.element, "link").isEmpty {
                        Link(name, destination: u)
                    } else {
                        Text(name)
                    }
                }
            }
        }
        .navigationTitle(JSON.string(license, "title"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// An SVG file from the core's resources (the About logo), drawn by WebKit: UIImage reads no SVG files.
struct SVGFileView: UIViewRepresentable {
    let path: String

    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView()
        w.isOpaque = false
        w.backgroundColor = .clear
        w.scrollView.isScrollEnabled = false
        let url = URL(fileURLWithPath: path)
        let html = "<html><head><meta name='viewport' content='width=device-width'></head>"
            + "<body style='margin:0;background:transparent;display:flex;justify-content:center;align-items:center;height:100vh'>"
            + "<img src='\(url.lastPathComponent)' style='max-height:100%;max-width:100%'></body></html>"
        w.loadHTMLString(html, baseURL: url.deletingLastPathComponent())
        return w
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
