import SwiftUI

/// OrcaSlicer for iPad ▸ Preferences… (⌘,). Round 2 has the folder and the interface density; the
/// desktop's preference pages (General, Presets, …) arrive with the real core.
struct PreferencesView: View {
    @EnvironmentObject var drive: DriveFolder
    @EnvironmentObject var mirror: PresetMirror
    @EnvironmentObject var cloud: CloudModel
    @EnvironmentObject var actions: WindowActions
    @EnvironmentObject var density: DensityModel
    @EnvironmentObject var app: AppModel
    @ObservedObject private var toolbar = ToolbarPrefs.shared
    /// T28/T29: the desktop's Preferences pages from the core's prefs.get.
    @ObservedObject private var corePrefs = CorePrefsModel.shared
    @Environment(\.dismiss) private var dismiss
    /// Preferences > Graphics > G-code Preview > Default view type (the core's prefs.get combo: options + values).
    @State private var viewTypeChoices: [[String]] = []   // [value, label]
    @State private var defaultViewType = ""
    /// T29: the core's checkbox rows shown here (prefs.get items by key): [key: (label, tooltip, on)].
    @State private var coreBoxes: [String: (label: String, tip: String, on: Bool)] = [:]
    /// 2.5.1 Preferences rows: Control "Use free camera", Files "Add STL/STEP files to recent files list",
    /// General "Show options when adding a primitive".
    static let coreBoxKeys = ["use_free_camera", "recent_models", "enable_primitive_size_dialog"]
    /// T29: Presets > "Group user filament presets" (group_filament_presets: the core's options, stored as the choice's
    /// index "0"…"3") and "Show unsupported presets" (show_unsupported_presets); both regroup the sidebar combos.
    static let groupKey = "group_filament_presets", unsupportedKey = "show_unsupported_presets"
    @State private var groupChoices: [String] = []
    @State private var groupValue = ""
    @State private var unsupported: (label: String, tip: String, on: Bool)?
    @State private var groupRow = (label: "", tip: "")

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Folder", value: drive.displayPath)
                    LabeledContent("Presets backup", value: backupStatus)
                        .accessibilityIdentifier("presets-backup-status")
                    Toggle("Include printer passwords and API keys", isOn: Binding(get: { mirror.includeSecrets }, set: { mirror.includeSecrets = $0 }))
                        .accessibilityIdentifier("backup-secrets")
                    // Over this sheet: closing it first loses the chooser while the sheet is still going away.
                    Button("Change Folder…") { actions.chooseFolder() }
                        .flowTarget("pref-change-folder") { actions.chooseFolder() }
                } header: { Text("OrcaSlicer folder") } footer: {
                    Text("Projects, Models and G-code live in “OrcaSlicer for iPad” inside this folder. “Presets backup” there is a live copy of all your presets, including those synced from Orca Cloud, kept up to date on every change. On a Mac, File ▸ Import Configs reads it. Orca Cloud does the syncing; the app never reads this copy back. Printer passwords, API keys and user names are left out of the copy unless you include them.")
                }
                CorePreferencesLinks()
                Section {
                    Toggle("Stealth mode", isOn: Binding(get: { cloud.stealth }, set: { on in Task { await cloud.setStealth(on) } }))
                        .accessibilityIdentifier("stealth-mode")
                    Toggle("Download only", isOn: Binding(get: { cloud.downloadOnly && !cloud.turningOffDownloadOnly },
                                                           set: { on in Task { await cloud.requestDownloadOnly(on) } }))
                    .accessibilityIdentifier("download-only")
                } header: { Text("Orca Cloud") } footer: {
                    Text("Stealth mode disables all cloud features, including Orca Cloud profile syncing. Users who prefer to work entirely offline can enable this option. Note: when Stealth mode is on, your user profiles are not backed up to Orca Cloud.\n\nDownload only: preset sync downloads your presets from Orca Cloud but never uploads or deletes there. Turn it off to sync both ways: your changes and new presets are uploaded, and presets you delete here are deleted there. A list shows first what will be uploaded and deleted.")
                }
                Section {
                    Picker("Density", selection: $density.mode) {
                        ForEach(DensityModel.Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("densityPicker")
                } header: { Text("Interface") } footer: {
                    Text("Auto uses the Mac's compact rows while a mouse or trackpad is in use, and 44-point touch targets otherwise. Now: \(density.current.isMac ? "Mac" : "Touch").")
                }
                Section {
                    Toggle("Toolbar labels", isOn: $toolbar.labels).accessibilityIdentifier("toolbar-labels")
                } footer: {
                    Text("Shows each tool's name under its icon in the canvas toolbar. Tools that do not fit go into the toolbar's overflow menu.")
                }
                if !viewTypeChoices.isEmpty {
                    Section {
                        Picker("Default view type", selection: Binding(get: { defaultViewType }, set: { sendViewType($0) })) {
                            ForEach(viewTypeChoices, id: \.self) { c in Text(c[1]).tag(c[0]) }
                        }
                        .flowTarget("pref-default-view-type") {   // the next choice, as a Mac popup's down arrow
                            let values = viewTypeChoices.map { $0[0] }
                            if let i = values.firstIndex(of: defaultViewType), !values.isEmpty { sendViewType(values[(i + 1) % values.count]) }
                        }
                    } header: { Text("G-code Preview") } footer: {
                        Text("The view type Preview opens with. Automatic: Filament for a multi-material print, Line Type otherwise. Last used: the view type picked in the legend.")
                    }
                }
                if !coreBoxes.isEmpty {
                    Section {
                        ForEach(Self.coreBoxKeys.filter { coreBoxes[$0] != nil }, id: \.self) { key in
                            let b = coreBoxes[key]!
                            Toggle(b.label, isOn: Binding(get: { coreBoxes[key]?.on ?? false }, set: { setBox(key, $0) }))
                                .tip(b.tip)
                                .flowTarget("pref-\(key)") { setBox(key, !(coreBoxes[key]?.on ?? false)) }
                        }
                    } header: { Text("Behaviour") }
                }
                if !groupChoices.isEmpty || unsupported != nil { presetRows }
                Section {
                    // 2.5.1 Preferences > Control > "Clear my choice on...": a remembered answer of the unsaved project
                    // question (save_project_choise) or of the unsaved presets dialog (save_preset_choise) is forgotten.
                    clearRow("Unsaved projects", key: "save_project_choise", id: "pref-clear-projects")
                    clearRow("Unsaved presets", key: "save_preset_choise", id: "pref-clear-presets")
                } header: { Text("Clear my choice on...") }
                Section {
                    LabeledContent("Built", value: Self.stamp("OrcaBuildDate"))
                    LabeledContent("App commit", value: Self.stamp("OrcaAppCommit"))
                    LabeledContent("Core package", value: Self.stamp("OrcaCorePackage"))
                    if !app.coreBuildTime.isEmpty { LabeledContent("Core built", value: Self.localTime(app.coreBuildTime)) }
                    if !app.coreVersion.isEmpty { LabeledContent("Core", value: app.coreVersion) }
                } header: { Text("This build") }
                .accessibilityIdentifier("build-stamp")
            }
            .navigationTitle("Preferences")
            .navigationDestination(item: $corePrefs.openTab) { i in
                CorePreferencesPage(tab: i).environmentObject(app).environmentObject(actions)
            }
            .onAppear { corePrefs.openTab = nil }
            .task { await corePrefs.load(app) }
            .task { await loadViewTypeChoices() }
            .task { await loadCoreBoxes() }
            .task { await mirror.reconcile() }
            .toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }

    static let viewTypeKey = "preview_default_view_type"
    /// The value the picker last sent (prefs.set), for the scripted flow.
    static var lastSentViewType = ""

    /// T40: a "Clear my choice on..." row; its Clear runs the core's button (`prefs.set {kind: button, clear: key}`).
    private func clearRow(_ label: String, key: String, id: String) -> some View {
        let clear = { Task { _ = await app.run("prefs.set", ["kind": "button", "clear": key]) } }   // the core's button row
        return LabeledContent(label) {
            Button("Clear") { _ = clear() }.buttonStyle(.bordered).flowTarget(id) { _ = clear() }
        }
        .accessibilityHint(label == "Unsaved projects" ? "Clear my choice on the unsaved projects." : "Clear my choice on the unsaved presets.")
    }

    /// The core's combo takes the choice's value (`auto`, `last`, a view type's key), not its label.
    private func sendViewType(_ v: String) {
        defaultViewType = v
        Self.lastSentViewType = v
        Task { _ = await app.run("prefs.set", ["kind": "combobox", "key": Self.viewTypeKey, "value": v]) }
    }

    @ViewBuilder private var presetRows: some View {
        Section {
            if !groupChoices.isEmpty {
                Picker(groupRow.label, selection: Binding(get: { groupValue }, set: { setGroup($0) })) {
                    ForEach(groupChoices.indices, id: \.self) { i in Text(groupChoices[i]).tag(String(i)) }
                }
                .tip(groupRow.tip)
                .flowTarget("pref-\(Self.groupKey)") {   // the next choice
                    let n = groupChoices.count, i = Int(groupValue) ?? 0
                    if n > 0 { setGroup(String((i + 1) % n)) }
                }
            }
            if let u = unsupported {
                Toggle(u.label, isOn: Binding(get: { unsupported?.on ?? false }, set: { setUnsupported($0) }))
                    .tip(u.tip)
                    .flowTarget("pref-\(Self.unsupportedKey)") { setUnsupported(!(unsupported?.on ?? false)) }
            }
        } header: { Text("Presets") }
    }

    private func setGroup(_ v: String) {
        groupValue = v
        Task { _ = await app.run("prefs.set", ["kind": "combobox", "key": Self.groupKey, "value": v]); app.scheduleCombos() }
    }

    private func setUnsupported(_ on: Bool) {
        unsupported?.on = on
        Task { _ = await app.run("prefs.set", ["kind": "checkbox", "key": Self.unsupportedKey, "value": on]); app.scheduleCombos() }
    }

    /// T29: a core checkbox row (prefs.set {kind: checkbox, key, value}).
    private func setBox(_ key: String, _ on: Bool) {
        coreBoxes[key]?.on = on
        Task {
            _ = await app.run("prefs.set", ["kind": "checkbox", "key": key, "value": on])
            if key == "remember_print_action" { await app.refreshPrintActions() }   // T25: device.state `selected` follows it
        }
    }

    private func loadCoreBoxes() async {
        guard let r = await app.run("prefs.get") else { return }
        var out: [String: (label: String, tip: String, on: Bool)] = [:]
        for tab in JSON.array(r, "tabs") {
            for it in JSON.array(tab, "items") {
                let key = JSON.string(it, "key")
                if key == Self.groupKey {
                    groupChoices = (it["options"] as? [String]) ?? []
                    groupRow = (JSON.string(it, "label"), JSON.string(it, "tooltip"))
                    let v = JSON.string(it, "value")
                    groupValue = Int(v).map { _ in v } ?? "0"
                } else if key == Self.unsupportedKey {
                    let v = it["value"]
                    unsupported = (JSON.string(it, "label"), JSON.string(it, "tooltip"), (v as? Bool) ?? ["true", "1"].contains((v as? String) ?? ""))
                }
                guard Self.coreBoxKeys.contains(key) else { continue }
                let v = it["value"]
                let on = (v as? Bool) ?? ["true", "1"].contains((v as? String) ?? "")
                out[key] = (JSON.string(it, "label"), JSON.string(it, "tooltip"), on)
            }
        }
        coreBoxes = out
    }

    /// The combo's row in the core's Preferences pages (prefs.get tabs ▸ items); the mock has none (no section).
    private func loadViewTypeChoices() async {
        guard let r = await app.run("prefs.get") else { return }
        for tab in JSON.array(r, "tabs") {
            for it in JSON.array(tab, "items") where JSON.string(it, "key") == Self.viewTypeKey {
                let labels = (it["options"] as? [String]) ?? [], values = (it["values"] as? [String]) ?? labels
                viewTypeChoices = zip(values, labels).map { [$0, $1] }
                let v = JSON.string(it, "value")
                defaultViewType = v.isEmpty ? (values.first ?? "") : v
                return
            }
        }
    }

    /// Written in at build time (Scripts/app-stamp.sh → build/app/BuildStamp.xcconfig → Info.plist).
    static func stamp(_ key: String) -> String {
        let v = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
        return v.isEmpty ? "unknown" : v
    }

    /// core.info's build_time (UTC, ISO 8601) in local time, as the stamp rows above show theirs.
    static func localTime(_ iso: String) -> String {
        guard let d = ISO8601DateFormatter().date(from: iso) else { return iso }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    private var backupStatus: String {
        if drive.root == nil { return "No folder" }
        if let p = mirror.problem { return p }
        guard let at = mirror.summary.at else { return "Updating…" }
        let n = mirror.summary.presets
        return "\(n) preset\(n == 1 ? "" : "s"), updated \(at.formatted(date: .omitted, time: .shortened))"
    }
}
