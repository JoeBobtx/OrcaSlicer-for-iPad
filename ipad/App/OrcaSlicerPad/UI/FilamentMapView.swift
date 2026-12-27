import SwiftUI

/// T71: which nozzle of a two-nozzle Bambu printer prints each filament (`filament_map.state` / `filament_map.set`).
struct FilamentMapState: Equatable {
    struct Mode: Equatable, Identifiable { let id, name, note, text: String; let enabled: Bool }
    struct Filament: Equatable, Identifiable { let id: Int; let type, color, nozzle: String }

    let mode: String              // the one the plate slices with: "flush", "match", "manual"
    let modes: [Mode]
    let filaments: [Filament]
    let leftTitle, rightTitle: String
    let split: Bool               // the right nozzle has high flow and standard nozzles (H2C)
    let multiNozzle: Bool
    let error: String

    /// nil: the printer has no filament grouping.
    init?(_ d: [String: Any]?) {
        guard let d, JSON.bool(d, "available") else { return nil }
        mode = JSON.string(d, "mode")
        modes = JSON.array(d, "modes").map {
            Mode(id: JSON.string($0, "id"), name: JSON.string($0, "name"), note: JSON.string($0, "note"), text: JSON.string($0, "text"),
                 enabled: JSON.bool($0, "enabled"))
        }
        filaments = JSON.array(d, "filaments").map {
            Filament(id: JSON.int($0, "id"), type: JSON.string($0, "type"), color: JSON.string($0, "color"), nozzle: JSON.string($0, "nozzle"))
        }
        leftTitle = JSON.string(d, "left_title"); rightTitle = JSON.string(d, "right_title")
        split = JSON.bool(d, "split"); multiNozzle = JSON.bool(d, "multi_nozzle"); error = JSON.string(d, "error")
    }

    var isManual: Bool { mode.hasSuffix("manual") }
    func ids(_ nozzle: String) -> [Int] { filaments.filter { $0.nozzle == nozzle }.map(\.id) }
}

/// The "Filament grouping" dialog (2.5.4 FilamentMapDialog): a draft until OK. `done` gets what OK stored, nil on Cancel.
@MainActor final class FilamentMapModel: ObservableObject {
    let plate: Int
    let all: Bool
    @Published private(set) var state: FilamentMapState
    @Published var custom: Bool
    @Published var mode: String    // the Auto page's choice
    private let app: AppModel
    private var done: (([String: Any]?) -> Void)?
    private var checks = 0

    init(state: FilamentMapState, plate: Int, all: Bool, app: AppModel, done: @escaping ([String: Any]?) -> Void) {
        self.state = state; self.plate = plate; self.all = all; self.app = app; self.done = done
        custom = state.isManual
        mode = state.modes.first { $0.id == state.mode && $0.id != "manual" && $0.enabled }?.id ?? "flush"
    }

    var canApply: Bool { !custom || state.error.isEmpty }

    private func groups(_ nozzle: (FilamentMapState.Filament) -> String) -> [String: Any] {
        var g: [String: [Int]] = ["left": [], "right": [], "right_high_flow": []]
        for f in state.filaments { g[nozzle(f), default: []].append(f.id) }
        return g
    }

    private func draft(_ nozzle: (FilamentMapState.Filament) -> String) async {
        checks += 1
        let mine = checks
        var args = groups(nozzle)
        args["plate"] = plate; args["all"] = all
        if let s = FilamentMapState(await app.run(Cmd.filamentMapState, args)), mine == checks { state = s }
    }

    func move(_ id: Int, to nozzle: String) async { await draft { $0.id == id ? nozzle : $0.nozzle } }

    /// A tap: on to the next group, so that every one can be reached without a drag.
    func moveOn(_ f: FilamentMapState.Filament) async {
        let order = state.split ? ["left", "right_high_flow", "right"] : ["left", "right"]
        await move(f.id, to: order[((order.firstIndex(of: f.nozzle) ?? 0) + 1) % order.count])
    }

    /// FilamentMapManualPanel::OnSwitchFilament: the two nozzles change sides.
    func swap() async { await draft { $0.nozzle == "left" ? "right" : "left" } }

    /// After the nozzle count dialog: the same groups, checked again.
    func recheck() async { await draft { $0.nozzle } }

    func apply() async -> Bool {
        var args: [String: Any] = custom ? groups { $0.nozzle } : [:]
        args["plate"] = plate; args["all"] = all; args["mode"] = custom ? "manual" : mode
        guard let r = await app.run(Cmd.filamentMapSet, args) else { return false }
        finish(r)
        return true
    }

    func finish(_ r: [String: Any]?) { done?(r); done = nil }
}

