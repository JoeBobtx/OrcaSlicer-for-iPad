import SwiftUI

/// T19: "Create Filament" (2.5.1 CreateFilamentPresetDialog, opened by Plater::priv::on_create_filament: the filament
/// set's custom tab). The core runs the dialog (`filament_create.*`, upstream logic); this sheet draws its state:
/// Basic Information (Vendor *, "Can't find vendor I want" with the custom vendor field, Type *, Serial *), then the
/// presets part (the two creation modes, the base preset combo when shown, the printer rows with a tick box each and, in
/// the copy mode, a preset combo per row). Every change is `filament_create.set` and the reply redraws the sheet.
/// Create = `filament_create.create`: the dialog's Info messages and the "Filament Created Successfully" box arrive as
/// core questions over this sheet; `ok` closes it and refreshes the presets. Cancel or the close box = `filament_create.close`.
@MainActor
final class CreateFilamentModel: ObservableObject {
    @Published var state: [String: Any] = [:]
    @Published var vendorText = ""
    @Published var serialText = ""
    @Published var busy = false
    /// The last Create's reply (the flow reads `ok`, `name`, `created`).
    @Published var lastCreate: [String: Any]?
    var closed = false
    /// The core calls in order (a text change and Create must not overtake each other).
    private var chain: Task<Void, Never>?

    var strings: [String: Any] { JSON.dict(state, "strings") }
    func s(_ k: String, _ fallback: String) -> String { JSON.string(strings, k, fallback) }
    var vendors: [String] { (state["vendors"] as? [String]) ?? [] }
    var types: [String] { (state["types"] as? [String]) ?? [] }
    var presets: [String] { (state["presets"] as? [String]) ?? [] }
    var modes: [String] { (state["modes"] as? [String]) ?? [] }
    var printers: [[String: Any]] { JSON.array(state, "printers") }
    var mode: Int { JSON.int(state, "mode") }
    var customVendor: Bool { JSON.bool(state, "custom_vendor") }
    var disallowed: String { JSON.string(state, "disallowed") }
    var maxLength: Int { JSON.int(state, "max_length", 50) }

    /// A field's text as the dialog's validator lets it in: no disallowed character, at most max_length characters.
    func filtered(_ t: String) -> String {
        let bad = Set(disallowed)
        return String(t.filter { !bad.contains($0) }.prefix(maxLength))
    }

    /// `filament_create.set` with `args`, after any call still running; the reply is the new state.
    func set(_ app: AppModel, _ args: [String: Any]) {
        let prev = chain
        chain = Task { @MainActor in
            await prev?.value
            if let r = await app.run("filament_create.set", args), r["strings"] != nil { self.state = r }
        }
    }

    /// Waits for every queued `set`.
    func settle() async { await chain?.value }

    func setVendorName(_ app: AppModel, _ t: String) {
        let f = filtered(t)
        if vendorText != f { vendorText = f }
        set(app, ["custom_vendor_name": f])
    }

    func setSerial(_ app: AppModel, _ t: String) {
        let f = filtered(t)
        if serialText != f { serialText = f }
        set(app, ["serial": f])
    }

    func load(_ r: [String: Any]?) {
        guard let r, r["strings"] != nil else { return }
        state = r
        vendorText = JSON.string(r, "custom_vendor_name")
        serialText = JSON.string(r, "serial")
    }
}

