import SwiftUI

/// The desktop's PhysicalPrinterDialog: name, printer presets, host type (every type the core
/// lists), the connection fields that type shows, and "Test". The dialog state comes from the
/// core (`printhost.dialog` / `printhost.set`), so fields, labels and visibility follow upstream's
/// PhysicalPrinterDialog::update. It always edits the selected printer preset's connection, as
/// the desktop does; OK may save it as a new user preset and select it. Secret fields are
/// SecureFields and never logged.
struct PhysicalPrinterView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var state: [String: Any] = [:]
    @State private var name = ""
    @State private var test: (ok: Bool, message: String)?
    @State private var testing = false
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Form {
                Section(JSON.string(state, "name_label", "Printer")) {
                    TextField("Name", text: $name)
                        .accessibilityIdentifier("physical-name")
                        .onChange(of: name) { if name != JSON.string(state, "name") { Task { await set("name", name) } } }
                    if !JSON.string(state, "valid").isEmpty {
                        Text(JSON.string(state, "valid")).font(.footnote).foregroundStyle(.orange)
                            .flowFrame("physical-valid")
                    }
                }
                Section(JSON.string(state, "group", "Connection")) {
                    ForEach(fields.indices, id: \.self) { i in field(fields[i]) }
                        .onReceive(app.$hostDialog.compactMap { $0 }) { apply($0) }   // physical_printer: the core changed the dialog
                    HStack {
                        // 2.5.1 update_printhost_buttons: "Login/Test" for cloud hosts, "Test" otherwise.
                        if JSON.bool(button("test"), "shown", true) {
                            Button(testing ? "Testing…" : JSON.string(button("test"), "label", "Test")) {
                                testing = true
                                Task {
                                    let r = await app.testHost()
                                    test = (JSON.bool(r, "ok"), JSON.string(r, "message"))
                                    testing = false
                                }
                            }
                            .disabled(testing || !JSON.bool(button("test"), "enabled", true))
                            .flowTarget("physical-test")
                        }
                        // UltiMaker's "Generate API Key": two messages follow (printhost_creds), as 2.5.1.
                        if JSON.bool(button("generate_creds"), "shown") {
                            Button(JSON.string(button("generate_creds"), "label", "Generate API Key")) {
                                Task { await app.generateHostCreds() }
                            }
                            .disabled(app.hostCredsRunning || !JSON.bool(button("generate_creds"), "enabled", true))
                            .flowTarget("physical-generate-creds") { Task { await app.generateHostCreds() } }
                        }
                        // "Log Out" (cloud hosts with a stored login): the core asks "Are you sure to log out?".
                        if JSON.bool(button("logout"), "shown") {
                            Button(JSON.string(button("logout"), "label", "Log Out")) {
                                Task { await logOut() }
                            }
                            .disabled(!JSON.bool(button("logout"), "enabled", true))
                            .flowTarget("physical-logout") { Task { await logOut() } }
                        }
                        // "Browse ..." (has_auto_discovery). CrealityPrint: 2.5.1 CrealityDiscoveryDialog.
                        if JSON.bool(button("browse"), "shown") {
                            Button(JSON.string(button("browse"), "label", "Browse ...")) { Task { await browse() } }
                                .disabled(!JSON.bool(button("browse"), "enabled", true))
                                .flowTarget("physical-browse") { Task { await browse() } }
                        }
                        if let test {
                            Label(test.message, systemImage: test.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(test.ok ? Theme.accent : .red)
                                .font(.footnote)
                                .accessibilityIdentifier("physical-test-result")
                        }
                    }
                    if !JSON.string(state, "ca_hint").isEmpty, fields.contains(where: { JSON.string($0, "key") == "printhost_cafile" }) {
                        Text(JSON.string(state, "ca_hint")).font(.footnote).foregroundStyle(.secondary).flowFrame("physical-ca-hint")
                    }
                }
            }
            .sheet(isPresented: Binding(get: { crealityTexts != nil }, set: { if !$0 { crealityTexts = nil } })) {
                CrealityDiscoveryView(texts: crealityTexts ?? [:], browse: { await app.run(Cmd.printhostBrowse) },
                                      picked: { row in Task { if let r = await app.run(Cmd.printhostPick, ["host": JSON.string(row, "host")]) { apply(r) } } })
                    .environmentObject(app)
            }
            .sheet(isPresented: Binding(get: { lookup != nil }, set: { if !$0 { lookup = nil } })) {
                HostLookupView(texts: lookup ?? [:]) { row in
                    var a: [String: Any] = ["host": JSON.string(row, "host")]
                    if let s = row["serial"] as? String { a["serial"] = s }
                    Task { if let r = await app.run(Cmd.printhostPick, a) { apply(r) } }
                }
                .environmentObject(app)
            }
            .navigationTitle(app.hasPhysicalPrinter ? "Edit Physical Printer" : "Add Physical Printer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { Task { _ = await app.run(Cmd.printhostClose); dismiss() } }.keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") {
                        Task {
                            await set("name", name)
                            // A refused save (an alert) keeps the dialog open.
                            guard await app.run(Cmd.printhostOK) != nil else { return }
                            await app.printerPresetChanged()
                            dismiss()
                        }
                    }.keyboardShortcut(.defaultAction)
                    .disabled(!JSON.bool(button("ok"), "enabled", true))
                    .accessibilityIdentifier("physical-ok")
                }
            }
            .task {
                if let r = await app.run(Cmd.printhostDialog) { apply(r) }
            }
        }
    }

    private func button(_ id: String) -> [String: Any] {
        (state["buttons"] as? [String: Any])?[id] as? [String: Any] ?? [:]
    }

    @State private var crealityTexts: [String: Any]?
    @State private var lookup: [String: Any]?    // OctoPrint's Bonjour list, Flashforge's discovered printers
    private func browse() async {
        app.hostBrowse = nil
        guard let r = await app.run(Cmd.printhostBrowse) else { return }
        if JSON.string(r, "kind") == "creality" { crealityTexts = r } else { lookup = r }
    }

    private func logOut() async {
        if let r = await app.run(Cmd.printhostLogout) { apply(r) }
    }

    private var fields: [[String: Any]] {
        (state["fields"] as? [[String: Any]] ?? []).filter { JSON.bool($0, "shown", true) }
    }

    /// API keys and passwords are always SecureFields (never visible, never in screenshots).
    private static func isSecret(_ f: [String: Any]) -> Bool {
        let key = JSON.string(f, "key")
        return JSON.string(f, "kind") == "password" || key.contains("apikey") || key.contains("password") || key.contains("token")
    }

    /// One line of the dialog: greyed as the core says (update_printhost_buttons / update), its tooltip on the pointer.
    @ViewBuilder private func field(_ f: [String: Any]) -> some View {
        let key = JSON.string(f, "key"), refresh = button("port_browse")
        if key == "printhost_port", JSON.bool(refresh, "shown") {
            HStack {
                editor(f)
                Button(JSON.string(refresh, "label", "Refresh ...")) { Task { await refreshPorts() } }
                    .buttonStyle(.borderless)
                    .disabled(!JSON.bool(refresh, "enabled", true))
                    .flowTarget("physical-port-refresh") { Task { await refreshPorts() } }
            }
        } else {
            editor(f)
        }
    }

    private func editor(_ f: [String: Any]) -> some View {
        control(f).disabled(!JSON.bool(f, "enabled", true)).tip(JSON.string(f, "tooltip"))
            .flowFrame("physical-\(JSON.string(f, "key"))")
    }

    @ViewBuilder private func control(_ f: [String: Any]) -> some View {
        let key = JSON.string(f, "key"), label = JSON.string(f, "label", key)
        let value = "\(f["value"] ?? "")"
        if JSON.string(f, "kind") == "choice", let options = f["options"] as? [String] {
            // Choices are set by index (the core's Choice field).
            Picker(label, selection: Binding(get: { (f["value"] as? Int) ?? Int(value) ?? 0 }, set: { i in Task { await set(key, i) } })) {
                ForEach(options.indices, id: \.self) { i in Text(options[i]).tag(i) }
            }
        } else if JSON.string(f, "kind") == "check" {
            Toggle(label, isOn: Binding(get: { value == "1" || value == "true" }, set: { v in Task { await set(key, v) } })).tint(Theme.accent)
        } else {
            // The label stays beside a filled field (a TextField's own title shows only while it is empty).
            LabeledContent(label) {
                let text = Binding(get: { value }, set: { v in Task { await set(key, v) } })
                Group {
                    if Self.isSecret(f) { SecureField(label, text: text) }
                    else { TextField(label, text: text).autocorrectionDisabled().keyboardType(.URL) }
                }
                .textInputAutocapitalization(.never)
                .multilineTextAlignment(.trailing)
            }
        }
    }

    /// "Refresh ..." beside the port (Repetier, Obico): the host's printers are asked again (update_printers).
    private func refreshPorts() async {
        if let r = await app.run(Cmd.printhostRefresh) { apply(r) }
    }

    private func set(_ key: String, _ value: Any) async {
        if let r = await app.run(Cmd.printhostSet, ["key": key, "value": value]) { apply(r) }
    }

    private func apply(_ r: [String: Any]) {
        state = r
        if !loaded { loaded = true; name = JSON.string(r, "name") }
        Self.drawnButtons = (r["buttons"] as? [String: Any]) ?? [:]
        Self.drawnState = r
        Self.flowName = $name
    }

    /// The flow's check: the buttons of the dialog state the view last drew.
    static var drawnButtons: [String: Any] = [:]
    static var drawnState: [String: Any] = [:]
    static var flowName: Binding<String>?
}

