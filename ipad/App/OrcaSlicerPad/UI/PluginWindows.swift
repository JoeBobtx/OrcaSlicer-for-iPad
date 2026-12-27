import Combine
import SwiftUI
import UIKit
import WebKit

/// T78: what the plugins put on screen, from the core's plugin_* events (Docs/contracts/events.md): the pages beside the
/// built-in tabs (MainFrame's m_plugin_pages), notifications, progress dialogs, HTML windows and dock panels.
@MainActor final class PluginsModel: ObservableObject {
    struct Page: Identifiable, Equatable { let id, name, plugin, icon: String }
    struct Notice: Identifiable, Equatable { let id: Int; let level, text, hypertext: String }
    struct Progress: Identifiable, Equatable {
        let id: Int; let title, message: String; let value, maximum: Int; let pulsing, canAbort: Bool
    }

    @Published private(set) var pages: [Page] = []
    @Published private(set) var notices: [Notice] = []
    @Published private(set) var progress: [Progress] = []
    /// What a window has to do: plugin_window, plugin_dock, plugin_page, plugin_page_select, open_web_dialog, webdialog_run.
    let request = PassthroughSubject<(String, [String: Any]), Never>()
    weak var app: AppModel?

    func event(_ kind: String, _ d: [String: Any]) {
        switch kind {
        case EventKind.pluginPages: Task { await loadPages() }
        case EventKind.pluginNotification: add(Notice(id: JSON.int(d, "id"), level: JSON.string(d, "level"), text: JSON.string(d, "text"),
                                                      hypertext: JSON.string(d, "hypertext")))
        case EventKind.pluginProgress:
            let id = JSON.int(d, "id")
            guard JSON.bool(d, "open") else { progress.removeAll { $0.id == id }; return }
            let p = Progress(id: id, title: JSON.string(d, "title"), message: JSON.string(d, "message"), value: JSON.int(d, "value"),
                             maximum: max(JSON.int(d, "maximum", 100), 1), pulsing: JSON.bool(d, "pulsing"), canAbort: JSON.bool(d, "can_abort"))
            if let i = progress.firstIndex(where: { $0.id == id }) { progress[i] = p } else { progress.append(p) }
        default: request.send((kind, d))
        }
    }

    func loadPages() async {
        guard let app, !app.engine.isMock, let r = try? await app.engine.call(Cmd.pluginsPages, [:]) else { return }
        pages = JSON.array(r, "pages").map {
            Page(id: JSON.string($0, "id"), name: JSON.string($0, "name"), plugin: JSON.string($0, "plugin"), icon: JSON.string($0, "icon"))
        }
    }

    /// NotificationManager: the same text again replaces the one shown; get_standard_duration's times (errors and warnings stay).
    private func add(_ n: Notice) {
        notices.removeAll { $0.text == n.text && $0.level == n.level }
        notices.append(n)
        let seconds: Double? = n.level == "regular" ? 10 : n.level == "important" ? 20 : nil
        guard let seconds else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.notices.removeAll { $0.id == n.id }
        }
    }

    func close(_ n: Notice) { notices.removeAll { $0.id == n.id } }

    /// The hypertext's callback; it closes the notification when it returns true.
    func click(_ n: Notice) {
        Task {
            guard let r = await app?.run(Cmd.pluginsNotificationClick, ["id": n.id]) else { return }
            if JSON.bool(r, "result") { close(n) }
        }
    }

    /// The button of a plugin_config setting: PluginsConfigDialog for that preset type, `done` gets the edited overrides.
    func editOverrides(_ key: String, _ value: String, done: @escaping (String) -> Void) {
        request.send(("edit_overrides", ["type": key.components(separatedBy: "_").first ?? "", "overrides": value, "done": done]))
    }

    func cancel(_ p: Progress) { app?.act(Cmd.pluginsProgressCancel, ["id": p.id]) }
}