struct CreateFilamentView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m = CreateFilamentModel()
    /// The open sheet's model, for the scripted flow.
    @MainActor static weak var open: CreateFilamentModel?

    var body: some View {
        let d = density.current
        NavigationStack {
            Form {
                if m.state.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    basicSection(d)
                    presetsSection(d)
                }
            }
            .navigationTitle(JSON.string(m.state, "title", "Create Filament"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { close() }.keyboardShortcut(.cancelAction).flowTarget("cfil-cancel") { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { Task { await create() } }.keyboardShortcut(.defaultAction)
                        .disabled(m.state.isEmpty || m.busy)
                        .flowTarget("cfil-create") { Task { await create() } }
                }
            }
        }
        .accessibilityIdentifier("createFilament")
        .task {
            if m.state.isEmpty { m.load(await app.run("filament_create.open")) }
        }
        .onAppear { Self.open = m }
        .onDisappear {
            if Self.open === m { Self.open = nil }
            // The swipe or any other way out still ends the core's dialog.
            if !m.closed { m.closed = true; Task { _ = await app.run("filament_create.close") } }
        }
    }

    /// 2.5.1 puts a red " *" after each required label.
    private func required(_ label: String, _ d: Density) -> some View {
        (Text(label) + Text(" *").foregroundColor(.red)).font(.system(size: d.font))
    }

    /// A combo: the label (the dialog's "Select …" until chosen) and its items.
    private func combo(_ value: String, _ items: [String], id: String, _ d: Density, _ pick: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(items, id: \.self) { item in Button(item) { pick(item) } }
        } label: {
            HStack {
                Text(value).font(.system(size: d.font)).foregroundStyle(items.contains(value) ? Color.primary : Color.secondary).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier(id)
    }

    private func basicSection(_ d: Density) -> some View {
        Section(m.s("basic", "Basic Information")) {
            LabeledContent {
                if m.customVendor {
                    TextField(m.s("custom_vendor_hint", "Input Custom Vendor"), text: Binding(get: { m.vendorText }, set: { m.setVendorName(app, $0) }))
                        .multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("cfil-vendor-field")
                } else {
                    combo(JSON.string(m.state, "vendor"), m.vendors, id: "cfil-vendor", d) { m.set(app, ["vendor": $0]) }
                }
            } label: { required(m.s("vendor", "Vendor"), d) }
            Toggle(m.s("custom_vendor", "Can't find vendor I want"), isOn: Binding(get: { m.customVendor }, set: { m.set(app, ["custom_vendor": $0]) }))
                .font(.system(size: d.font))
                .flowTarget("cfil-custom-vendor") { m.set(app, ["custom_vendor": !m.customVendor]) }
            LabeledContent {
                combo(JSON.string(m.state, "type"), m.types, id: "cfil-type", d) { m.set(app, ["type": $0]) }
            } label: { required(m.s("type", "Type"), d) }
            LabeledContent {
                TextField(m.s("serial_hint", "e.g. Basic, Matte, Silk, Marble"), text: Binding(get: { m.serialText }, set: { m.setSerial(app, $0) }))
                    .multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .accessibilityIdentifier("cfil-serial")
            } label: { required(m.s("serial", "Serial"), d) }
        }
    }

    private func presetsSection(_ d: Density) -> some View {
        Section(m.s("presets", "Filament Preset")) {
            ForEach(Array(m.modes.enumerated()), id: \.offset) { i, label in
                let pick = { m.set(app, ["mode": i]) }
                Button(action: pick) {
                    Label(label, systemImage: m.mode == i ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: d.font)).foregroundStyle(Color.primary)
                }
                .flowTarget("cfil-mode-\(i)", pick)
            }
            if JSON.bool(m.state, "presets_shown") {
                LabeledContent {
                    combo(JSON.string(m.state, "preset"), m.presets, id: "cfil-preset", d) { m.set(app, ["preset": $0]) }
                } label: { Text(m.s("preset", "Filament Preset")).font(.system(size: d.font)) }
            }
            let text = JSON.string(m.state, "preset_text")
            if !text.isEmpty { Text(text).font(.system(size: d.smallFont)).foregroundStyle(.secondary) }
            ForEach(Array(m.printers.enumerated()), id: \.offset) { i, row in printerRow(i, row, d) }
        }
    }

    /// A printer row: the tick box and the printer; in the copy mode also the row's preset combo (a pick ticks it).
    private func printerRow(_ i: Int, _ row: [String: Any], _ d: Density) -> some View {
        let on = JSON.bool(row, "checked")
        let toggle = { m.set(app, ["printers": [["index": i, "checked": !on]]]) }
        return HStack(spacing: 10) {
            Button(action: toggle) {
                HStack(spacing: 10) {
                    Image(systemName: on ? "checkmark.square.fill" : "square")
                        .foregroundStyle(on ? Theme.accent : Color.secondary).font(.system(size: d.font + 3))
                    Text(JSON.string(row, "printer")).font(.system(size: d.font)).foregroundStyle(Color.primary).lineLimit(2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pointer)
            .flowTarget("cfil-printer-\(i)", toggle)
            Spacer()
            if let presets = row["presets"] as? [String] {
                combo(JSON.string(row, "preset"), presets, id: "cfil-printer-preset-\(i)", d) { m.set(app, ["printers": [["index": i, "preset": $0]]]) }
            }
        }
    }

    private func close() {
        m.closed = true
        Task { _ = await app.run("filament_create.close") }
        dismiss()
    }

    /// Create: the dialog's checks and messages run in the core (questions over this sheet); `ok` closes the sheet.
    func create() async {
        guard !m.busy else { return }
        m.busy = true
        defer { m.busy = false }
        await m.settle()
        m.lastCreate = nil
        let r = await app.run("filament_create.create")
        m.lastCreate = r ?? ["ok": false]
        guard JSON.bool(r, "ok") else { return }
        m.closed = true   // the core closed its dialog
        await app.refreshPresets()
        dismiss()
    }
}

extension MainViewController {
    /// A sheet of the filament set (Create / Edit Filament): 2.5.1 closes the guide first, so the set's sheet goes, then
    /// this one comes up once nothing is presented any more (or the set's dismissal finished).
    func presentAfterFilamentSet<V: View>(_ v: V, id: String) {
        win.filamentSet = false
        Task { @MainActor in
            for _ in 0..<30 where presentedViewController != nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let h = hosting(v)
            h.view.backgroundColor = .systemBackground
            h.modalPresentationStyle = .formSheet
            h.isModalInPresentation = true   // Cancel / OK end the core's dialog
            h.view.accessibilityIdentifier = id
            presentWhenFree(h)
        }
    }
}

extension WindowActions {
    /// The custom tab's "Create Filament" (Plater::priv::on_create_filament).
    func openCreateFilament() { vc?.presentAfterFilamentSet(CreateFilamentView(), id: "createFilamentSheet") }
    /// A custom filament's row (the guide's modify_custom_filament -> EVT_MODIFY_FILAMENT): its Edit Filament dialog.
    func openEditFilament(_ id: String) { vc?.presentAfterFilamentSet(EditFilamentView(filamentID: id), id: "editFilamentSheet") }
}
