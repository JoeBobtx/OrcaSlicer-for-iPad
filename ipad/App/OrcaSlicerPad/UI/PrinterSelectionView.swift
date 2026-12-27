import SwiftUI

/// The desktop's printer selection (the wizard's vendor pages, also "Add/Remove Printers" in the
/// printer combo): vendors → models → nozzles, staged with `vendors.set_enabled` and applied
/// with `vendors.apply`. Everything comes from the core's profiles; nothing is named here.
struct PrinterSelectionView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @Environment(\.dismiss) private var dismiss
    @State private var vendors: [[String: Any]] = []
    @State private var search = ""
    @State private var vendor: String?
    @State private var applying = false
    /// The vendor list stays up: it carries Cancel and Done, and the split view draws only its
    /// columns' toolbars (items on the split view itself were never shown, so the sheet could not close).
    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $vendor) {
                ForEach(filtered.indices, id: \.self) { i in
                    let v = filtered[i]
                    HStack {
                        Text(JSON.string(v, "name")).lineLimit(1)
                        Spacer()
                        if JSON.bool(v, "enabled") { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                    .tag(JSON.string(v, "id"))
                    .accessibilityIdentifier("vendor-\(i)")
                }
            }
            .searchable(text: $search, prompt: "Search vendors")
            .navigationTitle("Printers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // The toggles already went to the core's staged vendors: put them back.
                    Button("Cancel") { Task { await app.cancelVendorChanges(); dismiss() } }.keyboardShortcut(.cancelAction).accessibilityIdentifier("printers-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        applying = true
                        Task {
                            _ = await app.run(Cmd.vendorsApply, busy: true)
                            app.vendorChangesApplied()
                            await app.refreshPresets()
                            applying = false
                            dismiss()
                        }
                    }.keyboardShortcut(.defaultAction)
                    .disabled(applying)
                    .accessibilityIdentifier("printers-apply")
                }
            }
        } detail: {
            if let vendor {
                VendorModelsView(vendor: vendor, onChange: { Task { await reload() } })
            } else {
                ContentUnavailableView("Choose a vendor", systemImage: "printer", description: Text("Enable the printer models and nozzles you use."))
            }
        }
        .navigationSplitViewStyle(.balanced)
        .interactiveDismissDisabled()   // Cancel or Done: the core holds the toggles until one of them
        .task { await reload() }
    }

    private var filtered: [[String: Any]] {
        search.isEmpty ? vendors : vendors.filter { JSON.string($0, "name").localizedCaseInsensitiveContains(search) }
    }

    private func reload() async {
        if let r = await app.run(Cmd.vendorsList) { vendors = r["vendors"] as? [[String: Any]] ?? [] }
    }
}

/// One vendor's printer models with a switch per nozzle (the desktop's model cards).
struct VendorModelsView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    let vendor: String
    let onChange: () -> Void
    @State private var models: [[String: Any]] = []

    var body: some View {
        let d = density.current
        List {
            ForEach(models.indices, id: \.self) { i in
                let m = models[i]
                VStack(alignment: .leading, spacing: 6) {
                    Text(JSON.string(m, "name")).font(.system(size: d.font, weight: .semibold))
                    let nozzles = m["nozzles"] as? [[String: Any]] ?? []
                    HStack(spacing: 14) {
                        ForEach(nozzles.indices, id: \.self) { n in
                            let z = nozzles[n]
                            Toggle(isOn: Binding(get: { JSON.bool(z, "enabled") }, set: { on in
                                Task { await set(model: JSON.string(m, "id"), nozzle: JSON.string(z, "diameter"), on) }
                            })) {
                                Text("\(JSON.string(z, "diameter")) mm nozzle").font(.system(size: d.smallFont))
                            }
                            .toggleStyle(.button)
                            .tint(Theme.accent)
                            .accessibilityIdentifier("model-\(i)-nozzle-\(n)")
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle(vendor)
        .task(id: vendor) { await load() }
    }

    private func load() async {
        if let r = await app.run(Cmd.vendorsModels, ["vendor": vendor]) { models = r["models"] as? [[String: Any]] ?? [] }
    }

    private func set(model: String, nozzle: String, _ on: Bool) async {
        if let r = await app.setVendorModel(vendor: vendor, model: model, nozzle: nozzle, on: on) {
            models = r["models"] as? [[String: Any]] ?? models
            onChange()
        }
    }
}
