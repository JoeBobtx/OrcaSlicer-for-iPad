import SwiftUI

/// T39: 2.5.1 DiffPresetDialog ("Compare presets", ParamsPanel's compare button): two presets of one type side by side,
/// only the options that differ. The core's `presets.compare` builds the rows as the unsaved-changes dialog's (settings
/// page, then option group, in the pages' order); both sides start on the selected preset, as the desktop's do.
struct ComparePresetsSheet: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @Environment(\.dismiss) private var dismiss
    @State var kind: SettingsStore.Kind
    @State private var left = ""
    @State private var right = ""
    @State private var result: [String: Any] = [:]
    /// Whether the sheet is up, and its last comparison, for the flow.
    static var open = false
    static var last: [String: Any] = [:]

    private func items(_ k: SettingsStore.Kind) -> [PresetItem] { k == .printer ? app.printerList : k == .print ? app.printList : app.filamentList }
    private func selected(_ k: SettingsStore.Kind) -> String { items(k).first { $0.selected }?.name ?? items(k).first?.name ?? "" }

    var body: some View {
        let d = density.current
        NavigationStack {
            Form {
                Section {
                    Picker("Type", selection: $kind) {
                        Text("Process").tag(SettingsStore.Kind.print)
                        Text("Filament").tag(SettingsStore.Kind.filament)
                        Text("Printer").tag(SettingsStore.Kind.printer)
                    }
                    .pickerStyle(.segmented)
                    presetPicker("Left preset", $left)
                    presetPicker("Right preset", $right)
                }
                let info = JSON.string(result, "info")
                let rows = JSON.array(result, "rows")
                if !info.isEmpty {
                    Section { Label(info, systemImage: "questionmark.circle").foregroundStyle(.secondary) }
                } else if JSON.bool(result, "equal") {
                    Section { Label("The presets are equal", systemImage: "equal.circle").foregroundStyle(.secondary) }
                        .accessibilityIdentifier("compare-equal")
                } else if !rows.isEmpty {
                    Section {
                        HStack {
                            Text(JSON.string(result, "settings", "Settings")).frame(maxWidth: .infinity, alignment: .leading)
                            Text(JSON.string(result, "left_title", "Left Preset Value")).frame(maxWidth: .infinity, alignment: .leading)
                            Text(JSON.string(result, "right_title", "Right Preset Value")).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary)
                    } header: { Text(JSON.string(result, "title")).textCase(nil) }
                    ForEach(categories(rows), id: \.self) { c in
                        Section(c) {
                            ForEach(Array(rows.enumerated()).filter { JSON.string($0.element, "category") == c }, id: \.offset) { _, r in row(r, d) }
                        }
                    }
                }
            }
            .navigationTitle("Compare Presets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) } }
        }
        .accessibilityIdentifier("comparePresets")
        .onAppear {
            Self.open = true
            if left.isEmpty { left = selected(kind) }
            if right.isEmpty { right = selected(kind) }
        }
        .onDisappear { Self.open = false }
        .onChange(of: kind) { _, k in left = selected(k); right = selected(k) }
        .task(id: "\(kind.rawValue)|\(left)|\(right)") { await compare() }
    }

    private func presetPicker(_ title: String, _ sel: Binding<String>) -> some View {
        Picker(title, selection: sel) {
            ForEach(items(kind)) { p in Text(PresetItem.plainLabel(p.label)).tag(p.name) }
        }
    }

    /// The pages in the rows' order (each first met first).
    private func categories(_ rows: [[String: Any]]) -> [String] {
        var out: [String] = []
        for r in rows { let c = JSON.string(r, "category"); if !out.contains(c) { out.append(c) } }
        return out
    }

    private func row(_ r: [String: Any], _ d: Density) -> some View {
        let group = JSON.string(r, "group")
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                Text(JSON.string(r, "label"))
                if !group.isEmpty { Text(group).font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(JSON.string(r, "old")).frame(maxWidth: .infinity, alignment: .leading).lineLimit(6)
            Text(JSON.string(r, "new")).frame(maxWidth: .infinity, alignment: .leading).lineLimit(6).foregroundStyle(Theme.accent)
        }
        .font(.system(size: d.smallFont))
        .accessibilityIdentifier("compare-row-\(JSON.string(r, "key"))")
    }

    private func compare() async {
        guard !left.isEmpty, !right.isEmpty else { return }
        result = await app.run(Cmd.presetsCompare, ["type": kind.rawValue, "left": left, "right": right]) ?? [:]
        Self.last = result
    }
}