/// A plugin's HTML page in a web view: window.orca's messages go to `command` with the id, the core's scripts wait for
/// the page to load (WebPanel::SetPage and its queued RunScript).
final class PluginHTMLController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
    let app: AppModel
    let id: Any
    private let command: String
    private let page: [String: Any]
    private var web: WKWebView!
    private var pending: [String] = []
    private(set) var loaded = false

    init(app: AppModel, id: Any, command: String, page: [String: Any]) {
        (self.app, self.id, self.command, self.page) = (app, id, command, page)
        super.init(nibName: nil, bundle: nil)
        title = JSON.string(page, "title")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let config = WebDialogController.pageConfiguration(app: app, dark: traitCollection.userInterfaceStyle == .dark,
                                                           script: JSON.string(page, "script"), handler: self)
        web = WKWebView(frame: view.bounds, configuration: config)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.navigationDelegate = self
        web.isOpaque = false
        view.addSubview(web)
        web.loadHTMLString(JSON.string(page, "html"), baseURL: URL(string: JSON.string(page, "base_url")))
    }

    func run(_ script: String) {
        if loaded { web.evaluateJavaScript(script) } else { pending.append(script) }
    }

    #if DEBUG
    func evaluate(_ js: String) async -> Any? { loadViewIfNeeded(); return try? await web.evaluateJavaScript(js) }
    #endif

    func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        pending.forEach { web.evaluateJavaScript($0) }
        pending = []
    }

    /// Links that leave the page open in the browser.
    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        await PageTrust.localPage(action)
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String,
              PageTrust.accepts(message, in: web, page: URL(string: JSON.string(page, "base_url"))) else { return }
        Task { @MainActor in
            do { _ = try await app.engine.call(command, ["id": id, "message": text]) }
            catch { log("plugin page \(id): \(error.localizedDescription)") }   // a page the plugin has just closed
        }
    }
}

/// A plugin panel on the iPad: a title bar (name, close) over the page. Floating panels move by the bar.
final class PluginPanelController: UIViewController {
    let content: PluginHTMLController
    let side: String              // left, right, bottom, float
    let size: CGSize
    private let onClose: () -> Void
    var shown = true
    private var offset = CGPoint.zero

    init(content: PluginHTMLController, name: String, side: String, size: CGSize, onClose: @escaping () -> Void) {
        (self.content, self.side, self.size, self.onClose) = (content, side, size, onClose)
        super.init(nibName: nil, bundle: nil)
        title = name
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        view.clipsToBounds = true
        view.layer.borderWidth = 0.5
        view.layer.borderColor = UIColor.separator.cgColor
        let bar = UIView(), label = UILabel(), close = UIButton(configuration: .plain())
        label.text = title
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        close.configuration?.image = UIImage(systemName: "xmark")
        close.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 13, weight: .semibold)
        close.accessibilityLabel = "Close"
        close.accessibilityIdentifier = "plugin-panel-close"
        close.isPointerInteractionEnabled = true
        close.toolTip = "Close"
        close.addAction(UIAction { [weak self] _ in self?.onClose() }, for: .primaryActionTriggered)
        addChild(content)
        for v in [bar, content.view!] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        for v in [label, close] { v.translatesAutoresizingMaskIntoConstraints = false; bar.addSubview(v) }
        content.didMove(toParent: self)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor), bar.heightAnchor.constraint(equalToConstant: 44),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor), bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            label.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12), label.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -4),
            close.trailingAnchor.constraint(equalTo: bar.trailingAnchor), close.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 44), close.heightAnchor.constraint(equalToConstant: 44),
            content.view.topAnchor.constraint(equalTo: bar.bottomAnchor), content.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), content.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        if side == "float" {
            view.layer.cornerRadius = 12
            bar.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
        }
    }

    @objc private func drag(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: view.superview)
        g.setTranslation(.zero, in: view.superview)
        offset.x += t.x
        offset.y += t.y
        placeFloating()
    }

    /// Its own size, centred plus where it was dragged to, always whole inside the container (its bar stays in reach).
    func placeFloating() {
        guard let box = view.superview?.safeAreaLayoutGuide.layoutFrame.insetBy(dx: 8, dy: 8), box.width > 0, box.height > 0 else { return }
        let s = CGSize(width: min(size.width, box.width), height: min(size.height + 44, box.height))
        let x = (box.midX - s.width / 2 + offset.x).clamped(box.minX, box.maxX - s.width)
        let y = (box.midY - s.height / 2 + offset.y).clamped(box.minY, box.maxY - s.height)
        offset = CGPoint(x: x - box.midX + s.width / 2, y: y - box.midY + s.height / 2)
        view.frame = CGRect(origin: CGPoint(x: x, y: y), size: s)
    }
}

