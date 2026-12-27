import SwiftUI

/// T41: 2.5.1's calibration dialogs (calib_dlg.cpp) from `calib.dialog`: the core sends the fields with their boxes,
/// tooltips and defaults; `calib.update` works out what a choice changes (PA_Calibration_Dlg::reset_params, the filament
/// type's temperatures, the temperature range), `calib.run` checks the values and builds the test project.
/// 2.5.1 keeps the temperature, max flow, PA, flow ratio, retraction and VFA dialogs for the app's run, so their values
/// stay between openings; cornering and input shaping start from the defaults each time (MainFrame.cpp 3685-3745).
@MainActor
final class CalibrationModel: ObservableObject {
    struct Row: Identifiable {
        let id: Int
        /// One field, or two text fields in one row ("X Start / End"): the second one comes with an empty label.
        var fields: [[String: Any]]
    }
    let kind: String
    let dialog: [String: Any]
    @Published var values: [String: Any]
    @Published var enabled: [String: Bool] = [:]
    @Published var running = false
    private unowned let app: AppModel
    /// The kept dialogs' values, by kind.
    private static var kept: [String: [String: Any]] = [:]
    private static let keptKinds: Set<String> = ["pa", "temp", "max_flowrate", "vfa", "retraction", "flowrate"]
    /// The open dialog, for the scripted flow.
    static weak var current: CalibrationModel?

    init(kind: String, dialog: [String: Any], app: AppModel) {
        self.kind = kind
        self.dialog = dialog
        self.app = app
        var v: [String: Any] = [:], on: [String: Bool] = [:]
        for f in JSON.array(dialog, "fields") {
            let key = JSON.string(f, "key")
            guard !key.isEmpty, let value = f["value"] else { continue }
            v[key] = value
            if f["enabled"] != nil { on[key] = JSON.bool(f, "enabled") }
        }
        if let old = Self.kept[kind] { v.merge(old.filter { v[$0.key] != nil }) { $1 } }
        values = v
        enabled = on
        Self.current = self
    }

    var title: String { JSON.string(dialog, "title") }
    var wiki: String { JSON.string(dialog, "wiki") }

    /// The boxes in order, each with its rows.
    var sections: [(title: String, rows: [Row])] {
        var out: [(title: String, rows: [Row])] = []
        for (i, f) in JSON.array(dialog, "fields").enumerated() {
            let s = JSON.string(f, "section")
            if out.isEmpty || out[out.count - 1].title != s { out.append((s, [])) }
            let n = out.count - 1
            if JSON.string(f, "kind") == "text", JSON.string(f, "label").isEmpty, !out[n].rows.isEmpty {
                out[n].rows[out[n].rows.count - 1].fields.append(f)
            } else {
                out[n].rows.append(Row(id: i, fields: [f]))
            }
        }
        return out
    }

    func isEnabled(_ key: String) -> Bool { enabled[key] ?? true }
    func text(_ key: String) -> String { JSON.string(values, key) }

    func setText(_ key: String, _ t: String) {
        // m_tiBMAccels / m_tiBMSpeeds: only digits and commas (wxTextValidator)
        values[key] = key == "accels" || key == "speeds" ? t.filter { "0123456789,".contains($0) } : t
        keep()
    }
    func setCheck(_ key: String, _ on: Bool) { values[key] = on; keep() }

    /// A radio button or a pick in the pattern list; the choices that change other fields ask the core.
    func choose(_ key: String, _ i: Int) async {
        values[key] = i
        keep()
        if (kind == "pa" && (key == "extruder_type" || key == "method")) || (kind == "temp" && key == "filament_type") { await update() }
    }

    /// PA_Calibration_Dlg::on_show: the numbers start from the defaults of the chosen extruder type and method.
    func shown() async { if kind == "pa" { await update() } }

    /// A text field was left: the temperatures are checked and rounded (Temp_Calibration_Dlg's validate_text).
    func left(_ key: String) async {
        if kind == "temp", key == "start" || key == "end" { await update(changed: key) }
    }

    /// One at a time, each with the values the one before left: a late answer must not undo a newer choice.
    private func update(changed: String = "") async {
        let before = updating
        let t = Task { await before?.value; await send(changed) }
        updating = t
        await t.value
    }
    private var updating: Task<Void, Never>?

    private func send(_ changed: String) async {
        let sent = values
        var a: [String: Any] = ["kind": kind, "values": values]
        if !changed.isEmpty { a["changed"] = changed }
        guard let r = await app.run(Cmd.calibUpdate, a) else { return }
        // what the user changed while the core answered stays; its own update follows
        for (k, v) in r["values"] as? [String: Any] ?? [:] where "\(values[k] ?? "")" == "\(sent[k] ?? "")" { values[k] = v }
        if let e = r["enabled"] as? [String: Bool] { enabled.merge(e) { $1 } }
        keep()
    }
    private func keep() { if Self.keptKinds.contains(kind) { Self.kept[kind] = values } }

    /// OK: true when the dialog closes (false: the core refused a value, or the new project was canceled).
    func ok() async -> Bool {
        guard !running else { return false }
        running = true
        defer { running = false }
        guard let r = await app.run(Cmd.calibRun, ["kind": kind, "values": values], busy: true) else { return false }
        return JSON.bool(r, "closed")
    }
}

