import SwiftUI

// MARK: T17: Dependencies (2.5.1 Tab::compatible_widget_create / compatible_widget_reload)
//
// The filament Dependencies page's compatible_printers / compatible_prints lines: an "All" checkbox (ticked when the
// list is empty) and a "Set …" button (enabled when unticked) that opens 2.5.1's MultiChoiceDialog over every
// non-default printer / process preset. The *_condition field is editable only while "All" is ticked.

extension SettingsStore {
    /// 2.5.1 toggle_compatible_condition's reason.
    static let compatibleConditionReason = "Select \"All\" to edit the compatibility condition instead of using an explicit profile list."

    /// The list key whose "All" box governs a condition key, if any.
    static func compatibleList(ofCondition key: String) -> String? {
        key == "compatible_printers_condition" || key == "compatible_prints_condition" ? String(key.dropLast("_condition".count)) : nil
    }

    func compatibleNames(_ kind: Kind, _ key: String) -> [String] {
        switch states[kind]?.values[key] {
        case let a as [Any]: return a.map { "\($0)" }.filter { !$0.isEmpty }
        case let s as String: return s.isEmpty ? [] : [s]
        default: return []
        }
    }

    /// The "All" box: ticked while the list is empty, unless the user unticked it and has not picked yet.
    func compatibleAll(_ kind: Kind, _ key: String) -> Bool {
        compatibleNames(kind, key).isEmpty && !compatibleUnticked.contains("\(kind.rawValue).\(key)")
    }

    /// on_toggle: ticking clears the list (load_key_value(key_list, {})); unticking only enables "Set …".
    func setCompatibleAll(_ kind: Kind, _ key: String, _ on: Bool) async {
        let id = "\(kind.rawValue).\(key)"
        if on {
            compatibleUnticked.remove(id)
            if !compatibleNames(kind, key).isEmpty { await set(kind, Field(key: key, index: nil), [String]()) }
        } else {
            compatibleUnticked.insert(id)
        }
    }

    /// The dialog's OK: every preset picked is the same as none (2.5.1 leaves the list empty); an empty list ticks "All".
    func setCompatible(_ kind: Kind, _ key: String, picked: [String], of all: [String]) async {
        let value = picked.count == all.count ? [] : picked
        compatibleUnticked.remove("\(kind.rawValue).\(key)")
        if value != compatibleNames(kind, key) { await set(kind, Field(key: key, index: nil), value) }
    }
}

/// 2.5.1 MultiChoiceDialog + CheckList: message, filter ("Type to filter..."), All / None, the menu, OK / Cancel.
@MainActor final class CompatiblePicker: ObservableObject, Identifiable {
    static weak var current: CompatiblePicker?
    let id = UUID()
    let key: String, title: String, message: String, choices: [String]
    @Published var checked: Set<String>
    @Published var filter = ""

    init(key: String, choices: [String], checked: [String]) {
        self.key = key
        let printers = key == "compatible_printers"
        title = printers ? "Compatible printers" : "Compatible process profiles"
        message = printers ? "Select printers" : "Select profiles"
        self.choices = choices
        self.checked = Set(checked.filter { choices.contains($0) })
    }

    var visible: [String] {
        let f = filter.lowercased()
        if f == "::sel" { return choices.filter { checked.contains($0) } }
        if f == "::unsel" { return choices.filter { !checked.contains($0) } }
        return f.isEmpty ? choices : choices.filter { $0.lowercased().contains(f) }
    }
    var filtering: Bool { !filter.isEmpty }
    /// CheckList::m_info when nothing is shown.
    var info: String? {
        guard visible.isEmpty else { return nil }
        switch filter.lowercased() {
        case "::sel": return "No selected items..."
        case "::unsel": return "All items selected..."
        default: return "No matching items..."
        }
    }
    func selectAll(_ on: Bool) { checked = on ? Set(choices) : [] }
    func selectVisible(_ on: Bool) {
        let v = visible
        if (!on && filter == "::unsel") || (on && filter == "::sel") { filter = "" }
        if on { checked.formUnion(v) } else { checked.subtract(v) }
    }
    func toggle(_ name: String) { if checked.contains(name) { checked.remove(name) } else { checked.insert(name) } }
    /// GetSelections: in list order.
    var picked: [String] { choices.filter { checked.contains($0) } }
}