/// The dock panels of one window (Plater's m_aui_mgr panes): left, right and bottom panels take their room from the 3D
/// view's overlays, as the desktop's panes narrow the canvas; a narrow window puts all of them at the bottom.
@MainActor final class PluginDocks {
    private unowned let canvas: UIViewController       // the 3D view's controller
    private(set) var panels: [Int: PluginPanelController] = [:]
    private var order: [Int] = []

    init(canvas: UIViewController) { self.canvas = canvas }

    func add(_ id: Int, _ p: PluginPanelController) {
        remove(id)
        panels[id] = p
        order.append(id)
        canvas.addChild(p)
        canvas.view.addSubview(p.view)
        p.view.accessibilityIdentifier = "plugin-dock-\(id)"
        p.didMove(toParent: canvas)
        layout()
    }

    func remove(_ id: Int) {
        guard let p = panels.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }
        p.willMove(toParent: nil)
        p.view.removeFromSuperview()
        p.removeFromParent()
        layout()
    }

    func show(_ id: Int, _ on: Bool) { panels[id]?.shown = on; layout() }

    /// Places the panels and moves the canvas's own overlays clear of them. Called after every size change.
    func layout() {
        guard !panels.isEmpty || canvas.additionalSafeAreaInsets != .zero else { return }
        let narrow = canvas.traitCollection.horizontalSizeClass == .compact || canvas.view.bounds.width < 678
        let b = canvas.view.bounds
        func on(_ side: String) -> [PluginPanelController] {
            order.compactMap { panels[$0] }.filter { $0.shown && (narrow ? "bottom" : $0.side) == side }
        }
        for p in panels.values { p.view.isHidden = !p.shown }
        var inset = UIEdgeInsets.zero
        let own = canvas.additionalSafeAreaInsets, safe = canvas.view.safeAreaInsets
        let top = safe.top - own.top, left = safe.left - own.left, right = safe.right - own.right, foot = safe.bottom - own.bottom
        let bottom = on("bottom")
        if !bottom.isEmpty {
            let h = min(bottom.map(\.size.height).max()! + 44, b.height * 0.45)
            let w = (b.width - left - right) / CGFloat(bottom.count)
            for (i, p) in bottom.enumerated() { p.view.frame = CGRect(x: left + CGFloat(i) * w, y: b.height - foot - h, width: w, height: h) }
            inset.bottom = h
        }
        for side in ["left", "right"] {
            let ps = on(side)
            guard !ps.isEmpty else { continue }
            let w = min(max(ps.map(\.size.width).max()!, 220), b.width * 0.4)
            let h = (b.height - top - foot - inset.bottom) / CGFloat(ps.count)
            for (i, p) in ps.enumerated() {
                p.view.frame = CGRect(x: side == "left" ? left : b.width - right - w, y: top + CGFloat(i) * h, width: w, height: h)
            }
            if side == "left" { inset.left = w } else { inset.right = w }
        }
        if own != inset { canvas.additionalSafeAreaInsets = inset }
        for p in panels.values where p.shown {
            canvas.view.bringSubviewToFront(p.view)
            if !narrow && p.side == "float" { p.placeFloating() }
        }
    }
}

// MARK: SwiftUI parts

/// The picker of a plugin setting (PluginPickerDialog): one capability per row, name over description.
struct PluginPickerView: View {
    let title: String
    let items: [(label: String, text: String)]
    let ok: String
    let cancel: String
    let answer: (Int?) -> Void
    @State private var picked = 0

    var body: some View {
        NavigationStack {
            List(items.indices, id: \.self) { i in
                Button { picked = i } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(items[i].label)
                            if !items[i].text.isEmpty { Text(items[i].text).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if picked == i { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .flowTarget("plugin-pick-\(i)") { picked = i }
            }
            .overlay { if items.isEmpty { ContentUnavailableView("No plugins", systemImage: "puzzlepiece.extension") } }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(cancel) { answer(nil) }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ok) { answer(picked) }.disabled(items.isEmpty).keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}

/// The progress of a plugin or of an installation (wxProgressDialog) over everything, also over an open dialog.
struct PluginProgressView: View {
    @ObservedObject var plugins: PluginsModel

    var body: some View {
        if let p = plugins.progress.last {
            ZStack {
                Color.black.opacity(0.25).ignoresSafeArea()
                VStack(alignment: .leading, spacing: 12) {
                    if !p.title.isEmpty { Text(p.title).font(.headline) }
                    if !p.message.isEmpty { Text(p.message).font(.subheadline).fixedSize(horizontal: false, vertical: true) }
                    if p.pulsing { ProgressView().progressViewStyle(.linear) }
                    else { ProgressView(value: Double(p.value.clamped(0, p.maximum)), total: Double(p.maximum)) }
                    if p.canAbort {
                        Button("Cancel") { plugins.cancel(p) }.frame(maxWidth: .infinity, alignment: .trailing)
                            .flowTarget("plugin-progress-cancel") { plugins.cancel(p) }
                    }
                }
                .padding(20).frame(maxWidth: 420)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 14))
                .padding(16)
            }
            .tint(Theme.accent)
        }
    }
}

/// A plugin's page as a tab (PluginPages): its web view stays while another tab shows.
struct PluginTabView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel

    var body: some View {
        if let id = win.pluginPage { PluginPageHost(app: app, win: win, id: id).id(id).ignoresSafeArea(edges: .bottom) }
    }
}

private struct PluginPageHost: UIViewControllerRepresentable {
    let app: AppModel
    let win: WindowModel
    let id: String

    func makeUIViewController(context: Context) -> UIViewController {
        let host = UIViewController()
        if let p = win.pluginControllers[id] { put(p, in: host) } else {
            Task { @MainActor in
                guard let r = await app.run(Cmd.pluginsPageOpen, ["id": id]) else { return }
                let p = win.pluginControllers[id] ?? PluginHTMLController(app: app, id: id, command: Cmd.pluginsPageMessage, page: r)
                win.pluginControllers[id] = p
                put(p, in: host)
            }
        }
        return host
    }

    func updateUIViewController(_ c: UIViewController, context: Context) {}

    private func put(_ p: PluginHTMLController, in host: UIViewController) {
        p.willMove(toParent: nil)
        p.view.removeFromSuperview()
        p.removeFromParent()
        host.addChild(p)
        p.view.frame = host.view.bounds
        p.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(p.view)
        p.didMove(toParent: host)
    }
}

/// The plugin pages' tabs after the built-in ones.
struct PluginTabButtons: View {
    @EnvironmentObject var win: WindowModel
    @ObservedObject var plugins: PluginsModel
    let d: Density
    let labels: Bool

    var body: some View {
        ForEach(plugins.pages) { p in
            let on = win.tab == .plugin && win.pluginPage == p.id
            Button { win.show(p) } label: {
                HStack(spacing: 6) {
                    PluginIcon(path: p.icon, size: d.smallIcon)
                    if labels || on { Text(p.name).font(.system(size: d.font, weight: on ? .semibold : .regular)).lineLimit(1) }
                }
                .foregroundStyle(on ? Color.white : Theme.topBarText.opacity(0.85))
                .padding(.horizontal, labels ? (d.isMac ? 8 : 12) : 10).frame(height: d.tool)
                .background(on ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .hitArea(d)
            }
            .buttonStyle(.pointer)
            .tip(p.name)
            .accessibilityLabel(p.name)
            .accessibilityAddTraits(on ? .isSelected : [])
            .flowTarget("tab-\(p.id)") { win.show(p) }
        }
    }
}

/// The same in the compact window's "more" menu.
struct PluginTabMenu: View {
    @EnvironmentObject var win: WindowModel
    @ObservedObject var plugins: PluginsModel

    var body: some View {
        if !plugins.pages.isEmpty {
            Section("Plugins") {
                ForEach(plugins.pages) { p in Button { win.show(p) } label: { Label(p.name, systemImage: "puzzlepiece.extension") } }
            }
        }
    }
}

/// A page's own icon file, or the plugin symbol.
private struct PluginIcon: View {
    let path: String
    let size: CGFloat

    var body: some View {
        if path.hasPrefix("/"), let i = UIImage(contentsOfFile: path) { Image(uiImage: i).resizable().scaledToFit().frame(width: size, height: size) }
        else { Image(systemName: "puzzlepiece.extension").font(.system(size: size * 0.8)) }
    }
}

extension WindowModel {
    func show(_ p: PluginsModel.Page) {
        pluginPage = p.id
        tab = .plugin
    }
}

/// The plugins' notifications (NotificationManager), over the 3D view with the other notices.
struct PluginNoticesView: View {
    @ObservedObject var plugins: PluginsModel

