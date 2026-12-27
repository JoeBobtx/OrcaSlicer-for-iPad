import SwiftUI

/// T19: "Edit Filament" (2.5.1 EditFilamentPresetDialog, opened from the filament set's custom list with the filament's
/// id). The core runs the dialog (`filament_edit.*`); this sheet draws its state: Basic Information (Vendor, Type, Serial,
/// read only), then the presets, a printer per row with its presets of this filament, each with Edit Preset / Delete
/// Preset or "[Delete Required]", the note, "+ Add Preset" (CreatePresetForPrinterDialog, a sub-sheet), and the Delete /
/// OK buttons. The dialog's questions (Delete preset, Delete filament) arrive as core questions over this sheet.
@MainActor
final class EditFilamentModel: ObservableObject {
    @Published var state: [String: Any] = [:]
    /// The "+ Add Preset" sub-dialog's state while it is open.
    @Published var add: [String: Any]?
    @Published var busy = false
    var closed = false

    var strings: [String: Any] { JSON.dict(state, "strings") }
    func s(_ k: String, _ fallback: String) -> String { JSON.string(strings, k, fallback) }
    var buttons: [String: Any] { JSON.dict(state, "buttons") }
    var printers: [[String: Any]] { JSON.array(state, "printers") }
    /// Every preset name in the list (the flow checks a delete with it).
    var presetNames: [String] { printers.flatMap { JSON.array($0, "presets").map { JSON.string($0, "name") } } }

    func apply(_ r: [String: Any]?) {
        guard let r else { return }
        if r["strings"] != nil, r["filament_id"] != nil { state = r }
        else if let st = r["state"] as? [String: Any], st["strings"] != nil { state = st }
    }
}

struct EditFilamentView: View {
    let filamentID: String
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var actions: WindowActions
    @EnvironmentObject var density: DensityModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m = EditFilamentModel()
    /// The open sheet's model, for the scripted flow.
    @MainActor static weak var open: EditFilamentModel?

    var body: some View {
        let d = density.current
        NavigationStack {
            Form {
                if m.state.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Section(m.s("basic", "Basic Information")) {
                        info(m.s("vendor", "Vendor"), JSON.string(m.state, "vendor"), d)
                        info(m.s("type", "Type"), JSON.string(m.state, "type"), d)
                        info(m.s("serial", "Serial"), JSON.string(m.state, "serial"), d)
                    }
                    Section(m.s("presets", "Filament presets under this filament")) {
                        ForEach(Array(m.printers.enumerated()), id: \.offset) { _, row in printerRows(row, d) }
                        if JSON.bool(m.state, "note_shown") {
                            Text(m.s("note", "")).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                        }
                        Button(m.s("add", "+ Add Preset")) { Task { await openAdd() } }
                            .font(.system(size: d.font))
                            .flowTarget("efil-add") { Task { await openAdd() } }
                    }
                    Section {
                        Button(role: .destructive) { Task { await deleteFilament() } } label: {
                            Text(JSON.string(m.buttons, "delete", "Delete")).frame(maxWidth: .infinity)
                        }
                        .disabled(m.busy)
                        .flowTarget("efil-delete") { Task { await deleteFilament() } }
                    }
                }
            }
            .navigationTitle(JSON.string(m.state, "title", "Edit Filament"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(JSON.string(m.buttons, "ok", "OK")) { close() }.keyboardShortcut(.cancelAction).flowTarget("efil-ok") { close() }
                }
            }
            .sheet(isPresented: Binding(get: { m.add != nil }, set: { if !$0 { closeAdd() } })) {
                AddFilamentPresetView(m: m).environmentObject(app).environmentObject(density)
            }
        }
        .accessibilityIdentifier("editFilament")
        .task {
            if m.state.isEmpty { m.apply(await app.run("filament_edit.open", ["filament_id": filamentID])) }
        }
        .onAppear { Self.open = m }
        .onDisappear {
            if Self.open === m { Self.open = nil }
            if !m.closed { m.closed = true; Task { _ = await app.run("filament_edit.close"); await app.refreshPresets() } }
        }
    }

    private func info(_ label: String, _ value: String, _ d: Density) -> some View {
        LabeledContent {
            Text(value).font(.system(size: d.font)).foregroundStyle(.secondary).lineLimit(2)
        } label: { Text(label).font(.system(size: d.font)) }
    }

    /// A printer's rows: its name, then each preset with Edit Preset / Delete Preset (or "[Delete Required]").
    @ViewBuilder private func printerRows(_ row: [String: Any], _ d: Density) -> some View {
        let printer = JSON.string(row, "printer")
        Text(printer).font(.system(size: d.font, weight: .semibold))
        ForEach(Array(JSON.array(row, "presets").enumerated()), id: \.offset) { i, p in
            HStack(spacing: 12) {
                Text(JSON.string(p, "name")).font(.system(size: d.smallFont)).lineLimit(2)
                Spacer()
                if JSON.bool(p, "delete_required") {
                    let url = URL(string: JSON.string(m.state, "delete_required_url"))
                    Button(m.s("delete_required", "[Delete Required]")) { if let url { UIApplication.shared.open(url) } }
                        .font(.system(size: d.smallFont)).buttonStyle(.borderless)
                } else {
                    Button(m.s("edit", "Edit Preset")) { Task { await editPreset(printer, i) } }
                        .font(.system(size: d.smallFont)).buttonStyle(.borderless)
                        .flowTarget("efil-edit-\(printer)-\(i)") { Task { await editPreset(printer, i) } }
                    Button(m.s("delete", "Delete Preset"), role: .destructive) { Task { await deletePreset(printer, i) } }
                        .font(.system(size: d.smallFont)).buttonStyle(.borderless)
                        .flowTarget("efil-del-\(printer)-\(i)") { Task { await deletePreset(printer, i) } }
                }
            }
        }
    }

    private func close() {
        m.closed = true
        Task { _ = await app.run("filament_edit.close"); await app.refreshPresets() }
        dismiss()
    }

    /// Delete Preset: the core asks Yes/No (or refuses a base preset others inherit); the reply redraws the list.
    func deletePreset(_ printer: String, _ index: Int) async {
        guard !m.busy else { return }
        m.busy = true
        defer { m.busy = false }
        m.apply(await app.run("filament_edit.delete_preset", ["printer": printer, "index": index]))
    }

    /// Edit Preset: the dialog ends with the preset selected; the filament settings open, and when they close this
    /// dialog comes back for the same filament (2.5.1's ParamsDialog with m_editing_filament_id).
    func editPreset(_ printer: String, _ index: Int) async {
        guard !m.busy else { return }
        m.busy = true
        defer { m.busy = false }
        let r = await app.run("filament_edit.edit_preset", ["printer": printer, "index": index])
        guard JSON.bool(r, "ok") else { m.apply(r); return }
        m.closed = true
        let again = JSON.string(r, "editing_filament_id")
        let actions = actions
        dismiss()
        Task { @MainActor in
            await app.refreshPresets()
            actions.vc?.showSettingsWhenFree(.filament) {
                if !again.isEmpty { actions.openEditFilament(again) }
            }
        }
    }

    /// The Delete button: asks Yes/Cancel; Yes deletes every preset of this filament and ends the dialog.
    func deleteFilament() async {
        guard !m.busy else { return }
        m.busy = true
        defer { m.busy = false }
        let r = await app.run("filament_edit.delete_filament")
        guard JSON.bool(r, "ok") else { m.apply(r); return }
        m.closed = true
        await app.refreshPresets()
        dismiss()
    }

    func openAdd() async {
        if let r = await app.run("filament_edit.add_preset.open"), r["strings"] != nil { m.add = r }
    }

    private func closeAdd() {
        guard m.add != nil else { return }
        m.add = nil
        Task { m.apply(await app.run("filament_edit.add_preset.close")) }
    }
}

