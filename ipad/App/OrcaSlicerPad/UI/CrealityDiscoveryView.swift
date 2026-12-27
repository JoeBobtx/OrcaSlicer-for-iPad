import SwiftUI

/// 2.5.1 CrealityDiscoveryDialog (PhysicalPrinterDialog "Browse ..." with host type CrealityPrint): the status line,
/// the Model / Hostname / IP list, and Scan / Use Selected / Cancel. `printhost.browse` answers the texts at once
/// (`kind: "creality"`); the scan's rows arrive as the `printhost_browse` event with `status` and `selected`.
/// Use Selected (or a double tap on a row) = `printhost.pick {host}`; Scan = `printhost.browse` again.
struct CrealityDiscoveryView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let texts: [String: Any]
    /// printhost.browse (the flow passes a stand-in: a real scan would query the LAN).
    var browse: () async -> [String: Any]? = { nil }
    var picked: ([String: Any]) -> Void = { _ in }
    @State private var rows: [[String: Any]] = []
    @State private var status = ""
    @State private var selected = -1
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text(status).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("creality-status")
                let cols = texts["columns"] as? [String] ?? ["Model", "Hostname", "IP"]
                HStack { ForEach(cols, id: \.self) { Text($0).bold().frame(maxWidth: .infinity, alignment: .leading) } }
                    .font(.subheadline)
                List {
                    ForEach(rows.indices, id: \.self) { i in
                        let c = rows[i]["columns"] as? [String] ?? []
                        HStack { ForEach(c.indices, id: \.self) { Text(c[$0]).frame(maxWidth: .infinity, alignment: .leading) } }
                            .contentShape(Rectangle())
                            .listRowBackground(i == selected ? Theme.accent.opacity(0.25) : Color.clear)
                            .onTapGesture(count: 2) { selected = i; use() }
                            .onTapGesture { selected = i; note() }
                            .flowTarget("creality-row-\(i)") { selected = i; note() }
                    }
                }
                .listStyle(.plain)
                HStack {
                    Button(JSON.string(texts, "scan", "Scan")) { Task { await scan() } }
                        .disabled(scanning).flowTarget("creality-scan") { Task { await scan() } }
                    Spacer()
                    Button(JSON.string(texts, "ok", "Use Selected"), action: use).buttonStyle(.borderedProminent).tint(Theme.accent)
                        .disabled(!(0..<rows.count).contains(selected)).flowTarget("creality-use") { if (0..<rows.count).contains(selected) { use() } }
                    Button(JSON.string(texts, "cancel", "Cancel")) { dismiss() }.flowTarget("creality-cancel") { dismiss() }
                }
            }
            .padding()
            .navigationTitle(JSON.string(texts, "title", "Detect Creality K-series printer"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .onReceive(app.$hostBrowse.compactMap { $0 }) { apply($0) }
        .onAppear { if status.isEmpty && rows.isEmpty { status = JSON.string(texts, "status"); scanning = true }; Self.drawn["open"] = true; note() }
        .onDisappear { Self.drawn["open"] = false }
        .presentationDetents([.medium, .large])
    }

    /// The printhost_browse event: one row per printer (`columns` = model, hostname, IP), the status, the preselected row.
    private func apply(_ e: [String: Any]) {
        guard JSON.string(e, "kind") == "creality" else { return }
        rows = e["printers"] as? [[String: Any]] ?? []
        status = JSON.string(e, "status")
        selected = JSON.int(e, "selected", -1)
        scanning = !JSON.bool(e, "done", true)
        note()
    }

    private func scan() async {
        rows = []; selected = -1; scanning = true
        if let r = await browse() { status = JSON.string(r, "status", status) }
        Self.drawn["scans"] = JSON.int(Self.drawn, "scans") + 1
        note()
    }

    private func use() {
        guard (0..<rows.count).contains(selected) else { return }
        picked(rows[selected])
        Self.drawn["picked"] = JSON.string(rows[selected], "host")
        dismiss()
    }

    /// The scripted flow's view of the dialog (t45-creality).
    static var drawn: [String: Any] = [:]
    private func note() {
        Self.drawn["rows"] = rows.map { $0["columns"] as? [String] ?? [] }
        Self.drawn["status"] = status; Self.drawn["selected"] = selected
        Self.drawn["use_enabled"] = (0..<rows.count).contains(selected)
        Self.drawn["title"] = JSON.string(texts, "title")
        Self.drawn["buttons"] = [JSON.string(texts, "scan"), JSON.string(texts, "ok"), JSON.string(texts, "cancel")]
    }
}
