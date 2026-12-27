import SwiftUI

/// T19: "Set filaments to use" (the sidebar's filament gear). 2.5.1 opens the setup guide's filament page (GuideFrame
/// BBL_FILAMENT_ONLY, resources/web/guide/23 + 22/common.js SortUI); the core gives the page as data
/// (`filaments.set.list`) and this sheet draws it: printer / type / vendor filters (each a re-call), the system filaments
/// with a tick box each and the page's "checked / all [shown]" counter, the custom filaments tab, then Confirm =
/// `filaments.set.save {names}` with every ticked entry's presets. Nothing ticked: the core's notice asks whether to use
/// the default filaments, and Yes ticks the `default` entries.
struct FilamentSetView: View {
    struct Entry: Identifiable {
        let id: String
        let name: String
        let vendor: String
        let type: String
        let presets: [String]
        let isDefault: Bool
        var shown: Bool
    }

    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @EnvironmentObject var actions: WindowActions
    @Environment(\.dismiss) private var dismiss

    @StateObject private var m = FilamentSetModel()
    /// The open sheet's model, for the scripted flow (its entries and ticks).
    @MainActor static weak var open: FilamentSetModel?

    var body: some View {
        let d = density.current
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $m.customTab) {
                    Text(JSON.string(m.strings, "system", "System Filaments")).tag(false)
                    Text(JSON.string(m.strings, "custom", "Custom Filaments")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 16).padding(.vertical, 8)
                .accessibilityIdentifier("fset-tabs")
                if m.customTab { customList(d) } else { systemList(d) }
            }
            .navigationTitle(JSON.string(m.strings, "title", "Filament Selection"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).flowTarget("fset-cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Confirm") { Task { await save() } }.keyboardShortcut(.defaultAction)
                        .disabled(!m.loaded || m.saving)
                        .flowTarget("fset-confirm") { Task { await save() } }
                }
            }
            .alert(JSON.string(m.notice, "title", "Error"), isPresented: Binding(get: { m.notice != nil }, set: { if !$0 { m.notice = nil } })) {
                Button("Yes") { m.ticked = Set(m.entries.filter(\.isDefault).map(\.id)); m.notice = nil }
                Button("No", role: .cancel) { m.notice = nil }
            } message: {
                Text(JSON.string(m.notice, "text") + "\n" + JSON.string(m.notice, "question"))
            }
        }
        .accessibilityIdentifier("filamentSet")
        .task { await load() }
        .onAppear { Self.open = m }
        .onDisappear { if Self.open === m { Self.open = nil } }
    }

    // MARK: System filaments

    private var counter: String {
        let shown = m.entries.filter(\.shown).count
        let checked = m.entries.filter { m.ticked.contains($0.id) }.count
        return "\(checked) / \(m.entries.count)" + (shown < m.entries.count ? " [\(shown)]" : "")
    }

    private func systemList(_ d: Density) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                filterRow("Printer", m.machines, off: $m.offMachines, id: "machine", d)
                filterRow("Type", m.types, off: $m.offTypes, id: "type", d)
                filterRow("Vendor", m.vendors, off: $m.offVendors, id: "vendor", d)
                HStack {
                    Text(counter).font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary)
                        .flowTarget("fset-counter")
                    Spacer()
                    if !m.note.isEmpty { Text(m.note).font(.system(size: d.smallFont)).foregroundStyle(.orange) }
                }
                Divider()
                if !m.loaded { ProgressView().frame(maxWidth: .infinity) }
                // Every row is built (not lazy): there are a few hundred at most, and each keeps its probe for the flow.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(m.entries.filter(\.shown)) { e in entryRow(e, d) }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
    }

    private func filterRow(_ title: String, _ items: [String], off: Binding<Set<String>>, id: String, _ d: Density) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(items, id: \.self) { item in
                        let on = !off.wrappedValue.contains(item)
                        let toggle = {
                            if on { off.wrappedValue.insert(item) } else { off.wrappedValue.remove(item) }
                            Task { await load() }
                        }
                        Button(action: toggle) {
                            Label(item, systemImage: on ? "checkmark.square.fill" : "square")
                                .font(.system(size: d.smallFont))
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(Capsule().stroke(Color(uiColor: .separator)))
                        }
                        .buttonStyle(.pointer)
                        .foregroundStyle(on ? Theme.accent : Color.secondary)
                        .flowTarget("fset-\(id)-\(item)", toggle)
                    }
                }
            }
        }
    }

    private func entryRow(_ e: Entry, _ d: Density) -> some View {
        let on = m.ticked.contains(e.id)
        let toggle = { if on { m.ticked.remove(e.id) } else { m.ticked.insert(e.id) } }
        return Button(action: toggle) {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? Theme.accent : Color.secondary).font(.system(size: d.font + 3))
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.name).font(.system(size: d.font))
                    Text("\(e.vendor) · \(e.type)").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .flowTarget("fset-entry-\(e.id)", toggle)
    }

    // MARK: Custom filaments

    private func customList(_ d: Density) -> some View {
        List {
            Section {
                if m.custom.isEmpty { Text("No custom filaments.").foregroundStyle(.secondary) }
                // 2.5.1's guide: a custom filament opens its Edit Filament dialog (modify_custom_filament).
                ForEach(m.custom) { c in
                    let edit = { actions.openEditFilament(c.id) }
                    Button(action: edit) {
                        HStack {
                            Text(c.name).font(.system(size: d.font)).foregroundStyle(Color.primary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .flowTarget("fset-custom-\(c.id)", edit)
                }
            }
            Section {
                // 2.5.1's "Create Filament" (the guide's create_custom_filament -> Plater::priv::on_create_filament).
                let create = { actions.openCreateFilament() }
                Button(action: create) {
                    Label(JSON.string(m.strings, "create", "Create Filament"), systemImage: "plus.circle").font(.system(size: d.font))
                }
                .flowTarget("fset-create", create)
            }
        }
    }

    // MARK: Core

    private func load() async {
        var a: [String: Any] = [:]
        if !m.offMachines.isEmpty { a["machines"] = m.machines.filter { !m.offMachines.contains($0) } }
        if !m.offTypes.isEmpty { a["types"] = m.types.filter { !m.offTypes.contains($0) } }
        if !m.offVendors.isEmpty { a["vendors"] = m.vendors.filter { !m.offVendors.contains($0) } }
        guard let r = await app.run(Cmd.filamentsSetList, a) else { return }
        func names(_ k: String, _ field: String) -> [String] {
            (r[k] as? [Any] ?? []).map { ($0 as? [String: Any]).map { JSON.string($0, field) } ?? "\($0)" }
        }
        m.machines = names("machines", "model")
        m.types = names("types", "name")
        m.vendors = names("vendors", "name")
        m.custom = JSON.array(r, "custom").map { CustomFilament(id: JSON.string($0, "id", JSON.string($0, "name")), name: JSON.string($0, "name")) }
        m.strings = JSON.dict(r, "strings")
        let list = JSON.array(r, "filaments").map {
            Entry(id: "\(JSON.string($0, "vendor"))|\(JSON.string($0, "type"))|\(JSON.string($0, "name"))",
                  name: JSON.string($0, "name"), vendor: JSON.string($0, "vendor"), type: JSON.string($0, "type"),
                  presets: ($0["presets"] as? [String]) ?? [], isDefault: JSON.bool($0, "default"), shown: JSON.bool($0, "shown", true))
        }
        // The first list brings the ticks (the app config's filaments, or the defaults); a filter re-call keeps the user's.
        if !m.loaded { m.ticked = Set(JSON.array(r, "filaments").filter { JSON.bool($0, "selected") }.map {
            "\(JSON.string($0, "vendor"))|\(JSON.string($0, "type"))|\(JSON.string($0, "name"))" }) }
        m.entries = list
        m.loaded = true
    }

    /// Confirm: every ticked entry's presets (ResponseFilamentResult), then the wizard's Finish in the core. A dirty preset
    /// makes the core ask `unsaved_presets` first; its Cancel keeps the sheet open.
    fileprivate func save() async {
        m.saving = true
        defer { m.saving = false }
        let names = m.entries.filter { m.ticked.contains($0.id) }.flatMap(\.presets)
        guard let r = await app.run(Cmd.filamentsSetSave, ["names": names]) else { return }
        FilamentSetView.lastSave = r
        if let n = r["notice"] as? [String: Any] { m.notice = n; return }
        if JSON.bool(r, "saved") {
            await app.refreshPresets()
            dismiss()
        } else {
            m.note = JSON.bool(r, "canceled") ? "Not saved (canceled)." : "Not saved."
        }
    }

    /// The last Confirm's reply (the flow reads `saved` / `canceled`).
    @MainActor static var lastSave: [String: Any]?

}

/// The sheet's state: the core's page and the user's ticks (kept across filter re-calls).
@MainActor final class FilamentSetModel: ObservableObject {
    @Published var entries: [FilamentSetView.Entry] = []
    @Published var ticked: Set<String> = []
    @Published var machines: [String] = []
    @Published var types: [String] = []
    @Published var vendors: [String] = []
    @Published var offMachines: Set<String> = []
    @Published var offTypes: Set<String> = []
    @Published var offVendors: Set<String> = []
    @Published var custom: [CustomFilament] = []
    @Published var customTab = false
    @Published var strings: [String: Any] = [:]
    @Published var loaded = false
    @Published var saving = false
    @Published var notice: [String: Any]?
    @Published var note = ""
}

/// A custom filament of the set's custom tab (the user's root filament presets by filament id).
struct CustomFilament: Identifiable, Hashable {
    let id: String
    let name: String
}