    var body: some View {
        ForEach(plugins.notices) { n in
            let click = { plugins.click(n) }, close = { plugins.close(n) }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: n.level == "error" || n.level == "warning" ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .foregroundStyle(n.level == "error" ? Color.red : n.level == "warning" ? Color.orange : Color(uiColor: .secondaryLabel))
                VStack(alignment: .leading, spacing: 4) {
                    Text(n.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    if !n.hypertext.isEmpty {
                        Button(action: click) { Text(n.hypertext).font(.system(size: 13)).underline().foregroundStyle(Color.accentColor) }
                            .buttonStyle(.pointer).flowTarget("plugin-notice-link", click)
                    }
                }
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.pointer).foregroundStyle(.secondary).accessibilityLabel("Close").flowTarget("plugin-notice-close", close)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .noticeCard()
            .frame(maxWidth: 360, alignment: .trailing)
        }
    }
}

/// PluginField: one row per picked plugin with its remove button, and the button that adds one.
struct PluginPickerSetting: View {
    let app: AppModel
    let key: String
    let d: Density
    let picked: [String]
    let set: ([String]) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(Array(picked.enumerated()), id: \.offset) { i, name in
                HStack(spacing: 4) {
                    Button { pick(i) } label: { Text(name).font(.system(size: d.font)).lineLimit(1) }.buttonStyle(.bordered)
                    let remove = { set(picked.enumerated().filter { $0.offset != i }.map(\.element)) }
                    Button(action: remove) { Image(systemName: "minus.circle").smallControl() }
                        .buttonStyle(.pointer).tip("Remove").flowTarget("setting-\(key)-remove-\(i)", remove)
                }
            }
            HStack(spacing: 4) {
                if picked.isEmpty { Text("No plugin selected").font(.system(size: d.font)).foregroundStyle(.secondary) }
                Button { pick(picked.count) } label: { Image(systemName: "plus.circle").smallControl() }
                    .buttonStyle(.pointer).tip("Select a plugin").flowTarget("setting-\(key)-add") { pick(picked.count) }
            }
        }
    }

    private func pick(_ i: Int) {
        Task {
            guard let name = await app.run(Cmd.pluginsPick, ["key": key])?["result"] as? String, !name.isEmpty else { return }
            var names = picked
            if i < names.count { names[i] = name } else { names.append(name) }
            set(names)
        }
    }
}

// MARK: The window's side

extension MainViewController {
    /// The core's requests to a window: HTML windows, dock panels, page scripts, the plugin dialogs. Only the window in
    /// front opens something new; scripts and closing go to whichever window holds the panel.
    func pluginEvent(_ kind: String, _ d: [String: Any]) {
        let id = JSON.int(d, "id"), opens = d["open"] as? Bool
        switch kind {
        case EventKind.pluginWindow:
            if opens == true { if view.window?.isKeyWindow ?? false { openPluginWindow(id, d) } }
            else if opens == false { closePluginWindow(id) }
            else { pluginWindows[id]?.run(JSON.string(d, "script")) }
        case EventKind.pluginDock:
            if opens == true {
                guard view.window?.isKeyWindow ?? false else { return }
                clearPluginsDialog()
                let page = PluginHTMLController(app: app, id: id, command: Cmd.pluginsDockMessage, page: d)
                pluginDocks.add(id, PluginPanelController(content: page, name: JSON.string(d, "title"), side: JSON.string(d, "dock", "right"),
                                                          size: pluginSize(d, CGSize(width: 320, height: 400))) { [app] in
                    app.act(Cmd.pluginsDockClose, ["id": id])
                })
            } else if opens == false { pluginDocks.remove(id) }
            else if let on = d["shown"] as? Bool { pluginDocks.show(id, on) }
            else { pluginDocks.panels[id]?.content.run(JSON.string(d, "script")) }
        case EventKind.pluginPage: win.pluginControllers[JSON.string(d, "id")]?.run(JSON.string(d, "script"))
        case EventKind.pluginPageSelect:
            win.pluginPage = JSON.string(d, "id")
            win.tab = .plugin
        case "edit_overrides":
            guard view.window?.isKeyWindow ?? false else { return }
            let args = d.filter { $0.key != "done" }, done = d["done"] as? (String) -> Void
            Task { await WebDialogController.present("plugins_config", app: app, over: self, id: "plugins_config", args: args, onResult: done) }
        case EventKind.openWebDialog:
            guard view.window?.isKeyWindow ?? false else { return }
            let name = JSON.string(d, "name")
            Task { await WebDialogController.present(name, app: app, over: self, id: name) }
        case EventKind.webdialogRun: WebDialogController.open.object(forKey: JSON.string(d, "name") as NSString)?.run(d)
        default: break
        }
    }

