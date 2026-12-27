import SwiftUI

/// T69: the sidebar's "Synchronize filament list" (Sidebar::sync_ams_list and SyncAmsInfoDialog of 2.5.4): the printer
/// is asked for the filaments in its slots; the answer maps the project's filaments onto them, or replaces the list.
/// The core reads the printer and applies the choice (filament_sync.*); this file shows its dialog.
@MainActor
final class FilamentSyncModel: ObservableObject {
    struct Slot: Identifiable {
        let id: Int              // its position in the printer's list, which filament_sync.apply takes
        let name: String         // "A1", "Ext"
        let colour: String
        let type: String
        let exists: Bool
    }
    struct Used: Identifiable {
        let id: Int              // the project filament (0-based)
        let type: String
        let colour: String
        let slot: Int?           // the proposed position
    }
    struct Dialog {
        let machine: String
        let slots: [Slot]
        let used: [Used]
        let overwriteColours: [String]
        let overwriteNames: [String]
        let colorOnly: Bool
        let plates: [Int]        // the plates with objects: what the dialog's plate choice lists

        init(_ d: [String: Any]) {
            machine = JSON.string(d, "machine")
            slots = JSON.array(d, "slots").enumerated().map { i, s in
                Slot(id: i, name: JSON.string(s, "name"), colour: JSON.string(s, "colour", "#CECECE"), type: JSON.string(s, "type"), exists: JSON.bool(s, "exists"))
            }
            used = JSON.array(d, "filaments").map { f in
                let type = JSON.string(f, "display_type")
                return Used(id: JSON.int(f, "id"), type: type.isEmpty ? JSON.string(f, "type") : type, colour: JSON.string(f, "colour", "#CECECE"), slot: f["slot"] as? Int)
            }
            let o = JSON.dict(d, "overwrite")
            overwriteColours = o["colours"] as? [String] ?? []
            overwriteNames = o["names"] as? [String] ?? []
            colorOnly = JSON.bool(d, "color_only")
            plates = d["plates"] as? [Int] ?? []
        }
    }

    @Published var available = false
    @Published var reading = false
    @Published var applying = false
    @Published var dialog: Dialog?
    @Published var overwriting = false
    @Published var map: [Int: Int] = [:]
    @Published var append = true
    @Published var merge = false
    /// The dialog's two pictures of a plate: as it is, and in the colours the choice gives.
    @Published var plate = 0
    @Published var before: UIImage?
    @Published var after: UIImage?
    private var messages: [AlertInfo] = []

    /// The button: the answer comes as a `filament_sync` event.
    func start(_ app: AppModel) {
        guard !reading, !applying else { return }
        reading = true
        Task { if await app.run(Cmd.filamentSyncFetch) == nil { reading = false } }
    }

    func cancel(_ app: AppModel) {
        reading = false
        app.act(Cmd.filamentSyncCancel)
    }

    func answered(_ d: [String: Any], _ app: AppModel) {
        guard reading else { return }
        reading = false
        guard JSON.string(d, "status") == "ready" else {
            app.alert = AlertInfo(title: JSON.string(d, "title", "Sync filaments with AMS"), message: JSON.string(d, "text"))
            return
        }
        let raw = JSON.dict(d, "dialog")
        append = JSON.bool(raw, "append"); merge = JSON.bool(raw, "merge")
        // nothing on the plates uses a filament yet: the list is replaced without the dialog
        guard JSON.bool(raw, "needed") else { apply(app, overwrite: true); return }
        let new = Dialog(raw)
        overwriting = false
        before = nil; after = nil
        plate = new.plates.contains(app.currentPlate) ? app.currentPlate : new.plates.first ?? 0
        dialog = new
        reset()
    }

    /// The colour each filament gets (nil keeps its own): the mapped slot's, or the printer's list in order.
    var newColours: [String?] {
        guard let dialog else { return [] }
        if overwriting { return dialog.overwriteColours }
        var colours: [String?] = Array(repeating: nil, count: (dialog.used.map(\.id).max() ?? -1) + 1)
        for u in dialog.used { colours[u.id] = map[u.id].flatMap { i in dialog.slots.first { $0.id == i }?.colour } }
        return colours
    }

    struct Picture: Equatable { let plate: Int, colours: [String?] }
    var picture: Picture { Picture(plate: plate, colours: newColours) }

    func draw(_ app: AppModel) async {
        guard let dialog, dialog.plates.contains(plate) else { return }
        let wanted = picture
        let args: [String: Any] = ["plate": plate, "colours": wanted.colours.map { c -> Any in c ?? NSNull() }]
        guard let r = await app.run(Cmd.filamentSyncThumbnails, args), wanted == picture else { return }
        before = RecentProjectCard.decode(JSON.string(r, "before"))
        after = RecentProjectCard.decode(JSON.string(r, "after"))
    }

