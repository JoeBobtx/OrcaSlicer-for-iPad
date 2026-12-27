import SwiftUI

/// T28/T29: the desktop's Preferences pages (2.5.1 PreferencesDialog: General, Control, Graphics, Online, Developer), every
/// row drawn from the core's `prefs.get` (upstream Preferences.cpp's rows, minus the desktop-only ones the core hides) and
/// each change sent as `prefs.set` by the row's kind; the core answers with the pages again.
@MainActor final class CorePrefsModel: ObservableObject {
    struct Row: Identifiable {
        let id: String
        let kind: String
        let key: String
        let label: String
        let tip: String
        let side: String
        let button: String
        let options: [String]
        let values: [String]          // a combobox's stored values (config_name_index); empty: the choice's index is stored
        let languages: [(value: String, label: String)]
        let value: Any?
        let interval: String
        let min: Double?
        let max: Double?
        let decimals: Int
        let clear: String?
        let erase: [String]?
        let variable: String

        var on: Bool { (value as? Bool) ?? ["true", "1"].contains((value as? String) ?? "") }
        var text: String { (value as? String) ?? (value as? NSNumber)?.stringValue ?? "" }
        /// The combobox's shown choice: its value's index (or the stored index).
        var choice: Int {
            if values.isEmpty { return Int(text) ?? 0 }
            return values.firstIndex(of: text) ?? 0
        }
    }
    struct Section: Identifiable { let id: String; let title: String; let rows: [Row] }
    struct Tab: Identifiable { let id: Int; let title: String; let sections: [Section] }

    static let shared = CorePrefsModel()
    @Published var tabs: [Tab] = []
    @Published var openTab: Int?
    /// The last prefs.set arguments, for the flow.
    static var lastSet: [String: Any] = [:]

    func load(_ app: AppModel) async { if let r = await app.run("prefs.get") { parse(r) } }

    func set(_ app: AppModel, _ args: [String: Any]) async {
        Self.lastSet = args
        let key = args["key"] as? String ?? ""
        // Online ▸ Stealth mode: prefs.set would only store it; cloud.set_stealth stores the same key, stops the sync and
        // tells the account views, as the desktop's row does (on_stealth_mode_enter).
        if key == "stealth_mode", let on = args["value"] as? Bool {
            await app.cloud.setStealth(on)
            return await load(app)
        }
        // Online ▸ Auto sync user presets: signed in, the sync starts or stops at once, as the desktop's; signed out it is only stored.
        if key == "sync_user_preset", let on = args["value"] as? Bool, app.cloud.loggedIn, !app.cloud.stealth {
            await app.cloud.answerSync(on)
            return await load(app)
        }
        if let r = await app.run("prefs.set", args) { parse(r) }
        // the app's own side effects of a few rows (the core applies the rest itself)
        if key == "group_filament_presets" || key == "show_unsupported_presets" { app.scheduleCombos() }   // both regroup the sidebar's combos
        if key == "enable_cad_feature" { await app.design.start() }   // T72: the tab comes and goes at once
        if key == "remember_print_action" { await app.refreshPrintActions() }
        if key.hasPrefix("opengl_") { await app.refreshViewOptions(); app.redraw.send() }   // T29 Graphics: cap, overlay, FXAA
    }

    func row(_ key: String) -> Row? { tabs.lazy.flatMap { $0.sections.flatMap(\.rows) }.first { $0.key == key || $0.variable == key } }