struct CalibrationSheet: View {
    @ObservedObject var m: CalibrationModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: String?

    var body: some View {
        NavigationStack {
            Form {
                ForEach(Array(m.sections.enumerated()), id: \.offset) { _, s in
                    Section(s.title) { ForEach(s.rows) { row($0) } }
                }
            }
            .navigationTitle(m.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).flowTarget("calib-cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { openWiki() } label: { Image(systemName: "questionmark.circle") }
                        .accessibilityLabel(JSON.string(m.dialog, "wiki_label", "Wiki Guide"))
                        .tip(JSON.string(m.dialog, "wiki_label", "Wiki Guide") + "\n" + m.wiki)
                        .flowFrame("calib-wiki")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(JSON.string(m.dialog, "ok", "OK")) { okTapped() }.keyboardShortcut(.defaultAction)
                        .disabled(m.running)
                        .flowTarget("calib-ok") { okTapped() }
                }
            }
        }
        .task { await m.shown() }
        .onChange(of: focus) { old, _ in if let old { Task { await m.left(old) } } }
        .interactiveDismissDisabled(m.running)
    }

    private func okTapped() {
        // the field being edited is left first, as a click on the desktop's OK takes its focus
        let editing = focus
        focus = nil
        Task {
            if let editing { await m.left(editing) }
            if await m.ok() { dismiss() }
        }
    }
    private func openWiki() { if let u = URL(string: m.wiki) { UIApplication.shared.open(u) } }

    @ViewBuilder private func row(_ r: CalibrationModel.Row) -> some View {
        let f = r.fields[0], key = JSON.string(f, "key"), label = Self.clean(JSON.string(f, "label"))
        switch JSON.string(f, "kind") {
        case "note":
            Text(JSON.string(f, "label")).font(.footnote).foregroundStyle(.secondary)
        case "check":
            Toggle(label, isOn: Binding(get: { JSON.bool(m.values, key) }, set: { m.setCheck(key, $0) }))
                .disabled(!m.isEnabled(key))
                .tip(JSON.string(f, "tooltip"))
                .flowFrame("calib-\(key)")
        case "radio" where JSON.bool(f, "menu"):
            pattern(f, key, label)
        case "radio":
            let options = f["options"] as? [String] ?? [], tips = f["option_tips"] as? [String] ?? []
            ForEach(options.indices, id: \.self) { i in
                let tip = i < tips.count ? tips[i] : ""
                Button { Task { await m.choose(key, i) } } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(options[i]).foregroundStyle(tip.isEmpty ? .primary : .secondary)
                            if !tip.isEmpty { Text(tip).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if JSON.int(m.values, key) == i { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pointer)
                .disabled(!tip.isEmpty)
                .accessibilityAddTraits(JSON.int(m.values, key) == i ? .isSelected : [])
                .flowTarget("calib-\(key)-\(i)") { Task { await m.choose(key, i) } }
            }
        default:
            LabeledContent(label) {
                HStack(spacing: 6) {
                    ForEach(r.fields.indices, id: \.self) { i in
                        if i > 0 { Text("/").foregroundStyle(.secondary) }
                        field(r.fields[i])
                    }
                    let unit = JSON.string(f, "unit")
                    if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
                }
            }
            .tip(JSON.string(f, "tooltip"))
        }
    }

    private func field(_ f: [String: Any]) -> some View {
        let key = JSON.string(f, "key"), list = key == "accels" || key == "speeds"
        return TextField("", text: Binding(get: { m.text(key) }, set: { m.setText(key, $0) }))
            .keyboardType(list ? .numbersAndPunctuation : .decimalPad)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: list ? 240 : 90)
            .focused($focus, equals: key)
            .disabled(!m.isEnabled(key))
            .foregroundStyle(m.isEnabled(key) ? .primary : .secondary)
            .accessibilityLabel(Self.clean(JSON.string(f, "label")))
            .flowFrame("calib-\(key)")
    }

    /// The flow ratio test's Top Surface Pattern: a list with the patterns' pictures.
    private func pattern(_ f: [String: Any], _ key: String, _ label: String) -> some View {
        let options = f["options"] as? [String] ?? [], icons = f["icons"] as? [String] ?? [], sel = JSON.int(m.values, key)
        return LabeledContent(label) {
            Menu {
                ForEach(options.indices, id: \.self) { i in
                    Button { Task { await m.choose(key, i) } } label: {
                        if i < icons.count { Label { Text(options[i]) } icon: { Image(icons[i]) } } else { Text(options[i]) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if sel < icons.count { OrcaIcon(icons[sel], size: 22) }
                    Text(sel < options.count ? options[sel] : "")
                    Image(systemName: "chevron.up.chevron.down").font(.footnote)
                }
            }
            .flowTarget("calib-\(key)") { Task { await m.choose(key, options.count - 1 - sel) } }
        }
    }

    /// "Start temp: " as a form label.
    static func clean(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasSuffix(":") { t.removeLast() }
        return t
    }
}