/// "Browse ..." of the other hosts: BonjourDialog ("Network lookup", the rows come with the printhost_browse event) and
/// Flashforge's list of discovered printers (all rows at once). OK or a double tap = `picked(row)`.
struct HostLookupView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let texts: [String: Any]
    var picked: ([String: Any]) -> Void
    @State private var found: [[String: Any]]?
    @State private var selected = 0

    private var rows: [[String: Any]] { found ?? texts["printers"] as? [[String: Any]] ?? [] }
    private var done: Bool { found != nil || JSON.bool(texts, "done") }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(JSON.string(texts, "prompt", JSON.string(texts, done ? "finished" : "searching")))
                        .font(.footnote).foregroundStyle(.secondary)
                    if !done { ProgressView().controlSize(.small) }
                }
                if let cols = texts["columns"] as? [String] {
                    HStack { ForEach(cols, id: \.self) { Text($0).bold().frame(maxWidth: .infinity, alignment: .leading) } }.font(.subheadline)
                }
                List {
                    ForEach(rows.indices, id: \.self) { i in
                        let c = rows[i]["columns"] as? [String] ?? []
                        HStack { ForEach(c.indices, id: \.self) { Text(c[$0]).frame(maxWidth: .infinity, alignment: .leading) } }
                            .contentShape(Rectangle())
                            .listRowBackground(i == selected ? Theme.accent.opacity(0.25) : Color.clear)
                            .onTapGesture(count: 2) { selected = i; use() }
                            .onTapGesture { selected = i }
                            .flowTarget("lookup-row-\(i)") { selected = i }
                    }
                }
                .listStyle(.plain)
            }
            .padding()
            .navigationTitle(JSON.string(texts, "title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).flowTarget("lookup-cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK", action: use).keyboardShortcut(.defaultAction).disabled(!rows.indices.contains(selected)).flowTarget("lookup-ok") { use() }
                }
            }
        }
        .onReceive(app.$hostBrowse.compactMap { $0 }) { e in
            if JSON.string(e, "kind") != "creality" { found = e["printers"] as? [[String: Any]] ?? [] }
        }
        .presentationDetents([.medium, .large])
    }

    private func use() {
        guard rows.indices.contains(selected) else { return }
        picked(rows[selected])
        dismiss()
    }
}