/// "+ Add Preset" (2.5.1 CreatePresetForPrinterDialog): pick a printer, then the filament preset to copy; OK clones
/// "<filament> @<printer>" (`filament_edit.add_preset.ok`), its messages arrive as core questions.
struct AddFilamentPresetView: View {
    @ObservedObject var m: EditFilamentModel
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel

    var body: some View {
        let d = density.current
        let a = m.add ?? [:]
        let st = JSON.dict(a, "strings"), bt = JSON.dict(a, "buttons")
        NavigationStack {
            Form {
                Section(JSON.string(st, "heading", "Add preset for new printer")) {
                    pickRow(JSON.string(st, "printer", "Printer"), JSON.string(a, "printer"), (a["printers"] as? [String]) ?? [], id: "efil-add-printer", d) { set(["printer": $0]) }
                    pickRow(JSON.string(st, "filament", "Copy preset from filament"), JSON.string(a, "filament"), (a["filaments"] as? [String]) ?? [], id: "efil-add-filament", d) { set(["filament": $0]) }
                }
            }
            .navigationTitle(JSON.string(a, "title", "Add Preset"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(JSON.string(bt, "cancel", "Cancel")) { cancel() }.keyboardShortcut(.cancelAction).flowTarget("efil-add-cancel") { cancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(JSON.string(bt, "ok", "OK")) { Task { await ok() } }.keyboardShortcut(.defaultAction).flowTarget("efil-add-ok") { Task { await ok() } }
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private func pickRow(_ label: String, _ value: String, _ items: [String], id: String, _ d: Density, _ pick: @escaping (String) -> Void) -> some View {
        LabeledContent {
            Menu {
                ForEach(items, id: \.self) { item in Button(item) { pick(item) } }
            } label: {
                HStack {
                    Text(value.isEmpty ? "—" : value).font(.system(size: d.font)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier(id)
        } label: { Text(label).font(.system(size: d.font)) }
    }

    func set(_ args: [String: Any]) {
        Task { if let r = await app.run("filament_edit.add_preset.set", args), r["strings"] != nil { m.add = r } }
    }

    private func cancel() {
        m.add = nil
        Task { m.apply(await app.run("filament_edit.add_preset.close")) }
    }

    func ok() async {
        let r = await app.run("filament_edit.add_preset.ok")
        if JSON.bool(r, "ok") { m.apply(r); m.add = nil }
        else if let add = r?["add"] as? [String: Any] { m.add = add }
    }
}

extension MainViewController {
    /// The filament settings once nothing is closing, calling `closed` when they go away (Edit Filament's Edit Preset).
    func showSettingsWhenFree(_ kind: SettingsStore.Kind, closed: @escaping () -> Void) {
        Task { @MainActor in
            for _ in 0..<30 where presentedViewController != nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let h = hosting(SettingsEditorView(kind: kind, initialPage: nil).onDisappear(perform: closed))
            h.view.backgroundColor = .systemBackground
            h.modalPresentationStyle = .formSheet
            h.view.accessibilityIdentifier = "settingsSheet"
            presentWhenFree(h)
        }
    }
}
