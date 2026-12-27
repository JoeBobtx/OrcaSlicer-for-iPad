import SwiftUI

/// OrcaSlicer ▸ Preferences… (⌘,): the settings only the iPad has (the folder, Download only, density, toolbar labels) and
/// the links to the desktop's five pages, which the core's prefs.get fills. A setting of the desktop's stays on its page
/// there and never gets a second row here (t28-once).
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
                    Toggle("Download only", isOn: Binding(get: { cloud.downloadOnly && !cloud.turningOffDownloadOnly },
                                                           set: { on in Task { await cloud.requestDownloadOnly(on) } }))
                    .accessibilityIdentifier("download-only")
                } header: { Text("Orca Cloud") } footer: {
                    Text("While this is on, preset sync downloads your presets from Orca Cloud but never uploads or deletes there. Turn Download only off to sync both ways: your changes and new presets are uploaded, and presets you delete here are deleted there. A list shows first what will be uploaded and deleted.\n\nStealth mode and automatic sync are on the Online page.")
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
            .task { await mirror.reconcile() }
            .toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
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
