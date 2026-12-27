import SwiftUI

/// The printer combo's "Create printer" (2.5.1 CreatePrinterPresetDialog, Sidebar::create_printer_preset). The core runs
/// the dialog (`create_printer.*`, upstream checks and preset cloning); this sheet draws its two pages.
/// Page 1: create a printer or a nozzle for an existing one; Vendor / Model ("Can't find my printer model" with the custom
/// vendor and model fields) or the existing printer; Nozzle Diameter ("Can't find my nozzle diameter" with a value field);
/// the printable area (size, origin) and height. Next = `create_printer.page1`: `ok` goes to page 2; the dialog's messages
/// arrive as core questions over this sheet; `closed` (an existing system printer was chosen instead) closes it.
/// Page 2: the presets to clone (from a vendor's printer or from templates), the filament and process tick lists. Create =
/// `create_printer.create`: `ok` closes the sheet and refreshes the presets; `edit` ("Printer Setting" pressed) opens the
/// printer settings. Cancel = `create_printer.close`. Not drawn yet: the custom bed model / texture pickers (upstream's
/// "Load stl" / "Load png"), which only the bed drawing uses.
@MainActor
final class CreatePrinterModel: ObservableObject {
    @Published var state: [String: Any] = [:]
    @Published var page = 1
    @Published var nozzleType = false               // false: a new printer, true: a nozzle for an existing printer
    @Published var customPrinter = false
    @Published var vendor = ""
    @Published var model = ""
    @Published var customVendor = ""
    @Published var customModel = ""
    @Published var printer = ""
    @Published var customNozzle = false
    @Published var nozzle = ""
    @Published var nozzleValue = ""
    @Published var bedX = "200"
    @Published var bedY = "200"
    @Published var originX = "0"
    @Published var originY = "0"
    @Published var height = "200"
    @Published var filaments: Set<String> = []
    @Published var processes: Set<String> = []
    @Published var busy = false
    /// The last page-1 / Create reply (the flow reads it).
    @Published var lastReply: [String: Any]?
    var closed = false

    func list(_ k: String) -> [String] { (state[k] as? [Any] ?? []).map { "\($0)" } }
    var models: [String] { (JSON.dict(state, "models")[vendor] as? [Any] ?? []).map { "\($0)" } }
    func presets(_ k: String) -> [String] { JSON.array(state, k).map { JSON.string($0, "name") } }

    func load(_ r: [String: Any]?) {
        guard let r, r["vendors"] != nil else { return }
        state = r
        filaments = Set(JSON.array(r, "filaments").filter { JSON.bool($0, "checked") }.map { JSON.string($0, "name") })
        processes = Set(JSON.array(r, "processes").filter { JSON.bool($0, "checked") }.map { JSON.string($0, "name") })
        if vendor.isEmpty { vendor = list("vendors").first ?? "" }
        if model.isEmpty { model = models.first ?? "" }
        if printer.isEmpty { printer = list("printers").first ?? "" }
        if nozzle.isEmpty { nozzle = list("nozzles").first(where: { $0.hasPrefix("0.4") }) ?? list("nozzles").first ?? "" }
    }

    var page1Args: [String: Any] {
        ["type": nozzleType ? "nozzle" : "printer", "vendor": vendor, "model": model, "custom_printer": customPrinter,
         "custom_vendor": customVendor, "custom_model": customModel, "printer": printer, "custom_nozzle": customNozzle,
         "nozzle": nozzle, "nozzle_value": nozzleValue, "bed_x": bedX, "bed_y": bedY, "origin_x": originX, "origin_y": originY,
         "height": height]
    }

    /// Page 1's Next. Returns true when the core closed its dialog (an existing system printer was chosen).
    func next(_ app: AppModel) async -> Bool {
        busy = true
        defer { busy = false }
        let r = await app.run("create_printer.page1", page1Args)
        lastReply = r
        if JSON.bool(r, "closed") { closed = true; return true }
        if JSON.bool(r, "ok") { load(r); page = 2 }
        return false
    }

