import SwiftUI
import UniformTypeIdentifiers

/// T42 File > Export > Export Preset Bundle: 2.5.1 MainFrame::export_config() = the native ExportConfigsDialog
/// (CreatePresetsDialog.cpp), drawn from the core's `bundle.state`. Five radio types (the first two with their
/// description, the first with "Include custom bed texture and model"), then "Presets", the chosen type's hint
/// (select_curr_radiobox's text) and its check list. OK with nothing ticked: "Please select at least one printer or
/// filament."; else 2.5.1's "Choose a directory" (a folder picker opening in Presets backup), `bundle.export` into a
/// working folder, the written files copied into the chosen one, then show_export_result's message; the sheet closes
/// only on success (2.5.1 EndModal after EXPORT_SUCCESS). A cancelled folder picker goes back to the sheet.
struct ExportConfigsSheet: View {
    struct BundleType: Identifiable {
        let key: String, label: String, description: String, hint: String, items: [String]
        var id: String { key }
    }

    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let title: String, presetsLabel: String, includeBedLabel: String, noneSelected: String
    let types: [BundleType]
    /// 2.5.1's wxDirDialog: the folder, or nil when cancelled.
    let chooseDirectory: () async -> URL?
    @State private var selected: String
    @State private var ticked: [String: Set<String>] = [:]
    @State private var includeBed = true
    @State private var notice: String?
    @State private var closeAfterNotice = false

    /// For the scripted flow: what the sheet drew and did (the folder picker skipped when `flowDirectory` is set).
    static var drawn: [String: Any] = [:]
    static var flowDirectory: URL?

    init(reply r: [String: Any], chooseDirectory: @escaping () async -> URL?) {
        title = JSON.string(r, "title", "Export Preset Bundle")
        presetsLabel = JSON.string(r, "presets_label", "Presets")
        includeBedLabel = JSON.string(r, "include_bed", "Include custom bed texture and model")
        noneSelected = JSON.string(r, "none_selected", "Please select at least one printer or filament.")
        types = JSON.array(r, "types").map {
            BundleType(key: JSON.string($0, "key"), label: JSON.string($0, "label"), description: JSON.string($0, "description"),
                       hint: JSON.string($0, "hint"), items: ($0["items"] as? [Any] ?? []).map { "\($0)" })
        }
        self.chooseDirectory = chooseDirectory
        _selected = State(initialValue: types.first?.key ?? "preset_bundle")
    }

    private var current: BundleType? { types.first { $0.key == selected } }

    private func toggle(_ name: String) {
        var s = ticked[selected] ?? []
        if s.contains(name) { s.remove(name) } else { s.insert(name) }
        ticked[selected] = s
    }