struct FilamentMapView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var m: FilamentMapModel
    @State private var nozzleCount = false
    @MainActor static weak var open: FilamentMapModel?

    var body: some View {
        let d = density.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Grouping", selection: $m.custom) {
                        Text("Auto").tag(false)
                        Text("Custom").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("filamentMapPage")
                    if m.custom { customPage(d) } else { autoPage(d) }
                }
                .padding(20)
            }
            .navigationTitle(m.all ? "Filament grouping (all plates)" : "Filament grouping")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("filamentMapCancel") }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { Task { if await m.apply() { dismiss() } } }.keyboardShortcut(.defaultAction).disabled(!m.canApply).accessibilityIdentifier("filamentMapOK")
                }
            }
        }
        .onAppear { Self.open = m }
        .onDisappear { m.finish(nil) }
        .sheet(isPresented: $nozzleCount, onDismiss: { Task { await m.recheck() } }) {
            NozzleCountView(extruder: 1).environmentObject(app).environmentObject(density)
        }
    }

    private func autoPage(_ d: Density) -> some View {
        VStack(spacing: 10) {
            ForEach(m.state.modes.filter { $0.id != "manual" }) { o in
                let on = m.mode == o.id
                Button { m.mode = o.id } label: {
                    HStack(alignment: .top, spacing: 12) {
                        OrcaIcon("\(o.id)_mode_panel_icon", size: 44, enabled: o.enabled)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(o.name).font(.system(size: d.font, weight: .semibold))
                                if !o.note.isEmpty { Text(o.note).font(.system(size: d.smallFont)).foregroundStyle(.secondary) }
                            }
                            Text(o.text).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent) }
                    }
                    .padding(12)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Theme.accent : Color.primary.opacity(0.15), lineWidth: on ? 2 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pointer)
                .disabled(!o.enabled)
                .accessibilityAddTraits(on ? .isSelected : [])
                .flowTarget("filament-map-mode-\(o.id)") { if o.enabled { m.mode = o.id } }
            }
        }
    }

    private func customPage(_ d: Density) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("We will slice according to this grouping method:").font(.system(size: d.font))
            HStack(alignment: .top, spacing: 10) {
                panel(m.state.leftTitle, [("left", "")], d)
                Button { Task { await m.swap() } } label: {
                    OrcaIcon("switch_filament_maps", size: 24).frame(width: 36, height: 36).hitArea(d, visible: 36)
                }
                .buttonStyle(.pointer)
                .accessibilityLabel("Swap the nozzles' filaments")
                .flowTarget("filament-map-swap") { Task { await m.swap() } }
                .padding(.top, 60)
                panel(m.state.rightTitle, m.state.split ? [("right_high_flow", "High Flow"), ("right", "Standard")] : [("right", "")], d)
            }
            Text("Tip: You can drag the filaments to reassign them to different nozzles.").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
            Text("A tap moves a filament to the other nozzle.").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
            if !m.state.error.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(m.state.error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    if m.state.multiNozzle {
                        Text("Please adjust your grouping or set the nozzle count.").foregroundStyle(.red)
                        Button("Set the physical nozzle count...") { nozzleCount = true }.accessibilityIdentifier("filamentMapNozzleCount")
                    }
                }
                .font(.system(size: d.smallFont))
                .accessibilityIdentifier("filamentMapError")
            }
        }
    }

    /// One nozzle: its groups (one, or High Flow over Standard), each a place to drop a filament on.
    private func panel(_ title: String, _ groups: [(id: String, name: String)], _ d: Density) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: d.font, weight: .semibold))
            ForEach(groups, id: \.id) { g in
                VStack(alignment: .leading, spacing: 6) {
                    if !g.name.isEmpty { Text(g.name).font(.system(size: d.smallFont)).foregroundStyle(.secondary) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(m.state.filaments.filter { $0.nozzle == g.id }) { chip($0, d) }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, minHeight: m.state.split ? 90 : 150, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                .contentShape(Rectangle())
                .dropDestination(for: String.self) { items, _ in
                    guard let id = items.first.flatMap(Int.init), m.state.filaments.contains(where: { $0.id == id }) else { return false }
                    Task { await m.move(id, to: g.id) }
                    return true
                }
                .flowFrame("filament-map-group-\(g.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func chip(_ f: FilamentMapState.Filament, _ d: Density) -> some View {
        let go = { _ = Task { await m.moveOn(f) } }
        return Button(action: go) {
            VStack(spacing: 2) {
                Text("\(f.id)").font(.system(size: d.font, weight: .bold))
                    .foregroundStyle(FlushingVolumesView.luminance(f.color) > 0.5 ? Color.black : Color.white)
                    .frame(width: 40, height: 32)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Theme.color(hex: f.color)))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.25)))
                Text(f.type).font(.system(size: d.smallFont)).lineLimit(1)
            }
            .frame(minWidth: 60, minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .draggable(String(f.id))
        .accessibilityLabel("Filament \(f.id), \(f.type)")
        .accessibilityHint("Moves it to the other nozzle")
        .flowTarget("filament-map-\(f.id)", go)
    }
}