/// The desktop's PrintHostSendDialog: file name, group/storage when the host has them, and
/// "Start printing" (off by default; nothing prints unless the user ticks it).
struct SendDialogView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var prep: [String: Any] = [:]
    @State private var filename = ""
    @State private var group = ""
    @State private var storage = ""          // the storage's path (storage_paths[i], or storage_preset)
    @State private var startPrint = false
    @State private var switchTab = false     // "Switch to Device tab after upload." (open_device_tab_post_upload)
    @State private var error = ""
    @State private var sending = false
    @State private var vendor = SendVendor()   // T45 part 3: Elegoo / CrealityPrint / Flashforge extras

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // CrealityPrint: send_prepare's `reading` until the printhost_send event (2.5.1 status label).
                    if prep.isEmpty && error.isEmpty && !app.sendReading.isEmpty {
                        Text(app.sendReading).foregroundStyle(.secondary).sendMark("reading")
                    }
                    TextField("File name", text: $filename).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("send-filename")
                    if !JSON.string(prep, "dir_hint").isEmpty {
                        Text(JSON.string(prep, "dir_hint")).font(.footnote).foregroundStyle(.secondary)
                    }
                    let groups = prep["groups"] as? [String] ?? []
                    if !groups.isEmpty {
                        Picker(JSON.string(prep, "group_label", "Group"), selection: $group) { ForEach(groups, id: \.self) { Text($0).tag($0) } }
                    }
                    // Names shown, paths sent (PrintHostSendDialog: storage_paths[i]).
                    let names = prep["storage_names"] as? [String] ?? [], paths = prep["storage_paths"] as? [String] ?? []
                    if !names.isEmpty && names.count == paths.count {
                        Picker(JSON.string(prep, "storage_label", "Storage"), selection: $storage) { ForEach(names.indices, id: \.self) { Text(names[$0]).tag(paths[$0]) } }
                    } else if !JSON.string(prep, "storage_info").isEmpty {
                        Text(JSON.string(prep, "storage_info")).foregroundStyle(.secondary)
                    }
                    if !error.isEmpty {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.footnote)
                            .accessibilityIdentifier("send-error")
                    }
                    if JSON.bool(prep, "can_start_print") {
                        Toggle("Start printing after upload", isOn: $startPrint).tint(Theme.accent)
                            .accessibilityIdentifier("send-start-print")
                    }
                    if !JSON.string(prep, "switch_label").isEmpty {
                        Toggle(JSON.string(prep, "switch_label"), isOn: $switchTab).tint(Theme.accent)
                            .accessibilityIdentifier("send-switch-tab")
                    }
                } header: { Text(JSON.string(prep, "message", "Upload to Printer Host with the following filename:")).textCase(nil) } footer: {
                    Text(app.currentPhysicalPrinter.map { "To \(JSON.string($0, "name"))" } ?? "")
                }
                SendVendorSections(v: $vendor)
            }
            .onChange(of: vendor.selected) { note() }
            .onChange(of: vendor.uploadPrint) { note() }
            .onChange(of: vendor.sideB) { note() }
            .navigationTitle(JSON.string(prep, "title", "Send G-code to printer host"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(startPrint ? "Upload and Print" : "Upload", action: confirm).keyboardShortcut(startPrint ? nil : .defaultAction)
                        .disabled(filename.isEmpty || !error.isEmpty || sending)
                        .flowTarget("send-confirm") { if !filename.isEmpty && error.isEmpty && !sending { confirm() } }
                }
            }
            .task {
                guard let r = await app.prepareSend() else { error = "The printer host could not be asked."; note(); return }
                apply(r)
                note()
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            Self.flowFilename = $filename; Self.flowStartPrint = $startPrint; Self.flowVendor = $vendor
            Self.flowSwitch = $switchTab; Self.flowGroup = $group; Self.flowStorage = $storage
            Self.drawn = ["open": true]
        }
        .onDisappear { Self.drawn["open"] = false; Self.flowFilename = nil; Self.flowStartPrint = nil; Self.flowVendor = nil
            Self.flowSwitch = nil; Self.flowGroup = nil; Self.flowStorage = nil }
    }

    /// The dialog's OK: the core asks its questions while printhost.send runs; the suffix warning's No keeps the
    /// dialog open (as 2.5.1's EndModal returns early), the ready check's Cancel closes it with nothing queued.
    private func confirm() {
        Task {
            sending = true; note()
            let outcome = await app.send(sendArgs())
            sending = false
            Self.drawn["outcome"] = outcome.rawValue
            note()
            if outcome == .queued || outcome == .cancelled { dismiss() }
        }
    }

    /// The scripted flow's view of the dialog (t45-send): open, prepared filename, sending, last outcome.
    static var drawn: [String: Any] = [:]
    static var flowFilename: Binding<String>?
    static var flowStartPrint: Binding<Bool>?
    static var flowVendor: Binding<SendVendor>?
    static var flowSwitch: Binding<Bool>?, flowGroup: Binding<String>?, flowStorage: Binding<String>?
    private func note() {
        Self.drawn["filename"] = filename; Self.drawn["error"] = error; Self.drawn["sending"] = sending
        Self.drawn["group"] = group; Self.drawn["storage"] = storage; Self.drawn["switch"] = switchTab; Self.drawn["prep"] = prep
        Self.drawn["can_start_print"] = JSON.bool(prep, "can_start_print")
        Self.drawn["confirm"] = startPrint ? "Upload and Print" : "Upload"
        Self.drawn["vendor"] = vendor.kind; Self.drawn["extras"] = vendor.answer; Self.drawn["enabled"] = vendor.enabled
    }

    /// The core's printhost_send event: filename, groups/group, storage_names/storage_paths/storage
    /// (a name), or storage_info/storage_preset (one storage), upload_print, or {error}.
    func apply(_ r: [String: Any]) {
        prep = r
        prep["can_start_print"] = r["upload_print"] != nil
        error = JSON.string(r, "error")
        filename = JSON.string(r, "filename")
        group = JSON.string(r, "group", (r["groups"] as? [String])?.first ?? "")
        storage = Self.storageChoice(r).path
        switchTab = JSON.bool(r, "switch")
        vendor = SendVendor(r["extras"] as? [String: Any])
    }

    /// The storage to send: the path of the named default (several storages), or storage_preset (one).
    static func storageChoice(_ r: [String: Any]) -> (path: String, name: String) {
        let names = r["storage_names"] as? [String] ?? [], paths = r["storage_paths"] as? [String] ?? []
        if let i = names.firstIndex(of: JSON.string(r, "storage")), i < paths.count { return (paths[i], names[i]) }
        if !paths.isEmpty { return (paths[0], names.first ?? "") }
        return (JSON.string(r, "storage_preset"), "")
    }

    /// printhost.send's arguments: the storage as a path, plus its name for the recent choice.
    func sendArgs() -> [String: Any] {
        var a: [String: Any] = ["filename": filename, "action": startPrint ? "print" : "upload"]
        if let plate = prep["plate"] { a["plate"] = plate }   // the plate the dialog was prepared for (as the Android app)
        if !group.isEmpty { a["group"] = group }
        if !storage.isEmpty {
            a["storage"] = storage
            let names = prep["storage_names"] as? [String] ?? [], paths = prep["storage_paths"] as? [String] ?? []
            if let i = paths.firstIndex(of: storage), i < names.count { a["storage_name"] = names[i] }
        }
        if prep["switch_label"] != nil { a["switch"] = switchTab }
        if !vendor.answer.isEmpty { a["extras"] = vendor.answer }
        return a
    }
}
