import SwiftUI

/// T19 H2C: "Set nozzle count" (2.5.1 ManualNozzleCountDialog, opened from a dual nozzle card's edit icon). The core
/// runs the dialog (`nozzle_count.*`); this sheet draws its state: the label, a count combo per flow type row (`choices`
/// "0".."max"), the red error line, and Confirm (enabled by `confirm_enabled`). Cancel closes it with nothing changed.
@MainActor
final class NozzleCountModel: ObservableObject {
    @Published var state: [String: Any] = [:]
    @Published var busy = false
    var closed = false
    let extruder: Int
    init(extruder: Int) { self.extruder = extruder }

    var rows: [[String: Any]] { JSON.array(state, "rows") }
    var choices: [String] { (state["choices"] as? [Any] ?? []).map { "\($0)" } }
    var error: String { JSON.string(state, "error") }
    var confirmEnabled: Bool { JSON.bool(state, "confirm_enabled", true) }

    func apply(_ r: [String: Any]?) { if let r, r["rows"] != nil { state = r } }
}

struct NozzleCountView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m: NozzleCountModel
    /// The open sheet's model, for the scripted flow.
    @MainActor static weak var open: NozzleCountModel?

    init(extruder: Int) { _m = StateObject(wrappedValue: NozzleCountModel(extruder: extruder)) }

    var body: some View {
        let d = density.current
        NavigationStack {
            Form {
                if m.state.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Section {
                        Text(JSON.string(m.state, "label", "Please set nozzle count")).font(.system(size: d.font))
                        ForEach(Array(m.rows.enumerated()), id: \.offset) { _, row in rowPicker(row, d) }
                        if !m.error.isEmpty {
                            Text(m.error).font(.system(size: d.smallFont)).foregroundStyle(.red)
                                .flowTarget("nozzle-count-error")
                        }
                    }
                }
            }
            .navigationTitle(JSON.string(m.state, "title", "Set nozzle count"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { cancel() }.keyboardShortcut(.cancelAction).flowTarget("nozzle-count-cancel") { cancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(JSON.string(m.state, "confirm", "Confirm")) { Task { await confirm() } }.keyboardShortcut(.defaultAction)
                        .disabled(!m.confirmEnabled || m.busy || m.state.isEmpty)
                        .flowTarget("nozzle-count-confirm") { Task { await confirm() } }
                }
            }
        }
        .accessibilityIdentifier("nozzleCount")
        .task {
            if m.state.isEmpty { m.apply(await app.run(Cmd.nozzleCountOpen, ["extruder": m.extruder])) }
        }
        .onAppear { Self.open = m }
        .onDisappear {
            if Self.open === m { Self.open = nil }
            if !m.closed { m.closed = true; Task { _ = await app.run(Cmd.nozzleCountClose) } }
        }
    }

    /// A flow type's row: its label and the count combo (no item selected when the count was above the max).
    private func rowPicker(_ row: [String: Any], _ d: Density) -> some View {
        let type = JSON.string(row, "type"), count = JSON.int(row, "count", -1)
        return LabeledContent {
            Menu {
                ForEach(Array(m.choices.enumerated()), id: \.offset) { i, c in
                    Button { Task { await set(type, i) } } label: {
                        if i == count { Label(c, systemImage: "checkmark") } else { Text(c) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(m.choices.indices.contains(count) ? m.choices[count] : " ").font(.system(size: d.font)).frame(minWidth: 24)
                    Image(systemName: "chevron.down").font(.system(size: d.smallFont - 2, weight: .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).frame(minHeight: d.row)
                .background(RoundedRectangle(cornerRadius: 6).stroke(Color(uiColor: .separator)))
            }
            .flowTarget("nozzle-count-row-\(type)")
        } label: { Text(JSON.string(row, "label", type)).font(.system(size: d.font)) }
    }

    /// A row's combo pick (`nozzle_count.set`): the reply carries the error line and whether Confirm is enabled.
    func set(_ type: String, _ count: Int) async {
        m.apply(await app.run(Cmd.nozzleCountSet, ["type": type, "count": count]))
    }

    private func cancel() {
        m.closed = true
        Task { _ = await app.run(Cmd.nozzleCountClose) }
        dismiss()
    }

    /// Confirm: the counts are stored, the cards' badges update and the slice is invalidated.
    func confirm() async {
        guard !m.busy, m.confirmEnabled else { return }
        m.busy = true
        defer { m.busy = false }
        let r = await app.run(Cmd.nozzleCountConfirm)
        guard r != nil else { return }
        m.closed = true
        app.invalidateSlices("the nozzle count changed")
        await app.refreshPresets()
        dismiss()
    }
}

extension NozzleCountModel {
    /// The flow's stand-in for a row's combo pick (the same command as the sheet's).
    func set(_ app: AppModel, type: String, count: Int) async {
        apply(await app.run(Cmd.nozzleCountSet, ["type": type, "count": count]))
    }
}

extension WindowActions {
    /// A dual nozzle card's edit icon (Sidebar::priv::manuallySetNozzleCount).
    func openNozzleCount(_ extruder: Int) {
        guard let vc else { return }
        let h = vc.hosting(NozzleCountView(extruder: extruder))
        h.view.backgroundColor = .systemBackground
        h.modalPresentationStyle = .formSheet
        h.preferredContentSize = CGSize(width: 420, height: 320)
        h.isModalInPresentation = true   // Cancel / Confirm end the core's dialog
        h.view.accessibilityIdentifier = "nozzleCountSheet"
        vc.presentWhenFree(h)
    }
}