    func step(_ by: Int) {
        guard let plates = dialog?.plates, let i = plates.firstIndex(of: plate), plates.indices.contains(i + by) else { return }
        plate = plates[i + by]
    }

    func reset() {
        guard let dialog else { return }
        map = Dictionary(uniqueKeysWithValues: dialog.used.compactMap { u in u.slot.map { (u.id, $0) } })
    }

    func apply(_ app: AppModel, overwrite: Bool) {
        guard !applying else { return }
        applying = true
        var chosen: [String: Any] = [:]
        for u in dialog?.used ?? [] { chosen["\(u.id)"] = map[u.id] ?? NSNull() }
        let args: [String: Any] = ["mode": overwrite ? "overwrite" : "map", "map": chosen, "append": append, "merge": merge]
        Task {
            let r = await app.run(Cmd.filamentSyncApply, args)
            applying = false
            dialog = nil
            guard let r, !JSON.bool(r, "cancelled") else { return }
            await app.refreshPresets()
            let text = JSON.array(r, "messages").map { JSON.string($0, "text") }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            if !text.isEmpty {
                // the sheet closes first: an alert over a sheet that is leaving is dropped
                try? await Task.sleep(for: .milliseconds(500))
                app.alert = AlertInfo(title: JSON.array(r, "messages").first.map { JSON.string($0, "title") } ?? "Sync filaments with AMS", message: text)
            }
        }
    }
}