    private func ok() async {
        guard let t = current else { return }
        let items = t.items.filter { ticked[t.key]?.contains($0) == true }
        guard !items.isEmpty else { notice = noneSelected; closeAfterNotice = false; return }
        let picked: URL?
        if let d = Self.flowDirectory { picked = d } else { picked = await chooseDirectory() }
        guard let dir = picked else { return }
        let fm = FileManager.default
        let work = app.drive.workingExports.appendingPathComponent("bundle-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        var args: [String: Any] = ["type": t.key, "items": items, "dir": work.path]
        if t.key == "preset_bundle" { args["include_bed"] = includeBed }
        guard let r = await app.run(Cmd.bundleExport, args, busy: true) else { return }
        var copied: [String] = []
        if JSON.bool(r, "ok") {
            let scoped = dir.startAccessingSecurityScopedResource()
            defer { if scoped { dir.stopAccessingSecurityScopedResource() } }
            for f in (try? fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)) ?? [] {
                // a file of that name stays: the new one gets a free name
                let dest = DriveFolder.unique(dir.appendingPathComponent(f.lastPathComponent))
                do { try DriveFolder.coordinatedCopy(from: f, to: dest); copied.append(dest.lastPathComponent) } catch { app.report(error) }
            }
        }
        Self.drawn["exported"] = ["type": t.key, "items": items, "ok": JSON.bool(r, "ok"), "copied": copied.sorted(), "dir": dir.path]
        if JSON.bool(r, "canceled") { return }
        let text = JSON.string(r, "message")
        closeAfterNotice = JSON.bool(r, "ok")
        if text.isEmpty { if closeAfterNotice { dismiss() } } else { notice = text }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(types) { t in
                        VStack(alignment: .leading, spacing: 6) {
                            Button { selected = t.key } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: selected == t.key ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(selected == t.key ? Theme.accent : Color.secondary).font(.system(size: 20))
                                    Text(t.label).foregroundStyle(.primary)
                                    Spacer()
                                }
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.pointer)
                            .flowTarget("bundle-type-\(t.key)") { selected = t.key }
                            if !t.description.isEmpty {
                                Text(t.description).font(.footnote).foregroundStyle(.secondary).padding(.leading, 30)
                            }
                            if t.key == "preset_bundle" {
                                Button { includeBed.toggle() } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: includeBed ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(includeBed ? Theme.accent : Color.secondary)
                                        Text(includeBedLabel).foregroundStyle(.primary)
                                    }
                                    .frame(minHeight: 36).contentShape(Rectangle())
                                }
                                .buttonStyle(.pointer).padding(.leading, 30)
                                .disabled(selected != t.key)
                                .flowTarget("bundle-include-bed") { if selected == t.key { includeBed.toggle() } }
                            }
                        }
                    }
                }
                Section {
                    ForEach(current?.items ?? [], id: \.self) { name in
                        let on = ticked[selected]?.contains(name) == true
                        Button { toggle(name) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: on ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(on ? Theme.accent : Color.secondary).font(.system(size: 20))
                                Text(name).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                                Spacer()
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.pointer)
                        .flowTarget("bundle-item-\(name)") { toggle(name) }
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(presetsLabel).font(.headline).foregroundStyle(.primary).textCase(nil)
                        if let h = current?.hint, !h.isEmpty { Text(h).font(.footnote).textCase(nil) }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).flowTarget("bundle-cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { Task { await ok() } }.keyboardShortcut(.defaultAction).bold().flowTarget("bundle-ok") { Task { await ok() } }
                }
            }
            .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("OK") {
                    notice = nil
                    if closeAfterNotice { dismiss() }
                }
            }
        }
        .onAppear { publish() }
        .onChange(of: selected) { _, _ in publish() }
        .onChange(of: ticked) { _, _ in publish() }
        .onChange(of: includeBed) { _, _ in publish() }
        .onChange(of: notice) { _, _ in publish() }
    }

    private func publish() {
        var d = Self.drawn
        d["title"] = title
        d["types"] = types.map(\.label)
        d["type"] = selected
        d["hint"] = current?.hint ?? ""
        d["description"] = current?.description ?? ""
        d["items"] = current?.items ?? []
        d["ticked"] = (current?.items ?? []).filter { ticked[selected]?.contains($0) == true }
        d["include_bed"] = includeBed
        d["notice"] = notice ?? ""
        Self.drawn = d
    }
}

/// 2.5.1's wxDirDialog ("Choose a directory") on iOS: a folder picker opening in the app's Presets backup folder.
@MainActor final class FolderPicker: NSObject, UIDocumentPickerDelegate {
    private var done: ((URL?) -> Void)?
    private static var live: FolderPicker?

    static func choose(over presenter: UIViewController, start: URL?) async -> URL? {
        await withCheckedContinuation { c in
            let f = FolderPicker()
            f.done = { c.resume(returning: $0) }
            live = f
            let p = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
            p.directoryURL = start
            p.delegate = f
            presenter.present(p, animated: true)
        }
    }

    private func finish(_ url: URL?) { done?(url); done = nil; Self.live = nil }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(urls.first) }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }
}