    /// The list of pages changed: a page that went takes its web view along, and its tab gives way to Prepare.
    func pluginPagesChanged(_ pages: [PluginsModel.Page]) {
        let ids = Set(pages.map(\.id))
        win.pluginControllers = win.pluginControllers.filter { ids.contains($0.key) }
        if let p = win.pluginPage, !ids.contains(p) {
            win.pluginPage = nil
            if win.tab == .plugin { win.tab = .prepare }
        }
    }

    private func pluginSize(_ d: [String: Any], _ fallback: CGSize) -> CGSize {
        let w = JSON.int(d, "width"), h = JSON.int(d, "height")
        return CGSize(width: w > 0 ? CGFloat(w) : fallback.width, height: h > 0 ? CGFloat(h) : fallback.height)
    }

    /// A modal window (create_window + show_modal) as a sheet; the others float over the window, which stays usable, as
    /// a frame of their own does on the desktop.
    private func openPluginWindow(_ id: Int, _ d: [String: Any]) {
        closePluginWindow(id)
        let page = PluginHTMLController(app: app, id: id, command: Cmd.pluginsWindowMessage, page: d)
        pluginWindows[id] = page
        let size = pluginSize(d, CGSize(width: 640, height: 480))
        let close = { [app] in app.act(Cmd.pluginsWindowClose, ["id": id]) }
        if JSON.bool(d, "modal") || traitCollection.horizontalSizeClass == .compact {
            let nav = UINavigationController(rootViewController: page)
            page.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { _ in close() })
            nav.modalPresentationStyle = .formSheet
            nav.isModalInPresentation = true   // the plugin waits for its window: it closes by its button or the page
            nav.preferredContentSize = CGSize(width: size.width, height: size.height + 56)
            nav.view.accessibilityIdentifier = "plugin-window-\(id)"
            presentWhenFree(nav, still: { [weak self] in self?.pluginWindows[id] === page })
        } else {
            clearPluginsDialog()
            let p = PluginPanelController(content: page, name: JSON.string(d, "title"), side: "float", size: size, onClose: close)
            addChild(p)
            view.addSubview(p.view)
            p.view.accessibilityIdentifier = "plugin-window-\(id)"
            p.didMove(toParent: self)
            p.placeFloating()
        }
    }

    /// The Plugins window is a sheet here: it would cover the panel a plugin run from it has just opened.
    private func clearPluginsDialog() { WebDialogController.open.object(forKey: "plugins")?.close() }

    private func closePluginWindow(_ id: Int) {
        guard let page = pluginWindows.removeValue(forKey: id) else { return }
        if let p = page.parent as? PluginPanelController {
            p.willMove(toParent: nil)
            p.view.removeFromSuperview()
            p.removeFromParent()
        } else if let nav = page.navigationController, nav.presentingViewController != nil { nav.dismiss(animated: true) }
    }

    /// After every size change of the window.
    func layoutPluginPanels() {
        pluginDocks.layout()
        for page in pluginWindows.values { (page.parent as? PluginPanelController)?.placeFloating() }
    }

    /// The progress card lies on the window itself, over any sheet; without a progress it is not there at all.
    func showPluginProgress(_ on: Bool) {
        guard on, let w = view.window, w.isKeyWindow else {
            pluginProgress?.view.removeFromSuperview()
            pluginProgress = nil
            return
        }
        guard pluginProgress == nil else { return }
        let h = UIHostingController(rootView: PluginProgressView(plugins: app.plugins))
        h.view.backgroundColor = .clear
        h.view.frame = w.bounds
        h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        h.view.accessibilityIdentifier = "plugin-progress"
        w.addSubview(h.view)
        pluginProgress = h
    }

    /// A needed-plugin notice's link, "plugins:<kind>": installs, activates or finds what the presets need.
    func resolvePlugins(_ link: String) -> Bool {
        guard link.hasPrefix("plugins:") else { return false }
        app.act(Cmd.pluginsResolve, ["kind": String(link.dropFirst("plugins:".count))])
        return true
    }
}