    private func parse(_ r: [String: Any]) {
        var out: [Tab] = []
        for (ti, t) in JSON.array(r, "tabs").enumerated() {
            var sections: [Section] = [], title = "", rows: [Row] = []
            func flush() { if !rows.isEmpty { sections.append(Section(id: "\(ti)-\(sections.count)", title: title, rows: rows)) }; rows = [] }
            for (i, it) in JSON.array(t, "items").enumerated() {
                let kind = JSON.string(it, "kind")
                if kind == "title" { flush(); title = JSON.string(it, "label"); continue }
                let key = JSON.string(it, "key"), variable = JSON.string(it, "var")
                var langs: [(String, String)] = []
                var options: [String] = []
                for o in it["options"] as? [Any] ?? [] {
                    if let s = o as? String { options.append(s) }
                    else if let d = o as? [String: Any] { langs.append((JSON.string(d, "value"), JSON.string(d, "label"))) }
                }
                let erase = (it["erase"] as? [Any])?.compactMap { $0 as? String }
                rows.append(Row(id: key.isEmpty ? (variable.isEmpty ? "\(ti)-\(i)" : variable) : key, kind: kind, key: key,
                                label: JSON.string(it, "label"), tip: JSON.string(it, "tooltip"), side: JSON.string(it, "side"),
                                button: JSON.string(it, "button"), options: options, values: it["values"] as? [String] ?? [],
                                languages: langs, value: it["value"], interval: JSON.string(it, "interval"),
                                min: (it["min"] as? NSNumber)?.doubleValue, max: (it["max"] as? NSNumber)?.doubleValue,
                                decimals: JSON.int(it, "decimals", 2), clear: (it["clear"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                erase: (erase?.count ?? 0) >= 2 ? erase : nil, variable: variable))
            }
            flush()
            out.append(Tab(id: ti, title: JSON.string(t, "tab"), sections: sections))
        }
        tabs = out
    }
}

/// The Preferences sheet's links to the desktop pages (2.5.1's tabs).
struct CorePreferencesLinks: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var actions: WindowActions
    @ObservedObject var model = CorePrefsModel.shared

    var body: some View {
        if !model.tabs.isEmpty {
            Section {
                ForEach(model.tabs) { t in
                    Button { model.openTab = t.id } label: {
                        HStack { Text(t.title).foregroundStyle(.primary); Spacer(); Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                    }
                    .accessibilityIdentifier("prefs-tab-\(t.title)")
                    .flowTarget("prefs-tab-\(t.title)") { model.openTab = t.id }
                }
            } header: { Text("OrcaSlicer") } footer: {
                Text("The desktop's Preferences pages. Rows that only apply to a desktop window are left out.")
            }
        }
    }
}

/// One Preferences page: its rows by kind, grouped under the page's titles.
struct CorePreferencesPage: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var actions: WindowActions
    @ObservedObject var model = CorePrefsModel.shared
    let tab: Int
    static let explained: Set<String> = ["stealth_mode", "preview_default_view_type"]

    var body: some View {
        let t = model.tabs.first { $0.id == tab }
        Form {
            ForEach(t?.sections ?? []) { s in
                SwiftUI.Section {
                    ForEach(s.rows) { r in row(r).tip(r.tip) }
                } header: { if !s.title.isEmpty { Text(s.title) } } footer: {
                    // The other rows' explanations need a pointer (`tip`); these two are always to be read, by touch too.
                    let told = s.rows.filter { Self.explained.contains($0.key) && !$0.tip.isEmpty }
                    if !told.isEmpty { Text(told.map { "\($0.label): \($0.tip)" }.joined(separator: "\n\n")) }
                }
            }
        }
        .navigationTitle(t?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func send(_ args: [String: Any]) { Task { await model.set(app, args) } }

    @ViewBuilder private func row(_ r: CorePrefsModel.Row) -> some View {
        switch r.kind {
        case "checkbox":
            Toggle(r.label, isOn: Binding(get: { r.on }, set: { send(["kind": "checkbox", "key": r.key, "value": $0]) }))
                .flowTarget("prefs-row-\(r.id)") { send(["kind": "checkbox", "key": r.key, "value": !r.on]) }
        case "combobox", "loglevel":
            Picker(r.label, selection: Binding(get: { r.choice }, set: { pick(r, $0) })) {
                ForEach(r.options.indices, id: \.self) { i in Text(r.options[i]).tag(i) }
            }
            .flowTarget("prefs-row-\(r.id)") { if !r.options.isEmpty { pick(r, (r.choice + 1) % r.options.count) } }
        case "language":
            let langs = (r.languages.contains { $0.value == "en" } ? [] : [("en", "English")]) + r.languages
            Picker(r.label, selection: Binding(get: { r.text.isEmpty ? "en" : r.text }, set: { send(["kind": "language", "value": $0]) })) {
                ForEach(langs, id: \.0) { l in Text(l.1).tag(l.0) }
            }
        case "spinctrl", "decimal", "input":
            NumberRow(label: r.label, side: r.side, value: r.text, decimal: r.kind == "decimal", numeric: r.kind != "input") { v in
                send(["kind": r.kind, "key": r.key, "value": clamp(r, v)])
            }
        case "backup", "auto_reslice":
            Toggle(r.label, isOn: Binding(get: { r.on }, set: { send(["kind": r.kind, "value": $0]) }))
                .flowTarget("prefs-row-\(r.id)") { send(["kind": r.kind, "value": !r.on]) }
            if r.on {
                NumberRow(label: r.kind == "backup" ? "Every" : "Delay", side: r.side.isEmpty ? "s" : r.side, value: r.interval, decimal: false, numeric: true) { v in
                    send(["kind": r.kind, "interval": clamp(r, v)])
                }
            }
        case "button":
            LabeledContent(r.label) {
                Button(r.button.isEmpty ? "Run" : r.button) { press(r) }.buttonStyle(.bordered)
                    .flowTarget("prefs-row-\(r.id)") { press(r) }
            }
        default:
            EmptyView()
        }
    }

    private func pick(_ r: CorePrefsModel.Row, _ i: Int) {
        let v = r.values.isEmpty ? String(i) : (i < r.values.count ? r.values[i] : String(i))
        send(["kind": r.kind == "loglevel" ? "loglevel" : "combobox", "key": r.key, "value": v])
    }

    private func clamp(_ r: CorePrefsModel.Row, _ v: String) -> String {
        Self.inRange(v, kind: r.kind, min: r.min, max: r.max, now: r.kind == "backup" || r.kind == "auto_reslice" ? r.interval : r.text)
    }

    /// What a number row sends for the typed text: a number in the row's range (a time: whole seconds, at most a day), or
    /// its present value `now` when the text is no number. A text row ("input") sends any other text as it is.
    static func inRange(_ v: String, kind: String, min lo: Double?, max hi: Double?, now: String) -> String {
        let time = kind == "backup" || kind == "auto_reslice"
        guard let d = Double(v), d.isFinite else { return kind == "input" ? v : now }
        let x = Swift.min(Swift.max(d, lo ?? (time ? 0 : -1e9)), hi ?? (time ? 86400 : 1e9))
        if time { return String(Int(x.rounded())) }
        return x == x.rounded() && kind != "decimal" ? String(Int(x)) : String(x)
    }

    /// A button row: the core's Clear rows forget a remembered answer; the others open the app's dialog for them.
    private func press(_ r: CorePrefsModel.Row) {
        if let c = r.clear { return send(["kind": "button", "clear": c]) }
        if let e = r.erase { return send(["kind": "button", "erase": e]) }
        let action: MenuAction? = switch r.variable {
        case "item_shortcuts": .keyboardShortcuts
        case "item_benchmark": .benchmark
        case "item_network_test": .networkTest
        default: nil
        }
        guard let action else { return }
        CorePrefsModel.lastSet = ["kind": "button", "var": r.variable]
        actions.perform(action)   // over the Preferences sheet, as the desktop's dialog opens over Preferences
    }
}

/// A number or text row: committed on Return or when the field loses the focus.
private struct NumberRow: View {
    let label: String
    let side: String
    let value: String
    let decimal: Bool
    let numeric: Bool
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                TextField("", text: $text)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(numeric ? (decimal ? .decimalPad : .numberPad) : .default)
                    .frame(maxWidth: 110)
                    .focused($focused)
                    .onSubmit { send() }
                    .numberSteps($text, focused: focused, enabled: numeric) { send() }
                if !side.isEmpty { Text(side).foregroundStyle(.secondary) }
            }
        }
        .onAppear { text = value }
        .onChange(of: value) { _, v in if !focused { text = v } }
        .onChange(of: focused) { _, f in if !f { send() } }
    }

    private func send() { if text != value { commit(text) } }
}