    func page2(_ app: AppModel, _ args: [String: Any]) async {
        load(await app.run("create_printer.page2", args))
    }

    /// Create. Returns the reply when it succeeded (`edit`: open the printer settings).
    func create(_ app: AppModel) async -> [String: Any]? {
        busy = true
        defer { busy = false }
        let r = await app.run("create_printer.create", ["filaments": Array(filaments), "processes": Array(processes)])
        lastReply = r ?? ["ok": false]
        if JSON.bool(r, "page1") { page = 1 }
        guard JSON.bool(r, "ok") else { return nil }
        closed = true
        return r
    }
}

struct CreatePrinterView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m = CreatePrinterModel()
    var onEdit: () -> Void = {}
    /// The open sheet's model, for the scripted flow.
    @MainActor static weak var open: CreatePrinterModel?

    var body: some View {
        NavigationStack {
            Form {
                if m.state.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                else if m.page == 1 { page1 } else { page2 }
            }
            .navigationTitle("Create Printer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { close() }.keyboardShortcut(.cancelAction).flowTarget("cprn-cancel") { close() }
                }
                if m.page == 2 {
                    ToolbarItem(placement: .navigation) { Button("Back") { m.page = 1 }.accessibilityIdentifier("cprn-back") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if m.page == 1 {
                        Button("Next") { Task { await next() } }.keyboardShortcut(.defaultAction).disabled(m.busy).flowTarget("cprn-next") { Task { await next() } }
                    } else {
                        Button("Create") { Task { await create() } }.disabled(m.busy).flowTarget("cprn-create") { Task { await create() } }
                    }
                }
            }
        }
        .task {
            Self.open = m
            m.load(await app.run("create_printer.open"))
        }
        .onDisappear { if !m.closed { m.closed = true; Task { _ = await app.run("create_printer.close") } } }
    }

    @ViewBuilder private var page1: some View {
        Section {
            Picker("Create Type", selection: $m.nozzleType) {
                Text("Create Printer").tag(false)
                Text("Create Nozzle for Existing Printer").tag(true)
            }.pickerStyle(.segmented).accessibilityIdentifier("cprn-type")
        }
        if m.nozzleType {
            Section("Printer") {
                Picker("Printer", selection: $m.printer) { ForEach(m.list("printers"), id: \.self) { Text($0).tag($0) } }
            }
        } else {
            Section("Printer") {
                Toggle("Can't find my printer model", isOn: $m.customPrinter).accessibilityIdentifier("cprn-custom-printer")
                if m.customPrinter {
                    TextField("Input Custom Vendor", text: $m.customVendor).accessibilityIdentifier("cprn-custom-vendor")
                    TextField("Input Custom Model", text: $m.customModel).accessibilityIdentifier("cprn-custom-model")
                } else {
                    Picker("Vendor", selection: $m.vendor) { ForEach(m.list("vendors"), id: \.self) { Text($0).tag($0) } }
                        .onChange(of: m.vendor) { _, _ in m.model = m.models.first ?? "" }
                    Picker("Model", selection: $m.model) { ForEach(m.models, id: \.self) { Text($0).tag($0) } }
                }
            }
        }
        Section("Nozzle Diameter") {
            Toggle("Can't find my nozzle diameter", isOn: $m.customNozzle)
            if m.customNozzle {
                TextField("Input Custom Nozzle Diameter", text: $m.nozzleValue).keyboardType(.decimalPad)
            } else {
                Picker("Nozzle Diameter", selection: $m.nozzle) { ForEach(m.list("nozzles"), id: \.self) { Text($0).tag($0) } }
            }
        }
        if !m.nozzleType {
            Section("Printable Space") {
                pair("Printable Area", "X", $m.bedX, "Y", $m.bedY, unit: "mm")
                pair("Origin", "X", $m.originX, "Y", $m.originY, unit: "mm")
                LabeledContent("Max Print Height") { number($m.height, unit: "mm") }
            }
        }
    }

    @ViewBuilder private var page2: some View {
        Section("Presets") {
            if JSON.bool(m.state, "template_enabled") {
                Picker("Presets", selection: Binding(get: { JSON.bool(m.state, "from_template") },
                                                     set: { v in Task { await m.page2(app, ["from_template": v]) } })) {
                    Text("Printer Preset").tag(false)
                    Text("Preset Template").tag(true)
                }.pickerStyle(.segmented)
            }
            if !JSON.bool(m.state, "from_template") {
                Picker("Vendor", selection: Binding(get: { JSON.string(m.state, "preset_vendor") },
                                                    set: { v in Task { await m.page2(app, ["vendor": v]) } })) {
                    Text("Select Vendor").tag("")
                    ForEach(m.list("preset_vendors"), id: \.self) { Text($0).tag($0) }
                }
                Picker("Model", selection: Binding(get: { JSON.string(m.state, "preset_model") },
                                                   set: { v in Task { await m.page2(app, ["model": v]) } })) {
                    Text("Select Model").tag("")
                    ForEach(m.list("preset_models"), id: \.self) { Text($0).tag($0) }
                }
            }
        }
        ticks("Filament Preset Template", m.presets("filaments"), $m.filaments)
        ticks("Process Preset Template", m.presets("processes"), $m.processes)
    }

    private func ticks(_ title: String, _ names: [String], _ set: Binding<Set<String>>) -> some View {
        Section {
            ForEach(names, id: \.self) { n in
                Toggle(n, isOn: Binding(get: { set.wrappedValue.contains(n) },
                                        set: { on in if on { set.wrappedValue.insert(n) } else { set.wrappedValue.remove(n) } }))
            }
        } header: {
            HStack {
                Text(title)
                Spacer()
                Button(names.allSatisfy { set.wrappedValue.contains($0) } ? "Deselect All" : "Select All") {
                    set.wrappedValue = names.allSatisfy { set.wrappedValue.contains($0) } ? [] : Set(names)
                }.font(.caption).textCase(nil)
            }
        }
    }

    private func pair(_ label: String, _ a: String, _ x: Binding<String>, _ b: String, _ y: Binding<String>, unit: String) -> some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                Text(a).foregroundStyle(.secondary); number(x, unit: nil)
                Text(b).foregroundStyle(.secondary); number(y, unit: unit)
            }
        }
    }

    private func number(_ v: Binding<String>, unit: String?) -> some View {
        HStack(spacing: 4) {
            TextField("", text: v).keyboardType(.decimalPad).multilineTextAlignment(.trailing).numberSteps(v).frame(width: 64)
                .textFieldStyle(.roundedBorder)
            if let unit { Text(unit).foregroundStyle(.secondary) }
        }
    }

    private func close() {
        m.closed = true
        Task { _ = await app.run("create_printer.close") }
        dismiss()
    }

    func next() async {
        if await m.next(app) { await app.refreshPresets(); dismiss() }
    }

    func create() async {
        guard let r = await m.create(app) else { return }
        await app.refreshPresets()
        dismiss()
        if JSON.bool(r, "edit") { onEdit() }
    }
}

extension WindowActions {
    /// The printer combo's "Create printer" row (Sidebar::create_printer_preset).
    func openCreatePrinter() {
        guard let vc else { return }
        let h = vc.hosting(CreatePrinterView(onEdit: { [weak vc] in vc?.showSettingsWhenFree(.printer) {} }))
        h.view.backgroundColor = .systemBackground
        h.modalPresentationStyle = .formSheet
        h.isModalInPresentation = true   // Cancel / Create end the core's dialog
        h.view.accessibilityIdentifier = "createPrinterSheet"
        vc.presentWhenFree(h)
    }
}