struct FilamentSyncView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject var m: FilamentSyncModel

    var body: some View {
        let d = density.current
        NavigationStack {
            ScrollView {
                if let dialog = m.dialog {
                    VStack(alignment: .leading, spacing: 14) {
                        Picker("", selection: $m.overwriting) {
                            Text("Mapping").tag(false)
                            Text("Overwriting").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        Text(m.overwriting
                             ? "Replace the project filaments list sequentially based on printer filaments. And unused printer filaments will be automatically added to the end of the list."
                             : "Only synchronize filament type and color, not including AMS slot information.")
                            .font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                        if !dialog.plates.isEmpty { pictures(dialog, d) }
                        if m.overwriting { overwrite(dialog, d) } else { mapping(dialog, d) }
                        if !m.overwriting { advanced(d) }
                        Text((m.overwriting ? "After being synced, this action cannot be undone."
                              : "After being synced, the project's filament presets and colors will be replaced with the mapped filament types and colors. This action cannot be undone.")
                             + "\nAre you sure to synchronize the filaments?")
                            .font(.system(size: d.smallFont))
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Synchronize AMS Filament Information")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { m.dialog = nil }.keyboardShortcut(.cancelAction).flowTarget("fsync-cancel") { m.dialog = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    let go = { m.apply(app, overwrite: m.overwriting) }
                    Button("Synchronize now", action: go).keyboardShortcut(.defaultAction).disabled(m.applying).flowTarget("fsync-apply", go)
                }
            }
        }
        .accessibilityIdentifier("filamentSync")
        .task(id: m.picture) { await m.draw(app) }
    }

    /// The plate as it is and as it will be, with the plate to show.
    private func pictures(_ dialog: FilamentSyncModel.Dialog, _ d: Density) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                picture("Original", m.before, d)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                picture(m.overwriting ? "After overwriting" : "After mapping", m.after, d)
            }
            HStack(spacing: 6) {
                let at = dialog.plates.firstIndex(of: m.plate) ?? 0
                step("chevron.left", "Previous plate", -1, at > 0, d)
                Text("Plate").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                Picker("Plate", selection: $m.plate) {
                    ForEach(dialog.plates, id: \.self) { Text(String(format: "%02d", $0 + 1)).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).flowFrame("fsync-plate")
                step("chevron.right", "Next plate", 1, at < dialog.plates.count - 1, d)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func picture(_ title: String, _ image: UIImage?, _ d: Density) -> some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(uiColor: .secondarySystemBackground))
                if let image { Image(uiImage: image).resizable().scaledToFit() } else { ProgressView() }
            }
            .frame(width: 170, height: 170)
            Text(title).font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(title)
    }

    private func step(_ icon: String, _ label: String, _ by: Int, _ enabled: Bool, _ d: Density) -> some View {
        Button { m.step(by) } label: { Image(systemName: icon).frame(width: d.row, height: d.row).hitArea(d, visible: d.row) }
            .buttonStyle(.pointer).disabled(!enabled).opacity(enabled ? 1 : 0.35).accessibilityLabel(label)
            .flowTarget(by < 0 ? "fsync-plate-prev" : "fsync-plate-next") { if enabled { m.step(by) } }
    }

    /// One row per filament the plates use: the project's filament, then the printer's slot it gets (tap to change).
    private func mapping(_ dialog: FilamentSyncModel.Dialog, _ d: Density) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Original").frame(width: 110, alignment: .leading)
                Text("AMS:")
                Spacer()
                Button { m.reset() } label: { Image(systemName: "arrow.counterclockwise").hitArea(d, visible: d.row) }
                    .buttonStyle(.pointer).tip("Reset all filament mapping").accessibilityLabel("Reset all filament mapping")
                    .flowTarget("fsync-reset") { m.reset() }
            }
            .font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(dialog.used) { u in
                HStack(spacing: 10) {
                    swatch(u.colour, "\(u.id + 1)", d)
                    Text(u.type).font(.system(size: d.font)).frame(width: 66, alignment: .leading).lineLimit(1)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    let slot = m.map[u.id].flatMap { i in dialog.slots.first { $0.id == i } }
                    Menu {
                        ForEach(dialog.slots) { s in
                            Button { m.map[u.id] = s.id } label: {
                                Label("\(s.name)  \(s.exists ? s.type : "Empty")", systemImage: m.map[u.id] == s.id ? "checkmark" : "circle.fill")
                            }
                            .disabled(!s.exists)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            swatch(slot?.colour ?? "#CECECE", slot?.name ?? "-", d)
                            Text(slot?.type ?? "-").font(.system(size: d.font)).foregroundStyle(.primary).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .hitArea(d, visible: d.row)
                    }
                    .accessibilityLabel("Filament \(u.id + 1): slot \(slot?.name ?? "none")")
                    .flowFrame("fsync-slot-\(u.id)")
                }
            }
        }
    }

    /// The list as it will be: the project's filaments on top, the printer's below, in order.
    private func overwrite(_ dialog: FilamentSyncModel.Dialog, _ d: Density) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            strip("Original", app.filaments.filter { !$0.mixed }.map { ($0.color, "\($0.id + 1)") }, d)
            strip("AMS:", Array(zip(dialog.overwriteColours, dialog.overwriteNames)), d)
        }
    }

    private func strip(_ title: String, _ items: [(String, String)], _ d: Density) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(title).font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary).frame(width: 66, alignment: .leading)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: d.row), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(items.indices, id: \.self) { swatch(items[$0].0, items[$0].1, d) }
            }
        }
    }

    private func advanced(_ d: Density) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Advanced settings").font(.system(size: d.font, weight: .semibold))
            Toggle("Add unused AMS filaments to filaments list.", isOn: $m.append).flowTarget("fsync-append") { m.append.toggle() }
            Toggle("Automatically merge the same colors in the model after mapping.", isOn: $m.merge).flowTarget("fsync-merge") { m.merge.toggle() }
        }
        .font(.system(size: d.smallFont))
    }

    private func swatch(_ colour: String, _ text: String, _ d: Density) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(Theme.color(hex: colour))
            RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.25))
            Text(text).font(.system(size: d.smallFont, weight: .bold)).foregroundStyle(FlushingVolumesView.luminance(colour) > 0.5 ? Color.black : Color.white)
        }
        .frame(width: d.row, height: d.row - 4)
    }
}

/// The filament header's sync button, shown for a printer whose filaments can be read (Sidebar's ams_btn).
struct FilamentSyncButton: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject var m: FilamentSyncModel

    var body: some View {
        let d = density.current
        if m.available {
            let go = { [app] in if m.reading { m.cancel(app) } else { m.start(app) } }
            Button(action: go) {
                Group {
                    if m.reading { ProgressView().controlSize(.small) } else { OrcaIcon("ams_fila_sync", size: d.smallIcon, enabled: true) }
                }
                .frame(width: d.row, height: d.row).hitArea(d, visible: d.row)
            }
            .buttonStyle(.pointer)
            .tip("Synchronize filament list from AMS")
            .accessibilityLabel(m.reading ? "Stop reading the printer's filaments" : "Synchronize filament list from AMS")
            .hoverEffect(.highlight)
            .flowTarget("filament-sync", go)
        }
    }
}

struct FilamentSyncSheet: ViewModifier {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject var m: FilamentSyncModel

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { m.dialog != nil }, set: { if !$0 { m.dialog = nil } })) {
            FilamentSyncView(m: m).environmentObject(app).environmentObject(density)
        }
    }
}