struct CompatibleRow: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var store: SettingsStore
    @EnvironmentObject var density: DensityModel
    let kind: SettingsStore.Kind
    let key: String
    @State private var picker: CompatiblePicker?
    /// For the flow: the rows drawn, by key, with their "All" state.
    static var drawn: [String: Bool] = [:]

    /// The "All" box toggles from the store's state at the tap, not the one captured at the last draw.
    private func toggleAll() { let on = !store.compatibleAll(kind, key); Task { await store.setCompatibleAll(kind, key, on) } }

    var body: some View {
        let d = density.current, all = store.compatibleAll(kind, key)
        let dirty = store.isDirty(kind, SettingsStore.Field(key: key, index: nil))
        HStack(spacing: 8) {
            Text(store.option(key)?.label ?? key)
                .font(.system(size: d.font)).foregroundStyle(dirty ? Color.orange : Color.primary)
            Spacer()
            Button { toggleAll() } label: {
                HStack(spacing: 4) {
                    Image(systemName: all ? "checkmark.square.fill" : "square")
                        .foregroundStyle(all ? Theme.accent : Color.secondary)
                    Text("All")
                }
                .font(.system(size: d.font)).frame(minHeight: d.row).contentShape(Rectangle())
            }
            .buttonStyle(.pointer)
            .flowTarget("compat-all-\(key)") { toggleAll() }
            .accessibilityValue(all ? "on" : "off")
            Button("Set \u{2026}") { Task { await open() } }
                .font(.system(size: d.font)).buttonStyle(.bordered).disabled(all)
                .flowTarget("compat-set-\(key)") { if !store.compatibleAll(kind, key) { Task { await open() } } }
        }
        .frame(minHeight: d.row)
        .onAppear { Self.drawn[key] = all }
        .onChange(of: all) { _, v in Self.drawn[key] = v }
        .sheet(item: $picker) { p in CompatibleSheet(model: p) { ok in
            let picked = p.picked, all = p.choices
            picker = nil
            if ok { Task { await store.setCompatible(kind, key, picked: picked, of: all) } }
        } }
    }

    /// The button's handler: every non-default preset of the depending collection (printers of the same technology).
    func open() async {
        let type = key == "compatible_printers" ? "printer" : "print"
        let r = (try? await app.engine.call(Cmd.presetsList, ["type": type, "all": true])) ?? [:]
        let names = JSON.array(r, "result").filter { ($0["default"] as? Bool) != true }.map { JSON.string($0, "name") }
        picker = CompatiblePicker(key: key, choices: names, checked: store.compatibleNames(kind, key))
    }
}

struct CompatibleSheet: View {
    @ObservedObject var model: CompatiblePicker
    let done: (Bool) -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.message).font(.subheadline)
                HStack {
                    TextField("Type to filter...", text: $model.filter).textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !model.filtering {
                        Button("All") { model.selectAll(true) }
                        Button("None") { model.selectAll(false) }
                    }
                    Menu {
                        Button("Select All") { model.selectAll(true) }.disabled(model.filtering)
                        Button("Deselect All") { model.selectAll(false) }.disabled(model.filtering)
                        Divider()
                        Button("Select visible") { model.selectVisible(true) }.disabled(model.visible.isEmpty || !model.filtering)
                        Button("Deselect visible") { model.selectVisible(false) }.disabled(model.visible.isEmpty || !model.filtering)
                        Divider()
                        Button("Filter selected") { model.filter = "::sel" }
                        Button("Filter nonSelected") { model.filter = "::unsel" }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
                if let info = model.info {
                    Text(info).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
                }
                List(model.visible, id: \.self) { name in
                    Button { model.toggle(name) } label: {
                        HStack {
                            Image(systemName: model.checked.contains(name) ? "checkmark.square.fill" : "square")
                            Text(name).foregroundStyle(Color.primary)
                        }
                    }
                }
                .listStyle(.plain)
            }
            .padding()
            .navigationTitle(model.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(false) }.keyboardShortcut(.cancelAction).flowTarget("compat-cancel") { done(false) } }
                ToolbarItem(placement: .confirmationAction) { Button("OK") { done(true) }.keyboardShortcut(.defaultAction).flowTarget("compat-ok") { done(true) } }
            }
        }
        .accessibilityIdentifier("compatibleSheet")
        .onAppear { CompatiblePicker.current = model }
        .onDisappear { if CompatiblePicker.current === model { CompatiblePicker.current = nil } }
    }
}
